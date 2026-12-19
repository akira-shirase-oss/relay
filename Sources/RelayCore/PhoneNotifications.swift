import Foundation

/// Phone notifications through ntfy (PRD 6). Off until the user sets a
/// topic; messages carry a short title and the session name only.
public enum PhoneNotifications {
    /// A topic URL Relay will send to: https anywhere, or http only to this Mac.
    public static func validTopic(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)), let host = url.host, !host.isEmpty,
              url.path.count > 1 else { return nil }
        switch url.scheme {
        case "https": return url
        case "http": return ["localhost", "127.0.0.1", "::1"].contains(host) ? url : nil
        default: return nil
        }
    }

    /// The request for one notification. Text is reduced to one short line
    /// without code-like content.
    /// `click`: the page a tap opens (Remote Control, when it is on).
    public static func request(topic: URL, title: String, session: String, urgent: Bool, click: URL? = nil) -> URLRequest {
        var request = URLRequest(url: topic, timeoutInterval: 15)
        request.httpMethod = "POST"
        let clean = { (s: String) -> String in
            let flat = s.split(whereSeparator: \.isNewline).joined(separator: " ").replacingOccurrences(of: "`", with: "")
            let ascii = String(flat.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
            return ascii.count > 80 ? String(ascii.prefix(79)) + "…" : ascii
        }
        // ntfy reads the title from a header: keep it plain ASCII-safe.
        request.setValue(clean(title).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) == nil ? "Relay" : String(clean(title).unicodeScalars.filter(\.isASCII)),
                         forHTTPHeaderField: "Title")
        request.setValue(urgent ? "high" : "default", forHTTPHeaderField: "Priority")
        request.setValue("robot", forHTTPHeaderField: "Tags")
        if let click { request.setValue(click.absoluteString, forHTTPHeaderField: "Click") }
        request.httpBody = Data("Relay · \(clean(session))".utf8)
        return request
    }
}

/// Hours when nothing is sent, e.g. 22 → 7 (overnight) or 13 → 14.
public struct QuietHours: Codable, Equatable, Sendable {
    public var start: Int
    public var end: Int
    public init(start: Int, end: Int) { self.start = start; self.end = end }

    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let h = calendar.component(.hour, from: date)
        if start == end { return false }
        return start < end ? (h >= start && h < end) : (h >= start || h < end)
    }
}
