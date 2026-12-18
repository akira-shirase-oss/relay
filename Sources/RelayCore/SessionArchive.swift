import Foundation

/// What Relay keeps of a session between launches. Commands are never
/// re-run on their own: a restored session is a fresh shell in the same
/// place, with the old output shown above and a "Run Again" action.
public struct SessionSnapshot: Codable, Equatable, Sendable {
    public var title: String?
    public var directory: String?
    public var launchCommand: String?
    public var folderID: UUID?
    public var openedBy: String?
    public var worktree: String?
    /// Plain text of the last lines of output.
    public var scrollback: String
    public var wasSelected: Bool
    /// Reopens the agent's conversation (`claude --resume <id>`), run on
    /// restore so the agent continues with its full context.
    public var resumeCommand: String?

    public init(title: String?, directory: String?, launchCommand: String?, folderID: UUID?, openedBy: String?,
                worktree: String?, scrollback: String, wasSelected: Bool) {
        self.title = title
        self.directory = directory
        self.launchCommand = launchCommand
        self.folderID = folderID
        self.openedBy = openedBy
        self.worktree = worktree
        self.scrollback = scrollback
        self.wasSelected = wasSelected
    }
}

public extension SessionSnapshot {
    func withResume(_ command: String?) -> SessionSnapshot {
        var copy = self
        copy.resumeCommand = command
        return copy
    }
}

public struct SessionArchive: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maximumSessions = 50
    public static let maximumLines = 1_000

    public var version: Int
    public var savedAt: Date
    public var sessions: [SessionSnapshot]

    public init(sessions: [SessionSnapshot], savedAt: Date = Date()) {
        version = Self.currentVersion
        self.savedAt = savedAt
        self.sessions = Array(sessions.prefix(Self.maximumSessions)).map { s in
            var s = s
            s.scrollback = Self.lastLines(s.scrollback, Self.maximumLines)
            return s
        }
    }

    static func lastLines(_ text: String, _ count: Int) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.count <= count ? text : lines.suffix(count).joined(separator: "\n")
    }

    /// Writes the archive readable by its owner only (output can hold secrets).
    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Loads an archive; a missing, damaged or newer-version file gives nil.
    public static func load(from url: URL) -> SessionArchive? {
        guard let data = try? Data(contentsOf: url), data.count < 64 << 20,
              let archive = try? JSONDecoder().decode(SessionArchive.self, from: data),
              archive.version <= currentVersion else { return nil }
        return archive
    }

    /// Text to show above a restored shell: the old output, dimmed, then a
    /// divider. Escape sequences in the saved text are removed first, so a
    /// restored session cannot replay terminal control codes.
    public static func restoredBanner(_ snapshot: SessionSnapshot, savedAt: Date) -> String {
        let safe = snapshot.scrollback.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.value >= 0x20 && $0.value != 0x7F }
        let body = String(String.UnicodeScalarView(safe)).replacingOccurrences(of: "\n", with: "\r\n")
        var out = ""
        if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out += "\u{1B}[2m" + body + "\u{1B}[0m\r\n"
        }
        let when = savedAt.formatted(date: .abbreviated, time: .shortened)
        out += "\u{1B}[2m── restored from \(when)"
        if let resume = snapshot.resumeCommand {
            out += " · resuming the conversation: \(resume)"
        } else if let command = snapshot.launchCommand {
            let short = command.count > 60 ? String(command.prefix(59)) + "…" : command
            out += " · was running: \(short) (Session ▸ Run Again)"
        }
        out += " ──\u{1B}[0m\r\n"
        return out
    }
}
