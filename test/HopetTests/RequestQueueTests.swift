import XCTest
@testable import Hopet

/// Several agents of one session ask at once. Hook frames go in through `EventRouter.handleRaw(_:channel:)`;
/// the shown request, session state and reply bytes come out. See DevDocs/architecture.md §7.2.
@MainActor
final class RequestQueueTests: XCTestCase {
    private var registry: SessionRegistry!
    private var prompter: PermissionPrompter!
    private var router: EventRouter!

    override func setUp() async throws {
        registry = SessionRegistry()
        prompter = PermissionPrompter(registry: registry)
        router = EventRouter(registry: registry, permissionPrompter: prompter)
    }

    override func tearDown() async throws {
        router = nil
        prompter = nil
        registry = nil
    }

    // MARK: - Helpers

    @discardableResult
    private func send(
        _ kind: EventKind,
        session: String = "main",
        at timestamp: Date = Date(),
        agent: String? = nil,
        agentType: String? = "Explore",
        requestId: String? = nil,
        payload: [String: Any] = [:]
    ) throws -> HookPeer {
        var payload = payload
        var envelope: [String: Any] = [
            "schema": 1,
            "sessionId": session,
            "tool": "claude-code",
            "event": kind.rawValue,
            "timestamp": ISO8601DateFormatter().string(from: timestamp),
            "cwd": "/tmp/project",
        ]
        if let agent {
            envelope["isSubagent"] = true
            payload["agent_id"] = agent
            payload["agent_type"] = agentType
        }
        envelope["requestId"] = requestId
        envelope["payload"] = payload
        let peer = try HookPeer()
        router.handleRaw(try JSONSerialization.data(withJSONObject: envelope), channel: peer.channel)
        return peer
    }

    private func askPermission(_ requestId: String, agent: String? = nil) throws -> HookPeer {
        try send(.permissionAsk, agent: agent, requestId: requestId,
                 payload: ["tool_name": "Bash", "tool_input": ["command": "ls"]])
    }

    private func askPlanApproval(_ requestId: String, agent: String? = nil) throws -> HookPeer {
        try send(.permissionAsk, agent: agent, requestId: requestId,
                 payload: ["tool_name": "ExitPlanMode", "tool_input": ["plan": "Do it"]])
    }

    private func askQuestion(_ requestId: String, agent: String? = nil) throws -> HookPeer {
        try send(.permissionAsk, agent: agent, requestId: requestId,
                 payload: ["tool_name": "AskUserQuestion", "tool_input": ["questions": [["question": "\(requestId)?"]]]])
    }

    private func decide(_ requestId: String, _ decision: String = "allow") {
        prompter.resolve(sessionId: "main", requestId: requestId, decision: decision)
    }

    private var session: Session? { registry.session("main") }
    private var state: PetState? { session?.currentState }
    private var shownRequest: String? {
        session?.pendingPermission?.requestId ?? session?.pendingAskUser?.requestId
    }

    // MARK: - Order and replies

