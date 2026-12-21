import Foundation
import Observation
import RemoteKit
import Security

/// The phone's end of Remote Control: listens on the Mac's topic, sends
/// sealed commands on the phone's topic. Same format as the web page.
@MainActor
@Observable
final class RemoteClient {
    enum Status: Equatable { case unpaired, connecting, online, offline(String) }

    private(set) var pairing: RemotePairing?
    private(set) var status: Status = .unpaired
    private(set) var host = "Mac"
    private(set) var sessions: [MacMessage.Session] = []
    private(set) var fullControl = false
    private(set) var screens: [String: String] = [:]
    private(set) var screenTimes: [String: Date] = [:]
    private(set) var replies: [String: String] = [:]
    private(set) var catalog: MacMessage.Catalog?
    private(set) var lastStateAt: Date?
    /// The latest notice from the Mac, shown as a banner.
    var notice: String?
    /// A session the phone just started: the app opens it.
    var justStarted: MacMessage.Session?

    @ObservationIgnored private var testStarted = false
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var renewer: Task<Void, Never>?
    @ObservationIgnored private var lastEventID: String?
    @ObservationIgnored private var watching: String??
    /// False for a Mac on Relay 0.8 or older: it has no watch, so the phone
    /// asks for the watched screen itself.
    @ObservationIgnored private var macCanWatch = true
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private let urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 100 // ntfy keeps a subscription alive every 45 s
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

    init() {
        #if DEBUG
        // Simulator end-to-end runs: SIMCTL_CHILD_RELAY_TEST_LINK=<pairing link>.
        if let link = ProcessInfo.processInfo.environment["RELAY_TEST_LINK"], RemotePairing.parse(link) != nil {
            Keychain.save(link)
        }
        #endif
        pairing = Keychain.load().flatMap(RemotePairing.parse)
        if pairing != nil { status = .connecting }
    }

    // MARK: Pairing

