import AppKit
@preconcurrency import UserNotifications
import RelayCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let store = SessionStore()
    private var windowController: MainWindowController!
    private var controlServer: ControlServer?
    private var hotKey: GlobalHotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Diagnostics: ask for notification permission, record the answer,
        // post one test notification, quit (no sessions, nothing else).
        if let probe = ProcessInfo.processInfo.environment["RELAY_NOTIFY_PROBE"] {
            let center = UNUserNotificationCenter.current()
            center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                center.getNotificationSettings { settings in
                    let line = "granted=\(granted) error=\(String(describing: error)) status=\(settings.authorizationStatus.rawValue) alert=\(settings.alertSetting.rawValue)\n"
                    try? line.write(toFile: probe, atomically: true, encoding: .utf8)
                    let content = UNMutableNotificationContent()
                    content.title = "Relay notification check"
                    content.body = "If you can see this, Relay's notifications work."
                    center.add(UNNotificationRequest(identifier: "relay-probe", content: content, trigger: nil)) { addError in
                        try? (line + "add error=\(String(describing: addError))\n").write(toFile: probe, atomically: true, encoding: .utf8)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
                    }
                }
            }
            return
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.mainMenu = buildMenu()
        AppEnvironment.shared.discoverLoginPath()
        Updater.shared.schedule()
        Updater.shared.autoInstallForTesting(store: store)
        Notifier.shared.setUp()
        Notifier.shared.sessionTitle = { [weak self] id in
            id.flatMap { id in self?.store.sessions.first { $0.id == id }?.title }
        }
        Notifier.shared.onOpenSession = { [weak self] id in
            self?.store.select(id)
            self?.windowController.window?.makeKeyAndOrderFront(nil)
        }

        let server = ControlServer(path: ControlSocket.path()) { [weak self] request in
            self?.store.handle(request) ?? .failure("Relay is shutting down")
        }
        do { try server.start(); controlServer = server } catch { NSLog("Relay: relay command disabled: \(error)") }
        // Remote Control (off until turned on in Settings): the phone's
        // commands take the same path as the relay command's.
        store.onAttention = { session in RemoteLink.shared.sessionNeedsAttention(session.shortID) }
        RemoteLink.shared.start { [weak self] request in
            self?.store.handle(request) ?? .failure("Relay is shutting down")
        }

        windowController = MainWindowController(store: store)
        hotKey = GlobalHotKey { [weak self] in
            guard let self else { return }
            if NSApp.isActive, self.windowController.window?.isKeyWindow == true {
                NSApp.hide(nil)
            } else {
                NSApp.activate()
                self.windowController.window?.makeKeyAndOrderFront(nil)
                self.windowController.focusTerminal()
            }
        }
        windowController.showWindow(nil)
        // An optional directory argument opens the first session there.
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        let restored = args.isEmpty ? store.restoreArchive() : 0
        if restored == 0 { store.newSession(in: args.first.map { ($0 as NSString).expandingTildeInPath }) }
        NSApp.activate()
        DebugSnapshots.runIfRequested(store: store, window: windowController)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // The user already confirmed the restart in the update dialog.
        if Updater.shared.isRestartingForUpdate { return .terminateNow }
        let running = store.runningCount
        guard running > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = running == 1 ? "A session is still running." : "\(running) sessions are still running."
        alert.informativeText = "Quitting stops every program running in Relay."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        controlServer?.stop()
        store.saveArchive()
        for session in store.sessions { for pane in session.panes { pane.terminate() } }
    }

    // MARK: Menu actions

    @objc func newSession(_ sender: Any?) { store.newSession() }
    @objc func showLauncher(_ sender: Any?) { windowController.showPalette() }
    @objc func splitRight(_ sender: Any?) { store.splitFocused(.horizontal) }
    @objc func splitDown(_ sender: Any?) { store.splitFocused(.vertical) }
    @objc func closePane(_ sender: Any?) {
        if let key = NSApp.keyWindow, key !== windowController.window { key.performClose(sender); return }
        store.closeFocusedPane()
    }
    @objc func closeSession(_ sender: Any?) { if let s = store.selected { store.close(s) } }
    @objc func zoomPane(_ sender: Any?) { store.toggleZoom() }
    @objc func runAgain(_ sender: Any?) { if let s = store.selected { store.runAgain(s) } }
    @objc func exportTranscript(_ sender: Any?) { windowController.exportTranscript() }
    @objc func toggleGPU(_ sender: Any?) {
        Theme.gpuRendering.toggle()
        windowController.reloadContent()
    }
    @objc func toggleRestore(_ sender: Any?) { store.restoreEnabled.toggle() }
    @objc func toggleResume(_ sender: Any?) { store.resumeAgents.toggle() }
    @objc func checkForUpdates(_ sender: Any?) { Updater.shared.check(userInitiated: true) }
    @objc func showSettings(_ sender: Any?) { SettingsWindow.shared.show(store: store) }
    @objc func toggleAutoUpdates(_ sender: Any?) { Updater.shared.checksAutomatically.toggle() }
    @objc func closeFinishedSessions(_ sender: Any?) { store.closeFinished() }
    @objc func toggleInspector(_ sender: Any?) { windowController.toggleInspector() }
    @objc func toggleOverview(_ sender: Any?) { windowController.toggleOverview() }
    @objc func toggleReview(_ sender: Any?) { windowController.toggleReview() }
    @objc func toggleCompact(_ sender: Any?) { windowController.setCompactSidebar(!store.compactSidebar) }
    @objc func toggleRelaySidebar(_ sender: Any?) { windowController.toggleSidebar() }
    @objc func biggerFont(_ sender: Any?) { store.fontSize = min(store.fontSize + 1, Theme.maximumFontSize) }
    @objc func smallerFont(_ sender: Any?) { store.fontSize = max(store.fontSize - 1, Theme.minimumFontSize) }
    @objc func resetFont(_ sender: Any?) { store.fontSize = Theme.defaultFontSize }
    @objc func nextSession(_ sender: Any?) { store.selectOffset(1) }
    @objc func previousSession(_ sender: Any?) { store.selectOffset(-1) }
    @objc func jumpToAttention(_ sender: Any?) { store.selectNextNeedingAttention() }
    @objc func selectSessionByNumber(_ sender: NSMenuItem) { store.select(index: sender.tag) }
    @objc func previousPrompt(_ sender: Any?) { windowController.scrollToPrompt(next: false) }
    @objc func nextPrompt(_ sender: Any?) { windowController.scrollToPrompt(next: true) }
    @objc func clearScrollback(_ sender: Any?) {
        guard let pane = store.selected?.focusedPane else { return }
        pane.terminal.clearScrollback()
        pane.send(command: "clear")
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleCompact(_:)):
            item.state = store.compactSidebar ? .on : .off
            return true
        case #selector(toggleReview(_:)):
            item.state = windowController.showsReview ? .on : .off
            item.title = store.review.open.isEmpty ? "Review Inbox" : "Review Inbox (\(store.review.open.count))"
            return true
        case #selector(toggleOverview(_:)):
            item.state = windowController.showsOverview ? .on : .off
            return true
        case #selector(toggleGPU(_:)):
            item.state = Theme.gpuRendering ? .on : .off
            item.toolTip = "Smoother drawing of heavy output; off saves about 20–30 MB"
            return true
        case #selector(toggleAutoUpdates(_:)):
            item.state = Updater.shared.checksAutomatically ? .on : .off
            return true
        case #selector(toggleResume(_:)):
            item.state = store.resumeAgents ? .on : .off
            return store.restoreEnabled
        case #selector(toggleRestore(_:)):
            item.state = store.restoreEnabled ? .on : .off
            return true
        case #selector(runAgain(_:)):
            if let command = store.selected?.launchCommand {
                item.title = "Run Again: " + (command.count > 30 ? String(command.prefix(29)) + "…" : command)
                return true
            }
            item.title = "Run Again"
            return false
        case #selector(zoomPane(_:)):
            item.title = store.selected?.zoomedPaneID == nil ? "Zoom Pane" : "Show All Panes"
            return (store.selected?.panes.count ?? 0) > 1
        case #selector(closeSession(_:)), #selector(splitRight(_:)), #selector(splitDown(_:)),
             #selector(previousPrompt(_:)), #selector(nextPrompt(_:)), #selector(clearScrollback(_:)):
            return store.selected != nil
        case #selector(nextSession(_:)), #selector(previousSession(_:)):
            return store.sessions.count > 1
        case #selector(selectSessionByNumber(_:)):
            return item.tag < store.sessions.count
        case #selector(jumpToAttention(_:)):
            return store.sessions.contains { $0.needsAttention || $0.activity.priority == 4 }
        default:
            return true
        }
    }

    // MARK: Menu

    private func buildMenu() -> NSMenu {
        let main = NSMenu()

        let app = submenu(main, "Relay")
        app.addItem(withTitle: "About Relay", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        app.addItem(withTitle: "Check for Updates Automatically", action: #selector(toggleAutoUpdates(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Restore Sessions at Launch", action: #selector(toggleRestore(_:)), keyEquivalent: "")
        app.addItem(withTitle: "Resume Agent Conversations", action: #selector(toggleResume(_:)), keyEquivalent: "")
        app.addItem(.separator())
        let services = NSMenu()
        app.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Relay", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        item(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Relay", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let shell = submenu(main, "Shell")
        item(shell, "New Session", #selector(newSession(_:)), "t")
        item(shell, "Start Agent or Run…", #selector(showLauncher(_:)), "k")
        shell.addItem(.separator())
        item(shell, "Split Right", #selector(splitRight(_:)), "d")
        item(shell, "Split Down", #selector(splitDown(_:)), "d", [.command, .shift])
        item(shell, "Zoom Pane", #selector(zoomPane(_:)), "\r", [.command, .shift])
        item(shell, "Run Again", #selector(runAgain(_:)), "r", [.command, .shift])
        item(shell, "Export Transcript…", #selector(exportTranscript(_:)), "e", [.command, .shift])
        shell.addItem(.separator())
        item(shell, "Close Pane", #selector(closePane(_:)), "w")
        item(shell, "Close Session", #selector(closeSession(_:)), "w", [.command, .shift])
        item(shell, "Close Finished Sessions", #selector(closeFinishedSessions(_:)), "")

        let edit = submenu(main, "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let find = edit.addItem(withTitle: "Find…", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "f")
        find.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        edit.addItem(.separator())
        item(edit, "Clear Scrollback", #selector(clearScrollback(_:)), "k", [.command, .shift])

        let view = submenu(main, "View")
        item(view, "Toggle Sidebar", #selector(toggleRelaySidebar(_:)), "s", [.command, .control])
        item(view, "Overview", #selector(toggleOverview(_:)), "o", [.command, .shift])
        item(view, "Review Inbox", #selector(toggleReview(_:)), "r", [.command, .option])
        item(view, "Compact Sidebar", #selector(toggleCompact(_:)), "s", [.command, .option])
        item(view, "Toggle Inspector", #selector(toggleInspector(_:)), "i")
        view.addItem(.separator())
        item(view, "Bigger", #selector(biggerFont(_:)), "=")
        item(view, "Bigger", #selector(biggerFont(_:)), "+").isHidden = true
        item(view, "Smaller", #selector(smallerFont(_:)), "-")
        item(view, "Actual Size", #selector(resetFont(_:)), "0")
        item(view, "GPU Rendering", #selector(toggleGPU(_:)), "")
        view.addItem(.separator())
        item(view, "Previous Prompt", #selector(previousPrompt(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!))
        item(view, "Next Prompt", #selector(nextPrompt(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!))
        view.addItem(.separator())
        item(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let window = submenu(main, "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        item(window, "Jump to Session That Needs You", #selector(jumpToAttention(_:)), "j")
        item(window, "Next Session", #selector(nextSession(_:)), "]", [.command, .shift])
        item(window, "Previous Session", #selector(previousSession(_:)), "[", [.command, .shift])
        for i in 0..<9 {
            item(window, "Session \(i + 1)", #selector(selectSessionByNumber(_:)), "\(i + 1)").tag = i
        }
        NSApp.windowsMenu = window
        return main
    }

    private func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        return menu
    }

    @discardableResult
    private func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String,
                      _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
