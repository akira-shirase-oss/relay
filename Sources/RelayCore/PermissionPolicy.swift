import Foundation

/// Settings ▸ Agent Permissions: how much agents may do without asking.
public enum PermissionMode: String, Codable, CaseIterable, Sendable {
    /// Agents ask the user as usual.
    case ask
    /// Relay answers routine requests: allows safe work inside the project,
    /// blocks dangerous actions, and leaves the rest to the user.
    case relayDecides
    /// Agents run without prompts (Claude --dangerously-skip-permissions,
    /// Codex --dangerously-bypass-approvals-and-sandbox). Relay's block list
    /// still applies to Claude through its hook.
    case fullAutonomy

    /// Extra arguments for an agent started in a Relay session.
    public func flags(for agent: String) -> [String] {
        switch (self, agent) {
        // What --full-auto meant; Codex 0.178 removed that flag and refuses to start with it.
        case (.relayDecides, "codex"): ["--sandbox", "workspace-write", "--ask-for-approval", "on-request"]
        case (.fullAutonomy, "claude"): ["--dangerously-skip-permissions"]
        case (.fullAutonomy, "codex"): ["--dangerously-bypass-approvals-and-sandbox"]
        default: []
        }
    }
}

/// One permission decision, kept for the session's approval log.
public struct PermissionDecision: Codable, Equatable, Sendable {
    public enum Verdict: String, Codable, Sendable { case allow, deny, ask }
    public var verdict: Verdict
    /// Why, in words (shown to the agent and in the log).
    public var reason: String
    public var tool: String
    public var summary: String
    public var at: Date

    public init(verdict: Verdict, reason: String, tool: String, summary: String, at: Date = Date()) {
        self.verdict = verdict
        self.reason = reason
        self.tool = tool
        self.summary = summary
        self.at = at
    }
}

