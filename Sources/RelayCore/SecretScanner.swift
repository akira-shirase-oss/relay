import Darwin
import Foundation

/// One possible secret. It carries a masked copy of the value (its first
/// four characters and "…"), never the value itself.
public struct SecretFinding: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case awsAccessKey, awsSecretKey, githubToken, openAIKey, anthropicKey, stripeKey, slackToken
        case privateKey, bearerToken, assignedSecret

        public var title: String {
            switch self {
            case .awsAccessKey: "AWS access key ID"
            case .awsSecretKey: "AWS secret access key"
            case .githubToken: "GitHub token"
            case .openAIKey: "OpenAI API key"
            case .anthropicKey: "Anthropic API key"
            case .stripeKey: "Stripe live key"
            case .slackToken: "Slack token"
            case .privateKey: "Private key"
            case .bearerToken: "Bearer token"
            case .assignedSecret: "Secret value"
            }
        }
    }

    public var kind: Kind
    /// The file it is in, when known (diffs and working trees).
    public var file: String?
    /// 1-based; in a diff, the line in the new version of the file.
    public var line: Int
    public var masked: String
    /// The name the value is assigned to (`DB_PASSWORD`), for assignments.
    public var name: String?

    public init(kind: Kind, file: String? = nil, line: Int, masked: String, name: String? = nil) {
        self.kind = kind
        self.file = file
        self.line = line
        self.masked = masked
        self.name = name
    }

    /// "GitHub token", or "Secret value in DB_PASSWORD".
    public var label: String { name.map { "\(kind.title) in \($0)" } ?? kind.title }
}

public struct SecretReport: Equatable, Sendable {
    public var findings: [SecretFinding] = []
    /// False when part of the input was over the size limit and not checked.
    public var complete = true

    public init(findings: [SecretFinding] = [], complete: Bool = true) {
        self.findings = findings
        self.complete = complete
    }
}

/// Finds keys and tokens in text before it leaves the Mac: a commit, a
/// merge, an exported transcript, a board post (PRD 7).
///
/// What it looks for: AWS access key IDs and secret keys, GitHub, OpenAI,
/// Anthropic, Stripe live and Slack tokens, PEM private keys, bearer tokens,
/// and random-looking values assigned to names ending in KEY, SECRET, TOKEN,
/// PASSWORD (and similar).
///
/// What it leaves alone, on purpose:
/// - placeholders (`your-api-key`, `xxxx`, `<token>`, `changeme`, `example`,
///   `dummy`, anything containing `test`, `fake`, `sample`, `mock`, `...`);
/// - test-mode keys: Stripe `sk_test_`/`rk_test_` cannot move money and are
///   all over docs and fixtures, and `sk-test-…` is no real provider's
///   format (it is a placeholder);
/// - references to a secret rather than the secret: `$FOO`, `${FOO}`,
///   `process.env.X`, `os.environ[...]`, `getenv(...)`, `${{ secrets.X }}`,
///   `<%= ENV[...] %>`, and in code files any unquoted value (a variable);
/// - values without a digit, with spaces, or made of plain words
///   (`release-2024-candidate`), paths and URLs;
/// - hashes: `sha512-…` integrity values, `h1:` sums, and in lockfiles
///   (Package.resolved, package-lock.json, Cargo.lock, …) every value that
///   is not a known token format, so commit revisions and checksums pass.
///
/// Cost: one pass of a few regular expressions over at most `maxBytes`.
public enum SecretScanner {
    /// The most text one scan reads; past it the report is incomplete.
    public static let maxBytes = 2 * 1024 * 1024

    /// The secrets in `text` (only its first `maxBytes`). `file` names where
    /// the text comes from: lockfiles and code files are read differently.
    public static func scan(_ text: String, file: String? = nil) -> SecretReport {
        let (head, complete) = capped(Substring(text))
        let ns = NSString(string: String(head))
        let rules = Rules(path: file)
        let hits = matches(in: ns, rules: { _ in rules })
        let lines = lineIndices(ns, at: hits.map(\.anchor))
        let findings = zip(hits, lines).map { hit, line in
            SecretFinding(kind: hit.kind, file: file, line: line + 1, masked: masked(ns.substring(with: hit.value)), name: hit.name)
        }
        return SecretReport(findings: findings, complete: complete)
    }

