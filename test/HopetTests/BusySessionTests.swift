import Combine
import XCTest
@testable import Hopet

/// The state a session shows while subagents outlast its main turn. Hook frames go in through
/// `EventRouter.handleRaw(_:channel:)`; the session state and the pet come out. See DevDocs/architecture.md §7.2.
@MainActor
final class BusySessionTests: XCTestCase {
    private var registry: SessionRegistry!
    private var prompter: PermissionPrompter!
    /// Held only to keep its subscription to `registry.mutations` alive.
    private var aggregator: PetAggregator!
    private var router: EventRouter!
    /// Every state the main session entered, to catch a celebration that lasts only a moment.
    private var enteredStates: [PetState] = []
    private var recording: AnyCancellable?

    override func setUp() async throws {
        registry = SessionRegistry()
        prompter = PermissionPrompter(registry: registry)
        aggregator = PetAggregator(registry: registry)
        router = EventRouter(registry: registry, permissionPrompter: prompter)
        enteredStates = []
        recording = registry.mutations.sink { [weak self] mutation in
            guard case let .stateChanged("main", _, _, state) = mutation else { return }
            self?.enteredStates.append(state)
        }
    }

    override func tearDown() async throws {
        recording = nil
        router = nil
        aggregator = nil
        prompter = nil
        registry = nil
    }

    // MARK: - Helpers

