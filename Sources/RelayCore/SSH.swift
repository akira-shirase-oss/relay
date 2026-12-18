import Foundation

/// Remote sessions over SSH.
public enum SSH {
    /// Host aliases from an OpenSSH config: every name on a `Host` line,
    /// except patterns (`*`, `?`, `!`). Sorted, without duplicates.
    public static func hosts(fromConfig text: String) -> [String] {
        var names = Set<String>()
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard let keyword = parts.first, keyword.lowercased() == "host" else { continue }
            for name in parts.dropFirst() where !name.contains(where: { "*?!".contains($0) }) {
                names.insert(name)
            }
        }
        return names.sorted()
    }

    /// The user's hosts from `~/.ssh/config`.
    public static func configuredHosts() -> [String] {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return hosts(fromConfig: text)
    }

    /// The local command that opens `host`, optionally running `remote`
    /// there. A keepalive makes a dead connection end instead of hanging.
    public static func command(host: String, remote: String?) -> String {
        var parts = ["ssh", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3", "-t", quote(host)]
        if let remote, !remote.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(quote(remote)) }
        return parts.joined(separator: " ")
    }

    /// Single-quotes a word for the shell.
    public static func quote(_ word: String) -> String {
        let safe = word.allSatisfy { $0.isLetter || $0.isNumber || "-_.@:/=+,".contains($0) }
        return safe && !word.isEmpty ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// ssh options that take a value (`-p 22`, `-i key`…).
    static let optionsWithValue: Set<Character> = ["b", "c", "D", "E", "e", "F", "I", "i", "J", "L", "l", "m",
                                                   "O", "o", "p", "Q", "R", "S", "W", "w"]

    /// The host when `line` runs ssh (possibly after `cd …&&`), else nil.
    public static func host(inCommandLine line: String) -> String? {
        for segment in AgentCatalog.segments(line) {
            let words = Array(AgentCatalog.tokenize(segment).drop(while: AgentCatalog.isAssignment))
            guard let first = words.first else { continue }
            if AgentCatalog.setUpCommands.contains(first) { continue }
            return parse(words)?.host
        }
        return nil
    }

    /// Splits an `ssh` command line into the host and the remote command.
    /// Nil when the line does not start with ssh.
    public static func parse(_ words: [String]) -> (host: String, remote: String?)? {
        guard words.first.map({ URL(fileURLWithPath: $0).lastPathComponent }) == "ssh" else { return nil }
        var i = 1
        while i < words.count, words[i].hasPrefix("-") {
            let w = words[i]
            if w == "--" { i += 1; break }
            // "-p" takes the next word; "-p22" or "-tt" do not.
            if w.count == 2, let flag = w.last, optionsWithValue.contains(flag) { i += 2 } else { i += 1 }
        }
        guard i < words.count else { return nil }
        let host = words[i]
        let rest = words[(i + 1)...]
        return (host, rest.isEmpty ? nil : rest.joined(separator: " "))
    }
}
