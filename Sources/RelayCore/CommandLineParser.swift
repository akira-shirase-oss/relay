import Foundation

/// What a `relay …` invocation asks for.
public enum CLIAction: Equatable, Sendable {
    case request(ControlRequest, json: Bool)
    /// Polls until the session is no longer busy; exits with its status.
    case wait(session: String, timeout: TimeInterval?, json: Bool, startTimeout: TimeInterval = 10)
    case help
    case version
    case workflowList(json: Bool)
    case workflowShow(name: String)
    case workflowRun(name: String, focus: Bool, folder: String?)
    case workflowSave(name: String, sessions: [String], scope: WorkflowLibrary.Scope?,
                      description: String?, replace: Bool)
    case workflowRemove(name: String)
    case workflowHelp
    /// `relay hook claude|codex [JSON]`: never fails, never blocks the agent.
    case hook(source: String, payload: String?, then: [String])
    case hooksInstall(agent: String?, write: Bool)
    case sandbox(SandboxCommand)
    /// Send a prompt, wait for the agent's turn to end, print its full reply.
    case ask(session: String, prompt: String, timeout: TimeInterval)
    /// `relay inbox --wait`: block until a message arrives (optionally from
    /// one sender), print it and mark it read. Session nil: the user's inbox.
    case inboxWait(session: String?, from: String?, timeout: TimeInterval)
    case checks(ChecksCommand)
    case promptList
    case promptSave(name: String, text: String)
    case promptSend(name: String, session: String?)
    case promptRemove(name: String)
}

public struct CLIUsageError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

public enum CommandLineParser {
    public static let usage = """
    relay: control Relay sessions from the command line.

    Run inside a Relay session, or anywhere while Relay is open. Sessions opened
    this way appear in Relay's sidebar, so you can watch them, type into them and
    keep them after the command that opened them has finished.

    USAGE
      relay new [-d DIR] [-t TITLE] [--folder NAME] [--ssh HOST] [--focus] [--] [COMMAND...]
          Open a session (in DIR, default: the current folder) and run COMMAND.
          Opens in the background unless --focus is given. Prints the session id.
          --folder puts it in that sidebar folder (created if missing); without
          it, a session opened from inside Relay goes next to the one that asked.
          --ssh runs COMMAND (or a shell) on HOST over ssh, e.g. --ssh devbox -- claude.
      relay list [--json]
          List sessions: number, id, state, title and what each is doing.
      relay read [SESSION] [-n LINES]
          Print the last LINES (default 40) lines of a session's screen.
      relay send SESSION TEXT... [--no-enter]
          Type TEXT into a session, then press Return (a moment later, so agents
          do not treat it as a paste).
      relay key SESSION enter|esc|ctrl-c|tab|up|down|y|n…
          Press one key: submit, interrupt an agent (esc), stop a command (ctrl-c).
      relay ask SESSION PROMPT... [--timeout SECONDS]
          Send a prompt to an agent, wait for its turn to end, print its full reply.
      relay reply SESSION
          Print the agent's last full reply (needs Relay's hooks; see relay hooks).
      relay wait SESSION [--timeout SECONDS] [--start-timeout SECONDS]
          Wait until the session's command or agent stops (finishes, exits, or
          waits for input). Exits with the last command's status. If nothing
          starts within --start-timeout (default 10 s), exits 3 and says so.
      relay focus SESSION
          Show a session in Relay.
      relay notify [-s SESSION] TEXT...
          Mark a session as needing you and post a notification.
      relay close SESSION [--force]
          Close a session. Refuses while something is running unless --force.
      relay workflow list | show NAME | run NAME | save NAME --sessions 1,2 | rm NAME
          Saved sets of sessions you can start again. See `relay workflow help`.
      relay share TEXT...           (team) post a note to your folder's shared board
      relay board [-n N] [--folder NAME]
                                     read the board: notes and messages, newest last
      relay msg TO TEXT... [--deliver]
          Message sessions in your folder. TO: a number, an id, an agent name
          (codex, claude…), a title, all, or you (the user); comma-separate
          several. A number or id reaches a session in any folder. --deliver
          also types it into the recipient as soon as it waits for input
          (never into a permission or y/n question).
      relay inbox [--peek] [--from WHO] [--wait [--timeout SECONDS]]
          Your unread messages (marks them read); outside Relay, the
          messages agents sent you. --wait blocks until one arrives.
      relay peers                    the sessions in your folder: agent, state
      relay review                   finished agent work waiting in the Review inbox
      relay claim PATH... [--for 2h] reserve files or folders for this session; other
                                     agents' edits there are handed to the user
      relay release [PATH...]        end your claims (all of them without PATH)
      relay claims                   live claims and who holds them
      relay remember TEXT... [--kind decision|convention|warning|note] [--pin]
          Add to the project's memory, which every new agent here receives.
      relay memory [export]          list it (export writes .relay/MEMORY.md)
      relay forget ID                remove an entry (agents: only their own)
      relay usage                    tokens per agent session and limit status
      relay checks [show|run|last|set COMMAND... [--name N] [--send-back]|clear]
          Checks Relay runs after each agent turn that changed files, from
          .relay/checks.json in the project; --send-back types failures into the agent.
      relay status working|waiting|done [REASON...]
          Report this session's agent status (exact, instead of Relay's guess).
      relay hooks install claude|codex [--write]
          Show (or, with --write, add) the hook config that makes Claude Code
          or Codex report their status to Relay. Hooks do nothing outside Relay.
      relay prompt list | save NAME TEXT... | send NAME [SESSION] | rm NAME
          Saved prompts; send types one into a session (also from ⌘K).
      relay sandbox build | new NAME [-d DIR] [--agent claude|codex] | list
              | browser NAME | stop NAME | rm NAME [--keep-home]
          Isolated Linux machines (Docker) where agents run without permission
          prompts and share a real browser with you. new mounts a git worktree
          of DIR; browser opens the shared desktop so you can log in or take over.
      relay folder list | new NAME [-d DIR] | rm NAME
          Sidebar folders that group sessions. A folder linked to DIR starts its
          sessions there. Removing a folder keeps its sessions open.

    SESSION is a session's number (given when it opens, never reused), its id,
    its title or the agent running in it (claude, codex…), as `relay list`
    shows them. A title or agent name must name just one session. Numbers are
    stable; sidebar positions are not.
    Inside a Relay session it defaults to that session where it is optional.
    States: idle, running, working (agent), waiting (agent needs you), exited.

    EXAMPLES
      relay new -t "dev server" -- npm run dev
      relay new -t tests -- cargo test && relay wait 3
      relay read 3 -n 20
    """

