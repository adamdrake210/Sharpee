# NOTES: running log of surprises

Rough, chronological. The polished version goes in SPIKE_REPORT.md.

## Environment (2026-11-24)
- MacBook Pro, Mac17,2, **Apple M5**, **24 GB** RAM, **macOS 26.3.1** (25D2128)
- Xcode 26.6 (17F113), Swift 6.3.2
- Signing: only a "Developer ID Application" identity is available (no Apple Development cert).
  It's used to sign the local build. A stable signature matters because the Screen Recording
  permission (Step 9) is tied to the code signature; ad-hoc builds lose the grant on every rebuild.

## Test files
There's no raw 30-minute or 4K footage on disk. Adam records into Descript (webcam or iPhone via
Continuity Camera, plus a Rode USB mic). Descript is a web app in an Electron shell and uploads
originals to its cloud. Locally it only keeps cached renders in Chromium storage
(`~/Library/Application Support/Descript/Partitions/descript2/File System/`, opaque file names,
1080p30 H.264 ~13.8 Mbps; their durations match the finished exports exactly).

So the test files were built from Adam's iPhone originals:

| | A | B |
|---|---|---|
| Path | `~/Movies/spike_test/A_1080p_hevc_hlg.mov` | `~/Movies/spike_test/B_4k_hevc_hlg_upscaled.mov` |
| How made | 14 iPhone 16 clips joined without re-encoding by **AVFoundation passthrough export** (`scripts/join_clips.swift`); the first ffmpeg-joined version was broken, see Step 2 | A upscaled (Lanczos) and encoded with `hevc_videotoolbox` |
| Duration | 30:38 (1838 s), ~55,140 frames | 30:38 |
| Video | HEVC Main 10, 1920×1080, 30 fps, yuv420p10le | HEVC Main 10, 3840×2160, 30 fps, p010 |
| Colour | **HLG HDR, BT.2020** | same (tags copied) |
| Video bitrate | 8.5 Mbps | 23.4 Mbps (asked for 35M; VideoToolbox treats it loosely) |
| GOP | keyframe every ~0.92 s (28 frames), `IBBBP…`, B-frames, **open GOP** (10.6% of frames are leading frames) | keyframe every 1.0 s (30 frames), `IPPP…`, **no B-frames** |
| Audio | AAC-LC 48 kHz stereo, 94 kbps | copied |
| Size | 1.98 GB | 5.37 GB |

**Surprise 1: the iPhone footage is HDR (HLG / BT.2020 / 10-bit), not Rec.709 SDR.** The brief
assumes Rec.709. Output is SDR 1080p, so something must tone-map HLG→SDR, and preview and export
must do it identically. Candidates: let AVFoundation convert (compositor `supportsHDRSourceFrames
= false`, the default) or take HDR frames and tone-map in Core Image ourselves. To measure.

**Caveat: B is synthetic.** Its decode cost is realistic (4K HEVC 10-bit) but it has no real 4K
detail, so the "200% zoom from 4K is sharper" test can't show a real gain. If Adam later records
real 4K (iPhone 4K30 HEVC is ~40–50 Mbps, longer GOP), rerun Step 8.

## Log

### Step 1: custom compositor playback
- Project file hand-written (Xcode 16+ "synchronized folder" format, objectVersion 77), so no
  per-file project edits. Xcode needed `xcodebuild -runFirstLaunch` before it could build.
- `AVMutableVideoComposition` is **deprecated in macOS 26** in favour of
  `AVVideoComposition.Configuration`. Still works; the real app should use the new API.
- With `supportsHDRSourceFrames = false`, AVFoundation hands the compositor **BGRA frames already
  tone-mapped to Rec.709** (primaries/transfer tagged 709; oddly the YCbCr matrix attachment is
  still tagged 2020, harmless for RGB). The output looks right (natural skin tones, no washed-out
  look). This is the cheapest HDR→SDR path, and it's identical for preview and export because
  export goes through the same video composition.
- `nominalFrameRate` of A is 30.002 (joining clips left tiny gaps), so the frame duration is
  snapped to the nearest standard rate (1/30).
- Zero-copy: `CIImage(cvPixelBuffer:)` + `CIRenderDestination(pixelBuffer:)` on IOSurface-backed
  buffers wrap them as Metal textures with no copy, which is what CVMetalTextureCache would give
  us. An explicit texture cache only matters once we write raw Metal kernels.
- `cancelAllPendingVideoCompositionRequests`: the common sample pattern
  (`queue.sync { cancel = true }`) waits for the queued frames it's meant to skip. A lock-protected
  flag set immediately avoids that.
- The terminal running Claude Code has no Screen Recording permission, so it can't screenshot the
  window. Added `-snapshot <png>` to dump an exact composed frame instead.
- **First numbers (A, 1080p HEVC HLG, plain playback, 20 s from 5:00):** 619 frames in 20.5 s =
  30.1 fps, **0 dropped**, compositor **1.03 ms median / 3.07 ms p95** (max 8.6), CPU ~10%,
  memory ~200 MB. The compositor time includes waiting for the GPU.
