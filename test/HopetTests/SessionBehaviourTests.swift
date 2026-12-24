import XCTest
@testable import Hopet

/// Characterization tests: hook events go in through `EventRouter.handle(_:)`,
/// session state and the aggregated pet come out. See DevDocs/hooks-and-priority.md.
@MainActor
final class SessionBehaviourTests: XCTestCase {
    private var registry: SessionRegistry!
    private var prompter: PermissionPrompter!
    /// Held only to keep its subscription to `registry.mutations` alive.
    private var aggregator: PetAggregator!
    private var router: EventRouter!
    private var clock: Date!

    override func setUp() async throws {
        resetSessionGraph()
        clock = Date()
    }

    override func tearDown() async throws {
        endAllSessions()
        router = nil
        aggregator = nil
        prompter = nil
        registry = nil
    }

    // MARK: - Helpers

    /// Hands open requests back, so that the late disconnect of a `HookPeer` finds nothing to do in a registry that is gone.
    private func endAllSessions() {
        registry?.sessions.keys.forEach { registry.remove($0) }
    }

    private func resetSessionGraph() {
        endAllSessions()
        registry = SessionRegistry()
        prompter = PermissionPrompter(registry: registry)
        aggregator = PetAggregator(registry: registry)
        router = EventRouter(registry: registry, permissionPrompter: prompter)
    }

    private func send(
        _ kind: EventKind,
        _ sessionId: String = "s1",
        at timestamp: Date? = nil,
        payload: [String: AnyCodable]? = nil,
        isSubagent: Bool? = nil
    ) {
        clock = clock.addingTimeInterval(1)
        router.handle(StateEvent(
            sessionId: sessionId,
            tool: .claudeCode,
            event: kind,
            timestamp: timestamp ?? clock,
            cwd: "/tmp/\(sessionId)",
            payload: payload,
            isSubagent: isSubagent
        ))
    }

    /// `hopet-emit` keeps the connection of every permission request open, so the request joins the queue.
    private func askPermission(_ sessionId: String) throws -> HookPeer {
        clock = clock.addingTimeInterval(1)
        let peer = try HookPeer()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        router.handleRaw(try encoder.encode(StateEvent(
            sessionId: sessionId,
            tool: .claudeCode,
            event: .permissionAsk,
            timestamp: clock,
            cwd: "/tmp/\(sessionId)",
            requestId: "request-\(sessionId)"
        )), channel: peer.channel)
        return peer
    }

    private func state(_ sessionId: String = "s1") -> PetState? {
        registry.session(sessionId)?.currentState
    }

    /// PetAggregator recomputes on `RunLoop.main`; let it catch up before reading the pet.
    private func pet() -> PetInstance {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        return registry.pet
    }

    /// The hook events that move the main agent to each state. `permissionPrompt` is missing, because only an
    /// open request shows it, see `RequestQueueTests`. `.thinking` additionally needs `ThinkingTimer`'s escalation, see `reach(_:)`.
    private static let eventsToReach: [PetState: [EventKind]] = [
        .idle: [.sessionStart],
        .responding: [.sessionStart, .userPrompt],
        .thinking: [.sessionStart, .userPrompt],
        .toolUse: [.sessionStart, .userPrompt, .preToolUse],
        .askUser: [.sessionStart, .userPrompt, .askUser],
        .completed: [.sessionStart, .userPrompt, .stop],
        .errorInterrupted: [.sessionStart, .userPrompt, .stopFailure],
    ]

    private func reach(_ target: PetState) {
        Self.eventsToReach[target]?.forEach { send($0) }
        if target == .thinking {
            registry.transition(sessionId: "s1", to: .thinking, at: clock)
        }
    }

    /// Asserts that `event` moves each of `movers` to `target` and leaves every other state unchanged.
    private func assertTransitions(
        on event: EventKind,
        from movers: Set<PetState>,
        to target: PetState,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for start in Self.eventsToReach.keys {
            resetSessionGraph()
            reach(start)
            XCTAssertEqual(state(), start, "could not reach \(start)", file: file, line: line)
            send(event)
            let expected = movers.contains(start) ? target : start
            XCTAssertEqual(state(), expected, "\(start) + \(event)", file: file, line: line)
        }
    }

