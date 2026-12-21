import Foundation

// The `relay` command talks to the running app over a Unix socket that only
// the same user can open. One request per connection: a JSON line in, a JSON
// document out.

public struct ControlRequest: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable {
        case new, list, read, send, focus, notify, close, run, folders, newFolder, removeFolder, status
        /// Team commands: post a note, read the board, message sessions,
        /// read your inbox, list the sessions in your folder, and the
        /// context a Claude hook adds to a prompt.
        case share, board, message, inbox, peers, context
        /// Press a key in a session; read the agent's last full reply.
        case key, reply
        /// A Claude tool request to decide (PreToolUse); the flags an agent
        /// starts with under the current Agent Permissions mode.
        case permission, flags
        /// The Review inbox listing.
        case review
        /// Reserve, release and list paths (PRD 2).
        case claim, release, claims
        /// The last check result for a session (PRD 3).
        case checksLast
        /// Project memory (PRD 4).
        case remember, memory, forget
        /// Token use and limits per session (PRD 5).
        case usage
    }

    public var command: Command
    /// A session, by its number in the sidebar ("2") or its id ("3fa2c1d0").
    public var session: String?
    /// A directory given explicitly (`-d`).
    public var directory: String?
    /// For `new`: the caller's current directory, used when neither `-d`
    /// nor a folder linked to a directory says where to start.
    public var workingDirectory: String?
    public var title: String?
    /// For `new`: the command to run. For `send`: the text to type.
    public var text: String?
    /// For `read`: how many lines from the end.
    public var lines: Int?
    /// For `new`: show the new session instead of opening it in the background.
    public var focus: Bool?
    /// For `new`: the session whose shell ran `relay` (from RELAY_SESSION_ID),
    /// so the sidebar can say who opened the new session.
    public var parent: String?
    /// For `close`: close even if something is still running.
    public var force: Bool?
    /// For `run`: the workflow, with absolute directories.
    public var workflow: Workflow?
    /// For `new` and `run`: the sidebar folder to put sessions in (created
    /// if missing). For the folder commands: the folder's name.
    public var folder: String?
    /// For `status`: "working", "waiting" or "done".
    public var state: String?
    /// For `status`: the agent's command name, when Relay could not tell.
    public var agent: String?
    /// For `message`: who to send to (comma-separated: numbers, ids, agent
    /// names such as "codex", session titles, or "all").
    public var recipients: String?
    /// For `message`: also type it into a recipient that is waiting for input.
    public var deliver: Bool?
    /// For `status`/`context`: the agent's conversation id, for resuming.
    public var conversation: String?
    /// For `status`: the agent's full last message (from a hook).
    public var message: String?
    /// For `send`: type the text without pressing Return.
    public var noEnter: Bool?
    /// Files involved: edited files (`status` from PostToolUse) or paths to
    /// claim/release.
    public var paths: [String]?
    /// For `remember`: decision, convention, warning or note; and pinning.
    public var kind: String?
    public var pinned: Bool?
    /// For `claim`: seconds.
    public var duration: Double?
    /// For `inbox`: leave the messages unread.
    public var peek: Bool?
    /// For `inbox`: only messages from this sender (a session, as `relay
    /// msg` names one, or "you" for the user).
    public var from: String?

    public init(command: Command, session: String? = nil, directory: String? = nil, title: String? = nil,
                text: String? = nil, lines: Int? = nil, focus: Bool? = nil, parent: String? = nil,
                force: Bool? = nil, workflow: Workflow? = nil, folder: String? = nil,
                workingDirectory: String? = nil, state: String? = nil, agent: String? = nil,
                recipients: String? = nil, deliver: Bool? = nil, peek: Bool? = nil) {
        self.command = command
        self.session = session
        self.directory = directory
        self.title = title
        self.text = text
        self.lines = lines
        self.focus = focus
        self.parent = parent
        self.force = force
        self.workflow = workflow
        self.folder = folder
        self.workingDirectory = workingDirectory
        self.state = state
        self.agent = agent
        self.recipients = recipients
        self.deliver = deliver
        self.peek = peek
    }
}

