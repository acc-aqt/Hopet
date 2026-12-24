# Hopet Technical Architecture

> This document explains why Hopet is built the way it is. Code owns the facts; see [hooks-and-priority.md §4](./hooks-and-priority.md#4-fact-ownership) for which symbol owns what.

---

## 1. Overview

### 1.1 Project Positioning

**Hopet** is a native macOS desktop pet app designed for developers who work alongside AI command-line assistants (Claude Code). It translates the lifecycle of an AI session — from idle, responding and tool calls to needing the user to confirm something or answer a question — into the movements and expressions of a living little pet on the desktop, so that a single glance tells the user "what is the AI doing right now, and does it need me?"

### 1.2 Core Capabilities

The shipped capabilities are listed in the [README](../README.md#features), which owns that list. For the breakdown by version see [features.md §2.1](./features.md#21-feature-matrix); for planned work see §13.

### 1.3 Non-goals (v0.1)

- No cloud sync, account system, or theme store.
- No Windows / Linux ports.
- No built-in voice, TTS, or LLM inference.
- Does not replace the Claude Code terminal UI; it is only an "expression layer".

### 1.4 Audience

- Developers and contributors of the Hopet project.
- Developers who need to understand the hook protocol, for example to connect another AI tool (§12.1).
- Designers who need to understand the theme specification to create custom themes.

---

## 2. Glossary

| Term | Meaning |
| --- | --- |
| **Hopet.app** | The user-facing main app, providing pet rendering, the preferences panel, and the notch bar UI. |
| **Daemon layer** | The part of the app process that receives events and keeps session state: `IPC/`, `Core/` and `PermissionPrompter`. It is not a separate process or module. |
| **Session** | An active Claude Code session (one running instance), uniquely identified by `sessionId`. |
| **PetInstance** | The single global pet. Its state is aggregated from all active sessions. |
| **SessionBubble** | A bubble stacked above the pet, bound 1:1 to a Session, showing its directory, title, state and state duration. |
| **ThemePackage** | A theme at runtime: one animation per `PetState` plus metadata. |
| **Hook command** | The `hopet-emit` command line that Claude Code runs at lifecycle points to push events to Hopet. |
| **IPC Socket** | The Unix Domain Socket the app listens on, through which hooks deliver events. |
| **StateEvent** | One hook event in JSON format: `sessionId`, event kind, payload, etc. It carries what happened, not the new state; the state machine derives that. |
| **Notch Bar** | The notch bar UI: an information strip that docks to the notch area and expands. |

---

## 3. System Overview

### 3.1 Four-layer Architecture

```mermaid
flowchart TD
    subgraph L1["① Ingress layer"]
        CC["Claude Code hooks"] --> HE["hopet-emit"]
    end
    subgraph L2["② Daemon layer"]
        SS["SocketServer"] --> ER["EventRouter"]
        ER --> SM["SessionStateMachine"]
        ER --> SR["SessionRegistry"]
        ER --> PP["PermissionPrompter"]
        PP --> SR
        SR --> PA["PetAggregator"]
        PA --> SR
    end
    subgraph L3["③ Presentation layer"]
        PT["PetStageView"]
        NB["NotchView"]
        PN["PreferencesView"]
    end
    subgraph L4["④ Theme layer"]
        TS["ThemeStore"] --> TP["ThemePackage"]
    end
    HE <-->|"JSON frames over Unix socket"| SS
    SR -->|"@Published"| L3
    PT -->|"decisions, via InputCoordinator"| PP
    NB -->|"decisions, via InputCoordinator"| PP
    PT --> TS
    PN --> TS
```

### 3.2 Data Flow (a typical event)

1. The user sends a message to Claude Code in the terminal.
2. Claude Code fires the `UserPromptSubmit` hook, which runs `~/.hopet/bin/hopet-emit --tool claude-code --event user_prompt` (see §8.4).
3. `hopet-emit` parses the stdin payload and writes a normalized JSON event to `~/.hopet/run/hopetd.sock`.
4. `SocketServer` reads the frame and hands it to `EventRouter`, which finds or creates the Session by `sessionId`, asks `SessionStateMachine` for the next state of the main agent and stores `responding` in `SessionRegistry`.
5. The registry broadcasts the change; `PetAggregator` recomputes the pet state (§7.5).
6. `PetStageView` switches to the responding animation and `NotchView` updates its caption (`PetState.notchCaption`).
7. When Claude finishes replying and fires the `Stop` hook, the same pipeline moves the state to `completed`; about 2 seconds later it returns to `idle`. While subagents are still running, the session shows `toolUse` instead (§7.2).

Permission requests and AskUserQuestion use the same path, but the connection stays open until the user decides (§8.2).

### 3.3 Process Model

- **Single process**: Hopet.app is a macOS app bundle; all subsystems run in the same process.
- **No background launchd**: v0.1 does not register a LaunchAgent; the service stops when the user quits the app. Users who want it at startup can add it to the system's Login Items.
- **Child processes**: only `/usr/bin/ditto`, while importing a `.zip` theme. `hopet-emit` is an independent, short-lived process started by Claude Code and is not managed by Hopet; it may itself run `/bin/ps` to find the session's tty.

---

## 4. Technology Choices

### 4.1 Languages and Frameworks

| Layer | Technology | Rationale |
| --- | --- | --- |
| App entry / preferences panel / pet bubbles | **SwiftUI** (macOS 14+) | Declarative, compositional UI; the pixel-art look is provided consistently by the custom-drawn components in `Theme/PixelChrome.swift` / `Theme/PixelControls.swift`. |
| Frame-by-frame pet rendering | **SwiftUI `Image` frame sequence + `TimelineView`** | The built-in Hopi theme is sliced into 7×N PNG frames by `scripts/build-pet-animation.py`; GIF user themes are decoded with `ImageIO`, preserving variable frame delays; Codex pets decode v1 1536×1872 or v2 1536×2288 PNG / WebP sprite sheets directly with `ImageIO`, cropping only the contiguous visible standard frames from left to right to avoid playing transparent trailing cells. **No dependency on SpriteKit / SKView** — frame sequences + pixel-art rendering make no use of its feature set, and it would add SKScene lifecycle and hit-test complexity with transparent NSPanel windows. |
| Notch bar / pet window / menu bar | **AppKit** (`NSPanel`, `NSStatusItem`) + embedded SwiftUI | Needs `.nonactivatingPanel`, custom window levels, and cross-Space behavior, which SwiftUI scenes cannot provide. |
| IPC | BSD sockets (`AF_UNIX`) | No third-party dependencies; avoids Network.framework compatibility issues with Unix paths (see `SocketServer.swift`). |
| Concurrency | **Swift Concurrency** + **Combine** for state broadcasting | Core components such as `SessionRegistry` / `PetAggregator` are marked `@MainActor`; UI subscriptions use Combine `PassthroughSubject` / `@Published`. |
| Persistence | `JSONEncoder` + files, `UserDefaults` | `~/.hopet/config.json` and `UserDefaults` hold preferences ([preferences.md §4.3](./preferences.md#43-preference-keys)), `~/.hopet/themes/<id>/` holds user themes. Session state is not persisted (see §7.3). |
| Theme archives | System `/usr/bin/ditto` (Process) | Invoked when automatically scanning user theme `.zip` files, avoiding a third-party SPM dependency. On macOS, `ditto -x -k` has more reliable zip compatibility than `/usr/bin/unzip`; the importer skips leftover `__MACOSX` folders. |
| Command-line arguments (`hopet-emit`) | Hand-written flag parsing (`Sources/hopet-emit/main.swift`) | The binary should be as small as possible with zero dependencies (every hook firing does a fork-exec), so swift-argument-parser is unnecessary. |

### 4.2 Minimum System Requirements

- **macOS 14.0 Sonoma** or later.
  - The SwiftUI views use the two-parameter `onChange(of:)`, which needs macOS 14.
  - The notch is detected through `NSScreen.safeAreaInsets` and the `auxiliaryTop*Area` properties.
- **Apple Silicon first**, while remaining compatible with Intel (no Neural Engine dependency).

### 4.3 Build and Release

- **Toolchain**: Swift 5.10+ with SwiftPM; the Command Line Tools are enough. A universal binary needs a full Xcode install.
- **Packaging**: `scripts/build-release.sh` builds `dist/Hopet.app` and a `.dmg`. CI only builds and tests; it produces no artifacts. Releases are built locally with `--universal` and uploaded by hand to GitHub Releases, with a SHA-256 checksum.
- **Code signing**: no Apple Developer ID; the script signs ad hoc (`codesign --sign -`) and the app is not notarized. Gatekeeper therefore blocks the first launch; the workaround is in the [README](../README.md#install).
- **Homebrew distribution** (v0.2+, not implemented): possibly maintain our own tap (`brew install --cask <user>/hopet/hopet`) as circumstances allow. **No commitment to getting into the official Homebrew cask repository** — the official cask acceptance rules for unsigned apps keep changing, and acceptance depends on the signing/notarization status at that time.
- **Auto-update** (v0.2+, not implemented): Sparkle 2 (note: the Sparkle update flow for unsigned apps requires additional EdDSA signing configuration instead of code signing).

### 4.4 Dependency List

`dependencies: []` in `Package.swift` is intentional: Hopet and `hopet-emit` use only system frameworks and system tools. Zip extraction runs `/usr/bin/ditto` and image decoding uses ImageIO, so neither needs a package. Any new dependency must be justified in the PR description and approved by a human (see AGENTS.md §3).

---

## 5. Module Breakdown

The app is a single SPM target, with directories layered by responsibility (see AGENTS.md §2.1). The names below are subdirectories of `Sources/Hopet/`; `hopet-emit` is a separate target. The lists name the main types, not every type.

The directories are a convention, not modules, so the compiler does not enforce the arrows below. Every directory may use `Models/`. `IPC/` and `Pet/` depend on each other: `EventRouter` hands synchronous requests to `PermissionPrompter`, which holds the `SocketServer.ClientChannel` until the user decides.

```mermaid
flowchart LR
    App["App/"]
    Panel["Panel/"]
    Notch["Notch/"]
    Pet["Pet/"]
    Core["Core/"]
    IPC["IPC/"]
    Theme["Theme/"]
    Hook["HookKit/"]
    Models["Models/"]

    App --> Panel
    App --> Notch
    App --> Pet
    App --> Core
    App --> IPC
    App --> Theme
    App --> Hook
    Panel --> Core
    Panel --> Theme
    Panel --> Hook
    Panel --> Pet
    Panel --> App
    Notch --> Core
    Notch --> Pet
    Notch --> Theme
    Pet --> Core
    Pet --> Theme
    Pet <--> IPC
    IPC --> Core
    Hook --> Core
    Theme --> Core
    Core --> Models
```

### 5.1 Core/ (daemon core, pure logic)

- `SessionRegistry` (@MainActor `ObservableObject`) — all active Sessions + the single global `PetInstance`; broadcasts fine-grained changes through `mutations`
- `SessionStateMachine` (caseless enum) — pure functions `nextState(from:event:)` and `shownState(mainAgent:firstRequest:hasRunningSubagents:)`
- `PetAggregator` — subscribes to `SessionRegistry.mutations` and aggregates multiple sessions → a single pet by priority ([hooks-and-priority.md §3.2](./hooks-and-priority.md#32-algorithm))
- `ThinkingTimer`, `CompletedDecayTimer` — the time-based rules of §7.3
- `HopetConfig` (`Codable`) + `ConfigStore` (@MainActor `ObservableObject`) — the preferences in `~/.hopet/config.json` and their persistence
- `HopetPaths` (caseless enum) — all paths under `~/.hopet/`
- `HopetLog` (caseless enum) — leveled logging to the macOS unified log + `trace` lines on stderr (§10.3.2)

> Session state is not persisted. A restart loses all Sessions, which are rebuilt from later events (§7.3).

### 5.2 IPC/ (event ingress)

- `SocketServer` — Unix socket server built directly on BSD sockets. Its `ClientChannel` is one open connection: it can send one reply and reports when the peer disconnects
- `FrameCodec` — length-prefixed JSON frame encoding/decoding
- `EventRouter` (@MainActor) — applies `StateEvent`s to `SessionRegistry`; additionally:
  - Drops events while the listener toggle is off
  - Tracks the subagents of each session and processes subagent requests on the parent session (§7.4)
  - Removes dead sessions of the same directory when a session starts (`pruneStaleSiblings`, §7.3)
  - Releases requests that were resolved elsewhere (`PermissionPrompter.releaseRequests`, §7.2)

### 5.3 Pet/ (pet and bubble rendering)

- `PetWindowController` + `PetWindow: NSPanel` — the always-on-top, non-activating, cross-Space host window, its dragging and its saved position; `SceneRouter` binds visibility to the `pet.visible` preference
- `PetStageView` (SwiftUI) — one pet + the column of session bubbles directly above its head (**vertical stack + ScrollView**, see §12.4)
- `PetBadgeView` — the pet itself: the theme's animation for the current state, or a text badge when the theme has none
- `SessionBubbleView` — a single session bubble: default card / permission card / AskUserQuestion answer card / ExitPlanMode card / plain question card
- `SubagentListView` — the subagent line and list inside the default card (§12.4)
- `FrameAnimationView` — picks the renderer for each `FrameAnimation` case: PNG frame sequence, GIF or Codex pet sprite sheet
- `GIFAnimationView` — decodes user theme GIFs with `ImageIO` and preserves variable frame delays
- `InputCoordinator` — the entry point for user actions in the bubbles and the notch. It holds no state: decisions are forwarded to `PermissionPrompter`, and ✕ removes the session
- `PermissionPrompter` — owns the pending synchronous requests (`requestId` → open connection). It appends each request to the queue of its Session so the UI can show it, encodes the user's decision as a `PermissionResponse`, writes it back, and cleans up when the request is resolved elsewhere or `hopet-emit` disconnects

> There is no SpriteKit and no separate renderer or animation controller — SwiftUI + a transparent NSPanel handle all of this directly.

### 5.4 Notch/ (notch bar)

- `NotchDetector` — detects the notch through `NSScreen.safeAreaInsets`, and its width through the `auxiliaryTop*Area` properties
- `NotchWindowController` + `NotchWindow: NSPanel` — a borderless window docked to the notch area. On screens without a notch the same window can serve as a top bar. Both are controlled by the notch preferences in [preferences.md §4.3](./preferences.md#43-preference-keys)
- `NotchView` (SwiftUI) — two states: collapsed / expanded; `NotchExpandedCards.swift` holds the cards, which can resolve permission, plan and AskUserQuestion requests like the bubbles do

### 5.5 Panel/ (preferences panel)

- `PreferencesWindowController` — window + SwiftUI hosting controller
- `PreferencesView` — root view with the custom-drawn `PixelTabBar`; `PreferencesTab` lists the tabs, each with its own `*Tab` view
- `PreferencesPaneScaffold` — common shell for each tab (title, padding, scrolling)

The design is described in [preferences.md](./preferences.md).

### 5.6 Theme/ (themes)

- `ThemePackage` (struct), `FrameAnimation` (enum) — the runtime theme and the source of one animation (see §6.6)
- `DefaultTheme` (caseless enum) — the built-in Hopi theme (§9.3)
- `ThemeStore` (@MainActor `ObservableObject`) — theme list + active theme id
- `UserThemeStore` (caseless enum) — loads the user themes from `~/.hopet/themes/`
- `UserThemeImporter` (caseless enum) — validates and installs a GIF theme or a Codex pet, from single files, a folder or a `.zip`
- `CodexPet.swift` — the Codex pet format: manifest, sprite sheet layout, state mapping, decoding
- `PixelChrome.swift` / `PixelControls.swift` — pixel-art SwiftUI components. Design guidelines in [preferences.md §11](./preferences.md)

> There is no theme cache with eviction: the number of themes is small, so decoded frames stay in memory.

### 5.7 HookKit/ (hook tooling)

- `HookScriptTemplates` (caseless enum) — generates the hook entries for Claude Code (§8.4.2)
- `HookInstaller` — merges those entries into `~/.claude/settings.json` and can remove them again. It backs the file up before each rewrite, refuses to touch a file it cannot parse, and copies `hopet-emit` to `~/.hopet/bin/`
- `HookSetup` (@MainActor `ObservableObject`) — installs or refreshes the hooks at launch and on request, uninstalls them, and remembers the user's choice
- `HookDoctor` — reports whether the directories, socket, `hopet-emit` and hooks are in place

### 5.8 Models/ (shared value types)

The value types described in §6, plus `AnyCodable` for untyped JSON, and `PermissionDetails` / `VisibleText`, which turn a tool input into the text shown on the permission card and make invisible characters visible.

### 5.9 App/ (entry point)

- `HopetMain` (in `HopetApp.swift`) / `AppDelegate` — entry point and NSApplication lifecycle
- `MenuBarItem` — menu bar entry (`NSStatusItem`)
- `SceneRouter` — creates all subsystems, starts them in order and binds the windows to the preferences
- `AppInfo` — version number and feedback link

---

## 6. Data Model

The declarations live in `Sources/Hopet/Models/`; this section explains only what they do not say themselves. `StateEvent` and `PermissionResponse` are the IPC messages. Sessions, bubbles and the pet exist only in memory.

### 6.1 AI Tool

`AITool` in `Sources/Hopet/Models/AITool.swift`. `claudeCode` is the only supported tool. `custom` is reserved for future integrations: events with it are accepted, but no hooks can be installed for it.

### 6.2 Session

`Session` in `Sources/Hopet/Models/Session.swift`. Fields whose meaning is not obvious:

- **`id`**: the `session_id` from the hook. When it is missing, `hopet-emit` generates `anon-<8 characters>`; such events cannot be matched to later ones, so events with this id are dropped instead of creating a new bubble each time, and requests are handed back to Claude (§7.4).
- **`title`**: the first 32 characters of the **latest** prompt, without the leading context blocks an IDE adds (`<ide_selection>` and similar), so it follows the conversation. `displayTitle` falls back to the last directory name.
- **`terminalApp` / `terminalTty` / `terminalSessionId`**: the `TERM_PROGRAM` value (for example `iTerm.app`, not a bundle id), the tty, and `ITERM_SESSION_ID` or `TERM_SESSION_ID` of the hook process. They are informational: only the tty is used, in one trace line.
- **`lastActivityAt`**: time of the last event of any kind or change of the request queue; drives the cleanup rules in §7.3. `stateSince` only changes with the shown state, so the elapsed time runs on during subagent events.
- **`mainAgentState` / `currentState`**: the state the main agent's events act on, and the state the session shows. The second is derived (§7.2).
- **`lastAssistantMessage`**: start of the last reply, sent with the `Stop` hook; cleared by the next prompt.
- **`subagents`**: a `SubagentList` with the subagents of the session, including finished ones until the next user prompt, and what is known about their launch (§7.4).

Two fields hold what waits for the user:

- **`pendingRequests`**: the queue of open requests from all agents of the session, oldest first (§7.2). Each `PendingRequest` remembers the `agentId` that asked, nil for the main agent, and its `agentType` for the label on the card.
- **`pendingQuestion`**: display-only text from the main agent's `PreToolUse` hook, shown until the structured request arrives (§8.4.2).

`pendingPermission` and `pendingAskUser` are views of the first request in the queue, and `pendingKind` names the card to show:

- **`pendingPermission`**: a permission request. `details` holds the labeled text blocks for the card, built from the full tool input rather than the 256-character fields (§8.4.3), because Allow approves all of it. Long previews are still cut; the rules are in [features.md §3.4.1](./features.md#341-permissionrequest-auto-expand). For `ExitPlanMode`, `plan` holds the plan markdown and the card becomes a plan approval.
- **`pendingAskUser`**: a structured AskUserQuestion. `originalToolInputJSON` keeps the original tool input because the reply must return it with the `answers` added; Claude treats that as the tool result.

### 6.3 PetState

`PetState` in `Sources/Hopet/Models/PetState.swift`. The raw values double as file names of GIF themes, so renaming one breaks installed themes. What each state means and how the states rank is in [hooks-and-priority.md §2](./hooks-and-priority.md#2-petstate-priority).

### 6.4 StateEvent (IPC payload)

`StateEvent` and `EventKind` in `Sources/Hopet/Models/StateEvent.swift`; which hook sends which event is in [hooks-and-priority.md §1](./hooks-and-priority.md#1-complete-set-of-claude-code-hooks). Two optional fields control routing:

- **`requestId`**: set by `hopet-emit` only for `permission_ask`. It marks a synchronous request whose connection stays open for the reply.
- **`isSubagent`**: set when the hook input carries an `agent_id` (§7.4).

The reverse channel (Hopet → `hopet-emit`) has exactly one message, `PermissionResponse` in the same file. Its `decision` is `allow`, `deny` or `ask`; `ask` hands the request back to Claude's own prompt. `reason` is the feedback text on a deny, and `updatedInput` carries the AskUserQuestion answers.

### 6.5 PetInstance and SessionBubble

The pet is **globally unique**: all active sessions share one `PetInstance`. Its `aggregatedState` is the highest-priority session state, and `drivenBySessionId` names that session, the leader, whose bubble is highlighted (§7.5).

`SessionBubble` is the view model of one bubble, derived from its `Session` on every render. A bubble turns into a large card exactly while its session has a pending request; there is no flag for that. Whether the subagent list is expanded is the user's choice. `SessionRegistry.expandedSubagentLists` keeps it apart from the Session, because it must survive a dismissed bubble; it is forgotten when the session ends or Hopet quits. The elapsed time is not part of it either; the view computes it from `Session.stateSince`.

**Bubble lifecycle**:
- **Creation**: `session_start`, or for an unknown session any event that starts a flow: `user_prompt`, `pre_tool_use`, `permission_ask`, `ask_user`. Other events of an unknown session are dropped, because a late frame would otherwise create a zombie bubble. Of a subagent's events, only a request creates one (§7.4)
- **Update**: `SessionRegistry` publishes every Session change → `PetStageView` re-renders the list
- **Retirement**: the `SessionEnd` hook, the ✕ on the bubble or in the Overview tab, the cleanup rules in §7.3, or turning the listener off (a bubble with a pending card stays until it is resolved)

### 6.6 ThemePackage

`ThemePackage` and `FrameAnimation` in `Sources/Hopet/Theme/ThemePackage.swift`. Built-in and user themes share this one runtime type; §9 describes where each comes from.

- A state without an animation shows its `glyphs` text instead.
- `accentOverrides` is not used yet: state colors always come from `PetState.accentColor`.
- There is no transition model: `PetBadgeView` uses a short SwiftUI animation when the state changes.
- There is no `loop` field: every animation loops while its state lasts. `completed` looks like a one-off only because the state ends after about 2 seconds.

### 6.7 Theme Selection (single global theme)

The pet is globally unique, so there is only one global theme value: `HopetConfig.activeThemeId`. If per-directory or per-session themes are introduced in the future, they will be modeled separately.

---

## 7. Session State Machine

### 7.1 State Diagram

`SessionStateMachine.nextState(from:event:)` owns the transitions. It is a pure function: it takes the state of the main agent and one of its events and returns the next state, or nil when the event is ignored. What the session shows also depends on its requests and subagents, see §7.2. The diagram only shows the phases a session moves through; for the exact transitions and their events read the function, for the reasons behind them §7.2.

```mermaid
stateDiagram-v2
    state "working (responding, thinking, toolUse)" as working
    state "waiting for the user (permissionPrompt, askUser)" as waiting
    state "subagents working (toolUse)" as busy
    [*] --> idle
    idle --> working: turn starts
    working --> waiting: Claude needs the user
    waiting --> working: resolved
    working --> completed: turn ends, no subagents running
    working --> busy: turn ends, subagents running
    busy --> idle: last subagent finishes
    completed --> idle: short delay
    working --> errorInterrupted: API error ends the turn
    errorInterrupted --> working: next prompt
```

> The `error` event is **not in the state diagram**: `PostToolUseFailure` includes non-zero exits from commands such as `grep` / `head` / `ls` and fires far too often, so `error` only releases open requests of the agent whose tool failed (§7.2), and **the current `PetState` stays unchanged**. A turn ended by an API error arrives as the separate `stop_failure` event.

### 7.2 Transition Rationale

Every transition is in `SessionStateMachine.nextState(from:event:)`; which hook sends which event is in [hooks-and-priority.md §1](./hooks-and-priority.md#1-complete-set-of-claude-code-hooks). The transitions that are not obvious from the code:

- **Leaving `idle` without a prompt** (`pre_tool_use`, `ask_user`): a cold start. A session Hopet has not seen before is created in `idle` by the first event that starts a flow (§6.5), for example after an app restart or on a host that sent no `SessionStart`. Without these transitions the bubble would expand while the pet stayed idle.
- **`permission_ask` is no transition**: `hopet-emit` keeps the connection of every such request open, so it joins the queue, whichever agent asked and whatever the main agent's state is, and the queue decides what the session shows (see below). The main agent itself is therefore never in `permissionPrompt`.
- **`ask_user`**: only the main agent's `PreToolUse`, which announces a question before its request arrives (§8.4.2). After the end of a turn it is ignored like `pre_tool_use`, because it is most likely a late event; if a request does follow, the queue shows it.
- **`user_prompt` from any state**: a new prompt proves the turn is running again. It is how `errorInterrupted` clears, and the fallback when the `PostToolUse` that should end `askUser` was missed.
- **Leaving a waiting state without a hook event**: a decision in the bubble or notch takes the request out of the queue at once, because the matching `PostToolUse` may come late or never. The same happens when `hopet-emit` disconnects before the user decided, for example because Claude Code ended the hook.
- **`stop` from `askUser`**: Claude can end the turn after announcing a question whose request never arrives, so the waiting state must not last.
- **`stop_failure` from any state**: an API error ends the turn whatever the session was doing.
- **`error` changes nothing**: see the note in §7.1.
- **`session_start` after a compaction** continues the session but moves the main agent to `idle`, because the hook does not say whether its turn goes on. If it does, the next event shows it.
- **`session_end` is not a transition**: `EventRouter` removes the session from the registry, which retires its bubble and re-aggregates the pet.
- **Timer-driven changes** (`responding` → `thinking`, `completed` → `idle`) have no hook event and live in the timers, see §7.3.

**The shown state.** `Session.mainAgentState` moves with the events of the main agent. What the session shows, `Session.currentState`, is derived from it, the open requests and the running subagents. `SessionStateMachine.shownState` owns the rules. The reasons:

- An open request beats everything, because it needs the user.
- Subagents do not hide a main agent that is at work, or their tool calls would make the pet flicker. They do not hide a failed turn either: an API error must not disappear behind background work.
- Behind a main agent at rest, running subagents make the session look busy, so the pet does not seem finished before the work is.

`SessionRegistry.patch` derives the state again after every change of a session. No event handler or timer has to think of it, whichever way an agent appears, returns, finishes or is cleaned up.

`completed` belongs to the end of a main turn. If something hides it at that moment or during its 2 seconds, it is skipped, not postponed: the session goes to `idle` when the last subagent finishes. A background agent that reports back usually starts another main turn, and the end of that one is celebrated. The cleanup of lost subagents (§7.4) runs before the transition, so a turn that ends with only lost agents is celebrated too.

**Request queue.** Several agents of one session can ask at the same time, so `Session.pendingRequests` keeps all open permission, plan and AskUserQuestion requests in arrival order. The bubble and the notch show the first one; answering it brings up the next. `Session.requestCaption` is the line on the card that gives the position and the requesting subagent.

- Events of the main agent still count while the queue is not empty, but they only move `mainAgentState`. When the queue is empty, the session shows what follows from that state and the running subagents.
- A request of the main agent sets that state to `responding`: the request proves that the turn is running. A request of a subagent leaves it alone, so a session whose turn had already ended is busy only as long as subagents run.

**Releasing requests.** A card must not outlive its request, or its buttons would do nothing. Releasing a request closes its held connection without a reply and takes it out of the queue. `EventRouter.releaseSettledRequests` owns the list of events that do this. The reasons:

- An event releases only requests of the agent that sent it. It says nothing about the others: background subagents outlive the main turn and still wait for their answers after it.
- The end of a tool call shows that the decision was made elsewhere, and the end of an agent's turn that nothing waits for one any more.
- A new prompt counts as the end of the previous turn, because an interrupted turn sends no `Stop` hook. The prompt is then the first sign that it is over.
- During a compaction the main agent makes no tool calls, so a request it still has open is left over.

Two releases do not depend on an event of the agent:

- A disconnect of `hopet-emit` removes only the request of that connection.
- The removal of a session releases all its requests, whatever the reason. `PermissionPrompter` listens to the registry's `.removed` broadcast, so code that removes a session does not have to think of its requests. A `session_start` for a known session, for example after a resume, replaces that session and counts as a removal. The exception is a compaction (`source` is `compact`): it continues the session in place, so the requests of background subagents stay open.

The hooks do not say which request a tool event belongs to. When one agent runs tools in parallel, the end of one tool therefore also releases that agent's request for another. Nothing is lost: Claude shows its own prompt for it.

### 7.3 Timeouts and Degradation

| Rule | Description |
| --- | --- |
| **Automatic thinking upgrade** | `ThinkingTimer` scans every 500 ms and switches sessions that have stayed in `responding` for ≥ 8 s to `thinking`. The `thinking` state itself is not degraded further |
| **Completed naturally returns to idle** | `CompletedDecayTimer` scans every second and switches `completed` back to `idle` after ≥ 2 s |
| **Long-running toolUse** | `toolUse` **is never degraded to idle**, so long tasks such as `npm install` / `pytest` are not mistaken for idle halfway through. It ends with the next event, or with one of the cleanups below. The same holds for the `toolUse` shown for running subagents |
| **Stale session cleanup (10 min)** | `CompletedDecayTimer` also removes a session in any state after ≥ 10 min without an event (`Session.lastActivityAt`). A fallback for hosts such as the VS Code Claude extension that do not send the `SessionEnd` hook. Subagent events count as events of their session. A session with an open request is kept, because Claude is waiting for the user, and a request that leaves the queue restarts the 10 min. A session that is still alive returns with its next prompt or tool call |
| **Quiet subagent cleanup (10 min)** | `CompletedDecayTimer` removes a running subagent after ≥ 10 min without an event of its own (`Subagent.lastEventAt`), even while its session stays active; see §7.4. The removal restarts the 10 min of the session |
| **Same-directory dead session cleanup (90 s)** | `EventRouter.pruneStaleSiblings`: when a `session_start` arrives, other sessions of the same tool with the same `cwd` and no event for > 90 s are removed, unless they have an open request or running subagents: an agent inside one long command sends no events, and its later events would not bring the bubble back. Handles repeatedly launching `claude` in one directory without a `SessionEnd`. The terminal is not compared, and the state is no criterion: parallel sessions in one directory are legitimate, and a live one is often `idle` between turns |
| **Recovery after app restart** | Not done. Session state is not persisted; restarting the app loses all Sessions, and each one is rebuilt by its next event that starts a flow (§6.5) |

> Hopet **does not assume** hook scripts send heartbeats. "No events for x seconds" decides only when a session or subagent is considered dead. It changes what a session shows in two cases: the thinking upgrade, and the return to `idle` when the last running subagent is removed.

### 7.4 Subagent Events

A subagent does not get its own bubble — from the user's point of view, it is part of its session. Claude Code sends subagent events with the parent's session id and adds an `agent_id` and `agent_type`. Only the `agent_id` marks a subagent: `hopet-emit` turns it into `isSubagent`, and `EventRouter` looks at nothing else. The `agent_type` alone is no marker, because main sessions started with `claude --agent` send it too.

- **State events** from a subagent never move the main agent's state, so the main bubble does not flicker with the subagent's tool calls. They only decide whether agents are running, which shows once the main turn is over (§7.2). They count as activity of the session (§7.3), update its subagent list, see below, and release the subagent's own requests (§7.2). They create no session, so a bubble the user dismissed stays closed until the main agent does something or a request arrives.
- **Requests** (permission, AskUserQuestion) must reach the user, so they are processed on the parent session like its own: they join its queue (§7.2), the session enters `permissionPrompt` / `askUser` and the card attaches to its bubble. The session keeps its directory, because a subagent can run in its own worktree.

A request never waits unseen:

- If the session is unknown, for example after an app restart, the request creates it (§6.5), so the card has a bubble.
- If the hook input had no session id (`anon-`, §6.2), nothing later could be matched to the request. `EventRouter` closes the connection at once and Claude shows its own prompt.

**The subagent list.** `EventRouter.trackSubagent` keeps `Session.subagents` up to date. The list is flat: nested subagents and in-process teammates send the same events, and those do not say who launched an agent. Only the response of the `Agent` tool does, which for a foreground agent arrives when it has finished.

- `subagent_start` adds the agent or marks it as running again. A resumed agent gets a new start time, because the time it was finished is not work.
- `subagent_stop` marks it finished. A stop for an unknown id is ignored: Claude Code also sends it for internal agents such as prompt suggestions.
- A tool event or request of an agent without a row adds the row, because the start was missed, for example while the bubble was dismissed. Its elapsed time then counts from that event. Calls of `SubagentHandback` are the exception: an agent delivers its report with this tool as its last act, and the end of the call regularly arrives after `subagent_stop`. It would list a finished agent as running if the bubble was dismissed and came back in between.
- After a stop, only a new tool call or request with a later timestamp marks the agent as running again. Hook processes overlap, so the last events from before the stop can arrive after it. Timestamps have a resolution of one second, so a new call within the second of the stop is not recognized; the next one is.
- The description comes from the `Agent` tool call. It is attached only when the response of that call names the agent's id (`post_tool_use` of the launching agent); it is never matched by type or order, because a wrong label is worse than none. For a background agent the link arrives right after the launch, sometimes before `subagent_start`, so `SubagentList` keeps it apart from the rows, and it never adds one. For a foreground agent it arrives when the agent has finished; until then the row shows the type.
- The activity is the tool call the agent runs now: `pre_tool_use` or a request sets it, and the end of the same call or `subagent_stop` clears it. Agents can run several tools at once, so the end of another call leaves the newest one shown. Calls are compared by the shown text.
- `user_prompt` removes finished agents. Claude Code runs `UserPromptSubmit` also when a background agent reports back to its session; such a prompt starts with `<task-notification>` and removes nothing, or finished agents would vanish as soon as they report. It also leaves the session's title and prompt text as they were, because the user did not write it.
- Claude Code's built-in `web-fetch` agent gets no row, neither for its tool events nor for its requests. It sends no `SubagentStart` or `SubagentStop` to the hooks (checked with a live session), so its row would never finish and the session would look busy until the 10-minute cleanup. It is recognized by its `agent_type`. Its requests are shown and answered like those of any other subagent, and its events still count as activity of the session.
- `session_start` empties the list, except after a compaction, which continues the same session while background agents keep working (§7.2).

**Lost stop events.** An agent whose stop never arrives, for example because it was killed, would stay in the list as running forever. A running agent is therefore removed in two cases:

- **At the end of a main turn**, when it is missing from the `background_tasks` of the `Stop` hook and is not possibly a nested agent, see below. The ids of background subagents there are their agent ids; this was checked with Claude Code 2.1.357, because the hook documentation does not say so. An empty list means that no agent is left. Without a list, nothing is removed.
- **After 10 minutes without events**, whatever the main agent does (§7.3). This is the fallback for sessions whose main turn does not end.

Details of the turn end:

- Only the `Stop` of the main agent counts. `SubagentStop` has the same list, but still names the stopping agent as running. `StopFailure` has none.
- An agent that started less than 10 seconds before the event is kept. `hopet-emit` waits up to 5 seconds for the transcript, so the list is older than the event and can miss an agent that has just started.
- The list also names shell commands and other tasks, whose ids match no agent. In-process teammates have the type `teammate`, and it is not documented whether their task id is the agent id. If a listed teammate matches no known agent, any row could be that teammate, so nothing is removed and the 10-minute fallback has to do.
- The list does not name every nested agent: a foreground agent launched by a background agent is missing while it still works, and only its parent is listed (checked with Claude Code 2.1.357). A missing agent is therefore removed only if the main agent is known to have launched it (`SubagentList.idsLaunchedByMainAgent`, from the response of the `Agent` tool), or if the list names no known running agent that could be its parent. Any other missing agent is left to the 10-minute fallback.

For both cases:

- An agent with an open request is never removed: its hook is still connected and it waits for the user. Once the request is settled, its 10 minutes start again.
- Finished agents are not affected.
- A later event of a removed agent brings its row back like that of an agent whose start was missed: as running, with the elapsed time counted from that event.
- Known limit: an agent sends no events while it is inside one command, so a command longer than 10 minutes makes it disappear early. Its next event brings it back as long as the session has its bubble. That is why the removal counts as activity of the session: with a quiet main agent, both would otherwise be removed in the same scan, and events of a subagent create no session. A command that runs more than about 20 minutes in an otherwise quiet session still loses the bubble until the main agent does something.

### 7.5 Aggregated Pet State (multiple sessions → single pet)

The priority order, tie-break, algorithm and edge cases are covered in [hooks-and-priority.md §2 and §3](./hooks-and-priority.md#2-petstate-priority). This section only describes how a change reaches the UI:

```
SessionRegistry.patch(_:at:_:)      ← also behind transition and updateRequests
    │  mutations: .stateChanged     ← only when the shown state changes
    ▼
PetAggregator.recompute()           ← on the next main run loop pass; also on .added / .removed
    │  SessionRegistry.updatePet
    ▼
SessionRegistry.pet                 ← @Published
    ├─▶ PetStageView                ← pet animation and leader highlight
    └─▶ NotchView                   ← caption and expanded card
```

`patch` broadcasts `.fieldsUpdated` when the shown state stays the same, and `recompute` updates the pet only when its state or leader changed, so repeated events do not restart an animation.

---

## 8. Appendix A: IPC Protocol

### 8.1 Transport

- **Type**: Unix Domain Socket (STREAM), BSD socket API on both ends
- **Path**: `~/.hopet/run/hopetd.sock`. The system limits socket paths to about 104 bytes; with a longer home path the server cannot start
- **Permissions**: `0600`, readable/writable only by the current user
- **Availability**: created when Hopet.app launches and deleted on quit. A socket file left over from a crash is deleted at launch without checking whether anyone still listens on it, so a second running instance takes over the events of the first

### 8.2 Frame Format

Length-prefixed JSON, the same in both directions:

```
┌─────────── 4 bytes ───────────┬──────── N bytes ────────┐
│  payload length (UInt32 BE)    │   UTF-8 JSON payload    │
└───────────────────────────────┴────────────────────────┘
```

Each connection carries one `StateEvent` frame from `hopet-emit`. What follows depends on the event:

- **Fire and forget** (every event except `permission_ask`): `hopet-emit` exits after sending and Hopet closes the connection. There is no acknowledgement.
- **Synchronous request** (`permission_ask`, which includes AskUserQuestion): `hopet-emit` keeps the connection open and waits. Hopet answers with one `PermissionResponse` frame, which `hopet-emit` translates into the hook output Claude expects.

A synchronous request has no timeout on either side, because the user may be away and a timeout would leave a card whose buttons do nothing. It ends in one of three ways: the user decides; Hopet closes the connection without a reply, and `hopet-emit` prints `{}` so Claude uses its own prompt; or `hopet-emit` is terminated, and Hopet removes the card.

Both sides reject oversized frames: `FrameCodec.maxPayloadBytes` for events, and a similar limit in `hopet-emit` for the reply. Failures are silent and never block Claude: without a running app `hopet-emit` exits 0 with no output.

### 8.3 StateEvent JSON Schema (v1)

The fields are the properties of `StateEvent` in `Sources/Hopet/Models/StateEvent.swift` (meaning: §6.4). `hopet-emit` must not depend on app symbols (AGENTS.md §2.1), so it builds the same JSON by hand; a field change needs both files. Rules that the types do not show:

- `timestamp` is an ISO 8601 string.
- Optional fields are left out, not sent as `null`.
- An event with an unknown `tool` or `event` value cannot be decoded and is dropped.
- `schema` is always `1`; the receiver does not check it yet.

### 8.4 Claude Code Hook Script Examples

#### 8.4.1 `hopet-emit` Helper

To avoid quote/newline/backslash injection risks when building JSON through shell string concatenation, the hooks call a small Swift CLI tool. `HookInstaller` copies it to `~/.hopet/bin/hopet-emit` at every app launch, so the hook commands keep a stable path. Its responsibilities are narrow:

1. Read the raw Claude hook JSON from stdin
2. Merge it with the command-line arguments and the terminal identity into a `StateEvent` JSON (serialized, never string concatenation)
3. Send it as a length-prefixed frame to the socket
4. For `permission_ask`, wait for the reply and print the decision for Claude (§8.2)

`hopet-emit --help` lists the arguments. `--require` and `--exclude` filter on the stdin JSON (field paths support dot-separated nesting, e.g. `tool_input.command`):

- **All** `--require` conditions must be satisfied for the event to be sent
- If **any** `--exclude` condition is satisfied, the event is **not** sent
- When conditions are not met, the helper exits 0 silently and **sends no event**

The decision of "which hook maps to which event" lives in these flags inside settings.json, so there are no shell scripts. The rules can change with an app upgrade: outdated hook commands are replaced at launch, unless the user uninstalled the hooks.

#### 8.4.2 Hook Registration and Routing

`HookScriptTemplates.claudeHooks(emitPath:)` owns the entries that `HookInstaller` merges into the `hooks` dictionary of `~/.claude/settings.json`. Every entry is a plain `hopet-emit` command line (§8.4.1).

**Two key routing design points**:

1. **AskUserQuestion routing**: `AskUserQuestion` is a built-in Claude Code tool; every call goes through the standard `PreToolUse` / `PostToolUse` hooks, and `tool_name == "AskUserQuestion"` in the payload is a very reliable discriminator. Hopet splits each of these two hooks into two registrations: `--require` captures AskUserQuestion and routes it separately to `ask_user` / `ask_user_resolved`, and `--exclude` removes AskUserQuestion from the regular `pre_tool_use` / `post_tool_use` to avoid double-sending.
   > **Synchronous answering** for AskUserQuestion (with `requestId`, replying with `updatedInput.answers`) actually goes through the **`PermissionRequest`** hook — the `AskUserQuestion` call itself passes through Claude's permission system internally, triggering that hook with `tool_name == "AskUserQuestion"`. The `ask_user` path on `PreToolUse` is fire-and-forget: it moves the session to `askUser` early and shows a display-only card. Then `PermissionRequest` brings the `requestId` and the full questions, replaces that card with the answer card and waits for the answer. `EventRouter` recognizes this case by the tool name and treats it as `ask_user`.
2. **PermissionRequest routing**: only `PermissionRequest` is registered. Earlier versions also registered `Notification + --require notification_type=permission_prompt` as a compatibility fallback, but in practice both hooks fired concurrently and double-sent the same permission event, so it was removed entirely (see [hooks-and-priority.md §1.1](./hooks-and-priority.md#11-subscribed-claude-code-hooks), note 1).

#### 8.4.3 The Payload Allow-List

`hopet-emit` copies only allow-listed fields of the Claude hook stdin into `StateEvent.payload` and drops everything else, to reduce exposure of sensitive data (§10.3). The list is owned by `allowedKeys` in `Sources/hopet-emit/main.swift`.

- String values are cut to 256 characters. Dotted entries such as `tool_input.command` are copied as separate, equally cut fields. The nested `tool_input` object is passed whole, because the permission card must not be limited to 256 characters (its own limits are in [features.md §3.4.1](./features.md#341-permissionrequest-auto-expand)) and the AskUserQuestion card needs the full question list.
- `agent_id` and `agent_type` are included so Hopet can tell which agent sent an event (§7.4). An agent's report is not, neither as `last_assistant_message` nor as the `tool_input` of the `SubagentHandback` tool, with which an agent passes its report on. That tool is the only one whose input is dropped.
- `background_tasks` is not in the list either: `hopet-emit` adds it itself, only for the `Stop` hook and only with the `id`, `type` and `status` of each task. Descriptions and commands are dropped. A list of more than 200 tasks is left out as a whole to keep the frame below 1 MiB (`FrameCodec.maxPayloadBytes`), because a shortened list would report agents as gone.
- `tool_response.agentId` is the only field taken from a tool response, and only for the `Agent` tool. It links the task description to the launched agent (§7.4). The rest of that response, which repeats the prompt and can contain the agent's report, is not forwarded.
- `assistant_message` is not in the list: `hopet-emit` adds it itself for the `Stop` hook, from stdin or from the transcript.

### 8.5 Codex Hooks (removed)

Codex was removed as a session source: the Claude-only fork needs no `~/.codex` access, so the Codex CLI hooks, the `~/.codex/hooks.json` / `config.toml` installer and the Codex VSCode / Cursor rollout watcher are gone. Importing Codex pet packages as themes is unaffected (see [features.md §3.7.3](./features.md#373-quick-guide-to-custom-themes)).

---

## 9. Appendix B: Theme Package Specification

> The user-facing format and import flow are described in [preferences.md §5](./preferences.md) and [features.md §3.7.2](./features.md#372-importing-user-themes). This section only covers the reasons and future plans.

### 9.1 Current Form: User Custom Themes

User themes live in `~/.hopet/themes/<id>/`, each with a `manifest.json` (`UserThemeManifest`). There are two asset formats:

- **GIF theme**: one GIF per `PetState`, named after its raw value. All 8 are required; if one is missing, the theme is skipped.
- **Codex pet**: the original `spritesheet.png` or `spritesheet.webp`, with the metadata of its `pet.json` kept in the manifest.

Both use `schemaVersion` 1. The format fields are optional and a manifest without them is a GIF theme, so themes installed before Codex pet support keep working.

The app generates the `id`: the slug keeps the directory readable, the random suffix prevents name collisions, and the `user.` prefix keeps it apart from the built-in `hopi.default`.

### 9.2 Import Flow

`UserThemeImporter` accepts eight single GIFs, or a folder / `.zip` that it scans for a GIF theme or a Codex pet. The checks exist for these reasons:

- The GIF type is checked by content type (UTI) and by opening it and finding at least one frame, so a broken file is rejected at import instead of showing an empty pet later. macOS derives the content type from the file extension, so another image format renamed to `.gif` is not caught ([preferences.md §5.3.C](./preferences.md#53c-persistence)).
- The Codex sprite sheet must match the exact dimensions of its version, and its visible frames must be contiguous, so no blank frames are played. It is copied unchanged, which keeps its alpha channel.
- If copying or writing the manifest fails, the partial directory is deleted.

The Codex pet state mapping is fixed in `CodexPetStateMapping`; [features.md §3.7.3](./features.md#373-quick-guide-to-custom-themes) gives the reasoning.

### 9.3 Built-in Hopi Theme

Nothing is written to `~/.hopet` and no manifest is read — `Sources/Hopet/Theme/DefaultTheme.swift` constructs the `ThemePackage` in hard-coded form, with each `PetState` pointing to the PNG frame sequence under `Resources/Themes/Hopi/seal-<state>/` in the app's resource bundle. The frame sequences are sliced from `DevDocs/assets/seal-<state>-spritesheet.png` by `scripts/build-pet-animation.py` (see AGENTS.md §5.1).

### 9.4 Future Plans (v0.3+)

- `.hopettheme` zip distribution + safe extraction checks (zip slip protection: reject absolute paths / `..` / symlinks / total size cap / staging UUID directory / second realpath check)
- Chrome color scheme / glyphs overrides bundled within theme packages
- Signature verification for the theme store

None of these exist yet or are in the v0.1/v0.2 scope.

---

## 10. Security and Privacy

### 10.1 Sandbox

- v0.1 **does not enable the App Sandbox** (it needs to write `~/.claude/settings.json` and create a socket), and is distributed un-notarized with an ad-hoc signature.
- v0.2 considers Sandbox + User-Selected File Access; hook installation would change to guiding the user to drag in the config files.

### 10.2 Network

- The app is fully offline: it makes no outbound network requests. The feedback link in the About tab opens in the user's browser.
- Planned and not implemented: update checks (Sparkle, v0.2+) and a theme store, both only with explicit user opt-in.

### 10.3 Data Boundaries

#### 10.3.1 Does it leave the machine?

No data leaves the machine. What Hopet handles, and where it stays:

| Data | Where it stays |
| --- | --- |
| Session metadata (sessionId / cwd / terminal / timestamps) | In memory, until the session is removed |
| User prompt | In memory: the first 256 characters of the latest prompt, shown in the notch details, and the title derived from it |
| Claude's reply | In memory: the first 120 characters. `hopet-emit` reads the end of the transcript file to find it |
| Tool input | In memory, complete, while its permission or question card is pending |
| Subagents (id, type, start and end time, and the running tool with a file name or the first 100 characters of a Bash command) | In memory, until the next prompt after they finished or until the session is removed; the running tool until its call ends |
| Task descriptions of subagents | In memory: the first 100 characters, until the session ends, restarts or is removed |
| Theme resources | `~/.hopet/themes/` |
| Crash logs | Hopet collects none |

#### 10.3.2 Full payloads are never persisted

The raw JSON of hook input may contain sensitive data such as the full prompt, tool input, tool output and file paths. By default Hopet writes none of it to disk:

- `hopet-emit` forwards only allow-listed fields (§8.4.3). Of tool output (`tool_response`) only the id of a launched agent is among them, so the output itself never reaches the app.
- Sessions are not persisted (§7.3).
- The app has no log file. `HopetLog` has two outputs:
  - `info` / `warn` / `error` go to the macOS unified log (subsystem `io.github.acc-aqt.hopet`). They report app events such as startup, hook installation and invalid settings or themes, including file paths and error texts, but nothing from hook payloads. `debug` messages are off.
  - `trace` lines go to stderr, which is visible when the app is started from a terminal. They contain the event kind, tool, state changes, decisions, the last directory name of a new session, error texts and the first 8 characters of session and request ids. Two lines go further: `stop` prints the first 32 characters of Claude's reply, and the same-directory cleanup prints the full working directory.

**Exception: `hopet-emit` troubleshooting log.** `hopet-emit` writes nothing to disk by default. When the hook process environment contains `HOPET_EMIT_DEBUG=1`, it appends each outgoing envelope (which includes payload fields such as the prompt and tool input) plus terminal-detection diagnostics to `~/.hopet/logs/emit-debug.log`. The file is opened with mode 0600 and re-tightened to 0600 on every write. This is a developer opt-in set outside the app, so the app does not show that it is active.

If a user-facing log level is added later and records payload fields, the menu bar must show a red debug badge to warn the user that sensitive data is being recorded.

### 10.4 Permissions

The app needs no macOS privacy permissions:

- **Permission / AskUserQuestion answers** go entirely through the synchronous hook socket reply channel, with no dependency on Accessibility or Automation.
- **Notifications**: banners are not implemented (planned for v0.2, §13). They will require User Notifications authorization.
- **Free typing in a bubble to send messages to a session** is not done in v0.1 (see §12.5).

---

## 11. Storage Layout

```
~/.hopet/
├── config.json                 # HopetConfig; keys in preferences.md §4.3
├── themes/
│   └── <user-theme-id>/        # user-imported theme, format in §9.1
├── bin/
│   └── hopet-emit              # Swift CLI helper; every hook sends events through it
├── run/
│   └── hopetd.sock             # IPC Unix socket (while the app runs)
└── logs/
    └── emit-debug.log          # only with HOPET_EMIT_DEBUG=1, see §10.3.2
```

- `HopetPaths` owns these paths. The app creates the directories at launch.
- The built-in Hopi theme has no directory here (§9.3), and Session state is not persisted (§7.3).
- `emit-debug.log` is never rotated or deleted by Hopet.
- Outside `~/.hopet`, Hopet writes its hook entries to `~/.claude/settings.json`, with a `settings.hopet.<timestamp>.bak` copy beside it before each rewrite, and keeps the visibility toggles in `UserDefaults`.

---

## 12. Extension Points

### 12.1 Integrating a New AI Tool

Only Claude Code is supported. The event format is tool-neutral, but there is no plug-in interface; another tool means code changes:

1. Add a case to `AITool`, including `recognized`, which drives hook installation and the listener toggles
2. Add its hook entries to `HookScriptTemplates` and its settings file to the `switch` statements in `HookInstaller`
3. Add its listener preference to `HopetConfig.Listeners`
4. Map its hooks to the existing `EventKind`s with `hopet-emit` flags; no shell script is needed (§8.4.1)

The state machine, registry and aggregator need no changes. The synchronous replies do: `hopet-emit` prints Claude's `PermissionRequest` output format, and the cards rely on Claude's tool names (`AskUserQuestion`, `ExitPlanMode`).

### 12.2 Replacing the Renderer

`FrameAnimation` is the extension point: a new animation source is a new case plus its branch in `FrameAnimationView`, as was done for Codex pets. There is no renderer protocol; one is only worth adding when a second rendering technology (for example Live2D or Lottie) is actually planned.

### 12.3 Reserved for Cloud Sync

Not implemented; considered for v0.3 (§13).

- `config.json` and theme packages are self-contained files, so they could be synced via iCloud Drive or a user-specified sync directory. `petPosition` is specific to one machine's displays and would have to stay local.
- Session state would not be synced (it is runtime data).

### 12.4 Session Bubble Layout Algorithm

The pet is globally unique, and the bubble column is a **vertical stack pinned above the pet's head + ScrollView** — no longer orbiting (the orbit layout easily went out of bounds at screen edges, the leader arc's visual pointer could not be hit-tested, and placing 6+ bubbles around a single seal was visually crowded). Implemented in `Sources/Hopet/Pet/PetStageView.swift`.

**Layout parameters**: the estimated card heights per `pendingKind`, the number of default cards visible at once, and the spacings are constants at the top of `PetStageView`.

**Arrangement rules**:

1. Sorted by `Session.startedAt` descending: the newest session is at the head of the list (top), the oldest at the end (directly above the pet's head)
2. Viewport height = the smaller of an estimate and a bound (`PetStageView.bubbleViewportHeight`), where estimate is the sum of each bubble's estimated height by `pendingKind`, its subagent list and the spacing. The bound is the larger of the default cards visible at once and one plan-approval card, plus the tallest subagent list, so expanding a list does not push another card out of view
3. The viewport uses only the estimate, never the measured height: feeding the measurement back made the two drive each other and cut off the top card. The estimates are deliberately generous for the same reason. The measured height only drives the scroll thumb and re-scrolling
4. When the content is shorter than the viewport, all bubbles are bottom-aligned, directly above the pet's head
5. When it is taller, the top overflows; the `PixelScrollThumb` on the right indicates this and the user scrolls up to see more
6. When a pending card appears, the list scrolls to it; with several, to the one of the newest session. Otherwise it keeps the bubble in view whose subagent list the user expanded last, or stays at the oldest bubble
7. The window height follows the viewport, with the pet pinned to the bottom, so an empty bubble area never keeps the pet out of the upper half of the screen

**Leader highlight**: the bubble of `PetInstance.drivenBySessionId` gets a slightly thicker border than the others.

**Default card**: directory and title in the first line, with a `stateDurationPhrase` ("running 3s" / "5m ago") on the right; `lastAssistantMessage` in the second line, or the state label when there is none. The ✕ in the top-right corner clears zombie bubbles — if a live session is closed by mistake, its next event that starts a flow (§6.5) brings it back. Once the session has subagents, `SubagentListView` follows below. Its summary line and rows have fixed heights (a running agent's row has two lines, a finished one's has one), so the estimate can include the exact height of the list.

**When a Permission is triggered**: the bubble becomes a decision card with the tool name, the tool input (scrollable, with invisible characters made visible and long previews cut, see [features.md §3.4.1](./features.md#341-permissionrequest-auto-expand)) and Deny / Handoff / Allow. Handoff sends `ask`, so Claude uses its own terminal prompt. `ExitPlanMode` gets a plan-approval card instead, with the plan markdown and a feedback field whose text is sent as the deny reason.

**When AskUserQuestion is triggered**: the bubble becomes an answer card with Claude's question, its options and a custom text field. Multiple questions are answered page by page; a `multiSelect` question has checkboxes instead of the text field, and the checked labels are joined on submit. Submitting the last page sends a single `allow` reply whose `updatedInput` is the original tool input plus `answers`, so Claude gets the result directly (no reliance on PTY injection or terminal automation; works across all hosts). ✕ hands the question back to Claude's own prompt.

The notch shows cards for the leader session (§5.4). Its permission card offers the same decisions. Its plan card has only **Keep Planning** and **Approve**: no handoff and no feedback field. Its AskUserQuestion card has a text field only for questions without options.

### 12.5 About "free-form message input in bubbles" — a feature not done in v0.1

Pet bubbles **do not provide** an entry point for "typing freely on an idle session and injecting it into Claude". The reason is that macOS has no clean, general-purpose path for reverse stdin injection:

| Candidate approach | Status |
| --- | --- |
| TIOCSTI ioctl | macOS 11+ restricts the controlling tty; third-party processes get `errno=EACCES` |
| AppleScript (iTerm2 `write text` / Apple Terminal `keystroke`) | Only works for iTerm / Apple Terminal; VS Code / Cursor / Ghostty / Warp etc. have no interface |
| CGEvent global keyboard simulation | Requires Accessibility permission + bringing the target window to the front; targeting is extremely fragile in multi-pane IDE setups, and stealing the user's keyboard focus is a terrible experience |
| Writing to the PTY slave file | Slave writes go in the output direction and do not reach stdin |
| Obtaining the PTY master fd of the claude child process spawned by an IDE extension | Held by the IDE extension process; not accessible to third-party processes |

**The only two paths that can close the loop from an engineering standpoint** both require changing how the CLI is launched or adding extra components, which is beyond v0.1's scope:

- **PTY wrapper (hopet-pty)**: the user runs `hopet-pty claude` instead of `claude`; Hopet holds the PTY master fd itself and can inject freely. Requires an alias in the shell rc. Claude child processes spawned by Cursor / VS Code extensions bypass the alias, so **this path does not work for the IDE built-in Claude extension scenario**.
- **Companion IDE extension**: write a Hopet extension that injects via `vscode.window.activeTerminal.sendText(...)`. Requires users to install an extra component, and requires investigating whether the target extension exposes a public "send message to the current conversation" command.

Both are left for evaluation in later versions. The v0.1 boundary is clear:

- ✅ Permission Allow / Deny / hand off to terminal — via the hook socket, across all hosts
- ✅ AskUserQuestion structured answers — via the hook socket + `updatedInput.answers`, across all hosts
- ❌ Typing freely in an existing session's bubble to inject a message (the feature discussed in this section)
- ❌ Clicking the pet itself → choose directory + enter the first command → launch a new terminal session (the same class of problem as "free input": Hopet cannot hold the new session's stdin and could at most copy the command to the clipboard for the user to paste; this "looks guided but is actually disconnected" experience has been removed from v0.1)

---

## 13. Milestone Roadmap

> This section owns planned scope. What has shipped is owned by the [README](../README.md#features).

### v0.1 (MVP — completed)

**Must-have**:

- [x] Core: SocketServer + FrameCodec + EventRouter + SessionRegistry + SessionStateMachine + PetAggregator + ThinkingTimer + CompletedDecayTimer
- [x] `hopet-emit` Swift CLI helper: length-prefixed JSON frames, allowlist field filtering, Stop hook extracts `assistant_message` from the transcript
- [x] Claude Code hooks (which ones: [hooks-and-priority.md §1](./hooks-and-priority.md#1-complete-set-of-claude-code-hooks))
- [x] Built-in Hopi theme (8 state animations with 21 or 28 frames; sprite sheets sliced by `scripts/build-pet-animation.py`)
- [x] Single global PetInstance + SwiftUI frame animation + aggregated state switching
- [x] SessionBubble rendering: **vertical stack pinned above the pet's head + ScrollView**, directory / title / state / duration, leader highlight, automatic expansion for Permission / AskUser / ExitPlanMode
- [x] NotchWindow collapsed / expanded states + fallback top bar on models without a notch (`notch.fallbackBarEnabled`)
- [x] **PermissionRequest bubble decisions**: Allow / Deny / Handoff (synchronous reply over the hook socket)
- [x] **AskUserQuestion bubble answers**: option buttons + custom text + multiSelect set (hook reply carries `updatedInput.answers`)
- [x] **ExitPlanMode bubble plan-approval**: plan markdown display + Approve / keep planning (custom feedback as the deny reason)
- [x] Preferences panel (tabs: [preferences.md §2](./preferences.md))
- [x] HopetConfig persistence (keys: [preferences.md §4.3](./preferences.md#43-preference-keys))
- [x] User theme import (8 GIFs or a Codex pet; supports automatic scanning of folders / `.zip`)
- [x] Pixel-art visual system ([preferences.md §11](./preferences.md))
- [x] Automatic hook install at launch + HookDoctor
- [x] Listener soft-mute toggle (hook files untouched; events are silently dropped in EventRouter)

**Not yet delivered in v0.1 (does not block release, but recorded)**:

- ⛔ Onboarding wizard (planned in features.md §8.1, not implemented)
- ⛔ Notification Center banners (no UserNotifications code exists)
- ⛔ Shortcut recording / global shortcuts (features.md §7)
- ⛔ Session recovery on app restart (explicitly abandoned, see §7.3)

**Explicit out (architecturally ruled out)**:

- ⛔ **Typing freely in a bubble to inject messages into an existing session** (see §12.5; macOS has no clean, general-purpose injection path; would need a PTY wrapper or an IDE extension)
- ⛔ MCP `Elicitation` / `ElicitationResult` routing (to be evaluated in v0.2)
- ⛔ `.hopettheme` zip distribution (v0.3+)
- ⛔ Sparkle auto-update (v0.2+)
- ⛔ `hopet` CLI companion (v0.2+)

### v0.2 (enhancements)

- [ ] Route MCP `Elicitation` / `ElicitationResult` to ask_user / ask_user_resolved
- [ ] Evaluate the two candidate paths for "injecting messages from bubbles into an existing session" (PTY wrapper / IDE extension) and ship one
- [ ] Notification Center banners (Permission / AskUser / Completed / Error categories)
- [ ] Onboarding wizard + permission guidance
- [ ] `hopet` CLI companion (doctor / theme / send)
- [ ] Sparkle 2 + EdDSA signing

### v0.3 (polish)

- [x] Hook uninstall in the Hooks tab ([features.md §5.2](./features.md#52-uninstallation))
- [ ] `.hopettheme` zip distribution + safe extraction checks (see §9.4)
- [ ] Theme creation guide + sample project
- [ ] User-defined state → animation mapping (edited in preferences)
- [ ] Sound feedback (completion / permission request)
- [ ] iCloud Drive config sync (optional)
- [ ] Consider adopting the App Sandbox

---

## Related Documents

- This document focuses on "how it is built"; for the user-facing "what it does", see [features.md](./features.md).
