import XCTest
@testable import Hopet

/// Guards what `hopet-emit` prints for Claude after Hopet's reply. See features.md §3.4.1.
final class EmitDecisionTests: XCTestCase {
    private var home: URL!
    private var listener: Int32 = -1

    override func setUpWithError() throws {
        // A Unix socket path holds at most 103 bytes, too few for the usual temporary directory.
        home = URL(fileURLWithPath: "/tmp/hopet-\(UUID().uuidString.prefix(8))")
        let run = home.appendingPathComponent(".hopet/run")
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        listener = try listen(at: run.appendingPathComponent("hopetd.sock").path)
    }

    override func tearDownWithError() throws {
        if listener >= 0 { close(listener) }
        try FileManager.default.removeItem(at: home)
    }

    /// Claude shows its own plan prompt when an approval comes without the input.
    func testApprovedPlanReturnsItsInput() throws {
        let input = ["plan": "1. Create the file", "planFilePath": "/tmp/plan.md"]
        let decision = try printedDecision(tool: "ExitPlanMode", input: input, reply: ["decision": "allow"])

        XCTAssertEqual(decision["behavior"] as? String, "allow")
        XCTAssertEqual(decision["updatedInput"] as? [String: String], input)
    }

    func testRejectedPlanReturnsOnlyTheFeedback() throws {
        let decision = try printedDecision(tool: "ExitPlanMode", input: ["plan": "1. Create the file"],
                                           reply: ["decision": "deny", "reason": "Use Swift"])

        XCTAssertEqual(decision as? [String: String], ["behavior": "deny", "message": "Use Swift"])
    }

    func testOtherToolsReturnNoInput() throws {
        let decision = try printedDecision(tool: "Bash", input: ["command": "ls"], reply: ["decision": "allow"])

        XCTAssertEqual(decision as? [String: String], ["behavior": "allow"])
    }

    func testAnsweredQuestionReturnsTheInputFromHopet() throws {
        let answered = ["answers": ["Which one?": "A"]]
        let decision = try printedDecision(tool: "AskUserQuestion", input: ["questions": [Any]()],
                                           reply: ["decision": "allow", "updatedInput": answered])

        XCTAssertEqual(decision["updatedInput"] as? [String: [String: String]], answered)
    }

    private func printedDecision(tool: String, input: [String: Any], reply: [String: Any]) throws -> [String: Any] {
        let frame = FrameCodec.encode(try JSONSerialization.data(withJSONObject: reply))
        let listener = self.listener
        DispatchQueue.global().async {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { return }
            _ = frame.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
            // Read until hopet-emit exits; closing earlier could cut off the request it is still sending.
            var chunk = [UInt8](repeating: 0, count: 4096)
            while read(connection, &chunk, chunk.count) > 0 {}
            close(connection)
        }
        let hook: [String: Any] = ["session_id": "main", "tool_name": tool, "tool_input": input]
        let output = try EmitProcess.run(home: home, event: "permission_ask",
                                         payload: JSONSerialization.data(withJSONObject: hook))
        let printed = try XCTUnwrap(JSONSerialization.jsonObject(with: output) as? [String: Any])
        let specific = try XCTUnwrap(printed["hookSpecificOutput"] as? [String: Any])
        return try XCTUnwrap(specific["decision"] as? [String: Any])
    }

    private func listen(at path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, size) }
        }
        guard bound == 0, Darwin.listen(fd, 1) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return fd
    }
}
