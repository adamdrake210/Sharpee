# Video Editor: Main Window Design Handoff

**For:** Claude Code, building the native macOS app (SwiftUI, with AppKit for the transcript and timeline)
**From:** Claude Design, working with Adam · 2026-11-26
**Status:** the main window layout is **approved** (side-by-side variant). The other screens are not designed yet; see §10.

Read this together with `DESIGN_BRIEF.md` (the product brief). **Where they disagree, this doc wins for the main window. The brief wins everywhere else.**

## Files in this package

| File | What it is |
|---|---|
| `HANDOFF.md` | This spec. |
| `tokens.json` | Colours (light/dark), type sizes, radii and layout measurements. |
| `mockups/editor-laptop-light.png` / `-dark.png` | 1512×982 window, rendered at 2× (3024×1964). |
| `mockups/editor-external-light.png` / `-dark.png` | 2560×1440 window, 1×. |
| `mockups/*.html` | The same four screens as static HTML. Open them in a browser to inspect exact sizes, colours and spacing. They're reference only: **don't port the HTML**. Build native views. |

Every mockup shows the same moment: mid-edit at 02:14.08 of an 18:42 video, with the title "Ř — the hardest sound in Czech" selected.

---

## 1. Window layout (approved: transcript beside preview)

```
┌──────────────────────────────────────────────────────────────────────────────┐
│ Toolbar (52)                                                                 │
├──────────┬──────────────────────────┬─────────────────────────┬──────────────┤
│ Library  │ Preview column           │ Transcript              │ Inspector    │
│ sidebar  │  video frame (16:9)      │  (full height of the    │ (full height │
│ (full    │  transport (40)          │   middle area, scrolls) │  of middle)  │
│ height   │                          │                         │              │
│ of       │                          │                         │              │
│ middle)  │                          │                         │              │
├──────────┴──────────────────────────┴─────────────────────────┴──────────────┤
│ Timeline (full window width)                                                 │
└──────────────────────────────────────────────────────────────────────────────┘
```

- **Library** (left) and **Inspector** (right) span from the toolbar down to the timeline. Each collapses with a toolbar button (⌃⌘S / ⌥⌘I, the usual macOS sidebar shortcuts).
- **Middle area:** the preview column on the left and the transcript on the right. The divider between them is draggable. Above the default widths, extra width goes to the transcript.
- **Timeline** spans the full window width at the bottom. The divider above it is draggable.
- The transcript and timeline stay adjacent, and their selections are always in sync.

| | Laptop 1512×982 | External 2560×1440 |
|---|---|---|
| Library width | 248 | 300 |
| Inspector width | 288 | 340 |
| Preview column width | 540 | 1190 |
| Video frame | 512×288 | 1140×641 |
| Transcript column | ≈ 436 (the remainder) | ≈ 730 (the remainder) |
| Timeline height | 262 | 334 |

These are defaults: make every split resizable and remember the sizes per window.

**Responsive rule:** if the transcript column is narrower than about 560 px, show each paragraph's timecode and language tag on a small line **above** the paragraph (the laptop mockups). Wider than that, they go in a **left gutter** 110 px wide (the external mockups).

## 2. Toolbar (unified title bar, 52 pt tall)