    /// The secrets in the lines a unified diff adds (`git diff` output, one
    /// or many files). Removed and context lines are not read.
    public static func scan(patch: String) -> SecretReport {
        var lines: [Substring] = [], places: [(String?, Int)] = [], rules: [Rules] = []
        var bytes = 0, complete = true
        for added in addedLines(patch) {
            bytes += added.text.utf8.count + 1
            if bytes > maxBytes { complete = false; break }
            lines.append(added.text)
            places.append((added.file, added.line))
            rules.append(Rules(path: added.file))
        }
        let findings = findings(lines: lines, places: { places[$0] }, rules: { rules[$0] })
        return SecretReport(findings: findings, complete: complete)
    }

    /// `text` with every secret's value replaced by its masked form
    /// (`ghp_…`). Reads the whole text, `maxBytes` at a time (split at line
    /// ends), so the cost grows with its length. A private key that crosses
    /// one of those splits is masked only up to it.
    public static func mask(_ text: String) -> String {
        var out = "", rest = Substring(text)
        while !rest.isEmpty {
            let chunk = capped(rest).text
            rest = Substring(rest.unicodeScalars[chunk.unicodeScalars.endIndex...])
            let ns = NSMutableString(string: String(chunk))
            for hit in matches(in: ns, rules: { _ in Rules() }).reversed() {
                ns.replaceCharacters(in: hit.value, with: masked(ns.substring(with: hit.value)))
            }
            out += ns as String
        }
        return out
    }

    /// The first four characters and "…".
    public static func masked(_ value: String) -> String { String(value.prefix(4)) + "…" }

    /// Lines for an alert: `path:12  GitHub token  ghp_…`, at most `limit`.
    public static func summary(_ findings: [SecretFinding], limit: Int = 8) -> String {
        var lines = findings.prefix(limit).map { f in
            let place = f.file.map { "\(UntrustedText.clean($0, multiline: false)):\(f.line)" } ?? "Line \(f.line)"
            return "\(place)  \(f.label)  \(f.masked)"
        }
        if findings.count > limit { lines.append("… and \(findings.count - limit) more") }
        return lines.joined(separator: "\n")
    }

    static let lockfiles: Set<String> = [
        "package.resolved", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "bun.lock",
        "cargo.lock", "gemfile.lock", "poetry.lock", "pipfile.lock", "uv.lock", "composer.lock", "go.sum",
        "podfile.lock", "flake.lock", "mix.lock", "pubspec.lock", "packages.lock.json", "gradle.lockfile",
    ]

    public static func isLockfile(_ path: String) -> Bool {
        lockfiles.contains((path as NSString).lastPathComponent.lowercased())
    }

    /// Source files: a secret there is a string literal, so an unquoted
    /// value after `token =` is a variable, not a secret.
    static let codeExtensions: Set<String> = [
        "swift", "m", "mm", "h", "c", "cc", "cpp", "hpp", "rs", "go", "java", "kt", "kts", "scala", "cs", "fs",
        "js", "jsx", "mjs", "cjs", "ts", "tsx", "svelte", "vue", "py", "rb", "php", "pl", "lua", "dart", "ex", "exs",
        "erl", "hs", "ml", "clj", "zig", "nim", "jl", "r",
    ]

    // MARK: - Scanning

    struct Rules {
        var lockfile = false
        var code = false
        init(path: String? = nil) {
            guard let path else { return }
            lockfile = SecretScanner.isLockfile(path)
            code = SecretScanner.codeExtensions.contains((path as NSString).pathExtension.lowercased())
        }
    }

    struct Hit {
        var kind: SecretFinding.Kind
        /// The secret's own characters (UTF-16), the part that is masked.
        var value: NSRange
        /// Where the finding is reported (a private key: its BEGIN line).
        var anchor: Int
        var name: String?
    }

