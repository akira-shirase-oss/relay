import Foundation

/// How sealed messages travel. The pairing's server decides:
///
/// - **ntfy** (default, `https://ntfy.sh` or your own): POST to
///   `<server>/<topic>`, stream `<server>/<topic>/json?since=…`.
/// - **Firebase Realtime Database** (`https://<db>.firebaseio.com` or
///   `…firebasedatabase.app`): POST to `<db>/t/<topic>.json`, stream the same
///   path as server-sent events. Nothing is kept there: a reader clears its
///   inbox when it connects and deletes each message once read. The rules in
///   `docs/firebase/database.rules.json` allow only sealed messages under
///   well-formed topic names, and never a listing of topics.
///
/// Either way the server sees only random topic names and sealed bytes.
public enum RemoteTransport {
    public enum Kind: Equatable, Sendable { case ntfy, firebase }

    public static func kind(of server: URL) -> Kind {
        let host = server.host?.lowercased() ?? ""
        return host.hasSuffix(".firebaseio.com") || host.hasSuffix(".firebasedatabase.app") ? .firebase : .ntfy
    }

    /// One sealed message from the stream.
    public struct Event: Equatable, Sendable {
        public var id: String
        public var message: String
        public init(id: String, message: String) { self.id = id; self.message = message }
    }

    // MARK: Requests

    /// Sends one sealed message.
    public static func post(server: URL, topic: String, body: String) -> URLRequest {
        var request: URLRequest
        switch kind(of: server) {
        case .ntfy:
            request = URLRequest(url: server.appending(path: topic), timeoutInterval: 15)
            // Not shown as a notification by ntfy apps subscribed by mistake.
            request.setValue("min", forHTTPHeaderField: "Priority")
            request.httpBody = Data(body.utf8)
        case .firebase:
            request = URLRequest(url: firebasePath(server, topic), timeoutInterval: 15)
            request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed)
        }
        request.httpMethod = "POST"
        return request
    }

    /// Streams a topic from after `since` (an event id), or from `freshSeconds`
    /// ago when there is none (ntfy; Firebase keeps no old messages).
    public static func stream(server: URL, topic: String, since: String?, freshSeconds: Int? = nil) -> URLRequest {
        switch kind(of: server) {
        case .ntfy:
            var url = server.appending(path: topic).appending(path: "json")
            if let since { url.append(queryItems: [URLQueryItem(name: "since", value: since)]) }
            else if let freshSeconds { url.append(queryItems: [URLQueryItem(name: "since", value: "\(freshSeconds)s")]) }
            return URLRequest(url: url)
        case .firebase:
            var url = firebasePath(server, topic)
            if let since {
                url.append(queryItems: [URLQueryItem(name: "orderBy", value: "\"$key\""),
                                        URLQueryItem(name: "startAt", value: "\"\(since)\"")])
            }
            var request = URLRequest(url: url)
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            return request
        }
    }

    /// Firebase only: empties the reader's own inbox before it starts
    /// listening (what is there is stale), so nothing piles up.
    public static func clear(server: URL, topic: String) -> URLRequest? {
        guard kind(of: server) == .firebase else { return nil }
        var request = URLRequest(url: firebasePath(server, topic), timeoutInterval: 15)
        request.httpMethod = "DELETE"
        return request
    }

    /// Firebase only: deletes a message once read.
    public static func delete(server: URL, topic: String, id: String) -> URLRequest? {
        guard kind(of: server) == .firebase, isMessageID(id) else { return nil }
        var request = URLRequest(url: server.appending(path: "t").appending(path: topic).appending(path: "\(id).json"),
                                 timeoutInterval: 15)
        request.httpMethod = "DELETE"
        return request
    }

    private static func firebasePath(_ server: URL, _ topic: String) -> URL {
        server.appending(path: "t").appending(path: "\(topic).json")
    }

    static func isMessageID(_ id: String) -> Bool {
        (1...32).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    // MARK: Reading the stream

    /// Turns stream lines into events. ntfy sends one JSON object per line;
    /// Firebase sends server-sent events (`event: put` then `data: {…}`).
    public struct Reader: Sendable {
        public let kind: Kind
        /// ntfy's stream sent its "open" event, or Firebase its first snapshot.
        public private(set) var opened = false
        /// Firebase cancelled the stream (rules changed, database gone).
        public private(set) var cancelled = false
        private var event: String?
        private var lastID: String?

        public init(kind: Kind, since: String? = nil) { self.kind = kind; lastID = since }

        public mutating func feed(_ line: String) -> [Event] {
            switch kind {
            case .ntfy: return ntfy(line)
            case .firebase: return firebase(line)
            }
        }

        private mutating func ntfy(_ line: String) -> [Event] {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return [] }
            if o["event"] as? String == "open" { opened = true }
            guard o["event"] as? String == "message", let message = o["message"] as? String,
                  let id = o["id"] as? String, id.count <= 64 else { return [] }
            return [Event(id: id, message: message)]
        }

        private mutating func firebase(_ line: String) -> [Event] {
            if line.hasPrefix("event:") {
                event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                if event == "cancel" || event == "auth_revoked" { cancelled = true }
                return []
            }
            guard line.hasPrefix("data:"), let name = event, name == "put" || name == "patch" else { return [] }
            event = nil
            let raw = Data(line.dropFirst(5).utf8)
            guard let o = try? JSONSerialization.jsonObject(with: raw) as? [String: Any], let path = o["path"] as? String else {
                return []
            }
            if path == "/" { opened = true }
            var found: [(String, String)] = []
            if path == "/" || name == "patch" {
                // A snapshot (put) or several children at once (patch).
                for (id, value) in o["data"] as? [String: Any] ?? [:] {
                    if let message = value as? String { found.append((id, message)) }
                }
            } else if let message = o["data"] as? String {
                found.append((String(path.dropFirst()), message))
            }
            var events: [Event] = []
            // Push ids sort in the order they were made.
            for (id, message) in found.sorted(by: { $0.0 < $1.0 })
            where RemoteTransport.isMessageID(id) && (lastID.map { id > $0 } ?? true) {
                lastID = id
                events.append(Event(id: id, message: message))
            }
            return events
        }
    }
}
