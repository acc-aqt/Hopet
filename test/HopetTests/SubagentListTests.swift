import XCTest
@testable import Hopet

/// Hook events go in through `EventRouter`; the subagents of a session come out. See DevDocs/architecture.md §7.4.
@MainActor
final class SubagentListTests: XCTestCase {
    private var registry: SessionRegistry!
    private var prompter: PermissionPrompter!
    private var router: EventRouter!
    private var clock: Date!

    override func setUp() async throws {
        registry = SessionRegistry()
        prompter = PermissionPrompter(registry: registry)
        router = EventRouter(registry: registry, permissionPrompter: prompter)
        clock = Date(timeIntervalSinceNow: -60)
    }

    override func tearDown() async throws {
        router = nil
        prompter = nil
        registry = nil
    }

    // MARK: - Helpers

    /// Events are one second apart unless `timestamp` says otherwise.
    private func send(
        _ kind: EventKind,
        _ sessionId: String = "main",
        agent: String? = nil,
        type: String = "Explore",
        at timestamp: Date? = nil,
        payload: [String: String] = [:],
        cwd: String = "/tmp/project"
    ) {
        clock = clock.addingTimeInterval(1)
        var payload = payload.mapValues { AnyCodable($0) }
        if let agent {
            payload["agent_id"] = AnyCodable(agent)
            payload["agent_type"] = AnyCodable(type)
        }
        router.handle(StateEvent(
            sessionId: sessionId,
            tool: .claudeCode,
            event: kind,
            timestamp: timestamp ?? clock,
            cwd: cwd,
            payload: payload,
            isSubagent: agent == nil ? nil : true
        ))
    }

    private func sendRequest(agent: String, toolName: String = "Bash") throws -> HookPeer {
        let peer = try HookPeer()
        router.handleRaw(try JSONSerialization.data(withJSONObject: [
            "schema": 1, "sessionId": "main", "tool": "claude-code", "event": "permission_ask",
            "timestamp": ISO8601DateFormatter().string(from: Date()), "requestId": "request-\(agent)",
            "isSubagent": true, "cwd": "/tmp/project",
            "payload": ["tool_name": toolName, "agent_id": agent, "agent_type": "Explore"],
        ] as [String: Any]), channel: peer.channel)
        return peer
    }

    private var session: Session? { registry.session("main") }

    /// The list as shown: agent ids top to bottom, finished ones marked.
    private var rows: [String] {
        (session?.listedSubagents ?? []).map { $0.isRunning ? $0.id : "\($0.id) ✓" }
    }

    // MARK: - Start and stop

    func testStartAddsRowAndStopMarksItFinished() {
        send(.userPrompt)
        send(.subagentStart, agent: "a", type: "Plan")
        XCTAssertEqual(rows, ["a"])
        XCTAssertEqual(session?.listedSubagents.first?.type, "Plan")
        XCTAssertEqual(session?.runningSubagentCount, 1)

        send(.subagentStop, agent: "a")
        XCTAssertEqual(rows, ["a ✓"])
        XCTAssertEqual(session?.runningSubagentCount, 0)
    }

    func testAnotherStartMarksAgentRunningAgainAndRestartsItsTime() {
        send(.userPrompt)
        send(.subagentStart, agent: "a")
        send(.subagentStop, agent: "a")
        send(.subagentStart, agent: "a")

        XCTAssertEqual(rows, ["a"])
        XCTAssertEqual(session?.listedSubagents.first?.elapsedDescription(now: clock.addingTimeInterval(5)), "5s")
    }

    func testStopForUnknownAgentIsIgnored() {
        send(.userPrompt)
        send(.subagentStop, agent: "internal", type: "")
        XCTAssertEqual(rows, [])
    }

