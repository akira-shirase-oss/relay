import Foundation
import Testing
@testable import RelayCore

/// "Needs you" means a question or a permission; a finished turn is done.
@Suite struct DoneStateTests {
    let claude = AgentCatalog.known[0]
    let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func idleNotificationIsDoneNotNeedsYou() throws {
        // Claude Code's idle_prompt, a minute after a turn ends.
        let idle = #"{"hook_event_name":"Notification","notification_type":"idle_prompt","message":"Claude is waiting for your input"}"#
        #expect(try #require(AgentHooks.claude(Data(idle.utf8))).state == "done")
        // Older Claude Code without notification_type: by its words.
        let old = #"{"hook_event_name":"Notification","message":"Claude is waiting for your input"}"#
        #expect(try #require(AgentHooks.claude(Data(old.utf8))).state == "done")
        // A permission prompt still needs you.
        let ask = #"{"hook_event_name":"Notification","notification_type":"permission_prompt","message":"Claude needs your permission to use Bash"}"#
        let report = try #require(AgentHooks.claude(Data(ask.utf8)))
        #expect(report.state == "waiting")
        #expect(report.reason == "Claude needs your permission to use Bash")
    }

    @Test func idleNoticeKeepsTheTurnsSummary() {
        var t = ActivityTracker()
        t.handle(.commandStarted("claude", at: t0))
        t.handle(.reported(.finished(summary: "Fixed the footer"), agent: claude))
        #expect(t.activity == .agentDone(claude, summary: "Fixed the footer"))
        // The idle notice through the terminal (OSC 9) a minute later.
        t.handle(.notification(title: "", body: "Claude is waiting for your input"))
        #expect(t.activity == .agentDone(claude, summary: "Fixed the footer"))
        #expect(t.activity.stateName == "done")
        // And through the hook (Notification idle_prompt → "done").
        t.handle(.reported(.done, agent: claude))
        #expect(t.activity == .agentDone(claude, summary: "Fixed the footer"))
        #expect(t.activity.isAtPrompt)
    }

    @Test func aBellDoesNotOverrideHooks() {
        var t = ActivityTracker()
        t.handle(.commandStarted("claude", at: t0))
        t.handle(.reported(.done, agent: claude))
        t.handle(.bell)
        #expect(t.activity == .agentDone(claude, summary: "Turn finished"))
    }

    @Test func aQuestionStillNeedsYou() {
        var t = ActivityTracker()
        t.handle(.commandStarted("claude", at: t0))
        t.handle(.reported(.done, agent: claude))
        t.handle(.reported(.blocked(reason: "Claude needs your permission to use Bash"), agent: claude))
        #expect(t.activity.stateName == "waiting")
        // The next prompt starts work again.
        t.handle(.reported(.working, agent: claude))
        #expect(t.activity == .agentWorking(claude))
    }
}
