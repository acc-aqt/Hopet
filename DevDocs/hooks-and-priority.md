# Hopet Hook Mapping and State Priority

> Data source for the §1 hook list: [Claude Code Hooks official documentation](https://code.claude.com/docs/en/hooks) (fetched 2026-04-26)

This file explains how Hopet uses the Claude Code hooks and why states rank the way they do. It extends the state machine ([architecture.md §7](./architecture.md#7-session-state-machine)) and the IPC protocol ([architecture.md §8](./architecture.md#8-appendix-a-ipc-protocol)). Which Swift symbol owns which fact is listed in §4. Covered here:

1. The full list of Claude Code hook events and their semantics
2. Hopet's handling strategy for each hook (subscribe / ignore / which `EventKind` it routes to)
3. The priority ordering of `PetState` (used to aggregate multiple sessions → single pet state)
4. The concrete rules and edge cases of the state aggregation algorithm

---

## 1. Complete Set of Claude Code Hooks

The table below lists every hook Claude Code publishes, per the official docs, and marks how Hopet handles it. For the subscribed hooks, `HookScriptTemplates.claudeHooks(emitPath:)` owns the registration and its flags.

| # | Hook name | When it fires | Key stdin fields | Can block? | Hopet v0.1 |
| -- | --- | --- | --- | --- | --- |
| 1 | `SessionStart` | Session starts or resumes | `source` (startup/resume/clear/compact), `model` | No | ✅ registered → `session_start`. After a compaction the session goes on, any other start replaces it; see [architecture.md §7.2](./architecture.md#72-transition-rationale) |
| 2 | `SessionEnd` | Session terminates | `reason` (clear/resume/logout/prompt_input_exit/...) | No | ✅ registered → `session_end` (removes the session with its bubble; open requests go back to Claude) |
| 3 | `UserPromptSubmit` | User submits a prompt | `prompt` text | ✅ can block | ✅ registered → `user_prompt` (does not block, observe only). Also fires when a background subagent reports back; see [architecture.md §7.4](./architecture.md#74-subagent-events) |
| 4 | `UserPromptExpansion` | Slash command expansion | `command_name`, `expansion_type`, `command_args` | ✅ | ⛔ not subscribed in v0.1 |
| 5 | `PreToolUse` | Before a tool call | `tool_name`, `tool_input`, `tool_use_id` | ✅ allow/deny/ask/defer | ✅ registered (routes AskUserQuestion → `ask_user`, others → `pre_tool_use`). The `tool_input` of `SubagentHandback` is an agent's report and is not forwarded, whatever the hook, see [architecture.md §8.4.3](./architecture.md#843-the-payload-allow-list) |
| 6 | `PermissionRequest` | Permission dialog appears | `tool_name`, `tool_input`, `permission_suggestions` | ✅ allow/deny | ✅ registered → `permission_ask` |
| 7 | `PermissionDenied` | Auto-denied in auto mode | `tool_name`, `tool_input` | No | ⛔ not subscribed in v0.1 (v0.2 may consider a separate animation) |
| 8 | `PostToolUse` | Tool succeeded | `tool_name`, `tool_input`, `tool_response`, `duration_ms` | ✅ block/feedback | ✅ registered (routes AskUserQuestion → `ask_user_resolved`, others → `post_tool_use`). Of `tool_response`, only the `agentId` of the `Agent` tool is forwarded, see [architecture.md §8.4.3](./architecture.md#843-the-payload-allow-list) |
| 9 | `PostToolUseFailure` | Tool failed | `tool_name`, `tool_input`, `error`, `is_interrupt`, `duration_ms` | No | ✅ registered → `error` (releases the agent's open requests, no state change; see §1.1 note 2) |
| 10 | `PostToolBatch` | A batch of parallel tools completed | (batch metadata) | ✅ | ⛔ not subscribed in v0.1 |
| 11 | `Notification` | A notification is sent | `notification_type` | No | ⛔ not subscribed. Formerly used as a compatibility fallback for `PermissionRequest`, but in actual Claude versions both hooks fire concurrently, delivering the same permission event twice; now only `PermissionRequest` is trusted, and without it we degrade to no bubble. |
| 12 | `SubagentStart` | Subagent starts or resumes, or an in-process teammate handles a message; not sent for the built-in `web-fetch` agent, and neither is `SubagentStop` | `agent_id`, `agent_type` | No | ✅ registered → `subagent_start` (adds a row to the subagent list, see [architecture.md §7.4](./architecture.md#74-subagent-events)) |
| 13 | `SubagentStop` | Subagent finishes; also sent for internal agents that had no `SubagentStart` | `agent_id`, `agent_type`, `last_assistant_message`, `background_tasks` | ✅ | ✅ registered → `subagent_stop` (marks the row finished; does not block, observe only). The agent's report and the background tasks are not forwarded |
| 14 | `TaskCreated` | TaskCreate creates a task | (task metadata) | ✅ | ⛔ not subscribed in v0.1 |
| 15 | `TaskCompleted` | Task marked complete | (task metadata) | ✅ | ⛔ not subscribed in v0.1 |
| 16 | `Stop` | Claude finishes its reply | `transcript_path` (always present), `background_tasks`; some versions include an `assistant_message` field | ✅ | ✅ registered → `stop`. hopet-emit scans `transcript_path` backward and stops when it reaches this turn's user prompt (to avoid picking up a leftover end_turn from the previous turn), accepting only `stop_reason=="end_turn"` assistant text that comes after it; it also skips transitional text from intermediate `tool_use` turns. If the end_turn line has not been flushed yet, it uses `DispatchSource` to watch transcript write/extend and rereads on each event, and gives up after 5s, so a missing line delays the hook but cannot hang it. The text is truncated to 120 characters and sent upstream with the payload (field name `assistant_message`). EventRouter writes it to `Session.lastAssistantMessage` for display on the second line of the default bubble; it is cleared by the next `UserPromptSubmit`. The `id`, `type` and `status` of each entry in `background_tasks` are forwarded to remove subagents whose stop was lost, see [architecture.md §7.4](./architecture.md#74-subagent-events) |
| 17 | `StopFailure` | Turn terminated by an API error; fires instead of `Stop` | `error` (rate_limit/authentication_failed/billing_error/...), `error_details` | No | ✅ registered → `stop_failure` → `errorInterrupted` (the error type is not forwarded; see §1.1 note 2) |
| 18 | `TeammateIdle` | Agent team teammate goes idle | (team metadata) | ✅ | ⛔ not subscribed in v0.1 |
| 19 | `InstructionsLoaded` | CLAUDE.md / .claude/rules/*.md loaded | `file_path`, `load_reason`, `memory_type` | No | ⛔ not subscribed |
| 20 | `ConfigChange` | Config file changed | `source` (user_settings/project_settings/...) | ✅ (except policy) | ⛔ not subscribed |
| 21 | `CwdChanged` | Working directory changed | (directory info) | No | ⚠️ not subscribed in v0.1; v0.2 could use it to update the bubble display |
| 22 | `FileChanged` | A watched file changed | `file_path` | No | ⛔ not subscribed |
| 23 | `WorktreeCreate` | Worktree created | (worktree metadata) | ✅ (any non-zero exit blocks) | ⛔ not subscribed |
| 24 | `WorktreeRemove` | Worktree removed | (worktree metadata) | No | ⛔ not subscribed |
| 25 | `PreCompact` | Before context compaction | `trigger` (manual/auto) | ✅ | ⛔ not subscribed in v0.1 (v0.2 may consider a brief "tidying up" animation) |
| 26 | `PostCompact` | Compaction finished | (compaction metadata) | No | ⛔ not subscribed |
| 27 | `Elicitation` | MCP server requests user input | `server` name | ✅ accept/decline/cancel | ⚠️ not subscribed in v0.1 (routing only covers AskUserQuestion); v0.2 will also route to `ask_user` |
| 28 | `ElicitationResult` | User responds to an MCP elicitation | `server`, `content` | ✅ override/block | ⚠️ not subscribed in v0.1; v0.2 routes to `ask_user_resolved` |

### 1.1 Subscribed Claude Code Hooks

Rows marked ✅ in the §1 table are subscribed. The registrations, including the `--require` / `--exclude` routing flags, are owned by `HookScriptTemplates.claudeHooks(emitPath:)` in `Sources/Hopet/HookKit/HookScriptTemplates.swift`; why AskUserQuestion is routed separately is explained in [architecture.md §8.4.2](./architecture.md#842-hook-registration-and-routing).

> Note 1: Earlier versions also registered `Notification --require notification_type=permission_prompt` as a compatibility fallback for `PermissionRequest`; in practice it fired concurrently with `PermissionRequest`, delivering the same permission request twice, so it was removed entirely.
>
> Note 2: the two failure hooks use distinct events because they mean different things. `PostToolUseFailure` → `error` includes non-zero exits from commands like `grep`/`head` and fires far too often; switching the seal to `error-interrupted` every time would make users think the session had failed, so `error` only releases the agent's open requests ([architecture.md §7.2](./architecture.md#72-transition-rationale)) and leaves the `PetState` unchanged. `StopFailure` → `stop_failure` means the turn really is over: it releases the main agent's open requests, while those of background subagents stay, and moves the main agent to `errorInterrupted` until the next `user_prompt` or `session_start`.
>
> Note 3: hooks written by an older Hopet are replaced at launch, unless the user uninstalled the hooks: `HookInstaller.isUpToDate` compares the installed commands with `claudeHooks(emitPath:)`, so routing changes reach existing installations. Hopet commands under an event that is no longer registered, such as the `Notification` hook of note 1, count as outdated and are removed too. Only Hopet's own commands are touched, even when a user command shares their group.

### 1.2 Codex CLI (removed)

Codex was removed as a session source, see [architecture.md §8.5](./architecture.md#85-codex-hooks-removed).

---

## 2. PetState Priority

The pet is a **single global instance**: all active sessions share one pet, and the pet's displayed `aggregatedState` equals the state of the **highest-priority** session among all active sessions.

`PetState.priority` in `Sources/Hopet/Models/PetState.swift` owns the order. The table lists the states from highest to lowest and explains each rank.

| PetState | Meaning | Why it ranks here |
| --- | --- | --- |
| `askUser` | Claude called AskUserQuestion and is waiting for the user's answer | User action directly blocks session progress; must be highest |
| `permissionPrompt` | Claude raised a permission request | Also blocking, but slightly lower than askUser since the user can occasionally "skip" it |
| `errorInterrupted` | An API error (rate limit, auth, billing) ended the turn (`StopFailure`; tool failures do not count, see §1.1 note 2) | The user needs to notice, but it is already terminal and does not block the next action |
| `toolUse` | Running a tool, or subagents still work after the main turn ended ([architecture.md §7.2](./architecture.md#72-transition-rationale)) | Actively doing work; needs a clear "busy" signal |
| `thinking` | Extended thinking (a long-lasting `responding`, see [architecture.md §7.3](./architecture.md#73-timeouts-and-degradation)) | "Heavier" than a normal reply; should outrank responding |
| `responding` | Normal reply in progress | — |
| `completed` | Just finished (returns to idle shortly after) | Transient state; should not suppress real activity in other sessions |
| `idle` | Idle | Fallback |

### 2.1 Design Tradeoffs

- **askUser > permissionPrompt**: both block, but AskUserQuestion is usually a Claude-initiated conversational question that the user must answer before work can continue; a permission request also blocks, but the user can at least quickly approve with "allow all" in the terminal. askUser is more urgent.
- **errorInterrupted > toolUse**: an error is a terminal signal the user needs to notice; if another session is still in toolUse at the same time, showing the error on the pet matters more (the user immediately realizes "a session failed, go check it"), and the other session's progress signal can wait until the error is handled.
- **completed < toolUse / responding**: when session A just finished and session B is still running, the pet should show B's active state; ranking completed higher would produce the misleading effect of "one session finishing turns the whole pet into a celebration".
- **error-interrupted vs completed**: both mean "just ended", but the former needs a warning and ranks above running work; the latter is just a closing celebration and ranks below it.

### 2.2 Tie-Break at Equal Priority

When multiple sessions are in states of the same priority:

1. First by `stateSince` descending (most recently changed first)
2. Then by `sessionId` alphabetically (deterministic)

The pet animation always shows the state of the first session after the tie-break. **That session's bubble**, however, gets a thicker border to indicate that it is currently driving the pet animation.

---

## 3. Aggregation Algorithm

### 3.1 Trigger Conditions

Pet re-aggregation is triggered whenever any session's `currentState` changes, any session is added or removed, or the Core timer upgrades `responding` to `thinking`.

### 3.2 Algorithm

`PetAggregator.recompute()` in `Sources/Hopet/Core/PetAggregator.swift` owns the algorithm: sort the active sessions by `PetState.priority`, break ties per §2.2, and let the first one (the leader) drive the pet. With no active session the pet is `idle` and has no leader.

The leader is recomputed from all sessions on every trigger rather than updated incrementally: the session count is small, and a full recompute cannot drift from the registry.

### 3.3 Edge Cases

| Scenario | Behavior |
| --- | --- |
| All sessions evicted | Pet → `idle` (keeps its position, does not disappear), but all bubbles are removed along with their sessions |
| A single session briefly flashes `completed` (2s timer) | The pet shows the completed celebration only if that session is the leader; otherwise the pet keeps the leader's state and only that session's bubble turns green |
| A new session is `idle` at the moment it connects (session_start) | Does not affect pet aggregation (idle has the lowest priority) |
| Another session completes (completed) while the pet is in askUser | The pet stays in askUser; the completed session's bubble turns green and returns to idle after 2s |
| When AskUserQuestion fires | That session's bubble auto-expands into an answer card; after the user answers, `updatedInput.answers` is returned synchronously through the suspended PermissionRequest hook, working across all terminal hosts (see [architecture.md §8.4.2](./architecture.md#842-hook-registration-and-routing)) |
| A subagent triggers a synchronous hook (permission_ask / ask_user) | The request is processed on its parent session, so the card appears on the bubble the user knows and the pet enters the waiting state; see [architecture.md §7.4](./architecture.md#74-subagent-events) |
| Subagents are still running when the main turn ends | The session counts as `toolUse` until the last one finishes, then as `idle`; there is no `completed`. Priority and leader choice treat it like any other `toolUse` session |

### 3.4 Anti-Patterns (Explicitly Not Done)

- ❌ No "weighted / averaged" states: states are discrete, and averaging is meaningless
- ❌ No "rotating display of all sessions": the pet plays only one animation; differences between sessions are carried by the bubbles
- ❌ No "time-decayed priority": an error state is not downgraded just because time passes; it must be overridden by a subsequent event

---

## 4. Fact Ownership

Each fact has exactly one owner. For the facts below the owner is Swift code, and most have tests. Docs explain why a fact is the way it is and link to the owning symbol; they do not restate it. When a doc and its owner disagree, the owner is right and the doc needs fixing.

| Fact | Owner | Tests | Rationale |
| --- | --- | --- | --- |
| Hook registrations and routing flags | `HookScriptTemplates.claudeHooks(emitPath:)` | `HookInstallerTests` | §1, [architecture.md §8.4.2](./architecture.md#842-hook-registration-and-routing) |
| State priority | `PetState.priority` | `SessionBehaviourTests` | §2 |
| Leader choice and tie-break | `PetAggregator.recompute()` | `SessionBehaviourTests` | §2.2, §3 |
| State transitions | `SessionStateMachine.nextState(from:event:)` | `SessionBehaviourTests` | [architecture.md §7](./architecture.md#7-session-state-machine) |
| Events that release open requests | `EventRouter.releaseSettledRequests` | `RequestQueueTests` | [architecture.md §7.2](./architecture.md#72-transition-rationale) |
| Shown state of a session with requests or subagents | `SessionStateMachine.shownState` | `BusySessionTests`, `RequestQueueTests` | [architecture.md §7.2](./architecture.md#72-transition-rationale) |
| Event kinds | `EventKind` | — | §1 |
| Payload allow-list | `allowedKeys` and `allowedBackgroundTaskKeys` in `Sources/hopet-emit/main.swift` | `EmitPayloadTests` | [architecture.md §8.4.3](./architecture.md#843-the-payload-allow-list) |
| Preference keys in `config.json` | `HopetConfig` | `HopetConfigTests` | [preferences.md §4.3](./preferences.md#43-preference-keys) |
| Codex pet row for each state | `CodexPetStateMapping` | — | [features.md §3.7.3](./features.md#373-quick-guide-to-custom-themes) |

Four doc tables name these facts on purpose, because their other columns exist nowhere in code. Update them in the same PR as the code:

- The §1 hook table, when a hook, `EventKind` or payload field is added or removed. When Claude Code releases a new hook, add a row there and, if Hopet should subscribe, an item in [architecture.md §13](./architecture.md#13-milestone-roadmap).
- The §2 state table, when the order changes.
- The preference-key table in [preferences.md §4.3](./preferences.md#43-preference-keys), which is the only list of preference keys.
- The Codex mapping table in [features.md §3.7.3](./features.md#373-quick-guide-to-custom-themes), when a state is mapped to another row.
