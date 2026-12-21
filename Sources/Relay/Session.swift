import AppKit
import Observation
import RelayCore

/// A layout of panes: a single pane, or panes split side by side
/// (`.horizontal`) or stacked (`.vertical`).
indirect enum PaneNode {
    enum Axis { case horizontal, vertical }
    case pane(Pane)
    case split(Axis, [PaneNode])

    var panes: [Pane] {
        switch self {
        case .pane(let p): [p]
        case .split(_, let children): children.flatMap(\.panes)
        }
    }

    /// Inserts `new` next to the pane `target`.
    func inserting(_ new: Pane, nextTo target: Pane.ID, axis: Axis) -> PaneNode {
        switch self {
        case .pane(let p):
            return p.id == target ? .split(axis, [.pane(p), .pane(new)]) : self
        case .split(let a, var children):
            if a == axis, let i = children.firstIndex(where: { if case .pane(let p) = $0 { p.id == target } else { false } }) {
                children.insert(.pane(new), at: i + 1)
                return .split(a, children)
            }
            return .split(a, children.map { $0.inserting(new, nextTo: target, axis: axis) })
        }
    }

    /// Removes a pane; returns nil when nothing is left.
    func removing(_ target: Pane.ID) -> PaneNode? {
        switch self {
        case .pane(let p):
            return p.id == target ? nil : self
        case .split(let a, let children):
            let kept = children.compactMap { $0.removing(target) }
            if kept.isEmpty { return nil }
            if kept.count == 1 { return kept[0] }
            return .split(a, kept)
        }
    }
}

/// One entry in the sidebar: a layout of panes, usually a single shell or
/// agent.
@MainActor
@Observable
final class Session: Identifiable {
    let id = UUID()
    private(set) var root: PaneNode
    var focusedPaneID: Pane.ID
    var customTitle: String?
    /// Set when the session was opened in a new git worktree.
    var worktree: String?
    /// Set when `relay new` opened the session: the title of the session
    /// that asked (usually an agent), or "relay" when run from outside.
    var openedBy: String?
    /// The command the session was opened with (saved into workflows).
    var launchCommand: String?
    /// Opened in the background and not looked at yet.
    var isUnseen = false
    /// The session that opened this one with `relay new` (shown nested under it).
    var parentID: Session.ID?
    /// Checks after the last turn (PRD 3).
    var checksRunning = false
    var lastCheck: CheckResult?
    /// Set when another session edited the same file recently (PRD 2).
    var collisionNote: String?
    /// Hides the sessions this one opened.
    var childrenCollapsed = false
    /// The sidebar folder holding this session, if any.
    var folderID: Folder.ID?
    /// A pane shown alone, hiding the rest of the split (⇧⌘↩).
    var zoomedPaneID: Pane.ID?
    /// The SSH host when the session was opened on a remote machine.
    var remoteHost: String? { launchCommand.flatMap(SSH.host(inCommandLine:)) }
    /// The sandbox the session works in, if any.
    var sandboxName: String? { launchCommand.flatMap(Sandboxes.name(inCommandLine:)) }
    /// The session's number for the `relay` command: given when it opens and
    /// never reused or shifted (sidebar order and ⌘1…⌘9 may change).
    var number = 0
    /// A short, stable id for the `relay` command.
    var shortID: String { String(id.uuidString.prefix(8)).lowercased() }

    @ObservationIgnored var onLayoutChange: (() -> Void)?

    init(pane: Pane) {
        root = .pane(pane)
        focusedPaneID = pane.id
    }

    var panes: [Pane] { root.panes }
    var focusedPane: Pane? { panes.first { $0.id == focusedPaneID } ?? panes.first }

    /// The most important activity across panes.
    var activity: Activity {
        panes.map(\.activity).max { $0.priority < $1.priority } ?? .idle
    }

    var needsAttention: Bool { isUnseen || panes.contains(where: \.needsAttention) }

    var title: String {
        if let customTitle { return customTitle }
        if let agent = panes.lazy.compactMap(\.activity.agent).first { return agent.name }
        if let directory = focusedPane?.directory {
            return directory == NSHomeDirectory() ? "~" : URL(fileURLWithPath: directory).lastPathComponent
        }
        return "Shell"
    }

    var subtitle: String {
        switch activity {
        case .agentWaiting(_, let reason): return reason
        // Its own summary, else what it was asked to do.
        case .agentDone(_, let summary): return summary == "Turn finished" ? (focusedPane?.task.map { "Done: \($0)" } ?? "Turn finished") : summary
        // What it was asked to do, not the command that started it.
        case .agentWorking(let agent): return focusedPane?.task ?? "\(agent.name) is working"
        case .running(let command): return command
        default:
            if let openedBy, isUnseen || focusedPane?.blocks.count ?? 0 <= 1 { return "↳ from \(openedBy)" }
            let path = focusedPane?.directory.map(ActivityTracker.shortPath) ?? ""
            if path != title, !path.isEmpty { return path }
            // The title already shows the folder: show the last command.
            guard let last = focusedPane?.blocks.last, !last.command.isEmpty else { return "Shell" }
            let failed = (last.exitCode ?? 0) != 0
            return (failed ? "✗ " : "") + last.command
        }
    }

    func split(_ axis: PaneNode.Axis, with pane: Pane) {
        zoomedPaneID = nil
        root = root.inserting(pane, nextTo: focusedPaneID, axis: axis)
        focusedPaneID = pane.id
        onLayoutChange?()
    }

    /// Removes a pane. Returns false when it was the last one.
    func remove(_ pane: Pane) -> Bool {
        guard let next = root.removing(pane.id) else { return false }
        if zoomedPaneID == pane.id { zoomedPaneID = nil }
        let order = panes.map(\.id)
        root = next
        if focusedPaneID == pane.id {
            // Focus the neighbour that took its place.
            let i = order.firstIndex(of: pane.id) ?? 0
            let remaining = panes
            focusedPaneID = remaining[min(max(i - 1, 0), remaining.count - 1)].id
        }
        onLayoutChange?()
        return true
    }
}

/// All sessions and which one is shown.
@MainActor
@Observable
final class SessionStore {
    /// Kept in sidebar order: each folder's sessions, then the rest. Session
    /// numbers (⌘1…⌘9, `relay` commands) follow this order.
    private(set) var sessions: [Session] = []
    /// Sidebar folders, saved between launches.
    var folders: [Folder] = Folders.decode(AppDefaults.shared.data(forKey: "folders")) {
        didSet {
            AppDefaults.shared.set(Folders.encode(folders), forKey: "folders")
            reorder()
        }
    }

    /// Where a new session goes in the sidebar.
    enum FolderChoice: Equatable { case sameAsSelected, none, folder(Folder.ID) }
    private(set) var selectedID: Session.ID?
    /// Settings ▸ Agent Permissions.
    var permissionMode: PermissionMode = (AppDefaults.isTestRun
        ? ProcessInfo.processInfo.environment["RELAY_TEST_PERMISSION_MODE"].flatMap(PermissionMode.init(rawValue:)) : nil)
        ?? PermissionMode(rawValue: AppDefaults.shared.string(forKey: "permissionMode") ?? "") ?? .ask {
        didSet { AppDefaults.shared.set(permissionMode.rawValue, forKey: "permissionMode") }
    }
    /// Nesting depth of each session in the sidebar.
    private(set) var depths: [Session.ID: Int] = [:]
    /// View ▸ Compact Sidebar: an icon-only rail.
    var compactSidebar: Bool = AppDefaults.shared.bool(forKey: "compactSidebar") {
        didSet { AppDefaults.shared.set(compactSidebar, forKey: "compactSidebar") }
    }
    var fontSize: CGFloat = {
        let saved = AppDefaults.shared.double(forKey: "fontSize")
        return saved > 0 ? saved : Theme.defaultFontSize
    }() {
        didSet {
            AppDefaults.shared.set(fontSize, forKey: "fontSize")
            for pane in sessions.flatMap(\.panes) { pane.terminal.font = Theme.terminalFont(size: fontSize) }
        }
    }
    /// Whether Relay is the active app with its window key.
    var isWindowKey = false { didSet { updateFocus() } }

