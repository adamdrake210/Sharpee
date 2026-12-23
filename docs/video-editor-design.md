# Sharpee — Design

Status: **Draft v1.4**
Last updated: 2026-11-24
Companion to: `claude/video-editor-requirements.md`. Requirement IDs (e.g. `QUICK-001`) are referenced throughout.

---

## 1. Design principles

These come straight from the requirements and decide most of the trade-offs below.

1. **The project is data; the UI is one view of it.** Everything (cuts, overlays, captions, zooms) is stored in plain Swift value types that serialise to JSON. The UI, the LLM and external agents all read the same model. _(CTX-002, AI-003)_
2. **One way to change anything: operations.** Every edit is an `Operation` applied through one `Editor`. Undo, AI runs, the audit log and the API all come from that one choke point. _(NFR-006)_
3. **Anchor to speech, not to seconds.** Overlays, captions and zooms are attached to **transcript words**, not to absolute times. When you cut a sentence or shorten a pause, everything after it moves with the speech automatically. This is what makes "no S, S, paste" possible. _(QUICK-002, QUICK-003)_
4. **Heavy work happens once, in the background, and is cached.** Transcription, noise removal, segmentation masks, proxies, waveforms and thumbnails are computed after import and stored. Playback then only composites, which keeps it fast. _(NFR-002)_
5. **Resolution-independent.** Positions, sizes, zooms and crops are stored in **normalised coordinates** (0–1 of the frame), never in pixels. Any source resolution (1080p, 4K, mixed) works the same, and the preview can use proxies while export uses the originals with identical framing. _(EXP-003)_
6. **Local first, no credits.** Apple frameworks and local models do everything except LLM reasoning. _(CTX-007)_
7. **AI from early on.** The agent API (MCP) is built straight after the core editing works, so Claude can help edit, and test, while the rest is being built. _(Decided 2026-11-24.)_
8. **A recording is just another source.** Media recorded in the app goes through exactly the same path as imported media (analysis, transcript, proxies, export). The recorder only adds capture and one "place it" operation. _(REC)_

---

## 2. Architecture overview

```mermaid
flowchart TB
  subgraph UI["UI (SwiftUI + AppKit)"]
    Preview["Preview canvas"]
    Transcript["Transcript editor"]
    Timeline["Timeline"]
    Library["Library panel"]
    Inspector["Inspector"]
    CmdK["Command bar (Cmd+K)"]
    RecUI["Recorder panel"]
  end

  subgraph Core["Core (pure Swift, no UI)"]
    Model["Project model\n(value types)"]
    Editor["Editor\napply(ops) → transaction"]
    History["Undo history + audit log"]
    Resolver["Timeline resolver\n(words → absolute times)"]
  end

  subgraph Engine["Media engine"]
    Comp["AVComposition builder\n(proxy or original media)"]
    Compositor["Metal compositor\n(AVVideoCompositing)"]
    Audio["Audio chain\n(cleanup, compressor, leveller, limiter)"]
    Export["Exporter\n(originals → 1080p, loudness pass)"]
  end

  subgraph Capture["Capture (recording)"]
    Cam["AVCaptureSession\ncamera + mic"]
    Screen["ScreenCaptureKit\nscreen"]
    Writer["AVAssetWriter\none file per track"]
    Sync["Playback sync\n(record over scene)"]
  end

  subgraph Analysis["Background analysis (cached)"]
    Whisper["whisper.cpp\ntranscription"]
    Proxy["1080p proxies\n(for >1080p sources)"]
    Vision["Vision\nsegmentation + face tracking"]
    Denoise["Noise suppression"]
    Thumbs["Waveforms + thumbnails"]
  end

  subgraph AI["AI & API"]
    Assistant["Assistant service\n(LLM via own API keys)"]
    HTTP["Local REST server"]
    MCP["MCP server"]
  end

  UI -->|operations| Editor
  CmdK --> Assistant
  Assistant -->|operations| Editor
  MCP --> HTTP -->|operations| Editor
  RecUI --> Capture
  Sync -. drives playback .-> Preview
  Capture -->|new sources + insertRecording op| Editor
  Capture --> Analysis
  Editor --> Model
  Editor --> History
  Model --> Resolver --> Comp --> Compositor
  Resolver --> Audio
  Analysis --> Model
  Compositor --> Preview
  Comp --> Export
```

### Modules (Swift packages inside one Xcode workspace)
| Module | Contains | Depends on |
|---|---|---|
| `EditorCore` | Model, operations, `Editor`, undo, audit log, resolver, persistence, media relinking/collecting | Foundation only, so it is fully unit-testable |
| `MediaEngine` | Composition builder, Metal compositor, effects, audio chain, exporter | EditorCore, AVFoundation, Metal, Core Image, Vision |
| `Analysis` | Transcription, proxy generation, segmentation, face tracking, denoise, waveform/thumbnail jobs | EditorCore, whisper.cpp, Vision, AVFoundation |
| `Capture` | Camera/mic capture, screen capture, synced multi-track writing, record-over-playback sync, recorder state machine | EditorCore, MediaEngine (for playback), AVFoundation, ScreenCaptureKit |
| `Assistant` | LLM providers (Anthropic, OpenAI), tool schema, context builder, cost tracking | EditorCore |
| `AgentAPI` | Local HTTP server, auth token, MCP bridge | EditorCore |
| `App` | SwiftUI/AppKit views, shortcuts, menus | Everything |

Keeping `EditorCore` free of UI and AVFoundation means the core rules (text editing, anchoring, combos, undo) can be tested quickly without rendering any video.

---

## 3. Data model

### 3.1 Storage layout
```
<Projects folder>/             ← default ~/Movies/VideoEditor/, changeable in Settings (PROJ-004)
  My Video.vedproj/            ← one project = one folder ("package"); can live anywhere, incl. an external drive
    project.json               ← the whole editable model
    media/                     ← filled by "Collect media" (PROJ-005)
    recordings/                ← media recorded in the app (REC-002); part of the project from the start
    cache/                     ← regenerable: proxies, transcripts, masks, cleaned audio, waveforms, thumbnails
    log/operations.jsonl       ← audit log (FLOW-004)
    exports/

<Library folder>/              ← default ~/Library/Application Support/VideoEditor/library/, changeable in Settings
  library.json                 ← combos, caption/title styles, text animation templates, zoom presets, vocabulary
  assets/                      ← intro/outro clips, sound effects, music, logos (or a linked folder, LIB-003)
```
- **Choosable locations (PROJ-004):** Settings has a "Projects folder" and a "Library folder". The projects folder is the default for *New project*; any project can still be saved or opened from anywhere (e.g. directly on an external drive). Recent projects are tracked by security-scoped bookmarks, so they keep working if a drive is unplugged and plugged back in.
- **Recordings live inside the project** (`recordings/`), unlike imports, which are referenced in place. They're created by the app, so there's no original elsewhere to point at, and the project stays self-contained for them.
- `cache/` can always be deleted and rebuilt. `project.json` is small (well under a few MB even for long videos), which keeps saving, undo snapshots and sending context to the LLM cheap.

