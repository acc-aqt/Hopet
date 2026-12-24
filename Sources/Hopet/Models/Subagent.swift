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

/// The subagents of one session and what is known about them.
public struct SubagentList: Codable, Hashable, Sendable {
    /// In start order, finished ones included until the next user prompt.
    public internal(set) var agents: [Subagent] = []
    /// Task descriptions by agent id. Kept apart from the rows, because a link can arrive before its agent's row
    /// and an agent can return after its row was removed.
    private var descriptions: [String: String] = [:]
    /// Agents known to be launched by the main agent itself rather than by another subagent.
    private(set) var idsLaunchedByMainAgent: Set<String> = []

    public init() {}

    public var runningCount: Int { agents.filter(\.isRunning).count }

    /// Display order: running agents first, each group with the oldest start on top.
    public var listed: [Subagent] {
        agents.filter(\.isRunning) + agents.filter { !$0.isRunning }
    }

    subscript(id: String) -> Subagent? { agents.first { $0.id == id } }

    /// Adds the agent, or marks a finished one as running again. Agents that already run keep their start time.
    mutating func markRunning(_ id: String, type: String, at timestamp: Date) {
        if let known = self[id] {
            guard !known.isRunning else { return }
            agents.removeAll { $0.id == id }
        }
        agents.append(Subagent(id: id, type: type, description: descriptions[id], startedAt: timestamp))
    }

    /// Ignores unknown ids: Claude Code also reports the stop of internal agents that never started for the user.
    mutating func markFinished(_ id: String, at timestamp: Date) {
        update(id) {
            guard $0.isRunning else { return }
            $0.finishedAt = timestamp
            $0.activity = nil
        }
    }

    /// Adds no row: the link can arrive before the agent's start or after its stop.
    mutating func describe(_ id: String, as description: String) {
        descriptions[id] = description
        update(id) { $0.description = description }
    }

    mutating func noteLaunchByMainAgent(_ id: String) {
        idsLaunchedByMainAgent.insert(id)
    }

    mutating func beginActivity(_ id: String, _ activity: String?) {
        update(id) { $0.activity = activity }
    }

    /// Agents can run several tools at once, so the end of another call keeps the shown one.
    mutating func endActivity(_ id: String, _ activity: String?) {
        update(id) { if $0.activity == activity { $0.activity = nil } }
    }

    mutating func noteEvent(_ id: String, at timestamp: Date) {
        update(id) { $0.lastEventAt = max($0.lastEventAt, timestamp) }
    }

    mutating func removeFinished() {
        agents.removeAll { !$0.isRunning }
    }

    fileprivate mutating func removeRunning(where shouldRemove: (Subagent) -> Bool) {
        agents.removeAll { $0.isRunning && shouldRemove($0) }
    }

    private mutating func update(_ id: String, _ change: (inout Subagent) -> Void) {
        guard let index = agents.firstIndex(where: { $0.id == id }) else { return }
        change(&agents[index])
    }
}

extension Session {
    /// Removes running agents whose stop event was lost. An agent with an open request is alive, however long the user takes.
    mutating func removeLostSubagents(where isLost: (Subagent) -> Bool) {
        let waitingIds = Set(pendingRequests.compactMap(\.agentId))
        subagents.removeRunning { !waitingIds.contains($0.id) && isLost($0) }
    }
}
