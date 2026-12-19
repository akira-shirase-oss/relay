import Foundation

/// Sandboxes: isolated machines where agents run without permission prompts
/// and share a real browser with the user. The local provider is Docker; a
/// cloud provider (Orgo) can sit behind the same interface later.
///
/// What a local sandbox can reach: the project (a git worktree mounted at
/// /workspace), its own home volume (agent logins, the browser profile with
/// the user's logins) and the internet. Not the Mac's home folder, browser,
/// keychain or other projects. Its desktop is served on 127.0.0.1 only,
/// behind a random per-sandbox password.
public struct SandboxSpec: Equatable, Sendable {
    public static let image = "relay-sandbox:2"
    public static let label = "io.github.akira-shirase-oss.relay.sandbox"

    public var name: String
    public var workspace: String
    public var viewerPort: Int
    public var password: String
    public var cpus = 2
    public var memoryGB = 4

    public init(name: String, workspace: String, viewerPort: Int, password: String) {
        self.name = name
        self.workspace = workspace
        self.viewerPort = viewerPort
        self.password = password
    }

    public var container: String { "relay-sb-\(name)" }
    public var homeVolume: String { "relay-sb-\(name)-home" }

    /// `docker run` arguments.
    public var runArguments: [String] {
        ["run", "--detach", "--name", container, "--hostname", name,
         "--label", "\(Self.label)=\(name)",
         "--label", "\(Self.label).port=\(viewerPort)",
         // The viewer only on this Mac, never the network.
         "--publish", "127.0.0.1:\(viewerPort):6080",
         "--env", "RELAY_VNC_PASSWORD=\(password)",
         "--volume", "\(workspace):/workspace",
         "--volume", "\(homeVolume):/home/agent",
         "--cpus", "\(cpus)", "--memory", "\(memoryGB)g", "--shm-size", "1g",
         "--security-opt", "no-new-privileges",
         Self.image]
    }

    /// The command a Relay session runs to work inside the sandbox.
    public func shellCommand(running command: String? = nil) -> String {
        let base = "docker exec -it -w /workspace \(container)"
        guard let command, !command.isEmpty else { return base + " bash -l" }
        return base + " bash -lc " + SSH.quote(command)
    }

    /// The agent command, with permission prompts off: safe because the
    /// sandbox, not the Mac, is what it can change.
    public static func agentCommand(_ agent: String) -> String? {
        switch agent {
        case "claude": "claude --dangerously-skip-permissions"
        case "codex": "codex --dangerously-bypass-approvals-and-sandbox"
        default: nil
        }
    }

    /// The desktop viewer (noVNC) for watching or taking over the browser.
    public var viewerURL: URL {
        // Best image quality, light compression: the stream never leaves the Mac.
        URL(string: "http://127.0.0.1:\(viewerPort)/vnc.html?autoconnect=1&resize=scale&quality=9&compression=2&show_dot=true&password=\(password)")!
    }

    /// A sandbox name: lower-case letters, digits and dashes.
    public static func cleanName(_ raw: String) -> String { Git.slug(raw) }

    /// 24 random URL-safe characters.
    public static func randomPassword() -> String {
        let chars = Array("abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var generator = SystemRandomNumberGenerator()
        return String((0..<24).map { _ in chars[Int(generator.next() % UInt64(chars.count))] })
    }
}

/// A sandbox as `docker ps` reports it.
public struct SandboxInfo: Codable, Equatable, Sendable {
    public var name: String
    public var running: Bool
    public var viewerPort: Int?
    public var status: String
}

public enum Sandboxes {
    /// Parses `docker ps -a --format '{{json .}}'` lines for Relay's sandboxes.
    public static func parse(psJSONLines text: String) -> [SandboxInfo] {
        text.split(separator: "\n").compactMap { line in
            guard let data = line.data(using: .utf8),
                  let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let labels = row["Labels"] as? String else { return nil }
            var name: String?
            var port: Int?
            for pair in labels.split(separator: ",") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                if kv[0] == SandboxSpec.label { name = kv[1] }
                if kv[0] == SandboxSpec.label + ".port" { port = Int(kv[1]) }
            }
            guard let name else { return nil }
            let state = (row["State"] as? String) ?? ""
            return SandboxInfo(name: name, running: state == "running", viewerPort: port,
                               status: (row["Status"] as? String) ?? state)
        }
    }

    /// The sandbox name when `line` runs inside one (`docker exec … relay-sb-NAME …`).
    public static func name(inCommandLine line: String) -> String? {
        let words = AgentCatalog.tokenize(line)
        guard words.count >= 3, words[0] == "docker", words[1] == "exec" else { return nil }
        return words.first { $0.hasPrefix("relay-sb-") }.map { String($0.dropFirst("relay-sb-".count)) }
    }

    /// The command run inside the sandbox, for agent detection.
    public static func innerCommand(_ words: [String]) -> String? {
        guard words.count >= 3, words[0] == "docker", words[1] == "exec",
              let i = words.firstIndex(where: { $0.hasPrefix("relay-sb-") }) else { return nil }
        var rest = Array(words[(i + 1)...])
        if rest.first == "bash", rest.dropFirst().first == "-lc" { rest = Array(rest.dropFirst(2)) }
        return rest.isEmpty ? nil : rest.joined(separator: " ")
    }
}

// MARK: - Running docker

/// Bytes handed from a reader thread back to the caller.
private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ new: Data) { lock.lock(); data = new; lock.unlock() }
    var value: Data { lock.lock(); defer { lock.unlock() }; return data }
}

public enum Docker {
    /// Runs `docker` with `arguments` and returns stdout; throws with stderr.
    public static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["docker"] + arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        // Read stderr on another thread so neither pipe can fill and stall docker.
        let errBox = DataBox()
        let group = DispatchGroup()
        group.enter(); DispatchQueue.global().async { errBox.set(err.fileHandleForReading.readDataToEndOfFile()); group.leave() }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        group.wait()
        let errData = errBox.value
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw WorkflowError(message.isEmpty ? "docker \(arguments.first ?? "") failed" : message)
        }
        return String(decoding: outData, as: UTF8.self)
    }

    public static var imageExists: Bool {
        (try? run(["image", "inspect", SandboxSpec.image, "--format", "{{.Id}}"])) != nil
    }

    public static func sandboxes() throws -> [SandboxInfo] {
        Sandboxes.parse(psJSONLines: try run(["ps", "--all", "--filter", "label=\(SandboxSpec.label)",
                                             "--format", "{{json .}}"]))
    }

    /// The viewer URL of an existing sandbox (port and password from docker).
    public static func viewerURL(_ name: String) throws -> URL {
        let container = "relay-sb-\(name)"
        let env = try run(["inspect", container, "--format", "{{range .Config.Env}}{{println .}}{{end}}"])
        let port = try run(["inspect", container, "--format",
                            "{{index .Config.Labels \"\(SandboxSpec.label).port\"}}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let password = env.split(separator: "\n").first(where: { $0.hasPrefix("RELAY_VNC_PASSWORD=") })?
                .dropFirst("RELAY_VNC_PASSWORD=".count),
              let p = Int(port) else { throw WorkflowError("\(name) is not a Relay sandbox") }
        var spec = SandboxSpec(name: name, workspace: "", viewerPort: p, password: String(password))
        spec.cpus = 0
        return spec.viewerURL
    }

    /// A free TCP port on 127.0.0.1.
    public static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}
