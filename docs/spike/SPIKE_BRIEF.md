# Video Editor: M0 Prototype (Spike) Brief

**For:** the agent building the prototype (e.g. Claude Code), working with the owner
**Owner:** the author
**Timebox:** 1–2 weeks of part-time work
**Status:** ready to start (updated 2026-11-24: added Step 9, the record-over-playback sync test)
**In this repo:** this file is the full brief; `CLAUDE.md` is the short working summary. The brief is **self-contained**. Background docs (`video-editor-requirements.md`, `video-editor-design.md`) live in the author's "Video Editor" project and aren't needed for the work.

---

## 1. Background (what this is for)

The author is building a **personal video editor**, a personal, single-user macOS app modelled on **Descript** and tailored to a YouTube workflow (talking-head videos in English and Czech, plus Shorts). Key facts:

- **Native macOS app in Swift.** The app is macOS-only and runs only locally. **Performance is the top priority**, because Descript is sometimes sluggish and that's one of the reasons for building this.
- Built on Apple frameworks: **AVFoundation** (playback/composition/export), **Metal + Core Image** (compositing/effects), **Vision** (person segmentation for background blur), **ScreenCaptureKit** (screen recording).
- Sources may be **1080p or 4K**; **output is always 1080p** (1920×1080, and 1080×1920 for Shorts later).
- The plan for 4K: **edit from a 1080p proxy, export from the 4K original** (downscaled once, high quality).
- A key recording feature: **record a screen share while the existing scene plays back**, so the screen recording lines up with the speech. That needs playback and screen capture to be precisely synchronised.
- The author is an experienced engineer, but **new to Swift**. Learning Swift is part of the goal, so keep the code readable and explain non-obvious Apple-framework choices in comments.

## 2. Goal of the spike

**Prove that the core media pipeline is fast enough before building the real editor on it.** This prototype is **throwaway**. Its value is in the **measurements and lessons**, not the code.

Answer these questions with numbers:
1. Can a **custom Metal compositor** (`AVVideoCompositing`) play and scrub a 30-minute recording smoothly, with a **title overlay**, a **111% eased zoom** and **live background blur** on?
2. How fast is **random seeking** (needed because transcript editing jumps around constantly)?
3. With **4K sources**: is editing the original directly smooth enough, or are **1080p proxies** needed? If proxies, is **ProRes 422 Proxy** or **HEVC** the better default?
4. How fast is **1080p export** (from 1080p and from 4K originals) with all effects applied?
5. What are CPU/GPU/memory costs, and where are the bottlenecks?
6. **Can screen capture be locked to playback** accurately enough (within about one frame) that a screen share recorded over a playing scene lines up with the speech, including across a cut?

## 3. Non-goals (please don't build these)

- No real data model, undo system, project files, transcript, timeline UI, library or AI. Those are milestones M1+.
- No polished UI. A plain window with the preview, a few buttons/sliders and a stats overlay is enough.
- No audio processing beyond passing the original audio through on playback and export.
- No camera recording, mic recording or recorder UI. Step 9 only tests **screen capture sync against playback**.
- No architecture for the future. Hard-coding is fine. Clarity beats abstraction.

## 4. Environment and inputs

- **Hardware:** the author's Mac (Apple Silicon assumed). **Record the exact model, chip, RAM and macOS version in the report.**
- **Tools:** latest stable Xcode, Swift, SwiftUI app target (macOS). AppKit `NSView`/`NSViewRepresentable` where needed for the video layer.
- **No third-party dependencies** unless unavoidable. Everything here is possible with Apple frameworks.
- **Permissions:** Step 9 needs **Screen Recording** permission (System Settings ▸ Privacy & Security). The app may need restarting after granting it.
- **Test files (the author provides; paths go in `CLAUDE.md`):**
  - `A`: ~30 min **1080p** talking-head recording (note codec, frame rate, bitrate)
  - `B`: ~30 min **4K** talking-head recording (note codec, frame rate, bitrate). Ideally real footage from their camera, since codec and bitrate matter a lot.
  - Optional: a short green-screen clip (for a quick chroma-key sanity check, stretch goal only)
- Log `ffprobe`-style details for each file (or use `AVAsset` track properties): codec, resolution, fps, bitrate, GOP/keyframe interval if available.

## 5. What to build, in order

Each step has a "done when" check. Commit after each step. Keep a running `NOTES.md` of surprises.