- **Bug found by Adam (black picture, audio fine, fps 0): the compositor must never fail a request
  just because there's no source frame.** File A's first video frame is at **0.043 s** (HEVC with
  B-frames has a reordering delay, so the first PTS isn't 0). At t=0 and t=1/30 the compositor gets
  `sourceFrame == nil`. I finished those requests with an error, which made AVPlayer log
  `CustomVideoCompositor err=-12784` and **stall for good**: item status readyToPlay, `play()` leaves
  rate 0, no frames, no error on the item. My scripted benchmarks hid it because they seek to 5:00
  first. Fix: render black for missing source frames. Lesson for the real app: gaps, segment edges
  and odd first timestamps are normal, and the compositor must always produce *a* frame.
- The first "fix" attempt (layer-hosting `NSView` instead of an `AVPlayerLayer` backing layer) was a
  red herring, but it's kept because layer-hosting is the documented-safe way to host AVPlayerLayer.
- Added `-play YES` (press play with no seek, log state after 4 s) and item status/error-log
  logging. stdout is now flushed per line so logs survive the process being killed.

### Step 2: scrubbing and random seeks
- Scrub uses Apple's "chase time" pattern (QA1820): at most one seek in flight, only the latest
  slider position is kept and started when the current seek completes. Firing a seek per mouse-move
  makes AVPlayer cancel almost all of them.
- Seek latency is timed two ways: seek call → completion handler, and seek call → **our compositor
  finished the exact target frame**. Completion fires *before* the frame is rendered (median ~7.7 vs
  ~10.9 ms), so for "is it on screen" the rendered-frame time is the honest number.
- Seek targets use a fixed seed (SplitMix64, seed 42), so A, B and the proxies get the same times.
- **Frame accuracy verified independently**: `scripts/verify_seek.py` saves the composed frame after
  an exact seek and SSIM-compares it with ffmpeg's frames T-3…T+3 (expected = last frame with
  pts <= T). All 5 checked targets are EXACT, with a clean symmetric peak at offset 0.
- **Big surprise: my ffmpeg-joined test file broke exact seeking on ~11% of frames.** iPhone HEVC
  uses **open GOPs**: after each keyframe, in decode order, come ~3 "leading" frames that are
  *displayed before* it and reference the previous GOP. In the ffmpeg-joined file, exact seeks to
  those frames gave `sourceFrame == nil` (black), and `AVAssetImageGenerator` with zero tolerance
  said **"Cannot Decode"**. Whether it worked depended on the decoder's prior state, so the first
  50-seek run showed 50/50 purely by luck. The **original iPhone files decode leading frames fine**,
  so the culprit was ffmpeg's MOV muxer writing the sync-sample tables in a way AVFoundation won't
  seek from. Rebuilt A with an AVFoundation passthrough export (2.8 s for 30 min) and the problem
  disappeared. (The broken file is kept as `~/Movies/spike_test/A_ffmpeg_concat_BROKEN.mov`.)
  **Lessons for the real app:** (1) files that went through third-party remuxers can be subtly
  unseekable in AVFoundation, so the import step should check, or normalise via AVFoundation;
  (2) the compositor must survive nil source frames (it renders black and logs it);
  (3) frame-exactness needs an independent check, not just "a frame arrived".
- **Results on A (1080p HEVC 10-bit HLG, open GOP of 28, paused, 50 exact seeks, 3 runs):**
  - to rendered frame: **median 10.1–10.9 ms, p95 13.2–18.3 ms**, max 124–150 ms
  - the max is always the **first (cold) seek, ~130 ms**; the other 49 have median 10.8 ms, p95 13.2 ms, max 13.8 ms
  - completion handler: median ~7.7 ms, p95 10–14 ms
- **Scrub (simulated 60 Hz drag over 60 s of video in 3 s):** ~**56 distinct frames/s** while
  dragging; release → exact frame 5–22 ms. Should feel instant (Adam to confirm by hand).
- The M5's hardware HEVC decoder is fast enough that even a 28-frame GOP doesn't hurt exact
  seeks: decoding up to ~27 frames to reach the target costs ~10 ms. Long-GOP sources may not need
  proxies for seeking at 1080p. (4K is Step 8.)
- Plain playback re-measured on the new A: 29.9 fps, 0 dropped, compositor 2.3 ms median / 5.7 ms
  p95, CPU 29% (higher than the 10% in Step 1; run-to-run variance on a busy machine, to watch).

### Step 3: 111% eased zoom
- Zoom is stored as **toggle events keyed to composition time** (`EffectsState`), and the zoom for a
  frame is a pure function of its composition time. So playback, scrubbing and export all agree,
  and toggling mid-animation continues from the current value (no jump). This is the shape the real
  model should have: effects are data on the timeline, not UI state.
- Ease-in is quadratic (p²) as the brief says. For a zoom, ease-in-out might look nicer; it's a
  one-line swap. Adam to judge by eye.
- **Single resample:** fill-scale × zoom is one Lanczos scale (`CILanczosScaleTransform`), then
  centre and crop. For 1080p sources at 100% the Lanczos step is skipped entirely (scale = 1).
- When paused, AVPlayer doesn't re-ask the compositor for a frame because *our* state changed.
  Re-assigning a `mutableCopy()` of the item's `videoComposition` forces a re-render of the current
  frame. (The real app will need this for every effect edit while paused.)
- **Results (A, 20 s from 5:00, 30 fps, all 0 dropped):**

  | | compositor median / p95 / max | CPU | memory max |
  |---|---|---|---|
  | plain | 1.71 / 2.90–3.11 / 6–9 ms | 11–12% | ~202 MB |
  | zoom held at 111% | 2.73–2.92 / 6.2–6.4 / 17–21 ms | 14–15% | ~261 MB |
  | zoom toggling every 1 s | 2.36–2.56 / 5.7–6.4 / 14–60 ms | 13–14% | ~357 MB |

  So Lanczos at 1080p costs ~1–1.2 ms/frame. Slowest frames are the first few after load or after
  the first toggle (Core Image compiling/caching the Lanczos kernel); the one-off 48–60 ms maxima
  didn't reproduce. Everything is far inside the 33 ms budget.
- Memory rises with zoom because Core Image keeps intermediate textures for each new output size.
  In a 60 s toggling run it **plateaued at ~356 MB, then fell to ~293 MB**. Bounded, not a leak.
  Worth watching once blur adds more intermediates.