    @ObservationIgnored var onSelectionChange: (() -> Void)?
    @ObservationIgnored var onLayoutChange: ((Session) -> Void)?
    @ObservationIgnored var onEmpty: (() -> Void)?
    @ObservationIgnored var onCommandFinished: ((Pane) -> Void)?
    @ObservationIgnored var onReviewItem: ((ReviewItem) -> Void)?
    /// A session started waiting or finished (Remote Control tells the phone).
    @ObservationIgnored var onAttention: ((Session) -> Void)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var nextNumber = 0
    /// Collision guard (PRD 2).
    @ObservationIgnored var ledger = EditLedger()
    var claims = Claims()
    /// The last sessions that closed (newest last), so `relay wait` and
    /// `relay read` can still say how one ended after its shell exited.
    private(set) var closedSessions: [(info: SessionInfo, screen: String)] = []
    /// The Review inbox (PRD 1).
    var review: ReviewQueue = SessionStore.loadReview()
    @ObservationIgnored var reviewTasks: [Session.ID: Task<Void, Never>] = [:]
    typealias TurnBaseline = (startedAt: Date, snapshot: Task<(root: String, prints: [String: String])?, Never>)
    /// The working tree as each session's current turn began (TurnAttribution).
    @ObservationIgnored var turnBaselines: [Session.ID: TurnBaseline] = [:]
    /// The baseline of a finished turn whose review is still pending: a turn
    /// ending within the debounce replaces that review and covers both.
    @ObservationIgnored var reviewBaselines: [Session.ID: TurnBaseline] = [:]
    /// When each session's last turn ended (to see turns that overlapped).
    @ObservationIgnored var lastTurnEnded: [Session.ID: Date] = [:]
    @ObservationIgnored var checkTasks: [String: Task<Void, Never>] = [:]
    /// Project memory, by project root (PRD 4).
    var memories: [String: ProjectMemory] = [:]
    /// Folder boards, by folder id ("unfiled" for sessions outside folders).
    var boards: [String: Board] = [:]
    /// Sessions (short ids) with messages to type in once they wait, and
    /// those seen waiting on the last tick (delivery waits one tick more,
    /// so the screen has settled).
    @ObservationIgnored var pendingDelivery: Set<String> = []
    @ObservationIgnored var deliveryArmed: Set<String> = []
    /// The inspector's tab, and whether the inspector is open (messages for
    /// the user count as read only while the Team tab is on screen).
    var inspectorTab: InspectorView.Tab = .blocks
    var inspectorOpen = false
    /// Opens the inspector on a session's Team tab (set by the window).
    @ObservationIgnored var onShowTeam: ((Session) -> Void)?

    var selected: Session? { sessions.first { $0.id == selectedID } }

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.2
    }

    // MARK: Sessions

    @discardableResult
    func newSession(in directory: String? = nil, command: String? = nil, title: String? = nil,
                    worktree: String? = nil, openedBy: String? = nil, select shouldSelect: Bool = true,
                    folder: FolderChoice = .sameAsSelected, preamble: String? = nil) -> Session {
        let folderID: Folder.ID? = switch folder {
        case .sameAsSelected: selected?.folderID
        case .none: nil
        case .folder(let id): folders.contains { $0.id == id } ? id : nil
        }
        // A folder linked to a directory is the default place to start.
        let folderDirectory = folderID.flatMap { id in folders.first { $0.id == id }?.directory }
        let directory = directory ?? (folder == .sameAsSelected ? nil : folderDirectory)
        let pane = makePane()
        let session = Session(pane: pane)
        nextNumber += 1
        session.number = nextNumber
        session.customTitle = title
        session.worktree = worktree
        session.openedBy = openedBy
        session.isUnseen = !shouldSelect
        session.launchCommand = command
        session.folderID = folderID
        session.onLayoutChange = { [weak self, weak session] in
            guard let self, let session else { return }
            self.onLayoutChange?(session)
            self.updateFocus()
        }
        let index = selected.flatMap { s in sessions.firstIndex { $0.id == s.id } }.map { $0 + 1 } ?? sessions.count
        sessions.insert(session, at: index)
        reorder()
        pane.start(in: directory ?? selected?.focusedPane?.directory, command: command, sessionID: session.shortID,
                   preamble: preamble)
        if let directory = directory ?? selected?.focusedPane?.directory { Recents.add(directory) }
        if shouldSelect { select(session.id) } else { updateBadge() }
        return session
    }

    /// Stable-sorts sessions into sidebar order: by folder, then each
    /// session followed by the sessions it opened (in the same folder).
    func reorder() {
        let position = Dictionary(uniqueKeysWithValues: folders.enumerated().map { ($1.id, $0) })
        let byFolder = sessions.enumerated().sorted { a, b in
            let pa = a.element.folderID.flatMap { position[$0] } ?? folders.count
            let pb = b.element.folderID.flatMap { position[$0] } ?? folders.count
            return pa != pb ? pa < pb : a.offset < b.offset
        }.map(\.element)
        let lookup = Dictionary(uniqueKeysWithValues: byFolder.map { ($0.id, $0) })
        let tree = TreeOrder.order(byFolder.map(\.id)) { id in
            // Nest only within the same folder.
            guard let s = lookup[id], let p = s.parentID, lookup[p]?.folderID == s.folderID else { return nil }
            return p
        }
        let ordered = tree.compactMap { lookup[$0.id] }
        let newDepths = Dictionary(uniqueKeysWithValues: tree.map { ($0.id, $0.depth) })
        if newDepths != depths { depths = newDepths }
        if ordered.map(\.id) != sessions.map(\.id) { sessions = ordered }
    }

    func depth(of session: Session) -> Int { depths[session.id] ?? 0 }

    func children(of session: Session) -> [Session] { sessions.filter { $0.parentID == session.id } }

    /// Hidden because an ancestor's children are collapsed.
    func isHidden(_ session: Session) -> Bool {
        var current = session.parentID
        var guardCount = 0
        while let id = current, guardCount < 50, let parent = sessions.first(where: { $0.id == id }) {
            if parent.childrenCollapsed { return true }
            current = parent.parentID
            guardCount += 1
        }
        return false
    }

    // MARK: Folders

    @discardableResult
    func createFolder(name: String?, directory: String?) -> Folder {
        let folder = Folder(name: Folders.newName(requested: name, directory: directory, existing: folders),
                            directory: directory)
        folders.append(folder)
        return folder
    }

    func renameFolder(_ id: Folder.ID, to name: String) {
        let clean = Folders.cleanName(name)
        guard !clean.isEmpty, let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].name = clean
    }

    func setDirectory(_ directory: String?, for id: Folder.ID) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].directory = directory
    }

    func setExpanded(_ expanded: Bool, for id: Folder.ID) {
        guard let i = folders.firstIndex(where: { $0.id == id }), folders[i].isExpanded != expanded else { return }
        folders[i].isExpanded = expanded
    }

    /// Deletes a folder. Its sessions stay open, outside any folder.
    func deleteFolder(_ id: Folder.ID) {
        for session in sessions where session.folderID == id { session.folderID = nil }
        folders.removeAll { $0.id == id }
    }

    /// Moves a session and every session it opened (recursively), so they
    /// stay nested together.
    func move(_ session: Session, to folderID: Folder.ID?) {
        var family: [Session] = [session]
        var i = 0
        while i < family.count {
            let parent = family[i]
            for child in sessions where child.parentID == parent.id && !family.contains(where: { $0.id == child.id }) {
                family.append(child)
            }
            i += 1
        }
        for member in family { member.folderID = folderID }
        if let folderID { setExpanded(true, for: folderID) }
        reorder()
    }

    func folder(named key: String) -> Folder? { Folders.find(key, in: folders) }

    func select(_ id: Session.ID?) {
        guard selectedID != id else { return }
        selectedID = id
        selected?.isUnseen = false
        selected?.collisionNote = nil
        onSelectionChange?()
        updateFocus()
    }

    func selectOffset(_ offset: Int) {
        guard !sessions.isEmpty else { return }
        let i = sessions.firstIndex { $0.id == selectedID } ?? 0
        select(sessions[(i + offset + sessions.count) % sessions.count].id)
    }

    func select(index: Int) {
        guard sessions.indices.contains(index) else { return }
        select(sessions[index].id)
    }

    /// Selects the next session that needs the user, waiting agents first.
    func selectNextNeedingAttention() {
        let start = sessions.firstIndex { $0.id == selectedID } ?? -1
        let ordered = sessions[(start + 1)...] + sessions[...max(start, 0)]
        let target = ordered.first { if case .agentWaiting = $0.activity { true } else { false } }
            ?? ordered.first(where: \.needsAttention)
        if let target { select(target.id) }
    }

    func close(_ session: Session) {
        rememberClosed(session)
        for pane in session.panes { pane.terminate() }
        guard let i = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions.remove(at: i)
        claims.release(nil, session: session.shortID)
        ledger.forget(session: session.shortID)
        turnBaselines[session.id] = nil
        reviewBaselines[session.id] = nil
        lastTurnEnded[session.id] = nil
        reorder() // the sessions it opened move up a level
        if selectedID == session.id {
            select(sessions.isEmpty ? nil : sessions[min(i, sessions.count - 1)].id)
        }
        if sessions.isEmpty { onEmpty?() }
        updateBadge()
    }

    private func rememberClosed(_ session: Session) {
        var record = info(session)
        record.state = "exited"
        if let pane = session.focusedPane, case .exited(let code) = pane.activity, let code {
            record.lastExitCode = code
        }
        record.lastFinishedAt = Date()
        let screen = session.focusedPane?.screenText(lines: 200) ?? ""
        closedSessions.append((record, screen))
        if closedSessions.count > 20 { closedSessions.removeFirst(closedSessions.count - 20) }
    }

    /// A session that closed recently, by the same names `session(matching:)` takes.
    func closedSession(matching key: String?) -> (info: SessionInfo, screen: String)? {
        guard let key, !key.isEmpty, session(matching: key) == nil else { return nil }
        let candidates = closedSessions.map {
            SessionMatcher.Candidate(number: $0.info.number, shortID: $0.info.id, title: $0.info.title,
                                     agentNames: [$0.info.agent].compactMap { $0 })
        }
        // Newest first wins when a closed title was reused.
        if case .found(let i) = SessionMatcher.match(key, in: candidates) { return closedSessions[i] }
        if case .ambiguous(let hits) = SessionMatcher.match(key, in: candidates), let i = hits.last { return closedSessions[i] }
        return nil
    }

    func rename(_ session: Session, to title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        session.customTitle = clean.isEmpty ? nil : clean
    }

    // MARK: Panes

    func splitFocused(_ axis: PaneNode.Axis) {
        guard let session = selected else { return }
        let directory = session.focusedPane?.directory ?? session.panes.first?.directory
        let pane = makePane()
        session.split(axis, with: pane)
        pane.start(in: directory, sessionID: session.shortID)
    }

    /// Shows the focused pane alone, or brings the split back.
    func toggleZoom() {
        guard let session = selected, session.panes.count > 1 else { return }
        session.zoomedPaneID = session.zoomedPaneID == nil ? session.focusedPaneID : nil
        onLayoutChange?(session)
    }

    func closeFocusedPane() {
        guard let session = selected, let pane = session.focusedPane else { return }
        close(pane, in: session)
    }

    private func close(_ pane: Pane, in session: Session) {
        pane.terminate()
        if !session.remove(pane) { close(session) }
    }

    func focus(_ pane: Pane) {
        guard let session = sessions.first(where: { $0.panes.contains { $0.id == pane.id } }) else { return }
        if session.focusedPaneID != pane.id {
            session.focusedPaneID = pane.id
            onLayoutChange?(session)
        }
        updateFocus()
    }

    private func makePane() -> Pane {
        let pane = Pane(fontSize: fontSize)
        pane.onEffects = { [weak self, weak pane] effects in
            guard let self, let pane else { return }
            self.post(effects, from: pane)
        }
        pane.onTurnEnded = { [weak self] pane in self?.turnEnded(in: pane) }
        pane.onTurnStarted = { [weak self] pane in self?.turnStarted(in: pane) }
        pane.onCommandFinished = { [weak self] pane in
            if let directory = pane.directory { Recents.add(directory) }
            self?.onCommandFinished?(pane)
        }
        pane.onExit = { [weak self] pane in
            guard let self,
                  let session = self.sessions.first(where: { $0.panes.contains { $0.id == pane.id } }) else { return }
            self.close(pane, in: session)
        }
        return pane
    }

    // MARK: Attention

    private func post(_ effects: [ActivityEffect], from pane: Pane) {
        let session = sessions.first { $0.panes.contains { $0.id == pane.id } }
        for case .notify(let title, let body) in effects {
            Notifier.shared.post(title: title, body: body, sessionID: session?.id)
            if let session { onAttention?(session) }
        }
        updateBadge()
    }

    func updateFocus() {
        for session in sessions {
            for pane in session.panes {
                pane.isFocused = isWindowKey && session.id == selectedID && pane.id == session.focusedPaneID
            }
        }
        updateBadge()
    }

    private func tick() {
        let now = Date()
        ticks += 1
        if ticks % 60 == 0 { saveArchive() } // at most a minute lost if Relay crashes
        if ticks % 60 == 30 { refreshAllUsage() }
        for pane in sessions.flatMap(\.panes) { pane.tick(now) }
        if !pendingDelivery.isEmpty { deliverPendingMessages() }
        updateBadge()
    }

    func updateBadge() {
        let count = sessions.filter { $0.needsAttention || unreadCount($0) > 0 || userUnreadCount($0) > 0 }.count
        let label = count > 0 ? "\(count)" : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    var runningCount: Int {
        sessions.filter { if case .idle = $0.activity { false } else if case .exited = $0.activity { false } else { true } }.count
    }
}

