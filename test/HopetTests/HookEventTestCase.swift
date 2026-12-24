import XCTest
@testable import Hopet

/// Base class for tests that send hook frames through `EventRouter.handleRaw(_:channel:)` the way `hopet-emit` does.
@MainActor
class HookEventTestCase: XCTestCase {
    private(set) var registry: SessionRegistry!
    private(set) var prompter: PermissionPrompter!
    private(set) var router: EventRouter!

    override func setUp() async throws {
        registry = SessionRegistry()
        prompter = PermissionPrompter(registry: registry)
        router = EventRouter(registry: registry, permissionPrompter: prompter)
    }

    /// Hands open requests back first: the disconnect of a released `HookPeer` arrives asynchronously, and the
    /// prompter would look for its request in a registry that is gone.
    override func tearDown() async throws {
        registry.sessions.keys.forEach { registry.remove($0) }
        router = nil
        prompter = nil
        registry = nil
    }

    var session: Session? { registry.session("main") }

    /// The subagents as listed: ids top to bottom, finished ones marked.
    var rows: [String] {
        (session?.subagents.listed ?? []).map { $0.isRunning ? $0.id : "\($0.id) ✓" }
    }

    /// The timestamp of an event that is sent without one.
    func nextTimestamp() -> Date { Date() }

    func ago(_ seconds: TimeInterval) -> Date { Date(timeIntervalSinceNow: -seconds) }

    /// Returns the waiting end of the connection.
    @discardableResult
    func send(
        _ kind: EventKind,
        session: String = "main",
        agent: String? = nil,
        agentType: String? = "Explore",
        at timestamp: Date? = nil,
        requestId: String? = nil,
        payload: [String: Any] = [:],
        cwd: String = "/tmp/project"
    ) throws -> HookPeer {
        var payload = payload
        var envelope: [String: Any] = [
            "schema": 1,
            "sessionId": session,
            "tool": "claude-code",
            "event": kind.rawValue,
            "timestamp": ISO8601DateFormatter().string(from: timestamp ?? nextTimestamp()),
            "cwd": cwd,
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

    func askPermission(
        _ requestId: String = "r1",
        session: String = "main",
        agent: String? = nil,
        agentType: String? = "Explore",
        at timestamp: Date? = nil
    ) throws -> HookPeer {
        try send(.permissionAsk, session: session, agent: agent, agentType: agentType, at: timestamp,
                 requestId: requestId, payload: ["tool_name": "Bash", "tool_input": ["command": "ls"]])
    }

    func askQuestion(_ requestId: String = "r1", session: String = "main", agent: String? = nil) throws -> HookPeer {
        try send(.permissionAsk, session: session, agent: agent, requestId: requestId,
                 payload: ["tool_name": "AskUserQuestion", "tool_input": ["questions": [["question": "\(requestId)?"]]]])
    }
}
