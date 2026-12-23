import XCTest
@testable import Hopet

/// Runs `HookSetup` against temporary files and an in-memory config, so no test touches `~/.claude` or `~/.hopet`.
@MainActor
final class HookSetupTests: XCTestCase {
    private var dir: URL!
    private var settings: URL!
    private var installer: HookInstaller!
    private var saved: [HopetConfig] = []
    private var emitBinaryPreparations = 0

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hopet-setup-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        settings = dir.appendingPathComponent("settings.json")
        installer = HookInstaller(settingsURL: settings, emitPath: "/tmp/.hopet/bin/hopet-emit")
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: dir)
    }

    func testLaunchAfterUninstallLeavesSettingsUnchanged() throws {
        let setup = makeSetup()
        setup.refreshAtLaunch()
        XCTAssertTrue(installer.isInstalled(.claudeCode))

        setup.uninstall()
        XCTAssertFalse(installer.isInstalled(.claudeCode))
        let afterUninstall = try Data(contentsOf: settings)

        makeSetup(config: try XCTUnwrap(saved.last)).refreshAtLaunch()

        XCTAssertEqual(try Data(contentsOf: settings), afterUninstall)
    }

    func testLaunchAddsSubagentHooksToAnOlderInstallationUnlessUninstalled() throws {
        let older = Data("""
        {"hooks": {"Stop": [{"hooks": [
            {"type": "command", "command": "/tmp/.hopet/bin/hopet-emit --tool claude-code --event stop"}
        ]}]}}
        """.utf8)

        try older.write(to: settings)
        makeSetup(config: HopetConfig(hooksEnabled: false)).refreshAtLaunch()
        XCTAssertEqual(try Data(contentsOf: settings), older)

        makeSetup().refreshAtLaunch()
        let text = try String(contentsOf: settings, encoding: .utf8)
        XCTAssertTrue(text.contains("--event subagent_start"))
        XCTAssertTrue(text.contains("--event subagent_stop"))
    }

    func testInstallAfterUninstallRestoresHooksAndLaterRefreshes() throws {
        let setup = makeSetup(config: HopetConfig(hooksEnabled: false))

        setup.install()

        XCTAssertTrue(installer.isUpToDate(.claudeCode))
        XCTAssertEqual(emitBinaryPreparations, 1)
        XCTAssertNil(setup.failure)
        XCTAssertEqual(saved.last?.hooksEnabled, true)

        try FileManager.default.removeItem(at: settings)
        makeSetup(config: try XCTUnwrap(saved.last)).refreshAtLaunch()
        XCTAssertTrue(installer.isUpToDate(.claudeCode))
    }

    func testFailedUninstallKeepsFileAndChoiceAndReportsWhy() throws {
        try Data("not json".utf8).write(to: settings)
        let setup = makeSetup()

        setup.uninstall()

        XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), "not json")
        XCTAssertTrue(saved.isEmpty)
        XCTAssertEqual(setup.failure?.action, .uninstall)
        XCTAssertTrue(setup.failure?.reason.contains(settings.path) ?? false)
    }

    func testFailedInstallKeepsFileAndChoiceAndReportsWhy() throws {
        try Data("not json".utf8).write(to: settings)
        let setup = makeSetup(config: HopetConfig(hooksEnabled: false))

        setup.install()

        XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), "not json")
        XCTAssertTrue(saved.isEmpty)
        XCTAssertEqual(setup.failure?.action, .install)
        XCTAssertTrue(setup.failure?.reason.contains(settings.path) ?? false)
    }

    func testInstallWithoutEmitBinaryRegistersNothing() {
        let setup = HookSetup(
            installer: installer,
            configStore: ConfigStore(initial: HopetConfig(hooksEnabled: false), save: { self.saved.append($0) }),
            prepareEmitBinary: { throw HookInstallError.emitBinaryMissing(path: "/tmp/hopet-emit") }
        )

        setup.install()

        XCTAssertFalse(FileManager.default.fileExists(atPath: settings.path))
        XCTAssertTrue(saved.isEmpty)
        XCTAssertEqual(setup.failure?.action, .install)
    }

    func testRefusedInstallAtLaunchIsReportedUntilAnActionSucceeds() throws {
        try Data("not json".utf8).write(to: settings)
        let setup = makeSetup()

        setup.refreshAtLaunch()
        XCTAssertEqual(setup.failure?.action, .install)

        try Data("{}".utf8).write(to: settings)
        setup.uninstall()
        XCTAssertNil(setup.failure)
        XCTAssertNil(installer.lastInstallFailure)
    }

    func testChoiceIsIndependentOfTheListenerToggle() throws {
        let setup = makeSetup(config: HopetConfig(listeners: .init(claudeCode: false)))
        setup.refreshAtLaunch()
        XCTAssertTrue(installer.isInstalled(.claudeCode))

        setup.uninstall()
        XCTAssertEqual(saved.last, HopetConfig(listeners: .init(claudeCode: false), hooksEnabled: false))
    }

    private func makeSetup(config: HopetConfig = .default) -> HookSetup {
        HookSetup(
            installer: installer,
            configStore: ConfigStore(initial: config, save: { self.saved.append($0) }),
            prepareEmitBinary: { self.emitBinaryPreparations += 1 }
        )
    }
}
