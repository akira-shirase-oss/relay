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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 720),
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
    @State private var primer = AppDefaults.shared.object(forKey: "relayPrimer") as? Bool ?? true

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
                Toggle("Teach agents Relay when they start", isOn: $primer)
                    .onChange(of: primer) { _, v in AppDefaults.shared.set(v, forKey: "relayPrimer") }
                Text("Claude Code and Codex started in a Relay session are told, in a short note, which session and folder they are in, who else is working there, and to use relay new / ask / msg / claim / remember instead of background processes. You never have to explain Relay to them.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            } header: { Text("Agents") }

            NotificationSection()

            PhoneSection()

            RemoteSection()

            Section {
                Toggle("Restore sessions at launch", isOn: Binding(get: { store.restoreEnabled }, set: { store.restoreEnabled = $0 }))
                Toggle("Resume agent conversations", isOn: Binding(get: { store.resumeAgents }, set: { store.resumeAgents = $0 }))
                Toggle("Check for updates automatically", isOn: Binding(get: { updater.checksAutomatically }, set: { updater.checksAutomatically = $0 }))
                Toggle("GPU rendering (smoother; off saves ~20 MB)", isOn: Binding(get: { Theme.gpuRendering }, set: { Theme.gpuRendering = $0 }))
            } header: { Text("General") }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 720)
    }

    private var explanation: String {
        switch store.permissionMode {
        case .ask:
            "Agents ask before editing files or running commands, as they normally do."
        case .relayDecides:
            "Relay answers for you: reading, editing files inside the project, git (except push), tests, builds and package installs run without asking (build and test tools can run any code in your project). Dangerous actions are blocked: sudo, deleting / or your home folder, force-push, piping downloads into a shell, touching ~/.ssh, keychains or credentials. Anything else still asks you. Codex runs sandboxed to the project and asks when it needs more (--sandbox workspace-write --ask-for-approval on-request)."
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

/// Settings ▸ Phone notifications (ntfy), off until set up.
private struct PhoneSection: View {
    @State private var enabled = PhoneSender.shared.enabled
    @State private var topic = PhoneSender.shared.topic ?? ""
    @State private var away = PhoneSender.shared.onlyWhenAway
    @State private var quiet = PhoneSender.shared.quietHours != nil
    @State private var quietStart = PhoneSender.shared.quietHours?.start ?? 22
    @State private var quietEnd = PhoneSender.shared.quietHours?.end ?? 7
    @State private var status = ""

    var body: some View {
        Section {
            Toggle("Send to my phone", isOn: $enabled)
                .onChange(of: enabled) { _, v in PhoneSender.shared.enabled = v }
            TextField("ntfy topic URL", text: $topic, prompt: Text("https://ntfy.sh/your-long-random-topic"))
                .onSubmit(saveTopic)
                .onChange(of: topic) { _, _ in saveTopic() }
            Toggle("Only when I'm away (Mac idle 5+ minutes)", isOn: $away)
                .onChange(of: away) { _, v in PhoneSender.shared.onlyWhenAway = v }
            HStack {
                Toggle("Quiet hours", isOn: $quiet)
                Picker("", selection: $quietStart) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }
                    .labelsHidden().frame(width: 90).disabled(!quiet)
                Text("to")
                Picker("", selection: $quietEnd) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }
                    .labelsHidden().frame(width: 90).disabled(!quiet)
            }
            .onChange(of: quiet) { _, _ in saveQuiet() }
            .onChange(of: quietStart) { _, _ in saveQuiet() }
            .onChange(of: quietEnd) { _, _ in saveQuiet() }
            HStack {
                Button("Send Test") { PhoneSender.shared.sendTest { status = $0 } }
                    .disabled(PhoneNotifications.validTopic(topic) == nil)
                Text(status).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text("Install the ntfy app on your phone and subscribe to a long, random topic: anyone who knows it can read the messages. Relay sends only a short title and the session name, never code or output. The topic is kept in your Keychain.")
                .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        } header: { Text("Phone Notifications") }
    }

    private func saveTopic() {
        let valid = PhoneNotifications.validTopic(topic)
        PhoneSender.shared.topic = valid == nil ? nil : topic.trimmingCharacters(in: .whitespaces)
        status = topic.isEmpty || valid != nil ? "" : "Use an https URL (or http to this Mac)."
    }

    private func saveQuiet() {
        PhoneSender.shared.quietHours = quiet ? QuietHours(start: quietStart, end: quietEnd) : nil
    }
}

/// Settings ▸ Remote Control: drive sessions from the phone, from anywhere.
private struct RemoteSection: View {
    @State private var link = RemoteLink.shared
    @State private var enabled = RemoteLink.shared.enabled
    @State private var fullControl = RemoteLink.shared.fullControl
    @State private var showCode = false
    @State private var server = RemoteLink.shared.pairing?.server.absoluteString ?? RemotePairing.defaultServer.absoluteString
    @State private var serverError = ""

    var body: some View {
        Section {
            Toggle("Control Relay from my phone", isOn: $enabled)
                .onChange(of: enabled) { _, v in RemoteLink.shared.enabled = v }
            if enabled, let pairing = link.pairing {
                HStack {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(statusText).font(.system(size: 12))
                    Spacer()
                    Text("Code \(pairing.fingerprint)").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                }
                HStack {
                    Button(showCode ? "Hide Pairing Code" : "Pair a Phone…") { showCode.toggle() }
                    Button("Unpair All Phones") { RemoteLink.shared.replacePairing(server: pairing.server); showCode = false }
                        .help("Makes a new key: phones paired before can no longer connect.")
                }
                if showCode, let image = link.qrImage() {
                    HStack(alignment: .top, spacing: 14) {
                        Image(nsImage: image).interpolation(.none).resizable().frame(width: 180, height: 180)
                            .padding(8).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Scan with your phone's camera, then add the page to your Home Screen.")
                                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                            Text("Anyone with this code can type in your sessions. Don't share or photograph it.")
                                .font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            Button("Copy Link") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(pairing.link.absoluteString, forType: .string)
                            }
                        }
                    }
                }
                HStack {
                    TextField("Message server", text: $server, prompt: Text(RemotePairing.defaultServer.absoluteString))
                        .onSubmit(applyServer)
                    Button("Use") { applyServer() }
                        .disabled(server.trimmingCharacters(in: .whitespaces) == pairing.server.absoluteString)
                }
                if !serverError.isEmpty { Text(serverError).font(.system(size: 11)).foregroundStyle(.orange) }
                Toggle("Full Control: start and close sessions from the phone", isOn: $fullControl)
                    .onChange(of: fullControl) { _, v in RemoteLink.shared.fullControl = v }
                if fullControl {
                    Text("The paired phone can start any agent or shell command in any folder on this Mac. Use the Relay iPhone app with Face ID on, and Unpair All Phones if you lose the phone.")
                        .font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if !link.log.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(link.log.prefix(8)) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(entry.at.formatted(date: .omitted, time: .shortened)).foregroundStyle(.tertiary)
                                    .frame(width: 64, alignment: .leading)
                                Text(entry.text).lineLimit(1).truncationMode(.tail)
                            }
                            .font(.system(size: 11))
                        }
                    }
                }
            }
            Text("Your phone lists your sessions, shows their screens, presses keys (approve a prompt with 1 or Return) and types replies, from anywhere. Messages go through the message server end-to-end encrypted: it sees only random topic names and scrambled data. Your Mac opens no port. Every action from the phone is listed here. ntfy.sh limits free use (a live screen updates slowly); for heavy use, enter your own ntfy server or a Firebase Realtime Database address (https://<name>.firebaseio.com, set up as in docs/firebase).")
                .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        } header: { Text("Remote Control") }
    }

    private var statusColor: Color {
        switch link.status {
        case .connected: .green
        case .connecting: .yellow
        case .failed: .orange
        case .off: .gray
        }
    }

    private var statusText: String {
        switch link.status {
        case .connected:
            if let seen = link.lastSeen { "Connected · phone active \(seen.formatted(.relative(presentation: .named)))" }
            else { "Connected · waiting for your phone" }
        case .connecting: "Connecting…"
        case .failed(let why): "Reconnecting (\(why))"
        case .off: "Off"
        }
    }

    private func applyServer() {
        guard let url = RemotePairing.validServer(server) else {
            serverError = "Use an https address (or http to this Mac)."
            return
        }
        serverError = ""
        server = url.absoluteString
        // The phone's link names the server: pair again.
        RemoteLink.shared.replacePairing(server: url)
        showCode = true
    }
}

/// Settings ▸ Notifications: is Relay allowed to show them, and a test.
private struct NotificationSection: View {
    @State private var status = "Checking…"

    var body: some View {
        Section {
            HStack {
                Text("Permission")
                Spacer()
                Text(status).foregroundStyle(status == "Allowed" ? .green : .orange)
            }
            HStack {
                Button("Send Test Notification") {
                    Notifier.shared.sendTest()
                    Task { try? await Task.sleep(for: .seconds(1)); status = await Notifier.shared.permissionStatus() }
                }
                Button("Open Notification Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
            }
            Text("Relay notifies you when an agent needs you or finishes while you are in another session or app (not for the session you are looking at). Focus modes can hide them.")
                .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        } header: { Text("Notifications") }
        .task { status = await Notifier.shared.permissionStatus() }
    }
}
