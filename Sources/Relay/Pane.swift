import AppKit
import Observation
import Synchronization
import SwiftTerm
import RelayCore

/// The time of the latest output batch, written on SwiftTerm's I/O thread
/// and read once a second on the main thread. Recording a timestamp is the
/// only work done per batch, so output speed is unaffected.
final class OutputClock: Sendable {
    private let latest = Mutex<Double>(0)
    func touch() { latest.withLock { $0 = Date().timeIntervalSinceReferenceDate } }
    var value: Double { latest.withLock { $0 } }
}

/// One terminal: a shell process, its view and its activity.
@MainActor
@Observable
final class Pane: Identifiable {
    let id = UUID()
    @ObservationIgnored let terminal: LocalProcessTerminalView
    @ObservationIgnored let host: PaneHostView
    /// What views observe: rewritten only when activity, blocks, directory or
    /// attention change, so they are not invalidated every second.
    private(set) var tracker = ActivityTracker()
    /// The tracker's whole state, every change kept (whether hooks report
    /// working, when output last came...). Reads go here.
    @ObservationIgnored private var live = ActivityTracker()
    private(set) var title: String?

    /// Set by the session store; drives notifications and attention.
    var isFocused = false {
        didSet { if isFocused != oldValue { live.isFocused = isFocused; tracker.isFocused = isFocused } }
    }

    @ObservationIgnored var onEffects: (([ActivityEffect]) -> Void)?
    @ObservationIgnored var onExit: ((Pane) -> Void)?
    @ObservationIgnored var onCommandFinished: ((Pane) -> Void)?
    /// An agent finished a turn (waiting again, or its command ended).
    @ObservationIgnored var onTurnEnded: ((Pane) -> Void)?
    /// An agent started working (a new turn, or work again after waiting).
    @ObservationIgnored var onTurnStarted: ((Pane) -> Void)?

    @ObservationIgnored private let clock = OutputClock()
    @ObservationIgnored private var lastSeenOutput: Double = 0
    @ObservationIgnored private var marksObservation: TerminalOscObservation?
    @ObservationIgnored private var pendingCommand: String?
    @ObservationIgnored private var delegateProxy: PaneDelegate?

    var activity: Activity { tracker.activity }
    var directory: String? { tracker.directory }
    var blocks: [CommandBlock] { tracker.blocks }
    var needsAttention: Bool { tracker.needsAttention }

    static let scrollbackLines = 5_000

