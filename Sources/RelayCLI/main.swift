// `relay`: the command-line side of Relay. Installed inside the app at
// Contents/Helpers/relay and put on PATH for every Relay session.
import Foundation
import RelayCore

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(value) { print(String(decoding: data, as: UTF8.self)) }
}

let environment = ProcessInfo.processInfo.environment
let socketPath = ControlSocket.path(environment: environment)

func call(_ request: ControlRequest) -> ControlResponse {
    do {
        let response = try ControlSocket.send(request, to: socketPath)
        if !response.ok { fail("relay: \(response.error ?? "failed")") }
        return response
    } catch {
        fail("relay: \(error)")
    }
}

/// Asks Relay which session KEY names (number, id, title or agent), the same
/// way every other command matches it, and returns that session.
func resolve(_ key: String, for command: String) -> SessionInfo {
    do {
        let response = try ControlSocket.send(ControlRequest(command: .read, session: key, lines: 1), to: socketPath)
        if response.ok, let info = response.session { return info }
        fail("relay \(command): \(response.error ?? "no session \(key)")")
    } catch {
        fail("relay: \(error)")
    }
}

let cwd = FileManager.default.currentDirectoryPath
let projectRoot = WorkflowLibrary.projectRoot(for: cwd)

let action: CLIAction
do {
    action = try CommandLineParser.parse(Array(CommandLine.arguments.dropFirst()), environment: environment)
} catch {
    fail("\(error)\n\nRun `relay help` for usage.", code: 2)
}

