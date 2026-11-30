# FinderAlt — agent notes

Native macOS dual-pane file manager (Finder alternative). What the app does today: `docs/FEATURES.md`. Architecture: `docs/ARCHITECTURE.md`. Planned work and ideas live in GitHub Issues.

## Build & test
```sh
xcodegen generate   # required after adding/removing files or editing project.yml
xcodebuild -scheme FinderAlt -destination 'platform=macOS' -derivedDataPath build build
xcodebuild -scheme FinderAlt -destination 'platform=macOS' -derivedDataPath build test
open build/Build/Products/Debug/FinderAlt.app
```
- `FinderAlt.xcodeproj` is generated and gitignored — never edit it; change `project.yml`.
- `Sources/App/Info.plist` is generated from `project.yml` `info.properties`.
- SourceKit errors in the editor ("cannot find X in scope") are often noise without a build index; trust `xcodebuild`.

## Working rules
- Commit finished work yourself after each completed task (one commit per issue/task, or per fix), once build and tests pass, without asking. Never batch unrelated work into one commit. Never push unless asked.
- Keep `docs/FEATURES.md` current: any change that adds, changes or removes user-visible behavior (features, shortcuts, menu entries, settings) updates it in the same commit.
- Workflow/sub-agents never commit; the orchestrating agent reviews, then commits each task before starting the next (e.g. one workflow run per task).
- No GUI automation (System Events clicks/keystrokes, cliclick) while the user may be using the Mac: it lands in other apps. Verify with build + tests; UI behavior goes into `[manual]` checks.

## Stack
- Swift 6, strict concurrency, macOS 26+ only (no availability checks). Non-sandboxed, Hardened Runtime, ad-hoc signed locally.
- AppKit for window, split views, file list and sidebar (`NSOutlineView`). SwiftUI via `NSHostingView` only for settings, breadcrumbs, popovers, status lines.
- `@Observable @MainActor` models; filesystem work off the main actor.
- Tests: Swift Testing (`import Testing`, `@Test`, `#expect`), `@testable import FinderAlt`; temp-folder fixtures via `Tests/TempDirectory.swift`.
- No third-party dependencies except Sparkle (auto-updates).

## Layout
```
Sources/
  App/         AppCore: entry point (main.swift), AppDelegate, main menu, window routing / Spaces summoning
  Workspace/   WorkspaceState, PaneState, pane UI (file list, header)
  Sidebar/     SidebarStore + outline view (Devices, Recent Folders, Tags, Favorites, Custom Groups)
  FileEngine/  directory loading, file operation queue, FSEvents watching
  Session/     SessionStore: versioned JSON snapshot in Application Support
  Settings/    Settings window + UserDefaults-backed preferences
  Shared/      small helpers used by 2+ modules
Tests/         mirrors Sources/
```
Create a folder when its first file lands.

## Key invariants
- Exactly one main window for the app's lifetime: `MainWindowController.shared` (private init); closing only hides it. Show it only via `summon()` / `open(_:)` (`WindowSummoner`, Spaces modes), never `showWindow`. No AppKit window restoration (`isRestorable = false`). As unit-test host the app creates no window.
- The app uses a manual entry point (`main.swift`), not `@main`/SwiftUI `App`, so window creation stays under our control.
- Collapsing the right pane never destroys its state.
- `WorkspaceState` (left/right `PaneState`, layout, active side, split ratio) is the single source of pane state; the active pane follows keyboard focus (first responder inside a pane).
- A pane shows a `PaneLocation`: a folder or a virtual folder (tag: live Spotlight query; search: recursive walk of a root folder; both read-only). `PaneState.currentURL` is nil in virtual folders: anything that creates items in a pane's folder (paste, new folder, drops, copy/move to other pane) must guard on it and be disabled there.
- Sidebar clicks route through one closure in `MainWindowController` to `WorkspaceState` (active pane, or inactive pane on ⌥/middle-click); extend routing there, not in the sidebar.
- Custom sidebar groups: `CustomGroups` (Codable value, all mutations, tested) owned by `SidebarStore`; change it only via `SidebarStore.updateGroups`. Persisted (with section collapse state, `SidebarStore.collapsedSections`) via `SidebarStore.snapshot` → `SessionSnapshot.sidebar`.
- Session: `SessionSnapshot` (versioned; another version = backup to `.bak` + fresh start) saved by `SessionStore` (debounced `scheduleSave`, `flush` on quit); always pass a restored snapshot through `SessionRestore.validated` (missing paths → ancestor/Home + `PathFallback` notices). `MainWindowController` restores it in its init (before the window shows) and saves on changes: new persisted state must be part of `sessionSnapshot` and observable (or trigger `scheduleSessionSave`). Tests inject a temp directory, never the real Application Support.
- A pane shows its items in a `FileBrowser` (`pane.viewMode`): `FileListViewController` (list/outline) or `FileIconViewController` (icon grid), swapped by `PaneViewController`. Menu actions reach the active pane's via `WorkspaceSplitViewController.activeBrowser`; per-item UI behavior (selection, rename, drops, context menu, Quick Look) must work in both.
- File/Go/pane menu actions live in `MainWindowController` (window delegate, always in the responder chain) and act on the active pane regardless of focus. Toolbar buttons are `ToolbarButton` cases (`MainToolbar`; raw value = autosaved identifier, never rename) sending those same actions; the file list context menu (`FileContextMenu`) sends them too, as untargeted items via the responder chain. Menus (main and context) and toolbar share `canPerform` validation.
- Preferences are settings, not session state: `AppSettings.shared` (UserDefaults, written on change). `MainWindowController.startApplyingSettings` applies them live, or readers read their key on every use (`SummonMode.current`, `ExternalApp.appURL`).
- File operations go through `FileOperationsController` (one per window: conflict/progress sheets, selects results); lists and sidebar get a `perform(FileOperation)` closure. Undo/redo: `FileOperation.undo(after:)` + the controller's `UndoManager` (the window's); new operations must define their undo there. Drop move-vs-copy rule: `FileDrop.transfer` (Shared).
