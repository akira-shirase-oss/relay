import AppKit
import SwiftUI
import RelayCore

/// Relay ▸ Settings… (⌘,).
@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show(store: SessionStore) {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Relay Settings"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView(store: store))
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @Bindable var store: SessionStore
    @State private var updater = Updater.shared

    var body: some View {
        Form {
            Section {
                Picker("Agents may", selection: modeBinding) {
                    Text("Ask me as usual").tag(PermissionMode.ask)
                    Text("Work freely on routine tasks (Relay decides)").tag(PermissionMode.relayDecides)
                    Text("Do anything without asking (full autonomy)").tag(PermissionMode.fullAutonomy)
                }
                .pickerStyle(.radioGroup)
                Text(explanation).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Applies to agents started from now on in Relay sessions on this Mac. Sandboxes always run agents freely, because they cannot reach your Mac. Every decision is listed in the inspector's Approvals tab. Claude Code needs Relay's hooks (relay hooks install claude --write) for per-action decisions and the block list.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: { Text("Agent Permissions") }

            Section {
                Toggle("Restore sessions at launch", isOn: Binding(get: { store.restoreEnabled }, set: { store.restoreEnabled = $0 }))
                Toggle("Resume agent conversations", isOn: Binding(get: { store.resumeAgents }, set: { store.resumeAgents = $0 }))
                Toggle("Check for updates automatically", isOn: Binding(get: { updater.checksAutomatically }, set: { updater.checksAutomatically = $0 }))
                Toggle("GPU rendering (smoother; off saves ~20 MB)", isOn: Binding(get: { Theme.gpuRendering }, set: { Theme.gpuRendering = $0 }))
            } header: { Text("General") }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 520)
    }

    private var explanation: String {
        switch store.permissionMode {
        case .ask:
            "Agents ask before editing files or running commands, as they normally do."
        case .relayDecides:
            "Relay answers for you: reading, editing files inside the project, git (except push), tests, builds and package installs run without asking (build and test tools can run any code in your project). Dangerous actions are blocked: sudo, deleting / or your home folder, force-push, piping downloads into a shell, touching ~/.ssh, keychains or credentials. Anything else still asks you. Codex runs in its --full-auto mode."
        case .fullAutonomy:
            "Agents run with --dangerously-skip-permissions (Claude) and --dangerously-bypass-approvals-and-sandbox (Codex): they can change or delete anything your user account can, and a malicious web page or file could steer them. Relay's block list still stops the clearly dangerous actions for Claude."
        }
    }

    /// Full autonomy needs an explicit, one-time confirmation.
    private var modeBinding: Binding<PermissionMode> {
        Binding(get: { store.permissionMode }, set: { newMode in
            guard newMode == .fullAutonomy else { store.permissionMode = newMode; return }
            let alert = NSAlert()
            alert.messageText = "Let agents run without asking?"
            alert.informativeText = "Agents started in Relay on this Mac will edit files, run commands and use the network without asking you. They can change or delete anything your account can, including outside the project. Relay will still block the clearly dangerous actions for Claude and log every decision. You can switch back at any time."
            alert.alertStyle = .critical
            let understand = NSButton(checkboxWithTitle: "I understand and accept the risk", target: nil, action: nil)
            alert.accessoryView = understand
            alert.addButton(withTitle: "Allow Full Autonomy")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn, understand.state == .on {
                store.permissionMode = .fullAutonomy
            }
        })
    }
}
