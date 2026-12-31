# Sharpee: guide for AI agents

This is for an AI agent (Claude Code, another AI agent, a script) that wants to read or edit videos in
Sharpee, a video editor. It covers how to connect, how the editor thinks about a video, what
the tools do, and what they can't do yet.

The editor is a native macOS app for talking-head videos, edited by transcript. A
**project** holds a long-form YouTube video and its Shorts. They are edited by cutting words
in a transcript and by putting titles, images, sounds and captions on layers over the
footage. The app has a small local server for agents.

> The tool reference at the end is generated from the app (`GET /api`), so it matches what the
> app offers. If something here disagrees with `GET /api` or MCP `tools/list`, trust the app.

---

## 1. Before you start

- **The app must be running.** Agents work on the project and video open in the window,
  which the user sees change as you work. There's no headless mode. `list_projects` lists every
  project and `open_project` opens one (see *Project links* below).
- **The agent API must be on:** Settings (⌘,) ▸ Agent API ▸ "Let AI agents edit the open
  project". It's on by default.
- **Only programs on this Mac can connect.** The server listens on `127.0.0.1` only.

| | |
|---|---|
| MCP endpoint | `http://127.0.0.1:47800/mcp` (streamable HTTP; plain JSON responses, no SSE stream) |
| REST base | `http://127.0.0.1:47800/api` |
| Port | 47800 by default (Settings ▸ Agent API can change it) |
| Auth | `Authorization: Bearer <token>` on every request (or `X-Token: <token>`) |

### The token

The token is a random secret. It's shown in Settings ▸ Agent API (**Copy Command**). An agent
on this Mac can also read it:

```sh
defaults read io.github.adamdrake210.Sharpee AgentToken
```

**New Token** in Settings replaces it, and agents using the old one get `401` until they
read it again. Requests from a web page (with an `Origin` header that isn't localhost) are
refused.

### Project links

The user can give you a link to a project: File ▸ **Copy Project Link** (or Home ▸ right-click a
project ▸ **Copy Link**). It looks like

```
sharpee://open?project=2CCF1119-…&path=/Users/…/My%20First%20Video.vedproj&video=My%20First%20Video
```

It's not a web address: pass it to `open_project` (`{"project": "<the link>"}`), which opens
that project (and video) in the window. The link still works after the project is renamed or
moved, as long as the app can find it (projects folder or recently opened). `open_project` also
takes a project's name or path, and `get_overview.link` / `list_projects` give links too.
Links from before the app was called Sharpee start with `videoeditor://` and work the same.

---

## 2. Connecting

### MCP (preferred if your agent speaks MCP)

Any MCP client that supports the **streamable HTTP** transport with a custom header:

```sh
# Claude Code
claude mcp add --transport http sharpee http://127.0.0.1:47800/mcp \
  --header "Authorization: Bearer <token>"
```

Generic config shape (for clients configured with JSON):

```json
{
  "mcpServers": {
    "sharpee": {
      "type": "http",
      "url": "http://127.0.0.1:47800/mcp",
      "headers": { "Authorization": "Bearer <token>" }
    }
  }
}
```

The server implements `initialize`, `ping`, `tools/list` and `tools/call` (protocol versions
2025-06-18, 2025-03-26 and 2024-11-05). The `initialize` reply includes **instructions**:
how to start, plus a list of the user's **editing skills** (see §4). Read them. The
`clientInfo.name` you send in `initialize` (e.g. `my-agent` → "My Agent") is the name your edits
get in the editor's History.

### REST (any HTTP client, curl)

The same tools, as plain HTTP. Set `X-Agent-Name` to name yourself in History.

```sh
TOKEN=$(defaults read io.github.adamdrake210.Sharpee AgentToken)
H=(-H "Authorization: Bearer $TOKEN" -H "X-Agent-Name: My Agent")

curl -s "${H[@]}" http://127.0.0.1:47800/api                      # list every tool + JSON schema
curl -s "${H[@]}" http://127.0.0.1:47800/api/overview              # = get_overview
curl -s "${H[@]}" "http://127.0.0.1:47800/api/transcript?from=0&to=30"   # = get_transcript
curl -s "${H[@]}" http://127.0.0.1:47800/api/library               # = list_library

# Any tool: POST /api/tools/<name> with the arguments as a JSON object
curl -s "${H[@]}" -H "Content-Type: application/json" \
  -d '{"text": "Why this matters", "start": 12.5, "end": 16}' \
  http://127.0.0.1:47800/api/tools/add_title
```

Replies are `{"ok": true, "result": …}`. On failure they're `{"ok": false, "error": "…"}` with
status 400 (your mistake, e.g. an unknown id; the message says what to do) or 500.

There's also one higher-level call, which hands a whole job to the app's own assistant:

```sh
# The app's built-in Claude makes a Short from a brief and waits (up to 5 min).
curl -s "${H[@]}" -H "Content-Type: application/json" \
  -d '{"brief": "the healthcare story, start with the strongest line", "max_seconds": 45}' \
  http://127.0.0.1:47800/api/shorts
# → {"ok": true, "short": "Short 3", "duration": 41.2, "reply": "…what it picked and why…"}
```

`/api/shorts` uses the app's own AI provider and key (Claude or OpenAI, as chosen in Settings), not your model. Use the tools (e.g.
`create_short`) to do the work yourself.

