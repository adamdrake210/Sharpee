# Notes

Running log of surprises and decisions made while building. Newest at the bottom.

## 2026-11-26: repo set-up, EditorCore, main-window shell

- **New repo** (this repo). The spike code stays in a separate, unpublished folder, for
  reference only. Docs moved into `docs/` (spike docs in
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
- **Amethyst** (tiling window manager on the author's Mac) resizes every new window, so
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

## 2026-11-26: transcription language fix, drag selection

- **whisper translated half of an all-Czech test video into English.** Its language detection
  said "English" for 15 of 23 chunks (p 0.38–0.85), probably because of the accent, and whisper
  *writes* in whatever language it's set to. Comparing decodes: told "Czech", Czech chunks score
  far higher than told "English" (avg log-prob −0.15…−0.31 vs −0.45…−0.75), and English speech
  still comes out in English (whole 5-min studna video checked), with better Czech words inside
  it ("studnu", "studnami"). So **whisper always runs with `-l cs`**, and each sentence is
  tagged CS/EN from its text by `NLLanguageRecognizer` (limited to Czech + English; unsure
  sentences keep the previous one's tag).
- Result on the 9½-min Czech video: 791 words, all Czech, tagged CS.
- Not yet tried: an English video by another speaker with `-l cs` (might get translated into
  Czech). If that happens, decode suspicious chunks both ways and keep the higher-scoring one.
- **Edit Video ▸ Transcribe Again** re-runs every recording. Items anchored to words move to
  the new word at the same time, and word corrections carry over when the new transcript heard
  the same word there (`Project.setTranscript`).
- **whisper's `-tr` translates to English** locally. Worth a look for translated subtitles
  (CAP-005), though the requirements plan an LLM (CAP-007), which should translate better.
- **Drag selection** stored the selection on every mouse event, so preview, inspector and
  timeline updated dozens of times a second, and the transcript repainted a turn later. Now
  only real changes are stored and the transcript repaints in the same event.
- Test script `~/tmp/vea-media.sh` now saves and restores the app's settings (it used to wipe
  the last-project and pane sizes).

## 2026-11-26/27: word timing, pause tools, timeline media

- **whisper's word times stretch over pauses** (gaps came out as exactly 0 or 1.00 s). Now:
  `-dtw large.v3.turbo -nfa -ojf` gives a DTW onset per token (~20% slower), and
  `WordTiming.refine` matches word edges to quiet stretches in the audio (threshold from the
  recording's noise floor and speech level; quiet < 0.2 s is part of speech; 0.05 s pad).
- **Pause tools only remove audio-quiet time** (`Transcript.pauses`), never anything audible,
  whatever the words say (EDIT-005). On the 9½-min Czech video, "> 1 s → 0.4 s" removed 43
  pauses (46 s); all removed audio ≥ 10 dB below speech. Gaps with untranscribed sounds
  ("ehm", mumbling, wind) only lose their quiet parts. Lengths are "as heard" between words,
  matching the pills.
- Existing projects need **Transcribe Again** for the new timing and pause data.
- **Timeline:** real thumbnails (`AVAssetImageGenerator`, on demand, memory cache) and the
  real waveform (10 ms loudness, cached in `cache/waveforms/`).
- **Feedback on the timeline:** taller audio row; pause
  durations ("1.0s") drawn on the timeline gaps; snippets of the spoken words on the timeline
  so you can see what's said where. Also wanted: selecting and deleting stretches that aren't
  speech (no words to select in the transcript).
- macOS briefly blocked access to ~/Documents mid-session ("Operation not permitted");
  restored.

## 2026-11-27: timeline editing pass

- **Scene row is taller** than the mockup (104 pt laptop / 144 pt external) with a words strip
  and a bigger waveform, as asked. Pause lengths are drawn on the hatched
  gaps; words are skipped where they'd collide (zoom in to see them all).
- **New selection `.range`** (timeline seconds). Scene row: click = seek, drag = range,
  double-click = the clip's range. Ruler/empty rows scrub. Delete → `deleteRange`, which cuts
  anything (also untranscribed sounds). Cutting silence leaves no cut marker (no words), only
  undo brings it back.
- **Trim:** drag a segment edge (5 pt grab zone, resize cursor). Preview shades what goes
  (orange) or comes back (blue); applied on mouse-up as `trimSegment` (one undo step).
- Interaction was built and compiles; only the drawing was checked by screenshot (driving the
  mouse would move the author's pointer).

## 2026-11-27: export

- **Ported the spike exporter:** composition + `VideoCompositor` → `AVAssetReaderVideoCompositionOutput`
  → `AVAssetWriter` (H.264/HEVC, 1080p, first recording's fps, ~18 Mbps at 30 fps scaled by fps,
  Rec.709 tags, AAC 192 kbps). `.mp4` or `.mov` by extension. Cancel deletes the partial file.
- **Subtitles:** `Subtitles.cues` groups kept words into cues (break at sentence ends, pauses
  ≥ 0.6 s, 84 characters or 6 s), corrected text, timeline times; SRT with two-line split.
- **Tested** on the 9½-min 4K HLG Czech video with a 2 s cut: ~80 s (~7× real time, with
  transcription running alongside), 1.28 GB, 1920×1080, 24/1 fps, bt709, video 564.667 s /
  audio 564.653 s (= 566.655 − 2). Audio after the cut matches the source at 0.0 ms offset
  (cross-correlation). Picture correct (HLG tone-mapped).
- `CompositionBuilder`/`LoadedSource` became `nonisolated` so export runs off the main thread.
- Not yet: titles/captions/layers in the compositor (the panel warns), export presets, chapter
  timestamps, description pack.

## 2026-11-27: captions and translated subtitles

- A captions item covers a stretch of speech (anchored to its first and last word) and stores
  only the style, position and translations. The text is rebuilt from the kept words, so cuts
  and corrections flow through. Cues reuse the subtitle grouping (sentence ends, pauses,
  length, 6 s).
- Translations are keyed by the sentence as heard. Editing a sentence (a cut inside it, a
  correction) makes only that sentence untranslated; it shows as spoken until translated
  again. A long translation is split over the sentence's spoken cues by character count.
- One Core Text renderer (`CaptionRenderer`) draws the captions for both the preview (a
  SwiftUI image at the preview's pixel size) and the export (composited by `VideoCompositor`).
  Sizes scale with canvas height, so they match.
- Translation calls the Messages API directly with URLSession (no Swift SDK): structured JSON
  output, `fallbacks: "default"` for refusals, retries on 429/5xx, cost from `usage`. Not yet
  run against the real API (no key on the dev machine).
- Tested on a 60 s clip of a test video in Czech: clean and Bold pop word-by-word captions in the
  preview and in the exported file.

## Scenes and crossfades (2026-11-27)
- A crossfade needs two pictures at once, so a second composition video track carries the
  incoming scene, starting early. First try switched the second track from incoming to
  outgoing at the cut: the frame exactly at the cut came from the wrong clip (an edit
  boundary inside the fade), so the fade jumped for one frame. Fix: no clip change inside a
  fade on either track. The main track runs the outgoing scene on past the cut; the second
  track holds only the incoming scene. Audio still cuts at the cut.
- Scene starts are stored on the segment (`startsScene`), not inferred from "two pieces play
  straight on", because cutting the first words of a scene would otherwise silently drop the
  scene. Schema version 2 migrates old straight-on splits into scenes.
- SwiftUI has its own `Transition` type: write `EditorCore.Transition` in SwiftUI files.

## Media library and layer media (2026-11-27)
- Like-and-subscribe overlays are green-screen H.264 (no alpha), so FX-003 keying came
  with the library. A 64³ `CIColorCubeWithColorSpace` keyed on hue ± range, with saturation and
  brightness gates and spill suppression, gives a clean edge on such an overlay. Auto-on when all
  four corners of a frame are clearly green.
- Each layer video gets a stretch of a composition track; overlapping ones get separate tracks
  ("lanes"). Instructions list the lane tracks they overlap in `requiredSourceTrackIDs`, or the
  compositor isn't handed their frames.
- Whisper invents "Titulky vytvořil" on a music-only intro, so library files are never
  transcribed and show as a named divider in the transcript.
- SwiftUI `.draggable(URL)` isn't guaranteed to put `public.file-url` on the pasteboard for an
  AppKit drop target; `.onDrag { NSItemProvider(object: url as NSURL) }` does.
- Titles used to be SwiftUI views in the preview only, so the export couldn't match them.
  They're now drawn by `TitleRenderer` (Core Text into a cached image), shown as an image in
  the preview and drawn into frames by the compositor via `CaptionOverlays`, like captions.
- Scene volume uses an `AVMutableAudioMix` on the main audio track, set on both the player
  item and the export's audio reader. Gotcha: `setVolume(_:at:)` is *not* a step: AVFoundation
  ramps linearly from one point to the next, so a muted scene faded back up to the next
  scene's level. Each piece gets `setVolumeRamp(from: v, to: v, timeRange: piece)` instead. AVAudioMix
  volumes stop at 1.0, so boosting needs an audio tap later.
- Ken Burns runs over the scene's timeline range, not the piece's, so a cut inside a scene
  doesn't restart the movement. It positions the picture by "focus" (0 = left/top edge,
  1 = right/bottom) over all the picture beyond the frame, so a tall photo can pan at 100%.
- Volumes for part of a clip split the spine into pieces with their own `volume` (not new
  scenes), and `Spine.mergeContinuations` joins pieces again when they carry straight on
  with the same settings. `VolumeTrack` writes the levels as flat ramps with 15 ms changes;
  its stretches must be added in time order (layer items are sorted per track first).
- Vocabulary: whisper-cli `--prompt` only conditions the first 30 s window of each input;
  `--carry-initial-prompt` keeps it for every window. On the test clip the hint caused no
  inserted prompt words. The prompt is capped at ~600 characters (whisper reads about half
  its text context, ~220 tokens, of prompt).
- Louder than 100%: `GainSchedule` attaches an `MTAudioProcessingTap` to the track's audio
  mix parameters (works for AVPlayerItem and AVAssetReaderAudioMixOutput alike). The tap's
  `timeRange` is composition time, so the boost schedule uses timeline seconds directly.
  Gain glides across each ~20 ms block; a tanh soft limit above 0.8 keeps peaks under 0 dBFS
  (a 200% test stretch peaked at −0.3 dB).

## Voice Clean-up (AUD-002/003)

- Apple ships its Voice Isolation model as an Audio Unit: `kAudioUnitSubType_AUSoundIsolation`
  (parameter 0 = wet/dry %, 1 = sound to isolate). It works in `AVAudioEngine` offline manual
  rendering: about 0.7 s per minute of mono 48 kHz on this Mac. Quietest moments of the test
  take went from −52 dB to below −100 dB at 100%.
- **It delays the sound by ~54 ms but reports `latency` 0.** The compressor (~5 ms) and peak
  limiter (~2 ms) add more. The renderer measures the total delay itself (cross-correlation
  of 8 s of the loudest speech, coarse at 12 kHz then sample-exact) and cuts it off the start.
  Export vs original: 63.6 ms off before, 0.00 ms after.
- 90% strength leaves 10% of the original: pause noise −68 dB instead of −94 dB. The
  compressor's +8 dB makeup lifts pauses to −60 dB; a 2:1 expander below −50 dB brings them to
  −74 dB without changing speech level.
- An `AVAssetTrack` whose `AVURLAsset` has been released can't be inserted into a composition
  ("The operation could not be completed"): keep the asset (we keep the `LoadedSource`).
- `insertTimeRange` fails if the range runs past the end of the *asset*. The recording's own
  sound is shorter than its picture but fine (asset duration = picture); the cleaned copy is
  padded with silence to the recording's full duration.
- `AVAudioFile.read` can return a few hundred frames fewer than asked for.
- Copies are Apple Lossless `.caf` (no encoder delay, unlike AAC), ~2 MB per minute mono.

## Loudness (AUD-006)

- `LoudnessAnalyzer` (EditorCore) is BS.1770 at 48 kHz: K-weighting biquads, 400 ms blocks
  every 100 ms, −70 LUFS absolute and −10 LU relative gates. EBU Tech 3341 test 1 (stereo
  1 kHz at −23 dBFS) reads −23.0. On the test take it agrees with ffmpeg's `ebur128` (−22.5).
- Export is two-pass: read only the audio mix (fast), then apply gain while exporting. Peaks
  per 10 ms are known from pass 1, so the limiter's gain is already down when a peak arrives:
  no lookahead delay, sync stays at 0.00 ms. Gain slides linearly between 10 ms boundaries,
  each boundary under both neighbouring blocks' needs, which guarantees no sample over.
- The limiter's dips make the result quieter than planned (a test with a click every second
  ended at −15.4 instead of −14). The gain is corrected by predicting the post-limiter loudness
  from the block energies and iterating.
- An `MTAudioProcessingTap` can't serve two readers: the meter measures a separately built
  copy of the composition, not the player's.

- **Camera frame rates aren't exactly 30 (REC-007).** The DJI Osmo Pocket 4P (as a USB webcam)
  reports every format as "30.00003…30.00003 fps", so asking for a range containing exactly 30
  matched nothing and the camera stayed on its first format, 1080×1920 portrait (a thin picture
  in the middle of the preview). `FormatChoice` now allows ±0.01 fps and sets the camera's own
  frame time (asking for exactly 1/30 s on such a camera throws).

## Layer order (QUICK-010, 2026-12-08)

- **Text was always on top.** The compositor drew every image and video layer, then all the
  titles and captions; the preview drew text as SwiftUI views over the player. So moving a
  layer only mattered between pictures. Now each overlay and each text item carries its
  layer's index (`depth`), and the compositor draws layer by layer from the back.
- **Preview:** text stays a view (live drags and restyling) unless a picture on a layer in
  front of it shows at the same time (`ResolvedVideo.textUnderPictures`, cached per edit).
  That text is drawn by the compositor in the preview too, and its view is kept at 0.001
  opacity: SwiftUI doesn't hit-test fully transparent views, and it still has to take clicks
  and drags. While it's dragged or restyled the view shows the change on top until it's saved,
  like a moved image's ghost.
- **Steps skip sound layers:** ⌘] past a music layer changed nothing on screen.
- **Shortcuts:** ⌘] / ⌘[, replacing ⇧] / ⇧[; ⇧⌘] / ⇧⌘[ stay front/back.
- Checked live with `-testTitles`, `-testPasteImage`, `-testFullScreen YES` and `-testStack back`:
  preview and export both show the image over the title, and the title over the image after
  Move Back.

## Colour (FX-002, 2026-12-08)

- **Per scene**, like blur and zoom (`Segment.color`, every piece of the scene carries it), with
  "Use for All Its Scenes" for the rest of the same recording: one take is usually lit the same.
- **Order in the compositor:** after framing (per-pixel work at the frame's size, not 4K).
  White balance (channel gains, keeping Rec.709 luminance) and exposure work on Core Image's
  linear working space; contrast and saturation on gamma-encoded values
  (`CILinearToSRGBToneCurve` → `CIColorControls` → back), because `CIColorControls`' contrast
  pivots at 0.5 and in linear light that's a bright grey, so more contrast darkened everything.
- **Neutralise** averages five small frames across the scene (`AVAssetImageGenerator` at 256 px,
  `CIAreaAverage`, read back as floats in linear sRGB). Bringing every scene's average to 18% grey
  made a bright window-lit shot look underexposed (−0.74 stops), so exposure now only changes
  footage outside a normal range (0.10–0.32 linear), and the grey-world white balance goes 70% of
  the way (trees through a window pulled it too far towards magenta/blue).
- Only scenes for now, not videos on layers (B-roll, screen shares).

## Selection popup (QUICK-009, 2026-12-08)

- **Not designed in the handoff** (§10), so built from the brief (§5.2, §8.3): a small bar above
  the selection with Title, Captions, Zoom, Record, Combos ▾ and Ask AI. It's an `NSHostingView`
  inside the transcript view, not an `NSPopover` or a panel: it scrolls with the words and never
  takes keyboard focus, so T, C, Z, ; and ⌘K still work while it shows (each button's tooltip
  names its key). Shown only after a mouse selection (drag or shift-click); hidden on the next
  click, any key, an action, or a selection change from elsewhere.
- **Zoom on words** (QUICK-003): `setRangeZoom` splits pieces at the words' edges like
  `setRangeVolume` (one generic `Spine.set(_:to:over:)` now), so no scene gap appears. The zoom
  eases in from `ResolvedVideo.zoomStart`: the start of the run of same-zoom pieces in the scene
  (so a cut inside a zoomed scene still doesn't re-zoom, but a zoom on words eases in at them).
- **Float edge found on the way:** a pause of exactly 0.5 s (the pill minimum) came out as
  0.4999999 s after a piece split re-added the times, and its pill vanished. `Script.tokens`
  now compares with a 1e-6 tolerance.
- Checked live by posting mouse events (CGEvent) to drag across words and click Zoom.


## Caption styles and text animations in the library (LIB-009, 2026-12-09)

- **A text animation template is just a named In/Out pair** (`TextAnimationTemplate`), not the
  keyframe templates the requirements sketch for CAP-008's per-word "Animate text": that
  feature doesn't exist yet, and titles already have nine In/Out movements. When per-word
  animation comes, templates can grow keyframes; saved ones keep loading.
- A title copies the In/Out (like a title style), so deleting a template changes nothing made.
- **What clicking does:** a template goes on the selected titles *and* becomes the one new titles
  get (`lastTitleAnimation`, the same setting the inspector's pickers already updated). With
  nothing selected it only changes new titles. A caption style restyles the selected captions,
  or captions the selected words in that style.
- The sidebar redraws through `session.libraryVersion`: the caption inspector now bumps it on
  Save Style… and Make Default, or the star wouldn't move.

## Save to Library (LIB-004, 2026-12-09)

- **Rendered, not copied:** a stretch of the edit can span cuts, zooms, titles and music (an
  intro made once is the main use), so it goes through the exporter with `Exporter.timeRange`
  (`AVAssetReader.timeRange` + `startSession(atSourceTime:)` at the stretch's start, so the file
  starts at 0; checked: 8.0 s in, 8.0 s out, video and audio both from 0). No loudness pass.
- Written to a temporary folder first and copied in with `MediaLibrary.add`: the library folder
  is watched, and would otherwise list a half-written file.
- `exportBlocker` is now "an export is running" + `renderBlocker` (everything else), so a clip
  can be saved while a full export runs.
- Live-testing gotcha: synthetic clicks (CGEvent) land on whatever window is on top at that
  point, which can be the author's own Sharpee or Chrome on the same display. Check with the
  window list (front to back) before clicking, or test the logic in a unit test instead.

## Takes list (2026-12-09)

- **The files are the list:** undo takes a take's source out of the project but leaves its files
  in `recordings/`, so the Takes section lists the folder (grouped by "Take N" + " screen" /
  " camera" / " voice" / " computer sound"), not `project.sources`.
- A camera take and a screen-only take are both "Take N.mov", so `placeTake` now notes each
  take's mode in `recordings/takes.json`; takes from before it count as camera takes.
- Putting a take back (or a file that's already a source, e.g. used in a Short) reuses the
  existing `SourceMedia` (`source(recordedAt:)`), so it isn't transcribed or cleaned up twice.

## Camera layouts (REC-006, 2026-12-09)

- **Layouts act on the camera item**, not on a scene "PiP" setting as the design doc sketched
  (`PiPPreset`, `Segment.pip`): the shipped model already puts the camera on a layer, locked
  to the take. A layout sets that item's transform, `shape` (`PictureShape`: a box aspect to
  crop to + a corner radius) and `hidesPicture` (Screen only: the track still plays sound).
- **Drawing:** `LayerOverlays.shaped` crops the picture to the box (centred) and multiplies
  it by a `CIRoundedRectangleGenerator` mask; checked at 4K (radius 1080 px is still a circle).
  The preview's handle box uses `Item.shownAspect`, so a circle's box is square.
- **No "Side by side" yet:** the screen is the scene and scenes always fill the frame; it
  would need a scene inset (or the screen on a layer).
- The standard layout matches the old hard-coded bubble exactly (bottom right, 30% wide, 3%
  margin) plus rounded corners, so existing tests and habits hold.

## Deselecting layer items
- A selected item's box stays on the preview even when the playhead is off it (so it can
  still be moved). That made a stale selection annoying, so there are more ways out: click
  the selected item again (preview or timeline; a drag still moves it), or click an empty
  lane or the ruler. `deselectItems()` only clears item/scene selections, not words or ranges.
  `tapItem` takes `adding:` so tests needn't fake modifier keys.

## Teleprompter (REC-011, 2026-12-09)
- **The script is a file, not project state:** `script.txt` in the package, like
  `recordings/takes.json`. It's a note for recording, not part of the edit, so it isn't an
  `Operation` and undo doesn't touch it (set_script returns the previous script instead).
- **Voice following:** `SFSpeechRecognizer` fed the microphone samples the camera capture
  already has (`CameraCapture.onAudio`), on-device where the language allows, the script's
  longer words as `contextualStrings`. Recognition restarts every 50 s (and after a final
  result); a cancelled stretch still calls back afterwards, so each stretch has an id and
  stale ones are ignored (otherwise it restarted on every sample).
- **Matching** (`ScriptFollower`, EditorCore): the last 6 words heard against the script
  near the current place, allowing one missed or extra word at a time. Moving back, or more
  than 12 words ahead, needs 3 matching words; a lone word only moves to the very next word,
  so a stray "the" never jumps. The same words heard again are ignored, so a manual nudge sticks.
- **Never captured:** the panel's `sharingType = .none` keeps it out of ScreenCaptureKit
  entirely (Sharpee's own display capture already excluded the app; this covers other apps
  too). It also blocks `screencapture -l`, hence the DEBUG `-testTeleprompterVisible YES`.
- The window is an `NSPanel` (non-activating, floating), so hiding the editor while recording
  the screen leaves it up (`hideEditor` skips panels).

## Camera format reset by the session (2026-12-09)
- Setting `activeFormat` wasn't enough: `AVCaptureSession` (preset High) put the Osmo Pocket 4P
  back on its default 1080×1920 portrait when it started, whether the format was set before
  or after adding the input, or after `commitConfiguration`. What holds (checked on the real
  camera, frames arrive at 3840×2160): set it with the camera in the session and keep
  `lockForConfiguration` until after `startRunning` (Apple's documented way). The earlier
  30.00003 fps fix was needed too, but on its own changed nothing visible.
- `CameraFormatTests.theChosenFormatSurvivesStarting` checks this with whatever external
  camera is plugged in (skipped without one); it fails on the old code with the Osmo.

## Camera cards and missing files (2026-12-09)
- A clip was imported straight off the Osmo Pocket (mounted as `/Volumes/Pocket4P`), then
  plugged the Osmo in as a webcam: the card vanished and the scene went black and silent.
  Files on a card are now copied into `media/` (`MediaFiles.isOnCard`: `volumeIsRemovable`,
  or a `DCIM` folder under `/Volumes/`; an external SSD isn't removable, so it stays referenced).
- The copy is chunked (8 MB) to a `.partial` file, then renamed, so a card pulled mid-copy never
  leaves a half file under the real name; a same-name, same-size copy is reused.
- `PlaybackEngine` cached opened files by source id only, so a source whose file moved kept
  playing the old file; it now remembers each one's `MediaLocation` and reopens on a change.
  A mounted drive calls `playback.update`, so missing files come back without an edit.
- The take that "disappeared" was recorded As a layer with "Keep the scene's sound" (both
  remembered from before): a small bubble with the voice muted, over the missing clip. The
  recorder now shows that choice under the picture and on the Record button, and warns in orange.

## Osmo + RØDE out of sync (2026-12-09)
- Not a timing bug in the writer: picture and sound are both stamped on the host clock, but a
  USB camera's frames are stamped when they reach the Mac, after the camera's own processing
  (the Osmo stabilises and scales 4K), while a USB microphone's sound arrives almost at once.
  The recorder corrects this per camera with the clap check (`pictureDelays`), but none had
  ever been measured for the Osmo, so its delay was 0.
- Estimating the lag from speech (mouth motion vs loudness) on the real takes was unreliable
  (−100 ms vs +580 ms, weak correlation), so the clap check stays the measurement.
- The recorder now warns in orange whenever the camera hasn't been checked and the microphone
  is a different device (`Recorder.needsSyncCheck`, `sameDevice` by name: an iPhone's camera
  and microphone count as one device), and says what delay is applied once it has.

## Crash opening the recorder: two camera starts at once (2026-12-09)
- `AVCaptureSession.startRunning` ran on the capture queue while a second `start` (the recorder
  sheet can open, or restart the preview, twice in quick succession) removed and re-added the
  session's inputs on the main thread: "Collection was mutated while being enumerated" inside
  `_setRunning:`. The same overlap could reset the Osmo to its 1080×1920 default (the small
  picture that came right after switching camera and back).
- `CameraCapture.start` is now `async` and does all its work on its own serial queue, so starts
  never overlap; a start with the same devices on a running session does nothing.
- Couldn't make it happen on demand (timing): `twoStartsAtOnceDontClash` passes on the old code
  too, but guards the format with the Osmo plugged in. `-testOpenRecorder camera` opens the
  recorder for live checks.
- `AVCaptureSession.Preset.inputPriority` is iOS only; on the Mac, holding the camera's lock
  until the session runs is what keeps the chosen format.

## The same crash again, from the preview (2026-12-14)
- A recording session on 12-13 crashed several times, mostly when reopening the recorder
  after a take to record onto the end. Crash report: the same exception in `startRunning` on
  the capture queue, while the main thread was in `AVCaptureVideoPreviewLayer(session:)`
  (`CameraPreview.makeNSView`), which adds the layer to the session and commits a configuration.
- Why after a take: closing a take drops `recorder.capture`; reopening makes a new one and
  publishes it before starting it, so SwiftUI builds the preview exactly while it starts.
- Fix: `CameraCapture` makes its `previewLayer` in `init`, together with the session, before
  anything can start it; `CameraPreview` only hosts that layer and never touches the session.
- Only one `.ips` report was on disk for several crashes. `showingThePreviewWhileStartingDoesntClash`
  runs with any camera (the built-in one is enough), but it's a race, so a pass isn't proof.

## Renaming takes (2026-12-09)
- A take is its files ("Take 3 camera.mov"): the file name is how the Takes list groups them,
  how a source finds its file (`.recorded(relativePath:)`), and how new takes are numbered. So a
  rename doesn't touch the files: the name goes in `recordings/take-names.json` ({"Take 3":
  "Intro"}) and the take's sources get `renameSource` ("Intro camera"), one undo step.
- Undo puts the sources' names back but not the name in the list (it's a file outside the
  project). Placing a renamed take again names its sources from the file, so they match.

## Ken Burns on layer items (2026-12-09)
- Scenes had it; images on the Images layer didn't. `Item.kenBurns` (optional, so old projects
  open), set through `updateItem` like the item's other looks, so no new operation.
- Drawn in `LayerOverlays.kenBurns`: crops a window of the picture's own shape (1/zoom of it)
  and the item is then scaled into its box as usual, so the box never moves. Progress runs
  over the overlay's time (the item's span). Core Image rounds a crop outwards to whole pixels.
- Fixed the next day: that crop made the picture shake (and sometimes left a thin border): Core
  Image rounds a crop out to whole pixels, so the window's size jumped a pixel from frame to
  frame. Now the picture is zoomed and moved with a transform (fractions of a pixel) and
  cropped to its own fixed extent, edges clamped first so nothing see-through blends in.

## Editing templates: a skill applied to a whole video (2026-12-10)
- A template is a skill (Markdown in the Skills folder) written as ordered steps. **Edit Whole
  Video with AI** runs the ⌘K assistant on it with effort "medium" and up to 60 rounds (25 is
  enough for a command, not for ~35 cuts + captions + B-roll + hook). It always duplicates the
  video first, so the original version stays as it is.
- Step order matters and the skill says so: tidy (cuts, pauses) first, re-read the transcript
  (times change), captions and B-roll next (they anchor to words, so they move with later
  inserts), then the hook at 0 and the intro after it.
- Trial on a test project (8:14, mostly English): 34 tool calls in about 5 minutes,
  $0.43. Claude rejected two B-roll clips by their tags (a bird, a coffee machine) and tried
  again. Those downloads stay in `media/` after delete_items (about 10 MB each): unused files
  aren't cleaned up yet.
- First verdict: too clipped, especially near the end; in a monologue the "um"s are
  fine. The skill now keeps fillers, cuts only false starts and repeats (about 10 at most),
  leaves the last third alone and only shortens pauses over 1.2 s (to 0.6).
- Undoing one AI cut: right-click the orange cut line on the timeline ▸ Restore "…" (the
  transcript already had this on hover). `TimelineData.cutMarker(near:)` finds the cut within
  6 pt of the click.
- `add_broll` picks the clip itself (`BrollSearch.pick`: most relevant in the frame's shape
  that's long enough) because the AI can't see the clips; it gets the tags back to judge them.
- Live-test gotcha: after `switchVideo`, a seek straight away is lost (the player is rebuilt);
  `-testSeek` waits 3 s after `-testVideo`.

## Czech subtitles for English videos (2026-12-11)
- The model, translator and inspector already took Czech as a target (`Language.cs`); only the
  menus and export were English-only. Added the menu items, and export now writes one
  `<name>.<lang>.srt` per language (`Subtitles.translatedFiles`). The translation prompt no
  longer says the speaker talks "mostly in Czech".
- Checked live on the trial copy of a test project: a ~17 s stretch translated for
  $0.006. A long sentence spread over several spoken cues is split into pieces too
  ("accent really is." → "přízvuk doopravdy je."), as for English.

## B-roll: Coverr, and Claude choosing by looking (2026-12-11)
- Pexels has paused new API keys, so the second source is Coverr (free key, 50 requests an
  hour). Its video addresses are signed and expire after about a day: use them straight away,
  never store them. Its terms ask for a "Videos by Coverr" link in the app (the B-roll sheet
  and Settings show one) and a `PATCH /videos/:id/stats/downloads` for each clip used. Its
  docs disagree on whether a key is self-serve (Profile ▸ API) or by emailing them; the pricing
  page lists API access from the $5/month Basic plan.
- Tested live with a real key (2026-12-12). The real API differs from the docs: `duration` is
  text ("24.858167"), so the first version failed on every answer, unnoticed because Pixabay's
  clips still filled the sheet (a source that fails is skipped quietly). The video addresses
  aren't signed: `cdn.coverr.co/videos/<slug>/1080p.mp4`, 1080p, no watermark. A HEAD request
  to them is redirected to the home page, but a GET serves the file. Premium clips are left out
  of a free key's search by Coverr itself.
- Picking by tags alone chose a bird for a phone shot. Now add_broll sends Claude a still of
  up to 8 candidates (in the frame's shape, long enough), shrunk to 384 px with ImageIO (about
  200 tokens each), plus the words spoken over the stretch and 2 s either side. Claude answers
  with a number, or 0 for none. Only the chosen clip is downloaded, so rejected clips no longer
  pile up in `media/`. Tried on the trial copy: "person studying language book" got a woman
  studying in daylight, "people chatting cafe" a real café. About 5 s each.
- Tests: `StubServer` (a URLProtocol in BrollChooserTests) answers for Pixabay, Coverr, the
  stills and Claude, so add_broll is tested end to end up to the refusal.

## App icon (2026-12-12)

- The brand files live in `docs/Sharpee-Brand/` (master SVG, PNGs, a ready `.appiconset`). The
  app had no asset catalog, so `VideoEditor/Assets.xcassets` now holds a copy of
  `AppIcon.appiconset`, and the app target sets `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`
  (Debug and Release, not the test target). Xcode then writes `AppIcon.icns` + `Assets.car` and
  the `CFBundleIcon*` keys itself.
- macOS 26 takes the old-style PNG icon (rounded square on Apple's 824/1024 grid) without
  boxing it in grey, and adds its own glass shine to the white S. An Icon Composer `.icon`
  file would give control over that effect; not needed so far.
- If the Dock shows the old blank icon after a rebuild: `killall Dock`.

## Update Skill from My Changes (2026-12-12)
- Nothing is saved when an AI run ends. The AI's version is rebuilt from `log/operations.jsonl`:
  the AI's `addVideo` of the copy, then the run's later edits replayed on the current project
  (transcripts and sources only grow, so old edits still apply; a step that doesn't is skipped).
  So it works on copies made before this feature, e.g. an older test Short.
- Run ids weren't in the log: `applyAsRun` logged each call as a fresh transaction without one,
  and the first call's id was set only after `onApply` had fired. Fixed; older logs fall back to
  "the same AI's edits that follow straight on, no one else's in between, < 10 min apart".
- Undo isn't logged, so an AI step the AI undid itself (its `undo` tool) is still replayed. Rare;
  logging undos would fix it.
- Changes are compared by state, not by replaying the user's edits: words by kept/cut (grouped into
  runs, with 5 words of context and the place in the video), zooms per word, items by id. Items
  are compared by anchor, not time, so a restored cut doesn't make every later title look
  "moved". A deleted item plus the same kind added over the same stretch is one "replaced" line
  (captions remade in another style showed as two lines on the C1 Short).
- Not compared yet: colour, blur, transitions, scene volume, Ken Burns, markers.
- The skill comes from the copy's name ("… · skill"); a renamed copy (the C1 Short) falls back to
  the first skill, so check the picker.
- Live on a test Short: 7 changes, Claude's rewrite of "Shorts editing" made general rules
  (caption placement, check captions, title length) and left out the one-off title wording; $0.062.

## Speed changes and freeze frames (2026-12-12)
- `Segment.speed` (nil = 1) and `Segment.hold` (a freeze frame: `range` is one frame, shown for
  `hold` seconds, silent). Everything goes through `Segment.rate` (recording seconds per
  timeline second; for a hold, frame ÷ hold) and `Segment.length` (timeline seconds), and
  `PlacedSegment.timelineTime(forSource:)` / `sourceTime(forTimeline:)`. Every place that
  did `range.start + (t - timeline.start)` now uses those (cuts, split, range settings,
  Shorts, clips, pauses, timeline trim/waveform/filmstrip, face crop, blur masks).
- Composition: insert the recording's stretch, then `scaleTimeRange` it to its timeline
  length (audio and video). `audioTimePitchAlgorithm = .spectral` on the AVPlayerItem, the
  export's AVAssetReaderAudioMixOutput and the loudness check keeps the voice's pitch.
  Measured on an export: median voice pitch 110 Hz at 2× against 105–115 Hz at 1×.
- A freeze frame is a scaled one-frame insert (like "Fix sync"'s hold) with silence; a
  measured export had identical frames over the 3 s and RMS exactly 0.
- Compositor lookups into the recording (blur masks, face path) were "composition time +
  offset"; now "× sourceRate + offset".
- Freeze frames have no words (the resolver skips them), are never merged with neighbours
  (`sameLook` is false for holds) and never extended by Restore. Cutting part of one makes
  its hold shorter; cutting the middle leaves two holds of the same frame. A freeze on a
  freeze makes it longer. A speed change leaves holds alone.
- Speech-locked screen recordings (REC-010) play at 1×, so they only follow speech at normal
  speed; sped-up stretches of the scene drop them there.
- Not done: a custom speed (only the menu's choices; agents can give any 0.25–4), speed
  ramps, freeze in the transcript (it shows as part of the pause), a freeze-length control.


## Library moved to a drive: files found again by name (2026-12-14)
- After the library was copied to the Kingston SSD, projects and combos still pointed at
  `~/Movies/VideoEditor/Library`. Bookmarks don't help: they follow a file moved on the same
  volume, not a copy on another one. Projects and the `Combos` default were relinked by hand.
- The intro combo still failed in a new project: it had been inserted there before the combo was
  relinked, and `Fragment.pasteOperations` reuses the project's own copy of a source with the
  same id, old path and all. So fixing the combo alone never reaches projects that used it.
- Fix: `MediaFiles.url` falls back to `LibraryIndex.file(named:)`, a file of the same name
  anywhere in the library folder (case-insensitive; with duplicates, the one nearest the top).
  The project keeps its old path; it's found again each time it's opened. The index is listed
  once, again after the library watcher sees a change, or on a miss when it's over 3 s old
  (subfolders aren't watched).
- Only the library is searched, so a camera clip that moved elsewhere is still "missing".

## Lift quiet voices: a transcript-guided leveller (2026-12-14)
- A test project: ChatGPT on the phone speaker into the RØDE sat ~20 dB under the speaker
  (voice -20, phone -42, room -55…-65 dB). Even out (threshold -30, +8 dB) can't close that, and a
  compressor strong enough would squash the voice; selection volume tops out at +6 dB.
- `Leveller` (EditorCore) measures every transcribed word (80th percentile of 10 ms RMS readings),
  takes the median with up to two neighbours in the same stretch, finds the main voice (the level
  70% of speech time is under) and lifts words more than 6 dB below it, up to +24 dB. Pauses
  over 0.6 s and the main voice are untouched. `VoiceProcessor` applies the curve to the decoded
  sound before Sound Isolation / compressor; the Peak Limiter catches lifted peaks.
- Two bugs found on the real takes, both now tested:
  - `readings` counted a part-filled 10 ms reading at the end of each file read as a whole one;
    AVAudioFile reads return odd sizes, so readings drifted (3.4× too many on a 16 kHz file) and
    a lift landed ~1 s late at 101 s. The sum now carries across reads.
  - The neighbour median lifted a loud word among quiet ones ("…správný. Wow. Super.", the speaker at
    -19 dB among ChatGPT's -45) by 20 dB. Now whether to lift uses the louder of the word itself
    and its neighbourhood; how much uses the neighbourhood (so a quiet stretch lifts evenly).
- Measured on Takes 1–4: gap 18–22 dB → 0–3 dB lift only, 0–1 dB with Even out; room in pauses
  unchanged or quieter. Phrases where both talk at once end up in between (-19…-23 dB), as expected.
- The copy's cache key doesn't include the transcript: re-transcribing needs the switch off and on.

## Joining scenes across takes (2026-12-15)
- A change of recording always started a scene (`Video.startsScene`), so Join only worked on
  splits made with S, and only from the transition popover. The wish was to ⇧-click two scenes
  and join them, which in typical projects are usually different takes.
- New `Segment.joinsScene`: the piece carries on the previous scene despite the source change.
  Setting `startsScene = true` (a split) clears it (`didSet`), so every place that makes a
  boundary already undoes a join. `continuation()` clears it; freeze frames and replaceScene
  pass it on; `tidy` hands it to the next piece of the same take when a cut drops the piece.
- Joining takes doesn't copy settings across: each take keeps its own (copying would mute a
  take joined to a muted intro combo scene). A scene setting changed afterwards covers both.
- The timeline still draws one run per take (filmstrip and waveform come from `run.source`),
  but the joined ends have no 3 pt inset, so the takes touch instead of showing a gap.
- Joining several: boundaries are joined last-first in one perform, so earlier ids stay valid.


## Freezes in the preview were holes in the recording (2026-12-15)

A test project froze for half a second at 0:18 every time. It wasn't playback: Take 1
had **no pictures** for 0.47 s there (found by sorting the file's picture times; HEVC gives
them in decode order, so unsorted they look full of gaps). It had 11 such holes, 7 s in all;
the takes recorded straight onto the Kingston (through the Dell monitor's USB) lost 1–7 s
each, older takes on the Mac's disk ~0–1 s. `RecordingWriter` threw a picture away whenever
`isReadyForMoreMediaData` was false, silently, and the camera's own drops weren't counted.

- Pictures now wait (up to 12) while the writer is busy, and are written in order once it
  takes them. Not more: the camera has only a few picture buffers, and holding them makes it
  drop pictures itself (`captureOutput(_:didDrop:)`, now counted too).
- Holes are measured from the pictures actually written (more than 2.5 frames apart), so the
  warning covers every cause. Camera files only: a screen sends a picture only when it changes.
- Tests must feed pictures at camera pace (33 ms apart): pushed all at once, the encoder takes
  a few and the rest are dropped, which is the behaviour being fixed.
- `-testPlayFrames 14,8,file` (PlaybackProbe) lists where the preview's picture stalls; it
  showed the decoder keeps up even across three cuts in 60 ms of 4K HEVC.

## The encoder stalled for a second at a time (2026-12-17)

Take 3 of a 12-minute test project (4K HEVC from the Osmo Pocket 4P, plugged
straight into the Mac, onto the Mac's own disk) lost 81 pictures in 11 places, 0.1–0.5 s each.
The camera sent them all (no `didDrop`, and CMIO only logged its usual timing jitter) and the
disk wrote 41 Mbit/s easily: the HEVC encoder stopped taking pictures for about a second at a
time. The Mac had 16.6 GB of swap in use (Docker, Slack, Chrome), the likely reason.

- Up to 60 pictures (2 s) can now wait instead of 12. Past 4 waiting, each new one is copied
  into the writer's own memory (`RecordingWriter.ownCopy`), so the camera gets its few buffers
  back and doesn't start dropping. Worst case a 4K 10-bit stall holds ~1.4 GB for 2 s.
- The warning blames the Mac (memory, other apps) when only the writer dropped pictures, and
  gives the cable/hub advice only when the camera's side lost them.
- Tests: `pretendBusy` (DEBUG) makes the writer act stalled; small test pictures never stall
  the real encoder, so without it the test passed on the old code too.

## Projects on the Mac or the drive (2026-12-15)

Recording happens away from the drive, so recordings always go onto the Mac, and a whole project
moves to the drive once edited. A project is one folder, so "move the files" = move the folder.

- The move copies file by file in 8 MB pieces (progress), into "<name>.moving" (not a
  `.vedproj`, so Home never lists a half copy), checks each file's size, renames, and only then
  trashes the original. Under tests the original is deleted instead (not the real Bin).
- An open project closes while it moves (its players hold the files) and reopens from the new
  place; its undo history starts afresh.
- Moving to the Mac also copies in referenced files that are on another volume
  (`setSourceLocation` → `.collected`, one step in the project's log), so it plays unplugged.
- Drive projects seen last time are remembered (`DriveProjects`), so Home still lists them
  (Offline) when the drive is unplugged.
- A project that's on the drive records into `<computer folder>/.Recording/<project id>/`;
  the take moves in when it stops. Leftovers (a crash mid-take) are moved in when the project
  opens, where the "a recording didn't finish" question finds them.
- The library moved back to the Mac (projects find it by name, see "library relink").

## Bookmarks follow files into the Trash (2026-12-15)
- The drive's "Sharpee Library" folder was deleted (library back at ~/Movies/VideoEditor/Library).
  Files with no bookmark fell back to the library by name, but the like-and-subscribe overlay had
  a bookmark, and a bookmark follows its file into `/Volumes/…/.Trashes/501/`. `fileExists` said
  yes, the sandbox wouldn't let us open it, so playback listed it as missing.
- `MediaFiles.url(for:)` now ignores a bookmark that resolves into `.Trash` / `.Trashes`, so the
  path check and the library fallback get their turn.

## Language tags and subtitles (2026-12-15)
- A test project: Czech subtitles showed an English question as spoken. whisper wrote
  "Hej Čači PT, can you speak to me in Czech…", and Apple's NLLanguageRecognizer gave that
  string 96% Czech (a few accented words outweigh many English ones). The words were corrected,
  but tags were only ever set at transcription. Now `sentenceLanguage` recognises each clause
  (split at , ; :) and weights by letters; text under 6 letters needs 90% ("A.I." was 78% Czech).
  On all 343 sentences of the project only that one sentence changes.
- A correction re-checks its sentence (same undo step); clicking a CS / EN tag switches its
  stretch; Edit Video ▸ Detect Languages Again re-tags everything from the corrected text.
- English subtitles showed a ChatGPT sentence in Czech: translations are keyed by the sentence
  text, and correcting "ukřímý" → "upřímný" broke the match. `translateChangedSubtitles` (from
  `projectChanged`, 1.5 s debounce) sends missing sentences of already-translated items; each
  text is sent automatically once per session (`autoTranslated`), so an empty reply can't loop.
- Tests: StubServer's statics are shared with other suites running in parallel, so the
  auto-translate test checks the session's own record instead of counting requests.


## A take that kept recording after it was stopped (2026-12-13, fixed 2026-12-15)

A test project was 16.6 GB: Take 2.mov was 34 min long, but the take was stopped and
placed at 10:04 (the log: Record "Take 2" at 11:20). Its file carried on recording through
Takes 3, 4 and 5 (same scenes; the phone's clock reads 11:33 in both) until about 11:44. A
finished `RecordingWriter` refuses pictures, so another camera capture must have kept feeding
a writer that never finished. The exact trigger wasn't found; every way in is now closed:

- `Recorder.open` does nothing while a take is running or counting down (it used to set the
  phase back to previewing mid-take, so Stop did nothing and the next Record started anew).
- `record()` sets the countdown at once, so two presses can't start two countdowns.
- `begin()` finishes any take still open before starting another.
- `CameraCapture.stop()` lets go of its writer.
- One writer per file: a writer claims its file when it starts and refuses if it exists or
  another writer has it.
- `AppState.canLeaveProject` refuses while recording.
- Take 2 was cut back to its first 10:06 (passthrough copy, no re-encode); the full file went
  to the Bin.

## The library as a grid (2026-12-18)

Lots of B-roll is expected in the library, and a list of 48 pt rows doesn't scale.

- Videos and images are a `LazyVGrid` (adaptive, 88 pt minimum: two columns in the narrowest
  sidebar, three in the widest) inside the List's disclosure group. Sounds stay a list: they
  have no picture to show.
- Newest first, by the file's "date added" (`addedToDirectoryDate`, else its creation date), so
  freshly recorded or downloaded B-roll is on top. `MediaLibrary.entries` stays in name order
  for everything else; the grid sorts its own copy (`LibraryGridFilter`, tested).
- Only 10 show until Show all, so the sidebar stays short; the section's search appears once
  there are more than 10 and searches all of them.
- Hover plays the file itself, muted, with the same `LoopingPreview` as Insert B-roll (moved to
  `Media/LoopingPreview.swift`). Clicking opens a popover with AVKit's `VideoPlayer` (sound and
  controls); the hover player stops while it's open so two don't play at once.
- Right-click ▸ Insert into Timeline (`insertLibraryFile`) goes through `dropMedia`, so it's
  exactly a drop at the playhead: layer first in the menu, since B-roll mostly goes over speech.
- **One right-click menu for the whole grid.** With a `.contextMenu` on each tile, right-clicking
  "Death Study" ▸ Insert into Timeline inserted "reading", every time: the grid is a single row
  of the sidebar's `List`, and an AppKit-backed List row with several menus shows one of them
  for the whole row. The grid now has one menu, built for the tile under the pointer (the grid
  keeps the hovered and previewing tile); the menu starts with the file's name, so it's clear
  which one it's for. Rows that are each their own List row (sounds) can keep their own menus.
- Thumbnails are now made at 320 px (were 192) so they're sharp at tile size on Retina.
- Not checked live: hovering and clicking need the real pointer, which belongs to the author's
  session. The grid, order, badges and Show all were checked in a screenshot.
- `twoWritersCantWriteOneFile` failed now and then: which of two writers claims the file first
  is a race. It now expects exactly one to win.

## Phone & Camera: an iPhone's screen over a background (2026-12-17)

- macOS hides a plugged-in iPhone's screen from apps until one asks: setting CoreMediaIO's
  `kCMIOHardwarePropertyAllowScreenCaptureDevices` to 1 (what QuickTime's New Movie Recording
  does). The phone then turns up a few seconds later as an `.external` AVCaptureDevice with
  media type `.muxed` (picture and sound in one), with a "connected" notification. It isn't in a
  `.video` discovery session, so it never shows as a camera. `CaptureDevices` asks once.
- A muxed device can only be added to a session once, so `CameraCapture` takes the phone as
  both "camera" and "microphone" (same ID) and feeds one input to both outputs; its format is
  left as the phone sends it (no `chooseBestFormat`).
- The phone's file is `.screen` kind, so the compositor shows it whole (the existing fit for odd
  shapes) and the words come from "Take N camera" like Screen & Camera takes (`voiceFile` now
  accepts " phone" as well as " screen").
- The background is per video (`Video.background`), drawn only where a picture is fitted.
  The first paper made with `CIRandomGenerator` and colour matrices came out as black-and-white
  static (its alpha is random too, and the matrix maths ran in unpremultiplied space). It's now
  made pixel by pixel from a seeded xorshift sequence (blotches on a 24 px grid, grain, rare
  flecks), once per frame size and cached, so preview and export match.
- Placing a phone take into the scene sets the background to paper only if the video has none,
  in the same undo step. The camera uses the "Phone + circle" layout (bottom right, 20%,
  margin 10%: centred at about x 0.8, y 0.64, clear of the phone, which fills ~26% of the width).
- Not tested with a real iPhone in this build session (none was plugged in); tested with test
  patterns (`-RecorderMode phoneAndCamera -testRecordFake 5`), the preview and an export.


## The Osmo was on USB 2: frozen moments in 4K takes (2026-12-18)

The Duolingo take froze for half a second at 0:02 with no hole in the file: 15 pictures in a
row were the same picture, at the right times. Measured outside Sharpee (a bare capture script):

- The Osmo Pocket 4P was connected at **480 Mb/s (USB 2)**, by System Information ▸ USB. 4K at
  30 fps barely fits through that, so every so often pictures come late or not at all (0.3–1 s,
  2–3 times a minute, ~29.1 fps on average).
- With the RØDE in the **same** capture session, the session follows the microphone's clock and
  fills the camera's missing pictures by repeating the last one (5% of pictures were exact
  repeats): the file has no holes, but the picture freezes, and the hole check can't see it.
- With the microphone in its **own** session (`CameraCapture.micSession`, now), there are no
  repeats: the missing pictures are holes, which the warning after a take counts and reports.
  The freeze itself is the cable's: the Pocket 4 does USB 3.1 with the right cable.
- Picture-and-sound sync still works: both sessions' samples are re-timed to the host clock.
  The clap check's measured delay may differ a little now; check sync again once.
- `-testRecordLive 60` records with the real camera and microphone in a test instance.

## The phone's sound (2026-12-18)

The first Duolingo takes: the phone was silent while recording (iOS sends the sound to the
Mac while its screen is captured), and on playback the app's sounds were much louder than the
voice (phone peaks at 0 dB, voice at -5 dB). Nothing in the recorder showed the phone's level.

- The recorder's Phone & Camera options have a **Phone sound** slider (0–100%, remembered,
  50% to start) and a meter showing the phone's level *as it will be in the video*
  (level + 20·log10(volume)), next to the microphone's.
- The take goes in with that volume: `placePhoneAndCamera(phoneVolume:)` sets the phone scene's
  volume (or the phone layer item's). The voice (camera layer) stays at 100%.
- The scene inspector's Audio section is titled **Phone sound** on a phone scene and says the
  voice is on the camera layer; the Voice section (Voice Clean-up…) isn't shown there, since that
  sound is the app's. A phone scene is a recorded `.screen` source named "… phone".
- Hearing the phone was needed (the phone goes silent). The phone's capture session has an
  `AVCaptureAudioPreviewOutput`, which plays its sound straight to the Mac's output; **Hear the
  phone on this Mac** (on to start) sets its volume to 1 or 0. Without headphones the
  microphone hears it too. Not tried with the phone plugged in yet.
- **The voice was silent in the preview** on the Duolingo phone scene: the camera's sound (mono,
  on a layer) went onto the composition track the intro's music (stereo, on a layer) had used
  earlier, and AVPlayer goes silent when a track switches kinds of sound, the same trap as the
  scenes' sound (seen in a real long video). Layer sounds now get their own track per sound file, reused
  only by later items from the same file (`SceneAudioTracksTests`).

## The project's Media as a grid (2026-12-19)

- The library grid became `MediaTileGrid`, fed `GridTile`s, so the library and the project's
  Media share one grid (search, Show all, hover-play, preview, the one right-click menu).
  `MediaGridFilter` (was `LibraryGridFilter`) sorts anything with a name and an "added" date.
- A project source has no "added" date; its place in `project.sources` stands in (imports and
  takes are appended, so the last is the newest).
- Thumbnails for project files come from `MediaThumbnails` (made once per file, on first show);
  the library still makes its own, with the same helpers.
- A tall picture (a phone recording) made its tile taller: `.aspectRatio(.fill)` inside a
  ZStack sizes the stack to the image. The tile is now a 16:9 black box with the picture as an
  overlay, clipped; upright pictures (and their hover video) are shown whole, not cropped.

## The rest of the sidebar as grids (2026-12-19)

- Takes reuse the media grid (`MediaTileGrid`), with a click action (`onTap`, which returns
  false to fall back to the preview: a take that isn't in this video previews instead of
  seeking) and a badge ("Not used" in orange, "In Short 1"). Their lengths come from
  `MediaThumbnails.lengths`; the take's rename prompt moved to the grid, since tiles have no
  menu of their own.
- Sounds use the library grid with `isSound`: no hover-play (muted sound is nothing), a click
  opens the preview player, which plays it.
- Combos, styles, animations and layouts use `SidebarTileGrid`: a 16:9 box with a picture, the
  name, a star for the default. Same rule as the media grids: one `.contextMenu` on the grid
  for the hovered tile. Styles are identified by name (`Named`).
- Combos keep double-click to insert. `.onTapGesture(count: 2)` goes before the single-tap one,
  or the single tap wins.

## Subtitles in other languages on export (2026-12-19)

- Before: the only extra .srt files came from translated captions items in the video, so an
  English video with no Czech captions could only export English.
- Now the Export popover ticks languages (Czech, English, then the five most spoken: Mandarin,
  Hindi, Spanish, French; English counts once). `SubtitleLanguage` lives in EditorCore,
  separate from `Language` (the transcript's cs/en tags), so adding a subtitle language doesn't
  touch the transcript model.
- `Subtitles.translatedCues` reuses the spoken cues' times: each sentence's translation is
  split over the cues that sentence has (`CaptionCues.split`, as translated captions do), so
  the files line up cue for cue. A sentence with no translation keeps its spoken words.
- The translation runs in a detached task alongside the video and is awaited after it; a
  failure keeps the video and reports "The video was exported, but the translated subtitles
  weren't: …". `ExportJob.translatingSubtitles` shows "Translating the subtitles…" if the video
  finishes first.
- Swift 6 gotcha: a `defer { self?.x = … }` (or `withTaskCancellationHandler`) inside the export
  task made the compiler call the progress closure's `self` a data race ("task-isolated 'self'
  is captured by a main actor-isolated closure"). Awaiting `task.result` and setting the flag
  after avoided it; cancel stops the translation from `ExportJob.cancel()`.
- Translations are kept in `<project>/cache/subtitles/<code>.json` (spoken sentence →
  translation). Checked on a real 10-minute project: .cs.srt and .es.srt, 119 cues each, same
  timings as the .srt; Czech sentences stay as spoken in the Czech file.

## An 8 GB export at 150 fps (2026-12-19)

- A 12-minute test take (1080p) exported at 7.7 GB: H.264 at 150 fps and 90 Mb/s.
  The export takes its frame rate from the first recording. Its 4K take had lost some pictures
  (the Osmo on USB 2), so it averaged 29.43 fps, outside the old ±0.05 snap. The fallback was
  the track's `minFrameDuration`, which is the *shortest* gap between two frames (1/150 s).
  The bit rate grows with the frame rate, so the file was 5× the size for duplicate frames.
- Now `LoadedSource.frameDuration(fps:)` snaps to the nearest standard rate within 3%,
  otherwise rounds the average (at most 60). `minFrameDuration` isn't used any more.

## Any language, and the Claude model as a setting (2026-12-19)

Preparing to open-source Sharpee: the code assumed one speaker who talks English and Czech.

- `Language` was `enum { en, cs }`. It's now a struct around an ISO 639-1 code
  (`RawRepresentable`), so it still saves as the bare `"en"` / `"cs"` and every existing
  project opens unchanged. `Language.en` / `.cs` still exist as constants for tests and the
  sample project. Names come from `Locale(identifier: "en").localizedString(forLanguageCode:)`.
- The user's languages are a setting (`SpokenLanguages`, key `SpokenLanguages`, "en,cs").
  Until it's set, it's the Mac's first two languages (`Locale.preferredLanguages`), which gives
  English + Czech on a Mac set up that way, with no migration.
- whisper is told the user's language that isn't English (the old "always Czech" trick,
  generalised): it still writes English as English. Sentence tagging limits
  `NLLanguageRecognizer` to the user's languages; NaturalLanguage names Chinese by script
  (`zh-Hans`), so "zh" maps to both scripts. With one language, every sentence is simply that.
- A tag click goes to the user's *next* language (with two, the other one).
- The Czech whisper style example ("Ahoj, tak, no, já jsem…") is only in the prompt when the
  user speaks Czech. Other languages get the English example only; more could be added in
  `Transcriber.verbatimStyleIn`.
- Export: nothing is ticked by default now (it was Czech). The existing setting was written as
  "cs" so nothing changed for existing users.
- The model: `AssistantClient.Model` (Opus 5.5, Sonnet 5.5, Haiku 5.5) in Settings ▸ API Keys,
  with each one's price for the costs shown. Haiku 5.5 has no server-side refusal fallback,
  so the `fallbacks` field and its beta header are only sent for Opus and Sonnet
  (`AssistantClient.fallbackFields` / `fallbackBeta`).
- Opening the Settings window from a launch switch didn't work (`showSettingsWindow:` isn't
  handled any more); a ⌘, key event posted to the test instance's pid does.

## Commentary: a camera layer recorded along to the video (2026-12-23)

- Camera ▸ As a layer now plays the video along with the take (as Voice only already did),
  started at the same host-clock instant as the take's file (`sharedStart`), so the layer lines
  up. The recorder's picture shows the playing video through a second `AVPlayerLayer` on the
  same `AVPlayer`, with the camera as a bubble. The camera's `AVCaptureVideoPreviewLayer` is a
  layer-hosting view's layer and can have only one parent, so the camera stays one SwiftUI
  view that changes size, never two views swapped.
- **A paused take recorded along to playback was lost** ("Nothing was recorded"). Resume is
  set 0.15 s ahead so the video and the take restart together; pictures arriving in that
  moment got file times before the last picture, and `AVAssetWriterInput.append` fails on
  out-of-order times. `RecordingClock` now drops samples from before the resume time. This hit
  voiceovers and screen over playback too (live test: a 4 s + 2 s take with a pause, 2 s kept
  or nothing; now 6.07 s, placed).
- **A rebuild during the take restarted the player out of step:** a new project's transcript
  arrived 2.6 s in, `install` seeked to the playhead and played again (the video jumped 0.5 s).
  `PlaybackEngine.holdsRebuilds` keeps the latest rebuild until the take ends.
- Measured with `-testRecordFake 4,1,2 -testSyncLog` (test pattern, `-RecorderPlacement layer`):
  playback and the recording clock agree to the millisecond before and after the pause.

## Splitting a take on a layer (2026-12-23)

- Splitting a layer item already worked (S with the item selected and the playhead on it), but
  it was hard to reach: a click on the ruler or empty timeline (to move the playhead) deselects
  layer items, a click on an item didn't move the playhead, and a second click on the selected
  item deselected it, so S then split the scene underneath. Now a plain click on an item selects
  it and seeks to the click point; right-click ▸ Split Here splits at the clicked point.
- Live-testing the click needs real mouse events in the window: `CGEvent.postToPid` delivers
  keys to a background test instance but not mouse clicks (even after activating it), so the
  click itself is covered by reading the code, and the split by `SplitTakeTests`.

## Cutting a sliver collapsed two takes (2026-12-23)

- A camera take placed on a layer hangs from one word: start = word + offset, end = the same
  word + offset + length (`Anchor.shifted(by:)` keeps the word). In the Duolingo project, Take 30
  and Take 33 (together 269.3–333.3 s) both hung from "vytvořil", a 0.02 s word in a 0.04 s sliver
  of "Take 19 phone", the only bit of that recording left. Cutting the sliver removed the word;
  `resolve` looks for the next surviving word of the same recording and, finding none, returns
  0, so both ends went to 0:00 and the takes vanished. (With other words of that recording left
  elsewhere, they'd have jumped there instead.)
- Fix in `Editor` (so the agent's edits get it too): after an operation that can cut
  (`EditOperation.cutsVideo`), `KeepItemsInPlace` re-pins each item end whose word was cut to the
  same moment of the footage in the edited video (matched by recording and source time), or to
  the cut point if that moment was cut. Appended to the same transaction, so one undo. Items
  wholly inside the cut keep the old rule (design doc §3.3).
- Checked on a copy of the real project: after the cut, Take 30 is 269.31–294.90 and Take 33
  294.90–333.30 (were 269.35–294.94 and 294.94–333.34).

## Signing and the bundle id, for open source (2026-12-23)

- The project no longer holds a team or a Developer ID. `Config/Signing.xcconfig` (the project
  level's base configuration) signs to run locally (`CODE_SIGN_IDENTITY = -`, no team), then
  `#include?`s `Config/Local.xcconfig` if it exists. That file is git-ignored; the maintainer's
  team and Developer ID live there, so their builds are signed as before. Target settings would
  override the xcconfig, so the signing keys were removed from the targets.
- Bundle id `io.github.adamdrake210.Sharpee` (tests: `…SharpeeTests`; the URL type id too). A new
  bundle id is a new app to macOS: its settings are a new defaults domain (copied over from the
  old one once), and camera, microphone and screen recording permissions are asked for again.
  Keychain items are found by service name (`VideoEditor.AnthropicAPIKey`…), unchanged; macOS may
  ask once to allow the new app to read them.
- The tests' settings suite is now just `Sharpee.tests`.

## OpenAI as a second AI provider (2026-12-25)

- **One request shape, translated at the edge.** The command bar, New Short, skills, markers,
  B-roll choice, translation and skill updates all build Anthropic Messages API bodies and read
  Messages replies. Rather than teach each one two APIs, `AssistantClient.send` hands the body
  to `OpenAIChat.request` (Chat Completions) when OpenAI is chosen, and turns the reply back with
  `OpenAIChat.reply` (content blocks, `stop_reason`, `usage`). Callers didn't change.
- **Chat Completions, not the Responses API:** it maps one-to-one onto Messages (system message,
  `tools`/`tool_calls`, `tool` messages, `response_format` json_schema, image data URLs) and
  needs no server-side state. Models that only work through Responses (`-pro`, codex) are left
  out of the model list, along with audio, image, embedding and other non-chat models.
- Tool results must come straight after the assistant's `tool_calls`, so a Messages user turn
  with `tool_result` blocks becomes one `tool` message each, before any other user content.
  Thinking blocks are dropped (OpenAI doesn't take them back).
- `reasoning_effort` is refused by models that don't reason; on that 400 the request is sent
  again without it, rather than guessing from model names.
- The app's JSON schemas already list every property as required with
  `additionalProperties: false`, so they work in OpenAI's strict mode unchanged.
- **No OpenAI costs:** the app can't know the price of every model a key can use, so
  `AssistantClient.cost` is 0 for OpenAI and the cost labels hide at 0.
- Helpers that depend on the provider take it as an argument (`model(for:)`, `cost(_:provider:)`)
  so tests don't change the shared setting while other suites run.
- The OpenAI key is a separate Keychain item, `VideoEditor.OpenAIAPIKey` (`OPENAI_API_KEY` as
  a fallback, like `ANTHROPIC_API_KEY`). `APIKeyStore.key` is now the chosen provider's key.
- Checked live with a stand-in Chat Completions server (`-AIProvider openai -OpenAIModel gpt-test
  -AssistantURL … -testAsk … -testAssistantLog …`): two tool calls (get_overview, add_title),
  the results sent back as `tool` messages, and the title in the project. Not yet tried
  against the real OpenAI API (no key here).

## AI animations, slice 1 (2026-12-29)

- **The AI writes a web page; WebKit records it.** HTML/CSS/SVG is what models write best and
  covers drawings, charts, maps and text. `AnimationRenderer` loads the page in a `WKWebView`
  in a borderless window parked off screen (at -20000), seeks it to each frame's time and takes
  a snapshot. 6 s of 1080p renders in about a second.
- **Seeking, not playing:** every CSS/Web Animation is paused and given `currentTime`
  (`document.getAnimations()`), SVG gets `pauseAnimations()` + `setCurrentTime(t)`, and a page
  can define `window.render(t)` for anything scripted. The AI is told not to use
  `requestAnimationFrame`, timers, `Date.now()` or `performance.now()`, and pages that do are
  sent back. **Don't wait for requestAnimationFrame**: offscreen it never fires and the render
  hangs; a snapshot straight after seeking is already up to date.
- **Transparent snapshots** need `setValue(false, forKey: "drawsBackground")` on the web view
  (there's no public switch on macOS).
- **HEVC with alpha** (`AVVideoCodecType.hevcWithAlpha`, `TargetQualityForAlpha` from
  VideoToolbox) from BGRA buffers marked premultiplied. The compositor asks for 10-bit 4:2:0
  or BGRA and gets BGRA with the alpha intact for these clips.
- **Offline:** a `WKContentRuleList` blocks http(s), ws(s) and ftp, and the page may read only
  inside the project package (`loadFileURL(_:allowingReadAccessTo:)`). Content rules don't
  support `|` in `url-filter`: one rule per scheme, or the list fails to compile ("Compiling
  failed"). A non-persistent data store keeps nothing between renders.
- **Linear vs gamma blending:** Core Image composites in linear light, so a 80%-dark panel
  drawn by the page came out visibly paler than in a browser (which blends in sRGB). Animation
  overlays (`Overlay.blendsLikeAWebPage`) are converted to sRGB-encoded values with
  `CILinearToSRGBToneCurve`, composited, and converted back with `CISRGBToneCurveToLinear`.
  Other overlays are unchanged.
- **One retry, no AI self-check:** free checks only (valid HTML, nothing external, no real
  clock, no media/iframes, nothing wider/taller than the frame, a script error, nothing drawn).
  On problems the page goes back once with the list; if the retry still has problems but drew
  something, it's kept with a warning. Seeing it with an AI (a still per second) is a later
  option.
- **Agent edits are coalesced** into one undo step, so the test of Change it… + undo calls
  `remakeAnimation` directly rather than through the agent tool. The minute-long wait runs
  inside `pausingAgent { }` so the final edit is still labelled with the agent's name.
- **Cost estimate:** 3k–6k input and 8k–20k output tokens at the Animation model's price at
  first; after three animations, the average of the last ten (`AnimationCosts`) ×0.75–1.35.
- Claude Opus 5.6 (`claude-opus-5-6`, $4/$20) and Sonnet 5.6 (`claude-sonnet-5-6`, $2/$10) were
  added to the model list; the app's default model is still Opus 5.5.
- Checked live with a stand-in Messages server: `make_animation` over 80–86 s gave a chart over
  the video, it followed a cut (80.09 → 71.22 s) and came out right in a full export. Not yet
  tried against the real Claude API.

## Headshot and side-by-side animations (2026-12-29)

- **The speaker is moved in the compositor, not by the AI.** The page never sees the video: a
  headshot page is a full-frame page told where the circle goes (keep that corner clear), and a
  side-by-side page is made at half the width (`AnimationPlacement.pageSize`) and placed in the
  other half like any layer item. The compositor lays the scene's picture out around it
  (`LayerOverlays.Overlay.stage`): side by side, the picture narrows to one half before the
  layers are drawn (same size, the middle of the frame, which is where a speaker usually
  is); for a headshot, the scene's picture is drawn again *after* the animation's layer, into
  the circle. Layers below the animation (B-roll) still draw over the narrowed speaker.
- **The glide is geometry only** (`AnimationPlacement.progress`, smoothstep over 0.4 s, at most
  a quarter of the animation each way): the speaker's box and the sliding panel always meet,
  so nothing behind shows; the headshot goes from the whole frame to the circle, its corners
  rounding and the ring thickening as it goes.
- The headshot shows a fixed square a little above the middle of the picture, not a tracked
  face (the face tracks are made only for Shorts that follow the face).
- `Canvas` got a public init (the app builds one from the render size).

## Animations slice 3: Shorts, versions, stock pictures (2026-12-30)

- **`CIImage.settingAlphaOne(in:)` blacked out the frame.** To stop the speaker showing faintly
  through a "solid" page (HEVC with alpha keeps solid at about 99%, alpha 253), the page was
  made fully opaque with `settingAlphaOne(in: extent)`. On plain test colours that was fine,
  but on the decoded frames of a half-height (stacked) page the speaker's half went black in
  the preview and the export. Compositing the page over a black box its own size does the same
  job with plain compositing and works. (Found by exporting the Short and reading frames: the
  test window wouldn't open while the display was asleep, and exports work without one.)
- **A new Short's animations are remade, not stretched.** `Shorts.make` copies items as they
  are, so a landscape clip would sit in a vertical frame. `fitAnimations` runs after New Short:
  each animation whose clip isn't the shape its placement needs there is changed by the AI
  ("rework the layout for the new size"), one after another, side by side becoming stacked.
  `remakeAnimation(in:)` works on a video that isn't open (its own `ResolvedVideo`).
- **Versions run as separate main-actor `Task`s**, not a task group: the region-based
  isolation checker rejected the group's closures ("pattern … does not understand"). Waiting on
  each `task.result` inside `withTaskCancellationHandler` passes cancellation on. The AI calls
  overlap; renders take turns on the main actor.
- **Stock pictures, not clips:** a page is recorded by seeking it, and a `<video>` inside can't
  be seeked frame-exactly (and the page checks refuse video elements anyway). Photos come from
  Pixabay's image API with the B-roll key, `largeImageURL` (≤1280 px), into
  `animations/stock/`, inside the read access the renderer already gives the page.

## Animation plans, project styles, style from a picture (2026-12-31)

- **The plan asks for times, then snaps them to words.** The AI reads the transcript as short
  timed lines ("[83.2–87.9] …", broken at pauses and sentence ends) and answers with seconds.
  Words are what animations anchor to, so each row is snapped to the words it covers and keeps
  their ids; when it's made, its time comes from those words, so cuts made in between move it
  (and a row whose words were cut is reported, not made). Overlaps, rows under 2 s and markers
  used twice are tidied away in `AnimationPlan.parse`.
- **Plans use the main model; animations keep the animation model.** Planning reads a lot (the
  whole transcript) and writes little, so the cheaper default model is fine; it's about $0.05
  for a 10-minute video with Opus.
- **Three at a time, by workers on the main actor.** `makePlannedAnimations` starts three
  main-actor tasks that each take the next row from a small main-actor queue, so the AI calls
  and renders overlap without a task group (which the region checker rejected before, see
  slice 3). Each animation is its own undo step; the marker it came from is marked done in
  that same step (`makeAnimation(marker:)`).
- **The plan lives on the session, not in the project.** It's a draft to check, so it isn't
  saved or undone; closing the sheet keeps it until the project closes or it's made or discarded.
- **A project's style is stored by name** (`Project.animationStyle`), like the default. If the
  style file is deleted or renamed, the project falls back to the default rather than failing.
- **Style from a picture sends a PNG at most 1,500 px** on its long side with the list of
  installed font families (the hidden "." ones left out), so the font it picks is one the
  renderer has; an unknown one becomes the closest name or Clean's.
- **App tests read the user's real animation styles.** `UserDefaults.app` under tests pointed
  projects, library and skills at a temporary folder but not the styles, so the store read (and
  could have created) `~/Library/Application Support/VideoEditor/Animation Styles`. It now gets
  `AnimationStylesFolder` in the test folder too.
- **Two suites sharing one URLProtocol stand-in must not run side by side.** The plan tests
  first ran in parallel with the animation tests and took each other's canned answers; they're
  nested in `AnimationToolTests` (serialized) now.
- **The test copy's window doesn't show** (as before), and SwiftUI doesn't run a sheet's
  `onAppear` without one, so `-testAnimationPlan` only works with a visible window; the live
  check used `plan_animations` over the agent API instead.

