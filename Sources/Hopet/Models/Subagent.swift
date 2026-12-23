import Foundation

/// A subagent or in-process teammate of a session. See architecture.md §7.4.
public struct Subagent: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var type: String
    public var startedAt: Date
    /// nil while the agent is running.
    public var finishedAt: Date?
    /// Drives the cleanup of agents whose stop event was lost.
    public var lastEventAt: Date

    public init(id: String, type: String, startedAt: Date, finishedAt: Date? = nil) {
        self.id = id
        self.type = type
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.lastEventAt = startedAt
    }

    public var isRunning: Bool { finishedAt == nil }

    /// Time since the start; stands still once the agent has finished.
    public func elapsedDescription(now: Date) -> String {
        Session.humanDuration(max(0, Int((finishedAt ?? now).timeIntervalSince(startedAt))))
    }
}

extension Session {
    public var runningSubagentCount: Int { subagents.filter(\.isRunning).count }

    /// Display order: running agents first, each group with the oldest start on top.
    public var listedSubagents: [Subagent] {
        subagents.filter(\.isRunning) + subagents.filter { !$0.isRunning }
    }

    /// Adds the agent, or marks a finished one as running again. Agents that already run keep their start time.
    mutating func markSubagentRunning(id: String, type: String, at timestamp: Date) {
        if let index = subagents.firstIndex(where: { $0.id == id }) {
            guard !subagents[index].isRunning else { return }
            subagents.remove(at: index)
        }
        subagents.append(Subagent(id: id, type: type, startedAt: timestamp))
    }

    /// Ignores unknown ids: Claude Code also reports the stop of internal agents that never started for the user.
    mutating func markSubagentFinished(id: String, at timestamp: Date) {
        guard let index = subagents.firstIndex(where: { $0.id == id && $0.isRunning }) else { return }
        subagents[index].finishedAt = timestamp
    }

    mutating func noteSubagentEvent(id: String, at timestamp: Date) {
        guard let index = subagents.firstIndex(where: { $0.id == id }) else { return }
        subagents[index].lastEventAt = max(subagents[index].lastEventAt, timestamp)
    }

    /// Removes running agents whose stop event was lost. An agent with an open request is alive, however long the user takes.
    mutating func removeLostSubagents(where isLost: (Subagent) -> Bool) {
        let waitingIds = Set(pendingRequests.compactMap(\.agentId))
        subagents.removeAll { $0.isRunning && !waitingIds.contains($0.id) && isLost($0) }
    }
}
