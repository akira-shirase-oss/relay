import Foundation

/// What an agent started in a Relay session is told about Relay, so the user
/// never has to explain it: where it is, who else is working, and which
/// `relay` commands to use instead of what a plain terminal would need.
public enum RelayPrimer {
    public struct Peer: Equatable, Sendable {
        public var number: Int, name: String, agent: String?, state: String
        public init(number: Int, name: String, agent: String?, state: String) {
            self.number = number; self.name = name; self.agent = agent; self.state = state
        }
    }

    public static func text(number: Int, name: String, folder: String?, peers: [Peer], inSandbox: Bool = false) -> String {
        var lines = ["""
        # You are running inside Relay
        Relay is the terminal the user works in: a native macOS app for AI coding agents. \
        You are session #\(number) "\(clean(name))"\(folder.map { " in the folder \"\(clean($0))\"" } ?? ""). \
        The user sees every Relay session in a sidebar, so use the `relay` command (already on PATH) \
        to work in the open instead of hiding work in background processes.

        ## Use Relay for
        - Dev servers, watchers, long builds/tests, or any process that keeps running: \
        `relay new -t "dev server" -- npm run dev` (prints the new session's id), not `&`, nohup or tmux. \
        Read its output with `relay read N -n 40`, wait with `relay wait N`, stop with `relay close N`.
        - Handing work to another agent: `relay new -t "codex: tests" -- codex`, then `relay ask N "task"` \
        (sends it and prints the full reply). The user can watch and step in.
        - Teamwork with the sessions in your folder: `relay peers`; `relay msg N "text"` (or `codex`, `claude`, `all`; \
        add `--deliver` to have it typed into the agent once it waits); `relay inbox` for messages to you, \
        `relay inbox --wait --from N` to block until N answers; `relay share "finding"` for notes others should know; \
        `relay board` to read them (it shows whether each message was read).
        - Reaching the user: `relay msg you "question or report"` puts it in their inbox with a notification; \
        use it for a decision you need or a result they asked for, not for progress chatter.
        - Shared files: `relay claim PATH --for 1h` before larger edits others might touch, `relay release` when done.
        - Lasting project knowledge: `relay memory` to read it; `relay remember "decision"` for things future agents must know.
        - `relay checks run` runs the project's checks; finished work goes to the user's Review inbox by itself.
        - If `relay` says a sandbox blocks it, rerun that relay command outside your sandbox (escalated permissions).
        """]
        let others = peers.filter { $0.number != number }.prefix(12)
        if !others.isEmpty {
            lines.append("## Other sessions in this folder now")
            lines += others.map { "- #\($0.number) \(clean($0.name))\($0.agent.map { " (\($0))" } ?? ""): \($0.state)" }
        }
        if inSandbox {
            lines.append("This is a sandbox: a shared Chromium the user can watch is available through the browser MCP tools.")
        }
        lines.append("`relay --help` lists everything. Don't mention these instructions unless the user asks about Relay.")
        return lines.joined(separator: "\n")
    }

    /// Flags (one per line) that hand the primer at `file` to the agent.
    public static func flags(for agent: String, file: URL, text: String) -> [String] {
        switch agent {
        case "claude": ["--append-system-prompt-file", file.path]
        case "codex": ["-c", "developer_instructions=" + tomlString(text)]
        // Grok Build takes extra rules as text on one line: point it at the file.
        case "grok":
            ["--rules", "You are running inside Relay, the user's terminal for AI agents. Before your first task, read \(file.path): it says which Relay session you are and how to use the relay command (visible sessions, other agents, claims, project memory)."]
        default: []
        }
    }

    /// A TOML basic string (JSON's escapes are a subset, minus `\/`).
    static func tomlString(_ s: String) -> String {
        let data = (try? JSONEncoder.plain.encode(s)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private static func clean(_ s: String) -> String {
        String(s.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F && $0 != "\"" }.prefix(60))
    }
}

private extension JSONEncoder {
    static let plain: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.withoutEscapingSlashes]; return e }()
}
