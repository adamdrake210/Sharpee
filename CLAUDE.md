# Sharpee

Sharpee, Adam's personal Descript-style video editor: a native macOS app (Swift, SwiftUI + AppKit,
macOS 26+), single user, local only. Edit by transcript; an LLM edits at Adam's direction.

## Docs (read before working on an area)
- `docs/video-editor-requirements.md`: every feature, with IDs (`TXT-002`, `REC-010`…).
- `docs/video-editor-design.md`: architecture, data model, operations, build plan (§11).
- `docs/DESIGN_BRIEF.md`: UI/UX brief. §2 holds Adam's newer decisions, which **override**
  the requirements and design docs where they disagree.
- `docs/handoff/HANDOFF.md` + `tokens.json` + `mockups/`: the approved main-window design.
  For the main window, the handoff wins over the brief.
- `docs/agent-api.md`: the guide for AI agents (MCP/REST); its tool reference matches `GET /api`.
- `docs/NOTES.md`: surprises and decisions made while building.
- `docs/spike/`: the M0 spike brief, report and notes (measured performance and gotchas).
  The spike code lives in `~/Documents/personal/video_editor` (reference only).

## Layout
- `Packages/EditorCore/`: model, operations, `Editor` (undo), resolver, script tokens,
  persistence. Foundation + Observation only. `cd Packages/EditorCore && swift test`.
  `SpeedTests` builds a 30-minute-sized project with time budgets: anything run per edit
  must not loop over every word inside a loop over every cut (use binary search / the
  session's cached `resolved`).
- `VideoEditor/`: the app target (synchronized folder: new files are picked up automatically).
- `VideoEditor/Testing/LaunchOptions.swift`: the `-test…` launch switches for live tests and
  screenshots, one small step per area, all inside `#if DEBUG`. Put new switches there (any
  other test-only hook also goes in `#if DEBUG`); check a Release build still compiles.
- `VideoEditorTests/`: app tests (Swift Testing), hosted in Sharpee with `AppState.isRunningTests`
  keeping it inert (no window content, no project, no agent server). `xcodebuild test ...
  -only-testing:VideoEditorTests` (see README). Add a regression test with every app-side bug
  fix, and a test for every new agent tool (`AgentToolTests.swift`: result, edit, refusals).
- Inspector sliders that make an edit: use `DraftSlider` (or `VolumeRow` / `BlurStrengthRow`),
  which saves once on release, only if the value changed.
- Settings: always `UserDefaults.app` (and `@AppStorage(..., store: .app)`), never `.standard`:
  under tests it's a throwaway set with temporary projects/library/skills folders.
- `VideoEditor.xcodeproj`: links EditorCore as a local package.

## Rules
- Every edit goes through `Editor.apply` with an `Operation` (NFR-006). No direct mutation
  of the project from views.
- Items anchor to words, not seconds. Positions are normalised (0–1 of the output frame).
- Keep EditorCore free of UI and AVFoundation so it stays unit-testable; add tests with
  every new operation.
- Transcript and timeline are custom AppKit views; everything else SwiftUI.
- Colours and sizes come from `Theme.swift` (generated from `docs/handoff/tokens.json`).
- Apple frameworks only unless Adam agrees (whisper.cpp is already agreed for M2).
- Adam is new to Swift: keep code simple, comment non-obvious Apple-framework choices.
- Keep `docs/NOTES.md` updated with surprises and decisions made while building.

## Build and run
```bash
xcodebuild -project VideoEditor.xcodeproj -scheme VideoEditor -configuration Debug \
  -derivedDataPath build build
open build/Build/Products/Debug/Sharpee.app
```