- Gotcha: in zsh, `$APP $flags` with `flags="-zoom YES"` passes one argument (zsh doesn't
  word-split), and the app then never quit. Pass benchmark flags literally.

### Step 4: Title overlay
- The title is laid out with **Core Text** (`CTLine` from an `NSAttributedString`), drawn white on a
  55% black rounded box into a BGRA bitmap, then copied once into an **`MTLTexture`**. The
  compositor wraps that texture as a `CIImage`, so each frame only composites, with no text
  layout and no upload. It's re-rendered only when the text changes (`EffectsState.setTitle`).
- Gotcha: `CIImage(mtlTexture:)` is upside down. Metal stores the top row first and Core Image
  treats row 0 as the bottom, so it needs `.oriented(.downMirrored)`.
- Position is the title's **centre in normalised canvas coordinates, top-left origin** (the
  UI/mouse convention). It's converted to Core Image pixels (bottom-left origin) only in the
  compositor. The offset is rounded to whole pixels, so the text is copied 1:1 and never
  resampled (crisp). The title is not zoomed: it's a graphic layer over the zoomed video.
- Dragging: mouse point → `AVPlayerLayer.videoRect` (the letterboxed rectangle the video really
  occupies) → 0–1. Hit-testing uses the same normalised rectangle. The grab offset is kept so the
  title doesn't jump under the cursor. This is independent of window size and Retina scale.
- Shown for composition time 10 s ..< 20 s.
- **Results (A, 1080p):**
  - First title render: **27–52 ms** (one-off: font loading and Metal setup). Text edits after
    that: **0.3–1.3 ms**.
  - Drag while paused, 60 moves (`-dragtest`): move → new composed frame **median 1.2–1.3 ms,
    p95 ~3 ms, max 4.4 ms**. Re-assigning the video composition is a cheap way to re-render.
  - Playback (9 s, 30 fps, 0 dropped in every run):

    | | compositor median / p95 | CPU | memory max |
    |---|---|---|---|
    | no title (0:30–0:39) | 1.62–1.73 / 3.5–4.0 ms | 12–13% | ~205 MB |
    | title (0:10–0:19) | 1.87–1.93 / 4.0–4.3 ms | 12–13% | ~205 MB |
    | zoom only | 2.90–3.10 / 6.9–7.7 ms | 14–15% | ~252 MB |
    | zoom + title | 2.93–3.19 / 6.6–7.4 ms | 14–16% | ~251 MB |

    The title costs **~0.2–0.3 ms/frame**, within run-to-run noise, and no extra memory.
- Gotcha (Adam testing): a `TextField` in the main window took keyboard focus for good, so
  Space and Z (plain-key `.keyboardShortcut`s) typed into it instead of playing or zooming. The
  title editor moved into a popover that commits on Enter. The real app needs deliberate focus
  handling: transport shortcuts must work unless a text field is actually being edited.
- Adam also saw the title render as something like `<…UUID 0x…>` and very wide. I couldn't
  reproduce it: a launched app logs `[title] rendered "Why Czech is hard"`. It probably came
  through the old text field binding; to recheck after the popover change.

### Step 5: Background blur (Vision)
- Pipeline per frame:
  1. `VNGeneratePersonSegmentationRequest` (one request per quality level, one
     `VNSequenceRequestHandler`, both reused) on the source frame gives an 8-bit mask.
  2. The mask is mapped onto the canvas exactly like the frame (same fill + zoom, bilinear).
  3. The *canvas* is blurred (`clampedToExtent` + Gaussian σ 20 in canvas px) and blended
     with `CIBlendWithMask`.

  Blurring after zoom on the 1080p canvas keeps the cost independent of source resolution
  (matters for 4K).
- **Gotcha: Vision's masks are 4:3 for a 16:9 frame** (`.fast` 256×192, `.balanced` 512×384,
  `.accurate` 2016×1512). The mask covers the whole frame, squashed. Scaling it uniformly put the
  sharp area above the head. Fix: stretch x and y separately to the frame size before anything else.
- `.fast` edges are visibly blocky, with a halo at the shoulders. `.balanced` is softer.
  `.accurate` and the 512-px precomputed masks look the same and are clean (hair included).
  Snapshot grid: `~/tmp/blur_grid.png`.
- **Playback, A from 5:00, 20 s, quiet machine (2 runs each):**

  | blur | compositor med / p95 | mask (Vision) med | fps / dropped | CPU |
  |---|---|---|---|---|
  | off | 1.6 / 3.8–3.9 ms | – | 30 / 0 | 13–14% |
  | `.fast` | 7.5–7.8 / 11.6–12.1 ms | 4.0–4.1 ms | 30 / 0 | 20–23% |
  | `.balanced` | 15.8–16.1 / 18.4–19.4 ms | 12.4 ms | 30 / 0 | 31–32% |
  | `.accurate` | 41.6–42.7 / 47.6–48.5 ms | 38.3–39.3 ms | **23.3–23.9 / 113–125 dropped** | 37–39% |
  | precomputed (512 px) | 3.4 / 7.6–8.0 ms | 0.21 ms (decompress) | 30 / 0 | 16–17% |

  The blur and blend themselves cost ~2 ms; the rest is Vision.