    func testRequestsAreShownOldestFirstAndAnsweredSeparately() throws {
        try send(.userPrompt)
        let first = try askPermission("r1", agent: "a")
        let second = try askPermission("r2", agent: "b")
        let third = try askPermission("r3")

        XCTAssertEqual(shownRequest, "r1")
        decide("r1")
        XCTAssertEqual(first.outcome(), .replied(#"{"decision":"allow","requestId":"r1","schema":1}"#))
        XCTAssertEqual(second.outcome(), .waiting)

        XCTAssertEqual(shownRequest, "r2")
        decide("r2", "deny")
        XCTAssertEqual(second.outcome(), .replied(#"{"decision":"deny","requestId":"r2","schema":1}"#))
        XCTAssertEqual(third.outcome(), .waiting)

        XCTAssertEqual(shownRequest, "r3")
        decide("r3")
        XCTAssertEqual(third.outcome(), .replied(#"{"decision":"allow","requestId":"r3","schema":1}"#))
        XCTAssertNil(shownRequest)
        XCTAssertEqual(state, .responding)
    }

    func testMixedRequestsShowTheirOwnCardAndWaitingState() throws {
        try send(.userPrompt)
        let question = try askQuestion("q1", agent: "a")
        let permission = try askPermission("r1")
        let plan = try askPlanApproval("p1")
        let lastQuestion = try askQuestion("q2", agent: "b")

        XCTAssertEqual(session?.pendingKind, .askUser)
        XCTAssertEqual(state, .askUser)
        prompter.resolveAskUser(sessionId: "main", requestId: "q1", answers: ["q1?": "Yes"])
        XCTAssertEqual(question.outcome(), .replied(
            #"{"decision":"allow","requestId":"q1","schema":1,"#
                + #""updatedInput":{"answers":{"q1?":"Yes"},"questions":[{"question":"q1?"}]}}"#
        ))

        XCTAssertEqual(session?.pendingKind, .permission)
        XCTAssertEqual(state, .permissionPrompt)
        decide("r1", "ask")
        XCTAssertEqual(permission.outcome(), .replied(#"{"decision":"ask","requestId":"r1","schema":1}"#))

        XCTAssertEqual(session?.pendingKind, .planApproval)
        XCTAssertEqual(state, .permissionPrompt)
        decide("p1")
        XCTAssertEqual(plan.outcome(), .replied(#"{"decision":"allow","requestId":"p1","schema":1}"#))

        XCTAssertEqual(session?.pendingAskUser?.questions.map(\.question), ["q2?"])
        XCTAssertEqual(state, .askUser)
        prompter.resolveAskUser(sessionId: "main", requestId: "q2", answers: [:], cancel: true)
        XCTAssertEqual(lastQuestion.outcome(), .replied(#"{"decision":"ask","requestId":"q2","schema":1}"#))
        XCTAssertEqual(state, .responding)
    }

    func testBubbleAndNotchShowTheSameRequest() throws {
        let aggregator = PetAggregator(registry: registry)
        try send(.userPrompt)
        try withExtendedLifetime([askQuestion("q1", agent: "a"), askPermission("r1")]) {
            aggregator.recompute()
            guard case let .askUser(_, question) = currentExpandReason(registry: registry) else {
                return XCTFail("the notch shows no question")
            }
            XCTAssertEqual(question, session?.pendingAskUser)

            prompter.resolveAskUser(sessionId: "main", requestId: "q1", answers: [:], cancel: true)
            aggregator.recompute()
            guard case let .permission(_, permission) = currentExpandReason(registry: registry) else {
                return XCTFail("the notch shows no permission request")
            }
            XCTAssertEqual(permission, session?.pendingPermission)
        }
    }

    // MARK: - Caption

    func testCaptionShowsPositionOnlyWhileSeveralRequestsWait() throws {
        try send(.userPrompt)
        let hooks = try [askPermission("r1"), askPermission("r2", agent: "a"), askQuestion("q3", agent: "b")]
        try withExtendedLifetime(hooks) {
            XCTAssertEqual(session?.requestCaption, "1 of 3")
            decide("r1")
            XCTAssertEqual(session?.requestCaption, "1 of 2 · from Explore")
            decide("r2")
            XCTAssertEqual(session?.requestCaption, "from Explore")
            prompter.resolveAskUser(sessionId: "main", requestId: "q3", answers: [:], cancel: true)
            XCTAssertNil(session?.requestCaption)
        }
    }

    func testCaptionNamesOnlySubagents() throws {
        try withExtendedLifetime(send(.permissionAsk, requestId: "r1",
                                      payload: ["tool_name": "Bash", "agent_type": "security-reviewer"])) {
            XCTAssertNil(session?.requestCaption)
            decide("r1")
        }
        try withExtendedLifetime(send(.permissionAsk, agent: "a", agentType: nil, requestId: "r2",
                                      payload: ["tool_name": "Bash"])) {
            XCTAssertEqual(session?.requestCaption, "from a subagent")
        }
    }

    // MARK: - Settled elsewhere

    func testToolEventsReleaseOnlyRequestsOfTheirAgent() throws {
        for kind in [EventKind.postToolUse, .error, .askUserResolved] {
            try send(.userPrompt)
            let main = try askPermission("r1")
            let agentA = try askPermission("r2", agent: "a")
            let agentB = try askQuestion("q3", agent: "b")

            try send(kind, agent: "a")
            XCTAssertEqual(agentA.outcome(), .handedBack, "\(kind)")
            XCTAssertEqual(main.outcome(), .waiting, "\(kind)")
            XCTAssertEqual(agentB.outcome(), .waiting, "\(kind)")
            XCTAssertEqual(shownRequest, "r1", "\(kind)")

            try send(kind)
            XCTAssertEqual(main.outcome(), .handedBack, "\(kind)")
            XCTAssertEqual(agentB.outcome(), .waiting, "\(kind)")
            XCTAssertEqual(shownRequest, "q3", "\(kind)")
            XCTAssertEqual(state, .askUser, "\(kind)")

            try send(kind, agent: "b")
            XCTAssertEqual(agentB.outcome(), .handedBack, "\(kind)")
            XCTAssertNil(shownRequest, "\(kind)")
            XCTAssertEqual(state, .responding, "\(kind)")
        }
    }

    func testStopOfASubagentReleasesOnlyItsOwnRequests() throws {
        try send(.userPrompt)
        let main = try askPermission("r1")
        let stopped = try [askPermission("r2", agent: "a"), askQuestion("q3", agent: "a")]
        let other = try askQuestion("q4", agent: "b")

        try send(.subagentStop, agent: "a")
        XCTAssertEqual(stopped.map { $0.outcome() }, [.handedBack, .handedBack])
        XCTAssertEqual(main.outcome(), .waiting)
        XCTAssertEqual(other.outcome(), .waiting)
        XCTAssertEqual(session?.pendingRequests.map(\.requestId), ["r1", "q4"])
    }

    func testEndOfMainTurnReleasesOnlyRequestsOfTheMainAgent() throws {
        try send(.userPrompt)
        let permission = try askPermission("r1")
        let agent = try askQuestion("q2", agent: "a")
        let plan = try askPlanApproval("p3")

        try send(.stop)
        XCTAssertEqual(permission.outcome(), .handedBack)
        XCTAssertEqual(plan.outcome(), .handedBack)
        XCTAssertEqual(agent.outcome(), .waiting)
        XCTAssertEqual(shownRequest, "q2")
        XCTAssertEqual(state, .askUser)

        prompter.resolveAskUser(sessionId: "main", requestId: "q2", answers: ["q2?": "Yes"])
        XCTAssertEqual(agent.outcome(), .replied(
            #"{"decision":"allow","requestId":"q2","schema":1,"#
                + #""updatedInput":{"answers":{"q2?":"Yes"},"questions":[{"question":"q2?"}]}}"#
        ))
        XCTAssertEqual(state, .toolUse, "the agent goes on")
    }

    func testEndOfMainTurnStillCelebratesAfterReleasingItsRequests() throws {
        try send(.userPrompt)
        let hook = try askPermission("r1")
        try send(.stop)
        XCTAssertEqual(hook.outcome(), .handedBack)
        XCTAssertEqual(state, .completed)
    }

    /// An interrupted turn sends no Stop, so the next prompt is the first sign that it is over.
    func testNewPromptReleasesLeftoverRequestsOfTheMainAgent() throws {
        try send(.userPrompt)
        let main = try askPermission("r1")
        let agent = try askPermission("r2", agent: "a")
        try send(.userPrompt)
        XCTAssertEqual(main.outcome(), .handedBack)
        XCTAssertEqual(agent.outcome(), .waiting)
        XCTAssertEqual(shownRequest, "r2")
        decide("r2")
        XCTAssertEqual(state, .responding)
    }

    /// Claude sends PreToolUse for the next parallel tool call while the request is still open.
    func testStartOfAToolReleasesNothing() throws {
        try send(.userPrompt)
        let main = try askPermission("r1")
        let agent = try askPermission("r2", agent: "a")
        try send(.preToolUse)
        try send(.preToolUse, agent: "a")
        XCTAssertEqual(main.outcome(), .waiting)
        XCTAssertEqual(agent.outcome(), .waiting)
        XCTAssertEqual(state, .permissionPrompt)
    }

    func testDisconnectRemovesOnlyItsOwnRequest() async throws {
        try send(.userPrompt)
        let first = try askPermission("r1", agent: "a")
        let second = try askPermission("r2", agent: "a")
        let third = try askQuestion("q3", agent: "b")

        second.disconnect()
        try await waitUntil { self.session?.pendingRequests.map(\.requestId) == ["r1", "q3"] }
        XCTAssertEqual(shownRequest, "r1")
        XCTAssertEqual(state, .permissionPrompt)

        first.disconnect()
        try await waitUntil { self.session?.pendingRequests.map(\.requestId) == ["q3"] }
        XCTAssertEqual(state, .askUser)
        XCTAssertEqual(third.outcome(), .waiting)
    }

    // MARK: - Session removal

    func testEveryRemovalOfASessionHandsBackAllItsRequests() throws {
        let dismissal = InputCoordinator(registry: registry, permissionPrompter: prompter)
        let removals: [(String, () throws -> Void)] = [
            ("session end", { try self.send(.sessionEnd) }),
            ("bubble dismissal", { dismissal.dismissSession("main") }),
            ("session list, stale cleanup", { self.registry.remove("main") }),
        ]
        for (name, removeSession) in removals {
            try send(.userPrompt)
            let hooks = try [askPermission("r1"), askQuestion("q2", agent: "a"), askPlanApproval("p3", agent: "b")]
            try removeSession()
            XCTAssertNil(session, name)
            XCTAssertEqual(hooks.map { $0.outcome() }, [.handedBack, .handedBack, .handedBack], name)
        }
    }

    func testRemovalLeavesRequestsOfOtherSessionsOpen() throws {
        try send(.userPrompt)
        let hook = try askPermission("r1")
        registry.upsert(Session(id: "other", tool: .claudeCode, cwd: "/tmp/other"))
        registry.remove("other")
        XCTAssertEqual(hook.outcome(), .waiting)
        XCTAssertEqual(shownRequest, "r1")
    }

    /// Claude Code sends SessionStart again for a session that is resumed or compacted.
    func testRestartedSessionHandsBackRequestsOfItsPredecessor() throws {
        try send(.userPrompt)
        let hooks = try [askPermission("r1"), askQuestion("q2", agent: "a")]
        try send(.sessionStart)
        XCTAssertEqual(hooks.map { $0.outcome() }, [.handedBack, .handedBack])
        XCTAssertNil(shownRequest)
        XCTAssertEqual(state, .idle)
    }

    // MARK: - Dead session cleanup

    func testStaleCleanupSkipsSessionsWithAnOpenRequest() async throws {
        let longAgo = Date(timeIntervalSinceNow: -700)
        try send(.userPrompt)
        let hook = try askPermission("r1")
        try send(.preToolUse, at: longAgo)
        try send(.userPrompt, session: "stale", at: longAgo)

        let timer = CompletedDecayTimer(registry: registry)
        timer.start()
        defer { timer.stop() }
        try await waitUntil { self.registry.session("stale") == nil }
        XCTAssertEqual(hook.outcome(), .waiting)
        XCTAssertEqual(shownRequest, "r1")

        // The answer is activity: Claude goes on, so the session must not vanish at the next scan.
        decide("r1")
        try send(.userPrompt, session: "stale", at: longAgo)
        try await waitUntil { self.registry.session("stale") == nil }
        XCTAssertEqual(state, .toolUse)
    }

    func testNewSessionInTheSameDirectoryKeepsSiblingsWithAnOpenRequest() throws {
        let longAgo = Date(timeIntervalSinceNow: -100)
        try send(.userPrompt)
        let hook = try askPermission("r1")
        try send(.preToolUse, at: longAgo)
        try send(.userPrompt, session: "stale", at: longAgo)

        try send(.sessionStart, session: "new")
        XCTAssertNil(registry.session("stale"))
        XCTAssertEqual(hook.outcome(), .waiting)
        XCTAssertEqual(shownRequest, "r1")
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition())
    }

    // MARK: - Session state behind the queue

    func testMainAgentEventsDoNotEndTheWaitingState() throws {
        try send(.userPrompt)
        let hook = try askPermission("r1", agent: "a")

        for kind in [EventKind.preToolUse, .postToolUse, .userPrompt, .preToolUse] {
            try send(kind)
            XCTAssertEqual(state, .permissionPrompt, "\(kind)")
        }
        XCTAssertEqual(hook.outcome(), .waiting)

        decide("r1")
        XCTAssertEqual(state, .toolUse)
    }

    /// The subagent that asked goes on after the answer, so the session is busy, but its main turn does not start again.
    func testEmptyQueueAfterTheTurnEndedShowsTheRunningSubagent() throws {
        let endings: [(EventKind, PetState)] = [
            (.stop, .toolUse), (.stopFailure, .errorInterrupted), (.sessionStart, .toolUse),
        ]
        for (turnEnd, stateAfterAnswer) in endings {
            try send(.userPrompt)
            try send(turnEnd)
            try withExtendedLifetime(askPermission("r1", agent: "a")) {
                XCTAssertEqual(state, .permissionPrompt, "\(turnEnd)")
                decide("r1")
                XCTAssertEqual(state, stateAfterAnswer, "\(turnEnd)")
            }
        }
    }

    func testTurnEndKeepsSubagentRequestWaiting() throws {
        for (turnEnd, stateAfterAnswer) in [(EventKind.stop, PetState.toolUse), (.stopFailure, .errorInterrupted)] {
            try send(.userPrompt)
            let hook = try askPermission("r1", agent: "a")
            try send(turnEnd)
            XCTAssertEqual(state, .permissionPrompt, "\(turnEnd)")
            XCTAssertEqual(hook.outcome(), .waiting, "\(turnEnd)")
            decide("r1")
            XCTAssertEqual(state, stateAfterAnswer, "\(turnEnd)")
        }
    }

    /// PreToolUse announces the main agent's question before its request arrives.
    func testSubagentQuestionKeepsAnnouncedQuestionOfMainAgent() throws {
        try send(.userPrompt)
        try send(.askUser, payload: ["tool_input": ["question": "Main?"]])
        try withExtendedLifetime(askQuestion("q1", agent: "a")) {
            XCTAssertEqual(shownRequest, "q1")
            XCTAssertEqual(session?.pendingQuestion, "Main?")
        }
    }
}