### 3.2 Core types (simplified Swift)
```swift
// ── Sources and shared data (shared across all videos in a project: PROJ-002) ──
struct Project: Codable {
  var id: UUID
  var sources: [SourceMedia]
  var recordings: [RecordingSession]        // groups the tracks of each in-app recording (§3.7)
  var transcripts: [SourceID: Transcript]   // shared: corrections propagate
  var videos: [Video]                       // long-form + shorts (PROJ-001)
  var markers: [Marker]                     // FLOW-002
}

struct SourceMedia: Codable {
  var id: SourceID
  var location: MediaLocation               // see §3.6: referenced in place, collected, or recorded
  var fingerprint: MediaFingerprint         // file size + duration + hash of first/last MB, for relinking
  var duration: Time
  var fps: Double
  var pixelSize: CGSize                     // native resolution of the original
  var proxy: ProxyInfo?                     // set when a 1080p proxy exists in cache/ (§6.2)
}

struct Transcript: Codable {
  var language: Language                    // any ISO 639-1 code ("en", "cs"…)
  var words: [Word]                         // in source order
}
struct Word: Codable, Identifiable {
  var id: WordID                            // stable forever; the anchor for everything
  var text: String                          // corrected text (TXT-006)
  var originalText: String                  // what Whisper heard
  var sourceRange: TimeRange                // start/end in the source file
  var sentenceEnd: Bool                     // for OVL-010 "until end of sentence"
}

// ── Per-video edits (independent per video: PROJ-003) ──
struct Video: Codable, Identifiable {
  var id: VideoID
  var kind: VideoKind                       // .longForm / .short
  var canvas: Canvas                        // output frame: 1920×1080 or 1080×1920 (always 1080-class, EXP-003)
  var spine: [Segment]                      // the main recording, in play order
  var layers: [Layer]                       // overlays above the spine; ARRAY ORDER = STACKING ORDER (back → front)
  var audio: AudioSettings
  var formulaID: FormulaID?                 // AI-004 (V2)
}

/// A kept stretch of a source. Text-based editing = editing this list.
struct Segment: Codable, Identifiable {
  var id: SegmentID
  var source: SourceID
  var range: TimeRange                      // in source time
  var fit: SourceFit                        // how the source fills the canvas (default .fill); normalised
  var zoom: ZoomEffect?                     // QUICK-006 / FX-004 (scale + centre, normalised)
  var look: LookSettings                    // colour (FX-002), background blur (FX-001)
  var reframe: ReframeTrack?                // shorts auto-crop path, normalised (SHORT-004, V2)
  var pip: [PictureInPicture]               // extra synced tracks drawn on top, e.g. the camera bubble of a
                                            // Screen & Camera recording (REC-006); empty for normal footage
}

struct Layer: Codable, Identifiable {
  var id: LayerID
  var name: String                          // e.g. "Captions", "Images", "Screen shares"
  var kind: LayerKind                       // .title, .caption, .image, .video, .audio, .animatedText
  var items: [Item]
}

struct Item: Codable, Identifiable {
  var id: ItemID
  var start: Anchor                         // see 3.3
  var end: Anchor
  var content: ItemContent                  // text + styleID, image asset, audio asset, clip, recording…
  var transform: Transform                  // position/scale in normalised canvas coordinates (OVL-005, OVL-012)
  var effects: [ItemEffect]                 // chroma key (FX-003), fades
  var audioMode: OverlayAudioMode           // video items only: .keepScene (DEFAULT) / .replace / .mix (REC-004)
  var speechLock: SpeechLock?               // set for screen shares recorded over playback (REC-010, §3.8)
  var groupID: GroupID?                     // set when inserted from a combo or as one recording
}
```
**Coordinates:** every `Transform`, `ZoomEffect`, `SourceFit` and `ReframeTrack` uses normalised units (the frame is 0…1 in both axes), so nothing in the model depends on whether a source is 1080p or 4K, or whether the preview is showing a proxy (principle 5).

**Stacking order (QUICK-010):** `layers` is ordered back to front. The spine is always at the very back and audio layers don't take part in visual stacking. "Move forward / move back" (Cmd+] / Cmd+[, or right-click; Shift+] / Shift+[ until 2026-12-08) moves the selected item's layer one step in this array. This is the Descript behaviour the user relies on to get captions in front of an image. Text and pictures stack strictly by layer (titles and captions are not always on top), and a step skips sound layers, so the picture always changes. See §4.1 `moveLayer` and §8.3.

### 3.3 Anchors: how things stay attached to speech
```swift
enum Anchor: Codable {
  case word(WordID, edge: Edge, offset: Time) // "start of word 'Czech' + 0.1s"
  case segmentStart(SegmentID, offset: Time)
  case absolute(Time)                         // rare: e.g. music bed from 0:00
}
```
- Insert a title at the playhead → the editor finds the word under the playhead and stores `.word(id, .start, offset)`.
- Delete a sentence earlier in the video → the title still points at its word, so it moves left with the speech.
- Delete **the word an item is anchored to** → the anchor moves to the next surviving word (and the item is flagged in the UI if it ends up with zero length). Since 2026-12-23, when the item reaches outside the cut (e.g. a long take hanging from one word), the edit pins that end again to the same moment of the footage instead (or to the cut, if its moment was cut), in the same undo step (`KeepItemsInPlace`); only an item wholly inside the cut follows the next word.
- "Until end of sentence" (OVL-010) = `end: .word(lastWordOfSentence, .end, 0)`.

The **resolver** turns the video into absolute timeline times every time the model changes. It walks the spine, maps each surviving word to its timeline position, then resolves every anchor. It's a pure function, so it's fast and easy to test.

### 3.4 Shared vs per-video
| Shared across the project (fix once) | Per video |
|---|---|
| Transcript words and corrections, find & replace, vocabulary fixes | Spine (cuts, order), zooms, look, reframe, PiP layout |
| Source media, recordings, proxies and analysis caches | Layers (titles, captions, images, sounds, recordings as layers), their stacking order and styling choices |
| Markers (tagged with a video) | Audio settings, export settings |

Caption **text** comes from the shared transcript, so fixing a typo fixes every short. A caption's **style and placement** are per video, so a short can use a different caption look without affecting the long-form.

### 3.5 Library types (shared across projects)
```swift
struct TextStyle: Codable   { var id, name; var font, weight, size, colour, stroke, shadow, background; var position: Placement }
struct CaptionStyle: Codable { var id, name; var text: TextStyle; var mode: .wordByWord | .static; var highlight: TextStyle? }
struct TextAnimationTemplate: Codable { var id, name; var perWord: Bool; var tracks: [KeyframeTrack] } // CAP-008, data not code
struct ZoomPreset: Codable  { var amount: Double = 1.11; var ease: Ease = .easeIn(0.4) }            // QUICK-006 defaults
struct PiPPreset: Codable   { var id, name; var size: Double; var corner: Corner = .bottomRight; var margin: Double; var shape: .rounded | .circle } // REC-006 default layout
struct Combo: Codable {                                                                              // FLOW-001
  var id, name: String
  var items: [ComboItem]        // each: layer kind, content, relative start/end, transform, relative stacking
  var fitToSelection: Bool      // stretch the "length" parts to the selected range
  var lastUsed: Date, useCount: Int
}
struct VocabularyEntry: Codable { var word: String; var misheardAs: [String] }                       // TXT-010
```
Text sizes in styles are also relative to the canvas height, so a style looks the same on a 1080×1920 short as on a 1920×1080 long-form. A combo is just a saved clipboard (§4.4), so multi-item copy (QUICK-001) and combos share one code path.

### 3.6 Media locations: reference in place, collect when needed (PROJ-005)
```swift
enum MediaLocation: Codable {
  case referenced(bookmark: Data, lastKnownPath: String)   // default for imports: the file stays where it is
  case collected(relativePath: String)                     // copied into <project>/media/
  case recorded(relativePath: String)                      // recorded in the app into <project>/recordings/
}
```
- **Default on import: reference in place.** Nothing is copied, so importing a 4K recording costs no extra disk space (proxies aside).
  - **Except camera and memory cards** (built 2026-12-09): a file on a removable volume, or in a `DCIM` folder on any `/Volumes/` drive, is copied into `media/` and stored `.collected`. A card is unplugged (or a camera switched to webcam) all the time, which left the video black and silent. Sources already referenced off a card are copied in when the project opens or a drive mounts (`setSourceLocation`, one undo step).
- **Collect media** (File ▸ Collect Media…): copies every referenced source and every library asset the project uses (intro/outro, sounds, images, fonts not installed by default) into `media/`, then switches those sources to `.collected`. Recorded media is already inside the project. The project folder is then **self-contained**.
  - Options: *include proxies and caches* (bigger, but opens instantly on another drive) or *media only* (smaller; caches rebuild on open).
  - Progress, total size, and a free-space check on the destination before starting.
