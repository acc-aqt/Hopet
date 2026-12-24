import Foundation

/// Glue that applies decoded StateEvents to the SessionRegistry.
/// All methods are @MainActor so the registry is only mutated on the main queue.
@MainActor
public final class EventRouter {
    private unowned let registry: SessionRegistry
    private let permissionPrompter: PermissionPrompter
    /// Listener soft-switch closure. When it returns false, EventRouter silently drops events from that tool;
    /// hook files are not touched - turning the toggle off in the Hooks tab mutes, turning it on restores.
    /// Injected by SceneRouter; reads ConfigStore.current.listeners.
    private let isToolListening: (AITool) -> Bool

    public init(
        registry: SessionRegistry,
        permissionPrompter: PermissionPrompter,
        isToolListening: @escaping (AITool) -> Bool = { _ in true }
    ) {
        self.registry = registry
        self.permissionPrompter = permissionPrompter
        self.isToolListening = isToolListening
    }

    /// Events that never touch a session: they are dropped, and a request among them is handed back to Claude.
    /// Subagent events are dropped too while their session has no bubble, so a dismissed bubble stays closed.
    /// See architecture.md §7.4.
    private func dropReason(_ event: StateEvent) -> String? {
        // hopet-emit's fallback for a missing session_id. It is new on every event, so nothing later could
        // resolve a session or card created for it.
        if event.sessionId.hasPrefix("anon-") { return "anonymous" }
        if event.isSubagent == true, !event.isSyncRequest, registry.session(event.sessionId) == nil {
            return "subagent-without-session"
        }
        return nil
    }

    /// Signals that the agent's open requests no longer wait for an answer in Hopet:
    /// - postToolUse: the tool for the last PermissionRequest actually ran (user allowed in the terminal).
    /// - error: the tool failed (including the user denying / cancelling in the terminal).
    /// - stop, stopFailure, subagentStop: the agent's turn ended, normally or by an API error.
    /// - userPrompt: a new turn started. An interrupted turn sends no stop event.
    /// - askUserResolved: AskUserQuestion has been answered (on either side).
    /// Subagent events release only the subagent's own requests.
    /// Runs before the state transition, because `completed` is skipped while a request is open.
    private func releaseSettledRequests(_ event: StateEvent) {
        switch event.event {
        case .postToolUse, .error, .stop, .stopFailure, .subagentStop, .userPrompt, .askUserResolved:
            permissionPrompter.releaseRequests(sessionId: event.sessionId, agentId: event.agentId)
        default:
            break
        }
    }

    /// Feeds a StateEvent directly.
    public func handle(_ event: StateEvent) {
        let sid = event.sessionId.hopetShortId
        let evt = event.event.rawValue
        // Listener soft switch: drop events when the user has turned off this tool's toggle in the Hooks tab.
        // Hooks remain registered in ~/.claude/settings.json; this only mutes.
        if !isToolListening(event.tool) {
            HopetLog.trace("skip", "reason=listener-off sid=\(sid) evt=\(evt) tool=\(event.tool.rawValue)")
            return
        }
        releaseSettledRequests(event)
        if let reason = dropReason(event) {
            HopetLog.trace("skip", "reason=\(reason) sid=\(sid) evt=\(evt) tool=\(event.tool.rawValue)")
            return
        }
        HopetLog.trace("event", "tool=\(event.tool.rawValue) evt=\(evt) sid=\(sid)")
        linkLaunchedSubagent(event)
        if event.isSubagent == true {
            // A request needs the user, so it also changes the state of its session.
            if event.isSyncRequest { handleStateEvent(event) }
            trackSubagent(event)
            registry.patch(event.sessionId) { $0.lastActivityAt = event.timestamp }
            return
        }
        switch event.event {
        case .sessionStart:
            handleSessionStart(event)
        case .sessionEnd:
            registry.remove(event.sessionId)
            registry.forgetSubagentListChoice(of: event.sessionId)
        default:
            handleStateEvent(event)
        }
        // Any event (except sessionEnd, which already removed it) refreshes the activity timestamp.
        if event.event != .sessionEnd {
            registry.patch(event.sessionId) { s in
                s.lastActivityAt = event.timestamp
            }
        }
    }