/// Recently used directories, newest first, for the launcher.
enum Recents {
    private static let key = "recentDirectories"
    static var directories: [String] {
        (AppDefaults.shared.stringArray(forKey: key) ?? []).filter { FileManager.default.fileExists(atPath: $0) }
    }
    static func add(_ path: String) {
        guard path != NSHomeDirectory() else { return }
        // macOS paths are case-insensitive: "~/Desktop" and "~/desktop" are one folder.
        var list = directories.filter { $0.lowercased() != path.lowercased() }
        list.insert(path, at: 0)
        AppDefaults.shared.set(Array(list.prefix(12)), forKey: key)
    }
}

// MARK: - Restoring sessions between launches

extension SessionStore {
    /// `~/Library/Application Support/Relay/sessions.json`. Automated runs
    /// use `RELAY_STATE_DIR`, or save nothing.
    static let archiveURL: URL? = {
        let env = ProcessInfo.processInfo.environment
        if let dir = env["RELAY_STATE_DIR"] { return URL(fileURLWithPath: dir).appendingPathComponent("sessions.json") }
        if AppDefaults.isTestRun { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relay/sessions.json")
    }()

    /// Relay ▸ Resume Agent Conversations at Launch (on by default).
    var resumeAgents: Bool {
        get { AppDefaults.shared.object(forKey: "resumeAgents") as? Bool ?? true }
        set { AppDefaults.shared.set(newValue, forKey: "resumeAgents") }
    }

    var restoreEnabled: Bool {
        get { AppDefaults.shared.object(forKey: "restoreSessions") as? Bool ?? true }
        set {
            AppDefaults.shared.set(newValue, forKey: "restoreSessions")
            if !newValue, let url = Self.archiveURL { try? FileManager.default.removeItem(at: url) }
        }
    }

    func saveArchive() {
        guard restoreEnabled, let url = Self.archiveURL else { return }
        let snapshots = sessions.map { session in
            SessionSnapshot(title: session.customTitle, directory: session.focusedPane?.directory,
                            launchCommand: session.launchCommand, folderID: session.folderID,
                            openedBy: session.openedBy, worktree: session.worktree,
                            scrollback: session.focusedPane?.screenText(lines: SessionArchive.maximumLines, normal: true) ?? "",
                            wasSelected: session.id == selectedID)
                .withResume(session.focusedPane?.findResumeCommand())
        }
        do { try SessionArchive(sessions: snapshots).save(to: url) } catch { NSLog("Relay: could not save sessions: \(error)") }
    }

    /// Reopens the sessions saved at the last quit. Returns how many.
    @discardableResult
    func restoreArchive() -> Int {
        guard restoreEnabled, let url = Self.archiveURL, let archive = SessionArchive.load(from: url),
              !archive.sessions.isEmpty else { return 0 }
        var toSelect: Session?
        for snapshot in archive.sessions {
            let folder: FolderChoice = snapshot.folderID.map { id in folders.contains { $0.id == id } ? .folder(id) : .none } ?? .none
            let directory = snapshot.directory.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
            // An agent conversation is resumed (same context); any other
            // command is never re-run on its own.
            let resume = resumeAgents ? snapshot.resumeCommand : nil
            let session = newSession(in: directory, command: resume, title: snapshot.title, worktree: snapshot.worktree,
                                     openedBy: snapshot.openedBy, select: false, folder: folder,
                                     preamble: SessionArchive.restoredBanner(snapshot, savedAt: archive.savedAt))
            session.launchCommand = snapshot.launchCommand
            session.isUnseen = false
            if snapshot.wasSelected || toSelect == nil { toSelect = session }
        }
        if let toSelect { select(toSelect.id) }
        updateBadge()
        return archive.sessions.count
    }

    /// Types the command the selected session was first opened with.
    func runAgain(_ session: Session) {
        guard let command = session.launchCommand, let pane = session.focusedPane else { return }
        pane.send(command: command)
    }
}

// MARK: - Workflows and cleanup

extension SessionStore {
    /// Opens each step as a session. A step with `waitForPrevious` starts
    /// once the previous step's session is no longer running (checked twice
    /// a second; gives up after an hour or if that session is closed).
    func run(_ workflow: Workflow, focusFirst: Bool, openedBy: String?, folder: Folder.ID? = nil) {
        let label = "workflow \(workflow.name)" + (openedBy.map { " (\($0))" } ?? "")
        Task { @MainActor in
            var previous: Session?
            for (index, step) in workflow.steps.enumerated() {
                if step.waitForPrevious == true, let before = previous {
                    let deadline = Date().addingTimeInterval(3600)
                    // Give the previous command time to start before judging it idle.
                    try? await Task.sleep(for: .milliseconds(1500))
                    while Date() < deadline, self.sessions.contains(where: { $0.id == before.id }),
                          before.activity.stateName == "running" || before.activity.stateName == "working" {
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
                let focus = step.focus == true || (focusFirst && index == 0)
                previous = self.newSession(in: step.directory, command: step.command,
                                           title: step.title ?? "\(workflow.name) \(index + 1)",
                                           openedBy: label, select: focus,
                                           folder: folder.map { .folder($0) } ?? .none)
            }
        }
    }

    /// Closes every session that is idle or exited, except the one shown.
    /// Returns how many were closed.
    @discardableResult
    func closeFinished() -> Int {
        let done = sessions.filter { session in
            session.id != selectedID && session.panes.allSatisfy {
                if case .idle = $0.activity { true } else if case .exited = $0.activity { true } else { false }
            }
        }
        for session in done { close(session) }
        return done.count
    }
}

// MARK: - The `relay` command

extension SessionStore {
    /// A number, an id, a title or an agent name (see `SessionMatcher`).
    func session(matching key: String?) -> Session? {
        guard let key, !key.isEmpty else { return nil }
        if case .found(let i) = SessionMatcher.match(key, in: matchCandidates) { return sessions[i] }
        return nil
    }

    private var matchCandidates: [SessionMatcher.Candidate] {
        sessions.map { s in
            SessionMatcher.Candidate(number: s.number, shortID: s.shortID, title: s.title,
                                     agentNames: [s.activity.agent?.command, s.activity.agent?.name].compactMap { $0 })
        }
    }

    /// "no session X", or which sessions X could mean.
    func noSession(_ key: String?) -> ControlResponse {
        let key = key ?? ""
        if case .ambiguous(let hits) = SessionMatcher.match(key, in: matchCandidates) {
            let options = hits.map { "\(sessions[$0].number) (\(sessions[$0].shortID))" }.joined(separator: ", ")
            return .failure("\"\(key)\" matches several sessions: \(options); use a number or id")
        }
        return .failure("no session \(key) (see relay list)")
    }

    func info(_ session: Session) -> SessionInfo {
        let number = session.number
        let lastExit = session.focusedPane?.blocks.last(where: { !$0.isRunning })?.exitCode
        let result = SessionInfo(state: session.activity.stateName, number: number, id: session.shortID,
                           title: session.title, directory: session.focusedPane?.directory,
                           detail: session.collisionNote ?? session.subtitle, agent: session.activity.agent?.name,
                           lastExitCode: lastExit, openedBy: session.openedBy,
                           command: session.launchCommand ?? session.focusedPane?.blocks.first?.command,
                           folder: session.folderID.flatMap { id in folders.first { $0.id == id }?.name })
        var withRenderer = result
        withRenderer.replyCount = session.focusedPane?.replyCount
        withRenderer.lastFinishedAt = session.focusedPane?.blocks.last(where: { !$0.isRunning })?.endedAt
        withRenderer.renderer = session.focusedPane.map { $0.terminal.isUsingMetalRenderer ? "metal" : "coretext" }
        return withRenderer
    }

    func handle(_ request: ControlRequest) -> ControlResponse {
        switch request.command {
        case .list:
            return ControlResponse(sessions: sessions.map(info))

        case .new:
            // Where to start: explicit -d, else the folder's directory, else
            // the caller's current directory.
            let linked = request.folder.flatMap { self.folder(named: $0)?.directory }
            let start = request.directory ?? linked ?? request.workingDirectory
            if let dir = start {
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else {
                    return .failure("no such folder: \(dir)")
                }
            }
            let parent = session(matching: request.parent)
            let opener = parent.map { $0.activity.agent?.name ?? $0.title } ?? "relay"
            let title = request.title.map { String(UntrustedText.clean($0, multiline: false).prefix(60)) }
            var folderChoice = FolderChoice.none
            if let name = request.folder {
                let target = self.folder(named: name) ?? createFolder(name: name, directory: start)
                folderChoice = .folder(target.id)
            } else if let parent {
                folderChoice = parent.folderID.map { .folder($0) } ?? .none // next to the session that asked
            }
            let session = newSession(in: start, command: request.text, title: title,
                                     openedBy: opener, select: request.focus == true, folder: folderChoice)
            // Nest it under the session that asked, when they share a folder.
            if let parent, parent.folderID == session.folderID {
                session.parentID = parent.id
                parent.childrenCollapsed = false
                reorder()
            }
            if request.focus != true, let text = request.text {
                Notifier.shared.postQuietly(title: "\(opener) opened “\(title ?? text)”", sessionID: session.id)
            }
            return ControlResponse(session: info(session))

        case .read:
            guard let session = session(matching: request.session), let pane = session.focusedPane else {
                // Closed (its shell exited): its last screen and how it ended.
                if let closed = closedSession(matching: request.session) {
                    let lines = closed.screen.split(separator: "\n", omittingEmptySubsequences: false)
                    return ControlResponse(session: closed.info, text: lines.suffix(request.lines ?? 40).joined(separator: "\n"))
                }
                return noSession(request.session)
            }
            return ControlResponse(session: info(session), text: pane.screenText(lines: request.lines ?? 40))

        case .send:
            guard let session = session(matching: request.session), let pane = session.focusedPane else {
                return noSession(request.session)
            }
            guard let text = request.text, !text.isEmpty else { return .failure("nothing to send") }
            pane.send(command: text, pressReturn: request.noEnter != true)
            return ControlResponse(session: info(session))

        case .key:
            guard let session = session(matching: request.session), let pane = session.focusedPane else {
                return noSession(request.session)
            }
            guard let bytes = request.text.flatMap({ TerminalKey.bytes[$0] }) else { return .failure("unknown key") }
            pane.press(bytes)
            return ControlResponse(session: info(session))

        case .reply:
            guard let session = session(matching: request.session), let pane = session.focusedPane else {
                return noSession(request.session)
            }
            guard let reply = pane.lastReply else {
                return .failure("no reply recorded for session \(session.number) yet (it needs Relay's hooks: relay hooks install claude|codex --write); relay read shows the screen")
            }
            return ControlResponse(session: info(session), text: reply)

        case .focus:
            guard let session = session(matching: request.session) else {
                return noSession(request.session)
            }
            select(session.id)
            NSApp.activate()
            NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
            return ControlResponse(session: info(session))

        case .close:
            guard let session = session(matching: request.session) else {
                return noSession(request.session)
            }
            let busy = session.panes.contains { if case .idle = $0.activity { false } else if case .exited = $0.activity { false } else { true } }
            if busy && request.force != true {
                return .failure("session \(session.shortID) (\(session.title)) is still running; use --force to close it anyway")
            }
            let closed = info(session)
            close(session)
            return ControlResponse(session: closed)

        case .run:
            guard let workflow = request.workflow else { return .failure("no workflow") }
            if let problem = workflow.problems().first { return .failure("cannot run \(workflow.name): \(problem)") }
            let opener = session(matching: request.parent).map { $0.activity.agent?.name ?? $0.title }
            let folderName = request.folder ?? workflow.name
            let target = self.folder(named: folderName)
                ?? createFolder(name: folderName, directory: workflow.steps.first?.directory)
            run(workflow, focusFirst: request.focus == true, openedBy: opener, folder: target.id)
            let waits = workflow.steps.filter { $0.waitForPrevious == true }.count
            let note = waits > 0 ? " (\(waits) waiting for the step before)" : ""
            return ControlResponse(text: "started workflow \(workflow.name): \(workflow.steps.count) sessions\(note)")

        case .status:
            guard let session = session(matching: request.session), let pane = session.focusedPane else {
                return noSession(request.session)
            }
            if let message = request.message, !message.isEmpty { pane.recordReply(message) }
            for path in request.paths ?? [] { recordEdit(path: path, by: session) }
            guard pane.report(state: request.state ?? "", reason: request.text, agent: request.agent,
                              conversation: request.conversation) else {
                return .failure("unknown state \(request.state ?? "")")
            }
            updateBadge()
            return ControlResponse(session: info(session))

        case .share, .board, .message, .inbox, .peers, .context:
            return handleTeam(request)

        case .review:
            return ControlResponse(text: review.listing())

        case .usage:
            refreshAllUsage()
            return ControlResponse(text: usageListing())

        case .remember, .memory, .forget:
            return handleMemory(request)

        case .checksLast:
            guard let session = session(matching: request.session) else { return .failure("no session") }
            if session.checksRunning { return ControlResponse(text: "Checks are running.") }
            guard let check = session.lastCheck else { return ControlResponse(text: "No checks have run for this session yet.") }
            return ControlResponse(text: "\(check.passed ? "PASSED" : check.timedOut ? "TIMED OUT" : "FAILED"): \(check.name) (\(Int(check.duration)) s)\n\n" + check.output)

        case .claim:
            guard let session = session(matching: request.session), let paths = request.paths else { return .failure("no session") }
            let refused = claims.claim(paths, session: session.shortID, for: request.duration ?? Claims.defaultDuration, now: Date())
            let names = Dictionary(uniqueKeysWithValues: sessions.map { ($0.shortID, displayName($0)) })
            if refused.isEmpty { return ControlResponse(text: "claimed \(paths.map(ActivityTracker.shortPath).joined(separator: ", "))") }
            return .failure("already claimed: " + refused.map { "\(ActivityTracker.shortPath($0.path)) by \(names[$0.session] ?? $0.session)" }.joined(separator: ", "))

        case .release:
            guard let session = session(matching: request.session) else { return .failure("no session") }
            claims.release(request.paths, session: session.shortID)
            return ControlResponse(text: "released")

        case .claims:
            let names = Dictionary(uniqueKeysWithValues: sessions.map { ($0.shortID, displayName($0)) })
            let live = claims.live(now: Date())
            if live.isEmpty { return ControlResponse(text: "No claims.") }
            return ControlResponse(text: live.map { "\(ActivityTracker.shortPath($0.path))\t\(names[$0.session] ?? $0.session)\tuntil \($0.until.formatted(date: .omitted, time: .shortened))" }.joined(separator: "\n"))

        case .flags:
            // Sandboxes start agents with their own flags; this is the Mac.
            let agent = request.text ?? ""
            var flags = permissionMode.flags(for: agent)
            guard request.state == "lines" else { return ControlResponse(text: flags.joined(separator: " ")) }
            if relayPrimerEnabled, let sender = session(matching: request.session), let text = primer(for: sender),
               let file = Self.primerFile(sender.shortID) {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? Data(text.utf8).write(to: file, options: .atomic)) != nil {
                    flags += RelayPrimer.flags(for: agent, file: file, text: text)
                }
            }
            return ControlResponse(text: flags.joined(separator: "\n"))

        case .permission:
            guard let session = session(matching: request.session), let pane = session.focusedPane,
                  let tool = request.text else { return ControlResponse() }
            let input = request.message.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
            let directory = request.workingDirectory ?? pane.directory ?? NSHomeDirectory()
            var decision = PermissionPolicy.decide(tool: tool, input: input, projectDirectory: directory, mode: permissionMode)
            // Another session's claim: the user decides, in every mode, and
            // Relay says so explicitly. Staying silent let Claude's own auto or
            // accept-edits mode write a claimed file without asking anyone.
            var claimed = false
            if decision.verdict != .deny,
               let path = PermissionPolicy.editedPath(tool: tool, input: input, directory: directory),
               let claim = claims.owner(of: path, excluding: session.shortID, now: Date()) {
                let holder = sessions.first { $0.shortID == claim.session }.map(displayName) ?? claim.session
                decision = PermissionDecision(verdict: .ask, reason: "Claimed by \(holder) until \(claim.until.formatted(date: .omitted, time: .shortened))",
                                              tool: tool, summary: decision.summary)
                claimed = true
            }
            pane.recordDecision(decision)
            if decision.verdict == .deny {
                Notifier.shared.post(title: "Relay blocked \(session.title)", body: "\(decision.reason): \(decision.summary)",
                                     sessionID: session.id)
            }
            // Ask: print nothing, so the agent asks the user as usual; a claim insists.
            return ControlResponse(text: PermissionPolicy.hookAnswer(decision, insist: claimed))

        case .folders:
            return ControlResponse(folders: folders)

        case .newFolder:
            guard let name = request.folder, !Folders.cleanName(name).isEmpty else { return .failure("missing folder name") }
            if let existing = self.folder(named: name) { return ControlResponse(folders: [existing]) }
            return ControlResponse(folders: [createFolder(name: name, directory: request.directory)])

        case .removeFolder:
            guard let name = request.folder, let target = self.folder(named: name) else {
                return .failure("no folder \(request.folder ?? "")")
            }
            deleteFolder(target.id)
            return ControlResponse(folders: [target])

        case .notify:
            guard let session = session(matching: request.session), let pane = session.focusedPane else {
                return noSession(request.session)
            }
            pane.receiveNotification(request.text ?? "")
            updateBadge()
            return ControlResponse(session: info(session))
        }
    }
}

// MARK: - Team: the folder board and messages between sessions

extension SessionStore {
    static let boardsDirectory: URL? = {
        let env = ProcessInfo.processInfo.environment
        if let dir = env["RELAY_STATE_DIR"] { return URL(fileURLWithPath: dir).appendingPathComponent("boards") }
        if AppDefaults.isTestRun { return nil } // in memory only
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relay/boards")
    }()

