import Foundation

/// A folder's shared board: notes every agent in the folder can read, and
/// messages from one session (or the user) to another. It is how Claude
/// Code, Codex and the rest work as a team instead of side by side.
public struct BoardEntry: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case note, message }

    public var id: UUID
    public var at: Date
    public var kind: Kind
    /// Display name of the author: "Codex", "Claude Code", "You"…
    public var from: String
    /// The author's session id; nil for the user.
    public var fromSession: String?
    /// For messages: the recipient session ids.
    public var to: [String]
    public var text: String
    /// Session ids that have read this message (`Board.user` for the user).
    public var readBy: [String]
    /// For messages: type it into each recipient agent once it waits for
    /// input (`relay msg --deliver`), instead of leaving it for its inbox.
    public var deliver: Bool?

    public init(id: UUID = UUID(), at: Date = Date(), kind: Kind, from: String, fromSession: String?,
                to: [String] = [], text: String, readBy: [String] = [], deliver: Bool? = nil) {
        self.id = id
        self.at = at
        self.kind = kind
        self.from = from
        self.fromSession = fromSession
        self.to = to
        self.text = text
        self.readBy = readBy
        self.deliver = deliver
    }

    /// Read by every recipient.
    public var isRead: Bool { kind == .message && !to.isEmpty && to.allSatisfy(readBy.contains) }
}

public struct Board: Codable, Equatable, Sendable {
    public static let maximumEntries = 500
    public static let maximumText = 4_000
    /// The recipient id of the user: agents reach them with `relay msg you`.
    public static let user = "you"

    /// Whether a `relay msg` recipient names the user rather than a session.
    public static func namesUser(_ key: String) -> Bool {
        ["you", "user", "human", "owner"].contains(key.trimmingCharacters(in: .whitespaces).lowercased())
    }

    public var entries: [BoardEntry] = []

    public init(entries: [BoardEntry] = []) { self.entries = entries }

    /// Adds an entry (text capped, secrets masked: boards are stored on disk
    /// and handed to every agent in the folder) and drops the oldest past
    /// the limit.
    public mutating func post(_ entry: BoardEntry) {
        var e = entry
        e.text = SecretScanner.mask(String(UntrustedText.clean(e.text).prefix(Self.maximumText)))
        e.from = UntrustedText.clean(e.from, multiline: false)
        entries.append(e)
        if entries.count > Self.maximumEntries { entries.removeFirst(entries.count - Self.maximumEntries) }
    }

    public func unread(for session: String) -> [BoardEntry] {
        entries.filter { $0.kind == .message && $0.to.contains(session) && !$0.readBy.contains(session) }
    }

    /// Unread messages for `session` that `from` accepts (nil: all).
    public func unread(for session: String, from: ((BoardEntry) -> Bool)?) -> [BoardEntry] {
        unread(for: session).filter { from?($0) ?? true }
    }

    /// Messages waiting to be typed into `session` once it waits for input.
    public func pendingDeliveries(for session: String) -> [BoardEntry] {
        unread(for: session).filter { $0.deliver == true }
    }

    /// Unread messages an agent sent the user, optionally from one session.
    public func unreadForUser(from session: String? = nil) -> [BoardEntry] {
        unread(for: Self.user).filter { session == nil || $0.fromSession == session }
    }

    public mutating func markRead(_ ids: Set<UUID>, by session: String) {
        for i in entries.indices where ids.contains(entries[i].id) && !entries[i].readBy.contains(session) {
            entries[i].readBy.append(session)
        }
    }

    public var notes: [BoardEntry] { entries.filter { $0.kind == .note } }

    /// The notes and messages to give `session` now. A new conversation gets
    /// the newest notes; after that each turn gets only what it has not been
    /// given yet (never its own notes), so agents do not pay for the same
    /// board again on every prompt. Mark the result read once it is given.
    public func pending(for session: String, newConversation: Bool) -> (notes: [BoardEntry], messages: [BoardEntry]) {
        let notes = newConversation
            ? self.notes.suffix(15)
            : self.notes.filter { $0.fromSession != session && !$0.readBy.contains(session) }.suffix(15)
        return (Array(notes), unread(for: session))
    }