    @discardableResult
    func pair(with text: String) -> Bool {
        guard let p = RemotePairing.parse(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        Keychain.save(p.link.absoluteString)
        pairing = p
        sessions = []; screens = [:]; replies = [:]; catalog = nil; lastEventID = nil
        connect()
        return true
    }

    func unpair() {
        listener?.cancel(); renewer?.cancel()
        Keychain.delete()
        pairing = nil
        status = .unpaired
        sessions = []; screens = [:]; replies = [:]; catalog = nil
    }

    // MARK: Connection

    /// (Re)connects and asks for the current state. Call when the app comes forward.
    func connect() {
        guard let p = pairing else { return }
        listener?.cancel()
        listener = Task { [weak self] in await self?.listen(p) }
        send(.hello)
        if let watching { watch(watching) }
    }

    func disconnect() {
        listener?.cancel(); listener = nil
        renewer?.cancel(); renewer = nil
    }

    private func listen(_ p: RemotePairing) async {
        var delay: Double = 1
        while !Task.isCancelled {
            if status != .online { status = .connecting }
            do {
                // Firebase keeps what nobody read: start from an empty inbox
                // (older screens are stale), then ask for the current state.
                if lastEventID == nil, let clear = RemoteTransport.clear(server: p.server, topic: p.macTopic) {
                    _ = try? await urlSession.data(for: clear)
                }
                // ntfy: only what is new; older screens are stale.
                let request = RemoteTransport.stream(server: p.server, topic: p.macTopic, since: lastEventID, freshSeconds: 20)
                let (bytes, response) = try await urlSession.bytes(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { throw RemoteError(code == 429 ? "the ntfy server is limiting messages" : "server answered \(code)") }
                delay = 1
                var reader = RemoteTransport.Reader(kind: RemoteTransport.kind(of: p.server), since: lastEventID)
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    let wasOpen = reader.opened
                    let events = reader.feed(line)
                    if reader.opened, !wasOpen, lastStateAt == nil { status = .connecting; send(.hello) }
                    for event in events { receive(event, p) }
                    if reader.cancelled { throw RemoteError("the database closed the connection") }
                }
            } catch {
                if Task.isCancelled { return }
                status = .offline((error as? RemoteError)?.description ?? error.localizedDescription)
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 30)
        }
    }

    private func receive(_ event: RemoteTransport.Event, _ p: RemotePairing) {
        let message = event.message
        lastEventID = event.id
        if let delete = RemoteTransport.delete(server: p.server, topic: p.macTopic, id: event.id) {
            let session = urlSession
            Task { _ = try? await session.data(for: delete) }
        }
        guard let json = RemoteEnvelope.open(message, key: p.macKey, topic: p.macTopic),
              let msg = MacMessage.decode(json) else { return }
        switch msg {
        case .state(let s):
            guard Date().timeIntervalSince(s.sentAt) < 600 else { return }
            host = s.host; sessions = s.sessions; fullControl = s.fullControl
            if macCanWatch != s.canWatch, case .some(let session) = watching {
                macCanWatch = s.canWatch
                watch(session)
            }
            macCanWatch = s.canWatch
            lastStateAt = Date(); status = .online
            #if DEBUG
            // Simulator end-to-end runs: start this command once, as the Start screen would.
            if let cmd = ProcessInfo.processInfo.environment["RELAY_TEST_START_COMMAND"], !testStarted {
                testStarted = true
                send(.start(.init(directory: "~", command: cmd, title: "phone test")))
            }
            #endif
        case .screen(let id, let text):
            screens[id] = text; screenTimes[id] = Date()
            if status != .online { status = .online }
        case .notice(let text, _):
            notice = text
        case .catalog(let c):
            catalog = c; fullControl = c.full
        case .started(let id, let title):
            justStarted = sessions.first { $0.id == id }
                ?? MacMessage.Session(id: id, number: 0, title: title, state: "running")
        case .reply(let id, let text):
            replies[id] = text
        }
    }

    // MARK: Commands

    func send(_ command: PhoneCommand) {
        guard let p = pairing, let sealed = try? RemoteEnvelope.seal(command.json(), key: p.phoneKey, topic: p.phoneTopic) else { return }
        let previous = sending
        let session = urlSession
        sending = Task { [weak self] in
            await previous?.value
            let request = RemoteTransport.post(server: p.server, topic: p.phoneTopic, body: sealed)
            do {
                let (_, response) = try await session.data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 429 {
                    self?.notice = "The ntfy server is limiting messages. Wait a little, or use your own ntfy server."
                }
            } catch {
                self?.status = .offline(error.localizedDescription)
            }
        }
    }

    /// Keeps the Mac sending this session's screen (nil: the list) while
    /// the phone shows it. The Mac's lease is 45 s; renew every 30 s.
    /// On an older Mac (no watch) it asks for the screen every 10 s instead,
    /// which stays within ntfy.sh's sustained limit.
    func watch(_ session: String?) {
        watching = .some(session)
        // Ask for the screen at once: every Mac version answers this.
        if let session { send(.screen(session: session)) }
        let canWatch = macCanWatch
        if canWatch { send(.watch(session: session)) }
        renewer?.cancel()
        renewer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(canWatch ? 30 : 10))
                guard !Task.isCancelled else { return }
                if canWatch {
                    self?.send(.watch(session: session))
                } else if let session {
                    self?.send(.screen(session: session))
                } else {
                    self?.send(.hello)
                }
            }
        }
    }

    func stopWatching() {
        watching = nil
        renewer?.cancel(); renewer = nil
    }
}

enum Keychain {
    private static var base: [String: Any] { [kSecClass as String: kSecClassGenericPassword,
                                              kSecAttrService as String: "relay-remote", kSecAttrAccount as String: "pairing"] }

    static func load() -> String? {
        var q = base
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ link: String) {
        delete()
        var q = base
        q[kSecValueData as String] = Data(link.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete() { SecItemDelete(base as CFDictionary) }
}