    func boardKey(for session: Session?) -> String { session?.folderID?.uuidString ?? "unfiled" }

    func folderName(forKey key: String) -> String {
        UUID(uuidString: key).flatMap { id in folders.first { $0.id == id }?.name } ?? "Other sessions"
    }

    func board(_ key: String) -> Board {
        if let board = boards[key] { return board }
        let loaded = Self.boardsDirectory.map { Board.load(from: Board.url(for: key, in: $0)) } ?? Board()
        boards[key] = loaded
        // Messages queued for typing before a restart are still owed.
        for e in loaded.entries where e.deliver == true {
            for r in e.to where r != Board.user && !e.readBy.contains(r) { pendingDelivery.insert(r) }
        }
        return loaded
    }

    func updateBoard(_ key: String, _ change: (inout Board) -> Void) {
        var b = board(key)
        change(&b)
        boards[key] = b
        if let dir = Self.boardsDirectory { try? b.save(to: Board.url(for: key, in: dir)) }
    }

    /// "Codex #3": the agent (or title) and the sidebar number, so a reply
    /// can name the session.
    func displayName(_ session: Session) -> String {
        let number = session.number
        return "\(session.activity.agent?.name ?? session.title) #\(number)"
    }

    func unreadCount(_ session: Session) -> Int {
        (boards[boardKey(for: session)] ?? board(boardKey(for: session))).unread(for: session.shortID).count
    }

