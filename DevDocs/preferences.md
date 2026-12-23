# Hopet · Management Panel (Preferences) Design

> This file explains the design of the "management panel" subsystem. Code owns the facts (see [hooks-and-priority.md §4](./hooks-and-priority.md#4-fact-ownership)); a design change updates code and this document in the same PR; comments reference it with section-level paths, e.g. `See preferences.md §5.3`.
>
> Relationship to `architecture.md` / `features.md`: this document does not restate the global state machine or hook protocol. It only describes the structure, data model and runtime behavior of the preferences panel (the Preferences window) reached from the menu bar.

---

## §1 Goals and Non-Goals

### §1.1 Goals

The Preferences window, opened from the menu bar's "Open Preferences…", covers three needs beyond status and visibility toggles:

1. **Pet management**: choose which pet theme is active; import custom themes (one GIF per PetState, or a Codex pet package).
2. **Appearance**: Light / Dark / System.
3. **Listener settings**: whether Hopet listens to Claude Code; on by default.

These settings are persisted to `~/.hopet/config.json` and restored on launch.

### §1.2 Non-Goals (not in v0.2)

- `.hopettheme` zip container distribution + zip slip extraction safety checks (reserved for v0.3). A zip is only used as a "one-off import container" (see §5.3.B), not as a distribution format.
- Theme marketplace / remote sync.
- Customizing `accentOverrides` and `glyphs` in custom themes.
- Editing custom theme author metadata, version numbers, signatures.

> Codex is only supported as a source of pet themes (§5), not of sessions; see [architecture.md §8.5](./architecture.md#85-codex-hooks-removed).

---

## §2 Entry Point and Window

- Menu bar entry: "Open Preferences…" in `MenuBarItem.swift`.
- Window: `PreferencesWindowController` keeps one window (NSWindow + SwiftUI hosting controller) and brings it to the front when opened again.
  - `styleMask` includes `.fullSizeContentView`, `titlebarAppearsTransparent = true`, `titleVisibility = .hidden`.
  - Lets the pixel background extend from top to bottom; the red/yellow/green buttons float over the pixel background and keep the system look (§11.2.3).
- The top tab bar is the custom-drawn `PixelTabBar` (§11.2.2) instead of SwiftUI `TabView`, whose system segmented control would break the pixel look.
- `PreferencesTab` owns the tab order:

```
Overview · Themes · Appearance · Hooks · Behavior · About
```

There is no Bindings tab (theme choice lives in Themes) and no Notifications tab (banners are not implemented). Listener settings live in the **Hooks** tab rather than a tab of their own, to keep them next to the Doctor.

---

## §3 Tab Mapping

| User need | Location | What it offers |
|---|---|---|
| Pet management | `ThemesTab` | "Import Theme…", theme list with animated preview, Apply, and Delete for user themes |
| Appearance | `AppearanceTab` | One segmented control (Light / Dark / System), applied live |
| Hook settings | `HooksTab` | Listener toggle for Claude, uninstall / install of the hooks, and the Hook Doctor |

Overview shows the pet status, the session list and quick Display toggles; Behavior holds the notch bar and fallback top-bar toggles; About shows the version and the feedback link.

> **Overall style constraint**: the visual spec for all tab content is in §11, sharing the pixel shell of the pet bubbles (pixel pitch=2, stepped corners, hard black stroke, block shadow, top highlight, light/dark adaptive).

---

## §4 Data Model

### §4.1 Change `FrameAnimation` to an enum (breaking, App-internal only)

`FrameAnimation` in `Sources/Hopet/Theme/ThemePackage.swift` is an enum with one case per kind of animation source:

- `bundlePNG`: a PNG frame directory in the app's resource bundle, at a fixed frame rate. Used by the built-in theme; the frames come from `scripts/build-pet-animation.py`.
- `gifFile`: one GIF of a user theme, with its own frame delays.
- `codexPetSpriteSheet`: one row of an imported Codex pet atlas.

An enum lets `FrameAnimationView` (§6.3) pick the renderer while callers stay the same.

### §4.2 `ThemePackage` extension

`ThemePackage` marks user themes with `isUserProvided` and `sourceDirectory` (the theme's folder; `nil` for the built-in theme). ThemesTab only offers Delete when `isUserProvided` is true.

### §4.3 Preference Keys

This is the only list of preference keys. `HopetConfig` owns the keys and defaults stored in `HopetPaths.configFile` = `~/.hopet/config.json`:

| Key | Type | Default | Meaning |
|---|---|---|---|
| `version` | Int | `1` | Schema version, used for migration as the schema evolves |
| `appearance` | `light` / `dark` / `system` | `system` | Applied live (§6.4) |
| `activeThemeId` | String | `hopi.default` | The one global theme. If it points to a theme that no longer exists, `ThemeStore` falls back to `hopi.default` and writes that back |
| `listeners.claudeCode` | Bool | `true` | Soft mute (§11.6): hook files stay untouched, events are dropped at runtime |
| `hooksEnabled` | Bool | `true` | Whether launch keeps the hooks installed (§6.1). `false` after an uninstall in the Hooks tab, see [features.md §5.2](./features.md#52-uninstallation) |
| `petPosition` | `[x, y]`, optional | absent | Bottom-left origin of the pet window in global screen coordinates, written when a drag ends (see features.md §3.3.2). Absent means the bottom right of the main screen; a position on a disconnected display is clamped back onto the main screen |

The visibility toggles live in `UserDefaults` instead, so the toggles in Overview, Behavior and the menu bar share one value. `SceneRouter` observes them and shows or hides the windows immediately:

| Key | Type | Default | Meaning |
|---|---|---|---|
| `pet.visible` | Bool | `true` | Shows the pet window |
| `notch.enabled` | Bool | `true` | Shows the notch bar |
| `notch.fallbackBarEnabled` | Bool | `false` | Shows the top bar on displays without a notch; needs `notch.enabled`. Off by default because it covers the top edge of other windows |

Decoding `config.json` is tolerant per field, so one bad value never costs the user their other settings: a missing or invalid value falls back to that field's own default and unknown keys are ignored. A file that is not a JSON object, or has an unknown `version`, falls back to defaults entirely.

`AITool.custom` is always on, is not stored in `HopetConfig` and has no toggle in the Hooks tab, so events tagged `custom` are never muted.

`HopetConfig` is a pure Codable value type; `load()` and `save()` fall back or log a warning on errors rather than throwing.

---

## §5 Custom Theme File Protocol

### §5.1 Directory structure

A GIF theme:

```
~/.hopet/themes/
  <user-theme-id>/
    manifest.json
    idle.gif
    thinking.gif
    responding.gif
    tool-use.gif
    permission-prompt.gif
    ask-user.gif
    completed.gif
    error-interrupted.gif
```

File names strictly match `PetState.rawValue` (see `Sources/Hopet/Models/PetState.swift`), 8 GIF files in total. **Any one missing = invalid theme**: it is skipped when themes are loaded.

An imported Codex pet has only two files, `manifest.json` and the original `spritesheet.png` or `spritesheet.webp`.

### §5.2 manifest.json

Written by the importer, read by `UserThemeStore`; `UserThemeManifest` owns the schema.

```jsonc
{
  "schemaVersion": 1,
  "id": "user.<slug>.<uuid8>",
  "name": "<user input>",
  "createdAt": "2026-05-09T12:34:56Z",
  // Codex pets only:
  "assetFormat": "codex-pet",
  "codexPet": { /* the fields of pet.json, see §5.3.B */ }
}
```

Field descriptions:

- `schemaVersion`: must be `1`; themes with another version are skipped.
- `id`: generated by the App, format `user.<slug>.<uuid8>`.
  - `slug`: the theme name in lowercase, with runs of spaces, `-` and `_` turned into one hyphen and all characters other than letters and digits removed, cut to 24 characters. Letters of any script are kept. An empty slug becomes `theme`.
  - `uuid8`: first 8 characters of a UUID, lowercase; prevents name collisions.
  - The `user.` prefix keeps ids apart from the built-in `hopi.default`.
- `name`: display name entered by the user in the import sheet, with surrounding whitespace removed. There is no length limit.
- `createdAt`: ISO8601 string. User themes are listed in this order, and the date is part of the theme's description.
- `assetFormat`: `gif` or `codex-pet`. A missing value means `gif`; the importer omits it for GIF themes.
- `codexPet`: the package's `pet.json` data; required when `assetFormat` is `codex-pet`.

Loading: `ThemeStore.reload()` reads `~/.hopet/themes/*/manifest.json` at launch and after each import or delete; themes that fail to load are skipped with `HopetLog.warn` and do not block other themes.

### §5.3 Import flow (UI behavior)

Both ways of filling the sheet (§5.3.A, §5.3.B) end in the same import step (§5.3.C).

#### §5.3.A Manual 8-slot fill

1. The user clicks "Import Theme…" in ThemesTab.
2. A SwiftUI sheet appears, containing:
   - A theme name text field (required, non-empty after trimming).
   - "Choose Folder / Zip…" (§5.3.B).
   - 8 slots (`PixelDropSlot`), ordered by `PetState.allCases`. Each slot shows the state-color dot, the state's `rawValue`, and the chosen file name with a check mark, or a hint while empty.
   - Dropping a file with the `.gif` extension onto a slot fills it, other files are ignored; clicking opens an NSOpenPanel limited to GIFs.
3. The "Import" button is enabled when the theme name is non-empty and all 8 slots are filled (or a Codex pet was detected). While slots are empty, a line at the bottom of the sheet lists the missing states.

#### §5.3.B Folder / `.zip` auto-scan

"Choose Folder / Zip…" opens an NSOpenPanel for a folder or a `.zip`; dropping a folder or zip onto the sheet is not supported. `UserThemeImporter.scanDirectoryOrArchive(_:)` then returns a `DirectoryScan`, which replaces whatever the slots held:

- A `.zip` is extracted with `/usr/bin/ditto -x -k` into a `hopet-import-<uuid8>` folder in the system's temporary directory. The sheet deletes it when it closes or when another source is chosen.
- The scan looks in the chosen folder and in its direct subfolders; `__MACOSX` and hidden files are ignored.

**Codex pet**: if there is a `pet.json`, the package is validated and the 8 slots are replaced by a summary.

- `id`, `displayName` and `description` are required; `spritesheetPath` must be `spritesheet.png` or `spritesheet.webp`; `kind` is optional.
- `spriteVersionNumber` selects the layout in `CodexPetSpriteLayout`: `1` or missing is 1536×1872 (8×9 cells), `2` is 1536×2288 (8×11 cells). Cells are 192×208. The file must really be a PNG or WebP of that size.
- In each of the 9 standard rows the visible frames must be contiguous from the left, and v2 packages must have the exact frame count per row. Otherwise blank frames would be played.
- More than one package in the source is an error.
- States are mapped to atlas rows by `CodexPetStateMapping`; reasoning in [features.md §3.7.3](./features.md#373-quick-guide-to-custom-themes).

**GIF theme**: otherwise `.gif` files are matched to states.

- Subfolders are only searched when the chosen folder itself contains no GIF.
- Names are compared with `PetState.rawValue` using only letters and digits and ignoring case, so `idle.gif` / `IDLE.gif` / `tool-use.gif` / `tool_use.gif` / `Tool Use.gif` are all recognized.
- When several files match a state, the first one found is used; there is no guaranteed order. The others, and GIFs whose name matches no state, are listed in `issues`. Files without the `.gif` extension are ignored silently.
- A source without any GIF is an error.

The sheet shows `issues` as "Scan warnings". If the theme name is still empty, it is filled with `suggestedName`: the pet's `displayName`, or the folder / archive name with `-` and `_` turned into spaces.

#### §5.3.C Persistence

1. Validate before anything is written. GIF themes: the file's type must be GIF, and ImageIO must open it and report at least one frame. macOS derives the type from the file extension, so a PNG renamed to `.gif` currently passes both checks and becomes a still image. Codex pets are validated again as in §5.3.B
2. Generate the id and create `~/.hopet/themes/<id>/`
3. Copy the 8 GIFs, renamed to `<rawValue>.gif`, or the original sprite sheet
4. Write `manifest.json`
5. Close the sheet and call `ThemeStore.reload()`; the new theme appears in the list
6. **Not set as active automatically**; the user clicks "Apply" in the list

If validation fails, nothing was written. If a later step fails (disk full / permissions), the partial theme folder is deleted. In both cases the error is shown in red and the sheet keeps its contents for correction.

#### §5.3.D Errors / edge cases

- User cancels the sheet: nothing is imported, and an extracted zip is deleted
- Several imports with the same name: `uuid8` keeps the ids apart and nothing is blocked; the list shows both themes under the same name

### §5.4 Deleting a custom theme

- ThemesTab list items show a "Delete" button for themes with `isUserProvided == true`.
- Clicking it shows a system confirmation dialog, "Remove '<name>'?", which names the folder that will be deleted.
- After confirmation:
  - If the theme is the active one: first switch `activeThemeId` back to `"hopi.default"` and persist the config, then delete the directory.
  - Otherwise delete the directory directly.
- The built-in `hopi.default` does not show a Delete button.

---

## §6 Runtime

### §6.1 Launch order

`SceneRouter` creates `ConfigStore`, which reads `config.json` (§4.3), and `ThemeStore`. `SceneRouter.boot()` then runs in this order:

1. Create the `~/.hopet` folders and copy `hopet-emit`.
2. If `config.json` does not exist, save the defaults, establishing the first-install baseline.
3. Apply the appearance (§6.4).
4. Install or refresh the hooks if needed, unless `hooksEnabled` is `false` (`HookSetup.refreshAtLaunch()`, see [features.md §5.1](./features.md#51-first-time-installation-claude-code)). The listener toggle plays no role here: hooks stay installed while the listener is off (§11.6). A failure is logged, shown in the Hooks tab and does not affect launch.
5. `ThemeStore.reload()`: built-in theme first, then the user themes (§5.2). If the active id no longer exists, fall back to `hopi.default` and write that back.
6. Subscribe to appearance and listener changes, then start the socket server, the timers, the pet window and the notch bar.

### §6.2 ConfigStore (@MainActor ObservableObject)

`Sources/Hopet/Core/ConfigStore.swift` holds the current `HopetConfig`. `update(_:)` changes it through a closure and saves it right away; an unchanged value is not written.

Callers:

- `AppearanceTab` writes `appearance`.
- `HooksTab` writes `listeners`.
- `HookSetup` reads `hooksEnabled` and writes it after a successful install or uninstall.
- `ThemeStore` reads and writes `activeThemeId`.
- `PetWindowController` reads `petPosition` and writes it when a drag ends.

A failed save does not roll back the in-memory value: correct UI response takes priority, and the next successful save overwrites it. This matches the project's principle of "error handling only at system boundaries" (see AGENTS.md §2.3).

### §6.3 GIF rendering

`FrameAnimationView` dispatches on the `FrameAnimation` case (§4.1): `BundleFrameRenderer` plays PNG directories, `GIFAnimationView` plays GIFs, `CodexPetSpriteSheetView` plays atlas rows. All three loop, scale with `.scaledToFit()` and disable interpolation to keep hard pixels.

- **GIF timing**: all frames are decoded once through ImageIO, and each frame keeps its embedded delay (unclamped delay first, then the regular delay, 0.1s if there is none, at least 0.02s). A fixed frame rate would play GIFs with uneven delays wrong.
- **Codex timing**: v2 rows use Codex's per-frame durations; v1 has no timing data and plays at 8 fps. Rows are cropped from the original atlas at runtime, which preserves its alpha channel and avoids a second copy on disk.
- **Caching**: decoded GIFs and atlas rows are cached by path + modification time, so a replaced file is picked up without explicit invalidation.

### §6.4 Live appearance switching

- The segmented control in `AppearanceTab` writes `appearance` through `ConfigStore`.
- `SceneRouter` subscribes to appearance changes and sets `NSApp.appearance` to `.aqua`, `.darkAqua`, or `nil` for System (follow macOS).
- SwiftUI views redraw naturally via `@Environment(\.colorScheme)`; Preferences and the bubbles follow. The notch bar is always black and does not change.
- Timing: user actions take effect immediately, no restart needed.

---

## §7 Affected Code Points

Where the panel and theme code lives:

| Code | Location under `Sources/Hopet/` |
|---|---|
| Config value type / runtime store | `Core/HopetConfig.swift` / `Core/ConfigStore.swift` |
| Window, root view, `PreferencesTab`, `PixelTabBar` | `Panel/PreferencesWindowController.swift`, `Panel/PreferencesView.swift` |
| Tab shell | `Panel/PreferencesPaneScaffold.swift` |
| Tabs | `Panel/<Name>Tab.swift`; `Panel/ThemesTab.swift` also contains the import sheet and `PixelDropSlot` |
| Pixel base components and palette | `Theme/PixelChrome.swift` |
| Pixel controls | `Theme/PixelControls.swift` |
| `ThemePackage`, `FrameAnimation`, built-in theme, theme list | `Theme/ThemePackage.swift`, `Theme/DefaultTheme.swift`, `Theme/ThemeStore.swift` |
| Import (scan, validation, rollback) / loading user themes | `Theme/UserThemeImporter.swift` / `Theme/UserThemeStore.swift` |
| Codex pet format, state mapping, atlas decoding | `Theme/CodexPet.swift` |
| Animation renderers | `Pet/FrameAnimationView.swift`, `Pet/GIFAnimationView.swift` |
| Startup and reaction to config changes | `App/SceneRouter.swift` |

Tests: `HopetConfigTests`, `HookSetupTests` and `PreferencesTabTests` in `test/HopetTests/`. There are no tests for `UserThemeImporter` yet (§8).

---

## §8 Verification

Passing `swift build` is only the entry bar; UI changes must be verified locally in `swift run Hopet` per AGENTS.md §5. This section lists the acceptance script:

1. **First launch**:
   - Delete `~/.hopet/config.json` and launch the App; check that `~/.hopet/config.json` is automatically created with the defaults from §4.3.
2. **Live appearance switching**:
   - Cycle the picker through "Light", "Dark", "System"; observe the Preferences window and the pet bubble (SessionBubbleView) flip accordingly, while the notch bar stays black.
   - Restart and confirm the preference is restored.
3. **Default theme animation**:
   - Trigger a Claude Code session; observe the hopi theme's PNG frame animations playing in the states it passes through.
4. **Import a valid custom theme**:
   - Prepare 8 test GIFs (any resolution), click Import Theme… in ThemesTab, name it "test-cat", fill all slots; click Import; a new entry appears in the list; click Apply; trigger a session and verify the GIFs render in the corresponding PetState with frame timing matching the GIF's embedded delay.
5. **Reject uploads with missing frames**:
   - Fill only 7 slots, confirm the Import button is disabled and the bottom of the sheet lists the missing state name.
   - Rename a text file to `.gif` and drop it in; click Import and confirm the error is shown in red and no directory is left behind.
6. **Delete the current active theme**:
   - Set "test-cat" as active; click Delete; confirm active switches back to hopi.default automatically, the directory is deleted, and the pet animation switches immediately.
7. **Listener toggle**:
   - Turn Claude off → bubbles without a pending request disappear, new events are ignored, `~/.claude/settings.json` is unchanged and the Doctor still reports the hooks as installed.
   - Turn it on again → the next prompt, tool call or request of a running session brings its bubble back.
8. **Hook uninstall**:
   - Uninstall…, Cancel → nothing changes. Uninstall…, confirm → Hopet's commands are gone from `~/.claude/settings.json`, the user's own hooks remain, and the button reads Install.
   - Restart the App → `~/.claude/settings.json` is unchanged. Install → the hooks are back.
9. **Persistence**:
   - Change appearance, active theme and listener → restart the App → all restored.
10. **Fallback tolerance**:
    - Manually write invalid JSON to `~/.hopet/config.json` → the App launches without crashing, falls back to defaults and warns.
    - Manually set `appearance` to an unknown value → only the appearance resets to `system`; the active theme and listeners are kept.
    - Manually delete `~/.hopet/themes/<active-id>/` → launch the App, active falls back to `hopi.default`, and the config is written back automatically.
11. **Pixel style consistency** (§11 acceptance):
    - Compare screenshots of the pet bubble and each Preferences tab side by side: stepped corner granularity, stroke weight, top highlight band and block shadow offset look like the same source in both light and dark themes.
    - When switching between tabs, card margins, button specs and font metrics are consistent across tabs (`PixelButtonStyle` / `PixelChrome` defaults in effect).

Unit test coverage (`swift test`):

- `HopetConfigTests`: decoding of missing, invalid and legacy fields, unknown version, pet position round-trip.
- `HookSetupTests`: launch refresh, install and uninstall, and when the choice is saved.
- `PreferencesTabTests`: the tab list.
- `UserThemeImporter` tests are planned, not written: 8-slot completeness, type validation, slug normalization, rollback.

No unit tests for the following (high cost, low benefit):

- GIF frame decoding details: left to visual confirmation of `GIFAnimationView` in the local regression script.
- AppKit `NSApp.appearance` behavior: left to local verification.

---

## §9 Open Questions

- Do custom theme GIFs need resolution / file size / duration limits? There is no limit today; a threshold will be added if users importing 4K long GIFs cause memory bloat.
- Should custom theme import expose `accentOverrides` / custom `glyphs`? Not exposed today; imported themes use the default palette and the PetState glyph fallback.
- Does the theme list need another order or sorting options? Today: built-in → user themes in ascending `createdAt` order.

---

## §10 Relationship to Existing Documents

- `architecture.md`: this panel introduces no state machine or IPC protocol of its own; it only consumes `Theme/`, `HookKit/` and `Core/`.
- `features.md` §3.6 and §3.7 describe the same panel and themes from the user's perspective; the design and the file format are described here.
- `hooks-and-priority.md`: the listener toggle does not change hook field semantics and does not affect that document.

If the panel grows into an independent subsystem in the future (with its own menus / command palette etc.), consider splitting this file into `panel-architecture.md` + `panel-themes.md`.

---

## §11 Pixel Style Visual Consistency

> **Core principle**: the Preferences panel shares one 8-bit pixel visual language with the desktop pet bubble. The "stepped corners the user sees on the session bubble" and the "stepped corners the user sees on Preferences cards" must be pixel-identical in origin. This is the key to pulling the "management panel" back into Hopet's own context (instead of looking like System Settings).

### §11.1 Design principles

The exact values are in `PixelPalette`, `PixelChrome` and `PixelButtonStyle`. These rules apply to the Preferences panel; the bubbles share the card shell and the buttons.

1. **Pixel pitch = 2pt** (`PixelPalette.pixel`): the stepped corners, the card shadow and the highlight band align to it. Pixel feel below 2pt gets swallowed by anti-aliasing on Retina.
2. **Hard black stroke**: edges are stroked in near-solid black (`PixelPalette.stroke`, same in light and dark mode); the tab bar's frame uses `chromeBlue`. **Never** use the system default semi-transparent gray stroke.
3. **Block shadow**: the drop shadow is a hard-offset, zero-blur solid shape (not `.shadow(radius:)`). Buttons have a block bottom edge and move down onto it when pressed.
4. **Top highlight band**: the topmost 4pt of a card's inner layer is a lighter band, reinforcing the retro UI illusion of "light from above".
5. **Light and dark sets**: light uses a near-white cool base with a slight accent tint; dark uses a near-black cool base with a stronger one. Text should keep at least 4:1 contrast in both.
6. **Fonts**: the system monospaced font (`.system(size:, design: .monospaced)`), see §11.4. The bubbles and notch cards use the regular system font for most text. **No third-party bitmap fonts**: the `Package.swift` dependency list stays empty (AGENTS.md §3).
7. **Images**: theme animations render with interpolation and anti-aliasing disabled to keep hard pixel edges.
8. **Transitions**: press feedback is short. Buttons and slots hold the pressed look briefly, because an action that opens a dialog would otherwise swallow it.

### §11.2 Visual asset inventory

#### §11.2.1 Existing components (promoted)

`Sources/Hopet/Theme/PixelChrome.swift`, shared by the bubbles and the panel so both look the same:

| Component | Type | Purpose |
|---|---|---|
| `PixelChrome` | `ViewModifier` | Card shell: stepped corners, stroke, base fill + accent tint, highlight band, block shadow |
| `PixelRoundedRectangle` | `Shape` | The stepped rounded rectangle |
| `PixelButtonStyle` | `ButtonStyle` | Buttons, prominent or secondary; `compact: true` is the smaller variant of the tab bar. Also used by the notch permission card |

A change here changes the pet bubbles too: compare bubble screenshots before and after.

#### §11.2.2 New components (panel-only)

| Component | Location | Purpose |
|---|---|---|
| `PixelGridBackground` | `Theme/PixelChrome.swift` | Window background: light blue base, pink band at the bottom, white grid lines; a dark variant in dark mode |
| `PixelCard` | `Theme/PixelControls.swift` | `PixelChrome` + default padding, optionally with a lightweight section caption. All tab content is wrapped in it |
| `PixelToggle`, `PixelToggleRow` | `Theme/PixelControls.swift` | Pixel square switch replacing SwiftUI `Toggle`, alone (Hooks) or with a label (Overview, Behavior) |
| `PixelSegmentedControl` | `Theme/PixelControls.swift` | Replaces SwiftUI `Picker(.segmented)`; the selected segment is a prominent button. Used by AppearanceTab |
| `PixelTabBar` | `Panel/PreferencesView.swift` | Top tab bar made of compact `PixelButtonStyle` buttons; the selected one is prominent. All tabs fit in a row at the minimum window width |
| `PixelDropSlot` | `Panel/ThemesTab.swift` (private) | File drop / choose slot of the import sheet (§5.3.A) |

`PixelScrollThumb` is not a panel component: it is private to `Pet/PetStageView.swift` and marks overflow in the bubble list. The panel uses system scroll bars.

> Naming convention: all components use the `Pixel` prefix. Shared low-level shapes / palette go in `Theme/PixelChrome.swift`, shared controls in `Theme/PixelControls.swift`; a component with a single user stays private next to it.

#### §11.2.3 Components that are not pixelated

To avoid breaking system-level behavior such as keyboard / VoiceOver / double-click editing, the following components **keep the system look**:

- Window red/yellow/green buttons: keep the system look. Only the titlebar is made transparent (`titlebarAppearsTransparent = true`, `titleVisibility = .hidden`), letting the pixel background extend from top to bottom with the buttons floating over the pixel base.
- Delete and uninstall confirmations (SwiftUI `.alert`): system dialog, not custom-drawn.
- File selection `NSOpenPanel`: system dialog.
- Popovers and menus: the `?` button in ThemesTab and its popover use the system look. The panel has no context menus or dropdowns.
- Scroll bars.

> An early version kept the native `TabView` segments. User feedback was that they "broke the spell" on the pixel background, so the tab bar is now custom-drawn (`PixelTabBar`), keeping only OS chrome that cannot be pixelated.

This boundary is part of the §11.7 checklist.

### §11.3 Color tokens

`PixelPalette` in `Sources/Hopet/Theme/PixelChrome.swift` owns all colors and ratios; do not copy values here.

- **Shared with the bubbles** (through `PixelChrome` and `PixelButtonStyle`): `base`, `accentTint`, `topHighlight`, `stroke`, `shadow`, `buttonInk`. Changing one of these changes the bubbles.
- **Panel only**: the accents `chromeBlue`, `candyPink`, `lemon`, `mint`, `sky`, `cream`, the background colors `panelBase`, `panelLowerBand`, `gridLine`, and the title color `ink`. They give the panel its retro pink-and-blue look and are not part of the theme package data model.

Colors that depend on the appearance are functions of `ColorScheme`. When the appearance changes (§6.4), `@Environment(\.colorScheme)` changes and the views redraw with the new values; no central broadcast is needed.

### §11.4 Font and typography rules

All sizes are `.system(size:, design: .monospaced)`:

| Use | Font | Notes |
|---|---|---|
| Tab title (e.g. "PET THEMES") | 14, bold, uppercase | `PixelPalette.ink`; set by `PreferencesPaneScaffold` |
| Card caption (e.g. theme name) | 11, bold, usually uppercase | `PixelPalette.ink`; set by `PixelCard` |
| Metadata, explanations, Doctor output, errors | 11 | `.secondary`, or red for errors |
| Small print (theme id, slot file names, scan warnings) | 10 | |
| Button text | 12, bold (compact: 11) | Set by `PixelButtonStyle`: white when prominent, otherwise `PixelPalette.buttonInk` (dark gray, white in dark mode) |
| Toggle labels | 12 | |

**Forbidden**:

- Do not use SwiftUI semantic fonts such as `.title` / `.headline` / `.body` (they jump to SF Pro).
- Do not use italic / decorative weights.
- Do not introduce third-party bitmap fonts (AGENTS.md §3).

### §11.5 In-tab layout rules

Each tab's root `body` uses a shared shell, so no tab decides padding on a whim:

```swift
PreferencesPaneScaffold("Pet Themes") {
    // tab content
}
```

Responsibilities of `PreferencesPaneScaffold`:

- Title at the top (§11.4).
- Common padding and spacing for the content area, full width.
- The content is wrapped in a `ScrollView`.
- The root window base is drawn by `PixelGridBackground` as a light blue / pink grid; the Scaffold itself stays transparent so the area outside the cards doesn't revert to a System Settings look.

Every card / list item inside a tab is wrapped in `PixelCard`. The `PixelCard` title is only a lightweight section caption (small color block + monospaced text); do not give child cards fake window title bars, close buttons or three control dots. The reference image is only borrowed for its pink-and-blue pixel texture, not to replicate window chrome. `PixelTabBar` is the only fixed navigation inside the window. Do not use bare `RoundedRectangle.fill(...)` as a card background.

### §11.6 Per-tab pixel mapping

Every tab starts with `PreferencesPaneScaffold("<Title>") { ... }` and is composed of `PixelCard`s, with the buttons, switches and segmented controls of §11.2.

| Tab | Main components | Notes |
|---|---|---|
| OverviewTab | `PixelPetCard` (state glyph + session count + Locate) next to `PixelDisplayCard` (`Show notch bar` / `Show pet`), a `PixelCard` with the session list below | The toggles write the `UserDefaults` keys of §4.3. Each session row: state-color dot + tool name + title + `badgeLabel` + elapsed time + gray `×` button |
| ThemesTab | Prominent "Import Theme…" button + `?` help popover, then one `PixelCard` per theme (56×56 preview, version, `[user]` badge, description, id, Apply / Delete) | The preview plays the theme's `idle` animation in a `PixelChrome` frame |
| AppearanceTab | `PixelCard` with a three-way `PixelSegmentedControl` | A line below explains what is currently in effect |
| HooksTab | One `PixelCard` per entry of `AITool.recognized` (currently only Claude) with `PixelToggle`; "CLAUDE HOOKS" card with Uninstall… / Install; "HOOKS NOT INSTALLED" / "HOOKS NOT UNINSTALLED" card if the last action failed; Hook Doctor card with "Run" and its output | The toggle is a soft mute and does not touch the hooks. When it is off, `EventRouter` drops events, and `SceneRouter` removes the tool's bubbles that have no pending decision; a session holding one is removed once it is settled |
| BehaviorTab | A single Notch `PixelCard` with two `PixelToggleRow`s | `Show notch bar` is the master switch; `Show top bar on non-notch displays` only controls the fallback top bar on screens without a physical notch |
| AboutTab | Centered `PixelCard`: project title + version + one-line description + feedback link | |
| Import sheet | `PixelCard` with the theme name field, "Choose Folder / Zip…", a 2-column grid of 8 `PixelDropSlot`s or the Codex pet summary, status line, Cancel / Import | Errors are red, scan warnings have an orange heading, missing states are listed in the secondary color |

### §11.7 Pixelation checklist (shared by implementation and review)

For each modified / new view in the Preferences panel, except the system-look components of §11.2.3:

- [ ] Rounded rectangles use `PixelRoundedRectangle` or `PixelChrome`; only `PixelButtonStyle` draws a plain `RoundedRectangle`.
- [ ] Buttons use `PixelButtonStyle`, or a dedicated pixel style such as that of `PixelDropSlot`; **no** default / `.borderedProminent` / `.bordered`.
- [ ] Borders use `PixelPalette.stroke` (the tab bar frame: `chromeBlue`).
- [ ] All shadows are blocks (`offset` + `fill`); **no** `.shadow(radius:)`.
- [ ] All text uses monospaced (per the §11.4 table); **no** semantic fonts like `.headline` / `.title`.
- [ ] All images use `.interpolation(.none).antialiased(false)`.
- [ ] Both light and dark modes have been switched and verified locally (§8 step 2 + step 11).
- [ ] Non-pixelated components (§11.2.3) keep the system look and are not wrongly wrapped in `PixelChrome`.

### §11.8 Risks and rollback

- **Risk 1**: a change to the shared components (§11.2.1) causes a visual regression in the pet bubbles.
  - Mitigation: compare bubble screenshots before and after (default / askUser / permission cards).
- **Risk 2**: custom components (such as `PixelToggle`) degrade in keyboard accessibility / VoiceOver behavior.
  - Mitigation: custom-drawn switches explicitly set toggle accessibility traits / value and stay real buttons; do not just draw static graphics.
- **Risk 3**: insufficient text contrast in dark mode.
  - Mitigation: check new components with macOS Accessibility → Display → Increase Contrast and Color Filters.
- **Rollback**: §11 only concerns the look of the panel. Replacing the pixel components with SwiftUI default controls does not affect the Theme / Hook / Config data layers.

---

## §12 Open Style Questions Unrelated to §11 (v0.3+)

- Should "theme packages ship their own chrome colors", letting user themes override `PixelPalette` in addition to replacing the seal animations? A v0.3 topic, requiring a manifest schema upgrade.
