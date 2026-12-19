import Foundation

/// What every agent in a project should know (PRD 4): decisions,
/// conventions and warnings, given to each new agent automatically.
public struct MemoryEntry: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case decision, convention, warning, note }
    public var id: String
    public var kind: Kind
    public var text: String
    public var pinned: Bool
    /// "You", or the agent that added it ("Codex #3").
    public var author: String
    /// The session that added it; nil when the user did.
    public var authorSession: String?
    public var at: Date
}

public struct ProjectMemory: Codable, Equatable, Sendable {
    public static let maximumEntries = 100
    public static let maximumText = 500
    public private(set) var entries: [MemoryEntry] = []

    public init(entries: [MemoryEntry] = []) { self.entries = entries }

    @discardableResult
    public mutating func add(_ text: String, kind: MemoryEntry.Kind, pinned: Bool, author: String,
                             authorSession: String?, at: Date) -> MemoryEntry? {
        let clean = UntrustedText.clean(text, multiline: false).trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return nil }
        // The same text again: refresh rather than duplicate.
        if let i = entries.firstIndex(where: { $0.text.lowercased() == clean.lowercased() }) {
            entries[i].at = at
            entries[i].pinned = entries[i].pinned || pinned
            return entries[i]
        }
        let entry = MemoryEntry(id: String(UUID().uuidString.prefix(6)).lowercased(), kind: kind,
                                text: String(clean.prefix(Self.maximumText)), pinned: pinned,
                                author: UntrustedText.clean(author, multiline: false), authorSession: authorSession, at: at)
        entries.append(entry)
        if entries.count > Self.maximumEntries, let oldest = entries.indices.filter({ !entries[$0].pinned }).min(by: { entries[$0].at < entries[$1].at }) {
            entries.remove(at: oldest)
        }
        return entry
    }

    /// Removes an entry. A session may remove only what it added; the user
    /// (`bySession == nil`) may remove anything.
    public mutating func forget(_ id: String, bySession: String?) -> Bool {
        guard let i = entries.firstIndex(where: { $0.id == id.lowercased() }) else { return false }
        if let bySession, entries[i].authorSession != bySession { return false }
        entries.remove(at: i)
        return true
    }

    public mutating func setPinned(_ id: String, _ pinned: Bool) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].pinned = pinned
    }

    /// Pinned first, then newest, within `limit` characters.
    public func context(project: String, limit: Int = 2_000) -> String? {
        guard !entries.isEmpty else { return nil }
        let ordered = entries.sorted { ($0.pinned ? 1 : 0, $0.at) > ($1.pinned ? 1 : 0, $1.at) }
        var lines = ["[Relay] Project memory for \(project) (decisions and conventions to follow; add with `relay remember \"…\"`):"]
        var used = lines[0].count
        for e in ordered {
            let line = "- \(e.kind.rawValue)\(e.pinned ? ", pinned" : ""): \(e.text)"
            if used + line.count + 1 > limit { lines.append("- … \(ordered.count - (lines.count - 1)) more: run `relay memory`"); break }
            lines.append(line)
            used += line.count + 1
        }
        return lines.joined(separator: "\n")
    }

    /// `.relay/MEMORY.md`, for committing with the project.
    public func markdown(project: String) -> String {
        var out = "# Project memory\n\nKept by Relay for \(project). Agents receive this when they start.\n"
        for kind in MemoryEntry.Kind.allCases {
            let items = entries.filter { $0.kind == kind }.sorted { ($0.pinned ? 1 : 0, $0.at) > ($1.pinned ? 1 : 0, $1.at) }
            guard !items.isEmpty else { continue }
            out += "\n## \(kind.rawValue.capitalized)s\n\n" + items.map { "- \($0.text)\($0.pinned ? " (pinned)" : "")" }.joined(separator: "\n") + "\n"
        }
        return out
    }

    public func listing() -> String {
        guard !entries.isEmpty else { return "No project memory yet. Add with relay remember \"…\"." }
        return entries.sorted { ($0.pinned ? 1 : 0, $0.at) > ($1.pinned ? 1 : 0, $1.at) }
            .map { "\($0.id)\t\($0.kind.rawValue)\($0.pinned ? " 📌" : "")\t\($0.text)  — \($0.author)" }.joined(separator: "\n")
    }

    // Storage: one owner-only file per project, named by a hash of its path.
    public static func url(project: String, in directory: URL) -> URL {
        var hash: UInt64 = 1469598103934665603
        for b in PermissionPolicy.canonical(project).utf8 { hash = (hash ^ UInt64(b)) &* 1099511628211 }
        return directory.appendingPathComponent(String(hash, radix: 16) + ".json")
    }

    public static func load(from url: URL) -> ProjectMemory {
        guard let data = try? Data(contentsOf: url), let m = try? JSONDecoder().decode(ProjectMemory.self, from: data) else { return ProjectMemory() }
        return m
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
