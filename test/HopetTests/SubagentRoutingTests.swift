import XCTest
@testable import Hopet

/// Hook frames go in through `EventRouter.handleRaw(_:channel:)`; session state, pet state and
/// the bytes `hopet-emit` receives come out. See DevDocs/architecture.md §7.4.
@MainActor
final class SubagentRoutingTests: HookEventTestCase {
    /// Held only to keep its subscription to `registry.mutations` alive.
    private var aggregator: PetAggregator!

    override func setUp() async throws {
        try await super.setUp()
        aggregator = PetAggregator(registry: registry)
    }

    override func tearDown() async throws {
        aggregator = nil
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func state(_ sessionId: String = "main") -> PetState? {
        registry.session(sessionId)?.currentState
    }

    /// PetAggregator recomputes on `RunLoop.main`; let it catch up before reading the pet.
    private func petState() -> PetState {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        return registry.pet.aggregatedState
    }

    // MARK: - Requests on the parent session

    func testSubagentPermissionRequestPutsParentIntoPermissionPrompt() throws {
        try send(.userPrompt)

        let hook = try askPermission(agent: "agent-1")

        XCTAssertEqual(state(), .permissionPrompt)
        XCTAssertEqual(petState(), .permissionPrompt)
        XCTAssertEqual(registry.session("main")?.pendingPermission?.requestId, "r1")
        XCTAssertEqual(hook.outcome(), .waiting)
    }

    func testSubagentQuestionPutsParentIntoAskUser() throws {
        try send(.userPrompt)

        let hook = try askQuestion(agent: "agent-1")

        XCTAssertEqual(state(), .askUser)
        XCTAssertEqual(petState(), .askUser)
        XCTAssertEqual(registry.session("main")?.pendingAskUser?.questions.map(\.question), ["r1?"])
        XCTAssertEqual(hook.outcome(), .waiting)
    }

    /// A background agent can ask while its parent's turn is already over.
    func testSubagentRequestPutsParentIntoWaitingStateAfterItsTurnEnded() throws {
        for turnEnd in [EventKind.stop, .stopFailure] {
            let permissionSession = "permission-\(turnEnd.rawValue)"
            try send(.userPrompt, session: permissionSession)
            try send(turnEnd, session: permissionSession)
            let permission = try askPermission(permissionSession, session: permissionSession, agent: "agent-1")
            XCTAssertEqual(state(permissionSession), .permissionPrompt)
            XCTAssertEqual(permission.outcome(), .waiting)

            let questionSession = "question-\(turnEnd.rawValue)"
            try send(.userPrompt, session: questionSession)
            try send(turnEnd, session: questionSession)
            let question = try askQuestion(questionSession, session: questionSession, agent: "agent-1")
            XCTAssertEqual(state(questionSession), .askUser)
            XCTAssertEqual(question.outcome(), .waiting)
        }
    }

    /// An agent can run in its own worktree; the bubble keeps showing the project of the session.
    func testSubagentRequestKeepsDirectoryOfParent() throws {
        try send(.userPrompt)
        let hook = try send(.permissionAsk, agent: "agent-1", requestId: "r1",
                            payload: ["tool_name": "Bash"], cwd: "/tmp/worktree")

        XCTAssertEqual(hook.outcome(), .waiting)
        XCTAssertEqual(registry.session("main")?.cwd, "/tmp/project")
    }

    // MARK: - Requests without a known main session

    func testSubagentRequestForUnknownSessionGetsVisibleBubble() throws {
        let permission = try askPermission("r1", session: "unknown-1", agent: "agent-1")
        XCTAssertEqual(state("unknown-1"), .permissionPrompt)
        XCTAssertEqual(registry.session("unknown-1")?.pendingPermission?.requestId, "r1")
        XCTAssertEqual(permission.outcome(), .waiting)

        let question = try askQuestion("r2", session: "unknown-2", agent: "agent-1")
        XCTAssertEqual(state("unknown-2"), .askUser)
        XCTAssertEqual(registry.session("unknown-2")?.pendingAskUser?.requestId, "r2")
        XCTAssertEqual(question.outcome(), .waiting)
    }

    func testRequestWithoutSessionIdIsHandedBackAtOnce() throws {
        for agentId in [nil, "agent-1"] {
            XCTAssertEqual(try askPermission(session: "anon-1234", agent: agentId).outcome(), .handedBack)
            XCTAssertEqual(try askQuestion(session: "anon-1234", agent: agentId).outcome(), .handedBack)
        }
        XCTAssertTrue(registry.activeSessions.isEmpty)
    }

    // MARK: - Other events

    func testOtherSubagentEventsCreateNoSession() throws {
        for kind in [EventKind.sessionStart, .userPrompt, .preToolUse, .postToolUse, .askUser, .stop] {
            XCTAssertEqual(try send(kind, agent: "agent-1").outcome(), .handedBack, "\(kind)")
            XCTAssertTrue(registry.activeSessions.isEmpty, "\(kind)")
        }
    }

    func testOtherSubagentEventsLeaveParentAlone() throws {
        try send(.userPrompt)
        for kind in [EventKind.preToolUse, .askUser, .stop, .stopFailure, .sessionEnd] {
            try send(kind, agent: "agent-1")
            XCTAssertEqual(state(), .responding, "\(kind)")
        }

        let hook = try askPermission()
        try send(.postToolUse, agent: "agent-1")
        XCTAssertEqual(state(), .permissionPrompt)
        XCTAssertEqual(hook.outcome(), .waiting)
    }

    func testAgentTypeWithoutAgentIdIsAMainSessionEvent() throws {
        try send(.sessionStart, payload: ["agent_type": "security-reviewer"])
        XCTAssertEqual(state(), .idle)
        try send(.preToolUse, payload: ["agent_type": "security-reviewer"])
        XCTAssertEqual(state(), .toolUse)
    }

    /// Only the agent id marks a subagent, so a shared transcript does not hide a session.
    func testSecondSessionOnSameTranscriptIsAMainSession() throws {
        try send(.userPrompt, session: "first", payload: ["transcript_path": "/tmp/t.jsonl"])
        try send(.userPrompt, session: "second", payload: ["transcript_path": "/tmp/t.jsonl"])
        XCTAssertEqual(state("first"), .responding)
        XCTAssertEqual(state("second"), .responding)
    }

    // MARK: - Replies and disconnects

    func testAllowAndDenyReplies() throws {
        for agentId in [nil, "agent-1"] {
            let allowed = try askPermission("r1", agent: agentId)
            prompter.resolve(sessionId: "main", requestId: "r1", decision: "allow")
            XCTAssertEqual(allowed.outcome(), .replied(#"{"decision":"allow","requestId":"r1","schema":1}"#))
            XCTAssertEqual(state(), .responding)

            let denied = try askPermission("r2", agent: agentId)
            prompter.resolve(sessionId: "main", requestId: "r2", decision: "deny", reason: "Not now")
            XCTAssertEqual(
                denied.outcome(),
                .replied(#"{"decision":"deny","reason":"Not now","requestId":"r2","schema":1}"#)
            )
        }
    }

    func testAnswerReplyKeepsOriginalInput() throws {
        try send(.userPrompt)
        let hook = try askQuestion(agent: "agent-1")

        prompter.resolveAskUser(sessionId: "main", requestId: "r1", answers: ["r1?": "The first"])

        XCTAssertEqual(hook.outcome(), .replied(
            #"{"decision":"allow","requestId":"r1","schema":1,"#
                + #""updatedInput":{"answers":{"r1?":"The first"},"questions":[{"question":"r1?"}]}}"#
        ))
        XCTAssertEqual(state(), .responding)
    }

    func testDisconnectRemovesCard() async throws {
        try send(.userPrompt, session: "s1")
        try send(.userPrompt, session: "s2")
        let permission = try askPermission("r1", session: "s1", agent: "agent-1")
        let question = try askQuestion("r2", session: "s2", agent: "agent-1")

        permission.disconnect()
        question.disconnect()
        let deadline = Date(timeIntervalSinceNow: 5)
        while state("s1") != .responding || state("s2") != .responding, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(state("s1"), .responding)
        XCTAssertNil(registry.session("s1")?.pendingPermission)
        XCTAssertEqual(state("s2"), .responding)
        XCTAssertNil(registry.session("s2")?.pendingAskUser)
    }
}