/// Decides Claude Code's tool requests (PreToolUse) for "Relay decides",
/// and applies the block list in every mode except "ask".
public enum PermissionPolicy {
    /// Tools that only read or plan.
    static let readOnlyTools: Set<String> = ["Read", "Glob", "Grep", "LS", "NotebookRead", "TodoWrite",
                                             "WebSearch", "WebFetch", "Task", "ExitPlanMode", "BashOutput"]
    static let editTools: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]

    public static func decide(tool: String, input: [String: Any], projectDirectory: String,
                              mode: PermissionMode, home: String = NSHomeDirectory()) -> PermissionDecision {
        let summary = Self.summary(tool: tool, input: input)
        func make(_ v: PermissionDecision.Verdict, _ why: String) -> PermissionDecision {
            PermissionDecision(verdict: v, reason: why, tool: tool, summary: summary)
        }
        if mode == .ask { return make(.ask, "Agent Permissions is set to Ask") }

        // The block list applies in both automatic modes.
        if tool == "Bash", let command = input["command"] as? String, let why = blocked(command, home: home) {
            return make(.deny, "Blocked by Relay: \(why)")
        }
        if editTools.contains(tool), let path = filePath(input), let why = sensitivePath(path, home: home) {
            return make(.deny, "Blocked by Relay: \(why)")
        }
        if mode == .fullAutonomy { return make(.allow, "Full autonomy") }

        // Relay decides.
        if readOnlyTools.contains(tool) { return make(.allow, "Read-only") }
        if editTools.contains(tool) {
            guard let path = filePath(input) else { return make(.ask, "No file path") }
            return isInside(path, projectDirectory)
                ? make(.allow, "Edits inside the project")
                : make(.ask, "Edits outside the project (\(path))")
        }
        if tool == "Bash", let command = input["command"] as? String {
            if let why = routine(command, projectDirectory: projectDirectory) { return make(.allow, why) }
            return make(.ask, "Not on Relay's list of routine commands")
        }
        return make(.ask, "\(tool) is not on Relay's automatic list")
    }

    // MARK: Rules

    /// Commands that are never run automatically.
    static func blocked(_ command: String, home: String) -> String? {
        let c = " " + command.lowercased().replacingOccurrences(of: "\n", with: " ; ") + " "
        let rules: [(String, String)] = [
            (#"(^|[;&|(]\s*|\s)sudo\s"#, "sudo"),
            (#"\brm\s+(-[a-z]*r[a-z]*f|-[a-z]*f[a-z]*r|-r\s+-f|-f\s+-r)[a-z]*\s+(/|~|\$home)(\s|/?\s|$)"#, "deleting / or the home folder"),
            (#"\brm\s+-[a-z]*r[a-z]*\s+(/(users|system|library|applications|bin|usr|etc|private|var)\b)"#, "deleting system or user folders"),
            (#"git\s+push\s+[^;&|]*(--force\b|-f\b|--force-with-lease)"#, "force-pushing"),
            (#"git\s+push\s+[^;&|]*\s:\S"#, "deleting a remote branch"),
            (#"\b(curl|wget)\b[^|;]*\|\s*(sudo\s+)?(ba|z)?sh\b"#, "piping a download into a shell"),
            (#"\bmkfs\b|\bdd\s+[^;]*of=/dev/|\bdiskutil\s+(erase|partition)"#, "erasing disks"),
            (#":\s*\(\s*\)\s*\{\s*:\s*\|\s*:"#, "a fork bomb"),
            (#"\bsecurity\s+(delete-|find-generic-password|find-internet-password|dump-keychain)"#, "reading or deleting keychain items"),
            (#"(~|\$home|"# + NSRegularExpression.escapedPattern(for: home.lowercased()) + #")/\.(ssh|gnupg|aws|config/akira-vault)\b"#, "touching keys and credentials"),
            (#"\b(shutdown|reboot|halt)\b|\blaunchctl\s+(unload|bootout|remove)"#, "shutting down or removing system services"),
            (#"\bcrontab\s+-r\b"#, "erasing scheduled jobs"),
            (#"\bchmod\s+(-r\s+)?777\s+/"#, "opening up system permissions"),
            // Agents must not change their own permissions.
            (#"\bdefaults\s+(write|delete|import)\s+\S*relay"#, "changing Relay's settings"),
            (#"\.claude[^/\s]*/settings(\.local)?\.json|\.codex/config\.toml|relay\s+hooks\b"#, "changing agent permission settings"),
        ]
        for (pattern, why) in rules where c.range(of: pattern, options: .regularExpression) != nil { return why }
        return nil
    }

    static func sensitivePath(_ path: String, home: String) -> String? {
        let p = (path as NSString).expandingTildeInPath
        for dir in [".ssh", ".gnupg", ".aws", ".config/akira-vault", "Library/Keychains"] where p.hasPrefix(home + "/" + dir) {
            return "writing to ~/\(dir)"
        }
        if p.hasPrefix("/System/") || p.hasPrefix("/usr/") || p.hasPrefix("/etc/") { return "writing system files" }
        // Agents must not change their own permissions.
        if p.range(of: #"/\.claude[^/]*/settings(\.local)?\.json$|/\.codex/config\.toml$|/Library/Preferences/[^/]*relay[^/]*\.plist$"#,
                   options: .regularExpression) != nil { return "changing agent permission settings" }
        return nil
    }

    /// Everyday development commands, allowed when every part of the
    /// command line is on the list.
    static func routine(_ command: String, projectDirectory: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$("), !trimmed.contains("`"), !trimmed.contains(">") || trimmed.contains("2>&1") else { return nil }
        let parts = AgentCatalog.segments(trimmed).flatMap { $0.split(separator: "|").map(String.init) }
        for part in parts {
            let words = AgentCatalog.tokenize(part).drop(while: AgentCatalog.isAssignment)
            guard let first = words.first, isRoutine(program: first, args: Array(words.dropFirst()), projectDirectory: projectDirectory) else { return nil }
        }
        return "Routine development command"
    }

    static let alwaysFine: Set<String> = ["ls", "pwd", "cat", "head", "tail", "wc", "grep", "rg", "fd", "echo", "printf",
                                          "which", "type", "date", "env", "true", "false", "sort", "uniq", "diff", "jq",
                                          "tree", "stat", "file", "du", "df", "basename", "dirname", "realpath", "sed",
                                          "awk", "cut", "tr", "xargs", "test", "[", "mkdir", "touch", "cd", "sleep", "relay"]
    static let buildTools: Set<String> = ["npm", "pnpm", "yarn", "bun", "npx", "node", "deno", "cargo", "rustc", "go",
                                          "swift", "xcodebuild", "make", "cmake", "pytest", "python", "python3", "pip",
                                          "pip3", "uv", "poetry", "ruby", "bundle", "rake", "mvn", "gradle", "./gradlew",
                                          "dotnet", "tsc", "eslint", "prettier", "vitest", "jest", "ruff", "mypy", "black"]
    static let gitAllowed: Set<String> = ["status", "diff", "log", "show", "add", "commit", "branch", "checkout", "switch",
                                          "restore", "stash", "fetch", "pull", "merge", "rebase", "worktree", "rev-parse",
                                          "blame", "grep", "ls-files", "tag", "remote"]

    static func isRoutine(program: String, args: [String], projectDirectory: String) -> Bool {
        if alwaysFine.contains(program) {
            // sed -i, xargs rm … are edits: inside the project only.
            if program == "sed" || program == "xargs" { return args.allSatisfy { !$0.hasPrefix("/") || isInside($0, projectDirectory) } }
            return true
        }
        if buildTools.contains(program) { return true }
        switch program {
        case "git":
            guard let sub = args.first(where: { !$0.hasPrefix("-") }) else { return true }
            return gitAllowed.contains(sub) // force push was already blocked
        case "rm", "mv", "cp", "chmod", "ln":
            // File changes inside the project only.
            let paths = args.filter { !$0.hasPrefix("-") }
            return !paths.isEmpty && paths.allSatisfy { isInside($0, projectDirectory) }
        case "find":
            return !args.contains("-delete") && !args.contains("-exec")
        default:
            return false
        }
    }

    static func filePath(_ input: [String: Any]) -> String? {
        (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String
    }

    static func isInside(_ path: String, _ directory: String) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        let full = expanded.hasPrefix("/") ? expanded : (directory as NSString).appendingPathComponent(expanded)
        let p = canonical(full), d = canonical(directory)
        return p == d || p.hasPrefix(d + "/")
    }

    /// Resolves "." and ".." the same way whether or not the path exists.
    /// (NSString.standardizingPath drops "/private" only for paths that
    /// exist, so a new file under /private/tmp/project looked like it was
    /// outside /tmp/project.)
    public static func canonical(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == ".." { _ = parts.popLast(); continue }
            parts.append(part)
        }
        var result = "/" + parts.joined(separator: "/")
        for alias in ["/private/tmp", "/private/var", "/private/etc"] where result == alias || result.hasPrefix(alias + "/") {
            result = String(result.dropFirst("/private".count))
        }
        return result
    }

    static func summary(tool: String, input: [String: Any]) -> String {
        let text = (input["command"] as? String) ?? filePath(input) ?? (input["url"] as? String) ?? (input["pattern"] as? String) ?? ""
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > 160 ? String(flat.prefix(159)) + "…" : flat
    }

    /// Claude Code's PreToolUse hook output for a decision.
    /// The file an editing tool call writes (absolute), for the claim check.
    public static func editedPath(tool: String, input: [String: Any], directory: String) -> String? {
        guard ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(tool),
              let raw = (input["file_path"] ?? input["notebook_path"]) as? String, !raw.isEmpty else { return nil }
        return raw.hasPrefix("/") ? raw : (directory as NSString).appendingPathComponent(raw)
    }

    /// The hook's answer. Relay's own "ask" prints nothing, so the agent
    /// follows its own permission mode; `insist` makes it ask the user even
    /// in Claude's auto or accept-edits mode (an edit to a file another
    /// session has claimed).
    public static func hookAnswer(_ decision: PermissionDecision, insist: Bool = false) -> String? {
        decision.verdict == .ask && !insist ? nil : claudeHookOutput(decision)
    }

    public static func claudeHookOutput(_ decision: PermissionDecision) -> String {
        let object: [String: Any] = ["hookSpecificOutput": [
            "hookEventName": "PreToolUse",
            "permissionDecision": decision.verdict.rawValue,
            "permissionDecisionReason": decision.reason,
        ]]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