From left to right:
1. Traffic lights.
2. **Library toggle** (`sidebar.left`).
3. **Project / video switcher:** the project name ("Why Czech is hard") in semibold 13 pt, with "Long-form · 18:42 ▾" under it in 11 pt secondary. In V2 this menu holds the Shorts (brief §6).
4. *(flexible space)*
5. **Record ▾:** a bordered button with a red dot (#FF3B30). The menu offers Camera / Screen & Camera / Screen only.
6. **Command field:** looks like a search field (300 / 440 wide), with an accent sparkle icon, the placeholder "Ask AI or run a command…" and a `⌘K` key hint on the right. Clicking it opens the command bar over the preview (not designed yet).
7. *(flexible space)*
8. **Jobs:** a progress ring plus "2 jobs". Opens a popover listing each background job and its progress.
9. **Agent:** a green dot plus the agent name ("Claude Code"). Shown only while an MCP agent is connected; the dot pulses while it's editing.
10. **History** (`clock.arrow.circlepath`): a popover listing undo and AI runs, each with "Revert to before this run".
11. **HQ:** a small bordered toggle (⌘⇧H) that previews from the 4K originals.
12. **Loudness meter:** a 64×6 bar filled to the current level, a tick at the −14 LUFS target, and the value in monospaced 11 pt ("−15.1 LUFS").
13. **Export:** a filled accent button with `square.and.arrow.up`.
14. **Inspector toggle** (`sidebar.right`).

## 3. The panes

### 3.1 Library (source-list sidebar)
- A search field at the top (fill `fieldFill`, radius 7, 28 tall).
- Group "**This project**":
  - **Media** (expanded): rows 44 tall with a 48×27 thumbnail, the file name (12.5 pt) and a status line (11 pt secondary): "4K · preview ready", "4K · preview 62%" (with a 46×3 progress bar), "Screen · speech-locked".
  - **Takes** with a count.
- Group "**Library · all projects**":
  - **Combos** (expanded): rows 26 tall showing the name and the hotkey (⌃1…⌃9) right-aligned. The combo that made the current selection is highlighted (`fieldFill`).
  - Then Caption & title styles, Text animations, Layouts, and Sounds & music, each with a count.
- Rows are 28 tall with a disclosure chevron, an accent icon, a label and a count. Use `NSOutlineView` source-list style or a SwiftUI `List(.sidebar)`.
- Drag an item onto the transcript or timeline to insert it. Double-click inserts it at the playhead.

### 3.2 Preview column
- Background `viewerBackground`. The 16:9 frame is centred vertically, with the transport directly below it.
- **Overlays are editable on the frame.** A selected overlay has a 1.5 pt accent outline offset 5 pt, plus eight 7×7 white square handles with accent borders.
- **Attachment tag:** a small tag above the selected overlay, filled in the overlay's layer colour, with a link icon and `on "ř." · 02:13.4`.
- **Snap guide:** a 1 pt dashed line in `snapGuide`, with a small filled label ("Title-safe") at its top. Show it only while dragging, or while the selection sits on a guide.
- **Draft-blur chip:** top-right, white text on 58% black, radius 10: "Blur · draft quality" with a half-filled circle. Shown while blur preparation isn't finished.
- **Transport bar** (40 tall), in three columns:
  - left: the timecode in mono 12 pt (`02:14.08 / 18:42.10`, total in secondary);
  - centre: back (J), play (Space) and forward (L);
  - right: "1080p · 30 fps" and a "Fit ▾" zoom menu.

### 3.3 Transcript (custom AppKit view: this is the core of the product)
- **Header** (36 tall): "Transcript" in semibold. When there's room it adds "2,814 words · EN + CS detected" in secondary text. Right side: **Pauses…** (the silence tool), **Find** (⇧⌘F) and **Copy script**.
- **Body:** paragraphs at 16 pt (18 pt on large displays), line height 1.8, 12–18 pt between paragraphs. It reads as **one continuous script across recordings.**
- **Paragraph meta:** the timecode (mono 11, secondary) and a **language tag** (`EN` / `CS`: 10 pt semibold, 1 pt `separator` border, radius 4). Clicking the tag overrides the detected language.
- **Inline language switch:** where detection changes mid-paragraph, a smaller tag (9.5 pt) sits inline before the new stretch.
- **Current word** (follows the playhead): `accentFill` background, radius 3, and a 2 pt accent underline drawn inside the bottom of the box.
- **Gap pill:** `· 1.2s ·` in mono 11, `separatorSubtle` fill, radius 10, 19 tall. Click to select, Delete to remove, type or drag to change the length.
- **Cut marker** (removed words): an inline bar 3×15 in `cutMarker`, radius 2, 5 pt margin on each side. Hovering shows the removed words and their duration; clicking restores them. Deleted words **disappear** from the text; they are never shown struck through.
- **Anchor display** for the selected layer item:
  - a 16×16 chip filled in the layer colour with the type letter ("T") just before the first anchored word;
  - a 2 pt underline in the layer colour under the whole anchored range.
  - Show this only for the **selected** item, to keep the text calm.
- **Recording divider:** hairlines either side of a film icon and "Recording 2 · street-interviews.mov" (11 pt secondary).
- **Transcribing state:** a recording that's still transcribing shows the divider, then a progress ring with "Transcribing… 40% · you can already play and cut the video", then three placeholder lines (10 tall, radius 5, at 92%, 78% and 54% width).
- **Editing model** (from brief §2): there's one mode. Enter or double-click edits a word's text inline. Delete or Backspace on a selection cuts the video. A text edit must never cut the video.

### 3.4 Inspector (title selected)
- **Header:** a 28×28 tile in the layer colour with "T", the title "Title", the subtitle "Layer 4 · 02:13.4 – 02:16.6", and a ⋯ menu.
- Sections, each with an 11 pt semibold secondary header and a 1 pt `separatorSubtle` rule between sections:
  1. **Text:** a multi-line field.
  2. **Style:**
     - a popup with a swatch ("Bold lower · yellow");
     - a 3-up grid of 38-tall style thumbnails, with a 2 pt accent ring on the current one.
  3. **Timing:**
     - "Attached to" shows a link icon and `"ř." · 02:13.4`, plus a **Show** link that scrolls the transcript there;
     - a **Move with speech** switch (on);
     - Duration, as a field "3.2 s" with the hint "to end of 'has it.'";
     - **In** and **Out** animation popups (Pop / Fade).
  4. **Position:** a 3×3 preset grid (bottom-left active), plus X / Y / Scale fields in percent of the output frame.
  5. **Combo & layer:**
     - "From 'Title + quiet boom'" with an **Edit combo** link;
     - **Forward ⌘]** and **Backward ⌘[** buttons.
- **Footer** (pinned to the bottom): **Save style…** and **Save as combo**.

The inspector shows only what the selected item needs. The other inspector variants (caption, image, screen layer, segment with blur and colour, layout) follow the same section pattern but aren't designed yet.

### 3.5 Timeline (custom AppKit view)
- **Header** (32 tall):
  - "Timeline", then Split (S), a Snapping toggle (on: `accentFill` with an accent icon), and a cut/gap counter ("4 cuts · 2 gaps": clicking it jumps to the next one, as do ⌥← / ⌥→);
  - on the right: the visible range in mono ("02:00 – 02:40") and a zoom slider with zoom-out and zoom-in icons. Pinch and ⌘-scroll also zoom.
- **Row headers:** 128 / 168 wide, on `sidebarBackground`. Each has an 8×8 colour square, a name and the layer number on the right.
- **Rows top to bottom = front to back:**

| Row | Content in the mockup | Height (laptop / external) |
|---|---|---|
| 5 · Captions | caption blocks (teal) | 24 / 30 |
| 4 · Title | **selected** title block | 24 / 30 |
| 3 · Screen | speech-locked screen recording (link icon) | 24 / 30 |
| 2 · Image | image block | 24 / 30 |
| 1 · Scene (spine) | recordings: label strip, filmstrip, waveform | 64 / 96 |
| A1 · Sounds | "quiet boom" | 22 / 28 |
| A2 · Music | "rock intro" with a fade-out line | 22 / 28 |

- **Layer clip:** radius 4, inset 3 pt top and bottom, 1 pt border in the layer colour, fill in the layer's fill colour, 11 pt label.
- **Selected clip:** solid layer colour, `onSolid` text, a 2 pt accent selection ring, and 3 pt trim grips on both edges.
- **Spine clip:** radius 5, `clipBackground` with a 1 pt `clipBorder`. Inside it:
  - a label strip (file name in semibold, "Recording N" in secondary);
  - a thumbnail filmstrip;
  - a waveform (`waveform` colour, 1 pt bars).
  - Recordings sit end to end with a 1–2 pt gap at the join.
- **Gap region:** 135° hatching (`gapHatch`, 2 pt on, 4 pt off) with 1 pt edges, over the spine.
- **Cut marker:** a 2 pt vertical line in `cutMarker` through the spine, with an 8×8 tab at the top (rounded at the bottom).
- **Zoom marker:** a 12–14 tall bar at the top of the spine, `zoomMarkerFill` with a `zoomMarker` border, labelled "Z 111%".
- **Anchor line:** when a layer item is selected, a 1.5 pt dashed line in the layer colour runs from its start down to the spine, ending in a 7 pt dot. Items in the same combo (here the boom) get a 1 pt accent ring.
- **Playhead:** a 1.5 pt accent line across every row, with an 11×12 accent handle in the ruler.
- **Ruler:** a tick every 5 s in this zoom, labelled in mono 10 pt.

## 4. Native mapping

Prefer system semantics where they match:

| Token | Native equivalent |
|---|---|
| `contentBackground` | `NSColor.textBackgroundColor` |
| `windowBackground` | `windowBackgroundColor` |
| `separator` | `separatorColor` |
| `label` / `secondaryLabel` | `labelColor` / `secondaryLabelColor` |
| `accent` | `controlAccentColor`. Note that the light mockups use a slightly darker accent, #0A66D9, so accent-coloured text passes 4.5:1. Keep that for text drawn in the accent colour. |

Use `tokens.json` for everything custom: layer colours, cut, zoom, gap, waveform, guides.

Fonts are the system fonts: SF Pro for text, SF Mono via `.monospaced` for timecodes. Icons are SF Symbols:

| UI | Symbol |
|---|---|
| Sidebars | `sidebar.left`, `sidebar.right` |
| Command bar | `sparkles` |
| History | `clock.arrow.circlepath` |
| Export | `square.and.arrow.up` |
| Split | `scissors` |
| Snapping | `magnet` (macOS 13+) or a custom symbol |
| Anchored | `link` |
| Combos | `square.3.layers.3d` |
| Media | `folder` |
| Recording divider | `film` |
| Pauses tool | `pause` |
| Find | `magnifyingglass` |
| Copy script | `doc.on.doc` |
| Transport | `backward.fill`, `play.fill`, `forward.fill` |

## 5. Component list (names to use in code)

| Component | Kind | Notes |
|---|---|---|
| `EditorWindow` | SwiftUI `NavigationSplitView` or `NSSplitViewController` | Library · (Preview \| Transcript) · Inspector, over the timeline. |
| `EditorToolbar` | `NSToolbar` / SwiftUI `.toolbar` | Items as in §2. |
| `ProjectSwitcherButton` | SwiftUI menu | Room for Shorts in V2. |
| `CommandField` | toolbar item → opens `CommandBar` | ⌘K |
| `JobsIndicator` + `JobsPopover` | SwiftUI | Progress ring with a count. |
| `AgentIndicator` | SwiftUI | Hidden when no agent is connected. |
| `HistoryPopover` | SwiftUI | Undo and AI runs, with revert. |
| `LoudnessMeter` | SwiftUI `Canvas` | Live level with a target tick. |
| `LibrarySidebar`, `LibrarySectionRow`, `MediaItemRow`, `ComboRow` | SwiftUI `List(.sidebar)` | |
| `PreviewCanvas` | Metal / AVPlayerLayer host + SwiftUI overlay layer | |
| `OverlaySelectionBox`, `ResizeHandle`, `SnapGuide`, `AnchorTag`, `DraftBlurChip` | SwiftUI over the preview | |
| `TransportBar` | SwiftUI | |
| `TranscriptView` | **AppKit, custom** (TextKit 2 or custom layout) | Must stay smooth on 3,000+ word scripts. |
| `TranscriptParagraphMeta` | part of the above | Timecode and `LanguageTag`; above or in the gutter by width. |
| `TranscriptWord` | glyph run with states | normal, current, selected, editing, anchored |
| `GapPill` | inline attachment | |
| `CutMarker` | inline attachment | Hover shows a restore popover. |
| `AnchorChip` | inline attachment | |
| `RecordingDivider` | full-width separator | |
| `TranscribingPlaceholder` | placeholder block | |
| `InspectorPanel`, `InspectorSection`, `TitleInspector` | SwiftUI `Form` | Grouped, compact controls. |
| `StylePicker`, `PositionPresetGrid` | SwiftUI | |
| `TimelineView` | **AppKit, custom** (`CALayer`-backed) | |
| `TimelineHeaderBar`, `TimelineRuler`, `LayerRowHeader`, `LayerRow` | parts of the above | |
| `LayerClip`, `SpineClip`, `Filmstrip`, `Waveform` | parts of the above | |
| `GapRegion`, `CutMarkerLine`, `ZoomMarker`, `AnchorLine`, `Playhead` | parts of the above | |

## 6. Selection and sync rules (shown in the mockups)

1. **One playhead, three views:** the current word, the timeline playhead and the preview frame always agree. Clicking any one moves the other two.
2. **Selecting words** highlights the same span on the timeline, and the reverse.
3. **Selecting a layer item** (on the preview, the timeline or in the transcript) shows the same three things everywhere:
   - the anchor chip and underline in the transcript;
   - the selection box and attachment tag on the preview;
   - the selected clip, the anchor line and the combo siblings on the timeline.

   The inspector then switches to that item.
4. **Anchored items follow speech:** cutting words before an anchor moves the item with them. "Move with speech" off pins it to absolute time.

## 7. Decisions confirmed with Adam (brief §12)

| Topic | Decision |
|---|---|
| Layout | Transcript **beside** the preview (this doc). |
| Focus between transcript and timeline | **⌃\`** toggles keyboard focus. Double-clicking a pane header maximises that pane, and doing it again restores the layout. The focused pane gets a subtle accent focus ring on its header. |
| Layers containing speech | Their words appear in the main transcript, marked with a small layer tag. With "replace" audio, the words they replace in the scene are **dimmed**, not removed. |
| Language marking | The tag next to each paragraph, plus an inline tag where the language switches. Click either to override. Captions follow the detected language. |
| AI runs history | The **History** toolbar popover. AI and agent runs are labelled with their name and cost, and each has "Revert to before this run". |
| Agent indicator | Toolbar, next to Jobs: a green dot and the agent's name, hidden when none is connected. |
| Cut marker | An orange inline bar. Hover shows the removed words and duration with **Restore**; clicking restores. The timeline shows a matching orange line with a tab. Undo is still the main way back. |

## 8. Keyboard (starting set; all remappable)

| Action | Shortcut |
|---|---|
| Play or pause | Space |
| Back / pause / forward | J / K / L |
| Split | S |
| Cut the selected words | Delete or Backspace |
| Correct a word | Enter or double-click |
| Zoom | Z |
| Caption | C |
| Animate text | A |
| Command bar | ⌘K |
| Combo palette | ; |
| Insert combo | ⌃1…⌃9 |
| Find & replace | ⇧⌘F |
| Save as combo | ⌘⇧S |
| Layer forward or backward | ⌘] / ⌘[ |
| Layer to front or back | ⌘⇧] / ⌘⇧[ |
| Previous or next cut, gap or marker | ⌥← / ⌥→ |
| Toggle focus between transcript and timeline | ⌃\` |
| HQ preview | ⌘⇧H |
| Record, or record screen over the selection | ⌘⇧R |
| Pause recording | ⌘⇧P |

## 9. Acceptance checks for the main window

- [ ] Matches the four mockups in light and dark at both sizes. The appearance follows the system setting.
- [ ] Every split is resizable and persisted, and both sidebars collapse.
- [ ] The paragraph meta switches between above and gutter at about 560 px of transcript width.
- [ ] Moving the playhead updates the current word, the timeline and the preview within one frame. No spinners for edits.
- [ ] Selecting the title anywhere produces the full linked selection state described in §6.3.
- [ ] Gap pills, cut markers, language tags, recording dividers and the transcribing placeholder render as specified.
- [ ] Text in the accent colour and all secondary text pass 4.5:1 contrast in both modes.
- [ ] VoiceOver labels exist on every icon-only button (the mockup HTML has them as `aria-label`).

## 10. Not designed yet (use the brief; ask Adam before inventing anything big)

Brief deliverables 2–8:
- the interactive transcript prototype (selection across recordings, the selection popup, inline correction, restoring cuts);
- the command bar and its AI progress, result, error and cost states;
- the recording flows;
- the start window, import and jobs, library section detail, the other inspector variants, export, settings, and offline/relink;
- empty, loading and error states;
- the V2 placement sketches.

Build the window shell and these views first. Treat the unfinished flows as placeholders that use the components above.
