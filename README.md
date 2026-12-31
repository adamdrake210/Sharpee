<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/Sharpee-Brand/svg/sharpee-lockup-dark.svg">
    <img src="docs/Sharpee-Brand/svg/sharpee-lockup-light.svg" alt="Sharpee" width="420">
  </picture>
</p>

Sharpee is a transcript-based video editor for macOS: edit a talking-head video by editing its
transcript, with titles, captions, zooms, background blur, screen recording over playback and
an LLM that edits at your direction. Native Swift (SwiftUI + AppKit), macOS 26+, local only.

**Status:** early. The core model (EditorCore) and the main window are built. Real recordings
can be imported, played through the custom compositor (HDR footage is tone-mapped, 4K plays
directly) and are transcribed automatically in the background with whisper.cpp, so they can be
edited by text, and exported to 1080p with titles, captions and subtitles. No proxies yet.
Without a project open, the app shows a
sample project that reproduces the design mockups.

Every feature, with where it lives in the code, is listed in [FEATURES.md](FEATURES.md).

## Layout

| Path | What |
|---|---|
| `Packages/EditorCore/` | The project model, edit operations, undo, the resolver (words → timeline times), transcript tokens, saving/loading. Plain Swift, unit-tested. |
| `VideoEditor/` | The app: window layout, toolbar, library, preview, transcript, timeline, inspector. |
| `docs/` | All the docs: requirements, technical design, design brief, the approved main-window handoff, the guide for AI agents (`agent-api.md`), building notes (`NOTES.md`) and the M0 spike results. README.md and CLAUDE.md stay here at the top, where GitHub and Claude Code look for them. |

## Setup

You need a Mac with **Apple silicon** running **macOS 26** or later, and **Xcode 26**.
There are no packages to fetch: the app uses Apple frameworks only.

1. **Get the code:** `git clone https://github.com/adamdrake210/Sharpee.git && cd Sharpee`
2. **Install whisper.cpp** (transcription runs on your Mac): `brew install whisper-cpp`.
   Sharpee looks for `whisper-cli` in `/opt/homebrew/bin` or `/usr/local/bin`.
3. **Download the speech model** (1.6 GB) to where Sharpee looks for it:
   ```bash
   mkdir -p ~/Library/Application\ Support/VideoEditor/models
   curl -L -o ~/Library/Application\ Support/VideoEditor/models/ggml-large-v3-turbo.bin \
     https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin
   ```
4. **Build and run** (below). It's signed to run on the Mac that builds it, with no Apple
   developer account. To sign with your own team, put it in `Config/Local.xcconfig` (git
   ignores it; see `Config/Signing.xcconfig`) rather than in the project.
5. **First launch:** macOS asks for the **camera**, **microphone** and **screen recording**
   (System Settings ▸ Privacy & Security) the first time you record; editing needs none of them.
   In **Settings (⌘,) ▸ General ▸ Languages you speak**, check the languages your videos are in
   (it starts with your Mac's languages).
6. **Optional API keys** in **Settings ▸ API Keys** (kept in the Keychain):
   **Anthropic** (Claude) or **OpenAI** for the AI features (command bar, translated
   subtitles, B-roll suggestions, skill updates; choose the provider and the model there too),
   **Pixabay** and **Coverr** for stock footage. Without
   them those features are off; everything else works.

Projects are saved in `~/Movies/VideoEditor`; Settings ▸ General can add a folder on an external drive.

## Build and run

```bash
# Tests for the core model
cd Packages/EditorCore && swift test && cd ../..

# Tests for the app (sessions, views, agent tools). They run inside Sharpee, which opens
# nothing and starts no agent server while testing.
xcodebuild test -project VideoEditor.xcodeproj -scheme VideoEditor -configuration Debug \
  -derivedDataPath build -only-testing:VideoEditorTests

# The app
xcodebuild -project VideoEditor.xcodeproj -scheme VideoEditor -configuration Debug \
  -derivedDataPath build build
open build/Build/Products/Debug/Sharpee.app
```

Or open `VideoEditor.xcodeproj` in Xcode and press Run.

Launch options for testing (pass them with `open -n <app> --args …`; starting the binary
directly from a terminal may not open a window):
- `-windowSize 1512x982`, `-appearance light|dark`
- `-projectsFolder ~/tmp/projects -newProjectFrom movie.mov -seekTo 12.5 -autoplay YES`
- `-testCut 60,62 -exportTo ~/tmp/out.mp4 [-exportCodec hevc]`

## Projects and media

- **Home (all projects):** the house button at the left of the toolbar (or File ▸ Projects,
  ⇧⌘H). Every project in the projects folder plus ones opened from elsewhere; projects on an
  unplugged drive show as **Offline**. Switch between a **grid** of thumbnails (sorted by
  Recent or Name) and a **list** (sortable by name, length, last edited, location). Search by
  name. Click (list: double-click) to open; hover a card for its **⋯** menu. **New Project** (⌘N) asks for a name and opens a new,
  empty project (then drop videos in, Add Video… ⌘I, or record); its arrow, or File ▸ New
  Project from Video… (⌥⌘N), or dropping videos onto the home screen, starts one from recordings; **Open Other…** opens one from anywhere. Right-click:
  Show in Finder, Copy Link, Rename…, Duplicate, Move to Drive / Move to Computer, Move to
  Trash… (asks first; recordings it only refers to are untouched).
- **On this Mac or on the drive:** new projects, and every recording, go on the Mac
  (`~/Movies/VideoEditor`). Set the projects folder on your external drive in Settings ▸
  General ▸ Projects. When a video is edited, Home ▸ right-click ▸ **Move to Drive** (or File ▸
  **Move Project to Drive**) moves the whole project there; **Move to Computer** brings it back
  to work on it again (and copies in any files it used straight from the drive, so it works
  unplugged). A progress sheet shows the copy; the original goes to the Bin only once every
  file arrived whole. An open project closes while it moves and opens again from its new place.
  Every project on Home shows where it is and its size ("Computer · 2.3 GB", "Drive · 9.6 GB");
  the list view has a **Where** column. Drive projects stay listed, **Offline**, while the
  drive is unplugged.
- **Project links:** File ▸ **Copy Project Link** copies a `sharpee://open?…` link to the
  open project and video (Home ▸ right-click ▸ **Copy Link** for any project). Give it to an AI
  agent ("make a Short from this project": its `open_project` tool opens it), or click it to
  open the project. It still finds the project after a rename or move.
- **Rename a project** from inside it: click the project name at the top left of the toolbar ▸
  **Rename Project…** (or File ▸ Rename Project…); or from Home (⋯ or right-click ▸ Rename…).
  Its folder is renamed too. An open project stays open with its undo history (not while a
  transcription, export, Voice Clean-up or translation is writing into it). The project you were editing stays open underneath: **Back to …** (or
  clicking it) returns to it with its undo history.
- **File ▸ New Project from Video… (⌥⌘N)** makes a project around one or more recordings, saved
  as `~/Movies/VideoEditor/<name>.vedproj`. Files are referenced where they are, not copied,
  except files on a **camera or memory card** (a removable drive, or a camera's DCIM folder such
  as the Osmo Pocket as a drive): those are copied into the project's `media/` folder (progress
  in Jobs), so the video still plays once the card is out or the camera is back as a webcam.
  A project that already uses a file straight off a card copies it in whenever that card is
  connected (one undoable step).
- **Missing files:** the preview says which file can't be found; connect its drive (it comes
  back by itself) or click **Locate…** and choose the file, or a copy of it, wherever it is now.
  A file of a different length is refused (it isn't the same recording).
- **File ▸ Add Video… (⌘I)**, or drop files on the window, adds recordings to the end of the
  scene (one undoable edit).
- **File ▸ Open Project… (⇧⌘O)**; the last project reopens at launch. **Open Sample Project**
  goes back to the mockup sample.
- Every edit saves `project.json` and appends to `log/operations.jsonl`.
- **Transcription** starts by itself for every recording without a transcript, one at a time
  (progress in the transcript and the jobs indicator). The audio is cut into ~25 s chunks at
  pauses; whisper writes what's spoken (in your languages, never translated) and, when you
  speak two, each sentence is tagged with its language (EN, CS…). The transcript is **word for word**: restarts ("I'm going to go
  with more- I'm going to go along…"), repeats and fillers are kept, so they can be selected
  and cut. If whisper gets stuck repeating a phrase in a chunk (e.g. made-up
  words in your other language over English speech, e.g. a chunk starting with "And…"), that chunk is recognised
  again in the language spoken around it. A transcript isn't an edit: it isn't undoable and
  survives undo.
- **Languages you speak (Settings ▸ General):** the languages your videos are in, any
  language. Until you change them, your Mac's first two languages (System Settings ▸ General
  ▸ Language & Region). With English and another language, whisper is told the other one (it
  still writes English as English, and words of the other language inside English come out
  better); with one, that one. The subtitle menus and the Export popover offer your languages
  first.
- **Edit Video ▸ Transcribe Again** re-transcribes every recording; titles anchored to words and
  corrected words carry over.
- **Copy (transcript header):** *Copy Script* copies the edited script as plain text; *Copy
  YouTube Chapters* copies `0:00 Intro / 1:42 …` for the description. Each title on the video
  starts a chapter named by its text ("Use as chapter" in the title inspector turns that off);
  "0:00 Intro" is added when the first title comes later. If YouTube won't show them (fewer
  than 3, or one shorter than 10 s), it says why.
