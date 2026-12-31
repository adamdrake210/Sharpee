# Sharpee features

A scannable catalogue of what Sharpee can do and where each feature lives in the code, for AI coding agents.
User-facing detail is in `README.md`; requirements (IDs like TXT-001) and the dated changelog are in `docs/video-editor-requirements.md`; the agent API guide is `docs/agent-api.md`.
**Keep this file up to date:** when you add or change a feature, add or edit its bullet in the right section (and the shortcut table if it has a key).

Paths: `VideoEditor/…` is the app target; `EditorCore/…` means `Packages/EditorCore/Sources/EditorCore/…` (model, operations, undo, resolver; plain Swift, unit-tested). Every edit goes through `EditorCore/Operations.swift` and `EditorCore/Editor.swift` (one transaction = one undo step); the main session state is `VideoEditor/EditorSession.swift`.

## Contents

1. [Projects and media](#projects-and-media)
2. [Window, undo and history](#window-undo-and-history)
3. [Transcript editing](#transcript-editing)
4. [Timeline and scenes](#timeline-and-scenes)
5. [Layers, overlays and the media library](#layers-overlays-and-the-media-library)
6. [Copy, paste and nudge](#copy-paste-and-nudge)
7. [Titles](#titles)
8. [Captions and subtitles](#captions-and-subtitles)
9. [Effects (zoom, Ken Burns, blur, colour, green screen, transitions)](#effects-zoom-ken-burns-blur-colour-green-screen-transitions)
10. [Audio](#audio)
11. [Recording](#recording)
12. [Shorts](#shorts)
13. [Search (images, B-roll, music and sounds)](#search-images-b-roll-music-and-sounds)
14. [Credits and chapters](#credits-and-chapters)
15. [Export](#export)
16. [AI assistant and agent API](#ai-assistant-and-agent-api)
17. [Markers](#markers)
18. [Combos](#combos)
19. [Editing skills](#editing-skills)
20. [Settings](#settings)
21. [Testing and debug launch switches](#testing-and-debug-launch-switches)
22. [Not built yet / removed](#not-built-yet--removed)
23. [Keyboard shortcuts](#keyboard-shortcuts)

## Projects and media

- **Home screen** — all projects as a thumbnail grid or sortable list, with search; offline projects (unplugged drive) marked; ⋯ / right-click: Show in Finder, Copy Link, Rename…, Duplicate, Move to Trash…. File ▸ Projects (⇧⌘H) or the house button. `VideoEditor/Home/HomeView.swift`, `VideoEditor/Home/ProjectIndex.swift`
- **New project** — File ▸ New Project… (⌘N) makes an empty named project; File ▸ New Project from Video… (⌥⌘N) or dropping videos on Home starts one from recordings. Saved as `~/Movies/VideoEditor/<name>.vedproj`, media referenced in place [PROJ-004, PROJ-005]. `VideoEditor/AppState.swift`
- **Computer or drive** — projects (and every recording) on the Mac; Home ▸ right-click or File ▸ Move Project to Drive / to Computer moves the whole project with a progress sheet (original to the Bin after every file arrived whole; to the Mac also copies in files used straight from the drive); Home shows "Computer · 2.3 GB" / "Drive · 9.6 GB" and a Where column; drive projects stay listed Offline when unplugged; Settings ▸ General ▸ Projects sets the drive folder. `VideoEditor/Home/ProjectPlaces.swift`, `VideoEditor/AppState+Move.swift`, `VideoEditor/Home/ProjectMoveSheet.swift`
- **Open project** — File ▸ Open Project… (⇧⌘O); Home ▸ Open Other…; the last project reopens at launch; File ▸ Open Sample Project shows the mockup sample. `VideoEditor/AppState.swift`, `EditorCore/SampleProject.swift`
- **Add video** — File ▸ Add Video… (⌘I) or drop files on the window; adds recordings to the end of the scene as one undoable edit. `VideoEditor/AppState.swift`, `VideoEditor/EditorSession+Media.swift`
- **Rename project** — toolbar project name ▸ Rename Project…, File ▸ Rename Project…, or from Home; renames the folder and keeps undo history. `VideoEditor/AppState.swift`, `VideoEditor/EditorToolbar.swift`
- **Project links** — File ▸ Copy Project Link (or Home ▸ Copy Link) copies a `sharpee://open?…` link that opens the project and video, also after a rename or move; old `videoeditor://` links still work. `VideoEditor/Home/ProjectLink.swift`
- **Saving and audit log** — every edit saves `project.json` and appends to `log/operations.jsonl` [FLOW-004, partial]. `EditorCore/ProjectStore.swift`, `EditorCore/Operations.swift`
- **Several videos per project** — one long-form plus any number of Shorts sharing recordings and transcript; switch, duplicate, rename, delete from the project-name menu or sidebar ▸ Videos [PROJ-001–003]. `VideoEditor/EditorSession+Videos.swift`, `EditorCore/VideoCopy.swift`
- **Sidebar Media list ▸ Add to Timeline** — re-add a take or project file as a new scene or on a layer at the playhead (right-click or drag); keeps its transcript. `VideoEditor/LibrarySidebar.swift`, `VideoEditor/EditorSession+Media.swift`

## Window, undo and history

- **Main layout** — library | preview | transcript | inspector over a full-width timeline; dividers resize and are remembered; ⌃⌘S toggles the library, ⌥⌘I the inspector [UI-001, UI-002]. `VideoEditor/EditorWindow.swift`, `VideoEditor/VideoEditorApp.swift`
- **Focus switch** — ⌃\` toggles keyboard focus between transcript and timeline. `VideoEditor/VideoEditorApp.swift`
- **Undo / redo** — ⌘Z / ⇧⌘Z for every edit, including AI runs as single steps [AI-009]. `EditorCore/Editor.swift`
- **History popover** — toolbar button listing edits and AI/agent runs by author, with Revert to before any of them [AI-009]. `VideoEditor/EditorToolbar.swift` (`HistoryButton`)
- **Jobs indicator** — toolbar list of background jobs (transcription, blur masks, Voice Clean-up, face finding, export). `VideoEditor/EditorToolbar.swift`, `VideoEditor/EditorSession.swift`
- **Inspector** — shows the selected title, captions, media, several items, or the scene under the playhead. `VideoEditor/InspectorPanel.swift`, `VideoEditor/MultiItemInspector.swift`
- **Preview** — the edited video through the custom Metal compositor (HDR tone-mapped, 4K plays directly); select, drag and resize overlays on it. `VideoEditor/PreviewColumn.swift`, `VideoEditor/PreviewOverlays.swift`, `VideoEditor/Media/VideoCompositor.swift`, `VideoEditor/Media/PlaybackEngine.swift`

## Transcript editing

- **Automatic transcription** — every recording without a transcript is transcribed in the background with whisper.cpp in ~25 s chunks, in the user's languages (any; with two, tagged per sentence), word for word (restarts and fillers kept) [TXT-001, TXT-005]. `VideoEditor/Media/Transcriber.swift`, `EditorCore/Transcription.swift`, `EditorCore/AudioChunker.swift`
- **Languages you speak** — Settings ▸ General: any languages (default: the Mac's first two); transcription, the language tags (click → next language), the subtitle menus and export follow them. `VideoEditor/SpokenLanguages.swift`, `VideoEditor/SpokenLanguagesEditor.swift`, `EditorCore/Model.swift` (`Language`)
- **Looping-chunk recovery** — a chunk where whisper repeats a phrase is recognised again in the neighbouring language. `EditorCore/Transcription.swift`, `VideoEditor/Media/Transcriber.swift`
- **Transcribe Again** — Edit Video ▸ Transcribe Again re-transcribes every recording; anchored titles, markers and corrected words carry over. `VideoEditor/EditorSession.swift`
- **Edit video by text** — select words and Delete to cut them; cut markers in the text restore on click [TXT-002]. `VideoEditor/TranscriptTextView.swift`, `VideoEditor/TranscriptTextView+Interaction.swift`, `EditorCore/Script.swift`
- **Correct a word** — Return or double-click a word to retype it; text only, never cuts or re-times [TXT-006, TXT-007]. `VideoEditor/TranscriptTextView+Interaction.swift`, `VideoEditor/EditorSession.swift`
- **Click to seek, current-word highlight** — click a word to jump; the spoken word is highlighted during playback. `VideoEditor/TranscriptTextView.swift`, `VideoEditor/TranscriptLayout.swift`
- **Find & replace** — ⇧⌘F or Find in the transcript header; shows match count first, Replace All is text-only and one undo step; match case and whole words [TXT-009]. `VideoEditor/FindBar.swift`, `EditorCore/FindReplace.swift`
- **Custom vocabulary** — shared list of terms with optional "misheard as" spellings, sent to whisper as a hint and fixed after; right-click a word ▸ Add to Vocabulary; Edit Video ▸ Apply Vocabulary Fixes for old transcripts [TXT-010]. `EditorCore/Vocabulary.swift`, `VideoEditor/VocabularyStore.swift`, `VideoEditor/VocabularyEditor.swift`
- **Pause pills and Pauses… tool** — every pause shows with its length; Pauses… (transcript header) shortens or removes all pauses over a threshold as one edit, cutting only quiet audio [EDIT-003–006]. `VideoEditor/PausesPopover.swift`, `EditorCore/Pauses.swift`, `EditorCore/WordTiming.swift`
- **Selection popup** — selecting words with the mouse (drag or shift-click) shows a small bar above them: Title (T), Captions (C), Zoom (Z, these words only), Record (screen over this), Combos ▾ (most used, All Combos… ;) and Ask AI (⌘K); gone on the next click, key, or change of selection [QUICK-009]. `VideoEditor/SelectionPopup.swift`, `VideoEditor/TranscriptTextView+SelectionPopup.swift`, `VideoEditor/EditorSession+SelectionActions.swift`
- **Copy Script** — transcript header ▸ Copy ▸ Copy Script copies the edited script as plain text [TXT-003]. `VideoEditor/TranscriptPane.swift`, `VideoEditor/EditorSession+Transcript.swift`
- **Words from: Video / Voiceover** — transcript header menu switches the transcript to a voiceover layer's words (delete cuts the voiceover only) and can mute the video's own sound. `VideoEditor/EditorSession+TranscriptSource.swift`, `EditorCore/TranscriptLayer.swift`, `VideoEditor/TranscriptPane.swift`

## Timeline and scenes

- **Timeline view** — layer rows front-to-back, thumbnails, waveforms, words, pause lengths; ⌘-scroll or pinch zooms around the pointer; the view follows the playhead only when it runs off the edge. `VideoEditor/TimelineView.swift`, `VideoEditor/TimelineView+Drawing.swift`, `VideoEditor/TimelineData.swift`, `VideoEditor/TimelineViewport.swift`
- **Timeline header** — Split, Snapping toggle, cut/gap counter, visible range and zoom slider. `VideoEditor/TimelineHeaderBar.swift`, `VideoEditor/TimelinePane.swift`
- **Split (S)** — splits at the playhead into a new scene; with several items selected, splits all of them; with a layer sound/video selected, splits just that item [EDIT-001]. `VideoEditor/EditorSession.swift`, `EditorCore/ItemSplit.swift`
- **Select and delete on the scene row** — click selects the whole scene (Delete, or right-click ▸ Delete Scene); drag selects a word-snapped range to cut; double-click selects a clip. `VideoEditor/TimelineView.swift`, `VideoEditor/TimelineView+Menu.swift`
- **Trim by dragging clip edges** — shorter, or outwards to bring cut material back [EDIT-002]. `VideoEditor/TimelineView.swift`
- **Jump between cuts and gaps** — ⌥← / ⌥→ in the timeline. `VideoEditor/EditorSession+Timeline.swift`
- **Scene boundaries and Join Scenes** — scenes show with a gap; the hourglass button's popover can Join Scenes [EDIT-007]. `VideoEditor/TimelineView+Transitions.swift`
- **Insert blank scene** — the + above a boundary (or at the very start) inserts a 3 s black, silent scene; drag its end to resize; later items and markers move with it [EDIT-008]. `VideoEditor/TimelineView.swift`, `VideoEditor/EditorSession.swift`, `EditorCore/Operations.swift`
- **Layer management** — right-click a layer name: Rename Layer…, Delete Layer (with its items), New Layer ▸ Titles / Captions / Images / Video overlays / Screen / Sounds / Music [QUICK-011]. `VideoEditor/TimelineView+Menu.swift`
- **Layer order** — ⌘] / ⌘[ move the selected item's layer forward/back, ⇧⌘] / ⇧⌘[ to front/back (Edit Video menu), or right-click an item (timeline or preview) or a layer name ▸ Move Forward / Move Back; steps skip sound layers. Pictures and text are drawn strictly in layer order: an image in front of the captions covers them (the preview draws such text into the picture); agents use update_item's `stack` [QUICK-010]. `VideoEditor/EditorSession+LayerOrder.swift`, `EditorCore/Stacking.swift`, `VideoEditor/Media/VideoCompositor.swift`
- **Move layer items** — drag the middle of any layer item along the timeline; snaps to edges, words and playhead when snapping is on. `VideoEditor/TimelineView.swift`
- **End of video line** — items running past the video's end show past a shaded "End of video" line and aren't played or exported. `VideoEditor/TimelineView+Drawing.swift`
- **Scene inspector** — with nothing else selected, shows the scene under the playhead (zoom, audio, voice, blur, Ken Burns, framing, sync). `VideoEditor/SceneInspector.swift`, `VideoEditor/EditorSession+Scenes.swift`

## Layers, overlays and the media library

- **Media library** — a watched folder shared by all projects (default `~/Movies/VideoEditor/Library`, set in Settings), shown in the sidebar as Videos, Images, Sounds & music; add with +, by dropping, or in Finder [LIB-001, LIB-003, LIB-008]. `VideoEditor/Media/MediaLibrary.swift`, `VideoEditor/LibrarySidebar.swift`
- **Drag media onto the timeline** — onto a blank scene (replace), the scene row (new scene) or above it (layer item); Finder files work the same; sounds always go on a Sounds/Music layer [LIB-001]. `VideoEditor/TimelineView+Drop.swift`, `VideoEditor/EditorSession+Media.swift`
- **Library grid** — videos and images as thumbnails, newest first; the 10 newest, then Show all; a per-section search by name (over 10 files); hover a video to play it muted, click or right-click ▸ Preview for a popover with sound; right-click ▸ Insert into Timeline (on a layer or as a new scene, at the playhead) [LIB-001]. `VideoEditor/LibraryMediaGrid.swift`, `VideoEditor/Media/LoopingPreview.swift`
- **Project media grid** — sidebar ▸ This project ▸ Media as the same grid (newest import first, 10 then Show all, search, hover-play, preview, a preview-copy progress bar, upright phone recordings shown whole); right-click ▸ Add to Timeline / Preview / Show in Finder. Both grids share `MediaTileGrid`; project thumbnails come from `MediaThumbnails`. `VideoEditor/LibraryMediaGrid.swift`, `VideoEditor/Media/MediaThumbnails.swift`
- **Sidebar grids** — Takes (`TakesGrid`, on the media grid: thumbnails, hover-play, Not used badge, click to go to it), Sounds & music (library grid, click to listen), Combos, Title styles, Caption styles, Text animations, Layouts (`SidebarTileGrid`: picture, name, default star, one right-click menu for the tile under the pointer). `VideoEditor/SidebarGrids.swift`
- **Empty-file guard** — 0-byte files are refused and flagged "Empty file" in the sidebar. `VideoEditor/LibrarySidebar.swift`, `VideoEditor/EditorSession+Media.swift`
- **Images and videos on layers** — shown in preview and export, layer video sound plays; drag to move and drag eight handles to resize (shape kept) [OVL-001, OVL-005, OVL-006]. `VideoEditor/Media/LayerOverlays.swift`, `VideoEditor/PreviewOverlays.swift`, `VideoEditor/MediaInspector.swift`
- **Named placements** — positions like bottom_right for media added by agents and the command bar. `EditorCore/Placement.swift`
- **Add to Library** — right-click an image or video on a layer ▸ Add to Library copies its file into the shared library [LIB-007, LIB-004]. `VideoEditor/EditorSession+ImageSearch.swift`, `VideoEditor/TimelineView+Clipboard.swift`
- **Save to Library** — right-click selected words ▸ Save to Library…, or the scene row ▸ Save Scene (or Selection) to Library…: names it (first words suggested), renders that stretch as it looks (1080p H.264, titles, captions, music) in the background (Jobs) into the library folder; agents: save_to_library [LIB-004]. `VideoEditor/EditorSession+SaveToLibrary.swift`, `VideoEditor/Media/Exporter.swift`
- **Takes** — This project ▸ Takes lists everything in the project's recordings folder, newest first, even undone takes: mode, length, date, and "Not used" / "In Short 1"; click to jump to it, right-click ▸ Add to Timeline (as a scene or on a layer; a voice take as a voiceover), Show in Finder; putting a take back reuses its source (no second transcript) [REC-002]. `VideoEditor/Capture/Takes.swift`, `VideoEditor/LibrarySidebar.swift`

## Copy, paste and nudge

- **Multi-select** — ⇧-click or ⌘-click items (timeline or preview) and scenes; the inspector lists them; Delete and drag act on all. `VideoEditor/MultiItemInspector.swift`, `VideoEditor/EditorSession.swift`
- **Copy / cut / paste items** — ⌘C / ⌘X / ⌘V at the playhead keeping relative timing, repeatable, also into another open project; scenes paste as new scenes with their transitions [QUICK-001, QUICK-007]. `VideoEditor/EditorSession+Clipboard.swift`, `VideoEditor/TimelineView+Clipboard.swift`, `EditorCore/Fragment.swift`
- **Copying a scene brings its take companions** — locked camera and computer sound under the copied stretch come along, unlocked. `EditorCore/Fragment.swift`, `EditorCore/TakeCompanions.swift`
- **Repeat footage** — pasted copies of footage already in the video are marked as repeats so their words stay with the original. `EditorCore/Clips.swift`, `EditorCore/Model.swift`
- **Paste an image** — ⌘V with an image on the system clipboard saves it as `media/Pasted image N.png` on an image layer for 5 s, small and centred; Finder files paste like a drop [OVL-004]. `VideoEditor/EditorSession+PasteImage.swift`
- **Arrow-key nudge** — ← → ↑ ↓ move the selected picture 4 output px (⇧: 40), one undo step per run; in a Short, ← → on a selected scene slide its crop. `VideoEditor/EditorSession+Nudge.swift`

## Titles

- **Add Title** — T, toolbar Title button, or Edit Video ▸ Add Title: over the selected words or 4 s at the playhead, anchored to the words, in the default style [OVL-013]. `VideoEditor/EditorSession+Titles.swift`
- **Title inspector** — text (Return for new line), style, timing, position, layer order, combo. `VideoEditor/TitleInspector.swift`
- **Title styles** — font, weight, size, colour, capitals, alignment, box, letter tile, outline, shadow, underline; built-ins Bold lower · yellow, Clean lower · white, Wide bar; Update "<style>", Save as New…, Make Default, Use on All Titles, Restore Built-in Style; Library ▸ Title styles [QUICK-005]. `EditorCore/TitleStyle.swift`, `VideoEditor/TitleStyleEditor.swift`, `VideoEditor/EditorSession+Titles.swift`
- **Text animations in the library** — Library ▸ Text animations: Pop, Fade, Slide up, Drop down, Slide from left/right, Zoom, Blur, Typewriter, None plus saved ones (title inspector ▸ Save to Library); click one to put it on the selected titles, and new titles get it (★); agents: add_title / update_item `animation` [LIB-009, CAP-008]. `EditorCore/TextAnimationTemplate.swift`, `VideoEditor/TextAnimationLibrary.swift`, `VideoEditor/EditorSession+LibraryStyles.swift`, `VideoEditor/LibrarySidebar.swift`
- **Box width** — drag the dashed box's side handles or inspector ▸ Position ▸ Box width (10–100%) and Fit Text. `VideoEditor/TitleInspector.swift`, `VideoEditor/PreviewOverlays.swift`
- **Position** — drag on the preview (snaps to title-safe line); inspector ▸ Position ▸ Centre Across. `VideoEditor/PreviewOverlays.swift`, `VideoEditor/TitleInspector.swift`
- **In / Out animations** — per title: None, Fade, Pop, Slide up, Drop down, Slide from left/right, Zoom, Blur, Typewriter (inspector ▸ Timing) [CAP-008, partial]. `VideoEditor/Media/TitleRenderer.swift`, `VideoEditor/TitleInspector.swift`
- **Shared renderer** — preview and export draw titles with the same renderer. `VideoEditor/Media/TitleRenderer.swift`

## Captions and subtitles

- **Captions on a selection** — C, right-click ▸ Add Captions, or Edit Video ▸ Add Captions to Selection; Caption Whole Video for all; text always comes from the transcript [CAP-001, CAP-002, QUICK-004]. `VideoEditor/EditorSession+Captions.swift`, `EditorCore/Captions.swift`
- **English subtitles** — ⌥⌘C (selection) or Edit Video ▸ English Subtitles for Whole Video; Claude translates in the background, only changed sentences re-sent [CAP-005, CAP-007]. `VideoEditor/Media/Translator.swift`, `VideoEditor/EditorSession+Captions.swift`
- **Fix one subtitle by hand** — inspector ▸ Subtitle at the playhead (◀ ▶ through sentences), Save, or Translate Again for one sentence [CAP-005]. `VideoEditor/CaptionInspector.swift`
- **Caption styles** — as spoken / the user's languages / English; on video or file only; Clean white, Boxed, Bold pop, Subtitle, Shorts subtitle plus saved; static or word by word; size, words per caption, font (any installed, variable weights), colours, outline, shadow, box; Save Style…, Make Default [CAP-003, CAP-004]. `VideoEditor/CaptionInspector.swift`, `VideoEditor/EditorSession+Captions.swift`, `VideoEditor/StyleControls.swift`
- **Caption styles in the library** — Library ▸ Caption styles (built-in and saved, ★ = default): click one to restyle the selected captions, or to caption the selected words in it; right-click ▸ Make Default (or for subtitles), Delete Style; agents: add_captions `style`, update_item `caption_style` [LIB-009, CAP-004]. `VideoEditor/LibrarySidebar.swift`, `VideoEditor/EditorSession+LibraryStyles.swift`
- **Spoken-word highlight** — word-by-word captions can colour, box, underline and enlarge (15%) the spoken word. `VideoEditor/Media/CaptionRenderer.swift`, `VideoEditor/CaptionInspector.swift`
- **Captions box width** — drag the dashed box's side handles or Look ▸ Box width (15–100%), saved with the style. `VideoEditor/CaptionInspector.swift`, `VideoEditor/PreviewOverlays.swift`
- **Resize captions coverage** — drag a captions block's start or end; snaps to words. `VideoEditor/TimelineView.swift`
- **Voiceover captions** — with Words from: Voiceover, captions follow the voiceover's words (also in the .srt). `EditorCore/Captions.swift`, `EditorCore/TranscriptLayer.swift`
- **SRT files** — export can write `.srt` from the edited transcript (as spoken), plus `<name>.<code>.srt` in each ticked language (the user's own, English, Mandarin, Hindi, Spanish, French, or any other), translated by Claude alongside the export and kept in `cache/subtitles/`; agents: export_video `subtitle_languages` [CAP-006, CAP-007]. `EditorCore/Subtitles.swift`, `VideoEditor/Media/SubtitleTranslations.swift`, `VideoEditor/ExportPanel.swift`

## Effects (zoom, Ken Burns, blur, colour, green screen, transitions)

- **Zoom on words** — with words selected, Z (or the popup's Zoom) zooms in only while they play, easing in where they start; no scenes split; Z again takes it off; agents: zoom tool [QUICK-003]. `EditorCore/Operations.swift` (`setRangeZoom`), `VideoEditor/EditorSession+SelectionActions.swift`
- **Scene zoom (punch-in)** — Z (nothing selected) toggles zoom on the scene at the playhead (default 111%, eased 0.4 s; set in Settings); right-click a scene for 105/111/115/120%, Custom…, Punch In (No Ease), Remove Zoom; inspector for exact 101–200% and ease [QUICK-006]. `VideoEditor/EditorSession+Zoom.swift`, `VideoEditor/TimelineView+Menu.swift`, `VideoEditor/SceneInspector.swift`
- **Ken Burns** — scene inspector ▸ Animation: slow zoom in/out or pan left/right/up/down across the scene (105–160%) [FX-004]. `VideoEditor/SceneInspector.swift`, `VideoEditor/Media/SegmentInstruction.swift`, `VideoEditor/Media/VideoCompositor.swift`
- **Background blur** — scene inspector: Blur this scene's background with Strength, Blur All / Remove All for camera scenes; also on camera videos on layers (Same for all); live Vision `.balanced` until `.accurate` masks are prepared in `cache/masks/`; export waits for masks [FX-001]. `VideoEditor/Media/BackgroundBlur.swift`, `VideoEditor/Media/BlurMasks.swift`, `VideoEditor/EditorSession+BlurMasks.swift`
- **Colour** — scene inspector ▸ Colour: Neutralise (measures five frames: white balance 70% of the way to grey, exposure only when clearly too dark or bright), Temperature, Tint, Exposure, Contrast, Saturation sliders, Reset, Use for All Its Scenes (same recording); drawn by the compositor in preview and export; agents: set_scene colour fields [FX-002]. `EditorCore/Colour.swift`, `VideoEditor/ColourSection.swift`, `VideoEditor/EditorSession+Colour.swift`, `VideoEditor/Media/VideoCompositor.swift`
- **Green screen** — media with all four corners green get it removed automatically; inspector switch and strength [FX-003]. `VideoEditor/Media/LayerOverlays.swift`, `VideoEditor/MediaInspector.swift`
- **Transitions** — hourglass button between scenes: None, Crossfade or Cross zoom, 0.1–2 s (default 0.5 s), centred on the cut; sound still cuts straight [OVL-003, EDIT-007]. `VideoEditor/TimelineView+Transitions.swift`, `VideoEditor/Media/VideoCompositor.swift`

## Audio

- **Selection volume / mute** — select words or a timeline stretch, right-click ▸ Mute Selection (⇧⌘M) or Selection Volume 25–200%; no cut [AUD-001]. `VideoEditor/EditorSession+Volume.swift`
- **Speed and freeze frames** — selection right-click (transcript, timeline) or Edit Video ▸ Selection Speed 0.5–4× (pitch kept), Freeze Frame Here / at Playhead 1–5 s (silent hold); timeline bands "2×" / "Freeze 2.0 s"; agents: set_speed, freeze_frame. `EditorCore/Model.swift` (`Segment.speed`, `hold`, `rate`, `length`), `EditorCore/Operations.swift` (`setSpeed`, `insertFreeze`), `VideoEditor/EditorSession+Speed.swift`, `VideoEditor/Media/CompositionBuilder.swift`
- **Scene volume** — scene inspector Audio slider 0–200% and mute [AUD-001]. `VideoEditor/SceneInspector.swift`, `VideoEditor/EditorSession+Scenes.swift`
- **Layer item volume** — Volume slider and mute for sounds, music and videos on layers [AUD-001]. `VideoEditor/MediaInspector.swift`, `VideoEditor/EditorSession+Volume.swift`
- **Boost above 100%** — up to 200% via an audio tap with soft peak limiting; louder stretches tinted blue [AUD-001]. `VideoEditor/Media/GainTap.swift`
- **Fades and ducking** — fade in/out (inspector or corner handles, up to 10 s); Lower under speech turns music down while speaking (new music 30%) [AUD-007]. `EditorCore/AudioEnvelope.swift`, `VideoEditor/MediaInspector.swift`
- **Layer waveforms** — sound and music rows show each clip's waveform including fades and ducking. `VideoEditor/Media/Waveforms.swift`, `VideoEditor/TimelineView+Drawing.swift`
- **Trim layer audio/video** — drag either end; dragging the start cuts the file's beginning. `VideoEditor/TimelineView.swift`
- **Voice Clean-up** — scene (or voiceover) inspector ▸ Voice: removes noise and room echo with a strength; cleaned copy cached in `cache/voice`, export waits for it [AUD-002]. `VideoEditor/Media/VoiceProcessor.swift`, `VideoEditor/EditorSession+Voice.swift`
- **Even out loud and quiet words** — gentle voice compressor in the same Voice section [AUD-003]. `VideoEditor/Media/VoiceProcessor.swift`, `VideoEditor/EditorSession+Voice.swift`
- **Even Out All Scenes** — scene inspector or Edit Video ▸ Even Out Scene Loudness sets scene volumes to the median scene's loudness [AUD-005]. `EditorCore/SceneLevels.swift`, `VideoEditor/EditorSession+Loudness.swift`
- **Loudness meter** — toolbar meter shows integrated LUFS of the final mix; click for details [AUD-006]. `VideoEditor/EditorToolbar.swift` (`LoudnessMeter`), `VideoEditor/Media/LoudnessCheck.swift`, `EditorCore/Loudness.swift`
- **Make YouTube-ready** — on by default: export at −14 LUFS (target in Settings) with peaks under −1.5 dBFS by a look-ahead limiter [AUD-006]. `VideoEditor/EditorSession+Loudness.swift`, `VideoEditor/Media/Exporter.swift`

## Recording

- **Recorder panel** — Record ▾ ▸ Camera… / Screen & Camera… / Screen only… / Voice only…; pick camera (Continuity Camera, built-in, USB) and microphone, live preview, level meter [REC-001]. `VideoEditor/Capture/RecorderPanel.swift`, `VideoEditor/Capture/Recorder.swift`, `VideoEditor/Capture/CaptureDevices.swift`, `VideoEditor/Capture/CameraCapture.swift`
- **No lost pictures** — pictures wait while the writer is busy (instead of being dropped); after a take with holes in its picture a message says how much is missing and whether the disk or the camera was too slow; a project on a drive records onto the Mac and the take moves in when it stops [REC-009]. `VideoEditor/Capture/RecordingWriter.swift`, `VideoEditor/Capture/RecordingStaging.swift`
- **Record controls** — ⌘⇧R record/stop with 3-2-1 countdown, Pause/Resume with no gap [REC-008]. `VideoEditor/Capture/RecorderPanel.swift`, `EditorCore/Recording.swift`
- **Into the scene or as a layer** — chosen before recording (remembered), with sound keep/recording/both; switch later with Make It a Layer / Put It into the Scene [REC-003, REC-004, REC-005]. `EditorCore/Recording.swift`, `VideoEditor/SceneInspector.swift`
- **Auto-add and transcribe** — Stop saves "Take N.mov" (HEVC up to 4K, AAC) in `recordings/`, places it in one undo step and transcribes it [REC-002, REC-007]. `VideoEditor/Capture/RecordingWriter.swift`, `VideoEditor/Capture/Recorder.swift`
- **Crash-safe recording** — written in 2 s fragments, recovered on open; low-disk warning and auto-stop [REC-009]. `VideoEditor/Capture/RecordingWriter.swift`, `VideoEditor/EditorSession.swift`
- **Framing outline** — dashed head-and-shoulders guide over the camera preview, toggle remembered, never recorded. `VideoEditor/Capture/FramingGuide.swift`
- **Screen recording** — a display, an app or a single window at native Retina resolution with pointer, excluding Sharpee's windows; odd-shaped windows fitted whole [REC-001, REC-007]. `VideoEditor/Capture/ScreenCapture.swift`
- **Camera layouts** — Library ▸ Layouts: Screen + bubble (default), Screen + circle, Large bubble, Bubble top right / bottom left, Camera only, Screen only (picture hidden, sound plays) plus saved ones; click to use on the selected camera or the bubble at the playhead, ★ Use for New Recordings; inspector ▸ Layout (shape Rounded/Circle/Square, corner, Save Layout to Library…); drawn by the compositor (`PictureShape`: crop to a box, rounded mask); agents: update_item `layout` [REC-006]. `EditorCore/CameraLayout.swift`, `VideoEditor/CameraLayouts.swift`, `VideoEditor/Media/LayerOverlays.swift`
- **Phone & Camera** — a plugged-in iPhone's screen and sound (CoreMediaIO `kCMIOHardwarePropertyAllowScreenCaptureDevices`, a muxed capture device) plus camera and mic, as "Take N phone/camera.mov"; the phone in the middle over the video's background, the camera in the "Phone + circle" layout (circle, green ring, right); words from the camera's mic; the phone heard on the Mac while recording (AVCaptureAudioPreviewOutput); a Phone sound meter and level in the recorder (the phone scene's volume, 50% to start), and the phone scene's inspector says Phone sound [REC-012]. `VideoEditor/Capture/Recorder.swift`, `VideoEditor/Capture/CaptureDevices.swift`, `VideoEditor/Capture/CameraCapture.swift`, `EditorCore/Recording.swift`
- **Background behind a narrow picture** — per video: Paper (generated once per frame size), Blurred picture, Black, Colour; scene inspector ▸ Background (for a phone or narrow window scene); agents: set_background [REC-012]. `EditorCore/SceneBackground.swift`, `VideoEditor/Media/SceneBackdrop.swift`, `VideoEditor/BackgroundSection.swift`
- **Rings on bubbles** — `PictureShape.ring` (colour, width), drawn inside the shape's edge; inspector ▸ Layout ▸ Ring; kept in saved layouts [REC-012]. `EditorCore/CameraLayout.swift`, `VideoEditor/Media/LayerOverlays.swift`
- **Screen & Camera as separate tracks** — two files with a shared start; screen in the scene, camera bubble (the default layout) bottom-right, both locked to the take ("Part of Take N", Unlock from Take) [REC-006]. `EditorCore/TakeCompanions.swift`, `VideoEditor/Capture/Recorder.swift`
- **Record computer sound** — recorder switch: system audio to "Take N computer sound.m4a" on a "Computer sound" layer, locked to the take. `VideoEditor/Capture/ComputerSoundCapture.swift`
- **Hide editor while recording** — on by default, with a floating time/Pause/Stop control; ⌘⇧R works system-wide while the recorder is open [REC-008]. `VideoEditor/Capture/FloatingRecordControl.swift`
- **Camera cards copied in** — a file on a removable drive or a camera's DCIM folder is copied into `media/` when added (import, drop, add_media; progress in Jobs); sources already used off a card are copied in when the project opens or a drive mounts (`setSourceLocation`); missing-file message ▸ **Locate…** (same length required) [PROJ-005]. `VideoEditor/Media/CardMedia.swift`
- **Teleprompter** — recorder ▸ Teleprompter (⌘⇧T): the project's script (`script.txt` in the package) in a floating window near the camera, never captured (`sharingType = .none`); follows the voice (SFSpeechRecognizer, on-device where possible, matched by `ScriptFollower`) or scrolls steadily (wpm); ↑/↓ by sentence, click a sentence, text size, mirror; agents: get_script, set_script [REC-011]. `EditorCore/PrompterScript.swift`, `VideoEditor/Capture/Teleprompter.swift`, `VideoEditor/Capture/TeleprompterWindow.swift`
- **Record Screen over This** — transcript right-click or Record ▾ ▸ Screen over This…: plays from the selection while recording the screen, auto-stops at its end; result is a speech-locked screen layer (Unlock from Speech) [REC-010]. `VideoEditor/Capture/Recorder.swift`, `VideoEditor/TranscriptTextView+Interaction.swift`
- **Commentary (camera as a layer)** — Camera ▸ As a layer plays the video from the playhead with the take, shown in the recorder with the camera as a bubble; silent unless Hear the video; stops at the video's end. Rebuilds wait while a take plays along (`PlaybackEngine.holdsRebuilds`) [REC-013]. `VideoEditor/Capture/Recorder.swift`, `VideoEditor/Capture/RecorderPanel.swift`
- **Voiceover (Voice only)** — mic records while the video plays from the playhead; goes on a "Voiceover" layer; video's sound kept, lowered to 30% or muted for that stretch. `VideoEditor/Capture/Recorder.swift`, `EditorCore/Recording.swift`
- **Edit a voiceover or a take on a layer on its own** — clicking a layer item selects it and puts the playhead there, so click, S, click, S, Delete takes a bit out; right-click ▸ Split Here (or Split at Playhead); delete/move/trim parts without touching scenes. `EditorCore/ItemSplit.swift`, `VideoEditor/TimelineView.swift`, `VideoEditor/TimelineView+Clipboard.swift`
- **Clap sync check per camera** — Check with a clap measures the camera's picture delay and applies it to new recordings; Picture delay slider sets it by hand. `EditorCore/SyncCheck.swift`, `VideoEditor/Capture/RecorderPanel.swift`
- **Fix sync after recording** — inspector ▸ Sound and picture ▸ Picture late by (slider, ±10 ms, Use measured delay, Reset), per recording, non-destructive. `VideoEditor/SyncSection.swift`, `VideoEditor/EditorSession+Scenes.swift`
- **Repair drifted take companions** — opening an older project re-locks camera/computer sound to their take (one undo step). `EditorCore/TakeCompanions.swift`

## Shorts

- **New Short from Selection** — select words or a stretch, project name ▸ New Short from Selection: a 1080×1920 video of that edited stretch with its overlays [SHORT-001, SHORT-005]. `EditorCore/Shorts.swift`, `VideoEditor/EditorSession+Videos.swift`, `VideoEditor/EditorToolbar.swift`
- **New Short with AI** — project name ▸ New Short with AI…: describe it and pick a length; Claude picks sentences with a hook and builds it, one undo step [SHORT-002]. `VideoEditor/AgentAPI/Assistant.swift`, `VideoEditor/EditorSession+Videos.swift`
- **Shorts REST endpoint** — `POST /api/shorts {"brief", "max_seconds"}` returns the Short's name, length and reasoning [SHORT-003]. `VideoEditor/AgentAPI/AgentServer.swift`
- **Landscape / Short switch** — 16:9 / 9:16 button under the preview (one undo); upright first footage makes a new project a Short. `VideoEditor/PreviewColumn.swift`, `VideoEditor/EditorSession+Faces.swift`
- **Face-following crop** — Vision face detection 4×/s per recording in the background, smoothed and cached; centre crop until ready [SHORT-004]. `VideoEditor/Media/FaceFinder.swift`, `EditorCore/FaceTrack.swift`, `VideoEditor/EditorSession+Faces.swift`
- **Manual framing** — drag the picture sideways in the preview or scene inspector ▸ Framing slider; Follow Face resets; follow can be off for a whole Short [SHORT-004]. `VideoEditor/SceneInspector.swift`, `VideoEditor/EditorSession+Faces.swift`
- **Fast-paced Shorts** — new Shorts auto-tighten pauses (silent to 0.1 s, other gaps over 0.3 s); not when speech is a voiceover; Settings ▸ General ▸ Shorts. `VideoEditor/EditorSession+Videos.swift`, `EditorCore/Pauses.swift`
- **Vertical layout and styles** — titles near the top, captions two-thirds down; Shorts default caption styles Bold pop and Shorts subtitle. `VideoEditor/EditorSession+Captions.swift`, `VideoEditor/EditorSession+Titles.swift`
- **Safe-zone Guides** — Guides button under a Short's preview shades YouTube's covered areas; preview only. `VideoEditor/PreviewColumn.swift`
- **End Card combo** — library combo "End Card" (red scene + two titles, 5 s), appended to every AI-made Short; insert with ; or the library. `EditorCore/EndCard.swift`, `VideoEditor/Media/EndCardRenderer.swift`

## Search (images, B-roll, music and sounds)

- **Image search** — right-click scene row ▸ Insert Image… or ⇧⌘I: Openverse grid (20 results, no key), commercial-use licences only; picked image downloads to `media/` and sits small and centred until the sentence ends (2–15 s) [OVL-007–012]. `VideoEditor/Media/ImageSearch.swift`, `VideoEditor/ImageSearchSheet.swift`, `VideoEditor/EditorSession+ImageSearch.swift`
- **B-roll search** — right-click ▸ Insert B-roll… or ⇧⌘B: Pixabay stock video (hover to preview), downloaded at ≥1080p onto a Video overlays layer, full frame, muted, until the sentence ends; needs a Pixabay key [LIB-002, LIB-005]. `VideoEditor/Media/BrollSearch.swift`, `VideoEditor/BrollSearchSheet.swift`, `VideoEditor/EditorSession+Broll.swift`
- **Music and sound-effect search** — right-click ▸ Insert Music… / Insert Sound Effect… or Edit Video menu: Openverse (Jamendo, Freesound), CC0/PD/CC BY only, ▶ preview, Add; music on a Music layer with ducking, effects on Sounds. `VideoEditor/Media/AudioSearch.swift`, `VideoEditor/AudioSearchSheet.swift`, `VideoEditor/EditorSession+AudioSearch.swift`

## Credits and chapters

- **Credits list** — searched images, B-roll, music and sounds keep title, author, licence and page; Edit Video ▸ Copy Credits or Transcript ▸ Copy ▸ Copy Credits; selected image's inspector has a Credit section with Copy All Credits [TXT-008, OVL-009]. `EditorCore/Credits.swift`, `VideoEditor/EditorSession+ImageSearch.swift`
- **YouTube chapters** — Copy ▸ Copy YouTube Chapters builds `0:00 Intro / …` from titles ("Use as chapter" in the title inspector), checking YouTube's rules; Copy Chapters and Credits copies both [TXT-004]. `EditorCore/Chapters.swift`, `VideoEditor/TranscriptPane.swift`

## Export

- **Export** — File ▸ Export… (⌘E) or the Export button: 1080p H.264 or HEVC at the first recording's frame rate, from the originals through the preview's compositor, in the background with Cancel; titles, captions, layer media included [EXP-001, EXP-003]. `VideoEditor/ExportPanel.swift`, `VideoEditor/Media/Exporter.swift`, `VideoEditor/Media/ExportJob.swift`
- **Vertical export** — Shorts export at 1080×1920 as "<project> - <Short name>.mp4" [EXP-002]. `VideoEditor/Media/Exporter.swift`
- **Export blockers** — export waits for blur masks and Voice Clean-up copies; opening another project mid-export is refused. `VideoEditor/Media/ExportJob.swift`, `VideoEditor/EditorSession.swift`

## AI assistant and agent API

- **Command bar (Ask Claude)** — ⌘K or "Ask AI or run a command": Claude (Opus 5.5, or Sonnet/Haiku from Settings; own API key) carries out an instruction with the agent tools; shows steps, answer, cost and Undo; one undo step [QUICK-008, FLOW-003, partial]. `VideoEditor/CommandBar.swift`, `VideoEditor/AgentAPI/Assistant.swift`
- **Agent API (MCP + REST)** — local server at `127.0.0.1:47800` (`/mcp`, `/api`), bearer token; Settings ▸ AI ▸ Agent API: Copy Command, on/off, port, new token [AI-002, AI-003, AI-007, AI-008]. `VideoEditor/AgentAPI/AgentServer.swift`, `VideoEditor/AgentAPI/LocalServer.swift`
- **Agent tools** — get_overview, get_transcript, create_short, insert_clips, copy_items, duplicate_video, switch_video, list_projects, open_project, export_video, get_export, list_skills, read_skill, list_library, save_to_library, add_media, add_title, update_item, delete_items, cut, insert_combo, shorten_pauses, set_scene, zoom, add_captions, seek, list_markers, add_marker, complete_marker, make_animation, change_animation, plan_animations, set_animation_style, undo. `VideoEditor/AgentAPI/AgentTools.swift`; guide in `docs/agent-api.md`
- **Agent runs as one undo step** — an agent's consecutive calls within 2 minutes are one undo step, labelled with its name (`X-Agent-Name`) in History; toolbar shows the last agent [AI-009]. `VideoEditor/AgentAPI/AgentServer.swift`, `EditorCore/Editor.swift`
- **AI animations** — select words ▸ Animate (or `make_animation`): describe it, pick a placement (Over, Full screen, Full screen + headshot, Side by side with the speaker left or right, Stacked in Shorts; the speaker glides into place), a style, optional Pixabay stock pictures and 3 versions; the AI writes an HTML/CSS/SVG page, rendered offscreen in WebKit at 30 fps into a transparent HEVC .mov on an Animations layer, anchored to the words (≤20 s); a job while it's made; page checks and one automatic retry; cost estimate in the sheet. Inspector: Change it…, Regenerate, Version, Placement, Style (one undo step each); a new Short's animations are refitted to it; `change_animation` for agents [AI-014, AI-015, AI-017]. `EditorCore/Animation.swift`, `VideoEditor/EditorSession+Animations.swift`, `VideoEditor/Animations/`
- **Animation plan** — Insert ▸ Plan Animations… (or `plan_animations`): guidance, the AI reads the transcript and markers to do and suggests rows (time anchored to words, placement, request, stock); edit, untick, remove, click to go there; the plan's cost and the animations' estimate; Make runs three at a time, each its own undo step, a marker's row marks it done [AI-018]. `EditorCore/AnimationPlan.swift`, `VideoEditor/EditorSession+AnimationPlan.swift`, `VideoEditor/Animations/AnimationPlanSheet.swift`
- **Project animation style and style from a picture** — a project's own style (`Project.animationStyle`, `setAnimationStyle`; Plan Animations, the Animate sheet, `set_animation_style`); the style editor's From a Picture… / Paste Picture / drop: the AI suggests colours, an installed font, background, motion, notes [AI-019]. `EditorCore/AnimationPlan.swift` (`StyleFromPicture`), `VideoEditor/Animations/StylePictureReader.swift`, `VideoEditor/Animations/AnimationStylesSettings.swift`
- **API keys** — Anthropic, OpenAI, Pixabay and Coverr keys kept in the login Keychain; Settings ▸ API Keys. `VideoEditor/APIKeysSettings.swift`, `VideoEditor/Media/Keychain.swift`

## Markers

- **Add marker** — M (or Edit Video ▸ Add Marker) pauses and asks for a note (typed or dictated); flags on the ruler and a sidebar Markers list [FLOW-002]. `EditorCore/Marker.swift`, `VideoEditor/EditorSession+Markers.swift`, `VideoEditor/MarkerViews.swift`
- **Run Markers** — sidebar or Edit Video menu: Claude carries out every to-do marker in one run, one undo step; markers turn done (green) or failed (orange); Clear Done [FLOW-002]. `VideoEditor/EditorSession+Markers.swift`
- **Markers for agents** — list_markers, add_marker, complete_marker [AI-012, partial]. `VideoEditor/AgentAPI/AgentTools.swift`

## Combos

- **Save as Combo** — ⌘⇧S, Edit Video menu, right-click or inspector: saves selected items (and scenes) under a name for every project, in Library ▸ Combos [FLOW-001]. `EditorCore/Combo.swift`, `VideoEditor/ComboStore.swift`
- **Insert combo** — ; palette (search, recent first), ⌃1…⌃9, Edit Video ▸ Insert Combo, or double-click in the library; fitted to selected words [FLOW-001]. `VideoEditor/ComboViews.swift`, `VideoEditor/ComboStore.swift`
- **Manage and update combos** — library right-click: Rename, Duplicate, Replace with Selected Items, Move to Top, Delete; title inspector ▸ Edit combo ▸ Update Combo from These Parts. `VideoEditor/LibrarySidebar.swift`, `VideoEditor/ComboStore.swift`

## Editing skills

- **Editing skills** — Markdown instructions (name, use when, body) in `~/Library/Application Support/VideoEditor/Skills`; Settings ▸ AI: New Skill, Edit, delete, Show in Finder, Reload; starter "Shorts editing" skill [AI-001, partial]. `EditorCore/Skill.swift`, `VideoEditor/AgentAPI/SkillStore.swift`, `VideoEditor/SkillsSettings.swift`
- **Update Skill from My Changes** — project name menu: the AI's version of a copy rebuilt from the audit log, your changes since listed, Claude rewrites the skill (shown, editable, then saved) [AI-006]. `EditorCore/SkillFeedback.swift`, `VideoEditor/AgentAPI/SkillUpdater.swift`, `VideoEditor/SkillFeedbackSheet.swift`
- **Skills for the AI** — the command bar and agents see the skill list and read one with read_skill; New Short with AI reads a Shorts skill first. `VideoEditor/AgentAPI/Assistant.swift`, `VideoEditor/AgentAPI/AgentTools.swift`

## Settings

- **General tab** — media library folder, languages you speak, vocabulary, default zoom, export loudness target, Shorts pacing. `VideoEditor/SettingsView.swift`, `VideoEditor/VocabularyEditor.swift`, `VideoEditor/EditorSession+Videos.swift` (`ShortsPacingSettings`)
- **AI tab** — editing skills, animation styles (colours, font, background, motion, notes; one default) and the agent API [AI-016]. `VideoEditor/SkillsSettings.swift`, `VideoEditor/Animations/AnimationStylesSettings.swift`, `VideoEditor/AgentAPI/AgentServer.swift` (`AgentAPISettings`)
- **API Keys tab** — the AI provider (Anthropic or OpenAI) with its key and model (Claude Opus 5.5/5.6, Sonnet 5.5/5.6, Haiku 5.5, or an OpenAI chat model listed from the key's account) and a separate Animation model; Pixabay and Coverr keys: saved status (last four chars), paste, Remove, link to get one. `VideoEditor/APIKeysSettings.swift`
- **App defaults** — settings stored via `UserDefaults.app` (a separate emptied domain under tests). `VideoEditor/AppDefaults.swift`

## Testing and debug launch switches

- **Launch options (DEBUG only)** — pass with `open -n <app> --args …`, e.g. `-windowSize`, `-appearance`, `-projectsFolder`, `-newProjectFrom`, `-openProject`, `-seekTo`, `-autoplay`, `-testCut`, `-exportTo`, `-exportCodec`, `-testAnimate "…" -testAnimateAt a-b [-testAnimatePlacement] [-testAnimateMake YES]`, plus many `-test…` switches for each feature. `VideoEditor/Testing/LaunchOptions.swift`
- **Fake services for tests** — `-AssistantURL`, `-PixabayURL` point the assistant (and animations) and B-roll search at fakes; `-noKeychain YES` keeps tests off the real Keychain; `-testRecordFake` uses a test pattern instead of a camera. `VideoEditor/AgentAPI/Assistant.swift`, `VideoEditor/Media/BrollSearch.swift`, `VideoEditor/Media/Keychain.swift`, `VideoEditor/Capture/TestPatternSource.swift`
- **Animation settings for tests** — `-AnimationStylesFolder` (styles folder), `-AnimationModel` (model id), `-PixabayImagesURL` (a stand-in for Pixabay's picture search). `VideoEditor/Animations/AnimationStyleStore.swift`, `VideoEditor/AgentAPI/Assistant.swift`
- **Composition validation** — `-testValidateTo file.txt` writes AVFoundation's composition problems. `VideoEditor/Media/CompositionCheck.swift`
- **Test suites** — `Packages/EditorCore` (`swift test`) and `VideoEditorTests` (xcodebuild); see README ▸ Build and run.

## Not built yet / removed

- **Proxies** — no 1080p proxies: 4K plays directly in the preview. The design's "HQ" toolbar toggle (preview from originals instead of proxies) was removed on 2026-12-07 as it had nothing to switch.
- **Mixed transcript sources** — the transcript shows one source at a time: the scenes or one voiceover layer.
- **End card settings removed** — Settings ▸ General ▸ End card and Add End Card are gone; use the End Card combo.
- **Pexels B-roll replaced** — B-roll search uses Pixabay because Pexels paused new API keys.

## Keyboard shortcuts

Single-key shortcuts (Space, J, K, L, S, C, T, M, Z, ;) work only when the transcript or timeline has focus, never while typing (`VideoEditor/EditorSession+Shortcuts.swift`, `VideoEditor/TranscriptTextView+Interaction.swift`, `VideoEditor/TimelineView.swift`). Menu shortcuts are in `VideoEditor/VideoEditorApp.swift`.

| Shortcut | Action |
|---|---|
| Space | Play / pause |
| J / K / L | Back 5 s / pause / forward 5 s |
| S | Split at playhead (scenes, or selected items) |
| C | Captions on the selected words |
| T | Add title (selection or playhead) |
| M | Add marker at playhead |
| Z | Zoom the selected words, or toggle zoom on the scene at the playhead |
| ; | Combo palette |
| ⌃1 … ⌃9 | Insert combo 1–9 |
| Delete / Backspace | Cut selected words, range, scene or items |
| Return / double-click | Correct the selected word (transcript) |
| Escape | Clear selection |
| ⌥← / ⌥→ | Previous / next cut or gap (timeline) |
| ← → ↑ ↓ (⇧ for 10×) | Nudge selected picture; in a Short, ← → slide a selected scene's crop |
| ⌘] / ⌘[ | Move layer forward / back |
| ⇧⌘] / ⇧⌘[ | Bring layer to front / send to back |
| ⌘C / ⌘X / ⌘V | Copy / cut / paste items (⌘V also pastes an image or Finder files) |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ⌘K | Command bar (Ask Claude) |
| ⌘N | New Project… |
| ⌥⌘N | New Project from Video… |
| ⌘I | Add Video… |
| ⇧⌘O | Open Project… |
| ⇧⌘H | Projects (Home) |
| ⌘E | Export… |
| ⇧⌘F | Find & replace in transcript |
| ⇧⌘I | Insert Image… (image search) |
| ⇧⌘B | Insert B-roll… |
| ⌥⌘C | Add English subtitles to selection |
| ⇧⌘M | Mute selection |
| ⇧⌘S | Save selection as combo |
| ⇧⌘R | Record / stop (recorder open; system-wide while recording the screen) |
| ⌃⌘S | Toggle library sidebar |
| ⌥⌘I | Toggle inspector |
| ⌃\` | Toggle transcript / timeline focus |
| ⌘, | Settings |
