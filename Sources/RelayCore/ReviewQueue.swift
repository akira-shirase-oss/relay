import Foundation

/// One piece of finished agent work waiting for the user (PRD 1).
public struct ReviewItem: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable { case waiting, sentBack, merged, committed, discarded }

    public var id: UUID
    public var sessionID: String
    public var sessionTitle: String
    public var agent: String?
    /// The repository (or worktree) root the changes are in.
    public var directory: String
    /// Set when the work is in a Relay worktree (Merge applies).
    public var worktree: String?
    public var branch: String?
    public var files: [FileChange]
    /// The agent's own summary of the turn (its last reply), capped.
    public var summary: String?
    public var finishedAt: Date
    public var state: State
    /// The latest automatic check result for this work (PRD 3).
    public var checksPassed: Bool?
    public var checksOutput: String?

    public init(id: UUID = UUID(), sessionID: String, sessionTitle: String, agent: String?, directory: String,
                worktree: String?, branch: String?, files: [FileChange], summary: String?, finishedAt: Date,
                state: State = .waiting) {
        self.id = id
        self.sessionID = sessionID
        self.sessionTitle = sessionTitle
        self.agent = agent
        self.directory = directory
        self.worktree = worktree
        self.branch = branch
        self.files = files
        self.summary = summary.map { String($0.prefix(Self.maximumSummary)) }
        self.finishedAt = finishedAt
        self.state = state
    }

    public static let maximumSummary = 8_000

    public var added: Int { files.reduce(0) { $0 + $1.added } }
    public var removed: Int { files.reduce(0) { $0 + $1.removed } }
    public var isOpen: Bool { state == .waiting || state == .sentBack }
}

extension FileChange: Codable {
    enum CodingKeys: String, CodingKey { case path, added, removed, kind }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(path: try c.decode(String.self, forKey: .path), added: try c.decode(Int.self, forKey: .added),
                  removed: try c.decode(Int.self, forKey: .removed),
                  kind: Kind(rawValue: try c.decode(String.self, forKey: .kind)) ?? .modified)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path); try c.encode(added, forKey: .added)
        try c.encode(removed, forKey: .removed); try c.encode(kind.rawValue, forKey: .kind)
    }
}

extension FileChange.Kind: RawRepresentable {
    public init?(rawValue: String) {
        switch rawValue {
        case "modified": self = .modified
        case "added": self = .added
        case "deleted": self = .deleted
        case "untracked": self = .untracked
        case "binary": self = .binary
        default: return nil
        }
    }
    public var rawValue: String {
        switch self {
        case .modified: "modified"
        case .added: "added"
        case .deleted: "deleted"
        case .untracked: "untracked"
        case .binary: "binary"
        }
    }
}

/// The inbox: at most one open item per session and directory.
public struct ReviewQueue: Codable, Equatable, Sendable {
    public private(set) var items: [ReviewItem] = []
    public static let maximumItems = 200

    public init(items: [ReviewItem] = []) { self.items = items }

    public var open: [ReviewItem] { items.filter(\.isOpen).sorted { $0.finishedAt > $1.finishedAt } }

    /// Records a finished turn. Creates or updates the session's open item
    /// for that directory; a turn that left no changes closes nothing but
    /// removes a stale open item (the work was committed or undone).
    @discardableResult
    public mutating func record(sessionID: String, sessionTitle: String, agent: String?, directory: String,
                                worktree: String?, branch: String?, files: [FileChange], summary: String?,
                                at: Date) -> ReviewItem? {
        let index = items.firstIndex { $0.isOpen && $0.sessionID == sessionID && $0.directory == directory }
        guard !files.isEmpty else {
            if let index { items.remove(at: index) }
            return nil
        }
        if let index {
            items[index].files = files
            items[index].summary = summary.map { String($0.prefix(ReviewItem.maximumSummary)) } ?? items[index].summary
            items[index].finishedAt = at
            items[index].sessionTitle = sessionTitle
            items[index].state = .waiting
            items[index].checksPassed = nil
            items[index].checksOutput = nil
            return items[index]
        }
        let item = ReviewItem(sessionID: sessionID, sessionTitle: sessionTitle, agent: agent, directory: directory,
                              worktree: worktree, branch: branch, files: files, summary: summary, finishedAt: at)
        items.append(item)
        // Drop the oldest resolved items first when over the limit.
        while items.count > Self.maximumItems, let old = items.firstIndex(where: { !$0.isOpen }) ?? items.indices.first {
            items.remove(at: old)
        }
        return item
    }

    public mutating func resolve(_ id: UUID, as state: ReviewItem.State) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].state = state
    }

    public mutating func setChecks(_ id: UUID, passed: Bool, output: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].checksPassed = passed
        items[i].checksOutput = String(output.suffix(20_000))
    }

    public func item(_ id: UUID) -> ReviewItem? { items.first { $0.id == id } }

    /// A plain listing for `relay review`.
    public func listing() -> String {
        let open = self.open
        guard !open.isEmpty else { return "Nothing waiting for review." }
        return open.map { item in
            let checks = item.checksPassed.map { $0 ? "checks ✓" : "checks ×" } ?? "no checks"
            let where_ = item.worktree != nil ? "worktree \(item.branch ?? "")" : ActivityTracker.shortPath(item.directory)
            return "\(item.sessionTitle) [\(item.sessionID)] · \(item.files.count) files +\(item.added) −\(item.removed) · \(checks) · \(where_)"
                + (item.state == .sentBack ? " · sent back" : "")
        }.joined(separator: "\n")
    }
}
