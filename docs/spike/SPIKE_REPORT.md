# M0 Spike Report: native Swift media pipeline

**Verdict: GO.** AVFoundation + a custom Metal/Core Image compositor + Vision + ScreenCaptureKit
on an M5 MacBook Pro is fast and accurate enough to build the editor on. Every target passes,
with two conditions:
1. **Background blur needs precomputed masks** for `.accurate` quality and for fast export,
   especially from 4K. Live `.fast` and `.balanced` are fine for preview.
2. The 4K sharpness criterion **couldn't really be tested**: the only 4K file was synthetic,
   1080p upscaled.

Details and the running log of surprises are in `NOTES.md`. The code is throwaway; see the
git history for one commit per step.

---

## 1. Hardware and files

| | |
|---|---|
| Machine | MacBook Pro Mac17,2, **Apple M5**, 24 GB RAM |
| OS / tools | macOS 26.3.1, Xcode 26.6, Swift 6.3.2 |
| Load during tests | Docker Desktop's VM running (~25% CPU, sometimes up to ~60%) in most runs; Adam needs it. Numbers are from a lightly loaded machine, not a pristine one. |

| | A (1080p) | B (4K) |
|---|---|---|
| Path | `~/Movies/spike_test/A_1080p_hevc_hlg.mov` | `~/Movies/spike_test/B_4k_hevc_hlg_upscaled.mov` |
| Origin | 14 iPhone 16 clips, joined losslessly with AVFoundation passthrough | **Synthetic**: A upscaled 2× (Lanczos), `hevc_videotoolbox` |
| Duration | 30:38 (1838 s) | 30:38 |
| Video | HEVC Main 10, 1920×1080, 30 fps, **HLG HDR / BT.2020** | HEVC Main 10, 3840×2160, 30 fps, HLG / BT.2020 |
| Bitrate / GOP | 8.5 Mbps, keyframe every ~0.92 s, B-frames, open GOP | 23.3 Mbps, keyframe every 1 s, no B-frames |
| Audio | AAC-LC 48 kHz stereo | same (copied) |

The brief assumed Rec.709 SDR sources, but **iPhone footage is HDR (HLG)**. That turned out to
matter a lot (§5).

---

## 2. Measurements (brief §6)

### Playback, preview and seeks

20 s of playback at 30 fps; "all effects" = 111% zoom + title + live `.balanced` blur (radius 10).
Seek columns: 50 exact random seeks while paused (same seeded targets for every file), timed
from the seek call to *our compositor finishing that exact frame*.

| Scenario | Source | fps / dropped | Compositor ms med / p95 | Seek med / p95 | CPU | GPU | Memory | Notes |
|---|---|---|---|---|---|---|---|---|
| Plain playback | 1080p | 30.0 / 0 | 1.65 / 2.80 | **7.5 / 9.8 ms** | 27% | 34% | 287 MB | incl. our own HDR→SDR tone map |
| + zoom + title | 1080p | 30.0 / 0 | 3.07 / 5.40 | – | 25% | 43% | 331 MB | Lanczos ~1.2 ms, title ~0.3 ms |
| + blur `.fast` | 1080p | 30.0 / 0 | 8.43 / 12.30 | – | 36% | 52% | 378 MB | Vision 3.7 ms; blocky edges |
| + blur `.balanced` | 1080p | 30.0 / 0 | 16.31 / 18.79 | – | 41% | 49% | 376 MB | Vision 10.9 ms; Adam's preferred look |
| + blur `.accurate` | 1080p | **23.4 / 124** ✗ | 41.97 / 47.28 | – | 51% | 46% | 364 MB | Vision 37 ms > 33 ms budget |
| + blur precomputed masks | 1080p | 29.9 / 0 | 5.95 / 9.45 | – | 62%* | 33% | 441 MB | mask lookup 0.4 ms; `.accurate` quality |
| All effects | 4K direct | 30.1 / 0 | 20.1 / 28.1 | 27.2 / 48.4 ms | 57% | 40% | 456 MB | smooth, but only ~5 ms p95 headroom |
| All effects | 4K → ProRes proxy | 30.1 / 0 | 16.3 / 21.3 | **3.0 / 9.0 ms** | 61% | 22% | 413 MB | intra-only: fastest seeks |
| All effects | 4K → HEVC proxy | 30.1 / 0 | 16.3 / 20.8 | 5.9 / 8.6 ms | 64% | 19% | 422 MB | |
| Playback + screen capture running | 1080p | 30 / 0 | 16.0–16.7 / 20–29 | – | 51–54% | 53–67% | 343–387 MB | all effects; capture costs playback nothing |

\* CPU sampled just after the mask precompute; quiet-machine runs in Step 5 measured 16–17%.

