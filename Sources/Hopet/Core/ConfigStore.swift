import Combine
import Foundation

/// Runtime container for preferences: holds the current `HopetConfig` and persists on every write.
/// See preferences.md §6.2.
@MainActor
public final class ConfigStore: ObservableObject {
    @Published public private(set) var current: HopetConfig

    private let save: (HopetConfig) -> Void

    public init(initial: HopetConfig = .load(), save: @escaping (HopetConfig) -> Void = { $0.save() }) {
        self.current = initial
        self.save = save
    }

    /// Mutates the config via a closure and persists it; skipped when the value is unchanged. A failed write
    /// does not roll back the in-memory value (AGENTS.md §2.3: error handling only at system boundaries).
    public func update(_ mutate: (inout HopetConfig) -> Void) {
        var next = current
        mutate(&next)
        guard next != current else { return }
        current = next
        save(next)
    }
}
