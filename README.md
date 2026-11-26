# Video Editor

A personal, Descript-style video editor for macOS: edit a talking-head video by editing its
transcript, with titles, captions, zooms, background blur, screen recording over playback and
an LLM that edits at your direction. Native Swift (SwiftUI + AppKit), macOS 26+, local only.

**Status:** early. The core model (EditorCore) and the main window shell are built, running on a
sample project that reproduces the design mockups. No real media import, playback or export yet.

## Layout

| Path | What |
|---|---|
| `Packages/EditorCore/` | The project model, edit operations, undo, the resolver (words → timeline times), transcript tokens, saving/loading. Plain Swift, unit-tested. |
| `VideoEditor/` | The app: window layout, toolbar, library, preview, transcript, timeline, inspector. |
| `docs/` | Requirements, technical design, design brief, the approved main-window handoff, and the M0 spike results. |

## Build and run

```bash
# Tests for the core model
cd Packages/EditorCore && swift test && cd ../..

# The app
xcodebuild -project VideoEditor.xcodeproj -scheme VideoEditor -configuration Debug \
  -derivedDataPath build build
open build/Build/Products/Debug/VideoEditor.app
```

Or open `VideoEditor.xcodeproj` in Xcode and press Run.

Launch options for testing: `-windowSize 1512x982` and `-appearance light|dark`
(e.g. `build/Build/Products/Debug/VideoEditor.app/Contents/MacOS/VideoEditor -appearance light`).

## What works in the shell

- The approved layout: library | preview | transcript | inspector over a full-width timeline.
  All dividers resize and are remembered; ⌃⌘S / ⌥⌘I collapse the sidebars.
- Transcript: paragraphs with timecode and EN/CS tags, pause pills, cut markers (click to
  restore), recording dividers, the "transcribing" placeholder, current-word highlight.
  Click a word to jump; drag to select; Delete cuts; Enter or double-click corrects a word.
- Timeline: layer rows front-to-back, spine with filmstrip/waveform placeholders, cuts, gaps,
  zoom markers, anchor line and combo ring for the selected title, zoom and scrolling.
- Preview: overlays at the playhead, select and drag (snaps to the title-safe line).
- Inspector: the title inspector (text, style, timing, position, layer order).
- Undo/redo (⌘Z / ⇧⌘Z) for every edit, and the History popover with "Revert".
- Keys: Space, J/K/L, S (split), ⇧] / ⇧[ (layer order), ⌥← / ⌥→ (next cut or gap), ⌃` (focus).