    public static func parse(_ arguments: [String], environment: [String: String] = [:],
                             currentDirectory: String = FileManager.default.currentDirectoryPath) throws -> CLIAction {
        var args = arguments[...]
        guard let verb = args.popFirst() else { return .help }
        let here = environment["RELAY_SESSION_ID"]

        switch verb {
        case "help", "-h", "--help":
            return .help
        case "version", "--version", "-V":
            return .version

        case "new", "open":
            var request = ControlRequest(command: .new, focus: false, parent: here, workingDirectory: currentDirectory)
            var sshHost: String?
            var json = false
            loop: while let arg = args.first {
                switch arg {
                case "-d", "--dir": args.removeFirst(); request.directory = try value(&args, for: arg).expandingTilde(relativeTo: currentDirectory)
                case "-t", "--title": args.removeFirst(); request.title = try value(&args, for: arg)
                case "--focus", "-f": args.removeFirst(); request.focus = true
                case "--folder", "-F": args.removeFirst(); request.folder = try value(&args, for: arg)
                case "--ssh": args.removeFirst(); sshHost = try value(&args, for: arg)
                case "--json": args.removeFirst(); json = true
                case "--": args.removeFirst(); break loop
                default:
                    if arg.hasPrefix("-") { throw CLIUsageError(message: "relay new: unknown option \(arg)") }
                    break loop
                }
            }
            let command = args.joined(separator: " ")
            if let sshHost {
                // The command runs on the host; the local session runs ssh.
                request.text = SSH.command(host: sshHost, remote: command.isEmpty ? nil : command)
                request.title = request.title ?? (command.isEmpty ? sshHost : nil)
            } else {
                request.text = command.isEmpty ? nil : command
            }
            return .request(request, json: json)

        case "list", "ls":
            let json = args.contains("--json")
            if let extra = args.first(where: { $0 != "--json" }) {
                throw CLIUsageError(message: "relay list: unexpected argument \(extra)")
            }
            return .request(ControlRequest(command: .list), json: json)

        case "read":
            var request = ControlRequest(command: .read, session: here, lines: 40)
            var json = false
            while let arg = args.popFirst() {
                switch arg {
                case "-n", "--lines":
                    guard let n = Int(try value(&args, for: arg)), n > 0 else {
                        throw CLIUsageError(message: "relay read: -n needs a positive number")
                    }
                    request.lines = min(n, 10_000)
                case "--json": json = true
                default:
                    if arg.hasPrefix("-") { throw CLIUsageError(message: "relay read: unknown option \(arg)") }
                    request.session = arg
                }
            }
            guard request.session != nil else { throw CLIUsageError(message: "relay read: which session? (see relay list)") }
            return .request(request, json: json)

        case "send", "type":
            let noEnter = args.contains("--no-enter")
            args = args.filter { $0 != "--no-enter" }[...]
            guard let session = args.popFirst() else { throw CLIUsageError(message: "relay send: missing SESSION") }
            let text = args.joined(separator: " ")
            guard !text.isEmpty else {
                throw CLIUsageError(message: "relay send: missing TEXT (to press a key use relay key SESSION enter|esc|ctrl-c)")
            }
            var request = ControlRequest(command: .send, session: session, text: text)
            request.noEnter = noEnter ? true : nil
            return .request(request, json: false)

        case "key", "press":
            guard let session = args.popFirst(), let name = args.popFirst() else {
                throw CLIUsageError(message: "relay key SESSION KEY (\(TerminalKey.names.joined(separator: ", ")))")
            }
            guard TerminalKey.bytes[name.lowercased()] != nil else {
                throw CLIUsageError(message: "relay key: unknown key \(name); try \(TerminalKey.names.joined(separator: ", "))")
            }
            return .request(ControlRequest(command: .key, session: session, text: name.lowercased()), json: false)

        case "reply":
            guard let session = args.first(where: { !$0.hasPrefix("-") }) ?? here else {
                throw CLIUsageError(message: "relay reply SESSION")
            }
            return .request(ControlRequest(command: .reply, session: session), json: args.contains("--json"))

        case "ask":
            var timeout: TimeInterval = 600
            var rest: [String] = []
            while let arg = args.popFirst() {
                if arg == "--timeout" { timeout = TimeInterval(try value(&args, for: arg)) ?? 600 } else { rest.append(arg) }
            }
            guard rest.count >= 2 else { throw CLIUsageError(message: "relay ask SESSION PROMPT... [--timeout SECONDS]") }
            return .ask(session: rest[0], prompt: rest.dropFirst().joined(separator: " "), timeout: timeout)

        case "close", "rm", "kill":
            guard let session = args.first(where: { !$0.hasPrefix("-") }) else {
                throw CLIUsageError(message: "relay close: missing SESSION")
            }
            let force = args.contains("--force") || args.contains("-f")
            return .request(ControlRequest(command: .close, session: session, force: force), json: false)

        case "workflow", "workflows", "wf":
            return try parseWorkflow(&args)

        case "status":
            guard let state = args.popFirst(), ["working", "waiting", "done"].contains(state) else {
                throw CLIUsageError(message: "relay status: say working, waiting or done")
            }
            guard let here else { throw CLIUsageError(message: "relay status: run it inside a Relay session") }
            let reason = args.joined(separator: " ")
            return .request(ControlRequest(command: .status, session: here, text: reason.isEmpty ? nil : reason,
                                           state: state), json: false)

        case "share", "note":
            let text = args.joined(separator: " ")
            guard !text.isEmpty else { throw CLIUsageError(message: "relay share: missing TEXT") }
            return .request(ControlRequest(command: .share, session: here, text: text), json: false)

        case "board":
            var request = ControlRequest(command: .board, session: here, lines: 30)
            while let arg = args.popFirst() {
                switch arg {
                case "-n": request.lines = Int(try value(&args, for: arg)) ?? 30
                case "--folder": request.folder = try value(&args, for: arg)
                default: throw CLIUsageError(message: "relay board: unknown argument \(arg)")
                }
            }
            guard request.session != nil || request.folder != nil else {
                throw CLIUsageError(message: "relay board: run it inside a Relay session or pass --folder NAME")
            }
            return .request(request, json: false)

        case "msg", "message", "tell":
            var deliver = false
            var rest: [String] = []
            while let arg = args.popFirst() {
                if arg == "--deliver" { deliver = true } else { rest.append(arg) }
            }
            guard rest.count >= 2 else { throw CLIUsageError(message: "relay msg: usage: relay msg TO TEXT...") }
            return .request(ControlRequest(command: .message, session: here, text: rest.dropFirst().joined(separator: " "),
                                           recipients: rest[0], deliver: deliver), json: false)

        case "inbox":
            // Outside Relay it is the user's own inbox: what agents sent them.
            var request = ControlRequest(command: .inbox, session: here)
            var wait = false
            var timeout: TimeInterval = 600
            while let arg = args.popFirst() {
                switch arg {
                case "--peek": request.peek = true
                case "--wait", "-w": wait = true
                case "--timeout":
                    guard let t = TimeInterval(try value(&args, for: arg)), t > 0 else {
                        throw CLIUsageError(message: "relay inbox: --timeout takes seconds")
                    }
                    timeout = t
                case "--from": request.from = try value(&args, for: arg)
                default: throw CLIUsageError(message: "relay inbox: unknown argument \(arg)")
                }
            }
            if wait {
                guard request.peek != true else { throw CLIUsageError(message: "relay inbox: --wait marks what it prints read; drop --peek") }
                return .inboxWait(session: here, from: request.from, timeout: timeout)
            }
            return .request(request, json: false)

        case "peers", "team":
            guard let here else { throw CLIUsageError(message: "relay peers: run it inside a Relay session") }
            return .request(ControlRequest(command: .peers, session: here), json: args.contains("--json"))

        case "claim":
            var duration: Double?
            var paths: [String] = []
            while let arg = args.popFirst() {
                if arg == "--for" {
                    guard let d = parseDuration(try value(&args, for: arg)) else { throw CLIUsageError(message: "relay claim: --for takes 30m, 2h…") }
                    duration = d
                } else {
                    paths.append(arg.expandingTilde(relativeTo: currentDirectory))
                }
            }
            guard !paths.isEmpty else { throw CLIUsageError(message: "relay claim PATH... [--for 2h]") }
            guard let here else { throw CLIUsageError(message: "relay claim: run it inside a Relay session") }
            var request = ControlRequest(command: .claim, session: here)
            request.paths = paths
            request.duration = duration
            return .request(request, json: false)

        case "release", "unclaim":
            guard let here else { throw CLIUsageError(message: "relay release: run it inside a Relay session") }
            var request = ControlRequest(command: .release, session: here)
            let paths = args.filter { $0 != "--all" }.map { $0.expandingTilde(relativeTo: currentDirectory) }
            request.paths = paths.isEmpty ? nil : paths
            return .request(request, json: false)

        case "claims":
            return .request(ControlRequest(command: .claims), json: false)

        case "remember":
            var kind = "note"
            var pinned = false
            var words: [String] = []
            while let arg = args.popFirst() {
                switch arg {
                case "--kind":
                    let k = try value(&args, for: arg)
                    guard MemoryEntry.Kind(rawValue: k) != nil else { throw CLIUsageError(message: "--kind is decision, convention, warning or note") }
                    kind = k
                case "--pin": pinned = true
                default: words.append(arg)
                }
            }
            guard !words.isEmpty else { throw CLIUsageError(message: "relay remember TEXT... [--kind decision|convention|warning|note] [--pin]") }
            var request = ControlRequest(command: .remember, session: here, text: words.joined(separator: " "),
                                         workingDirectory: currentDirectory)
            request.kind = kind
            request.pinned = pinned
            return .request(request, json: false)

        case "memory":
            var request = ControlRequest(command: .memory, session: here, workingDirectory: currentDirectory)
            if args.first == "export" { request.kind = "export" }
            return .request(request, json: false)

        case "usage":
            return .request(ControlRequest(command: .usage), json: false)

        case "forget":
            guard let id = args.popFirst() else { throw CLIUsageError(message: "relay forget ID (see relay memory)") }
            return .request(ControlRequest(command: .forget, session: here, text: id, workingDirectory: currentDirectory), json: false)

        case "checks", "check":
            switch args.popFirst() {
            case nil, "show": return .checks(.show)
            case "run": return .checks(.run)
            case "last":
                guard let s = args.first ?? here else { throw CLIUsageError(message: "relay checks last [SESSION]") }
                return .request(ControlRequest(command: .checksLast, session: s), json: false)
            case "set", "add":
                var name = "checks"
                var sendBack = false
                var command: [String] = []
                while let arg = args.popFirst() {
                    if arg == "--name" { name = try value(&args, for: arg) } else if arg == "--send-back" { sendBack = true } else { command.append(arg) }
                }
                guard !command.isEmpty else { throw CLIUsageError(message: "relay checks set COMMAND... [--name N] [--send-back]") }
                return .checks(.set(name: name, command: command.joined(separator: " "), sendBack: sendBack))
            case "clear": return .checks(.clear)
            case let other?: throw CLIUsageError(message: "relay checks: unknown command '\(other)'")
            }

        case "review", "inbox-review":
            return .request(ControlRequest(command: .review), json: false)

        case "flags":
            // --lines: one flag per line, with the Relay primer (newer shells).
            let lines = args.first == "--lines"
            if lines { args.removeFirst() }
            guard let agent = args.popFirst() else { throw CLIUsageError(message: "relay flags [--lines] AGENT") }
            return .request(ControlRequest(command: .flags, session: lines ? here : nil, text: agent,
                                           workingDirectory: currentDirectory, state: lines ? "lines" : nil), json: false)

        case "hook":
            guard let source = args.popFirst() else { throw CLIUsageError(message: "relay hook: claude or codex") }
            // Codex appends the event JSON as the last argument; anything after
            // --then (before it) is the user's own notify program to chain.
            let payload = args.last
            var then: [String] = []
            if let i = args.firstIndex(of: "--then") {
                then = Array(args[args.index(after: i)..<args.index(before: args.endIndex)])
            }
            return .hook(source: source, payload: payload, then: then)

        case "hooks":
            let sub = args.popFirst()
            guard sub == nil || sub == "install" else { throw CLIUsageError(message: "relay hooks install claude|codex") }
            let agent = args.first { !$0.hasPrefix("-") }
            if let agent, !["claude", "codex"].contains(agent) {
                throw CLIUsageError(message: "relay hooks: Relay has hooks for claude and codex")
            }
            return .hooksInstall(agent: agent, write: args.contains("--write"))

        case "sandbox", "sb":
            return .sandbox(try SandboxCommand.parse(&args, currentDirectory: currentDirectory))

        case "prompt", "prompts":
            switch args.popFirst() {
            case nil, "list", "ls": return .promptList
            case "save", "add":
                guard let name = args.popFirst() else { throw CLIUsageError(message: "relay prompt save NAME TEXT...") }
                let text = args.joined(separator: " ")
                guard !text.isEmpty else { throw CLIUsageError(message: "relay prompt save: missing TEXT") }
                return .promptSave(name: name, text: text)
            case "send", "use":
                guard let name = args.popFirst() else { throw CLIUsageError(message: "relay prompt send NAME [SESSION]") }
                return .promptSend(name: name, session: args.popFirst() ?? here)
            case "rm", "remove", "delete":
                guard let name = args.popFirst() else { throw CLIUsageError(message: "relay prompt rm NAME") }
                return .promptRemove(name: name)
            case let other?:
                throw CLIUsageError(message: "relay prompt: unknown command '\(other)'")
            }

        case "folder", "folders":
            switch args.popFirst() {
            case nil, "list", "ls":
                return .request(ControlRequest(command: .folders), json: args.contains("--json"))
            case "new", "add", "create":
                var name: String?
                var directory: String?
                while let arg = args.popFirst() {
                    if arg == "-d" || arg == "--dir" {
                        directory = try value(&args, for: arg).expandingTilde(relativeTo: currentDirectory)
                    } else if name == nil {
                        name = arg
                    } else {
                        name! += " " + arg
                    }
                }
                guard let name else { throw CLIUsageError(message: "relay folder new: missing NAME") }
                return .request(ControlRequest(command: .newFolder, directory: directory, folder: name), json: false)
            case "rm", "remove", "delete":
                let name = args.joined(separator: " ")
                guard !name.isEmpty else { throw CLIUsageError(message: "relay folder rm: missing NAME") }
                return .request(ControlRequest(command: .removeFolder, folder: name), json: false)
            case let other?:
                throw CLIUsageError(message: "relay folder: unknown command '\(other)'")
            }

        case "focus", "show":
            guard let session = args.popFirst() ?? here else { throw CLIUsageError(message: "relay focus: missing SESSION") }
            return .request(ControlRequest(command: .focus, session: session), json: false)

        case "notify":
            var session = here
            if args.first == "-s" || args.first == "--session" {
                args.removeFirst()
                session = try value(&args, for: "-s")
            }
            let text = args.joined(separator: " ")
            guard !text.isEmpty else { throw CLIUsageError(message: "relay notify: missing TEXT") }
            guard session != nil else { throw CLIUsageError(message: "relay notify: run it inside Relay or pass -s SESSION") }
            return .request(ControlRequest(command: .notify, session: session, text: text), json: false)

        case "wait":
            var session: String?
            var timeout: TimeInterval?
            var startTimeout: TimeInterval = 10
            var json = false
            while let arg = args.popFirst() {
                switch arg {
                case "--start-timeout":
                    guard let t = TimeInterval(try value(&args, for: arg)), t >= 0 else {
                        throw CLIUsageError(message: "relay wait: --start-timeout needs seconds")
                    }
                    startTimeout = t
                case "--timeout", "-t":
                    guard let t = TimeInterval(try value(&args, for: arg)), t > 0 else {
                        throw CLIUsageError(message: "relay wait: --timeout needs a positive number of seconds")
                    }
                    timeout = t
                case "--json": json = true
                default:
                    if arg.hasPrefix("-") { throw CLIUsageError(message: "relay wait: unknown option \(arg)") }
                    session = arg
                }
            }
            guard let session else { throw CLIUsageError(message: "relay wait: missing SESSION") }
            return .wait(session: session, timeout: timeout, json: json, startTimeout: startTimeout)

        default:
            throw CLIUsageError(message: "relay: unknown command '\(verb)'. Try relay help.")
        }
    }

