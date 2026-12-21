import Foundation
import Testing
@testable import RelayCore

@Suite struct AgentWrapperTests {
    /// Account scripts and aliases named after an agent are that agent.
    @Test func wrappersNamedAfterAnAgent() {
        #expect(AgentCatalog.agent(forCommandLine: "claude-personal")?.command == "claude")
        #expect(AgentCatalog.agent(forCommandLine: "claude-acct personal --resume x")?.command == "claude")
        #expect(AgentCatalog.agent(forCommandLine: "~/.local/bin/claude-auto")?.command == "claude")
        #expect(AgentCatalog.agent(forCommandLine: "codex-work exec")?.command == "codex")
        #expect(AgentCatalog.agent(forCommandLine: "cursor-agent")?.command == "cursor-agent")
        #expect(AgentCatalog.agent(forCommandLine: "claude-code")?.command == "claude")
    }

    @Test func otherCommandsAreNot() {
        #expect(AgentCatalog.agent(forCommandLine: "git-lfs pull") == nil)
        #expect(AgentCatalog.agent(forCommandLine: "-claude") == nil)
        #expect(AgentCatalog.agent(forCommandLine: "claudex") == nil)
        #expect(AgentCatalog.agent(forCommandLine: "ls claude-personal") == nil)
    }
}

@Suite struct WrapperResumeTests {
    @Test func resumeKeepsTheAccountWrapper() {
        let id = "0123456789abcdef"
        #expect(Conversations.resumeCommand(agent: "claude", id: id, launchCommand: "claude-acct personal")
                == "claude-acct personal --resume \(id)")
        #expect(Conversations.resumeCommand(agent: "claude", id: id, launchCommand: "claude-personal --model opus")
                == "claude-personal --resume \(id) --model opus")
        #expect(Conversations.resumeCommand(agent: "claude", id: id, launchCommand: "claude --model opus")
                == "claude --resume \(id) --model opus")
        // A prompt after the wrapper is not taken for an account name.
        #expect(Conversations.resumeCommand(agent: "claude", id: id, launchCommand: "claude-work 'fix the tests'")
                == "claude-work --resume \(id)")
        #expect(Conversations.resumeCommand(agent: "codex", id: id, launchCommand: "codex-work --full-auto")
                == "codex-work resume --full-auto \(id)")
    }
}

@Suite struct PromptTaskTests {
    @Test func promptBecomesTheTask() throws {
        let json = #"{"hook_event_name":"UserPromptSubmit","session_id":"0123456789abcdef","prompt":"\n  Fix the failing checkout test\nthen run it again"}"#
        let report = try #require(AgentHooks.claude(Data(json.utf8)))
        #expect(report.state == "working")
        #expect(report.reason == "Fix the failing checkout test")
        #expect(AgentHooks.status(state: report.state, reason: report.reason) == .working)
    }

    @Test func longPromptsAreCut() {
        let line = AgentHooks.promptLine(String(repeating: "a", count: 300))
        #expect(line?.count == 100)
        #expect(line?.hasSuffix("…") == true)
        #expect(AgentHooks.promptLine("   \n\n") == nil)
        #expect(AgentHooks.promptLine(42) == nil)
    }
}
