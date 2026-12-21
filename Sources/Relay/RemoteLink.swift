import AppKit
import CoreImage.CIFilterBuiltins
import Observation
import Security
import RelayCore

/// Remote Control (Settings ▸ Remote Control): the paired phone lists
/// sessions, reads their screens, presses keys and types replies, from
/// anywhere. Off until the user turns it on.
///
/// The Mac only makes outgoing HTTPS requests to the ntfy server: it listens
/// on one random topic and sends on another, and every message is sealed
/// end to end (`RemotePairing`, `RemoteEnvelope`). Commands run through
/// `SessionStore.handle`, the same path as the `relay` command: by default
/// the phone can do exactly what `relay list/read/key/send` can. With Full
/// Control on (a separate switch), it can also start sessions (any agent or
/// shell command, in any directory) and close them, like `relay new/close`.
@MainActor
@Observable
final class RemoteLink {
    static let shared = RemoteLink()

    enum Status: Equatable {
        case off, connecting, connected
        case failed(String)
    }

    struct Entry: Identifiable {
        let id = UUID()
        let at: Date
        let text: String
    }

    private(set) var status: Status = .off
    private(set) var pairing: RemotePairing?
    /// What the phone did, newest first (kept for this run of Relay).
    private(set) var log: [Entry] = []
    /// When the phone last sent anything.
    private(set) var lastSeen: Date?