- **Vocabulary (Settings ▸ General ▸ Vocabulary, all projects):** names, foreign words and terms to spell
  right, each optionally with what it's often misheard as ("Sharpee" ← "sharpie"). New
  transcriptions get the words as a hint to whisper, and the misheard spellings are fixed
  automatically (text only; the word remembers what was heard). Quickest way to add one:
  correct a word, then right-click it ▸ **Add to Vocabulary** (the heard spelling becomes a
  "misheard as"). For older transcripts: **Edit Video ▸ Apply Vocabulary Fixes**.
- **Find & replace (⇧⌘F, or Find in the transcript header):** type a word or short phrase;
  it shows how many matches there are (and how many are in cut parts) before anything
  changes. Return / the arrows step through them. **Replace All** fixes the text everywhere
  in the project as one undoable edit, keeping punctuation and a capital at the start of a
  sentence; it never cuts anything. Match case and Whole words are options.
- **Pauses:** every pause shows as a pill in the transcript. **Pauses…** (transcript header)
  shortens or removes all pauses longer than a set length in one undoable step (only quiet
  audio is removed, so speech is never clipped). Click a pause (pill in the transcript, or the
  hatched gap on the timeline) to select all of it; Delete removes it, sounds included.
- **Timeline:** real thumbnails, the waveform, the spoken words and each pause's length.
  On the scene row: click moves the playhead and **selects the whole scene** (Delete or
  Backspace removes it; right-click ▸ **Delete Scene** does the same), **drag selects a range** (snaps to word edges)
  and Delete cuts it, whatever is in it; **double-click selects a whole clip**; **drag a
  clip's edge** to trim it (or drag outwards to bring cut material back). The ruler scrubs.

## Export

**File ▸ Export… (⌘E)** or the Export button: 1080p H.264 (or HEVC) at the first recording's
frame rate, from the original files, through the same compositor as the preview, plus an
optional `.srt` subtitle file from the edited transcript (in the language spoken). Runs in the
background (progress in the jobs indicator; Cancel in the Export popover). Captions are drawn
into the video. Titles, videos and images on layers are exported too.

**Subtitles in other languages:** under **Subtitles files**, tick **Also translated into:** your
own languages (Settings ▸ General ▸ Languages you speak), then English, Chinese (Mandarin),
Hindi, Spanish and French, or any other with **Other language…** (the language the whole video
is spoken in isn't offered again). Each ticked language gets a `<name>.<code>.srt` (`.cs.srt`,
`.es.srt`…) with the same timings as the spoken one, translated by Claude while the video exports
(needs an Anthropic or OpenAI API key in Settings ▸ API Keys; a few cents for a 10-minute video). The
translations are kept in the project (`cache/subtitles/`), so exporting again only translates
what changed, and sentences of translated captions aren't translated again. The ticks are
remembered (none to start with). If the translation fails, the video is still saved
and the error says why.