### Step 1: Open and play through a custom compositor
- Open a file (file picker or hard-coded path). Build an `AVMutableComposition` with its video and audio tracks.
- Attach an `AVMutableVideoComposition` with `customVideoCompositorClass` set to your own `MetalCompositor: NSObject, AVVideoCompositing`.
- `renderSize` = **1920×1080** (the canvas), whatever the source resolution.
- The compositor, for now, takes the source frame and draws it scaled to fill the canvas (Metal, or `CIContext` backed by a `MTLDevice`).
- Preview with `AVPlayer` + `AVPlayerLayer` hosted in an `NSView`.
- **Done when:** the 1080p file plays at normal speed with audio, rendered through your compositor.

### Step 2: Scrubbing and random seeking
- Add a scrub slider: while dragging, `seek(to:toleranceBefore:toleranceAfter:)` with a small tolerance; on release, an exact seek (`.zero` tolerances).
- Add a **"Random seek test"** button: performs 50 exact seeks to random times across the file, one after another, and records the latency of each (from seek call to the completion handler, and ideally to the first rendered frame).
- **Done when:** scrubbing works, and the random seek test outputs min/median/p95/max latency.

### Step 3: Zoom (111%, eased in)
- A "Zoom" toggle: over 0.4 s the frame scales from 100% → **111%** around the centre, with an ease-in curve, then holds. Toggle off eases back.
- Implement it as a transform inside the compositor (scale + translate), not with layer transforms, because it must also apply on export.
- Do the **resample once**: source → canvas with the zoom in a single high-quality scale (e.g. Lanczos via Core Image or MPS). Don't scale to 1080p and then zoom.
- **Done when:** zoom animates smoothly during playback and is visible when scrubbing.

### Step 4: Title overlay
- A text title (e.g. "Why Czech is hard") rendered with **Core Text** (or `NSAttributedString` drawing) into a **cached texture/CIImage**. Re-render only when the text changes.
- Composited over the video in the compositor at a normalised position (0–1 of the frame).
- Make it **draggable** in the preview (convert mouse position → normalised canvas coordinates), and show it for a fixed time range (e.g. 0:10–0:20).
- **Done when:** title shows in its time range, can be dragged, and costs nothing noticeable per frame.

### Step 5: Background blur (Vision)
- Toggle "Background blur". Per frame: get a person mask with `VNGeneratePersonSegmentationRequest`, blur the frame (e.g. `CIGaussianBlur`, radius ~20 at 1080p), then mix sharp and blurred using the mask (`CIBlendWithMask`).
- Test **all three** quality levels (`.fast`, `.balanced`, `.accurate`) during playback and record the cost of each.
- Also test a **precomputed mask** approach: run segmentation at `.accurate` over a 2–3 minute section in the background, store low-res masks (e.g. 512 px wide, grayscale) in memory or on disk keyed by frame time, and use them during playback. Measure precompute speed (frames/s) and the playback cost when masks are cached.
- **Done when:** blur works live with at least one quality level, and you've measured all of them plus the precomputed approach.

### Step 6: Split
- Press **S**: split the composition at the playhead. To prove the cut works, remove a short range (e.g. delete 2 seconds after the split) and rebuild the composition from a simple in-memory list of time ranges.
- Measure how long rebuilding the composition + video composition takes, and whether playback resumes cleanly at the right spot.
- **Done when:** S splits, a range can be deleted, and the playback jumps the cut seamlessly.

### Step 7: Export to 1080p
- Export the current composition (with cut, zoom, title, blur) to **1920×1080 H.264** and also **HEVC**, at source frame rate, ~16–20 Mbps for 30 fps (25–30 Mbps for 60 fps), AAC 48 kHz audio.
- Use `AVAssetReader` + `AVAssetReaderVideoCompositionOutput` (with your video composition) → `AVAssetWriter`, so the same compositor renders the export.
- Export at least a **5-minute section** and the **full 30 minutes** once. Record wall-clock time and the real-time factor (video duration ÷ export time).
- **Done when:** the exported file plays in QuickTime with all effects visible, the right frame rate and correct audio sync.

### Step 8: The 4K comparison
Repeat the key measurements with file **B (4K)** in three modes:
1. **Direct:** composition uses the 4K original for preview.
2. **ProRes proxy:** generate a **1080p ProRes 422 Proxy** copy (`AVAssetWriter` with `AVVideoCodecType.proRes422Proxy`, hardware-accelerated), then preview from it.
3. **HEVC proxy:** generate a **1080p HEVC** copy, then preview from it.

For each proxy, record **generation time** (and real-time factor) and **file size** (and GB/hour).
Export must **always use the 4K original** (swap the source in the composition for export), downscaled once to 1080p. Verify zoom sharpness: export a 111% and a **200%** zoom from the 4K original and visually compare with the same zooms from the 1080p proxy.

- **Done when:** the table in §6 is filled in for all three modes.

### Step 9: Record a screen share over playback (sync test)
This checks the riskiest part of the planned recording feature: capturing the screen **while** the edited scene plays, so the recording lines up with the speech.

