import CryptoKit
import Foundation
@_exported import RemoteKit

/// What the phone asks for.
public enum RemoteCommand: Equatable, Sendable {
    /// The phone opened the page: send the session list and waiting screens.
    case hello
    case screen(session: String)
    case key(session: String, key: String)
    case text(session: String, text: String, enter: Bool)
    /// Folders, agents and recent directories to start in.
    case catalog
    /// Start a session (Full Control only).
    case start(PhoneCommand.StartRequest)
    /// Close a session (Full Control only).
    case close(session: String, force: Bool)
    /// Stream a session's screen (or, with nil, the session list) as it changes.
    case watch(session: String?)
    /// The agent's last full reply.
    case reply(session: String)

    /// Starting and closing sessions run commands on the Mac: only with
    /// Settings ▸ Remote Control ▸ Full Control on.
    public var needsFullControl: Bool {
        switch self {
        case .start, .close: true
        default: false
        }
    }

    /// Keys the phone may press: the `relay key` names plus digits for
    /// menu choices ("1. Yes  2. Yes, don't ask again  3. No").
    public static func keyBytes(_ name: String) -> String? { TerminalKey.bytes[name] }

    public static let maximumText = 4_000
}

/// Reads and checks commands from the phone.
public enum RemoteProtocol {
    /// How far a command's time may be from the Mac's clock.
    public static let window: TimeInterval = 120

    public struct Incoming: Equatable, Sendable {
        public var id: String
        public var sentAt: Date
        public var command: RemoteCommand
    }

