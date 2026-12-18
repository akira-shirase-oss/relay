import Foundation

/// One OSC 133 ("semantic prompt") mark emitted by the shell integration.
///
/// The payload is the text after `ESC ] 133 ;`, for example `A`, `B`,
/// `C;cmdline_url=ls%20-la` or `D;0`.
public enum ShellMark: Equatable, Sendable {
    /// `A`: the shell is about to draw a prompt.
    case promptStart
    /// `B`: the prompt is drawn and the user is typing.
    case inputStart
    /// `C`: the user pressed Return and the command is starting.
    case commandStart(commandLine: String?)
    /// `D`: the command finished. The exit code is missing when the shell
    /// did not report one (for example an empty command line).
    case commandEnd(exitCode: Int32?)

    public init?(payload: some Collection<UInt8>) {
        guard let text = String(bytes: payload, encoding: .utf8) else { return nil }
        self.init(payload: text)
    }

    public init?(payload: String) {
        var parts = payload.split(separator: ";", omittingEmptySubsequences: false)
        guard let kind = parts.first else { return nil }
        parts.removeFirst()
        switch kind {
        case "A", "N", "P":
            self = .promptStart
        case "B", "I":
            self = .inputStart
        case "C":
            self = .commandStart(commandLine: Self.commandLine(in: parts))
        case "D":
            let code = parts.first.flatMap { Int32($0) }
            self = .commandEnd(exitCode: code)
        default:
            return nil
        }
    }

    /// Reads kitty's `cmdline_url=` option (percent-encoded command text).
    private static func commandLine(in options: [Substring]) -> String? {
        for option in options {
            guard let eq = option.firstIndex(of: "=") else { continue }
            let key = option[..<eq]
            let value = String(option[option.index(after: eq)...])
            if key == "cmdline_url" {
                return value.removingPercentEncoding ?? value
            }
        }
        return nil
    }
}

/// Decodes an OSC 7 payload (`file://host/path`) to a filesystem path.
public func directory(fromOSC7 payload: String) -> String? {
    guard let url = URL(string: payload), url.isFileURL else {
        // Some shells send a bare path.
        return payload.hasPrefix("/") ? payload : nil
    }
    let path = url.path(percentEncoded: false)
    return path.isEmpty ? nil : path
}
