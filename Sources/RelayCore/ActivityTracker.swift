import Foundation

/// What one terminal pane is doing right now.
public enum Activity: Equatable, Sendable {
    /// At a shell prompt.
    case idle
    /// A normal (non-agent) command is running.
    case running(command: String)
    /// An agent is running and producing output.
    case agentWorking(Agent)
    /// An agent asked for something (a permission, an answer), or went
    /// quiet without hooks to say why. `reason` is shown in the sidebar.
    case agentWaiting(Agent, reason: String)
    /// An agent finished its turn and is idle at its prompt. `summary` is its
    /// own last words for the turn, or "Turn finished".
    case agentDone(Agent, summary: String)
    /// The shell process itself has exited.
    case exited(code: Int32?)

    /// An agent waiting at its prompt: asking something, or done with its turn.
    public var isAtPrompt: Bool {
        switch self {
        case .agentWaiting, .agentDone: true
        default: false
        }
    }

    public var agent: Agent? {
        switch self {
        case .agentWorking(let a), .agentWaiting(let a, _), .agentDone(let a, _): a
        default: nil
        }
    }

    /// Higher is more important; used to summarise several panes.
    public var priority: Int {
        switch self {
        case .agentWaiting: 5
        case .agentWorking: 4
        case .running: 3
        case .agentDone: 2
        case .idle: 1
        case .exited: 0
        }
    }
}

/// A finished (or running) command, shown as a block in the inspector.
public struct CommandBlock: Equatable, Sendable, Identifiable {
    public let id: Int
    public let command: String
    public let directory: String?
    public let startedAt: Date
    public var endedAt: Date?
    public var exitCode: Int32?
    public let agent: Agent?

    public var isRunning: Bool { endedAt == nil }
    public var duration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }
}

/// Side effects the tracker asks the host to perform.
public enum ActivityEffect: Equatable, Sendable {
    case notify(title: String, body: String)
}

/// Program-reported status (OSC 7501), mirrored so the core has no
/// dependency on the terminal library.
public enum ReportedStatus: Equatable, Sendable {
    case working
    case blocked(reason: String)
    case done
    /// Done, with the agent's own summary of the turn.
    case finished(summary: String)
    case idle
    case error(message: String?)
}

/// Turns terminal signals into an `Activity` and notification effects.
///
/// It is a plain value type driven by events with explicit timestamps, so
/// every rule is unit tested without a terminal, a clock or AppKit.
public struct ActivityTracker: Sendable {
    public enum Event: Sendable {
        /// The command line is nil when the shell (or a prompt theme that
        /// emits its own marks) did not report it.
        case commandStarted(String?, at: Date)
        case commandFinished(exitCode: Int32?, at: Date)
        case output(at: Date)
        case progress(active: Bool, at: Date)
        case notification(title: String, body: String)
        case bell
        /// Status from the program itself (OSC 7501) or an agent hook
        /// (`relay hook`). `agent` names the agent when the command line did
        /// not (an alias such as `cc`).
        case reported(ReportedStatus, agent: Agent? = nil)
        case processExited(code: Int32?)
        case directoryChanged(String)
        /// Periodic clock tick, used to notice an agent going quiet.
        case tick(Date)
        /// A line was submitted to the program (Return typed or sent by Relay).
        /// See `ActivityTracker.submitsLine`.
        case inputSubmitted(at: Date)
    }

    public struct Configuration: Sendable {
        /// Silence after which a running agent counts as waiting.
        public var agentQuietAfter: TimeInterval = 5
        /// An agent must have been running this long before a quiet period
        /// notifies (avoids a notification while it is still starting up).
        public var agentMinimumRunBeforeQuietNotify: TimeInterval = 3
        /// Unfocused non-agent commands notify when they took at least this.
        public var longCommand: TimeInterval = 10
        public init() {}
    }

    public private(set) var activity: Activity = .idle
    public private(set) var blocks: [CommandBlock] = []
    public private(set) var directory: String?
    /// Something happened while the user was looking elsewhere.
    public private(set) var needsAttention = false
    /// Whether the user is looking at this pane. Set by the host.
    public var isFocused = false {
        didSet { if isFocused { needsAttention = false } }
    }
    public var configuration: Configuration
    /// Blocks kept per pane; older ones are dropped.
    public static let maximumBlocks = 200

