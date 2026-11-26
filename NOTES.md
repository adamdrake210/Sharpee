# Notes

Running log of surprises and decisions made while building. Newest at the bottom.

## 2026-11-26: repo set-up, EditorCore, main-window shell

- **New repo** `~/Documents/personal/video-editor-app`. The spike stays in
  `~/Documents/personal/video_editor` for reference. Docs moved into `docs/` (spike docs in
  `docs/spike/`).
- **Build order:** M1 (EditorCore) together with the main-window shell, so the UI is built on the
  real model from day one. The shell runs on `SampleProject`, which recreates the mockup's state
  through real operations.
- **`Operation` → `EditOperation`.** Foundation already has `Operation` (NSOperation), which made
  the name ambiguous in the app target.
- **Transform x/y are the item's top-left corner** (as the inspector's X/Y fields show), not
  its centre.
- **Cutting words** removes from the first word's start to the *next kept word's* start, so the
  pause after the cut goes too and only one natural pause remains.
- **Restoring a cut** re-joins the two pieces of the recording into one segment when they look
  the same, so cut → restore leaves no trace.
- **Undo** keeps whole-project snapshots (value types, copy-on-write), capped at 200 steps;
  `Editor.revision` tells views when to rebuild cached data.
- **Amethyst** (tiling window manager on Adam's Mac) resizes every new window, so
  `-windowSize` has no effect there and first-launch pane defaults are applied to the initial
  size. Large windows (≥ 2200 pt) get the handoff's external-display pane sizes; the timeline
  uses its larger row sizes only when the pane is also tall enough.
- **SwiftUI toolbar quirks (macOS 26):** menu labels in the toolbar render images as one-colour
  templates (the record dot needs a non-template `NSImage`); custom views need
  `.sharedBackgroundVisibility(.hidden)` to drop the glass capsule; a `.borderedProminent`
  button is restyled, so Export is drawn by hand.
- **There's no `magnet` SF Symbol** on this macOS; the timeline's snapping icon is drawn by hand.
- **NSSplitViewController** (not SwiftUI split views) gives remembered divider positions,
  proper sidebar/inspector behaviour and animated collapsing.
- **Screenshots:** capture the app's window by ID (`screencapture -l`), never a screen region:
  a region capture picks up whatever window is on top.
- The transcript and timeline were built in parallel on separate branches by helper agents.
  Interaction (clicking, dragging, keys) was only checked by reading the code and screenshots;
  it still needs hands-on testing.

## 2026-11-26: import and playback

- **Import** reads the file with AVFoundation (length, frame rate, shown size after rotation),
  stores a path plus bookmark, and applies `appendMedia` (one undoable edit). A new project is
  saved under `~/Movies/VideoEditor/`.
- **Playback** reuses the spike's approach: `AVMutableComposition` built from the resolved spine,
  every frame through `VideoCompositor` (HDR tone-mapped ourselves, fill + zoom in one Lanczos
  resample, always outputs a frame). Per-segment data (track, zoom, rotation) travels in the
  composition instructions, so the compositor holds no edit state.
- **Rebuild after every change** (edit, undo, redo, revert) via `withObservationTracking` on
  `Editor.revision`; the same hook autosaves.
- **Titles and captions** are still SwiftUI views over the picture in the preview (so they can be
  dragged); they move into the compositor with export.
- Seeks are exact and coalesced (one in flight, newest target next).
- **Tested** with a 90 s 1080p H.264 file (plays, the playhead follows) and a 4K HLG iPhone clip
  (colours correct after tone-mapping).
- **Launching the binary directly** from a terminal stopped opening a window; `open -n app --args`
  works.
- Not done yet: real filmstrip/waveform on the timeline, proxies, deleting a clip on the timeline
  (cutting needs a transcript until then), titles in the compositor.

## 2026-11-26: transcription (whisper.cpp)

- **whisper.cpp runs as Homebrew's `whisper-cli`** (1.9.6, Metal), not linked into the app:
  no build-system work, easy to update. Model: `ggml-large-v3-turbo.bin` in Application Support.
- **Chunks at pauses (~18–28 s, quietest 0.3 s window), language auto-detected per chunk**,
  all chunks in one `whisper-cli` run so the model loads once. Silent chunks are skipped
  (whisper invents words for silence). Output `-oj -ml 1 -sow` = one JSON entry per word, which
  also avoids Czech letters split across tokens.
- **Speed (M5):** 19 s Short in ~15 s including model load; 5 min video in 18 s (~17× real time).
- **Transcripts are analysis results, not edits:** `Editor.addAnalysis` writes them into the
  current project *and* every undo/redo snapshot, so undo never removes them.
- **Quality:** English is excellent. **Czech words inside English speech get anglicised**
  ("do Prahi" for "do Prahy", "spraho" for "s Prahou", "Zahradje"), because a chunk is decoded in
  one language. Ideas: vocabulary as the initial prompt (TXT-010), and re-recognising short
  Czech-looking stretches with `-l cs`. Needs testing on mostly-Czech videos.
- Paragraphs: break after a sentence end followed by a pause ≥ 1.2 s, or after ~90 words.