    /// Unread messages `session` sent the user.
    func userUnreadCount(_ session: Session) -> Int {
        (boards[boardKey(for: session)] ?? board(boardKey(for: session))).unreadForUser(from: session.shortID).count
    }

    /// Every board key: the unfiled board and each folder's.
    var allBoardKeys: [String] { ["unfiled"] + folders.map(\.id.uuidString) }

    /// The user read what agents in board `key` sent them (the Team tab is on screen).
    func markUserRead(_ key: String) {
        let unread = board(key).unreadForUser()
        guard !unread.isEmpty else { return }
        updateBoard(key) { $0.markRead(Set(unread.map(\.id)), by: Board.user) }
        updateBadge()
    }

    /// Selects `session` and opens the inspector on its Team tab.
    func showTeam(_ session: Session) {
        select(session.id)
        inspectorTab = .team
        onShowTeam?(session)
    }

    /// The user posting from the Team tab. A message to a session is typed
    /// into it as soon as it waits for input.
    func userPost(_ text: String, key: String, to target: Session?) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        updateBoard(target.map(boardKey) ?? key) {
            $0.post(BoardEntry(kind: target == nil ? .note : .message, from: "You", fromSession: nil,
                               to: target.map { [$0.shortID] } ?? [], text: clean, deliver: target == nil ? nil : true))
        }
        if let target { pendingDelivery.insert(target.shortID) }
        updateBadge()
    }

    /// How a reply to `entry` names its sender: the session's number, or
    /// "you" for the user; nil when the sender has closed.
    func replyName(_ entry: BoardEntry) -> String? {
        guard let id = entry.fromSession else { return Board.user }
        return sessions.first { $0.shortID == id }.map { "\($0.number)" }
    }

    /// The session `key` names exactly by number or id, in any folder.
    func sessionByNumberOrID(_ key: String) -> Session? {
        if key.count < 8, let n = Int(key), let s = sessions.first(where: { $0.number == n }) { return s }
        let lower = key.lowercased()
        if let s = sessions.first(where: { $0.shortID == lower }) { return s }
        guard lower.count >= 4, lower.allSatisfy(\.isHexDigit) else { return nil }
        let prefixed = sessions.filter { $0.shortID.hasPrefix(lower) }
        return prefixed.count == 1 ? prefixed[0] : nil
    }

    /// Resolves "codex", "2", "3fa2c1d0", "Claude Code", "dev server", "all"
    /// or "you" (comma-separated) among `scope`, never including the sender.
    /// A number or id reaches a session in any folder; "you" is the user.
    func resolveRecipients(_ spec: String, in scope: [Session], sender: Session?) -> (sessions: [Session], user: Bool) {
        var found: [Session] = []
        var user = false
        for raw in spec.split(separator: ",") {
            let key = raw.trimmingCharacters(in: .whitespaces).lowercased()
            let matches: [Session]
            if Board.namesUser(key) {
                user = true
                continue
            } else if key == "all" || key == "everyone" {
                matches = scope
            } else if let s = session(matching: key), scope.contains(where: { $0.id == s.id }) {
                matches = [s]
            } else if let s = sessionByNumberOrID(key) {
                matches = [s]
            } else {
                matches = scope.filter { s in
                    s.activity.agent?.command == key || s.activity.agent?.name.lowercased() == key
                        || s.title.lowercased() == key
                        || s.panes.contains { $0.blocks.last?.agent?.command == key }
                }
            }
            for m in matches where m.id != sender?.id && !found.contains(where: { $0.id == m.id }) { found.append(m) }
        }
        return (found, user)
    }