Other preview numbers:
- **Scrubbing:** ~56 distinct frames/s while dragging; on release, the exact frame in 5–22 ms.
- **Title drag** (paused): move → re-rendered frame, median 1.2 ms.
- **Cold first seek** on a new file: 12–52 ms.
- **Edit → first frame at the cut:** 19–70 ms (first edit 128–244 ms).
- **Timeline film strip:** redraw 1–1.5 ms. Thumbnails for 30 min in 5–10 s (76 MB).
  Playback stays at 0 dropped frames at every timeline zoom.

### Jobs

| Job | Source | Time | Real-time factor | Output size | Notes |
|---|---|---|---|---|---|
| Export 5 min, all effects, H.264 | 1080p | 112–117 s | **2.6–2.7×** | 676 MB | live `.balanced`; **8.6× with precomputed masks** (34.8 s) |
| Export 30 min, all effects, H.264 | 1080p | 609 s | **3.01×** | 4.16 GB | live `.balanced`, 55,079 frames |
| Export 30 min, all effects, HEVC | 1080p | 933 s | **1.97×** (just under) | 4.17 GB | live Vision slows ~2× next to the HEVC encoder; **8.5× with precomputed masks** (5 min) |
| Export 30 min, all effects, H.264 | 4K original | 1124 s | **1.63×** ✗ | 4.16 GB | live `.balanced`. 5 min: 1.70× live, **6.25× precomputed**, 7.1× no blur |
| ProRes Proxy generation | 4K | 110.8 s | **16.6×** | 9.87 GB (**19.3 GB/hour**) | 1080p, 10-bit 4:2:2, keeps HLG colour |
| HEVC proxy generation | 4K | 231.5 s | **7.9×** | 1.89 GB (**3.7 GB/hour**) | 1080p Main10, 8 Mbps, keyframe every 0.5 s, no B-frames |
| Mask precompute (`.accurate`, 512 px) | 1080p / proxy | 146 s per 3 min | 37 frames/s (**1.24×**) | ~5 KB/mask ≈ 280 MB per 30 min | 3 workers; ProRes proxy 1.25×, 4K original 1.16× |
| Composition rebuild after split | – | **0.17–0.22 ms** | – | – | 2.3 ms at 257 segments |

All exports: 1920×1080, exactly 30 fps, ~18 Mbps, AAC 48 kHz, Rec.709 tags.

### Screen capture sync (Step 9)

ScreenCaptureKit records the preview while it plays across the 1:00 cut, with a 2 s
pause/resume. A binary frame number burned into every frame is read back from all ~1,300
recorded frames per run and compared with what the sync map predicted.

| Sync test | Median offset | p95 | Max | Around the cut | After pause/resume | Notes |
|---|---|---|---|---|---|---|
| Screen capture vs playback | +3.6 ms / −10.3 ms (2 runs) = **< 1 frame** | **16.7 ms (0.5 frame)** after removing the median | 22 ms (0.7 frame) | 114–115 frames, **100% exact frame** | 121–123 frames, **100% exact frame** | Right frame predicted for **98.9% and 100%** of captured frames; the 13 misses were 1 frame at frame boundaries. The "error" is ±½ frame of quantisation by design. **No fixed offset needed.** |

**Qualitative:**
- Scrubbing feels instant.
- No tearing.
- `.fast` masks show blocky edges and a halo at the shoulders. `.balanced` is softer.
  `.accurate` and precomputed masks are clean, hair included.
- Colour: preview and export match (PSNR ~39 dB, SSIM 0.995; the only loss is encoding). That
  was only true after two colour fixes (§5).
- Audio is in sync after cuts (0.00 ms offset by cross-correlation, before and after the cut).

---

## 3. Go / no-go (brief §7)

| Criterion | Target | Result |
|---|---|---|
| Playback with zoom + title + blur | Smooth at source fps, 1080p, or 4K via proxy | **PASS** with `.fast`, `.balanced` or precomputed masks, on 1080p, 4K direct and both proxies. Live `.accurate` misses (23 fps). |
| Exact random seek latency | median ≤ ~100 ms, p95 ≤ ~250 ms | **PASS** by 10–30×: 1080p 7.5 / 9.8 ms; 4K direct 27 / 48 ms; proxies 3–6 / 9 ms |
| Composition rebuild after a cut | ≤ ~50 ms, playback resumes cleanly | **PASS**: 0.2 ms rebuild. Frame-exact, 0 dropped across the cut. An edit made while playing shows a 68–173 ms freeze. |
| 1080p export, all effects | ≥ 2× real time, from 1080p **and** 4K | **PASS with precomputed masks** (8.5× from 1080p, 6.25× from 4K). With live Vision: 1080p H.264 passes (2.6–3.0×), 1080p HEVC just misses (1.97×), 4K misses (1.63×). |
| Export correctness | Effects match preview; A/V in sync; correct fps | **PASS** |
| 4K zoom sharpness | 200% from 4K visibly sharper than from proxy | **INCONCLUSIVE** (synthetic 4K). At 111% the original keeps 10–25% more fine detail. At 200% detail is equal, but the original has cleaner edges (the proxy shows stair-stepping). The export path does read the 4K file and resamples it only once. |
| Screen capture locked to playback | p95 ≤ 1 frame after removing a constant offset, incl. across a cut and after pause/resume; playback smooth | **PASS**: p95 0.5 frame, exact frame 99–100%, 0 dropped frames while capturing |

