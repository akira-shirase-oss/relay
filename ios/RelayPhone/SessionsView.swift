import RemoteKit
import SwiftUI

/// Every session on the Mac, the ones that need you first.
struct SessionsView: View {
    @Environment(RemoteClient.self) private var client
    @State private var path: [MacMessage.Session] = []
    @State private var starting = false
    @State private var settings = false

    private static let order = ["waiting": 0, "working": 1, "done": 2, "running": 3, "idle": 4, "exited": 5]

    var body: some View {
        @Bindable var client = client
        NavigationStack(path: $path) {
            List {
                if client.sessions.isEmpty {
                    emptyState
                } else {
                    ForEach(groups, id: \.0) { state, sessions in
                        Section(Theme.label(for: state)) {
                            ForEach(sessions) { s in
                                NavigationLink(value: s) { SessionRow(session: s) }
                            }
                        }
                    }
                }
            }
            .navigationTitle(client.host)
            .navigationDestination(for: MacMessage.Session.self) { SessionView(sessionID: $0.id, fallback: $0) }
            .refreshable { client.send(.hello) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { settings = true } label: { Image(systemName: "gearshape") }
                }
                ToolbarItem(placement: .principal) { StatusPill() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { starting = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Start a session")
                }
            }
            .sheet(isPresented: $starting) { StartView() }
            .sheet(isPresented: $settings) { SettingsView() }
            .onAppear { client.watch(nil) }
            .onChange(of: client.justStarted) { _, started in
                guard let started else { return }
                client.justStarted = nil
                starting = false
                path = [started]
            }
            .overlay(alignment: .bottom) { NoticeBanner() }
        }
    }

    private var groups: [(String, [MacMessage.Session])] {
        Dictionary(grouping: client.sessions, by: \.state)
            .sorted { (Self.order[$0.key] ?? 9) < (Self.order[$1.key] ?? 9) }
            .map { ($0.key, $0.value.sorted { $0.number < $1.number }) }
    }

    @ViewBuilder private var emptyState: some View {
        switch client.status {
        case .online:
            ContentUnavailableView("No sessions", systemImage: "terminal",
                                   description: Text("Tap + to start an agent or a shell on your Mac."))
        case .offline(let why):
            ContentUnavailableView("Can't reach the relay", systemImage: "wifi.exclamationmark", description: Text(why))
        default:
            ContentUnavailableView("Waiting for your Mac…", systemImage: "desktopcomputer",
                                   description: Text("Relay must be open on your Mac with Remote Control on."))
        }
    }
}

struct SessionRow: View {
    let session: MacMessage.Session
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(Theme.color(for: session.state)).frame(width: 9, height: 9).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(session.title).font(.body.weight(.medium)).lineLimit(1)
                    Spacer()
                    Text("#\(session.number)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                }
                Text([session.agent, session.detail].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let folder = session.folder {
                    Label(folder, systemImage: "folder").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct StatusPill: View {
    @Environment(RemoteClient.self) private var client
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(.quaternary, in: Capsule())
    }
    private var color: Color {
        switch client.status {
        case .online: .green
        case .connecting: .yellow
        default: .orange
        }
    }
    private var text: String {
        switch client.status {
        case .online: client.fullControl ? "Online · Full Control" : "Online"
        case .connecting: "Connecting"
        case .offline: "Offline"
        case .unpaired: "Not paired"
        }
    }
}

struct NoticeBanner: View {
    @Environment(RemoteClient.self) private var client
    var body: some View {
        if let text = client.notice {
            Text(text)
                .font(.footnote).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding()
                .onTapGesture { client.notice = nil }
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(6))
                    if client.notice == text { client.notice = nil }
                }
        }
    }
}
