import Combine
import XCTest
@testable import Hopet

/// The state a session shows while subagents outlast its main turn. Hook frames go in through
/// `EventRouter.handleRaw(_:channel:)`; the session state and the pet come out. See DevDocs/architecture.md §7.2.
@MainActor
final class BusySessionTests: HookEventTestCase {
    /// Held only to keep its subscription to `registry.mutations` alive.
    private var aggregator: PetAggregator!
    /// Every state the main session entered, to catch a celebration that lasts only a moment.
    private var enteredStates: [PetState] = []
    private var recording: AnyCancellable?

    override func setUp() async throws {
        try await super.setUp()
        aggregator = PetAggregator(registry: registry)
        enteredStates = []
        recording = registry.mutations.sink { [weak self] mutation in
            guard case let .stateChanged("main", _, _, state) = mutation else { return }
            self?.enteredStates.append(state)
        }
    }

    override func tearDown() async throws {
        recording = nil
        aggregator = nil
        try await super.tearDown()
    }

    // MARK: - Helpers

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

    /// Claude Code's built-in web-fetch agent sends no start or stop event, only its tool calls and requests.
    func testWebFetchAgentDoesNotKeepTheSessionBusy() throws {
        try send(.userPrompt)
        try send(.preToolUse, agent: "w", agentType: "web-fetch", payload: ["tool_name": "WebFetch"])
        let hook = try askPermission(agent: "w", agentType: "web-fetch")
        assertShown(.permissionPrompt)
        prompter.resolve(sessionId: "main", requestId: "r1", decision: "allow")
        XCTAssertEqual(hook.outcome(), .replied(#"{"decision":"allow","requestId":"r1","schema":1}"#))
        try send(.postToolUse, agent: "w", agentType: "web-fetch", payload: ["tool_name": "WebFetch"])
        XCTAssertEqual(rows, [])

        try send(.stop)
        assertShown(.completed)
    }

    // MARK: - Lost stop events

    func testTurnEndThatRemovesTheLastSubagentIsCelebrated() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", at: ago(60))
        try send(.stop, payload: ["background_tasks": [Any]()])
        assertShown(.completed)
    }

    func testCleanupOfTheLastSubagentAfterTheTurnEndedReturnsToIdle() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", at: ago(60))
        try send(.stop)
        assertShown(.toolUse)
        try send(.stop, payload: ["background_tasks": [Any]()])
        assertShown(.idle)
        XCTAssertFalse(enteredStates.contains(.completed))
    }

    func testRemovalOfAQuietSubagentReturnsToIdleUntilItsNextEvent() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a", at: ago(700))
        try send(.stop)
        assertShown(.toolUse)

        runTimers { session?.subagents.runningCount == 0 }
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
            try send(.userPrompt, session: id, at: ago(20))
            try send(.subagentStart, session: id, agent: "a", at: ago(19))
        }
        try send(.stop, at: ago(18))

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
        try send(.userPrompt, at: ago(100))
        for id in ["a", "b"] { try send(.subagentStart, agent: id, at: ago(90)) }
        try send(.stop, at: ago(60))
        let busySince = session?.stateSince

        try send(.preToolUse, agent: "a", at: ago(50))
        try send(.postToolUse, agent: "a", at: ago(40))
        try send(.subagentStart, agent: "c", at: ago(30))
        try send(.subagentStop, agent: "a", at: ago(20))
        XCTAssertEqual(session?.stateSince, busySince)

        for id in ["b", "c"] { try send(.subagentStop, agent: id, at: ago(10)) }
        assertShown(.idle)
        XCTAssertEqual(session?.stateSince.timeIntervalSinceNow ?? 0, -10, accuracy: 3)
    }

    /// The end of the report call arrives after the agent's stop. When the bubble was dismissed before the stop and
    /// the report's prompt brought it back, nothing else tells that the agent has finished.
    func testLateEndOfTheReportCallDoesNotMakeAFinishedAgentRunAgain() throws {
        try send(.userPrompt)
        try send(.subagentStart, agent: "a")
        registry.remove("main")
        try send(.subagentStop, agent: "a")
        try send(.userPrompt, payload: ["prompt": "<task-notification>done</task-notification>"])
        try send(.postToolUse, agent: "a", payload: ["tool_name": "SubagentHandback"])
        XCTAssertEqual(rows, [])

        try send(.stop, payload: ["background_tasks": [Any]()])
        XCTAssertEqual(session?.currentState, .completed)
    }
}
