import XCTest
@testable import Hopet

/// Runs `HookInstaller` against a temporary settings file so no test touches `~/.claude/settings.json`.
final class HookInstallerTests: XCTestCase {
    private let emitPath = "/tmp/.hopet/bin/hopet-emit"
    private var dir: URL!
    private var settings: URL!
    private var installer: HookInstaller!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hopet-installer-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        settings = dir.appendingPathComponent(".claude/settings.json")
        installer = HookInstaller(settingsURL: settings, emitPath: emitPath)
    }

    override func tearDownWithError() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: settings.deletingLastPathComponent().path)
        try FileManager.default.removeItem(at: dir)
    }

    func testFreshInstallCreatesSettingsWithHopetHooks() throws {
        try installer.install(.claudeCode)

        XCTAssertTrue(installer.isInstalled(.claudeCode))
        let stop = try hookCommands(in: readSettings(), key: "Stop")
        XCTAssertEqual(stop, ["\(emitPath) --tool claude-code --event stop"])
    }

    func testInstallKeepsUserHooksAndOtherSettings() throws {
        try writeSettings("""
        {"model": "opus", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}
        """)

        try installer.install(.claudeCode)

        let json = try readSettings()
        XCTAssertEqual(json["model"] as? String, "opus")
        XCTAssertEqual(try hookCommands(in: json, key: "Stop"),
                       ["say done", "\(emitPath) --tool claude-code --event stop"])
    }

    func testReinstallDoesNotDuplicateHopetHooks() throws {
        try installer.install(.claudeCode)
        let first = try Data(contentsOf: settings)

        try installer.install(.claudeCode)

        XCTAssertEqual(try Data(contentsOf: settings), first)
    }

    func testFailedTurnsAndFailedToolsSendDifferentEvents() throws {
        try installer.install(.claudeCode)

        let json = try readSettings()
        XCTAssertEqual(try hookCommands(in: json, key: "StopFailure"),
                       ["\(emitPath) --tool claude-code --event stop_failure"])
        XCTAssertEqual(try hookCommands(in: json, key: "PostToolUseFailure"),
                       ["\(emitPath) --tool claude-code --event error"])
    }

    func testHooksFromAnOlderVersionAreInstalledButOutdated() throws {
        XCTAssertFalse(installer.isUpToDate(.claudeCode))

        try writeSettings("""
        {"hooks": {"StopFailure": [
            {"hooks": [{"type": "command", "command": "say failed"}]},
            {"hooks": [{"type": "command", "command": "\(emitPath) --tool claude-code --event error"}]}
        ]}}
        """)
        XCTAssertTrue(installer.isInstalled(.claudeCode))
        XCTAssertFalse(installer.isUpToDate(.claudeCode))

        try installer.install(.claudeCode)

        XCTAssertTrue(installer.isUpToDate(.claudeCode))
        XCTAssertEqual(try hookCommands(in: readSettings(), key: "StopFailure"),
                       ["say failed", "\(emitPath) --tool claude-code --event stop_failure"])
    }

    func testSubagentHooksReachAnOlderInstallationAndKeepUserHooks() throws {
        try installer.install(.claudeCode)
        var json = try readSettings()
        var hooks = try XCTUnwrap(json["hooks"] as? [String: Any])
        hooks["SubagentStart"] = nil
        hooks["SubagentStop"] = [["matcher": "Explore", "hooks": [["type": "command", "command": "say done"]]]]
        json["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: json).write(to: settings)
        XCTAssertFalse(installer.isUpToDate(.claudeCode))

        try installer.install(.claudeCode)

        XCTAssertTrue(installer.isUpToDate(.claudeCode))
        XCTAssertEqual(try hookCommands(in: readSettings(), key: "SubagentStart"),
                       ["\(emitPath) --tool claude-code --event subagent_start"])
        XCTAssertEqual(try hookCommands(in: readSettings(), key: "SubagentStop"),
                       ["say done", "\(emitPath) --tool claude-code --event subagent_stop"])
        XCTAssertEqual(try hookGroups(in: readSettings(), key: "SubagentStop").first?["matcher"] as? String, "Explore")

        try installer.uninstall(.claudeCode)

        XCTAssertEqual((try readSettings()["hooks"] as? [String: Any])?.keys.sorted(), ["SubagentStop"])
        XCTAssertEqual(try hookCommands(in: readSettings(), key: "SubagentStop"), ["say done"])
    }

    func testInstallKeepsUserCommandThatSharesAGroupWithHopet() throws {
        try writeSettings(mixedGroupSettings)

        try installer.install(.claudeCode)

        let groups = try hookGroups(in: readSettings(), key: "Stop")
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0] as NSDictionary, userPartOfMixedGroup)
        XCTAssertEqual(try hookCommands(in: readSettings(), key: "Stop"),
                       ["say done", "\(emitPath) --tool claude-code --event stop"])
    }

    func testRetiredHookIsOutdatedAndReinstallRemovesIt() throws {
        try installer.install(.claudeCode)
        try addRetiredNotificationHook(alongside: [])
        XCTAssertFalse(installer.isUpToDate(.claudeCode))

        try installer.install(.claudeCode)

        XCTAssertTrue(installer.isUpToDate(.claudeCode))
        let hooks = try XCTUnwrap(readSettings()["hooks"] as? [String: Any])
        XCTAssertNil(hooks["Notification"])
    }

    func testReinstallKeepsUserHooksUnderARetiredEvent() throws {
        try installer.install(.claudeCode)
        try addRetiredNotificationHook(alongside: ["say ping"])

        try installer.install(.claudeCode)

        XCTAssertTrue(installer.isUpToDate(.claudeCode))
        XCTAssertEqual(try hookCommands(in: readSettings(), key: "Notification"), ["say ping"])
    }

    func testInstallRefusesInvalidJSONAndLeavesFileUntouched() throws {
        let original = "{\"hooks\": {\"Stop\": [ // half-edited\n"
        try writeSettings(original)

        XCTAssertThrowsError(try installer.install(.claudeCode)) { error in
            XCTAssertTrue(error.localizedDescription.contains(settings.path))
        }

        XCTAssertEqual(try Data(contentsOf: settings), Data(original.utf8))
        XCTAssertNotNil(installer.lastInstallFailure)
    }

    func testInstallAbortsWhenBackupFails() throws {
        let original = "{\"model\": \"opus\"}"
        try writeSettings(original)
        try FileManager.default.setAttributes([.posixPermissions: 0o555],
                                              ofItemAtPath: settings.deletingLastPathComponent().path)

        XCTAssertThrowsError(try installer.install(.claudeCode)) { error in
            guard case HookInstallError.backupFailed = error else {
                return XCTFail("expected backupFailed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: settings), Data(original.utf8))
    }

    func testUninstallRemovesOnlyHopetHooks() throws {
        try writeSettings("""
        {"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}
        """)
        try installer.install(.claudeCode)

        try installer.uninstall(.claudeCode)

        XCTAssertFalse(installer.isInstalled(.claudeCode))
        let json = try readSettings()
        XCTAssertEqual(try hookCommands(in: json, key: "Stop"), ["say done"])
        XCTAssertEqual((json["hooks"] as? [String: Any])?.keys.sorted(), ["Stop"])
    }

    func testUninstallKeepsUserCommandThatSharesAGroupWithHopet() throws {
        try writeSettings(mixedGroupSettings)

        try installer.uninstall(.claudeCode)

        XCTAssertFalse(installer.isInstalled(.claudeCode))
        let groups = try hookGroups(in: readSettings(), key: "Stop")
        XCTAssertEqual(groups as NSArray, [userPartOfMixedGroup])
    }

    func testUninstallRefusesInvalidJSONAndLeavesFileUntouched() throws {
        let original = "not json"
        try writeSettings(original)

        XCTAssertThrowsError(try installer.uninstall(.claudeCode))
        XCTAssertEqual(try Data(contentsOf: settings), Data(original.utf8))
    }

    func testDoctorReportsRefusalReason() throws {
        try writeSettings("not json")
        XCTAssertThrowsError(try installer.install(.claudeCode))

        let report = HookDoctor.run(installer: installer)

        XCTAssertTrue(report.contains("✗ \(settings.path) could not be read as a JSON object"), report)
        XCTAssertTrue(report.contains("Last install refused:"), report)
    }

    func testDoctorReportsValidSettings() throws {
        try installer.install(.claudeCode)

        let report = HookDoctor.run(installer: installer)

        XCTAssertTrue(report.contains("✓ \(settings.path) exists and is valid"), report)
        XCTAssertFalse(report.contains("Last install refused:"), report)
    }

    // MARK: - Helpers

    /// One group holding a user command and a Hopet command, with keys of its own.
    private var mixedGroupSettings: String {
        """
        {"hooks": {"Stop": [{"matcher": "Bash", "note": "mine", "hooks": [
            {"type": "command", "command": "say done", "timeout": 5},
            {"type": "command", "command": "\(emitPath) --tool claude-code --event stop"}
        ]}]}}
        """
    }

    private let userPartOfMixedGroup: NSDictionary = [
        "matcher": "Bash",
        "note": "mine",
        "hooks": [["type": "command", "command": "say done", "timeout": 5]],
    ]

    private func writeSettings(_ text: String) throws {
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: settings)
    }

    /// Adds the `Notification` registration that earlier Hopet versions wrote (hooks-and-priority.md §1.1 note 1).
    private func addRetiredNotificationHook(alongside userCommands: [String]) throws {
        let retired = "\(emitPath) --tool claude-code --event permission_ask --require notification_type=permission_prompt"
        var json = try readSettings()
        var hooks = try XCTUnwrap(json["hooks"] as? [String: Any])
        hooks["Notification"] = (userCommands + [retired]).map { command in
            ["hooks": [["type": "command", "command": command]]]
        }
        json["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: json).write(to: settings)
    }

    private func readSettings() throws -> [String: Any] {
        let data = try Data(contentsOf: settings)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func hookGroups(in json: [String: Any], key: String) throws -> [[String: Any]] {
        let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])
        return try XCTUnwrap(hooks[key] as? [[String: Any]])
    }

    private func hookCommands(in json: [String: Any], key: String) throws -> [String] {
        try hookGroups(in: json, key: key).flatMap { entry in
            (entry["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        }
    }
}