    public static let workflowUsage = """
    relay workflow: saved sets of sessions you can start again.

    A workflow is a JSON file. Project workflows live in <project>/.relay/workflows/
    (commit them with the repository); personal ones in
    ~/Library/Application Support/Relay/workflows/. A project workflow hides a
    personal one with the same name.

    USAGE
      relay workflow list [--json]
      relay workflow show NAME
      relay workflow run NAME [--focus] [--folder NAME]
          Open every step as a session, grouped in a sidebar folder (default:
          one named after the workflow). Relative directories start at the
          project root (personal workflows: the current folder).
      relay workflow save NAME --sessions 1,3,4 [--personal|--project]
                          [--description TEXT] [--replace]
          Save running sessions (their folder, title and the command they were
          opened with) as a workflow. Default: the project, if inside one.
      relay workflow rm NAME

    FILE FORMAT (agents can write this file directly)
      {
        "name": "dev",
        "description": "Install, then server, tests and an agent",
        "steps": [
          { "title": "install", "command": "npm install" },
          { "title": "server", "command": "npm run dev", "waitForPrevious": true },
          { "title": "tests", "command": "npm test -- --watch" },
          { "title": "agent", "command": "claude", "directory": "packages/api", "focus": true }
        ]
      }
      Every step field is optional. "waitForPrevious" starts the step only after
      the previous step's command has stopped. At most 20 steps.
    """