- **Archive to…** (File ▸ Archive Project…): Collect Media plus move or copy the whole project folder to a chosen destination, e.g. an external drive. Optionally delete the originals and caches from the Mac afterwards to free space, with an explicit confirmation and a summary of what will be removed.
- **Opening from an external drive** works like any other location. When the drive is unplugged, the project shows as *offline* in Recent Projects instead of erroring.
- **Built so far (2026-12-09):** **Locate…** on the preview's missing-file message, one file at a time, refusing a file whose length differs by more than 0.5 s; a drive mounting makes missing files play again without an edit. The folder search and fingerprint below aren't built.
- **Missing media / relink:** if a referenced file has moved, the app shows a "Media offline" badge and offers **Relink**: pick a folder, and it searches by file name plus `fingerprint` (size, duration, partial hash), relinking all matches at once. Offline media still shows its transcript, so editing that doesn't need frames keeps working.

### 3.7 Recording sessions (REC)
```swift
struct RecordingSession: Codable, Identifiable {
  var id: RecordingID
  var mode: RecordingMode                  // .camera / .screenAndCamera / .screen
  var startedAt: Date
  var tracks: [RecordedTrack]              // each track is its own SourceMedia, all on one shared clock
  var placement: RecordingPlacement        // .insertIntoScene / .addAsLayer (REC-003/004); switchable later (REC-005)
  var layout: PiPPreset?                   // for Screen & Camera (REC-006)
  var overPlayback: PlaybackSync?          // set when recorded along to scene playback (REC-010, §3.8)
}
struct RecordedTrack: Codable {
  var role: TrackRole                      // .camera, .screen, .microphone  (mic only for audio, for now)
  var source: SourceID
  var offset: Time                         // start offset vs the session clock, for exact sync
}
```
- Each track is written to its own file and registered as a normal `SourceMedia`, so analysis, proxies, relinking and export treat it like any other source (principle 8).
- **The microphone track is the speech source.** It's what gets transcribed, and its words are the anchors. For Screen & Camera, the screen track is the visual "main" picture and the camera is a `pip` entry on the same segments, kept in sync by the shared clock.
- The session remembers how it was placed, so **"Switch to layer / Switch to scene"** (REC-005) is one operation that moves the same material between the two placements.

### 3.8 Screen shares recorded over playback: speech-locked layers (REC-010)
This is the **most common** recording case: the user plays a stretch of an existing scene, hears themselves talking, and records their screen showing what they're talking about. The screen layer must stay matched to those exact words, even if they edit the scene afterwards.

```swift
struct PlaybackSync: Codable {
  var video: VideoID
  var startWord: WordID                    // where playback started
  var map: [SyncSpan]                      // which part of the recording was captured while which spine audio played
}
struct SyncSpan: Codable {
  var recordingRange: TimeRange            // time range inside the screen recording
  var spineSource: SourceID                // the scene source that was playing
  var spineSourceRange: TimeRange          // ...and the exact source range of it that was heard
}
struct SpeechLock: Codable { var sync: PlaybackSync }
```
- During recording, playback runs through the **already-edited** scene (cuts included). The recorder logs, for every stretch of the screen recording, which source range of the scene was playing at that moment. That log is the `map`.
- The resulting layer item gets a `speechLock`. The resolver doesn't just place it from start to end: it **maps each `SyncSpan` to wherever that bit of speech now is** on the timeline.
- So **later edits to the scene carry through to the screen share:**
  - cut a sentence underneath it → the matching bit of screen recording is cut too, so the screen still shows the right thing for the next words;
  - shorten a gap → the screen recording is trimmed by the same amount at that point;
  - restore words → the matching screen footage comes back (it was recorded, so it exists).
- Shortening or removing parts of a speech-locked layer by hand still works: it simply trims spans. **"Unlock from speech"** in the inspector turns it into a normal layer if the user wants to move it freely.
- Default audio for this item is **`.keepScene`**: the scene's own audio continues, and the screen share is visual only.

---

## 4. Operations, undo and the audit log

### 4.1 Operations
Every change is a value of one enum. The UI, the command bar, markers and external agents all send these.

```swift
enum Operation: Codable {
  // transcript-level (shared)
  case correctWord(WordID, text: String)                     // TXT-006
  case replaceAll(find: String, with: String, matchCase: Bool)// TXT-009
  // spine (per video)
  case deleteWords(VideoID, WordRange)                       // TXT-002: cut by text
  case restoreWords(VideoID, WordRange)
  case split(VideoID, at: Time)                              // EDIT-001 "S"
  case trim(VideoID, SegmentID, edge: Edge, to: Time)        // EDIT-002
  case setGaps(VideoID, longerThan: Time, mode: GapMode)     // EDIT-003/004: .shortenTo(t) / .remove
  case setGap(VideoID, after: WordID, to: Time)              // EDIT-006: one gap by hand
  case setZoom(VideoID, SegmentID, ZoomEffect?)              // QUICK-006
  case setLook(VideoID, SegmentID, LookSettings)             // FX-001/002
  case setPiPLayout(VideoID, SegmentID, PiPPreset)           // REC-006: move/resize the camera bubble
  // recording placement
  case insertRecording(VideoID, RecordingID, RecordingPlacement, at: Anchor) // REC-003/004/010
  case switchRecordingPlacement(VideoID, RecordingID, to: RecordingPlacement) // REC-005
  case setSpeechLock(VideoID, ItemID, locked: Bool)          // REC-010: unlock / re-lock a screen share
  // layers
  case insertItems(VideoID, [ItemDraft], at: Anchor)         // paste, combos, images, titles
  case updateItem(VideoID, ItemID, ItemPatch)                // incl. audioMode (.keepScene / .replace / .mix)
  case deleteItems(VideoID, [ItemID])
  case moveLayer(VideoID, LayerID, StackMove)                // QUICK-010: .forward / .backward / .toFront / .toBack
  case addCaptions(VideoID, WordRange, styleID: StyleID)     // QUICK-004
  case animateText(VideoID, WordRange, templateID: TemplateID) // CAP-008
  case insertCombo(VideoID, ComboID, range: AnchorRange)     // FLOW-001
  // audio
  case setGain(VideoID, target: AudioTarget, db: Double)
  case setAudioSettings(VideoID, AudioSettings)              // compressor, leveller, loudness target
  // markers & library
  case addMarker(Marker), updateMarker(MarkerID, MarkerPatch)
  case saveCombo(Combo), saveStyle(...), ...
}
```
Operations are **intent-level** ("delete these words", "insert this recording into the scene here", "bring the captions forward"), not low-level ("set field X"). That keeps them readable in the audit log and easy for an LLM to produce.

Media housekeeping (collect, archive, relink) and the act of recording itself are **not** `Operation`s. They change which files exist or where they live, not the edit, so they aren't on the undo stack. They are still recorded in the audit log. Placing a recording into a video **is** an operation (`insertRecording`), so undoing it removes the recording from the edit, while the recorded files stay in the project's media for reuse.

### 4.2 Transactions and undo
```swift
struct Transaction { var id: UUID; var ops: [Operation]; var origin: Origin; var label: String; var timestamp: Date }
enum Origin { case user, assistant(runID: UUID), agent(name: String), formula, markers, recorder }

final class Editor {
  private(set) var project: Project
  func apply(_ ops: [Operation], origin: Origin, label: String) throws -> Transaction
  func undo(); func redo()
}
```
- **Undo uses snapshots, not inverse operations.** The model is value types (Swift arrays copy-on-write), so keeping the previous `Project` per transaction is cheap, and undo is always exactly right. A history of about 200 snapshots is a few MB.
- **One AI run = one transaction** (AI-009). "Run markers", a command-bar instruction or an agent batch is applied as a single `apply([...])`, so one Cmd+Z reverts all of it.
- **The AI runs list** (AI-009) is a filtered view of history (`origin != .user`), with "revert to before this run".
- **Validation:** `apply` checks every op (e.g. the word exists, the range is valid) before changing anything. A bad LLM op fails the whole transaction with a readable error instead of half-applying.

