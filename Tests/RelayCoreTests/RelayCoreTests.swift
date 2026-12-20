import Foundation
import Testing
@testable import RelayCore

// MARK: - Shell marks

@Suite struct ShellMarkTests {
    @Test func parsesPromptAndInputMarks() {
        #expect(ShellMark(payload: "A") == .promptStart)
        #expect(ShellMark(payload: "A;k=i") == .promptStart)
        #expect(ShellMark(payload: "B") == .inputStart)
    }

    @Test func parsesCommandLineFromKittyOption() {
        #expect(ShellMark(payload: "C;cmdline_url=git%20commit%20-m%20%22h%C3%A9llo%3B%22")
                == .commandStart(commandLine: "git commit -m \"héllo;\""))
        #expect(ShellMark(payload: "C") == .commandStart(commandLine: nil))
    }

    @Test func parsesExitStatus() {
        #expect(ShellMark(payload: "D;0") == .commandEnd(exitCode: 0))
        #expect(ShellMark(payload: "D;130") == .commandEnd(exitCode: 130))
        #expect(ShellMark(payload: "D") == .commandEnd(exitCode: nil))
    }

    @Test func rejectsUnknownMarks() {
        #expect(ShellMark(payload: "Z") == nil)
        #expect(ShellMark(payload: "") == nil)
    }

    @Test func decodesOSC7Directories() {
        #expect(directory(fromOSC7: "file://mac.local/Users/me/My%20Code") == "/Users/me/My Code")
        #expect(directory(fromOSC7: "/tmp/x") == "/tmp/x")
        #expect(directory(fromOSC7: "garbage") == nil)
    }
}

// MARK: - Agent detection

@Suite struct AgentCatalogTests {
    func agent(_ line: String) -> String? { AgentCatalog.agent(forCommandLine: line)?.command }

    @Test func recognisesPlainAgents() {
        #expect(agent("claude") == "claude")
        #expect(agent("codex --full-auto") == "codex")
        #expect(agent("  gemini  ") == "gemini")
    }

    @Test func seesThroughWrappersAndAssignments() {
        #expect(agent("ANTHROPIC_LOG=debug claude") == "claude")
        #expect(agent("npx -y @openai/codex@latest") == "codex")
        #expect(agent("npx @anthropic-ai/claude-code") == "claude")
        #expect(agent("pnpm dlx @google/gemini-cli") == "gemini")
        #expect(agent("sudo -E time ~/bin/claude --resume") == "claude")
        #expect(agent("caffeinate -i codex") == "codex")
    }

    @Test func ignoresOtherCommands() {
        #expect(agent("ls -la") == nil)
        #expect(agent("git commit -m 'claude'") == nil)
        #expect(agent("echo claude") == nil)
        #expect(agent("") == nil)
        #expect(agent("FOO=bar") == nil)
        #expect(agent("cat claude.md | claude") == nil, "only the first command of a pipeline counts")
    }

    @Test func recognisesAssignmentsStrictly() {
        #expect(AgentCatalog.isAssignment("A=1"))
        #expect(AgentCatalog.isAssignment("_X9=a=b"))
        #expect(!AgentCatalog.isAssignment("=x"))
        #expect(!AgentCatalog.isAssignment("9A=1"))
        #expect(!AgentCatalog.isAssignment("--model=opus"))
        #expect(!AgentCatalog.isAssignment("./x=y"))
    }
}

// MARK: - Activity tracking