    private static func parseWorkflow(_ args: inout ArraySlice<String>) throws -> CLIAction {
        guard let sub = args.popFirst() else { return .workflowHelp }
        switch sub {
        case "help", "-h", "--help":
            return .workflowHelp
        case "list", "ls":
            return .workflowList(json: args.contains("--json"))
        case "show", "cat":
            guard let name = args.popFirst() else { throw CLIUsageError(message: "relay workflow show: missing NAME") }
            return .workflowShow(name: name)
        case "run", "start":
            guard let name = args.first else {
                throw CLIUsageError(message: "relay workflow run: missing NAME")
            }
            if name.hasPrefix("-") { throw CLIUsageError(message: "relay workflow run: NAME comes first") }
            var folder: String?
            if let i = args.firstIndex(of: "--folder"), args.index(after: i) < args.endIndex {
                folder = args[args.index(after: i)]
            }
            return .workflowRun(name: name, focus: args.contains("--focus"), folder: folder)
        case "rm", "remove", "delete":
            guard let name = args.popFirst() else { throw CLIUsageError(message: "relay workflow rm: missing NAME") }
            return .workflowRemove(name: name)
        case "save":
            var name: String?
            var sessions: [String] = []
            var scope: WorkflowLibrary.Scope?
            var description: String?
            var replace = false
            while let arg = args.popFirst() {
                switch arg {
                case "--sessions", "-s":
                    sessions += try value(&args, for: arg).split(separator: ",").map {
                        $0.trimmingCharacters(in: .whitespaces)
                    }.filter { !$0.isEmpty }
                case "--personal", "--global": scope = .personal
                case "--project": scope = .project
                case "--description", "-m": description = try value(&args, for: arg)
                case "--replace", "--force": replace = true
                default:
                    if arg.hasPrefix("-") { throw CLIUsageError(message: "relay workflow save: unknown option \(arg)") }
                    if name == nil { name = arg } else { sessions.append(arg) }
                }
            }
            guard let name else { throw CLIUsageError(message: "relay workflow save: missing NAME") }
            guard !sessions.isEmpty else {
                throw CLIUsageError(message: "relay workflow save: which sessions? (--sessions 1,2; see relay list)")
            }
            return .workflowSave(name: name, sessions: sessions, scope: scope, description: description, replace: replace)
        default:
            throw CLIUsageError(message: "relay workflow: unknown command '\(sub)'. Try relay workflow help.")
        }
    }

