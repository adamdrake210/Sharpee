# Sharpee — Requirements

Status: **Ready for design.** V1 scope agreed (now including **Recording**); stack chosen (**native Swift**). No open questions remain. Design lives in `claude/video-editor-design.md`.
Last updated: 2026-11-27

## How this doc works
- Adam sends requirements in batches; each one is added here with an ID (e.g. `PLAY-003`).
- Requirements are grouped by area. New areas get added as they come up.
- Priorities are in the *Build priorities* section: **V1** / **V2** / **Later**. The design phase covers all of them; the tiers only set the **build order**.
- Anything unclear or conflicting goes under *Open questions* instead of being guessed.
- Items marked **Proposed** are ideas from Claude that Adam hasn't confirmed yet.

## Goals & context
- **CTX-001** — The editor is modelled on **Descript**: its workflow and layout are the reference point.
- **CTX-002** — The editor is built to be **AI-driven**: Adam's own editing formula is captured once, and AI agents carry out most of the editing through an API.
- **CTX-003** — **Personal tool, single user.** Built only for Adam's own YouTube workflow, not for commercial release. No accounts, multi-user support, licensing, onboarding or general-purpose features beyond what he uses.
- **CTX-004** — Output goes to **YouTube**: one long-form video plus Shorts cut from it.
- **CTX-005** — Videos are recorded in **English or Czech**.
- **CTX-006** — **Editing is collaborative: Adam decides, the LLM does the edits.** Handing everything to an LLM doesn't work, and doing everything by hand is too slow. Adam gives general direction for some things and very specific instructions for others (e.g. "here: this title plus the quiet boom", "here: the rock intro", "caption this sentence"). The editor must make both of these fast: **telling the LLM exactly what to do at a precise spot**, and **doing small repetitive edits by hand**.
- **CTX-007** — **The main win is saving time; the second is saving money.** It should be like Descript, but tailored to Adam's workflow, with his regular actions made super efficient. **No per-use "AI credits":** anything that can run locally (transcription, segmentation, face tracking, text animation, rendering, audio clean-up) runs locally for free. LLM calls go through Adam's own API keys, so he pays raw API cost only.
- **CTX-008** — **Built in Swift as a native macOS app.** It only needs to run locally on Adam's Mac (no browser version), performance matters most, and learning Swift is part of the fun.
- **CTX-009** — **AI help as early as possible.** The agent API (MCP) is built straight after the core editing works, so AI can help with editing, and with testing, during development. _(Decided 2026-11-24.)_

## Requirements

### Projects & structure (`PROJ`)
- **PROJ-001** — A **project holds multiple videos**: typically one **long-form** video plus **many Shorts**, all built from the same source recordings.
- **PROJ-002** — **Shared corrections propagate:** fixes to shared data, such as transcript text, word corrections and caption text, apply to every video in the project that uses that material. Fix a typo once and it is fixed in the long-form and in every short.
- **PROJ-003** — **No weird side effects:** only shared data propagates. Each video's own edits stay independent: cuts, ordering, crop/reframing, timing, overlays, caption styling and effects. A change made in a short never re-cuts the long-form, and vice versa.
- **PROJ-004** — **Choosable save locations:** projects are saved by default to a standard folder (`~/Movies/VideoEditor/`), but the default folder can be **changed in settings**, and any project can be saved to or opened from anywhere (including an external drive). The media library location can be changed too.
- **PROJ-005** — **Reference media in place, collect when needed:** imported recordings are **referenced where they are** by default (no copying, which saves disk space). A **Collect media** action copies everything a project uses into the project folder so it becomes self-contained. An **Archive project** action moves a finished project to another location, typically an **external hard drive**, to free up space on the Mac. It optionally removes the originals and caches afterwards, with clear confirmation. If referenced files move or a drive is unplugged, the project shows them as **offline** (no errors or data loss) and offers **relink**.

### Layout & UI (`UI`)
- **UI-001** — The video preview sits in the **centre** of the UI and can be adjusted directly there (e.g. position or resize elements on the canvas).
- **UI-002** — The editor for whatever is selected (timeline, transcript, properties) sits at the **bottom** of the screen, below the preview.

### Recording (`REC`)
_Added 2026-11-24, **V1** (a real need). Like Descript's built-in recorder: record straight into the editor, ready to edit._
- **REC-001** — **Record inside the editor** in three modes:
  - **Camera:** camera + microphone.
  - **Screen & Camera:** screen (full display, a window, or an area) + camera + microphone.
  - **Screen only:** just the screen, for screen shares over an existing scene (REC-010).
  Choose the camera, microphone and screen/window before recording; show a live preview and a mic level meter.
  **Audio input is the microphone only** for now; no system/computer audio.
- **REC-002** — **Ready to edit immediately:** when recording stops, the new media is saved, added to the project, and **transcribed automatically** (TXT-001) like any import, with no separate import step. _(Recordings without a mic, such as screen-only, have nothing to transcribe and are simply added.)_
- **REC-003** — **Insert into scene:** the recording is placed **into the main video at the playhead**. The scene is split there and the recording is inserted, so the rest of the video moves later. Use it for adding a new section or re-recording a part.
- **REC-004** — **Add as layer:** the recording is placed **as a layer over the current video**, starting at the playhead, without changing the main video's timing. It can then be moved, resized and reordered like any layer (OVL-005, QUICK-010). Audio options per layer:
  - **Keep the scene's audio**: the **default**, and by far the most common case (see REC-010). The layer is visual only.
  - **Replace** the scene's audio with the recording's audio while the layer plays (e.g. narrating over a demo).
  - **Mix** both.
- **REC-005** — The choice between **Insert into scene** and **Add as layer** is made **before recording** (with the last choice remembered), and can be **switched afterwards** with one action if the wrong one was picked.
- **REC-006** — **Screen & Camera is kept as separate, synced tracks** (screen, camera, mic), not baked into one picture. The layout (camera bubble size and position, camera full screen, screen only) can be changed during editing. **Default layout: screen full frame, small camera bubble bottom-right.** _(Confirmed 2026-11-24.)_
- **REC-007** — **Recording quality:** camera at its native resolution (up to 4K), screen at native Retina resolution, both treated like any other source (EXP-003: edited via proxies if needed, exported at 1080p).
- **REC-008** — **Simple controls:** a 3-2-1 **countdown**, **start/stop with a keyboard shortcut**, **pause/resume**, a visible recording indicator and timer, and the option to **hide the editor window** while recording the screen. _(Proposed by Claude.)_
- **REC-009** — **Safe recording:** recordings are written to disk continuously, so a crash or a full disk never loses what was already recorded. A warning shows when disk space is getting low. _(Proposed by Claude.)_
- **REC-010** — **Screen share over a scene, recorded along to playback.** _(The most common recording use.)_ Adam picks a spot (or selects a stretch of the transcript) in an existing scene and records a **screen share as a layer** over it. While recording:
  - the **scene plays from that spot with its audio audible**, so he can hear what he's saying and show the matching thing on screen at the right moment;
  - the screen recording is **locked in time to the playback**, so when inserted it lines up exactly with the speech it was recorded against;
  - the **mic is off by default** in this mode (nothing to record, and no echo of the playback), but it can be switched on;
  - recording stops when he presses stop, or automatically **at the end of the selected stretch** if he selected one.
  The result is a **screen-only layer** with **Keep the scene's audio** (REC-004), covering exactly the part of the scene he recorded over.

### Transcript-based editing (`TXT`)
- **TXT-001** — The recording is transcribed automatically, and the transcript is shown alongside the video. Transcription must handle **English and Czech**.
- **TXT-002** — Editing the transcript edits the video: deleting words in the text removes that part of the video, Descript-style.
- **TXT-003** — A **"Copy script"** button copies the whole transcript to the clipboard in one click. It copies the current edited version, so removed words are left out.
- **TXT-004** — Copy formats: **plain text**, and **YouTube chapter timestamps** (e.g. `0:00 Intro`, `1:42 …`), ready to paste into the video description.
- **TXT-005** — Transcription runs **locally with a Whisper-class model** and produces **word-level timestamps**, which transcript editing needs. A cloud transcription API is an optional fallback. _(Wispr Flow was checked and can't be used: it only transcribes live microphone speech and can't import audio or video files.)_
- **TXT-006** — **Correct misheard words:** when the transcription gets a word wrong, Adam can quickly fix the text of that word (e.g. double-click and retype). A correction **changes only the text, never the video or audio**: the word keeps its timing, nothing is cut or re-timed, and captions, subtitles and exports use the corrected text. Corrections propagate across the project (PROJ-002).
- **TXT-007** — Correcting a word and cutting a word must be **clearly separate actions**, so fixing a typo can never accidentally remove part of the video (TXT-002).
- **TXT-008** — **Image credits for the description:** the editor automatically builds a **credits list** for every image used in a video that needs attribution (title, author, licence, source link). It can be copied in one click, on its own or together with the chapter timestamps (TXT-004), ready for the YouTube description. The list updates when images are added or removed, and each video in the project (long-form or short) gets its own list.
- **TXT-009** — **Find & replace all** across the transcript (e.g. every "check" → "Czech"), showing how many matches were found before applying. Like TXT-006, it is a **text-only correction**: it never cuts or re-times the video, it propagates across the project (PROJ-002) and it is a single undo step.
- **TXT-010** — **Custom vocabulary:** a persistent list of words and names Adam adds once (names, Czech words, tech terms). It is used **during transcription**, so the model spells them correctly from the start, and it is **shared across all projects**. Entries can optionally hold a "commonly misheard as → correct spelling" pair, applied automatically after transcription.

