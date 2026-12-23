import Combine
import Foundation

/// Applies the user's choice to have Hopet's hooks installed or not, and remembers it in `HopetConfig.hooksEnabled`.
/// See features.md §5.
@MainActor
public final class HookSetup: ObservableObject {
    public enum Action: String {
        case install, uninstall
    }

    public struct Failure: Equatable {
        public let action: Action
        public let reason: String
    }

    /// Why the most recent action failed; `nil` once an action succeeds.
    @Published public private(set) var failure: Failure?

    public let installer: HookInstaller
    private let configStore: ConfigStore
    private let prepareEmitBinary: () throws -> Void

    public init(
        installer: HookInstaller,
        configStore: ConfigStore,
        prepareEmitBinary: (() throws -> Void)? = nil
    ) {
        self.installer = installer
        self.configStore = configStore
        self.prepareEmitBinary = prepareEmitBinary ?? installer.ensureEmitBinary
    }

    /// Installs missing hooks and replaces those of an older version, unless the user uninstalled them.
    /// Up-to-date hooks are left alone, so launches do not pile up backups.
    public func refreshAtLaunch() {
        guard configStore.current.hooksEnabled else { return }
        let outdated = AITool.recognized.filter { !installer.isUpToDate($0) }
        guard !outdated.isEmpty else { return }
        perform(.install) { try installHooks(for: outdated) }
    }

    public func install() {
        perform(.install) {
            try installHooks(for: AITool.recognized)
            configStore.update { $0.hooksEnabled = true }
        }
    }

    /// Removes only the hooks. Sessions, pending requests and `~/.hopet` stay, because running Claude sessions
    /// may still call `hopet-emit`.
    public func uninstall() {
        perform(.uninstall) {
            for tool in AITool.recognized {
                try installer.uninstall(tool)
            }
            configStore.update { $0.hooksEnabled = false }
        }
    }

    private func installHooks(for tools: [AITool]) throws {
        try prepareEmitBinary()
        for tool in tools {
            try installer.install(tool)
        }
    }

    private func perform(_ action: Action, _ work: () throws -> Void) {
        do {
            try work()
            failure = nil
            HopetLog.info("hook \(action.rawValue) done.")
        } catch {
            failure = Failure(action: action, reason: error.localizedDescription)
            HopetLog.warn("hook \(action.rawValue) failed: \(error)")
        }
    }
}
