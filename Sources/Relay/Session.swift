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

    var needsAttention: Bool { panes.contains(where: \.needsAttention) }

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
        case .running(let command): return command
        default:
            let path = focusedPane?.directory.map(ActivityTracker.shortPath) ?? ""
            if path != title, !path.isEmpty { return path }
            // The title already shows the folder: show the last command.
            guard let last = focusedPane?.blocks.last, !last.command.isEmpty else { return "Shell" }
            let failed = (last.exitCode ?? 0) != 0
            return (failed ? "✗ " : "") + last.command
        }
    }

    func split(_ axis: PaneNode.Axis, with pane: Pane) {
        root = root.inserting(pane, nextTo: focusedPaneID, axis: axis)
        focusedPaneID = pane.id
        onLayoutChange?()
    }

    /// Removes a pane. Returns false when it was the last one.
    func remove(_ pane: Pane) -> Bool {
        guard let next = root.removing(pane.id) else { return false }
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
    private(set) var sessions: [Session] = []
    private(set) var selectedID: Session.ID?
    var fontSize: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: "fontSize")
        return saved > 0 ? saved : Theme.defaultFontSize
    }() {
        didSet {
            UserDefaults.standard.set(fontSize, forKey: "fontSize")
            for pane in sessions.flatMap(\.panes) { pane.terminal.font = Theme.terminalFont(size: fontSize) }
        }
    }
    /// Whether Relay is the active app with its window key.
    var isWindowKey = false { didSet { updateFocus() } }

    @ObservationIgnored var onSelectionChange: (() -> Void)?
    @ObservationIgnored var onLayoutChange: ((Session) -> Void)?
    @ObservationIgnored var onEmpty: (() -> Void)?
    @ObservationIgnored var onCommandFinished: ((Pane) -> Void)?
    @ObservationIgnored private var timer: Timer?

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
                    worktree: String? = nil) -> Session {
        let pane = makePane()
        let session = Session(pane: pane)
        session.customTitle = title
        session.worktree = worktree
        session.onLayoutChange = { [weak self, weak session] in
            guard let self, let session else { return }
            self.onLayoutChange?(session)
            self.updateFocus()
        }
        let index = selected.flatMap { s in sessions.firstIndex { $0.id == s.id } }.map { $0 + 1 } ?? sessions.count
        sessions.insert(session, at: index)
        pane.start(in: directory ?? selected?.focusedPane?.directory, command: command)
        if let directory = directory ?? selected?.focusedPane?.directory { Recents.add(directory) }
        select(session.id)
        return session
    }

    func select(_ id: Session.ID?) {
        guard selectedID != id else { return }
        selectedID = id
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
        for pane in session.panes { pane.terminate() }
        guard let i = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions.remove(at: i)
        if selectedID == session.id {
            select(sessions.isEmpty ? nil : sessions[min(i, sessions.count - 1)].id)
        }
        if sessions.isEmpty { onEmpty?() }
        updateBadge()
    }

    func rename(_ session: Session, to title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        session.customTitle = clean.isEmpty ? nil : clean
    }

    // MARK: Panes

    func splitFocused(_ axis: PaneNode.Axis) {
        guard let session = selected else { return }
        let pane = makePane()
        session.split(axis, with: pane)
        pane.start(in: session.focusedPane?.directory ?? session.panes.first?.directory)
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
        for pane in sessions.flatMap(\.panes) { pane.tick(now) }
        updateBadge()
    }

    private func updateBadge() {
        let count = sessions.filter(\.needsAttention).count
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
        (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { FileManager.default.fileExists(atPath: $0) }
    }
    static func add(_ path: String) {
        guard path != NSHomeDirectory() else { return }
        var list = directories.filter { $0 != path }
        list.insert(path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(12)), forKey: key)
    }
}