    /// Findings in `lines` joined by "\n", placed by `places(lineIndex)`.
    private static func findings(lines: [Substring], places: (Int) -> (String?, Int),
                                 rules: (Int) -> Rules) -> [SecretFinding] {
        guard !lines.isEmpty else { return [] }
        let ns = NSString(string: lines.joined(separator: "\n"))
        let starts = lineStarts(lines)
        return matches(in: ns, rules: { rules(lineIndex(of: $0, starts: starts)) }).map { hit in
            let (file, line) = places(lineIndex(of: hit.anchor, starts: starts))
            return SecretFinding(kind: hit.kind, file: file, line: line, masked: masked(ns.substring(with: hit.value)), name: hit.name)
        }
    }

    /// Lines split at "\n" only, so a CRLF line keeps its "\r" and joining
    /// them with "\n" gives back the text exactly.
    static func splitLines(_ text: Substring) -> [Substring] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(Substring.init)
    }

    /// The 0-based line of each UTF-16 offset, counting line ends once.
    static func lineIndices(_ ns: NSString, at offsets: [Int]) -> [Int] {
        guard let last = offsets.max(), last > 0 else { return offsets.map { _ in 0 } }
        var buffer = [unichar](repeating: 0, count: last)
        ns.getCharacters(&buffer, range: NSRange(location: 0, length: last))
        var result = [Int](repeating: 0, count: offsets.count)
        var count = 0, position = 0
        for i in offsets.indices.sorted(by: { offsets[$0] < offsets[$1] }) {
            while position < offsets[i] {
                if buffer[position] == 10 { count += 1 }
                position += 1
            }
            result[i] = count
        }
        return result
    }

    /// UTF-16 offset of each line's first character in the joined text.
    private static func lineStarts(_ lines: [Substring]) -> [Int] {
        var starts: [Int] = [], offset = 0
        starts.reserveCapacity(lines.count)
        for line in lines {
            starts.append(offset)
            offset += line.utf16.count + 1
        }
        return starts
    }

    private static func lineIndex(of offset: Int, starts: [Int]) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// Every secret in `ns`, in text order. `rules` says how to read the
    /// line at a UTF-16 offset (a lockfile's, a code file's).
    static func matches(in ns: NSString, rules: (Int) -> Rules) -> [Hit] {
        let length = ns.length, full = NSRange(location: 0, length: length)
        let string = ns as String // bridged back without a copy
        var hits: [Hit] = [], taken = Taken()
        func accept(_ hit: Hit) {
            hits.append(hit)
            taken.insert(hit.value)
        }

        // 1. Private keys: the base64 body between BEGIN and END.
        for m in Patterns.pemHeader.matches(in: string, range: full) {
            let body = pemBody(ns, after: NSMaxRange(m.range))
            guard body.length > 0, looksLikeKeyBody(ns.substring(with: body)), !taken.overlaps(body) else { continue }
            accept(Hit(kind: .privateKey, value: body, anchor: m.range.location))
        }

        // 2. Tokens with a known prefix: find the prefixes (one cheap pass),
        // then read the token in place.
        for m in Patterns.tokenStart.matches(in: string, range: full) {
            let at = m.range.location
            let window = NSRange(location: at, length: min(512, length - at))
            for shape in Patterns.tokenShapes {
                guard let token = shape.regex.firstMatch(in: string, options: [.anchored, .withTransparentBounds], range: window)
                else { continue }
                if at > 0, shape.inWord(ns.character(at: at - 1)) { break } // `task-…` is not `sk-…`
                let text = ns.substring(with: token.range)
                if looksLikeToken(text, kind: shape.kind), !taken.overlaps(token.range) {
                    accept(Hit(kind: shape.kind, value: token.range, anchor: at))
                }
                break
            }
        }

        // 3. Authorization: Bearer …
        for m in Patterns.bearer.matches(in: string, range: full) {
            let range = m.range(at: 1)
            if looksRandom(ns.substring(with: range), minLength: 20), !taken.overlaps(range) {
                accept(Hit(kind: .bearerToken, value: range, anchor: range.location))
            }
        }

        // 4. Values assigned to names ending in KEY, SECRET, TOKEN, PASSWORD…
        for m in Patterns.assignment.matches(in: string, range: full) {
            guard let group = (1...4).first(where: { m.range(at: $0).location != NSNotFound }) else { continue }
            let value = m.range(at: group), here = rules(m.range.location)
            if group == 4 && here.code { continue } // unquoted in code: a variable, not a literal
            guard !taken.overlaps(value) else { continue }
            let name = assignedName(ns, keywordStart: m.range.location)
            let text = ns.substring(with: value)
            if isAWSSecretName(name), text.utf16.count == 40, text.utf16.allSatisfy(isBase64), looksLikeAWSSecret(text) {
                accept(Hit(kind: .awsSecretKey, value: value, anchor: value.location))
                continue
            }
            guard !here.lockfile, !excludedName(name), looksRandom(text, minLength: 12) else { continue }
            accept(Hit(kind: .assignedSecret, value: value, anchor: value.location, name: name))
        }
        return hits.sorted { $0.value.location < $1.value.location }
    }

    /// Ranges already reported, sorted and apart, so a value is reported once
    /// (the most specific rule wins) without a quadratic search.
    struct Taken {
        private var ranges: [NSRange] = []

        func overlaps(_ range: NSRange) -> Bool {
            let i = firstStarting(atOrAfter: NSMaxRange(range))
            return i > 0 && NSMaxRange(ranges[i - 1]) > range.location
        }

        mutating func insert(_ range: NSRange) {
            ranges.insert(range, at: firstStarting(atOrAfter: range.location))
        }

        private func firstStarting(atOrAfter location: Int) -> Int {
            var low = 0, high = ranges.count
            while low < high {
                let mid = (low + high) / 2
                if ranges[mid].location < location { low = mid + 1 } else { high = mid }
            }
            return low
        }
    }

    /// `aws_secret_access_key`, `AWS_SECRET_KEY`, `SecretAccessKey`.
    private static func isAWSSecretName(_ name: String) -> Bool {
        let flat = name.lowercased().filter { $0.isLetter }
        return flat.hasSuffix("secretaccesskey") || flat.hasSuffix("awssecretkey")
    }

    /// The identifier that ends with the matched keyword (`DB_PASSWORD`).
    private static func assignedName(_ ns: NSString, keywordStart: Int) -> String {
        var start = keywordStart
        while start > 0, keywordStart - start < 60, let scalar = Unicode.Scalar(ns.character(at: start - 1)),
              scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) || "_.-".unicodeScalars.contains(scalar) {
            start -= 1
        }
        var end = keywordStart
        while end < ns.length, let scalar = Unicode.Scalar(ns.character(at: end)), scalar.isASCII,
              CharacterSet.alphanumerics.contains(scalar) || scalar == "_" {
            end += 1
        }
        return ns.substring(with: NSRange(location: start, length: end - start))
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
    }

    /// Names whose values are public or are digests, not secrets.
    private static func excludedName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["public", "publishable", "fingerprint", "gpg", "pgp", "checksum", "digest"].contains { lower.contains($0) }
    }

    /// The body of a PEM block that starts at `offset`: up to its END line,
    /// or, when that is missing (cut off), the base64 lines that follow.
    private static func pemBody(_ ns: NSString, after offset: Int) -> NSRange {
        let window = NSRange(location: offset, length: min(64 * 1024, ns.length - offset))
        var end = ns.range(of: "-----END", options: [], range: window).location
        if end == NSNotFound {
            end = offset
            while end < NSMaxRange(window) {
                let c = ns.character(at: end)
                if isBase64(c) || c == 32 || c == 9 || c == 10 || c == 13 {
                    end += 1
                } else if c == 92, end + 1 < ns.length, [110, 114].contains(ns.character(at: end + 1)) { // \n \r
                    end += 2
                } else {
                    break
                }
            }
        }
        // Trim whitespace and literal "\n" (keys inside JSON strings).
        var start = offset
        func skippable(_ i: Int) -> Int {
            let c = ns.character(at: i)
            if c == 32 || c == 9 || c == 10 || c == 13 { return 1 }
            if c == 92, i + 1 < ns.length, [110, 114].contains(ns.character(at: i + 1)) { return 2 }
            return 0
        }
        while start < end {
            let n = skippable(start)
            if n == 0 { break }
            start += n
        }
        while end > start {
            let c = ns.character(at: end - 1)
            if c == 32 || c == 9 || c == 10 || c == 13 { end -= 1; continue }
            if end - 2 >= start, ns.character(at: end - 2) == 92, [110, 114].contains(c) { end -= 2; continue }
            break
        }
        return NSRange(location: start, length: max(0, end - start))
    }

    static func isBase64(_ c: unichar) -> Bool {
        (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 43 || c == 47 || c == 61
    }

    private static func looksLikeKeyBody(_ body: String) -> Bool {
        let base64 = body.utf16.filter(isBase64)
        return base64.count >= 64 && !body.contains("...") && !body.contains("…")
            && entropy(base64.map { UInt8(truncatingIfNeeded: $0) }) >= 4.5
    }

    private static func looksLikeToken(_ token: String, kind: SecretFinding.Kind) -> Bool {
        guard !isPlaceholder(token) else { return false }
        let body = token.split(separator: kind == .slackToken ? "-" : "_", maxSplits: 1).last.map(String.init) ?? token
        guard entropy(Array(body.utf8)) >= 3.0 else { return false }
        switch kind {
        case .openAIKey, .anthropicKey:
            // `sk-` is also a CSS class prefix and a word: real keys mix cases and digits.
            return token.contains(where: \.isNumber) && token.contains(where: \.isUppercase) && token.contains(where: \.isLowercase)
        case .slackToken:
            return token.contains(where: \.isNumber)
        default:
            return true
        }
    }

    private static func looksLikeAWSSecret(_ value: String) -> Bool {
        !isPlaceholder(value) && entropy(Array(value.utf8)) >= 3.5
            && value.contains(where: \.isUppercase) && value.contains(where: \.isLowercase)
    }

    /// A value that reads as random characters rather than words, a
    /// reference, a path or a hash.
    static func looksRandom(_ value: String, minLength: Int) -> Bool {
        guard value.count >= minLength, value.count <= 512,
              !value.contains(where: \.isWhitespace),
              !isPlaceholder(value), !isReference(value), !isPathOrURL(value), !isDigest(value) else { return false }
        let lower = value.contains(where: \.isLowercase), upper = value.contains(where: \.isUppercase)
        let digit = value.contains(where: { $0.isASCII && $0.isNumber })
        guard digit, lower || upper else { return false }
        let classes = [lower, upper, digit].filter { $0 }.count
        guard classes >= 3 || value.count >= 20 else { return false }
        return !isWords(value) && entropy(Array(value.utf8)) >= 3.0
    }

    static let placeholderMarks = [
        "your", "xxxx", "example", "changeme", "change_me", "change-me", "dummy", "placeholder", "redacted",
        "fake", "sample", "test", "mock", "insert", "todo", "fixme", "<", ">", "...", "…", "***",
        "000000", "123456", "abcdef",
    ]

    static func isPlaceholder(_ value: String) -> Bool {
        let lower = value.lowercased()
        return placeholderMarks.contains { lower.contains($0) }
    }

    /// `$FOO`, `${FOO}`, `process.env.X`, `os.environ[...]`, `settings.apiKey`…
    static func isReference(_ value: String) -> Bool {
        if let first = value.first, "$%{([<".contains(first) { return true }
        let lower = value.lowercased()
        let marks = ["process.env", "import.meta.env", "environ", "getenv", "env(", "env[", "env.", "env::", "secrets.",
                     "vars.", "{{", "}}", "${", "(", ")", "["]
        if marks.contains(where: { lower.contains($0) }) { return true }
        // A dotted identifier chain is code; a JWT (eyJ…) is not.
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && !value.hasPrefix("eyJ") && parts.allSatisfy { part in
            guard let first = part.first, first.isLetter || first == "_" else { return false }
            return part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        }
    }

    static func isPathOrURL(_ value: String) -> Bool {
        if value.contains("://") || value.hasPrefix("~/") || value.hasPrefix("./") || value.hasPrefix("../") { return true }
        let ext = (value as NSString).pathExtension.lowercased()
        if ["pem", "key", "json", "p12", "pfx", "crt", "cer", "der", "pub", "txt", "yaml", "yml", "env", "toml"].contains(ext) {
            return true
        }
        return value.hasPrefix("/") && value.split(separator: "/").last?.contains(".") == true
    }

    static func isDigest(_ value: String) -> Bool {
        let lower = value.lowercased()
        return ["sha1-", "sha256-", "sha384-", "sha512-", "sha1:", "sha256:", "sha384:", "sha512:", "md5:", "md5-", "h1:"]
            .contains { lower.hasPrefix($0) }
    }

    /// Words joined by separators (`release-2024-candidate`): every part of
    /// four or more characters is all letters or all digits.
    static func isWords(_ value: String) -> Bool {
        let parts = value.split(whereSeparator: { "-_.:/".contains($0) })
        guard parts.count >= 2 else { return false }
        return parts.allSatisfy { part in
            part.count < 4 || part.allSatisfy(\.isLetter) || part.allSatisfy(\.isNumber)
        }
    }

    /// Shannon entropy in bits per byte.
    static func entropy(_ bytes: [UInt8]) -> Double {
        guard !bytes.isEmpty else { return 0 }
        var counts = [Int](repeating: 0, count: 256)
        for b in bytes { counts[Int(b)] += 1 }
        let n = Double(bytes.count)
        return counts.reduce(0.0) { sum, c in
            guard c > 0 else { return sum }
            let p = Double(c) / n
            return sum - p * log2(p)
        }
    }

    /// The text cut to at most `maxBytes`, after a line end when there is one.
    static func capped(_ text: Substring) -> (text: Substring, complete: Bool) {
        let utf8 = text.utf8
        guard utf8.count > maxBytes else { return (text, true) }
        var cut = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while cut.samePosition(in: text.base.unicodeScalars) == nil { cut = utf8.index(before: cut) }
        let head = text.unicodeScalars[..<cut]
        if let newline = head.lastIndex(of: "\n") {
            return (Substring(head[...newline]), false)
        }
        return (Substring(head), false)
    }

    // MARK: - Diffs

    struct AddedLine {
        var file: String?
        var line: Int
        var text: Substring
    }

    /// The `+` lines of a unified diff, with their file and new line number.
    static func addedLines(_ patch: String) -> [AddedLine] {
        var out: [AddedLine] = []
        var file: String?, oldLeft = 0, newLeft = 0, newLine = 0
        for raw in splitLines(Substring(patch)) {
            if oldLeft > 0 || newLeft > 0 {
                switch raw.first {
                case "+":
                    out.append(AddedLine(file: file, line: newLine, text: raw.dropFirst()))
                    newLine += 1; newLeft -= 1
                    continue
                case "-":
                    oldLeft -= 1
                    continue
                case " ", nil:
                    newLine += 1; oldLeft -= 1; newLeft -= 1
                    continue
                case "\\":
                    continue // "\ No newline at end of file"
                default:
                    oldLeft = 0; newLeft = 0 // a cut-off hunk: read it as a header
                }
            }
            if raw.hasPrefix("diff --git ") {
                file = nil
            } else if raw.hasPrefix("+++ ") {
                file = diffPath(raw.dropFirst(4))
            } else if raw.hasPrefix("@@ "), let hunk = parseHunk(raw) {
                (oldLeft, newLeft, newLine) = (hunk.oldCount, hunk.newCount, hunk.newStart)
            }
        }
        return out
    }

    private static func diffPath(_ raw: Substring) -> String? {
        var path = raw.hasSuffix("\t") ? raw.dropLast() : raw
        if path.hasPrefix("\""), path.hasSuffix("\""), path.count >= 2 { path = path.dropFirst().dropLast() }
        if path == "/dev/null" { return nil }
        if path.hasPrefix("b/") { path = path.dropFirst(2) }
        return String(path)
    }

    /// `@@ -a,b +c,d @@`: counts default to 1 when left out.
    static func parseHunk(_ line: Substring) -> (oldCount: Int, newStart: Int, newCount: Int)? {
        let fields = line.split(separator: " ")
        guard fields.count >= 3, fields[1].hasPrefix("-"), fields[2].hasPrefix("+") else { return nil }
        func range(_ field: Substring) -> (Int, Int)? {
            let parts = field.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard let start = Int(parts[0]) else { return nil }
            guard parts.count > 1 else { return (start, 1) }
            return Int(parts[1]).map { (start, $0) }
        }
        guard let old = range(fields[1]), let new = range(fields[2]) else { return nil }
        return (old.1, new.0, new.1)
    }

    // MARK: - Git

    /// What `git add -A` followed by a commit would add in `directory`: the
    /// new lines of tracked files and the contents of untracked ones.
    public static func scanWorkingTree(_ directory: String, git: Git = Git()) async throws -> SecretReport {
        let root = await git.repositoryRoot(for: directory) ?? directory
        let hasHead = (try? await git.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: root)) != nil
        let base = hasHead ? "HEAD"
            : try await git.run(["hash-object", "-t", "tree", "--stdin"], in: root).trimmingCharacters(in: .whitespacesAndNewlines)
        let patchLimit = 3 * maxBytes
        let patch = try await git.run(["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-U0", base, "--"],
                                      in: root, maxOutputBytes: patchLimit)
        var report = scan(patch: patch)
        if patch.utf8.count >= patchLimit { report.complete = false }

        var budget = maxBytes
        let untracked = try await git.run(["ls-files", "--others", "--exclude-standard", "-z"], in: root)
        for (count, path) in untracked.split(separator: "\0").enumerated() where !path.isEmpty {
            guard budget > 0, count < 5_000 else { report.complete = false; break }
            guard let file = readRegularFile((root as NSString).appendingPathComponent(String(path)), limit: budget) else { continue }
            if file.truncated { report.complete = false }
            guard !file.data.prefix(8_000).contains(0) else { continue } // binary
            budget -= file.data.count
            let found = scan(String(decoding: file.data, as: UTF8.self), file: String(path))
            report.findings += found.findings
            if !found.complete { report.complete = false }
        }
        return report
    }

    /// What merging `branch` into `target` brings in: the lines its commits
    /// add since they forked.
    public static func scanBranch(_ branch: String, into target: String, in directory: String,
                                  git: Git = Git()) async throws -> SecretReport {
        let patchLimit = 3 * maxBytes
        let patch = try await git.run(["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-U0", "\(target)...\(branch)", "--"],
                                      in: directory, maxOutputBytes: patchLimit)
        var report = scan(patch: patch)
        if patch.utf8.count >= patchLimit { report.complete = false }
        return report
    }

    /// Up to `limit` bytes of a regular file. Never follows a link and never
    /// waits on a pipe or device an agent left in the tree.
    static func readRegularFile(_ path: String, limit: Int) -> (data: Data, truncated: Bool)? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let size = Int(info.st_size)
        let wanted = min(size, limit)
        var data = Data(count: wanted)
        var read = 0
        data.withUnsafeMutableBytes { buffer in
            while read < wanted {
                let n = Darwin.read(fd, buffer.baseAddress! + read, wanted - read)
                if n <= 0 { break }
                read += n
            }
        }
        data.count = read
        return (data, size > read)
    }
}

