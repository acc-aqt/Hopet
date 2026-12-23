import XCTest
@testable import Hopet

/// Hook frames go in through `EventRouter.handleRaw(_:channel:)`; session state, pet state and
/// the bytes `hopet-emit` receives come out. See DevDocs/architecture.md §7.4.
@MainActor
final class SubagentRoutingTests: XCTestCase {
    private var registry: SessionRegistry!
    private var prompter: PermissionPrompter!
    /// Held only to keep its subscription to `registry.mutations` alive.
    private var aggregator: PetAggregator!
    private var router: EventRouter!

    override func setUp() async throws {
        registry = SessionRegistry()
        prompter = PermissionPrompter(registry: registry)
        aggregator = PetAggregator(registry: registry)
        router = EventRouter(registry: registry, permissionPrompter: prompter)
    }

    override func tearDown() async throws {
        router = nil
        aggregator = nil
        prompter = nil
        registry = nil
    }

    // MARK: - Helpers

    /// Sends one frame as `hopet-emit` builds it and returns the waiting end of its connection.
    @discardableResult
    private func send(
        _ kind: EventKind,
        _ sessionId: String = "main",
        agentId: String? = nil,
        requestId: String? = nil,
        payload: [String: Any] = [:],
        cwd: String = "/tmp/project"
    ) throws -> HookPeer {
        var payload = payload
        var envelope: [String: Any] = [
            "schema": 1,
            "sessionId": sessionId,
            "tool": "claude-code",
            "event": kind.rawValue,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "cwd": cwd,
        ]
        if let agentId {
            envelope["isSubagent"] = true
            payload["agent_id"] = agentId
            payload["agent_type"] = "Explore"
        }
        envelope["requestId"] = requestId
        envelope["payload"] = payload
        let peer = try HookPeer()
        router.handleRaw(try JSONSerialization.data(withJSONObject: envelope), channel: peer.channel)
        return peer
    }

    private func sendPermission(
        _ sessionId: String = "main", agentId: String? = "agent-1", requestId: String = "r1"
    ) throws -> HookPeer {
        try send(.permissionAsk, sessionId, agentId: agentId, requestId: requestId,
                 payload: ["tool_name": "Bash", "tool_input": ["command": "ls"]])
    }

    private func sendQuestion(
        _ sessionId: String = "main", agentId: String? = "agent-1", requestId: String = "r1"
    ) throws -> HookPeer {
        try send(.permissionAsk, sessionId, agentId: agentId, requestId: requestId,
                 payload: ["tool_name": "AskUserQuestion", "tool_input": ["questions": [["question": "Which one?"]]]])
    }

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

        let hook = try sendPermission()

