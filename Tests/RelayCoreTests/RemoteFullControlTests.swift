import CryptoKit
import Foundation
import Testing
@testable import RelayCore
import RemoteKit

/// The iPhone app's commands (RemoteKit) as the Mac reads them, and the Mac's
/// messages as the app reads them.
@Suite struct RemoteFullControlTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func parsed(_ c: PhoneCommand) -> RemoteCommand? {
        RemoteProtocol.parse(c.json(id: "abcdefgh1234", now: now))?.command
    }

    @Test func phoneCommandsRoundTrip() {
        #expect(parsed(.hello) == .hello)
        #expect(parsed(.catalog) == .catalog)
        #expect(parsed(.screen(session: "3fa2c1d0")) == .screen(session: "3fa2c1d0"))
        #expect(parsed(.key(session: "3fa2c1d0", key: "1")) == .key(session: "3fa2c1d0", key: "1"))
        #expect(parsed(.text(session: "a1", text: "yes", enter: false)) == .text(session: "a1", text: "yes", enter: false))
        #expect(parsed(.close(session: "a1", force: true)) == .close(session: "a1", force: true))
        #expect(parsed(.watch(session: nil)) == .watch(session: nil))
        #expect(parsed(.watch(session: "a1")) == .watch(session: "a1"))
        #expect(parsed(.reply(session: "a1")) == .reply(session: "a1"))
        let start = PhoneCommand.StartRequest(folder: "colophon", directory: "~/code", agent: "claude",
                                              prompt: "fix the failing test\nthen run it", title: "fix")
        #expect(parsed(.start(start)) == .start(start))
        #expect(RemoteProtocol.parse(PhoneCommand.hello.json(id: "abcdefgh1234", now: now))?.sentAt == now)
    }

    @Test func startIsChecked() {
        // An agent or a command, never both; a prompt only with an agent.
        #expect(parsed(.start(.init(agent: "claude", command: "ls"))) == nil)
        #expect(parsed(.start(.init(prompt: "hi"))) == nil)
        #expect(parsed(.start(.init(agent: "claude; rm -rf ~"))) == nil)
        #expect(parsed(.start(.init(command: "npm test"))) == .start(.init(command: "npm test")))
        #expect(parsed(.start(.init())) == .start(.init())) // a plain shell
        // Escape sequences never reach the shell.
        #expect(parsed(.start(.init(command: "echo \u{1b}[31mhi"))) == .start(.init(command: "echo hi")))
        #expect(parsed(.start(.init(command: String(repeating: "x", count: 5000)))) == nil)
    }

    @Test func onlyStartAndCloseNeedFullControl() {
        #expect(RemoteCommand.start(.init()).needsFullControl)
        #expect(RemoteCommand.close(session: "a", force: false).needsFullControl)
        #expect(!RemoteCommand.watch(session: nil).needsFullControl)
        #expect(!RemoteCommand.text(session: "a", text: "x", enter: true).needsFullControl)
    }

    @Test func agentCommandIsQuoted() {
        #expect(RemoteStart.agentCommand("claude", prompt: nil) == "claude")
        #expect(RemoteStart.agentCommand("claude", prompt: "it's $HOME `x`") == #"claude 'it'\''s $HOME `x`'"#)
        #expect(RemoteStart.directory("~", home: "/Users/a") == "/Users/a")
        #expect(RemoteStart.directory("~/code/../x", home: "/Users/a") == "/Users/a/x")
        #expect(RemoteStart.directory("code", home: "/Users/a") == nil)
    }

    @Test func macMessagesDecodeOnThePhone() throws {
        let p = RemoteTests.vector
        func open(_ sealed: String) -> MacMessage? {
            RemoteEnvelope.open(sealed, key: p.macKey, topic: p.macTopic).flatMap(MacMessage.decode)
        }
        let state = RemoteProtocol.state([.init(id: "a1", number: 2, title: "api", state: "waiting", agent: "Claude")],
                                         host: "Studio", full: true, now: now)
        guard case .state(let s)? = MacMessage.decode(state) else { Issue.record("state"); return }
        #expect(s.fullControl && s.host == "Studio" && s.sessions.first?.state == "waiting" && s.sentAt == now)

        let folders = (0..<200).map { MacMessage.Catalog.Folder(name: "folder \($0)", dir: "/Users/a/projects/some/long/path/\($0)") }
        let sealed = try RemoteProtocol.sealCatalog(folders: folders, agents: [.init(command: "claude", name: "Claude")],
                                                    recents: ["/tmp"], full: true, now: now, key: p.macKey, topic: p.macTopic)
        #expect(sealed.utf8.count <= RemoteEnvelope.maximumSize)
        guard case .catalog(let c)? = open(sealed) else { Issue.record("catalog"); return }
        #expect(c.full && c.agents.first?.command == "claude" && !c.folders.isEmpty)

        #expect(MacMessage.decode(RemoteProtocol.started(session: "a1", title: "claude", now: now)) == .started(session: "a1", title: "claude"))
        let long = (0..<3000).map { "line \($0) of a long reply with some words" }.joined(separator: "\n")
        let reply = try RemoteProtocol.sealReply(session: "a1", text: long, now: now, key: p.macKey, topic: p.macTopic)
        #expect(reply.utf8.count <= RemoteEnvelope.maximumSize)
        guard case .reply(_, let text)? = open(reply) else { Issue.record("reply"); return }
        #expect(text.hasSuffix("line 2999 of a long reply with some words"))
        #expect(MacMessage.decode(Data(#"{"k":"mystery"}"#.utf8)) == nil)
    }

    /// Relay 0.8 sends no "full" in its state and has no watch: the phone
    /// must ask for screens itself, or a session never loads.
    @Test func olderMacIsSeenAsUnableToWatch() {
        let old = #"{"k":"state","host":"Mac","t":1,"sessions":[]}"#
        let new = #"{"k":"state","host":"Mac","t":1,"sessions":[],"full":false}"#
        guard case .state(let a)? = MacMessage.decode(Data(old.utf8)),
              case .state(let b)? = MacMessage.decode(Data(new.utf8)) else { Issue.record("state"); return }
        #expect(!a.canWatch)
        #expect(b.canWatch)
    }
}