---

## 3. How the editor sees a video

- **Times are seconds on the edited timeline:** what's left after cuts, as the timeline ruler
  shows it. After a cut, later times change, so call `get_overview` / `get_transcript`
  again rather than reusing old times.
- **Videos.** A project has a long-form video (`kind: long-form`, 1920×1080) and any number
  of Shorts (`kind: short`, 1080×1920). Tools act on the **open** video; `switch_video`
  opens another (by name). `get_overview.videos` lists them.
- **Scenes.** The footage itself, in play order: stretches of recordings between
  splits. Cutting removes footage; `set_scene` changes a scene's zoom or volume.
- **Words.** `get_transcript` lists the spoken words, one per line: `number start text`.
  Numbers are positions in play order (0 is the first word), and they change after cuts.
  Tools that take `from_word` / `to_word` use these numbers.
- **Layers and items.** Everything over the footage sits on layers: titles, images, videos,
  sounds, music, captions. Each item has an `id` (a UUID from `get_overview`) and start/end
  times. Items are attached to the words spoken where they start, so they move with the
  speech when earlier parts are cut.
- **Voiceovers.** If `get_overview.speech_from_voiceover` is true, the words heard come from a
  recorded voiceover on a sound layer, and the footage's own sound is muted. `get_transcript`
  then lists the **voiceover's** words as heard (number, start, end, text), and word numbers
  in `create_short` / `insert_clips` mean those words. To take words out of the voiceover, use
  `cut` with `voiceover: true` (it leaves a silence; the picture stays). Don't cut footage
  or shorten its pauses there: it would push the voiceover out of sync (`shorten_pauses`
  refuses, and `cut` by word numbers without `voiceover: true` is refused).
  `words_from: "footage"` lists the footage's own muted words if you need them.
- **Selection and playhead.** `get_overview` reports where the user's playhead is and what they
  have selected. When they say "here" or "this", that's what they mean.
- **Markers.** The user can drop markers with instructions while watching ("title: Why this
  hard + boom", "rock intro here"). `get_overview.markers_to_do` counts the open ones;
  `list_markers` gives each with the words heard around it. Do them, then report back on each
  with `complete_marker` (done + what you did, or failed + why).
- **Library.** Media usable in any project (logos, music, sound effects, intro clips),
  **combos** (saved groups, e.g. "End Card": a red end screen with the channel name;
  "Title + boom"), **title styles**, **caption styles** and **text animations** (how a title
  comes in and goes out, e.g. "Pop": pop in, fade out). `list_library` lists them; `add_media`,
  `insert_combo`, `add_title` (`style`, `animation`), `add_captions` (`style`) and `update_item`
  (`animation`, `caption_style`) use them by name. `save_to_library` turns a stretch of the open
  video into a library clip (e.g. an intro to reuse). **Layouts** say how a camera on a layer
  shows over a screen recording (bubble, circle, full frame, hidden): `update_item` `layout`.

### Undo and History

Every edit goes through the same operations as the user's own, appears in History under your
name, and can be undone. Your calls in a row (within about 2 minutes, with nothing else in
between) are **one undo step**, so the user can take back your whole run with one ⌘Z. `undo`
reverts your last run if nothing else has changed since.

---

## 4. The user's editing skills: read them first

The user writes **skills**: Markdown notes on how they want particular kinds of edit done (e.g.
"Shorts editing: use when making or editing a YouTube Short"). They're listed in the MCP
`initialize` instructions, and by `list_skills`. **Before an edit a skill covers, call
`read_skill` and follow it.** Their words win over general advice.

---

## 5. Recipes

**Start from a link or a name.** `open_project` with the link (or name) the user gave you, then
`get_overview`. If they name no project, check `get_overview.project` is the one they mean, or
`list_projects`.

**Look first.** `get_overview` → `get_transcript` (or a stretch of it) → `list_library` if
you need media, combos or styles → `list_skills` / `read_skill`.

**Animations through a whole video.** Call `plan_animations` with what the user asked for
("mostly full screen, about 8"); the plan opens for them to check and make. Don't make many
with `make_animation` one after another: each takes about a minute, and the user can't see
the plan first. If they want another look for this project, `set_animation_style` first.

**Make a Short from the long-form.** Read the long-form's transcript (`get_transcript`,
`video: "<long-form name>"` if a Short is open). Pick whole sentences, and optionally a strong
line from later as a hook. Then call `create_short` with `stretches` as word numbers in play
order. The new Short opens, with an end card if the "End Card" combo exists. Then add titles
and captions, and check `get_overview`.

