# Hopet Detailed Feature Specification

> This document explains the user-facing behavior and the reasoning behind it. The [README](../README.md#features) owns the list of shipped features; code owns the facts, see [hooks-and-priority.md §4](./hooks-and-priority.md#4-fact-ownership).

---

## 1. User Personas and Use Cases

### 1.1 Core Users

- **AI Pair Programmer**: developers who work with Claude Code for long stretches, often with multiple terminals and multiple sessions open.
- **Side-by-Side Worker**: while working in an IDE or browser, the AI session window is hidden; they want to know the AI's status without switching windows.
- **Ritual Enthusiast**: developers who enjoy desktop companions and treat decorating their tools as part of their work ritual.

### 1.2 Typical Scenarios

| Scenario | Current pain point | How Hopet solves it |
| --- | --- | --- |
| The AI is running a long task while the user reads docs | Keeps switching back to the terminal to check progress | The pet keeps playing the "responding" animation; on completion it plays the "completed" animation |
| The AI asks the user via AskUserQuestion | The user doesn't notice the terminal has stopped and is waiting | The pet switches to the dedicated "asking" animation, and the bubble and notch bar show an answer card |
| Permission confirmation needed (Bash/Edit) | Long tasks interleave many permission prompts that are easy to miss | Hook-backed CLI sessions switch to the "permission request" animation and show a decision card |
| Multiple concurrent sessions (`cc-1` / `cc-2`) | Unclear which one is running and which one is stuck | Each session gets its own bubble, stacked without overlap |

---

## 2. Feature Overview

### 2.1 Feature Matrix

"Shipped" describes the current code (version in `AppInfo`). "Planned" is a short label; [architecture.md §13](./architecture.md#13-milestone-roadmap) owns the planned scope.

| Module | Shipped | Planned |
| --- | --- | --- |
| State-aware animations for the eight states of `PetState` | ✅ | |
| Event source for the `error-interrupted` state | ✅ Claude `StopFailure` hook; tool failures do not trigger it, see [hooks-and-priority.md §1.1 note 2](./hooks-and-priority.md#11-subscribed-claude-code-hooks) | |
| Dynamic Notch | ✅ two states: collapsed / expanded | |
| Top floating bar fallback (Macs without a notch, off by default) | ✅ | |
| Desktop pet (**single global instance** for all sessions) | ✅ draggable, position remembered | |
| Session bubbles (**vertical stack above the pet's head, scrollable**, one bubble = one active session) | ✅ | |
| State aggregation (multiple sessions → single pet, by priority) | ✅ see [hooks-and-priority.md](./hooks-and-priority.md) | |
| Subagent requests shown on the main session | ✅ Permission requests and questions put the parent session into the waiting state; other subagent events do not create bubbles | |
| Subagents of a session as an expandable list in its bubble | ✅ task description or type, state, elapsed time and current activity, see [§3.5.7](#357-subagent-list) | |
| Busy while subagents outlast the main turn | ✅ The pet plays the tool animation until the last one finishes; `completed` only plays when a main turn ends with none running, see [architecture.md §7.2](./architecture.md#72-transition-rationale) | |
| Request queue per session | ✅ Simultaneous requests are answered one after another, oldest first (§3.4.3) | |
| Click the pet itself → start a new session | ⛔ out of scope (see [architecture.md §12.5](./architecture.md#125-about-free-form-message-input-in-bubbles--a-feature-not-done-in-v01)) | |
| PermissionRequest decisions (Deny / Handoff / Allow) in the bubble and the notch | ✅ synchronous reply over the hook socket, works across all hosts | |
| AskUserQuestion answer card in the bubble and the notch | ✅ hook replies with `updatedInput.answers`, works across all hosts | |
| ExitPlanMode plan-approval card in the bubble and the notch | ✅ | |
| **Free-form typing in the bubble to inject messages** | ⛔ macOS has no clean, general injection path; see [architecture.md §12.5](./architecture.md#125-about-free-form-message-input-in-bubbles--a-feature-not-done-in-v01) | Evaluate a PTY wrapper / IDE extension |
| Preferences panel with 6 tabs (Overview / Themes / Appearance / Hooks / Behavior / About) | ✅ | |
| Theme system: built-in Hopi theme, imported GIF themes and Codex pets, one global theme | ✅ | |
| `.hopettheme` zip distribution | ⛔ | 🗓 v0.3, with zip slip protection |
| Automatic hook install and refresh at launch + Doctor | ✅ | |
| Hook uninstall and reinstall from the Hooks tab | ✅ see §5.2 | |
| Listener soft-mute toggle (hook files untouched, events dropped at runtime) | ✅ | |
| Notification Center banners | ⛔ | 🗓 v0.2 |
| Sound feedback | ⛔ | 🗓 v0.3 |
| Onboarding wizard + permission guidance | ⛔ | 🗓 v0.2 |
| Shortcut recording / global shortcuts | ⛔ | 🗓 not scheduled |
| `hopet` CLI | ⛔ | 🗓 v0.2 |
| Auto-update (Sparkle + EdDSA) | ⛔ | 🗓 v0.2 |

> Legend: `✅` = shipped; `⛔` = not implemented; `🗓` = planned.

### 2.2 Non-Functional Requirements

These are design targets. Nothing in the code or CI measures them.

- **Startup time** ≤ 1.5s until the pet is visible
- **Single pet idle CPU** ≤ 1% (Apple Silicon M1)
- **Single pet idle memory** ≤ 80 MB
- **IPC end-to-end latency** ≤ 50ms (from hook script exec to animation switch)

Dropping the animation frame rate in Low Power Mode is planned, not implemented.

---

## 3. Core Features in Detail

### 3.1 State Awareness and Animation Mapping

Each `PetState` has one animation in the active theme; §4.1 describes the built-in Hopi ones. The other facts about a state have their own owners:

- **What triggers it**: the hook table in [hooks-and-priority.md §1](./hooks-and-priority.md#1-complete-set-of-claude-code-hooks) and `SessionStateMachine.nextState(from:event:)`; the reasoning is in [architecture.md §7.2](./architecture.md#72-transition-rationale)
- **Which state wins across sessions**: `PetState.priority`, reasoning in [hooks-and-priority.md §2](./hooks-and-priority.md#2-petstate-priority)
- **Notch bar text and state color**: `PetState.notchCaption` and `PetState.accentColor`

`ask-user` and `permission-prompt` also expand the session's bubble into a card (§3.5.4).

**Aggregation rule**: the pet shows the **highest-priority** state among all active sessions and the notch bar shows the same one. Hopet has exactly one pet; it does not multiply with the number of sessions. **The leader session's bubble has a thicker border**, so users can see at a glance which session the current pet state comes from.

Switching states only uses an implicit SwiftUI animation in `PetBadgeView`; there is no separate animation controller.

### 3.2 Notch Display Dynamic Notch

#### 3.2.1 Two-State Design

```mermaid
stateDiagram-v2
    [*] --> collapsed
    collapsed --> expanded: click ↓ (shown on hover) / leader has a pending request or completed
    expanded --> collapsed: click ↑ / completed summary 3s timeout / pending cleared
```

Visual presentation of each state (the exact sizes are constants in `NotchDetector` and `NotchView.expandedHeight(for:)`):

| State | Size | Content | Trigger |
| --- | --- | --- | --- |
| **collapsed** | As wide as the physical notch, within fixed limits (a fixed width without a notch); as high as the top safe area plus a status strip | The strip shows a colored dot + `PetState.notchCaption` of the pet's state; on hover a ↓ button appears on the right | Default state |
| **expanded** | Up to 560 pt wide and at most 1/4 of the screen height. Only the completed summary is sized to its content; the permission, AskUser and details cards have a fixed height and the plan card uses all the available height | A ↑ collapse button at the top, with one card below it: permission, plan approval, AskUser, completed summary, or session details (status / project path / last prompt / last reply, elapsed time refreshed every second) | Clicking ↓ opens the details card; a pending request or completion of the leader session opens its card automatically |

The notch only follows the leader session (§3.5.3); requests of other sessions wait in their bubbles. The completed summary stays for 3s, independent of the 2s completed→idle decay. Clicking ↑ hides the current card but does not answer a pending request; its bubble stays open.

#### 3.2.2 Anchoring and Motion

- Positioning: `NotchDetector` prefers the first screen with `safeAreaInsets.top > 0` and derives the notch gap from `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`. On that screen a black area starts at the very top, covers the safe area and ends in the status strip that carries the text. Without a notched screen, the fallback bar sits directly below the menu bar of the main screen.
- Expansion motion: the window is anchored at the top and shares its center with the collapsed bar, so it grows downward and to both sides. SwiftUI animates the content with a spring; the window frame uses an ease-in-out.
- Level: `.statusBar + 1`, so the menu bar never covers the black fill below the notch; the collapsed width stays within the notch gap so it does not cover menu items. The window spans all Spaces, including full-screen ones.
- Multiple displays: there is one notch bar, on the screen described above. The position is computed when the bar is shown; plugging in or removing a display does not move it (§9.1). The pet can be on any display.

#### 3.2.3 Fallback Strategy (Macs Without a Notch)

- Without a notched screen, the same `NotchWindow` can show a black strip at the top center, below the menu bar, with the same collapsed / expanded states.
- It is off by default so it does not cover other windows; turn it on with **Behavior → Show top bar on non-notch displays**.
- For "pet only, no top bar", turn off **Show notch bar** (Overview or Behavior).

---

### 3.3 The Desktop Pet Itself

Hopet has **exactly one pet globally**, shared by all active sessions. Pet state = the state of the highest-priority session among all active sessions (see [hooks-and-priority.md §2-3](./hooks-and-priority.md#2-petstate-priority) for the aggregation rules).

#### 3.3.1 Window Behavior

`PetWindow` owns the exact window configuration.

- A borderless, non-activating `NSPanel`: clicking the pet or a bubble does not bring Hopet to the front. The panel can still take keyboard input, which the text fields and shortcuts of the cards need (§7)
- It spans all Spaces, including full-screen ones, and does not appear in `⌘Tab`
- It floats above normal windows
- Fully transparent background. There is no custom hit-testing: the pet's square frame is the drag handle, and the bubbles handle their own clicks. The first click on a button counts even when the panel is not focused (`FirstClickHostingView`)

#### 3.3.2 Position and Dragging

- On launch, reads `petPosition` from `config.json`; on first launch the pet defaults to the bottom right of the main screen
- Drag the seal itself (≥ 3 pt of movement) to move the window; the pet stays where it is released and the position is saved to `config.json` (edge snapping is not implemented). Bubbles are not drag handles, so their buttons keep working
- When the pet is dragged, **the session bubbles follow** (they live in the same window)
- Bubbles grow the window upward. If the pet sits too close to the menu bar for them, the window is temporarily pushed down; the pet returns to where it was dropped once the bubbles shrink
- The window is clamped to the visible area of the screen under the seal, so it can be dragged onto another display but never off-screen

#### 3.3.3 When There Are No Active Sessions

The pet stays visible as idle, serving as a window to "glance at the current state". Hiding it automatically when there are no sessions is not implemented; it can be hidden manually with **Overview → Show pet** or the menu bar's **Toggle Pet Visibility**.

#### 3.3.4 Interaction Feedback

| Action | Feedback |
| --- | --- |
| Mouse hover over the pet | No tooltip yet (planned) |
| Left-click the pet itself | No action |
| Right-click the pet | No context menu yet (planned; use the menu bar icon) |
| Drag the pet | Moves the window (bubbles move with it); the drop position is saved |
| **Left-click a bubble** | Does not "expand into a large card" — a bubble's expanded state is driven entirely by `Session.pendingKind` (Permission / AskUserQuestion / ExitPlanMode); with no pending item it is the default card (§3.5.1) |
| ✕ in the bubble's top right | Default card: dismisses the bubble; a session that is still alive gets it back on its next prompt, tool call or request. Card waiting for an answer: hands the request off to the terminal (§3.4) and keeps the bubble. Legacy question card (§3.5.4): dismisses the bubble |

---

### 3.4 Input Entry Points

Hopet has only two user input entry points, both built on the premise of **Claude speaking first** (the hook waits synchronously). It does **not** offer "type to Claude in an idle bubble", nor "click the pet itself to start a new session" — the latter is essentially the same class of problem (see [architecture.md §12.5](./architecture.md#125-about-free-form-message-input-in-bubbles--a-feature-not-done-in-v01)).

| Trigger | Meaning | Path taken |
| --- | --- | --- |
| **PermissionRequest auto-expand** (Claude-initiated) | Answer whether a tool call is allowed | §3.4.1 |
| **AskUserQuestion auto-expand** (Claude-initiated) | Answer Claude's question | §3.4.2 |

How to start a new session: users run `claude` as usual in their own terminal / Cursor / VS Code / IDE-embedded terminal; Hopet detects it via hooks, and a new bubble appears with the SessionStart event (or, if Hopet missed that, with the next prompt, tool call or request).

#### 3.4.1 PermissionRequest Auto-Expand

When Claude triggers the `PermissionRequest` hook (e.g., to run a tool that needs permission, such as Bash/Edit):

1. hopet-emit forwards the request to Hopet over the socket; **Claude waits for the hook to answer**. Neither hopet-emit nor Hopet sets a timeout for this wait. If the request is settled elsewhere (answered in the terminal, hook process gone, session ended), the card closes by itself. If the session is removed, for example with × in the Overview tab, Claude shows its own prompt instead. A session with an open request is never removed for inactivity ([architecture.md §7.3](./architecture.md#73-timeouts-and-degradation))
2. That session's bubble **expands** into a decision card showing the tool name + the tool input; if the session is the leader, the notch shows the same request. The input is read from the full nested `tool_input` (never the 256-char flat keys), is not line-limited, and scrolls inside a capped, selectable monospaced block. Control characters are made visible: newline → `⏎` + line break, tab → `⇥`, and other control / invisible format characters (bidi overrides and isolates, zero-width characters, BOM) → `\u{XXXX}` tokens (`VisibleText.escape`). What is shown depends on the tool (`PermissionDetails.make`): Bash the full `command`; WebFetch the URL; Write the path plus a content preview with line and byte counts; Edit the path plus the replaced and replacement strings (labelled "Replace all" when `replace_all` is set); every other tool (including MCP tools) the whole `tool_input` as pretty-printed JSON. Previews other than the command are capped at 4,000 characters with an explicit `… (+N chars)` marker
3. The user clicks **Deny**, **Handoff** or **Allow**. In the bubble, `↩` is Allow and ✕ is the same as Handoff
4. Deny and Allow are written back over the same suspended socket, and hopet-emit prints: `{ "hookSpecificOutput": { "hookEventName": "PermissionRequest", "decision": { "behavior": "allow"|"deny" } } }`. A deny with a reason (from the plan card) adds it as `message`
5. Claude receives the decision and continues. For **Handoff**, hopet-emit prints `{}` and Claude falls back to its own TUI prompt; the same happens when Hopet is not running or the listener is off

`ExitPlanMode` uses the same path with its own card. The bubble shows the plan, **Run the plan** (allow), **Keep planning** (deny) and a feedback field whose text becomes the deny reason; the notch shows the plan with **Keep Planning** and **Approve**. For an approved plan, hopet-emit adds the original `tool_input` as `updatedInput`: without it, Claude ignores the approval and shows its own prompt.

Works across all hosts — iTerm / Apple Terminal / VS Code / Cursor embedded terminals / Ghostty / Warp, etc. — because this path is protocol-level and unrelated to terminal injection.

#### 3.4.2 AskUserQuestion Auto-Expand

`AskUserQuestion` is a built-in Claude Code tool; every call goes through the standard `PermissionRequest` hook (Hopet branches on that hook via `tool_name=="AskUserQuestion"`).

1. hopet-emit passes `tool_input.questions` through to Hopet
2. The bubble **auto-expands** into an answer card: heading with page number + question + one button per option (label and optional description from `questions[].options`). A single-choice question also has a custom text field; a `multiSelect` question shows checkboxes instead and has no text field. If the session is the leader, the notch shows an equivalent card, whose text field only appears for questions without options
3. With multiple questions, they are answered page by page; each question requires an answer before moving to the next page. In the bubble, clicking a single-choice option answers the question and moves on, which on the last page submits; text and checkboxes are confirmed with **Next** / **Send** or `↩`. In the notch, the last page always needs **Submit**. Several checked options are joined with `, `
4. On submitting the last page, a single reply is sent:

   ```json
   {
     "hookSpecificOutput": {
       "hookEventName": "PermissionRequest",
       "decision": {
         "behavior": "allow",
         "updatedInput": {
           "questions": [...original questions],
           "answers": { "Question text A": "Answer A", "Question text B": "Answer B" }
         }
       }
     }
   }
   ```

   `updatedInput` is the original `tool_input` with `answers` added.

5. Claude runs the AskUserQuestion tool with `updatedInput`; the tool recognizes the `answers` field and returns it directly as the result
6. Cancelling the card instead (the bubble's close button or the notch's **Return to Terminal**) is a handoff, not a deny: as with the permission card's **Handoff** (§3.4.1), `{}` is returned, Claude falls back to its own AskUserQuestion prompt, and the answer typed there is used

The pet animation switches to the `ask-user` state in sync. **This path also works across all hosts** — it does not depend on PTY injection or terminal automation.

#### 3.4.3 Several Requests at Once

When several agents of a session ask at the same time, their permission requests, plans and questions form one queue, and none replaces another:

- The oldest request is shown, in the bubble and in the notch alike. While more are waiting, the card shows its position, such as `1 of 3`; answering it brings up the next one.
- A request from a subagent names its type, such as `from Explore`.
- Every answer goes only to the request on the card. Text and selections start empty on each card, and a double-click does not answer the next one.
- The session keeps the waiting state of the shown request until the queue is empty.

When a request leaves the queue without an answer is described in [architecture.md §7.2](./architecture.md#72-transition-rationale).

#### 3.4.4 About "Free-Form Typing to Claude" and "Click the Pet to Start a New Session"

Two features that might seem obvious are both out of scope:

- **Free-form typing to Claude in a bubble**: macOS has no reliable reverse stdin injection path (see [architecture.md §12.5](./architecture.md#125-about-free-form-message-input-in-bubbles--a-feature-not-done-in-v01))
- **Click the pet itself to start a new session**: essentially the same class of problem — even with a directory picker + input field, the command could only be copied to the clipboard for the user to paste themselves; Hopet does not hold the new session's stdin. This "looks guided but is actually disconnected" experience was removed

Hopet does not work around this with a PTY wrapper / IDE extension today — the former requires changing how sessions are launched, the latter requires installing extra components, and both stray from Hopet's positioning as a "perception layer + protocol layer". Evaluating them later is on the roadmap ([architecture.md §13](./architecture.md#13-milestone-roadmap)).

To send Claude a new message: type as usual in your own terminal / Cursor / VS Code / IDE-embedded terminal. Hopet only maps state changes to desktop animations via hooks; it does not replace the input UI.

---

### 3.5 Session Bubbles

Bubbles are **stacked vertically above the pet's head + scroll in a ScrollView**; each bubble = one active session.

> The old design arranged bubbles in a ring around the pet. Problems: bubbles went off-screen when the pet was near a screen edge, and 6+ bubbles looked crowded. The vertical stack gives bubbles a clear order by `startedAt` descending (newest on top), is scrollable, and can host tall cards such as plan-approval / askUser.

#### 3.5.1 Default Content

The default card (with no pending item) has two lines, followed by the subagent list (§3.5.7) once the session has subagents:

```
┌──────────────────────────────────────────────┐
│ ● Hopet · fix the login bug   running 3s [×] │
│ Looking at PetStageView.swift…               │
└──────────────────────────────────────────────┘
```

1. State-colored dot, last cwd component, title, state duration, dismiss button. The title is the start of the latest prompt (cut to 32 characters by `EventRouter`, without leading IDE context tags); before the first prompt only the cwd component is shown. The line is truncated at the end when it is too long
2. `lastAssistantMessage` (the start of the reply extracted by the Stop hook, ≤ 120 characters, cleared by the next prompt), at most 2 lines. Without a reply, the state label (`PetState.badgeLabel`)

`Session.stateDurationPhrase` shows `running 5m` in running states and `5m ago` in the others (idle / completed / error-interrupted).

#### 3.5.2 Visual Specs

| Element | Value |
| --- | --- |
| Card heights, spacing, visible cards | Constants in `PetStageView`, see [architecture.md §12.4](./architecture.md#124-session-bubble-layout-algorithm) |
| Card shell | `PixelChrome` with a hard black stroke, slightly thicker for the leader (`SessionBubbleView.decisionChrome()`). The state color tints the card and fills the dot, not the stroke |
| Font | System font; monospaced only for the permission details and buttons |
| Shadow | Blocky offset (no blur), from `PixelChrome` |

#### 3.5.3 Leader Highlight

The pet's aggregated state is driven by the "highest-priority session" (see [hooks-and-priority.md §3](./hooks-and-priority.md#3-aggregation-algorithm)). The bubble of `PetInstance.drivenBySessionId` has a thicker black stroke than the others, so users can see which session the current pet state comes from.

#### 3.5.4 Expansion Behavior (Driven by pendingKind)

Which card a bubble shows is determined entirely by `Session.pendingKind`; no user click is needed. Only the subagent list inside the default card opens by click (§3.5.7):

| pendingKind | Form | Trigger |
| --- | --- | --- |
| `nil` | Default card | No pending synchronous hook |
| `permission` | Permission decision card (Deny / Handoff / Allow) | `PermissionRequest` hook (see [§3.4.1](#341-permissionrequest-auto-expand)) |
| `planApproval` | Plan-approval card (plan markdown + keep-planning feedback) | `PermissionRequest` hook with `tool_name == ExitPlanMode` |
| `askUser` | AskUserQuestion answer card (options, checkboxes or custom text) | `PermissionRequest` hook with `tool_name == AskUserQuestion` (see [§3.4.2](#342-askuserquestion-auto-expand)) |
| `legacyQuestion` | Legacy fire-and-forget question card (shows the question only, no answer input) | `tool_name == AskUserQuestion` on the `PreToolUse` path (lets the UI enter the answering state early; the actual synchronous answer goes through the `PermissionRequest` path) |

Each bubble has a ✕ in its top right; what it does depends on the card, see §3.3.4.

#### 3.5.5 Adapting to Screen Edges

The window height follows the bubbles: `PetStageView.stageHeight(sessions:expandedSubagentLists:)` adds up the estimated card heights, capped as described in [architecture.md §12.4](./architecture.md#124-session-bubble-layout-algorithm), and the pet. Bubbles beyond the cap scroll. The window is clamped to the visible area of the screen (§3.3.2), and the bubbles stay pinned above the pet's head.

#### 3.5.6 Number of Bubbles

No hard limit. About five default cards fit before the list scrolls; a pixel scroll thumb on the right shows that there is more.

#### 3.5.7 Subagent List

While a session has subagents, its default card ends with a line such as `2 agents`. A click expands the list below it, another click collapses it:

```
│ ⌄ 2 agents                                   │
│ ● Spec review of diff             running 5m │
│   Bash: swift test                           │
│ ● Explore                        running 40s │
│   Read: EventRouter.swift                    │
│ ✓ general-purpose             finished in 4m │
```

- The line counts only running agents. When all have finished it says `No agents running`, and the list still shows them
- Each row shows the task description, whether the agent is running, and the elapsed time, which stands still when the agent finishes
- Without a description that is known to belong to the agent, the row shows the agent type. Foreground agents therefore show their type until they finish
- Running agents have a second line with the current tool: with the file name for file tools, the start of the command for Bash, and only the tool name for others. Between tool calls it says `Working…`. The start of a Bash command is visible on the desktop without a permission prompt; this is a deliberate choice
- Long text is cut to one line
- Running agents come first, the oldest at the top. Finished ones follow, dimmed and with a checkmark, until the next prompt of the user
- A running agent is taken off the list when the main turn ends and Claude no longer names it as a background task (unless another listed agent may have launched it), or when it sends no events for 10 minutes. One that is still working, for example inside a long command, returns with its next event
- At most five rows are visible; with more, the list scrolls and shows a pixel scroll thumb
- The list starts collapsed and never opens by itself. The choice is kept per session until the session ends or Hopet quits, also while a request card replaces the default card or after the bubble was dismissed
- Claude Code's built-in `web-fetch` agent is not listed
- The list is read-only, and the notch does not show it

Which events change the list, and why, is in [architecture.md §7.4](./architecture.md#74-subagent-events).

---

### 3.6 Preferences Panel

A custom-drawn `PixelTabBar` segmented control at the top (not the system `TabView`), with everything rendered on `PixelGridBackground`, in the same visual language as the pet bubbles. See [preferences.md §11](./preferences.md#11-pixel-style-visual-consistency) for the pixel-art design and [preferences.md §11.6](./preferences.md#116-per-tab-pixel-mapping) for the components of each tab.

The tab order is in [preferences.md §2](./preferences.md#2-entry-point-and-window).

#### 3.6.1 Overview

- Pet card: state glyph + session count + Locate button (shows the pet if it is hidden and briefly fades it so you can find it)
- Display card: `Show notch bar` and `Show pet`, effective immediately (keys in [preferences.md §4.3](./preferences.md#43-preference-keys))
- Session list, oldest first: state dot / tool name / title / state label / time in the current state / `×` button that removes the session from the list and its bubble
- Empty-state hint

#### 3.6.2 Themes

- One card per installed theme: animated 56×56 preview + name + version + description + id, with an Apply button (or "Active")
- User themes also show a `[user]` badge and a Delete button; the built-in `hopi.default` has neither
- "Import Theme…" opens the import sheet (§3.7.2); the `?` button next to it lists the package requirements
- There is one global theme (`activeThemeId`) and no per-session or per-tool binding

#### 3.6.3 Appearance

Light / Dark / System. Takes effect immediately and is persisted; see [preferences.md §6.4](./preferences.md#64-live-appearance-switching).

#### 3.6.4 Hooks

- A listener card for Claude: `Listening on` / `Listening off` + `PixelToggle` (soft mute). Off makes `EventRouter` drop events and clears bubbles with no pending item; the hook files are not touched
- A "Claude hooks" card with one button: `Uninstall…` (asks for confirmation) while the hooks are enabled, `Install` after an uninstall (§5.2). This choice and the listener toggle are independent
- If the last install or uninstall failed, a "Hooks not installed" / "Hooks not uninstalled" card with the reason
- Hook Doctor: "Run" button + the diagnostic output (§5.4)

#### 3.6.5 Behavior

A single Notch card with `Show notch bar` (the same setting as in Overview) and `Show top bar on non-notch displays`, which only affects screens without a physical notch and needs the first one to be on.

#### 3.6.6 About

A centered `PixelCard`: project title + version + one-line description + feedback link.

---

### 3.7 Theme System

#### 3.7.1 Theme Loading Flow

```mermaid
flowchart TD
    Start["App launch"] --> Builtin["DefaultTheme.hopi hardcoded construction"]
    Builtin --> Scan["Scan ~/.hopet/themes/*/manifest.json"]
    Scan --> Decode{"Decode manifest.json, check assets"}
    Decode -->|GIF theme| BuildGIF["Collect 8 GIFs by PetState.rawValue<br/>build FrameAnimation.gifFile(url:)"]
    Decode -->|Codex pet| BuildCodex["Keep spritesheet.png / webp<br/>build atlas animations from fixed mapping"]
    Decode -->|Failure| Skip["Skip and warn"]
    BuildGIF --> Store["ThemeStore holds the list"]
    BuildCodex --> Store
    Store --> Active["activeThemeId taken from HopetConfig,<br/>falls back to hopi.default if missing"]
```

The same scan runs again after an import or a delete.

GIFs are played with their embedded per-frame delays. Codex pets are played directly from the atlas, using 8 of the 9 standard action rows (§3.7.3); no intermediate GIF files are generated. Rendering and caching are described in [preferences.md §6.3](./preferences.md#63-gif-rendering).

#### 3.7.2 Importing User Themes

Entry point: the "Import Theme…" button in ThemesTab. Three ways to fill the sheet:

- **Fill 8 slots manually**: drop or choose one GIF for each `PetState`
- **Scan a GIF folder / `.zip`**: "Choose Folder / Zip…" matches the files to `PetState`s by name
- **Codex pet package**: the same button accepts a folder or `.zip` containing `pet.json` and `spritesheet.png` or `spritesheet.webp`; the original atlas is kept, not transcoded to GIF

Matching, validation, storage and rollback rules are in [preferences.md §5.3](./preferences.md#53-import-flow-ui-behavior). A failed import leaves nothing behind and keeps the sheet open with the error in red.

> A zip is only a one-shot import container. Distributing themes as `.hopettheme` files (with zip slip protection) is planned, see [architecture.md §9.4](./architecture.md#94-future-plans-v03).

#### 3.7.3 Quick Guide to Custom Themes

1. Prepare 8 GIFs, one per state, with the file names listed in [preferences.md §5.1](./preferences.md#51-directory-structure)
2. Put them in a folder or pack them into a `.zip`
3. In ThemesTab click Import Theme…, then Choose Folder / Zip… and pick it; the name is suggested from the file name and can be changed
4. Click Import, then Apply on the new theme

**Frame specs**:
- Transparent-background GIFs; every state loops, so the last frame should join the first seamlessly
- All 8 files **are required** — if any one is missing, the theme cannot be imported

**Codex pet state mapping**: Hopet's session states emphasize "what is needed right now" more than the Codex atlas action rows do. `CodexPetStateMapping` owns the fixed mapping; the table adds the reason for each row. State colors, bubbles, and permission interactions are still rendered by Hopet itself:

| Hopet state | Codex atlas row | Design rationale |
| --- | --- | --- |
| `idle` | `idle` | Nothing is running |
| `thinking` | `review` | Reviewing/deliberating visually fits deep thinking best |
| `responding` | `running` | Continuously advancing the main task |
| `tool-use` | `run right` | Tool execution uses a clear forward motion |
| `permission-prompt` | `waiting` | The pet waits for the user's decision |
| `ask-user` | `waving` | Actively hails the user for an answer |
| `completed` | `jumping` | Positive feedback after completion |
| `error-interrupted` | `failed` | Failure/interruption feedback |

`run left` is a Codex facing-direction animation and does not represent a distinct session state. Hopet's pet only moves when the user drags it, so it is not mapped.

---

## 4. Built-in Themes (v0.1)

### 4.1 Hopi — The Chubby Baby Seal

- `id`: `hopi.default`
- Style: pixel art; a chubby white baby seal with gray spots, a dark outline and a short tail flipper
- 8 animations of 21 or 28 PNG frames each, 320×240 with a transparent background, played in a loop at the rate set in `DefaultTheme`
- What each animation shows:
  - `idle`: lies on its belly, blinks, occasionally flaps its tail flipper
  - `responding`: sits behind a laptop and types
  - `thinking`: lies on its belly with a thought bubble whose dots fill up
  - `tool-use`: plays with a teal ball
  - `permission-prompt`: bounces up and down with its mouth open
  - `ask-user`: sits up and tilts its head, with a question mark in a thought bubble
  - `completed`: smiles next to a green check mark with small sparkles
  - `error-interrupted`: lies flat with closed or crossed-out eyes next to a red ✗ box

### 4.2 Design File Organization

- Source: one sprite sheet per state, `DevDocs/assets/seal-<state>-spritesheet.png`
- `scripts/build-pet-animation.py` slices it into the PNG frames under `Sources/Hopet/Resources/Themes/Hopi/` and renders a GIF preview. AGENTS.md §5.1 owns the sheet requirements and the procedure
- The built-in theme has no `manifest.json`; `DefaultTheme` defines it in code

---

## 5. Hook Installation and Uninstallation Flow

### 5.1 First-Time Installation (Claude Code)

Hopet does this at every launch (`SceneRouter.boot()`). After an uninstall (§5.2), only step 1 runs.

1. Copy the `hopet-emit` that ships next to the app executable to `~/.hopet/bin/hopet-emit`, replacing the previous copy, and make it executable. If the app has none and no copy is installed yet, the hooks are not installed
2. Compare the hooks in `~/.claude/settings.json` with the ones this version registers (`HookInstaller.isUpToDate`). If they match, stop here: the file is not rewritten
3. Read `~/.claude/settings.json`. A missing or empty file is treated as `{}` and created on write. If the file exists but is not a JSON object (syntax error, unreadable, top level not an object), **abort**: the file is left byte-for-byte unchanged and the reason is shown in the Hooks tab and in the Doctor output
4. Back it up next to the original as `settings.hopet.<ISO 8601 timestamp>.bak` (colons replaced by `-`; a counter is added if the name is taken). If the backup fails, **abort** without writing
5. Merge the entries from `HookScriptTemplates.claudeHooks(emitPath:)` (routing explained in [architecture.md §8.4.2](./architecture.md#842-hook-registration-and-routing)): commands written by an earlier Hopet are replaced, or removed if this version no longer registers their event. The user's own hooks are kept, including commands that share a group with a Hopet command

A failure never stops the app from launching. The Doctor is not run automatically (§5.4).

### 5.2 Uninstallation

`Uninstall…` in the Hooks tab removes Hopet's commands from `~/.claude/settings.json` after a backup and keeps the user's own hooks. `HookSetup` then saves the choice as `hooksEnabled` ([preferences.md §4.3](./preferences.md#43-preference-keys)); without that, the next launch would put the hooks back. `Install` in the same place restores the hooks and turns the launch refresh on again. If the settings file cannot be changed, the choice stays as it was and the tab shows the reason.

Uninstalling leaves sessions and pending cards alone, so a waiting request can still be answered. It also leaves `~/.hopet/` in place, because Claude sessions that are already running may still call `hopet-emit`.

To remove everything, uninstall the hooks, quit Hopet, end running Claude sessions and delete `~/.hopet/` (this includes imported themes and settings). The saved choice goes with it, so launching Hopet again reinstalls the hooks. To stop Hopet from reacting without removing anything, use the listener toggle (§3.6.4).

### 5.3 Upgrades

There is no version check. Step 1 of §5.1 replaces `hopet-emit` at every launch, and steps 2–5 replace the hooks when the new version registers different ones, after a backup. Hooks the user uninstalled stay uninstalled.

### 5.4 Troubleshooting (Sample HookDoctor Output)

`HookDoctor` checks that the `~/.hopet` folders, the socket and `hopet-emit` exist, that `~/.claude/settings.json` can be read, and whether Hopet hooks are in it. It only checks that the files are there: it does not connect to the socket, run `hopet-emit`, or compare the hooks with the current version.

```
=== Hopet Doctor ===
home dir: /Users/me/.hopet
✓ /Users/me/.hopet/bin
✓ /Users/me/.hopet/run
✓ /Users/me/.hopet/themes
✓ /Users/me/.hopet/logs
✓ socket: /Users/me/.hopet/run/hopetd.sock
✓ hopet-emit: /Users/me/.hopet/bin/hopet-emit
✓ /Users/me/.claude/settings.json exists and is valid
Claude hooks installed: yes
```

If the last install was refused, a final line gives the reason.

---

## 6. Preferences Reference

Every preference key, with type, default and meaning, is listed in [preferences.md §4.3](./preferences.md#43-preference-keys). That is the only key table; do not copy it here.

---

## 7. Keyboard Shortcuts

Implemented:

| Shortcut | Action | Scope |
| --- | --- | --- |
| `⌘,` / `⌘H` / `⌘Q` | Open Preferences… / Toggle Pet Visibility / Quit Hopet | While the menu bar menu is open |
| `↩` | Allow | Permission card in the bubble, when the pet window has keyboard focus |
| `1` / `2` | Run the plan / Keep planning | Plan card in the bubble, same condition |
| `↩` | Next / Send, once the question is answered | AskUserQuestion card in the bubble, same condition |

The notch cards have no working shortcuts, because the notch window never takes keyboard focus.

Planned, not implemented:

| Shortcut | Action | Scope |
| --- | --- | --- |
| `⌘⇧H` | Show/hide pet | Global |
| `⌘,` | Open Preferences panel | When app is active |
| `⌘W` | Close current window | When app is active |
| `Esc` | Collapse bubble / cancel drag | Bubble active |

### 7.1 Recording and Conflict Handling

> Planned, not implemented.

- **Recording UI**: the Behavior tab provides a shortcut recorder; users can customize two global shortcuts
- **Reserved shortcuts blocked**: recording system-reserved keys (`⌘Q` / `⌘Tab` / `⌘Space`, etc.) is not allowed, with real-time "Already used by the system" feedback while recording
- **Registration failure handling**: when a call to `RegisterEventHotKey` fails (usually because another app has claimed it):
  1. The menu bar icon shows a small warning badge
  2. In the Behavior tab, that shortcut's row is highlighted yellow + hint text "Already used by another app; consider changing it"
  3. Two buttons are offered: "Record Again" and "Disable This Shortcut"
  4. Registration is not retried (to avoid loops) until the user acts manually
- **Conflict observability**: the Doctor output includes the current registration status of both global shortcuts
- **Disabling**: each global shortcut can be disabled independently; after disabling, the menu bar entry point and the in-app "Open Preferences" button remain reachable

### 7.2 Ultimate Fallback

The menu bar icon is the entry point that needs no shortcut: clicking it opens the menu (Open Preferences… / Toggle Pet Visibility / Quit Hopet).

---

## 8. Permissions and First-Run Onboarding

> The onboarding wizard is not implemented; §8.1 is planned for v0.2. Currently the first launch installs the hooks (§5.1) and shows the pet, without any guidance.

### 8.1 Onboarding Pages (planned for v0.2)

The flow is a 5-step wizard:

1. **Welcome** — a short animation demoing one complete state flow
2. **Claude Code** — confirm listening to it
3. **Install Hooks** — shows the result, with manual instructions on failure
4. **Grant permissions** (requested as needed): Notifications (recommended)
5. **Done** — shows the first pet and triggers one `completed` animation as a welcome

### 8.2 Fallback When Permissions Are Missing

Hopet currently asks for no macOS permission, and Permission / AskUserQuestion answering does not need any (the hook channel is protocol-level). A small red dot on the menu bar icon when a permission is missing is planned together with the Notification Center banners.

---

## 9. Errors and Fallback Handling

### 9.1 Runtime Errors

| Error scenario | Behavior |
| --- | --- |
| Socket file left over from a previous run | Removed before binding |
| Socket creation fails | No retry; the error is logged and startup stops there, leaving only the menu bar icon and Preferences. Relaunch Hopet |
| Hook event cannot be decoded | Logged to stderr, that event is dropped and its connection closed; other events are unaffected |
| `config.json` damaged | Falls back per field, see [preferences.md §4.3](./preferences.md#43-preference-keys) |
| `~/.claude/settings.json` unreadable | Hooks are not installed or uninstalled and the file is left alone, see §5.1 and §5.2 |
| User theme invalid or removed | Skipped with a log warning; if it was active, `hopi.default` becomes active. No alert |
| Theme image cannot be decoded at runtime | The pet shows nothing in that state |
| Display configuration changes | Hopet does not react. It clamps the pet window again the next time the window moves or resizes; the notch bar keeps its position until it is turned off and on again or Hopet is relaunched |
| Dark/light mode switch | Bubbles and Preferences follow; the notch bar is always black. Themes have no dark variant |

Reacting to display changes and to Low Power Mode is planned, not implemented.

### 9.2 User-Visible Errors

- A failed hook install or uninstall is shown in the Hooks tab (§3.6.4); a failed theme import is shown in the import sheet. Other errors only appear in the log
- The Doctor in the Hooks tab covers folders, socket, `hopet-emit` and settings (§5.4); its output can be selected and copied
- `HopetLog` writes to the macOS unified log (subsystem `io.github.acc-aqt.hopet`, visible in Console.app) and event traces to stderr. It writes no log file. The only file in `~/.hopet/logs/` is the opt-in hook debug log described in the [README](../README.md#hook-debug-log)

### 9.3 Crash Recovery

Sessions are not persisted. After a restart the bubbles are gone, and each session that is still alive comes back with its next prompt, tool call or request (see [architecture.md §7.3](./architecture.md#73-timeouts-and-degradation)).

---

## 10. Future Release Roadmap

The full scope of v0.2 / v0.3 is maintained in [architecture.md §13](./architecture.md#13-milestone-roadmap) and is not repeated here.

### Long-Term Vision (v1.0+)

- Theme store (requires a backend)
- Cross-machine "pet avatar" follow-along (QR code pairing)
- Integration with IDE extensions (Cursor / VS Code) to show AI sidebar state
- Community collaboration: interactions between multiple pets (e.g., one hands its task to another when it finishes)

---

## Related Documents

- For technical implementation details, see [architecture.md](./architecture.md)
- Protocol/schema/script samples are in the appendices, architecture.md §8 and §9