    /// `relay inbox --from WHO`: which messages WHO sent. "you" is the user;
    /// otherwise a session as `relay msg` names one, or the sender's name.
    func senderFilter(_ spec: String?) -> ((BoardEntry) -> Bool)? {
        guard let spec = spec?.trimmingCharacters(in: .whitespaces), !spec.isEmpty else { return nil }
        if Board.namesUser(spec) { return { $0.fromSession == nil } }
        let ids = Set(resolveRecipients(spec, in: sessions, sender: nil).sessions.map(\.shortID))
        let lower = spec.lowercased()
        return { e in e.fromSession.map(ids.contains) ?? false || e.from.lowercased().hasPrefix(lower) }
    }

    /// The pane in `session` an agent waits in, if any.
    private func waitingPane(_ session: Session) -> Pane? {
        session.panes.first {
            switch $0.activity { case .agentWaiting, .agentDone: true; default: false }
        }
    }

    /// Types queued messages into each agent that has been waiting for input
    /// since the last tick, unless its screen asks a question (a permission
    /// menu, y/n): Return would answer it. They stay queued until then.
    func deliverPendingMessages() {
        for id in pendingDelivery {
            guard let session = sessions.first(where: { $0.shortID == id }) else {
                pendingDelivery.remove(id); deliveryArmed.remove(id); continue
            }
            let key = boardKey(for: session)
            let pending = board(key).pendingDeliveries(for: id)
            guard !pending.isEmpty else { pendingDelivery.remove(id); deliveryArmed.remove(id); continue }
            guard let pane = waitingPane(session),
                  !PromptGuard.isAskingQuestion(screen: pane.screenText(lines: 40)) else {
                deliveryArmed.remove(id); continue
            }
            // Waiting on two ticks in a row: the agent has settled.
            guard deliveryArmed.contains(id) else { deliveryArmed.insert(id); continue }
            updateBoard(key) { $0.markRead(Set(pending.map(\.id)), by: id) }
            pane.send(command: Board.deliveryText(pending, replyTo: replyName))
            pendingDelivery.remove(id); deliveryArmed.remove(id)
        }
    }

