import Foundation

/// Turns agent hook events into exact session status.
///
/// - Claude Code runs `relay hook claude` with the event as JSON on stdin
///   (`hook_event_name`, and `message` for notifications).
/// - Codex runs its `notify` program with the event as JSON in the last
///   argument (`"type": "agent-turn-complete"`).
public enum AgentHooks {
    public struct Report: Equatable, Sendable {
        /// "working", "waiting" or "done".
        public var state: String
        public var reason: String?
        /// The agent's command name, e.g. "claude".
        public var agent: String
        /// True for events where the agent can take extra context (Claude
        /// Code's UserPromptSubmit and SessionStart): the hook then prints the
        /// folder's board and unread messages for it.
        public var wantsContext = false
        /// The agent's own conversation id (Claude Code's `session_id`),
        /// used to resume the same conversation after Relay restarts.
        public var conversation: String? = nil
        /// The agent's whole last message for the turn (capped at 64 KB),
        /// kept so `relay reply` / `relay ask` can return it in full.
        public var fullMessage: String? = nil
    }

    public static let maximumReply = 64 * 1024

    /// A conversation id safe to put in a command line: letters, digits,
    /// dashes and underscores, 8–100 characters.
    public static func safeConversationID(_ raw: Any?) -> String? {
        guard let id = raw as? String, (8...100).contains(id.count),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return id
    }

    /// The command that reopens an agent's conversation, if Relay knows how.
    public static func resumeCommand(agent: String, conversation: String?) -> String? {
        switch agent {
        case "claude": conversation.flatMap(safeConversationID).map { "claude --resume \($0)" }
        case "codex": "codex resume --last"
        default: nil
        }
    }