@Suite struct ActivityTrackerTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    @Test func plainCommandRunsAndFinishesQuietlyWhenFocused() {
        var tracker = ActivityTracker()
        tracker.isFocused = true
        tracker.handle(.commandStarted("make", at: at(0)))
        #expect(tracker.activity == .running(command: "make"))
        let effects = tracker.handle(.commandFinished(exitCode: 0, at: at(30)))
        #expect(effects.isEmpty)
        #expect(tracker.activity == .idle)
        #expect(tracker.blocks.count == 1)
        #expect(tracker.blocks[0].exitCode == 0)
        #expect(tracker.blocks[0].duration == 30)
        #expect(!tracker.needsAttention)
    }

    @Test func longUnfocusedCommandNotifies() {
        var tracker = ActivityTracker()
        tracker.handle(.directoryChanged(NSHomeDirectory() + "/code"))
        tracker.handle(.commandStarted("cargo build", at: at(0)))
        let effects = tracker.handle(.commandFinished(exitCode: 101, at: at(12)))
        #expect(effects == [.notify(title: "cargo build failed (exit 101)", body: "~/code")])
        #expect(tracker.needsAttention)
        tracker.isFocused = true
        #expect(!tracker.needsAttention, "focusing clears attention")
    }

    @Test func shortUnfocusedCommandDoesNotNotify() {
        var tracker = ActivityTracker()
        tracker.handle(.commandStarted("ls", at: at(0)))
        #expect(tracker.handle(.commandFinished(exitCode: 0, at: at(1))).isEmpty)
    }

    @Test func agentGoesQuietThenResumes() {
        var tracker = ActivityTracker()
        tracker.handle(.commandStarted("claude", at: at(0)))
        let claude = AgentCatalog.agent(forCommandLine: "claude")!
        #expect(tracker.activity == .agentWorking(claude))
        tracker.handle(.output(at: at(10)))
        #expect(tracker.handle(.tick(at(12))).isEmpty, "not quiet yet")
        let effects = tracker.handle(.tick(at(16)))
        #expect(tracker.activity == .agentWaiting(claude, reason: ActivityTracker.quietReason))
        #expect(effects.count == 1, "unfocused quiet agent notifies once")
        #expect(tracker.handle(.tick(at(30))).isEmpty, "no repeat notification")
        tracker.handle(.output(at: at(31)))
        #expect(tracker.activity == .agentWorking(claude))
    }

    @Test func agentQuietRightAfterStartDoesNotNotify() {
        var tracker = ActivityTracker()
        tracker.handle(.commandStarted("codex", at: at(0)))
        tracker.handle(.output(at: at(1)))
        #expect(tracker.handle(.tick(at(7))).isEmpty)
        #expect(tracker.activity.agent != nil)
        if case .agentWaiting = tracker.activity {} else { Issue.record("expected waiting") }
    }

    @Test func focusedAgentChangesStateWithoutNotifying() {
        var tracker = ActivityTracker()
        tracker.isFocused = true
        tracker.handle(.commandStarted("claude", at: at(0)))
        tracker.handle(.output(at: at(5)))
        #expect(tracker.handle(.tick(at(20))).isEmpty)
        #expect(tracker.handle(.notification(title: "Claude Code", body: "Approve edit?")).isEmpty)
        #expect(tracker.activity == .agentWaiting(AgentCatalog.known[0], reason: "Claude Code: Approve edit?"))
    }

    @Test func agentNotificationNotifiesWhenUnfocused() {
        var tracker = ActivityTracker()
        tracker.handle(.commandStarted("claude", at: at(0)))
        let effects = tracker.handle(.notification(title: "", body: "Claude needs your permission"))
        #expect(effects == [.notify(title: "Claude Code", body: "Claude needs your permission")])
        #expect(tracker.needsAttention)
    }

    @Test func reportedStatusDrivesAgentState() {
        var tracker = ActivityTracker()
        tracker.handle(.commandStarted("codex", at: at(0)))
        let codex = AgentCatalog.agent(forCommandLine: "codex")!
        let effects = tracker.handle(.reported(.blocked(reason: "Approve command")))
        #expect(tracker.activity == .agentWaiting(codex, reason: "Approve command"))
        #expect(effects.count == 1)
        tracker.handle(.reported(.working))
        #expect(tracker.activity == .agentWorking(codex))
    }

    @Test func agentExitNotifiesWhenUnfocused() {
        var tracker = ActivityTracker()
        tracker.handle(.commandStarted("claude -p 'fix'", at: at(0)))
        let effects = tracker.handle(.commandFinished(exitCode: 0, at: at(2)))
        #expect(effects.first == .notify(title: "Claude Code finished", body: ""))
    }

    @Test func bellOnlyMattersWhenUnfocused() {
        var tracker = ActivityTracker()
        tracker.isFocused = true
        #expect(tracker.handle(.bell).isEmpty)
        tracker.isFocused = false
        tracker.handle(.bell)
        #expect(tracker.needsAttention)
    }

    @Test func duplicateMarksFromPromptThemesAreIgnored() {
        // Relay's C (with text), then powerlevel10k's bare C; then Relay's D,
        // then p10k's D after the next prompt.
        var tracker = ActivityTracker()
        tracker.handle(.commandStarted("false", at: at(0)))
        tracker.handle(.commandStarted(nil, at: at(0)))
        tracker.handle(.commandFinished(exitCode: 1, at: at(1)))
        tracker.handle(.commandFinished(exitCode: 1, at: at(1)))
        #expect(tracker.blocks.count == 1)
        #expect(tracker.blocks[0].command == "false")
        #expect(tracker.blocks[0].exitCode == 1)
        #expect(tracker.activity == .idle)
    }

    @Test func bareCommandMarkStillStartsABlock() {
        var tracker = ActivityTracker()
        tracker.handle(.commandStarted(nil, at: at(0)))
        #expect(tracker.blocks.count == 1)
    }

    @Test func startWithoutEndClosesPreviousBlock() {
        var tracker = ActivityTracker()
        tracker.handle(.commandStarted("a", at: at(0)))
        tracker.handle(.commandStarted("b", at: at(3)))
        #expect(tracker.blocks.map(\.isRunning) == [false, true])
        #expect(tracker.blocks[0].exitCode == nil)
    }

    @Test func blocksAreCapped() {
        var tracker = ActivityTracker()
        for i in 0..<(ActivityTracker.maximumBlocks + 5) {
            tracker.handle(.commandStarted("echo \(i)", at: at(Double(i))))
            tracker.handle(.commandFinished(exitCode: 0, at: at(Double(i) + 0.5)))
        }
        #expect(tracker.blocks.count == ActivityTracker.maximumBlocks)
        #expect(tracker.blocks.first?.command == "echo 5")
    }

    @Test func priorityOrdersWaitingFirst() {
        let a = AgentCatalog.known[0]
        #expect(Activity.agentWaiting(a, reason: "").priority > Activity.agentWorking(a).priority)
        #expect(Activity.agentWorking(a).priority > Activity.running(command: "x").priority)
        #expect(Activity.running(command: "x").priority > Activity.idle.priority)
    }
}

