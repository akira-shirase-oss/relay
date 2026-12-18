import Foundation

/// Token use and rate limits read from the agents' own records (PRD 5).
public struct UsageSummary: Equatable, Codable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var messages = 0
    public var model: String?
    /// Codex: share of the primary limit window used (0–100) and when it resets.
    public var limitUsedPercent: Double?
    public var limitResetsAt: Date?
    public var limitWindowMinutes: Int?

    public init() {}

    public var total: Int { input + output + cacheRead + cacheWrite }

    /// "1.2M tokens", "48k tokens".
    public var short: String {
        let t = Double(total)
        let text = t >= 1_000_000 ? String(format: "%.1fM", t / 1_000_000) : t >= 1_000 ? String(format: "%.0fk", t / 1_000) : "\(total)"
        return "\(text) tokens"
    }
}

public enum UsageReader {
    /// Claude Code transcript: assistant entries carry message.usage; one
    /// message is written as several lines with the same message.id, so
    /// each id counts once.
    public static func claude(transcript url: URL) -> UsageSummary {
        var summary = UsageSummary()
        var seen = Set<String>()
        forEachLine(url) { object in
            guard object["type"] as? String == "assistant", let message = object["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any] else { return }
            let id = (message["id"] as? String) ?? UUID().uuidString
            guard seen.insert(id).inserted else { return }
            summary.input += usage["input_tokens"] as? Int ?? 0
            summary.output += usage["output_tokens"] as? Int ?? 0
            summary.cacheRead += usage["cache_read_input_tokens"] as? Int ?? 0
            summary.cacheWrite += usage["cache_creation_input_tokens"] as? Int ?? 0
            summary.messages += 1
            if let model = message["model"] as? String { summary.model = model }
        }
        return summary
    }

    /// Codex rollout: the last token_count event has the running totals and
    /// the account's rate-limit state.
    public static func codex(rollout url: URL) -> UsageSummary {
        var summary = UsageSummary()
        forEachLine(url) { object in
            guard let payload = object["payload"] as? [String: Any] else { return }
            if payload["type"] as? String == "token_count" {
                if let info = payload["info"] as? [String: Any], let total = info["total_token_usage"] as? [String: Any] {
                    summary.input = (total["input_tokens"] as? Int ?? 0) - (total["cached_input_tokens"] as? Int ?? 0)
                    summary.cacheRead = total["cached_input_tokens"] as? Int ?? 0
                    summary.cacheWrite = total["cache_write_input_tokens"] as? Int ?? 0
                    summary.output = total["output_tokens"] as? Int ?? 0
                    summary.messages += 1
                }
                if let limits = payload["rate_limits"] as? [String: Any], let primary = limits["primary"] as? [String: Any] {
                    summary.limitUsedPercent = (primary["used_percent"] as? NSNumber)?.doubleValue
                    summary.limitWindowMinutes = primary["window_minutes"] as? Int
                    summary.limitResetsAt = (primary["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                }
            }
            if let model = payload["model"] as? String { summary.model = model }
        }
        return summary
    }

    /// A usage-limit message on screen ("usage limit reached … resets 5pm").
    /// Returns the line, for the session's note.
    public static func limitMessage(in screen: String) -> String? {
        let patterns = [#"usage limit (reached|hit)"#, #"you'?ve hit your (usage )?limit"#, #"rate limit(ed| reached| exceeded)"#,
                        #"limit will reset"#, #"out of (credits|usage)"#]
        for line in screen.split(whereSeparator: \.isNewline).suffix(40).reversed() {
            let lower = line.lowercased()
            if patterns.contains(where: { lower.range(of: $0, options: .regularExpression) != nil }) {
                return String(line.trimmingCharacters(in: .whitespaces).prefix(160))
            }
        }
        return nil
    }

    /// Streams a JSONL file (bounded line length), skipping bad lines.
    static func forEachLine(_ url: URL, _ body: ([String: Any]) -> Void) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        var pending = Data()
        func emit(_ line: Data) {
            guard !line.isEmpty, line.count < 8 << 20,
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            body(object)
        }
        while let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            pending.append(chunk)
            while let nl = pending.firstIndex(of: UInt8(ascii: "\n")) {
                emit(pending[pending.startIndex..<nl])
                pending.removeSubrange(pending.startIndex...nl)
            }
        }
        emit(pending)
    }
}

extension Conversations {
    /// The transcript file of a Claude conversation id, in any config folder.
    public static func claudeTranscript(id: String, directory: String, configDirectories: [URL]) -> URL? {
        for config in configDirectories {
            let url = config.appendingPathComponent("projects").appendingPathComponent(claudeProjectName(for: directory))
                .appendingPathComponent(id + ".jsonl")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// The rollout file of a Codex session id (searched by name).
    public static func codexRollout(id: String, sessionsRoot: URL, since: Date) -> URL? {
        let calendar = Calendar(identifier: .gregorian)
        var day = calendar.startOfDay(for: since.addingTimeInterval(-86_400))
        while day <= Date() {
            let c = calendar.dateComponents(in: TimeZone.current, from: day)
            let folder = sessionsRoot.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!))
            if let file = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.first(where: { $0.contains(id) && $0.hasSuffix(".jsonl") }) {
                return folder.appendingPathComponent(file)
            }
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return nil
    }
}
