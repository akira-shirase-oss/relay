import Foundation

/// Checks run after an agent's turn (PRD 3), from `<project>/.relay/checks.json`:
///
///     { "checks": [ { "name": "tests", "command": "npm test", "timeout": 600 } ],
///       "sendFailuresBack": true }
public struct ChecksConfig: Codable, Equatable, Sendable {
    public struct Check: Codable, Equatable, Sendable {
        public var name: String
        public var command: String
        /// Seconds; default 600, at most 3600.
        public var timeout: Double?
        public init(name: String, command: String, timeout: Double? = nil) {
            self.name = name; self.command = command; self.timeout = timeout
        }
        public var effectiveTimeout: TimeInterval { min(max(timeout ?? 600, 5), 3600) }
    }

    public var checks: [Check]
    /// Type a short failure note into the agent's session so it fixes it.
    public var sendFailuresBack: Bool?

    public init(checks: [Check], sendFailuresBack: Bool? = nil) {
        self.checks = checks
        self.sendFailuresBack = sendFailuresBack
    }

    public static func url(root: String) -> URL {
        URL(fileURLWithPath: root).appendingPathComponent(".relay/checks.json")
    }

    public static func load(root: String) -> ChecksConfig? {
        guard let data = try? Data(contentsOf: url(root: root)),
              let config = try? JSONDecoder().decode(ChecksConfig.self, from: data),
              !config.checks.isEmpty else { return nil }
        return config
    }

    public func save(root: String) throws {
        let url = Self.url(root: root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

public struct CheckResult: Codable, Equatable, Sendable {
    public var passed: Bool
    /// The failing check's name (or the last one run).
    public var name: String
    public var output: String
    public var duration: TimeInterval
    public var timedOut: Bool
    public var finishedAt: Date

    /// A one-line note for the agent: what failed and how to see it.
    public var failureNote: String {
        let last = output.split(whereSeparator: \.isNewline).suffix(3).joined(separator: " | ")
        let why = timedOut ? "timed out" : "failed"
        return "Relay checks: \(name) \(why) after your last turn. Last lines: \(String(last.prefix(300))). Run `relay checks last` for the full output and fix it."
    }
}

public enum CheckRunner {
    /// Keeps only the end of the output.
    public static let maximumOutput = 64 * 1024

    /// Runs the checks in order in `directory` with the user's login shell,
    /// stopping at the first failure. Off the main thread; cancellable.
    public static func run(_ config: ChecksConfig, in directory: String, shell: String = "/bin/zsh") async -> CheckResult {
        var combined = ""
        let start = Date()
        var last = CheckResult(passed: true, name: config.checks.last?.name ?? "checks", output: "", duration: 0,
                               timedOut: false, finishedAt: start)
        for check in config.checks {
            let (code, output, timedOut) = await runOne(check.command, in: directory, timeout: check.effectiveTimeout, shell: shell)
            combined += "$ \(check.command)\n" + output + (output.hasSuffix("\n") || output.isEmpty ? "" : "\n")
            last = CheckResult(passed: code == 0 && !timedOut, name: check.name, output: String(combined.suffix(maximumOutput)),
                               duration: Date().timeIntervalSince(start), timedOut: timedOut, finishedAt: Date())
            if !last.passed || Task.isCancelled { break }
        }
        return last
    }

    static func runOne(_ command: String, in directory: String, timeout: TimeInterval, shell: String) async -> (Int32, String, Bool) {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-lc", command]
            process.currentDirectoryURL = URL(fileURLWithPath: directory)
            var env = ProcessInfo.processInfo.environment
            env["CI"] = env["CI"] ?? "1"   // non-interactive test runners
            env["RELAY_CHECK"] = "1"
            process.environment = env
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            let buffer = OutputTail(limit: maximumOutput)
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil } else { buffer.append(data) }
            }
            let once = OnceFlag()
            let timedOut = OnceFlag()
            process.terminationHandler = { p in
                pipe.fileHandleForReading.readabilityHandler = nil
                buffer.append(pipe.fileHandleForReading.readDataToEndOfFile())
                if once.claim() { continuation.resume(returning: (p.terminationStatus, buffer.text, timedOut.isClaimed)) }
            }
            do { try process.run() } catch {
                if once.claim() { continuation.resume(returning: (127, "could not run: \(error.localizedDescription)", false)) }
                return
            }
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard process.isRunning, timedOut.claim() else { return }
                // Stop the check and anything it started.
                kill(-pid, SIGTERM); process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if process.isRunning { kill(pid, SIGKILL) } }
            }
        }
    }
}

/// The last `limit` bytes of a stream.
final class OutputTail: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit: Int
    init(limit: Int) { self.limit = limit }
    func append(_ more: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(more)
        if data.count > limit { data.removeFirst(data.count - limit) }
    }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

/// A thread-safe one-shot flag.
public final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    public init() {}
    public func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
    public var isClaimed: Bool { lock.lock(); defer { lock.unlock() }; return claimed }
}
