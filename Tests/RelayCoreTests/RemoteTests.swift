import CryptoKit
import Foundation
import Testing
@testable import RelayCore

@Suite struct RemoteTests {
    /// Shared with docs/remote/test.mjs: the page must derive the same.
    static let vectorSecret = Data((0..<32).map { UInt8($0) })
    static let vector = RemotePairing(secret: vectorSecret, server: URL(string: "https://ntfy.sh")!)!

    @Test func derivationVector() {
        let p = Self.vector
        #expect(p.macTopic == Self.expected.macTopic)
        #expect(p.phoneTopic == Self.expected.phoneTopic)
        #expect(p.fingerprint == Self.expected.fingerprint)
        #expect(p.macTopic != p.phoneTopic)
        #expect(p.macTopic.count == 37 && p.macTopic.hasPrefix("relay"))
    }

    static let expected = (macTopic: "relayf63cd9b73dd3d4fe3f304137524ffa9a", phoneTopic: "relay37ababc7c6f2c07e346ff8fd1fb782d1",
                           fingerprint: "DBF731")

    @Test func linkRoundTrip() throws {
        let p = RemotePairing.generate(server: URL(string: "https://push.example.org/ntfy")!)
        #expect(p.link.absoluteString.hasPrefix("https://akira-shirase-oss.github.io/relay/remote/#1."))
        #expect(RemotePairing.parse(p.link.absoluteString) == p)
        #expect(RemotePairing.parse("#2.abc.def") == nil)
        #expect(RemotePairing.parse("1.AAAA.AAAA") == nil) // secret too short
    }

    @Test func servers() {
        #expect(RemotePairing.validServer("https://ntfy.sh/")?.absoluteString == "https://ntfy.sh")
        #expect(RemotePairing.validServer("http://localhost:8080") != nil)
        #expect(RemotePairing.validServer("http://ntfy.sh") == nil)
        #expect(RemotePairing.validServer("https://ntfy.sh?x=1") == nil)
        #expect(RemotePairing.validServer("https://user@ntfy.sh") == nil)
        #expect(RemotePairing.validServer("ftp://ntfy.sh") == nil)
    }

    @Test func sealAndOpen() throws {
        let p = Self.vector
        let json = Data(#"{"k":"hello"}"#.utf8)
        let sealed = try RemoteEnvelope.seal(json, key: p.phoneKey, topic: p.phoneTopic)
        #expect(RemoteEnvelope.open(sealed, key: p.phoneKey, topic: p.phoneTopic) == json)
        // The other direction's key or topic cannot open it (no reflection).
        #expect(RemoteEnvelope.open(sealed, key: p.macKey, topic: p.phoneTopic) == nil)
        #expect(RemoteEnvelope.open(sealed, key: p.phoneKey, topic: p.macTopic) == nil)
        // Another pairing cannot open it.
        let other = RemotePairing.generate()
        #expect(RemoteEnvelope.open(sealed, key: other.phoneKey, topic: p.phoneTopic) == nil)
        // A changed byte is rejected.
        var bytes = Array(sealed)
        bytes[bytes.count - 3] = bytes[bytes.count - 3] == "A" ? "B" : "A"
        #expect(RemoteEnvelope.open(String(bytes), key: p.phoneKey, topic: p.phoneTopic) == nil)
        #expect(RemoteEnvelope.open("garbage", key: p.phoneKey, topic: p.phoneTopic) == nil)
    }

    /// Made by docs/remote/test.mjs (the page's code): Swift must open it.
    @Test func opensWhatThePageSealed() {
        let p = Self.vector
        let json = RemoteEnvelope.open(Self.pageSealed, key: p.phoneKey, topic: p.phoneTopic)
        #expect(json.flatMap { String(data: $0, encoding: .utf8) } == #"{"k":"hello","n":"testvector01","t":1700000000000}"#)
    }

    static let pageSealed = "1.BwcHBwcHBwcHBwcHMbMibL91YU_0jM8D0yJrZbEmGmIuatq3Z-laSF7xvDwJF1x3LIYqMOUML3fBLOzZlOq5U2bKVj3HlIU"

    @Test func parsesCommands() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func cmd(_ s: String) -> RemoteCommand? { RemoteProtocol.parse(Data(s.utf8))?.command }
        #expect(cmd(#"{"k":"hello","n":"abcdefgh","t":1700000000000}"#) == .hello)
        #expect(cmd(#"{"k":"key","n":"abcdefgh","t":1,"s":"09531102","key":"1"}"#) == .key(session: "09531102", key: "1"))
        #expect(cmd(#"{"k":"key","n":"abcdefgh","t":1,"s":"09531102","key":"rm -rf"}"#) == nil)
        #expect(cmd(#"{"k":"text","n":"abcdefgh","t":1,"s":"ab12","text":"fix it\u001b[201~\u0003","enter":true}"#)
                == .text(session: "ab12", text: "fix it", enter: true))
        #expect(cmd(#"{"k":"text","n":"abcdefgh","t":1,"s":"../x","text":"hi"}"#) == nil)
        #expect(cmd(#"{"k":"run","n":"abcdefgh","t":1}"#) == nil)
        #expect(cmd(#"{"k":"hello","n":"short","t":1}"#) == nil)
        _ = now
    }

    @Test func inboxRejectsReplaysAndStaleCommands() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var inbox = RemoteInbox()
        let fresh = try #require(RemoteProtocol.parse(Data(#"{"k":"hello","n":"abcdefgh","t":1700000000000}"#.utf8)))
        let first = inbox.accept(fresh, now: now), again = inbox.accept(fresh, now: now.addingTimeInterval(5))
        #expect(first && !again)
        let old = try #require(RemoteProtocol.parse(Data(#"{"k":"hello","n":"zzzzzzzz","t":1699999000000}"#.utf8)))
        let stale = inbox.accept(old, now: now)
        #expect(!stale)
        let future = try #require(RemoteProtocol.parse(Data(#"{"k":"hello","n":"yyyyyyyy","t":1700000600000}"#.utf8)))
        let early = inbox.accept(future, now: now)
        #expect(!early)
    }

    @Test func screensFitOneMessage() throws {
        let p = Self.vector
        // Hard to compress: random-looking lines.
        var rng = SystemRandomNumberGenerator()
        var lines: [String] = []
        for _ in 0..<200 {
            var line = ""
            for _ in 0..<120 { line.append(Character(UnicodeScalar(UInt8.random(in: 33...122, using: &rng)))) }
            lines.append(line)
        }
        let text = lines.joined(separator: "\n")
        let sealed = try RemoteProtocol.sealScreen(session: "abcd1234", text: text, now: Date(), key: p.macKey, topic: p.macTopic)
        #expect(sealed.utf8.count <= RemoteEnvelope.maximumSize)
        let json = try #require(RemoteEnvelope.open(sealed, key: p.macKey, topic: p.macTopic))
        let object = try JSONSerialization.jsonObject(with: json)
        let o = try #require(object as? [String: Any])
        let shown = try #require(o["text"] as? String)
        #expect(text.hasSuffix(shown.components(separatedBy: "\n").last!))
        // Escapes from the terminal never reach the page.
        let dirty = try RemoteProtocol.sealScreen(session: "abcd1234", text: "ok\u{1B}]52;c;aGk=\u{07}", now: Date(), key: p.macKey, topic: p.macTopic)
        let clean = try #require(RemoteEnvelope.open(dirty, key: p.macKey, topic: p.macTopic))
        #expect(!String(decoding: clean, as: UTF8.self).contains("52;"))
    }
}
