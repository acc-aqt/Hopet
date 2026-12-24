import XCTest

/// Guards which hook fields `hopet-emit` lets through. See architecture.md §8.4.3.
final class EmitPayloadTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("hopet-emit-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    func testForwardsOnlyAllowListedFields() throws {
        let toolInput = ["command": "ls", "file_path": "/tmp/a", "question": "why?", "description": "list files"]
        let allowed = [
            "tool_name", "prompt", "notification_type", "message", "session_id", "cwd", "parent_session_id",
            "agent_id", "agent_type", "subagent_id", "subagent_type", "transcript_path", "source",
        ]
        let blocked = ["tool_response", "tool_use_id", "permission_mode", "hook_event_name", "error", "api_key"]
        var hook: [String: Any] = ["tool_input": toolInput]
        for key in allowed + blocked { hook[key] = "value of \(key)" }

        let payload = try emittedPayload(for: hook)

        XCTAssertEqual(payload.keys.sorted(), (allowed + [
            "tool_input", "tool_input.command", "tool_input.file_path", "tool_input.question",
        ]).sorted())
        XCTAssertEqual(payload["tool_input"] as? [String: String], toolInput)
        XCTAssertEqual(payload["tool_input.command"] as? String, "ls")
        XCTAssertEqual(payload["tool_name"] as? String, "value of tool_name")
    }

    func testAgentIdMarksASubagentEvent() throws {
        let envelope = try emittedEnvelope(for: [
            "session_id": "parent", "agent_id": "agent-abc123", "agent_type": "Explore",
        ])

        XCTAssertEqual(envelope["isSubagent"] as? Bool, true)
        XCTAssertEqual(envelope["sessionId"] as? String, "parent")
        let payload = try XCTUnwrap(envelope["payload"] as? [String: Any])
        XCTAssertEqual(payload["agent_id"] as? String, "agent-abc123")
        XCTAssertEqual(payload["agent_type"] as? String, "Explore")
    }

    /// `claude --agent <name>` sends the agent type for the main session too.
    func testAgentTypeWithoutAgentIdIsNotMarked() throws {
        let envelope = try emittedEnvelope(for: ["session_id": "main", "agent_type": "security-reviewer"])

        XCTAssertNil(envelope["isSubagent"])
        let payload = try XCTUnwrap(envelope["payload"] as? [String: Any])
        XCTAssertEqual(payload["agent_type"] as? String, "security-reviewer")
    }

    private func emittedPayload(for hook: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap(emittedEnvelope(for: hook)["payload"] as? [String: Any])
    }

    /// The debug log holds the same envelope that goes to the socket.
    private func emittedEnvelope(for hook: [String: Any]) throws -> [String: Any] {
        try EmitProcess.run(home: home, payload: JSONSerialization.data(withJSONObject: hook),
                            environment: ["HOPET_EMIT_DEBUG": "1"])
        let log = try String(contentsOf: home.appendingPathComponent(".hopet/logs/emit-debug.log"), encoding: .utf8)
        let marker = "  envelope: "
        let line = try XCTUnwrap(log.split(separator: "\n").first { $0.hasPrefix(marker) })
        let envelope = try JSONSerialization.jsonObject(with: Data(line.dropFirst(marker.count).utf8)) as? [String: Any]
        return try XCTUnwrap(envelope)
    }
}
