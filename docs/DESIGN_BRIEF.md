# Video Editor: UI/UX Design Brief

**For:** Claude Design
**Owner:** the maintainer
**Status:** ready for design (2026-11-26)
**Attach with this brief:**
- `video-editor-requirements.md`: every feature, with IDs such as `TXT-002`. This brief refers to them by ID.
- `video-editor-design.md`: the technical design. §8 has a first layout sketch and the shortcut list.
- `SPIKE_REPORT.md`: performance measurements from the prototype. §7 below sums up what they mean for the UI.

**Where this brief disagrees with the attached docs, this brief wins.** It contains newer decisions (§2), which haven't been folded into the docs yet.

---

## 1. What we're designing

A **native macOS video editor for one person**: a YouTuber who makes talking-head videos, often in **two languages**, plus Shorts cut from them.

It's modelled on **Descript**: the transcript is the main way to edit (delete words → the video is cut), with a timeline, layers, titles, captions, effects and a built-in recorder.

Three things make it different from Descript, and the design should make them feel obvious:
1. **It's fast.** Descript feels sluggish. Here every click, cut and jump responds at once. The prototype showed the engine can do this, so the UI must never add waiting.
2. **The AI edits at the user's direction** (CTX-006). The user decides; an LLM does the slow parts. They give instructions at an exact spot ("title saying X with the quiet boom here") through a command bar, markers or the selection popup. External agents can also edit through an API. Every AI change is one undo step, and the cost of each run is shown.
3. **Repetitive edits take one action** (NFR-005). Examples are captioning a sentence in a saved style, a 111% zoom, inserting a saved "combo" (such as title plus sound effect), pasting several items at once, and recording a screen share over a stretch of the video.

Everything runs locally on the user's Mac. There are no accounts, cloud, collaboration or onboarding.

## 2. Newer decisions made since the docs were written

