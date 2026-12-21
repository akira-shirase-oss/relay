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
    var onStartAgentIsolated: (Agent, String?) -> Void = { _, _ in }
    var onRunWorkflow: (WorkflowLibrary.Entry, String?) -> Void = { _, _ in }
    var onExportTranscript: () -> Void = {}
    var onOpenReview: () -> Void = {}

    private enum Renaming: Equatable { case session(Session.ID), folder(Folder.ID) }
    @State private var renaming: Renaming?
    @State private var draftTitle = ""
    @State private var creatingFolder = false
    @FocusState private var renameFocused: Bool

    private var selection: Binding<Session.ID?> {
        Binding(get: { store.selectedID }, set: { store.select($0) })
    }

    var body: some View {
        if store.compactSidebar {
            CompactRail(store: store, onOpenFullScreen: onOpenFullScreen, onNewSession: onNewSession)
        } else {
            fullList
        }
    }

    /// An agent waiting for an answer, a permission or a review of its turn.
    private static func needsYou(_ session: Session) -> Bool {
        if case .agentWaiting = session.activity { true } else { false }
    }

    private var fullList: some View {
        List(selection: selection) {
            // Sessions that need you first, wherever they live (a collapsed
            // child included); they leave their folder until answered.
            let waiting = store.sessions.filter(Self.needsYou)
            if !waiting.isEmpty {
                Section {
                    ForEach(waiting) { row($0, flat: true) }
                } header: {
                    HStack {
                        Text("Needs you")
                        Spacer()
                        Text("\(waiting.count)").foregroundStyle(Self.waitingColor)
                    }
                }
            }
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
                    ForEach(members.filter { !store.isHidden($0) && !Self.needsYou($0) }) { row($0) }
                } header: {
                    folderHeader(folder)
                }
            }
            Section {
                ForEach(store.sessions.filter { $0.folderID == nil && !store.isHidden($0) && !Self.needsYou($0) }) { row($0) }
            } header: {
                // Waiting sessions are counted in Needs you.
                Text(store.folders.isEmpty ? "Sessions" : "Other sessions")
            }
        }
        .listStyle(.sidebar)
        // One menu for sessions, another for empty space; double-click or
        // Return opens a session full screen.
        .contextMenu(forSelectionType: Session.ID.self) { ids in
            if let id = ids.first, let session = store.sessions.first(where: { $0.id == id }) {
                sessionMenu(session)
            } else {
                backgroundMenu
            }
        } primaryAction: { ids in
            if let id = ids.first { onOpenFullScreen(id) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }

    }

    private static let waitingColor = Activity.agentWaiting(AgentCatalog.known[0], reason: "").tint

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
            if renaming == .folder(folder.id) { inlineRename } else { Text(folder.name).lineLimit(1) }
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
        workflowMenu("Run Workflow Here", directory: folder.directory, folder: folder)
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
        if let directory = folder.directory {
            Button("Checks After Each Turn…") { Self.editChecks(in: directory) }
        }
        Divider()
        Button("Close Its Sessions") {
            for session in store.sessions where session.folderID == folder.id { store.close(session) }
        }
        Button("Delete Folder (Keep Sessions)") { store.deleteFolder(folder.id) }
    }

    // MARK: Session row

    /// `flat`: shown out of its tree (the Needs you section), so not indented.
    private func row(_ session: Session, flat: Bool = false) -> some View {
        let index = store.sessions.firstIndex { $0.id == session.id } ?? 99
        let depth = flat ? 0 : store.depth(of: session)
        let kids = store.children(of: session)
        return HStack(spacing: 8) {
            if depth > 0 {
                // A small elbow shows who opened this session.
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, CGFloat(depth - 1) * 14)
            }
            AgentAvatar(session: session, size: depth > 0 ? 20 : 24)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    if renaming == .session(session.id) { inlineRename } else { Text(session.title).lineLimit(1) }
                    if !kids.isEmpty {
                        Button {
                            session.childrenCollapsed.toggle()
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: session.childrenCollapsed ? "chevron.right" : "chevron.down")
                                    .font(.system(size: 8, weight: .bold))
                                Text("\(kids.count)").font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .help(session.childrenCollapsed ? "Show the \(kids.count) session(s) it opened"
                                                        : "Hide the \(kids.count) session(s) it opened")
                    }
                    if let sandbox = session.sandboxName {
                        Image(systemName: "shippingbox")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .help("Runs in the \(sandbox) sandbox")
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
                // A collision warning first; nested rows show their command.
                Text(session.collisionNote ?? (depth > 0 ? (session.launchCommand ?? session.subtitle) : session.subtitle))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    // A task or a reason reads from its start; a path keeps both ends.
                    .truncationMode(session.activity.agent != nil ? .tail : .middle)
            }
            Spacer(minLength: 4)
            let unread = store.unreadCount(session)
            let forYou = store.userUnreadCount(session)
            if forYou > 0 {
                Button { store.showTeam(session) } label: {
                    Label("\(forYou)", systemImage: "bubble.left.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Self.waitingColor)
                }
                .buttonStyle(.plain)
                .help("\(forYou) message\(forYou == 1 ? "" : "s") for you: click to read")
            } else if unread > 0 {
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
    }

    // MARK: Right-click menus

    /// Right-click on a session.
    @ViewBuilder private func sessionMenu(_ session: Session) -> some View {
        let directory = session.focusedPane?.directory
        let folder: SessionStore.FolderChoice = session.folderID.map { .folder($0) } ?? .none
        Button("Fill Screen") { onOpenFullScreen(session.id) }
        Divider()
        Button("New Session Here") { store.newSession(in: directory, folder: folder) }
        Button("Duplicate") {
            store.newSession(in: directory, command: session.launchCommand, title: session.customTitle, folder: folder)
        }
        agentMenu("Start Agent Here", directory: directory, folder: folder)
        Button("Split Right") { store.select(session.id); store.splitFocused(.horizontal) }
        Button("Split Down") { store.select(session.id); store.splitFocused(.vertical) }
        if let command = session.launchCommand {
            Button("Run Again: \(command.count > 30 ? String(command.prefix(29)) + "…" : command)") {
                store.runAgain(session)
            }
        }
        Divider()
        Button("Rename…") { draftTitle = session.title; renaming = .session(session.id) }
        Menu("Move to Folder") {
            ForEach(store.folders) { f in
                Button(f.name) { store.move(session, to: f.id) }
                    .disabled(session.folderID == f.id)
            }
            if !store.folders.isEmpty { Divider() }
            Button("New Folder…") {
                let f = store.createFolder(name: nil, directory: directory)
                store.move(session, to: f.id)
                draftTitle = f.name
                renaming = .folder(f.id)
            }
            if session.folderID != nil {
                Button("Remove from Folder") { store.move(session, to: nil) }
            }
        }
        if let directory {
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(directory, forType: .string)
            }
            Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory) }
        }
        Button("Export Transcript…") { store.select(session.id); onExportTranscript() }
        if session.focusedPane?.blocks.last?.agent?.command == "claude" {
            Menu("Continue on Another Account") {
                ForEach(SessionStore.claudeAccounts(), id: \.dir) { account in
                    Button(account.name) { store.continueOnAccount(session, account: account.dir) }
                }
            }
            .help("Ends this Claude conversation here and resumes it with another of your logins. Using several accounts to get around limits may be against the provider's terms; that is your call.")
        }
        if let sandbox = session.sandboxName {
            Divider()
            Button("Open Sandbox Browser") { SandboxActions.openBrowser(sandbox) }
            Button("Stop Sandbox") { SandboxActions.run(["stop", "relay-sb-\(sandbox)"]) }
        }
        if session.worktree != nil {
            Divider()
            Button("Merge Worktree…") { onMergeWorktree(session) }
            Button("Discard Worktree…") { onDiscardWorktree(session) }
        }
        Divider()
        Button("Close Session") { store.close(session) }
    }

    /// Right-click on empty sidebar space.
    @ViewBuilder private var backgroundMenu: some View {
        let directory = store.selected?.focusedPane?.directory
        Button("New Session") { onNewSession() }
        agentMenu("Start Agent", directory: directory, folder: .none)
        let agents = AppEnvironment.shared.installedAgents
        if !agents.isEmpty {
            Menu("Start Agent in New Worktree") {
                ForEach(agents) { agent in Button(agent.name) { onStartAgentIsolated(agent, directory) } }
            }
        }
        workflowMenu("Run Workflow", directory: directory, folder: nil)
        let hosts = SSH.configuredHosts()
        if !hosts.isEmpty {
            Menu("SSH") {
                ForEach(hosts, id: \.self) { host in
                    Button(host) { store.newSession(command: SSH.command(host: host, remote: nil), title: host, folder: .none) }
                }
            }
        }
        Divider()
        Button("New Folder…") { creatingFolder = true }
        if !store.folders.isEmpty {
            Button("Expand All Folders") { for f in store.folders { store.setExpanded(true, for: f.id) } }
            Button("Collapse All Folders") { for f in store.folders { store.setExpanded(false, for: f.id) } }
        }
        Divider()
        Button("Close Finished Sessions") { store.closeFinished() }
    }

    @ViewBuilder private func agentMenu(_ title: String, directory: String?, folder: SessionStore.FolderChoice) -> some View {
        let agents = AppEnvironment.shared.installedAgents
        if !agents.isEmpty {
            Menu(title) {
                ForEach(agents) { agent in
                    Button(agent.name) { store.newSession(in: directory, command: agent.command, folder: folder) }
                }
            }
        }
    }

    @ViewBuilder private func workflowMenu(_ title: String, directory: String?, folder: Folder?) -> some View {
        let root = (folder?.directory ?? directory).flatMap(WorkflowLibrary.projectRoot(for:))
        let entries = WorkflowLibrary.entries(projectRoot: root).filter { $0.problem == nil }
        if !entries.isEmpty {
            Menu(title) {
                ForEach(entries, id: \.path) { entry in
                    Button("\(entry.name) (\(entry.stepCount))") { onRunWorkflow(entry, folder?.directory ?? directory) }
                }
            }
        }
    }

    // MARK: Footer and editing

    private var footer: some View {
        VStack(spacing: 0) {
            updateBanner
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
                if !store.review.open.isEmpty {
                    Button(action: onOpenReview) {
                        Label("\(store.review.open.count)", systemImage: "tray.full")
                    }
                    .labelStyle(.titleAndIcon)
                    .help("\(store.review.open.count) piece(s) of agent work to review (⌥⌘R)")
                }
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

    /// "Update available" in the sidebar, as soon as a check finds one.
    @ViewBuilder private var updateBanner: some View {
        switch Updater.shared.state {
        case .available(let release):
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color(nsColor: Theme.accent))
                VStack(alignment: .leading, spacing: 0) {
                    Text("Relay \(release.version.description) is available").font(.system(size: 12, weight: .medium))
                    Text("You have \(Updater.shared.current.description)").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Install") { Updater.shared.install(release, store: store) }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color(nsColor: Theme.accent).opacity(0.12))
        case .installing(let step):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(step).font(.system(size: 12))
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        default:
            EmptyView()
        }
    }

    /// The name, editable in place: Return saves, Esc or clicking away cancels.
    private var inlineRename: some View {
        TextField("Name", text: $draftTitle)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12.5))
            .focused($renameFocused)
            .onSubmit(commitRename)
            .onExitCommand { renaming = nil }
            .onChange(of: renameFocused) { _, focused in if !focused { renaming = nil } }
            .onAppear { DispatchQueue.main.async { renameFocused = true } }
    }

    private func commitRename() {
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

    /// Sets the project's check command (.relay/checks.json).
    static func editChecks(in directory: String) {
        let root = WorkflowLibrary.projectRoot(for: directory) ?? directory
        let current = ChecksConfig.load(root: root)
        let alert = NSAlert()
        alert.messageText = "Checks after each agent turn"
        alert.informativeText = "Relay runs this in \(ActivityTracker.shortPath(root)) whenever an agent finishes a turn that changed files, and shows ✓ or × on its avatar. Saved in .relay/checks.json (you can commit it). Leave empty to turn checks off."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        field.placeholderString = "npm test"
        field.stringValue = current?.checks.map(\.command).joined(separator: " && ") ?? ""
        let sendBack = NSButton(checkboxWithTitle: "Send failures back to the agent", target: nil, action: nil)
        sendBack.state = current?.sendFailuresBack == true ? .on : .off
        let stack = NSStackView(views: [field, sendBack])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 52)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let command = field.stringValue.trimmingCharacters(in: .whitespaces)
        if command.isEmpty {
            try? FileManager.default.removeItem(at: ChecksConfig.url(root: root))
        } else {
            try? ChecksConfig(checks: [.init(name: "checks", command: command)], sendFailuresBack: sendBack.state == .on).save(root: root)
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

/// Sandbox actions from the sidebar (docker runs off the main thread).
enum SandboxActions {
    static func openBrowser(_ name: String) {
        Task.detached {
            if let url = try? Docker.viewerURL(name) { NSWorkspace.shared.open(url) }
        }
    }

    static func run(_ arguments: [String]) {
        Task.detached { _ = try? Docker.run(arguments) }
    }
}

/// View ▸ Compact Sidebar: one avatar per session, grouped by folder, with
/// status badges; hover for the name, click to switch, double-click to fill
/// the screen.
private struct CompactRail: View {
    @Bindable var store: SessionStore
    var onOpenFullScreen: (Session.ID) -> Void
    var onNewSession: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(groups, id: \.0) { _, sessions in
                    VStack(spacing: 8) {
                        ForEach(sessions) { session in
                            let selected = session.id == store.selectedID
                            AgentAvatar(session: session, size: store.depth(of: session) > 0 ? 26 : 30)
                                .padding(5)
                                .background(RoundedRectangle(cornerRadius: 9)
                                    .fill(selected ? Color.white.opacity(0.12) : .clear))
                                .overlay(RoundedRectangle(cornerRadius: 9)
                                    .stroke(selected ? Color.white.opacity(0.25) : .clear, lineWidth: 1))
                                .overlay(alignment: .topTrailing) {
                                    if store.unreadCount(session) > 0 || store.userUnreadCount(session) > 0 {
                                        Circle().fill(Color(red: 0.93, green: 0.73, blue: 0.30)).frame(width: 7, height: 7)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { onOpenFullScreen(session.id) }
                                .onTapGesture { store.select(session.id) }
                                .help("\(session.title): \(session.activity.label)")
                        }
                    }
                    Divider().frame(width: 28)
                }
                Button(action: onNewSession) { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("New session (⌘T)")
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
        }
    }

    /// Folders in sidebar order, then sessions outside folders.
    private var groups: [(String, [Session])] {
        var result: [(String, [Session])] = store.folders.map { f in
            (f.id.uuidString, store.sessions.filter { $0.folderID == f.id && !store.isHidden($0) })
        }
        result.append(("other", store.sessions.filter { $0.folderID == nil && !store.isHidden($0) }))
        return result.filter { !$0.1.isEmpty }
    }
}
