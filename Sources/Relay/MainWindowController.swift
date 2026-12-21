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
    private var sidebarItem: NSSplitViewItem!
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
            },
            onMergeWorktree: { [weak self] in self?.mergeWorktree(of: $0) },
            onDiscardWorktree: { [weak self] in self?.discardWorktree(of: $0) },
            onStartAgentIsolated: { [weak self] agent, dir in self?.startAgent(agent, in: dir, isolated: true) },
            onRunWorkflow: { [weak self] entry, dir in self?.runWorkflow(entry, from: dir) },
            onExportTranscript: { [weak self] in self?.exportTranscript() },
            onOpenReview: { [weak self] in self?.toggleReview() }))
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        self.sidebarItem = sidebarItem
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
        store.inspectorOpen = !inspectorItem.isCollapsed
        store.onShowTeam = { [weak self] _ in
            guard let self, self.inspectorItem.isCollapsed else { return }
            self.toggleInspector()
        }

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
        content.onOpenFromOverview = { [weak self] id in
            guard let self else { return }
            self.content.showsOverview = false
            self.content.showsReview = false
            self.store.select(id)
            self.content.reload()
            self.updateTitle()
        }
        store.onSelectionChange = { [weak self] in
            guard let self else { return }
            // Picking a session in the sidebar leaves the Overview.
            if self.content.showsOverview { self.content.showsOverview = false }
            if self.content.showsReview { self.content.showsReview = false }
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
        if Self.leavesTerminal(responder) { reclaimTypingFocus() }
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
            + "content width=\(Int(content.view.frame.width)) window width=\(Int(window?.frame.width ?? 0)) "
            + "fills screen=\((window as? RelayWindow)?.fillsScreen ?? false)"
    }

    // MARK: Actions

    func toggleInspector() {
        inspectorItem.animator().isCollapsed.toggle()
        store.inspectorOpen = !inspectorItem.isCollapsed
        AppDefaults.shared.set(!inspectorItem.isCollapsed, forKey: "inspectorOpen")
        refreshChanges()
    }

    /// Switches between the full sidebar and the icon-only rail.
    func setCompactSidebar(_ compact: Bool) {
        store.compactSidebar = compact
        sidebarItem.minimumThickness = compact ? 58 : 200
        sidebarItem.maximumThickness = compact ? 58 : 360
        split.splitView.setPosition(compact ? 58 : 250, ofDividerAt: 0)
    }

    func toggleSidebar() {
        split.toggleSidebar(nil)
    }

    /// Shows a session with the window filling the current screen
    /// (double-click a session; double-click again to restore the size).
    func openFullScreen(_ id: Session.ID) {
        let wasSelected = store.selectedID == id
        store.select(id)
        guard let window = window as? RelayWindow else { return }
        if wasSelected { window.toggleFillScreen() } else { window.fillScreen() }
        focusTerminal()
    }

    func showPalette() {
        palette.toggle(over: window)
    }

    func reloadContent() { content.reload() }

    var showsOverview: Bool { content.showsOverview }
    var showsReview: Bool { content.showsReview }

    /// ⌥⌘R: the Review inbox, or back to the selected session.
    func toggleReview() {
        content.showsReview.toggle()
        window?.title = content.showsReview ? "Review — Relay" : (store.selected.map { "\($0.title) — Relay" } ?? "Relay")
        if !content.showsReview { focusTerminal() }
    }

    /// ⇧⌘O: every project at a glance, or back to the selected session.
    func toggleOverview() {
        content.showsOverview.toggle()
        window?.title = content.showsOverview ? "Overview — Relay" : (store.selected.map { "\($0.title) — Relay" } ?? "Relay")
        if !content.showsOverview { focusTerminal() }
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

    /// Saves the focused pane's whole scrollback as Markdown, after a check
    /// for secrets (PRD 7) that offers to mask them.
    func exportTranscript() {
        guard let session = store.selected, let pane = session.focusedPane, let window else { return }
        let title = session.title, directory = pane.directory
        let transcript = pane.transcript()
        Task {
            var text = transcript
            let report = await Task.detached { SecretScanner.scan(transcript) }.value
            if SecretsAlert.needed(report) {
                let detail = "These look like keys or passwords on the screen or in the scrollback. Values are shown masked. "
                    + "Mask and Export keeps only the first four characters of each."
                switch SecretsAlert.ask(report, in: "this transcript", detail: detail,
                                        buttons: ["Mask and Export…", "Export Unchanged…"], defaultButton: 0) {
                case 0: text = await Task.detached { SecretScanner.mask(transcript) }.value
                case 1: break
                default: return
                }
            }
            self.saveTranscript(text, title: title, directory: directory, in: window)
        }
    }

    private func saveTranscript(_ transcript: String, title: String, directory: String?, in window: NSWindow) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Git.slug(title).isEmpty ? "transcript.md" : Git.slug(title) + ".md"
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            let header = "# \(title)\n\n" + (directory.map { "Directory: `\($0)`  \n" } ?? "")
                + "Exported: \(Date().formatted())\n\n"
            let body = "```text\n" + transcript.replacingOccurrences(of: "```", with: "ʼʼʼ") + "\n```\n"
            do { try (header + body).write(to: url, atomically: true, encoding: .utf8) } catch { self.showError("\(error)") }
        }
    }

    /// Merge an agent's worktree into the main branch, after a summary.
    func mergeWorktree(of session: Session) {
        guard let path = session.worktree else { return }
        Task {
            let git = Git()
            do {
                let info = try await git.worktreeInfo(path)
                guard self.confirm("Merge \(info.branch) into \(info.targetBranch)?",
                                   "\(info.commitsAhead) commit(s) will be merged into \(info.mainRoot). A conflicting merge is aborted and changes nothing.",
                                   button: "Merge") else { return }
                let message = try await git.mergeWorktree(info)
                self.showError(message)
            } catch {
                self.showError("\(error)")
            }
        }
    }

    /// Delete an agent's worktree and branch, after saying what is lost.
    func discardWorktree(of session: Session) {
        guard let path = session.worktree else { return }
        Task {
            let git = Git()
            do {
                let info = try await git.worktreeInfo(path)
                var lost: [String] = []
                if info.uncommittedFiles > 0 { lost.append("\(info.uncommittedFiles) uncommitted file(s)") }
                if info.commitsAhead > 0 { lost.append("\(info.commitsAhead) unmerged commit(s)") }
                let detail = "Deletes \(path) and the branch \(info.branch)."
                    + (lost.isEmpty ? " Nothing unmerged will be lost." : " This loses \(lost.joined(separator: " and ")) and cannot be undone.")
                guard self.confirm("Discard this worktree?", detail, button: "Discard", destructive: true) else { return }
                self.store.close(session)
                try await git.discardWorktree(info)
            } catch {
                self.showError("\(error)")
            }
        }
    }

    private func confirm(_ title: String, _ detail: String, button: String, destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let ok = alert.addButton(withTitle: button)
        ok.hasDestructiveAction = destructive
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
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
        // Sandboxes: agents without permission prompts, sharing a browser.
        if let dir {
            let base = Git.slug(URL(fileURLWithPath: dir).lastPathComponent).prefix(20)
            for agent in AppEnvironment.shared.installedAgents where SandboxSpec.agentCommand(agent.command) != nil {
                items.append(PaletteItem(id: "sandbox-\(agent.command)", kind: .agent, title: "Start \(agent.name) in a sandbox",
                                         subtitle: "isolated Linux + browser, on a worktree of " + ActivityTracker.shortPath(dir),
                                         symbol: "shippingbox", shortcut: nil) { [weak self] _ in
                    let name = "\(base)-\(agent.command)-\(Int(Date().timeIntervalSince1970) % 100000)"
                    self?.store.newSession(in: dir, command: "relay sandbox new \(name) --agent \(agent.command)",
                                           title: "starting sandbox \(name)")
                })
            }
        }
        items.append(PaletteItem(id: "sandbox-build", kind: .action, title: "Build sandbox image",
                                 subtitle: "one-time download: Chromium, desktop, Playwright MCP, agent CLIs (~1 GB)",
                                 symbol: "hammer", shortcut: nil) { [weak self] _ in
            self?.store.newSession(command: "relay sandbox build", title: "sandbox image build")
        })
        // Saved prompts, typed into the focused session.
        for prompt in PromptLibrary.load(from: PromptLibrary.url()) {
            items.append(PaletteItem(id: "prompt-\(prompt.name)", kind: .action, title: "Send prompt: \(prompt.name)",
                                     subtitle: String(prompt.text.prefix(80)), symbol: "text.bubble", shortcut: nil) { [weak self] _ in
                self?.store.selected?.focusedPane?.send(command: prompt.text)
                self?.focusTerminal()
            })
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

    /// True when keyboard focus went somewhere you cannot type: the sidebar
    /// list, a button, empty space, or nowhere after a view was swapped out.
    /// Text fields and terminals keep it.
    private static func leavesTerminal(_ responder: NSResponder?) -> Bool {
        guard let responder else { return true }
        if responder is NSTextInputClient || responder is NSTextField { return false }
        return true
    }

    /// Puts typing back into the selected pane on the next turn of the run
    /// loop (after the click or view swap that moved it has finished). Without
    /// this, coming back to the window, clicking the selected session in the
    /// sidebar, or a pane rebuild while away left keys going nowhere.
    private func reclaimTypingFocus(tries: Int = 40) {
        // While a button is held (a click or drag in the sidebar), wait for
        // the release: up to 40 × 50 ms, then give up.
        let delay = tries == 40 ? 0 : 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let window = self.window, window.isKeyWindow,
                  Self.leavesTerminal(window.firstResponder) else { return }
            if NSEvent.pressedMouseButtons != 0 {
                if tries > 0 { self.reclaimTypingFocus(tries: tries - 1) }
                return
            }
            self.content.focusSelectedPane()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        store.isWindowKey = true
        reclaimTypingFocus()
        if let id = store.selectedID { Notifier.shared.clear(sessionID: id) }
    }

    func windowDidResignKey(_ notification: Notification) {
        // The launcher panel takes key status but the user is still here.
        if palette.isVisible { return }
        store.isWindowKey = false
    }

    // MARK: Toolbar

    private static let inspectorToggle = NSToolbarItem.Identifier("toggleInspector")
    private static let overviewToggle = NSToolbarItem.Identifier("overview")
    private static let reviewToggle = NSToolbarItem.Identifier("review")
    private static let newSession = NSToolbarItem.Identifier("newSession")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.newSession, Self.overviewToggle, Self.reviewToggle, .flexibleSpace, Self.inspectorToggle]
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
        case Self.reviewToggle:
            item.label = "Review"
            item.toolTip = "Finished agent work to check (⌥⌘R)"
            item.image = NSImage(systemSymbolName: "tray.full", accessibilityDescription: "Review")
            item.target = self
            item.action = #selector(reviewButton)
        case Self.overviewToggle:
            item.label = "Overview"
            item.toolTip = "All projects at a glance (⇧⌘O)"
            item.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "Overview")
            item.target = self
            item.action = #selector(overviewButton)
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
    @objc private func overviewButton() { toggleOverview() }
    @objc private func reviewButton() { toggleReview() }
}
