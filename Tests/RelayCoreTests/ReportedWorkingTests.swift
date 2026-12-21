import Foundation
import Testing
@testable import RelayCore

@Suite struct ReportedWorkingTests {
    /// An agent whose hooks said "working" is not guessed to be waiting
    /// when it goes quiet (a long tool run, thinking).
    @Test func reportedWorkingIsNotGuessedWaiting() {
        var t = ActivityTracker()
        let start = Date(timeIntervalSince1970: 1_000)
        t.handle(.commandStarted("claude-acct personal", at: start))
        #expect(t.currentAgent?.command == "claude")
        t.handle(.reported(.working, agent: AgentCatalog.known[0]))
        t.handle(.tick(start.addingTimeInterval(600)))
        #expect(t.activity == .agentWorking(AgentCatalog.known[0]))
    }
}
