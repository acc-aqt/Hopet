import XCTest
@testable import Hopet

/// Hook events go in through `EventRouter`; the subagents of a session come out. See DevDocs/architecture.md §7.4.
@MainActor
final class SubagentListTests: HookEventTestCase {
    private var clock: Date!

    override func setUp() async throws {
        try await super.setUp()
        clock = Date(timeIntervalSinceNow: -60)
    }

    // MARK: - Helpers

    /// Events are one second apart.
    override func nextTimestamp() -> Date {
        clock = clock.addingTimeInterval(1)
        return clock
    }

    /// The Agent tool's PostToolUse: sent by the agent that launched `launched`, nil for the main agent.
    private func sendLaunch(of launched: String, by agent: String? = nil, description: String) throws {
        try send(.postToolUse, agent: agent, payload: [
            "tool_name": "Agent", "tool_input": ["description": description, "prompt": "the prompt"],
            "tool_response.agentId": launched,
        ])
    }

    /// The name each row shows, top to bottom.
    private var names: [String] { (session?.subagents.listed ?? []).map(\.displayName) }

    // MARK: - Start and stop

    func testStartAddsRowAndStopMarksItFinished() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", agentType: "Plan")
        XCTAssertEqual(rows, ["a"])
        XCTAssertEqual(session?.subagents.listed.first?.type, "Plan")
        XCTAssertEqual(session?.subagents.runningCount, 1)