    @discardableResult
    private func send(
        _ kind: EventKind,
        session: String = "main",
        agent: String? = nil,
        secondsAgo: TimeInterval = 0,
        requestId: String? = nil,
        payload: [String: Any] = [:]
    ) throws -> HookPeer {
        var payload = payload
        var envelope: [String: Any] = [
            "schema": 1,
            "sessionId": session,
            "tool": "claude-code",
            "event": kind.rawValue,
            "timestamp": ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -secondsAgo)),
            "cwd": "/tmp/project",
        ]
        if let agent {
            envelope["isSubagent"] = true
            payload["agent_id"] = agent
            payload["agent_type"] = "Explore"
        }
        envelope["requestId"] = requestId
        envelope["payload"] = payload
        let peer = try HookPeer()
        router.handleRaw(try JSONSerialization.data(withJSONObject: envelope), channel: peer.channel)
        return peer
    }

    private func askPermission(agent: String) throws -> HookPeer {
        try send(.permissionAsk, agent: agent, requestId: "r1", payload: ["tool_name": "Bash"])
    }

    private var session: Session? { registry.session("main") }

    /// PetAggregator recomputes on `RunLoop.main`; let it catch up before reading the pet.
    private func assertShown(_ expected: PetState, _ message: String = "", line: UInt = #line) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        XCTAssertEqual(session?.currentState, expected, message, line: line)
        XCTAssertEqual(registry.pet.aggregatedState, expected, "pet \(message)", line: line)
    }

    private func runTimers(until condition: () -> Bool) {
        let timers = (CompletedDecayTimer(registry: registry), ThinkingTimer(registry: registry))
        timers.0.start()
        timers.1.start()
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        timers.0.stop()
        timers.1.stop()
        XCTAssertTrue(condition())
    }

    // MARK: - After the main turn

    func testSessionStaysBusyUntilTheLastSubagentFinishes() throws {
        try send(.userPrompt)
        for id in ["a", "b"] { try send(.subagentStart, agent: id) }

        try send(.stop)
        assertShown(.toolUse)
        try send(.subagentStop, agent: "a")
        assertShown(.toolUse)
        try send(.subagentStop, agent: "b")
        assertShown(.idle)
        XCTAssertFalse(enteredStates.contains(.completed))
    }

    func testMainTurnWithoutRunningSubagentsIsCelebrated() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.subagentStop, agent: "a")
        try send(.stop)
        assertShown(.completed)
    }

    /// A background agent that reports back starts another main turn, whose end is the end of the work.
    func testReportOfTheLastSubagentEndsWithACelebration() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.stop)
        try send(.subagentStop, agent: "a")
        try send(.userPrompt, payload: ["prompt": "<task-notification>done</task-notification>"])
        assertShown(.responding)
        try send(.stop)
        assertShown(.completed)
    }

    func testSubagentThatAppearsAfterTheTurnEndedMakesTheSessionBusy() throws {
        for kind in [EventKind.subagentStart, .preToolUse, .postToolUse] {
            try send(.sessionStart)
            try send(kind, agent: "a")
            assertShown(.toolUse, "\(kind)")
        }
    }

    func testCelebrationCutShortByASubagentDoesNotReturn() throws {
        try send(.userPrompt)
        try send(.stop)
        try send(.subagentStart, agent: "a")
        assertShown(.toolUse)
        try send(.subagentStop, agent: "a")
        assertShown(.idle)
    }

    // MARK: - Lost stop events

    func testTurnEndThatRemovesTheLastSubagentIsCelebrated() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", secondsAgo: 60)
        try send(.stop, payload: ["background_tasks": [Any]()])
        assertShown(.completed)
    }

    func testCleanupOfTheLastSubagentAfterTheTurnEndedReturnsToIdle() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", secondsAgo: 60)
        try send(.stop)
        assertShown(.toolUse)
        try send(.stop, payload: ["background_tasks": [Any]()])
        assertShown(.idle)
        XCTAssertFalse(enteredStates.contains(.completed))
    }

    func testRemovalOfAQuietSubagentReturnsToIdleUntilItsNextEvent() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", secondsAgo: 700)
        try send(.stop)
        assertShown(.toolUse)

        runTimers { session?.runningSubagentCount == 0 }
        assertShown(.idle)

        try send(.postToolUse, agent: "a")
        assertShown(.toolUse)
        XCTAssertFalse(enteredStates.contains(.completed))
    }

    // MARK: - The main agent's own state

    func testActiveMainAgentKeepsItsStateWhileSubagentsWork() throws {
        let subagentEvents: [EventKind] = [.subagentStart, .preToolUse, .postToolUse, .error, .subagentStop, .preToolUse]
        try send(.userPrompt)
        for kind in subagentEvents {
            try send(kind, agent: "a")
            assertShown(.responding, "\(kind)")
        }
        try send(.preToolUse)
        for kind in subagentEvents {
            try send(kind, agent: "a")
            assertShown(.toolUse, "\(kind)")
        }
        try send(.postToolUse)
        assertShown(.responding)
    }

    func testMainAgentTakesOverAgainWithANewPrompt() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.stop)
        try send(.userPrompt)
        assertShown(.responding)
    }

    func testFailedTurnStaysVisibleWhileSubagentsRun() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.stopFailure)
        assertShown(.errorInterrupted)
        try send(.preToolUse, agent: "a")
        assertShown(.errorInterrupted)
        try send(.subagentStop, agent: "a")
        assertShown(.errorInterrupted)
    }

    func testOnlyALongReplyOfTheMainAgentBecomesThinking() throws {
        for id in ["main", "replying"] {
            try send(.userPrompt, session: id, secondsAgo: 20)
            try send(.subagentStart, session: id, agent: "a", secondsAgo: 19)
        }
        try send(.stop, secondsAgo: 18)

        runTimers { registry.session("replying")?.currentState == .thinking }
        XCTAssertEqual(session?.currentState, .toolUse)
    }

    // MARK: - Requests

    func testAnsweredRequestAfterTheTurnEndedReturnsToBusyThenIdle() throws {
        try send(.userPrompt)
        let hook = try askPermission(agent: "a")
        try send(.stop)
        assertShown(.permissionPrompt)
        XCTAssertEqual(hook.outcome(), .waiting)

        prompter.resolve(sessionId: "main", requestId: "r1", decision: "allow")
        assertShown(.toolUse)
        try send(.subagentStop, agent: "a")
        assertShown(.idle)
        XCTAssertFalse(enteredStates.contains(.completed))
    }

    func testStopOfTheAskingSubagentReturnsToIdle() throws {
        try send(.userPrompt)
        let hook = try askPermission(agent: "a")
        try send(.stop)
        try send(.subagentStop, agent: "a")
        XCTAssertEqual(hook.outcome(), .handedBack)
        assertShown(.idle)
    }

    func testSessionCreatedByASubagentRequestIsBusyAfterTheAnswer() throws {
        let hook = try askPermission(agent: "a")
        assertShown(.permissionPrompt)
        XCTAssertEqual(hook.outcome(), .waiting)
        prompter.resolve(sessionId: "main", requestId: "r1", decision: "allow")
        assertShown(.toolUse)
        try send(.subagentStop, agent: "a")
        assertShown(.idle)
    }

    // MARK: - Session start

    func testCompactionKeepsTheSessionBusyAndAResumeDoesNot() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        try send(.stop)
        for _ in 1...2 {
            try send(.sessionStart, payload: ["source": "compact"])
            assertShown(.toolUse)
        }
        try send(.sessionStart, payload: ["source": "resume"])
        assertShown(.idle)
        try send(.preToolUse, agent: "a")
        assertShown(.toolUse)
    }

    // MARK: - Elapsed time

    func testElapsedTimeOfABusySessionRunsOnDuringSubagentEvents() throws {
        try send(.userPrompt, secondsAgo: 100)
        for id in ["a", "b"] { try send(.subagentStart, agent: id, secondsAgo: 90) }
        try send(.stop, secondsAgo: 60)
        let busySince = session?.stateSince

        try send(.preToolUse, agent: "a", secondsAgo: 50)
        try send(.postToolUse, agent: "a", secondsAgo: 40)
        try send(.subagentStart, agent: "c", secondsAgo: 30)
        try send(.subagentStop, agent: "a", secondsAgo: 20)
        XCTAssertEqual(session?.stateSince, busySince)

        for id in ["b", "c"] { try send(.subagentStop, agent: id, secondsAgo: 10) }
        assertShown(.idle)
        XCTAssertEqual(session?.stateSince.timeIntervalSinceNow ?? 0, -10, accuracy: 3)
    }
}