    // MARK: - Transitions

    func testSessionStartCreatesIdleSession() {
        send(.sessionStart)
        XCTAssertEqual(state(), .idle)
    }

    func testSessionStartResetsAnyStateToIdle() {
        assertTransitions(on: .sessionStart, from: Set(PetState.allCases), to: .idle)
    }

    func testUserPromptEntersRespondingFromAnyState() {
        assertTransitions(on: .userPrompt, from: Set(PetState.allCases), to: .responding)
    }

    func testThinkingTimerEscalatesOnlyLongRunningResponding() {
        send(.userPrompt, "long", at: Date(timeIntervalSinceNow: -8))
        send(.userPrompt, "fresh", at: Date())
        send(.preToolUse, "tool", at: Date(timeIntervalSinceNow: -8))

        let timer = ThinkingTimer(registry: registry)
        timer.start()
        let deadline = Date(timeIntervalSinceNow: 5)
        while state("long") != .thinking, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        timer.stop()

        XCTAssertEqual(state("long"), .thinking)
        XCTAssertEqual(state("fresh"), .responding)
        XCTAssertEqual(state("tool"), .toolUse)
    }

    func testPreToolUseEntersToolUseFromRespondingThinkingAndIdle() {
        assertTransitions(on: .preToolUse, from: [.responding, .thinking, .idle], to: .toolUse)
    }

    func testPostToolUseReturnsToRespondingFromToolUse() {
        assertTransitions(on: .postToolUse, from: [.toolUse], to: .responding)
    }

    func testPermissionRequestShowsPermissionPromptInAnyState() throws {
        for start in Self.eventsToReach.keys {
            resetSessionGraph()
            reach(start)
            try withExtendedLifetime(askPermission("s1")) {
                XCTAssertEqual(state(), .permissionPrompt, "\(start)")
            }
        }
    }

    func testAnnouncedQuestionEntersAskUserUnlessTheTurnIsOver() {
        assertTransitions(on: .askUser, from: [.responding, .thinking, .toolUse, .idle], to: .askUser)
    }

    func testAskUserResolvedOnlyLeavesAskUser() {
        assertTransitions(on: .askUserResolved, from: [.askUser], to: .responding)
    }

    func testStopCompletesEveryActiveState() {
        assertTransitions(on: .stop, from: [.responding, .thinking, .toolUse, .askUser], to: .completed)
    }

    func testToolFailureNeverChangesState() {
        assertTransitions(on: .error, from: [], to: .errorInterrupted)
    }

    func testStopFailureEntersErrorInterruptedFromAnyState() {
        assertTransitions(on: .stopFailure, from: Set(PetState.allCases), to: .errorInterrupted)
    }

    func testSessionEndRemovesSession() {
        send(.sessionStart)
        send(.userPrompt)
        send(.sessionEnd)
        XCTAssertNil(registry.session("s1"))
    }

    func testAskUserStoresQuestionAndToolFailureClearsIt() {
        send(.sessionStart)
        send(.askUser, payload: ["tool_input": AnyCodable(["question": "Which one?"])])
        XCTAssertEqual(registry.session("s1")?.pendingQuestion, "Which one?")

        send(.error)
        XCTAssertNil(registry.session("s1")?.pendingQuestion)
    }

    func testStopFailureClearsPendingQuestion() {
        send(.sessionStart)
        send(.askUser, payload: ["tool_input": AnyCodable(["question": "Which one?"])])

        send(.stopFailure)
        XCTAssertNil(registry.session("s1")?.pendingQuestion)
    }

    // MARK: - Orphan events

    func testEndOfFlowEventsForUnknownSessionAreDropped() {
        for kind in [EventKind.stop, .stopFailure, .error, .postToolUse, .askUserResolved, .sessionEnd] {
            send(kind, "ghost")
            XCTAssertNil(registry.session("ghost"), "\(kind) created a session")
        }
        XCTAssertTrue(registry.activeSessions.isEmpty)
        XCTAssertEqual(pet().aggregatedState, .idle)
        XCTAssertNil(pet().drivenBySessionId)
    }