### 4.3 Audit log (FLOW-004)
Each transaction is appended to `log/operations.jsonl` with its origin, label, ops, and also whether it was **later undone**. That last field is what lets the suggestion engine (V2) separate experiments from real edits. The data is collected from V1 onward, even though suggestions come in V2, so there's history to learn from.

### 4.4 Clipboard and combos (QUICK-001, QUICK-007, FLOW-001)
- **Copy** = take the selected items (from any layers), store them as a `Fragment` with start/end **relative to the first item**, plus their style references and relative stacking order.
- **Paste** = `insertItems(fragment, at: anchor of playhead word)`. The clipboard stays filled, so you can move the playhead and paste again (QUICK-007).
- **Save as combo** = save the current fragment with a name into the library.
- **Insert combo with a selection** (`fitToSelection`): items that have a duration (title, caption) stretch to the selected word range. Instant items (a sound effect hit) keep their offset from the start.

---

## 5. Text-based editing details

### 5.1 How deleting words cuts video (TXT-002)
1. The selection in the transcript is a `WordRange` (first word ID → last word ID).
2. `deleteWords` removes that span from the spine: it finds the segment(s) covering those words and splits them at the **start of the first word** and the **end of the last word**, then drops the middle.
3. Cut points are **snapped** (see 5.3) so a breath or the tail of a word isn't left behind.
4. The deleted words show in the transcript as struck-through/hidden (toggle), with "restore" (`restoreWords`) available.
5. Any **speech-locked screen share** over that stretch loses the matching footage too (§3.8), so it stays in sync with what's said.

### 5.2 Correcting text never cuts (TXT-006, TXT-007)
- **Typing over a word** (double-click, or Enter on a selected word) = `correctWord`: text only.
- **Backspace/Delete on a selection** = `deleteWords`: cuts video.
- The transcript editor is therefore **not** a free-form text field. It's a custom view where words are tokens, so it's never ambiguous whether a keystroke is a correction or a cut. Correction mode is visually distinct (inline field around the word).

### 5.3 Gaps and silence (EDIT-003 to 006)
- A **gap** is the time between one word's end and the next word's start in the source.
- Whisper's word times can be off by roughly 50–200 ms, so cut points are refined with an **energy-based voice activity check** on the audio near each boundary. A cut is never placed where the audio level shows speech. This is the fix for Descript's "sometimes cuts real content" (EDIT-005).
- Gaps are shown inline in the transcript as small pills (`· 1.2s ·`) and as hatched regions on the timeline (EDIT-006). Click selects; Delete removes; dragging or typing a number sets its length.
- "Shorten all gaps > 1.0 s to 0.25 s" = one `setGaps` op, so a single undo reverts it.

---

## 6. Media engine

### 6.1 Playback and preview
- The resolver output → an **`AVMutableComposition`** (spine segments as inserted source time ranges, audio tracks for sounds/music) and an **`AVVideoComposition`** whose custom compositor draws everything else.
- The composition is built in one of two **media modes**: **preview**, which uses the proxy where one exists (§6.2), and **export**, which always uses the originals. The model doesn't change between them; only the files the builder points at do.
- **`MetalCompositor: AVVideoCompositing`** renders each frame into the **canvas size** (1920×1080, or 1080×1920 for shorts):
  1. Source frame (hardware-decoded by AVFoundation), whatever its native size
  2. **Fit + zoom + reframe in one transform:** the source is mapped into the canvas using the segment's normalised fit, zoom (scale + centre, eased over time) and reframe crop. Done as a single high-quality resample (Lanczos/Metal Performance Shaders), so a 4K source is downscaled exactly once
  3. Look: colour adjustments via Core Image filters on the Metal context
  4. Background blur: blur the frame, then mix sharp and blurred using the **person mask** (§6.4)
  5. **Picture-in-picture tracks** of the segment (e.g. the camera bubble of a Screen & Camera recording), each with its own look and blur
  6. Overlay layers **in stacking order, back to front** (§3.2): images, video clips and recordings-as-layers (incl. speech-locked screen shares), with chroma key shader if enabled, then titles, captions, animated text
- Text is drawn with **Core Text into cached textures** at canvas resolution (re-rendered only when text or style changes). Animation templates then just move, scale, fade or colour those textures per frame, which is cheap.
- **Preview render size:** the preview renders at the size of the on-screen viewer (e.g. 960×540 for a small window), not the full canvas, which keeps the GPU load low. Full canvas size is used for export and for "check quality" at 100% view.
- **Scrubbing:** `AVPlayer` seeks with a small tolerance while dragging and an exact seek on release. Timeline thumbnails come from a background `AVAssetImageGenerator` and are cached in `cache/`.
- **Rebuilds are incremental and debounced:** changing a title's text doesn't rebuild the composition, it only invalidates that texture. Changing stacking order only changes draw order. Cutting words rebuilds the composition (fast, metadata only).

### 6.2 Resolution strategy: 4K and mixed sources, 1080p output (EXP-003)
**The rule: edit from proxies, export from originals, output always 1080p.**

| | 1080p source | 4K (or other >1080p) source |
|---|---|---|
| Preview | Original file | **1080p proxy** (once generated), original until then |
| Analysis jobs (masks, face tracking, thumbnails, waveforms) | Original | Proxy (faster; masks are low-res anyway) |
| Export | Original | **Original**, downscaled once to 1080p in the compositor |

- **Proxies:** on import, any source larger than 1080p gets a **1080p proxy** generated in the background (AVFoundation, hardware-accelerated). The proposed format is **ProRes 422 Proxy**: it's intra-frame, so every frame is a keyframe, and scrubbing and frame-accurate seeking are instant, which matters most for transcript editing that jumps around. The cost is disk space, roughly 18–20 GB per hour at 1080p30, kept in `cache/` and deletable any time. A setting offers **HEVC proxies** instead (much smaller, slightly less snappy scrubbing). _(Format to confirm; see §13.)_ Screen recordings at Retina resolution (e.g. 3456×2234) count as ">1080p" and get proxies too.
- **Why not always edit the 4K original?** Apple Silicon decodes 4K HEVC in hardware fine for plain playback, but transcript editing means constant random seeks across a long-GOP file, plus per-frame compositing and blur. Proxies make that consistently smooth. The spike (§11, M0) measures both. If originals turn out smooth enough on the user's Mac, proxies become opt-in ("Auto / Always / Never" in settings).
- **Proxies when the original is offline:** if the project is open but the external drive with the 4K originals isn't connected, editing continues from the proxies (if they were kept). Export asks for the originals.
- **Sharpness bonus from 4K:** because the export samples the **original**, a 4K source has twice the pixels the 1080p canvas needs in each direction:
  - zooms up to **200%** (QUICK-006, FX-004) export with no loss of sharpness. The usual 111% is effortless.
  - a full-height 9:16 crop of a 4K landscape frame is about 1215×2160, which scales down to 1080×1920 with **no loss** (SHORT-004).
  The preview of a zoomed proxy can look a little softer than the final export. A small "HQ" toggle temporarily switches the preview to the original for checking.
- **Mixed resolutions in one video:** each segment has its own `SourceFit` (default: fill the canvas, keeping aspect ratio, centred). A 4K camera shot and a 1080p screen recording sit side by side without any manual scaling. Screen recordings that aren't 16:9 default to **fit** (letterboxed on a background colour) rather than fill, so no part of the screen is cropped off.
- **Frame rate:** output frame rate follows the main source (EXP-001). Sources at a different rate (e.g. a 60 fps clip in a 30 fps video) are conformed by the composition (frame dropping/duplication), which is fine for B-roll-type inserts.
- **Overlay media (images, logos, clips):** stored and rendered at their native resolution and resampled into the canvas in the same single pass, so a high-res logo stays crisp.