| Topic | Decision | What it means for the design |
|---|---|---|
| **Deleted words** | **They disappear** from the transcript. | There's no struck-through text. Design a small, subtle cut marker where words were removed, so the user can see a cut is there and restore it (hover or click to reveal and restore). Undo is the main way back. |
| **Editing modes** | **One mode.** Typing over a word corrects its text. Deleting a selection cuts the video. | There's no mode switch. Correcting and cutting must still be clearly different actions (TXT-007): double-click or Enter edits a word inline, with a visibly different look, and Delete cuts. Fixing a typo must never cut the video by accident. |
| **Multiple recordings** | **One long transcript, one scene**, which can hold several recordings one after another, **plus as many layers as needed**, the same as Descript. | The transcript reads as one continuous script across recordings, with a subtle divider where one recording ends and the next starts. Layers stack on top (titles, captions, images, screen shares, camera bubbles, sounds). |
| **Layouts** | The default for a screen recording is **screen full frame, camera bubble bottom-right**. The user can also **create other layouts with AI help**. | Layouts are **named presets**, such as "screen + bubble", "side by side" and "camera only". Apply one in one click. The user can **describe a new layout** to the AI ("screen on the left two-thirds, me on the right in a rounded box"), see it, adjust it by hand and save it to the library. |
| **Language** | Videos **will mix Czech and English**, so the language is **detected automatically** rather than set per project. | Show the detected language unobtrusively, for example per paragraph or stretch, and allow a manual override where detection is wrong. There's no language picker at project creation. Captions and subtitles follow the detected language (CAP-005, V2). |
| **Proxy format** (design doc decision 9) | Spike result: **Auto proxies in HEVC**, with ProRes as a setting. | It's mostly invisible to the user; see §7. |
| **Layer order shortcuts** (2026-12-08) | **⌘] / ⌘[** as in Descript, not Shift+] / Shift+[, plus **Move Forward / Move Back** on right-click. | Applies wherever the older docs and the handoff say ⇧] / ⇧[. |
| **Who designs** | **Claude Design**, working with the project owner. | See §11 for deliverables. |

## 3. Design principles

1. **Never make the user wait.** There are no modal spinners for routine actions. Background jobs run quietly while they edit (§7).
2. **Speed of small operations is the point.** Every common edit is one action: a shortcut, the selection popup, right-click, a combo or the command bar. Count the clicks for the actions in NFR-005 and make each one take one.
3. **AI and hand editing side by side** (AI-010). The user can always step in. AI changes look like normal edits, are labelled in history, and can be reverted as one step.
4. **Anchored to speech.** Titles, captions, images and screen shares are attached to words. When the user cuts a sentence, things after it move with the speech. The UI should make this attachment visible, for example by showing what an item is attached to when it's selected.
5. **A proper Mac app.** Use the standard window, toolbar, sidebars, inspector, menus, sheets, popovers, SF Symbols and system fonts. Support light and dark mode. It should look native, not like a web app.
6. **Keyboard-first, with everything discoverable.** Every frequent action has a shortcut. The command bar (⌘K) can run any action by name, so nothing has to be memorised.
7. **Calm, content-first visuals.** The video and the words are the stars. The chrome around them is quiet.

## 4. Main window layout

Start from the layout in the design doc (§8.1), which comes from requirements UI-001 and UI-002:

```
┌──────────────────────────────────────────────────────────────────────────┐
│ Toolbar: project ▾  video ▾   ● Record ▾   ▶ ⏸   jobs   HQ   loudness    │
├────────────┬───────────────────────────────────────────────┬─────────────┤
│  Library   │                                               │  Inspector  │
│  sidebar   │           PREVIEW (centre, editable:          │  (whatever  │
│            │           drag/resize overlays directly)      │  is selected)│
├────────────┴───────────────────────────────────────────────┴─────────────┤
│ TRANSCRIPT   …so today we're going to talk about · 1.2s · why Czech is…  │
├──────────────────────────────────────────────────────────────────────────┤
│ TIMELINE   layer rows (top row = front-most) … spine … audio rows        │
└──────────────────────────────────────────────────────────────────────────┘
```

- The **preview is in the centre**, and overlays can be moved and resized directly on it.
- The **transcript and timeline sit at the bottom**. Both are always visible, resizable, and their selections stay in sync.
- The **library is on the left**: media, takes, combos, styles, sounds, layouts and text-animation templates.
- The **inspector is on the right** and shows only what the selected thing needs.
- Both sidebars collapse to give the preview and transcript more room.

You may propose a better arrangement, such as a larger transcript area, since that's where most time is spent. Keep the preview central and editable, and keep the transcript and timeline together.

Show the layout at a **laptop size (1512×982)** and on a **large external display (2560×1440)**.

## 5. V1 workflows, designed in full

These are listed roughly in the order the user will use them. The requirement IDs point to the detail in the requirements doc.

### 5.1 Projects, import and media (PROJ-001–005, NFR-008)
- **Start window:** recent projects, including ones on an unplugged drive shown as "offline", plus New and Open.
- **Import** recordings by dragging them in or using a file picker. Files are referenced where they are and not copied.
- After import, **background jobs** start: transcription, thumbnails, waveforms, a preview copy for 4K, blur preparation and audio clean-up. Show progress without blocking anything. The user can watch and cut as soon as the transcript appears.
- **Media offline:** a moved file or unplugged drive shows a badge and a **Relink** action. Pick a folder, and all matches are relinked at once. The transcript of offline media stays visible and editable.
- **Collect Media** and **Archive Project**, from the File menu: sheets showing size, destination and free space. Deleting anything afterwards needs a clear confirmation with a summary.
- A project can hold **several videos**: one long-form plus Shorts (PROJ-001). V1 only needs the long-form, but leave room for a **video switcher** in the toolbar (see §6).

### 5.2 Transcript editing: the core loop (TXT-001–010, EDIT-003–006)
- The transcript reads as one continuous script across recordings (§2), with the current word highlighted during playback.
- **Click a word** to move the playhead there. **Select words** to highlight the same range on the timeline, and the reverse.
- **Delete or Backspace** on a selection cuts the video. The words disappear and a small cut marker remains (§2).
- **Correct a word:** double-click or press Enter to edit it inline. This changes text only; the timing stays (TXT-006).
- **Gaps:** pauses show inline as pills with their duration (`· 1.2s ·`). Click to select one, Delete to remove it, or drag or type to set its length (EDIT-006).
- **Silence tool:** "shorten all pauses longer than 1.0 s to 0.25 s" or "remove all", with a preview count before applying. It's one undo step (EDIT-003/004).
- **Find & replace all** (⇧⌘F) shows the match count before applying. It corrects text only (TXT-009).
- **Custom vocabulary**, managed in the library or settings: words and names, plus "commonly misheard as" pairs (TXT-010).
- **Copy script** in plain text or as YouTube chapter timestamps (TXT-003/004).
- **Language:** detected per stretch, shown subtly, with a manual override (§2).
- **Selection popup** (QUICK-009): Caption, Animate text, Zoom, Record screen over this, recent combos and "Ask AI…". This is the fastest path for most edits, so it needs careful design: small, quick, keyboard-reachable and never in the way of reading.
- **Transcribing…** state: a placeholder where a recording's words will appear.

### 5.3 Timeline and layers (EDIT-001–002, QUICK-002, QUICK-010)
- The rows mirror the **stacking order**: the top row is the front-most layer, then the spine (the main recordings) at the bottom of the visual rows, then the audio rows.
- **Split** with S. **Trim** by dragging clip edges. **Zoom** the timeline from the whole video down to a few seconds with a slider, pinch or ⌘-scroll.
- Layers hold **titles, captions, images, video clips, screen recordings, camera bubbles, animated text and sounds**. Adding one never requires cutting the main video (QUICK-002).
- **Layer order:** ⌘] and ⌘[ (or right-click ▸ Move Forward / Move Back) move the selected item's layer forward or backward, ⌘⇧] and ⌘⇧[ move it to the front or back, and rows can be dragged.
- **Speech-locked screen shares** show a link icon and visibly follow cuts in the spine (design doc §3.8).
- Show **zoom markers**, **gap regions** (hatched), the **waveform**, the **thumbnail filmstrip** and **cut markers**.
- Show **what an item is anchored to** when it's selected (principle 4).

### 5.4 Fast manual editing (QUICK-001–007, FLOW-001)
- **Zoom:** press Z for the default (111%, eased), or right-click for 105/111/115/120/custom and punch-in vs eased (QUICK-006).
- **Captions** on selected sentences in a saved style (C). **Titles** in saved styles. Several named styles can be chosen from (QUICK-004/005, CAP-001–004).
- **Animate text** (A): selected words become an animated text overlay, chosen from a growing template library (CAP-008).
- **Multi-item copy and paste:** select a title and the sound under it, copy them, and paste both at the playhead keeping their relative timing. Paste again somewhere else without re-copying (QUICK-001/007).
- **Combos:** select items, choose "Save as combo" (⌘⇧S) and give it a name. Insert from the searchable palette (`;`), a hotkey (Ctrl+1…9), the selection popup or by name in the command bar. If a range is selected, combos fit to it.
- **Images:** paste from the clipboard (⌘V) as a small, centred overlay by default, with presets for full screen and corners (OVL-001/004/005/012).

### 5.5 AI at the cursor (FLOW-003, QUICK-008, AI-009/011, NFR-007)
- **Command bar (⌘K)** floats over the preview and is tied to the playhead or selection. The user types or dictates an instruction ("title 'Why this matters' with the boom") or an action name ("zoom 120", "remove gaps"). As they type, it suggests matching combos, styles and actions.
- **While the AI works:** design the in-progress state, with the result applied as one change. Show the **cost** of the run, such as "$0.004".
- **Errors:** a readable message when the AI couldn't do something, with nothing half-applied.
- **AI runs history:** a list of AI and agent runs, each with "revert to before this run" (AI-009). It could sit in a popover or the library sidebar.
- **External agents** (MCP) edit the same project live. Show their changes the same way, labelled with the agent's name, and use a subtle indicator when an agent is connected or working.

### 5.6 Layouts (REC-006, plus the newer decision in §2)
- A **layout** decides how the visual sources are arranged: for example screen full frame with a camera bubble, side by side, or camera only.
- Apply a layout from the inspector or library in one click. Adjust the bubble's size, corner, margin and shape (rounded or circle) directly on the preview.
- **Make a layout with AI:** describe it, get a preview of it applied to the current frame, tweak it by hand and save it as a named layout.
- Layouts live in the library and work in every project.

### 5.7 Look and effects (FX-001–004, OVL-003)
- **Background blur:** on or off per segment or for the whole video, plus a strength slider. Show when the blur preview is still "draft quality" (§7).
- **Colour:** white balance, exposure, contrast and saturation, plus a one-click **Neutralise**.
- **Chroma key** for overlay clips, with one-click "auto-pick green" and tolerance and edge settings.
- **Ken Burns** slow zoom or pan between a start and end framing, set on the preview.
- **Crossfade** between clips, 200–800 ms.

### 5.8 Audio (AUD-001–006)
- **Gain** per clip and overall.
- **Studio Sound** toggle (local noise clean-up).
- **Voice compressor** with a sensible preset.
- **Level the whole video** in one action.
- **"Make YouTube-ready"** loudness target (−14 LUFS), with a **loudness meter** in the toolbar showing the current level against the target.
- Keep these simple: no mixing desk.

### 5.9 Recording (REC-001–010)
- **Record ▾** in the toolbar offers three modes: **Camera**, **Screen & Camera** and **Screen only**.
- The **recorder panel** has:
  - pickers for camera, mic and screen, window or area;
  - a live preview showing the layout;
  - a mic level meter;
  - a choice of **Insert into scene** or **Add as layer**, with the last choice remembered;
  - the layer audio mode: **keep scene** (default), replace or mix.
- **While recording:**
  - a 3-2-1 countdown;
  - a small floating control with the timer, pause and stop, which stays on top and isn't captured;
  - an option to hide the editor window;
  - a global shortcut (⌘⇧R) to start and stop, and ⌘⇧P to pause.
- **Record screen over this (REC-010), the most common case:** select a stretch of transcript, choose "Record screen over this", then pick the screen or window. After the countdown, **the video plays with its audio while the screen is recorded**. Recording stops at the end of the selection or when the user presses stop. The result lands as a **speech-locked screen layer** over exactly that stretch. The mic is off by default; if the user switches it on, show a hint to use headphones.
- **Afterwards:** a recording with a mic is transcribed automatically and its words appear in the transcript (the "Transcribing…" state). Right-click to **switch between scene and layer** (REC-005).
- **Takes** in the library list everything recorded in the project, including undone or unplaced takes. Takes are never deleted automatically.
- **Warnings:** low disk space, missing permissions (with what to enable, and a note that a restart may be needed), and dropped frames.

### 5.10 Library (LIB-001–009)
The library lives in the left sidebar and covers every project. It has sections for:
- **Media:** intro, outro and recurring clips; logos; a linked folder that stays in sync.
- **Takes**, for the current project.
- **Combos.**
- **Caption and title styles.**
- **Text-animation templates.**
- **Layouts.**
- **Sounds and music**, such as the quiet boom and the rock intro.

Each section needs search, and recent items should come first. Items can be **dragged** onto the transcript or timeline, or **double-clicked** to insert at the playhead. To add things, use **"Save to library"** on a selection or **right-click an image → Add to media library**.

### 5.11 Export (EXP-001, EXP-003, CAP-006)
- **Export sheet:**
  - 1080p, matching the source frame rate;
  - H.264 by default, HEVC as an option;
  - YouTube loudness on or off;
  - SRT/VTT caption files per language;
  - a "description pack" with chapters and image credits.
- Export runs **in the background**, about 5 minutes for a 30-minute video, while editing continues. Show progress in the jobs area, then **Reveal in Finder**.
- **Before export starts:**
  - if some originals are offline, list them and offer Relink;
  - if blur preparation isn't finished, say so ("Waiting for blur preparation: about 12 min left") and offer to export anyway without the final blur quality.

### 5.12 Settings
Keep settings small:
- the projects and library folders;
- zoom defaults;
- the silence threshold;
- export defaults;
- the loudness target;
- proxies (Auto, Always or Never; HEVC or ProRes);
- the LLM provider and API keys;
- shortcut remapping;
- the vocabulary.

## 6. V2 and later: sketch where they fit, don't detail them

The V1 layout must leave room for these, so show **where** each lives and roughly how it's reached:
- **Shorts** (SHORT-001–005, EXP-002):
  - a video switcher (long-form plus several Shorts in one project);
  - a text box to describe the Short the user wants;
  - a vertical 9:16 preview with a crop that follows the speaker and can be adjusted.
  - Corrections to shared text appear in every video, but edits stay per video (PROJ-002/003).
- **Markers** (FLOW-002): press M while watching to add a note at that moment, typed or dictated. A marker list shows each one's status (to do, done or couldn't do), and **Run markers** carries them all out as one AI run.
- **Editing formulas** (AI-001, AI-004–006): pick a formula per video, apply it, and fold the user's corrections back into it.
- **Suggestions from the edit log** (FLOW-004), such as "save this as a combo?", which the user accepts or rejects.
- **Image search** (⌘I, OVL-007–011): a modal grid of commercially usable Creative Commons images, plus an automatic image-credits list.
- **Translated subtitles** (CAP-005/007): Czech and English subtitle tracks.
- **Later:** stock B-roll search and AI B-roll suggestions.

