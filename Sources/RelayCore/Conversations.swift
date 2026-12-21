import Foundation

/// Finds the conversation an agent session belongs to from the agent's own
/// files, so Relay can resume it (and the agent can redraw the whole
/// conversation) even without hooks. Claude Code and Codex draw on the
/// terminal's alternate screen, which has no scrollback: after a restart
/// only the agent itself can show the full history.
///
/// - Claude Code: `<config>/projects/<cwd with non-alphanumerics as ->/<id>.jsonl`.
/// - Codex: `~/.codex/sessions/YYYY/MM/DD/rollout-….jsonl`, whose first line
///   is `session_meta` with `id`, `cwd` and `timestamp`.
///
/// A session is matched by folder and by start time: the conversation
/// created closest after the agent started in that session, so two agents in
/// one folder are told apart.
public enum Conversations {
    /// How much earlier than the agent's start a conversation may be created.
    public static let slack: TimeInterval = 10

    public static func claudeProjectName(for directory: String) -> String {
        String(directory.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    public static func claudeConversation(directory: String, startedAt: Date, configDirectories: [URL]) -> String? {
        let fm = FileManager.default
        var best: (id: String, created: Date)?
        for config in configDirectories {
            let folder = config.appendingPathComponent("projects").appendingPathComponent(claudeProjectName(for: directory))
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
            for file in files where file.pathExtension == "jsonl" {
                guard let id = AgentHooks.safeConversationID(file.deletingPathExtension().lastPathComponent),
                      let created = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
                      created >= startedAt.addingTimeInterval(-slack) else { continue }
                if best == nil || created < best!.created { best = (id, created) }
            }
        }
        return best?.id
    }

    public static func codexConversation(directory: String, startedAt: Date, sessionsRoot: URL) -> String? {
        let fm = FileManager.default
        let calendar = Calendar(identifier: .gregorian)
        var best: (id: String, started: Date)?
        // Only the day folders from the start date to today.
        var day = calendar.startOfDay(for: startedAt.addingTimeInterval(-86_400))
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        while day <= Date() {
            let c = calendar.dateComponents(in: TimeZone.current, from: day)
            let folder = sessionsRoot.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!))
            for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where file.pathExtension == "jsonl" {
                guard let meta = firstLine(of: file),
                      let object = try? JSONSerialization.jsonObject(with: meta) as? [String: Any],
                      object["type"] as? String == "session_meta",
                      let payload = object["payload"] as? [String: Any],
                      payload["cwd"] as? String == directory,
                      let id = AgentHooks.safeConversationID(payload["id"]),
                      let stamp = (payload["timestamp"] as? String).flatMap({ iso.date(from: $0) }),
                      stamp >= startedAt.addingTimeInterval(-slack) else { continue }
                if best == nil || stamp < best!.started { best = (id, stamp) }
            }
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return best?.id
    }

    /// The first line of a file, read in bounded chunks (Codex's can be long).
    static func firstLine(of url: URL, limit: Int = 256 * 1024) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        while data.count < limit, let chunk = try? handle.read(upToCount: 16 * 1024), !chunk.isEmpty {
            if let newline = chunk.firstIndex(of: UInt8(ascii: "\n")) {
                data.append(chunk[chunk.startIndex..<newline])
                return data
            }
            data.append(chunk)
        }
        return data.isEmpty ? nil : data
    }

    /// The resume command, keeping the options the agent was started with
    /// (sandbox and approval modes, model, permission bypass).
    public static func resumeCommand(agent: String, id: String, launchCommand: String?) -> String? {
        guard let id = AgentHooks.safeConversationID(id) else { return nil }
        let words = launchCommand.map(AgentCatalog.tokenize) ?? []
        // The program as launched: the agent itself, or a wrapper named after
        // it (`claude-acct personal`, `claude-work`) that picks the account.
        let start = words.firstIndex {
            let name = AgentCatalog.programName($0)
            return name == agent || name.hasPrefix(agent + "-")
        } ?? words.endIndex
        var launcher = agent
        var argsStart = min(start + 1, words.count)
        if start < words.count, AgentCatalog.programName(words[start]) != agent,
           AgentCatalog.programName(words[start]) != (agent == "claude" ? "claude-code" : agent) {
            launcher = SSH.quote(words[start])
            // One plain word after it is the wrapper's own argument (an account name).
            if argsStart < words.count, isPlainWord(words[argsStart]) {
                launcher += " " + words[argsStart]
                argsStart += 1
            }
        }
        let args = Array(words.dropFirst(argsStart))
        let valueFlags: Set<String> = agent == "codex"
            ? ["-s", "--sandbox", "-a", "--ask-for-approval", "-m", "--model", "-p", "--profile", "-c", "--config"]
            : ["--model", "--permission-mode", "--add-dir", "--settings"]
        let soloFlags: Set<String> = agent == "codex"
            ? ["--full-auto", "--dangerously-bypass-approvals-and-sandbox", "--search"]
            : ["--dangerously-skip-permissions", "--verbose"]
        var kept: [String] = []
        var i = 0
        while i < args.count {
            if valueFlags.contains(args[i]), i + 1 < args.count { kept += [args[i], args[i + 1]]; i += 2; continue }
            if soloFlags.contains(args[i]) { kept.append(args[i]) }
            i += 1
        }
        let flags = kept.map(SSH.quote).joined(separator: " ")
        switch agent {
        case "claude": return ([launcher, "--resume", id] + (flags.isEmpty ? [] : [flags])).joined(separator: " ")
        case "codex": return ([launcher, "resume"] + (flags.isEmpty ? [] : [flags]) + [id]).joined(separator: " ")
        default: return nil
        }
    }

    /// Letters, digits, `-` and `_`, up to 20 characters: an account name, not a prompt.
    static func isPlainWord(_ word: String) -> Bool {
        (1...20).contains(word.count) && !word.hasPrefix("-")
            && word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}