**Edit an existing Short.** `switch_video` to it → `get_overview` / `get_transcript` → `cut`
(word numbers or times), `add_title`, `add_captions`, `insert_combo`, `update_item`,
`set_scene`.

**Try a different edit without touching the user's.** `duplicate_video` (optionally with a
name), then edit the copy, which it opens.

**A title with a sound.** `list_library` → `insert_combo` with the combo name and `from` /
`to` around the sentence (it stretches over it). Or `add_title` with `text`, `start`, `end`,
`style`.

**A logo for the whole video.** `add_media` with `file: "logo512"`, `whole_video: true`,
`position: "bottom_right"`, `scale: 0.15`.

**Captions.** `add_captions` with `from` / `to` (seconds) or `whole_video: true`. Add
`translate_to` with a two-letter language code, e.g. `"es"` for Spanish subtitles of English speech or `"fr"` for French ones (translated in the background by the app).

**End card.** Put it at the very end: `insert_combo` with `name: "End Card"` and `at` equal to
the video's `duration`.

**Finish: export it.** `export_video` (optionally `video`, `file`, `format`, and
`subtitle_languages: ["es"]` for a Spanish `.es.srt`), then
`get_export` with `wait: 30` until `state` is `finished` (or `failed`, with why). A 1-minute
Short takes about 10–20 s. Without `file` it goes to `~/Movies/<project> - <Short>.mp4`. Tell
the user the path.

**Edit a whole video with a template.** The user's skills can describe a whole edit (e.g.
"Talking-head monologue": a "Coming up" hook, their intro combo, captions on the punchy lines, a
few B-roll cut-aways). `duplicate_video` first, then `read_skill` and do its steps on the copy.
In Sharpee it's the project menu ▸ **Edit Whole Video with AI**.

**Do the user's markers.** `list_markers` → do each `todo` one at its `time` (use `heard_there` for
"here" / "this sentence") → `complete_marker` for every one.

**Tighten a long-form's pauses.** `shorten_pauses` (e.g. `longer_than: 0.6, to: 0.3`). Not on
voiceover videos.

---

## 6. Limits (what agents can't do yet)

- **One project at a time.** Tools work on the open project; `open_project` switches to
  another (the user sees it switch). It's refused while the open project is exporting or
  otherwise busy with its files. No tool makes, renames or deletes projects.
- **Export settings.** `export_video` always makes 1080p from the original files, with the
  app's loudness setting ("YouTube-ready" in File ▸ Export). It never overwrites a file, and one
  export runs at a time.
- **You can't see the picture.** There's no frame grab. You work from the transcript, the
  layers and the item positions (`x`, `y`, `scale` as fractions of the frame).
- **Voiceover pauses.** On a voiceover video you can cut words out of the voiceover, but
  there's no tool yet that closes the gaps it leaves (or tightens the voiceover's pauses).
- **No History or audit log** reading yet, and no deleting videos.
- **One thing at a time.** Calls run one after another on the app's main thread. Don't send
  several edits in parallel.
- **The app's settings** (API keys, export settings, styles) can't be changed through the API.

---

## 7. Tool reference

Generated from the app's `GET /api`. Times are seconds on the edited timeline; word
numbers come from `get_transcript`; item ids from `get_overview`.

