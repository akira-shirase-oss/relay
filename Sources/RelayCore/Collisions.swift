import Foundation

/// Which session edited which file, to warn when two agents work on the
/// same file (PRD 2). Paths are absolute and canonical.
public struct EditLedger: Sendable {
    public struct Edit: Equatable, Sendable {
        public var path: String
        public var session: String
        public var at: Date
    }

    /// How long an edit counts as "recent".
    public static let window: TimeInterval = 30 * 60
    public private(set) var edits: [Edit] = []

    public init() {}

    /// Records an edit and returns the other sessions that edited the same
    /// file within the window (each reported once per new overlap).
    public mutating func record(path: String, session: String, at: Date) -> [String] {
        let p = PermissionPolicy.canonical(path)
        edits.removeAll { at.timeIntervalSince($0.at) > Self.window }
        let others = Set(edits.filter { $0.path == p && $0.session != session }.map(\.session))
        let alreadyWarned = Set(edits.filter { $0.path == p && $0.session == session }.map { _ in session })
        edits.removeAll { $0.path == p && $0.session == session }
        edits.append(Edit(path: p, session: session, at: at))
        // Warn when this session newly overlaps (not on every repeated edit).
        return alreadyWarned.isEmpty ? others.sorted() : []
    }

    public mutating func forget(session: String) { edits.removeAll { $0.session == session } }

    public func recent(now: Date) -> [Edit] { edits.filter { now.timeIntervalSince($0.at) <= Self.window } }
}

/// Paths a session has reserved (`relay claim`).
public struct Claims: Sendable {
    public struct Claim: Equatable, Sendable, Codable {
        public var path: String
        public var session: String
        public var until: Date
    }

    public static let defaultDuration: TimeInterval = 2 * 3600
    public static let maximumDuration: TimeInterval = 24 * 3600
    public private(set) var claims: [Claim] = []

    public init() {}

    /// Claims `paths` for `session`. A path already claimed by another live
    /// session is refused and returned.
    @discardableResult
    public mutating func claim(_ paths: [String], session: String, for duration: TimeInterval, now: Date) -> [Claim] {
        prune(now)
        let until = now.addingTimeInterval(min(max(duration, 60), Self.maximumDuration))
        var refused: [Claim] = []
        for raw in paths {
            let p = PermissionPolicy.canonical(raw)
            if let other = owner(of: p, excluding: session, now: now) { refused.append(other); continue }
            claims.removeAll { $0.path == p && $0.session == session }
            claims.append(Claim(path: p, session: session, until: until))
        }
        return refused
    }

    public mutating func release(_ paths: [String]?, session: String) {
        guard let paths else { claims.removeAll { $0.session == session }; return }
        let set = Set(paths.map(PermissionPolicy.canonical))
        claims.removeAll { $0.session == session && set.contains($0.path) }
    }

    /// The live claim covering `path` held by another session, if any.
    /// A claim on a folder covers everything inside it.
    public func owner(of path: String, excluding session: String, now: Date) -> Claim? {
        let p = PermissionPolicy.canonical(path)
        return claims.first { $0.session != session && $0.until > now && (p == $0.path || p.hasPrefix($0.path + "/")) }
    }

    public mutating func prune(_ now: Date) { claims.removeAll { $0.until <= now } }

    public func live(now: Date) -> [Claim] { claims.filter { $0.until > now } }
}

/// "2h", "30m", "90s", "1h30m" → seconds.
public func parseDuration(_ text: String) -> TimeInterval? {
    var total: TimeInterval = 0
    var number = ""
    var matched = false
    for ch in text.lowercased() {
        if ch.isNumber { number.append(ch); continue }
        guard let n = Double(number) else { return nil }
        switch ch {
        case "h": total += n * 3600
        case "m": total += n * 60
        case "s": total += n
        default: return nil
        }
        number = ""
        matched = true
    }
    if !number.isEmpty { guard let n = Double(number) else { return nil }; total += n * 60; matched = true }
    return matched && total > 0 ? total : nil
}