    /// What an agent is told when it starts a turn (see `pending`), newest
    /// last, within `limit` characters. Nil when there is nothing to say.
    public func context(for session: String, folder: String, newConversation: Bool = true,
                        limit: Int = 3_000) -> String? {
        let (notes, messages) = pending(for: session, newConversation: newConversation)
        guard !messages.isEmpty || !notes.isEmpty else { return nil }
        var lines = ["[Relay] Shared board for the \"\(folder)\" folder (other agents and the user post here; "
                     + "reply with `relay msg NAME \"…\"`, share findings with `relay share \"…\"`)."]
        if !notes.isEmpty {
            lines.append(newConversation ? "Notes:" : "New notes:")
            lines += notes.map { "- \($0.from): \(Self.oneLine($0.text, 300))" }
        }
        if !messages.isEmpty {
            lines.append("Messages for you:")
            lines += messages.map { "- from \($0.from): \(Self.oneLine($0.text, 600))" }
        }
        var text = lines.joined(separator: "\n")
        if text.count > limit { text = "…" + String(text.suffix(limit - 1)) }
        return text
    }

    /// A readable timeline for `relay board` and the Team tab. Messages say
    /// whether every recipient has read them, so a sender can tell.
    public func timeline(last count: Int, names: (String) -> String = { $0 }) -> String {
        entries.suffix(count).map { e in
            let time = e.at.formatted(date: .omitted, time: .shortened)
            let from = UntrustedText.clean(e.from, multiline: false), text = UntrustedText.clean(e.text)
            switch e.kind {
            case .note: return "\(time)  \(from) noted: \(text)"
            case .message:
                let to = e.to.map { $0 == Self.user ? "You" : names($0) }.joined(separator: ", ")
                let state = e.isRead ? "read" : (e.deliver == true ? "unread, to be typed in" : "unread")
                return "\(time)  \(from) → \(to): \(text)  (\(state))"
            }
        }.joined(separator: "\n")
    }

    /// `relay inbox`: each message with its time and sender, then how to
    /// answer the first sender, so an agent can reply without guessing.
    public static func inboxText(_ messages: [BoardEntry], replyTo: (BoardEntry) -> String?) -> String {
        guard let last = messages.last else { return "No new messages." }
        var lines = messages.map { e in
            "[\(e.at.formatted(date: .omitted, time: .shortened))] \(UntrustedText.clean(e.from, multiline: false)): \(UntrustedText.clean(e.text))"
        }
        if let to = replyTo(last) { lines.append("(reply: relay msg \(to) \"…\")") }
        return lines.joined(separator: "\n")
    }

    /// What is typed into an agent's prompt for messages it is given there:
    /// one line, so it is submitted once, saying who wrote and how to reply.
    public static func deliveryText(_ messages: [BoardEntry], replyTo: (BoardEntry) -> String?) -> String {
        let parts = messages.map { e -> String in
            let reply = replyTo(e).map { " (reply with: relay msg \($0) \"…\")" } ?? ""
            return "[Relay message from \(oneLine(e.from, 60))] \(oneLine(e.text, maximumText))\(reply)"
        }
        return parts.joined(separator: " ")
    }

    public static func oneLine(_ text: String, _ max: Int) -> String {
        let flat = UntrustedText.clean(text, multiline: false)
        return flat.count > max ? String(flat.prefix(max - 1)) + "…" : flat
    }

    // MARK: Storage: one owner-only file per folder.

    public static func url(for folderKey: String, in directory: URL) -> URL {
        directory.appendingPathComponent(folderKey + ".json")
    }

    public static func load(from url: URL) -> Board {
        guard let data = try? Data(contentsOf: url), data.count < 16 << 20,
              let board = try? JSONDecoder().decode(Board.self, from: data) else { return Board() }
        return board
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
