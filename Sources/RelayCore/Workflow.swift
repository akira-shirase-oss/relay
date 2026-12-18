import Foundation

/// A saved, reusable set of sessions: "start the dev server, then the test
/// watcher, then Claude Code in the repo". Agents and people write the same
/// plain JSON file, so an agent can build a workflow by writing a file or
/// with `relay workflow save`.
///
///     {
///       "name": "dev",
///       "description": "Server, tests and an agent",
///       "steps": [
///         { "title": "server", "command": "npm run dev" },
///         { "title": "tests", "command": "npm test -- --watch" },
///         { "title": "agent", "command": "claude", "directory": "packages/api", "focus": true }
///       ]
///     }
public struct Workflow: Codable, Equatable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        /// The session's name in the sidebar.
        public var title: String?
        /// Relative to the project (or, for personal workflows, to the
        /// folder it is run from), `~/…`, or absolute. Default: that folder.
        public var directory: String?
        /// The command to run. Without one the step is a plain shell.
        public var command: String?
        /// Start only once the previous step's command has stopped (for
        /// example: install dependencies, then start the server).
        public var waitForPrevious: Bool?
        /// Show this session when it opens (otherwise it opens in the background).
        public var focus: Bool?

        public init(title: String? = nil, directory: String? = nil, command: String? = nil,
                    waitForPrevious: Bool? = nil, focus: Bool? = nil) {
            self.title = title
            self.directory = directory
            self.command = command
            self.waitForPrevious = waitForPrevious
            self.focus = focus
        }
    }

    public var name: String
    public var description: String?
    public var steps: [Step]

    public init(name: String, description: String? = nil, steps: [Step]) {
        self.name = name
        self.description = description
        self.steps = steps
    }

    public static let maximumSteps = 20

    /// Problems that would stop the workflow from running, in words.
    public func problems() -> [String] {
        var problems: [String] = []
        if Git.slug(name).isEmpty { problems.append("the name needs letters or digits") }
        if steps.isEmpty { problems.append("it has no steps") }
        if steps.count > Self.maximumSteps { problems.append("it has more than \(Self.maximumSteps) steps") }
        if steps.first?.waitForPrevious == true { problems.append("the first step cannot wait for a previous one") }
        return problems
    }

    /// The same workflow with every step's directory made absolute.
    public func resolved(base: String) -> Workflow {
        var copy = self
        copy.steps = steps.map { step in
            var s = step
            s.directory = (step.directory ?? ".").expandingTilde(relativeTo: base)
            return s
        }
        return copy
    }
}

/// Where workflows live and how they are found.
public enum WorkflowLibrary {
    public enum Scope: String, Codable, Sendable { case project, personal }

    public struct Entry: Codable, Equatable, Sendable {
        public var name: String
        public var scope: Scope
        public var path: String
        public var description: String?
        public var stepCount: Int
        /// Set when the file could not be read.
        public var problem: String?
    }

    /// `<project>/.relay/workflows`: committed with the repository.
    public static func projectDirectory(root: String) -> URL {
        URL(fileURLWithPath: root).appendingPathComponent(".relay/workflows", isDirectory: true)
    }

    /// `~/Library/Application Support/Relay/workflows` (or `RELAY_WORKFLOWS`).
    public static func personalDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["RELAY_WORKFLOWS"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relay/workflows", isDirectory: true)
    }

