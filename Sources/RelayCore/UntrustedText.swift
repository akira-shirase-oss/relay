import Foundation

/// Text that agents and programs wrote (board notes, messages, memory,
/// titles), made safe to print into another terminal or show in the UI.
/// Escape sequences are removed whole, so a note cannot set another
/// session's title, clear its screen or write the clipboard (OSC 52).
public enum UntrustedText {
    public static func clean(_ text: String, multiline: Bool = true) -> String {
        var out = String.UnicodeScalarView()
        var it = text.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar? = nil
        func next() -> Unicode.Scalar? {
            if let p = pending { pending = nil; return p }
            return it.next()
        }
        /// Skips an OSC/DCS/APC/PM/SOS body: up to BEL, ST (ESC \) or 0x9C.
        func skipString() {
            while let c = next() {
                if c == "\u{07}" || c == "\u{9C}" { return }
                if c == "\u{1B}" {
                    if let d = next(), d != "\\" { pending = d }
                    return
                }
            }
        }
        /// Skips a CSI body: parameters and intermediates, then one final byte.
        func skipCSI() {
            while let c = next() {
                if (0x40...0x7E).contains(c.value) { return }
            }
        }
        while let c = next() {
            switch c.value {
            case 0x1B:
                guard let d = next() else { break }
                switch d {
                case "[": skipCSI()
                case "]", "P", "X", "^", "_": skipString()
                default: break // a two-character sequence: both dropped
                }
            case 0x9B: skipCSI()
            case 0x90, 0x98, 0x9D, 0x9E, 0x9F: skipString()
            case 0x0A, 0x09:
                out.append(multiline ? c : " ")
            case 0x00...0x1F, 0x7F, 0x80...0x9F:
                if c.value == 0x0D, !multiline { out.append(" ") }
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
                break // bidi overrides that make text read differently from what it is
            default:
                out.append(c)
            }
        }
        return String(out)
    }
}