    init(fontSize: CGFloat) {
        // 5,000 lines of scrollback (SwiftTerm's default is 500, too short for
        // agent sessions). Measured worst case: 10 sessions with full scrollback
        // of long lines use 120 MB in total.
        var options = TerminalOptions.default
        options.scrollback = Pane.scrollbackLines
        let view = RelayTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500), font: nil, options: options)
        terminal = view
        host = PaneHostView(terminal: terminal)
        Theme.apply(to: terminal, fontSize: fontSize)
        view.directoryProvider = { [weak self] in MainActor.assumeIsolated { self?.directory } }
        view.enableDrops()
        // A submitted line starts the next turn of an agent that reports only
        // finished turns (Codex); see ActivityTracker.reportsWorking.
        view.onInput = { [weak self] data in
            guard ActivityTracker.submitsLine(data) else { return }
            let at = Date()
            MainActor.assumeIsolated { self?.apply(.inputSubmitted(at: at)) }
        }
        let proxy = PaneDelegate(pane: self)
        delegateProxy = proxy
        terminal.processDelegate = proxy

        let clock = self.clock
        terminal.setProcessOutputHandler { clock.touch() }

        // OSC 133 marks arrive on a private serial queue in stream order;
        // hop to the main queue (FIFO) to keep that order.
        marksObservation = terminal.observeOscEvents(codes: [133]) { [weak self] event in
            guard let mark = ShellMark(payload: event.payload) else { return }
            let at = Date()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(mark, at: at) }
            }
        }
    }

    /// Starts the user's login shell in `directory`. If `command` is given
    /// it is typed into the shell once the first prompt is ready.
    func start(in directory: String?, command: String? = nil, sessionID: String? = nil, preamble: String? = nil) {
        // Restored output goes in before the shell prints its first prompt.
        if let preamble { terminal.feed(text: preamble) }
        let env = AppEnvironment.shared
        let shellName = URL(fileURLWithPath: env.shell).lastPathComponent
        let cwd = directory.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil } ?? NSHomeDirectory()
        live.handle(.directoryChanged(cwd))
        tracker = live
        pendingCommand = command
        let shellEnvironment = env.environmentForShell(sessionID: sessionID, socketPath: ControlSocket.path())
        terminal.startProcess(executable: env.shell, args: [], environment: shellEnvironment,
                              execName: "-" + shellName, currentDirectory: cwd)
        if command != nil {
            // Shells without the integration never send a prompt mark.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.sendPendingCommand() }
        }
    }

    /// Exact status from an agent hook (`relay hook`, `relay status`).
    /// Relay's permission decisions for this pane's agent, newest last.
    private(set) var approvals: [PermissionDecision] = []

    func recordDecision(_ decision: PermissionDecision) {
        approvals.append(decision)
        if approvals.count > 300 { approvals.removeFirst(approvals.count - 300) }
    }

    /// The agent's last full reply, and how many replies it has finished.
    private(set) var lastReply: String?
    private(set) var replyCount = 0

    func recordReply(_ text: String) {
        lastReply = text
        replyCount += 1
    }

    /// The command that resumes this pane's agent conversation, once known.
    private(set) var resumeCommand: String?
    /// What the agent was last asked to do (the first line of the prompt).
    private(set) var task: String?

    func report(state: String, reason: String?, agent: String?, conversation: String? = nil) -> Bool {
        // Resumed the way it was launched (account wrapper and flags kept).
        let launch = live.blocks.last.flatMap { $0.isRunning ? $0.command : nil }
        if let agent, let id = conversation.flatMap(AgentHooks.safeConversationID),
           let resume = Conversations.resumeCommand(agent: agent, id: id, launchCommand: launch) {
            resumeCommand = resume
        } else if let agent, let resume = AgentHooks.resumeCommand(agent: agent, conversation: conversation) {
            resumeCommand = resume
        }
        if let conversation = conversation.flatMap(AgentHooks.safeConversationID) { conversationID = conversation }
        if state.isEmpty { return true } // SessionStart: only the conversation id
        // A working report's reason is the prompt it is working on.
        if state == "working", let prompt = reason.map(PaneDelegate.clean), !prompt.isEmpty { task = prompt }
        guard let status = AgentHooks.status(state: state, reason: reason.map(PaneDelegate.clean)) else { return false }
        let hint = agent.flatMap { name in AgentCatalog.known.first { $0.command == name } }
        apply(.reported(status, agent: hint))
        return true
    }

    /// A notification from `relay notify`, handled like an agent's own.
    func receiveNotification(_ text: String) {
        apply(.notification(title: "", body: PaneDelegate.clean(text)))
    }

    /// The whole scrollback and screen as plain text.
    func transcript() -> String {
        let rows = terminal.terminalContentSnapshot(region: .all)?.rows ?? []
        var text = rows.map { $0.text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        while text.last?.isEmpty == true { text.removeLast() }
        return text.joined(separator: "\n")
    }

    /// Usage and limits for the agent's conversation (PRD 5).
    var usage: UsageSummary?
    var limitNote: String?
    @ObservationIgnored var usageFile: URL?
    @ObservationIgnored var usageFileStamp: Date?
    @ObservationIgnored var warnedLimitPercent: Double = 0
    /// The agent's conversation id (from hooks or found in its files).
    @ObservationIgnored var conversationID: String?

    /// The running agent and its conversation, if Relay can tell.
    func findConversation() -> (agent: String, id: String, directory: String, startedAt: Date)? {
        guard let block = live.blocks.last(where: { $0.agent != nil }), let agent = block.agent,
              let directory = block.directory ?? self.directory,
              SSH.host(inCommandLine: block.command) == nil, Sandboxes.name(inCommandLine: block.command) == nil else { return nil }
        if let conversationID { return (agent.command, conversationID, directory, block.startedAt) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let id: String?
        switch agent.command {
        case "claude":
            id = Conversations.claudeConversation(directory: directory, startedAt: block.startedAt, configDirectories: Pane.claudeConfigs)
        case "codex":
            id = Conversations.codexConversation(directory: directory, startedAt: block.startedAt,
                                                 sessionsRoot: home.appendingPathComponent(".codex/sessions"))
        default:
            id = nil
        }
        guard let id else { return nil }
        conversationID = id
        return (agent.command, id, directory, block.startedAt)
    }

    static var claudeConfigs: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var configs = [home.appendingPathComponent(".claude"), home.appendingPathComponent(".claude-personal")]
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] { configs.insert(URL(fileURLWithPath: custom), at: 0) }
        return configs
    }

    /// The command that resumes the running agent's conversation: from its
    /// hooks if it reported one, else found in the agent's own files (Claude
    /// Code's projects folder, Codex's sessions) by folder and start time.
    func findResumeCommand() -> String? {
        if let resumeCommand { return resumeCommand }
        guard let block = live.blocks.last, block.isRunning, let agent = block.agent,
              let directory = block.directory ?? self.directory,
              SSH.host(inCommandLine: block.command) == nil,
              Sandboxes.name(inCommandLine: block.command) == nil else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch agent.command {
        case "claude":
            var configs = [home.appendingPathComponent(".claude"), home.appendingPathComponent(".claude-personal")]
            if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] { configs.insert(URL(fileURLWithPath: custom), at: 0) }
            return Conversations.claudeConversation(directory: directory, startedAt: block.startedAt, configDirectories: configs)
                .flatMap { Conversations.resumeCommand(agent: "claude", id: $0, launchCommand: block.command) }
        case "codex":
            return Conversations.codexConversation(directory: directory, startedAt: block.startedAt,
                                                   sessionsRoot: home.appendingPathComponent(".codex/sessions"))
                .flatMap { Conversations.resumeCommand(agent: "codex", id: $0, launchCommand: block.command) }
        default:
            return nil
        }
    }

    /// The last `lines` lines of the screen and scrollback, trailing blanks trimmed.
    /// `normal` reads the main screen even while an agent shows its
    /// alternate screen (which has no scrollback).
    func screenText(lines: Int, normal: Bool = false) -> String {
        let rows = terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: max(lines, 1)),
                                                    buffer: normal ? .normal : .active)?.rows ?? []
        var text = rows.map { $0.text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        while text.last?.isEmpty == true { text.removeLast() }
        return text.suffix(lines).joined(separator: "\n")
    }

    /// Pastes `command` (wrapped in bracketed-paste markers when the program
    /// asked for them, as Codex and zsh do), then presses Return ~100 ms
    /// later as a separate key. Typed as one burst, Codex took the Return as
    /// part of the pasted text and left the prompt unsent.
    func send(command: String, pressReturn: Bool = true) {
        terminal.pasteText(command)
        guard pressReturn else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.terminal.send(txt: "\r") }
    }

    /// A single key: Return, Escape, Ctrl-C…
    func press(_ bytes: String) { terminal.send(txt: bytes) }

    func terminate() {
        marksObservation = nil
        terminal.terminate()
    }

    // MARK: Signals

    private func handle(_ mark: ShellMark, at: Date) {
        switch mark {
        case .promptStart:
            sendPendingCommand()
        case .inputStart:
            break
        case .commandStart(let line):
            apply(.commandStarted(line, at: at))
        case .commandEnd(let code):
            let wasRunning = live.blocks.last?.isRunning == true
            // The agent was quit: nothing to resume after a restart.
            if wasRunning, live.blocks.last?.agent != nil { resumeCommand = nil }
            apply(.commandFinished(exitCode: code, at: at))
            if wasRunning { onCommandFinished?(self) }
        }
    }

    private func sendPendingCommand() {
        guard let command = pendingCommand else { return }
        pendingCommand = nil
        // A short delay lets line editors finish drawing the prompt.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.send(command: command) }
    }

    func tick(_ now: Date) {
        let latest = clock.value
        if latest > lastSeenOutput {
            lastSeenOutput = latest
            apply(.output(at: Date(timeIntervalSinceReferenceDate: latest)))
        }
        apply(.tick(now))
    }

    fileprivate func apply(_ event: ActivityTracker.Event) {
        // Only write when something changes, so SwiftUI views observing
        // this pane are not invalidated every second.
        var next = live
        let wasAgentWorking: Bool = { if case .agentWorking = live.activity { true } else { false } }()
        let agentBlockRunning = live.blocks.last.map { $0.isRunning && $0.agent != nil } ?? false
        let effects = next.handle(event)
        live = next
        let nowWaiting: Bool = { if case .agentWaiting = next.activity { true } else { false } }()
        let nowWorking: Bool = { if case .agentWorking = next.activity { true } else { false } }()
        let agentEnded = agentBlockRunning && next.blocks.last.map { !$0.isRunning } == true
        if next.activity != tracker.activity || next.blocks != tracker.blocks
            || next.directory != tracker.directory || next.needsAttention != tracker.needsAttention {
            tracker = next
        }
        if !effects.isEmpty { onEffects?(effects) }
        if !wasAgentWorking && nowWorking { onTurnStarted?(self) }
        if (wasAgentWorking && nowWaiting) || agentEnded { onTurnEnded?(self) }
    }

    fileprivate func setTitle(_ value: String) {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        title = clean.isEmpty ? nil : String(clean.prefix(80))
    }

    fileprivate func processExited(_ code: Int32?) {
        apply(.processExited(code: code))
        onExit?(self)
    }
}