/// The regular expressions, compiled once.
enum Patterns {
    static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // The patterns are constants: a typo fails every test at once.
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    /// Where a known token can start. Cheap to search for: each branch
    /// begins with a literal, so the engine skips the rest of the text.
    static let tokenStart = regex(#"AKIA|ASIA|gh[pousr]_|github_pat_|sk-|sk_live_|rk_live_|xox[abprs]-|hooks\.slack\.com/"#)

    struct TokenShape {
        var kind: SecretFinding.Kind
        var regex: NSRegularExpression
        /// Characters that, just before the token, make it part of a word.
        var wordCharacters: String?

        func inWord(_ c: unichar) -> Bool {
            guard let wordCharacters, let scalar = Unicode.Scalar(c) else { return false }
            return (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)) || wordCharacters.unicodeScalars.contains(scalar)
        }
    }

    /// Read at a `tokenStart`. Order matters: `sk-ant-` before plain `sk-`.
    static let tokenShapes: [TokenShape] = [
        TokenShape(kind: .awsAccessKey, regex: regex(#"(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])"#), wordCharacters: ""),
        TokenShape(kind: .githubToken,
                   regex: regex(#"(?:gh[pousr]_[A-Za-z0-9]{36,255}|github_pat_[A-Za-z0-9_]{22,255})(?![A-Za-z0-9_])"#),
                   wordCharacters: "_"),
        TokenShape(kind: .anthropicKey, regex: regex(#"sk-ant-[A-Za-z0-9_-]{32,400}(?![A-Za-z0-9_-])"#), wordCharacters: "_-"),
        TokenShape(kind: .openAIKey, regex: regex(#"sk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_-]{20,400}(?![A-Za-z0-9_-])"#),
                   wordCharacters: "_-"),
        TokenShape(kind: .stripeKey, regex: regex(#"(?:sk|rk)_live_[A-Za-z0-9]{20,255}(?![A-Za-z0-9_])"#), wordCharacters: "_"),
        TokenShape(kind: .slackToken, regex: regex(#"xox[abprs]-[A-Za-z0-9-]{10,255}(?![A-Za-z0-9_-])"#), wordCharacters: "_-"),
        TokenShape(kind: .slackToken,
                   regex: regex(#"hooks\.slack\.com/services/T[A-Za-z0-9]{6,}/B[A-Za-z0-9]{6,}/[A-Za-z0-9]{20,}"#),
                   wordCharacters: nil),
    ]

    /// `[Kk][Ee][Yy]`: much faster than the case-insensitive option.
    static func anyCase(_ word: String) -> String {
        word.map { $0.isLetter ? "[\($0.uppercased())\($0.lowercased())]" : String($0) }.joined()
    }

    /// The header is split so this file does not look like a key itself.
    static let pemHeader = regex("-----" + #"BEGIN[ A-Z0-9]{0,40}PRIVATE KEY(?: BLOCK)?-----"#)

    static let bearer = regex("(?<![A-Za-z0-9_])" + anyCase("bearer") + #"[ \t]+([A-Za-z0-9_\-.=+/~]{20,512})"#)

    /// `NAME = value` where NAME ends in a keyword. The match starts at the
    /// keyword (the name before it is read back by hand: much faster than
    /// letting the engine try every identifier). Groups: "…", '…', `…`,
    /// unquoted.
    static let assignment = regex(
        // key, secret, token, pass/passwd/password, pwd, credential, auth;
        // grouped by first letter so each letter tries one branch.
        "(?:" + anyCase("key") + "|" + anyCase("secret") + "|" + anyCase("token")
            + "|" + anyCase("p") + "(?:" + anyCase("ass") + "(?:" + anyCase("w") + "(?:" + anyCase("or") + ")?" + anyCase("d") + ")?|"
            + anyCase("wd") + ")|" + anyCase("credential") + "|" + anyCase("auth")
            + #")s?(?![A-Za-z0-9_])["']?"#
            // `= value`, `: value`, or after a type, `apiKey: String = value`.
            + #"(?:[ \t]*:[ \t]*[A-Za-z_\[][A-Za-z0-9_.<>?\[\]]{0,40}[ \t]*=|[ \t]*(?::=|=>|=|:))[ \t]*"#
            + #"(?:"([^"\r\n]{1,512})"|'([^'\r\n]{1,512})'|`([^`\r\n]{1,512})`|([^\s"'`,;)\]}]{1,512}))"#)
}
