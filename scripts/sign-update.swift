// Signs (or verifies) a release zip with Ed25519.
//   swift scripts/sign-update.swift sign   ZIP KEYFILE   -> prints base64 signature
//   swift scripts/sign-update.swift verify ZIP SIGFILE PUBLIC_KEY
import CryptoKit
import Foundation

let a = CommandLine.arguments
func die(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }
guard a.count >= 4, let zip = FileManager.default.contents(atPath: a[2]) else { die("usage: sign|verify ZIP …") }
switch a[1] {
case "sign":
    guard let raw = FileManager.default.contents(atPath: a[3]).flatMap({ Data(base64Encoded: String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw),
          let sig = try? key.signature(for: zip) else { die("bad signing key") }
    print(sig.base64EncodedString())
case "verify":
    guard a.count == 5,
          let sig = FileManager.default.contents(atPath: a[3]).flatMap({ Data(base64Encoded: String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }),
          let keyData = Data(base64Encoded: a[4]),
          let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else { die("bad arguments") }
    guard key.isValidSignature(sig, for: zip) else { die("SIGNATURE DOES NOT VERIFY") }
    print("signature ok")
default:
    die("usage: sign|verify")
}
