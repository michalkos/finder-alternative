# Contributing to FinderAlt

Thanks for helping. This file covers what you need to build FinderAlt and what a change needs before it
lands. How the code fits together is in [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md); the invariants
the code relies on are listed in [`CLAUDE.md`](CLAUDE.md) ("Key invariants"), which applies to people and
coding agents alike.

## Requirements

- macOS 26 or later
- Xcode 26 or later (CI pins Xcode 26.6)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Build and test

```sh
xcodegen generate   # required after adding/removing files or editing project.yml
xcodebuild -scheme FinderAlt -destination 'platform=macOS' -derivedDataPath build build
xcodebuild -scheme FinderAlt -destination 'platform=macOS' -derivedDataPath build test
open build/Build/Products/Debug/FinderAlt.app
```

- **XcodeGen owns the project.** `FinderAlt.xcodeproj` is generated from `project.yml` and gitignored:
  never edit it, change `project.yml` and regenerate. `Sources/App/Info.plist` is generated from
  `project.yml` `info.properties` too.
- Editor errors such as "cannot find X in scope" are often SourceKit noise without a build index; trust
  `xcodebuild`.
- A change is ready when the build has **no new warnings** and the tests pass.

## Code conventions

- **Swift 6, strict concurrency** (`SWIFT_STRICT_CONCURRENCY: complete`), macOS 26+ only: use current
  APIs, no availability checks.
- **State:** `@Observable @MainActor` models. Filesystem work runs off the main actor (`@concurrent`
  functions, actors) and results hop back. See "Threading" in the architecture doc.
- **AppKit vs SwiftUI:** AppKit for the window, split views, file lists and the sidebar outline. SwiftUI,
  hosted in `NSHostingView`, only for settings, breadcrumbs, popovers and status lines.
- **No third-party dependencies.** The one exception is Sparkle, for auto-updates.
- **Layout:** code goes under `Sources/` in its module folder (`App/`, `Workspace/`, `Sidebar/`,
  `FileEngine/`, `Session/`, `Settings/`, `Shared/`); tests mirror it under `Tests/`.
- **Keep it simple:** the smallest design that does the job. No speculative abstractions or protocols with
  one implementation.
- **Comments:** a short doc comment above types and non-obvious functions saying what they do and how they
  are used. Keep comments in sync with the code.

## Tests

- [Swift Testing](https://developer.apple.com/documentation/testing) (`import Testing`, `@Test`,
  `#expect`) with `@testable import FinderAlt`, not XCTest.
- Filesystem tests use temp-folder fixtures from `Tests/TempDirectory.swift`. Tests never touch the real
  Application Support (inject a temp directory into `SessionStore`) or the user's defaults.
- New logic that isn't pure UI glue gets focused unit tests. Skip smoke tests and tests that only prove
  something was deleted.
- UI behavior that can't be checked headlessly (Spaces, Dock, drags to other apps, visual polish) is
  described as manual verification steps in the change, not automated with GUI scripting.

## Performance-sensitive changes

Changes to loading, sorting, live updates (FSEvents), the file list or the icon grid must be measured
before and after with the perf harness:

```sh
scripts/perf-harness.sh          # 50,000 items
scripts/perf-harness.sh 100000   # or any count
```

It builds a stress folder (`scripts/make-stress-dir.sh`), runs the opt-in harness
(`Tests/Perf/PerfHarnessTests.swift`) in an optimized build under `build/perf`, prints its `PERF` lines
and removes the folder. Targets for a 50k-item folder: first paint under 1s, sorts under 200ms, no
main-thread stall over 50ms during scrolling or churn. Put the numbers in the change description.

## Commits

- **One commit per change** (one task or one fix), once the build and tests pass. Don't batch unrelated
  work.
- **Keep [`docs/FEATURES.md`](docs/FEATURES.md) current.** Any change that adds, changes or removes user-visible
  behavior (features, shortcuts, menu entries, settings) updates it in the same commit.
- Planned work and ideas are tracked in GitHub Issues; questions go to Discussions. Report security
  problems privately, as described in [`SECURITY.md`](SECURITY.md).

## CI

`.github/workflows/ci.yml` runs on every pull request and every push to `master`: XcodeGen, then a single
`xcodebuild test` on a `macos-26` runner with Xcode 26.6. Changes that only touch Markdown, `docs/` or
`LICENSE` skip it. If tests fail, the result bundle is uploaded as the `TestResults` artifact. Make sure
the build and tests pass locally first. CI on pull requests from first-time contributors waits for a
maintainer's approval. Releases are a separate
workflow, described in [`docs/RELEASING.md`](docs/RELEASING.md).

## License

FinderAlt is licensed under the [GNU General Public License v3.0 or later](LICENSE). By contributing, you
agree that your contributions are licensed under the same terms.