### 6.3 Export quality settings
- Canvas: **1920×1080** (long-form) or **1080×1920** (shorts). Never higher (out of scope).
- Scaling: high-quality downscale (Lanczos) from originals, done once.
- Encoding: H.264 or HEVC hardware encoding, source frame rate, high bitrate (e.g. about 16–20 Mbps for 1080p30, 25–30 Mbps for 1080p60). That's high enough that YouTube's re-encode starts from a clean master.

### 6.4 Background blur (FX-001) and chroma key (FX-003)
- **Blur:** `VNGeneratePersonSegmentationRequest` produces a person mask per frame. Real-time segmentation at full quality is too heavy during playback, so masks are **precomputed in the background after import** (quality `.accurate`, computed from the proxy or a downscaled frame, stored at low resolution, e.g. 512 px, as a compressed mask track in `cache/`) and upscaled with edge smoothing at render time. Because the mask is resolution-independent, the same mask serves the 1080p preview and the 4K-sourced export. Until the masks are ready, the preview uses `.fast` live segmentation. For Screen & Camera recordings, blur applies to the **camera track only**.
- **Chroma key:** a small Metal shader (key colour, tolerance, edge softness, spill suppression) applied to an overlay item. One-click "auto-pick green" samples the corners of the clip. The keyed result is saved into combos, so the like-and-subscribe animation is one insert.

### 6.5 Audio chain (AUD-001 to 006)
```
voice source ─► [noise suppression]* ─► [compressor] ─► [leveller] ─┐
music/sfx items ─► [per-item gain] ─────────────────────────────────┼─► mix ─► [loudness target + true-peak limiter] ─► out
* processed offline once per source, cached as a cleaned audio file
```
- **Studio Sound (AUD-002):** run a local noise-suppression model (candidates: **DeepFilterNet**, **RNNoise**) once per source in the background. Output is a cleaned audio file in `cache/`; the composition simply uses the cleaned file when the toggle is on. Zero cost at playback.
- **Compressor (AUD-003):** Apple's dynamics processor Audio Unit with a voice preset (e.g. threshold around -20 dB, ratio about 3:1, medium attack/release). Applied in real time via an audio processing tap during preview and identically during export.
- **Leveller (AUD-005):** measures short-term loudness of each spine segment and each sound item (cached), then sets per-segment gain so speech sits at a consistent level and music/sfx sit at a chosen offset below speech (e.g. -12 dB under voice). This is gain automation computed by analysis, not a heavy real-time effect, so it's fast and predictable. A mic recorded in the app at a different level from the main footage is levelled the same way, so inserted re-recordings match.
- **Overlay audio (REC-004):** a video item on a layer follows its `audioMode`:
  - **`.keepScene` (default):** the scene's audio carries on and the item is silent. This is the screen-share-over-a-scene case (REC-010).
  - **`.replace`:** the spine's audio is ducked to silence while the item plays, and the item's audio is used (e.g. narrating over a demo).
  - **`.mix`:** both play; the leveller balances them.
- **YouTube loudness (AUD-006):** on export, a **two-pass** process: render the mix, measure integrated loudness (EBU R128 via **libebur128**), apply the gain needed to reach the target (default -14 LUFS), then a true-peak limiter at -1 dBTP. The **loudness meter** in the UI shows the estimate live from the cached per-segment measurements.

