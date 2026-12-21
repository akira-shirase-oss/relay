import RemoteKit
import SwiftUI

/// Start an agent (with its first prompt), a command or a shell on the Mac.
struct StartView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss

    enum Kind: String, CaseIterable { case agent = "Agent", command = "Command", shell = "Shell" }
    enum Place: Hashable { case home, folder(String), path(String), custom }

    @State private var kind = Kind.agent
    @State private var agent = ""
    @State private var place = Place.home
    @State private var customPath = "~/"
    @State private var prompt = ""
    @State private var command = ""
    @State private var title = ""
    @State private var sent = false

    var body: some View {
        NavigationStack {
            Form {
                if !client.fullControl {
                    Section {
                        Label("Turn on Full Control in Relay ▸ Settings ▸ Remote Control on your Mac to start sessions from here.",
                              systemImage: "lock.shield")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
                Picker("Start", selection: $kind) {
                    ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)

                if kind == .agent {
                    Section("Agent") {
                        if agents.isEmpty {
                            Text("Your Mac lists no agents yet").foregroundStyle(.secondary)
                        } else {
                            Picker("Agent", selection: $agent) {
                                ForEach(agents, id: \.command) { Text($0.name).tag($0.command) }
                            }
                        }
                        TextField("What should it do? (optional)", text: $prompt, axis: .vertical).lineLimit(3...10)
                    }
                }
                if kind == .command {
                    Section("Command") {
                        TextField("npm test, git pull, ./deploy.sh…", text: $command, axis: .vertical)
                            .font(.system(.body, design: .monospaced))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                Section("Where") {
                    Picker("Folder", selection: $place) {
                        Text("Home folder").tag(Place.home)
                        ForEach(client.catalog?.folders ?? [], id: \.name) { f in
                            Text(f.name).tag(Place.folder(f.name))
                        }
                        ForEach(client.catalog?.recents ?? [], id: \.self) { r in
                            Text(r.replacingOccurrences(of: "/Users/", with: "~").split(separator: "/").suffix(2).joined(separator: "/"))
                                .tag(Place.path(r))
                        }
                        Text("Other path…").tag(Place.custom)
                    }
                    if place == .custom {
                        TextField("~/code/project", text: $customPath)
                            .font(.system(.body, design: .monospaced))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                Section {
                    TextField("Title (optional)", text: $title)
                }
            }
            .navigationTitle("Start on \(client.host)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sent ? "Starting…" : "Start") { start() }.disabled(!canStart || sent)
                }
            }
            .onAppear {
                client.send(.catalog)
                if agent.isEmpty { agent = agents.first?.command ?? "" }
            }
            .onChange(of: client.catalog) { if agent.isEmpty { agent = agents.first?.command ?? "" } }
            .task(id: sent) {
                guard sent else { return }
                try? await Task.sleep(for: .seconds(12))
                sent = false // the Mac never answered; let the user try again
            }
        }
    }

    private var agents: [MacMessage.Catalog.Agent] { client.catalog?.agents ?? [] }

    private var canStart: Bool {
        guard client.fullControl else { return false }
        switch kind {
        case .agent: return !agent.isEmpty
        case .command: return !command.trimmingCharacters(in: .whitespaces).isEmpty
        case .shell: return true
        }
    }

    private func start() {
        var r = PhoneCommand.StartRequest()
        switch place {
        case .home: r.directory = "~"
        case .folder(let name): r.folder = name
        case .path(let p): r.directory = p
        case .custom: r.directory = customPath
        }
        switch kind {
        case .agent:
            r.agent = agent
            let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            r.prompt = p.isEmpty ? nil : p
        case .command: r.command = command
        case .shell: break
        }
        let t = title.trimmingCharacters(in: .whitespaces)
        r.title = t.isEmpty ? nil : t
        sent = true
        client.send(.start(r))
    }
}
