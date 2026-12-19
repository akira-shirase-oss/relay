import AppKit
import SwiftUI
import RelayCore

/// The Review inbox (PRD 1): finished agent work, one place to check it.
struct ReviewView: View {
    @Bindable var store: SessionStore
    var openSession: (Session.ID) -> Void
    @State private var selection: UUID?
    @State private var diffFile: FileChange?
    @State private var busy = false
    @State private var message: String?

    private var items: [ReviewItem] { store.review.open }
    private var current: ReviewItem? { items.first { $0.id == selection } ?? items.first }

    var body: some View {
        HStack(spacing: 0) {
            list.frame(width: 300)
            Divider()
            if let item = current { detail(item) } else { emptyState }
        }
        .background(Color(nsColor: Theme.background))
        .sheet(item: $diffFile) { file in
            if let item = current {
                DiffSheet(file: file, load: {
                    (try? await Git().diff(file: file, in: item.directory)) ?? ""
                }) { diffFile = nil }
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Review").font(.system(size: 18, weight: .semibold))
                Spacer()
                Text("\(items.count) waiting").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(16)
            List(items, selection: $selection) { item in
                HStack(spacing: 9) {
                    if let session = store.session(forReview: item) {
                        AgentAvatar(session: session, size: 22)
                    } else {
                        Image(systemName: "tray").frame(width: 22)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.sessionTitle).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text("\(item.files.count) files  +\(item.added) −\(item.removed)" + (item.state == .sentBack ? "  · sent back" : ""))
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    checksBadge(item)
                }
                .padding(.vertical, 3)
                .tag(item.id)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder private func checksBadge(_ item: ReviewItem) -> some View {
        if let passed = item.checksPassed {
            Image(systemName: passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(passed ? DiffColors.added : DiffColors.removed)
                .help(passed ? "Checks passed" : "Checks failed")
        }
    }

    private func detail(_ item: ReviewItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.sessionTitle).font(.system(size: 17, weight: .semibold))
                        Text([item.agent, item.worktree != nil ? "worktree \(item.branch ?? "")" : item.branch,
                              ActivityTracker.shortPath(item.directory), item.finishedAt.formatted(date: .omitted, time: .shortened)]
                                .compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open Session") { store.session(forReview: item).map { openSession($0.id) } }
                        .disabled(store.session(forReview: item) == nil)
                }
                actions(item)
                if let message { Text(message).font(.system(size: 12)).foregroundStyle(.secondary) }

                section("What the agent says") {
                    Text(item.summary?.isEmpty == false ? item.summary! : "No summary (Relay's hooks give the agent's own summary here).")
                        .font(.system(size: 12.5)).textSelection(.enabled)
                        .foregroundStyle(item.summary == nil ? .secondary : .primary)
                }
                if let output = item.checksOutput {
                    section(item.checksPassed == true ? "Checks passed" : "Checks failed") {
                        Text(String(output.suffix(3_000))).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    }
                }
                section("Files (\(item.files.count))") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(item.files) { file in
                            Button { diffFile = file } label: {
                                HStack {
                                    Text(file.path).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.head)
                                    Spacer()
                                    switch file.kind {
                                    case .untracked: Text("new").foregroundStyle(DiffColors.added)
                                    case .added where file.added == 0: Text("new").foregroundStyle(DiffColors.added)
                                    case .deleted where file.removed == 0: Text("deleted").foregroundStyle(DiffColors.removed)
                                    case .binary: Text("binary").foregroundStyle(.secondary)
                                    default:
                                        Text("+\(file.added)").foregroundStyle(DiffColors.added)
                                        Text("−\(file.removed)").foregroundStyle(DiffColors.removed)
                                    }
                                }
                                .font(.system(size: 11, design: .monospaced))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 760, alignment: .leading)
        }
    }

    private func actions(_ item: ReviewItem) -> some View {
        HStack(spacing: 8) {
            if item.worktree != nil {
                Button("Merge") {
                    afterSecretCheck(item, action: "Merge") { run { try await store.mergeReview(item) } }
                }
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Commit…") {
                    afterSecretCheck(item, action: "Commit") {
                        let suggested = item.summary.map { String($0.split(whereSeparator: \.isNewline).first ?? "").prefix(72) }.map(String.init)
                        guard let text = prompt("Commit these \(item.files.count) file(s)", detail: "Commit message:",
                                                initial: suggested ?? "Changes by \(item.sessionTitle)") else { return }
                        run { try await store.commitReview(item, message: text) }
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            Button("Send Back…") {
                guard let text = prompt("Send back to \(item.sessionTitle)", detail: "Your comment is typed into the agent's session as a prompt:",
                                        initial: "") else { return }
                store.sendBack(item, comment: text)
                message = "Sent back to \(item.sessionTitle)."
            }
            .disabled(store.session(forReview: item) == nil)
            Button(item.worktree != nil ? "Discard…" : "Set Aside…") {
                let alert = NSAlert()
                alert.messageText = item.worktree != nil ? "Discard this worktree?" : "Set these changes aside?"
                alert.informativeText = item.worktree != nil
                    ? "Deletes the worktree and its branch \(item.branch ?? ""). Unmerged work in it is lost."
                    : "Runs git stash in \(ActivityTracker.shortPath(item.directory)): the \(item.files.count) changed file(s) are put aside and can be brought back with git stash pop."
                alert.addButton(withTitle: item.worktree != nil ? "Discard" : "Set Aside")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                run { try await store.discardReview(item) }
            }
            Spacer()
            Button("Dismiss") { store.resolveReview(item, as: .committed); message = nil }
                .help("Remove from the inbox without changing anything")
        }
        .disabled(busy)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.045)))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray").font(.system(size: 28)).foregroundStyle(.tertiary)
            Text("Nothing to review").font(.system(size: 14, weight: .medium))
            Text("When an agent finishes a turn with changes, its work shows up here.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Checks what the action would add for secrets (PRD 7). With findings,
    /// `proceed` runs only after the user confirms; Return cancels.
    private func afterSecretCheck(_ item: ReviewItem, action: String, _ proceed: @escaping () -> Void) {
        busy = true
        message = "Checking the changes for secrets…"
        Task {
            let result = await Result { try await store.scanReview(item) }
            busy = false
            message = nil
            switch result {
            case .failure(let error):
                guard SecretsAlert.couldNotCheck(error, action: action) else { return }
            case .success(let report) where SecretsAlert.needed(report):
                let detail = "These look like keys or passwords in the lines this \(action.lowercased()) would add. "
                    + "Values are shown masked. Remove them, or move them to a file git ignores, before you \(action.lowercased())."
                guard SecretsAlert.ask(report, in: "these changes", detail: detail, buttons: ["\(action) Anyway"]) == 0 else {
                    message = "Not \(action == "Merge" ? "merged" : "committed"): possible secrets in the changes."
                    return
                }
            case .success:
                break
            }
            proceed()
        }
    }

    private func run(_ body: @escaping () async throws -> String) {
        busy = true
        Task {
            do { message = try await body() } catch { message = "\(error)" }
            busy = false
        }
    }

    private func prompt(_ title: String, detail: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
