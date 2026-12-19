import SwiftUI
import RelayCore

/// Every project at a glance: one row per folder, one card per session with
/// its status, agent, elapsed time, unread messages and its last lines of
/// output. Refreshes once a second and reads only a few lines per card, so
/// watching ten agents costs next to nothing; terminals are hidden (Core
/// Text, no GPU buffers) while it is shown.
struct OverviewView: View {
    @Bindable var store: SessionStore
    var open: (Session.ID) -> Void

    private struct Group: Identifiable {
        let id: String
        let name: String
        let directory: String?
        let sessions: [Session]
    }

    private var groups: [Group] {
        var result = store.folders.map { f in
            Group(id: f.id.uuidString, name: f.name, directory: f.directory,
                  sessions: store.sessions.filter { $0.folderID == f.id })
        }.filter { !$0.sessions.isEmpty }
        let loose = store.sessions.filter { $0.folderID == nil }
        if !loose.isEmpty {
            result.append(Group(id: "other", name: store.folders.isEmpty ? "Sessions" : "Other sessions",
                                directory: nil, sessions: loose))
        }
        return result
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    summary
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            groupHeader(group)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 420), spacing: 12)], spacing: 12) {
                                ForEach(group.sessions) { session in
                                    SessionCard(session: session, store: store, now: context.date)
                                        .onTapGesture { open(session.id) }
                                }
                            }
                        }
                    }
                    if store.sessions.isEmpty {
                        Text("No sessions. Press ⌘T or ⌘K to start one.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
                .padding(20)
            }
        }
        .background(Color(nsColor: Theme.background))
    }

    private var summary: some View {
        let states = store.sessions.map(\.activity.stateName)
        let count = { (s: String) in states.filter { $0 == s }.count }
        return HStack(spacing: 18) {
            Text("Overview").font(.system(size: 20, weight: .semibold))
            Spacer()
            stat(count("waiting"), count("waiting") == 1 ? "needs you" : "need you", Activity.agentWaiting(AgentCatalog.known[0], reason: "").tint)
            stat(count("working"), "working", Activity.agentWorking(AgentCatalog.known[0]).tint)
            stat(count("running"), "running", Activity.running(command: "").tint)
            stat(count("idle") + count("exited"), "idle", .secondary)
        }
    }

    private func stat(_ n: Int, _ label: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Text("\(n)").font(.system(size: 15, weight: .semibold, design: .monospaced)).foregroundStyle(n > 0 ? color : .secondary)
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private func groupHeader(_ group: Group) -> some View {
        HStack(spacing: 7) {
            Image(systemName: group.id == "other" ? "rectangle.stack" : "folder.fill")
                .foregroundStyle(.secondary).font(.system(size: 12))
            Text(group.name).font(.system(size: 14, weight: .semibold))
            if let dir = group.directory {
                Text(ActivityTracker.shortPath(dir)).font(.system(size: 11)).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer()
            let waiting = group.sessions.filter { $0.activity.stateName == "waiting" }.count
            if waiting > 0 {
                Text("\(waiting) need\(waiting == 1 ? "s" : "") you")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Activity.agentWaiting(AgentCatalog.known[0], reason: "").tint)
            }
        }
    }
}

private struct SessionCard: View {
    let session: Session
    let store: SessionStore
    let now: Date
    @State private var hovering = false

    var body: some View {
        let activity = session.activity
        let waiting = activity.stateName == "waiting"
        let unread = store.unreadCount(session)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: activity.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(activity.tint)
                Text(session.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if session.remoteHost != nil { Image(systemName: "globe").font(.system(size: 10)).foregroundStyle(.secondary) }
                if session.worktree != nil { Image(systemName: "arrow.triangle.branch").font(.system(size: 10)).foregroundStyle(.secondary) }
                Spacer(minLength: 4)
                if unread > 0 {
                    Label("\(unread)", systemImage: "envelope.fill").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Activity.agentWaiting(AgentCatalog.known[0], reason: "").tint)
                }
                let forYou = store.userUnreadCount(session)
                if forYou > 0 {
                    Label("\(forYou)", systemImage: "bubble.left.fill").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Activity.agentWaiting(AgentCatalog.known[0], reason: "").tint)
                        .help("\(forYou) message\(forYou == 1 ? "" : "s") for you")
                }
                if let elapsed { Text(elapsed).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary) }
            }
            Text(session.focusedPane?.limitNote.map { "⚠ " + $0 } ?? session.subtitle).font(.system(size: 11.5))
                .foregroundStyle(session.focusedPane?.limitNote != nil || waiting ? activity.tint : .secondary).lineLimit(1)
            if let usage = session.focusedPane?.usage {
                HStack(spacing: 8) {
                    Text(usage.short)
                    if let pct = usage.limitUsedPercent {
                        Text("limit \(Int(pct))%").foregroundStyle(pct >= 80 ? Activity.agentWaiting(AgentCatalog.known[0], reason: "").tint : .secondary)
                    }
                    if let model = usage.model { Text(model).lineLimit(1) }
                }
                .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
            }
            Text(preview)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color(nsColor: Theme.foreground).opacity(0.78))
                .lineLimit(6, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.35)))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(hovering ? 0.075 : 0.045)))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(waiting ? activity.tint.opacity(0.85) : Color.white.opacity(0.07), lineWidth: waiting ? 1.5 : 1))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hovering = $0 }
        .help("Open \(session.title)")
    }

    /// How long the current command or agent has been going.
    private var elapsed: String? {
        guard let block = session.focusedPane?.blocks.last, block.isRunning else { return nil }
        let s = Int(now.timeIntervalSince(block.startedAt))
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m \(s % 60)s" : "\(s / 3600)h \(s % 3600 / 60)m"
    }

    /// The last non-blank lines on screen (read once per refresh).
    private var preview: String {
        guard let pane = session.focusedPane else { return "" }
        let lines = pane.screenText(lines: 30).split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.suffix(6).map { $0.count > 90 ? String($0.prefix(89)) + "…" : $0 }.joined(separator: "\n")
    }
}
