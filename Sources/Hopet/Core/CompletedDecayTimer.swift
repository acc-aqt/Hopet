import Foundation

/// Demotes completed → idle after 2s, and prunes stale sessions and subagents (default: 10 minutes without events).
@MainActor
public final class CompletedDecayTimer {
    private unowned let registry: SessionRegistry
    private var timer: Timer?

    public init(registry: SessionRegistry) {
        self.registry = registry
    }

    public func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Staleness threshold: a session or running subagent with no events for longer than this is considered a zombie.
    /// Some hosts (e.g. the VS Code Claude extension) never send SessionEnd, so sessions pile up; keep this threshold tight.
    private let staleThreshold: TimeInterval = 600  // 10 min

    private func tick() {
        let now = Date()
        for (id, session) in registry.sessions {
            // completed → idle after 2s
            if session.currentState == .completed,
               now.timeIntervalSince(session.stateSince) >= 2 {
                registry.transition(sessionId: id, to: .idle, at: now)
            }

            removeQuietSubagents(of: id, now: now)
            guard let session = registry.session(id) else { continue }

            // No events for a long time → remove (based on lastActivityAt, no longer stateSince).
            // An open request means Claude is waiting for the user, however long that takes.
            if session.pendingRequests.isEmpty,
               now.timeIntervalSince(session.lastActivityAt) >= staleThreshold {
                registry.remove(id)
            }
        }
    }

    /// Counts as activity of the session: events of a subagent do not bring back a removed session,
    /// so an agent inside a long command could otherwise never return. See architecture.md §7.4.
    private func removeQuietSubagents(of sessionId: String, now: Date) {
        registry.patch(sessionId, at: now) { s in
            let count = s.subagents.agents.count
            s.removeLostSubagents { now.timeIntervalSince($0.lastEventAt) >= staleThreshold }
            if s.subagents.agents.count < count { s.lastActivityAt = now }
        }
    }
}