public struct SessionInfo: Codable, Equatable, Sendable {
    /// idle, running, working, waiting or exited.
    public var state: String
    public var number: Int
    public var id: String
    public var title: String
    public var directory: String?
    /// What the session is doing, in words (the sidebar subtitle).
    public var detail: String
    public var agent: String?
    /// The exit status of the last finished command.
    public var lastExitCode: Int32?
    /// Set when the session was opened with `relay new`: who opened it.
    public var openedBy: String?
    /// The command the session was opened with, if any.
    public var command: String?
    /// The sidebar folder it is in.
    public var folder: String?
    /// When the session's last command finished (`relay wait` evidence).
    public var lastFinishedAt: Date?
    /// How many full replies the agent has finished (from hooks); `relay ask`
    /// waits for this to go up.
    public var replyCount: Int?
    /// "metal" while on screen, "coretext" when hidden (diagnostics).
    public var renderer: String?

    public init(state: String, number: Int, id: String, title: String, directory: String?, detail: String,
                agent: String?, lastExitCode: Int32?, openedBy: String?, command: String? = nil,
                folder: String? = nil) {
        self.state = state
        self.number = number
        self.id = id
        self.title = title
        self.directory = directory
        self.detail = detail
        self.agent = agent
        self.lastExitCode = lastExitCode
        self.openedBy = openedBy
        self.command = command
        self.folder = folder
    }

    /// True while a command or agent is still going.
    public var isBusy: Bool { state == "running" || state == "working" }
}

public struct ControlResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var error: String?
    public var session: SessionInfo?
    public var sessions: [SessionInfo]?
    public var folders: [Folder]?
    public var text: String?
    /// For `inbox`: how many messages `text` holds.
    public var count: Int?

    public init(ok: Bool = true, error: String? = nil, session: SessionInfo? = nil,
                sessions: [SessionInfo]? = nil, folders: [Folder]? = nil, text: String? = nil, count: Int? = nil) {
        self.ok = ok
        self.error = error
        self.session = session
        self.sessions = sessions
        self.folders = folders
        self.text = text
        self.count = count
    }

    public static func failure(_ message: String) -> ControlResponse { ControlResponse(ok: false, error: message) }
}

public extension Activity {
    /// The one-word state used by the `relay` command.
    var stateName: String {
        switch self {
        case .idle: "idle"
        case .running: "running"
        case .agentWorking: "working"
        case .agentWaiting: "waiting"
        case .agentDone: "done"
        case .exited: "exited"
        }
    }
}

public enum ControlSocket {
    /// `~/Library/Application Support/Relay/control.sock`, unless
    /// `RELAY_SOCKET` names another path.
    public static func path(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let custom = environment["RELAY_SOCKET"], !custom.isEmpty { return custom }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Relay/control.sock").path
    }

    /// Requests and responses are capped to keep a bad client harmless.
    public static let maximumMessageBytes = 1 << 20

    /// Sends one request and returns the response (blocking).
    public static func send(_ request: ControlRequest, to path: String, timeout: TimeInterval = 10) throws -> ControlResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlError.connect("socket() failed") }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var address = try socketAddress(path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            throw ControlError.connect(connectFailure(errno: errno, path: path))
        }

        var data = try JSONEncoder().encode(request)
        data.append(UInt8(ascii: "\n"))
        try writeAll(fd, data)
        let reply = try readAll(fd, limit: maximumMessageBytes)
        guard !reply.isEmpty else { throw ControlError.protocolError("Relay closed the connection without replying.") }
        return try JSONDecoder().decode(ControlResponse.self, from: reply)
    }

    /// Why `connect` failed, worded so an agent knows what to do. A sandbox
    /// (Codex's workspace-write) refuses the socket with EPERM; that once
    /// read "Relay is not running", so the agent gave up instead of asking
    /// to run the command outside its sandbox.
    public static func connectFailure(errno code: Int32, path: String) -> String {
        switch code {
        case ENOENT: "Relay is not running (no socket at \(path))."
        case ECONNREFUSED: "Relay is not running (nothing answers at \(path))."
        case EPERM, EACCES:
            "a sandbox blocks this command from reaching Relay (\(path): \(String(cString: strerror(code)))). "
                + "Relay is running: run the relay command outside the sandbox (in Codex: with escalated permissions)."
        default: "Cannot reach Relay at \(path): \(String(cString: strerror(code)))."
        }
    }

    public static func socketAddress(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw ControlError.connect("Socket path is too long: \(path)") }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    public static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ControlError.protocolError("write failed (\(errno))")
                }
                offset += n
            }
        }
    }

    /// Reads until EOF or until `stopAtNewline` sees a newline.
    public static func readAll(_ fd: Int32, limit: Int, stopAtNewline: Bool = false) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw ControlError.protocolError(errno == EAGAIN ? "timed out waiting for Relay" : "read failed (\(errno))")
            }
            if n == 0 { break }
            result.append(contentsOf: buffer[0..<n])
            if result.count > limit { throw ControlError.protocolError("message too large") }
            if stopAtNewline, buffer[0..<n].contains(UInt8(ascii: "\n")) { break }
        }
        return result
    }
}

