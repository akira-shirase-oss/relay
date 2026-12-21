import Foundation

/// A command-line coding agent that Relay knows how to recognise and launch.
public struct Agent: Equatable, Hashable, Sendable, Identifiable {
    /// The executable name, for example `claude`.
    public let command: String
    /// The name shown in the UI, for example `Claude Code`.
    public let name: String
    /// One or two letters for the session badge.
    public let badge: String

    public var id: String { command }

    public init(command: String, name: String, badge: String) {
        self.command = command
        self.name = name
        self.badge = badge
    }
}

public enum AgentCatalog {
    /// Agents Relay recognises. Order is the order in the launcher.
    public static let known: [Agent] = [
        Agent(command: "claude", name: "Claude Code", badge: "C"),
        Agent(command: "codex", name: "Codex", badge: "Cx"),
        Agent(command: "gemini", name: "Gemini CLI", badge: "G"),
        Agent(command: "devin", name: "Devin", badge: "D"),
        Agent(command: "opencode", name: "OpenCode", badge: "O"),
        Agent(command: "amp", name: "Amp", badge: "A"),
        Agent(command: "aider", name: "Aider", badge: "Ai"),
        Agent(command: "cursor-agent", name: "Cursor Agent", badge: "Cu"),
        Agent(command: "goose", name: "Goose", badge: "Go"),
        Agent(command: "copilot", name: "Copilot CLI", badge: "Co"),
        Agent(command: "qwen", name: "Qwen Code", badge: "Q"),
        Agent(command: "grok", name: "Grok", badge: "Gk"),
    ]

    private static let byCommand: [String: Agent] =
        Dictionary(uniqueKeysWithValues: known.map { ($0.command, $0) })

    /// Wrappers whose next word is the real program.
    private static let wrappers: Set<String> = [
        "sudo", "time", "nohup", "exec", "command", "env", "caffeinate", "nice",
        "npx", "bunx", "pnpx",
    ]
    /// Two-word wrappers: `pnpm dlx x`, `bun x x`, `yarn dlx x`, `npm exec x`.
    private static let twoWordWrappers: Set<String> = [
        "pnpm dlx", "bun x", "yarn dlx", "npm exec", "uv run", "uvx",
    ]

    /// Returns the agent a command line starts, or nil for any other command.
    ///
    /// Handles leading `VAR=value` assignments, common wrappers
    /// (`npx`, `sudo`, `time`, `pnpm dlx`...), flags given to those wrappers,
    /// paths (`~/bin/claude`) and npm package specs (`@openai/codex@latest`).
    public static func agent(forCommandLine line: String) -> Agent? {
        // `cd dir && claude`, `export X=1; codex`: skip set-up commands.
        for segment in segments(line) {
            let words = Array(tokenize(segment).drop(while: isAssignment))
            guard let first = words.first else { continue }
            if setUpCommands.contains(first) { continue }
            // `ssh -t devbox claude` / `ssh host 'cd x && codex'`: the agent
            // runs remotely; detect it from the remote command.
            if let remote = SSH.parse(words)?.remote { return agent(forCommandLine: remote) }
            // `docker exec -it relay-sb-x bash -lc 'claude …'`: inside a sandbox.
            if let inner = Sandboxes.innerCommand(words) { return agent(forCommandLine: inner) }
            return agent(words: words)
        }
        return nil
    }

    static let setUpCommands: Set<String> = ["cd", "export", "source", ".", "pushd", "set", "unset"]

    /// Splits on `&&`, `||`, `;` and newlines outside quotes.
    static func segments(_ line: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        var chars = Array(line)[...]
        while let c = chars.popFirst() {
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
                continue
            }
            if c == "'" || c == "\"" { quote = c; current.append(c); continue }
            if c == ";" || c == "\n" { parts.append(current); current = ""; continue }
            if (c == "&" || c == "|"), chars.first == c { chars.removeFirst(); parts.append(current); current = ""; continue }
            current.append(c)
        }
        parts.append(current)
        return parts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private static func agent(words list: [String]) -> Agent? {
        var words = list[...]
        while let word = words.first {
            if isAssignment(word) {
                words.removeFirst() // VAR=value
                continue
            }
            if word.hasPrefix("-") {
                words.removeFirst() // a flag given to a wrapper, e.g. `npx -y`
                continue
            }
            if words.count >= 2, twoWordWrappers.contains("\(word) \(words[words.startIndex + 1])") {
                words.removeFirst(2)
                continue
            }
            if wrappers.contains(word) || twoWordWrappers.contains(word) {
                words.removeFirst()
                continue
            }
            let name = programName(word)
            if let agent = byCommand[name] { return agent }
            // Account and wrapper scripts named after an agent:
            // `claude-personal`, `claude-acct work`, `codex-work`.
            if let dash = name.firstIndex(of: "-"), dash != name.startIndex {
                return byCommand[String(name[..<dash])]
            }
            return nil
        }
        return nil
    }

    /// `NAME=value`, where NAME is a valid shell variable name.
    static func isAssignment(_ word: String) -> Bool {
        guard let eq = word.firstIndex(of: "="), eq != word.startIndex else { return false }
        let name = word[..<eq]
        guard let first = name.first, first == "_" || first.isLetter && first.isASCII else { return false }
        return name.allSatisfy { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
    }

    /// `~/bin/claude` -> `claude`; `@openai/codex@latest` -> `codex`;
    /// `@anthropic-ai/claude-code` -> `claude`.
    static func programName(_ word: String) -> String {
        var name = word
        if name.hasPrefix("@") {
            // npm scope: @scope/package@version
            if let slash = name.firstIndex(of: "/") {
                name = String(name[name.index(after: slash)...])
            }
        } else if let slash = name.lastIndex(of: "/") {
            name = String(name[name.index(after: slash)...])
        }
        if let at = name.firstIndex(of: "@") {
            name = String(name[..<at])
        }
        if name == "claude-code" { return "claude" }
        if name == "gemini-cli" { return "gemini" }
        return name
    }

    /// Splits a command line on whitespace, honouring simple quotes.
    /// Only the first few words matter, so full shell parsing is not needed.
    static func tokenize(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var hasWord = false
        for ch in line {
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
                continue
            }
            switch ch {
            case "'", "\"":
                quote = ch
                hasWord = true
            case " ", "\t", "\n":
                if hasWord { words.append(current); current = ""; hasWord = false }
            case ";", "|", "&":
                // Only the first command of a pipeline or list matters.
                if hasWord { words.append(current) }
                return words
            default:
                current.append(ch)
                hasWord = true
            }
        }
        if hasWord { words.append(current) }
        return words
    }
}