**Loudness (AUD-006):** the meter in the toolbar shows how loud the edit is (integrated LUFS,
EBU R128), measured from the final mix a few seconds after the last edit; click it for details.
**Make YouTube-ready** (on by default; in the Export popover and the meter's popover) measures
the mix first, then exports it at −14 LUFS with peaks kept under −1.5 dBFS by a limiter that
knows every peak in advance (so it adds no delay). The target is in Settings ▸ Export loudness.
Test take: −22.5 LUFS → −14.2 LUFS, true peak −1.4 dBTP, sound still exactly in sync.

## Media library (all projects)

- A folder of things you reuse: intros, outros, overlays, photos, sounds and music. Default
  `~/Movies/VideoEditor/Library`, changeable in **Settings (⌘,)**. Everything in it (subfolders
  too) shows in the sidebar under **Library · all projects**, sorted into Videos, Images and
  Sounds & music, with thumbnails. Add files with **+** in the sidebar header, by dropping
  them on the sidebar (they're copied in), or just by putting them in the folder in Finder.
- **Videos and images are a grid**, newest first. Only the 10 newest show until you click
  **Show all**; with more than 10, a **Search videos** box finds the rest by name (the search
  at the top of the sidebar narrows it too). **Hover** a video to watch it play, muted;
  **click** a tile (or right-click ▸ **Preview**) for a bigger preview with sound.
- **Right-click ▸ Insert into Timeline** puts a library file in at the playhead: **on a layer**
  (B-roll over the speech) or **as a new scene**. Sounds go on a layer.
- **Drag from the library onto the timeline:**
  - onto a **blank scene** (from the **+** between scenes): the file replaces it, e.g. your intro;
  - onto the **scene row** elsewhere: it becomes a new scene there (at a scene boundary if
    you're near one);
  - **above the scenes** (or onto a layer row): it goes on a layer from that point, like the
    like-and-subscribe overlay or a photo. Videos fill the frame; images start small and centred.
    Sounds and music (e.g. a `.wav`) always go on an audio layer ("Sounds" under 15 s,
    otherwise "Music"), wherever they're dropped. They keep their own level when the scene
    under them is muted.
- **Save to Library** (from a project): right-click selected words in the transcript ▸
  **Save to Library…**, or the scene row ▸ **Save Scene to Library…** (or **Save Selection…**
  inside a dragged-out stretch). Give it a name; that stretch is rendered as it looks (cuts,
  zoom, colour, titles, captions, music) into the library folder, in the background (Jobs).
  An image or video on a layer: right-click ▸ **Add to Library** copies its file.
- **Caption styles** and **Text animations** are in the library too: click a caption style to
  restyle the selected captions (or caption the selected words in it), click an animation to put
  it on the selected titles (new titles get it too). The ★ marks what new ones get. Save a
  title's In/Out from its inspector with **Save to Library**.
- Empty files (0 bytes: a copy or download that never finished) are refused when adding, and
  shown in the sidebar with an orange "Empty file" warning.
- **Moving or sorting library files is safe.** If a project or combo can't find a file where
  it was, Sharpee looks for a file with the same name anywhere in the library folder (subfolders
  too) and uses that. So the library can move to another drive (change the folder in Settings)
  and files can go into subfolders without anything going missing.
  A marker shows where it will land. Files dragged straight from Finder work the same way.
- **Green screen:** videos and images on a green background (all four corners green) get the
  green removed automatically. The inspector has the on/off switch, a strength slider, size,
  Full screen and Centre.
- Layer videos and images show in the preview and the export; sound from layer videos plays
  too. Library clips aren't transcribed (intros and music would only give invented words).

## Scenes and transitions

- **S** splits at the playhead and starts a new scene. Scenes sit on the timeline with a gap
  between them; a new recording starts a new scene. Cutting words near a split keeps the
  scene boundary.
- **Join Scenes:** ⇧-click two or more scenes on the scene row, right-click ▸ **Join Scenes**
  (any scenes between them join too). Right-click a single scene for **Join with Previous
  Scene**. Different takes join as well: they touch on the timeline with no gap or
  transition. Each take keeps its own settings; a scene setting changed afterwards (zoom,
  blur, colour, sound level…) covers the whole joined scene.
- The round **hourglass button** between two scenes ("Edit transition") opens a popover:
  **None**, **Crossfade** or **Cross zoom**, the length (0.1–2 s, default 0.5 s), and
  **Join Scenes** to remove the boundary. With a transition the button is filled, shows the
  length, and the transition's stretch is tinted.
- The small **+** above it ("Insert scene") puts a 3 s **blank scene** (black, silent) between
  the two scenes, to fill with titles or images. Drag its end to make it longer or shorter.
  There's a **+** at the very start of the first scene too, for putting scenes in before it
  (e.g. an intro). Everything after an inserted scene moves later with it: titles, sounds
  and markers attached to words, and also those at fixed times (e.g. a voiceover's pieces).
- The fade is centred on the cut and uses the picture just beyond it on each side, so the
  video doesn't get shorter and words keep their times. The sound still cuts straight. Where
  there's no picture beyond the cut (e.g. the very start of a recording) the fade is shorter,
  and the popover says so.
- Crossfades show in the preview and the export (same compositor).

## Volume

- **Part of a clip:** select words in the transcript, or drag out a stretch on the scene row,
  then right-click ▸ **Mute Selection** or **Selection Volume** ▸ 25 / 50 / 75 / 100%
  (also Edit Video ▸ Mute Selection, ⇧⌘M). Nothing is cut and no new scene starts; the
  timeline dims the waveform there and shows "Muted" or the level. 100% puts it back.
- **A whole scene:** the scene inspector's Audio slider (see Scene properties).

## Speed and freeze frames

- **Faster or slower:** select words in the transcript, or drag out a stretch on the scene row,
  then right-click ▸ **Selection Speed** ▸ 0.5× (slow motion), 1.25×, 1.5×, 2×, 3× or 4×
  (also Edit Video ▸ Selection Speed). The voice keeps its pitch. The stretch gets shorter
  (or longer) and everything after it moves up; words, captions and titles on words follow.
  The timeline marks it with a blue "2×" band. Normal Speed puts it back. Good for long
  screen recordings or a slow bit.
- **Freeze frame:** right-click the scene row ▸ **Freeze Frame Here** ▸ 1 / 2 / 3 / 5 s (or in
  the transcript, at the start of the selected words; or Edit Video ▸ Freeze Frame at
  Playhead). The picture holds still, silent, for that long, and the rest moves later. The
  timeline shows "Freeze 2.0 s"; select it and press Delete to take it out (or cut part of it
  to make it shorter). On a freeze, another freeze makes it longer.
- Agents: `set_speed` and `freeze_frame`.
- A screen recording made along to playback (Record Screen over This) only shows where the
  speech plays at normal speed.
- **Trimming sounds, music and videos on layers:** drag either end of the item. Dragging the
  **start** to the right cuts off the beginning of the file (the rest stays where it was);
  dragging it back brings it back, up to the file's start. The end can't go past the file's end.
- **Moving items along the timeline:** click and drag the middle of any layer item (music, a
  sound, an overlay, an image, a title) left or right; it keeps its length. With snapping on,
  its start or end snaps to nearby edges, words and the playhead. Captions don't move this way.
- **Adding and deleting layers:** right-click a layer's name on the left of the timeline.
  **Rename Layer…** gives it a new name. **Delete Layer** removes it and anything on it (⌘Z brings it back), e.g. an empty
  "Computer sound" row. **New Layer** ▸ Titles, Captions, Images, Video overlays, Screen,
  Sounds or Music adds an empty one (right-click any name, including Scene).
- **Waveforms on sound and music rows:** those rows are taller and show each clip's own
  waveform, starting where the clip starts in its file and smaller when its volume is down.
- **Sounds, music and videos on layers:** select the item; the inspector has a Volume slider
  and mute button. Muting the scene under a music bed leaves the music playing.
- **Fades:** a sound or music item can fade in at its start and out at its end (inspector ▸
  Fade, up to 10 s, or drag the round handles at the top corners of the selected clip).
- **Lower under speech (ducking):** music turns down while you talk in the scenes and back up
  in pauses longer than a second (inspector ▸ Lower under speech, to 0–80% of its volume).
  New music has it on at 30%. Speech in a muted scene doesn't count. The clip's waveform shows
  the fades and ducking as they'll be heard.
- Levels go from 0 to **200%**, so a quiet take can be made louder (Selection Volume ▸ 150% /
  200%, or the sliders). Above 100% an audio tap multiplies the sound and softly rounds off
  peaks that would clip; louder stretches are tinted blue on the timeline. Levels change
  smoothly, so there's no click.

## Titles

- The **Title** button in the toolbar, **T** (in the transcript or timeline) or **Edit Video ▸
  Add Title**: a title over the selected words, or at the playhead for 4 s, on a "Titles" layer,
  in your **default title style**. It's selected, so type its text in the inspector (Return starts
  a new line). It's attached to the words, so it moves with them when earlier parts are cut. In a
  Short it's centred near the top, clear of YouTube's buttons.
- **Title styles** (inspector ▸ Style and Look): font (any installed), weight, size, colour,
  capitals, line alignment, a box behind the text (colour, opacity), the first letter in a tile
  (colours; "Ř — the hardest sound" puts "Ř" in the tile), outline, shadow and a line under.
  Built-in: **Bold lower · yellow**, **Clean lower · white**, **Wide bar**.
  - **Editing a style** (built-in ones too): change a title's look, then **Update "<style>"**
    saves the changes into that style. **Save as New…** names the look ("Title style 1",
    "Title style 2"…) instead. Both are for every project. **Make Default** makes new titles use
    it (★ in the library), saving any changes into it first. **Use on All Titles** gives every
    title in the video this look. A title keeps its own copy of its look, so changing a style
    never changes titles already made. Library ▸ right-click a changed built-in ▸ **Restore
    Built-in Style** puts it back.
  - **Library ▸ Title styles:** click a style to use it on the selected title (or to add a
    title in it); right-click to make it the default or delete it.
- **Centre Across** (inspector ▸ Position) centres a title left to right.
- **A title's box width:** a selected title shows its box as a dashed outline with a handle
  on each side. Drag one to make the box narrower (the words wrap onto more lines) or wider
  (a box behind the text stretches); the other side stays put, and it stops at the frame's
  edges. Or use inspector ▸ Position ▸ **Box width** (10–100% of the frame); **Fit Text**
  makes it as wide as the text again. The width belongs to the title, not its style.
- Drag a title on the preview to move it; size and position are in the inspector.
- **Images and videos on layers:** drag them on the preview to move them, and drag any of the
  eight handles around a selected one to resize it. It keeps its shape; the opposite corner
  (or side) stays where it is. The picture follows the drag and is saved, as one undo step,
  when you let go.
- **Nudge with the arrow keys:** select a screen recording, camera bubble, image, video,
  title or captions (on the timeline or the preview) and press **← → ↑ ↓** to move it 4 pixels
  at a time (of the 1080p output), or **⇧** + arrow for 40 pixels. The picture itself moves
  with each press, so you can see exactly where it lands. A run of presses is one undo step
  (⌘Z puts it back where you started). Arrows still move the cursor while you're typing in
  a text box (e.g. a title's text), and ⌥← / ⌥→ still jump between cuts.
  In a Short, click a take (scene) on the timeline and press **← →** to slide the recording
  across the frame the same way, e.g. to line one take up with the others (it sets that
  scene's framing by hand, like the Framing slider).
- The preview and the export draw titles with the same renderer (`TitleRenderer`), so they
  look the same.
- **In / Out animations** (inspector ▸ Timing), set per title: None, Fade, Pop, Slide up, Drop
  down, Slide from left/right, Zoom (shrinks into place), Blur (comes into focus) or Typewriter
  (letters appear one by one, 0.9 s); the others take 0.35 s. Going out plays the movement
  backwards. New titles get the ones chosen last (Pop in, Fade out at first).

## Recording (camera and screen)

- **Record ▾ ▸ Camera…** opens the recorder: pick the **camera** (your iPhone via Continuity
  Camera, the built-in camera or a USB webcam) and the **microphone** (every input macOS
  offers: built-in, the iPhone's, USB mics, audio interfaces), with a live preview and a level
  meter. The first time, macOS asks for camera and microphone permission.
- **Framing outline:** a dashed head-and-shoulders outline over the camera preview, with a
  short centre line above it, to line yourself up in the middle before recording. It's only
  on screen, never in the recording. The button at the top right of the preview turns it off
  or on (remembered).
- Choose where it goes before recording (just under the picture; the Record button says it too:
  **Record into the Scene** / **Record as a Layer**). As a layer keeping the scene's sound, an
  orange note warns that your own voice won't be heard. **Into the scene** at the playhead (the rest moves
  later) or **As a layer** from the playhead (a camera bubble bottom-right you can move and
  resize), with the sound: keep the scene's (default), the recording's, or both. The choices
  are remembered.
- **Commentary (camera as a layer):** the video plays from the playhead as the take starts,
  in the recorder's picture with your camera as a bubble on it, so you can talk about what
  you're watching. It's silent unless you tick **Hear the video while recording** (wear
  headphones, or the microphone hears it). Pause pauses both; the take stops by itself at the
  end of the video. For your voice to be heard over it, choose the recording's sound or Both. Picked wrong? The scene or layer inspector has **Make It a Layer** / **Put It
  into the Scene**. In an empty video (no scenes yet) a take always becomes the video,
  whatever is chosen.
- **Layouts** (Library ▸ Layouts): how the camera shows over a screen recording. Screen +
  bubble (the default: rounded, bottom right), Screen + circle, Large bubble, Bubble top right,
  Bubble bottom left, Camera only (full frame) and Screen only (the camera's picture hidden, its
  microphone still heard). Click one to use it on the selected camera, or the camera bubble at
  the playhead; right-click ▸ **Use for New Recordings** (★) for new takes. A camera on a layer
  also has **Layout** in its inspector: the layout, Shape (Rounded / Circle / Square), Corner,
  and **Save Layout to Library…** after moving or resizing it by hand.
- **Teleprompter** (in the recorder, or ⌘⇧T there): your script in a window near the camera.
  Click **Edit Script** to paste or type it (it's saved with the project); each sentence scrolls
  up as you say it. **Follow my voice** listens on this Mac and keeps your place (it waits while
  you pause or ad-lib, and goes back if you start a sentence again); **Scroll steadily** moves at
  a set words-per-minute while recording. ↑/↓ or the arrows move a sentence; click a sentence
  to read from there; text size and mirroring are in its bar. The window is never in a screen
  recording. The first time, macOS asks to allow Speech Recognition. An agent can write or
  tighten the script (`set_script`).
- **Takes** (This project ▸ Takes): everything recorded in the project, newest first, even
  takes that were undone ("Not used"). Click to jump to it; right-click ▸ **Add to Timeline** to
  put it back. A take that finished and was undone no longer comes up as "A recording didn't
  finish" when the project opens.
  Right-click ▸ **Rename…** to give a take a name ("Intro" instead of "Take 3"): its recordings
  in the project (Media, the timeline) take the name too ("Intro camera"), as one undoable edit.
  The files keep their names; the names live in `recordings/take-names.json`.
- **Every sidebar section is a grid** of small tiles (except Videos and Markers): **Takes**
  (thumbnail, length, a **Not used** / **In …** badge; click to go to it in the video, or to
  preview it if it isn't in this one), **Sounds & music** (click to listen), **Combos**
  (double-click to insert; ⌃1… in the corner), **Title styles**, **Caption styles**, **Text
  animations** and **Layouts** (click to use; the star is the default). Right-click a tile for
  its menu.
- **The project's Media** (sidebar ▸ This project) is a grid like the library's: newest first,
  the 10 newest then **Show all**, a **Search media** box (over 10 files), hover to play muted,
  click for a preview with sound, a bar while a 4K file's preview copy is being made. Phone
  recordings show whole, on black. Sounds aren't in it (they're on the timeline's layers).
- **Adding a take (or any project file) again:** in the sidebar's **Media** grid, right-click it
  ▸ **Add to Timeline ▸ As a New Scene at the Playhead** (at the nearest scene boundary or word
  start, never mid-word) or **On a Layer at the Playhead**. Or drag it onto the timeline: onto
  the scenes for a new scene, above them for a layer. It's the same file, with its transcript.
- **Record** (⌘⇧R) counts down 3-2-1; **Pause** / **Resume** leave no gap in the take; **Stop**
  (⌘⇧R) saves it into the project's `recordings` folder ("Take 1.mov": HEVC at the camera's
  own size up to 4K 30 fps, AAC sound), places it (one undo step) and transcribes it.
- **Safe:** the take is written in 2-second pieces, so a crash or power cut keeps everything up
  to the last couple of seconds; opening the project then offers to add it. A warning shows
  when the disk is getting full, and recording stops by itself (keeping what's recorded) when
  it's nearly full.
- **Always onto the Mac:** a project on an external drive records its takes into a folder on
  the Mac (`~/Movies/VideoEditor/.Recording/`), and each take moves into the project when it
  stops, so a slow drive (or one plugged in through a monitor) can't cost pictures.
- **Missing picture warning:** pictures that arrive while the disk or encoder is busy wait
  instead of being thrown away. If a take still ends up with holes (the picture would hold
  still for a moment while the sound carries on), a message after the take says how much is
  missing, in how many places, and whether the disk or the camera was too slow.
- **Record ▾ ▸ Screen & Camera… / Screen only…** record a display (pick which) at its native
  Retina resolution, with the pointer, leaving out this app's windows. Screen & Camera records
  the screen and the camera (with the microphone) as **two files that start at the same moment**
  ("Take 2 screen.mov", "Take 2 camera.mov", REC-006): the screen goes into the scene (or as a
  full-frame layer) and the camera as a bubble bottom-right over it, playing the microphone.
  The bubble, and the take's **computer sound** if recorded, are **locked to the take**: moving,
  cutting or rearranging the take's footage (or scenes before it) takes them along (inspector:
  "Part of Take N", with Unlock from Take). On the timeline they show one block per part
  that still plays, so a cut in the take shows as a break in them too. To silence part of the
  computer sound (or camera) only, select it and press **S** at each end of that part, then
  Delete the middle: the halves stay locked to the take. **S with several things selected**
  (⇧-click a scene and sounds under it) splits all of them at the playhead in one step. The take's words come from the camera's microphone,
  so it's edited by its text like any recording. Opening a project recorded before this puts
  back any camera or computer sound that had wandered off with another scene (one undo step).
  Screen only can record the microphone too. The first time, macOS asks for Screen Recording
  permission (System Settings ▸ Privacy & Security ▸ Screen & System Audio Recording).
- **Phone & Camera** (in the recorder's mode picker) records an **iPhone's screen** with its
  sound (e.g. a Duolingo lesson) together with your camera and microphone, so you can talk over
  using an app (REC-012). Plug the phone in with a cable and unlock it (tap Trust the first
  time); it shows up under **Phone** a few seconds later. Turn on Do Not Disturb on the phone so
  notifications don't appear. The take is two files ("Take 4 phone.mov", "Take 4 camera.mov"):
  the phone's screen goes in the middle of the frame over a **background**, and your camera in a
  **circle with a green ring** on the right (the "Phone + circle" layout; change it, or save
  your own layout with that name, in Library ▸ Layouts). The words come from your microphone;
  the phone's sound plays with it. The phone goes **silent** while it's plugged in and
  recorded (its sound comes to the Mac), so the recorder plays it on the Mac (**Hear the phone
  on this Mac**, on to start; wear headphones so the microphone doesn't hear it too) and shows a
  **Phone sound** meter and a
  level for it in the video (50% to start; keep the meter below your microphone's). Change it
  afterwards with the phone scene's **Phone sound** slider in the inspector. The background
  is per video, in the scene inspector's **Background** section: Paper (default), Blurred
  picture, Black or a Colour; it shows around any phone's screen or narrow window recording.
  Any camera bubble can have a ring: inspector ▸ Layout ▸ **Ring**, with a colour.
- **Record ▾ ▸ Voice only…** (a voiceover): just the microphone. After the 3-2-1 the video
  plays from the playhead while you talk (silently, so the mic doesn't pick it up; tick **Hear
  the video while recording** with headphones), and Stop (⌘⇧R) ends it. The take
  ("Take 3 voice.m4a") goes on a **Voiceover** sound layer from the playhead, attached to the
  words there; the video's timing doesn't change. **Video's own sound under it:** Keep, Lower to
  30% (the default) or Mute, for exactly that stretch (one undo step with the take). Pause
  pauses the video too.
  **Editing the voiceover on its own:** select it on the timeline, put the playhead where to
  cut and press **S** (or right-click ▸ Split at Playhead): it splits in two and the part after
  the playhead is selected, so Delete removes it. Split twice and delete the middle to take out
  a bit; drag a part to move it; drag a part's ends to trim. The scenes under it never change
  (the footage stays at the level it was lowered to there; reset it in the scene's Audio).
- **Cutting a bit out of a take on a layer** (a camera take, a voiceover, any sound or video
  on a layer): click the take on the timeline where the bit starts (a click selects it and
  puts the playhead there), press **S**, click where it ends, press **S** again, then click
  the middle part and press Delete. Or right-click the take ▸ **Split Here** at each point.
  Click an empty part of the timeline to deselect.
  A voiceover that runs on past the end of the video shows past the shaded **End of video**
  line (zoom out to see it); that part isn't played or exported, so trim it there.
- **A transcript from the voiceover:** the transcript header's **Words from: Video ▾** menu
  (shown once the video has a voiceover) switches the transcript to the voiceover's words
  (each take is transcribed in the background like any recording). Edit them like the video's
  words: click to jump, select and **Delete** to cut those words out of the voiceover (leaving
  a silence there; the picture and scenes stay as they are), correct a word's spelling. The same
  menu has **Mute the Video's Own Sound** and switches back to the video's words. Select
  voiceover words and press **C** (or Captions ▸ Caption Whole Video) for captions of the
  voiceover's words; they follow the voiceover, and the exported .srt uses its words too. Recording a
  voiceover with the video's sound set to **Mute** switches the transcript to it by itself.
  (One source at a time for now: the scenes or one voiceover layer.)
- **Record a display, an app or a window:** the recorder's Record menu lists the whole
  displays, then **apps** (Chrome, Zed, Slack: the screen they're on, showing only their
  windows) and single **windows** (just that window at its own size, even when moved or
  covered; ↻ looks again for new ones). A browser tab can't be picked on its own (macOS
  records windows): its window records whichever tab is showing. A window that's a very
  different shape from the frame (over 20% taller or wider) is shown whole with black around
  it, as a scene or as a layer; whole displays still fill the frame.
- **Picture/sound sync per camera:** an iPhone used as a camera sends its pictures over the air,
  so they reach the Mac a few hundred milliseconds after a USB microphone's sound (the sound
  is ahead). Under the camera, **Check with a clap** listens for 4 s while you clap once with
  your hands in the picture, measures how late the picture is, and remembers it for that
  camera; every recording from it then has its pictures moved that much earlier (also lining
  up with the screen in Screen & Camera). The **Picture delay** slider sets it by hand.
- **Background blur** (scene inspector, camera scenes): **Blur this scene's background** keeps
  you sharp and blurs what's behind you, with a **Strength** slider (default 10). **Blur All**
  puts the same blur on every camera scene in the video (screen recordings and images are
  left alone); **Remove All** takes it off everywhere. The person is found live with Apple's
  Vision while the sharp outline is being prepared: each blurred recording is looked at once
  in the background with Vision's best quality (a job under **Jobs**, about real time) and
  saved in the project (`cache/masks/`, ~280 MB per 30 min). Until then edges can be slightly
  soft ("Blur · draft quality" on the preview); after, edges are crisp and export is ~6× real
  time. Only the background is blurred, so there's no light halo around you.
  Export waits until the outline is ready ("The background blur is still being prepared").
  A camera video on a layer (e.g. a take's camera recorded along to a screen recording, shown
  in a corner) has the same **Background blur** section in its inspector; it stays locked to
  its take. If the take was split, **Same for all** gives every piece the same blur.
- **Fix sync for takes already recorded:** select the scene (or the layer) and use **Sound and
  picture** in the inspector: **Picture late by** moves the picture earlier until lips match
  the words (slider up to 1 s, − / + for 10 ms steps, **Use 0.xx s** for the delay the clap
  check measured, **Reset** to undo it). It applies to that recording everywhere it's used, in
  the preview and the export. The file isn't changed and the sound stays where it is, so the
  transcript and cuts still fit; the last frame is held for the final moment of the recording.
- **Record computer sound** (a switch in the recorder, any mode): the sound the Mac is playing
  (a video in the browser, music, another app; not this editor) is recorded as its own file
  ("Take 2 computer sound.m4a", stereo AAC) starting at the same moment as the take, and placed
  on a **"Computer sound"** layer over it in the same undo step, so it can be turned down under
  your voice, muted or deleted. A meter shows its level. It uses the Screen & System Audio
  Recording permission. Nothing played at all: the take is placed without it.
- While recording the screen the editor can **hide itself** (on by default); a small control
  floats on top (time, Pause, Stop; it's not in the recording), and **⌘⇧R works anywhere** on the
  Mac while the recorder is open (record / stop).
- **Record your screen over part of the video (REC-010):** select words in the transcript and
  right-click ▸ **Record Screen over This…** (or Record ▾ ▸ Screen over This…, from the playhead
  without a selection). The video plays from there (you hear yourself) while your screen is
  recorded; it stops by itself at the end of the selection (or press Stop / ⌘⇧R). Playback and
  recording start at the same scheduled instant (measured in step to within 0.2 ms). The mic is
  off unless switched on (use headphones then). Pause pauses the video too.
- The result is a full-frame **screen share layer locked to the speech**: cut words under it and
  the matching screen footage goes too; restore them and it comes back. It can't be dragged or
  trimmed while locked; the inspector's **Unlock from Speech** makes it an ordinary layer.

## Shorts (several videos in a project)

- A project holds the long-form video plus any number of **Shorts** (vertical, 1080×1920).
  They share the recordings and the transcript (fix a word once, it's fixed everywhere); each
  has its own cuts, titles, captions and music (PROJ-001–003, SHORT-005).
- **Make one:** select words in the transcript (or drag out a stretch on the timeline), then
  the project name at the top left ▸ **New Short from Selection**. It plays that stretch of the
  edited long-form (its cuts, zooms and volumes carry over), with the titles, images, music and
  captions over it, and opens.
- **Landscape or Short:** the button under the preview shows the open video's shape
  (**16:9** or **9:16 Short**); click it to switch (one ⌘Z undoes it). A new project whose first
  clip was filmed upright (phone held in portrait) becomes a 9:16 Short by itself, so the
  footage fills the frame.
- **Reframing (SHORT-004):** a Short's vertical crop **follows the speaker's face**. Each
  recording is looked at once in the background (Vision face detection 4× a second; a 9½-min
  recording takes about 30 s, shown in Jobs) and cached in the project; the path ignores small
  movements and glides to new positions. Until it's ready the Short is centre-cropped.
- **Adjust by hand:** drag the picture sideways in the preview, or use the scene inspector's
  **Framing** slider; that scene then keeps that crop (**Follow Face** goes back). The Framing
  section also switches following off for the whole Short (centre crop).
- **Let the AI make one (SHORT-002):** project name ▸ **New Short with AI…**, describe it ("the bit
  about my first job, start with the line about the interview") and pick a length. Claude
  reads the long-form's transcript, picks whole sentences (a strong line from later can open it
  as a hook) and makes the Short; the command bar shows the steps, and one ⌘Z removes it.
  Agents can do the same with the `create_short` tool (word numbers or times, in play order),
  and other tools can ask with `POST /api/shorts {"brief": "…", "max_seconds": 45}` (SHORT-003),
  which waits and returns the Short's name, length and Claude's reasoning.
- **End card:** the combo **End Card** in the library (a red scene with "My Channel" over
  "mychannel.com", 5 s). Put the playhead at the end of any video and insert it (; or the
  library) to add it. Every new Short made with AI gets it at the end too (delete or rename the
  combo to stop that). Its titles are ordinary titles: change the text, font or size in the
  inspector, then Edit combo ▸ Update to keep the change. (It was made once from the old
  Settings ▸ General ▸ End card settings, which are gone. Fonts like Manrope must be installed;
  until then the system font is used at the same weight.)
- **Fast-paced:** new Shorts are cut tight: silent pauses shortened to 0.1 s, then any gap still
  over 0.3 s (a breath, an "ehm") cut down too, so sentences follow each other quickly
  (Settings ▸ General ▸ Shorts: on/off and the longest pause). The AI's `shorten_pauses` tool
  can tighten further (`include_sounds` cuts gaps with noises in them). Not when the speech is
  a **voiceover** (a recorded voice on a sound layer, or Words from: Voiceover): the footage's
  own pauses aren't what's heard, so cutting them would push the voiceover out of sync; new
  Shorts aren't tightened then, and Shorten Pauses (and the AI's tool) explain why instead.
- **Laid out for vertical:** in a Short, titles move to the top and captions to about two thirds
  down (translated subtitles just below), out of the parts YouTube covers on a phone. Shorts have
  their own default caption styles: **Bold pop** (big, word by word, the spoken word yellow) and
  **Shorts subtitle** for translations; "Make Default" in a Short sets the Shorts default.
- **Safe zones:** the **Guides** button under a Short's preview shades where YouTube's top bar,
  title/description and buttons will sit (off at first; preview only, never exported).
- **Switch** between the long-form and the Shorts in the sidebar's **Videos** list (This
  project ▸ Videos, click one) or in the same menu (the project name ▾ at the top left) (the open one is ticked);
  **Duplicate Video** (an exact copy, opened, to try another edit and compare), **Rename
  Video…** and **Delete Video…** are there too (⌘Z undoes any of them).
- Export works as usual and names the file "<project> - <Short name>.mp4". Titles and
  captions keep the same pixel size as in the long-form (sized from the frame's shorter side).

## Copy and paste items

- **⇧-click** or **⌘-click** items on the timeline (or the preview) to select several, e.g. a
  title and the sound effect under it. The inspector lists them; click one to edit just it.
- **⌘C** copies them, **⌘V** pastes them at the playhead with the same timing between them,
  as one undo step (QUICK-001). Move the playhead and press ⌘V again to paste them again
  (QUICK-007). **⌘X** cuts; right-click an item for Copy / Cut / Paste at Playhead / Delete.
- Pasted items land on the layers they came from when there's room, otherwise on a new layer
  of the same kind. They're attached to the words spoken where they land, and stay selected.
- Dragging one of several selected items moves them all; **Delete** deletes them all.
- The copied items are kept inside the app (not on the system clipboard), so they can be
  pasted into another open project too; files they use are added to that project.
- Captions aren't copied: they belong to the words they caption.
- **Copied footage is a repeat:** a pasted scene of footage the video already plays (or an
  agent's teaser copy) is marked as a repeat, so its words stay with the original: the
  transcript lists them once, and captions and word anchors stay put.
- **Scenes too:** ⇧- or ⌘-click a scene on the scene row to add the whole scene (all its
  pieces, zoom, volume, Ken Burns, and its transitions in and out) to the selection, e.g. an
  intro clip and the music over it. Pasted (or inserted from a combo), scenes go in as new
  scenes at the scene boundary nearest the playhead (within 1 s), otherwise splitting the
  scene there; the items keep their timing relative to them. Delete deletes them too.
- **A take's camera and computer sound come along:** copying a scene (e.g. a 5 s piece of a
  screen take split out with S) also copies the bits of anything locked to it that play over
  it (the camera, the computer sound), just for that stretch. Paste puts all three in
  together, in sync; the pasted bits are ordinary (unlocked) items. No need to select the
  layers: select just the scene. (Selecting a locked item itself still copies all of it.)
- Sounds and videos on layers stop at the end of the video (music running past the end used
  to stop playback and export with an AVFoundation error).

## Paste an image (⌘V)
- Copy an image anywhere on the Mac (a screenshot with ⌃⇧⌘4, an image in a browser or
  Preview) and press **⌘V** in the timeline or transcript: it goes onto an image layer at the
  playhead for 5 s, small and centred, and is selected so it can be moved or resized (OVL-004).
- The image is saved as a PNG inside the project (`media/Pasted image N.png`), so there's no
  file to save first and it moves with the project. It's listed under Media.
- Files copied in Finder (images, videos, sounds) paste like a drop, used where they are.
- ⌘V pastes whatever was copied last: items copied with ⌘C in the app, or an image copied
  since anywhere else.

## Image search (⇧⌘I)
- **Right-click the scene row ▸ Insert Image…** (at the clicked spot), or **Edit Video ▸
  Insert Image…** / **⇧⌘I** (at the playhead). Type a word ("devil", "Prague") and press
  Return: a grid of free images from [Openverse](https://openverse.org) (Flickr, Wikimedia
  Commons, museums…). Each shows its title, author and licence; hover for the full credit.
- Only images that may be used in **monetised videos** are shown (no "NC" licences) (OVL-011).
- Click one: it's downloaded into the project (`media/<title>.jpg`) and goes onto an image
  layer at that spot, small and centred and selected, lasting **until the end of the
  sentence** being spoken there (2–15 s; 5 s where nobody speaks) (OVL-008, OVL-010).
- Only the search words are sent to Openverse; no account or key. A search shows up to 20
  images (the most Openverse allows without an account).
- **Credits (TXT-008):** each searched image keeps its title, author, licence and page
  (OVL-009), shown in the inspector's **Credit** section when the image is selected, with
  **Copy All Credits**. The same is in **Edit Video ▸ Copy Credits** and
  **Transcript ▸ Copy** (top right of the transcript) **▸ Copy Credits**, which copies a list for the YouTube
  description (headed "Credits:"), in the order things appear, once each, including searched
  music and sound effects; **Copy Chapters and Credits** copies both lists. Public-domain and
  CC0 files, and your own, need no credit.
- **Add to Library (LIB-007):** right-click an image on the timeline (searched, pasted or
  dropped) ▸ **Add to Library** copies it into the library for every project (e.g. a logo).

## B-roll search (⇧⌘B)
- **Right-click the scene row ▸ Insert B-roll…** (at the clicked spot), or **Edit Video ▸
  Insert B-roll…** / **⇧⌘B** (at the playhead). Search stock video from
  [Pixabay](https://pixabay.com/videos/) and [Coverr](https://coverr.co) together (whichever have a
  key; the best of each first), e.g. "baby crying": a grid of clips with their length;
  **hover a clip to play it** (muted).
- Click one: it's downloaded into the project (`media/<title>.mp4`, the smallest version that's
  at least 1080p) and goes onto a **Video overlays** layer at that spot, **filling the frame**
  as a cut-away, with **its sound off** so your speech carries on. It lasts until the end of
  the sentence (2–15 s), never longer than the clip. In a Short, upright clips are listed first.
- Pixabay and Coverr clips are free to use in monetised videos and need no credit; the inspector still
  shows who filmed it and links to its page.
- **The first time**, the sheet asks for a free **Pixabay API key** (log in at
  [pixabay.com/api/docs](https://pixabay.com/api/docs/), where your key is shown); it's kept in
  the Keychain. **Change Key…** in the sheet, or **Settings ▸ API Keys**, replaces it. Pixabay allows 100 searches a minute.
  Only the search words go to Pixabay. (Pexels was the first choice, but it has paused new keys.)
- **Coverr** is a second source: add its free key in **Settings ▸ API Keys** (sign in at
  [coverr.co](https://coverr.co/developers), Profile ▸ API, create an application). 50 searches
  an hour. AI-made Coverr clips are left out.
- **When the AI adds B-roll** (`add_broll`), Claude looks at a still from each of up to 8
  candidates (both sources) next to what you say there, and picks the one that fits, or none:
  about a cent per cut-away, and only the chosen clip is downloaded.

## Music and sound effects search
- **Right-click the scene row ▸ Insert Music… / Insert Sound Effect…** (at the clicked spot),
  or **Edit Video ▸ Insert Music… / Insert Sound Effect…** (at the playhead). The sheet has a
  **Music | Sound Effects** switch. Type a word or mood ("upbeat", "calm piano", "whoosh",
  "applause") and press Return; each result shows its title, maker, styles, licence and length.
  Press **▶** to listen (streamed; nothing is saved), then **Add**.
- From [Openverse](https://openverse.org), like image search, so **no account or key**: music
  from **Jamendo**, sound effects from **Freesound**. Only the search words are sent.
- **Only CC0, public-domain and CC BY files** are offered. Creative Commons counts music put
  to a video as an adaptation, so "ND" tracks can't be used, "SA" ones would put the whole
  video under that licence, and "NC" ones forbid monetised videos.
- **Music** is downloaded into the project (`media/<title>.mp3`) and goes on a **Music** layer
  at that spot, playing until the end of the video (or of the song), **turned down while you
  speak** (ducking, as for library music). **Sound effects** go on a **Sounds** layer and play
  in full. Both keep their credit: CC BY ones are in **Transcript ▸ Copy ▸ Copy Credits**.

## API keys (Settings ▸ API Keys)
- **Settings (⌘,) ▸ API Keys** lists every key the app uses. **AI provider** picks whose
  models do the AI work (command bar, New Short with AI, skills, markers, subtitle translation,
  choosing B-roll, animations): **Anthropic** (Claude: Opus, Sonnet or Haiku; animations can use their own model) or **OpenAI** (any chat model
  your key can use, listed from your account; **Refresh** asks again). Only the chosen
  provider's key and model are shown; each provider keeps its own key. With OpenAI, costs
  aren't shown in the app (see your usage on platform.openai.com). **Pixabay** and **Coverr**
  are for B-roll search. Each shows whether a key
  is saved (with its last four characters, to tell keys apart), a box to paste a new one, a
  **Remove** button and a link to where to get one. Keys are kept in the login Keychain, never
  in a project or the app's preferences. Image search (Openverse) needs no key.

## Markers with instructions

While watching, press **M** (in the transcript or timeline; also Edit Video ▸ Add Marker) to
drop a marker at the playhead and type (or dictate, Edit ▸ Start Dictation) what should happen
there: "rock intro here", "title: Why this matters + boom", "caption this sentence". Playback
pauses while you type and carries on when you press Return.

- Markers show as flags on the timeline ruler with their note (click: go there, double-click:
  edit), and in the sidebar's **Markers** list (click: go there; double-click or right-click:
  Edit Note…, Do Again, Delete).
- **Run Markers** (sidebar or Edit Video menu) has Claude carry out every marker still to do in
  one go, in the command bar. It's one undo step. Each marker then turns green (done, with what
  Claude did) or orange (couldn't do, with why). **Clear Done** removes the green ones.
- Markers stay at their words when earlier parts are cut, are saved with the video, and come
  along when a video is duplicated. They're never played or exported.
- AI agents (MCP) can read, add and complete markers too: `list_markers`, `add_marker`,
  `complete_marker`.

## Combos (saved groups of items)

- Select items (e.g. a styled title and the sound under it) and choose **Save as Combo…**
  (**⌘⇧S**, Edit Video menu, right-click on an item, or the inspector). Give it a name. It's
  saved for **every project** and listed under Library ▸ Combos (FLOW-001).
- Insert it with **;** (a searchable palette, recently used first; ↑/↓ and Return), with
  **⌃1…⌃9** (the first nine in the library list), from Edit Video ▸ Insert Combo, or by
  double-clicking it in the library. It goes at the playhead; with words (or a stretch of the
  timeline) selected, it's **fitted** to them: titles and images stretch to cover the
  selection, sounds keep their length. The title is then selected, so just type its text.
- Right-click a combo in the library: Rename, Duplicate (for variants), Replace with Selected
  Items, Move to Top (gets ⌃1), Delete.
- To change a combo, change one inserted copy (its style, its sound…), then in the title's
  inspector choose **Edit combo ▸ Update Combo from These Parts**. Future inserts use it;
  copies already in videos stay as they are.
- Combos are kept in the app's preferences. Files they use (sounds, images) are referenced
  where they are, so keep them in the library folder.

## Editing skills (Settings ▸ AI)

- **Skills** are your written instructions for a kind of edit, e.g. "Shorts editing": how long,
  what makes a good hook, captions, titles (AI-001). Each has a name, a "use when…" line and the
  instructions (Markdown). Settings (⌘,) ▸ **AI** ▸ Editing skills: New Skill, Edit, delete
  (to the Trash), Show in Finder. They're files in
  `~/Library/Application Support/VideoEditor/Skills`, so any text editor (or Claude Code) can
  edit them too; Reload picks up outside changes. A starter "Shorts editing" skill is there on
  first launch, to rewrite in your own words.
- The ⌘K assistant and agents over MCP are told which skills exist (name + use when) and read
  the right one with `read_skill` before that kind of edit; New Short with AI always reads a
  Shorts skill first if there is one. Your skill wins over the built-in advice.
- **Edit Whole Video with AI** (project name menu ▸ Edit Whole Video with AI ▸ a skill): Claude
  makes a copy of the open video and edits all of it the way the skill says, as a template. The
  "Talking-head monologue" skill does a "Coming up…" hook of three moments, the IntroCombo, light
  tidying (only false starts and repeats; fillers and pauses mostly kept), captions on the punchy
  lines and two or three stock B-roll cut-aways. Your version stays as it is; the copy is one undo step. An 8-minute video took
  about 5 minutes and $0.43. The AI can find B-roll itself (`add_broll`) when there's a Pixabay or Coverr key.
- **Update Skill from My Changes…** (project name menu): after the AI's edit, fix the copy by hand
  (restore cuts, delete B-roll, restyle captions…), then open this on the copy. It lists what you
  changed since the AI finished (words put back or cut, with where in the video; zooms; titles,
  captions, images and clips deleted, added, replaced or changed), you can add a note ("ums are
  fine in a monologue"), and Claude rewrites the skill from the patterns in it. You see what it
  changed and the new skill (editable) before Save Skill. About $0.06. The AI's version is rebuilt
  from the project's edit log, so it works for videos edited before this existed too.
- Settings has three tabs: **General** (library, vocabulary, zoom, loudness), **AI** (editing
  skills, agent API) and **API Keys** (see below).

## AI animations (select words ▸ Animate)
- Select some words in the transcript and click **Animate** in the popup. Describe what it
  should show ("draw a rocket taking off, then label the stages", "a bar chart: 2022 12%, 2023
  30%, 2024 55%"), pick a **placement** and a **style**, and press **Make Animation**.
- **Placement:** **Over** draws on a transparent background with you still in view; **Full
  screen** fills the frame on the style's background (you're heard, not seen); **Full screen +
  headshot** fills it too, with you in a circle in the bottom-right corner; **Side by side,
  speaker left / right** puts you in one half and the animation in the other. For the last two
  you glide into place over 0.4 s at the start and back at the end. In a Short, side by side
  becomes **Stacked, speaker on top / below**.
- **Shorts:** when you make a Short from the long video, the animations it brings along are
  made again for the vertical frame in the background (the AI reworks each one's own page;
  side by side becomes stacked). Each costs about as much as a change and is its own undo step.
- **Make 3 versions to choose from** (a tick in the sheet, off by default): three different
  takes at once, for three times the cost. The first goes on the timeline; the inspector's
  **Version 1 / 2 / 3** switches between them for free. A change applies to the one showing.
- **Stock pictures of…** (optional): photos from Pixabay (your Pixabay key, as for B-roll) are
  downloaded into the project (`animations/stock/`) for the AI to use, e.g. "Prague castle" for
  a map that zooms into a photo. No credit needed. Video clips can't go inside an animation
  (it's recorded by stepping through it frame by frame); use B-roll for those.
- The AI writes the animation as a small web page (HTML, CSS, SVG); Sharpee plays it offscreen
  and records it frame by frame (30 fps, at the video's size) into a transparent clip kept in
  the project (`animations/`, with the page next to it). It goes on an **Animations** layer,
  anchored to the words you selected, so it moves with your cuts; at most 20 s. The AI gets the
  words' timings, but only syncs to them when that's what you asked for. Animations are offline
  (no web fonts or pictures from the internet) and silent; pictures already in the project can
  be used.
- It takes about a minute; the toolbar's jobs list shows it while it's made. Sharpee checks the
  page (nothing loaded from the web, no real clock, nothing drawn outside the frame, something
  actually drawn) and sends it back once to be fixed if not.
- The sheet shows **what it will likely cost** (e.g. "about $0.17–0.42 with Claude Opus 5.6"),
  from the model's price at first and then from what your last animations cost. With OpenAI no
  cost is shown.
- Select it on the timeline: the inspector shows what was asked, **Change it…** (say what to
  change and the AI edits its page), **Regenerate**, and **Placement** / **Style** pickers (it's
  made again). Each is one undo step.
- **Animation styles** (Settings ▸ AI ▸ Animation styles): name, 1–4 colours, a font, a solid
  background or transparent, motion (calm, snappy, playful) and notes for the AI ("always
  hand-drawn lines"). One is the default; "Clean" (black, green and white) is built in. Each
  style is a Markdown file in `~/Library/Application Support/VideoEditor/Animation Styles`.
- **Animation model** (Settings ▸ API Keys): which Claude model writes animations, apart from
  the one for everything else (default: the same). Claude Opus 5.6 is recommended.
- **A whole video at once: Insert ▸ Plan Animations…** Say what you'd like ("mostly full
  screen, about 8, a map whenever a place comes up") and press **Suggest**. The AI reads the
  whole transcript, plus your markers still to do (drop markers like "full: map of Prague"
  while watching), and suggests animations: where each goes, its placement and what it shows.
  Change the words, the placement or the stock pictures, untick or remove rows, click a time to
  go there, then **Make**. They're made three at a time in the background, each its own undo
  step, and a row from a marker marks it done. Asking for a plan costs a few cents; the sheet
  shows the total for the animations before you make them. Closing it keeps the plan.
- **A style for each project:** pick it at the top of Plan Animations, or tick "Use … for every
  animation in this project" in the Animate sheet. Projects without one use the default.
- **Style from a picture:** in the style editor, **From a Picture…**, **Paste Picture**, or drop a
  screenshot of your app, website or thumbnail on it. The AI fills in the colours, a font you
  have installed, the background, the motion and notes; check them and Save (about a cent).
- Agents can make and change animations too (`make_animation`, `change_animation`), plan them
  (`plan_animations`, which opens the plan for you to check) and set the project's style
  (`set_animation_style`).

## Ask Claude (⌘K)

- Click **Ask AI or run a command** in the toolbar (or press **⌘K**), type an instruction and
  press Return: "put the logo512 from the library in the bottom right corner of the whole
  video", "title 'Why this matters' here", "cut from 12 to 15 seconds", "zoom this scene 115%".
- Claude (Opus 5.5 unless you pick Sonnet or Haiku in Settings ▸ API Keys ▸ Model, through
  your Anthropic API key), or the OpenAI model you chose there, carries it out with the same
  tools as external agents (below), straight away. The bar shows each step, Claude's answer,
  what it cost, and **Undo**: everything one instruction changed is one undo step, labelled in
  History.
- The open project's overview (scenes, layers, playhead, selection) goes with the instruction;
  the transcript is read only when needed.

## AI agents (MCP and REST)

While the app is open, AI agents can read and edit the open project (AI-002, AI-007, AI-008).
The full guide for agents (connecting, concepts, recipes, limits and every tool) is
[docs/agent-api.md](docs/agent-api.md).

- **Connect Claude Code:** Settings (⌘,) ▸ Agent API ▸ **Copy Command**, run it once in
  Terminal (`claude mcp add --transport http sharpee http://127.0.0.1:47800/mcp --header
  "Authorization: Bearer …"`). Then ask Claude Code things like "put the logo512 from the
  library in the bottom right corner of the whole video".
- **Tools:** **list_projects**, **open_project** (a project link, name or path),
  get_overview (incl. `speech_from_voiceover` and the project's `link`), get_transcript (a
  voiceover video's voiceover words, as heard), list_library,
  **duplicate_video** (exact copy of a video, opened; nothing tightened), **insert_clips** (copy moments of the
  video's footage to a point, e.g. a "coming up" teaser at the start), **copy_items**, add_media (library name or path, a
  named position like bottom_right, size, whole video), add_title, update_item, delete_items,
  cut (time or word numbers; `voiceover: true` cuts only the voiceover), insert_combo, set_scene (zoom, volume), add_captions (as spoken, or
  translated with translate_to: en/cs), **export_video** (starts File ▸ Export without the
  panel; default `~/Movies/<project> - <video>.mp4`, never overwrites) and **get_export**
  (progress, then the file; can wait up to 50 s), seek, undo.
- **REST:** the same tools at `http://127.0.0.1:47800/api` (`GET /api` lists them;
  `GET /api/overview|transcript|library`; `POST /api/tools/<name>` with a JSON body), with the
  same `Authorization: Bearer <token>` header. `X-Agent-Name` names the agent in History.
- Edits go through the same operations as the UI: they show in History under the agent's name,
  and an agent's calls in a row (within 2 minutes, with nothing else in between) are **one undo
  step** (AI-009). Errors go back to the agent rather than popping up alerts.
- Only programs on this Mac can connect (127.0.0.1), and they need the token. Settings can
  switch it off, change the port or make a new token. The toolbar shows the last agent that
  edited, pulsing while it works.

## Scene properties

With no title, caption or overlay selected, the inspector shows the **scene under the
playhead**. Changes apply to the whole scene and are
undoable.

- **Zoom (punch-in):** **Z** zooms the scene under the playhead (default 111%, eased in over
  0.4 s; change the default in Settings), and Z again removes it. **Right-click a scene on the
  timeline** for 105% / 111% / 115% / 120%, Custom…, Punch In (no ease) and Remove Zoom. The
  inspector has the exact amount (101–200%) and ease length. The zoom eases in from the start
  of the scene, so cuts inside the scene don't make it zoom in again.
- **Audio:** the recording's volume in this scene, 0–200%, and a mute button. Sounds and music
  on layers keep their own level. **Even Out All Scenes** (also Edit Video ▸ Even Out Scene
  Loudness, AUD-005) measures every scene (from its Voice Clean-up copy if it has one) and sets
  scene volumes so each is as loud as the middle one (at most −12 / +6 dB; muted stretches stay
  muted). One undoable edit. Test: two halves 8.2 LU apart → 0.2 LU.
- **Voice ▸ Voice Clean-up** (AUD-002): removes background noise and room echo and keeps your
  voice, with a strength (default 90%; less keeps a little of the room). **Even out loud and
  quiet words** (AUD-003) is a gentle compressor that also keeps pauses quiet. **Lift quiet
  voices** is for a conversation on one microphone where the other voice is much quieter (e.g.
  an AI voice on a phone speaker next to the microphone): using the transcript, it turns up each word
  that's well below your voice (more than 6 dB, up to +24 dB) to match it, carrying the lift
  across short gaps so it doesn't pump; pauses between sentences and your own words stay as they
  are. On test takes it closed an 18–22 dB gap to 0–3 dB (0–1 dB with Even out on too, which is
  the best combination). Re-transcribing doesn't remake the copy: switch it off and on. All three
  belong to the recording, so they apply to every scene cut from it. Switching them on makes a cleaned
  copy of the recording's sound in the background (Jobs shows "Voice Clean-up"; about a second
  per minute of sound, plus decoding), kept in the package's `cache/voice` (about 2 MB per
  minute); until it's ready the recording plays its own sound, and export waits for it.
  **Voiceovers too:** select a voiceover (or any recorded sound on a layer, not library music)
  and its inspector has the same **Voice** section. A voiceover recorded in several takes has
  **Same for All N Takes on Voiceover**, to give every take the same settings in one step.
- **Animation ▸ Ken Burns:** a slow zoom in or out, or a pan left, right, up or down, across the
  whole scene, with how far it zooms (105–160%). Mostly for photos, but works on video too.
  Cuts inside the scene don't restart it.
  An image or video on a layer (e.g. the Images layer) has the same **Animation ▸ Ken Burns** in
  its inspector: the picture moves inside its box, from when it appears to when it goes.

Both show in the preview and the export.

## Captions and translated subtitles

- **Which way subtitles translate** follows the **language tags** in the transcript (EN, CS…,
  shown when you speak two languages): e.g. Czech subtitles translate the sentences tagged EN
  and leave those tagged CS as spoken. A tag that's wrong: **click it** to switch the stretch it
  labels (up to the next tag) to your next language. Correcting a word checks its sentence's language again, and **Edit Video ▸ Detect
  Languages Again** re-checks every sentence from the corrected text (one undo step).
- **Changed sentences translate by themselves:** once subtitles have been translated, a
  sentence that loses its translation (a corrected word, a cut inside it, a switched tag) is
  sent to Claude a moment after the edit. One that comes back untranslated isn't sent again
  automatically (use Translate in the inspector).

- **Fix one subtitle by hand:** select the subtitles item, put the playhead on the sentence
  (◀ ▶ step through sentences) and type the text under **Subtitle at the playhead** in the
  inspector; Return or Save. It replaces that sentence's translation on the video and in the
  .srt file (one undo step). **Translate Again** asks Claude for just that sentence. A sentence
  the transcriber heard as English isn't translated automatically; the inspector says so,
  and typing (or Translate Again) fixes it. Clear the text and Save to go back to automatic.
- **Captions on a selection:** select words in the transcript and press **C** (or right-click
  ▸ Add Captions, or Edit Video ▸ Add Captions to Selection). **Caption Whole Video** does the
  lot (for Shorts).
- **Subtitles in your languages:** right-click ▸ Add English Subtitles, Add German Subtitles…
  (one per language you speak, plus English; the first is ⌥⌘C), or Edit Video ▸ … Subtitles
  for Whole Video. Claude (the model in Settings ▸ API Keys) translates them in the background;
  add your Anthropic or OpenAI API key in **Settings (⌘,) ▸ API Keys** first (kept in the Keychain). Only sentences
  that changed since the last translation are sent again.
- Caption text always comes from the transcript, so corrections and cuts show up straight away.
- **Inspector:** as spoken / your languages / English; on the video or subtitle file only; style
  (Clean white, Boxed, Bold pop, Subtitle, plus saved ones), static or word by word, size,
  words per caption, weight, colours, outline, shadow, capitals, box, position. **Save Style…**
  keeps a style for every project; **Make Default** makes new captions (or new translated
  subtitles) use it. Drag the captions on the preview to move them.
- **Font:** Inspector ▸ Look ▸ **Font** lists every font installed on the Mac (e.g. Manrope,
  installed from Google Fonts), with **Weight** from Thin and Extra light to Black. Variable
  fonts (one file with a weight slider, like Manrope) get that exact weight. A font that isn't
  installed (a project opened on another Mac) falls back to the system font. Titles have the
  same light weights.
- **Spoken word (word by word):** a **Spoken word** section sets how the word being said
  stands out: its **colour**, a rounded **box behind the word** (with its own colour; dark
  letters on a yellow box by default), an **underline** in its colour, and **Bigger** (the
  word drawn 15% larger, with room made around it). They combine, and Save Style keeps them.
- **The captions' box:** selected captions show a dashed box, the area their lines wrap in.
  Drag its left or right handle to make it narrower or wider (the other side stays put), e.g.
  a narrow box on the left of the frame keeps the captions there, on more, shorter lines.
  Inspector ▸ Look ▸ **Box width** sets it exactly (15–100% of the frame). It's part of the
  caption style, so Save Style keeps it.
- New captions sit just above the subtitles, and subtitles near the bottom edge, so both can
  show at once.
- **Cover more or fewer words:** drag the start or end of a captions block (or any layer item)
  on the timeline. The edge snaps to the nearest word.

## What works in the shell

- The approved layout: library | preview | transcript | inspector over a full-width timeline.
  All dividers resize and are remembered; ⌃⌘S / ⌥⌘I collapse the sidebars.
- Transcript: paragraphs with timecode and EN/CS tags, pause pills, cut markers (click to
  restore), recording dividers, the "transcribing" placeholder, current-word highlight.
  Click a word to jump; drag to select; Delete cuts; Enter or double-click corrects a word.
- Timeline: layer rows front-to-back, spine with filmstrip/waveform placeholders, cuts, gaps,
  zoom markers, anchor line and combo ring for the selected title, zoom and scrolling.
  ⌘-scroll (or pinch) zooms around the pointer. While playing, the view follows the playhead
  only when it runs off the right edge, jumps, or Play is pressed, so zooming or scrolling
  away from it isn't undone.
- Preview: overlays at the playhead, select and drag (snaps to the title-safe line).
- Inspector: the title inspector (text, style, timing, position, layer order).
- Undo/redo (⌘Z / ⇧⌘Z) for every edit, and the History popover with "Revert".
- Keys: Space, J/K/L, S (split), ⌘] / ⌘[ (layer order), ⌥← / ⌥→ (next cut or gap), ⌃` (focus).

## License

Apache License 2.0: see [LICENSE](LICENSE) and [NOTICE](NOTICE). The Sharpee name and logo aren't
licensed for use in other products.
