import CryptoKit
import Foundation

/// In-app updates from GitHub releases of akira-shirase-oss/relay.
///
/// A release carries `Relay.zip` and `Relay.zip.sig`: an Ed25519 signature
/// of the zip made with a private key that never leaves the maintainer's
/// Mac. Relay installs only a zip whose signature verifies against the
/// public key below, so a tampered download or a compromised GitHub account
/// cannot ship an update.
public enum Updates {
    public static let repository = "akira-shirase-oss/relay"
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public static let publicKey = "k0arZaEw9/oZvAGBQLyTOieBlv2m2RY/u5eIqYryl1g="
    public static let zipName = "Relay.zip"
    public static let signatureName = "Relay.zip.sig"

    public struct Release: Equatable, Sendable {
        public var version: SemanticVersion
        public var notes: String
        public var zipURL: URL
        public var signatureURL: URL
    }

    /// Reads GitHub's "latest release" JSON. Nil if it is not a usable
    /// Relay release (no version tag, or the zip or signature is missing).
    public static func parseLatest(_ json: Data) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let tag = object["tag_name"] as? String, let version = SemanticVersion(tag),
              (object["draft"] as? Bool) != true, (object["prerelease"] as? Bool) != true,
              let assets = object["assets"] as? [[String: Any]] else { return nil }
        func url(_ name: String) -> URL? {
            assets.first { ($0["name"] as? String) == name }
                .flatMap { $0["browser_download_url"] as? String }
                .flatMap(URL.init(string:))
                .flatMap { url -> URL? in
                    // Downloads only over HTTPS from GitHub.
                    let host = url.host ?? ""
                    let github = host == "github.com" || host.hasSuffix(".github.com") || host.hasSuffix(".githubusercontent.com")
                    return url.scheme == "https" && github ? url : nil
                }
        }
        guard let zip = url(zipName), let sig = url(signatureName) else { return nil }
        let notes = String(((object["body"] as? String) ?? "").prefix(4_000))
        return Release(version: version, notes: notes, zipURL: zip, signatureURL: sig)
    }

    /// True when `signature` (base64) is a valid Ed25519 signature of `data`.
    public static func verify(_ data: Data, signature: String, publicKey: String = Updates.publicKey) -> Bool {
        guard let keyData = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return key.isValidSignature(sig, for: data)
    }

    /// Signs `data` with a base64 raw private key (the release script).
    public static func sign(_ data: Data, privateKey: String) throws -> String {
        guard let raw = Data(base64Encoded: privateKey.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw WorkflowError("The signing key is not base64.")
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: raw).signature(for: data).base64EncodedString()
    }
}

/// major.minor.patch, with an optional leading "v".
public struct SemanticVersion: Comparable, CustomStringConvertible, Sendable {
    public var major, minor, patch: Int

    /// Accepts 1, 1.2, 1.2.3 and v1.2.3, with an optional -pre or +build
    /// suffix (ignored); anything else is not a version.
    public init?(_ text: String) {
        let pattern = #"^[vV]?(\d{1,6})(?:\.(\d{1,6}))?(?:\.(\d{1,6}))?(?:[-+][0-9A-Za-z.-]+)?$"#
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) else { return nil }
        func group(_ i: Int) -> Int? {
            Range(match.range(at: i), in: trimmed).flatMap { Int(trimmed[$0]) }
        }
        guard let major = group(1) else { return nil }
        self.major = major
        minor = group(2) ?? 0
        patch = group(3) ?? 0
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
}