/// Receives SwiftTerm's callbacks and forwards them to the pane.
@MainActor
final class PaneDelegate: LocalProcessTerminalViewDelegate {
    weak var pane: Pane?
    init(pane: Pane) { self.pane = pane }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) { pane?.setTitle(title) }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory, let path = RelayCore.directory(fromOSC7: directory) else { return }
        pane?.apply(.directoryChanged(path))
    }
    func processTerminated(source: TerminalView, exitCode: Int32?) { pane?.processExited(exitCode) }
    func processFailedToStart(source: TerminalView, error: LocalProcessError) { pane?.processExited(-1) }
    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        // The root record (id "") describes the program as a whole.
        guard let record = records.first(where: { $0.id.isEmpty }) ?? records.last else { return }
        let status: ReportedStatus = switch record.state {
        case .working: .working
        case .blocked: .blocked(reason: Self.clean(record.message ?? record.title ?? record.kind?.rawValue.capitalized ?? "Needs you"))
        case .done: .done
        case .idle: .idle
        case .error: .error(message: record.message.map(Self.clean))
        }
        pane?.apply(.reported(status))
    }
    func selectionFinished(source: TerminalView) {}
    func bellRang(source: LocalProcessTerminalView, style: BellStyle) { pane?.apply(.bell) }
    func progressReported(source: LocalProcessTerminalView, report: Terminal.ProgressReport) {
        let active = report.state == .set || report.state == .indeterminate
        pane?.apply(.progress(active: active, at: Date()))
    }
    func notificationPosted(source: LocalProcessTerminalView, title: String, body: String) {
        pane?.apply(.notification(title: Self.clean(title), body: Self.clean(body)))
    }

    /// Program text is untrusted: drop control and bidi-override characters
    /// before showing it outside the terminal grid, and cap its length.
    static func clean(_ text: String) -> String {
        let banned = CharacterSet.controlCharacters
            .union(CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}"))
        let scalars = text.unicodeScalars.filter { !banned.contains($0) }
        return String(String.UnicodeScalarView(scalars).prefix(200))
    }
}

/// Pads the terminal and dims it when another pane in the split has focus.
final class PaneHostView: NSView {
    let terminal: TerminalView
    private let dim = PassThroughView()

    var isDimmed = false {
        didSet { dim.isHidden = !isDimmed }
    }

    init(terminal: TerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.background.cgColor
        terminal.translatesAutoresizingMaskIntoConstraints = false
        addSubview(terminal)
        dim.wantsLayer = true
        dim.layer?.backgroundColor = Theme.dimOverlay.cgColor
        dim.isHidden = true
        dim.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dim)
        let p = Theme.padding
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: leadingAnchor, constant: p),
            terminal.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -p / 2),
            terminal.topAnchor.constraint(equalTo: topAnchor, constant: p / 2),
            terminal.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -p / 2),
            dim.leadingAnchor.constraint(equalTo: leadingAnchor),
            dim.trailingAnchor.constraint(equalTo: trailingAnchor),
            dim.topAnchor.constraint(equalTo: topAnchor),
            dim.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // Clicking the padding focuses the terminal.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(terminal)
    }
}

/// A view that never takes mouse events.
final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