switch action {
case .help:
    print(CommandLineParser.usage)

case .version:
    print("relay \(RelayVersion.current)")

case .request(let request, let json):
    let response = call(request)
    if json { printJSON(response); exit(0) }
    switch request.command {
    case .new:
        if let s = response.session { print(s.id) }
    case .list:
        print(CommandLineParser.table(response.sessions ?? []))
    case .read:
        print(response.text ?? "", terminator: (response.text ?? "").hasSuffix("\n") ? "" : "\n")
    case .share:
        print("shared with the folder's board")
    case .reply:
        print(response.text ?? "")
    case .flags:
        if let flags = response.text, !flags.isEmpty { print(flags) }
    case .permission:
        break
    case .memory where request.kind == "export":
        guard let root = projectRoot, let text = response.text else { fail("relay memory export: not inside a project") }
        let url = URL(fileURLWithPath: root).appendingPathComponent(".relay/MEMORY.md")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { fail("relay: \(error.localizedDescription)") }
        print("wrote \(url.path)")
    case .review, .claim, .release, .claims, .checksLast, .remember, .memory, .forget, .usage:
        print(response.text ?? "")
    case .key:
        break
    case .message, .board, .inbox, .peers, .context:
        print(response.text ?? "", terminator: (response.text ?? "").hasSuffix("\n") ? "" : "\n")
    case .send, .focus, .notify, .run, .status:
        break
    case .folders:
        let folders = response.folders ?? []
        if folders.isEmpty { print("No folders. Create one with `relay folder new NAME`.") }
        for f in folders { print("\(f.name)\t\(f.directory ?? "-")") }
    case .newFolder:
        if let f = response.folders?.first { print("folder \(f.name)" + (f.directory.map { " → \($0)" } ?? "")) }
    case .removeFolder:
        if let f = response.folders?.first { print("removed folder \(f.name) (its sessions stay open)") }
    case .close:
        if let s = response.session { print("closed \(s.id)") }
    }

case .hook(let source, let payload, let then):
    let stdinData: Data? = source == "claude" ? FileHandle.standardInput.readDataToEndOfFile().prefix(1 << 20) : nil
    // Chained notify program (Codex allows only one): run it with the same
    // event, without waiting, whether or not this is a Relay session.
    if let program = then.first, let payload {
        let chained = Process()
        chained.executableURL = URL(fileURLWithPath: program.hasPrefix("/") ? program : "/usr/bin/env")
        chained.arguments = (program.hasPrefix("/") ? [] : [program]) + Array(then.dropFirst()) + [payload]
        try? chained.run()
    }
    // Called by the agent on every event: it must be quick and must never
    // fail, or the agent would show hook errors. Outside Relay it does nothing.
    guard let session = environment["RELAY_SESSION_ID"] else { exit(0) }
    let report: AgentHooks.Report?
    switch source {
    case "claude":
        report = stdinData.flatMap(AgentHooks.claude)
    case "codex":
        report = payload.flatMap { AgentHooks.codex(Data($0.utf8)) }
    default:
        report = nil
    }
    // PreToolUse: Relay decides (Settings > Agent Permissions). If Relay is
    // not running, print nothing: Claude then asks the user as usual.
    if source == "claude", let input = stdinData,
       let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
       object["hook_event_name"] as? String == "PreToolUse", let tool = object["tool_name"] as? String {
        var request = ControlRequest(command: .permission, session: session, text: tool)
        request.workingDirectory = object["cwd"] as? String
        request.message = (object["tool_input"]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .map { String(decoding: $0, as: UTF8.self) }
        if let reply = try? ControlSocket.send(request, to: socketPath, timeout: 3), let out = reply.text, !out.isEmpty {
            print(out)
        }
        exit(0)
    }
    if let report {
        if report.wantsContext {
            // Report status and fetch the folder's board in one round trip;
            // Claude adds the printed text to what it sees for this prompt.
            var request = ControlRequest(command: .context, session: session,
                                         state: report.state.isEmpty ? nil : report.state, agent: report.agent)
            request.conversation = report.conversation
            request.text = report.reason // the prompt's first line
            let reply = try? ControlSocket.send(request, to: socketPath, timeout: 2)
            if let context = reply?.text, !context.isEmpty {
                let event = report.state.isEmpty ? "SessionStart" : "UserPromptSubmit"
                print(AgentHooks.claudeContextOutput(event: event, context: context))
            }
        } else {
            var request = ControlRequest(command: .status, session: session, text: report.reason,
                                         state: report.state, agent: report.agent)
            request.conversation = report.conversation
            request.message = report.fullMessage
            // PostToolUse of an edit: tell Relay which file (collision guard).
            if let input = stdinData, let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
               object["hook_event_name"] as? String == "PostToolUse",
               ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(object["tool_name"] as? String ?? ""),
               let toolInput = object["tool_input"] as? [String: Any],
               let path = (toolInput["file_path"] ?? toolInput["notebook_path"]) as? String {
                let cwd = object["cwd"] as? String ?? FileManager.default.currentDirectoryPath
                request.paths = [path.hasPrefix("/") ? path : (cwd as NSString).appendingPathComponent(path)]
            }
            _ = try? ControlSocket.send(request, to: socketPath, timeout: 2)
        }
    }
    exit(0)

case .hooksInstall(let agent, let write):
    // The real binary, not a symlink, so the hook works whatever PATH the agent has.
    let path = executableURL.path
    let claudeDir = environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    let claudeSettings = claudeDir.appendingPathComponent("settings.json")
    let codexConfig = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml")

    func backup(_ url: URL) throws {
        let copy = url.appendingPathExtension("relay-backup")
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: url, to: copy)
        print("  backup: \(copy.path)")
    }

    if agent == nil || agent == "claude" {
        print("Claude Code (\(claudeSettings.path)): hooks for \(AgentHooks.claudeEvents.joined(separator: ", ")) running")
        print("  \(path) hook claude")
        if write {
            do {
                let data = (try? Data(contentsOf: claudeSettings)) ?? Data("{}".utf8)
                guard let settings = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    fail("relay: \(claudeSettings.path) is not a JSON object; not changed")
                }
                if let merged = AgentHooks.mergeClaudeSettings(settings, command: "\(path) hook claude") {
                    if FileManager.default.fileExists(atPath: claudeSettings.path) { try backup(claudeSettings) }
                    try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
                    let out = try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                    try out.write(to: claudeSettings, options: .atomic)
                    print("  added. New Claude Code sessions report their status to Relay.")
                } else {
                    print("  already installed.")
                }
            } catch {
                fail("relay: could not update \(claudeSettings.path): \(error.localizedDescription)")
            }
        }
    }
    if agent == nil || agent == "codex" {
        print("Codex (\(codexConfig.path)): notify = [\"\(path)\", \"hook\", \"codex\"]")
        if write {
            do {
                let toml = (try? String(contentsOf: codexConfig, encoding: .utf8)) ?? ""
                if let merged = try AgentHooks.mergeCodexConfig(toml, relayPath: path) {
                    if FileManager.default.fileExists(atPath: codexConfig.path) { try backup(codexConfig) }
                    try FileManager.default.createDirectory(at: codexConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try merged.write(to: codexConfig, atomically: true, encoding: .utf8)
                    print("  added. New Codex sessions report finished turns to Relay.")
                } else {
                    print("  already installed.")
                }
            } catch {
                fail("relay: \(error)")
            }
        }
    }
    if !write { print("\nRun with --write to add these (a backup of each file is kept).") }

case .sandbox(let command):
    runSandbox(command)

case .checks(let command):
    guard let root = projectRoot else { fail("relay checks: not inside a project (no .git or .relay folder)") }
    switch command {
    case .show:
        guard let config = ChecksConfig.load(root: root) else {
            print("No checks. Add one: relay checks set npm test --name tests [--send-back]"); exit(0)
        }
        for c in config.checks { print("\(c.name)\t\(c.command)\t(timeout \(Int(c.effectiveTimeout)) s)") }
        print("send failures back to the agent: \(config.sendFailuresBack == true ? "yes" : "no")")
    case .set(let name, let cmd, let sendBack):
        var config = ChecksConfig.load(root: root) ?? ChecksConfig(checks: [])
        config.checks.removeAll { $0.name == name }
        config.checks.append(.init(name: name, command: cmd))
        if sendBack { config.sendFailuresBack = true }
        do { try config.save(root: root) } catch { fail("relay: \(error.localizedDescription)") }
        print("saved \(ChecksConfig.url(root: root).path)")
    case .clear:
        try? FileManager.default.removeItem(at: ChecksConfig.url(root: root))
        print("checks removed")
    case .run:
        guard let config = ChecksConfig.load(root: root) else { fail("relay checks: none set (relay checks set …)") }
        let result = runAsync { await CheckRunner.run(config, in: root) }
        print(result.output)
        print(result.passed ? "PASSED" : (result.timedOut ? "TIMED OUT: " : "FAILED: ") + result.name)
        exit(result.passed ? 0 : 1)
    }

case .promptList:
    let prompts = PromptLibrary.load(from: PromptLibrary.url())
    if prompts.isEmpty { print("No saved prompts. Save one with `relay prompt save NAME TEXT`.") }
    for p in prompts { print("\(p.name)\t\(p.text.split(whereSeparator: \.isNewline).first ?? "")") }

case .promptSave(let name, let text):
    let url = PromptLibrary.url()
    do {
        try PromptLibrary.save(try PromptLibrary.saving(SavedPrompt(name: name, text: text), into: PromptLibrary.load(from: url)), to: url)
        print("saved prompt \(name)")
    } catch { fail("relay: \(error)") }

case .promptRemove(let name):
    let url = PromptLibrary.url()
    let prompts = PromptLibrary.load(from: url)
    guard PromptLibrary.find(name, in: prompts) != nil else { fail("relay: no prompt named \(name)") }
    do { try PromptLibrary.save(prompts.filter { $0.name.lowercased() != name.lowercased() }, to: url) } catch { fail("relay: \(error)") }
    print("removed prompt \(name)")

case .promptSend(let name, let session):
    guard let prompt = PromptLibrary.find(name, in: PromptLibrary.load(from: PromptLibrary.url())) else {
        fail("relay: no prompt named \(name)")
    }
    guard let session else { fail("relay prompt send: which session?") }
    _ = call(ControlRequest(command: .send, session: session, text: prompt.text))
    print("sent \(prompt.name)")

case .workflowHelp:
    print(CommandLineParser.workflowUsage)

case .workflowList(let json):
    let entries = WorkflowLibrary.entries(projectRoot: projectRoot)
    if json { printJSON(entries); exit(0) }
    if entries.isEmpty {
        print("No workflows yet. Save running sessions with `relay workflow save NAME --sessions 1,2`,")
        print("or write .relay/workflows/NAME.json (see `relay workflow help`).")
    }
    for e in entries {
        let steps = e.stepCount == 1 ? "1 step" : "\(e.stepCount) steps"
        let note = e.problem.map { "  ⚠ \($0)" } ?? (e.description.map { "  \($0)" } ?? "")
        print("\(e.name)\t\(e.scope.rawValue)\t\(steps)\(note)")
    }

case .workflowShow(let name):
    guard let entry = WorkflowLibrary.find(name, projectRoot: projectRoot) else { fail("relay: no workflow named \(name)") }
    print("# \(entry.path)")
    print((try? String(contentsOfFile: entry.path, encoding: .utf8)) ?? "")

case .workflowRemove(let name):
    guard let entry = WorkflowLibrary.find(name, projectRoot: projectRoot) else { fail("relay: no workflow named \(name)") }
    do { try FileManager.default.removeItem(atPath: entry.path) } catch { fail("relay: \(error.localizedDescription)") }
    print("removed \(entry.scope.rawValue) workflow \(entry.name)")

case .workflowRun(let name, let focus, let folder):
    guard let entry = WorkflowLibrary.find(name, projectRoot: projectRoot) else { fail("relay: no workflow named \(name)") }
    let workflow: Workflow
    do { workflow = try WorkflowLibrary.read(URL(fileURLWithPath: entry.path)) } catch { fail("relay: \(error)") }
    if let problem = workflow.problems().first { fail("relay: cannot run \(entry.name): \(problem)") }
    let resolved = workflow.resolved(base: WorkflowLibrary.base(for: entry, runFrom: cwd))
    let response = call(ControlRequest(command: .run, focus: focus, parent: environment["RELAY_SESSION_ID"],
                                       workflow: resolved, folder: folder))
    print(response.text ?? "started \(entry.name)")

case .workflowSave(let name, let keys, let scope, let description, let replace):
    let sessions = call(ControlRequest(command: .list)).sessions ?? []
    var steps: [Workflow.Step] = []
    for key in keys {
        let id = resolve(key, for: "workflow save").id
        guard let info = sessions.first(where: { $0.id == id }) else { fail("relay workflow save: no session \(key)") }
        let directory = info.directory.map { WorkflowLibrary.relativePath($0, to: projectRoot) }
        steps.append(Workflow.Step(title: info.title, directory: directory == "." ? nil : directory, command: info.command))
    }
    let workflow = Workflow(name: name, description: description, steps: steps)
    let target = scope ?? (projectRoot == nil ? .personal : .project)
    do {
        let file = try WorkflowLibrary.save(workflow, scope: target, projectRoot: projectRoot, replace: replace)
        print("saved \(target.rawValue) workflow \(Git.slug(name)) (\(steps.count) steps) to \(file.path)")
    } catch {
        fail("relay: \(error)")
    }

case .ask(let key, let prompt, let timeout):
    // Send, then require proof the agent took the prompt: it is seen working
    // or a new reply arrives. Never report success for a prompt left unsent.
    let session = resolve(key, for: "ask").id
    func find() -> SessionInfo? {
        call(ControlRequest(command: .list)).sessions?.first { $0.id == session }
    }
    guard let before = find() else { fail("relay ask: no session \(key) (see relay list)") }
    _ = call(ControlRequest(command: .send, session: session, text: prompt))
    let started = Date()
    let startLimit = min(timeout, 20)
    var sawWorking = false
    var sawReply = false
    while Date().timeIntervalSince(started) < timeout {
        Thread.sleep(forTimeInterval: 0.5)
        guard let now = find() else { fail("relay ask: session \(session) was closed") }
        if (now.replyCount ?? 0) > (before.replyCount ?? 0) { sawReply = true; break }
        if now.isBusy { sawWorking = true; continue }
        if sawWorking { break } // worked, now waiting again (no hooks: no reply text)
        if Date().timeIntervalSince(started) > startLimit {
            fail("relay ask: the agent never started working on the prompt (it may be sitting unsent in session \(session)); relay read \(session) shows the screen", code: 1)
        }
    }
    if sawReply, let reply = call(ControlRequest(command: .reply, session: session)).text {
        print(reply)
    } else if sawWorking, find().map({ !$0.isBusy }) == true {
        FileHandle.standardError.write(Data("relay ask: the agent finished; no reply text without Relay's hooks, so the screen follows\n".utf8))
        print(call(ControlRequest(command: .read, session: session, lines: 200)).text ?? "")
    } else {
        fail("relay ask: timed out after \(Int(timeout)) s (session \(session) is still working)", code: 124)
    }

case .inboxWait(let session, let from, let timeout):
    // Polls (one cheap request each half second) until a message arrives;
    // the request that finds it marks it read.
    var request = ControlRequest(command: .inbox, session: session)
    request.from = from
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        let response = call(request)
        if (response.count ?? 0) > 0 {
            print(response.text ?? "", terminator: (response.text ?? "").hasSuffix("\n") ? "" : "\n")
            exit(0)
        }
        if Date() >= deadline { fail("relay inbox: no message within \(Int(timeout)) s", code: 124) }
        Thread.sleep(forTimeInterval: 0.5)
    }

