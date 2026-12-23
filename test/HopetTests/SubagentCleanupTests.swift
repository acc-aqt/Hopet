import XCTest
@testable import Hopet

/// Subagents whose stop event was lost. Hook frames go in through `EventRouter.handleRaw(_:channel:)`;
/// the listed subagents come out. See DevDocs/architecture.md §7.4.
@MainActor
final class SubagentCleanupTests: XCTestCase {
    private var registry: SessionRegistry!
    private var prompter: PermissionPrompter!
    private var router: EventRouter!
    private var timer: CompletedDecayTimer!

    override func setUp() async throws {
        registry = SessionRegistry()
        prompter = PermissionPrompter(registry: registry)
        router = EventRouter(registry: registry, permissionPrompter: prompter)
        timer = CompletedDecayTimer(registry: registry)
    }

    override func tearDown() async throws {
        timer.stop()
        timer = nil
        router = nil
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

    private func askPermission(agent: String, secondsAgo: TimeInterval) throws -> HookPeer {
        try send(.permissionAsk, agent: agent, secondsAgo: secondsAgo, requestId: "r1", payload: ["tool_name": "Bash"])
    }

    /// The list as shown: agent ids top to bottom, finished ones marked.
    private var rows: [String] {
        (registry.session("main")?.listedSubagents ?? []).map { $0.isRunning ? $0.id : "\($0.id) ✓" }
    }

    /// Lets the cleanup timer scan once; the scan also removes a stale session, which shows that it ran.
    private func scan() async throws {
        try send(.userPrompt, session: "stale", secondsAgo: 700)
        timer.start()
        let deadline = Date(timeIntervalSinceNow: 5)
        while registry.session("stale") != nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        timer.stop()
        XCTAssertNil(registry.session("stale"))
    }

    // MARK: - No events for 10 minutes

    func testQuietAgentIsRemovedWhileItsSessionStaysActive() async throws {
        try send(.userPrompt)
        for id in ["quiet", "active", "finished"] { try send(.subagentStart, agent: id, secondsAgo: 700) }
        try send(.postToolUse, agent: "active", secondsAgo: 590)
        try send(.subagentStop, agent: "finished", secondsAgo: 690)
        try send(.preToolUse)

        try await scan()
        XCTAssertEqual(rows, ["active", "finished ✓"])

        try send(.postToolUse, agent: "quiet")
        XCTAssertEqual(rows, ["active", "quiet", "finished ✓"])
    }

    func testAgentWaitingForTheUserIsNotQuiet() async throws {
        try send(.userPrompt)
        let hook = try askPermission(agent: "a", secondsAgo: 700)

        try await scan()
        XCTAssertEqual(rows, ["a"])
        XCTAssertEqual(hook.outcome(), .waiting)

        // The answer is activity: the agent goes on, so it must not vanish at the next scan.
        prompter.resolve(sessionId: "main", requestId: "r1", decision: "allow")
        try await scan()
        XCTAssertEqual(rows, ["a"])
    }

    /// Events of a subagent do not bring back a removed session, so the session must outlast its quiet agent.
    func testSessionOutlastsItsQuietAgentSoTheRowCanReturn() async throws {
        try send(.userPrompt, secondsAgo: 700)
        try send(.preToolUse, agent: "a", secondsAgo: 700)

        try await scan()
        XCTAssertEqual(rows, [])
        try await scan()
        try send(.postToolUse, agent: "a")
        XCTAssertEqual(rows, ["a"])
    }
}
