import XCTest
@testable import Hopet

final class HopetConfigTests: XCTestCase {
    func testConfigWrittenBeforePetPositionStillDecodes() throws {
        let json = """
        {"version":1,"appearance":"dark","activeThemeId":"custom.theme","listeners":{"claudeCode":false}}
        """
        let config = try JSONDecoder().decode(HopetConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.activeThemeId, "custom.theme")
        XCTAssertEqual(config.appearance, .dark)
        XCTAssertNil(config.petPosition)
    }

    func testPetPositionRoundTrips() throws {
        let config = HopetConfig(petPosition: CGPoint(x: 120, y: 340))
        let decoded = try JSONDecoder().decode(HopetConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.petPosition, CGPoint(x: 120, y: 340))
    }

    func testInvalidAppearanceResetsOnlyAppearance() throws {
        let config = try decode("""
        {"version":1,"appearance":"sepia","activeThemeId":"custom.theme","listeners":{"claudeCode":false},"petPosition":[120,340]}
        """)
        XCTAssertEqual(config, HopetConfig(
            appearance: .system,
            activeThemeId: "custom.theme",
            listeners: .init(claudeCode: false),
            petPosition: CGPoint(x: 120, y: 340)
        ))
    }

    func testMissingFieldsUseTheirDefaultsAndKeepTheRest() throws {
        XCTAssertEqual(try decode("{}"), .default)
        XCTAssertEqual(
            try decode(#"{"activeThemeId":"custom.theme"}"#),
            HopetConfig(activeThemeId: "custom.theme")
        )
        XCTAssertEqual(
            try decode(#"{"version":1,"appearance":"dark","listeners":{}}"#),
            HopetConfig(appearance: .dark, listeners: .init(claudeCode: true))
        )
    }

    func testInvalidPetPositionResetsOnlyPetPosition() throws {
        for value in ["\"left\"", "[120]", "{\"x\":120}", "null"] {
            XCTAssertEqual(
                try decode(#"{"version":1,"activeThemeId":"custom.theme","petPosition":\#(value)}"#),
                HopetConfig(activeThemeId: "custom.theme"),
                value
            )
        }
    }

    func testInvalidListenersResetOnlyListeners() throws {
        for value in ["\"off\"", "{\"claudeCode\":\"off\"}"] {
            XCTAssertEqual(
                try decode(#"{"version":1,"appearance":"dark","activeThemeId":"custom.theme","listeners":\#(value)}"#),
                HopetConfig(appearance: .dark, activeThemeId: "custom.theme"),
                value
            )
        }
    }

    func testUninstalledHooksChoiceRoundTrips() throws {
        let config = HopetConfig(hooksEnabled: false)
        let decoded = try JSONDecoder().decode(HopetConfig.self, from: JSONEncoder().encode(config))
        XCTAssertFalse(decoded.hooksEnabled)
    }

    func testMissingOrInvalidHooksEnabledMeansEnabledAndKeepsTheRest() throws {
        for field in ["", #","hooksEnabled":"no""#, #","hooksEnabled":null"#] {
            let config = try decode(#"{"version":1,"appearance":"dark","listeners":{"claudeCode":false}\#(field)}"#)
            XCTAssertTrue(config.hooksEnabled, field)
            XCTAssertEqual(config.appearance, .dark, field)
            XCTAssertFalse(config.listeners.claudeCode, field)
        }
    }

    func testUnknownVersionYieldsFullDefaults() throws {
        let config = try decode("""
        {"version":2,"appearance":"dark","activeThemeId":"custom.theme","listeners":{"claudeCode":false},"petPosition":[120,340]}
        """)
        XCTAssertEqual(config, .default)
    }

    func testLegacyKeysAreIgnored() throws {
        let config = try decode("""
        {"version":1,"activeThemeId":"custom.theme","listeners":{"claudeCode":false,"codex":true},"bindings":[]}
        """)
        XCTAssertEqual(config, HopetConfig(activeThemeId: "custom.theme", listeners: .init(claudeCode: false)))
    }

    private func decode(_ json: String) throws -> HopetConfig {
        try JSONDecoder().decode(HopetConfig.self, from: Data(json.utf8))
    }
}