| Look | Videos and Shorts | Edit the footage | Layers and items | Markers | Other |
|---|---|---|---|---|---|
| get_overview, get_transcript, list_library, list_skills, read_skill, list_projects | open_project, create_short, duplicate_video, switch_video, insert_clips | cut, shorten_pauses, set_scene, set_background, zoom, set_speed, freeze_frame | add_title, add_media, add_captions, insert_combo, copy_items, update_item, delete_items | list_markers, add_marker, complete_marker | export_video, get_export, save_to_library, get_script, set_script, seek, undo |

### `get_overview`

The open project: video length, canvas, playhead, what the user has selected, the scenes, and every layer with its items (id, kind, label, start/end in seconds, position). AI animations have `type: "animation"` and `animation` (`request`, `placement`, `style`, and `versions` / `version` when several were made); `animation_style` is the style this project's animations use and `animation_styles` lists the user's styles. Call this first.

No arguments.

### `get_transcript`

The words of the edited video in play order, one per line: number, start time in seconds, text. Pauses are gaps between times. Optionally only a stretch of time, or another video of the project (by name). On a video whose speech is a voiceover (get_overview: speech_from_voiceover), these are the voiceover's words, as heard, with start and end times; their numbers are for cut with voiceover: true. words_from: "footage" lists the footage's own (muted) words instead.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `from` | number |  | Start of the stretch, seconds (default 0) |
| `to` | number |  | End of the stretch, seconds (default the end) |
| `video` | string |  | A video of the project by name (default: the open one) |
| `words_from` | string |  | Whose words (default: the voiceover's if the video has one, else the footage's): `voiceover` or `footage` |

### `create_short`

Makes a vertical Short (1080×1920) in the same project from stretches of the long-form video, played in the order given (e.g. a hook first). Give whole sentences as word numbers from get_transcript of the long-form (from_word…to_word, inclusive), or times in seconds. Cuts, zooms, titles and captions inside the stretches come along; the crop follows the speaker's face. Pauses are tightened unless the speech is a voiceover. The new Short is opened. To copy a whole video as it is (e.g. to compare edits), use duplicate_video instead.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `from_video` | string |  | Make it from this video instead of the long-form |
| `name` | string |  | Name of the Short (default "Short N") |
| `stretches` | array of {from, from_word, to, to_word} | yes | In play order |

### `insert_clips`

Copies stretches of this video's footage (picture and sound) and puts the copies in again at a point, one after another, each as its own scene: e.g. a "coming up" teaser of three short moments at the start (at: 0). Give stretches as word numbers from get_transcript (from_word…to_word, inclusive, whole sentences sound best) or times in seconds. The originals stay where they are and keep their words; everything after the insert point moves later. Returns where each copy now plays, e.g. to put a title over them.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `at` | number |  | Where the copies go, seconds (default 0, the start) |
| `stretches` | array of {from, from_word, to, to_word} | yes | In play order |

### `copy_items`

Copies items on layers (titles, images, sounds… by id from get_overview) to another time, keeping the timing between them, as copy and paste does.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `at` | number | yes | Where the first copied item starts, seconds |
| `ids` | array of string | yes | Item ids |

### `duplicate_video`

Makes an exact copy of a video of this project (default: the open one), with all its scenes, cuts, titles, captions, voiceovers and sounds, and opens the copy, e.g. to try a different edit and compare with the original. Nothing is tightened or changed. One undo step.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `name` | string |  | Name of the copy (default "<name> copy") |
| `video` | string |  | The video to copy, by name (default: the open one) |

### `switch_video`

Opens another video of the project (the long-form or a Short, by name) so the other tools work on it.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `name` | string | yes | Video name |

### `export_video`