- **Setup:** add a **burned-in timecode/frame counter** to the compositor output (large text with the composition time, e.g. `00:03:12:17`, and the source time underneath), so every preview frame shows exactly which time it is.
- **Recording:** a "Record screen over playback" button that:
  1. starts **AVPlayer playback** from the current position (with the Step 6 cut somewhere in the next 30 s), and
  2. starts a **ScreenCaptureKit** `SCStream` capturing the **preview window** (or the display), writing HEVC frames with `AVAssetWriter`.
  Record the **host time** at which playback actually started (from the player's timebase / `AVPlayerItem` time notifications, or `CMTimebaseGetTime` mapped to host time) and the **host time of every captured frame** (from the `CMSampleBuffer` presentation timestamps).
- **Build the sync map:** from those timestamps, compute for each captured frame which composition time and which **source time** was playing (this is the `PlaybackSync` map in the design). Log it.
- **Measure the error:** decode the captured recording, and for a sample of frames (e.g. every 10th, plus all frames around the cut) read the burned-in timecode. OCR via Vision `VNRecognizeTextRequest` is fine, or encode the frame number as a simple pixel pattern for exact reading. Compare it with what the sync map predicted. Report the **offset distribution** (median, p95, max, in ms and frames), and specifically **around the cut**.
- **Also try:** pause and resume playback mid-recording (pausing the capture too); does the map stay correct?
- **Done when:** you have the offset numbers, and a short explanation of where any constant offset comes from (e.g. display latency) and whether a fixed correction removes it.

### Stretch goals (only if time allows)
- **Chroma key:** a small Metal or Core Image shader removing green from an overlay clip, composited over the main video.
- **Viewer-size preview:** render the preview at the on-screen viewer size (e.g. 960×540) instead of full 1080p, and measure the GPU saving.
- **Crossfade:** a 200 ms and an 800 ms crossfade between two segments.

---

## 6. What to measure (fill in in the report)

Use **Instruments** (Time Profiler, Metal System Trace, Allocations) and `os_signpost` around the compositor's `startRequest`. Add a small **on-screen stats overlay** (fps, dropped frames, compositor ms/frame) to make comparisons quick.

| Scenario | Source | Playback fps / dropped frames | Compositor ms/frame (median / p95) | Seek latency median / p95 | CPU % | GPU % | Memory | Notes |
|---|---|---|---|---|---|---|---|---|
| Plain playback | 1080p | | | | | | | |
| + zoom + title | 1080p | | | | | | | |
| + blur `.fast` | 1080p | | | | | | | |
| + blur `.balanced` | 1080p | | | | | | | |
| + blur `.accurate` | 1080p | | | | | | | |
| + blur precomputed masks | 1080p | | | | | | | |
| All effects | 4K direct | | | | | | | |
| All effects | 4K → ProRes proxy | | | | | | | |
| All effects | 4K → HEVC proxy | | | | | | | |
| Playback + screen capture running | 1080p (or proxy) | | | — | | | | (does capturing hurt playback?) |

| Job | Source | Time | Real-time factor | Output size | Notes |
|---|---|---|---|---|---|
| Export 5 min, all effects, H.264 | 1080p | | | | |
| Export 30 min, all effects, H.264 | 1080p | | | | |
| Export 30 min, all effects, HEVC | 1080p | | | | |
| Export 30 min, all effects, H.264 | 4K original | | | | |
| ProRes Proxy generation | 4K | | | GB/hour: | |
| HEVC proxy generation | 4K | | | GB/hour: | |
| Mask precompute (`.accurate`, 512 px) | 1080p / proxy | frames/s: | | | |
| Composition rebuild after split | — | ms: | | | |

| Sync test (Step 9) | Median offset | p95 | Max | Around the cut | After pause/resume | Notes |
|---|---|---|---|---|---|---|
| Screen capture vs playback | ms / frames | | | | | constant offset? fixable? |

**Also note qualitatively:** does scrubbing *feel* instant? Any visual glitches (tearing, mask edge flicker, colour shifts between preview and export)? Is audio in sync after cuts?

## 7. Go / no-go criteria

| Criterion | Target |
|---|---|
| Playback with zoom + title + blur | Smooth at source fps (no visible stutter), 1080p, or 4K via proxy |
| Exact random seek latency | Median ≤ ~100 ms, p95 ≤ ~250 ms (instant enough for transcript editing) |
| Composition rebuild after a cut | ≤ ~50 ms, with playback resuming cleanly |
| 1080p export, all effects | ≥ 2× real time (30-min video in ≤ 15 min), from 1080p **and** from 4K originals |
| Export correctness | Effects match preview; A/V in sync; correct fps |
| 4K zoom sharpness | 200% zoom exported from the 4K original visibly sharper than from the proxy |
| Screen capture locked to playback | After removing any constant offset, p95 error ≤ **1 frame** (~33 ms at 30 fps), including around a cut and after pause/resume; playback stays smooth while capturing |

If a target is missed, **don't stop**. Find out why (profile it), try one or two obvious fixes (precomputed masks, viewer-size preview, proxies, a fixed sync offset), and report what would make it pass.

## 8. Deliverables

1. **The prototype repo** (Xcode project), with step-by-step commits.
2. **`SPIKE_REPORT.md`** in the repo root containing:
   - Hardware and file details (§4)
   - All filled tables (§6) and the go/no-go results (§7)
   - **Recommendations:**
     - proxy default: *Auto / Always / Never* for >1080p sources, and **ProRes Proxy vs HEVC**
     - background blur approach: live quality level vs precomputed masks (and at what mask resolution)
     - preview render size (full canvas vs viewer size)
     - H.264 vs HEVC for export
     - **how to sync screen capture to playback** (which clocks/timestamps to use, any fixed offset needed)
   - **Gotchas and lessons** for the real build (threading in `AVVideoCompositing`, pixel buffer formats, colour spaces, seek behaviour, Vision costs, ScreenCaptureKit timing, anything surprising)
   - **Anything in the design that should change** based on what you learned
3. **`NOTES.md`**: the running log of surprises (can be rough).
4. A short **summary** in plain words: does the approach work, what's the main risk, what to do differently.

The author will copy `SPIKE_REPORT.md` into the Video Editor project, so it sits next to the requirements and design docs.

---

## 9. Technical pointers (to save time)

- **Custom compositor:** implement `sourcePixelBufferAttributes`, `requiredPixelBufferAttributesForRenderContext` (use `kCVPixelFormatType_32BGRA` or a bi-planar YUV format; note which is faster), `renderContextChanged(_:)` and `startRequest(_:)`. `startRequest` is called on AVFoundation's threads, so **render on your own serial queue**, keep it thread-safe, and always finish or cancel every request. Implement `cancelAllPendingVideoCompositionRequests`.
- **Instructions:** pass per-frame data (zoom amount, title position, blur on/off) via a custom `AVVideoCompositionInstructionProtocol` object or a thread-safe shared state the compositor reads. For the spike, shared state is fine. For the real app, instructions (built from the model) will be the way.
- **Zero-copy:** use `CVMetalTextureCache` to wrap pixel buffers as Metal textures. Create **one** `CIContext(mtlDevice:)` and reuse it. Never create contexts per frame.
- **Colour:** check that preview and export colours match (Rec.709). Mismatched colour spaces between `CIContext` and output buffers are a classic source of washed-out exports.
- **Vision:** reuse the `VNSequenceRequestHandler` and the request object across frames. Run segmentation on a **downscaled** frame (e.g. 512–768 px wide); the mask is upscaled anyway. Consider running it every frame vs every 2nd frame with interpolation, and measure.
- **Seeking:** exact seeks on long-GOP files (typical camera H.264/HEVC) are what proxies are meant to fix. Note the source GOP length. Intra-frame ProRes should seek almost instantly.
- **Export:** `AVAssetReaderVideoCompositionOutput` takes your `AVVideoComposition`, so the export uses exactly the same compositor. Set `alwaysCopiesSampleData = false`. Use `AVAssetWriterInput` with `expectsMediaDataInRealTime = false`.
- **4K original vs proxy swap:** keep a tiny "edit list" (array of source time ranges). Build the composition from it against either the proxy file or the original file. Same edit list, different media. That mirrors the real design.
- **Screen capture (Step 9):** `SCShareableContent` → `SCContentFilter` (the preview window, or a display) → `SCStream` with an `SCStreamConfiguration` (size, `minimumFrameInterval` for 30/60 fps, pixel format). Frames arrive as `CMSampleBuffer`s with presentation timestamps on the **host clock**. Note that ScreenCaptureKit only delivers frames when screen content changes, so expect gaps on static content (fine here, because the timecode changes every frame). Write with `AVAssetWriter` (`expectsMediaDataInRealTime = true`). For playback timing, the `AVPlayer`'s `currentItem.timebase` can be read against the host clock (`CMClockGetHostTimeClock()`), which gives a clean mapping between "player time" and "capture time".
- **Measuring:** `os_signpost` intervals around compositing, Vision, seeks and capture callbacks show up directly in Instruments. Also log to the console so numbers can be pasted into the report.

---

## 10. After the spike

The author reviews the report. The findings feed back into the design doc (proxy default and format, blur approach, preview size, capture sync method). The real build then starts with **M1: core data model + operations + persistence** (plain Swift with unit tests, no UI).
