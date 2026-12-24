<p align="center">
  <img src="./DevDocs/assets/hopi-cardboard-box-pixel.png" alt="Hopet" width="160" />
</p>

<h1 align="center">Hopet</h1>

<p align="center">
  A macOS desktop AI pet that shows what your
  <a href="https://claude.com/claude-code">Claude Code</a> agents are doing:
  thinking, running tools, waiting for confirmation, asking for permission,
  or wrapping up, all through animations and speech bubbles so you can keep
  track without switching back to the terminal.
</p>

<p align="center">
  <img src="./DevDocs/assets/hopet-demo.gif" alt="The terminal is minimized while Claude Code works. The pet stays next to TextEdit, takes a typed answer to a question and a click on Allow, and shows the result." width="800" />
</p>

<p align="center">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT" /></a>
  <img src="https://img.shields.io/badge/Swift-5.10-F05138.svg?logo=swift&logoColor=white" alt="Swift 5.10" />
  <img src="https://img.shields.io/badge/macOS-14%2B-000000.svg?logo=apple&logoColor=white" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/SwiftPM-compatible-brightgreen.svg" alt="SwiftPM compatible" />
  <img src="https://img.shields.io/badge/SwiftUI-AppKit-007AFF.svg" alt="SwiftUI + AppKit" />
</p>

---

## About

Hopet is a desktop AI coding companion for macOS that turns the live
session state of Claude Code into something you can actually
see: thinking, calling tools, awaiting confirmation, requesting
permission, completing, or failing — every transition is expressed
through pet animations, inline bubbles, and the Dynamic Notch / top
status bar.

It is not another chat window, but a lightweight companion layer that
lets you stay in your editor and still know, at a glance, what the agent
is doing, whether it needs you to step in, and whether the session is
making progress — without switching back to the terminal.

Hopet lifts the agent lifecycle out of the command line and makes it
clearer, and a little friendlier — adding a touch of order, and warmth,
to the long hours you spend pairing with an AI.

The app ships with the built-in **Hopi** theme: a cute pixel-art
seal with one animation per state. Prefer a different pet? Import one with
a name and eight GIFs, or import a Codex pet folder or ZIP archive directly.

## Supported AI tools

Hopet works through the Claude Code lifecycle hooks, so the following
entry points are covered:

- **Claude Code** — the `claude` CLI in any terminal
- **Claude Code for VS Code** — the official VS Code extension

Because everything runs through the same `~/.claude/settings.json`
hooks, the host on top doesn't matter: Apple
Terminal, iTerm2, Ghostty, Warp, the embedded terminal of VS Code or
Cursor — they all behave the same.

Not supported: the browser version of Claude at claude.ai, and any
agent that isn't Claude Code (Codex, GitHub Copilot Chat, Gemini CLI,
Aider, etc.).

## Features

### Session awareness

- **Eight-state machine** covering every meaningful agent transition:
  `idle`, `responding`, `thinking`, `tool-use`, `permission-prompt`,
  `ask-user`, `completed`, and `error-interrupted`