---

## 4. Recommendations

**Proxy default: Auto for sources above 1080p, HEVC proxy format.**
- The M5 plays 4K HEVC directly with all effects. But it uses twice the GPU, leaves ~5 ms of p95
  headroom, and seeks 5–9× slower than a proxy. Older or busier Macs won't cope.
- **How Auto should work:** start editing on the original right away, build the proxy in the
  background (2–4 min per 30 min of 4K), then switch silently. Switching is "load the other file,
  rebuild, seek", and the edit list stays as it is.
- **HEVC proxy** (1080p Main10, ~8 Mbps, keyframe every 0.5 s, no B-frames) over ProRes Proxy:
  - 5× smaller: 3.7 GB/hour against 19.3 GB/hour.
  - Playback is identical, and seeking is within a few ms (6 ms against 3 ms).
  - ProRes is quicker to make (16.6× against 7.9×) but that's a one-off background job.
  - Offer ProRes as a setting.
- **Proxies must keep the source's colour (HLG 10-bit).** Then preview from the proxy matches
  export from the original. They are disposable and can be regenerated.

**Background blur: precomputed `.accurate` masks at 512×288, live `.balanced` until they're ready.**
- Compute the masks in the background after import, from the proxy or whatever is being
  previewed. That runs at about 1.2× real time, ~25 min per 30 min of video, using the Neural
  Engine.
- Key the masks by **source time**, so cuts never invalidate them.
- Store them LZFSE-compressed, ~5 KB each: ~280 MB per 30 min. Put them on disk, not in RAM.
- Preview uses a cached mask when there is one and live `.balanced` otherwise.
- **Export should use the cached masks**, computing any missing ones first. Live Vision during
  export is what makes it miss 2×.
- Blur *strength* is a separate setting with no performance cost; let users set it freely.
- Async Vision (mask lags 3–6 frames) is not good enough; skip it.

**Preview render size: the full 1080p canvas.**
- The compositor needs 1.6 ms (plain) to 16 ms (live `.balanced`) per frame at 1080p, with
  plenty of headroom.