        try send(.subagentStop, agent: "a")
        XCTAssertEqual(rows, ["a ✓"])
        XCTAssertEqual(session?.subagents.runningCount, 0)
    }

    func testAnotherStartMarksAgentRunningAgainAndRestartsItsTime() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.subagentStop, agent: "a")
        try send(.subagentStart, agent: "a")

        XCTAssertEqual(rows, ["a"])
        XCTAssertEqual(session?.subagents.listed.first?.elapsedDescription(now: clock.addingTimeInterval(5)), "5s")
    }

    func testStopForUnknownAgentIsIgnored() throws {
        try send(.userPrompt)
        try send(.subagentStop, agent: "internal", agentType: "")
        XCTAssertEqual(rows, [])
    }

    func testElapsedTimeRunsUntilTheAgentFinishes() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        XCTAssertEqual(session?.subagents.listed.first?.elapsedDescription(now: clock.addingTimeInterval(7)), "7s")
        XCTAssertEqual(session?.subagents.listed.first?.elapsedDescription(now: clock.addingTimeInterval(125)), "2m")

        try send(.subagentStop, agent: "a", at: clock.addingTimeInterval(12))
        XCTAssertEqual(session?.subagents.listed.first?.elapsedDescription(now: clock.addingTimeInterval(900)), "12s")
    }

    /// The hooks do not say who launched an agent, and teammates send the same events.
    func testAgentsOfAllKindsShareOneList() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", agentType: "general-purpose")
        try send(.subagentStart, agent: "nested", agentType: "Explore")
        try send(.subagentStart, agent: "teammate", agentType: "implementer")
        XCTAssertEqual(rows, ["a", "nested", "teammate"])
    }

    func testRunningAgentsComeFirstWithTheOldestOnTop() throws {
        try send(.userPrompt)
        let sameSecond = clock.addingTimeInterval(1)
        for id in ["d", "b", "c", "a"] { try send(.subagentStart, agent: id, at: sameSecond) }
        try send(.subagentStop, agent: "b")
        try send(.subagentStop, agent: "d")
        XCTAssertEqual(rows, ["c", "a", "d ✓", "b ✓"])

        try send(.subagentStart, agent: "d")
        XCTAssertEqual(rows, ["c", "a", "d", "b ✓"])
    }

    // MARK: - Tool events

    func testToolEventsOfAnUnlistedAgentAddItsRow() throws {
        try send(.userPrompt)
        for kind in [EventKind.preToolUse, .postToolUse, .error] {
            try send(kind, agent: kind.rawValue)
        }
        XCTAssertEqual(rows, ["pre_tool_use", "post_tool_use", "error"])
        XCTAssertEqual(session?.currentState, .responding)
    }

    /// Hook processes overlap, so the last tool events of an agent can arrive after its stop.
    func testOnlyANewToolCallAfterTheStopRevivesAnAgent() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.subagentStop, agent: "a")
        let stop = clock!

        try send(.preToolUse, agent: "a", at: stop)
        try send(.postToolUse, agent: "a", at: stop.addingTimeInterval(1))
        try send(.error, agent: "a", at: stop.addingTimeInterval(1))
        XCTAssertEqual(rows, ["a ✓"])

        try send(.preToolUse, agent: "a", at: stop.addingTimeInterval(1))
        XCTAssertEqual(rows, ["a"])
    }

    func testRequestShowsThatAnAgentIsRunning() throws {
        let hook = try askPermission(agent: "a")
        XCTAssertEqual(hook.outcome(), .waiting)
        XCTAssertEqual(rows, ["a"])
    }

    // MARK: - Description

    func testBackgroundAgentShowsItsDescriptionInEitherEventOrder() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", agentType: "Explore")
        XCTAssertEqual(names, ["Explore"])
        try sendLaunch(of: "a", description: "Find the parser")
        XCTAssertEqual(names, ["Find the parser"])

        try sendLaunch(of: "b", description: "Review the diff")
        XCTAssertEqual(rows, ["a"], "the link alone does not show that an agent is running")
        try send(.subagentStart, agent: "b", agentType: "Explore")
        XCTAssertEqual(names, ["Find the parser", "Review the diff"])
    }

    func testForegroundAgentShowsItsTypeUntilItFinishes() throws {
        try send(.userPrompt)
        try send(.preToolUse, payload: ["tool_name": "Agent", "tool_input": ["description": "Plan it"]])
        try send(.subagentStart, agent: "a", agentType: "Plan")
        XCTAssertEqual(names, ["Plan"])

        try send(.subagentStop, agent: "a", agentType: "Plan")
        try sendLaunch(of: "a", description: "Plan it")
        XCTAssertEqual(rows, ["a ✓"])
        XCTAssertEqual(names, ["Plan it"])
    }

    func testNestedLaunchNamesTheLaunchedAgentOnly() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", agentType: "general-purpose")
        try send(.subagentStart, agent: "nested", agentType: "Explore")
        try sendLaunch(of: "nested", by: "a", description: "Read the docs")
        XCTAssertEqual(names, ["general-purpose", "Read the docs"])
    }

    func testAgentWithoutTypeAndDescriptionStillHasAName() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", agentType: "")
        try sendLaunch(of: "a", description: " \n")
        XCTAssertEqual(names, ["agent"])
    }

    func testDescriptionStaysWithAResumedAgent() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try sendLaunch(of: "a", description: "Find the parser")
        try send(.sessionStart, payload: ["source": "compact"])
        try send(.subagentStop, agent: "a")
        try send(.userPrompt, payload: ["prompt": "next"])
        XCTAssertEqual(rows, [])

        try send(.subagentStart, agent: "a")
        XCTAssertEqual(names, ["Find the parser"])
    }

    func testDescriptionIsOneShortLine() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try sendLaunch(of: "a", description: "Fix\n  it \u{202E}now")
        XCTAssertEqual(names, ["Fix it \\u{202E}now"])

        try sendLaunch(of: "a", description: String(repeating: "x", count: 500))
        XCTAssertEqual(names, [String(repeating: "x", count: 100) + "…"])
    }

    // MARK: - Activity

    private func sendTool(_ kind: EventKind, _ name: String, _ input: [String: Any] = [:], agent: String?) throws {
        try send(kind, agent: agent, payload: ["tool_name": name, "tool_input": input])
    }

    /// What each row says the agent is doing, top to bottom.
    private var activities: [String?] { (session?.subagents.listed ?? []).map(\.activity) }

    func testActivityShowsTheToolWithAShortTarget() throws {
        try send(.userPrompt)
        let longCommand = String(repeating: "x", count: 500)
        let calls: [(tool: String, input: [String: Any], shown: String)] = [
            ("Bash", ["command": "swift test", "description": "Run the tests"], "Bash: swift test"),
            ("Bash", ["command": "cd /tmp &&\n  ls"], "Bash: cd /tmp && ls"),
            ("Bash", ["command": longCommand], "Bash: " + String(repeating: "x", count: 100) + "…"),
            ("Read", ["file_path": "/tmp/project/Sources/main.swift"], "Read: main.swift"),
            ("Edit", ["file_path": "/tmp/a.txt", "old_string": "a", "new_string": "b"], "Edit: a.txt"),
            ("NotebookEdit", ["notebook_path": "/tmp/study.ipynb"], "NotebookEdit: study.ipynb"),
            ("Grep", ["pattern": "TODO"], "Grep"),
            ("mcp__github__search", ["command": "secret"], "mcp__github__search"),
        ]
        for call in calls {
            try sendTool(.preToolUse, call.tool, call.input, agent: "a")
            XCTAssertEqual(activities, [call.shown])
        }
    }

    func testActivityEndsWithItsToolCall() throws {
        try send(.userPrompt)
        for end in [EventKind.postToolUse, .error] {
            try sendTool(.preToolUse, "Bash", ["command": "ls"], agent: "a")
            XCTAssertEqual(activities, ["Bash: ls"])
            try sendTool(end, "Bash", ["command": "ls"], agent: "a")
            XCTAssertEqual(activities, [nil], "\(end)")
        }
    }

    func testEndOfAParallelCallKeepsTheNewerActivity() throws {
        try send(.userPrompt)
        try sendTool(.preToolUse, "Read", ["file_path": "/tmp/a"], agent: "a")
        try sendTool(.preToolUse, "Bash", ["command": "swift test"], agent: "a")
        try sendTool(.postToolUse, "Read", ["file_path": "/tmp/a"], agent: "a")
        XCTAssertEqual(activities, ["Bash: swift test"])
    }

    func testActivityChangesOnlyTheRowOfItsAgent() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.subagentStart, agent: "b")
        try sendTool(.preToolUse, "Bash", ["command": "ls"], agent: "a")
        try sendTool(.preToolUse, "Read", ["file_path": "/tmp/b"], agent: "b")
        XCTAssertEqual(activities, ["Bash: ls", "Read: b"])

        try sendTool(.preToolUse, "Bash", ["command": "ls"], agent: nil)
        try sendTool(.postToolUse, "Bash", ["command": "ls"], agent: nil)
        try sendTool(.postToolUse, "Read", ["file_path": "/tmp/b"], agent: "b")
        XCTAssertEqual(activities, ["Bash: ls", nil])
    }

    func testFinishedAgentHasNoActivity() throws {
        try send(.userPrompt)
        try sendTool(.preToolUse, "Bash", ["command": "ls"], agent: "a")
        try send(.subagentStop, agent: "a")
        XCTAssertEqual(activities, [nil])

        try send(.subagentStart, agent: "a")
        XCTAssertEqual(activities, [nil])
    }

    // MARK: - Clearing

    func testNewPromptClearsFinishedAgentsAndKeepsRunningOnes() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.subagentStart, agent: "b")
        try send(.subagentStop, agent: "a")
        try send(.stop)
        XCTAssertEqual(rows, ["b", "a ✓"])

        try send(.userPrompt, payload: ["prompt": "next"])
        XCTAssertEqual(rows, ["b"])
    }

    /// Claude Code also runs UserPromptSubmit when a background agent reports back. The user did not prompt.
    func testReportOfABackgroundAgentKeepsFinishedAgents() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.subagentStop, agent: "a")
        try send(.userPrompt, payload: ["prompt": "<task-notification>\n<task-id>a</task-id>\n</task-notification>"])
        XCTAssertEqual(rows, ["a ✓"])
    }

    func testReportOfABackgroundAgentKeepsTheTitleAndThePrompt() throws {
        try send(.userPrompt, payload: ["prompt": "fix the login bug"])
        try send(.userPrompt, payload: ["prompt": "<task-notification>\n<task-id>a</task-id>\n</task-notification>"])
        XCTAssertEqual(session?.title, "fix the login bug")
        XCTAssertEqual(session?.lastPromptSnippet, "fix the login bug")
        XCTAssertEqual(session?.currentState, .responding)
    }

    /// Compaction restarts the session in place while background agents keep working.
    func testCompactionKeepsAgentsAndOtherSessionStartsDropThem() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.sessionStart, payload: ["source": "compact"])
        XCTAssertEqual(rows, ["a"])

        try send(.sessionStart, payload: ["source": "resume"])
        XCTAssertEqual(rows, [])
    }

    // MARK: - Session lifetime

    func testAgentEventsKeepTheSessionFromBecomingStale() throws {
        let old = Date(timeIntervalSinceNow: -700)
        try send(.userPrompt, at: old)
        try send(.userPrompt, session: "silent", at: old)
        try send(.subagentStart, agent: "a", at: old)
        try send(.postToolUse, agent: "a", at: Date())

        let timer = CompletedDecayTimer(registry: registry)
        timer.start()
        let deadline = Date(timeIntervalSinceNow: 5)
        while registry.session("silent") != nil, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        timer.stop()

        XCTAssertNil(registry.session("silent"))
        XCTAssertNotNil(session)
    }

    /// An agent can spend minutes in one command, and its later events would not bring the bubble back.
    func testNewSessionInTheSameDirectoryKeepsASessionWithRunningAgents() throws {
        let quiet = Date(timeIntervalSinceNow: -120)
        for id in ["running", "finished"] {
            try send(.userPrompt, session: id, at: quiet)
            try send(.subagentStart, session: id, agent: "a", at: quiet)
        }
        try send(.subagentStop, session: "finished", agent: "a", at: quiet)

        try send(.sessionStart, session: "new", at: Date())

        XCTAssertNotNil(registry.session("running"))
        XCTAssertNil(registry.session("finished"))
    }

    // MARK: - Dismissal

    func testDismissedBubbleReturnsOnlyForMainAgentEventsAndRequests() throws {
        let input = InputCoordinator(registry: registry, permissionPrompter: prompter)
        let agentEvents: [EventKind] = [
            .subagentStart, .preToolUse, .postToolUse, .error, .askUser, .askUserResolved, .subagentStop,
        ]
        func dismissAndSendAgentEvents() throws {
            input.dismissSession("main")
            for kind in agentEvents {
                try send(kind, agent: "a")
                XCTAssertNil(session, "\(kind)")
            }
        }
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")

        try dismissAndSendAgentEvents()
        try send(.preToolUse)
        XCTAssertEqual(session?.currentState, .toolUse)

        try dismissAndSendAgentEvents()
        let permission = try askPermission(agent: "a")
        XCTAssertEqual(session?.currentState, .permissionPrompt)
        XCTAssertEqual(permission.outcome(), .waiting)

        try dismissAndSendAgentEvents()
        let question = try askQuestion(agent: "a")
        XCTAssertEqual(session?.currentState, .askUser)
        XCTAssertEqual(question.outcome(), .waiting)
    }

    // MARK: - Expanded state

    func testListStartsCollapsedAndKeepsTheUsersChoiceUntilTheSessionEnds() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.userPrompt, session: "other")
        XCTAssertEqual(registry.expandedSubagentLists, [])

        registry.toggleSubagentList(of: "main")
        XCTAssertEqual(registry.expandedSubagentLists, ["main"])

        let hook = try askPermission(agent: "a")
        prompter.resolve(sessionId: "main", requestId: "r1", decision: "allow")
        XCTAssertNotEqual(hook.outcome(), .waiting)
        InputCoordinator(registry: registry, permissionPrompter: prompter).dismissSession("main")
        try send(.userPrompt)
        XCTAssertEqual(registry.expandedSubagentLists, ["main"])

        try send(.sessionEnd)
        XCTAssertEqual(registry.expandedSubagentLists, [])
    }
}
