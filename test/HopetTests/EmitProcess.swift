import XCTest

/// Runs the built `hopet-emit` with an isolated `HOME`, so no test touches `~/.hopet`.
enum EmitProcess {
    /// Returns what Claude Code would read from stdout.
    @discardableResult
    static func run(
        home: URL, event: String = "session_start", payload: Data, environment: [String: String] = [:]
    ) throws -> Data {
        // The binary sits next to the test bundle in the SwiftPM build products directory.
        let products = Bundle(for: EmitDebugLogTests.self).bundleURL.deletingLastPathComponent()
        let process = Process()
        process.executableURL = products.appendingPathComponent("hopet-emit")
        process.arguments = ["--tool", "claude-code", "--event", event]
        process.environment = ["HOME": home.path].merging(environment) { _, new in new }
        let stdin = Pipe()
        process.standardInput = stdin
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        try process.run()
        stdin.fileHandleForWriting.write(payload)
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return stdout.fileHandleForReading.readDataToEndOfFile()
    }
}
