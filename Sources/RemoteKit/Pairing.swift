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
