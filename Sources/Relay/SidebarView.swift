import AppKit
import SwiftUI
import RelayCore

struct SidebarView: View {
    @Bindable var store: SessionStore
    var onNewSession: () -> Void
    var onOpenFullScreen: (Session.ID) -> Void
    var onOpenLauncher: () -> Void
    /// Starts an agent in a folder (in its directory, if it has one).
    var onStartAgent: (Agent, Folder) -> Void
    var onMergeWorktree: (Session) -> Void = { _ in }
    var onDiscardWorktree: (Session) -> Void = { _ in }

    private enum Renaming: Equatable { case session(Session.ID), folder(Folder.ID) }
    @State private var renaming: Renaming?
    @State private var draftTitle = ""
    @State private var creatingFolder = false

    private var selection: Binding<Session.ID?> {
        Binding(get: { store.selectedID }, set: { store.select($0) })
    }

    var body: some View {
        List(selection: selection) {
            ForEach(store.folders) { folder in
                Section(isExpanded: expanded(folder)) {
                    let members = store.sessions.filter { $0.folderID == folder.id }
                    if members.isEmpty {
                        Button { store.newSession(folder: .folder(folder.id)) } label: {
                            Text("New session here").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 23)
                    }
                    ForEach(members) { row($0) }
                } header: {
                    folderHeader(folder)
                }
            }
            Section {
                ForEach(store.sessions.filter { $0.folderID == nil }) { row($0) }
            } header: {
                HStack {
                    Text(store.folders.isEmpty ? "Sessions" : "Other sessions")
                    Spacer()
                    if waitingCount > 0 {
                        Text("\(waitingCount) waiting").foregroundStyle(Self.waitingColor)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .popover(isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            renameField
        }
    }

    private static let waitingColor = Activity.agentWaiting(AgentCatalog.known[0], reason: "").tint

    private var waitingCount: Int {
        store.sessions.filter { if case .agentWaiting = $0.activity { true } else { false } }.count
    }

    private func expanded(_ folder: Folder) -> Binding<Bool> {
        Binding(get: { store.folders.first { $0.id == folder.id }?.isExpanded ?? true },
                set: { store.setExpanded($0, for: folder.id) })
    }

    // MARK: Folder header

    private func folderHeader(_ folder: Folder) -> some View {
        let members = store.sessions.filter { $0.folderID == folder.id }
        let waiting = members.contains { if case .agentWaiting = $0.activity { true } else { false } }
        return HStack(spacing: 6) {
            Image(systemName: folder.directory == nil ? "folder" : "folder.fill")
                .font(.system(size: 11))
            Text(folder.name).lineLimit(1)
            if waiting { Circle().fill(Self.waitingColor).frame(width: 6, height: 6) }
            Spacer(minLength: 4)
            Button { store.newSession(folder: .folder(folder.id)) } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("New session in \(folder.name)")
            Menu {
                folderMenu(folder)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 11, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .help(folder.directory.map { "Sessions start in \(ActivityTracker.shortPath($0))" } ?? "Not linked to a directory")
        .contextMenu { folderMenu(folder) }
    }

    @ViewBuilder private func folderMenu(_ folder: Folder) -> some View {
        Button("New Session") { store.newSession(folder: .folder(folder.id)) }
        let agents = AppEnvironment.shared.installedAgents
        if !agents.isEmpty {
            Menu("Start Agent") {
                ForEach(agents) { agent in Button(agent.name) { onStartAgent(agent, folder) } }
            }
        }
        Divider()
        Button(folder.directory == nil ? "Link Directory…" : "Change Directory…") {
            if let path = Self.chooseDirectory(message: "Sessions started in “\(folder.name)” will open here.",
                                               startingAt: folder.directory) {
                store.setDirectory(path, for: folder.id)
            }
        }
        if let directory = folder.directory {
            Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory) }
            Button("Unlink Directory") { store.setDirectory(nil, for: folder.id) }
        }
        Button("Rename…") { draftTitle = folder.name; renaming = .folder(folder.id) }
        Divider()
        Button("Close Its Sessions") {
            for session in store.sessions where session.folderID == folder.id { store.close(session) }
        }
        Button("Delete Folder (Keep Sessions)") { store.deleteFolder(folder.id) }
    }

    // MARK: Session row

    private func row(_ session: Session) -> some View {
        let index = store.sessions.firstIndex { $0.id == session.id } ?? 99
        return HStack(spacing: 9) {
            Image(systemName: session.activity.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(session.activity.tint)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(session.title).lineLimit(1)
                    if session.openedBy != nil {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .help("Opened by \(session.openedBy ?? "") with the relay command")
                    }
                    if let host = session.remoteHost {
                        Image(systemName: "globe")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .help("Running on \(host) over SSH")
                    }
                    if session.worktree != nil {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .help("Running in its own git worktree")
                    }
                }
                Text(session.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            let unread = store.unreadCount(session)
            if unread > 0 {
                Label("\(unread)", systemImage: "envelope.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Self.waitingColor)
                    .help("\(unread) unread message\(unread == 1 ? "" : "s") from other agents")
            } else if session.needsAttention {
                Circle().fill(Self.waitingColor)
                    .frame(width: 7, height: 7)
                    .help(session.isUnseen ? "New session you have not opened yet"
                                           : "Something happened here while you were away")
            } else if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)
        .help(session.activity.label)
        .tag(session.id)
        .simultaneousGesture(TapGesture(count: 2).onEnded { onOpenFullScreen(session.id) })
        .contextMenu {
            Button("Open Full Screen") { onOpenFullScreen(session.id) }
            if let command = session.launchCommand {
                Button("Run Again: \(command.count > 30 ? String(command.prefix(29)) + "…" : command)") {
                    store.runAgain(session)
                }
            }
            Button("Rename…") { draftTitle = session.title; renaming = .session(session.id) }
            Menu("Move to Folder") {
                ForEach(store.folders) { folder in
                    Button(folder.name) { store.move(session, to: folder.id) }
                        .disabled(session.folderID == folder.id)
                }
                if !store.folders.isEmpty { Divider() }
                Button("New Folder…") {
                    let folder = store.createFolder(name: nil, directory: session.focusedPane?.directory)
                    store.move(session, to: folder.id)
                    draftTitle = folder.name
                    renaming = .folder(folder.id)
                }
                if session.folderID != nil {
                    Button("Remove from Folder") { store.move(session, to: nil) }
                }
            }
            if session.worktree != nil {
                Divider()
                Button("Merge Worktree…") { onMergeWorktree(session) }
                Button("Discard Worktree…") { onDiscardWorktree(session) }
            }
            Divider()
            Button("Close Session") { store.close(session) }
        }
    }

    // MARK: Footer and editing

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Button(action: onNewSession) { Label("New session", systemImage: "plus") }
                    .labelStyle(.iconOnly)
                    .help("New session (⌘T)")
                Button { creatingFolder = true } label: { Label("New folder", systemImage: "folder.badge.plus") }
                    .labelStyle(.iconOnly)
                    .help("New folder")
                    .popover(isPresented: $creatingFolder, arrowEdge: .top) {
                        NewFolderForm { name, directory in
                            let folder = store.createFolder(name: name, directory: directory)
                            creatingFolder = false
                            if directory != nil { store.newSession(folder: .folder(folder.id)) }
                        }
                    }
                Spacer()
                Button(action: onOpenLauncher) { Label("Start agent", systemImage: "command") }
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .fixedSize()
                    .help("Start an agent, run a workflow or a command (⌘K)")
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
    }

    private var renameField: some View {
        TextField("Name", text: $draftTitle)
            .textFieldStyle(.roundedBorder)
            .frame(width: 220)
            .padding(12)
            .onSubmit {
                switch renaming {
                case .session(let id):
                    if let session = store.sessions.first(where: { $0.id == id }) { store.rename(session, to: draftTitle) }
                case .folder(let id):
                    store.renameFolder(id, to: draftTitle)
                case nil:
                    break
                }
                renaming = nil
            }
    }

    /// Picks (or creates, with the panel's New Folder button) a directory.
    static func chooseDirectory(message: String, startingAt start: String?) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = message
        if let start { panel.directoryURL = URL(fileURLWithPath: start) }
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

/// Name a folder and optionally link (or create) a directory for it.
private struct NewFolderForm: View {
    var create: (String, String?) -> Void
    @State private var name = ""
    @State private var directory: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New Folder").font(.headline)
            TextField(directory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .onSubmit(submit)
            HStack(spacing: 6) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(directory.map(ActivityTracker.shortPath) ?? "No directory")
                    .foregroundStyle(directory == nil ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.head)
                Spacer()
                Button(directory == nil ? "Choose…" : "Change…") {
                    directory = SidebarView.chooseDirectory(
                        message: "Sessions started in this folder open here. Use New Folder to create one.",
                        startingAt: directory) ?? directory
                }
            }
            .font(.system(size: 12))
            Text("Linking a directory is optional. Sessions you start in the folder open there.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Create", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty && directory == nil)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { nameFocused = true }
    }

    private func submit() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty || directory != nil else { return }
        create(name, directory)
    }
}
