import SwiftUI
import RelayCore

struct SidebarView: View {
    @Bindable var store: SessionStore
    var onNewSession: () -> Void
    var onOpenLauncher: () -> Void
    @State private var renaming: Session.ID?
    @State private var draftTitle = ""

    private var selection: Binding<Session.ID?> {
        Binding(get: { store.selectedID }, set: { store.select($0) })
    }

    var body: some View {
        List(selection: selection) {
            Section {
                ForEach(Array(store.sessions.enumerated()), id: \.element.id) { index, session in
                    row(session, index: index)
                        .tag(session.id)
                        .contextMenu {
                            Button("Rename…") { draftTitle = session.title; renaming = session.id }
                            Button("Close Session") { store.close(session) }
                        }
                }
            } header: {
                HStack {
                    Text("Sessions")
                    Spacer()
                    if waitingCount > 0 {
                        Text("\(waitingCount) waiting")
                            .foregroundStyle(Activity.agentWaiting(AgentCatalog.known[0], reason: "").tint)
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

    private var waitingCount: Int {
        store.sessions.filter { if case .agentWaiting = $0.activity { true } else { false } }.count
    }

    private func row(_ session: Session, index: Int) -> some View {
        HStack(spacing: 9) {
            Image(systemName: session.activity.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(session.activity.tint)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(session.title).lineLimit(1)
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
            if session.needsAttention {
                Circle().fill(Activity.agentWaiting(AgentCatalog.known[0], reason: "").tint)
                    .frame(width: 7, height: 7)
                    .help("Something happened here while you were away")
            } else if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)
        .help(session.activity.label)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                Button(action: onNewSession) {
                    Label("New", systemImage: "plus")
                }
                .help("New session (⌘T)")
                Spacer()
                Button(action: onOpenLauncher) {
                    Label("Start agent", systemImage: "command")
                }
                .help("Start an agent or run a command (⌘K)")
            }
            .buttonStyle(.borderless)
            .labelStyle(.titleAndIcon)
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
    }

    private var renameField: some View {
        TextField("Session name", text: $draftTitle)
            .textFieldStyle(.roundedBorder)
            .frame(width: 220)
            .padding(12)
            .onSubmit {
                if let id = renaming, let session = store.sessions.first(where: { $0.id == id }) {
                    store.rename(session, to: draftTitle)
                }
                renaming = nil
            }
    }
}