    private static func value(_ args: inout ArraySlice<String>, for option: String) throws -> String {
        guard let v = args.popFirst() else { throw CLIUsageError(message: "\(option) needs a value") }
        return v
    }

    /// Formats `relay list` for people.
    public static func table(_ sessions: [SessionInfo]) -> String {
        guard !sessions.isEmpty else { return "No sessions." }
        return sessions.map { s in
            let state = s.state.padding(toLength: 8, withPad: " ", startingAt: 0)
            let title = s.title.count > 24 ? String(s.title.prefix(23)) + "…" : s.title
            let folder = s.folder.map { "[\($0)] " } ?? ""
            return "\(s.number)\t\(s.id)\t\(state)\(title.padding(toLength: 25, withPad: " ", startingAt: 0))\(folder)\(s.detail)"
        }.joined(separator: "\n")
    }
}

extension String {
    func expandingTilde(relativeTo base: String) -> String {
        let expanded = (self as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return (expanded as NSString).standardizingPath }
        return ((base as NSString).appendingPathComponent(expanded) as NSString).standardizingPath
    }
}

public enum SandboxCommand: Equatable, Sendable {
    case build
    case new(name: String, directory: String, agent: String?)
    case list
    case browser(name: String)
    case stop(name: String)
    case remove(name: String, keepHome: Bool)