    func testStartOfFlowEventsColdCreateUnknownSession() throws {
        let cases: [(EventKind, PetState)] = [
            (.userPrompt, .responding),
            (.preToolUse, .toolUse),
            (.askUser, .askUser),
        ]
        for (kind, expected) in cases {
            let sid = "cold-\(kind.rawValue)"
            send(kind, sid)
            XCTAssertEqual(state(sid), expected, "\(kind)")
        }
        try withExtendedLifetime(askPermission("cold-request")) {
            XCTAssertEqual(state("cold-request"), .permissionPrompt)
        }
    }

    func testAnonymousAndSubagentEventsAreDropped() {
        send(.userPrompt, "anon-1234")
        XCTAssertNil(registry.session("anon-1234"))

        send(.userPrompt, "sub", isSubagent: true)
        XCTAssertNil(registry.session("sub"))
    }

    // MARK: - Leader choice

    func testNoSessionsLeavesPetIdleWithoutLeader() {
        XCTAssertEqual(pet().aggregatedState, .idle)
        XCTAssertNil(pet().drivenBySessionId)
    }

    func testLeaderFollowsStatePriority() throws {
        send(.sessionStart, "a")
        send(.userPrompt, "a")
        send(.sessionStart, "b")
        send(.userPrompt, "b")
        send(.preToolUse, "b")
        XCTAssertEqual(pet().aggregatedState, .toolUse)
        XCTAssertEqual(pet().drivenBySessionId, "b")

        let hook = try askPermission("a")
        XCTAssertEqual(pet().aggregatedState, .permissionPrompt)
        XCTAssertEqual(pet().drivenBySessionId, "a")

        send(.askUser, "b")
        XCTAssertEqual(pet().aggregatedState, .askUser)
        XCTAssertEqual(pet().drivenBySessionId, "b")
        XCTAssertEqual(hook.outcome(), .waiting)
    }

    func testPetShowsFailedTurnOverRunningSessionUntilNextPrompt() throws {
        send(.userPrompt, "failed")
        send(.preToolUse, "busy")
        send(.stopFailure, "failed")
        XCTAssertEqual(pet().aggregatedState, .errorInterrupted)
        XCTAssertEqual(pet().drivenBySessionId, "failed")

        let hook = try askPermission("waiting")
        XCTAssertEqual(pet().aggregatedState, .permissionPrompt)

        send(.sessionEnd, "waiting")
        XCTAssertEqual(hook.outcome(), .handedBack)
        send(.userPrompt, "failed")
        XCTAssertEqual(pet().aggregatedState, .toolUse)
        XCTAssertEqual(pet().drivenBySessionId, "busy")
    }

    func testPriorityOrderIsFixed() {
        XCTAssertEqual(
            PetState.allCases.sorted { $0.priority < $1.priority },
            [.askUser, .permissionPrompt, .errorInterrupted, .toolUse, .thinking, .responding, .completed, .idle]
        )
    }

    func testEqualPriorityTieBreaksOnMostRecentStateChange() {
        send(.sessionStart, "a")
        send(.sessionStart, "b")
        send(.userPrompt, "b")
        send(.userPrompt, "a")
        XCTAssertEqual(pet().drivenBySessionId, "a")

        send(.stop, "b")
        send(.userPrompt, "b")
        XCTAssertEqual(pet().drivenBySessionId, "b")
    }

    func testEqualPriorityAndTimeTieBreaksOnSessionId() {
        let at = clock.addingTimeInterval(1)
        for sid in ["b", "a", "c"] {
            send(.userPrompt, sid, at: at)
        }
        XCTAssertEqual(pet().aggregatedState, .responding)
        XCTAssertEqual(pet().drivenBySessionId, "a")
    }

    func testLeaderHandsOverWhenSessionEnds() {
        send(.sessionStart, "a")
        send(.userPrompt, "a")
        send(.sessionStart, "b")
        send(.userPrompt, "b")
        send(.preToolUse, "b")
        XCTAssertEqual(pet().drivenBySessionId, "b")

        send(.sessionEnd, "b")
        XCTAssertEqual(pet().aggregatedState, .responding)
        XCTAssertEqual(pet().drivenBySessionId, "a")

        send(.sessionEnd, "a")
        XCTAssertEqual(pet().aggregatedState, .idle)
        XCTAssertNil(pet().drivenBySessionId)
    }
}