// MARK: - Git

@Suite struct GitTests {
    @Test func slugs() {
        #expect(Git.slug("Fix login bug!") == "fix-login-bug")
        #expect(Git.slug("  --Ünïcode  name-- ") == "n-code-name")
        #expect(Git.slug("???") == "")
        #expect(Git.slug(String(repeating: "a", count: 60)).count == 40)
    }

    @Test func worktreePathIsASiblingFolder() {
        #expect(Git.worktreePath(repositoryRoot: "/src/app", slug: "fix") == "/src/app.worktrees/fix")
    }

    @Test func parsesNumstatAndNameStatus() {
        let numstat = "3\t1\tSources/a.swift\0" + "10\t0\tnew.txt\0" + "0\t7\told.txt\0" + "-\t-\timg.png\0"
        let status = "M\0Sources/a.swift\0A\0new.txt\0D\0old.txt\0M\0img.png\0"
        let changes = Git.parse(numstatZ: numstat, nameStatusZ: status)
        #expect(changes == [
            FileChange(path: "Sources/a.swift", added: 3, removed: 1, kind: .modified),
            FileChange(path: "new.txt", added: 10, removed: 0, kind: .added),
            FileChange(path: "old.txt", added: 0, removed: 7, kind: .deleted),
            FileChange(path: "img.png", added: 0, removed: 0, kind: .binary),
        ])
    }

    @Test func realRepositoryChangesAndWorktree() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("relay-git-\(UUID().uuidString)")
        let repo = base.appendingPathComponent("app")
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let git = Git()
        let dir = repo.path
        _ = try await git.run(["init", "-q", "-b", "main"], in: dir)
        _ = try await git.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "root"], in: dir)
        try "one\ntwo\n".write(to: repo.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        _ = try await git.run(["add", "tracked.txt"], in: dir)
        _ = try await git.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "add"], in: dir)
        try "one\nTWO\nthree\n".write(to: repo.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try "hi\n".write(to: repo.appendingPathComponent("new file.txt"), atomically: true, encoding: .utf8)

        let root = await git.repositoryRoot(for: dir)
        #expect(root.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
                == repo.resolvingSymlinksInPath().path)
        #expect(await git.branch(in: dir) == "main")

        let changes = try await git.changes(in: dir)
        #expect(changes.contains(FileChange(path: "tracked.txt", added: 2, removed: 1, kind: .modified)))
        #expect(changes.contains(FileChange(path: "new file.txt", added: 1, removed: 0, kind: .untracked)), "a new file counts its lines")

        let untrackedDiff = try await git.diff(file: changes.first { $0.kind == .untracked }!, in: dir)
        #expect(untrackedDiff.contains("+hi"))
        let trackedDiff = try await git.diff(file: changes.first { $0.kind == .modified }!, in: dir)
        #expect(trackedDiff.contains("+TWO") && trackedDiff.contains("-two"))

        let worktree = try await git.createWorktree(repositoryRoot: dir, name: "Fix Bug")
        #expect(worktree.hasSuffix("app.worktrees/fix-bug"))
        #expect(fm.fileExists(atPath: worktree + "/tracked.txt"))
        #expect(await git.branch(in: worktree) == "relay/fix-bug")
        await #expect(throws: GitError.self) {
            try await git.createWorktree(repositoryRoot: dir, name: "fix bug")
        }
    }

    @Test func notARepository() async {
        let dir = FileManager.default.temporaryDirectory.path
        #expect(await Git().repositoryRoot(for: dir) == nil)
    }
}