    func handleTeam(_ request: ControlRequest) -> ControlResponse {
        let sender = session(matching: request.session)
        // The user's own calls (from outside Relay) may name a folder.
        let key: String
        if let sender {
            key = boardKey(for: sender)
        } else if let name = request.folder, let folder = folder(named: name) {
            key = folder.id.uuidString
        } else if request.command == .message || request.command == .inbox {
            key = "unfiled"
        } else {
            return .failure("run this inside a Relay session, or pass --folder NAME")
        }
        let scope = sessions.filter { boardKey(for: $0) == key }
        let author = sender.map(displayName) ?? "You"

        switch request.command {
        case .share:
            guard let text = request.text, !text.isEmpty else { return .failure("nothing to share") }
            updateBoard(key) { $0.post(BoardEntry(kind: .note, from: author, fromSession: sender?.shortID, text: text)) }
            return ControlResponse(text: "shared")

        case .board:
            let names = Dictionary(uniqueKeysWithValues: sessions.map { ($0.shortID, displayName($0)) })
            let text = board(key).timeline(last: request.lines ?? 30) { names[$0] ?? $0 }
            return ControlResponse(text: text.isEmpty ? "The \(folderName(forKey: key)) board is empty. Post with relay share." : text)

        case .message:
            guard let text = request.text, !text.isEmpty else { return .failure("nothing to send") }
            // From outside Relay (the user), any session can be named.
            let (recipients, toUser) = resolveRecipients(request.recipients ?? "", in: sender == nil ? sessions : scope, sender: sender)
            if toUser && sender == nil && recipients.isEmpty { return .failure("that is you: name a session to message") }
            guard !recipients.isEmpty || toUser else {
                let names = scope.filter { $0.id != sender?.id }.map(displayName).joined(separator: ", ")
                return .failure("no recipient matches \"\(request.recipients ?? "")\" in this folder"
                                + (names.isEmpty ? "" : " (try: \(names), or you for the user)")
                                + "; a session in another folder needs its number")
            }
            var sent: [String] = []
            if toUser, let sender {
                updateBoard(key) {
                    $0.post(BoardEntry(kind: .message, from: author, fromSession: sender.shortID, to: [Board.user], text: text))
                }
                // The title alone goes to the phone; the text stays on the Mac.
                Notifier.shared.post(title: "\(author): message for you", body: Board.oneLine(text, 240), sessionID: sender.id)
                onAttention?(sender)
                sent.append("you")
            }
            // Recipients may sit in other folders (named by number or id).
            var typed: [String] = [], queued: [String] = []
            for target in recipients {
                updateBoard(boardKey(for: target)) {
                    $0.post(BoardEntry(kind: .message, from: author, fromSession: sender?.shortID,
                                       to: [target.shortID], text: text, deliver: request.deliver == true ? true : nil))
                }
                sent.append(displayName(target))
                guard request.deliver == true else { continue }
                pendingDelivery.insert(target.shortID)
                // Typed now if it is already waiting with a settled, plain prompt.
                if let pane = waitingPane(target), !PromptGuard.isAskingQuestion(screen: pane.screenText(lines: 40)) {
                    deliveryArmed.insert(target.shortID)
                    deliverPendingMessages()
                    if !pendingDelivery.contains(target.shortID) { typed.append(displayName(target)); continue }
                }
                queued.append(displayName(target))
            }
            updateBadge()
            var reply = "sent to \(sent.joined(separator: ", "))"
            if !typed.isEmpty { reply += "; typed into \(typed.joined(separator: ", "))" }
            if !queued.isEmpty { reply += "; \(queued.joined(separator: ", ")) will get it typed in once it waits for input" }
            return ControlResponse(text: reply)

        case .inbox:
            let filter = senderFilter(request.from)
            guard let sender else {
                // Outside Relay: what agents sent the user, from every folder.
                var found: [(key: String, entry: BoardEntry)] = []
                for k in allBoardKeys { found += board(k).unread(for: Board.user, from: filter).map { (k, $0) } }
                found.sort { $0.entry.at < $1.entry.at }
                if request.peek != true {
                    for k in Set(found.map(\.key)) {
                        let ids = Set(found.filter { $0.key == k }.map(\.entry.id))
                        updateBoard(k) { $0.markRead(ids, by: Board.user) }
                    }
                }
                updateBadge()
                return ControlResponse(text: Board.inboxText(found.map(\.entry), replyTo: replyName), count: found.count)
            }
            let unread = board(key).unread(for: sender.shortID, from: filter)
            if request.peek != true { updateBoard(key) { $0.markRead(Set(unread.map(\.id)), by: sender.shortID) } }
            updateBadge()
            return ControlResponse(text: Board.inboxText(unread, replyTo: replyName), count: unread.count)

        case .peers:
            let lines = scope.map { s in
                let me = s.id == sender?.id ? " (you)" : ""
                return "\(displayName(s))\(me)\t\(s.activity.stateName)\t\(Board.oneLine(s.subtitle, 60))"
            }
            return ControlResponse(sessions: scope.map(info), text: "\(folderName(forKey: key)):\n" + lines.joined(separator: "\n"))

        case .context:
            guard let sender, let pane = sender.focusedPane else { return ControlResponse() }
            _ = pane.report(state: request.state ?? "", reason: request.text, agent: request.agent, conversation: request.conversation)
            let b = board(key)
            // SessionStart (no state) begins a conversation: it gets the recent
            // notes and the project memory; each prompt after that only what is new.
            let newConversation = request.state == nil
            var text = b.context(for: sender.shortID, folder: folderName(forKey: key), newConversation: newConversation)
            if newConversation, let dir = pane.directory {
                let root = projectRoot(for: dir)
                if let memory = memory(root).context(project: URL(fileURLWithPath: root).lastPathComponent) {
                    text = [memory, text].compactMap { $0 }.joined(separator: "\n\n")
                }
            }
            let given = b.pending(for: sender.shortID, newConversation: newConversation)
            let ids = Set((given.notes + given.messages).map(\.id))
            if !ids.isEmpty { updateBoard(key) { $0.markRead(ids, by: sender.shortID) } }
            updateBadge()
            return ControlResponse(text: text)

        default:
            return .failure("not a team command")
        }
    }
}

// MARK: - Review inbox

extension SessionStore {
    static var reviewURL: URL? {
        let env = ProcessInfo.processInfo.environment
        if let dir = env["RELAY_STATE_DIR"] { return URL(fileURLWithPath: dir).appendingPathComponent("review.json") }
        if AppDefaults.isTestRun { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relay/review.json")
    }

    static func loadReview() -> ReviewQueue {
        guard let url = reviewURL, let data = try? Data(contentsOf: url),
              let queue = try? JSONDecoder().decode(ReviewQueue.self, from: data) else { return ReviewQueue() }
        return queue
    }

    func saveReview() {
        guard let url = Self.reviewURL, let data = try? JSONEncoder().encode(review) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// An agent started working: note the working tree, so the turn is
    /// credited only with what changes from here.
    func turnStarted(in pane: Pane) {
        guard let session = sessions.first(where: { $0.panes.contains { $0.id == pane.id } }),
              let directory = pane.directory else { return }
        turnBaselines[session.id] = (Date(), Task.detached {
            let git = Git()
            guard let root = await git.repositoryRoot(for: directory),
                  let files = try? await git.changes(in: root).filter({ !$0.isRelayOwn }) else { return nil }
            return (root, TurnAttribution.fingerprints(root: root, files: files))
        })
    }

    /// An agent ended a turn: record what it changed (debounced 1.5 s, git
    /// off the main thread).
    func turnEnded(in pane: Pane) {
        guard let session = sessions.first(where: { $0.panes.contains { $0.id == pane.id } }),
              let directory = pane.directory else { return }
        refreshUsage(pane, session: session)
        reviewTasks[session.id]?.cancel()
        let sessionID = session.shortID, title = session.title, worktree = session.worktree
        let agent = pane.blocks.last?.agent?.name, summary = pane.lastReply
        // A turn that ended within the last one's debounce (a permission
        // prompt, the silence guess) cancels that review: start from the
        // earlier turn's snapshot so its changes are not lost.
        let id = session.id
        let current = turnBaselines.removeValue(forKey: id)
        let baseline = reviewBaselines[id] ?? current
        reviewBaselines[id] = baseline
        lastTurnEnded[id] = Date()
        reviewTasks[session.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            let git = Git()
            guard let root = await git.repositoryRoot(for: directory),
                  let current = try? await git.changes(in: root).filter({ !$0.isRelayOwn }) else { return }
            let branch = await git.branch(in: root)
            let after = await Task.detached { TurnAttribution.fingerprints(root: root, files: current) }.value
            let before = await baseline?.snapshot.value
            guard let self, !Task.isCancelled else { return }
            self.reviewBaselines[id] = nil
            // This turn's files: changed since it began, less what other
            // sessions reported editing meanwhile (Claude's edit hook, or
            // their own turns). They feed the collision guard; agents
            // without edit hooks (Codex…) are known only this way.
            let since = baseline?.startedAt ?? .distantPast
            let recent = self.ledger.recent(now: Date()).filter { $0.at >= since }
            let others = TurnAttribution.relative(recent.filter { $0.session != sessionID }.map(\.path), to: root)
            let reported = TurnAttribution.relative(recent.filter { $0.session == sessionID }.map(\.path), to: root)
            // Another agent's turn in this repository overlapped this one.
            let base = PermissionPolicy.canonical(root)
            let shared = self.sessions.contains { other in
                guard other.shortID != sessionID,
                      let dir = other.focusedPane?.directory.map(PermissionPolicy.canonical),
                      dir == base || dir.hasPrefix(base + "/") else { return false }
                return self.turnBaselines[other.id] != nil || (self.lastTurnEnded[other.id].map { $0 > since } ?? false)
            }
            let mine = TurnAttribution.changed(before: before?.root == root ? before?.prints : nil, after: after,
                                               editedByOthers: others, reportedByMe: reported, shared: shared)
            if let session = self.sessions.first(where: { $0.shortID == sessionID }) {
                for path in mine.sorted() { self.recordEdit(path: (root as NSString).appendingPathComponent(path), by: session) }
            }
            let earlier = Set(self.review.items.first { $0.isOpen && $0.sessionID == sessionID && $0.directory == root }?
                .files.map(\.path) ?? [])
            let files = TurnAttribution.reviewFiles(current: current, thisTurn: mine, earlier: earlier)
            // A turn that changed nothing (a reply, a question) leaves the item
            // and its checks as they were: running them again typed the same
            // failure back after every reply ("checks run after each turn that
            // changed files").
            if mine.isEmpty, Set(files.map(\.path)) == earlier { return }
            if let item = self.review.record(sessionID: sessionID, sessionTitle: title, agent: agent, directory: root,
                                             worktree: worktree, branch: branch, files: files, summary: summary, at: Date()) {
                self.onReviewItem?(item)
                if !mine.isEmpty { self.runChecks(root: root, item: item, sessionID: sessionID) }
            }
            self.saveReview()
        }
    }

    func session(forReview item: ReviewItem) -> Session? { sessions.first { $0.shortID == item.sessionID } }

    func resolveReview(_ item: ReviewItem, as state: ReviewItem.State) {
        review.resolve(item.id, as: state)
        saveReview()
    }

    /// Possible secrets in what Commit (git add -A) or Merge (the branch's
    /// commits) would bring in (PRD 7).
    func scanReview(_ item: ReviewItem) async throws -> SecretReport {
        if let worktree = item.worktree {
            let info = try await Git().worktreeInfo(worktree)
            return try await SecretScanner.scanBranch(info.branch, into: info.targetBranch, in: info.mainRoot)
        }
        return try await SecretScanner.scanWorkingTree(item.directory)
    }

    /// Commits the item's directory with `message` (git add -A, then commit).
    func commitReview(_ item: ReviewItem, message: String) async throws -> String {
        let git = Git()
        _ = try await git.run(["add", "-A"], in: item.directory)
        _ = try await git.run(["commit", "-m", message], in: item.directory)
        resolveReview(item, as: .committed)
        return "Committed \(item.files.count) file(s) in \(ActivityTracker.shortPath(item.directory))."
    }

    /// Sets the changes aside with git stash (recoverable), or removes a
    /// Relay worktree.
    func discardReview(_ item: ReviewItem) async throws -> String {
        let git = Git()
        if let worktree = item.worktree {
            let info = try await git.worktreeInfo(worktree)
            session(forReview: item).map { close($0) }
            try await git.discardWorktree(info)
            resolveReview(item, as: .discarded)
            return "Removed the worktree and its branch \(info.branch)."
        }
        _ = try await git.run(["stash", "push", "--include-untracked", "-m", "Relay: discarded \(item.sessionTitle) work"], in: item.directory)
        resolveReview(item, as: .discarded)
        return "Set aside with git stash (recover it with git stash pop in \(ActivityTracker.shortPath(item.directory)))."
    }

    func mergeReview(_ item: ReviewItem) async throws -> String {
        guard let worktree = item.worktree else { throw GitError(message: "Merge applies to work in a Relay worktree.") }
        let git = Git()
        let message = try await git.mergeWorktree(try await git.worktreeInfo(worktree))
        resolveReview(item, as: .merged)
        return message
    }

    func sendBack(_ item: ReviewItem, comment: String) {
        guard let pane = session(forReview: item)?.focusedPane, !comment.isEmpty else { return }
        pane.send(command: comment)
        resolveReview(item, as: .sentBack)
    }
}

// MARK: - Collision guard

extension SessionStore {
    /// Records that `session` edited `path`; warns both sides on a new overlap.
    func recordEdit(path: String, by session: Session) {
        let others = ledger.record(path: path, session: session.shortID, at: Date())
        guard !others.isEmpty else { return }
        let short = ActivityTracker.shortPath(path)
        for otherID in others {
            guard let other = sessions.first(where: { $0.shortID == otherID }) else { continue }
            let me = displayName(session), them = displayName(other)
            session.collisionNote = "⚠ \(them) also edited \(URL(fileURLWithPath: path).lastPathComponent)"
            other.collisionNote = "⚠ \(me) also edited \(URL(fileURLWithPath: path).lastPathComponent)"
            // Both agents hear about it (Claude gets it with its next prompt).
            for (target, peer) in [(session, them), (other, me)] {
                updateBoard(boardKey(for: target)) {
                    $0.post(BoardEntry(kind: .message, from: "Relay", fromSession: nil, to: [target.shortID],
                                       text: "\(peer) is also editing \(short). Coordinate before changing it further (relay msg), or reserve it with relay claim."))
                }
            }
            Notifier.shared.post(title: "Two agents edited the same file", body: "\(me) and \(them): \(short)", sessionID: session.id)
        }
        updateBadge()
    }
}

// MARK: - Checks after a turn (PRD 3)

extension SessionStore {
    /// Runs the project's checks for finished work; a newer turn cancels an
    /// older run in the same project.
    func runChecks(root: String, item: ReviewItem, sessionID: String) {
        guard let config = ChecksConfig.load(root: root),
              let session = sessions.first(where: { $0.shortID == sessionID }) else { return }
        checkTasks[root]?.cancel()
        session.checksRunning = true
        let shell = AppEnvironment.shared.shell
        checkTasks[root] = Task { [weak self, weak session] in
            let result = await CheckRunner.run(config, in: root, shell: shell)
            guard let self, !Task.isCancelled else { return }
            session?.checksRunning = false
            session?.lastCheck = result
            self.review.setChecks(item.id, passed: result.passed, output: result.output)
            self.saveReview()
            if !result.passed, let session {
                Notifier.shared.post(title: "Checks failed: \(session.title)", body: "\(result.name) \(result.timedOut ? "timed out" : "failed")",
                                     sessionID: session.id)
                // Send it back only while the agent waits for input, and never into a
                // question on screen (a permission menu, a trust prompt): Return would
                // pick its default answer. The next turn's checks run again.
                if config.sendFailuresBack == true, session.activity.isAtPrompt, let pane = session.focusedPane,
                   !PromptGuard.isAskingQuestion(screen: pane.screenText(lines: 40)) {
                    pane.send(command: result.failureNote)
                }
            }
            self.updateBadge()
        }
    }
}

// MARK: - Project memory (PRD 4)

extension SessionStore {
    static let memoryDirectory: URL? = {
        let env = ProcessInfo.processInfo.environment
        if let dir = env["RELAY_STATE_DIR"] { return URL(fileURLWithPath: dir).appendingPathComponent("memory") }
        if AppDefaults.isTestRun { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relay/memory")
    }()

    func projectRoot(for directory: String) -> String {
        PermissionPolicy.canonical(WorkflowLibrary.projectRoot(for: directory) ?? directory)
    }

    func memory(_ root: String) -> ProjectMemory {
        if let m = memories[root] { return m }
        let m = Self.memoryDirectory.map { ProjectMemory.load(from: ProjectMemory.url(project: root, in: $0)) } ?? ProjectMemory()
        memories[root] = m
        return m
    }

    func updateMemory(_ root: String, _ change: (inout ProjectMemory) -> Void) {
        var m = memory(root)
        change(&m)
        memories[root] = m
        if let dir = Self.memoryDirectory { try? m.save(to: ProjectMemory.url(project: root, in: dir)) }
    }

    /// The user adding from the Team tab.
    func userRemember(_ text: String, kind: MemoryEntry.Kind, pinned: Bool, directory: String) {
        updateMemory(projectRoot(for: directory)) {
            $0.add(text, kind: kind, pinned: pinned, author: "You", authorSession: nil, at: Date())
        }
    }

    func handleMemory(_ request: ControlRequest) -> ControlResponse {
        let sender = session(matching: request.session)
        guard let dir = sender?.focusedPane?.directory ?? request.workingDirectory else { return .failure("which project?") }
        let root = projectRoot(for: dir)
        switch request.command {
        case .remember:
            var added: MemoryEntry?
            updateMemory(root) {
                added = $0.add(request.text ?? "", kind: MemoryEntry.Kind(rawValue: request.kind ?? "") ?? .note,
                               pinned: request.pinned == true, author: sender.map(displayName) ?? "You",
                               authorSession: sender?.shortID, at: Date())
            }
            guard let added else { return .failure("nothing to remember") }
            return ControlResponse(text: "remembered (\(added.id)) for \(URL(fileURLWithPath: root).lastPathComponent)")
        case .forget:
            var removed = false
            updateMemory(root) { removed = $0.forget(request.text ?? "", bySession: sender?.shortID) }
            return removed ? ControlResponse(text: "forgotten")
                : .failure("no entry \(request.text ?? "") that this session may remove (agents can remove only their own)")
        default:
            let m = memory(root)
            if request.kind == "export" { return ControlResponse(text: m.markdown(project: URL(fileURLWithPath: root).lastPathComponent)) }
            return ControlResponse(text: m.listing())
        }
    }
}

// MARK: - Usage and limits (PRD 5)

extension SessionStore {
    /// Refreshes one pane's usage from its agent's files (off the main
    /// thread, only when the file changed) and checks for limit messages.
    func refreshUsage(_ pane: Pane, session: Session) {
        if let line = UsageReader.limitMessage(in: pane.screenText(lines: 40)), pane.limitNote != line {
            pane.limitNote = line
            Notifier.shared.post(title: "\(session.title) hit a usage limit", body: line, sessionID: session.id)
        }
        guard let conv = pane.findConversation() else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        if pane.usageFile == nil {
            pane.usageFile = conv.agent == "claude"
                ? Conversations.claudeTranscript(id: conv.id, directory: conv.directory, configDirectories: Pane.claudeConfigs)
                : Conversations.codexRollout(id: conv.id, sessionsRoot: home.appendingPathComponent(".codex/sessions"), since: conv.startedAt)
        }
        guard let file = pane.usageFile,
              let stamp = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              stamp != pane.usageFileStamp else { return }
        pane.usageFileStamp = stamp
        let agent = conv.agent
        Task.detached(priority: .utility) {
            let usage = agent == "claude" ? UsageReader.claude(transcript: file) : UsageReader.codex(rollout: file)
            await MainActor.run {
                pane.usage = usage
                if let pct = usage.limitUsedPercent, pct >= 80, pane.warnedLimitPercent < 80 || (pct >= 95 && pane.warnedLimitPercent < 95) {
                    pane.warnedLimitPercent = pct >= 95 ? 95 : 80
                    let reset = usage.limitResetsAt.map { " Resets \($0.formatted(date: .abbreviated, time: .shortened))." } ?? ""
                    Notifier.shared.post(title: "\(session.title) has used \(Int(pct))% of its limit", body: "Codex usage window." + reset,
                                         sessionID: session.id)
                }
            }
        }
    }

    func refreshAllUsage() {
        for session in sessions {
            for pane in session.panes where pane.blocks.last?.agent != nil { refreshUsage(pane, session: session) }
        }
    }

    /// Claude accounts on this Mac: ~/.claude (the default login) and any
    /// ~/.claude-* folder with its own login file.
    static func claudeAccounts() -> [(name: String, dir: URL)] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var result: [(String, URL)] = [("default (~/.claude)", home.appendingPathComponent(".claude"))]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        for name in names.sorted() where name.hasPrefix(".claude-") {
            let dir = home.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".claude.json").path) {
                result.append(("\(name.dropFirst(".claude-".count)) (~/\(name))", dir))
            }
        }
        return result
    }