    /// The nearest folder at or above `directory` that holds `.relay` or `.git`.
    public static func projectRoot(for directory: String) -> String? {
        var url = URL(fileURLWithPath: directory).standardizedFileURL
        let fm = FileManager.default
        while true {
            if fm.fileExists(atPath: url.appendingPathComponent(".relay").path)
                || fm.fileExists(atPath: url.appendingPathComponent(".git").path) {
                return url.path
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { return nil }
            url = parent
        }
    }

    /// Project workflows first, then personal ones; a project workflow hides
    /// a personal one with the same name.
    public static func entries(projectRoot: String?, environment: [String: String] = ProcessInfo.processInfo.environment) -> [Entry] {
        var result: [Entry] = []
        var seen = Set<String>()
        var sources: [(Scope, URL)] = []
        if let projectRoot { sources.append((.project, projectDirectory(root: projectRoot))) }
        sources.append((.personal, personalDirectory(environment: environment)))
        for (scope, dir) in sources {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for file in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = file.deletingPathExtension().lastPathComponent
                guard !seen.contains(name) else { continue }
                seen.insert(name)
                do {
                    let workflow = try read(file)
                    result.append(Entry(name: name, scope: scope, path: file.path, description: workflow.description,
                                        stepCount: workflow.steps.count, problem: workflow.problems().first))
                } catch {
                    result.append(Entry(name: name, scope: scope, path: file.path, description: nil, stepCount: 0,
                                        problem: "\(error)"))
                }
            }
        }
        return result
    }

    public static func find(_ name: String, projectRoot: String?,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> Entry? {
        let slug = Git.slug(name)
        return entries(projectRoot: projectRoot, environment: environment).first { $0.name == slug }
    }

    public static func read(_ url: URL) throws -> Workflow {
        let data = try Data(contentsOf: url)
        guard data.count <= 256 * 1024 else { throw WorkflowError("\(url.lastPathComponent) is too large") }
        do {
            return try JSONDecoder().decode(Workflow.self, from: data)
        } catch let error as DecodingError {
            throw WorkflowError("\(url.lastPathComponent) is not a valid workflow: \(describe(error))")
        }
    }

    /// Saves under the workflow's slug and returns the file. Refuses to
    /// overwrite unless `replace` is true.
    @discardableResult
    public static func save(_ workflow: Workflow, scope: Scope, projectRoot: String?, replace: Bool,
                            environment: [String: String] = ProcessInfo.processInfo.environment) throws -> URL {
        if let problem = workflow.problems().first { throw WorkflowError("Cannot save: \(problem).") }
        let dir: URL
        switch scope {
        case .project:
            guard let projectRoot else { throw WorkflowError("Not inside a project (no .git or .relay folder); use --personal.") }
            dir = projectDirectory(root: projectRoot)
        case .personal:
            dir = personalDirectory(environment: environment)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var copy = workflow
        copy.name = Git.slug(workflow.name)
        let file = dir.appendingPathComponent(copy.name + ".json")
        if !replace, FileManager.default.fileExists(atPath: file.path) {
            throw WorkflowError("A workflow named \(copy.name) already exists (use --replace).")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(copy).write(to: file, options: .atomic)
        return file
    }

    /// The directory a workflow's relative paths start from.
    public static func base(for entry: Entry, runFrom directory: String) -> String {
        switch entry.scope {
        case .project:
            // <root>/.relay/workflows/x.json -> <root>
            return URL(fileURLWithPath: entry.path).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().path
        case .personal:
            return directory
        }
    }

    /// Writes `path` relative to `root` when it is inside it ("." for the root).
    public static func relativePath(_ path: String, to root: String?) -> String {
        guard let root else { return path }
        let r = URL(fileURLWithPath: root).standardizedFileURL.path
        let p = URL(fileURLWithPath: path).standardizedFileURL.path
        if p == r { return "." }
        if p.hasPrefix(r + "/") { return String(p.dropFirst(r.count + 1)) }
        return path
    }

    private static func describe(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _): "missing \"\(key.stringValue)\""
        case .typeMismatch(_, let c), .valueNotFound(_, let c):
            "wrong type at \(c.codingPath.map(\.stringValue).joined(separator: "."))"
        case .dataCorrupted(let c): c.debugDescription
        @unknown default: "\(error)"
        }
    }
}

public struct WorkflowError: Error, CustomStringConvertible, Equatable {
    public let description: String
    public init(_ description: String) { self.description = description }
}