    func testElapsedTimeRunsUntilTheAgentFinishes() {
        send(.userPrompt)
        send(.subagentStart, agent: "a")
        XCTAssertEqual(session?.listedSubagents.first?.elapsedDescription(now: clock.addingTimeInterval(7)), "7s")
        XCTAssertEqual(session?.listedSubagents.first?.elapsedDescription(now: clock.addingTimeInterval(125)), "2m")

        send(.subagentStop, agent: "a", at: clock.addingTimeInterval(12))
        XCTAssertEqual(session?.listedSubagents.first?.elapsedDescription(now: clock.addingTimeInterval(900)), "12s")
    }

    /// The hooks do not say who launched an agent, and teammates send the same events.
    func testAgentsOfAllKindsShareOneList() {
        send(.userPrompt)
        send(.subagentStart, agent: "a", type: "general-purpose")
        send(.subagentStart, agent: "nested", type: "Explore")
        send(.subagentStart, agent: "teammate", type: "implementer")
        XCTAssertEqual(rows, ["a", "nested", "teammate"])
    }

    func testRunningAgentsComeFirstWithTheOldestOnTop() {
        send(.userPrompt)
        let sameSecond = clock.addingTimeInterval(1)
        for id in ["d", "b", "c", "a"] { send(.subagentStart, agent: id, at: sameSecond) }
        send(.subagentStop, agent: "b")
        send(.subagentStop, agent: "d")
        XCTAssertEqual(rows, ["c", "a", "d ✓", "b ✓"])

        send(.subagentStart, agent: "d")
        XCTAssertEqual(rows, ["c", "a", "d", "b ✓"])
    }

    // MARK: - Tool events

    func testToolEventsOfAnUnlistedAgentAddItsRow() {
        send(.userPrompt)
        for kind in [EventKind.preToolUse, .postToolUse, .error] {
            send(kind, agent: kind.rawValue)
        }
        XCTAssertEqual(rows, ["pre_tool_use", "post_tool_use", "error"])
        XCTAssertEqual(session?.currentState, .responding)
    }

    /// Hook processes overlap, so the last tool events of an agent can arrive after its stop.
    func testOnlyANewToolCallAfterTheStopRevivesAnAgent() {
        send(.userPrompt)
        send(.subagentStart, agent: "a")
        send(.subagentStop, agent: "a")
        let stop = clock!

        send(.preToolUse, agent: "a", at: stop)
        send(.postToolUse, agent: "a", at: stop.addingTimeInterval(1))
        send(.error, agent: "a", at: stop.addingTimeInterval(1))
        XCTAssertEqual(rows, ["a ✓"])

        send(.preToolUse, agent: "a", at: stop.addingTimeInterval(1))
        XCTAssertEqual(rows, ["a"])
    }

    func testRequestShowsThatAnAgentIsRunning() throws {
        let hook = try sendRequest(agent: "a")
        XCTAssertEqual(hook.outcome(), .waiting)
        XCTAssertEqual(rows, ["a"])
    }

    // MARK: - Clearing

    func testNewPromptClearsFinishedAgentsAndKeepsRunningOnes() {
        send(.userPrompt)
        send(.subagentStart, agent: "a")
        send(.subagentStart, agent: "b")
        send(.subagentStop, agent: "a")
        send(.stop)
        XCTAssertEqual(rows, ["b", "a ✓"])

        send(.userPrompt, payload: ["prompt": "next"])
        XCTAssertEqual(rows, ["b"])
    }

    /// Claude Code also runs UserPromptSubmit when a background agent reports back. The user did not prompt.
    func testReportOfABackgroundAgentKeepsFinishedAgents() {
        send(.userPrompt)
        send(.subagentStart, agent: "a")
        send(.subagentStop, agent: "a")
        send(.userPrompt, payload: ["prompt": "<task-notification>\n<task-id>a</task-id>\n</task-notification>"])
        XCTAssertEqual(rows, ["a ✓"])
    }