- **`.accurate` misses real time live** (~38 ms > 33 ms frame budget). Fixes tried:
  1. Downscaled Vision input (768 and 512 px wide): **no change** (38 ms). Vision resizes
     every input to its own fixed model size, and `.accurate` returns a 2016×1512 mask
     whatever the input size.
  2. **Async Vision** (`-asyncvision YES`): Vision runs on its own queue and the compositor uses
     the newest finished mask without waiting. 30 fps, 0 dropped, compositor 3.1–3.3 ms, **but
     the mask lags the picture by a median of 3–4 frames (p95 6, max 10–11)**. That's more than
     Vision's 38 ms, because AVPlayer composes frames ahead of display, so several frames share
     one mask. With zoom + title on a busier machine the lag was median 6 / p95 12. On a moving
     head that's a visible halo. OK as a fallback for preview, not for export.
  3. Pinning Vision's compute device (`-visiondevice`, macOS 14+ `setComputeDevice`): the
     default is effectively the **Neural Engine** (ANE 35 ms vs default 32 ms). GPU was ~2× slower
     (70 ms, and oddly stored only 8 masks; not investigated further). CPU was too slow to finish
     a 15 s test in 5 minutes.
- **Precomputed masks** (`.accurate`, read through a plain AVFoundation video composition so
  the HLG tone mapping matches playback, then scaled to 512×288 and LZFSE-compressed in memory):
  - 3 minutes (5,401 frames), 1 worker: **29.4 frames/s = 0.98× real time** (184 s), Vision
    32 ms/frame.
  - 3 workers in parallel (own reader + handler each): **37.1 frames/s = 1.24×** (146 s). Each
    Vision call slows to ~79 ms, so the Neural Engine is shared, not idle. 2 workers on 40 s gave
    1.19×, 3 gave 1.40×. A 30-min file would take ~25–30 min to precompute.
  - Storage: **~5 KB per mask compressed** (raw 144 KB). **3 min = 28 MB** (raw would be
    800 MB), so 30 min ≈ 280 MB in memory or on disk. Mask lookup + decompress at playback:
    0.2–0.5 ms.
  - Keyed by **source time**, with composition → source time mapped through the edit list
    (`EffectsState.sourceTime`), so cuts don't invalidate masks.
  - Precomputing in the background while playing (blur off): playback stayed at 30 fps,
    0 dropped.
- **All effects (zoom + title + blur), 0:08–0:23. Machine busy (a VM using ~26% CPU plus a
  second copy of the app), so absolute numbers are higher than the quiet runs above. GPU % is
  whole-GPU utilisation from the IORegistry:**

  | | compositor med / p95 | mask med | fps / dropped | CPU | GPU | mem |
  |---|---|---|---|---|---|---|
  | plain (title only in range) | 2.2 / 3.3 ms | – | 30 / 0 | 30% | 18% | 205 MB |
  | zoom + title | 4.3 / 6.1 ms | – | 30 / 0 | 37% | 33% | 252 MB |
  | + `.fast` | 14.5 / 19.0 ms | 8.2 ms | 30 / 0 | 52% | 37% | 295 MB |
  | + `.balanced` | 22.2 / 33.3 ms | 17.1 ms | 30 / 0 | 56% | 34% | 308 MB |
  | + `.accurate` | 36.6 / 39.0 ms | 33.0 ms | 26.9 / 38 dropped | 31% | 25% | 283 MB |
  | + `.accurate` async | 6.6 / 9.7 ms | 0.05 ms | 30 / 0 (lag med 6 frames) | 62% | 50% | 357 MB |
  | + precomputed | 7.0 / 10.1 ms | 0.5 ms | 30 / 0 | 51% | 36% | 380 MB |

  `.balanced`'s p95 hits 33 ms under load, so it's on the edge with other work running.
- Takeaway so far: **precomputed `.accurate` masks are the best option**: best quality, cheapest
  playback, deterministic for export. Use live `.balanced` (or `.fast`) until the masks are ready.
