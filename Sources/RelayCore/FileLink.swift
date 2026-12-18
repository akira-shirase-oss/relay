import Foundation

/// A file reference printed in a terminal: `src/app.ts:42:7`, `./a.swift(12)`,
/// `/abs/path.rs`, `~/notes.md`.
public struct FileLink: Equatable, Sendable {
    public var path: String
    public var line: Int?
    public var column: Int?

    /// Resolves `text` against `base` (the session's directory). Nil when it
    /// is a URL or no such file exists.
    public static func resolve(_ text: String, base: String?, exists: (String) -> Bool = {
        FileManager.default.fileExists(atPath: $0)
    }) -> FileLink? {
        var s = text.trimmingCharacters(in: CharacterSet(charactersIn: "'\"`<>[],;").union(.whitespaces))
        // "(path)" wrapped whole; a trailing "(12,3)" is a position, kept below.
        if s.hasPrefix("("), s.hasSuffix(")") { s = String(s.dropFirst().dropLast()) }
        if s.contains("://") && !s.hasPrefix("file://") { return nil }
        if s.hasPrefix("file://") { s = URL(string: s)?.path ?? s }
        var line: Int?
        var column: Int?
        // path(12) or path(12,3): compiler style.
        if let open = s.lastIndex(of: "("), s.hasSuffix(")") {
            let nums = s[s.index(after: open)..<s.index(before: s.endIndex)].split(separator: ",").compactMap { Int($0) }
            if !nums.isEmpty { line = nums.first; column = nums.dropFirst().first; s = String(s[..<open]) }
        }
        // path:12 or path:12:3
        var parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if line == nil, parts.count >= 2, let n = Int(parts.last!) {
            parts.removeLast()
            if parts.count >= 2, let l = Int(parts.last!) { parts.removeLast(); line = l; column = n } else { line = n }
            s = parts.joined(separator: ":")
        }
        guard !s.isEmpty else { return nil }
        let expanded = (s as NSString).expandingTildeInPath
        let full = expanded.hasPrefix("/") ? expanded
            : ((base ?? FileManager.default.currentDirectoryPath) as NSString).appendingPathComponent(expanded)
        let path = (full as NSString).standardizingPath
        guard exists(path) else { return nil }
        return FileLink(path: path, line: line, column: column)
    }

    /// Arguments for an editor that understands `path:line:col` (`code -g`,
    /// `cursor -g`, `zed`).
    public func editorArguments(goFlag: Bool) -> [String] {
        var target = path
        if let line { target += ":\(line)" + (column.map { ":\($0)" } ?? "") }
        return goFlag ? ["-g", target] : [target]
    }
}
