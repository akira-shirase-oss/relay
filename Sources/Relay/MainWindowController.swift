import AppKit
import SwiftUI
import RelayCore

/// The single Relay window: sidebar, terminal area, inspector.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let store: SessionStore
    let changes = ChangesModel()
    private let content: ContentViewController
    private let split = NSSplitViewController()
    private var inspectorItem: NSSplitViewItem!
    private var responderObservation: NSKeyValueObservation?
    private lazy var palette = CommandPalette { [weak self] query in self?.paletteItems(query) ?? [] }

    init(store: SessionStore) {
        self.store = store
        content = ContentViewController(store: store)
        let window = RelayWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Relay"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.background
        window.minSize = NSSize(width: 640, height: 360)
        window.tabbingMode = .disallowed
        super.init(window: window)

        let sidebar = NSHostingController(rootView: SidebarView(
            store: store,
            onNewSession: { [weak store] in store?.newSession() },
            onOpenFullScreen: { [weak self] id in self?.openFullScreen(id) },
            onOpenLauncher: { [weak self] in self?.showPalette() },
            onStartAgent: { [weak self] agent, folder in
                self?.store.newSession(in: folder.directory, command: agent.command, folder: .folder(folder.id))
            }))
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 360
        sidebarItem.canCollapse = true

        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 320

        let inspector = NSHostingController(rootView: InspectorView(store: store, changes: changes))
        inspectorItem = NSSplitViewItem(inspectorWithViewController: inspector)
        inspectorItem.minimumThickness = 240
        inspectorItem.maximumThickness = 520
        inspectorItem.isCollapsed = !AppDefaults.shared.bool(forKey: "inspectorOpen")

        split.splitViewItems = [sidebarItem, contentItem, inspectorItem]
        split.splitView.autosaveName = "RelayMainSplit"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.setFrameAutosaveName("RelayMainWindow")
        if window.frame.origin == .zero { window.center() }
        window.delegate = self

        let toolbar = NSToolbar(identifier: "RelayToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        wireStore()
        responderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            MainActor.assumeIsolated { self?.firstResponderChanged(window.firstResponder) }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func wireStore() {
        store.onSelectionChange = { [weak self] in
            guard let self else { return }
            self.content.reload()
            self.updateTitle()
            self.refreshChanges()
            if let id = self.store.selectedID { Notifier.shared.clear(sessionID: id) }
        }
        store.onLayoutChange = { [weak self] session in
            self?.content.layoutChanged(in: session)
            self?.refreshChanges()
        }
        store.onEmpty = { [weak self] in self?.window?.close() }
        store.onCommandFinished = { [weak self] pane in
            guard let self, pane.id == self.store.selected?.focusedPane?.id else { return }
            self.refreshChanges()
            self.updateTitle()
        }
    }

    private func firstResponderChanged(_ responder: NSResponder?) {
        guard let view = responder as? NSView,
              let pane = store.selected?.panes.first(where: { view === $0.terminal || view.isDescendant(of: $0.host) })
        else { return }
        if pane.id != store.selected?.focusedPaneID {
            store.focus(pane)
            content.updateDimming()
            refreshChanges()
        }
    }

    func updateTitle() {
        window?.title = store.selected.map { "\($0.title) — Relay" } ?? "Relay"
        window?.subtitle = store.selected?.focusedPane?.directory.map(ActivityTracker.shortPath) ?? ""
    }

    func refreshChanges() {
        guard !inspectorItem.isCollapsed else { return }
        changes.refresh(directory: store.selected?.focusedPane?.directory)
    }

    var debugLayout: String {
        "inspector collapsed=\(inspectorItem.isCollapsed) width=\(Int(inspectorItem.viewController.view.frame.width)) "
            + "content width=\(Int(content.view.frame.width)) window width=\(Int(window?.frame.width ?? 0))"
    }

    // MARK: Actions

    func toggleInspector() {
        inspectorItem.animator().isCollapsed.toggle()
        AppDefaults.shared.set(!inspectorItem.isCollapsed, forKey: "inspectorOpen")
        refreshChanges()
    }

    func toggleSidebar() {
        split.toggleSidebar(nil)
    }

    /// Shows a session and puts the window in full screen.
    func openFullScreen(_ id: Session.ID) {
        store.select(id)
        guard let window else { return }
        if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        focusTerminal()
    }

    func showPalette() {
        palette.toggle(over: window)
    }

    func focusTerminal() {
        content.focusSelectedPane()
    }

    func scrollToPrompt(next: Bool) {
        guard let terminal = store.selected?.focusedPane?.terminal else { return }
        let row = next ? terminal.nextSemanticPromptRow() : terminal.previousSemanticPromptRow()
        if let row { terminal.scrollTo(row: row) }
    }

    /// Starts an agent in a new session, optionally in a fresh git worktree.
    func startAgent(_ agent: Agent, in directory: String?, isolated: Bool) {
        let directory = directory ?? NSHomeDirectory()
        guard isolated else {
            store.newSession(in: directory, command: agent.command)
            return
        }
        Task {
            let git = Git()
            guard let root = await git.repositoryRoot(for: directory) else {
                self.showError("\(ActivityTracker.shortPath(directory)) is not in a git repository, so Relay cannot create a worktree.")
                return
            }
            let stamp = Date().formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
            let name = "\(agent.command)-\(stamp)"
            do {
                let path = try await git.createWorktree(repositoryRoot: root, name: name)
                self.store.newSession(in: path, command: agent.command, worktree: path)
            } catch {
                self.showError("Could not create a worktree: \(error)")
            }
        }
    }

    func runWorkflow(_ entry: WorkflowLibrary.Entry, from directory: String?) {
        do {
            let workflow = try WorkflowLibrary.read(URL(fileURLWithPath: entry.path))
            if let problem = workflow.problems().first { return showError("Cannot run \(entry.name): \(problem).") }
            let base = WorkflowLibrary.base(for: entry, runFrom: directory ?? NSHomeDirectory())
            store.run(workflow.resolved(base: base), focusFirst: true, openedBy: nil)
        } catch {
            showError("\(error)")
        }
    }

    private func showError(_ text: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Relay"
        alert.informativeText = text
        alert.beginSheetModal(for: window)
    }

    // MARK: Launcher items

    private func paletteItems(_ query: String) -> [PaletteItem] {
        let dir = store.selected?.focusedPane?.directory
        let here = dir.map { "in " + ActivityTracker.shortPath($0) } ?? ""
        var items: [PaletteItem] = []

        for agent in AppEnvironment.shared.installedAgents {
            items.append(PaletteItem(id: "agent-\(agent.command)", kind: .agent, title: "Start \(agent.name)",
                                     subtitle: here, symbol: "terminal", shortcut: nil) { [weak self] isolated in
                self?.startAgent(agent, in: dir, isolated: isolated)
            })
        }
        // Saved workflows for this project, then personal ones.
        let root = dir.flatMap(WorkflowLibrary.projectRoot(for:))
        for entry in WorkflowLibrary.entries(projectRoot: root) {
            let steps = entry.stepCount == 1 ? "1 session" : "\(entry.stepCount) sessions"
            let detail = entry.problem.map { "⚠ \($0)" } ?? [steps, entry.scope.rawValue, entry.description]
                .compactMap { $0 }.joined(separator: " · ")
            items.append(PaletteItem(id: "workflow-\(entry.path)", kind: .session, title: "Run workflow: \(entry.name)",
                                     subtitle: detail, symbol: "square.stack.3d.up", shortcut: nil) { [weak self] _ in
                self?.runWorkflow(entry, from: dir)
            })
        }
        items.append(PaletteItem(id: "new", kind: .session, title: "New session", subtitle: here,
                                 symbol: "plus.square", shortcut: "⌘T") { [weak self] _ in
            self?.store.newSession()
        })
        for recent in Recents.directories where recent != dir {
            items.append(PaletteItem(id: "recent-\(recent)", kind: .session,
                                     title: "Open \(URL(fileURLWithPath: recent).lastPathComponent)",
                                     subtitle: ActivityTracker.shortPath(recent), symbol: "folder",
                                     shortcut: nil) { [weak self] _ in
                self?.store.newSession(in: recent)
            })
        }
        // Remote machines from ~/.ssh/config: a shell there, or an agent.
        for host in SSH.configuredHosts() {
            items.append(PaletteItem(id: "ssh-\(host)", kind: .session, title: "SSH: \(host)",
                                     subtitle: "Open a shell on \(host)", symbol: "globe", shortcut: nil) { [weak self] _ in
                self?.store.newSession(command: SSH.command(host: host, remote: nil), title: host)
            })
            for agent in AppEnvironment.shared.installedAgents.prefix(2) {
                items.append(PaletteItem(id: "ssh-\(host)-\(agent.command)", kind: .agent,
                                         title: "Start \(agent.name) on \(host)", subtitle: "over SSH",
                                         symbol: "globe", shortcut: nil) { [weak self] _ in
                    self?.store.newSession(command: SSH.command(host: host, remote: agent.command))
                })
            }
        }
        let actions: [(String, String, String?, () -> Void)] = [
            ("Jump to session that needs you", "bell", "⌘J", { [weak self] in self?.store.selectNextNeedingAttention() }),
            ("Split right", "rectangle.split.2x1", "⌘D", { [weak self] in self?.store.splitFocused(.horizontal) }),
            ("Split down", "rectangle.split.1x2", "⇧⌘D", { [weak self] in self?.store.splitFocused(.vertical) }),
            ("Toggle inspector", "sidebar.right", "⌘I", { [weak self] in self?.toggleInspector() }),
            ("Zoom pane", "arrow.up.left.and.arrow.down.right", "⇧⌘↩", { [weak self] in self?.store.toggleZoom() }),
            ("Close finished sessions", "xmark.bin", nil, { [weak self] in self?.store.closeFinished() }),
            ("Close pane", "xmark", "⌘W", { [weak self] in self?.store.closeFocusedPane() }),
        ]
        for (title, symbol, shortcut, run) in actions {
            items.append(PaletteItem(id: "action-\(title)", kind: .action, title: title, subtitle: "",
                                     symbol: symbol, shortcut: shortcut) { _ in run() })
        }

        var filtered = items.filter { fuzzyMatches(query, $0.title + " " + $0.subtitle) }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            filtered.append(PaletteItem(id: "run", kind: .run, title: "Run “\(trimmed)”",
                                        subtitle: "in a new session " + here, symbol: "chevron.right",
                                        shortcut: nil) { [weak self] _ in
                self?.store.newSession(in: dir, command: trimmed)
            })
        }
        return filtered
    }

    // MARK: Window

    func windowDidBecomeKey(_ notification: Notification) {
        store.isWindowKey = true
        if let id = store.selectedID { Notifier.shared.clear(sessionID: id) }
    }

    func windowDidResignKey(_ notification: Notification) {
        // The launcher panel takes key status but the user is still here.
        if palette.isVisible { return }
        store.isWindowKey = false
    }

    // MARK: Toolbar

    private static let inspectorToggle = NSToolbarItem.Identifier("toggleInspector")
    private static let newSession = NSToolbarItem.Identifier("newSession")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.newSession, .flexibleSpace, Self.inspectorToggle]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.isBordered = true
        switch id {
        case Self.inspectorToggle:
            item.label = "Inspector"
            item.toolTip = "Show blocks and changes (⌘I)"
            item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Inspector")
            item.target = self
            item.action = #selector(inspectorButton)
        case Self.newSession:
            item.label = "New Session"
            item.toolTip = "New session (⌘T)"
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New session")
            item.target = self
            item.action = #selector(newSessionButton)
        default:
            return nil
        }
        return item
    }

    @objc private func inspectorButton() { toggleInspector() }
    @objc private func newSessionButton() { store.newSession() }
}