## 7. What the prototype measured, and what it means for the design

| Fact from the prototype | What the design should do |
|---|---|
| **Playback, jumps and cuts are instant:** jumping to a point takes under 50 ms, and re-building after a cut is too quick to notice. | Design for direct manipulation everywhere. No "applying…" states for edits. |
| **Import starts background jobs:**<br>• thumbnails: seconds<br>• 4K preview copy: about 4 min per 30 min of 4K<br>• blur preparation: about 25 min per 30 min of video<br>• transcription: not measured yet, expect minutes | Design a quiet **jobs indicator**, such as a toolbar item with a popover listing each job and its progress. Editing is never blocked. |
| **Blur looks rougher until preparation finishes**, because the live version is lower quality. | Show a small "draft blur" state on the preview or inspector so the user doesn't judge the final look too early. |
| **Export of blurred video waits for blur preparation** to be fast and look right. | See §5.11. |
| **4K footage is previewed from a 1080p copy**, but export uses the 4K original. | Mostly invisible. Library items show a status such as "4K · preview ready". An **HQ** toggle (⌘⇧H) previews from the original to check sharpness on big zooms. |
| **The preview is always full 1080p quality.** | No preview-quality menu is needed. |
| **Editing while playing causes a brief freeze** of about 0.1 s. | Acceptable. Don't rely on continuous live edits during playback, such as dragging a trim handle while the video plays. |
| **Screen recording over playback lines up with playback to the exact frame**, across cuts and through pause and resume. | No manual sync or nudge controls are needed. The design doc's fallback "± frames nudge" can be dropped. |
| **Output is always 1080p:** 1920×1080, or 1080×1920 for Shorts. | The preview shows the output frame. Positions are relative to it. |

