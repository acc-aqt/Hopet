import CoreGraphics
import Foundation

/// Source of truth for user preferences, persisted at `HopetPaths.configFile` (`~/.hopet/config.json`).
/// See preferences.md §4.3.
public struct HopetConfig: Codable, Equatable, Sendable {
    public var version: Int
    public var appearance: Appearance
    public var activeThemeId: String
    public var listeners: Listeners
    /// Whether launch keeps Hopet's hooks installed; false once the user uninstalled them in the Hooks tab.
    /// Independent of `listeners`. See features.md §5.2.
    public var hooksEnabled: Bool
    /// Bottom-left origin of the pet window where the user last dropped it, in global screen coordinates.
    /// nil until the first drag. See features.md §3.3.2.
    public var petPosition: CGPoint?

    public init(
        version: Int = 1,
        appearance: Appearance = .system,
        activeThemeId: String = "hopi.default",
        listeners: Listeners = .init(),
        hooksEnabled: Bool = true,
        petPosition: CGPoint? = nil
    ) {
        self.version = version
        self.appearance = appearance
        self.activeThemeId = activeThemeId
        self.listeners = listeners
        self.hooksEnabled = hooksEnabled
        self.petPosition = petPosition
    }

    public static let `default` = HopetConfig()

    public enum Appearance: String, Codable, CaseIterable, Sendable {
        case light, dark, system
    }

    /// Listener soft switch (compromise mute). Toggling does not touch hook files;
    /// off only makes EventRouter silently drop events and SceneRouter clear bubbles with no pending decision.
    /// Bubbles with a pending decision stay until the user resolves them. Uninstalling the hooks is a separate choice, see `hooksEnabled`.
    /// See preferences.md §11.6.
    public struct Listeners: Codable, Equatable, Sendable {
        public var claudeCode: Bool

        public init(claudeCode: Bool = true) {
            self.claudeCode = claudeCode
        }

        /// `.custom` defaults to enabled, matching the EventRouter fallback: tools unknown to v0.1
        /// are not soft-muted, so future tools don't silently drop events. The Hooks tab has no toggle for it.
        public subscript(tool: AITool) -> Bool {
            get {
                switch tool {
                case .claudeCode: return claudeCode
                case .custom:     return true
                }
            }
            set {
                switch tool {
                case .claudeCode: claudeCode = newValue
                case .custom:     break
                }
            }
        }
    }
}

extension HopetConfig {
    /// A missing or invalid field falls back to its own default, so one bad value never resets the others.
    /// An unknown version falls back entirely to defaults. See preferences.md §4.3.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = HopetConfig.default
        let version = container.decode(.version, or: defaults.version)
        guard version == defaults.version else {
            HopetLog.warn("HopetConfig: unknown version \(version), fallback to default.")
            self = defaults
            return
        }
        self.init(
            version: version,
            appearance: container.decode(.appearance, or: defaults.appearance),
            activeThemeId: container.decode(.activeThemeId, or: defaults.activeThemeId),
            listeners: container.decode(.listeners, or: defaults.listeners),
            hooksEnabled: container.decode(.hooksEnabled, or: defaults.hooksEnabled),
            petPosition: container.decode(.petPosition, or: defaults.petPosition)
        )
    }

    /// Reads `~/.hopet/config.json`. Falls back to defaults if the file is missing or not a JSON object; never throws.
    public static func load() -> HopetConfig {
        let url = HopetPaths.configFile
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return .default
        }
        do {
            return try JSONDecoder().decode(HopetConfig.self, from: data)
        } catch {
            HopetLog.warn("HopetConfig: decode failed, fallback to default: \(error)")
            return .default
        }
    }

    /// Writes synchronously. Failures only warn, never throw - the in-memory value takes precedence over disk availability.
    public func save() {
        let url = HopetPaths.configFile
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(self)
            try data.write(to: url, options: .atomic)
        } catch {
            HopetLog.warn("HopetConfig: save failed: \(error)")
        }
    }
}

private extension KeyedDecodingContainer {
    func decode<T: Decodable>(_ key: Key, or fallback: T) -> T {
        do {
            return try decodeIfPresent(T.self, forKey: key) ?? fallback
        } catch {
            HopetLog.warn("HopetConfig: invalid \(key.stringValue), using its default: \(error)")
            return fallback
        }
    }
}
