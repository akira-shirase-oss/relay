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
    }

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
            report = Report(state: "working", reason: nil, agent: "claude", wantsContext: true)
        case "SessionStart":
            report = Report(state: "", reason: nil, agent: "claude", wantsContext: true)
        case "PostToolUse":
            report = Report(state: "working", reason: nil, agent: "claude")
        case "Notification":
            report = Report(state: "waiting", reason: message ?? "Needs you", agent: "claude")
        case "Stop":
            // Claude's own last words for the turn, first line.
            let last = (object["last_assistant_message"] as? String)?
                .split(whereSeparator: \.isNewline).first.map { String($0.prefix(120)) }
            report = Report(state: "done", reason: last ?? "Turn finished", agent: "claude")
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
            let last = (object["last-assistant-message"] as? String)?
                .split(whereSeparator: \.isNewline).first.map { String($0.prefix(120)) }
            return Report(state: "done", reason: last ?? "Turn finished", agent: "codex")
        default:
            return nil
        }
    }

    /// Maps a report's state to the tracker's status.
    public static func status(state: String, reason: String?) -> ReportedStatus? {
        switch state {
        case "working": .working
        case "waiting": .blocked(reason: reason ?? "Needs you")
        // A finished turn with the agent's own summary shows that summary.
        case "done": reason.flatMap { $0 == "Turn finished" ? nil : ReportedStatus.blocked(reason: $0) } ?? .done
        default: nil
        }
    }

    // MARK: Installing

    /// The Claude Code events Relay listens to.
    public static let claudeEvents = ["SessionStart", "UserPromptSubmit", "PostToolUse", "Notification", "Stop"]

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

    /// Adds a top-level `notify` line to a Codex `config.toml`. Returns nil
    /// when Relay's line is already there; throws when another `notify`
    /// is set (Relay will not replace the user's own).
    public static func mergeCodexConfig(_ toml: String, relayPath: String) throws -> String? {
        let line = "notify = [\"\(relayPath)\", \"hook\", \"codex\"]"
        var inTable = false
        for raw in toml.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { inTable = true }
            if !inTable, trimmed.hasPrefix("notify") {
                if trimmed == line { return nil }
                throw WorkflowError("~/.codex/config.toml already sets notify; add Relay by hand: \(line)")
            }
        }
        // Top-level keys must come before the first [table].
        return "# Relay: exact agent status in the sidebar\n\(line)\n\n" + toml
    }
}