- Viewer-size rendering wasn't needed and wasn't measured (it's a stretch goal). Revisit only
  if older Macs struggle.

**Export codec: H.264 by default, HEVC as an option.**
- With cached masks both run at ~8.5× real time.
- At the same bitrate HEVC gives no size gain. Its advantage would be a *lower* bitrate at equal
  quality (not measured).
- H.264 plays everywhere and was the one that survived live Vision.

**Syncing screen capture to playback: one clock (the host clock), and no fixed offset.**
- **Playback side:** read the player item's `timebase` with
  `CMSyncGetRelativeRateAndAnchorTime(timebase, relativeTo: CMClockGetHostTimeClock())`
  whenever it might change: play, pause, seek, rate change (a 5 ms poll worked). Store each
  change as an anchor (host time, composition time, rate).
  - **Re-anchor at the current host time.** The API reports the anchor extrapolated back to boot,
    where tiny rate errors become seconds.
  - At a play/pause, put the anchor where the old and new lines cross.
- **Capture side:** use each `SCStream` frame's presentation timestamp, which is already on the
  host clock (it's the frame's display time). Skip frames whose `SCFrameStatus` isn't
  `.complete`.
- **Mapping:** the last anchor before a frame's timestamp gives composition time
  (`anchor + (pts − anchorHost) × rate`), and the edit list turns that into source time.
- The measured offset is under one frame and changes sign between runs, so **no fixed
  correction is needed**.
- Capture only the app's own window (`SCContentFilter(display:including:)`), cropped to the
  video rectangle, so other windows can't spoil it.

---

## 5. Gotchas

1. **iPhone footage is HDR (HLG/BT.2020 10-bit).**
   - AVFoundation's built-in HDR→SDR conversion **washes out the first frame(s) of every new
     AVPlayerItem**, so you get a visible flash after every edit.
   - Fix: let the compositor receive HDR frames (`supportsHDRSourceFrames`, 10-bit `x420`), leave
     the video composition's colour properties unset, and tone-map ourselves with
     `CIToneMapHeadroom`. It costs +0.8 ms/frame and gives identical frames for preview and
     export.
2. **"Rec.709" isn't one colour space.**
   - `CGColorSpace.itur_709` brightened frames by ~15 levels against what players show.
   - Use the colour space CoreVideo builds from the 709 tags
     (`CVImageBufferCreateColorSpaceFromAttachments`).
   - Also, compare frames from the raw buffers, not via a Core Image round-trip.
3. **Files remuxed by ffmpeg can be subtly unseekable in AVFoundation.**
   - The cause is open-GOP leading frames: ~11% of exact seeks came back with no frame.
   - Normalise imports with an AVFoundation passthrough export (2.8 s for 30 min).
4. **The compositor must always produce a frame.**
   - A missing source frame is normal: the first iPhone frame is at 0.043 s, and segment edges
     can be empty too.
   - Failing the request stalls AVPlayer for good, with no error. Render black instead.
5. **Vision person masks are 4:3 even for 16:9 frames.** Stretch x and y separately.
6. **AVPlayer doesn't re-render a paused frame when your effect state changes.** Re-assign a copy
   of the video composition.
7. **AVPlayer can call a seek's completion handler synchronously on the calling thread.** Code
   that assumes it arrives later on main can deadlock or trap.
8. **The timebase anchor is extrapolated back to boot** (see the sync recommendation).
9. **ScreenCaptureKit needs Screen Recording permission, tied to the code signature.**
   - Sign with a stable identity, or the grant is lost on every rebuild.
   - Launch the app itself (not from a terminal), so the app is the one asking.
10. **`AVAssetImageGenerator` returns 16-bit images for 10-bit HDR sources**, doubling memory.
    Convert thumbnails to 8-bit (or store them as JPEG/HEIC on disk).
11. **`AVMutableVideoComposition` is deprecated in macOS 26** in favour of
    `AVVideoComposition.Configuration`. It still works.
12. **SwiftUI focus:** a text field in the main window swallowed Space/Z for good. Editing text
    needs explicit focus handling.

---

## 6. Suggested design changes

- **Own the HDR→SDR conversion** in the compositor (§5.1), and treat HDR sources as normal.
  Proxies keep the source's colour.
- **Anchor effects to clips/source ranges, not absolute timeline time.** Zoom and title events
  keyed to composition time slid onto different footage after a cut. Masks and thumbnails are
  keyed to source time and needed no work.
- **Add an import/normalise step:** check seekability, passthrough-remux if needed, start
  thumbnails (to disk), the proxy (if >1080p) and mask precompute as background jobs.
- **Make export wait for the mask cache** rather than run Vision live.
- **Avoid the edit-while-playing hiccup.** Each edit swaps in a new `AVPlayerItem`, which shows
  a 68–173 ms freeze when made while playing. If that matters, pre-build the next item on a
  second AVPlayer and swap layers (not tried).
- **Add a `PlaybackSync` component** (anchor list from the timebase) as designed. It works as
  planned on the host clock.
- **Re-test sharpness with real 4K footage** before committing to the "export from the 4K
  original" promise. A 1–2 min native iPhone 4K clip would do.

---

## 7. Plain-words summary for Adam

The Mac can do everything the editor needs, comfortably.

- **Playing and seeking:** videos play smoothly with zoom, title and background blur, both from
  1080p and from 4K. Jumping to any exact frame takes under a hundredth of a second for 1080p
  and a few hundredths for 4K, so clicking around a transcript will feel instant.
- **Cuts:** rebuilding the video after a cut takes a fraction of a millisecond, and the cut is
  frame-perfect. Playing across it doesn't skip.
- **Export:** a 30-minute video exports in about 10 minutes with the blur done live. With the
  blur worked out in advance, it takes about 3½ minutes, or about 5 minutes from 4K. What you
  see in the preview is what you get, with the sound in sync.
- **The blur** is the only expensive part. The good plan is to have the app work out the
  "where is the person" masks in the background after you import a video (it takes about as
  long as the video itself), and use a quicker, rougher version until that's done. The
  strength slider you asked for costs nothing.
- **4K:** your Mac plays 4K directly, but a small 1080p "proxy" copy makes it lighter and
  snappier. Making one takes about 4 minutes per 30 minutes of video and ~2 GB. Exports still
  use the full 4K file. Whether 4K makes zoomed-in shots visibly sharper is still open: we had
  no real 4K footage to test with.
- **Screen recording over playback:** recording the screen while the video plays lines up
  with the video to the exact frame, even across cuts and after pausing. No fudge factor is
  needed.
- **The biggest surprises:** your iPhone videos are HDR, which caused colour flashes and
  mismatches until we did the colour conversion ourselves. And files joined with ffmpeg can be
  quietly broken for frame-exact seeking.
