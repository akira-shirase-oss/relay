import Foundation
import Testing
@testable import RelayCore

/// Every fake secret here is built at run time from pieces, so this file
/// holds no string that looks like a real key (GitHub push protection).
struct Fake {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }

    static let base62 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
    static let upperDigits = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    static let base64 = base62 + "+/"
    static let hex = "0123456789abcdef"

    /// SplitMix64: the same characters on every run.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func string(_ count: Int, from alphabet: String = base62) -> String {
        let chars = Array(alphabet)
        return String((0..<count).map { _ in chars[Int(next() % UInt64(chars.count))] })
    }
}

@Suite struct SecretScannerTests {
    var fake = Fake(7)

    func only(_ text: String, file: String? = nil) -> SecretFinding? {
        let found = SecretScanner.scan(text, file: file).findings
        #expect(found.count == 1, "expected one finding in \(SecretScanner.mask(text)), got \(found)")
        return found.first
    }

    func none(_ text: String, file: String? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        let found = SecretScanner.scan(text, file: file).findings
        #expect(found.isEmpty, "false positive in \(text): \(found)", sourceLocation: sourceLocation)
    }

    /// A finding that names its line and shows only the first four characters.
    func expectFound(_ secret: String, as kind: SecretFinding.Kind, in text: String, line: Int = 1, file: String? = nil,
                     sourceLocation: SourceLocation = #_sourceLocation) {
        let found = SecretScanner.scan(text, file: file).findings
        #expect(found.count == 1, "\(found)", sourceLocation: sourceLocation)
        guard let f = found.first else { return }
        #expect(f.kind == kind, sourceLocation: sourceLocation)
        #expect(f.line == line, sourceLocation: sourceLocation)
        #expect(f.masked == String(secret.prefix(4)) + "…", sourceLocation: sourceLocation)
        #expect(!SecretScanner.summary(found).contains(secret), sourceLocation: sourceLocation)
        #expect(!SecretScanner.mask(text).contains(secret), sourceLocation: sourceLocation)
    }

    // MARK: Known formats

    @Test mutating func awsAccessKeyIDs() {
        let id = "AK" + "IA" + fake.string(16, from: Fake.upperDigits)
        expectFound(id, as: .awsAccessKey, in: "aws_access_key_id = \(id)")
        let session = "AS" + "IA" + fake.string(16, from: Fake.upperDigits)
        expectFound(session, as: .awsAccessKey, in: "export AWS_ACCESS_KEY_ID=\(session)\n", line: 1)
        none("AK" + "IA" + fake.string(15, from: Fake.upperDigits)) // too short
        none("X" + "AK" + "IA" + fake.string(16, from: Fake.upperDigits)) // inside a longer word
    }