        XCTAssertEqual(state(), .permissionPrompt)
        XCTAssertEqual(petState(), .permissionPrompt)
        XCTAssertEqual(registry.session("main")?.pendingPermission?.requestId, "r1")
        XCTAssertEqual(hook.outcome(), .waiting)
    }

    func testSubagentQuestionPutsParentIntoAskUser() throws {
        try send(.userPrompt)

        let hook = try sendQuestion()

        XCTAssertEqual(state(), .askUser)
        XCTAssertEqual(petState(), .askUser)
        XCTAssertEqual(registry.session("main")?.pendingAskUser?.questions.map(\.question), ["Which one?"])
        XCTAssertEqual(hook.outcome(), .waiting)
    }

    /// A background agent can ask while its parent's turn is already over.
    func testSubagentRequestPutsParentIntoWaitingStateAfterItsTurnEnded() throws {
        for turnEnd in [EventKind.stop, .stopFailure] {
            let permissionSession = "permission-\(turnEnd.rawValue)"
            try send(.userPrompt, permissionSession)
            try send(turnEnd, permissionSession)
            let permission = try sendPermission(permissionSession, requestId: permissionSession)
            XCTAssertEqual(state(permissionSession), .permissionPrompt)
            XCTAssertEqual(permission.outcome(), .waiting)

            let questionSession = "question-\(turnEnd.rawValue)"
            try send(.userPrompt, questionSession)
            try send(turnEnd, questionSession)
            let question = try sendQuestion(questionSession, requestId: questionSession)
            XCTAssertEqual(state(questionSession), .askUser)
            XCTAssertEqual(question.outcome(), .waiting)
        }
    }

    /// An agent can run in its own worktree; the bubble keeps showing the project of the session.
    func testSubagentRequestKeepsDirectoryOfParent() throws {
        try send(.userPrompt)
        let hook = try send(.permissionAsk, agentId: "agent-1", requestId: "r1",
                            payload: ["tool_name": "Bash"], cwd: "/tmp/worktree")

        XCTAssertEqual(hook.outcome(), .waiting)
        XCTAssertEqual(registry.session("main")?.cwd, "/tmp/project")
    }

    // MARK: - Requests without a known main session

    func testSubagentRequestForUnknownSessionGetsVisibleBubble() throws {
        let permission = try sendPermission("unknown-1", requestId: "r1")
        XCTAssertEqual(state("unknown-1"), .permissionPrompt)
        XCTAssertEqual(registry.session("unknown-1")?.pendingPermission?.requestId, "r1")
        XCTAssertEqual(permission.outcome(), .waiting)

        let question = try sendQuestion("unknown-2", requestId: "r2")
        XCTAssertEqual(state("unknown-2"), .askUser)
        XCTAssertEqual(registry.session("unknown-2")?.pendingAskUser?.requestId, "r2")
        XCTAssertEqual(question.outcome(), .waiting)
    }

    func testRequestWithoutSessionIdIsHandedBackAtOnce() throws {
        for agentId in [nil, "agent-1"] {
            XCTAssertEqual(try sendPermission("anon-1234", agentId: agentId).outcome(), .handedBack)
            XCTAssertEqual(try sendQuestion("anon-1234", agentId: agentId).outcome(), .handedBack)
        }
        XCTAssertTrue(registry.activeSessions.isEmpty)
    }

    // MARK: - Other events

    func testOtherSubagentEventsCreateNoSession() throws {
        for kind in [EventKind.sessionStart, .userPrompt, .preToolUse, .postToolUse, .askUser, .stop] {
            XCTAssertEqual(try send(kind, agentId: "agent-1").outcome(), .handedBack, "\(kind)")
            XCTAssertTrue(registry.activeSessions.isEmpty, "\(kind)")
        }
    }

    func testOtherSubagentEventsLeaveParentAlone() throws {
        try send(.userPrompt)
        for kind in [EventKind.preToolUse, .askUser, .stop, .stopFailure, .sessionEnd] {
            try send(kind, agentId: "agent-1")
            XCTAssertEqual(state(), .responding, "\(kind)")
        }

        let hook = try sendPermission(agentId: nil)
        try send(.postToolUse, agentId: "agent-1")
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
        try send(.userPrompt, "first", payload: ["transcript_path": "/tmp/t.jsonl"])
        try send(.userPrompt, "second", payload: ["transcript_path": "/tmp/t.jsonl"])
        XCTAssertEqual(state("first"), .responding)
        XCTAssertEqual(state("second"), .responding)
    }

    // MARK: - Replies and disconnects

    func testAllowAndDenyReplies() throws {
        for agentId in [nil, "agent-1"] {
            let allowed = try sendPermission(agentId: agentId, requestId: "r1")
            prompter.resolve(sessionId: "main", requestId: "r1", decision: "allow")
            XCTAssertEqual(allowed.outcome(), .replied(#"{"decision":"allow","requestId":"r1","schema":1}"#))
            XCTAssertEqual(state(), .responding)

            let denied = try sendPermission(agentId: agentId, requestId: "r2")
            prompter.resolve(sessionId: "main", requestId: "r2", decision: "deny", reason: "Not now")
            XCTAssertEqual(
                denied.outcome(),
                .replied(#"{"decision":"deny","reason":"Not now","requestId":"r2","schema":1}"#)
            )
        }
    }

    func testAnswerReplyKeepsOriginalInput() throws {
        try send(.userPrompt)
        let hook = try sendQuestion()

        prompter.resolveAskUser(sessionId: "main", requestId: "r1", answers: ["Which one?": "The first"])

        XCTAssertEqual(hook.outcome(), .replied(
            #"{"decision":"allow","requestId":"r1","schema":1,"#
                + #""updatedInput":{"answers":{"Which one?":"The first"},"questions":[{"question":"Which one?"}]}}"#
        ))
        XCTAssertEqual(state(), .responding)
    }

    func testDisconnectRemovesCard() async throws {
        try send(.userPrompt, "s1")
        try send(.userPrompt, "s2")
        let permission = try sendPermission("s1", requestId: "r1")
        let question = try sendQuestion("s2", requestId: "r2")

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
