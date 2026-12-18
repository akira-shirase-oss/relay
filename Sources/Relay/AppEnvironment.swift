import Foundation
import RelayCore

/// Facts about the user's machine that every session needs.
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    /// The user's login shell, from the user database.
    let shell: String
    /// Where the zsh integration lives, or nil when it could not be written.
    let integrationDirectory: URL?
    /// PATH as the user's login shell sets it. Apps started from Finder get
    /// a minimal PATH, so this is discovered once in the background and used
    /// to tell which agents are installed.
    private(set) var loginPath: String?
    private(set) var installedAgents: [Agent] = []
    private var pathTask: Task<Void, Never>?

    private init() {
        if let entry = getpwuid(getuid()), let raw = entry.pointee.pw_shell,
           case let path = String(cString: raw), FileManager.default.isExecutableFile(atPath: path) {
            shell = path
        } else {
            shell = "/bin/zsh"
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support.appendingPathComponent("Relay/shell-integration/zsh", isDirectory: true)
        do {
            try ShellIntegration.install(in: directory)
            integrationDirectory = directory
        } catch {
            NSLog("Relay: shell integration disabled: \(error)")
            integrationDirectory = nil
        }
        installedAgents = Self.agents(onPath: ProcessInfo.processInfo.environment["PATH"] ?? "")
    }

    /// Starts PATH discovery once; safe to call repeatedly.
    func discoverLoginPath() {
        guard pathTask == nil else { return }
        let shell = self.shell
        pathTask = Task {
            let path = await Self.readLoginPath(shell: shell)
            if let path {
                self.loginPath = path
                self.installedAgents = Self.agents(onPath: path)
            }
        }
    }

    /// `Relay.app/Contents/Helpers`, which holds the `relay` command.
    let helpersDirectory: String? = {
        let dir = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").path
        return FileManager.default.isExecutableFile(atPath: dir + "/relay") ? dir : nil
    }()

    /// The environment for a pane's shell. `sessionID` lets `relay` inside
    /// the session know which session it is running in.
    func environmentForShell(sessionID: String?, socketPath: String?) -> [String] {
        var env = ShellIntegration.environment(
            base: ProcessInfo.processInfo.environment,
            shell: shell,
            integrationDirectory: integrationDirectory,
            loginPath: nil // the login shell sets PATH itself
        )
        if let sessionID { env["RELAY_SESSION_ID"] = sessionID }
        if let socketPath { env["RELAY_SOCKET"] = socketPath }
        // Appended, so `relay` never shadows a tool the user already has.
        // macOS's path_helper keeps existing entries when the login shell
        // rebuilds PATH.
        if let helpersDirectory {
            env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + helpersDirectory
            env["RELAY_CLI"] = helpersDirectory + "/relay"
        }
        return env.map { "\($0.key)=\($0.value)" }
    }

    static func agents(onPath path: String) -> [Agent] {
        let dirs = path.split(separator: ":").map(String.init)
        let extra = ["\(NSHomeDirectory())/.local/bin", "\(NSHomeDirectory())/.claude/local",
                     "/opt/homebrew/bin", "/usr/local/bin"]
        let fm = FileManager.default
        return AgentCatalog.known.filter { agent in
            (dirs + extra).contains { fm.isExecutableFile(atPath: "\($0)/\(agent.command)") }
        }
    }

    /// Runs `shell -l -i -c` and reads PATH between markers, ignoring any
    /// noise the user's startup files print. Gives up after 5 seconds.
    nonisolated static func readLoginPath(shell: String) async -> String? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-l", "-i", "-c", "printf '__RELAY_PATH_START__%s__RELAY_PATH_END__' \"$PATH\""]
            var env = ProcessInfo.processInfo.environment
            env["RELAY_PATH_PROBE"] = "1"
            process.environment = env
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            let once = OnceFlag()
            @Sendable func finish(_ value: String?) {
                if once.claim() { continuation.resume(returning: value) }
            }
            process.terminationHandler = { _ in
                let data = out.fileHandleForReading.readDataToEndOfFile()
                let text = String(decoding: data, as: UTF8.self)
                guard let start = text.range(of: "__RELAY_PATH_START__"),
                      let end = text.range(of: "__RELAY_PATH_END__", range: start.upperBound..<text.endIndex)
                else { return finish(nil) }
                finish(String(text[start.upperBound..<end.lowerBound]))
            }
            do { try process.run() } catch { return finish(nil) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if process.isRunning { process.terminate() }
                finish(nil)
            }
        }
    }
}

/// A thread-safe one-shot flag.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