// MARK: - Shell integration

@Suite struct ShellIntegrationTests {
    let dir = URL(fileURLWithPath: "/tmp/relay-int")

    @Test func zshGetsIntegrationAndKeepsUserZdotdir() {
        let env = ShellIntegration.environment(
            base: ["ZDOTDIR": "/Users/me/.config/zsh", "TERM_SESSION_ID": "x", "HOME": "/Users/me",
                   "WARP_IS_LOCAL_SHELL_SESSION": "1", "CLAUDECODE": "1", "RELAY_INTEGRATION_LOADED": "1"],
            shell: "/bin/zsh", integrationDirectory: dir, loginPath: "/opt/homebrew/bin:/usr/bin")
        #expect(env["ZDOTDIR"] == "/tmp/relay-int")
        #expect(env["RELAY_ORIG_ZDOTDIR"] == "/Users/me/.config/zsh")
        #expect(env["RELAY_SHELL_INTEGRATION"] == "/tmp/relay-int/relay.zsh")
        #expect(env["TERM_PROGRAM"] == "Relay")
        #expect(env["TERM_SESSION_ID"] == nil)
        #expect(env["WARP_IS_LOCAL_SHELL_SESSION"] == nil)
        #expect(env["CLAUDECODE"] == nil)
        #expect(env["RELAY_INTEGRATION_LOADED"] == nil)
        #expect(env["PATH"] == "/opt/homebrew/bin:/usr/bin")
    }

    @Test func otherShellsKeepTheirZdotdirUntouched() {
        let env = ShellIntegration.environment(base: ["ZDOTDIR": "/z"], shell: "/bin/bash",
                                               integrationDirectory: dir, loginPath: nil)
        #expect(env["ZDOTDIR"] == "/z")
    }

    @Test func otherShellsRunWithoutIntegration() {
        let env = ShellIntegration.environment(base: [:], shell: "/bin/bash",
                                               integrationDirectory: dir, loginPath: nil)
        #expect(env["ZDOTDIR"] == nil)
        #expect(env["RELAY_SHELL_INTEGRATION"] == nil)
        #expect(env["TERM"] == "xterm-256color")
    }
}