## 8. Interactions that need detailed specs

1. **Transcript selection and editing:**
   - selecting across recordings, gaps and cut markers;
   - what happens to punctuation and capitalisation when words are cut;
   - inline correction;
   - restoring a cut.
2. **Playhead sync:** the highlighted word, the timeline playhead and the preview always agree, and clicking any one moves the other two.
3. **Selection popup:** when it appears, how to reach it from the keyboard, and how it gets out of the way.
4. **Command bar:**
   - typing an instruction vs an action name;
   - suggestions;
   - the AI's progress, result and error states;
   - cost display.
5. **Direct manipulation on the preview:**
   - moving and resizing overlays and the camera bubble;
   - snapping guides;
   - setting Ken Burns start and end framings.
6. **Timeline:** trimming, dragging layers between rows, multi-select across rows, and reordering layers with Shift+[ and Shift+].
7. **Combos:** saving, the palette, fitting to a selection, and editing a combo.
8. **Recording over playback:** from the selection, through countdown, recording and pause, to the result on the timeline.
9. **Undo:** what each undo step reverts. An AI run is one step.
10. **Offline media and relink.**

## 9. Keyboard shortcuts

Use the shortcut table in the design doc §8.3 as the starting point. The main shortcuts are:

| Action | Shortcut |
|---|---|
| Play or pause | Space |
| Back, pause, forward | J / K / L |
| Split | S |
| Cut the selected words | Delete |
| Correct a word | Enter or double-click |
| Zoom | Z |
| Caption | C |
| Animate text | A |
| Command bar | ⌘K |
| Combo palette | ; |
| Find & replace | ⇧⌘F |
| Layer forward or backward | ⌘] / ⌘[ |
| Record, or record screen over the selection | ⌘⇧R |
| Marker (V2) | M |

Add a shortcut for **jumping to the next or previous cut, gap or marker**. All shortcuts can be remapped. Deliver a one-page shortcut map.

## 10. Out of scope

- Accounts, cloud sync, sharing, collaboration and comments.
- Windows, web, iPad and mobile.
- Export above 1080p.
- Transitions other than crossfade.
- A full audio mixer, EQ chains or music production.
- Recording system audio, since the mic is the only audio input for now.
- Remote guests or multi-person recording.
- Paid AI credits. The LLM runs on the user's own keys and cost is shown per run.

## 11. Deliverables from Claude Design

Work in roughly this order, checking in with the maintainer after each:
1. **Main editor window**, high fidelity, in light and dark mode, at laptop and external-display sizes, showing a realistic mid-edit state: a transcript with cuts and gaps, several layers, a title selected and the inspector open.
2. **Transcript interactions** (§8 items 1–3) as an **interactive prototype**. This is where the product succeeds or fails.
3. **Command bar and AI states** (§5.5), including progress, result, error and cost.
4. **Recording flows** (§5.9): the recorder panel, floating control, record over playback and the result.
5. **Remaining V1 screens:**
   - the start window;
   - import and jobs;
   - library sections;
   - inspector variants (title, caption, image, screen layer, segment with blur and colour, layout);
   - export;
   - settings;
   - offline and relink.
6. **Empty, loading and error states** for each of the above.
7. **V2 placement sketches** (§6): low fidelity, just enough to show the V1 layout can hold them.
8. **Shortcut map** and a **component list**: the reusable parts (transcript word, gap pill, cut marker, timeline item, layer row, job indicator, selection popup and so on), named so they map cleanly to SwiftUI or AppKit views.

The design will be built in **SwiftUI**, with the transcript and timeline as custom **AppKit** views for speed. Use native macOS controls and SF Symbols wherever possible. Custom drawing should only be needed for the transcript, the timeline and the overlays on the preview.

## 12. Questions the design should answer (propose, then check with the maintainer)

- Should the bottom area give more room to the transcript or the timeline by default, and how does the user switch focus quickly between them?
- How are **layers that contain speech** shown? For example, a recording added as a layer with "replace" audio: does its text appear in the main transcript?
- How visible should the **language** marking be in a mixed Czech/English transcript?
- Where do the **AI runs history** and the **agent-connected indicator** live?
- What does the **cut marker** for removed words look like, and how does restoring work?
