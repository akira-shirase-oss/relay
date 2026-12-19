import AppKit
import RelayCore

/// A self-check used during development: when `RELAY_SNAPSHOT_DIR` is set,
/// Relay runs a short scripted tour (a plain session, a pretend agent, a
/// split, the inspector, the launcher), saves a PNG of its own window at
/// each step, and quits. An app can always draw its own windows, so this
/// needs no screen-recording permission.
@MainActor
enum DebugSnapshots {
    static func runIfRequested(store: SessionStore, window: MainWindowController) {
        guard let dir = ProcessInfo.processInfo.environment["RELAY_SNAPSHOT_DIR"] else { return }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let fake = out.appendingPathComponent("bin")
        try? FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
        // A pretend agent: talks for two seconds, then waits for input.
        let script = """
        #!/bin/sh
        printf 'pretend agent: reading the repository…\\n'; sleep 1
        printf 'pretend agent: editing Sources/App.swift\\n'; sleep 1
        printf 'Approve this edit? [y/n] '; read answer
        """
        let agent = fake.appendingPathComponent("codex")
        try? script.write(to: agent, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agent.path)
        let repo = FileManager.default.currentDirectoryPath

        let steps: [(Double, () -> Void)] = [
            (3.5, { store.selected?.focusedPane?.send(command: "ls; git status --short | head -5; false") }),
            (2.0, { save(window, out, "1-shell") }),
            (0.1, {
                let folder = store.createFolder(name: "web app", directory: repo)
                let codex = store.newSession(command: "PATH=\(fake.path):$PATH codex", folder: .folder(folder.id))
                // Codex opens two sessions of its own: they nest under it.
                _ = store.handle(ControlRequest(command: .new, title: "unit tests", text: "echo running tests",
                                                focus: false, parent: codex.shortID, workingDirectory: repo))
                _ = store.handle(ControlRequest(command: .new, title: "dev server", text: "echo serving",
                                                focus: false, parent: codex.shortID, workingDirectory: repo))
                // As an agent would: `relay new --folder agents -t "dev server" -- …`
                _ = store.handle(ControlRequest(command: .new, directory: repo, title: "dev server",
                                                text: "echo serving on :3000", focus: false, folder: "agents"))
            }),
            (2.0, { save(window, out, "2-agent-working") }),
            (0.1, { store.select(index: store.sessions.count - 1) }),
            (8.0, { save(window, out, "3-agent-waiting-sidebar") }),
            (0.1, { store.select(index: 0); store.splitFocused(.horizontal) }),
            (2.5, { window.toggleInspector() }),
            (1.5, { save(window, out, "4-split-inspector") }),
            (0.1, { window.toggleOverview() }),
            (2.5, { save(window, out, "6-overview") }),
            (0.1, { window.openFullScreen(store.sessions[0].id) }),
            (1.0, { save(window, out, "7-fill-screen") }),
            (0.1, { window.openFullScreen(store.sessions[0].id) }),
            (1.0, { save(window, out, "8-restored") }),
            (0.1, { window.toggleOverview() }),
            (0.1, { if let pane = store.sessions.first(where: { $0.title == "Codex" })?.focusedPane { store.turnEnded(in: pane) } }),
            (3.0, { window.toggleReview() }),
            (1.5, { save(window, out, "10-review") }),
            (0.1, { window.toggleReview() }),
            (0.1, {
                // Agents talk: one asks the user, one messages another.
                guard let codex = store.sessions.first(where: { $0.title == "Codex" }) else { return }
                _ = store.handle(ControlRequest(command: .message, session: codex.shortID,
                                                text: "Two ways to store sessions: SQLite or JSON files. Which one?", recipients: "you"))
                _ = store.handle(ControlRequest(command: .message, session: codex.shortID,
                                                text: "please run the unit tests when you can", recipients: "unit tests", deliver: true))
                store.inspectorTab = .blocks
                store.select(index: 0)
            }),
            (1.0, { save(window, out, "11-message-for-you") }),
            (0.1, { if let codex = store.sessions.first(where: { $0.title == "Codex" }) { store.showTeam(codex) } }),
            (1.5, {
                save(window, out, "12-team-tab")
                let left = store.sessions.reduce(0) { $0 + store.userUnreadCount($1) }
                try? "unread for the user after viewing: \(left)".write(to: out.appendingPathComponent("messages.txt"), atomically: true, encoding: .utf8)
            }),
            (0.1, {
                // Drop a file with a space in its name, then an image without a file.
                let catSession = store.newSession(in: repo, command: "cat", title: "drops", folder: .none)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    let term = catSession.focusedPane?.terminal as? RelayTerminalView
                    let file = out.appendingPathComponent("my shot.png")
                    try? Data([0x89]).write(to: file)
                    term?.paste(droppedFiles: [file], image: nil, string: nil)
                    catSession.focusedPane?.press("\r")
                    let image = NSImage(size: NSSize(width: 4, height: 4))
                    image.lockFocus(); NSColor.red.set(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); image.unlockFocus()
                    term?.paste(droppedFiles: [], image: image, string: nil)
                    catSession.focusedPane?.press("\r")
                }
                // Move Codex (which opened two sessions) into the "agents" folder.
                if let codex = store.sessions.first(where: { $0.title == "Codex" }), let f = store.folder(named: "agents") {
                    store.move(codex, to: f.id)
                }
            }),
            (3.0, {
                let names = Dictionary(uniqueKeysWithValues: store.folders.map { ($0.id, $0.name) })
                let layout = store.sessions.map { "\($0.folderID.flatMap { names[$0] } ?? "-") \(String(repeating: "  ", count: store.depth(of: $0)))\($0.title)" }
                try? layout.joined(separator: "\n").write(to: out.appendingPathComponent("layout.txt"), atomically: true, encoding: .utf8)
                let drops = store.sessions.first { $0.title == "drops" }?.focusedPane?.screenText(lines: 10) ?? ""
                try? drops.write(to: out.appendingPathComponent("drops.txt"), atomically: true, encoding: .utf8)
            }),
            (0.1, { window.setCompactSidebar(true) }),
            (1.5, { save(window, out, "9-compact") }),
            (0.1, { window.setCompactSidebar(false) }),
            (0.1, { window.showPalette() }),
            (1.0, { savePalette(out, "5-launcher") }),
            (0.5, { NSApp.terminate(nil) }),
        ]
        var delay = 0.0
        for (wait, step) in steps {
            delay += wait
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { step() }
        }
    }

    private static func save(_ controller: MainWindowController, _ dir: URL, _ name: String) {
        guard let view = controller.window?.contentView?.superview ?? controller.window?.contentView else { return }
        write(view, to: dir.appendingPathComponent(name + ".png"))
        // Terminal text is drawn on the GPU, which a view snapshot cannot
        // capture, so save each visible pane's screen text as well.
        var text = controller.debugLayout + "\n"
        for (i, pane) in (controller.store.selected?.panes ?? []).enumerated() {
            let rows = pane.terminal.terminalContentSnapshot(region: .viewport)?.rows ?? []
            let lines = rows.map { $0.text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
            text += "=== pane \(i + 1) — \(pane.activity.label)\n" + lines.joined(separator: "\n")
                .trimmingCharacters(in: .newlines) + "\n\n"
        }
        try? text.write(to: dir.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
    }

    private static func savePalette(_ dir: URL, _ name: String) {
        guard let panel = NSApp.windows.first(where: { $0 is PalettePanel && $0.isVisible }),
              let view = panel.contentView else { return }
        write(view, to: dir.appendingPathComponent(name + ".png"))
    }

    private static func write(_ view: NSView, to url: URL) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