    static func parse(_ args: inout ArraySlice<String>, currentDirectory: String) throws -> SandboxCommand {
        switch args.popFirst() {
        case "build": return .build
        case nil, "list", "ls": return .list
        case "new", "create":
            var name: String?
            var directory = currentDirectory
            var agent: String?
            while let arg = args.popFirst() {
                switch arg {
                case "-d", "--dir":
                    guard let d = args.popFirst() else { throw CLIUsageError(message: "-d needs a folder") }
                    directory = d.expandingTilde(relativeTo: currentDirectory)
                case "--agent":
                    guard let a = args.popFirst(), SandboxSpec.agentCommand(a) != nil else {
                        throw CLIUsageError(message: "--agent takes claude or codex")
                    }
                    agent = a
                default:
                    if arg.hasPrefix("-") { throw CLIUsageError(message: "relay sandbox new: unknown option \(arg)") }
                    name = arg
                }
            }
            guard let raw = name, !SandboxSpec.cleanName(raw).isEmpty else {
                throw CLIUsageError(message: "relay sandbox new NAME [-d DIR] [--agent claude|codex]")
            }
            return .new(name: SandboxSpec.cleanName(raw), directory: directory, agent: agent)
        case "browser", "view", "open":
            guard let name = args.popFirst() else { throw CLIUsageError(message: "relay sandbox browser NAME") }
            return .browser(name: name)
        case "stop":
            guard let name = args.popFirst() else { throw CLIUsageError(message: "relay sandbox stop NAME") }
            return .stop(name: name)
        case "rm", "remove", "delete":
            guard let name = args.first(where: { !$0.hasPrefix("-") }) else { throw CLIUsageError(message: "relay sandbox rm NAME") }
            return .remove(name: name, keepHome: args.contains("--keep-home"))
        case let other?:
            throw CLIUsageError(message: "relay sandbox: unknown command '\(other)'")
        }
    }
}

public enum ChecksCommand: Equatable, Sendable {
    case show, run, clear
    case set(name: String, command: String, sendBack: Bool)
}
