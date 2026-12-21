import Foundation
import Testing
@testable import RemoteKit

@Suite struct RemoteTransportTests {
    let ntfy = URL(string: "https://ntfy.sh")!
    let firebase = URL(string: "https://relay-x-default-rtdb.firebaseio.com")!
    let topic = "relay" + String(repeating: "ab", count: 16)

    @Test func serverDecidesTheTransport() {
        #expect(RemoteTransport.kind(of: ntfy) == .ntfy)
        #expect(RemoteTransport.kind(of: URL(string: "https://ntfy.example.com")!) == .ntfy)
        #expect(RemoteTransport.kind(of: firebase) == .firebase)
        #expect(RemoteTransport.kind(of: URL(string: "https://x.europe-west1.firebasedatabase.app")!) == .firebase)
        // A look-alike host is not Firebase.
        #expect(RemoteTransport.kind(of: URL(string: "https://firebaseio.com.evil.example")!) == .ntfy)
    }

    @Test func requests() throws {
        let n = RemoteTransport.post(server: ntfy, topic: topic, body: "1.abc")
        #expect(n.url?.absoluteString == "https://ntfy.sh/\(topic)")
        #expect(n.httpBody == Data("1.abc".utf8))
        #expect(n.value(forHTTPHeaderField: "Priority") == "min")

        let f = RemoteTransport.post(server: firebase, topic: topic, body: "1.abc")
        #expect(f.url?.absoluteString == "\(firebase.absoluteString)/t/\(topic).json")
        #expect(f.httpBody == Data(#""1.abc""#.utf8)) // a JSON string
        #expect(f.httpMethod == "POST")

        #expect(RemoteTransport.stream(server: ntfy, topic: topic, since: nil, freshSeconds: 20).url?.query == "since=20s")
        #expect(RemoteTransport.stream(server: ntfy, topic: topic, since: "abc").url?.query == "since=abc")
        let s = RemoteTransport.stream(server: firebase, topic: topic, since: "-P1")
        #expect(s.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(s.url?.query?.contains("startAt") == true)

        #expect(RemoteTransport.clear(server: ntfy, topic: topic) == nil)
        #expect(RemoteTransport.clear(server: firebase, topic: topic)?.httpMethod == "DELETE")
        #expect(RemoteTransport.delete(server: firebase, topic: topic, id: "-P9O2PSifWrQ")?.url?.lastPathComponent == "-P9O2PSifWrQ.json")
        // An id from the stream never becomes a path outside the topic.
        #expect(RemoteTransport.delete(server: firebase, topic: topic, id: "../x") == nil)
        #expect(RemoteTransport.delete(server: ntfy, topic: topic, id: "abc") == nil)
    }

    @Test func readsNtfyLines() {
        var r = RemoteTransport.Reader(kind: .ntfy)
        #expect(r.feed(#"{"id":"a1","event":"open","topic":"t"}"#).isEmpty)
        #expect(r.opened)
        #expect(r.feed(#"{"id":"a2","event":"message","message":"1.xyz"}"#) == [.init(id: "a2", message: "1.xyz")])
        #expect(r.feed(#"{"id":"a3","event":"keepalive"}"#).isEmpty)
        #expect(r.feed("not json").isEmpty)
    }

    /// Lines as Firebase's REST stream sends them.
    @Test func readsFirebaseEvents() {
        var r = RemoteTransport.Reader(kind: .firebase)
        #expect(r.feed("event: put").isEmpty)
        // The first snapshot: children out of order, plus junk.
        let first = r.feed(#"data: {"path":"/","data":{"-B":"1.b","-A":"1.a","bad/id":"1.c","-C":{"x":1}}}"#)
        #expect(first == [.init(id: "-A", message: "1.a"), .init(id: "-B", message: "1.b")])
        #expect(r.opened)
        _ = r.feed("event: put")
        #expect(r.feed(#"data: {"path":"/-D","data":"1.d"}"#) == [.init(id: "-D", message: "1.d")])
        // A deletion, a keep-alive and a repeat are not messages.
        _ = r.feed("event: put")
        #expect(r.feed(#"data: {"path":"/-D","data":null}"#).isEmpty)
        _ = r.feed("event: keep-alive")
        #expect(r.feed("data: null").isEmpty)
        _ = r.feed("event: put")
        #expect(r.feed(#"data: {"path":"/-B","data":"1.b"}"#).isEmpty)
        _ = r.feed("event: patch")
        #expect(r.feed(#"data: {"path":"/","data":{"-F":"1.f","-E":"1.e"}}"#).map(\.id) == ["-E", "-F"])
        // An empty inbox on connect.
        var empty = RemoteTransport.Reader(kind: .firebase)
        _ = empty.feed("event: put")
        #expect(empty.feed(#"data: {"path":"/","data":null}"#).isEmpty)
        #expect(empty.opened)
        _ = empty.feed("event: cancel")
        #expect(empty.cancelled)
    }

    /// After a reconnect from a known id, that id is not delivered again.
    @Test func resumesAfterTheLastID() {
        var r = RemoteTransport.Reader(kind: .firebase, since: "-B")
        _ = r.feed("event: put")
        #expect(r.feed(#"data: {"path":"/","data":{"-B":"1.b","-C":"1.c"}}"#).map(\.id) == ["-C"])
    }
}
