import XCTest

/// Runs the built `hopet-emit` with an isolated `HOME`, so no test touches `~/.hopet`.
enum EmitProcess {
    static func run(home: URL, payload: Data, environment: [String: String] = [:]) throws {
        // The binary sits next to the test bundle in the SwiftPM build products directory.
        let products = Bundle(for: EmitDebugLogTests.self).bundleURL.deletingLastPathComponent()
        let process = Process()
        process.executableURL = products.appendingPathComponent("hopet-emit")
        process.arguments = ["--tool", "claude-code", "--event", "session_start"]
        process.environment = ["HOME": home.path].merging(environment) { _, new in new }
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        stdin.fileHandleForWriting.write(payload)
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