- **Blur strength slider (Adam's request):** even `.balanced` looked too blurry to Adam. The
  quality level only sets mask precision; strength is a separate Gaussian sigma (0–60 canvas px),
  now on a slider, with the default lowered from 20 to 10. **The cost doesn't depend on radius**
  (`.balanced` 14.0–14.8 ms median at radius 4, 20 and 60), because Core Image downsamples
  internally for large blurs. So the real app can expose strength freely. Adam prefers
  `.balanced` quality.

### Step 6: Split, delete, rebuild
- Edits change only the edit list (`segments`). `S` splits the segment under the playhead; `D`
  deletes the 2 s after it (split at t and t+2, drop what's between). Then the composition is
  rebuilt from scratch, swapped in as a **new `AVPlayerItem`** (an item's asset can't change),
  and the player seeks back to the cut, playing again if it was. Cut times are snapped to the
  frame grid.
- **Rebuild time** (build composition + video composition, then create and swap the item):
  **0.17–0.22 ms** for one cut. It grows linearly with segments: 16 → 0.8–1.3 ms,
  97 → 1.3 ms, 172 → 1.7–1.9 ms, **257 segments → 2.2–2.3 ms**. Target ≤ 50 ms: **pass by
  ~20×**.
- **Edit → first composed frame at the cut:** 128–244 ms for the first edit (cold), then
  **19–70 ms**. While playing, the viewer sees **a 68–173 ms freeze** (last frame before →
  first frame after) per edit, then 30 fps with 0 dropped. The new item restarts decoding from
  the keyframe before the cut. A real app wanting no visible hiccup could pre-build the next
  item on a second AVPlayer and swap layers when it's ready (not tried).
- **Correctness:** after deleting [1:00, 1:02), composition 1:00.000 → source 1:02.000 and the
  composed frame is **pixel-identical** (SSIM 1.000) to source 1:02 rendered from the uncut
  timeline. Frames before the cut are identical too.
- **Playing across a cut:** frames 59.967 → 60.000 → 60.033 evenly spaced, **0 dropped**,
  compositor max 3.6–9.5 ms. AVFoundation pre-rolls the second segment's decoder itself.
- Effects keyed to composition time (zoom toggles, title 0:10–0:20) stay put on the timeline
  when content before them is deleted, i.e. they slide onto different footage. Blur masks are
  keyed to source time, so they follow the footage. **The real model should anchor effects to
  clips/source ranges**, not to absolute timeline time.
- **Big gotcha: AVFoundation's HDR→SDR conversion makes the first frame(s) of every new
  `AVPlayerItem` washed out.** Average luma ~181 against ~156–160 for the same frame rendered
  normally. One frame after each edit (a visible flash), three frames after the first load.
  It's deterministic. Waiting for `readyToPlay` before seeking didn't help (~100 ms wait, still
  bright). It isn't time-based: it's the first frame(s) out of each new decode/convert pipeline.
  - Fix: **tone-map HDR ourselves.** The compositor says `supportsHDRSourceFrames = true` and
    `supportsWideColorSourceFrames = true`, and asks for 10-bit `x420` source buffers. The
    video composition has **no** colour properties set; with them set to 709, AVFoundation
    still converted, and still showed the flash. The compositor then gets the raw
    HLG/BT.2020 frames and converts them in Core Image: `CIImage(cvPixelBuffer:)` reads the
    HLG tags, `CIToneMapHeadroom` (source headroom from `contentHeadroom`, fallback 4.93) maps
    to SDR, and it renders into the Rec.709 output. Output buffers are tagged 709 explicitly.
  - Result: **no bright frames** (luma identical from frame #0), look very close to
    AVFoundation's (slightly warmer and more saturated; average luma 166 vs 160), **+0.8 ms per
    frame** (plain playback 2.1 vs 1.2 ms median). It's a pure function of the pixels, so it's
    the same for preview and export. **Now the default**; `-owntonemap NO` restores
    AVFoundation's path. Steps 1–5 numbers were measured with AVFoundation's tone mapping.
  - Lesson for the real app: **own the HDR→SDR conversion.** AVFoundation's is a black box
    with state.
- Bug found on the way: `Stats.expectFrame` was nonisolated, so its `start` closure (a seek)
  ran on a background thread, and AVPlayer called that seek's completion handler
  *synchronously* on the same thread for a freshly swapped item. `MainActor.assumeIsolated`
  then trapped. Made `expectFrame` `@MainActor`. Lesson: AVPlayer completion handlers can run
  inline on the caller's thread.
- Benchmarks at the end of this step ran with the VM using ~24% CPU (see Step 5 note).

### Extra (Adam's request): test timeline
- Not in the brief (timeline UI is out of scope). Added because cuts are impossible to check
  without one. Minimal: ruler, film strip per kept segment, yellow cut markers, red playhead,
  click/drag to scrub (same chase-time seeking), pinch / ⌘-scroll to zoom around the mouse,
  scroll to pan, a log-scale zoom slider from **2 s to the whole 30 min** across the width,
  "Fit", and auto-paging when the playhead runs off the edge during playback.
- AppKit `NSView` + Core Graphics, not SwiftUI: we need pinch and scroll-wheel events, and
  drawing a few dozen CGImages per refresh is trivial. It polls at 60 Hz and redraws only when
  something visible changed.
- Each segment is drawn on its own, clipped to its span, with tiles starting at the segment's
  first frame. The tile right after a cut always shows the first frame after the cut, so cuts
  are visible in the pictures as well as the markers.
- **Thumbnails** (`AVAssetImageGenerator`, keyed by source time like the masks, `forceSDR`):
  - Coarse tier, one per 2 s of source, with ±1 s tolerance (keyframes only):
    **919 thumbnails for the 30-min file in 4.6–6.2 s (150–200/s)**, in the background after
    loading.
  - Gotcha: the generator returns **16-bit-per-channel** images for the 10-bit HDR source
    (166 KB per 192×108 thumbnail, 152 MB total). Redrawing each into 8-bit sRGB on arrival:
    **76 MB**. The real app should store thumbnails compressed on disk (JPEG/HEIC) rather than
    all in RAM.
  - Exact-frame tier (zero tolerance) for the visible range once a tile covers < 1 s:
    **~8–9 ms per thumbnail**. Has to decode from the previous keyframe; LRU cache of 600.
- **Cost:** timeline redraw **0.9–1.5 ms median, p95 1.4–2.5 ms** at every zoom level
  (1832 s, 600, 120, 30, 10, 4, 2 s), ~55 redraws/s while playing, and **playback 30 fps with 0
  dropped** throughout, including while exact thumbnails were being generated.
- Can't screenshot the window (no Screen Recording permission), so `-timelinesnapshots <dir>`
  renders the view itself to PNG (`cacheDisplay`).

### Step 7: Export to 1080p
- `Exporter`: `AVAssetReader` on the composition (built fresh from the edit list), with
  `AVAssetReaderVideoCompositionOutput` (our video composition, so AVFoundation instantiates
  `MetalCompositor` for the export exactly as for playback, `alwaysCopiesSampleData = false`)
  and `AVAssetReaderAudioMixOutput` (PCM 48 kHz stereo). Into `AVAssetWriter` (.mov): H.264
  High or HEVC, 1920×1080, 18 Mbps average, keyframe every 2 s, Rec.709 colour tags, AAC
  192 kbps 48 kHz, `expectsMediaDataInRealTime = false`. Video and audio pull in parallel on
  their own queues via `requestMediaDataWhenReady`.
- Test edit (`-exporttest` / `-testedit`): delete [1:00, 1:02), zoom on 0:30–0:40,
  1:30–1:40 and 20 s every 5 min after that, title 0:10–0:20, blur `.balanced` radius 10.
- First check (90 s): **2.77× (H.264) and 2.97× (HEVC) real time with live `.balanced` blur**,
  17.6–17.8 Mbps, exact 30/1 fps, 2,700 frames, audio and video both start at 0 and last
  90.000 s. The compositor (11.4 ms median, of which Vision 8.6 ms) is the bottleneck: frames
  are composed one at a time.
- **A/V sync:** cross-correlating export audio with source audio
  (`scripts/av_offset.py`) gives **0.00 ms offset, correlation 1.000**, before the cut
  (0:30, 0:55 → source 0:30, 0:55) and after it (1:05, 1:25 → source 1:07, 1:27). Video after
  the cut maps the same way (Step 6), so A/V stay locked across cuts.
- **Big colour gotcha: `CGColorSpace(name: .itur_709)` ≠ CoreVideo's "709" tags.**
  - Symptom: an exported frame decoded by ffmpeg (pure YUV→RGB maths) averaged luma 151, while
    the "same" preview snapshot said 167, and our app re-reading the export showed 179.
  - The cause was two separate mistakes:
    1. The PNG snapshots went through Core Image, which re-encoded the colours on the way out.
       They now dump the buffer's exact bytes.
    2. The compositor rendered into `CGColorSpace.itur_709`, but buffers tagged 709/709/709 are
       interpreted by CoreVideo/Core Image as Apple's "HDTV" ICC profile (effectively a
       ~1.96 display gamma). So every frame through the compositor got brighter. An SDR
       file passed through came out at luma 165 instead of 149 (PSNR 24 dB).
  - Fix: render into `CVImageBufferCreateColorSpaceFromAttachments(709 tags)`. The same SDR
    file now passes through at 151.9 vs 149.4 (**PSNR 39.7 dB**, the residual being 4:2:0/range
    rounding). Preview and export were already *consistent* with each other before the fix
    (same buffers, same tags), but the compositor wasn't neutral, which would have shifted the
    colour of SDR proxies (Step 8) and of anything run through it twice. `-outspace cg709`
    restores the old behaviour.
  - Also: our HLG tone mapping now only applies to HDR-tagged buffers (HLG or PQ); SDR sources
    pass through.
  - With the fix, **preview vs export (raw buffer vs ffmpeg decode of the H.264 file): PSNR
    38.7–39.1 dB, SSIM 0.994–0.995, luma within ~2.4 levels** at 0:15 (title + blur), 0:35
    (zoom + blur), 1:01 (after the cut) and 1:20.
  - Our tone mapping vs AVFoundation's, both through the fixed colour space: average luma 140
    vs 131. Ours is slightly brighter and warmer; both look natural.
  - Lesson for the real app: build colour spaces from the CoreVideo tags, never from
    `CGColorSpace` names, and test pass-through on an SDR file (identity) as a unit test.
- **Export benchmarks (A, 1080p, test edit, 18 Mbps).** Machine not quiet: the VM used 23–66%
  CPU and `kernel_task` hit ~100% once (thermal management) during these runs.

  | Export | Blur | Codec | Wall time | Real-time factor | Size | Compositor med (mask) | CPU / GPU |
  |---|---|---|---|---|---|---|---|
  | 5 min | `.balanced` live | H.264 | 112–117 s | **2.57–2.67×** | 676 MB | 11.5 ms (8.7–9.3) | 54–56% / 26–49% |
  | 5 min | `.balanced` live | HEVC | 167–222 s | **1.35–1.80×** ✗ | 677 MB | 13–25 ms (9.8–20.7) | 66–79% / 19–31% |
  | 5 min | off | H.264 | 34.8 s | **8.63×** | 681 MB | 1.4 ms | 59% / 10% |
  | 5 min | off | HEVC | 34.9 s | **8.59×** | 681 MB | 1.3 ms | 81% / 53% |
  | 5 min | precomputed | H.264 | 34.8 s | **8.63×** | 676 MB | 3.4 ms (0.19) | 92% / 64% |
  | 5 min | precomputed | HEVC | 35.2 s | **8.52×** | 677 MB | 2.2 ms (0.19) | 90% / 58% |
  | 30 min (1836 s, 55,079 frames) | `.balanced` live | H.264 | 609 s | **3.01×** | 4.16 GB | 11.2 ms (8.6) | 47% / 27% |
  | 30 min | `.balanced` live | HEVC | 933 s | **1.97×** ✗ (just) | 4.17 GB | 11.8 ms (9.0, p95 31.6) | 65% / 26% |

  Precomputing the masks for those 5 min (3 workers, `.accurate`) took 230 s (1.33× real time),
  35.6 MB compressed.
- **Takeaways:**
  - Without live Vision, export is **~8.6× real time** for both codecs. That's the
    decode/encode pipeline limit, since the compositor only needs 1.3–3.4 ms per frame.
  - **Live Vision during export is the bottleneck**: with H.264 ~2.6–3.0× (passes). With HEVC,
    Vision slows down badly (mask median 8.7 → 20.7 ms, p95 ~31 ms), presumably contention
    between the HEVC encoder and Vision's Neural Engine/GPU work. That gives 1.35–1.97×, which
    misses the 2× target. The HEVC encoder alone is fine (8.6×).
  - **Fix: precomputed masks** (needed anyway for `.accurate` quality): **8.5× either codec**,
    and the export uses exactly the masks the preview used. The real app should export from
    cached masks and compute any missing ones before or while exporting.
  - Output sizes match the 18 Mbps target (18.0–18.2 Mbps). HEVC brings no size win at a fixed
    bitrate; it would at a lower bitrate for the same quality (not measured).
- Exported files are in `~/Movies/spike_test/exports/`. Adam checked them in QuickTime (2026-11-25);
  the two 30-min files were then deleted.

### Step 8: 4K (file B) direct vs proxies

Machine: Docker Desktop's VM still running (Adam needs it), at ~25% CPU, so the numbers are
from a lightly loaded machine.

- **Proxies** (`Proxy.swift`): AVAssetReader decodes to 10-bit 4:2:0, and AVAssetWriter at
  1920×1080 lets VideoToolbox scale. Audio packets are copied untouched. **The proxies keep
  HLG / BT.2020 10-bit colour**, so the compositor tone-maps them exactly like the original.
  Preview from a proxy then matches export from the original (same-frame snapshots: brightness
  within 0.3 levels, and visually the same). An SDR proxy would go through a different
  tone-mapping path than the export.
  - ProRes 422 Proxy (comes out 4:2:2 10-bit): **110.8 s for 30.6 min = 16.6× real time,
    9.87 GB = 19.3 GB/hour**. CPU 74%.
  - HEVC Main10, 8 Mbps, keyframe every 0.5 s, no B-frames: **231.5 s = 7.9× real time,
    1.89 GB = 3.7 GB/hour**. CPU 56%.
  - Timestamps are copied, so the same edit list (source times) works on any of the three
    files. Switching preview media is just "load other file, rebuild, seek".
- **Playback, all effects** (20 s from 0:08: zoom 111% on, title visible 0:10–0:20, live
  `.balanced` blur radius 10):

  | Preview media | fps / dropped | compositor ms med / p95 | mask ms | CPU / GPU | mem |
  |---|---|---|---|---|---|
  | 4K original direct | 30.1 / 0 | 20.1 / 28.1 | 12.6 | 57% / 40% | 456 MB |
  | ProRes proxy | 30.1 / 0 | 16.3 / 21.3 | 12.4 | 61% / 22% | 413 MB |
  | HEVC proxy | 30.1 / 0 | 16.3 / 20.8 | 12.4 | 64% / 19% | 422 MB |

  **Surprise: 4K direct is smooth on the M5**, even with live blur. The 4K frame costs about
  +4 ms in the compositor (Lanczos from 3840×2160) and doubles GPU load. The headroom is
  smaller: p95 28 ms against a 33 ms frame budget.
- **Exact random seeks** (same 50 targets, seed 42), seek → rendered frame:

  | Preview media | median | p95 | max | cold first |
  |---|---|---|---|---|
  | 4K original (HEVC, 1 s GOP) | 27.2 ms | 48.4 ms | 52.3 ms | 52.3 ms |
  | ProRes proxy (intra-only) | **3.0 ms** | 9.0 ms | 9.7 ms | 9.7 ms |
  | HEVC proxy (0.5 s GOP, no B) | 5.9 ms | 8.6 ms | 17.4 ms | 17.4 ms |

  All are far inside the target (≤100 / ≤250 ms). The proxies seek 5–9× faster.
- **Sharpness** (`-sharpness 300`, `scripts/sharpness.py`): 4 s exported at 111% and 200% zoom
  (no blur or title), from the 4K original vs from each proxy, frame 60 compared. Higher = more
  fine detail:

  | Zoom | from | Laplacian variance | energy above ½ Nyquist |
  |---|---|---|---|
  | 111% | 4K original | **97.7** | **0.157%** |
  | 111% | ProRes proxy | 88.7 | 0.121% |
  | 111% | HEVC proxy | 87.7 | 0.127% |
  | 200% | 4K original | 22.1 | 0.049% |
  | 200% | ProRes proxy | 23.2 | 0.056% |
  | 200% | HEVC proxy | 20.1 | 0.049% |

  - At 111% the original keeps ~10–25% more fine detail.
  - At 200% the numbers are a tie. Close up, the original looks *cleaner*: smooth edges. The
    proxy route (downscale 2×, then Lanczos up 2×) shows stair-stepping and slight ringing,
    which the Laplacian counts as "detail".
  - **Caveat: B is synthetic** (A upscaled 2× with ffmpeg), so it holds no real detail beyond
    1080p. At 200% zoom the source area is 1920×1080 px of B = 960×540 px of A, so neither
    route *can* be sharper. The criterion "200% from 4K visibly sharper" can't really be
    tested without genuine 4K footage. What we *can* confirm: the export path reads the 4K
    file, resamples it once and keeps whatever detail it has (more at 111%).
- **Export from the 4K original** (`-file B -proxy prores -exporttest …`, so preview from the
  proxy but export from the original: the log confirms 4K source frames):

  | Export (H.264, 18 Mbps) | blur | wall time | real-time factor | compositor ms med (mask) | CPU / GPU | mem |
  |---|---|---|---|---|---|---|
  | 30 min (1836 s, 55,082 frames) | `.balanced` live | 1124 s | **1.63×** ✗ | 17.9 (11.3) | 65% / 40% | 924 MB |
  | 5 min | `.balanced` live | 176 s | **1.70×** ✗ | 17.1 (11.2) | 63% / 53% | 917 MB |
  | 5 min | off | 42.3 s | **7.09×** | 3.9 | 60% / 62% | 923 MB |
  | 5 min | precomputed | 48.0 s | **6.25×** | 4.9 (0.25) | 84% / 70% | 999 MB |

  - From 4K, live Vision + 4K decode/downscale miss 2× (1.6–1.7×; from 1080p it was 2.6–3.0×).
    **With precomputed masks, 6.25×** passes easily. 4K decode costs ~15–20% versus 1080p
    (7.1× vs 8.6× with blur off).
  - Mask precompute (3 workers, `.accurate`): **1.25× real time from the ProRes proxy, 1.16×
    from the 4K original**. Vision is the limit, not decode, so the proxy only helps a little.
    For 30 min that's ~24 min of background work after import. Masks are keyed by source time,
    so masks made from the proxy are used unchanged when exporting from the original.
  - So the real app's export path should be: masks from the cache (computed in the background
    from the proxy, or whichever file is being previewed) → ~6× real time from 4K.

### Step 9: Screen capture over playback (sync)

- **Burn-in** (`BurnIn.swift`): bottom-left strip with composition and source timecode as text,
  plus 23 black/white 48 px blocks: white guard, 20-bit composition frame number, parity, black
  guard. Read back by sampling the block centres in the decoded recording (no OCR needed).
  **0 unreadable codes** in 2,660 recorded frames, even after HEVC compression and scaling.
- **Capture** (`CaptureSync.swift`): `SCStream` with a filter of *our window only*,
  `sourceRect` = the video rect on screen (AVPlayerLayer.videoRect → window → screen →
  display-local top-left coordinates), Retina pixel size, up to 60 fps, BGRA. Written to HEVC
  with `AVAssetWriter` (`expectsMediaDataInRealTime`). Only `SCFrameStatus.complete` frames
  carry pixels; "idle" buffers are skipped. While paused, frames are dropped (capture paused).
- **Sync map** (`PlaybackSync`): anchors (host time, composition time, rate) read from the player
  item's `timebase` via `CMSyncGetRelativeRateAndAnchorTime(timebase, relativeTo: host clock)`,
  polled every 5 ms. A new anchor is stored whenever the line changes (play, pause, seek). For
  a captured frame: take its PTS (host clock), and the last anchor before it gives
  `composition = anchor.composition + (pts − anchor.host) × rate`. Then source time comes from
  the edit list.
  - **Gotcha:** the timebase reports its anchor *extrapolated to host time 0* (boot, 16 days
    ago here), and the rate isn't exactly 1 (it follows the audio clock, ~1.0000013). That far
    out, the anchor swings by **seconds** between polls. Fix: re-anchor at the current host
    time. At a rate change, place the anchor where the old and new lines cross (the exact
    moment of play/pause, not the poll).
  - ScreenCaptureKit's frame PTS is slightly *ahead* of when our callback runs (median −2 to
    −6 ms): it's the frame's display time, not its delivery time. That's what we want.