- **Multi-session aggregation** — every active session feeds into a single
  pet, and the pet always reflects the highest-priority state across all
  of them ([how states rank](./DevDocs/hooks-and-priority.md#2-petstate-priority))
- **Leader highlight** — the session driving the current pet state is
  visually distinguished, so the answer to "which one is asking?" is
  always one glance away
- **Busy until the work is done** — while subagents outlast the main
  turn, the pet keeps playing the tool animation; it celebrates only when
  a turn ends with no subagents running

### Subagents

- **Expandable list in the session bubble** — a line such as `3 agents`
  counts the running subagents; click it to see each one's task, elapsed
  time, and current tool. Finished agents stay listed, dimmed, until your
  next prompt
- **Request queue** — when several agents ask at once, their permission
  requests, plans, and questions are answered one after another, oldest
  first. The card shows the position (`1 of 3`) and which subagent is
  asking (`from Explore`), in the bubble and in the notch

Known limits:

- A foreground agent shows only its type, such as `Explore`, while it is
  running; its task description appears when it finishes
- Claude Code's built-in `web-fetch` agent is not listed
- An agent inside a single command that runs longer than 10 minutes can
  disappear from the list until its next event
- If one agent has several open requests, answering one can send its
  others back to the terminal
- The notch shows requests, but not the list

### Hook integration

- **Automatic hook install** on first launch, performed via safe JSON
  merge so your existing hooks in `~/.claude/settings.json` are kept
  intact; uninstall them again from the **Hooks** tab
- **Unix Domain Socket IPC** with length-prefixed JSON framing for every
  event delivered from the CLI helper into the app
- **`hopet-emit` CLI helper** with full flag support (`--require`,
  `--exclude`, dotted field paths) — installed at `~/.hopet/bin/` and
  invoked by the registered hooks
- **Synchronous reply path** for `PermissionRequest` and
  `AskUserQuestion` — answers travel back through the same suspended hook
  socket, so Allow/Deny decisions and structured AskUser answers work
  uniformly across iTerm, Apple Terminal, VS Code, Cursor, Ghostty, and
  Warp embedded shells

### Desktop pet

- **Floating `NSPanel`** that lives above your windows without stealing
  focus, joins every Space, and stays out of `⌘Tab` cycling
- **Sprite animations** driven by the active theme — eight bundled
  animations for the Hopi theme
- **Drag-to-move** — drop the pet anywhere on any display; it stays
  within the visible area and returns to the same position on the next
  launch
- **Inline interaction bubbles** — permission prompts expand into an
  Deny / Handoff / Allow card (Handoff returns the request to the
  terminal); AskUserQuestion expands into a
  per-question answer card with options plus a free-text fallback

### Dynamic Notch / top status bar

- **Dynamic Notch, enabled by default on notched MacBooks** — a compact
  status capsule follows the highest-priority session and reports states
  such as `Idle`, `Responding…`, `Thinking deeply…`, `Running tool…`,
  `Permission needed`, and `Waiting for your answer`
- **Expandable interaction** — hover over the capsule and click **↓** to
  see session details; a permission request, AskUserQuestion, or
  completion summary expands it into a card on its own
- **Resolve requests in place** — permission requests, AskUserQuestion,
  and plan approvals can be handled from the notch; responses travel back
  through the hook socket to the agent
- **Fallback for Macs without a notch** — optionally show the same status
  bar at the top center of the display; it is off by default because it
  sits below the menu bar, where it can cover other windows
- **Controls** — toggle **Show notch bar** in **Overview → Display** or
  **Behavior → Notch**. On a non-notched display, also enable **Show top
  bar on non-notch displays**.

### Theme system

- **Built-in Hopi theme** — eight pixel-art seal animations bundled in the
  app
- **GIF theme import** — give the theme a name and provide eight GIFs (one
  per `PetState`). The import checks the `.gif` extension and that each
  file opens as an image; it does not detect another image format
  renamed to `.gif`
- **Direct Codex pet import** — select a Codex pet folder / ZIP archive
  containing `pet.json` and `spritesheet.png` or `spritesheet.webp`. Both
  v1 (8×9) and current v2 (8×11) sheets are supported; format, dimensions,
  and animation frames are validated and mapped to Hopet states
- **Safe installation** — both import paths copy the result to
  `~/.hopet/themes/<id>/` with a `manifest.json`. Failed imports roll back
  completely, so no half-installed theme remains.
- **Apply / delete from the preferences panel**; user themes coexist with
  the built-in Hopi theme and survive app upgrades

### Preference panel

A standard macOS preferences window with six tabs:

| Tab | Purpose |
| --- | --- |
| Overview | Pet status, active sessions, and pet / notch visibility |
| Themes | Built-in + user themes, import / apply / delete |
| Appearance | Light, dark, or follow-system display mode |
| Hooks | Claude Code listener toggle, hook uninstall / install, and hook Doctor |
| Behavior | Notch bar and fallback top-bar toggles |
| About | Version and feedback link |

**Show notch bar** is the same shared setting in the **Display** card of
**Overview** and the **Notch** card of **Behavior**, and takes effect
immediately. On Macs without a physical notch, enable **Show top bar on
non-notch displays** as well to show the fallback bar.

## Showcase

The Hopi theme covers all eight `PetState` values. Each GIF below is the
exact animation shipped with the app.

<table width="100%">
  <tr>
    <td align="center" width="25%"><img src="./DevDocs/assets/HopiGif/seal-ask-user.gif" alt="Ask User" width="200" /></td>
    <td align="center" width="25%"><img src="./DevDocs/assets/HopiGif/seal-permission-prompt.gif" alt="Permission Prompt" width="200" /></td>
    <td align="center" width="25%"><img src="./DevDocs/assets/HopiGif/seal-error-interrupted.gif" alt="Error / Interrupted" width="200" /></td>
    <td align="center" width="25%"><img src="./DevDocs/assets/HopiGif/seal-tool-use.gif" alt="Tool Use" width="200" /></td>
  </tr>
  <tr>
    <td align="center" width="25%"><b>Ask User</b></td>
    <td align="center" width="25%"><b>Permission Prompt</b></td>
    <td align="center" width="25%"><b>Error / Interrupted</b></td>
    <td align="center" width="25%"><b>Tool Use</b></td>
  </tr>
  <tr>
    <td align="center" width="25%"><img src="./DevDocs/assets/HopiGif/seal-thinking.gif" alt="Thinking" width="200" /></td>
    <td align="center" width="25%"><img src="./DevDocs/assets/HopiGif/seal-responding.gif" alt="Responding" width="200" /></td>
    <td align="center" width="25%"><img src="./DevDocs/assets/HopiGif/seal-completed.gif" alt="Completed" width="200" /></td>
    <td align="center" width="25%"><img src="./DevDocs/assets/HopiGif/seal-idle.gif" alt="Idle" width="200" /></td>
  </tr>
  <tr>
    <td align="center" width="25%"><b>Thinking</b></td>
    <td align="center" width="25%"><b>Responding</b></td>
    <td align="center" width="25%"><b>Completed</b></td>
    <td align="center" width="25%"><b>Idle</b></td>
  </tr>
</table>

<p align="center">
  <img src="./DevDocs/assets/hopi-permission.gif" alt="Hopi permission prompt" width="360" />
</p>

## Install

This is a Claude-only, privacy-focused fork of
[BinaryFroggy/Hopet](https://github.com/BinaryFroggy/Hopet). It replaces
the original app: both use `~/.hopet/`, so do not run them side by side.

1. Download the latest `Hopet-<version>.dmg` from the
   [Releases page](https://github.com/acc-aqt/Hopet/releases). It needs
   macOS 14 or later and contains both Apple Silicon and Intel builds; the
   Intel build is untested.
2. Open the DMG and drag **Hopet** to **Applications**.
3. Open Hopet. macOS blocks it, because the app is not notarized by Apple.
   Click **Done**, not **Move to Trash**. Then go to **System Settings →
   Privacy & Security**, scroll down, and click **Open Anyway** next to
   the note about Hopet.
   You only need to do this once per downloaded version.

To update, quit Hopet before you replace it, then repeat step 3. If
**Open Anyway** does nothing, force quit Hopet in Activity Monitor and
open it again.

Each release lists the SHA-256 checksum of its DMG; compare it with
`shasum -a 256 <file>`. Hopet does not check for updates. To hear about
new versions, choose **Watch → Custom → Releases** on GitHub.

On first launch the app installs its Claude Code hooks and copies the
`hopet-emit` helper to `~/.hopet/bin/`. The merge is non-destructive
— existing hooks in `~/.claude/settings.json` are preserved. Every
later launch copies the current `hopet-emit` again and replaces Hopet
hooks from an older version; if the hooks are up to date or you
uninstalled them, `settings.json` is not touched.

The **Hooks** tab in Preferences has an **Uninstall…** button that removes
only Hopet's hooks, after a backup; they stay removed until you click
**Install** there. The tab also has a listener toggle that soft-mutes
Claude Code events without touching the hook files (events are dropped
when they reach the app), and a **Doctor** that checks the socket, the
hook settings, and the `hopet-emit` binary.

Want a custom pet? Open the **Themes** tab and click _Import Theme…_. Give
it a name and supply eight matching animation GIFs, or select a Codex pet
folder or ZIP archive containing `pet.json` plus `spritesheet.png` or
`spritesheet.webp`. The imported theme lands in `~/.hopet/themes/<id>/`
and is selectable alongside Hopi.

### Hook debug log

`hopet-emit` writes nothing to disk by default. To troubleshoot hook
delivery, start Claude Code with `HOPET_EMIT_DEBUG=1` in its environment
(for example `HOPET_EMIT_DEBUG=1 claude`); every hook then appends its
event envelope, terminal environment, and tty lookup to
`~/.hopet/logs/emit-debug.log`. The envelope contains prompts and tool
input, so the file is created readable and writable only by you (mode
0600), and an existing log is tightened to 0600. Delete it when you are
done.

Older versions wrote this log on every hook, with default file
permissions. If you ran one, remove the leftover file:

```bash
rm -f ~/.hopet/logs/emit-debug.log
```

## Build from source

Requirements: macOS 14+, Swift 5.10+ (Command Line Tools is enough).

```bash
swift run Hopet                  # build both targets and launch
swift build                      # compile only
swift run hopet-emit --help      # inspect the CLI helper's flags
```

To package an app bundle, run `scripts/build-release.sh`. It writes an
ad-hoc signed `dist/Hopet.app` and `dist/Hopet-<version>.dmg` for the
host architecture (`--universal` builds for Apple Silicon and Intel, and
needs a full Xcode install).

## Architecture & protocol

These documents explain why Hopet works the way it does. The code owns
the facts: where a document disagrees with the code, the code is
correct.

- [DevDocs/architecture.md](./DevDocs/architecture.md) — module layout,
  data model, session state machine, IPC framing, and storage layout
- [DevDocs/features.md](./DevDocs/features.md) — the feature
  specification, including features that are planned but not built
- [DevDocs/hooks-and-priority.md](./DevDocs/hooks-and-priority.md) — the
  Claude Code hook events Hopet subscribes to, `PetState` priority, and
  the multi-session aggregation rules
- [DevDocs/preferences.md](./DevDocs/preferences.md) — the preferences
  window design, its pixel style, and the custom theme file format

## Acknowledgments

- [LINUX DO](https://linux.do/)

## License

Released under the [MIT License](./LICENSE). © 2026 BinaryFroggy.
