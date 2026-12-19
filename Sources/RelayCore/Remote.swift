import CryptoKit
import Foundation

/// Remote Control: the user's phone drives Relay from anywhere through an
/// ntfy server, without opening a port on the Mac.
///
/// - Pairing: a 32-byte secret, shown once as a QR code. Everything else
///   (topics and keys) is derived from it, so the QR code is the only thing
///   that ever leaves the Mac in the clear, and only to the phone's camera.
/// - Every message is compressed, then sealed with AES-256-GCM. The topic is
///   the additional authenticated data, and each direction has its own key
///   and topic, so a message can never be replayed in the other direction.
///   The ntfy server only ever sees random topic names and ciphertext.
/// - Commands from the phone carry a time and a random id: Relay accepts each
///   id once and only within two minutes of when it was sent.
/// - What the phone may do is exactly what the `relay` command can do to a
///   session: list, read the screen, press a key, type text.
///
/// The web page (`docs/remote/`) implements the same format in JavaScript;
/// `RemoteTests` pins a shared test vector.
public struct RemotePairing: Equatable, Sendable {
    public static let pageURL = URL(string: "https://akira-shirase-oss.github.io/relay/remote/")!
    public static let defaultServer = URL(string: "https://ntfy.sh")!
    public static let version = "1"

    public let secret: Data
    public let server: URL

    public init?(secret: Data, server: URL) {
        guard secret.count == 32, Self.validServer(server.absoluteString) != nil else { return nil }
        self.secret = secret
        self.server = server
    }

    public static func generate(server: URL = defaultServer) -> RemotePairing {
        let key = SymmetricKey(size: .bits256)
        return RemotePairing(secret: key.withUnsafeBytes { Data($0) }, server: server)!
    }

    /// An ntfy server Relay will use: https anywhere, or http to this Mac
    /// (for a server on the same machine). No query or fragment.
    public static func validServer(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty,
              url.query == nil, url.fragment == nil, url.user == nil else { return nil }
        switch url.scheme {
        case "https": return url
        case "http": return ["localhost", "127.0.0.1", "::1"].contains(host) ? url : nil
        default: return nil
        }
    }

    /// The link in the QR code. The secret is in the fragment, which
    /// browsers never send to any server; the page keeps it on the phone.
    public var link: URL {
        URL(string: Self.pageURL.absoluteString + "#" + Self.version + "." + Base64URL.encode(secret)
            + "." + Base64URL.encode(Data(server.absoluteString.utf8)))!
    }

    /// Reads a pairing link (or just its fragment).
    public static func parse(_ text: String) -> RemotePairing? {
        let fragment = text.split(separator: "#", maxSplits: 1).last.map(String.init) ?? text
        let parts = fragment.split(separator: ".").map(String.init)
        guard parts.count == 3, parts[0] == version, let secret = Base64URL.decode(parts[1]),
              let serverData = Base64URL.decode(parts[2]),
              let server = validServer(String(decoding: serverData, as: UTF8.self)) else { return nil }
        return RemotePairing(secret: secret, server: server)
    }

    /// The topic the Mac sends on and the phone listens to.
    public var macTopic: String { Self.topic(derive("mac-to-phone topic")) }
    /// The topic the phone sends on and the Mac listens to.
    public var phoneTopic: String { Self.topic(derive("phone-to-mac topic")) }
    public var macKey: SymmetricKey { SymmetricKey(data: derive("mac-to-phone key")) }
    public var phoneKey: SymmetricKey { SymmetricKey(data: derive("phone-to-mac key")) }

    /// A short code both screens show, so the user can see they match.
    public var fingerprint: String {
        let bytes = derive("fingerprint").prefix(3)
        return bytes.map { String(format: "%02X", $0) }.joined()
    }

