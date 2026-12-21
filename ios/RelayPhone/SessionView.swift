import RemoteKit
import SwiftUI

/// One session: its live screen, the keys a prompt needs, and a reply box.
struct SessionView: View {
    let sessionID: String
    let fallback: MacMessage.Session
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var reply = ""
    @State private var showReply = false
    @State private var confirmClose = false
    @FocusState private var typing: Bool

    private var session: MacMessage.Session { client.sessions.first { $0.id == sessionID } ?? fallback }
    private static let keys: [(String, String)] = [("1", "1"), ("2", "2"), ("3", "3"), ("⏎", "enter"), ("Esc", "esc"),
                                                    ("↑", "up"), ("↓", "down"), ("y", "y"), ("n", "n"), ("Tab", "tab"),
                                                    ("^C", "ctrl-c")]

    var body: some View {
        VStack(spacing: 0) {
            screen
            Divider()
            keyBar
            replyBar
        }
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { client.send(.reply(session: sessionID)); showReply = true } label: {
                        Label("Agent's last reply", systemImage: "text.bubble")
                    }
                    Button { client.send(.screen(session: sessionID)) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    if client.fullControl {
                        Button(role: .destructive) { confirmClose = true } label: { Label("Close session", systemImage: "xmark") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .confirmationDialog("Close \(session.title)?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Close", role: .destructive) { client.send(.close(session: sessionID, force: true)); dismiss() }
        } message: {
            Text("Anything still running in it is stopped.")
        }
        .sheet(isPresented: $showReply) {
            NavigationStack {
                ScrollView {
                    Text(client.replies[sessionID] ?? "Asking your Mac…")
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .navigationTitle("Last reply").navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear { client.watch(sessionID) }
        .onDisappear { client.watch(nil) }
        .overlay(alignment: .top) { NoticeBanner() }
    }

    private var screen: some View {
        ScrollViewReader { proxy in
            ScrollView([.vertical]) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.color(for: session.state)).frame(width: 7, height: 7)
                        Text(Theme.label(for: session.state))
                        if let agent = session.agent { Text("· \(agent)") }
                        Spacer()
                        if let at = client.screenTimes[sessionID] {
                            Text(at, style: .relative).monospacedDigit()
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
                    Text(client.screens[sessionID] ?? "Loading the screen…")
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(12)
            }
            .background(Color(.secondarySystemBackground))
            .onChange(of: client.screens[sessionID]) { proxy.scrollTo("end", anchor: .bottom) }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var keyBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.keys, id: \.1) { label, key in
                    Button(label) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        client.send(.key(session: sessionID, key: key))
                    }
                    .font(.system(.callout, design: .monospaced).weight(.medium))
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }

    private var replyBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(session.state == "waiting" ? "Reply…" : "Type a command or prompt…", text: $reply, axis: .vertical)
                .lineLimit(1...5)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($typing)
                .padding(10)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
            Button {
                client.send(.text(session: sessionID, text: reply, enter: true))
                reply = ""
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
            }
            .disabled(reply.isEmpty)
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
    }
}
