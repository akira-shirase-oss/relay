import Foundation

/// The phone's side of Remote Control: the commands it sends and the
/// messages the Mac sends back. The Mac reads commands with
/// `RemoteProtocol.parse` (RelayCore), and `RemoteTests` checks that both
/// sides agree.
public enum PhoneCommand: Equatable, Sendable {
    /// Ask for the session list (and the screens that need you).
    case hello
    case screen(session: String)
    case key(session: String, key: String)
    case text(session: String, text: String, enter: Bool)
    /// Folders, agents and recent directories the phone can start in.
    case catalog
    /// Start a session: an agent with an optional first prompt, or a shell
    /// command, or a plain shell. Needs Full Control on the Mac.
    case start(StartRequest)
    /// Close a session. Needs Full Control on the Mac.
    case close(session: String, force: Bool)
    /// Keep sending this session's screen (or, with nil, the session list)
    /// as it changes, for a short while. The phone renews it while it looks.
    case watch(session: String?)
    /// The agent's last full reply in a session.
    case reply(session: String)

    public struct StartRequest: Equatable, Sendable {
        /// A sidebar folder by name; its linked directory is where to start.
        public var folder: String?
        /// A directory on the Mac (absolute, or starting with ~).
        public var directory: String?
        /// An agent's command name ("claude", "codex"), from the catalog.
        public var agent: String?
        /// The agent's first prompt.
        public var prompt: String?
        /// A shell command to run, when no agent is given.
        public var command: String?
        public var title: String?

        public init(folder: String? = nil, directory: String? = nil, agent: String? = nil, prompt: String? = nil,
                    command: String? = nil, title: String? = nil) {
            self.folder = folder; self.directory = directory; self.agent = agent
            self.prompt = prompt; self.command = command; self.title = title
        }
    }

    /// The JSON the Mac expects: a random id, the time it was sent, the kind.
    public func json(id: String = PhoneCommand.newID(), now: Date = Date()) -> Data {
        var o: [String: Any] = ["n": id, "t": Int(now.timeIntervalSince1970 * 1000)]
        switch self {
        case .hello: o["k"] = "hello"
        case .catalog: o["k"] = "catalog"
        case .screen(let s): o["k"] = "screen"; o["s"] = s
        case .key(let s, let key): o["k"] = "key"; o["s"] = s; o["key"] = key
        case .text(let s, let text, let enter): o["k"] = "text"; o["s"] = s; o["text"] = text; o["enter"] = enter
        case .close(let s, let force): o["k"] = "close"; o["s"] = s; o["force"] = force
        case .reply(let s): o["k"] = "reply"; o["s"] = s
        case .watch(let s): o["k"] = "watch"; if let s { o["s"] = s }
        case .start(let r):
            o["k"] = "start"
            if let v = r.folder { o["folder"] = v }
            if let v = r.directory { o["dir"] = v }
            if let v = r.agent { o["agent"] = v }
            if let v = r.prompt { o["prompt"] = v }
            if let v = r.command { o["cmd"] = v }
            if let v = r.title { o["title"] = v }
        }
        return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
    }

    public static func newID() -> String {
        var bytes = [UInt8](repeating: 0, count: 12)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        return Base64URL.encode(Data(bytes))
    }
}

/// What the Mac sends the phone.
public enum MacMessage: Equatable, Sendable {
    case state(State)
    case screen(session: String, text: String)
    case notice(text: String, session: String?)
    case catalog(Catalog)
    /// A session the phone started is open.
    case started(session: String, title: String)
    case reply(session: String, text: String)

    public struct Session: Codable, Equatable, Sendable, Identifiable, Hashable {
        public var id: String
        public var number: Int
        public var title: String
        /// idle, running, working, waiting or exited.
        public var state: String
        public var agent: String?
        public var detail: String?
        public var folder: String?

        public init(id: String, number: Int, title: String, state: String, agent: String? = nil,
                    detail: String? = nil, folder: String? = nil) {
            self.id = id; self.number = number; self.title = title; self.state = state
            self.agent = agent; self.detail = detail; self.folder = folder
        }
    }

    public struct State: Equatable, Sendable {
        public var host: String
        public var sessions: [Session]
        /// Full Control is on: the phone may start and close sessions.
        public var fullControl: Bool
        public var sentAt: Date
        /// The Mac keeps a watched screen coming (Relay 0.9+). Older Macs
        /// answer only a direct `screen` request: the phone asks for it.
        public var canWatch: Bool = true
    }

    public struct Catalog: Codable, Equatable, Sendable {
        public struct Folder: Codable, Equatable, Sendable, Hashable {
            public var name: String
            public var dir: String?
            public init(name: String, dir: String?) { self.name = name; self.dir = dir }
        }
        public struct Agent: Codable, Equatable, Sendable, Hashable {
            public var command: String
            public var name: String
            public init(command: String, name: String) { self.command = command; self.name = name }
        }
        public var folders: [Folder]
        public var agents: [Agent]
        public var recents: [String]
        public var full: Bool
        public init(folders: [Folder], agents: [Agent], recents: [String], full: Bool) {
            self.folders = folders; self.agents = agents; self.recents = recents; self.full = full
        }
    }

    /// Reads an opened message; nil for anything unknown or malformed.
    public static func decode(_ json: Data) -> MacMessage? {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let kind = o["k"] as? String else {
            return nil
        }
        let s = o["s"] as? String
        let text = o["text"] as? String
        switch kind {
        case "state":
            guard let raw = o["sessions"], let data = try? JSONSerialization.data(withJSONObject: raw),
                  let sessions = try? JSONDecoder().decode([Session].self, from: data) else { return nil }
            let ms = (o["t"] as? NSNumber)?.doubleValue ?? 0
            return .state(State(host: o["host"] as? String ?? "Mac", sessions: sessions,
                                fullControl: o["full"] as? Bool ?? false,
                                sentAt: Date(timeIntervalSince1970: ms / 1000),
                                canWatch: o["full"] != nil))
        case "screen":
            guard let s, let text else { return nil }
            return .screen(session: s, text: text)
        case "notice":
            guard let text else { return nil }
            return .notice(text: text, session: s)
        case "catalog":
            guard let data = try? JSONSerialization.data(withJSONObject: o),
                  let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { return nil }
            return .catalog(catalog)
        case "started":
            guard let s else { return nil }
            return .started(session: s, title: o["title"] as? String ?? "")
        case "reply":
            guard let s, let text else { return nil }
            return .reply(session: s, text: text)
        default:
            return nil
        }
    }
}