    func derive(_ label: String) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data("relay-remote-v1".utf8),
                               info: Data(label.utf8), outputByteCount: 32).withUnsafeBytes { Data($0) }
    }

    static func topic(_ bytes: Data) -> String {
        "relay" + bytes.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Sealing and opening messages: "1." + base64url(nonce ‖ ciphertext ‖ tag)
/// of the deflated JSON, with the topic as authenticated data.
public enum RemoteEnvelope {
    /// ntfy.sh keeps messages up to 4,096 bytes as text; stay under it.
    public static let maximumSize = 3_900
    /// The most a message may inflate to.
    public static let maximumPlaintext = 256 * 1024

    public static func seal(_ json: Data, key: SymmetricKey, topic: String) throws -> String {
        let compressed = try (json as NSData).compressed(using: .zlib) as Data
        let box = try AES.GCM.seal(compressed, using: key, authenticating: Data(topic.utf8))
        guard let combined = box.combined else { throw RemoteError("could not seal") }
        return RemotePairing.version + "." + Base64URL.encode(combined)
    }

    public static func open(_ envelope: String, key: SymmetricKey, topic: String) -> Data? {
        guard envelope.utf8.count <= 8_192, envelope.hasPrefix(RemotePairing.version + "."),
              let combined = Base64URL.decode(String(envelope.dropFirst(2))), combined.count > 28,
              let box = try? AES.GCM.SealedBox(combined: combined),
              let compressed = try? AES.GCM.open(box, using: key, authenticating: Data(topic.utf8)),
              let json = try? (compressed as NSData).decompressed(using: .zlib) as Data,
              json.count <= maximumPlaintext else { return nil }
        return json
    }
}

public struct RemoteError: Error, CustomStringConvertible {
    public var description: String
    public init(_ d: String) { description = d }
}

/// What the phone asks for.
public enum RemoteCommand: Equatable, Sendable {
    /// The phone opened the page: send the session list and waiting screens.
    case hello
    case screen(session: String)
    case key(session: String, key: String)
    case text(session: String, text: String, enter: Bool)

    /// Keys the phone may press: the `relay key` names plus digits for
    /// menu choices ("1. Yes  2. Yes, don't ask again  3. No").
    public static func keyBytes(_ name: String) -> String? { TerminalKey.bytes[name] }

    public static let maximumText = 4_000
}

/// Reads and checks commands from the phone.
public enum RemoteProtocol {
    /// How far a command's time may be from the Mac's clock.
    public static let window: TimeInterval = 120

    public struct Incoming: Equatable, Sendable {
        public var id: String
        public var sentAt: Date
        public var command: RemoteCommand
    }

    public static func parse(_ json: Data) -> Incoming? {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let id = o["n"] as? String, (8...64).contains(id.count),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              let ms = (o["t"] as? NSNumber)?.doubleValue, let kind = o["k"] as? String else { return nil }
        let sentAt = Date(timeIntervalSince1970: ms / 1000)
        func session() -> String? {
            guard let s = o["s"] as? String, (1...16).contains(s.count),
                  s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            return s
        }
        let command: RemoteCommand
        switch kind {
        case "hello":
            command = .hello
        case "screen":
            guard let s = session() else { return nil }
            command = .screen(session: s)
        case "key":
            guard let s = session(), let key = o["key"] as? String, RemoteCommand.keyBytes(key) != nil else { return nil }
            command = .key(session: s, key: key)
        case "text":
            guard let s = session(), let raw = o["text"] as? String, raw.count <= RemoteCommand.maximumText else { return nil }
            // Typed into a terminal: no escape sequences or control characters
            // (they could leave bracketed paste and run as keys).
            let text = UntrustedText.clean(raw.replacingOccurrences(of: "\r\n", with: "\n"), multiline: true)
            let enter = o["enter"] as? Bool ?? true
            guard !text.isEmpty || enter else { return nil }
            command = .text(session: s, text: text, enter: enter)
        default:
            return nil
        }
        return Incoming(id: id, sentAt: sentAt, command: command)
    }

    public static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// One session as the phone lists it.
    public struct SessionSummary: Equatable, Sendable {
        public var id: String
        public var number: Int
        public var title: String
        public var state: String
        public var agent: String?
        public var detail: String?
        public var folder: String?
        public init(id: String, number: Int, title: String, state: String, agent: String? = nil,
                    detail: String? = nil, folder: String? = nil) {
            self.id = id; self.number = number; self.title = title; self.state = state
            self.agent = agent; self.detail = detail; self.folder = folder
        }
        var json: [String: Any] {
            var o: [String: Any] = ["id": id, "number": number, "title": Board.oneLine(title, 60), "state": state]
            if let agent { o["agent"] = Board.oneLine(agent, 40) }
            if let detail, !detail.isEmpty { o["detail"] = Board.oneLine(detail, 120) }
            if let folder { o["folder"] = Board.oneLine(folder, 40) }
            return o
        }
    }

    public static func state(_ sessions: [SessionSummary], host: String, now: Date) -> Data {
        encode(["k": "state", "t": Int(now.timeIntervalSince1970 * 1000), "host": Board.oneLine(host, 40),
                "sessions": sessions.prefix(40).map(\.json)])
    }

    public static func notice(_ text: String, session: String? = nil, now: Date) -> Data {
        var o: [String: Any] = ["k": "notice", "t": Int(now.timeIntervalSince1970 * 1000), "text": Board.oneLine(text, 200)]
        if let session { o["s"] = session }
        return encode(o)
    }

    /// A session's screen, sealed: as many of the last lines as fit in one
    /// message (at least the last one, cut if it must be).
    public static func sealScreen(session: String, text: String, now: Date, key: SymmetricKey, topic: String) throws -> String {
        var lines = UntrustedText.clean(text, multiline: true).components(separatedBy: "\n").suffix(80).map { String($0.prefix(300)) }
        while true {
            let json = encode(["k": "screen", "t": Int(now.timeIntervalSince1970 * 1000), "s": session,
                               "text": lines.joined(separator: "\n")])
            let sealed = try RemoteEnvelope.seal(json, key: key, topic: topic)
            if sealed.utf8.count <= RemoteEnvelope.maximumSize || lines.count <= 1 { return sealed }
            lines.removeFirst(max(1, lines.count / 8))
        }
    }
}

/// Each command id once, and only when it is fresh.
public struct RemoteInbox: Sendable {
    private var seen: [String: Date] = [:]
    public init() {}

    public mutating func accept(_ incoming: RemoteProtocol.Incoming, now: Date) -> Bool {
        seen = seen.filter { now.timeIntervalSince($0.value) < RemoteProtocol.window * 3 }
        guard abs(now.timeIntervalSince(incoming.sentAt)) <= RemoteProtocol.window, seen[incoming.id] == nil else { return false }
        seen[incoming.id] = now
        return true
    }
}

public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}
