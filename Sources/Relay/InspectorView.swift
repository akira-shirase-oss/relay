import AppKit
import SwiftUI
import RelayCore

/// Git state for the focused pane's directory, refreshed on demand.
@MainActor
@Observable
final class ChangesModel {
    private(set) var repositoryRoot: String?
    private(set) var branch: String?
    private(set) var changes: [FileChange] = []
    private(set) var error: String?
    private(set) var isLoading = false
    private(set) var directory: String?
    private var task: Task<Void, Never>?
    private let git = Git()

    func refresh(directory: String?) {
        self.directory = directory
        task?.cancel()
        guard let directory else {
            repositoryRoot = nil; changes = []; error = nil
            return
        }
        isLoading = true
        task = Task { [git] in
            // Coalesce bursts (several commands finishing at once).
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let root = await git.repositoryRoot(for: directory)
            var branch: String?
            var changes: [FileChange] = []
            var failure: String?
            if let root {
                branch = await git.branch(in: root)
                do { changes = try await git.changes(in: root) } catch { failure = "\(error)" }
            }
            guard !Task.isCancelled else { return }
            self.repositoryRoot = root
            self.branch = branch
            self.changes = changes
            self.error = failure
            self.isLoading = false
        }
    }

    func diff(for file: FileChange) async -> String {
        guard let root = repositoryRoot else { return "" }
        do { return try await git.diff(file: file, in: root) } catch { return "\(error)" }
    }
}

struct InspectorView: View {
    enum Tab: String, CaseIterable { case blocks = "Blocks", team = "Team", approvals = "Approvals", changes = "Changes" }

    @Bindable var store: SessionStore
    var changes: ChangesModel
    @State private var openDiff: FileChange?
    private var tab: Tab { store.inspectorTab }