    /// Set once the running agent reports its own status (until it exits).
    public private(set) var reportsStatus = false
    /// Set once it also reports starting work (Claude Code's hooks): then its
    /// signals are exact and the silence guess is off. An agent whose hook
    /// reports only finished turns (Codex's notify) keeps the guess, and a
    /// submitted line starts its next turn; without that it stayed
    /// "waiting" after its first turn, so no later turn ever ended.
    public private(set) var reportsWorking = false
    private var lastOutput: Date?
    private var agentStartedAt: Date?
    private var nextBlockID = 1

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    public var currentAgent: Agent? { activity.agent }

    @discardableResult
    public mutating func handle(_ event: Event) -> [ActivityEffect] {
        switch event {
        case .commandStarted(let line, let at):
            // Prompt themes such as powerlevel10k send their own bare `C`
            // right after Relay's `C;cmdline_url=...`: ignore the duplicate.
            if line == nil, blocks.last?.isRunning == true { return [] }
            let trimmed = (line ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let agent = AgentCatalog.agent(forCommandLine: trimmed)
            appendBlock(CommandBlock(id: nextBlockID, command: trimmed, directory: directory,
                                     startedAt: at, endedAt: nil, exitCode: nil, agent: agent))
            nextBlockID += 1
            lastOutput = at
            if let agent {
                agentStartedAt = at
                activity = .agentWorking(agent)
            } else {
                agentStartedAt = nil
                activity = .running(command: trimmed)
            }
            return []

        case .commandFinished(let code, let at):
            // A duplicate `D` (from a prompt theme) when nothing runs.
            guard blocks.last?.isRunning == true else {
                if case .exited = activity {} else { activity = .idle }
                return []
            }
            var effects: [ActivityEffect] = []
            if let index = blocks.lastIndex(where: \.isRunning) {
                blocks[index].endedAt = at
                blocks[index].exitCode = code
                let block = blocks[index]
                let long = (block.duration ?? 0) >= configuration.longCommand
                if !isFocused && (block.agent != nil || long) {
                    needsAttention = true
                    let who = block.agent?.name ?? Self.shortCommand(block.command)
                    let result = (code ?? 0) == 0 ? "finished" : "failed (exit \(code ?? -1))"
                    effects.append(.notify(title: "\(who) \(result)", body: directory.map(Self.shortPath) ?? ""))
                }
            }
            activity = .idle
            agentStartedAt = nil
            reportsStatus = false
            reportsWorking = false
            return effects

        case .output(let at):
            lastOutput = at
            if case .agentWaiting(let agent, let reason) = activity, reason == Self.quietReason {
                activity = .agentWorking(agent)
            }
            return []

        case .progress(let active, let at):
            guard let agent = currentAgent else { return [] }
            if active {
                lastOutput = at
                activity = .agentWorking(agent)
            }
            return []

        case .notification(let title, let body):
            let text = [title, body].filter { !$0.isEmpty }.joined(separator: ": ")
            if let agent = currentAgent {
                if Self.isIdleNotice(text) {
                    // "Claude is waiting for your input": idle after a turn, not a question.
                    if case .agentDone = activity {} else { activity = .agentDone(agent, summary: "Turn finished") }
                } else {
                    activity = .agentWaiting(agent, reason: text.isEmpty ? "Needs you" : text)
                }
            }
            guard !isFocused else { return [] }
            needsAttention = true
            let who = currentAgent?.name ?? "Terminal"
            return [.notify(title: title.isEmpty ? who : title, body: body)]

        case .bell:
            guard !isFocused else { return [] }
            needsAttention = true
            if let agent = currentAgent {
                // With hooks, they say exactly what the agent is doing; a bell
                // (also rung for an idle notice) only asks for attention.
                if !reportsStatus { activity = .agentWaiting(agent, reason: "Needs you") }
                return [.notify(title: "\(agent.name) needs you", body: directory.map(Self.shortPath) ?? "")]
            }
            return []

        case .reported(let status, let hint):
            guard let agent = currentAgent ?? adoptAgent(hint) else { return [] }
            reportsStatus = true
            switch status {
            case .working:
                reportsWorking = true
                activity = .agentWorking(agent)
                return []
            case .blocked(let reason):
                activity = .agentWaiting(agent, reason: reason)
                return attention(agent, reason)
            case .done, .idle:
                // Already done (an idle notice after the turn): keep its summary.
                if case .agentDone = activity { return [] }
                activity = .agentDone(agent, summary: "Turn finished")
                return attention(agent, "Turn finished")
            case .finished(let summary):
                activity = .agentDone(agent, summary: summary)
                return attention(agent, summary)
            case .error(let message):
                activity = .agentWaiting(agent, reason: message ?? "Error")
                return attention(agent, message ?? "Error")
            }

        case .processExited(let code):
            activity = .exited(code: code)
            return []

        case .directoryChanged(let path):
            directory = path
            return []

        case .inputSubmitted(let at):
            guard !reportsWorking, let agent = currentAgent else { return [] }
            switch activity {
            case .agentWaiting, .agentDone: break
            default: return []
            }
            activity = .agentWorking(agent)
            lastOutput = at
            return []

        case .tick(let now):
            guard !reportsWorking, case .agentWorking(let agent) = activity, let last = lastOutput,
                  now.timeIntervalSince(last) >= configuration.agentQuietAfter else { return [] }
            activity = .agentWaiting(agent, reason: Self.quietReason)
            let ranLongEnough = agentStartedAt.map {
                last.timeIntervalSince($0) >= configuration.agentMinimumRunBeforeQuietNotify
            } ?? false
            guard ranLongEnough else { return [] }
            return attention(agent, "Waiting for you")
        }
    }

    /// An agent's notice that it is idle at its prompt, not asking anything:
    /// Claude Code's "Claude is waiting for your input" (its idle_prompt).
    public static func isIdleNotice(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("waiting for your input") || t.contains("is idle")
    }

    /// Shown when an agent stops printing: a guess, so it is worded as one.
    public static let quietReason = "May need you"

    /// Whether bytes sent to a program submit a line: a Return outside a
    /// bracketed paste (a pasted newline only inserts one), in the legacy
    /// encoding or as an unmodified Enter press in the Kitty keyboard
    /// protocol (`ESC [ 13 u`, `ESC [ 13 ; 1 u`, `ESC [ 13 ; 1 : 1 u`).
    /// Shift+Enter (`ESC [ 13 ; 2 u`) inserts a newline in agents' prompts.
    public static func submitsLine(_ data: some Collection<UInt8>) -> Bool {
        let bytes = Array(data)
        func has(_ text: String, at i: Int) -> Bool {
            let seq = Array(text.utf8)
            return i + seq.count <= bytes.count && Array(bytes[i..<i + seq.count]) == seq
        }
        var i = 0, inPaste = false
        while i < bytes.count {
            if has("\u{1B}[200~", at: i) { inPaste = true; i += 6; continue }
            if has("\u{1B}[201~", at: i) { inPaste = false; i += 6; continue }
            if !inPaste {
                if bytes[i] == 0x0D { return true }
                if ["\u{1B}[13u", "\u{1B}[13;1u", "\u{1B}[13;1:1u"].contains(where: { has($0, at: i) }) { return true }
            }
            i += 1
        }
        return false
    }

    /// A hook named an agent for a command Relay did not recognise (an
    /// alias): treat the running command as that agent.
    private mutating func adoptAgent(_ agent: Agent?) -> Agent? {
        guard let agent, case .running = activity, let i = blocks.lastIndex(where: \.isRunning) else { return nil }
        let b = blocks[i]
        blocks[i] = CommandBlock(id: b.id, command: b.command, directory: b.directory, startedAt: b.startedAt,
                                 endedAt: nil, exitCode: nil, agent: agent)
        agentStartedAt = b.startedAt
        activity = .agentWorking(agent)
        return agent
    }

    private mutating func attention(_ agent: Agent, _ reason: String) -> [ActivityEffect] {
        guard !isFocused else { return [] }
        needsAttention = true
        return [.notify(title: "\(agent.name): \(reason)", body: directory.map(Self.shortPath) ?? "")]
    }

    private mutating func appendBlock(_ block: CommandBlock) {
        // A start without an end (for example a shell without D marks)
        // closes the previous block without an exit code.
        if let index = blocks.lastIndex(where: \.isRunning) {
            blocks[index].endedAt = block.startedAt
        }
        blocks.append(block)
        if blocks.count > Self.maximumBlocks {
            blocks.removeFirst(blocks.count - Self.maximumBlocks)
        }
    }

    static func shortCommand(_ line: String) -> String {
        line.count <= 40 ? line : String(line.prefix(39)) + "…"
    }

    /// `/Users/me/code/app` -> `~/code/app`.
    public static func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