    @ObservationIgnored private var handler: ((ControlRequest) -> ControlResponse)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var inbox = RemoteInbox()
    @ObservationIgnored private var lastEventID: String?
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var pendingState = false
    @ObservationIgnored private var pendingScreens: [String] = []
    /// What the phone was last sent, so unchanged updates are skipped (ntfy
    /// servers limit messages). A request from the phone always gets an answer.
    @ObservationIgnored private var forced = false
    @ObservationIgnored private var lastState: Data?
    @ObservationIgnored private var lastScreens: [String: Int] = [:]
    @ObservationIgnored private var flush: Task<Void, Never>?
    @ObservationIgnored private var rejected = 0
    @ObservationIgnored private var lastClockWarning = Date.distantPast
    /// What the phone is looking at, and until when (it renews while it looks).
    @ObservationIgnored private var watchedScreens: [String: Date] = [:]
    @ObservationIgnored private var watchedListUntil = Date.distantPast
    @ObservationIgnored private var watcher: Task<Void, Never>?
    /// How long a watch lasts without renewal, and how often a watched
    /// screen is checked (ntfy.sh refills about one request per 10 s after a
    /// burst of 60, so only changes are sent).
    static let watchLease: TimeInterval = 45
    static let watchInterval: Duration = .seconds(3)
    @ObservationIgnored private lazy var urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        // ntfy sends a keepalive every 45 s on an open subscription.
        config.timeoutIntervalForRequest = 100
        config.waitsForConnectivity = true
        config.httpAdditionalHeaders = ["User-Agent": "Relay"]
        return URLSession(configuration: config)
    }()

    private let service = "io.github.akira-shirase-oss.relay.remote"
    private static let testLink = AppDefaults.isTestRun ? ProcessInfo.processInfo.environment["RELAY_TEST_REMOTE_LINK"] : nil

    var enabled: Bool {
        get { Self.testLink != nil || (!AppDefaults.isTestRun && AppDefaults.shared.bool(forKey: "remoteEnabled")) }
        set {
            AppDefaults.shared.set(newValue, forKey: "remoteEnabled")
            if newValue, pairing == nil { replacePairing(server: RemotePairing.defaultServer) }
            restart()
        }
    }

    /// The phone may start and close sessions: it can run anything on this
    /// Mac. Off until the user turns it on.
    var fullControl: Bool {
        get { enabled && (Self.testLink != nil ? ProcessInfo.processInfo.environment["RELAY_TEST_REMOTE_FULL"] == "1"
                                               : AppDefaults.shared.bool(forKey: "remoteFullControl")) }
        set {
            AppDefaults.shared.set(newValue, forKey: "remoteFullControl")
            note(newValue ? "Full Control on: the phone can start and close sessions" : "Full Control off")
            queue(state: true, screens: [], force: true)
        }
    }

    /// Called once at launch with the store's request handler.
    func start(handler: @escaping (ControlRequest) -> ControlResponse) {
        self.handler = handler
        pairing = Self.testLink.flatMap(RemotePairing.parse) ?? (AppDefaults.isTestRun ? nil : loadPairing())
        restart()
    }

    /// A new key (and topics): every phone paired before is cut off.
    func replacePairing(server: URL) {
        let next = RemotePairing.generate(server: server)
        guard Self.testLink == nil else { return }
        savePairing(next)
        pairing = next
        inbox = RemoteInbox()
        lastEventID = nil
        lastSeen = nil
        note("New pairing code: phones paired before can no longer connect")
        restart()
    }

    private func restart() {
        task?.cancel()
        task = nil
        guard enabled, let pairing else { status = .off; return }
        task = Task { [weak self] in await self?.listen(pairing) }
    }

    // MARK: Listening

    private func listen(_ p: RemotePairing) async {
        var delay: Double = 2
        while !Task.isCancelled {
            status = .connecting
            do {
                // Firebase keeps what nobody read: start from an empty inbox
                // (anything there is too old to run anyway).
                if lastEventID == nil, let clear = RemoteTransport.clear(server: p.server, topic: p.phoneTopic) {
                    _ = try? await urlSession.data(for: clear)
                }
                let request = RemoteTransport.stream(server: p.server, topic: p.phoneTopic, since: lastEventID)
                let (bytes, response) = try await urlSession.bytes(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { throw RemoteError("the server answered \(code)") }
                status = .connected
                delay = 2
                var reader = RemoteTransport.Reader(kind: RemoteTransport.kind(of: p.server), since: lastEventID)
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    for event in reader.feed(line) { receive(event, p) }
                    if reader.cancelled { throw RemoteError("the database closed the connection") }
                }
            } catch {
                if Task.isCancelled { return }
                status = .failed((error as? RemoteError)?.description ?? error.localizedDescription)
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 60)
        }
    }

    private func receive(_ event: RemoteTransport.Event, _ p: RemotePairing) {
        let message = event.message
        lastEventID = event.id
        if let delete = RemoteTransport.delete(server: p.server, topic: p.phoneTopic, id: event.id) {
            let session = urlSession
            Task { _ = try? await session.data(for: delete) }
        }
        let now = Date()
        if let json = RemoteEnvelope.open(message, key: p.phoneKey, topic: p.phoneTopic),
           let incoming = RemoteProtocol.parse(json), abs(now.timeIntervalSince(incoming.sentAt)) > RemoteProtocol.window,
           now.timeIntervalSince(lastClockWarning) > 60 {
            // Genuine but out of time: most likely the phone's clock (or a replay; either way, nothing runs).
            lastClockWarning = now
            let minutes = Int((now.timeIntervalSince(incoming.sentAt) / 60).rounded())
            send(RemoteProtocol.notice("Your Mac ignored a command sent \(abs(minutes)) min \(minutes > 0 ? "ago" : "ahead"). Check that your phone's clock is set automatically.", now: now))
        }
        guard let json = RemoteEnvelope.open(message, key: p.phoneKey, topic: p.phoneTopic),
              let incoming = RemoteProtocol.parse(json), inbox.accept(incoming, now: now) else {
            rejected += 1
            if rejected == 1 || rejected % 50 == 0 { note("Ignored a message that was not a fresh command from your phone") }
            return
        }
        lastSeen = Date()
        run(incoming.command)
    }

    // MARK: Commands

    private func run(_ command: RemoteCommand) {
        guard let handler else { return }
        switch command {
        case .hello:
            note("Phone opened Remote Control")
            let waiting = (handler(ControlRequest(command: .list)).sessions ?? []).filter { $0.state == "waiting" }.map(\.id)
            queue(state: true, screens: Array(waiting.prefix(5)), force: true)
        case .screen(let id):
            queue(state: false, screens: [id], force: true)
        case .key(let id, let key):
            guard let title = target(id) else { return }
            let reply = handler(ControlRequest(command: .key, session: id, text: key))
            note(reply.ok ? "Phone pressed \(Self.keyLabel(key)) in \(title)" : "Phone key failed in \(title): \(reply.error ?? "")")
            refresh(id)
        case .text(let id, let text, let enter):
            guard let title = target(id) else { return }
            var request = ControlRequest(command: text.isEmpty ? .key : .send, session: id, text: text.isEmpty ? "enter" : text)
            request.noEnter = !enter
            let reply = handler(request)
            let shown = text.count > 40 ? String(text.prefix(39)) + "…" : text
            note(reply.ok ? "Phone typed “\(Board.oneLine(shown, 40))”\(enter ? " ⏎" : "") in \(title)"
                          : "Phone reply failed in \(title): \(reply.error ?? "")")
            refresh(id)
        case .catalog:
            sendCatalog()
        case .watch(let id):
            let until = Date().addingTimeInterval(Self.watchLease)
            if let id { watchedScreens[id] = until; queue(state: false, screens: [id], force: true) }
            else { watchedListUntil = until; queue(state: true, screens: [], force: true) }
            startWatcher()
        case .reply(let id):
            guard target(id) != nil, let p = pairing else { return }
            let reply = handler(ControlRequest(command: .reply, session: id))
            guard reply.ok, let text = reply.text else {
                send(RemoteProtocol.notice(reply.error.map { Board.oneLine($0, 160) } ?? "No reply recorded yet", session: id, now: Date()))
                return
            }
            if let sealed = try? RemoteProtocol.sealReply(session: id, text: text, now: Date(), key: p.macKey, topic: p.macTopic) {
                post(sealed, p)
            }
        case .start(let r):
            guard fullControl else { return refuseFullControl() }
            start(r, handler)
        case .close(let id, let force):
            guard fullControl else { return refuseFullControl() }
            guard let title = target(id) else { return }
            var request = ControlRequest(command: .close, session: id)
            request.force = force
            let reply = handler(request)
            note(reply.ok ? "Phone closed \(title)" : "Phone could not close \(title): \(reply.error ?? "")")
            if !reply.ok { send(RemoteProtocol.notice(Board.oneLine(reply.error ?? "Could not close", 160), session: id, now: Date())) }
            watchedScreens[id] = nil
            queue(state: true, screens: [])
        }
    }

    private func refuseFullControl() {
        note("Phone asked to start or close a session; Full Control is off")
        send(RemoteProtocol.notice("Turn on Full Control in Relay ▸ Settings ▸ Remote Control to start and close sessions from your phone.", now: Date()))
    }

    private func start(_ r: PhoneCommand.StartRequest, _ handler: (ControlRequest) -> ControlResponse) {
        let now = Date()
        var command = r.command
        if let agent = r.agent {
            guard AppEnvironment.shared.installedAgents.contains(where: { $0.command == agent }) else {
                send(RemoteProtocol.notice("\(agent) is not installed on this Mac", now: now))
                return
            }
            command = RemoteStart.agentCommand(agent, prompt: r.prompt)
        }
        var directory: String?
        if let dir = r.directory {
            guard let path = RemoteStart.directory(dir, home: NSHomeDirectory()) else {
                send(RemoteProtocol.notice("Use a full path (/… or ~/…)", now: now))
                return
            }
            directory = path
        }
        var request = ControlRequest(command: .new, directory: directory,
                                     title: r.title ?? r.agent.map { "\($0) (phone)" }, text: command,
                                     folder: r.folder, workingDirectory: NSHomeDirectory())
        request.focus = false
        let reply = handler(request)
        guard reply.ok, let session = reply.session else {
            note("Phone could not start a session: \(reply.error ?? "")")
            send(RemoteProtocol.notice(Board.oneLine(reply.error ?? "Could not start", 160), now: now))
            return
        }
        let what = r.agent.map { a in r.prompt.map { "\(a): “\(Board.oneLine($0, 40))”" } ?? a } ?? command ?? "a shell"
        note("Phone started \(what) in #\(session.number) \(session.title)")
        send(RemoteProtocol.started(session: session.id, title: session.title, now: now))
        watchedScreens[session.id] = now.addingTimeInterval(Self.watchLease)
        startWatcher()
        queue(state: true, screens: [session.id], force: true)
    }

    private func sendCatalog() {
        guard let handler, let p = pairing else { return }
        let folders = (handler(ControlRequest(command: .folders)).folders ?? []).map {
            MacMessage.Catalog.Folder(name: $0.name, dir: $0.directory)
        }
        let agents = AppEnvironment.shared.installedAgents.map { MacMessage.Catalog.Agent(command: $0.command, name: $0.name) }
        if let sealed = try? RemoteProtocol.sealCatalog(folders: folders, agents: agents, recents: Recents.directories,
                                                        full: fullControl, now: Date(), key: p.macKey, topic: p.macTopic) {
            post(sealed, p)
        }
    }

    /// Sends what the phone watches when it changes, until the leases run out.
    private func startWatcher() {
        guard watcher == nil else { return }
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.watchInterval)
                guard let self else { return }
                let now = Date()
                self.watchedScreens = self.watchedScreens.filter { $0.value > now }
                let list = self.watchedListUntil > now
                if self.watchedScreens.isEmpty && !list || !self.enabled { self.watcher = nil; return }
                self.queue(state: list, screens: Array(self.watchedScreens.keys))
            }
        }
    }

    /// The session the phone means, by its exact id only.
    private func target(_ id: String) -> String? {
        guard let info = handler?(ControlRequest(command: .read, session: id, lines: 1)).session, info.id == id,
              info.state != "exited" else {
            send(RemoteProtocol.notice("That session is no longer open", session: id, now: Date()))
            queue(state: true, screens: [])
            return nil
        }
        return "#\(info.number) \(info.title)"
    }

    /// The screen after a key or reply has had time to draw, then once more.
    private func refresh(_ id: String) {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            self?.queue(state: true, screens: [id])
            try? await Task.sleep(for: .milliseconds(2500))
            self?.queue(state: false, screens: [id])
        }
    }

    /// A session started waiting or finished: tell the phone, with its screen.
    func sessionNeedsAttention(_ id: String) {
        guard enabled, status == .connected else { return }
        queue(state: true, screens: [id])
    }

    // MARK: Sending

    /// Gathers updates for a moment so a burst becomes one state message.
    private func queue(state: Bool, screens: [String], force: Bool = false) {
        guard enabled, pairing != nil else { return }
        forced = forced || force
        pendingState = pendingState || state
        for id in screens where !pendingScreens.contains(id) { pendingScreens.append(id) }
        guard flush == nil else { return }
        flush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.flushNow()
        }
    }

    private func flushNow() {
        flush = nil
        guard let handler, let p = pairing else { return }
        let now = Date()
        if pendingState {
            let sessions = (handler(ControlRequest(command: .list)).sessions ?? []).map {
                RemoteProtocol.SessionSummary(id: $0.id, number: $0.number, title: $0.title, state: $0.state,
                                              agent: $0.agent, detail: $0.detail, folder: $0.folder)
            }
            // Compared without the time it was made.
            let host = Host.current().localizedName ?? "Mac"
            let fingerprint = RemoteProtocol.state(sessions, host: host, full: fullControl, now: Date(timeIntervalSince1970: 0))
            if forced || fingerprint != lastState {
                lastState = fingerprint
                send(RemoteProtocol.state(sessions, host: host, full: fullControl, now: now))
            }
        }
        for id in pendingScreens {
            let reply = handler(ControlRequest(command: .read, session: id, lines: 80))
            guard reply.ok, reply.session?.id == id, let text = reply.text,
                  forced || lastScreens[id] != text.hashValue,
                  let sealed = try? RemoteProtocol.sealScreen(session: id, text: text, now: now, key: p.macKey, topic: p.macTopic)
            else { continue }
            lastScreens[id] = text.hashValue
            post(sealed, p)
        }
        forced = false
        pendingState = false
        pendingScreens = []
    }

    private func send(_ json: Data) {
        guard let p = pairing, let sealed = try? RemoteEnvelope.seal(json, key: p.macKey, topic: p.macTopic) else { return }
        post(sealed, p)
    }

    /// In order, one at a time.
    private func post(_ envelope: String, _ p: RemotePairing) {
        let previous = sending
        let session = urlSession
        sending = Task {
            await previous?.value
            _ = try? await session.data(for: RemoteTransport.post(server: p.server, topic: p.macTopic, body: envelope))
        }
    }

    // MARK: Log

    private func note(_ text: String) {
        log.insert(Entry(at: Date(), text: text), at: 0)
        if log.count > 50 { log.removeLast(log.count - 50) }
    }

    static func keyLabel(_ key: String) -> String {
        ["enter": "Return", "return": "Return", "esc": "Esc", "escape": "Esc", "ctrl-c": "Ctrl-C", "up": "↑", "down": "↓",
         "left": "←", "right": "→", "tab": "Tab", "backspace": "Delete", "space": "Space"][key] ?? key
    }

    // MARK: Pairing code

    /// The QR code of the pairing link, drawn sharp at `size` points.
    func qrImage(size: CGFloat = 220) -> NSImage? {
        guard let link = pairing?.link else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = (size / output.extent.width).rounded(.down)
        let scaled = output.transformed(by: CGAffineTransform(scaleX: max(scale, 1), y: max(scale, 1)))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    // MARK: Keychain

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "pairing"]
    }

    private func loadPairing() -> RemotePairing? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              data.count > 32, let server = URL(string: String(decoding: data.dropFirst(32), as: UTF8.self)) else { return nil }
        return RemotePairing(secret: data.prefix(32), server: server)
    }

    private func savePairing(_ p: RemotePairing) {
        SecItemDelete(baseQuery as CFDictionary)
        var add = baseQuery
        add[kSecValueData as String] = p.secret + Data(p.server.absoluteString.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