    public static func claude(_ json: Data) -> Report? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let event = object["hook_event_name"] as? String else { return nil }
        let message = (object["message"] as? String).map { String($0.prefix(200)) }
        let conversation = safeConversationID(object["session_id"])
        var report: Report?
        switch event {
        case "UserPromptSubmit":
            // The task in a few words: what the sidebar shows while it works.
            report = Report(state: "working", reason: promptLine(object["prompt"]), agent: "claude", wantsContext: true)
        case "SessionStart":
            report = Report(state: "", reason: nil, agent: "claude", wantsContext: true)
        case "PostToolUse":
            report = Report(state: "working", reason: nil, agent: "claude")
        case "Notification":
            // idle_prompt ("Claude is waiting for your input") comes a minute
            // after a turn ends: idle, not a question. The rest (permission
            // prompts, questions) need you.
            let kind = object["notification_type"] as? String
            if kind == "idle_prompt" || (kind == nil && ActivityTracker.isIdleNotice(message ?? "")) {
                report = Report(state: "done", reason: nil, agent: "claude")
            } else {
                report = Report(state: "waiting", reason: message ?? "Needs you", agent: "claude")
            }
        case "Stop":
            // Claude's own last words for the turn, first line.
            let last = (object["last_assistant_message"] as? String)?
                .split(whereSeparator: \.isNewline).first.map { String($0.prefix(120)) }
            report = Report(state: "done", reason: last ?? "Turn finished", agent: "claude")
            report?.fullMessage = (object["last_assistant_message"] as? String).map { String($0.prefix(maximumReply)) }
        default:
            report = nil
        }
        report?.conversation = conversation
        return report
    }

    public static func codex(_ json: Data) -> Report? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        switch type {
        case "agent-turn-complete":
            // Codex names each new thread in a hidden side turn whose reply is
            // {"title": "…"}; its notify fires for that too. It is not the
            // agent's turn: taken as one, Codex showed as waiting through its
            // whole real turn (its own terminal status had already said working).
            if isTitleTurn(object["last-assistant-message"]) { return nil }
            let last = (object["last-assistant-message"] as? String)?
                .split(whereSeparator: \.isNewline).first.map { String($0.prefix(120)) }
            var report = Report(state: "done", reason: last ?? "Turn finished", agent: "codex")
            report.fullMessage = (object["last-assistant-message"] as? String).map { String($0.prefix(maximumReply)) }
            return report
        default:
            return nil
        }
    }

    /// The first non-empty line of a prompt, at most 100 characters.
    static func promptLine(_ raw: Any?) -> String? {
        guard let text = raw as? String else { return nil }
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { $0.count > 100 ? String($0.prefix(99)) + "…" : $0 }
    }

    /// A reply that is exactly `{"title": "…"}`.
    static func isTitleTurn(_ message: Any?) -> Bool {
        guard let text = message as? String, text.hasPrefix("{"),
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return false }
        return object.count == 1 && object["title"] is String
    }

    /// Maps a report's state to the tracker's status.
    public static func status(state: String, reason: String?) -> ReportedStatus? {
        switch state {
        case "working": .working
        case "waiting": .blocked(reason: reason ?? "Needs you")
        // A finished turn with the agent's own summary shows that summary.
        case "done": reason.flatMap { $0 == "Turn finished" ? nil : ReportedStatus.finished(summary: $0) } ?? .done
        default: nil
        }
    }

    // MARK: Installing

    /// The Claude Code events Relay listens to.
    public static let claudeEvents = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop"]

    /// Claude Code's hook output that adds `context` to what Claude sees.
    public static func claudeContextOutput(event: String, context: String) -> String {
        let object: [String: Any] = ["hookSpecificOutput": ["hookEventName": event, "additionalContext": context]]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Adds `command` as a hook for each event in a Claude Code settings
    /// object, keeping everything else. Returns nil when it is already there.
    public static func mergeClaudeSettings(_ settings: [String: Any], command: String) -> [String: Any]? {
        var settings = settings
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        var changed = false
        for event in claudeEvents {
            var groups = hooks[event] as? [[String: Any]] ?? []
            let present = groups.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String) == command }
            }
            if present { continue }
            groups.append(["matcher": "", "hooks": [["type": "command", "command": command, "timeout": 5]]])
            hooks[event] = groups
            changed = true
        }
        guard changed else { return nil }
        settings["hooks"] = hooks
        return settings
    }

    /// Adds Relay to a Codex `config.toml`. Codex runs only one `notify`
    /// program, so when one is already set (e.g. Codex Computer Use) Relay
    /// chains it: `relay hook codex --then <their program…>` reports to Relay,
    /// then runs theirs with the same event. Their line is kept as a comment.
    /// Returns nil when Relay is already installed.
    public static func mergeCodexConfig(_ toml: String, relayPath: String) throws -> String? {
        var lines = toml.components(separatedBy: "\n")
        var inTable = false
        for (i, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { inTable = true }
            guard !inTable, trimmed.hasPrefix("notify"), let eq = trimmed.firstIndex(of: "=") else { continue }
            let existing = try parseTOMLStringArray(String(trimmed[trimmed.index(after: eq)...]))
            // Already Relay (this path, or any relay binary): nothing to do.
            if existing.count >= 3, existing[1] == "hook", existing[2] == "codex",
               existing[0] == relayPath || URL(fileURLWithPath: existing[0]).lastPathComponent == "relay" { return nil }
            let chained = [relayPath, "hook", "codex", "--then"] + existing
            lines[i] = "# notify before Relay (now chained after it): " + trimmed + "\n" + "notify = " + tomlArray(chained)
            return lines.joined(separator: "\n")
        }
        // Top-level keys must come before the first [table].
        return "# Relay: exact agent status in the sidebar\nnotify = \(tomlArray([relayPath, "hook", "codex"]))\n\n" + toml
    }

    static func tomlArray(_ items: [String]) -> String {
        "[" + items.map { "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
            .joined(separator: ", ") + "]"
    }

    /// Parses a one-line TOML array of strings: ["a", 'b', "c\"d"].
    static func parseTOMLStringArray(_ text: String) throws -> [String] {
        var chars = Array(text.trimmingCharacters(in: .whitespaces))[...]
        guard chars.first == "[" else { throw WorkflowError("notify is not a list of strings; add Relay by hand") }
        chars.removeFirst()
        var items: [String] = []
        while let c = chars.first {
            if c == "]" { return items }
            if c == "," || c == " " || c == "\t" { chars.removeFirst(); continue }
            guard c == "\"" || c == "'" else { throw WorkflowError("notify is not a list of strings; add Relay by hand") }
            chars.removeFirst()
            var item = ""
            var closed = false
            while let d = chars.popFirst() {
                if d == c { closed = true; break }
                if c == "\"", d == "\\", let e = chars.popFirst() { item.append(e == "n" ? "\n" : e == "t" ? "\t" : e); continue }
                item.append(d)
            }
            guard closed else { throw WorkflowError("notify has an unterminated string") }
            items.append(item)
        }
        throw WorkflowError("notify has no closing ]")
    }
}
