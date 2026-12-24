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

    /// An agent's report and the background task list stay out of the app, and Claude gets no output it could act on.
    func testSubagentStopForwardsNoReportAndPrintsNothing() throws {
        let hook: [String: Any] = [
            "session_id": "parent", "agent_id": "agent-abc123", "agent_type": "Explore",
            "last_assistant_message": "the report", "agent_transcript_path": "/tmp/agent.jsonl",
            "background_tasks": [["id": "agent-abc123", "type": "subagent", "description": "secret task"]],
        ]
        let output = try EmitProcess.run(home: home, event: "subagent_stop",
                                         payload: JSONSerialization.data(withJSONObject: hook),
                                         environment: ["HOPET_EMIT_DEBUG": "1"])
        XCTAssertEqual(output, Data())

        let envelope = try loggedEnvelope()
        XCTAssertEqual(envelope["event"] as? String, "subagent_stop")
        XCTAssertNil(envelope["requestId"])
        let payload = try XCTUnwrap(envelope["payload"] as? [String: Any])
        XCTAssertEqual(payload.keys.sorted(), ["agent_id", "agent_type", "session_id"])
    }

    /// Descriptions and commands of background tasks stay out of the app.
    func testStopForwardsOnlyIdTypeAndStatusOfBackgroundTasks() throws {
        let payload = try emittedPayload(for: ["session_id": "main", "background_tasks": [
            ["id": "a5e02fe2f8facbb9b", "type": "subagent", "status": "running",
             "description": "secret task", "agent_type": "general-purpose"],
            ["id": "task-001", "type": "shell", "status": "running", "description": "tail logs", "command": "tail -f x"],
            ["id": String(repeating: "x", count: 300), "type": "MCP task", "server": "s", "tool": "t", "name": "n"],
        ]], event: "stop")

        XCTAssertEqual(payload.keys.sorted(), ["background_tasks", "session_id"])
        XCTAssertEqual(payload["background_tasks"] as? [[String: String]], [
            ["id": "a5e02fe2f8facbb9b", "type": "subagent", "status": "running"],
            ["id": "task-001", "type": "shell", "status": "running"],
            ["id": String(repeating: "x", count: 256), "type": "MCP task"],
        ])
    }

    /// An empty list means that no agent is left; a missing one says nothing about the agents.
    func testStopForwardsAnEmptyBackgroundTaskList() throws {
        let empty = try emittedPayload(for: ["session_id": "main", "background_tasks": [Any]()], event: "stop")
        XCTAssertEqual((empty["background_tasks"] as? [Any])?.count, 0)
    }

    func testStopLeavesOutAMissingBackgroundTaskList() throws {
        let payload = try emittedPayload(for: ["session_id": "main"], event: "stop")
        XCTAssertNil(payload["background_tasks"])
    }

    /// A shortened list would look as if the other agents were gone, and a frame over 1 MiB would lose the whole event.
    func testStopLeavesOutAnOversizedBackgroundTaskList() throws {
        let tasks = (0..<201).map { ["id": "task-\($0)", "type": "shell", "status": "running"] }
        let payload = try emittedPayload(for: ["session_id": "main", "background_tasks": tasks], event: "stop")
        XCTAssertEqual(payload.keys.sorted(), ["session_id"])
    }

    /// The response also repeats the prompt and, for foreground agents, contains the report.
    func testForwardsOnlyTheAgentIdOfTheAgentToolsResponse() throws {
        let payload = try emittedPayload(for: [
            "session_id": "main", "tool_name": "Agent", "tool_input": ["description": "Review the diff"],
            "tool_response": [
                "status": "completed", "agentId": "agent-abc123", "description": "Review the diff",
                "prompt": "the prompt", "outputFile": "/tmp/agent.output",
                "content": [["type": "text", "text": "the report"]],
            ] as [String: Any],
        ])

        XCTAssertEqual(payload.keys.sorted(), ["session_id", "tool_input", "tool_name", "tool_response.agentId"])
        XCTAssertEqual(payload["tool_response.agentId"] as? String, "agent-abc123")
    }

    func testForwardsNothingOfOtherToolResponses() throws {
        let otherTool = try emittedPayload(for: [
            "tool_name": "mcp__crm__lookup", "tool_response": ["agentId": "customer data"],
        ])
        XCTAssertEqual(otherTool.keys.sorted(), ["tool_name"])
    }

    /// A subagent hands its report over as the input of this tool.
    func testForwardsNoInputOfTheToolThatHandsBackAReport() throws {
        let payload = try emittedPayload(for: [
            "session_id": "main", "agent_id": "agent-abc123", "tool_name": "SubagentHandback",
            "tool_input": ["message": "the report", "command": "the report"],
        ])
        XCTAssertEqual(payload.keys.sorted(), ["agent_id", "session_id", "tool_name"])
    }

    func testDoesNotForwardAnAgentIdThatIsNotText() throws {
        let payload = try emittedPayload(for: [
            "tool_name": "Agent", "tool_response": ["agentId": ["text": "the report"]],
        ])
        XCTAssertEqual(payload.keys.sorted(), ["tool_name"])
    }

    /// `claude --agent <name>` sends the agent type for the main session too.
    func testAgentTypeWithoutAgentIdIsNotMarked() throws {
        let envelope = try emittedEnvelope(for: ["session_id": "main", "agent_type": "security-reviewer"])

        XCTAssertNil(envelope["isSubagent"])
        let payload = try XCTUnwrap(envelope["payload"] as? [String: Any])
        XCTAssertEqual(payload["agent_type"] as? String, "security-reviewer")
    }

    private func emittedPayload(for hook: [String: Any], event: String = "session_start") throws -> [String: Any] {
        try XCTUnwrap(emittedEnvelope(for: hook, event: event)["payload"] as? [String: Any])
    }

    private func emittedEnvelope(for hook: [String: Any], event: String = "session_start") throws -> [String: Any] {
        try EmitProcess.run(home: home, event: event, payload: JSONSerialization.data(withJSONObject: hook),
                            environment: ["HOPET_EMIT_DEBUG": "1"])
        return try loggedEnvelope()
    }

    /// The debug log holds the same envelope that goes to the socket.
    private func loggedEnvelope() throws -> [String: Any] {
        let log = try String(contentsOf: home.appendingPathComponent(".hopet/logs/emit-debug.log"), encoding: .utf8)
        let marker = "  envelope: "
        let line = try XCTUnwrap(log.split(separator: "\n").first { $0.hasPrefix(marker) })
        let envelope = try JSONSerialization.jsonObject(with: Data(line.dropFirst(marker.count).utf8)) as? [String: Any]
        return try XCTUnwrap(envelope)
    }
}