case .wait(let key, let timeout, let json, let startTimeout):
    let session = resolve(key, for: "wait").id
    // Done when the session was seen busy and is not any more, or when a
    // command finished just now (a fast command can end before we look).
    // Never "done" for a session where nothing started.
    let started = Date()
    var sawBusy = false
    while true {
        let response = call(ControlRequest(command: .list))
        guard let info = response.sessions?.first(where: { $0.id == session }) else {
            // Its shell exited and Relay closed it: report how it ended.
            if let closed = try? ControlSocket.send(ControlRequest(command: .read, session: session, lines: 1), to: socketPath),
               closed.ok, let info = closed.session {
                if json { printJSON(info) } else { print("exited\tclosed when its shell exited (status \(info.lastExitCode.map(String.init) ?? "unknown"))") }
                exit(info.lastExitCode ?? 0)
            }
            fail("relay wait: session \(session) was closed")
        }
        let finishedJustNow = info.lastFinishedAt.map { $0 > started.addingTimeInterval(-3) } ?? false
        if info.isBusy {
            sawBusy = true
        } else if sawBusy || finishedJustNow || info.state == "exited" {
            if json { printJSON(info) } else { print("\(info.state)\t\(info.detail)") }
            exit(info.state == "exited" ? 0 : info.lastExitCode ?? 0)
        } else if Date().timeIntervalSince(started) > startTimeout {
            fail("relay wait: nothing started in session \(session) within \(Int(startTimeout)) s (it is \(info.state)); was the command or prompt sent?", code: 3)
        }
        if let timeout, Date().timeIntervalSince(started) > timeout {
            fail("relay wait: timed out after \(Int(timeout))s (session is still \(info.state))", code: 124)
        }
        Thread.sleep(forTimeInterval: 0.4)
    }
}