    /// Ends the Claude conversation here and resumes it on another account.
    /// The default account runs without CLAUDE_CONFIG_DIR (setting it to
    /// ~/.claude would move that login's files).
    func continueOnAccount(_ session: Session, account: URL) {
        guard let pane = session.focusedPane, let conv = pane.findConversation(), conv.agent == "claude",
              let id = AgentHooks.safeConversationID(conv.id) else { return }
        let isDefault = account.lastPathComponent == ".claude"
        let command = (isDefault ? "env -u CLAUDE_CONFIG_DIR" : "CLAUDE_CONFIG_DIR=\(SSH.quote(account.path))") + " claude --resume \(id)"
        pane.send(command: "/exit")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak pane] in
            pane?.limitNote = nil
            pane?.usageFile = nil
            pane?.send(command: command)
        }
    }

    func usageListing() -> String {
        var lines: [String] = []
        for s in sessions {
            guard let pane = s.focusedPane, let u = pane.usage else { continue }
            var line = "\(s.number)\t\(s.title)\t\(u.short)"
            if let pct = u.limitUsedPercent { line += "\tlimit \(Int(pct))%" + (u.limitResetsAt.map { " (resets \($0.formatted(date: .abbreviated, time: .shortened)))" } ?? "") }
            if let note = pane.limitNote { line += "\t⚠ \(note)" }
            lines.append(line)
        }
        return lines.isEmpty ? "No agent usage recorded yet (Claude Code and Codex sessions in Relay)." : lines.joined(separator: "\n")
    }
}


// MARK: - Relay primer: agents know Relay from their first turn

extension SessionStore {
    /// Settings ▸ Agents: tell agents about Relay when they start (on by default).
    var relayPrimerEnabled: Bool {
        AppDefaults.shared.object(forKey: "relayPrimer") as? Bool ?? true
    }

    static func primerFile(_ id: String) -> URL? {
        let env = ProcessInfo.processInfo.environment
        let base = env["RELAY_STATE_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Relay")
        return base.appendingPathComponent("primers/\(id).md")
    }

    func primer(for session: Session) -> String? {
        let key = boardKey(for: session)
        let peers = sessions.filter { boardKey(for: $0) == key }.map { s -> RelayPrimer.Peer in
            let i = info(s)
            return RelayPrimer.Peer(number: i.number, name: s.title, agent: i.agent, state: s.activity.stateName)
        }
        let me = info(session)
        let folder = folderName(forKey: key)
        return RelayPrimer.text(number: me.number, name: session.title,
                                folder: key == "unfiled" ? nil : folder, peers: peers)
    }
}
