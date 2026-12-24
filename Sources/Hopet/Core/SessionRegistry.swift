import Foundation
import Combine

/// Registry of all active sessions. Thread-safe (@MainActor, paired with the Combine UI pipeline).
@MainActor
public final class SessionRegistry: ObservableObject {
    @Published public private(set) var sessions: [String: Session] = [:]
    /// The single global pet (since v0.x, all AI tools share one).
    @Published public private(set) var pet: PetInstance
    /// Ids of the sessions whose subagent list the user expanded. Kept apart from `Session`, because the choice
    /// outlives a dismissed bubble and lasts until the session ends or Hopet quits.
    @Published public private(set) var expandedSubagentLists: Set<String> = []

    /// Fine-grained change broadcast for "single session state changed / added / removed".
    public let mutations = PassthroughSubject<Mutation, Never>()

    public enum Mutation: Sendable {
        case added(sessionId: String, tool: AITool)
        case stateChanged(sessionId: String, tool: AITool, from: PetState, to: PetState)
        case removed(sessionId: String, tool: AITool)
        /// Something other than the shown state changed.
        case fieldsUpdated(sessionId: String)
    }

    public init() {
        self.pet = PetInstance()
    }

    // MARK: - Mutations

    /// Replacing a session removes the old one first, so that its open requests are handed back.
    public func upsert(_ session: Session) {
        remove(session.id)
        var session = session
        session.refreshShownState(at: session.stateSince)
        sessions[session.id] = session
        HopetLog.trace("reg+", "added sid=\(session.id.hopetShortId) tool=\(session.tool.rawValue) cwd=\(session.cwdLastComponent)")
        mutations.send(.added(sessionId: session.id, tool: session.tool))
    }

    /// `PermissionPrompter` answers the broadcast by handing the session's open requests back to Claude.
    public func remove(_ sessionId: String) {
        guard let s = sessions.removeValue(forKey: sessionId) else { return }
        HopetLog.trace("reg-", "removed sid=\(sessionId.hopetShortId) tool=\(s.tool.rawValue)")
        mutations.send(.removed(sessionId: sessionId, tool: s.tool))
    }

    /// Moves the main agent to a new state. The session shows it unless open requests or running subagents
    /// say otherwise, see `SessionStateMachine.shownState`.
    public func transition(sessionId: String, to newState: PetState, at timestamp: Date = Date()) {
        patch(sessionId, at: timestamp) { $0.mainAgentState = newState }
    }

    /// Changes the request queue. The first request decides the shown state; see architecture.md §7.2.
    public func updateRequests(_ sessionId: String, _ mutate: (inout [PendingRequest]) -> Void) {
        guard let s = sessions[sessionId] else { return }
        var requests = s.pendingRequests
        mutate(&requests)
        guard requests != s.pendingRequests else { return }

        let settledAgentIds = s.pendingRequests.filter { !requests.contains($0) }.compactMap(\.agentId)
        let now = Date()
        patch(sessionId, at: now) {
            $0.pendingRequests = requests
            // Without this, a session or agent answered after a long wait would be cleaned up as stale at once.
            $0.lastActivityAt = now
            for id in settledAgentIds { $0.noteSubagentEvent(id: id, at: now) }
        }
    }

    /// Every change of a session goes through here, so the shown state always follows the main agent,
    /// the subagents and the open requests. `timestamp` is when a new shown state began.
    public func patch(_ sessionId: String, at timestamp: Date = Date(), _ block: (inout Session) -> Void) {
        guard let original = sessions[sessionId] else { return }
        var s = original
        block(&s)
        s.refreshShownState(at: timestamp)
        guard s != original else { return }
        sessions[sessionId] = s

        let (old, new) = (original.currentState, s.currentState)
        if old == new {
            mutations.send(.fieldsUpdated(sessionId: sessionId))
        } else {
            HopetLog.trace("state", "sid=\(sessionId.hopetShortId) \(old.rawValue) → \(new.rawValue)")
            mutations.send(.stateChanged(sessionId: sessionId, tool: s.tool, from: old, to: new))
        }
    }

    public func toggleSubagentList(of sessionId: String) {
        expandedSubagentLists.formSymmetricDifference([sessionId])
    }

    public func forgetSubagentListChoice(of sessionId: String) {
        guard expandedSubagentLists.contains(sessionId) else { return }
        expandedSubagentLists.remove(sessionId)
    }

    /// Active sessions of the same tool. `EventRouter.pruneStaleSiblings` etc. judge "dead sessions in the same directory" per tool.
    public func activeSessions(of tool: AITool) -> [Session] {
        sessions.values.filter { $0.tool == tool }
    }

    /// All active sessions (across tools). Consumed by PetAggregator / PetStageView.
    public var activeSessions: [Session] {
        Array(sessions.values)
    }

    public func session(_ id: String) -> Session? { sessions[id] }

    // MARK: - Pet aggregation hook

    public func updatePet(_ mutate: (inout PetInstance) -> Void) {
        var p = pet
        mutate(&p)
        pet = p
    }
}