// MARK: - relay sandbox

/// The Docker build context shipped in Relay.app (Contents/Resources/sandbox).
func sandboxContext() -> String {
    if let custom = environment["RELAY_SANDBOX_CONTEXT"] { return custom }
    return executableURL.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/sandbox").path
}

/// Runs docker with the terminal attached (for builds the user watches).
func dockerAttached(_ arguments: [String]) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["docker"] + arguments
    do { try process.run() } catch { fail("relay: could not run docker: \(error.localizedDescription)") }
    process.waitUntilExit()
    return process.terminationStatus
}

func runSandbox(_ command: SandboxCommand) {
    do {
        switch command {
        case .build:
            let context = sandboxContext()
            guard FileManager.default.fileExists(atPath: context + "/Dockerfile") else {
                fail("relay: no sandbox build files at \(context)")
            }
            print("Building \(SandboxSpec.image) (downloads Chromium, a desktop, Playwright MCP and the agent CLIs)…")
            exit(dockerAttached(["build", "--tag", SandboxSpec.image, context]))

        case .list:
            let all = try Docker.sandboxes()
            if all.isEmpty { print("No sandboxes. Create one with `relay sandbox new NAME`.") }
            for s in all { print("\(s.name)\t\(s.running ? "running" : "stopped")\t\(s.status)") }

        case .new(let name, let directory, let agent):
            guard Docker.imageExists else { fail("relay: build the sandbox image first: relay sandbox build") }
            if (try? Docker.run(["inspect", "relay-sb-\(name)", "--format", "{{.Id}}"])) != nil {
                fail("relay: a sandbox named \(name) exists (relay sandbox rm \(name))")
            }
            // The sandbox gets its own worktree, never the user's checkout.
            guard let root = runAsync({ await Git().repositoryRoot(for: directory) }) else {
                fail("relay: \(directory) is not in a git repository; the sandbox works on a worktree of one")
            }
            // Reuse the sandbox's worktree if it survived an earlier `rm`.
            let existing = Git.worktreePath(repositoryRoot: root, slug: Git.slug("sandbox-\(name)"))
            let worktree = FileManager.default.fileExists(atPath: existing) ? existing
                : try runAsyncThrowing { try await Git().createWorktree(repositoryRoot: root, name: "sandbox-\(name)") }
            let spec = SandboxSpec(name: name, workspace: worktree, viewerPort: Docker.freePort(),
                                   password: SandboxSpec.randomPassword())
            _ = try Docker.run(spec.runArguments)
            let inner = agent.flatMap(SandboxSpec.agentCommand)
            let response = call(ControlRequest(command: .new, title: "sandbox: \(name)",
                                               text: spec.shellCommand(running: inner), focus: true,
                                               parent: environment["RELAY_SESSION_ID"], folder: "Sandboxes",
                                               workingDirectory: worktree))
            print("sandbox \(name) is running (session \(response.session?.id ?? "?"))")
            print("  project: \(worktree) (branch relay/sandbox-\(name)); review it with Merge Worktree")
            print("  browser: relay sandbox browser \(name)   (watch the agent, or log in yourself)")

        case .browser(let name):
            let url = try Docker.viewerURL(name)
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = [url.absoluteString]
            try open.run()
            open.waitUntilExit()
            print("opened the \(name) desktop (local only)")

        case .stop(let name):
            _ = try Docker.run(["stop", "relay-sb-\(name)"])
            print("stopped \(name)")

        case .remove(let name, let keepHome):
            _ = try Docker.run(["rm", "--force", "relay-sb-\(name)"])
            if !keepHome { _ = try? Docker.run(["volume", "rm", "relay-sb-\(name)-home"]) }
            print("removed \(name)" + (keepHome ? " (kept its home: logins and browser profile)" : " and its home (logins, browser profile)"))
        }
    } catch {
        fail("relay: \(error)")
    }
}

/// Bridges the async git helpers into this synchronous command.
func runAsync<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> T {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task { box.value = await body(); done.signal() }
    done.wait()
    return box.value!
}

func runAsyncThrowing<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    let box = ResultBox<Result<T, Error>>()
    let done = DispatchSemaphore(value: 0)
    Task { do { box.value = .success(try await body()) } catch { box.value = .failure(error) }; done.signal() }
    done.wait()
    return try box.value!.get()
}

final class ResultBox<T>: @unchecked Sendable { var value: T? }