    @Test mutating func awsSecretKeysInAssignments() {
        let secret = fake.string(40, from: Fake.base64)
        expectFound(secret, as: .awsSecretKey, in: "[default]\naws_secret_access_key = \(secret)\n", line: 2)
        expectFound(secret, as: .awsSecretKey, in: #"{"SecretAccessKey": "\#(secret)"}"#)
        expectFound(secret, as: .awsSecretKey, in: "AWS_SECRET_ACCESS_KEY='\(secret)'")
    }

    @Test mutating func githubTokens() {
        for prefix in ["ghp", "gho", "ghu", "ghs", "ghr"] {
            let token = prefix + "_" + fake.string(36)
            expectFound(token, as: .githubToken, in: "git clone https://x-access-token:\(token)@github.com/o/r")
        }
        let pat = "github" + "_pat_" + fake.string(22) + "_" + fake.string(59)
        expectFound(pat, as: .githubToken, in: "GH_TOKEN=\(pat)")
    }

    @Test mutating func openAIKeys() {
        let legacy = "sk" + "-" + fake.string(20) + "T3Blbk" + "FJ" + fake.string(20)
        expectFound(legacy, as: .openAIKey, in: "openai.api_key = \"\(legacy)\"", file: "app.py")
        let project = "sk" + "-proj-" + fake.string(74) + "_" + fake.string(40) + "-" + fake.string(20)
        expectFound(project, as: .openAIKey, in: "Using key \(project) for the request")
    }

    @Test mutating func anthropicKeysAreNotOpenAIKeys() {
        let key = "sk" + "-ant-api03-" + fake.string(93) + "AA"
        expectFound(key, as: .anthropicKey, in: "ANTHROPIC_API_KEY=\(key)")
    }

    @Test mutating func stripeLiveKeys() {
        let secret = "sk" + "_live_" + fake.string(24)
        expectFound(secret, as: .stripeKey, in: "Stripe.apiKey = '\(secret)';", file: "pay.js")
        let restricted = "rk" + "_live_" + fake.string(32)
        expectFound(restricted, as: .stripeKey, in: "STRIPE_RESTRICTED=\(restricted)")
    }

    @Test mutating func slackTokensAndWebhooks() {
        let bot = "xo" + "xb-" + fake.string(11, from: "0123456789") + "-" + fake.string(12, from: "0123456789") + "-" + fake.string(24)
        expectFound(bot, as: .slackToken, in: "slack:\n  bot: \(bot)\n", line: 2)
        let hook = "hooks.slack" + ".com/services/T" + fake.string(10, from: Fake.upperDigits) + "/B"
            + fake.string(10, from: Fake.upperDigits) + "/" + fake.string(24)
        expectFound(hook, as: .slackToken, in: "curl -X POST https://\(hook) -d '{}'")
    }

    @Test mutating func privateKeyBlocks() {
        let header = "-----" + "BEGIN RSA PRIVATE KEY-----"
        let footer = "-----" + "END RSA PRIVATE KEY-----"
        let body = (0..<6).map { _ in fake.string(64, from: Fake.base64) }
        let block = ([header] + body + [footer]).joined(separator: "\n")
        let text = "# deploy key\n" + block + "\nafter"
        guard let f = only(text) else { return }
        #expect(f.kind == .privateKey && f.line == 2 && f.masked == String(body[0].prefix(4)) + "…")
        // The header, footer and everything around stay; the body goes.
        #expect(SecretScanner.mask(text) == "# deploy key\n\(header)\n\(body[0].prefix(4))…\n\(footer)\nafter")

        // Inside a JSON string (a service-account file), with literal \n.
        let json = #"{"private_key": "-----"# + #"BEGIN PRIVATE KEY-----\n"# + body.joined(separator: #"\n"#)
            + #"\n-----"# + #"END PRIVATE KEY-----\n", "client_email": "a@b.c"}"#
        guard let g = only(json, file: "sa.json") else { return }
        #expect(g.kind == .privateKey)
        #expect(SecretScanner.mask(json).hasSuffix(#"\n-----END PRIVATE KEY-----\n", "client_email": "a@b.c"}"#))

        // Cut off before its END line (a diff, a scrollback): still caught.
        guard let h = only(([header] + body.prefix(3)).joined(separator: "\n") + "\n$ ls") else { return }
        #expect(h.kind == .privateKey && h.line == 1)

        let openssh = "-----" + "BEGIN OPENSSH PRIVATE KEY-----\n" + body[1] + "\n" + body[2] + "\n-----" + "END OPENSSH PRIVATE KEY-----"
        #expect(only(openssh)?.kind == .privateKey)
    }

    @Test mutating func bearerTokens() {
        let token = fake.string(48)
        expectFound(token, as: .bearerToken, in: #"curl -H "Authorization: Bearer \#(token)" https://api.example.com/v1"#)
    }

    @Test mutating func randomValuesAssignedToSecretNames() {
        let value = fake.string(32)
        expectFound(value, as: .assignedSecret, in: "PORT=3000\nDB_PASSWORD=\(value)\n", line: 2, file: ".env")
        expectFound(value, as: .assignedSecret, in: "client_secret: \(value)", file: "config.yml")
        expectFound(value, as: .assignedSecret, in: #"{ "apiKey": "\#(value)" }"#, file: "settings.json")
        expectFound(value, as: .assignedSecret, in: #"static let apiKey: String = "\#(value)""#, file: "Keys.swift")
        expectFound(value, as: .assignedSecret, in: #"token := "\#(value)""#, file: "main.go")
        let hex = fake.string(64, from: Fake.hex)
        expectFound(hex, as: .assignedSecret, in: "SECRET_KEY = '\(hex)'", file: "settings.py")
        let uuid = [8, 4, 4, 4, 12].map { fake.string($0, from: Fake.hex) }.joined(separator: "-")
        expectFound(uuid, as: .assignedSecret, in: "HEROKU_API_KEY=\(uuid)")
        #expect(SecretScanner.scan("DB_PASSWORD=\(value)").findings.first?.name == "DB_PASSWORD")
        #expect(SecretScanner.scan("DB_PASSWORD=\(value)").findings.first?.label == "Secret value in DB_PASSWORD")
    }

    @Test mutating func reportsEveryFindingWithItsLine() {
        let a = "gh" + "p_" + fake.string(36), b = "AK" + "IA" + fake.string(16, from: Fake.upperDigits)
        let report = SecretScanner.scan("one\n\(a)\nthree\r\nfour \(b)\n", file: "notes.txt")
        #expect(report.complete)
        #expect(report.findings.map(\.kind) == [.githubToken, .awsAccessKey])
        #expect(report.findings.map(\.line) == [2, 4])
        #expect(report.findings.allSatisfy { $0.file == "notes.txt" })
    }

    // MARK: Not secrets

    @Test mutating func placeholders() {
        none("OPENAI_API_KEY=sk" + "-your-key-here")
        none("API_KEY=your-api-key")
        none("GITHUB_TOKEN=gh" + "p_" + String(repeating: "x", count: 36))
        none("token: <token>")
        none("SECRET=changeme")
        none("DB_PASSWORD=dummy-password-123")
        none("aws_access_key_id = " + "AK" + "IAIOSFODNN7" + "EXAMPLE") // the AWS docs' own example
        none("aws_secret_access_key = " + "wJalrXUtnFEMI/K7MDENG/bPxRfi" + "CYEXAMPLEKEY")
        none("API_KEY=" + fake.string(10) + "..." + fake.string(4))
        none("password: ********************")
        // Private-key blocks in docs: a shortened sample, a placeholder, no entropy.
        let header = "-----" + "BEGIN RSA PRIVATE KEY-----", footer = "-----" + "END RSA PRIVATE KEY-----"
        none(header + "\nMIIEpAIBAAKCAQEA" + fake.string(40, from: Fake.base64) + "...\n" + footer)
        none(header + "\n<your private key>\n" + footer)
        none(header + "\n" + String(repeating: "QUFB", count: 20) + "\n" + footer)
        // Test-mode keys, decided not to flag (see SecretScanner's notes).
        none("OPENAI_API_KEY=sk" + "-test-" + fake.string(40))
        none("STRIPE_SECRET_KEY=sk" + "_test_" + fake.string(24))
    }

    @Test func environmentReferences() {
        none("API_KEY=$OPENAI_API_KEY")
        none("API_KEY=${OPENAI_API_KEY_2}")
        none("export TOKEN=\"$(security find-generic-password -s relay2 -w)\"")
        none("const token = process.env.GITHUB_TOKEN_V2;", file: "index.js")
        none("const token = process.env.GITHUB_TOKEN_V2") // also in a transcript
        none("api_key = os.environ[\"API_KEY_2\"]", file: "app.py")
        none("api_key = os.environ.get('OPENAI_KEY_2')")
        none("password: ${{ secrets.DB_PASSWORD_2 }}", file: "ci.yml")
        none("secret_key_base: <%= ENV[\"SECRET_KEY_BASE_2\"] %>")
        none("apiKey = settings.apiKeyV2")
        none("let apiKey = UserDefaults.standard.string(forKey: \"apiKey2\")", file: "A.swift")
    }

    @Test mutating func unquotedValuesInCodeAreVariables() {
        let value = fake.string(20)
        none("let token = \(value)", file: "Client.swift")
        #expect(SecretScanner.scan("TOKEN=\(value)", file: ".env").findings.count == 1)
        #expect(SecretScanner.scan("let token = \"\(value)\"", file: "Client.swift").findings.count == 1)
    }

    @Test func lowEntropyWordsPathsAndNumbers() {
        none("PASSWORD=aaaaaaaaaaaaaaaaaaa1")
        none("TOKEN=1111111111111111111a")
        none("RELEASE_TOKEN=release-2024-candidate")
        none("SESSION_KEY=user_session_v2")
        none("max_tokens: 128000")
        none("SSH_KEY=~/.ssh/id_ed25519")
        none("TLS_KEY=/etc/ssl/private/server2048.key")
        none("PRIVATE_KEY_PATH=keys/prod-2024.pem")
        none("AUTH_TOKEN_URL=https://auth.example.com/oauth2/token")
        none("password = correct horse battery staple 42")
        none(".sk" + "-folding-cube2-animation-delay-long-name { opacity: 0 }") // a CSS class, not a key
        none("if line.hasPrefix(\"-----" + "BEGIN RSA PRIVATE KEY-----\") { return }") // code naming the header
    }

    @Test mutating func publicValuesAndDigests() {
        none("ENV GPG_KEY " + fake.string(40, from: "0123456789ABCDEF"))
        none("GPG_KEY=" + fake.string(40, from: "0123456789ABCDEF"))
        none("STRIPE_PUBLISHABLE_KEY=pk" + "_live_" + fake.string(24))
        none("NEXT_PUBLIC_ANALYTICS_KEY=" + fake.string(24))
        none("\"integrity\": \"sha512-" + fake.string(86, from: Fake.base64) + "==\"")
        none("checksum = \"" + fake.string(64, from: Fake.hex) + "\"")
        none("cache_key: sha256:" + fake.string(64, from: Fake.hex))
        none("github.com/pkg/errors v0.9.1 h1:" + fake.string(43, from: Fake.base64) + "=")
    }

    @Test mutating func lockfiles() {
        let revision = fake.string(40, from: Fake.hex)
        let resolved = """
        {
          "pins" : [
            {
              "identity" : "swiftterm",
              "kind" : "remoteSourceControl",
              "location" : "https://github.com/migueldeicaza/SwiftTerm",
              "state" : {
                "revision" : "\(revision)",
                "version" : "1.99.6"
              }
            }
          ]
        }
        """
        none(resolved, file: "Package.resolved")
        none(resolved)
        let tokenish = "\"node_modules/x\": { \"key\": \"" + fake.string(32) + "\", \"resolved\": \"https://r.example/x.tgz\" }"
        none(tokenish, file: "package-lock.json")
        none(tokenish, file: "sub/dir/yarn.lock")
        #expect(SecretScanner.scan(tokenish, file: "config.json").findings.count == 1)
        // A real token format in a lockfile is still a leak.
        let token = "gh" + "p_" + fake.string(36)
        #expect(SecretScanner.scan("resolved \"https://\(token)@npm.pkg.github.com/x.tgz\"", file: "yarn.lock")
            .findings.map(\.kind) == [.githubToken])
    }

    // MARK: Diffs

    @Test mutating func patchesReadOnlyAddedLinesWithNewLineNumbers() {
        let kept = "gh" + "p_" + fake.string(36), removed = "gh" + "p_" + fake.string(36)
        let context = "AK" + "IA" + fake.string(16, from: Fake.upperDigits)
        let secret = fake.string(30)
        let patch = """
        diff --git a/Sources/Config.swift b/Sources/Config.swift
        index 1111111..2222222 100644
        --- a/Sources/Config.swift
        +++ b/Sources/Config.swift
        @@ -10,3 +10,3 @@ struct Config {
         let region = "\(context)"
        -let token = "\(removed)"
        +let token = "\(kept)"
         let x = 1
        @@ -40 +40,2 @@
        -old
        +++not a header
        +let password = "\(secret)"
        diff --git a/.env b/.env
        new file mode 100644
        --- /dev/null
        +++ b/.env
        @@ -0,0 +1,2 @@
        +PORT=8080
        +API_TOKEN=\(secret)
        \\ No newline at end of file
        """
        let found = SecretScanner.scan(patch: patch).findings
        #expect(found.map(\.kind) == [.githubToken, .assignedSecret, .assignedSecret])
        #expect(found.map { "\($0.file ?? ""):\($0.line)" } == ["Sources/Config.swift:11", "Sources/Config.swift:41", ".env:2"])
        #expect(found[0].masked == String(kept.prefix(4)) + "…")
    }

    @Test mutating func patchLockfilesAndQuotedPaths() {
        let key = fake.string(32), token = "gh" + "p_" + fake.string(36)
        let patch = """
        diff --git a/package-lock.json b/package-lock.json
        --- a/package-lock.json
        +++ b/package-lock.json
        @@ -1,0 +2,2 @@
        +  "key": "\(key)",
        +  "resolved": "https://\(token)@npm.pkg.github.com/a.tgz"
        diff --git "a/my notes.env" "b/my notes.env"
        --- /dev/null
        +++ "b/my notes.env"
        @@ -0,0 +1 @@
        +TOKEN=\(key)\r
        """
        let found = SecretScanner.scan(patch: patch).findings
        #expect(found.map(\.kind) == [.githubToken, .assignedSecret])
        #expect(found.map { "\($0.file ?? ""):\($0.line)" } == ["package-lock.json:3", "my notes.env:1"])
    }

    @Test func hunkHeaders() {
        #expect(SecretScanner.parseHunk("@@ -1,3 +4,5 @@ func x()")! == (3, 4, 5))
        #expect(SecretScanner.parseHunk("@@ -7 +7 @@")! == (1, 7, 1))
        #expect(SecretScanner.parseHunk("@@ -0,0 +1 @@")! == (0, 1, 1))
        #expect(SecretScanner.parseHunk("@@ nonsense @@") == nil)
    }

    // MARK: Masking

    @Test mutating func maskReplacesOnlySecrets() {
        let token = "gh" + "p_" + fake.string(36), password = fake.string(24)
        let text = "héllo 👋\r\nGH=\(token)\nDB_PASSWORD=\"\(password)\" # prod\n"
        let masked = SecretScanner.mask(text)
        #expect(masked == "héllo 👋\r\nGH=\(token.prefix(4))…\nDB_PASSWORD=\"\(password.prefix(4))…\" # prod\n")
        #expect(SecretScanner.mask(masked) == masked, "masking twice changes nothing")
        #expect(SecretScanner.scan(masked).findings.isEmpty)
        let plain = "no secrets here\r\n  token = makeToken()\n\n"
        #expect(SecretScanner.mask(plain) == plain)
        #expect(SecretScanner.mask("") == "")
    }

    @Test mutating func maskCoversTextPastTheScanLimit() {
        let token = "gh" + "p_" + fake.string(36)
        let filler = String(repeating: "ordinary output line\n", count: SecretScanner.maxBytes / 21 + 10)
        let text = filler + "GH=\(token)\n"
        #expect(text.utf8.count > SecretScanner.maxBytes)
        let report = SecretScanner.scan(text)
        #expect(!report.complete && report.findings.isEmpty, "a scan reads only maxBytes and says so")
        let masked = SecretScanner.mask(text)
        #expect(masked == filler + "GH=\(token.prefix(4))…\n")
    }

    @Test func cappingCutsAtALineEndAndNeverInsideACharacter() {
        let line = String(repeating: "\u{E9}", count: 99) + "\n" // 199 bytes
        let text = String(repeating: line, count: SecretScanner.maxBytes / 199 + 5)
        let (head, complete) = SecretScanner.capped(Substring(text))
        #expect(!complete && head.hasSuffix("\n") && head.utf8.count <= SecretScanner.maxBytes)
        #expect(head.utf8.count % 199 == 0)
        let oneLine = String(repeating: "\u{E9}", count: SecretScanner.maxBytes) // no line end at all
        let cut = SecretScanner.capped(Substring(oneLine)).text
        #expect(cut.utf8.count == SecretScanner.maxBytes && cut.allSatisfy { $0 == "\u{E9}" })
    }

    @Test mutating func summaryIsShortAndMasked() {
        let tokens = (0..<10).map { _ in "gh" + "p_" + fake.string(36) }
        let report = SecretScanner.scan(patch: "+++ b/a\u{1B}]0;x\u{07}.txt\n@@ -0,0 +1,10 @@\n" + tokens.map { "+\($0)" }.joined(separator: "\n"))
        let summary = SecretScanner.summary(report.findings, limit: 3)
        #expect(summary.split(separator: "\n").count == 4)
        #expect(summary.hasPrefix("a.txt:1  GitHub token  ghp_…\na.txt:2  "))
        #expect(summary.hasSuffix("… and 7 more"))
        #expect(!summary.contains("\u{1B}") && tokens.allSatisfy { !summary.contains($0) })
        #expect(SecretScanner.summary([SecretFinding(kind: .bearerToken, line: 9, masked: "abcd…")]) == "Line 9  Bearer token  abcd…")
    }
}

/// Text from agents and diffs is untrusted: whatever it holds, scanning
/// never crashes, and masked text holds nothing the scanner would report.
@Suite struct SecretScannerPropertyTests {
    @Test func randomTextNeverCrashesAndMasksCompletely() {
        var fake = Fake(99)
        let header = "-----" + "BEGIN PRIVATE KEY-----"
        for round in 0..<1_500 {
            let fragments: [() -> String] = [
                { "gh" + "p_" + fake.string(36) }, { "AK" + "IA" + fake.string(16, from: Fake.upperDigits) },
                { "sk" + "-ant-" + fake.string(40) }, { "sk" + "-proj-" + fake.string(30) }, { "xo" + "xb-1-" + fake.string(12) },
                { header }, { "\n" + fake.string(64, from: Fake.base64) }, { "-----END PRIVATE KEY-----" },
                { "API_KEY" }, { "password" }, { " = " }, { ": " }, { ":= " }, { "\"" }, { "'" }, { "`" }, { "\\n" },
                { "Bearer " }, { fake.string(Int(fake.next() % 40) + 1) }, { "\n" }, { "\r\n" }, { " " }, { "$" },
                { "é👋\u{0}\u{1B}]" }, { "@@ -1,2 +3,4 @@\n" }, { "+++ b/x.env\n" }, { "+" }, { "-" }, { "\\ No newline\n" },
                { String(UnicodeScalar(UInt8(fake.next() % 128))) },
            ]
            let count = Int(fake.next() % 60)
            let text = (0..<count).map { _ in fragments[Int(fake.next() % UInt64(fragments.count))]() }.joined()
            let report = SecretScanner.scan(text, file: round % 3 == 0 ? "a.swift" : nil)
            _ = SecretScanner.scan(patch: text)
            _ = SecretScanner.summary(report.findings)
            let masked = SecretScanner.mask(text)
            #expect(SecretScanner.scan(masked).findings.isEmpty, "round \(round): \(masked.debugDescription)")
            #expect(SecretScanner.mask(masked) == masked, "round \(round)")
            // mask reads text as a transcript: compare with a scan that does too.
            let asTranscript = round % 3 == 0 ? SecretScanner.scan(text) : report
            #expect((masked == text) == asTranscript.findings.isEmpty, "round \(round)")
        }
    }
}

@Suite struct SecretScannerGitTests {
    let git = Git()
    let id = ["-c", "user.name=t", "-c", "user.email=t@t"]

    func makeRepo(commit: Bool = true) async throws -> URL {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("relay-secrets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        _ = try await git.run(["init", "-q", "-b", "main"], in: repo.path)
        try "line 1\nline 2\nold = 1\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "ignored.env\n".write(to: repo.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        if commit {
            _ = try await git.run(["add", "."], in: repo.path)
            _ = try await git.run(id + ["commit", "-q", "-m", "base"], in: repo.path)
        }
        return repo
    }

    @Test func workingTreeScanSeesWhatACommitWouldAdd() async throws {
        var fake = Fake(11)
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let modified = "gh" + "p_" + fake.string(36), untracked = "AK" + "IA" + fake.string(16, from: Fake.upperDigits)
        try "line 1\nline 2\nGH=\(modified)\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("conf"), withIntermediateDirectories: true)
        try "x\ny\nkey_id=\(untracked)\n".write(to: repo.appendingPathComponent("conf/new.ini"), atomically: true, encoding: .utf8)
        try "TOKEN=\(fake.string(30))\n".write(to: repo.appendingPathComponent("ignored.env"), atomically: true, encoding: .utf8)
        try Data([0, 1, 2] + Array("GH=\(modified)".utf8)).write(to: repo.appendingPathComponent("blob.bin"))
        // An agent can leave a pipe or a link in the tree: never read through them.
        #expect(mkfifo(repo.appendingPathComponent("pipe").path, 0o600) == 0)
        try FileManager.default.createSymbolicLink(atPath: repo.appendingPathComponent("link.env").path,
                                                   withDestinationPath: repo.appendingPathComponent("ignored.env").path)

        let report = try await SecretScanner.scanWorkingTree(repo.path)
        #expect(report.complete)
        #expect(report.findings.map { "\($0.file ?? ""):\($0.line):\($0.kind)" } == ["a.txt:3:githubToken", "conf/new.ini:3:awsAccessKey"])
        let sub = try await SecretScanner.scanWorkingTree(repo.appendingPathComponent("conf").path)
        #expect(sub.findings.count == 2, "a subfolder scans the whole repository, as git add -A commits it")
    }

    @Test func removedSecretsDoNotCount() async throws {
        var fake = Fake(12)
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let token = "gh" + "p_" + fake.string(36)
        try "GH=\(token)\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        _ = try await git.run(id + ["commit", "-qam", "oops"], in: repo.path)
        try "GH=$GITHUB_TOKEN\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        #expect(try await SecretScanner.scanWorkingTree(repo.path).findings.isEmpty)
    }

    @Test func repositoryWithoutCommits() async throws {
        var fake = Fake(13)
        let repo = try await makeRepo(commit: false)
        defer { try? FileManager.default.removeItem(at: repo) }
        let staged = "sk" + "_live_" + fake.string(24), loose = "sk" + "_live_" + fake.string(24)
        try "s=\(staged)\n".write(to: repo.appendingPathComponent("staged.txt"), atomically: true, encoding: .utf8)
        _ = try await git.run(["add", "staged.txt"], in: repo.path)
        try "l=\(loose)\n".write(to: repo.appendingPathComponent("loose.txt"), atomically: true, encoding: .utf8)
        let report = try await SecretScanner.scanWorkingTree(repo.path)
        #expect(Set(report.findings.compactMap(\.file)) == ["staged.txt", "loose.txt"])
    }

    @Test func branchScanSeesOnlyTheBranchsCommits() async throws {
        var fake = Fake(14)
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let onMain = "gh" + "p_" + fake.string(36), onBranch = "gh" + "o_" + fake.string(36)
        _ = try await git.run(["checkout", "-q", "-b", "relay/agent"], in: repo.path)
        try "x=\(onBranch)\n".write(to: repo.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        _ = try await git.run(["add", "."], in: repo.path)
        _ = try await git.run(id + ["commit", "-q", "-m", "agent"], in: repo.path)
        _ = try await git.run(["checkout", "-q", "main"], in: repo.path)
        try "y=\(onMain)\n".write(to: repo.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)
        _ = try await git.run(["add", "."], in: repo.path)
        _ = try await git.run(id + ["commit", "-q", "-m", "human"], in: repo.path)
        let report = try await SecretScanner.scanBranch("relay/agent", into: "main", in: repo.path)
        #expect(report.findings.map { "\($0.file ?? ""):\($0.masked)" } == ["b.txt:gho_…"])
    }

    /// Git does not list a FIFO, but one can replace a listed file before it
    /// is read: opening it must not wait for a writer.
    @Test func untrackedFilesAreReadOnlyWhenRegular() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-read-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("pipe").path, link = dir.appendingPathComponent("link").path
        let file = dir.appendingPathComponent("file").path
        #expect(mkfifo(fifo, 0o600) == 0)
        try "0123456789".write(toFile: file, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: file)
        #expect(SecretScanner.readRegularFile(fifo, limit: 100) == nil)
        #expect(SecretScanner.readRegularFile(link, limit: 100) == nil)
        #expect(SecretScanner.readRegularFile(dir.path, limit: 100) == nil)
        let whole = try #require(SecretScanner.readRegularFile(file, limit: 100))
        #expect(whole.data == Data("0123456789".utf8) && !whole.truncated)
        let part = try #require(SecretScanner.readRegularFile(file, limit: 4))
        #expect(part.data == Data("0123".utf8) && part.truncated)
    }

    @Test func gitOutputCanBeBounded() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try String(repeating: "0123456789\n", count: 50_000).write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let full = try await git.run(["diff", "HEAD"], in: repo.path)
        let cut = try await git.run(["diff", "HEAD"], in: repo.path, maxOutputBytes: 1_000)
        #expect(full.utf8.count > 500_000 && cut.utf8.count == 1_000 && full.hasPrefix(cut))
    }
}