public enum ControlError: Error, CustomStringConvertible {
    case connect(String)
    case protocolError(String)
    public var description: String {
        switch self {
        case .connect(let m), .protocolError(let m): m
        }
    }
}

/// Named keys for `relay key`.
public enum TerminalKey {
    public static let bytes: [String: String] = [
        "enter": "\r", "return": "\r", "esc": "\u{1B}", "escape": "\u{1B}", "tab": "\t",
        "ctrl-c": "\u{03}", "ctrl-d": "\u{04}", "ctrl-z": "\u{1A}", "ctrl-l": "\u{0C}",
        "up": "\u{1B}[A", "down": "\u{1B}[B", "right": "\u{1B}[C", "left": "\u{1B}[D",
        "backspace": "\u{7F}", "space": " ", "y": "y", "n": "n",
        // Menu choices ("1. Yes  2. Yes, don't ask again  3. No").
        "1": "1", "2": "2", "3": "3", "4": "4", "5": "5", "6": "6", "7": "7", "8": "8", "9": "9",
    ]
    public static var names: [String] { bytes.keys.sorted() }
}

/// How `relay` commands find a session from what an agent typed: its number,
/// its id (or an unambiguous prefix of at least four characters), its title,
/// or the name of the agent running in it. A title or agent name must match
/// exactly one session; anything ambiguous finds nothing, so a command never
/// lands in the wrong session.
public enum SessionMatcher {
    public struct Candidate: Sendable {
        public var number: Int
        public var shortID: String
        public var title: String
        /// The agent's command and display name ("claude", "Claude Code").
        public var agentNames: [String]
        public init(number: Int, shortID: String, title: String, agentNames: [String] = []) {
            self.number = number; self.shortID = shortID; self.title = title; self.agentNames = agentNames
        }
    }

    public enum Result: Equatable, Sendable {
        case found(Int)
        case ambiguous([Int])
        case none
    }

    /// The index in `candidates` of the session `key` names.
    public static func match(_ key: String, in candidates: [Candidate]) -> Result {
        let key = key.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return .none }
        // A number is the session's own stable number, never its position.
        // Ids are hex and can be all digits ("09531102"), so a key that is no
        // session's number is still tried as an id.
        if key.count < 8, let n = Int(key), let i = candidates.firstIndex(where: { $0.number == n }) {
            return .found(i)
        }
        let lower = key.lowercased()
        if let i = candidates.firstIndex(where: { $0.shortID == lower }) { return .found(i) }
        if lower.count >= 4 {
            let prefixed = candidates.indices.filter { candidates[$0].shortID.hasPrefix(lower) }
            if prefixed.count == 1 { return .found(prefixed[0]) }
        }
        for names in [{ (c: Candidate) in [c.title] }, { (c: Candidate) in c.agentNames }] {
            let hits = candidates.indices.filter { i in names(candidates[i]).contains { $0.lowercased() == lower } }
            if hits.count == 1 { return .found(hits[0]) }
            if hits.count > 1 { return .ambiguous(hits) }
        }
        return .none
    }
}