### Timeline editing (`EDIT`)
- **EDIT-001** — Pressing **S** splits the clip at the playhead.
- **EDIT-002** — Clips can be trimmed by dragging their edges to make them shorter (or longer, up to the source length).
- **EDIT-003** — **Silence handling:** find every pause longer than a set threshold (e.g. 1 s) and apply one action to all of them. The threshold can be configured.
- **EDIT-004** — Two silence modes: **shorten** (every pause longer than X becomes length Y, which is the default) or **remove** entirely.
- **EDIT-005** — **Reliable silence handling:** shortening pauses must **never cut into speech**. Cuts snap to word boundaries from the transcript timestamps, so no clipped words or syllables. _(Descript's version sometimes cut real content.)_
- **EDIT-006** — **Visible gaps:** every pause is shown in the timeline/transcript with its **duration** (e.g. "1.2 s"). Clicking it selects the gap, so it can be deleted or shortened by hand, one at a time. _(Something Adam likes in Descript.)_
- **EDIT-008** — **Insert scene:** a small **+** at each scene boundary ("Insert scene", as in Descript) puts a **blank scene** in there (black and silent, 3 s by default, resizable), ready for titles, images or a recording. _(Added 2026-11-27 from Adam.)_
- **EDIT-007** — **Splits are visible scene boundaries:** after **S**, the timeline shows a clear **gap between the two clips** (not just a thin line), so they read as separate scenes. The boundary has a **transition button** (Descript-style hourglass icon, tooltip "Edit transition"): click it to add or edit a transition there (OVL-003), and the button shows the transition's length when one is set. _(Added 2026-11-27 from Adam: "In Descript you see a visible gap and you can easily put a transition in between.")_

### Fast manual editing (`QUICK`)
_From Adam's experience editing real videos: small, repetitive operations took far too long._
- **QUICK-001** — **Copy and paste several items together:** select multiple items on different tracks (e.g. a styled title **and** the sound effect under it), copy, and paste them at the playhead **as a group**, keeping their relative timing. _(Descript can't copy two things at once, so each one had to be fetched separately.)_
- **QUICK-002** — **Add overlays without cutting the video:** titles, captions, images and sounds sit on their own layers with their own start and end. Adding one **never requires splitting the main video** (no "S, S, paste into the gap").
- **QUICK-003** — **Apply to a range by selecting text:** select words or sentences in the transcript and apply something to exactly that range (title, caption, zoom, image, sound) in one action, with no manual cuts at start and end.
- **QUICK-004** — **Captions on just some sentences, in a saved style:** select the sentence(s), choose "Caption", and the default saved style (CAP-004) is applied with no need to re-set font, weight or style each time. There can be **several named caption styles** to choose from.
- **QUICK-005** — **Saved title styles:** titles work like captions: a saved, named style is applied, so only the text needs changing.
- **QUICK-006** — **Right-click → Zoom:** right-click a clip or scene and pick a zoom straight from the menu, plus a keyboard shortcut. Replaces today's four steps: cut → select video in preview → zoom → type amount.
  - **Default: 111%, eased in.**
  - Options in the same menu: other amounts (e.g. 105% / 115% / 120% / custom), since Adam varies them to keep things interesting, and **instant (punch-in) vs eased**, with adjustable ease length.
  - Both defaults can be changed in settings.
- **QUICK-007** — **Repeat at a new position:** paste or apply the same thing at many points quickly, e.g. move the playhead and paste again without re-copying.
- **QUICK-008** — **LLM help inside manual editing:** while editing by hand, Adam can tell the LLM what to do **at the current position or selection** ("title saying 'X' here with the quiet boom") and it does it there. The LLM uses his saved styles and combos (AI-002, AI-010, FLOW-001).
- **QUICK-009** — **Selection popup in the transcript:** selecting script text shows a small popup with the common actions: **Animate text** (CAP-008), **Add captions** (QUICK-004), **Record screen over this** (REC-010), and the most-used combos. _(Like Descript's popup.)_
- **QUICK-010** — **Layer order shortcuts (as in Descript):** **Shift+]** brings the selected item's layer **forward** and **Shift+[** sends it **backward**, one step at a time. For example, if the captions are behind an image, Shift+] moves them in front. Also: bring to front / send to back, and dragging layers in the timeline. The LLM and agents can change layer order too.
- **QUICK-011** — **Add and delete layers from the timeline:** right-click a layer's name in the timeline to **rename** it or **delete the layer** (and anything on it; one undo step), e.g. an empty "Computer sound" layer that's no longer used. The same menu (anywhere in the names column, including the Scene row) has **New Layer** ▸ Titles, Captions, Images, Video overlays, Screen, Sounds or Music, which adds an empty layer that new items of that kind can go on.

### Workflow accelerators (`FLOW`)
_Proposed by Claude, confirmed by Adam on 2026-11-24 (were PROP-001 to PROP-004)._
- **FLOW-001** — **Combos (saved groups):** save a group of items as one **named, reusable preset**, e.g. "Title + quiet boom" = a title in style X plus a sound effect at its start. Create one by selecting items on the timeline and choosing "Save as combo".
  - Insert at the playhead or a selection with **one click, a keyboard shortcut, or by name** ("use the title-boom combo here"), then just change the text.
  - Combos live in the **media library** and are available in **every project**.
  - Inserting keeps the relative timing of the parts. Parts with a length (e.g. a title) **fit to the selection** if there is one.
  - **Searchable combo palette**, since combos become more powerful the more there are. There can be lots of them, so finding one must be quick (by name, with recent ones first).
  - Combos can be **edited** (change the style or sound once and future inserts use it) and **duplicated** to make variants.
  - The LLM can use combos by name (AI-011), and the **editing formula** can refer to them (AI-001).
- **FLOW-002** — **Markers with instructions:** while watching the video, drop a marker at a moment (shortcut, e.g. **M**) with a short note: "rock intro here", "title: Why Czech is hard + boom", "caption this sentence". Notes can be typed or **dictated**.
  - Markers show on the timeline and in a **marker list**.
  - **"Run markers"** has the LLM carry out **all the marker instructions in one go**, as one AI run, so one undo reverts it (AI-009).
  - Each marker shows its state (**to do / done / couldn't do**, with a reason). Done markers can be kept or cleared.
  - This fits "Adam decides, the LLM edits" (CTX-006): Adam makes the calls while watching, and the LLM does the slow part.
- **FLOW-003** — **Command bar (Cmd+K):** one text box tied to the **playhead or current selection**.
  - Typed or dictated **instructions to the LLM**, carried out at that spot (QUICK-008, AI-011).
  - **Run any action by name** ("zoom 120", "caption", "insert combo title-boom", "remove gaps").
  - Suggests matching **combos, styles and library items** as you type.
- **FLOW-004** — **Edit audit log:** every edit, by Adam or the LLM, is recorded as a **structured operation**: what was done, where, with which style, combo or asset, and by whom.
  - The LLM periodically reviews the log and **suggests** improvements: new combos ("you added title + boom 9 times this video, so save it as a combo?"), formula updates ("you always zoom 111% after a cut, so add that to the formula?") and new default styles.
  - Adam **accepts or rejects** each suggestion. Nothing changes without his OK.
  - The LLM learns from **patterns and final results**, not from every step, since experiments and undos are noise. Builds on AI-006.
  - Stored locally (NFR-003).

### Audio (`AUD`)
- **AUD-001** — Simple audio controls: volume/gain per clip and overall.
- **AUD-002** — A one-click **"Studio Sound"** style enhancement (noise removal, voice clean-up) like Descript's, run **locally**.
- **AUD-003** — A **compressor** on the voice track, with a sensible default voice preset, so speech sits in an even range.
- **AUD-005** — **Level the sound across the whole video:** one action evens out loudness between clips and segments (quiet and loud parts of the recording, intro music, sound effects), so nothing jumps out and nothing gets lost. It is easy to adjust afterwards with per-clip gain (AUD-001).
- **AUD-006** — **Loud enough for YouTube:** a one-click **"Make YouTube-ready"** loudness target, applied on export (and previewable). It brings the whole mix to YouTube's playback loudness, around **-14 LUFS integrated** with a **true-peak limit of about -1 dBTP**, so the video is neither quieter than other videos nor clipped. A **loudness meter** shows the current level against the target. The target is editable in settings.
- **AUD-007** — **Music fades and ducking:** sounds and music on layers can fade in and out, and music can **turn down automatically while Adam speaks** ("lower under speech"), coming back up in pauses. _(Added 2026-11-28, Claude's proposal.)_
- **AUD-004** — Audio needs stop there: no full mixing desk or multi-effect chain is required (see Out of scope).

### Visual effects & colour (`FX`)
- **FX-001** — **Background blur:** the speaker stays sharp and the background behind them is blurred (needs person segmentation).
- **FX-002** — **Colour adjustment**, mainly to get a neutral, balanced look (white balance, exposure, contrast, saturation). A one-click "neutralise" option would be ideal.
- **FX-003** — **Chroma key (green screen):** remove the green background from an overlay clip, e.g. a "like & subscribe" animation, so only the foreground shows over the main video.
- **FX-004** — **Ken Burns slow zoom:** a slow zoom and/or pan across a clip or image, set by a start framing and an end framing. It can be **added by hand** to any clip, and the **editing formula** can also apply it. It is *not* applied automatically to every talking-head shot.

### Overlays & transitions (`OVL`)
- **OVL-001** — Images can be added on top of the video and positioned, resized and timed.
- **OVL-004** — **Paste images from the clipboard** (Cmd+V) straight onto the timeline at the playhead. A pasted image is **saved into the project automatically**, with no need to save a file first.
- **OVL-005** — Image overlays can be **full screen** or **partial** (any size and position, e.g. a logo in a corner). Quick presets for full screen and common positions.
- **OVL-006** — **Photos and video clips** can be inserted into the video, either as an overlay on top of the main footage (e.g. picture-in-picture) or as a full-screen cut-away.
- **OVL-007** — **Quick image search at a point in time:** **right-click** on the timeline ("Insert image…") or press **Cmd+I** to open a search modal tied to that position (the clicked spot, or the playhead for Cmd+I).
- **OVL-008** — The modal searches **Creative Commons / openly licensed images** by keyword (e.g. "devil") and shows results as a grid. Picking one downloads it into the project and inserts it as an image overlay **starting exactly at that position**.
- **OVL-009** — Each inserted image keeps its **source, author and licence** with it, so credit can be given where the licence requires it (feeds TXT-008).
- **OVL-010** — **Default duration:** an inserted image lasts **until the end of the current sentence** (sentence boundaries come from the transcript). It can be trimmed or extended by hand as normal.
- **OVL-011** — **Commercial-use filter:** search **only shows images that can be used commercially**, because the YouTube videos may be monetised. Licences that forbid commercial use (e.g. CC BY-NC variants) are hidden.
- **OVL-012** — **Default placement:** an inserted image appears **small and centred** on the frame, keeping its aspect ratio. It can then be resized or moved, or switched to full screen with a preset (OVL-005).
- **OVL-013** — **Titles** (styled text overlays) can be placed anywhere on the frame and positioned differently each time.
- **OVL-003** — **Crossfade** transitions between clips or scenes, with adjustable duration (typically 200–800 ms), added from the transition button on a split (EDIT-007). Also a **cross zoom** (the outgoing scene zooms in with a zoom blur, the incoming one arrives zoomed in and settles), added 2026-11-27 at Adam's request. Other transition types are not needed for now.

### Captions & subtitles (`CAP`)
- **CAP-001** — Captions can be generated from the transcript. _(Was OVL-002.)_
- **CAP-002** — Captions can be applied to **selected parts** of the video, not only the whole video.
- **CAP-003** — Two caption styles: **animated word-by-word** and **static**.
- **CAP-004** — **Saved caption style:** design the look once, save it, and reuse it on every video by default. It can still be edited. Custom styles (font, weight, etc.) **must be savable**: Adam couldn't find a way to save a custom style in Descript.
- **CAP-005** — **Translated subtitles:** a Czech-language video can get subtitles in **both Czech and English** (and vice versa if needed). The translation is generated automatically and can be edited.
- **CAP-006** — Export caption tracks as separate **SRT/VTT** files for upload to YouTube, one file per language. _(Confirmed.)_
- **CAP-007** — Translation is done by an **LLM** through a configurable provider (**OpenAI or Claude** endpoint).
- **CAP-008** — **Animate text:** select script text → "Animate text" turns those words into an **animated text overlay**, timed to the speech (like Descript's feature, but better):
  - A **growing library of animation templates**, not a fixed six. New ones can be added over time (by Adam or generated by the LLM) and saved as named styles.
  - Rendered **locally**, with **no AI credits** (CTX-007).
  - Templates can be part of combos (FLOW-001) and used by the LLM by name.

### Media library & assets (`LIB`)
- **LIB-001** — A **media library** holds reusable clips such as the standard intro, the standard outro and other recurring clips, so they can be dropped into any project.
- **LIB-003** — The library can be **linked to a local folder**, and its contents stay in sync with that folder.
- **LIB-004** — Clips or segments from the **current project** can be sent into the library easily (e.g. "Save to library" on a selection).
- **LIB-007** — **Right-click an image** (pasted or imported) → **"Add to media library"**, so it is available in every project (e.g. a logo).
- **LIB-008** — The library also holds **sound effects and music** Adam reuses (e.g. the quiet boom, the rock music intro), so they can be called by name, by Adam or by the LLM.
- **LIB-009** — The library also holds **combos** (FLOW-001), **caption and title styles** (CAP-004, QUICK-005) and **text animation templates** (CAP-008), all shared across projects.
- **LIB-002** — **B-roll from a stock library**, preferring free or cheap sources such as Pexels or Storyblocks. Real stock footage is preferred over AI-generated; AI generation is optional and low priority.
- **LIB-005** — **Search** B-roll from inside the editor and drop results onto the timeline.
- **LIB-006** — **AI-suggested B-roll** based on what's being said in the transcript. _(Nice to have.)_

### Shorts (`SHORT`)
- **SHORT-001** — Shorts (vertical, short-form clips) can be made easily from a long-form video. This covers picking the segment, reframing to vertical, and exporting as its own video.
- **SHORT-002** — **Adam picks the moments.** A **text box** lets him describe the short he wants (which section, hook, any notes), and the AI builds it from that brief.
- **SHORT-003** — The same short request can be sent through an **API endpoint**, so other tools, specifically Adam's **Grokbot**, can request a short.
- **SHORT-004** — **Auto-follow vertical crop:** when reframing to 9:16, the crop **tracks the speaker** automatically (face/person tracking). It can be adjusted by hand where tracking gets it wrong.
- **SHORT-005** — Shorts live **inside the same project** as their long-form video (see PROJ-001 to PROJ-003).

### AI editing & agent API (`AI`)
- **AI-001** — Adam can give the AI his **editing formula**: the structure and rules he follows when editing a video. The AI then applies it to a new recording to do the edit.
- **AI-002** — The editor exposes an **API for editing**, so any AI agent Adam connects (and different agents, not just one) can perform edits: cut, trim, add overlays, apply effects, captions, transitions, and so on.
- **AI-003** — The API covers the same operations a person can do in the UI, so nothing is UI-only.
- **AI-004** — **Multiple formulas.** There can be many editing formulas, with one set as the **default**. The formula is **chosen per video** (long-form or short). A formula is primarily a **template project**, optionally with written rules (markdown) alongside it.
- **AI-005** — The AI **applies edits directly**, with no approval step. Iteration happens afterwards.
- **AI-006** — **Learn from corrections:** after the AI edits something (e.g. a short) and Adam makes further changes by hand, he can tell the AI to fold those changes into the formula **for next time**. Ideally the AI can see the difference between its edit and Adam's final version.
- **AI-007** — The editing API is offered both as a **REST API** and as an **MCP server**. **Built early**, right after core editing (CTX-009).
- **AI-008** — Agents only need to work **while the app is open**. Headless operation (app closed) is a *nice to have*.
- **AI-009** — **AI runs are undoable:** each AI run is a **single undo step**, so one undo reverts the whole AI edit. There is a **history of AI runs** to roll back to.
- **AI-010** — **Manual and AI editing side by side:** Adam can always step into the editor and change anything by hand, whether before, after or between AI runs. Neither mode locks the other out, and both edit the same project.
- **AI-011** — **Precise, position-specific instructions:** besides whole-video formulas, the LLM can take targeted instructions tied to an exact spot or range ("here: title + boom", "caption this sentence", "rock intro here") and carry them out precisely. _(See CTX-006, QUICK-008, FLOW-002, FLOW-003.)_
- **AI-012** — The API exposes **combos, markers and the audit log** (FLOW-001, FLOW-002, FLOW-004), so external agents can list and insert combos, read and complete markers, and read the edit history.

### Export (`EXP`)
- **EXP-001** — Export the **long-form video** for YouTube at **1080p** only. Frame rate **matches the source recording** (30 or 60 fps), which is what YouTube recommends. Default 30 fps for talking-head footage. The YouTube loudness target (AUD-006) is applied on export.
- **EXP-002** — Export **Shorts** as vertical videos (1080×1920) for YouTube Shorts.
- **EXP-003** — **4K (and mixed-resolution) sources:** recordings can be **up to 4K**, possibly mixed in one project (e.g. a 4K camera recording plus a 1080p screen recording or clip). **Output is always 1080p** (EXP-001/002). Editing and playback must stay as smooth with 4K sources as with 1080p. The extra resolution is put to use: zooms (QUICK-006, FX-004) and the vertical crop for Shorts (SHORT-004) are taken from the full-resolution source, so they stay sharp.

## Non-functional requirements
- **NFR-001** — Agent-agnostic: the editing API must not be tied to one AI provider or agent. _(From AI-002.)_
- **NFR-002** — **Native macOS app in Swift, performance first.** Playback, scrubbing and effects must feel smooth, more so than Descript, which struggles at times. No browser or web version. Smooth with **4K sources** too (EXP-003). _(Decided 2026-11-24; see CTX-008 and *Stack*.)_
- **NFR-003** — Single user, local-first. No auth, cloud sync or multi-tenant concerns. _(From CTX-003.)_
- **NFR-004** — LLM provider is configurable (OpenAI or Anthropic) for translation and AI features. _(From CAP-007.)_
- **NFR-005** — **Speed of small operations is a first-class goal.** Common edits (insert a styled title, caption a sentence, zoom a scene, remove a gap, insert a combo, reorder a layer, record a screen share over a stretch) should take one action or shortcut, not a multi-step sequence. _(From CTX-006 and the QUICK, FLOW and REC sections.)_
- **NFR-006** — **One operation layer:** every edit, whether from the UI, a shortcut, the command bar, markers or an external agent, goes through the **same operation API**. That is what makes undo, the audit log (FLOW-004) and agent editing (AI-003) consistent.
- **NFR-007** — **Low running cost:** local models wherever practical. Show the **LLM cost per AI run**, so it's visible. _(From CTX-007.)_
- **NFR-008** — **Safe with external drives and moved files:** an unplugged drive or a moved file never causes data loss or a crash. Media shows as offline until it is reconnected or relinked (PROJ-005).

## Build priorities (agreed 2026-11-24)
_The design phase covers **everything**. These tiers only decide what gets built first. V1 = "I can edit a real video in it, faster than in Descript". Milestone order is in the design doc, with the **MCP API built right after core editing** (CTX-009)._

**V1: fast editing core + LLM at the cursor + recording**
- Foundation: NFR-001–008, PROJ-001–005 (data model designed for multiple videos from day one; the UI can start with long-form only), UI-001–002
- Transcript: TXT-001–007, TXT-009, TXT-010, TXT-003–004
- Timeline: EDIT-001–008
- AI (early): AI-002, AI-003, AI-007 (MCP), AI-009, AI-010, AI-011, QUICK-008, FLOW-003 (command bar)
- Fast manual editing: QUICK-001–007, QUICK-009, QUICK-010 (layer order), FLOW-001 (combos)
- Overlays & text: OVL-001, OVL-003–005, OVL-012, OVL-013, CAP-001–004, CAP-008
- Audio: AUD-001–003, AUD-005 (levelling), AUD-006 (YouTube loudness)
- Look & effects: FX-001 (background blur), FX-002, FX-003 (chroma key), FX-004
- Library: LIB-001, LIB-003, LIB-004, LIB-007–009
- Export: EXP-001, EXP-003 (4K sources → 1080p output), CAP-006
- **Recording: REC-001–010** _(moved into V1 at Adam's request: "a real need")_

**V2: AI-heavy workflow, Shorts, richer visuals**
- AI-001, AI-004–006, AI-012 (formulas and learning)
- FLOW-002 (markers), FLOW-004 (audit log + suggestions)
- SHORT-001, SHORT-002, SHORT-004, SHORT-005, EXP-002
- OVL-006–011, TXT-008 (image search + credits) _(image search and credits built 2026-12-05)_
- CAP-005, CAP-007 (translated subtitles)

**Later**
- LIB-002, LIB-005, LIB-006 (stock B-roll + AI suggestions) _(B-roll search built 2026-12-05; Pixabay since Pexels paused new API keys)_
- SHORT-003 (Grokbot endpoint; easy once the API exists)
- AI-008 (headless agents)

## Stack (decided 2026-11-24: native Swift)
**Decision:** a fully native macOS app in **Swift**, using Apple's own media frameworks. _(Was option C.)_

**Why:** performance comes first, and the app only ever runs locally on Adam's Mac, so a browser-based engine (Descript's approach) buys nothing. Apple's frameworks give the features below locally, for free, and hardware-accelerated. Learning Swift is a bonus.

**Building blocks (candidates for the design phase):**
| Need | Apple framework / library |
|---|---|
| UI | **SwiftUI**, with **AppKit** where SwiftUI is limiting (the timeline and transcript editor will probably need AppKit or custom views for speed) |
| Timeline, playback, export | **AVFoundation** (AVComposition for non-destructive editing, AVPlayer for preview, AVAssetWriter for export with hardware H.264/HEVC encoding) |
| Compositing & effects | **Core Image** + **Metal** (custom compositor for overlays, zoom, Ken Burns, colour) |
| Background blur (FX-001) | **Vision** person segmentation, run locally |
| Chroma key (FX-003) | Core Image filter / small Metal shader |
| Speaker tracking for Shorts (SHORT-004) | **Vision** face/person tracking |
| Recording (REC) | **AVFoundation capture** (`AVCaptureSession`) for camera + mic; **ScreenCaptureKit** for screen; **AVAssetWriter** to write each track to disk; playback-locked recording for REC-010 |
| Audio: gain, compressor, limiter (AUD-001/003/006) | **AVAudioEngine** / Audio Units (Apple's built-in dynamics processor and peak limiter) |
| Loudness measurement & levelling (AUD-005/006) | EBU R128 measurement (e.g. **libebur128**, or FFmpeg's loudnorm) |
| Studio Sound (AUD-002) | Local noise suppression model (e.g. **RNNoise** or **DeepFilterNet**), to evaluate |
| Transcription (TXT-005/010) | **whisper.cpp** with Metal acceleration (word timestamps, Czech + English, vocabulary via initial prompt) |
| 4K editing (EXP-003) | Background **1080p proxy** generation (AVFoundation, e.g. ProRes Proxy) for smooth preview; export from the originals |
| Media on external drives (PROJ-005) | Security-scoped bookmarks + file fingerprints for relinking |
| Odd formats / conversion | **FFmpeg** as a fallback |
| Text animations (CAP-008) | **Core Animation / Metal** templates defined as **data** (e.g. JSON: keyframes, timing per word, style), so the LLM can write new templates without new code. _(Remotion is React-only, so it's out with the Swift choice.)_ |
| Agent API (AI-002/007) | Local **HTTP server** inside the app + an **MCP server** wrapping it |
| Project / timeline data | Codable Swift models saved as files. Consider **OpenTimelineIO** concepts for the timeline structure. |

**First design task, a validation spike:** a tiny Swift prototype that loads a 30-minute recording (**1080p and 4K**), scrubs smoothly, splits, adds a title overlay, applies Vision background blur in real time, and exports at 1080p. This confirms the performance before the full design.

**For the record (options considered):** A, Electron with a web media engine (what Descript does); B, an Electron UI with a native engine; C, native Swift (chosen); D, Tauri + Rust (ruled out because of WebKit's weaker video support).

## Technical notes
- **Image search source (OVL-008):** the **Openverse API** (run by WordPress, successor to Creative Commons' own CC Search) indexes hundreds of millions of CC-licensed and public-domain images from Flickr, Wikimedia Commons, museums and others. It is free, most endpoints need no API key, and it returns licence and attribution with each result. Pexels/Pixabay could be added as extra sources. Its licence filter can cover OVL-011, and its attribution data can feed TXT-008.
- **Custom vocabulary (TXT-010):** Whisper accepts an initial text prompt, so vocabulary words can be fed in there to bias spelling. The "misheard as → correct" pairs act as a safety net applied after transcription.
- **Audit log (FLOW-004):** comes almost for free with NFR-006. Each edit is already a structured record, so logging it is trivial. Logging operations is far more useful to an LLM than screen recordings.
- **Combos (FLOW-001):** can be stored as a small timeline fragment (items plus relative offsets plus style references), which is the same data the clipboard uses for multi-item copy (QUICK-001). So "Save as combo" is basically "save this clipboard with a name".
- **YouTube loudness (AUD-006):** YouTube turns loud uploads down to its reference level but doesn't turn quiet ones up much, so a quiet master just sounds quiet. That's why targeting about -14 LUFS with a true-peak limiter matters.
- **4K → 1080p (EXP-003):** a 4K frame is twice as wide and twice as tall as 1080p. So zooms up to **200%** lose no sharpness, and a full-height 9:16 crop from a 4K landscape frame (about 1215×2160) scales down to 1080×1920 with no quality loss. That makes a 4K camera a real advantage for Shorts.
- **Recording as separate tracks (REC-006):** recording screen, camera and mic as separate files with a shared clock keeps every layout option open during editing, and lets background blur (FX-001) apply to just the camera. A recording is then just another source in the project, so everything else (transcript, proxies, export) works on it unchanged.
- **Recording over playback (REC-010):** the scene plays from the chosen word while the screen is captured, and the app notes the exact moment playback and capture both started. The screen layer is then anchored to that word, and its frames line up with the speech they were recorded against. Because the mic is off by default in this mode, the playback audio from the speakers can't leak into the recording. If the mic is switched on, headphones are recommended.

## Out of scope
- Advanced audio work beyond gain, Studio Sound, compression, levelling and loudness targeting (e.g. EQ chains, multitrack mixing, music production).
- Commercial release, multiple users, accounts, licensing. _(From CTX-003.)_
- Transition types other than crossfade (for now).
- Windows and Linux support; any browser/web version.
- Export resolutions above 1080p (e.g. 4K). _(4K **input** is supported; see EXP-003.)_
- Wispr Flow as the transcription engine (it can't import files).
- Non-commercial-licence images (hidden from search; see OVL-011).
- Per-use AI credits or paid AI subscriptions inside the app (CTX-007).
- Remote recording of guests or multi-person recording sessions (Descript's "Rooms"). _(Assumed; this is a solo tool, CTX-003.)_
- **Recording system/computer audio** (for now; mic only, REC-001).

## Open questions
_None open. Resolved 2026-11-14: 1, 2, 4, 5, 6, 7, 9. Resolved 2026-11-19: 3, 8, 10–18. Resolved 2026-11-23: 19, 20, 21. Resolved 2026-11-24: 22–28. Answers were folded into the requirements above. Remaining design-level choices (e.g. proxy format) are tracked in the design doc._

## Change log
- 2026-11-14 — Doc created.
- 2026-11-14 — Batch 1 added: Descript as reference, layout, transcript editing, cut/trim, silence removal, audio (Studio Sound, compressor), background blur, colour, chroma key, image overlays, captions, transitions, media library, B-roll. 8 open questions logged.
- 2026-11-14 — Added TXT-003 (one-click copy of the whole script) and open question 9.
- 2026-11-14 — Batch 2 added: shorts from long-form (SHORT-001), editing formula for AI (AI-001), agent editing API (AI-002/003, NFR-001), slow zoom (FX-004), CTX-002. Open questions 10–14 logged.
- 2026-11-14 — Answers to open questions applied: new CTX-003–005, TXT-004, EDIT-004, LIB-003–006, CAP section (captions moved out of OVL, plus translated subtitles), crossfade-only transitions, EXP section, NFR-002/003. Out of scope expanded. New questions 15–17.
- 2026-11-19 — Added OVL-004 (paste images from clipboard), OVL-005 (full-screen or partial image overlays), OVL-006 (photos and video clips as overlays or cut-aways). New question 18.
- 2026-11-19 — Answers to questions 3, 8, 11–18 applied: TXT-005 (local Whisper; Wispr Flow ruled out), 1080p export with frame rate matching the source, SHORT-002/003 (short brief text box and API for Grokbot), AI-004–008 (multiple formulas, direct edits, learn from corrections, REST + MCP, headless as nice to have), Ken Burns zoom, CAP-006 confirmed, CAP-007 (LLM translation), chapter timestamps, LIB-007 (right-click → add to library), NFR-004. Questions 10 and 12 narrowed.
- 2026-11-19 — Questions 10 and 12 resolved: new PROJ section (multiple videos per project, shared corrections propagate, per-video edits stay independent), SHORT-004/005 (auto-follow crop, shorts in the same project), AI-009 (each AI run is one undo step, with history), AI-010 (manual and AI editing side by side).
- 2026-11-19 — Added TXT-006 (correct misheard words without touching the video) and TXT-007 (correcting and cutting are separate actions). New question 19.
- 2026-11-21 — Added OVL-007–009 (image search modal via right-click or Cmd+I, insert at that position, keep licence and attribution). Added a technical-notes section (Openverse as candidate source). New questions 20–21.
- 2026-11-23 — Added OVL-010 (inserted image lasts until end of sentence), OVL-011 (search hides images not licensed for commercial use) and TXT-008 (auto-built credits list for the description). Question 21 resolved; question 20 narrowed to default position.
- 2026-11-23 — Questions 19 and 20 resolved: TXT-009 (find & replace all, text-only), TXT-010 (custom vocabulary used during transcription, shared across projects), OVL-012 (images from search default to small and centred).
- 2026-11-23 — Lessons from real editing: CTX-006 (collaborative model: Adam decides, LLM edits), new QUICK section (multi-item copy/paste, overlays without cutting, apply to a transcript selection, captions on selected sentences in a saved style, saved title styles, right-click zoom, repeat at a new position, LLM help at the cursor), EDIT-005/006 (silence that never cuts speech, visible gap durations), OVL-013, LIB-008, AI-011, NFR-005, CAP-004 strengthened. Claude's proposals PROP-001–004 (combos, markers, command bar, audit log). New questions 22–23.
- 2026-11-24 — All four proposals confirmed by Adam and promoted to requirements in a new FLOW section: FLOW-001 combos (searchable palette, editable, fit to selection, usable by the LLM and formulas), FLOW-002 markers with instructions (run all in one AI run, status per marker), FLOW-003 command bar (Cmd+K), FLOW-004 edit audit log (suggestions Adam accepts or rejects). Also added LIB-009, AI-012, NFR-006 and a combos technical note. Question 22 resolved.
- 2026-11-24 — Zoom default set (111%, eased, with other amounts and punch-in as options). Added CTX-007 (save time first, money second, no AI credits), QUICK-009 (selection popup), CAP-008 (Animate text with a growing local template library), NFR-007 (low running cost, show LLM cost per run). Added a draft *Build priorities* section (V1 / V2 / Later) and a *Stack options* section (Descript's stack, options A–D, libraries, leaning, spike). Question 23 resolved; new questions 24–25.
- 2026-11-24 — V1 scope agreed, with background blur (FX-001) and chroma key (FX-003) moved into V1. Added AUD-005 (level sound across the video) and AUD-006 (one-click YouTube loudness, about -14 LUFS / -1 dBTP, with a meter). **Stack decided: native Swift** (CTX-008, NFR-002). The *Stack* section was rewritten with framework choices; Remotion dropped in favour of data-defined Core Animation/Metal text templates; the spike is now a Swift validation. Questions 24–25 resolved. Status: ready for design.
- 2026-11-24 — Added EXP-003 (4K and mixed-resolution sources, always 1080p output, zooms and Shorts crops taken from full resolution). Updated NFR-002, the V1 list, the stack table, the spike and out of scope; added a 4K → 1080p technical note.
- 2026-11-24 — Design decisions from Adam: PROJ-004 (choosable save locations), PROJ-005 (reference in place, Collect media, Archive to an external drive, relink), QUICK-010 (Shift+[ / Shift+] layer order, as in Descript), CTX-009 and AI-007 (MCP API built early), NFR-008 (safe with external drives). V1 list updated.
- 2026-11-24 — New **Recording (REC)** section: REC-001 (Camera and Screen & Camera modes), REC-002 (auto-added and transcribed), REC-003 (Insert into scene), REC-004 (Add as layer), REC-005 (choose before, switch after). Claude's proposals: REC-006 (separate synced tracks), REC-008 (countdown and shortcuts), REC-009 (crash-safe recording). Also REC-007 (quality). Stack table, technical note and out of scope updated. Tentatively V2; open questions 26–28.
- 2026-11-24 — Adam's answers on recording: **Recording moved to V1**. New **Screen only** mode (REC-001). Layer audio default changed to **keep the scene's audio**, with replace and mix as options (REC-004). New **REC-010**: record a screen share over a scene while it plays back with audio, locked to the playback, mic off by default, optional auto-stop at the end of a selection. REC-006 layout confirmed. **Mic only**, no system audio. "Record screen over this" added to the selection popup (QUICK-009). Recording-over-playback technical note added. Questions 26–28 resolved.
- 2026-11-27 — Added EDIT-007 (splits show a visible gap between scenes, with a transition button like Descript's; feeds OVL-003). V1.
- 2026-11-27 — Added EDIT-008 (Insert scene: + at a scene boundary adds a blank scene) and the cross zoom transition (OVL-003). V1.
- 2026-12-05 — Fix (TXT-001): on "The C1 Plan" (English speech) whisper, always told Czech, looped on made-up Czech ("a je mi hodně výsledky" ×8) in chunks that start with "And…" ("a" is Czech too); 17 such stretches across two takes. Looping chunks (a phrase repeated 3+ times in a row, 6+ extra words) are now recognised again in the language of the neighbouring chunks (English, or Czech with no carried context and beam search) and the result that loops less is kept. Reproduced and verified on the real audio.
- 2026-12-05 — Sidebar ▸ Media: right-click ▸ **Add to Timeline** (As a New Scene at the Playhead / On a Layer at the Playhead) and drag onto the timeline, for takes and other project files (Adam's request). The same source is reused (matched by its file's location), so a take keeps its transcript; a scene goes at a nearby scene boundary or the start of the word, never mid-word.
- 2026-12-05 — Fix: a take recorded "As a layer" into an empty project became a muted bubble over a zero-length timeline (Adam's 12-minute "The C1 Plan" take looked lost). In a video with no scenes a take now always goes into the scene, the recorder says so, and opening a project repairs a take stranded that way (one undo step, with a notice).
- 2026-12-05 — Recorder: a dashed head-and-shoulders **framing outline** over the camera preview (Adam's request, to centre himself), with a centre line; preview only, never recorded; toggle at the top right of the preview, on by default and remembered.
- 2026-12-05 — New **Settings ▸ API Keys** tab (Adam's request): the Anthropic and Pixabay keys in one place, each with saved status (last four characters), paste to replace, Remove and a link to get one. The Anthropic key moved there from the AI tab. Keys stay in the Keychain.
- 2026-12-05 — B-roll search switched from Pexels to **Pixabay**: Pexels has paused new API keys, and Adam has a Pixabay key. Same sheet and placement; Pixabay can't filter by shape, so clips in the frame's shape are listed first. Real footage only (no animations), safe search on. Pixabay clips need no credit (Pixabay Content License). Limit 100 searches a minute.
- 2026-12-05 — Built LIB-002/LIB-005 with Pexels only (Adam: "pexels should be good enough"): Insert B-roll… (right-click the scene row, or ⇧⌘B) searches Pexels videos (landscape, or portrait in a Short; at least Full HD), hover plays a muted preview, a picked clip downloads (smallest version ≥ 1080 on its short side) onto a Video overlays layer, full frame, volume 0, until the end of the sentence (capped at the clip's length). Free Pexels API key pasted into the sheet, kept in the Keychain; "Videos provided by Pexels" link shown as Pexels asks. Openverse has no video, so it wasn't an option.
- 2026-12-05 — Image credits easier to find: a selected searched image shows its credit in the inspector (Credit section, with Copy All Image Credits), and Edit Video ▸ Copy Image Credits.
- 2026-12-05 — Built OVL-007–011, TXT-008 and LIB-007: image search through the Openverse API (right-click the scene row ▸ Insert Image…, or ⇧⌘I since ⌘I is Add Video…), commercial-use licences only, 20 results per search (the anonymous limit), the picked image downloaded into the project and placed at that spot until the end of the sentence (2–15 s), its credit (title, author, licence, page) kept on its `SourceMedia`; Transcript ▸ Copy ▸ Copy Image Credits / Copy Chapters and Image Credits; right-click an image ▸ Add to Library.
- 2026-12-04 — Added QUICK-011 (right-click a layer's name: Rename Layer…, Delete Layer, New Layer ▸ kind). Done: a new `deleteLayer` edit removes the layer and its items, and points the transcript and any voiceover captions that used it back at the scenes' words.
- 2026-12-04 — Readability refactors (no behaviour change unless noted): test launch switches moved to `Testing/LaunchOptions.swift` (DEBUG only); one place for the single-key shortcuts (`EditorSession+Shortcuts`; the timeline now handles C, and T beeps when no title can be added); `DraftSlider` / `VolumeRow` / `BlurStrengthRow` for inspector sliders; `StyleControls` shared by the caption and title style editors; anchor helpers (`Anchor.shifted`, `isAbsolute`, `anchor(at:keepingKindOf:)`), `Segment.continuation`, `ResolvedVideo.freeLayer`, `Video.spineIndex`/`setOnScene`, `Item.ending`/`starting`; agent tools carry their command-bar status; one `AssistantClient` (model, prices, cost, retries) used by the translator too (translation now honours `-AssistantURL`); export state in `ExportJob`; scene and item edits moved out of inspector views (`EditorSession+Scenes`), `TitleInspector.swift`; preview overlays in their own view (`ItemOverlays`), so playback redraws only them; dead code and misplaced comments removed; EditorCore tests split by area.
- 2026-12-04 — Speed work, measured on a 30-minute-sized test project (5,000 words, 300 cuts; debug build): resolving 186 → 6 ms, transcript tokens 540 → 11 ms, subtitles 810 → 10 ms, caption cues 655 → 8 ms, and tightening every gap 158 s → 20 ms (it re-resolved the video after every cut; now one pass). Words are found by binary search (`Transcript.indices(midpointIn:)`) and a per-resolve word table (`ResolvedVideo.transcriptWord`); `Script.tokens`/`summary`, `Pauses.find` and `Subtitles.cues` take the session's cached `resolved`. The session no longer re-resolves on transcription progress ticks, and caches the cut/gap list and other videos' lengths per edit. Timeline mouse-moves only check buttons near the pointer; waveforms draw as one shape; the find bar searches once per keystroke. Results checked identical to the old code on all of Adam's projects (tightened piece edges differ by < 1e-12 s). `SpeedTests` (EditorCore) keeps time budgets; `SessionCacheTests` checks the caches refresh after edits.
- 2026-12-04 — App test suite (before the speed work): `AgentToolTests` covers every agent tool through `AgentTools.run` (results, the edit made, refusals, undo and one-undo-step runs; every listed tool is handled); `EditorSessionTests` covers export blockers, saving + audit log + undo, Shorts' tighten-pauses setting, renaming projects (clash, busy). Tests can't touch Adam's data: settings go through `UserDefaults.app`, which under tests is a separate emptied domain with projects, library and skills folders in a temporary folder; the test host shows no editor window. 42 app tests.
- 2026-12-04 — Bug fixes from the refactor review, each with a regression test: (1) after switching videos (e.g. to a Short) the timeline and transcript kept showing the previous video until the next edit; they now rebuild on `EditorSession.contentKey` (revision + video). (2) Transcribe Again moved markers to 0:00; `setTranscript` now re-anchors markers like items. (3) While an agent's tool waited (`get_export`, reading a file for `add_media`), Adam's edits were labelled as the agent's and his errors went to the agent; `EditorSession.pausingAgent` lifts the agent's labels during the wait. (4) Opening another project (File ▸ Open, Home, a link, New Project) mid-export dropped the export; it's now refused with an alert, and the old project's background jobs (`startJob`) are cancelled on `close()`, including the whisper process. Opening the project that's already open keeps its session (and undo). New app test target `VideoEditorTests`.
- 2026-12-03 — The app is called **Sharpee**: menu bar, About, Dock name, permission prompts and messages, docs, the MCP server name (`sharpee`, and in the Claude Code command) and project links (`sharpee://…`; old `videoeditor://` links still open). Kept as "VideoEditor" so nothing is lost: the Xcode target and scheme, bundle id `com.adamdrake.VideoEditor` (settings, agent token, camera/mic/screen permissions), Keychain item, `~/Movies/VideoEditor` and Application Support folders, `.vedproj`, the repo.
- 2026-12-03 — Agents can export (AI-003, EXP-001): `export_video` starts the same export as File ▸ Export (video, file, format h264/hevc, subtitles; default path as the panel suggests, numbered; never overwrites; refused with the export blocker's reason, e.g. Studio Sound still preparing) and returns at once; `get_export` reports running/progress, finished (size, subtitle files) or failed, optionally waiting up to 50 s. `EditorSession.exportFile` / `exportEnded` remember the outcome. So Grokbot can deliver a finished Short.
- 2026-12-03 — Agents and voiceovers (AI-003): on a video whose speech is a voiceover, `get_transcript` lists the voiceover's words as heard (`ResolvedVideo.voiceoverWords`: the transcript's layer, or every sound layer with an in-app recording), with start and end times; `words_from: "footage"` gives the muted footage words. Word numbers in `create_short` / `insert_clips` follow the same numbering; `cut` with `voiceover: true` silences voiceover words or a stretch (`cutLayer`), and `cut` by word numbers without it is refused there. Before, agents saw the footage's muted words and could cut the wrong thing.
- 2026-12-03 — Project links (AI-002, AI-012): File ▸ Copy Project Link / Home ▸ Copy Link give `videoeditor://open?project=<id>&path=<path>&video=<name>`; the app opens it when clicked (URL scheme), and agents get `list_projects` and `open_project` (link, name or path; refused while the open project is busy with its files), plus `get_overview.link`. A stale path falls back to finding the project id among known projects. Adam: wanted to hand Grokbot a link and say "make a Short from this project".
- 2026-12-02 — QUICK-001: copying a scene also copies what's locked to its footage (a take's camera and computer sound), trimmed to the scene's stretch and unlocked (`Fragment` parts with `mediaOffset` into their files), since a pasted copy is a repeat and locked items don't follow repeats. Adam: copying a 5 s piece of a screen take to the start lost the camera and computer sound, and selecting those layers copied them whole.
- 2026-12-02 — Titles' box width (OVL-013), like captions' (CAP-004): `Item.titleWidth` (fraction of the frame, nil = fits the text), handed to the renderer as `TitleStyle.boxWidth` (not saved with styles). The renderer wraps words to the room inside the box and draws the box that wide (centred lines centre in it). Selected titles show the dashed box with side handles (one undoable edit per drag, sides stop at the frame's edges); inspector ▸ Position ▸ Box width and Fit Text.
- 2026-12-02 — EDIT-008: a "+" at the very start of the first scene (Adam couldn't put scenes in before it). Inserting a scene (blank, dropped, pasted or combo) now also moves fixed-time items and markers at or after the insert point later by its length (`Spine.makeRoom`); before, only word-anchored ones moved, so e.g. a Short's voiceover in fixed-time pieces went out of sync.
- 2026-12-02 — Background blur (FX-001) on camera videos on layers, e.g. a take's camera locked to its screen recording (Adam: the only way to blur it was to unlock it from the take). `Item.blur` (nil in older files), set in the media inspector's Background blur section (on/off, strength, and Same for all for every piece of the same recording); it stays locked to the take and is kept when the take is cut or split. Drawn by `LayerOverlays` with the same live/prepared outlines as scenes; prepared outlines are made for blurred layer videos too and export waits for them.
- 2026-12-02 — Captions' box (CAP-004): selected captions show the box their lines wrap in (`CaptionStyle.maxWidth`, centred on the item's x) as a dashed outline with side handles; dragging one changes the width with the other side fixed, re-wrapping live, saved as one edit (width + position). Inspector ▸ Look ▸ Box width (15–100%). So captions can sit in a narrow box at one side of the frame.
- 2026-12-02 — The end card is now the combo "End Card" (Adam: the setting was hard to find, couldn't be inserted by hand on a Short made by hand, and wasn't editable). Made once on launch from the old settings: a solid-colour image scene plus two centred titles (`EndCard.fragment`), so it's inserted like any combo and edited like any title. Settings ▸ General ▸ End card and project menu ▸ Add End Card are removed; new Shorts append the End Card combo if it exists. Titles in a font that isn't installed now fall back to the system font at the right weight.
- 2026-12-02 — FLOW-002 built (markers with instructions), and the marker part of AI-012: `Marker` (anchor, note, status todo/done/failed, reply) stored per video (`Video.markers`, saved only when there are some), ops `addMarker` / `updateMarker` / `deleteMarkers`, copied by Duplicate Video. M (transcript, timeline) pauses and opens a note sheet (dictation works there); flags on the timeline ruler coloured by state with the note; a Markers list in the sidebar with Run Markers and Clear Done. Run Markers sends every to-do marker with the words heard around it to Claude in one command-bar run (effort medium), so the edits and the status changes are one undo step. Agent tools `list_markers`, `add_marker`, `complete_marker`; get_overview reports `markers_to_do`. Still to come for AI-012: the audit log in the API.
- 2026-12-02 — Fix: dragging a title's edge on the timeline. Edges attached to speech could only land on a scene word's edge, so a title over footage with few words (muted under a voiceover) couldn't get shorter. Now only captions of the scenes' words jump word to word; titles and other items move freely with the usual snapping and stay attached to the speech at their new place.
- 2026-12-02 — Captions of a voiceover (CAP-001/002 with Words from: Voiceover): `Captions.layer` makes a captions item read its words from a sound layer (`layerWords`) instead of the scenes; new op `addLayerCaptions(video, range, captions)` anchors it to the scenes' speech at those times (like the voiceover's sounds). C, the transcript menu, Caption Whole Video, English subtitles and the agent's `add_captions` all use the voiceover's words when the transcript shows one, and the spoken .srt on export does too. Before, selecting voiceover words left captions disabled (only scene words counted).
- 2026-12-02 — Studio Sound and the compressor on voiceovers: the inspector of a sound/video on a layer (not library music) has the Voice section (`VoiceSection`, shared with the scene inspector), plus "Same for All N Takes on <layer>" (one undo step). `CompositionBuilder.buildLayers` now plays a layer item's cleaned copy (`voices[id]`) like scenes do; copies were already prepared for every used source, and export loads them the same way.
- 2026-12-02 — Duplicate Video (project menu) and the agent tool `duplicate_video`: `Video.duplicated(name:)` copies a video with new segment/layer/item/group IDs (transcriptLayer remapped; recordings and transcripts shared), one undo step, opened. Voiceover-aware pauses: `Video.hasVoiceover(in:)` (transcript from a layer, or an unlocked recorded audio item on a sound layer); then new Shorts skip auto-tightening, and Shorten Pauses / `shorten_pauses` refuse with an explanation (cutting the footage's pauses pushed the voiceover out of sync). `Shorts.make` keeps `transcriptLayer`; get_overview reports `speech_from_voiceover`. Not yet: tightening by the voiceover's own pauses.
- 2026-12-01 — Take companions on the timeline and S: a camera/computer sound locked to its take is drawn as one clip per `lockedPieces` entry (waveform from that part of the file; no fade handles, fades don't apply to locked items), so cuts in the take show in them. `ResolvedVideo.split` now also splits a locked item, by cutting its `speechSync` spans at the recording time under the playhead; both halves stay locked. **S** with a multi-selection (`.items(ids, scenes:)`) splits every selected item under the playhead and a selected scene there, in one undo step, keeping the parts after the playhead selected.
- 2026-12-01 — Fix: a take's camera bubble and computer sound were attached to "the word at that time", which for a new take (no words yet; a screen never has any) was the last word of the scene before, so moving that scene carried them away (lost camera/mic on Take 7). They're now locked to the take with `speechSync` (`Recordings.companionSync`, TakeCompanions.swift), and opening a project repairs drifted ones (`reattachOperations`, matched by take file names, one undo step with a notice). A Screen & Camera take's screen now gets its camera's words (`borrowedTranscript`, same times, new IDs) instead of an empty transcript, so it can be edited by text.
- 2026-12-01 — Transcript from a voiceover: `Video.transcriptLayer` (op `setTranscriptLayer`) makes the transcript show the words of a sound layer's takes where they play (`ResolvedVideo.layerWords`, `Script.layerTokens`; no pause pills or cut markers), chosen in the transcript header's **Words from** menu, which also mutes/unmutes the video's own sound. Deleting selected words cuts the voiceover only (`ResolvedVideo.cutLayer`: delete, shorten or split the takes there; scenes untouched). Recording a voiceover with the footage muted switches to it automatically. Not yet: mixing words from the scenes and a voiceover in one transcript; caption/volume/title actions on voiceover words.
- 2026-12-01 — Voiceovers can be edited on their own: **S** with a sound or video on a layer selected splits that item at the playhead (not the scenes; also right-click ▸ Split at Playhead), the part after selected for Delete (`ResolvedVideo.split`: the second part starts further into the file, fades kept on the outer ends). The timeline now scrolls to the end of anything on a layer that runs past the video, with the part after the video shaded "End of video", so a long voiceover's end can be reached and trimmed.
- 2026-12-01 — Title styles: **Update "<style>"** saves a changed look into its style (built-ins included, restorable from the library); Save Style… is now **Save as New…**; Make Default saves changes into the style instead of asking for a new name. Fixed the default star staying on the old style's thumbnail.
- 2026-12-01 — Shorts safe-zone guides are off by default (a labelled **Guides** button under the preview turns them on; preview only). The preview's transport bar no longer overlaps on a narrow Short preview (the shape button shortens to "9:16"); the unused "Fit" menu is gone.
- 2026-12-01 — Recording: **Voice only** mode for voiceovers. Records the microphone to a sound file while the video plays from the playhead (muted unless "Hear the video"), started together on the host clock like screen-over-playback (REC-010); placed on a "Voiceover" sound layer anchored to the words there, with the footage's sound kept, lowered to 30% or muted over that stretch (`Recordings.voiceoverOperations`, one undo step).
- 2026-12-01 — Title styles (QUICK-005) and more text animations (CAP-008 for titles): each title keeps its own `TitleStyle` (font family, weight, size, colour, capitals, alignment, box, letter tile, outline, shadow, line under); one renderer draws every style, the three built-ins included. Saved styles and a default for new titles live in the app (for every project): Save Style…, Make Default, Use on All Titles, and a real **Title styles** library section (the placeholder "Caption & title styles" and "Text animations" sections are gone). Animations stay per title (Adam's choice): added Drop down, Slide from left/right, Zoom, Blur and Typewriter. A **Title** button in the toolbar; titles in a Short are centred near the top.
- 2026-12-01 — Video shape: a **16:9 / 9:16 Short** menu under the preview switches the open video between landscape and vertical (`setVertical`, one undo step; sets canvas and kind). The first footage put into an empty video sets its shape when filmed upright (iPhone portrait), so it fills the frame instead of being cropped to landscape. Upright footage in a Short has no sideways room, so it's not face-tracked and the Framing section is hidden.
- 2026-12-01 — Background blur (FX-001): export waits for the prepared masks (like Studio Sound and face finding), so the final video never has draft edges. A recording whose masks failed is exported with live blur.
- 2026-11-30 — Background blur (FX-001), part 2: each blurred recording gets Vision `.accurate` masks made once in the background (a job, ~0.8× real time with transcription running; 512 px, LZFSE, ~5 KB/frame in `cache/masks/`), keyed by recording time. Preview and export use them (5-min 1080p export: 50 s, ~6× real time, against 127 s live) and fall back to live `.balanced` until ready ("Blur · draft quality"). Only the background is blurred now (person cut out, blurred, unpremultiplied), removing the light halo around the shoulders.
- 2026-11-30 — Background blur (FX-001), part 1: per scene ("Background blur" in the scene inspector: on/off for this scene, strength 2–40, default 10) plus Blur All / Remove All for every camera scene (screen recordings and images are skipped). Live Vision person segmentation at `.balanced` in preview and export (a 5-min 1080p export with blur: ~2.2× real time). Next: precomputed `.accurate` masks for sharper edges and faster export.
- 2026-11-30 — Fix sync for recordings already made: per-recording picture delay ("Sound and picture" in the scene and media inspectors: slider 0–1 s, ±10 ms, "Use" the clap-measured delay, Reset). The picture is taken that much later from the file, holding the last frame at the end; the sound, transcript and cuts don't move and the file isn't changed. Undoable; in preview and export (a 0.30 s-late clap clip exports at 0.02 s, the checker's own offset).
- 2026-11-29 — Record an app or a window, not only a whole display (ScreenCaptureKit: app = its display showing only its windows; window = desktop-independent window filter, scaled to fit if resized). Browser tabs can't be captured on their own. Odd-shaped recordings (>20% off the frame's shape) are fitted whole instead of filling.
- 2026-11-29 — Fix: scenes can be deleted: a click on the scene row selects the whole scene (Delete/Backspace removes it), and right-click ▸ Delete Scene.
- 2026-11-29 — Fix: sound ahead of the picture with an iPhone camera (Continuity Camera pictures are timed on arrival, ~0.3–0.4 s late vs a USB mic). Per-camera picture delay, measured with a clap check in the recorder (SyncCheck, within half a frame on test clips) or set by hand, taken off every picture as it's recorded.
- 2026-11-29 — Record computer sound (recorder switch, every mode, including over playback): ScreenCaptureKit system audio (this app's own sound left out) written to a separate stereo .m4a on the take's clock and placed on a "Computer sound" layer over the take in the same undo step; a meter in the recorder.
- 2026-11-28 — OVL-004 built: ⌘V with an image on the system clipboard (screenshot, browser, Preview) saves it as a PNG in the project (media/Pasted image N.png) and puts it on an image layer at the playhead (5 s, small and centred, selected). Files copied in Finder paste like a drop. ⌘V pastes whichever was copied last: app items or the system clipboard.
- 2026-11-28 — Fast-paced Shorts: new Shorts tighten pauses automatically (silent pauses to 0.1 s, then gaps with breaths/ehms over 0.3 s), setting in Settings ▸ General ▸ Shorts; new tightenGaps operation; agent tool shorten_pauses (with include_sounds).
- 2026-11-28 — Better Shorts: titles and captions placed for vertical frames (out of YouTube's covered areas), Shorts default caption styles (Bold pop, new Shorts subtitle), safe-zone guides in the preview, a Videos list in the sidebar to switch videos; still images aren't treated as recordings in the transcript or timeline.
- 2026-11-28 — REC-010 built: Record Screen over This (transcript selection or playhead): playback and screen capture start at one scheduled host time (in step within 0.2 ms), mic off by default, stops at the end of the selection, pause pauses both; placed as a speech-locked screen layer (Item.speechSync, design §3.8) that follows later cuts and restores; Unlock from Speech. All of REC-001 to REC-010 now built.
- 2026-11-28 — REC-001 screen modes, REC-006, REC-008 complete: Screen only and Screen & Camera (ScreenCaptureKit, native resolution, own windows excluded; screen and camera as separate files with a shared start, placed as screen + camera bubble), hide the editor while recording with a floating control, global ⌘⇧R while the recorder is open. REC-010 next.
- 2026-11-28 — REC-001 (Camera mode), REC-002, REC-003, REC-004, REC-005, REC-007, REC-008 (countdown, pause/resume, timer, ⌘⇧R in the panel), REC-009 built: recorder panel with camera (Continuity Camera iPhone, built-in, external) and microphone pickers, level meter, into the scene or as a layer (bubble) with sound choice, switchable afterwards; crash-safe fragmented HEVC/AAC takes in recordings/, recovered on open; auto-transcribed. Screen modes, global shortcut and hiding the window come with screen recording.
- 2026-11-28 — End card for Shorts: a branded screen (colour, channel name, website, font, length) added to every new Short and via Add End Card; settings in Settings ▸ General. Fixed: a still image or blank scene at the very end of a video was cut from preview and export (empty track stretches at the end don't count), now filled with real silence.
- 2026-11-28 — AI-001 (first part): editing skills, Markdown files with name / use when / instructions, edited in Settings ▸ AI (new AI tab) or any editor; the assistant and MCP agents get the list and read the right one with read_skill (list_skills too); New Short with AI reads a Shorts skill first. Starter "Shorts editing" skill. Formulas as template projects (AI-004) still to come.
- 2026-11-28 — AI-003: agent tools insert_clips (copies of moments of the video's own footage inserted elsewhere, e.g. a "coming up" teaser) and copy_items. Copies are repeat pieces (Segment.isRepeat): their words stay with the original in the transcript, captions and anchors.
- 2026-11-28 — SHORT-002/003 built: New Short with AI… (brief + length; Claude reads the transcript, picks sentences with a hook first, calls create_short), agent tools create_short / switch_video / transcript of any video, and POST /api/shorts {brief} for other tools (e.g. Grokbot). Shorts keep the given stretch order.
- 2026-11-28 — SHORT-004 built: vertical crop follows the speaker's face (Vision, 4 samples/s, smoothed path cached per recording; ~30 s for 9½ min); per-scene hand adjustment by dragging the preview or the Framing slider; follow on/off per Short.
- 2026-11-28 — SHORT-001/005 (first part) and PROJ-001 in the UI: several videos per project, a video switcher in the toolbar's project menu, New Short from Selection (vertical 1080×1920 from the edited long-form's stretch, items over it copied), rename/delete video, vertical preview and export. Reframing (SHORT-004) and AI-made Shorts (SHORT-002/003) next.
- 2026-11-28 — Rename a project from inside it (toolbar project name ▸ Rename Project…, File menu) or from Home (⋯ menu on each card, right-click); the open project keeps its undo history.
- 2026-11-28 — Home screen (design brief §5.1 start window): all projects as a grid or list, search, sort, New / Open Other, offline projects, rename / duplicate / move to Trash; house button in the toolbar.
- 2026-11-28 — CAP-005: a translated subtitle can be typed over by hand (inspector ▸ Subtitle at the playhead, sentence by sentence) or translated again on its own; also fixes sentences mis-tagged as the target language.
- 2026-11-28 — OVL-005: images and videos on layers are resized by dragging the selection handles on the preview (shape kept, opposite corner/side fixed).
- 2026-11-28 — QUICK-008 built (first version): the command bar (⌘K) sends an instruction to Claude (Opus 5.5, user's API key) with the agent tools; tool-use loop in the app, each instruction one undo step, steps/answer/cost/Undo shown. Not yet: dictation, suggestions as you type, running actions by name without the LLM (FLOW-003).
- 2026-11-28 — AI-002/003/007/008/009 built (first version): agent API inside the app, over MCP (streamable HTTP at 127.0.0.1:47800/mcp, so Claude Code connects directly, no companion binary) and REST (/api), token-protected; 13 tools (overview, transcript, library, add media in named positions, titles, item changes, cuts, combos, scene zoom/volume, captions, seek, undo); an agent's consecutive calls are one undo step. AI-012 partly (combos; markers and the audit log not yet).
- 2026-11-28 — Combos and copy/paste include whole scenes (⇧-click a scene): pasted as new scenes at the nearest scene boundary with their transitions in and out, e.g. an intro clip with its music.
- 2026-11-28 — FLOW-001 built: Save as Combo (⌘⇧S), combos in the library for every project, insert with the ; palette (search, recent first), ⌃1…⌃9 or double-click, fitted to selected words (titles/images stretch, sounds keep their length); rename, duplicate, replace, move to top, delete; Edit combo ▸ Update from an inserted copy. Not yet: by name from the command bar / LLM (AI-011), and in the selection popup (QUICK-009).
- 2026-11-28 — QUICK-001 and QUICK-007 built: ⇧/⌘-click selects several layer items; ⌘C / ⌘X / ⌘V copy, cut and paste them at the playhead keeping their timing, again and again, also into another project. Several selected items move and delete together.
- 2026-11-28 — AUD-005 built: Even Out All Scenes (scene inspector, Edit Video menu) sets scene volumes to the median scene's loudness.
- 2026-11-28 — AUD-006 built: real loudness meter (BS.1770) in the toolbar, and "Make YouTube-ready" export (−14 LUFS, peaks under −1.5 dBFS, target in Settings), on by default.
- 2026-11-28 — AUD-002 and AUD-003 built: Studio Sound (Apple's voice isolation, with a strength) and a gentle voice compressor with an expander, per recording in the scene inspector. Rendered once in the background to a cached copy, used by preview and export.
- 2026-11-28 — AUD-007 (added, Claude's proposal accepted by Adam): fade in/out and "lower under speech" (ducking) for sounds and music on layers. New music ducks to 30% by default; fades are set in the inspector or with handles on the timeline.
- 2026-11-28 — AUD-001 complete: levels up to 200% (audio processing tap with a soft limiter), for scenes, parts of clips and layer items.
- 2026-11-28 — TXT-004 built: Copy ▸ Copy YouTube Chapters, from the titles (each title starts a chapter unless turned off; "0:00 Intro" added; YouTube's rules checked).
- 2026-11-28 — TXT-010 built: shared vocabulary in Settings, used as a whisper prompt (carried through each chunk) and as automatic "misheard as" fixes; right-click ▸ Add to Vocabulary; Apply Vocabulary Fixes for older transcripts.
- 2026-11-28 — TXT-009 built: Find & replace bar in the transcript (count first, text-only Replace All as one undo step, phrases, match case, whole words).
- 2026-11-28 — AUD-001 (most of it): mute or set the level of part of a clip (a transcript or timeline selection), and a volume for each sound, music or video item on a layer. Still to do: louder than 100%.
- 2026-11-28 — QUICK-006 built: Z and right-click ▸ Zoom on a scene (presets, custom, punch-in vs eased), defaults in Settings.
- 2026-11-28 — Title in/out animations (Fade, Pop, Slide). Scene properties in the inspector: per-scene volume (AUD-001, 0–100% for now) and Ken Burns zoom/pan presets across the whole scene (FX-004), in preview and export.
- 2026-11-27 — Titles (OVL-013) are now exported, drawn by one renderer shared with the preview, in the three built-in styles; T adds a title over the selected words or at the playhead.
- 2026-11-27 — Built LIB-001 and LIB-003 (library = a watched folder, default ~/Movies/VideoEditor/Library) with drag onto the timeline: onto a blank scene (replace), the scene row (new scene) or above it (layer item). OVL-001/OVL-006 layer videos and images now render in preview and export, and FX-003 green-screen removal is switched on automatically for green-background media.