    public static func parse(_ json: Data) -> Incoming? {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let id = o["n"] as? String, (8...64).contains(id.count),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              let ms = (o["t"] as? NSNumber)?.doubleValue, let kind = o["k"] as? String else { return nil }
        let sentAt = Date(timeIntervalSince1970: ms / 1000)
        func session() -> String? {
            guard let s = o["s"] as? String, (1...16).contains(s.count),
                  s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            return s
        }
        let command: RemoteCommand
        switch kind {
        case "hello":
            command = .hello
        case "screen":
            guard let s = session() else { return nil }
            command = .screen(session: s)
        case "key":
            guard let s = session(), let key = o["key"] as? String, RemoteCommand.keyBytes(key) != nil else { return nil }
            command = .key(session: s, key: key)
        case "text":
            guard let s = session(), let raw = o["text"] as? String, raw.count <= RemoteCommand.maximumText else { return nil }
            // Typed into a terminal: no escape sequences or control characters
            // (they could leave bracketed paste and run as keys).
            let text = UntrustedText.clean(raw.replacingOccurrences(of: "\r\n", with: "\n"), multiline: true)
            let enter = o["enter"] as? Bool ?? true
            guard !text.isEmpty || enter else { return nil }
            command = .text(session: s, text: text, enter: enter)
        case "catalog":
            command = .catalog
        case "watch":
            if o["s"] == nil { command = .watch(session: nil) }
            else { guard let s = session() else { return nil }; command = .watch(session: s) }
        case "reply":
            guard let s = session() else { return nil }
            command = .reply(session: s)
        case "close":
            guard let s = session() else { return nil }
            command = .close(session: s, force: o["force"] as? Bool ?? false)
        case "start":
            func field(_ key: String, _ limit: Int, multiline: Bool = false) -> String?? {
                guard let raw = o[key] else { return .some(nil) }
                guard let text = raw as? String, text.count <= limit else { return nil }
                let clean = UntrustedText.clean(text.replacingOccurrences(of: "\r\n", with: "\n"), multiline: multiline)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return .some(clean.isEmpty ? nil : clean)
            }
            guard let folder = field("folder", 80), let dir = field("dir", 1024), let agent = field("agent", 40),
                  let prompt = field("prompt", RemoteCommand.maximumText, multiline: true),
                  let cmd = field("cmd", RemoteCommand.maximumText), let title = field("title", 80) else { return nil }
            if let agent, !agent.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }) {
                return nil
            }
            // An agent or a command, not both; a prompt only for an agent.
            if agent != nil && cmd != nil { return nil }
            if prompt != nil && agent == nil { return nil }
            command = .start(PhoneCommand.StartRequest(folder: folder, directory: dir, agent: agent, prompt: prompt,
                                                       command: cmd, title: title))
        default:
            return nil
        }
        return Incoming(id: id, sentAt: sentAt, command: command)
    }

    public static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// One session as the phone lists it.
    public struct SessionSummary: Equatable, Sendable {
        public var id: String
        public var number: Int
        public var title: String
        public var state: String
        public var agent: String?
        public var detail: String?
        public var folder: String?
        public init(id: String, number: Int, title: String, state: String, agent: String? = nil,
                    detail: String? = nil, folder: String? = nil) {
            self.id = id; self.number = number; self.title = title; self.state = state
            self.agent = agent; self.detail = detail; self.folder = folder
        }
        var json: [String: Any] {
            var o: [String: Any] = ["id": id, "number": number, "title": Board.oneLine(title, 60), "state": state]
            if let agent { o["agent"] = Board.oneLine(agent, 40) }
            if let detail, !detail.isEmpty { o["detail"] = Board.oneLine(detail, 120) }
            if let folder { o["folder"] = Board.oneLine(folder, 40) }
            return o
        }
    }

    public static func state(_ sessions: [SessionSummary], host: String, full: Bool = false, now: Date) -> Data {
        encode(["k": "state", "t": Int(now.timeIntervalSince1970 * 1000), "host": Board.oneLine(host, 40),
                "sessions": sessions.prefix(40).map(\.json), "full": full])
    }

    /// Where the phone can start, cut to fit one message.
    public static func sealCatalog(folders: [MacMessage.Catalog.Folder], agents: [MacMessage.Catalog.Agent],
                                   recents: [String], full: Bool, now: Date, key: SymmetricKey, topic: String) throws -> String {
        var folders = Array(folders.prefix(40)), recents = Array(recents.prefix(12))
        while true {
            let json = encode(["k": "catalog", "t": Int(now.timeIntervalSince1970 * 1000), "full": full,
                               "folders": folders.map { f -> [String: Any] in
                                   var o: [String: Any] = ["name": Board.oneLine(f.name, 60)]
                                   if let dir = f.dir { o["dir"] = dir }
                                   return o
                               },
                               "agents": agents.prefix(12).map { ["command": $0.command, "name": Board.oneLine($0.name, 30)] },
                               "recents": recents])
            let sealed = try RemoteEnvelope.seal(json, key: key, topic: topic)
            if sealed.utf8.count <= RemoteEnvelope.maximumSize || (folders.isEmpty && recents.isEmpty) { return sealed }
            if !recents.isEmpty { recents.removeLast() } else { folders.removeLast() }
        }
    }

    public static func started(session: String, title: String, now: Date) -> Data {
        encode(["k": "started", "t": Int(now.timeIntervalSince1970 * 1000), "s": session, "title": Board.oneLine(title, 60)])
    }

    /// An agent's last reply: as much of its end as fits in one message.
    public static func sealReply(session: String, text: String, now: Date, key: SymmetricKey, topic: String) throws -> String {
        var body = String(UntrustedText.clean(text, multiline: true).suffix(60_000))
        while true {
            let json = encode(["k": "reply", "t": Int(now.timeIntervalSince1970 * 1000), "s": session, "text": body])
            let sealed = try RemoteEnvelope.seal(json, key: key, topic: topic)
            if sealed.utf8.count <= RemoteEnvelope.maximumSize || body.count <= 200 { return sealed }
            body = "…" + body.suffix(body.count * 3 / 4)
        }
    }

    public static func notice(_ text: String, session: String? = nil, now: Date) -> Data {
        var o: [String: Any] = ["k": "notice", "t": Int(now.timeIntervalSince1970 * 1000), "text": Board.oneLine(text, 200)]
        if let session { o["s"] = session }
        return encode(o)
    }

    /// A session's screen, sealed: as many of the last lines as fit in one
    /// message (at least the last one, cut if it must be).
    public static func sealScreen(session: String, text: String, now: Date, key: SymmetricKey, topic: String) throws -> String {
        var lines = UntrustedText.clean(text, multiline: true).components(separatedBy: "\n").suffix(80).map { String($0.prefix(300)) }
        while true {
            let json = encode(["k": "screen", "t": Int(now.timeIntervalSince1970 * 1000), "s": session,
                               "text": lines.joined(separator: "\n")])
            let sealed = try RemoteEnvelope.seal(json, key: key, topic: topic)
            if sealed.utf8.count <= RemoteEnvelope.maximumSize || lines.count <= 1 { return sealed }
            lines.removeFirst(max(1, lines.count / 8))
        }
    }
}

/// Each command id once, and only when it is fresh.
public struct RemoteInbox: Sendable {
    private var seen: [String: Date] = [:]
    public init() {}

    public mutating func accept(_ incoming: RemoteProtocol.Incoming, now: Date) -> Bool {
        seen = seen.filter { now.timeIntervalSince($0.value) < RemoteProtocol.window * 3 }
        guard abs(now.timeIntervalSince(incoming.sentAt)) <= RemoteProtocol.window, seen[incoming.id] == nil else { return false }
        seen[incoming.id] = now
        return true
    }
}

/// Turns a phone's start request into where and what to run.
public enum RemoteStart {
    /// A directory the phone named: "~" expanded, made absolute; nil if it
    /// is not absolute.
    public static func directory(_ text: String, home: String) -> String? {
        var path = text
        if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst(1) }
        guard path.hasPrefix("/") else { return nil }
        return (path as NSString).standardizingPath
    }

    /// The command line for an agent and its first prompt, quoted for the shell.
    public static func agentCommand(_ agent: String, prompt: String?) -> String {
        guard let prompt, !prompt.isEmpty else { return agent }
        return agent + " " + shellQuote(prompt)
    }

    public static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