    func testReportOfABackgroundAgentKeepsTheTitleAndThePrompt() {
        send(.userPrompt, payload: ["prompt": "fix the login bug"])
        send(.userPrompt, payload: ["prompt": "<task-notification>\n<task-id>a</task-id>\n</task-notification>"])
        XCTAssertEqual(session?.title, "fix the login bug")
        XCTAssertEqual(session?.lastPromptSnippet, "fix the login bug")
        XCTAssertEqual(session?.currentState, .responding)
    }

    /// Compaction restarts the session in place while background agents keep working.
    func testCompactionKeepsAgentsAndOtherSessionStartsDropThem() {
        send(.userPrompt)
        send(.subagentStart, agent: "a")
        send(.sessionStart, payload: ["source": "compact"])
        XCTAssertEqual(rows, ["a"])

        send(.sessionStart, payload: ["source": "resume"])
        XCTAssertEqual(rows, [])
    }

    // MARK: - Session lifetime

    func testAgentEventsKeepTheSessionFromBecomingStale() {
        let old = Date(timeIntervalSinceNow: -700)
        send(.userPrompt, at: old)
        send(.userPrompt, "silent", at: old)
        send(.subagentStart, agent: "a", at: old)
        send(.postToolUse, agent: "a", at: Date())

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
    func testNewSessionInTheSameDirectoryKeepsASessionWithRunningAgents() {
        let quiet = Date(timeIntervalSinceNow: -120)
        for id in ["running", "finished"] {
            send(.userPrompt, id, at: quiet)
            send(.subagentStart, id, agent: "a", at: quiet)
        }
        send(.subagentStop, "finished", agent: "a", at: quiet)

        send(.sessionStart, "new", at: Date())

        XCTAssertNotNil(registry.session("running"))
        XCTAssertNil(registry.session("finished"))
    }

    // MARK: - Dismissal

    func testDismissedBubbleReturnsOnlyForMainAgentEventsAndRequests() throws {
        let input = InputCoordinator(registry: registry, permissionPrompter: prompter)
        let agentEvents: [EventKind] = [
            .subagentStart, .preToolUse, .postToolUse, .error, .askUser, .askUserResolved, .subagentStop,
        ]
        func dismissAndSendAgentEvents() {
            input.dismissSession("main")
            for kind in agentEvents {
                send(kind, agent: "a")
                XCTAssertNil(session, "\(kind)")
            }
        }
        send(.userPrompt)
        send(.subagentStart, agent: "a")

        dismissAndSendAgentEvents()
        send(.preToolUse)
        XCTAssertEqual(session?.currentState, .toolUse)

        dismissAndSendAgentEvents()
        let permission = try sendRequest(agent: "a")
        XCTAssertEqual(session?.currentState, .permissionPrompt)
        XCTAssertEqual(permission.outcome(), .waiting)

        dismissAndSendAgentEvents()
        let question = try sendRequest(agent: "a", toolName: "AskUserQuestion")
        XCTAssertEqual(session?.currentState, .askUser)
        XCTAssertEqual(question.outcome(), .waiting)
    }

    // MARK: - Expanded state

    func testListStartsCollapsedAndKeepsTheUsersChoiceUntilTheSessionEnds() throws {
        send(.userPrompt)
        send(.subagentStart, agent: "a")
        send(.userPrompt, "other")
        XCTAssertEqual(registry.expandedSubagentLists, [])

        registry.toggleSubagentList(of: "main")
        XCTAssertEqual(registry.expandedSubagentLists, ["main"])

        let hook = try sendRequest(agent: "a")
        prompter.resolve(sessionId: "main", requestId: "request-a", decision: "allow")
        XCTAssertNotEqual(hook.outcome(), .waiting)
        InputCoordinator(registry: registry, permissionPrompter: prompter).dismissSession("main")
        send(.userPrompt)
        XCTAssertEqual(registry.expandedSubagentLists, ["main"])

        send(.sessionEnd)
        XCTAssertEqual(registry.expandedSubagentLists, [])
    }
}