- **Test** (`-capturetest YES`, or the "Record screen over playback" button): test edit (cut at
  1:00, zoom, live `.balanced` blur) on file A. Start at 0:48 (run 2: 0:52), play 6 s, pause
  2 s (capture paused too), resume, play to 1:10, crossing the cut. ~25 s, ~1,320 frames
  captured (~53 fps: video changes at 30 fps plus other window repaints).

  | Run | display | frames compared (playing) | read frame = predicted | off by one | error vs frame centre: median / p95 / max | around cut (comp 59–61 s) | first 2 s after resume |
  |---|---|---|---|---|---|---|---|
  | 1 | built-in Retina (3108×1748 px) | 1,237 | 1,224 (98.9%) | 13 (−1: screen 1 frame behind) | +3.6 / 12.4 / 25.7 ms | 114 frames, all within ±½ frame of median | 121 frames, same |
  | 2 | external 1× display (1902×1070 px) | 1,255 | **1,255 (100%)** | 0 | −10.3 / 6.4 / 6.4 ms | 115 frames, 100% | 123 frames, 100% |

  - "Error vs frame centre": predicted composition time minus the middle of the frame actually
    shown. Capture at ~60 fps samples each 33 ms frame twice, so this is spread over ±16.7 ms
    by design; p95 |error − median| = 16.7 ms = **0.5 frame** is just that quantisation.
  - **The map names the exact frame on screen for 98.9–100% of captured frames**, including
    across the cut (source jumps 60 → 62 s exactly where the map says) and after pause/resume.
    The 13 misses in run 1 were the screen showing the previous frame a few ms longer, right at
    frame boundaries.
  - **No meaningful constant offset**: the median differs between runs (+3.6 vs −10.3 ms) but
    stays within one frame, i.e. it's sub-frame phase, not a latency to correct. Target (p95 ≤
    1 frame after removing a constant): **passes** (0.5 frame, max 0.8 frame).
