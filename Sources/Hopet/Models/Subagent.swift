import Foundation

/// A subagent or in-process teammate of a session. See architecture.md §7.4.
public struct Subagent: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var type: String
    /// What the agent was asked to do; nil until the hooks link the Agent tool call to its id.
    public var description: String?
    /// The running tool call, such as "Bash: swift test"; nil between calls.
    public var activity: String?
    public var startedAt: Date
    /// nil while the agent is running.
    public var finishedAt: Date?
    /// Drives the cleanup of agents whose stop event was lost.
    public var lastEventAt: Date

    public init(id: String, type: String, description: String? = nil, activity: String? = nil,
                startedAt: Date, finishedAt: Date? = nil) {
        self.id = id
        self.type = type
        self.description = description
        self.activity = activity
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.lastEventAt = startedAt
    }

    public var isRunning: Bool { finishedAt == nil }

    public var displayName: String { description ?? (type.isEmpty ? "agent" : type) }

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
        subagents.append(Subagent(
            id: id, type: type, description: subagentDescriptions[id], startedAt: timestamp
        ))
    }

    /// Adds no row: the link can arrive before the agent's start or after its stop.
    mutating func describeSubagent(id: String, as description: String) {
        subagentDescriptions[id] = description
        guard let index = subagents.firstIndex(where: { $0.id == id }) else { return }
        subagents[index].description = description
    }

    /// Ignores unknown ids: Claude Code also reports the stop of internal agents that never started for the user.
    mutating func markSubagentFinished(id: String, at timestamp: Date) {
        guard let index = subagents.firstIndex(where: { $0.id == id && $0.isRunning }) else { return }
        subagents[index].finishedAt = timestamp
        subagents[index].activity = nil
    }

    mutating func beginSubagentActivity(id: String, _ activity: String?) {
        guard let index = subagents.firstIndex(where: { $0.id == id }) else { return }
        subagents[index].activity = activity
    }

    /// Agents can run several tools at once, so the end of another call keeps the shown one.
    mutating func endSubagentActivity(id: String, _ activity: String?) {
        guard let index = subagents.firstIndex(where: { $0.id == id && $0.activity == activity }) else { return }
        subagents[index].activity = nil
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