    private var pane: Pane? { store.selected?.focusedPane }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $store.inspectorTab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            Divider()
            switch tab {
            case .blocks: blocks
            case .team: TeamView(store: store)
            case .approvals: approvals
            case .changes: changesList
            }
        }
        .frame(minWidth: 240)
        .onChange(of: store.inspectorTab) { _, newTab in
            if newTab == .changes { changes.refresh(directory: pane?.directory) }
        }
        .sheet(item: $openDiff) { file in
            DiffSheet(file: file, load: { await changes.diff(for: file) }) { openDiff = nil }
        }
    }

    // MARK: Blocks

    @ViewBuilder private var blocks: some View {
        let list = (pane?.blocks ?? []).reversed()
        if list.isEmpty {
            empty("No commands yet",
                  detail: "Commands you run in this pane appear here with their exit status and duration.")
        } else {
            List(Array(list)) { block in
                BlockRow(block: block,
                         rerun: { pane?.send(command: block.command); focusTerminal() },
                         copy: { copy(block.command) })
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: Approvals

    @ViewBuilder private var approvals: some View {
        let list = (pane?.approvals ?? []).reversed()
        if list.isEmpty {
            empty("No decisions yet",
                  detail: "With Settings ▸ Agent Permissions on Relay decides or Full autonomy, each Claude Code action Relay allowed, blocked or left to you is listed here.")
        } else {
            List(Array(list.enumerated()), id: \.offset) { _, d in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: d.verdict == .allow ? "checkmark.circle.fill" : d.verdict == .deny ? "xmark.octagon.fill" : "questionmark.circle")
                        .foregroundStyle(d.verdict == .allow ? DiffColors.added : d.verdict == .deny ? DiffColors.removed : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(d.tool): \(d.summary)").font(.system(size: 11.5, design: .monospaced)).lineLimit(3)
                        Text("\(d.reason) · \(d.at.formatted(date: .omitted, time: .standard))")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: Changes

    @ViewBuilder private var changesList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
                Text(changes.branch ?? (changes.repositoryRoot == nil ? "No repository" : "—"))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer()
                if changes.isLoading { ProgressView().controlSize(.small) }
                Button {
                    changes.refresh(directory: pane?.directory)
                } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Refresh")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if let error = changes.error {
                empty("Could not read changes", detail: error)
            } else if changes.repositoryRoot == nil {
                empty("Not a git repository", detail: pane?.directory.map(ActivityTracker.shortPath) ?? "")
            } else if changes.changes.isEmpty {
                empty("No changes", detail: "The working tree matches HEAD.")
            } else {
                List(changes.changes) { file in
                    Button { openDiff = file } label: { FileRow(file: file) }
                        .buttonStyle(.plain)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                totals
            }
        }
    }

    private var totals: some View {
        let added = changes.changes.reduce(0) { $0 + $1.added }
        let removed = changes.changes.reduce(0) { $0 + $1.removed }
        return HStack {
            Text("\(changes.changes.count) files")
            Spacer()
            Text("+\(added)").foregroundStyle(DiffColors.added)
            Text("−\(removed)").foregroundStyle(DiffColors.removed)
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Divider() }
    }

    private func empty(_ title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 13, weight: .medium))
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func focusTerminal() {
        if let pane { pane.terminal.window?.makeFirstResponder(pane.terminal) }
    }
}

private struct BlockRow: View {
    let block: CommandBlock
    let rerun: () -> Void
    let copy: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            status.frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
                Text(block.command.isEmpty ? "(command)" : block.command)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(3)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    if let agent = block.agent { Text(agent.name) }
                    Text(timing)
                    if let dir = block.directory { Text(ActivityTracker.shortPath(dir)).lineLimit(1).truncationMode(.head) }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if hovering {
                HStack(spacing: 2) {
                    Button(action: copy) { Image(systemName: "doc.on.doc") }.help("Copy command")
                    Button(action: rerun) { Image(systemName: "arrow.uturn.forward") }.help("Run again")
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var status: some View {
        if block.isRunning {
            Image(systemName: "circle.lefthalf.filled").foregroundStyle(.secondary)
        } else if let code = block.exitCode, code != 0 {
            Text("\(code)")
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(DiffColors.removed)
        } else {
            Image(systemName: "checkmark").foregroundStyle(DiffColors.added)
        }
    }

    private var timing: String {
        guard let duration = block.duration else { return "running" }
        if duration < 1 { return String(format: "%.0f ms", duration * 1000) }
        if duration < 60 { return String(format: "%.1f s", duration) }
        let minutes = Int(duration) / 60, seconds = Int(duration) % 60
        return minutes < 60 ? "\(minutes)m \(seconds)s" : "\(minutes / 60)h \(minutes % 60)m"
    }
}

private struct FileRow: View {
    let file: FileChange

    var body: some View {
        HStack(spacing: 8) {
            Text(letter)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
                .frame(width: 12)
            VStack(alignment: .leading, spacing: 0) {
                Text(URL(fileURLWithPath: file.path).lastPathComponent).font(.system(size: 12)).lineLimit(1)
                let folder = (file.path as NSString).deletingLastPathComponent
                if !folder.isEmpty {
                    Text(folder).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 4)
            if file.kind != .untracked && file.kind != .binary {
                HStack(spacing: 4) {
                    Text("+\(file.added)").foregroundStyle(DiffColors.added)
                    Text("−\(file.removed)").foregroundStyle(DiffColors.removed)
                }
                .font(.system(size: 10.5, design: .monospaced))
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private var letter: String {
        switch file.kind {
        case .modified: "M"
        case .added: "A"
        case .deleted: "D"
        case .untracked: "U"
        case .binary: "B"
        }
    }

    private var color: Color {
        switch file.kind {
        case .added, .untracked: DiffColors.added
        case .deleted: DiffColors.removed
        default: .secondary
        }
    }
}

enum DiffColors {
    static let added = Color(red: 0.50, green: 0.82, blue: 0.54)
    static let removed = Color(red: 0.94, green: 0.44, blue: 0.42)
    static let hunk = Color(nsColor: Theme.accent)
}

/// A read-only, coloured diff for one file.
struct DiffSheet: View {
    let file: FileChange
    let load: () async -> String
    let close: () -> Void
    @State private var text: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(file.path).font(.system(size: 12, weight: .medium, design: .monospaced)).lineLimit(1)
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            ScrollView([.vertical, .horizontal]) {
                if let text {
                    Text(Self.colour(text))
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                } else {
                    ProgressView().padding(40)
                }
            }
            .background(Color(nsColor: Theme.background))
        }
        .frame(minWidth: 640, idealWidth: 820, minHeight: 420, idealHeight: 620)
        .task { text = await load() }
    }

    /// Colours a unified diff. Very large diffs are cut to stay responsive.
    static func colour(_ diff: String) -> AttributedString {
        let limit = 4000
        var result = AttributedString()
        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        for line in lines.prefix(limit) {
            var part = AttributedString(String(line) + "\n")
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                part.foregroundColor = .secondary
            } else if line.hasPrefix("+") {
                part.foregroundColor = DiffColors.added
            } else if line.hasPrefix("-") {
                part.foregroundColor = DiffColors.removed
            } else if line.hasPrefix("@@") {
                part.foregroundColor = DiffColors.hunk
            }
            result += part
        }
        if lines.count > limit {
            var note = AttributedString("\n… \(lines.count - limit) more lines not shown\n")
            note.foregroundColor = .secondary
            result += note
        }
        return result
    }
}

/// The selected session's folder board: notes and messages between agents
/// and the user, with a field to post a note or message one session.
private struct TeamView: View {
    @Bindable var store: SessionStore
    @State private var draft = ""
    @State private var target: Session.ID?
    @State private var showMemory = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $showMemory) {
                Text("Board").tag(false)
                Text("Memory").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            .padding(.horizontal, 10).padding(.top, 8)
            if showMemory { MemoryView(store: store) } else { board }
        }
    }

    @ViewBuilder private var board: some View {
        let session = store.selected
        let key = store.boardKey(for: session)
        let board = store.boards[key] ?? store.board(key)
        let peers = store.sessions.filter { store.boardKey(for: $0) == key }
        VStack(spacing: 0) {
            HStack {
                Text(store.folderName(forKey: key)).font(.system(size: 12, weight: .medium))
                Spacer()
                Text("\(peers.count) sessions").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            let peerIDs = Set(peers.map(\.shortID))
            let claims = store.claims.live(now: Date()).filter { peerIDs.contains($0.session) }
            if !claims.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(claims, id: \.path) { claim in
                        HStack(spacing: 5) {
                            Image(systemName: "lock").font(.system(size: 9)).foregroundStyle(.secondary)
                            Text(ActivityTracker.shortPath(claim.path)).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.head)
                            Spacer()
                            Text(peers.first { $0.shortID == claim.session }.map(store.displayName) ?? claim.session)
                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
            Divider()
            if board.entries.isEmpty {
                VStack(spacing: 6) {
                    Text("No shared notes yet").font(.system(size: 13, weight: .medium))
                    Text("Agents in this folder share findings with relay share and message each other (or you) with relay msg. You can post here too.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(board.entries.suffix(200)) { entry in
                        EntryRow(entry: entry, names: names).id(entry.id)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onAppear {
                        proxy.scrollTo(board.entries.last?.id, anchor: .bottom)
                        markRead(key)
                    }
                    .onChange(of: board.entries.count) { _, _ in
                        proxy.scrollTo(board.entries.last?.id, anchor: .bottom)
                        markRead(key)
                    }
                    .onChange(of: store.inspectorOpen) { _, _ in markRead(key) }
                    .onChange(of: key) { _, newKey in markRead(newKey) }
                }
            }
            Divider()
            VStack(spacing: 6) {
                Picker("To", selection: $target) {
                    Text("Board (everyone)").tag(Session.ID?.none)
                    ForEach(peers) { p in Text(store.displayName(p)).tag(Session.ID?.some(p.id)) }
                }
                .labelsHidden()
                .controlSize(.small)
                HStack(spacing: 6) {
                    TextField(target == nil ? "Share a note…" : "Message (typed in when it waits)…", text: $draft, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                        .onSubmit(send)
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill") }
                        .buttonStyle(.borderless)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(10)
        }
    }

    private var names: [String: String] {
        var names = Dictionary(uniqueKeysWithValues: store.sessions.map { ($0.shortID, store.displayName($0)) })
        names[Board.user] = "You"
        return names
    }

    /// Messages agents sent the user count as read once they are on screen.
    private func markRead(_ key: String) {
        guard store.inspectorOpen, store.inspectorTab == .team, !showMemory else { return }
        store.markUserRead(key)
    }

    private func send() {
        let key = store.boardKey(for: store.selected)
        store.userPost(draft, key: key, to: target.flatMap { id in store.sessions.first { $0.id == id } })
        draft = ""
    }
}

private struct EntryRow: View {
    let entry: BoardEntry
    let names: [String: String]

    private var forUser: Bool { entry.kind == .message && entry.to.contains(Board.user) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: entry.kind == .note ? "note.text" : forUser ? "bubble.left.fill" : "envelope")
                    .font(.system(size: 9)).foregroundStyle(forUser ? Self.forUserColor : .secondary)
                Text(entry.from).font(.system(size: 11, weight: .semibold))
                if entry.kind == .message {
                    Text("→ " + entry.to.map { names[$0] ?? $0 }.joined(separator: ", "))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                if entry.kind == .message && !forUser {
                    Image(systemName: entry.isRead ? "checkmark" : entry.deliver == true ? "clock" : "circle")
                        .font(.system(size: 8.5)).foregroundStyle(.tertiary)
                        .help(entry.isRead ? "Read" : entry.deliver == true ? "Typed in once the agent waits for input" : "Not read yet")
                }
                Text(entry.at, style: .time).font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            Text(entry.text).font(.system(size: 12)).textSelection(.enabled)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, forUser ? 6 : 0)
        .background(forUser ? RoundedRectangle(cornerRadius: 6).fill(Self.forUserColor.opacity(0.10)) : nil)
    }

    private static let forUserColor = Activity.agentWaiting(AgentCatalog.known[0], reason: "").tint
}

/// The project's memory: what every new agent here is told.
private struct MemoryView: View {
    @Bindable var store: SessionStore
    @State private var draft = ""
    @State private var kind: MemoryEntry.Kind = .convention
    @State private var pin = false

    var body: some View {
        let dir = store.selected?.focusedPane?.directory
        let root = dir.map(store.projectRoot(for:))
        let memory = root.map { store.memories[$0] ?? store.memory($0) } ?? ProjectMemory()
        VStack(spacing: 0) {
            if let root {
                Text("Every new agent in \(URL(fileURLWithPath: root).lastPathComponent) receives this when it starts.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if memory.entries.isEmpty {
                Text("Nothing yet. Add decisions, conventions and warnings below, or let agents add them with relay remember.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(memory.entries.sorted { ($0.pinned ? 1 : 0, $0.at) > ($1.pinned ? 1 : 0, $1.at) }) { entry in
                    HStack(alignment: .top, spacing: 6) {
                        Text(entry.kind.rawValue).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 4).background(Capsule().fill(Color.white.opacity(0.08)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.text).font(.system(size: 12)).textSelection(.enabled)
                            Text(entry.author).font(.system(size: 10)).foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 0)
                        Button { if let root { store.updateMemory(root) { $0.setPinned(entry.id, !entry.pinned) } } } label: {
                            Image(systemName: entry.pinned ? "pin.fill" : "pin").font(.system(size: 10))
                        }.buttonStyle(.borderless).help(entry.pinned ? "Unpin" : "Pin: always given first")
                        Button { if let root { store.updateMemory(root) { _ = $0.forget(entry.id, bySession: nil) } } } label: {
                            Image(systemName: "xmark").font(.system(size: 10))
                        }.buttonStyle(.borderless).help("Remove")
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
            }
            Divider()
            VStack(spacing: 6) {
                HStack {
                    Picker("", selection: $kind) {
                        ForEach(MemoryEntry.Kind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }.labelsHidden().controlSize(.small)
                    Toggle("Pin", isOn: $pin).controlSize(.small)
                }
                HStack(spacing: 6) {
                    TextField("e.g. Use pnpm, never npm", text: $draft).textFieldStyle(.roundedBorder).onSubmit(add)
                    Button(action: add) { Image(systemName: "plus.circle.fill") }.buttonStyle(.borderless)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || dir == nil)
                }
            }
            .padding(10)
        }
    }

    private func add() {
        guard let dir = store.selected?.focusedPane?.directory else { return }
        store.userRemember(draft, kind: kind, pinned: pin, directory: dir)
        draft = ""
        pin = false
    }
}