- **Does capturing hurt playback?** No: 0 dropped frames in both runs. Compositor median
  16.0–16.7 ms (p95 20–29 ms) with live `.balanced` blur, the same as without capture. CPU
  51–54%, GPU 53–67%.
- **Permission:** the first run failed with SCStreamErrorDomain −3801 ("user declined TCCs")
  until Adam enabled Screen Recording for the app. The app is signed with Adam's Developer ID,
  so the grant survives rebuilds (ad-hoc signing would lose it on every build). Launch with
  `open` so the app itself, not the terminal, is the one asking.

### Final re-run of the 1080p rows (current build: own tone mapping, CV-tag 709 output)
File A, 20 s, 30 fps, Docker VM running (~25% CPU). "zoom+title" etc. play 0:08–0:28 with zoom
held at 111% and the title on screen for 0:10–0:20.

| | fps / dropped | compositor med / p95 | mask med | CPU / GPU | mem |
|---|---|---|---|---|---|
| plain (0:30, no title) | 30.0 / 0 | 1.65 / 2.80 | – | 27% / 34% | 287 MB |
| zoom + title | 30.0 / 0 | 3.07 / 5.40 | – | 25% / 43% | 331 MB |
| + `.fast` | 30.0 / 0 | 8.43 / 12.30 | 3.7 | 36% / 52% | 378 MB |
| + `.balanced` | 30.0 / 0 | 16.31 / 18.79 | 10.9 | 41% / 49% | 376 MB |
| + `.accurate` | **23.4 / 124 dropped** | 41.97 / 47.28 | 37.0 | 51% / 46% | 364 MB |
| + precomputed | 29.9 / 0 | 5.95 / 9.45 | 0.4 | 62% / 33% | 441 MB |

Seeks on A (50 exact, seed 42): to rendered frame **median 7.5 ms, p95 9.8 ms, max 11.7 ms**
(cold first seek 11.7 ms).