    /// Feeds raw JSON Data (from the socket) + the connection channel that can write a decision back.
    /// permission_ask events carrying a requestId hold the channel until the user decides in the bubble;
    /// on peer EOF the channel fires the disconnect callback registered by PermissionPrompter to clean up the UI.
    /// AskUserQuestion (tool_name == "AskUserQuestion") also comes in via the PermissionRequest hook
    /// and takes the structured elicitation path: the reply carries updatedInput.answers.
    ///
    /// A subagent's request carries its parent's session id, so it is processed like a request of the parent:
    /// the session changes state and the card attaches to its bubble.
    public func handleRaw(_ data: Data, channel: SocketServer.ClientChannel) {
        do {
            let raw = try Self.decoder.decode(StateEvent.self, from: data)
            // Listener soft switch: when toggled off, release the connection immediately so hopet-emit gets EOF and outputs `{}`;
            // Claude then uses its built-in UI (permission/askUser aren't lost) and the bubble stays completely silent.
            if !isToolListening(raw.tool) {
                HopetLog.trace("skip-raw",
                    "reason=listener-off tool=\(raw.tool.rawValue) evt=\(raw.event.rawValue) sid=\(raw.sessionId.hopetShortId)")
                channel.reply(nil)
                return
            }
            // In the hook protocol, AskUserQuestion is permission_ask + tool_name="AskUserQuestion".
            // Normalize it to .askUser at the router entry; downstream (state machine, enqueue branch) only looks at EventKind.
            let isAskUser = raw.event == .permissionAsk && isAskUserQuestion(raw)
            let event = isAskUser ? raw.normalized(event: .askUser) : raw

            handle(event)
            guard event.isSyncRequest, dropReason(event) == nil else {
                channel.reply(nil)
                return
            }
            // handle(_:) created the session if it was unknown, so the card always has a bubble.
            let sidShort = event.sessionId.hopetShortId
            let reqShort = event.requestId?.hopetShortId ?? "-"
            if event.event == .askUser {
                HopetLog.trace("askuser", "enqueue sid=\(sidShort) reqId=\(reqShort)")
                permissionPrompter.enqueueAskUser(event, channel: channel)
            } else {
                HopetLog.trace("perm", "enqueue sid=\(sidShort) reqId=\(reqShort)")
                permissionPrompter.enqueue(event, channel: channel)
            }
        } catch {
            HopetLog.trace("error", "decode StateEvent failed: \(error)")
            channel.reply(nil)
        }
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private func isAskUserQuestion(_ event: StateEvent) -> Bool {
        event.stringValue(forKey: "tool_name") == "AskUserQuestion"
    }

    // MARK: -

    /// Claude Code's built-in agent sends tool events and requests, but no start or stop, so its row would never finish.
    private static let untrackedAgentType = "web-fetch"

    /// Updates the row of the agent that sent the event. See architecture.md §7.4.
    private func trackSubagent(_ event: StateEvent) {
        guard let id = event.agentId else { return }
        let type = event.stringValue(forKey: "agent_type") ?? ""
        guard type != Self.untrackedAgentType else { return }
        let activity = Self.activity(of: event)
        registry.patch(event.sessionId, at: event.timestamp) { s in
            let known = s.subagents.first { $0.id == id }
            switch event.event {
            case .subagentStart:
                s.markSubagentRunning(id: id, type: type, at: event.timestamp)
            case .subagentStop:
                s.markSubagentFinished(id: id, at: event.timestamp)
            case .preToolUse, .permissionAsk, .askUser:
                // Hook processes overlap: a call from before the stop can arrive after it.
                if let finishedAt = known?.finishedAt, event.timestamp <= finishedAt { return }
                s.markSubagentRunning(id: id, type: type, at: event.timestamp)
                s.beginSubagentActivity(id: id, activity)
            case .postToolUse, .error, .askUserResolved:
                // The end of a call does not show that a finished agent works again.
                if known == nil { s.markSubagentRunning(id: id, type: type, at: event.timestamp) }
                s.endSubagentActivity(id: id, activity)
            default:
                break
            }
            s.noteSubagentEvent(id: id, at: event.timestamp)
        }
    }

    /// `hopet-emit` waits up to 5 s for the transcript before it sends the stop, so the task list is older than the
    /// event and can miss agents that started in the meantime.
    private static let backgroundTaskListMaxAge: TimeInterval = 10

    /// At the end of a main turn, Claude reports all tasks that go on in the background. A missing list says nothing
    /// about the agents, an empty one means that none is left. See architecture.md §7.4.
    private static func removeSubagentsMissingFromBackgroundTasks(_ event: StateEvent, in session: inout Session) {
        guard let tasks = event.anyValue(forKey: "background_tasks") as? [[String: Any]] else { return }
        let taskIds = Set(tasks.compactMap { $0["id"] as? String })
        // It is not documented that the task id of a teammate is its agent id. If one matches no agent, any row could be it.
        let agentIds = Set(session.subagents.map(\.id))
        let teammateIds = tasks.filter { $0["type"] as? String == "teammate" }.compactMap { $0["id"] as? String }
        guard agentIds.isSuperset(of: teammateIds) else { return }

        // The list leaves out a foreground agent that a listed agent launched, although it still works.
        let launchedByMain = session.agentIdsLaunchedByMainAgent
        let mayHaveNestedAgents = session.subagents.contains { $0.isRunning && taskIds.contains($0.id) }
        session.removeLostSubagents {
            !taskIds.contains($0.id)
                && (launchedByMain.contains($0.id) || !mayHaveNestedAgents)
                && event.timestamp.timeIntervalSince($0.startedAt) > backgroundTaskListMaxAge
        }
    }

    /// The tool name, with the file name for file tools or the start of the command for Bash.
    private static func activity(of event: StateEvent) -> String? {
        guard let toolName = event.stringValue(forKey: "tool_name") else { return nil }
        let path = event.stringValue(forKey: "tool_input.file_path")
            ?? event.stringValue(forKey: "tool_input.notebook_path")
        let command = toolName == "Bash" ? event.stringValue(forKey: "tool_input.command") : nil
        let target = path.map { ($0 as NSString).lastPathComponent } ?? command
        return [toolName, target].compactMap { $0 }
            .map { VisibleText.singleLine($0, limit: 100) }
            .joined(separator: ": ")
    }

    /// The Agent tool's response links the launched agent to the event's sender and to the task description.
    private func linkLaunchedSubagent(_ event: StateEvent) {
        guard event.event == .postToolUse,
              let launchedId = event.stringValue(forKey: "tool_response.agentId") else { return }
        let description = VisibleText.singleLine(event.stringValue(forKey: "tool_input.description") ?? "", limit: 100)
        registry.patch(event.sessionId) { s in
            if event.isSubagent != true { s.agentIdsLaunchedByMainAgent.insert(launchedId) }
            if !description.isEmpty { s.describeSubagent(id: launchedId, as: description) }
        }
    }

    /// Claude Code also runs UserPromptSubmit when a background agent reports back to its session.
    private static func isBackgroundTaskReport(_ prompt: String) -> Bool {
        prompt.hasPrefix("<task-notification>")
    }

    private func handleSessionStart(_ event: StateEvent) {
        var session = Session(
            id: event.sessionId,
            tool: event.tool,
            cwd: event.cwd ?? FileManager.default.currentDirectoryPath,
            terminalApp: event.terminalApp,
            terminalTty: event.terminalTty,
            terminalSessionId: event.terminalSessionId,
            startedAt: event.timestamp,
            currentState: .idle,
            stateSince: event.timestamp
        )
        // Compaction starts the session again in place, while its background agents keep working.
        if event.stringValue(forKey: "source") == "compact" {
            let previous = registry.session(event.sessionId)
            session.subagents = previous?.subagents ?? []
            session.subagentDescriptions = previous?.subagentDescriptions ?? [:]
            session.agentIdsLaunchedByMainAgent = previous?.agentIdsLaunchedByMainAgent ?? []
        }
        registry.upsert(session)
        pruneStaleSiblings(of: session)
    }

    /// If an old session already exists for the same (tool, cwd), treat it as a dead bubble whose session_end never arrived and clear it
    /// on the new session_start. Common reasons SessionEnd goes missing: the host was force-quit, Hopet start/stop was out of sync, or an IDE extension host reload
    /// gave the claude-code child process a new PID + new sid. Without clearing, the user would see "multiple bubbles for one session".
    ///
    /// But IDEs (Cursor) also support parallel chat panels in one project, and real terminals support concurrent tabs - we can't
    /// clear everything just because cwd / host match. The only criterion is "still alive": whether lastActivityAt is older than stalenessThreshold.
    /// State can't be the criterion - `idle` isn't terminal; it's the resting state of a live session between turns (responding →
    /// completed → idle), and a sibling panel that just answered drops to idle within seconds. Judging by terminal state would kill legitimate siblings.
    ///
    /// Running subagents also count as alive: one long command sends no events, and later subagent events
    /// would not bring the bubble back.
    private static let stalenessThreshold: TimeInterval = 90
    private func pruneStaleSiblings(of new: Session) {
        let now = Date()
        let victims = registry.activeSessions(of: new.tool).filter { other in
            guard other.id != new.id, other.cwd == new.cwd,
                  other.pendingRequests.isEmpty, other.runningSubagentCount == 0 else { return false }
            return now.timeIntervalSince(other.lastActivityAt) > Self.stalenessThreshold
        }
        for v in victims {
            let host = v.terminalTty.map { "tty=\($0)" } ?? "ide-embedded"
            let idle = Int(now.timeIntervalSince(v.lastActivityAt))
            HopetLog.trace("autoprune", "remove stale peer sid=\(v.id.hopetShortId) cwd=\(new.cwd) state=\(v.currentState.rawValue) idle=\(idle)s host=\(host) (replaced by sid=\(new.id.hopetShortId))")
            registry.remove(v.id)
        }
    }

    private func handleStateEvent(_ event: StateEvent) {
        // If the session doesn't exist (started externally + SessionStart skipped), create it on demand.
        // Only "start of flow" events (user_prompt / pre_tool_use / permission_ask / ask_user)
        // may cold-create a session; others (stop / stop_failure / error / post_tool_use / ask_user_resolved / session_end)
        // without a preceding pair are most likely late frames / manual emits / pollution - creating a session from nothing and immediately
        // going .completed/.idle would just show the user a baffling "zombie bubble". Such events are silently dropped when the session doesn't exist.
        if registry.session(event.sessionId) == nil {
            switch event.event {
            case .sessionStart, .userPrompt, .preToolUse, .permissionAsk, .askUser:
                break
            default:
                HopetLog.trace("skip",
                    "orphan evt=\(event.event.rawValue) sid=\(event.sessionId.hopetShortId) (no session)")
                return
            }
            let session = Session(
                id: event.sessionId,
                tool: event.tool,
                cwd: event.cwd ?? FileManager.default.currentDirectoryPath,
                terminalApp: event.terminalApp,
                startedAt: event.timestamp,
                currentState: .idle,
                stateSince: event.timestamp
            )
            registry.upsert(session)
        }

        // Update session fields with details carried by the event.
        registry.patch(event.sessionId, at: event.timestamp) { s in
            // A subagent can run in its own worktree; the bubble keeps showing its session's directory.
            if let cwd = event.cwd, event.isSubagent != true { s.cwd = cwd }
            // Terminal info: use the latest event that has a value (also fills in after an old session is restored).
            if let app = event.terminalApp { s.terminalApp = app }
            if let tty = event.terminalTty { s.terminalTty = tty }
            if let tsid = event.terminalSessionId { s.terminalSessionId = tsid }

            switch event.event {
            case .userPrompt:
                let prompt = event.stringValue(forKey: "prompt")
                let isReport = Self.isBackgroundTaskReport(prompt ?? "")
                if let snippet = prompt, !isReport {
                    s.lastPromptSnippet = String(snippet.prefix(256))
                    // Refresh the title on every prompt: the session title follows the current context instead of freezing on the first prompt.
                    // Otherwise, after several prompts, the bubble header would still show the start of the first one.
                    // In IDE mode, Claude Code prepends context blocks such as <ide_opened_file>/<ide_selection>/
                    // <system-reminder> to the prompt; a plain prefix(32) would
                    // grab tag content like "<ide_opened_file>The user opened" as the title.
                    // Strip all leading paired tag blocks before extracting the title, so it lands on what the user actually wrote.
                    let titleSource = Self.stripLeadingContextTags(snippet)
                    let basis = titleSource.isEmpty ? snippet : titleSource
                    s.title = String(basis.prefix(32))
                }
                // New turn: clear the previous turn's assistant ending so the "thinking" context
                // doesn't still show an irrelevant reply from minutes ago.
                s.lastAssistantMessage = nil
                if !isReport {
                    s.subagents.removeAll { !$0.isRunning }
                }
            case .askUser where !event.isSyncRequest:
                let q = event.stringValue(forKey: "tool_input.question")
                       ?? event.stringValue(forKey: "message")
                       ?? "Claude is waiting for your answer"
                s.pendingQuestion = q
            case .stop:
                Self.removeSubagentsMissingFromBackgroundTasks(event, in: &s)
                // hopet-emit has already extracted the last assistant text from the transcript and truncated it to 120 characters;
                // store it on the session for the default bubble's second line. An empty string counts as missing and becomes nil.
                if let msg = event.stringValue(forKey: "assistant_message") {
                    let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                    s.lastAssistantMessage = trimmed.isEmpty ? nil : trimmed
                    HopetLog.trace("stop", "sid=\(event.sessionId.hopetShortId) msg.len=\(trimmed.count) head=\"\(trimmed.prefix(32))\"")
                } else {
                    HopetLog.trace("stop", "sid=\(event.sessionId.hopetShortId) no assistant_message in payload")
                }
            default:
                break
            }
        }

        // The queue decides the state for a request that waits for a reply, see SessionStateMachine.shownState.
        if !event.isSyncRequest, let next = SessionStateMachine.nextState(
            from: registry.session(event.sessionId)?.mainAgentState ?? .idle,
            event: event.event
        ) {
            registry.transition(sessionId: event.sessionId, to: next, at: event.timestamp)
        }
    }

    /// Matches leading paired context blocks in the prompt (`<ide_selection>` / `<system-reminder>`, etc.).
    /// This is a manual copy of the same-named helper in `Sources/hopet-emit/main.swift` - AGENTS.md §2.1
    /// forbids hopet-emit from depending on main App symbols, so both copies must be changed together.
    private static let leadingContextTagRegex: NSRegularExpression = {
        let pattern = "\\A\\s*<([A-Za-z][A-Za-z0-9_-]*)(?:\\s[^>]*)?>[\\s\\S]*?</\\1>\\s*"
        return try! NSRegularExpression(pattern: pattern)
    }()

    /// Repeatedly strips leading paired context tag blocks from the prompt and returns what the user actually wrote.
    /// Returns an empty string if it's all tags or nothing remains; the caller decides whether to fall back to the original.
    static func stripLeadingContextTags(_ raw: String) -> String {
        var s = raw
        while true {
            let range = NSRange(s.startIndex..., in: s)
            guard let match = leadingContextTagRegex.firstMatch(in: s, range: range),
                  match.range.location == 0,
                  let r = Range(match.range, in: s)
            else { break }
            s = String(s[r.upperBound...])
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
