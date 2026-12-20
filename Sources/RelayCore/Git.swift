import Foundation

/// One changed file in a working tree.
public struct FileChange: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable { case modified, added, deleted, untracked, binary }
    public let path: String
    public let added: Int
    public let removed: Int
    public let kind: Kind
    public var id: String { path }

    /// Relay's own project files (`.relay/checks.json`, the memory export):
    /// written by Relay or the user, never an agent's work for review.
    public var isRelayOwn: Bool { path == ".relay" || path.hasPrefix(".relay/") }
}

public struct GitError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
    public var description: String { message }
}

/// A thin, testable wrapper over the `git` command line.
public struct Git: Sendable {
    public var executable: String

    public init(executable: String = "/usr/bin/git") {
        self.executable = executable
    }

    /// Runs git and returns stdout. Throws with stderr when git fails.
    /// With `maxOutputBytes`, keeps only that much of stdout (the rest is
    /// read and dropped, so git never blocks on a full pipe).
    public func run(_ arguments: [String], in directory: String,
                    allowedExitCodes: Set<Int32> = [0], maxOutputBytes: Int = .max) async throws -> String {
        let executable = self.executable
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["-C", directory] + arguments
            var environment = ProcessInfo.processInfo.environment
            environment["GIT_TERMINAL_PROMPT"] = "0"
            environment["GIT_OPTIONAL_LOCKS"] = "0" // never take index.lock for reads
            process.environment = environment
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = FileHandle.nullDevice
            // Read both pipes concurrently so a large diff cannot fill a pipe
            // buffer and deadlock the child.
            let group = DispatchGroup()
            nonisolated(unsafe) var outData = Data(), errData = Data()
            group.enter()
            DispatchQueue.global().async { outData = Self.read(out.fileHandleForReading, limit: maxOutputBytes); group.leave() }
            group.enter()
            DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            process.terminationHandler = { process in
                group.notify(queue: .global()) {
                    if allowedExitCodes.contains(process.terminationStatus) {
                        continuation.resume(returning: String(decoding: outData, as: UTF8.self))
                    } else {
                        let message = String(decoding: errData, as: UTF8.self)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(throwing: GitError(message: message.isEmpty
                            ? "git \(arguments.first ?? "") failed (\(process.terminationStatus))" : message))
                    }
                }
            }
            do {
                try process.run()
            } catch {
                try? out.fileHandleForWriting.close()
                try? err.fileHandleForWriting.close()
                continuation.resume(throwing: GitError(message: "Could not run git: \(error.localizedDescription)"))
            }
        }
    }

    static func read(_ handle: FileHandle, limit: Int) -> Data {
        guard limit < .max else { return handle.readDataToEndOfFile() }
        var data = Data()
        while true {
            let chunk = handle.availableData // empty at end of file
            if chunk.isEmpty { return data }
            if data.count < limit { data.append(chunk.prefix(limit - data.count)) }
        }
    }

    /// The top of the repository containing `directory`, or nil if none.
    public func repositoryRoot(for directory: String) async -> String? {
        let root = try? await run(["rev-parse", "--show-toplevel"], in: directory)
        return root?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    /// The current branch name, or a short commit id when detached.
    public func branch(in directory: String) async -> String? {
        if let name = try? await run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: directory)
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return try? await run(["rev-parse", "--short", "HEAD"], in: directory)
            .trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    /// Uncommitted changes against HEAD, plus untracked files.
    public func changes(in directory: String) async throws -> [FileChange] {
        let hasHead = (try? await run(["rev-parse", "--verify", "--quiet", "HEAD"], in: directory)) != nil
        var result: [FileChange] = []
        if hasHead {
            let numstat = try await run(["diff", "--numstat", "-z", "--no-renames", "HEAD"], in: directory)
            let status = try await run(["diff", "--name-status", "-z", "--no-renames", "HEAD"], in: directory)
            result = Self.parse(numstatZ: numstat, nameStatusZ: status)
        }
        let untracked = try await run(["ls-files", "--others", "--exclude-standard", "-z"], in: directory)
        for path in untracked.split(separator: "\0") where !path.isEmpty {
            let lines = Self.lineCount(atPath: (directory as NSString).appendingPathComponent(String(path)))
            result.append(FileChange(path: String(path), added: lines, removed: 0, kind: .untracked))
        }
        return result
    }

    /// Lines in a new file, as `git diff` would count them added: 0 for a
    /// binary file (a NUL byte), a link, or one over `limit` bytes (not read).
    static func lineCount(atPath path: String, limit: Int = 1 << 20) -> Int {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue, size > 0, size <= limit,
              let data = FileManager.default.contents(atPath: path), !data.contains(0) else { return 0 }
        let newlines = data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        return data.last == 0x0A ? newlines : newlines + 1
    }

    /// The patch for one file (untracked files are shown as all-added).
    public func diff(file: FileChange, in directory: String) async throws -> String {
        if file.kind == .untracked {
            // `git diff --no-index` exits 1 when the files differ, which is
            // always the case here.
            return try await run(["diff", "--no-color", "--no-index", "--", "/dev/null", file.path],
                                 in: directory, allowedExitCodes: [0, 1])
        }
        return try await run(["diff", "--no-color", "HEAD", "--", file.path], in: directory)
    }

    /// Creates `<parent>/<repo>.worktrees/<name>` on a new branch `relay/<name>`
    /// from the current HEAD, and returns its path.
    public func createWorktree(repositoryRoot root: String, name: String) async throws -> String {
        let slug = Self.slug(name)
        guard !slug.isEmpty else { throw GitError(message: "The worktree name is empty.") }
        let path = Self.worktreePath(repositoryRoot: root, slug: slug)
        if FileManager.default.fileExists(atPath: path) {
            throw GitError(message: "\(path) already exists.")
        }
        _ = try await run(["worktree", "add", "-b", "relay/\(slug)", path, "HEAD"], in: root)
        return path
    }

    /// Facts about a worktree Relay created, for the review step.
    public struct WorktreeInfo: Equatable, Sendable {
        public var path: String
        /// The main checkout the worktree belongs to.
        public var mainRoot: String
        /// The worktree's branch, e.g. relay/claude-1218-1405.
        public var branch: String
        /// The branch checked out in the main checkout (the merge target).
        public var targetBranch: String
        public var uncommittedFiles: Int
        public var commitsAhead: Int
    }

    public func worktreeInfo(_ path: String) async throws -> WorktreeInfo {
        let common = try await run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let mainRoot = URL(fileURLWithPath: common).deletingLastPathComponent().path
        guard let branch = await self.branch(in: path), let target = await self.branch(in: mainRoot) else {
            throw GitError(message: "Could not read the branches of \(path).")
        }
        let status = try await run(["status", "--porcelain"], in: path)
        let ahead = try await run(["rev-list", "--count", "\(target)..\(branch)"], in: mainRoot)
        return WorktreeInfo(path: path, mainRoot: mainRoot, branch: branch, targetBranch: target,
                            uncommittedFiles: status.split(separator: "\n").count,
                            commitsAhead: Int(ahead.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
    }

    /// Merges the worktree's branch into the main checkout's current branch.
    /// Refuses when the worktree has uncommitted changes (they would not be
    /// merged) or the main checkout is not clean. A conflicting merge is
    /// aborted, leaving everything as it was.
    public func mergeWorktree(_ info: WorktreeInfo) async throws -> String {
        guard info.uncommittedFiles == 0 else {
            throw GitError(message: "The worktree has \(info.uncommittedFiles) uncommitted file(s); commit them first.")
        }
        let mainStatus = try await run(["status", "--porcelain", "--untracked-files=no"], in: info.mainRoot)
        guard mainStatus.isEmpty else {
            throw GitError(message: "\(info.mainRoot) has uncommitted changes; commit or stash them first.")
        }
        guard info.commitsAhead > 0 else { return "Nothing to merge: \(info.branch) has no new commits." }
        do {
            _ = try await run(["merge", "--no-ff", "--no-edit", info.branch], in: info.mainRoot)
        } catch {
            _ = try? await run(["merge", "--abort"], in: info.mainRoot)
            throw GitError(message: "The merge had conflicts and was aborted; nothing changed. Merge \(info.branch) by hand.")
        }
        return "Merged \(info.commitsAhead) commit(s) from \(info.branch) into \(info.targetBranch)."
    }

    /// Removes the worktree folder and deletes its branch. Uncommitted work
    /// and unmerged commits in it are lost; the caller confirms first.
    public func discardWorktree(_ info: WorktreeInfo) async throws {
        _ = try await run(["worktree", "remove", "--force", info.path], in: info.mainRoot)
        _ = try await run(["branch", "-D", info.branch], in: info.mainRoot)
    }

    public static func worktreePath(repositoryRoot root: String, slug: String) -> String {
        let url = URL(fileURLWithPath: root)
        let repoName = url.lastPathComponent
        return url.deletingLastPathComponent()
            .appendingPathComponent("\(repoName).worktrees")
            .appendingPathComponent(slug).path
    }

    /// Lower-case letters, digits and single dashes; at most 40 characters.
    public static func slug(_ text: String) -> String {
        var out = ""
        for scalar in text.lowercased().unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else if !out.isEmpty, !out.hasSuffix("-") {
                out.append("-")
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return String(out.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Parses `git diff --numstat -z` and `--name-status -z` (no renames).
    static func parse(numstatZ: String, nameStatusZ: String) -> [FileChange] {
        // name-status -z: STATUS \0 PATH \0 ...
        var kinds: [String: FileChange.Kind] = [:]
        let statusFields = nameStatusZ.split(separator: "\0", omittingEmptySubsequences: false)
        var i = 0
        while i + 1 < statusFields.count {
            let code = statusFields[i], path = String(statusFields[i + 1])
            switch code.first {
            case "A": kinds[path] = .added
            case "D": kinds[path] = .deleted
            default: kinds[path] = .modified
            }
            i += 2
        }
        // numstat -z: "ADDED\tREMOVED\tPATH" \0 ...
        var result: [FileChange] = []
        for record in numstatZ.split(separator: "\0") where !record.isEmpty {
            let parts = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let path = String(parts[2])
            if parts[0] == "-" {
                result.append(FileChange(path: path, added: 0, removed: 0, kind: .binary))
            } else {
                result.append(FileChange(path: path, added: Int(parts[0]) ?? 0, removed: Int(parts[1]) ?? 0,
                                         kind: kinds[path] ?? .modified))
            }
        }
        return result
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