Starts exporting a video of the open project to a movie file (1080p, from the original files, with everything on its layers, as File ▸ Export does), plus a .srt subtitles file next to it. Returns at once with the file's path; the export runs in the background (roughly a fifth of the video's length or less), so follow it with get_export. The user can keep editing meanwhile; the export uses the edit as it was when it started. Never overwrites a file.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `video` | string |  | The video to export, by name (default: the open one; it's opened) |
| `file` | string |  | Where to save it: a path ending in .mp4 or .mov (default: ~/Movies/<project> - <video>.mp4, numbered if taken) |
| `format` | string |  | h264 plays everywhere (default); hevc makes smaller files: `h264` or `hevc` |
| `subtitles` | boolean |  | Also write a .srt from the transcript (default true) |
| `subtitle_languages` | array |  | Also write translated subtitles, one <name>.<code>.srt per language, as two-letter ISO 639-1 codes (e.g. ["es"] for Spanish, ["cs"] for Czech), translated by Claude while the video exports. Default: the languages the video has translated captions in. Codes: `cs`, `en`, `zh`, `hi`, `es`, `fr` |

### `get_export`

How the open project's export is going: running (with progress 0–1), finished (the file and its size), or failed (why). With wait, waits up to that many seconds (at most 50) for it to finish before answering.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `wait` | number |  | Seconds to wait for the export to finish (default 0, at most 50) |

### `list_projects`

Every project in Sharpee, the user's video editor (the projects folder and recently opened ones): name, link, whether it's the open one, and its videos (the long-form and its Shorts) with their lengths. Use open_project to work on one.

No arguments.

### `open_project`

Opens a project in the editor so the other tools work on it (the user sees it open). Give a project link (sharpee://open?..., from File ▸ Copy Project Link or list_projects), a project name, or the path of a .vedproj. A link to a particular video opens that video. Refused while the open project is busy with its files (e.g. exporting).

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `project` | string | yes | A project link, name or path |
| `video` | string |  | A video of that project to open, by name (default: the link's video, or the last one) |

### `list_skills`

The user's editing skills: written instructions for kinds of edit (e.g. "Shorts editing"), each with when to use it.

No arguments.

### `read_skill`

Reads one of the user's editing skills in full. Read the matching skill before that kind of edit and follow it.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `name` | string | yes | Skill name |

### `list_library`

The user's media library (videos, images, sounds and music usable in any project), saved combos (named groups of items, e.g. a title with a sound), title styles, caption styles, text animations (how titles come in and go out) and camera layouts (how a camera on a layer shows over a screen recording).

No arguments.

### `add_media`

Puts an image, video or sound from the library (by name, e.g. "logo512") or a file path onto a layer over the video. Images and videos can be placed in a named spot (e.g. bottom_right for a logo) with a size. Use whole_video for something that stays for the whole video, like a logo or watermark.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `end` | number |  | When it ends, seconds (default: 5 s for an image, the file's length otherwise) |
| `file` | string | yes | Library file name (with or without extension) or a full file path |
| `position` | string (`top_left`, `top`, `top_right`, `left`, `center`, `right`, `bottom_left`, `bottom`, `bottom_right`, `full_screen`) |  | Where an image or video goes (default: centred, or full screen for a video) |
| `scale` | number |  | Width as a fraction of the frame's width, e.g. 0.15 for a small logo (default 0.15 with a corner position, 0.4 otherwise) |
| `start` | number |  | When it appears, seconds (default the playhead) |
| `volume` | number |  | Sound level 0–2 (1 = 100%) for a video or sound |
| `whole_video` | boolean |  | From the start to the end of the video (ignores start/end) |

### `add_broll`

Finds a free stock video clip (Pixabay and Coverr, no credit needed) showing what you describe and puts it over the video as a cut-away from start to end: it fills the frame with its own sound off, so the speech carries on underneath. Use it over a sentence about something viewers could see (a place, an object, people doing something). Describe the shot in 2–5 plain English words (e.g. "snowy village street", "people chatting in a cafe"). The app looks at stills of the candidates, picks the one that fits what's said there and returns why; if none fits it refuses, and you can try other words or skip that cut-away.

Returns `id`, `start`, `end`, `clip` (its title or tags), `source` (Pixabay / Coverr), `clip_seconds` and `why` (the reason it was chosen). Choosing costs about a cent of Claude time (the app's Anthropic key); without that key the most relevant long-enough clip is used, unseen.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `end` | number | yes | When it ends, seconds (keep cut-aways short: 3–6 s) |
| `query` | string | yes | What the shot should show, 2–5 English words |
| `start` | number | yes | When it starts, seconds |

### `make_animation`

Makes a short animation (a drawing, diagram, chart, map, list…) over the video from start to end (at most 20 s), in the user's animation style, and puts it on the Animations layer. Another AI writes it as an animated page and the app turns it into a clip, which takes about a minute and costs roughly $0.15–0.45 (the app's AI key and its Animation model). Describe exactly what it should show (the content, labels, numbers, what appears when). `over` draws on a transparent background with the speaker still in view; `full screen` fills the frame on its own background (the speaker is heard, not seen); `headshot` is full screen with the speaker in a circle in the bottom-right corner; `speaker left` / `speaker right` puts the speaker in that half and the animation in the other (landscape videos only); in a Short, `speaker top` / `speaker bottom` stacks them. `versions: 3` makes three different takes to choose from (three times the cost); `stock` fetches Pixabay photos for it to use. Animations in a new Short (create_short) are refitted to it in the background. Use it when the user asks for an animation; don't add them unasked.

Returns `id`, `label`, `start`, `end`, `cost_usd` and `versions`. Refused without a request, with times outside the video, for less than 1 s, or for an unknown placement or style.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `end` | number | yes | When it ends, seconds (at most 20 s after start) |
| `placement` | string | no | `over` (default), `full screen`, `headshot`, `speaker left`, `speaker right`, `speaker top` or `speaker bottom` |
| `request` | string | yes | What the animation shows, in detail |
| `start` | number | yes | When it starts, seconds |
| `stock` | string | no | Words for Pixabay stock photos to use in it (e.g. "Prague castle"); leave out for drawings, charts and text |
| `style` | string | no | An animation style's name (default: the user's default style) |
| `versions` | integer | no | 1 (default) to 3 different versions to choose from |

### `plan_animations`

Plans animations for the whole video: another AI reads the transcript and the user's markers still to do and suggests where animations go, how each is placed and what it shows. The plan opens in the user's Plan Animations window to check, change and make (three at a time); nothing is made yet, so tell the user to look at it. Use it when the user asks for animations through the video or a plan of them, rather than calling `make_animation` many times. Asking costs a few cents (the main model).

Returns `shown_to_user`, `cost_usd`, `style` and `animations` (each `start`, `end`, `placement`, `request`, and `stock` / `from_marker` when set). Refused when there's no transcript, or when the plan comes back empty.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `guidance` | string | no | What the user wants, in their words (e.g. "mostly full screen, about 8, a map whenever a place comes up") |

### `set_animation_style`

Sets the animation style this project's animations use (`get_overview` lists them as `animation_styles`; `animation_style` is the one in use). An empty style goes back to the user's default. One undo step.

Returns `animation_style` and `project_style` ("" for the default). Refused for a style that doesn't exist (the message lists them).

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `style` | string | yes | A style's name, or "" for the default |

### `change_animation`

Changes an AI animation (an item whose overview entry has `animation`): describe the change ("thicker lines", "add a label for 2024") and the AI edits its page; or give a new placement or style to make it again for that. Costs about the same as making one. One undo step.

Returns `id` and `cost_usd`; with `version`, `id`, `version` and `label` (switching is free). Refused for an unknown id, an item that isn't an AI animation, a version it doesn't have, or when nothing to change is given.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `change` | string | no | What to change (leave out to only change placement or style) |
| `id` | string | yes | The animation item's id |
| `placement` | string | no | A new placement (as for `make_animation`) |
| `style` | string | no | A new style's name |
| `version` | integer | no | Show another of the versions made (1–3; get_overview's `animation` lists `versions` and the `version` showing) |

### `add_title`

Adds a title (text over the video, a lower third by default) for a stretch of time. Titles also become YouTube chapters.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `animation` | string (`Pop`, `Fade`, `Slide up`, `Drop down`, `Slide from left`, `Slide from right`, `Zoom`, `Blur`, `Typewriter`, `None`, or a saved one) |  | How the title comes in and goes out (default: the user's last used) |
| `end` | number |  | Seconds (default start + 4) |
| `start` | number |  | Seconds (default the playhead) |
| `style` | string (`Bold lower · yellow`, `Clean lower · white`, `Wide bar`) |  | Title style (default: the user's default style; saved styles are their own). "Bold lower · yellow" puts the first letter (or the text before " — ") in a yellow tile, good for "3 — the hardest part"; for plain text like "Coming up..." use "Clean lower · white" or "Wide bar". |
| `text` | string | yes | The title's text (\n for a new line) |

### `update_item`

Changes an item on a layer (from get_overview): its time, place, size, text, volume or stacking. Only the given fields change. stack moves the item's whole layer: a layer further forward is drawn over the ones behind it (get_overview lists the front layer first), so to put an image behind the captions, send the image's layer back.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `animation` | string (`Pop`, `Fade`, `Slide up`, `Drop down`, `Slide from left`, `Slide from right`, `Zoom`, `Blur`, `Typewriter`, `None`, or a saved one) |  | A title's text animation (how it comes in and goes out) |
| `caption_style` | string |  | A captions item's style, by name (see list_library) |
| `end` | number |  | New end, seconds |
| `id` | string | yes | Item id |
| `layout` | string (`Screen + bubble`, `Screen + circle`, `Large bubble`, `Bubble top right`, `Bubble bottom left`, `Camera only`, `Screen only`, or a saved one) |  | A camera video's layout: a bubble in a corner (rounded or circle), full frame, or hidden with its sound still playing (Screen only) |
| `position` | string (`top_left`, `top`, `top_right`, `left`, `center`, `right`, `bottom_left`, `bottom`, `bottom_right`, `full_screen`) |  | Move an image or video to this spot |
| `scale` | number |  | Width as a fraction of the frame's width |
| `stack` | string (`forward`, `back`, `to_front`, `to_back`) |  | Move the item's layer one step forward or back, or to the front or back |
| `start` | number |  | New start, seconds |
| `text` | string |  | New text of a title |
| `volume` | number |  | Sound level 0–2 |
| `x` | number |  | Left edge, fraction of the frame's width (0–1) |
| `y` | number |  | Top edge, fraction of the frame's height (0–1) |

### `delete_items`

Removes items from the layers (ids from get_overview).

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `ids` | array of string | yes | Item ids |

### `cut`

Cuts part of the video out (picture and sound), either a stretch of time or a run of words (numbers from get_transcript, inclusive). Everything after moves up. With voiceover: true it cuts only the voiceover there instead (words from get_transcript of a voiceover video, or times), leaving a silence; the picture and everything else stay where they are.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `from` | number |  | Start, seconds |
| `from_word` | integer |  | First word to cut |
| `to` | number |  | End, seconds |
| `to_word` | integer |  | Last word to cut |
| `voiceover` | boolean |  | Cut the voiceover only (default false) |

### `insert_combo`

Inserts a saved combo (by name, see list_library) at a time, or fitted to a stretch (titles stretch over it, sounds keep their length).

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `at` | number |  | Seconds (default the playhead) |
| `from` | number |  | Fit to a stretch: start, seconds |
| `name` | string | yes | Combo name |
| `to` | number |  | Fit to a stretch: end, seconds |

### `shorten_pauses`

Shortens every pause between words in the open video that's longer than longer_than seconds to `to` seconds (0 removes them). With include_sounds, every gap between words is cut down, breaths and "ehm"s included: e.g. longer_than 0.12, to 0.08, include_sounds true for a fast-paced Short (new Shorts are already tightened to about 0.1 s, unless their speech is a voiceover). Refused when the speech comes from a voiceover (get_overview: speech_from_voiceover), since cutting the footage's pauses would push the voiceover out of sync. One undo step.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `include_sounds` | boolean |  | Also cut gaps that have a breath or noise in them (default false: only silent pauses) |
| `longer_than` | number | yes | Pauses longer than this, seconds |
| `to` | number | yes | …become this long, seconds |

### `set_scene`

Changes the scene (a stretch between splits, see get_overview) playing at a time: zoom (e.g. 1.11 for 111%, 1 for none), the recording's volume (0–2) and its colour. neutralise_colour measures the scene's frames and sets a neutral white balance and exposure (the usual first step for colour); the colour fields then fine-tune it (each 0 = as recorded). colour_for_recording gives every scene of the same recording this scene's colour.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `at` | number | yes | A time inside the scene, seconds |
| `colour_for_recording` | boolean |  | Copy this scene's colour to every scene of its recording |
| `contrast` | number |  | Less (−1) or more (1) contrast |
| `exposure` | number |  | Darker or brighter in stops, −2…2 |
| `neutralise_colour` | boolean |  | Balance the colour and brightness automatically |
| `reset_colour` | boolean |  | Back to the colours as recorded |
| `saturation` | number |  | Less (−1, black and white) or more (1) colour |
| `temperature` | number |  | Cooler (−1) to warmer (1) |
| `tint` | number |  | Greener (−1) to more magenta (1) |
| `volume` | number |  | Sound level 0–2 (1 = 100%) |
| `zoom` | number |  | Zoom amount, 1–2 (1 = none) |

### `set_background`

What fills the sides of the frame around a picture shown whole in the middle: a phone's screen (Phone & Camera takes) or a narrow window recording. One setting for the whole open video: paper (a light paper texture), blurred (the picture itself, blurred), black, or a colour as #RRGGBB.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `background` | string | yes | paper, blurred, black, or #RRGGBB |

### `zoom`

Zooms in only while a stretch plays, e.g. one sentence for emphasis: a run of words (numbers from get_transcript, inclusive) or a stretch of time. It eases in where the stretch starts and cuts back at its end; no scenes are split. amount 1 takes the zoom off that stretch. To zoom a whole scene, use set_scene.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `amount` | number |  | Zoom amount, 1–2 (default the user's usual zoom, e.g. 1.11; 1 = none) |
| `from` | number |  | Start, seconds |
| `from_word` | integer |  | First word |
| `to` | number |  | End, seconds |
| `to_word` | integer |  | Last word |

### `set_speed`

Plays a stretch faster or slower: a run of words (numbers from get_transcript, inclusive) or a stretch of time. speed 2 = twice as fast (e.g. a long screen recording or a dull bit), 0.5 = slow motion, 1 = back to normal. The voice keeps its pitch. The stretch gets shorter or longer and everything after it moves; words, captions and word-anchored items follow.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `from` | number |  | Start, seconds |
| `from_word` | integer |  | First word |
| `speed` | number | yes | 0.25–4 (1 = normal) |
| `to` | number |  | End, seconds |
| `to_word` | integer |  | Last word |

Returns `from`, `speed`, the new `duration` and `change_seconds` (negative = shorter).

### `freeze_frame`

Freezes the picture: the frame at `time` is held still for `seconds`, silent, and everything after it moves later by that much (e.g. to point at something on screen, or a pause for a title). Delete it with cut (from/to) like any other stretch.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `seconds` | number |  | How long to hold it, 0.1–30 (default 2) |
| `time` | number | yes | Where, seconds on the timeline |

### `save_to_library`

Saves a stretch of the open video into the user's media library as a clip, rendered as it looks (cuts, zoom, colour, titles, captions, music), so it can be added to any project with add_media, e.g. an intro made once. A run of words (numbers from get_transcript, inclusive) or a stretch of time. It renders in the background; the clip shows up in list_library when it's done.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `from` | number |  | Start, seconds |
| `from_word` | integer |  | First word |
| `name` | string |  | The clip's name in the library (default: its first few words) |
| `to` | number |  | End, seconds |
| `to_word` | integer |  | Last word |

### `add_captions`

Adds burned-in captions (in the default caption style) over a stretch of speech, or the whole video. With translate_to, they're subtitles in that language instead (translated by Claude in the background; also written to the .srt file on export).

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `from` | number |  | Start, seconds |
| `style` | string |  | Caption style by name (see list_library; default: the user's default style) |
| `to` | number |  | End, seconds |
| `translate_to` | string |  | Subtitles translated into this language, a two-letter ISO 639-1 code (e.g. en, cs, es); omit for the words as spoken |
| `whole_video` | boolean |  | Caption the whole video |

### `get_script`

The teleprompter script of the open project: what the user reads while recording (shown in the Teleprompter window near the camera, scrolling as they speak). Empty if there's none yet.

No arguments.

### `set_script`

Replaces the open project's teleprompter script, e.g. a draft or a tightened version for the user to record. Write it as it will be said: short sentences, an empty line between paragraphs, no headings or stage directions. It doesn't change the video and isn't undone with undo (the old script is returned).

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `text` | string | yes | The whole script |

### `seek`

Moves the playhead (shows the user that moment).

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `time` | number | yes | Seconds |

### `list_markers`

The user's markers on the open video: instructions dropped at moments while watching ("rock intro here", "title: Why this matters + boom", "caption this sentence"). Each has an id, time (seconds), note, status (todo, done, failed), the reply given when it was completed, and the words heard around it (▮ marks the marker's place). Carry out the todo ones, then call complete_marker for each.

No arguments.

### `add_marker`

Drops a marker with a note at a time, e.g. a suggestion for the user to look at.

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `note` | string | yes | The note |
| `time` | number | yes | Seconds |

### `complete_marker`

After carrying out a marker's instruction (or trying to): status done with a few words on what you did, or failed with the reason (shown to the user on the marker).

| Argument | Type | Required | Meaning |
|---|---|---|---|
| `id` | string | yes | Marker id from list_markers |
| `reply` | string |  | What you did, or why it couldn't be done |
| `status` | string (`done`, `failed`) | yes |  |

### `undo`

Undoes this agent's last run of edits, if it's the last thing that changed.

No arguments.