### 6.6 Export (EXP-001, EXP-003, CAP-006)
- `AVAssetReader` (composition in **export media mode**, i.e. originals + compositor) → `AVAssetWriter` with the settings in §6.3, AAC 48 kHz stereo.
- The loudness pass (6.5) runs on the audio during export.
- Side files: SRT/VTT per caption language, plus a "description pack" text file (chapters + credits).
- Export runs in the background; editing can continue (it renders a snapshot of the project taken when export started).
- Before starting, export checks that every original is reachable. If some are offline (e.g. the external drive isn't connected), it lists them and offers Relink.

### 6.7 Recording (REC-001 to 010)
**Modes and capture stack:**
| Mode | Tracks captured |
|---|---|
| **Camera** | camera + mic |
| **Screen & Camera** | screen + camera + mic |
| **Screen only** | screen (+ mic only if switched on) |

| Track | API | Written as |
|---|---|---|
| Camera | `AVCaptureSession` + `AVCaptureDevice` (format chosen for native resolution up to 4K, at 30 or 60 fps) | HEVC `.mov` via `AVAssetWriter` (hardware encoder) |
| Microphone | `AVCaptureSession` audio input (or `AVAudioEngine` for metering) | 48 kHz PCM/AAC `.mov`/`.m4a` |
| Screen | **ScreenCaptureKit** (`SCStream` with an `SCContentFilter` for display / window / area; editor window excluded) | HEVC `.mov` at native Retina resolution, 30 or 60 fps |

**Audio input is the mic only** (decided 2026-11-24); system audio is out of scope for now, though ScreenCaptureKit could add it later without changing the design.

- **One file per track** (REC-006), all started from a **shared host clock**. Each writer starts its session at the first sample's host time. `RecordedTrack.offset` stores each track's start relative to the session start, so playback lines tracks up to within a frame.
- **Crash-safe (REC-009):** writers use fragmented movie output (`movieFragmentInterval`, e.g. every 2 s), so a crash or power loss still leaves a playable file up to the last fragment. Free disk space is checked before starting and polled during recording; a warning shows below a threshold, and recording stops cleanly before the disk is full.
- **Recorder flow (state machine in `Capture`):** `idle → previewing (devices picked, live preview + mic meter) → countdown (3-2-1) → recording ⇄ paused → finishing → done`.
  - **Pause** writes a gap-free file: paused time is skipped by adjusting timestamps on resume, so the file contains only recorded material.
  - **Start/stop shortcut:** a global shortcut (Cmd+Shift+R) works even when the editor window is hidden during screen recording. A small floating control (timer, pause, stop) stays on top and is excluded from the screen capture.
- **Permissions:** camera, microphone and screen recording all need macOS privacy permission. The recorder checks each before showing the panel and explains what to enable if one is missing.

**Recording a screen share over playback (REC-010): the most common case**
1. The user puts the playhead on a word, or **selects a stretch of the transcript**, and chooses **Record screen over this** (selection popup, recorder panel, or Cmd+Shift+R with a selection).
2. The recorder opens in **Screen only** mode with **Add as layer**, **mic off**, and **audio: keep scene** preselected. They pick the screen, window or area.
3. After the countdown, **scene playback and screen capture start together.** They hear the scene's audio through their speakers or headphones and do the matching thing on screen.
4. **Sync:** the `Capture` module drives the preview `AVPlayer` itself. It records the host time at which playback actually started (from the player's timebase) and the host time of the first screen frame, plus the player's position over time. From these it builds the `PlaybackSync.map` (§3.8): which part of the screen recording lines up with which source range of the scene, including across cuts in the edited scene.
5. Recording stops when the user presses stop, or automatically when playback reaches the **end of the selection**.
6. On stop, the screen share is inserted as a **speech-locked layer** with `audioMode = .keepScene`, starting exactly at the word where playback began. It also defaults to full frame (a screen share normally replaces the picture while it plays), and can be resized to a corner like any layer.
7. **Pausing** during an over-playback recording also pauses the scene playback, so they stay locked together.
8. If the mic is switched on in this mode, a hint suggests **headphones**, because otherwise the speakers' playback would be picked up by the mic.

**What happens on Stop (all modes, REC-002 to 005):**
1. Files are finalised in `<project>/recordings/<session-id>/`, and each track is registered as a `SourceMedia` (`.recorded`), plus a `RecordingSession` grouping them.
2. **One transaction** (`origin: .recorder`) applies `insertRecording(video, session, placement, at: playheadAnchor)`:
   - **Insert into scene (REC-003):** the spine is split at the playhead and new segments for the recording are inserted there. Everything after moves later; anchored items move with their words automatically (principle 3). For Screen & Camera, the screen is the segment's main picture and the camera is a `pip` entry with the default `PiPPreset` (screen full frame, camera bubble bottom-right, REC-006).
   - **Add as layer (REC-004):** a new layer is added at the front of the stack, holding the recording as a video item (or, for Screen & Camera, a grouped pair: screen + camera bubble) that starts at the playhead. The spine timing doesn't change. Audio follows `audioMode`, default **keep scene**. Over-playback recordings get a `speechLock` (§3.8).
3. The analysis pipeline starts on the new sources: if there is a mic track, it's **transcribed first**, so the new words appear in the transcript within moments of stopping. A transcript placeholder shows "Transcribing…" in the meantime. Screen-only recordings skip transcription.
4. **Switch placement later (REC-005):** `switchRecordingPlacement` removes the material from one placement and inserts it into the other at the same point, as one undoable transaction.
5. **Undo** removes the placement but keeps the files in `recordings/`, listed in the Media library's **Takes**, so a take is never lost by accident. Deleting a take's files is an explicit action.

**Recorder UI:** a panel opened from the toolbar (**● Record ▾ Camera / Screen & Camera / Screen only**) with device pickers, the placement choice (**Insert into scene / Add as layer**, last choice remembered), an audio-mode choice for layers, a **"Play scene while recording"** toggle (on by default for Screen only + Add as layer), a live preview with the PiP layout, and the mic meter. Agents can't start a recording (that needs the user at the Mac), but they can place, switch and lay out recordings through the API once they exist.

---

## 7. Analysis pipeline (background jobs)

Triggered on import **and on finishing a recording**, run in a background queue with progress shown in a small status area. Each job writes to `cache/` and is skipped if a valid cache exists.

| Job | Tool | Output |
|---|---|---|
| Transcription | **whisper.cpp** (Metal), large-v3-turbo-class model, language set per project (EN/CS). Audio only, so source resolution doesn't matter. For recordings, the **mic track** is transcribed (none for screen-only) | words with timestamps, so `Transcript` |
| Vocabulary | Vocabulary words are fed as the initial prompt; `misheardAs` replacements are applied afterwards | corrected `Word.text` (original kept) |
| Sentence detection | Punctuation from Whisper plus pauses | `sentenceEnd` flags |
| Boundary refinement | Energy-based voice activity check | adjusted word edges for safe cuts |
| **Proxy (sources >1080p)** | AVFoundation (hardware), ProRes 422 Proxy or HEVC at 1080p | `cache/proxies/<source>.mov` |
| Fingerprint | Size, duration, partial hash | `SourceMedia.fingerprint` (for relinking) |
| Waveform + loudness | Accelerate (vDSP) | waveform peaks, short-term loudness per 100 ms |
| Thumbnails | AVAssetImageGenerator (from proxy if present) | timeline filmstrip |
| Person masks | Vision segmentation (from proxy if present; camera tracks only) | low-res mask track (for FX-001) |
| Noise suppression | DeepFilterNet / RNNoise | cleaned audio file (for AUD-002) |
| Face track (V2) | Vision face/body tracking (from proxy if present) | smoothed normalised crop path (for SHORT-004) |

**Order:** transcription and proxy generation start first, in parallel (one uses the Neural Engine/GPU, the other the media engine). You can start editing as soon as the transcript exists, and the preview switches to the proxy automatically when it's ready. The other jobs fill in while you work.

---

## 8. UI design

### 8.1 Layout (UI-001, UI-002)
```
┌──────────────────────────────────────────────────────────────────────────┐
│ Toolbar: project ▾  video ▾   ● Record ▾   ▶ ⏸   HQ  loudness            │
├────────────┬───────────────────────────────────────────────┬─────────────┤
│  Library   │                                               │  Inspector  │
│  ─ Media   │               PREVIEW (centre)                │  (selected  │
│  ─ Takes   │        drag/resize overlays directly          │   item:     │
│  ─ Combos  │                                               │   style,    │
│  ─ Styles  │                                               │   position, │
│  ─ Sounds  │                                               │   zoom…)    │
│  ─ Markers │                                               │             │
├────────────┴───────────────────────────────────────────────┴─────────────┤
│ TRANSCRIPT   …so today we're going to talk about · 1.2s · why Czech is…  │
│   [selection popup: Animate text | Caption | Record screen over this | Combos ▾] │
├──────────────────────────────────────────────────────────────────────────┤
│ TIMELINE   captions ▭▭▭        ← front (top row = front-most)              │
│            screen shares ▭▭▭▭ 🔗 (speech-locked)                          │
│            titles ▭   ▭                                                  │
│            images ▭                                                      │
│            spine ▓▓▓▓▓░▓▓▓▓▓▓░▓▓▓   zoom ▲    ▲   ← back                   │
│            sounds ◆      ◆                                               │
└──────────────────────────────────────────────────────────────────────────┘
                    Cmd+K → command bar floats over the preview
```
- The **bottom area** holds the transcript (top) and the timeline (below), resizable. Both are always visible, and selection is synced: select words and the timeline highlights that range, and vice versa.
- **Timeline rows mirror stacking order:** the top visual row is the front-most layer, the spine sits at the bottom of the visual rows, and audio rows sit below. Shift+[ / Shift+] visibly moves a row down or up, and rows can also be dragged. Speech-locked screen shares show a link icon and follow cuts in the spine.
- **Library** on the left: drag anything onto the transcript or timeline, or double-click to insert at the playhead. Media items show their resolution and status (e.g. "4K · proxy ready", "offline"). **Takes** lists everything recorded in this project, including takes that were undone or not placed.
- **Record ▾** in the toolbar: Camera / Screen & Camera / Screen only opens the recorder panel (§6.7). **Record screen over this** in the selection popup goes straight to the REC-010 flow.
- **Inspector** on the right: shows only what the selected thing needs. For a Screen & Camera segment it shows the PiP layout (size, corner, shape). For a recording-as-layer it shows audio mode (**keep scene** / replace / mix) and, for screen shares, **speech lock** (on/off).
- **HQ toggle** in the toolbar: preview from originals instead of proxies, for checking sharpness (§6.2).

### 8.2 Building the heavy views
- **Timeline:** a custom AppKit view drawn with Core Animation layers (or Metal), not SwiftUI lists, to stay at 120 fps with hundreds of items on long videos.
- **Transcript:** a custom AppKit text-layout view (TextKit 2) treating words as tokens with IDs, so selection maps exactly to `WordRange` and gaps render as inline pills.
- Everything else (panels, inspector, library, settings, recorder) is **SwiftUI**.

### 8.3 Fast actions (QUICK, FLOW, REC)
| Action | How |
|---|---|
| Split | `S` |
| Cut selected words | Delete / Backspace |
| Correct a word | Double-click word, or Enter |
| Find & replace | Cmd+Shift+F |
| Zoom selected segment/words | `Z` = default (111%, eased); right-click → Zoom ▸ 105 / 111 / 115 / 120 / custom, Punch-in / Eased |
| Caption selection | `C`, or the selection popup |
| Animate text | `A`, or the selection popup |
| Move layer forward / back | **Cmd+]** / **Cmd+[** (as in Descript; moves the selected item's layer one step) |
| Bring to front / send to back | Cmd+Shift+] / Cmd+Shift+[ |
| Insert image search | Cmd+I (V2) |
| Paste (multi-item, at playhead) | Cmd+V; press again elsewhere to repeat |
| Save selection as combo | Cmd+Shift+S |
| Combo palette | `;` opens a searchable list (recent first), Enter inserts at playhead/selection |
| Combo hotkeys | Ctrl+1…9 bound to favourite combos |
| Command bar | Cmd+K |
| Marker | `M` (V2) |
| Select gap | Click the pill; Delete removes it |
| HQ preview toggle | Cmd+Shift+H |
| **Open recorder / start-stop recording** | **Cmd+Shift+R** (global while recording; works with the editor hidden). **With a transcript selection: record screen over it** (REC-010) |
| **Pause / resume recording** | **Cmd+Shift+P** while recording (also pauses scene playback in over-playback mode) |
| **Switch recording between scene and layer** | Right-click the recording → *Switch to layer* / *Switch to scene* |

All shortcuts can be remapped. The command bar can run any action by name, so nothing needs memorising. The layer shortcuts are also available to the LLM and agents as `moveLayer`.

---

## 9. AI design

### 9.1 Assistant service (QUICK-008, FLOW-003, AI-011)
- **Providers:** a `LLMProvider` protocol with Anthropic and OpenAI implementations, using the user's own API keys (stored in the Keychain). Model choice in settings. A cheap/fast model for small cursor commands, a stronger one for formulas and marker runs.
- **Tools = operations.** The assistant gets the operation set (§4.1) as tool definitions, plus read tools (`getTranscript(range)`, `listLibrary(kind)`, `getSelection()`). Its output is a list of operations, applied as one transaction.
- **Context is small and targeted:**
  - the **current selection / playhead**, with about 30 seconds of transcript either side, as word IDs + text
  - the names of **styles, combos, sounds and templates** in the library (names only; details on request)
  - a short summary of what's on the layers near the cursor (including stacking order)
  - for whole-video jobs (formula, markers): the full transcript as compact `[id] word` text
  A whole 30-minute transcript is roughly 5–8k words, which is cheap to send for whole-video runs and is never sent for small commands.
- **Cost:** each run shows tokens in/out and estimated cost (NFR-007), stored with the transaction in the audit log.
- **Example:** with "why Czech is hard" selected, Cmd+K → "title with the boom" → the LLM returns `insertCombo(video, "Title + quiet boom", range: selection)` + `updateItem(... text: "Why Czech is hard")` → one transaction → one undo.

### 9.2 Markers (FLOW-002, V2)
Markers store `videoID`, an anchor, the note, and a status. "Run markers" sends all to-do markers in **one** LLM request (each with its local transcript context), gets back operations tagged by marker, and applies them as one transaction. Markers the LLM couldn't handle get status `.failed(reason)`.

### 9.3 Formulas and learning (AI-001, AI-004 to 006, FLOW-004, V2)
- A **formula** = a template project (styles, combos, intro/outro, gap and zoom settings, audio settings) + a markdown rules file ("zoom 111% on every new topic", "title + boom for each section heading").
- **Apply formula** = deterministic parts are applied directly (settings, intro/outro, gap shortening); judgement parts (where the titles go) are done by the LLM with the rules file as instructions.
- **Learning:** the suggestion engine reads the audit log (only transactions that weren't undone), finds repeated patterns (e.g. the same two items inserted together 5+ times, the same zoom after cuts) and proposes a combo or a formula rule. The user accepts or rejects; accepted rules are appended to the formula's markdown.

### 9.4 Agent API (AI-002, AI-003, AI-007, AI-012), built early (milestone M4)
- A **local REST server** inside the app (Swift NIO-based, e.g. Hummingbird), bound to `127.0.0.1` only, with a token from settings.
- **Endpoints (V1):**
  - `GET /projects`, `GET /projects/{id}`
  - `GET /videos/{id}/transcript?from=&to=`, `GET /videos/{id}/timeline`
  - `GET /library/{combos|styles|sounds|templates}`
  - `POST /videos/{id}/operations`, which takes `{ ops: [...], label }` and returns a transaction ID or a validation error
  - `POST /transactions/{id}/undo`
  - `GET /selection`, so an agent can act "where the user is"
  - `POST /videos/{id}/export`
  - `GET /recordings`: list takes, so an agent can place or re-lay-out them via operations. Starting a recording is deliberately **not** in the API (it needs the user at the Mac).
- **MCP server:** a small companion binary (stdio) that Claude Code / Claude desktop launch. It exposes the same endpoints as MCP tools and forwards to the REST server. It uses the official MCP SDK for Swift, if mature enough at build time, or a thin TypeScript wrapper otherwise.
- Because the API sends the same `Operation` JSON as the in-app assistant, anything an external agent does is undoable, logged and identical to doing it by hand.
- **The API grows with the app:** each later milestone (overlays, combos, effects, audio, export, recording) adds its operations to the same enum, so they become available over MCP the moment they exist, with no separate API work.

---

## 10. Persistence, safety and reliability
- **Autosave:** `project.json` is written atomically (write to temp, then rename) after each transaction, debounced to about 1 second. A crash loses at most a second.
- **Versioned schema:** `project.json` has a `schemaVersion` with migrations, since the model will evolve.
- **Media is never modified.** All processing writes to `cache/`; deleting `cache/` is always safe (proxies and masks are regenerated).
- **Recordings are never auto-deleted.** Undoing a placement keeps the take; only an explicit "Delete take" removes the files. Recording files are written crash-safely (§6.7).
- **Disk space:** the project shows cache size, and "Clear proxies" frees the largest part. Proxies for finished projects can be removed automatically after export (setting). **Archive Project** (§3.6) moves finished projects to an external drive, self-contained.
- **External drives:** projects and media on removable drives are handled with security-scoped bookmarks; unplugged = "offline" state, never data loss. Autosave pauses (with a warning) if the project's own drive disappears, and resumes when it's back.
- **Linked library folder (LIB-003):** watched with FSEvents; new files appear in the library automatically.

---

## 11. Build plan

### M0: validation spike (about 1–2 weeks; also "learn Swift")
A throwaway app: open a 30-minute recording → AVPlayer preview with a custom Metal compositor → a draggable title overlay → live Vision background blur → a 111% zoom → `S` to split → export to 1080p via AVAssetWriter.
**Test with both a 1080p and a 4K recording**, and with the 4K one both direct and through a generated 1080p ProRes Proxy.
**Measure:** scrubbing smoothness and random-seek latency, CPU/GPU load with blur on, memory, proxy generation time, export time from 4K. **Go/no-go:** smooth scrubbing with blur on (with proxies if needed), and 1080p export from 4K at least 2× real time. The result decides the default proxy setting (§6.2). _(Full brief: `claude/video-editor-m0-spike-brief.md`.)_

### V1 milestones (reordered 2026-11-24: AI API straight after core editing; recording added to V1)
| # | Milestone | Requirements |
|---|---|---|
| M1 | **Core model + operations + persistence**: Project/Video/Segment/Layer/Anchor, normalised coordinates, stacking order, `Editor`, snapshot undo, audit log, resolver, choosable project/library locations, reference-in-place media + relink. **Recording-ready model** (`RecordingSession`, `.recorded` location, `pip`, `audioMode`, `speechLock` + resolver support for speech-locked items). Lots of unit tests | NFR-006, PROJ-001–005, AI-009 |
| M2 | **Import + analysis**: whisper.cpp transcription (EN/CS), vocabulary, proxy generation for >1080p sources, fingerprints, waveforms, thumbnails, boundary refinement | TXT-001, TXT-005, TXT-010, EXP-003 |
| M3 | **Transcript editor + timeline + preview**: word-token transcript, cut by text, correct, find & replace, gaps, split/trim, synced selection, proxy/original preview switching | TXT-002–004, TXT-006–007, TXT-009, EDIT-001–006, UI-001–002 |
| **M4** | **AI early: agent API + MCP + command bar**: local REST server, MCP server, assistant service with own API keys, Cmd+K at the cursor, cost display. From here on, Claude can edit through MCP, and every new operation in later milestones shows up automatically. | AI-002/003/007/009/010/011, QUICK-008, FLOW-003, NFR-001/004/007 |
| M5 | **Overlays & text**: images, paste, titles, saved styles, captions on selections, animated text templates, crossfade, multi-item copy/paste, layer stacking (Shift+[ / Shift+]), combos + palette, selection popup, right-click zoom | OVL-001/003–005/012/013, CAP-001–004, CAP-008, QUICK-001–007/009/010, FLOW-001, FX-004, LIB-001/003/004/007–009 |
| M6 | **Look, effects, audio, export**: colour, background blur (precomputed masks), chroma key, Studio Sound, compressor, leveller, loudness meter + YouTube target, 1080p export from originals + SRT/VTT + description pack, Collect Media / Archive Project | FX-001–003, AUD-001–006, EXP-001, EXP-003, CAP-006, PROJ-005 |
| **M7** | **Recording** _(V1, decided 2026-11-24)_: `Capture` module (camera + mic via AVCaptureSession, screen via ScreenCaptureKit, synced per-track writers, crash-safe fragments), recorder panel + floating controls + global shortcut, the three modes, Insert into scene / Add as layer, switch placement, PiP layout, Takes list, permissions flow, and **screen share over playback with speech lock**. Built after M5/M6 so layers, layer audio modes and export already exist. | REC-001–010 |

Basic relinking ships in M1 because reference-in-place needs it from day one. The full Collect/Archive flow ships with export in M6, when finished projects first need archiving.

**Why M7 last in V1:** recording depends on layers (M5) and layer audio modes (M6). The data model supports it from M1, so nothing needs reworking when it arrives. If screen shares over a scene are urgent in practice, an **early slice** of M7 (Screen only + Add as layer + over playback) could be pulled forward to just after M5, since that flow needs no camera or PiP work.

### V2 and Later
| # | Milestone | Requirements |
|---|---|---|
| M8+ | Markers, formulas + learning, audit-log suggestions, Shorts (reframe with face tracking, which benefits from 4K sources; linked projects already supported by the model), image search + credits, translated subtitles | V2 items in the requirements doc |
| Later | B-roll, an agent endpoint, headless agents | Later items |

---

## 12. Risks and mitigations
| Risk | Mitigation |
|---|---|
| Whisper word timestamps imprecise (esp. Czech) | Boundary refinement with voice activity detection (§5.3); manual gap editing; test early on real Czech videos |
| Real-time background blur too heavy | Precompute masks in background (§6.4); live `.fast` mode as fallback |
| 4K sources make scrubbing or effects sluggish | 1080p ProRes proxies for preview (§6.2); preview renders at viewer size; measured in M0 |
| Proxy disk usage (≈18–20 GB/hour) | HEVC proxy option; cache size shown; "Clear proxies"; auto-clear after export; Archive Project |
| Preview softer than export on zoomed 4K shots | Expected and harmless (export uses originals); HQ toggle to check |
| Referenced media moved or drive unplugged | Bookmarks + fingerprints; "offline" state instead of errors; bulk Relink by folder; edit from proxies meanwhile |
| Archiving deletes something needed | Collect first, verify the copy (sizes + hashes), then optionally delete with an explicit summary and confirmation |
| Recorded tracks drift out of sync | Shared host clock + per-track start offsets (§6.7); test with 30-minute recordings; if drift appears over long takes, resample the audio to the video clock on finish |
| **Screen share recorded over playback ends up slightly off the speech** | Capture drives playback itself and logs the player's timebase against capture timestamps (§6.7); test with deliberate cuts in the scene; a small manual nudge (± frames) in the inspector as a fallback |
| **Playback audio leaking into the mic** in over-playback mode | Mic off by default in that mode; headphone hint when it's switched on |
| **Speech-locked layer edge cases** (cutting, restoring, reordering scenes under it) | Defined mapping rules (§3.8) and unit tests in M1, before any capture code exists |
| Recording load (4K camera + Retina screen + encoding) causes dropped frames | Hardware HEVC encoders; option to record the screen at 30 fps or scaled; dropped-frame counter in the recorder; test in M7 |
| Losing a take (crash, full disk, accidental undo) | Fragmented writing, disk-space checks, takes never auto-deleted (§6.7, §10) |
| macOS permissions (camera, mic, screen) block recording | Check up front with a clear explanation of what to enable; screen-recording permission can need an app restart, which the recorder says |
| Custom AVFoundation compositor complexity | It's the core of the M0 spike, so the hardest part is proven first |
| SwiftUI too slow for timeline/transcript | Custom AppKit views for those two (§8.2) from the start |
| Learning Swift while building something complex | M0 is deliberately small; `EditorCore` is plain Swift logic (the easiest place to learn); Claude helps through MCP from M4 |
| LLM produces invalid operations | Strict validation in `apply`; whole transaction rejected with a readable error; the LLM can retry |
| Anchor edge cases (anchored word deleted) | Defined fallback rules (§3.3) plus unit tests for every case |

---

## 13. Decisions
**Confirmed decisions (2026-11-24):**
1. **Locations:** projects default to `~/Movies/VideoEditor/`, changeable in Settings; the library location is changeable too (§3.1).
2. **Media:** reference in place by default; **Collect Media** and **Archive Project** to move a self-contained project to an external drive and free up space (§3.6).
3. **Shortcuts:** keep Descript's **Shift+[ / Shift+]** to send a layer backward / bring it forward (§3.2, §8.3).
4. **AI early:** the MCP API and command bar move to **M4**, right after the core editing milestones (§11).
5. **Recording is needed, in V1** (M7): Camera, Screen & Camera, and Screen only, with **Insert into scene** or **Add as layer** (§6.7).
6. **Layer audio default: keep the scene's audio.** The most common case is a **screen share recorded over an existing scene while hearing it play**, so the scene audio stays and the screen is visual only. Replace and mix are options (§3.8, §6.5, §6.7).
7. **Screen & Camera:** separate tracks, default layout screen full frame + camera bubble bottom-right (§3.5).
8. **Audio input: mic only** for now; no system audio (§6.7).

**Still open:**
9. **Proxy format:** ProRes Proxy (snappiest editing, about 18–20 GB/hour) or HEVC (much smaller, slightly slower seeking)? Proposed: **ProRes Proxy**, revisit after the M0 spike measurements.

---

## Change log
- 2026-11-24 — v1 draft.
- 2026-11-24 — v1.1: 4K and mixed-resolution sources (EXP-003). Added normalised coordinates, `SourceMedia.proxy`/`pixelSize`, `Segment.fit`, preview/export media modes, §6.2 resolution strategy, §6.3 export quality, a proxy analysis job, the HQ toggle, disk-space handling, 4K in the M0 spike, new risks, and the proxy format decision.
- 2026-11-24 — v1.2: owner decisions applied. Choosable project and library locations; `MediaLocation` with reference-in-place, Collect Media, Archive Project and Relink (§3.6), external-drive handling; layer stacking order with Shift+[ / Shift+] (`moveLayer` op, timeline rows mirror the order); milestones reordered so the agent API + MCP + command bar are M4; design principle 7; new risks. Proxy format still open.
- 2026-11-24 — v1.3: Recording (REC). Design principle 8; new `Capture` module; `recordings/` folder and `.recorded` media location; `RecordingSession` (§3.7); `Segment.pip` and `Item.audioMode`; operations `insertRecording`, `switchRecordingPlacement` and `setPiPLayout`; new §6.7; compositor and audio-chain updates; recorder UI, shortcuts and Takes list; API note; M7 recording milestone; new risks; decisions 5–9.
- 2026-11-24 — v1.4: recording decisions. **Recording moved into V1 (M7)**, with an optional early slice for screen shares. **Screen only** mode. Layer audio default **keep scene** (`.keepScene` / `.replace` / `.mix`). New **§3.8 speech-locked layers** (`PlaybackSync`, `SyncSpan`, `SpeechLock`) so a screen share recorded over playback follows later cuts. `setSpeechLock` operation. New **record-over-playback flow** in §6.7 (playback + capture start together, sync map, auto-stop at end of selection, mic off by default, pause pauses both). Mic only, no system audio. "Record screen over this" in the selection popup; Cmd+Shift+R with a selection; inspector speech-lock toggle; timeline link icon. M1 now includes speech-lock resolver support. New risks. Decisions 5–8 confirmed; only the proxy format remains open.
