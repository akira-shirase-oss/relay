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
        GeometryReader { geo in
            let text = client.screens[sessionID] ?? "Loading the screen…"
            let size = Self.fittingFontSize(for: text, width: geo.size.width - 24)
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading, spacing: 0) {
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
                            .frame(width: geo.size.width - 24)
                            // Terminal lines never wrap: wrapping breaks boxes and
                            // tables. The text shrinks to fit the terminal's width,
                            // and scrolls sideways below the smallest size.
                            Text(text)
                                .font(.system(size: size, design: .monospaced))
                                .lineLimit(nil)
                                .fixedSize(horizontal: true, vertical: true)
                                .textSelection(.enabled)
                        }
                        .padding(12)
                        .frame(minWidth: geo.size.width, alignment: .leading)
                        // Outside the margin: scrolling to it keeps the margin in view.
                        Color.clear.frame(width: 1, height: 1).id("end")
                    }
                }
                .background(Color(.secondarySystemBackground))
                .onChange(of: client.screens[sessionID]) { proxy.scrollTo("end", anchor: .bottomLeading) }
                .onAppear { proxy.scrollTo("end", anchor: .bottomLeading) }
            }
        }
    }

    /// The largest size (7 to 11.5 pt) at which the screen's widest line fits.
    static func fittingFontSize(for text: String, width: CGFloat) -> CGFloat {
        let columns = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.reversed().drop { $0 == " " }.count }
            .max() ?? 0
        guard columns > 0, width > 0 else { return 11.5 }
        let advance = ("M" as NSString).size(withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 1, weight: .regular)]).width
        let fit = width / CGFloat(columns) / advance
        return min(11.5, max(7, (fit * 2).rounded(.down) / 2))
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
            TextField(session.state == "waiting" || session.state == "done" ? "Reply…" : "Type a command or prompt…", text: $reply, axis: .vertical)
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
