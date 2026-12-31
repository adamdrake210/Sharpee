import Foundation
import EditorCore

/// What an AI agent can do in the editor (AI-002, AI-003, AI-012): the tools offered over MCP
/// and the REST API. Each tool reads the open project or makes an edit through the same
/// session methods and operations as the UI, so every agent edit is undoable, appears in
/// History under the agent's name, and the calls of one run are one undo step (AI-009).
///
/// Times are seconds on the edited timeline (what the timeline ruler shows). Words are
/// numbered in play order, as `get_transcript` lists them.
@MainActor
enum AgentTools {
    struct Tool {
        let name: String
        let description: String
        /// JSON Schema of the arguments (an object).
        let properties: [String: Any]
        var required: [String] = []
        /// What the command bar shows while Claude runs it ("Adding a title…"); it can use the
        /// arguments. Shown as one of the run's steps too.
        var status: (_ input: [String: Any]) -> String = { _ in "Working…" }

        var schema: [String: Any] {
            ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
        }
    }

    /// A tool by name.
    static func tool(_ name: String) -> Tool? { tools.first { $0.name == name } }

    /// A tool's result as text for the agent: JSON (keys sorted), or the text itself.
    nonisolated static func text(_ result: Any) -> String {
        if let s = result as? String { return s }
        guard JSONSerialization.isValidJSONObject(result),
              let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) else { return "\(result)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The tool failed: the message goes back to the agent.
    struct Failure: Error { let message: String; init(_ m: String) { message = m } }

    private static func number(_ description: String) -> [String: Any] { ["type": "number", "description": description] }
    private static func string(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    private static let placements = Placement.allCases.map(\.rawValue)

    static var tools: [Tool] {
        [
            Tool(name: "get_overview",
                 description: "The open project: video length, canvas, playhead, what the user has selected, the scenes, and every layer with its items (id, kind, label, start/end in seconds, position). Call this first.",
                 properties: [:],
                 status: { _ in "Looking at the project…" }),
            Tool(name: "get_transcript",
                 description: "The words of the edited video in play order, one per line: number, start time in seconds, text. Pauses are gaps between times. Optionally only a stretch of time, or another video of the project (by name). On a video whose speech is a voiceover (get_overview: speech_from_voiceover), these are the voiceover's words, as heard, with start and end times; their numbers are for cut with voiceover: true. words_from: \"footage\" lists the footage's own (muted) words instead.",
                 properties: ["from": number("Start of the stretch, seconds (default 0)"),
                              "to": number("End of the stretch, seconds (default the end)"),
                              "video": string("A video of the project by name (default: the open one)"),
                              "words_from": ["type": "string", "enum": ["voiceover", "footage"],
                                             "description": "Whose words (default: the voiceover's if the video has one, else the footage's)"]],
                 status: { _ in "Reading the transcript…" }),
            Tool(name: "create_short",
                 description: "Makes a vertical Short (1080×1920) in the same project from stretches of the long-form video, played in the order given (e.g. a hook first). Give whole sentences as word numbers from get_transcript of the long-form (from_word…to_word, inclusive), or times in seconds. Cuts, zooms, titles and captions inside the stretches come along; the crop follows the speaker's face. Pauses are tightened unless the speech is a voiceover. The new Short is opened. To copy a whole video as it is (e.g. to compare edits), use duplicate_video instead.",
                 properties: ["stretches": ["type": "array", "description": "In play order",
                                            "items": ["type": "object", "properties": [
                                                "from_word": ["type": "integer"], "to_word": ["type": "integer"],
                                                "from": ["type": "number"], "to": ["type": "number"]]]],
                              "name": string("Name of the Short (default \"Short N\")"),
                              "from_video": string("Make it from this video instead of the long-form")],
                 required: ["stretches"],
                 status: { _ in "Making the Short…" }),
            Tool(name: "insert_clips",
                 description: "Copies stretches of this video's footage (picture and sound) and puts the copies in again at a point, one after another, each as its own scene: e.g. a \"coming up\" teaser of three short moments at the start (at: 0). Give stretches as word numbers from get_transcript (from_word…to_word, inclusive, whole sentences sound best) or times in seconds. The originals stay where they are and keep their words; everything after the insert point moves later. Returns where each copy now plays, e.g. to put a title over them.",
                 properties: ["stretches": ["type": "array", "description": "In play order",
                                            "items": ["type": "object", "properties": [
                                                "from_word": ["type": "integer"], "to_word": ["type": "integer"],
                                                "from": ["type": "number"], "to": ["type": "number"]]]],
                              "at": number("Where the copies go, seconds (default 0, the start)")],
                 required: ["stretches"],
                 status: { _ in "Copying the moments…" }),
            Tool(name: "copy_items",
                 description: "Copies items on layers (titles, images, sounds… by id from get_overview) to another time, keeping the timing between them, as copy and paste does.",
                 properties: ["ids": ["type": "array", "items": ["type": "string"], "description": "Item ids"],
                              "at": number("Where the first copied item starts, seconds")],
                 required: ["ids", "at"],
                 status: { _ in "Copying items…" }),
            Tool(name: "duplicate_video",
                 description: "Makes an exact copy of a video of this project (default: the open one), with all its scenes, cuts, titles, captions, voiceovers and sounds, and opens the copy, e.g. to try a different edit and compare with the original. Nothing is tightened or changed. One undo step.",
                 properties: ["video": string("The video to copy, by name (default: the open one)"),
                              "name": string("Name of the copy (default \"<name> copy\")")],
                 status: { _ in "Copying the video…" }),
            Tool(name: "switch_video",
                 description: "Opens another video of the project (the long-form or a Short, by name) so the other tools work on it.",
                 properties: ["name": string("Video name")], required: ["name"],
                 status: { "Opening \($0["name"] as? String ?? "a video")…" }),
            Tool(name: "list_projects",
                 description: "Every project in Sharpee, the user's video editor (the projects folder and recently opened ones): name, link, whether it's the open one, and its videos (the long-form and its Shorts) with their lengths. Use open_project to work on one.",
                 properties: [:]),
            Tool(name: "open_project",
                 description: "Opens a project in the editor so the other tools work on it (the user sees it open). Give a project link (sharpee://open?..., from File ▸ Copy Project Link or list_projects), a project name, or the path of a .vedproj. A link to a particular video opens that video. Refused while the open project is busy with its files (e.g. exporting).",
                 properties: ["project": string("A project link, name or path"),
                              "video": string("A video of that project to open, by name (default: the link's video, or the last one)")],
                 required: ["project"]),
            Tool(name: "export_video",
                 description: "Starts exporting a video of the open project to a movie file (1080p, from the original files, with everything on its layers, as File ▸ Export does), plus a .srt subtitles file next to it. Returns at once with the file's path; the export runs in the background (roughly a fifth of the video's length or less), so follow it with get_export. The user can keep editing meanwhile; the export uses the edit as it was when it started. Never overwrites a file.",
                 properties: ["video": string("The video to export, by name (default: the open one; it's opened)"),
                              "file": string("Where to save it: a path ending in .mp4 or .mov (default: ~/Movies/<project> - <video>.mp4, numbered if taken)"),
                              "format": ["type": "string", "enum": ["h264", "hevc"], "description": "h264 plays everywhere (default); hevc makes smaller files"],
                              "subtitles": ["type": "boolean", "description": "Also write a .srt from the transcript (default true)"],
                              "subtitle_languages": ["type": "array", "items": ["type": "string"],
                                                     "description": "Also write translated subtitles, one <name>.<code>.srt per language, as two-letter ISO 639-1 codes (e.g. [\"es\"] for Spanish, [\"cs\"] for Czech), translated by the AI while the video exports. Default: the languages the video has translated captions in."]]),
            Tool(name: "get_export",
                 description: "How the open project's export is going: running (with progress 0–1), finished (the file and its size), or failed (why). With wait, waits up to that many seconds (at most 50) for it to finish before answering.",
                 properties: ["wait": number("Seconds to wait for the export to finish (default 0, at most 50)")]),
            Tool(name: "list_skills",
                 description: "The user's editing skills: written instructions for kinds of edit (e.g. \"Shorts editing\"), each with when to use it.",
                 properties: [:],
                 status: { _ in "Looking at the skills…" }),
            Tool(name: "read_skill",
                 description: "Reads one of the user's editing skills in full. Read the matching skill before that kind of edit and follow it.",
                 properties: ["name": string("Skill name")], required: ["name"],
                 status: { "Reading the skill \($0["name"] as? String ?? "")…" }),
            Tool(name: "list_library",
                 description: "The user's media library (videos, images, sounds and music usable in any project), saved combos (named groups of items, e.g. a title with a sound), title styles, caption styles, text animations (how titles come in and go out) and camera layouts (how a camera on a layer shows over a screen recording).",
                 properties: [:],
                 status: { _ in "Looking in the library…" }),
            Tool(name: "add_media",
                 description: "Puts an image, video or sound from the library (by name, e.g. \"logo512\") or a file path onto a layer over the video. Images and videos can be placed in a named spot (e.g. bottom_right for a logo) with a size. Use whole_video for something that stays for the whole video, like a logo or watermark.",
                 properties: ["file": string("Library file name (with or without extension) or a full file path"),
                              "start": number("When it appears, seconds (default the playhead)"),
                              "end": number("When it ends, seconds (default: 5 s for an image, the file's length otherwise)"),
                              "whole_video": ["type": "boolean", "description": "From the start to the end of the video (ignores start/end)"],
                              "position": ["type": "string", "enum": placements, "description": "Where an image or video goes (default: centred, or full screen for a video)"],
                              "scale": number("Width as a fraction of the frame's width, e.g. 0.15 for a small logo (default 0.15 with a corner position, 0.4 otherwise)"),
                              "volume": number("Sound level 0–2 (1 = 100%) for a video or sound")],
                 required: ["file"],
                 status: { "Adding \($0["file"] as? String ?? "media")…" }),
            Tool(name: "add_broll",
                 description: "Finds a free stock video clip (Pixabay and Coverr, no credit needed) showing what you describe and puts it over the video as a cut-away from start to end: it fills the frame with its own sound off, so the speech carries on underneath. Use it over a sentence about something viewers could see (a place, an object, people doing something). Describe the shot in 2–5 plain English words (e.g. \"snowy village street\", \"people chatting in a cafe\"). The app looks at stills of the candidates, picks the one that fits what's said there and returns why; if none fits it refuses, and you can try other words or skip that cut-away.",
                 properties: ["query": string("What the shot should show, 2–5 English words"),
                              "start": number("When it starts, seconds"),
                              "end": number("When it ends, seconds (keep cut-aways short: 3–6 s)")],
                 required: ["query", "start", "end"],
                 status: { "Finding B-roll of \($0["query"] as? String ?? "something")…" }),
            Tool(name: "make_animation",
                 description: "Makes a short animation (a drawing, diagram, chart, map, list…) over the video from start to end (at most 20 s), in the user's animation style, and puts it on the Animations layer. Another AI writes it as an animated page and the app turns it into a clip, which takes about a minute and costs roughly $0.15–0.45. Describe exactly what it should show (the content, labels, numbers, what appears when). \"over\" draws on a transparent background with the speaker still in view; \"full screen\" fills the frame on its own background (the speaker is heard, not seen); \"headshot\" is full screen with the speaker in a circle in the corner; \"speaker left\"/\"speaker right\" puts the speaker in one half and the animation in the other (in a Short: \"speaker top\"/\"speaker bottom\"). Animations in a new Short are refitted to it automatically. Use it when the user asks for an animation; don't add them unasked.",
                 properties: ["request": string("What the animation shows, in detail (e.g. \"draw the Charles Bridge from left to right, then label it\")"),
                              "start": number("When it starts, seconds"),
                              "end": number("When it ends, seconds (at most 20 s after start)"),
                              "placement": ["type": "string", "enum": AnimationPlacement.allCases.map(\.key), "description": "Where it goes (default over). \"headshot\": full screen with the speaker in a circle in the bottom-right corner. \"speaker left\" / \"speaker right\": side by side, the speaker in that half and the animation in the other (landscape videos only). \"speaker top\" / \"speaker bottom\": stacked, for Shorts."],
                              "style": string("An animation style's name (default: the user's default style)"),
                              "stock": string("Words for stock photos to use in it (Pixabay, e.g. \"Prague castle\"), fetched first; leave out for drawings, charts and text"),
                              "versions": ["type": "integer", "minimum": 1, "maximum": 3, "description": "How many different versions to make at once for the user to choose from (default 1; 3 costs three times as much). The first is shown; change_animation's version switches."]],
                 required: ["request", "start", "end"],
                 status: { "Making an animation…  \(($0["request"] as? String ?? "").prefix(40))" }),
            Tool(name: "change_animation",
                 description: "Changes an AI animation (an item whose overview entry has \"animation\"): describe the change (\"thicker lines\", \"add a label for 2024\") and the AI edits its page; or give a new placement or style to make it again for that. Costs about the same as making one.",
                 properties: ["id": string("The animation item's id"),
                              "change": string("What to change (leave out to only change placement or style)"),
                              "placement": ["type": "string", "enum": AnimationPlacement.allCases.map(\.key), "description": "A new placement"],
                              "style": string("A new style's name"),
                              "version": ["type": "integer", "minimum": 1, "description": "Show another of the versions made (1, 2, 3; its overview entry lists them). Free, nothing is made."]],
                 required: ["id"],
                 status: { _ in "Changing the animation…" }),
            Tool(name: "plan_animations",
                 description: "Plans animations for the whole video: another AI reads the transcript and the user's markers still to do and suggests where animations go, how each is placed (over, full screen, headshot, side by side or stacked) and what it shows. The plan opens in the Plan Animations window for the user to check, change and make (several at a time); nothing is made yet, so tell the user to look at it. Use it when the user asks for animations through the video or a plan of them, rather than calling make_animation many times. Asking costs a few cents.",
                 properties: ["guidance": string("What the user wants, in their words (e.g. \"mostly full screen, about 8, a map whenever a place comes up\"); leave out for the AI's own judgement")],
                 required: [],
                 status: { _ in "Planning animations…" }),
            Tool(name: "set_animation_style",
                 description: "Sets the animation style this project's animations use (get_overview lists the styles as animation_styles; animation_style is the one in use). Give an empty style to go back to the user's default style.",
                 properties: ["style": string("A style's name, or \"\" for the default")],
                 required: ["style"],
                 status: { _ in "Setting the animation style…" }),
            Tool(name: "add_title",
                 description: "Adds a title (text over the video, a lower third by default) for a stretch of time. Titles also become YouTube chapters.",
                 properties: ["text": string("The title's text (\\n for a new line)"),
                              "start": number("Seconds (default the playhead)"),
                              "end": number("Seconds (default start + 4)"),
                              "style": ["type": "string", "enum": TitleLibrary.all.map(\.name), "description": "Title style (default: the user's default style; saved styles are the user's own). \"Bold lower · yellow\" puts the first letter (or the text before \" — \") in a yellow tile, good for \"Ř — the hardest sound\"; for plain text like \"Coming up...\" use \"Clean lower · white\" or \"Wide bar\"."],
                              "animation": ["type": "string", "enum": TextAnimationLibrary.all.map(\.name), "description": "How the title comes in and goes out (default: the user's last used)"]],
                 required: ["text"],
                 status: { _ in "Adding a title…" }),
            Tool(name: "update_item",
                 description: "Changes an item on a layer (from get_overview): its time, place, size, text, volume or stacking. Only the given fields change. stack moves the item's whole layer: a layer further forward is drawn over the ones behind it (get_overview lists the front layer first), so to put an image behind the captions, send the image's layer back.",
                 properties: ["id": string("Item id"),
                              "start": number("New start, seconds"), "end": number("New end, seconds"),
                              "position": ["type": "string", "enum": placements, "description": "Move an image or video to this spot"],
                              "scale": number("Width as a fraction of the frame's width"),
                              "x": number("Left edge, fraction of the frame's width (0–1)"),
                              "y": number("Top edge, fraction of the frame's height (0–1)"),
                              "text": string("New text of a title"),
                              "animation": ["type": "string", "enum": TextAnimationLibrary.all.map(\.name), "description": "A title's text animation (how it comes in and goes out)"],
                              "caption_style": string("A captions item's style, by name (see list_library)"),
                              "layout": ["type": "string", "enum": CameraLayoutLibrary.all.map(\.name), "description": "A camera video's layout: a bubble in a corner (rounded or circle), full frame, or hidden with its sound still playing (Screen only)"],
                              "volume": number("Sound level 0–2"),
                              "stack": ["type": "string", "enum": StackChoice.allCases.map(\.rawValue),
                                        "description": "Move the item's layer one step forward or back, or to the front or back"]],
                 required: ["id"],
                 status: { _ in "Changing an item…" }),
            Tool(name: "delete_items",
                 description: "Removes items from the layers (ids from get_overview).",
                 properties: ["ids": ["type": "array", "items": ["type": "string"], "description": "Item ids"]],
                 required: ["ids"],
                 status: { _ in "Removing items…" }),
            Tool(name: "cut",
                 description: "Cuts part of the video out (picture and sound), either a stretch of time or a run of words (numbers from get_transcript, inclusive). Everything after moves up. With voiceover: true it cuts only the voiceover there instead (words from get_transcript of a voiceover video, or times), leaving a silence; the picture and everything else stay where they are.",
                 properties: ["from": number("Start, seconds"), "to": number("End, seconds"),
                              "voiceover": ["type": "boolean", "description": "Cut the voiceover only (default false)"],
                              "from_word": ["type": "integer", "description": "First word to cut"],
                              "to_word": ["type": "integer", "description": "Last word to cut"]],
                 status: { _ in "Cutting…" }),
            Tool(name: "insert_combo",
                 description: "Inserts a saved combo (by name, see list_library) at a time, or fitted to a stretch (titles stretch over it, sounds keep their length).",
                 properties: ["name": string("Combo name"), "at": number("Seconds (default the playhead)"),
                              "from": number("Fit to a stretch: start, seconds"), "to": number("Fit to a stretch: end, seconds")],
                 required: ["name"],
                 status: { "Inserting \($0["name"] as? String ?? "a combo")…" }),
            Tool(name: "shorten_pauses",
                 description: "Shortens every pause between words in the open video that's longer than longer_than seconds to `to` seconds (0 removes them). With include_sounds, every gap between words is cut down, breaths and \"ehm\"s included: e.g. longer_than 0.12, to 0.08, include_sounds true for a fast-paced Short (new Shorts are already tightened to about 0.1 s, unless their speech is a voiceover). Refused when the speech comes from a voiceover (get_overview: speech_from_voiceover), since cutting the footage's pauses would push the voiceover out of sync. One undo step.",
                 properties: ["longer_than": number("Pauses longer than this, seconds"),
                              "to": number("…become this long, seconds"),
                              "include_sounds": ["type": "boolean", "description": "Also cut gaps that have a breath or noise in them (default false: only silent pauses)"]],
                 required: ["longer_than", "to"],
                 status: { _ in "Tightening pauses…" }),
            Tool(name: "set_scene",
                 description: "Changes the scene (a stretch between splits, see get_overview) playing at a time: zoom (e.g. 1.11 for 111%, 1 for none), the recording's volume (0–2) and its colour. neutralise_colour measures the scene's frames and sets a neutral white balance and exposure (the usual first step for colour); the colour fields then fine-tune it (each 0 = as recorded). colour_for_recording gives every scene of the same recording this scene's colour.",
                 properties: ["at": number("A time inside the scene, seconds"), "zoom": number("Zoom amount, 1–2 (1 = none)"),
                              "volume": number("Sound level 0–2 (1 = 100%)"),
                              "neutralise_colour": ["type": "boolean", "description": "Balance the colour and brightness automatically"],
                              "temperature": number("Cooler (−1) to warmer (1)"), "tint": number("Greener (−1) to more magenta (1)"),
                              "exposure": number("Darker or brighter in stops, −2…2"),
                              "contrast": number("Less (−1) or more (1) contrast"), "saturation": number("Less (−1, black and white) or more (1) colour"),
                              "reset_colour": ["type": "boolean", "description": "Back to the colours as recorded"],
                              "colour_for_recording": ["type": "boolean", "description": "Copy this scene's colour to every scene of its recording"]],
                 required: ["at"],
                 status: { _ in "Changing a scene…" }),
            Tool(name: "set_background",
                 description: "What fills the sides of the frame around a picture shown whole in the middle: a phone's screen (Phone & Camera takes) or a narrow window recording. One setting for the whole open video: paper (a light paper texture), blurred (the picture itself, blurred), black, or a colour as #RRGGBB.",
                 properties: ["background": ["type": "string", "description": "paper, blurred, black, or #RRGGBB"]],
                 required: ["background"],
                 status: { _ in "Changing the background…" }),
            Tool(name: "zoom",
                 description: "Zooms in only while a stretch plays, e.g. one sentence for emphasis: a run of words (numbers from get_transcript, inclusive) or a stretch of time. It eases in where the stretch starts and cuts back at its end; no scenes are split. amount 1 takes the zoom off that stretch. To zoom a whole scene, use set_scene.",
                 properties: ["from_word": ["type": "integer", "description": "First word"],
                              "to_word": ["type": "integer", "description": "Last word"],
                              "from": number("Start, seconds"), "to": number("End, seconds"),
                              "amount": number("Zoom amount, 1–2 (default the user's usual zoom, e.g. 1.11; 1 = none)")],
                 status: { _ in "Zooming…" }),
            Tool(name: "set_speed",
                 description: "Plays a stretch faster or slower: a run of words (numbers from get_transcript, inclusive) or a stretch of time. speed 2 = twice as fast (e.g. a long screen recording or a dull bit), 0.5 = slow motion, 1 = back to normal. The voice keeps its pitch. The stretch gets shorter or longer and everything after it moves; words, captions and word-anchored items follow.",
                 properties: ["from_word": ["type": "integer", "description": "First word"],
                              "to_word": ["type": "integer", "description": "Last word"],
                              "from": number("Start, seconds"), "to": number("End, seconds"),
                              "speed": number("0.25–4 (1 = normal)")],
                 required: ["speed"],
                 status: { _ in "Changing speed…" }),
            Tool(name: "freeze_frame",
                 description: "Freezes the picture: the frame at `time` is held still for `seconds`, silent, and everything after it moves later by that much (e.g. to point at something on screen, or a pause for a title). Delete it with cut (from/to) like any other stretch.",
                 properties: ["time": number("Where, seconds on the timeline"),
                              "seconds": number("How long to hold it, 0.1–30 (default 2)")],
                 required: ["time"],
                 status: { _ in "Freezing a frame…" }),
            Tool(name: "save_to_library",
                 description: "Saves a stretch of the open video into the user's media library as a clip, rendered as it looks (cuts, zoom, colour, titles, captions, music), so it can be added to any project with add_media, e.g. an intro made once. A run of words (numbers from get_transcript, inclusive) or a stretch of time. It renders in the background; the clip shows up in list_library when it's done.",
                 properties: ["from_word": ["type": "integer", "description": "First word"],
                              "to_word": ["type": "integer", "description": "Last word"],
                              "from": number("Start, seconds"), "to": number("End, seconds"),
                              "name": string("The clip's name in the library (default: its first few words)")],
                 status: { "Saving \($0["name"] as? String ?? "a clip") to the library…" }),
            Tool(name: "add_captions",
                 description: "Adds burned-in captions (in the default caption style) over a stretch of speech, or the whole video. With translate_to, they're subtitles in that language instead (translated by the AI in the background; also written to the .srt file on export).",
                 properties: ["from": number("Start, seconds"), "to": number("End, seconds"),
                              "whole_video": ["type": "boolean", "description": "Caption the whole video"],
                              "translate_to": ["type": "string", "description": "Subtitles translated into this language, a two-letter ISO 639-1 code (e.g. en, cs, es); omit for the words as spoken"],
                              "style": string("Caption style by name (see list_library; default: the user's default style)")],
                 status: { _ in "Adding captions…" }),
            Tool(name: "get_script",
                 description: "The teleprompter script of the open project: what the user reads while recording (shown in the Teleprompter window near the camera, scrolling as they speak). Empty if there's none yet.",
                 properties: [:],
                 status: { _ in "Reading the script…" }),
            Tool(name: "set_script",
                 description: "Replaces the open project's teleprompter script, e.g. a draft or a tightened version for the user to record. Write it as it will be said: short sentences, an empty line between paragraphs, no headings or stage directions. It doesn't change the video and isn't undone with undo (the old script is returned).",
                 properties: ["text": string("The whole script")],
                 required: ["text"],
                 status: { _ in "Writing the script…" }),
            Tool(name: "seek",
                 description: "Moves the playhead (shows the user that moment).",
                 properties: ["time": number("Seconds")], required: ["time"],
                 status: { _ in "Moving the playhead…" }),
            Tool(name: "list_markers",
                 description: "The user's markers on the open video: instructions dropped at moments while watching (\"rock intro here\", \"title: Why this matters + boom\", \"caption this sentence\"). Each has an id, time (seconds), note, status (todo, done, failed), the reply given when it was completed, and the words heard around it (▮ marks the marker's place). Carry out the todo ones, then call complete_marker for each.",
                 properties: [:],
                 status: { _ in "Reading the markers…" }),
            Tool(name: "add_marker",
                 description: "Drops a marker with a note at a time, e.g. a suggestion for the user to look at.",
                 properties: ["time": number("Seconds"), "note": string("The note")], required: ["time", "note"],
                 status: { _ in "Adding a marker…" }),
            Tool(name: "complete_marker",
                 description: "After carrying out a marker's instruction (or trying to): status done with a few words on what you did, or failed with the reason (shown to the user on the marker).",
                 properties: ["id": string("Marker id from list_markers"),
                              "status": ["type": "string", "enum": ["done", "failed"]],
                              "reply": string("What you did, or why it couldn't be done")],
                 required: ["id", "status"],
                 status: { $0["status"] as? String == "failed" ? "Noting a marker it couldn't do…" : "Marking a marker done…" }),
            Tool(name: "undo",
                 description: "Undoes this agent's last run of edits, if it's the last thing that changed.",
                 properties: [:],
                 status: { _ in "Undoing…" }),
        ]
    }

    // MARK: Running a tool

    /// Runs a tool for `agent` and returns its result (a JSON-able value). Edits are labelled
    /// with the agent's name and grouped into one undo step per run.
    static func run(_ name: String, _ args: [String: Any], session: EditorSession, agent: String,
                    origin: Origin? = nil, run: UUID? = nil) async throws -> Any {
        session.agentOrigin = origin ?? .agent(name: agent)
        session.agentRun = run
        session.agentError = nil
        session.lastErrorBeforeAgent = session.lastError
        let revisionBefore = session.editor.revision
        defer { session.agentOrigin = nil; session.agentRun = nil }
        let result = try await call(name, args, session: session, agent: agent)
        // A refusal inside the session (e.g. a word that doesn't exist) is the agent's error.
        if let error = session.agentError { session.agentError = nil; throw Failure(error) }
        if session.lastError != session.lastErrorBeforeAgent, let error = session.lastError {
            session.lastError = session.lastErrorBeforeAgent
            throw Failure(error)
        }
        if session.editor.revision != revisionBefore { session.lastAgentEdit = (agent, Date()) }
        return result
    }

    private static func call(_ name: String, _ args: [String: Any], session s: EditorSession, agent: String) async throws -> Any {
        switch name {
        case "get_overview": return overview(s)
        case "get_transcript":
            let video = try (args["video"] as? String).map { try findVideo($0, in: s) }
            return try transcript(s, from: double(args["from"]), to: double(args["to"]), video: video,
                                  wordsFrom: args["words_from"] as? String)
        case "create_short": return try createShort(args, session: s)
        case "insert_clips": return try insertClips(args, session: s)
        case "copy_items":
            let ids = (args["ids"] as? [String] ?? []).compactMap(itemID)
            guard !ids.isEmpty, let at = double(args["at"]),
                  let fragment = Fragment(items: ids, resolved: s.resolved, project: s.project) else {
                throw Failure("Give item ids from get_overview (captions can't be copied) and a time.")
            }
            let copied = s.insertFragment(fragment, at: at, label: ids.count == 1 ? "Copy item" : "Copy \(ids.count) items")
            return ["copies": copied.map(\.uuid.uuidString)]
        case "duplicate_video":
            let original = try (args["video"] as? String).map { try findVideo($0, in: s) } ?? s.video
            guard let id = s.duplicateVideo(original.id, name: args["name"] as? String),
                  let copy = s.project.video(id) else { throw Failure("Couldn't copy the video.") }
            return ["copy": copy.name, "open": copy.name, "copied_from": original.name, "duration": round(s.resolved.duration)]
        case "switch_video":
            let video = try findVideo(args["name"] as? String ?? "", in: s)
            s.switchVideo(video.id)
            return ["open": video.name, "duration": round(s.resolved.duration)]
        case "export_video": return try exportVideo(args, session: s)
        case "get_export": return await exportStatus(s, wait: double(args["wait"]) ?? 0)
        case "list_projects": return listProjects(s)
        case "open_project": return try openProject(args, session: s)
        case "list_library": return library()
        case "list_skills":
            return SkillStore.shared.skills.map { ["name": $0.name, "use_when": $0.useWhen] }
        case "read_skill":
            guard let skill = SkillStore.shared.skill(named: args["name"] as? String ?? "") else {
                throw Failure("No skill called \"\(args["name"] ?? "")\". The skills are: \(SkillStore.shared.skills.map(\.name).joined(separator: ", ")).")
            }
            return "# \(skill.name)\n\(skill.body)"
        case "add_media": return try await addMedia(args, session: s)
        case "add_broll": return try await addBroll(args, session: s)
        case "make_animation": return try await makeAnimation(args, session: s)
        case "change_animation": return try await changeAnimation(args, session: s)
        case "plan_animations": return try await planAnimations(args, session: s)
        case "set_animation_style":
            let name = (args["style"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            if name.isEmpty {
                s.setProjectAnimationStyle(nil)
            } else {
                guard let style = AnimationStyleStore.shared.style(named: name) else {
                    throw Failure("No animation style called \"\(name)\". The styles are: \(AnimationStyleStore.shared.styles.map(\.name).joined(separator: ", ")).")
                }
                s.setProjectAnimationStyle(style.name)
            }
            return ["animation_style": s.animationStyle.name, "project_style": s.project.animationStyle ?? ""]
        case "add_title": return try addTitle(args, session: s)
        case "update_item": return try updateItem(args, session: s)
        case "delete_items":
            let ids = (args["ids"] as? [String] ?? []).compactMap(itemID)
            guard !ids.isEmpty, ids.allSatisfy({ s.video.item($0) != nil }) else { throw Failure("Unknown item id. Use the ids from get_overview.") }
            s.perform(.deleteItems(s.videoID, ids), label: ids.count == 1 ? "Delete item" : "Delete \(ids.count) items")
            return ["deleted": ids.count]
        case "cut": return try cut(args, session: s)
        case "insert_combo": return try insertCombo(args, session: s)
        case "set_scene": return try await setScene(args, session: s)
        case "zoom": return try zoomStretch(args, session: s)
        case "set_background": return try setBackground(args, session: s)
        case "save_to_library": return try saveToLibrary(args, session: s)
        case "set_speed":
            guard let speed = double(args["speed"]), Segment.speedLimits.contains(speed) else {
                throw Failure("Give a speed from 0.25 to 4 (1 = normal).")
            }
            let range = try stretch(args, session: s)
            let before = s.resolved.duration
            s.perform(.setSpeed(s.videoID, range, speed == 1 ? nil : speed),
                      label: speed == 1 ? "Normal speed" : "Speed \(EditorSession.speedName(speed))")
            return ["from": round(range.start), "speed": speed,
                    "duration": round(s.resolved.duration), "change_seconds": round(s.resolved.duration - before)]
        case "freeze_frame":
            guard let t = double(args["time"]), t >= 0, t <= s.resolved.duration else {
                throw Failure("Give a time inside the video (0–\(round(s.resolved.duration)) s).")
            }
            let seconds = double(args["seconds"]) ?? 2
            guard (0.1...30).contains(seconds) else { throw Failure("Hold it for 0.1 to 30 seconds.") }
            s.seek(to: t)
            s.insertFreeze(seconds: seconds)
            return ["from": round(t), "to": round(t + seconds), "duration": round(s.resolved.duration)]
        case "shorten_pauses":
            guard let over = double(args["longer_than"]), let to = double(args["to"]), over >= 0, to >= 0, to <= over else {
                throw Failure("Give longer_than and to in seconds, with to ≤ longer_than.")
            }
            // The footage's pauses aren't the ones heard under a voiceover: cutting them would
            // push the voiceover out of sync.
            guard !s.video.hasVoiceover(in: s.project) else { throw Failure(EditorSession.voiceoverPausesMessage) }
            let before = s.resolved.duration
            if (args["include_sounds"] as? Bool) == true {
                s.perform(.tightenGaps(s.videoID, longerThan: over, to: to), label: "Tighten gaps")
            } else {
                s.shortenPauses(longerThan: over, to: to)
            }
            return ["removed_seconds": round(before - s.resolved.duration), "duration": round(s.resolved.duration)]
        case "add_captions": return try addCaptions(args, session: s)
        case "get_script", "set_script": return try script(name, args, session: s)
        case "seek":
            s.seek(to: double(args["time"]) ?? 0)
            return ["playhead": s.playhead]
        case "list_markers":
            return s.placedMarkers.map { m -> [String: Any] in
                var d: [String: Any] = ["id": m.marker.id.uuid.uuidString, "time": round(m.time), "note": m.marker.note,
                                        "status": m.marker.status.rawValue, "heard_there": s.markerContext(at: m.time)]
                if let r = m.marker.reply { d["reply"] = r }
                return d
            }
        case "add_marker":
            let note = (args["note"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let t = double(args["time"]), !note.isEmpty else { throw Failure("Give a time and a note.") }
            let marker = Marker(at: s.resolved.anchor(at: min(max(0, t), s.resolved.duration)), note: note)
            s.perform(.addMarker(s.videoID, marker), label: "Add marker")
            return ["id": marker.id.uuid.uuidString]
        case "complete_marker":
            guard let id = (args["id"] as? String).flatMap(UUID.init(uuidString:)).map(MarkerID.init),
                  var m = s.video.marker(id) else { throw Failure("Unknown marker id. Use the ids from list_markers.") }
            m.status = args["status"] as? String == "failed" ? .failed : .done
            let reply = (args["reply"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            m.reply = reply?.isEmpty == false ? reply : nil
            s.perform(.updateMarker(s.videoID, m), label: m.status == .done ? "Marker done" : "Marker not done")
            return ["ok": true]
        case "undo":
            guard let last = s.editor.history.last, last.origin == s.agentOrigin else {
                throw Failure("The last change wasn't made by this agent, so it wasn't undone.")
            }
            s.undo()
            return ["undone": last.label]
        default: throw Failure("There's no tool called \(name).")
        }
    }

    // MARK: Reading

    /// Seconds (or a fraction) to two decimals, written exactly so ("60.17", not
    /// "60.170000000000002", which is what a plain Double turns into in JSON).
    private static func round(_ t: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.2f", t)) }

    static func overview(_ s: EditorSession) -> [String: Any] {
        let r = s.resolved
        var selection: [String: Any] = ["type": "none"]
        switch s.selection {
        case .words(let a, let b):
            if let i = r.keptWords.firstIndex(of: a), let j = r.keptWords.firstIndex(of: b),
               let start = r.wordTimes[a]?.start, let end = r.wordTimes[b]?.end {
                selection = ["type": "words", "from_word": min(i, j), "to_word": max(i, j),
                             "start": round(start), "end": round(end), "text": s.plainText(from: a, through: b)]
            }
        case .range(let t): selection = ["type": "time", "start": round(t.start), "end": round(t.end)]
        case .item(let id): selection = ["type": "items", "ids": [id.uuid.uuidString]]
        case .items(let ids, _): selection = ["type": "items", "ids": ids.map(\.uuid.uuidString)]
        case .gap: selection = ["type": "pause"]
        case .none: break
        }
        let scenes = r.video.sceneRanges.map { range -> [String: Any] in
            let first = r.video.spine[range.lowerBound]
            let time = r.sceneTime(of: range.lowerBound)
            var scene: [String: Any] = ["start": round(time.start), "end": round(time.end),
                                        "file": s.project.source(first.source)?.name ?? "?"]
            if let z = first.zoom { scene["zoom"] = z.amount }
            if let v = first.volume { scene["volume"] = v }
            if let t = first.transition { scene["transition_in"] = t.kind.rawValue }
            if let c = first.color { scene["colour"] = colourDescription(c) }
            return scene
        }
        // Front layer first, as on the timeline.
        let layers = r.video.layers.reversed().map { layer -> [String: Any] in
            ["id": layer.id.uuid.uuidString, "name": layer.name, "kind": layer.kind.rawValue,
             "items": layer.items.map { item -> [String: Any] in
                let t = r.itemTimes[item.id] ?? TimeRange(0, 0)
                var d: [String: Any] = ["id": item.id.uuid.uuidString, "label": TimelineData.label(for: item, project: s.project),
                                        "start": round(t.start), "end": round(t.end)]
                switch item.content {
                case .title(let text, let style): d["type"] = "title"; d["text"] = text; d["style"] = style
                case .captions: d["type"] = "captions"
                case .media(let id, _): d["type"] = s.project.source(id).map { "\($0.kind)" } ?? "media"
                case .image: d["type"] = "image"
                case .sound: d["type"] = "sound"
                }
                if !layer.kind.isAudio, layer.kind != .caption {
                    d["x"] = round(item.transform.x); d["y"] = round(item.transform.y); d["scale"] = round(item.transform.scale)
                }
                if let v = item.volume { d["volume"] = v }
                if let c = item.comboName { d["combo"] = c }
                if let a = item.animation {
                    d["type"] = "animation"
                    var entry: [String: Any] = ["request": a.request, "placement": a.placement.key, "style": a.style]
                    if let versions = a.versions, let i = a.currentVersion {
                        entry["versions"] = versions.count
                        entry["version"] = i + 1
                    }
                    d["animation"] = entry
                }
                return d
             }]
        }
        let videos = s.project.videos.map { v -> [String: Any] in
            ["name": v.name, "kind": v.kind == .short ? "short" : "long-form", "open": v.id == s.videoID,
             "duration": round(ResolvedVideo(project: s.project, video: v).duration)]
        }
        var result: [String: Any] = ["project": s.project.name, "video": s.video.name, "videos": videos, "duration": round(r.duration),
                "canvas": "\(s.video.canvas.width)x\(s.video.canvas.height)", "playhead": round(s.playhead),
                "selection": selection, "scenes": scenes, "layers": layers,
                // A voiceover carries the speech: the footage's pauses aren't the ones heard.
                "speech_from_voiceover": s.video.hasVoiceover(in: s.project),
                // Instructions the user left on the timeline (list_markers).
                "markers_to_do": s.markersToDo]
        // A link back to this project (and video), for open_project later.
        if let background = s.video.background { result["background"] = background.key }   // set_background
        // The style animations use here, and the ones there are (set_animation_style).
        result["animation_style"] = s.animationStyle.name
        result["animation_styles"] = AnimationStyleStore.shared.styles.map(\.name)
        if let package = s.packageURL { result["link"] = ProjectLink.make(package: package, id: s.project.id, video: s.video.name) }
        return result
    }

    static func transcript(_ s: EditorSession, from: Double?, to: Double?, video: Video? = nil,
                           wordsFrom: String? = nil) throws -> String {
        let r = video.map { ResolvedVideo(project: s.project, video: $0) } ?? s.resolved
        let hasVoiceover = r.video.hasVoiceover(in: s.project)
        if wordsFrom == "voiceover" && !hasVoiceover { throw Failure("This video has no voiceover.") }
        if hasVoiceover && wordsFrom != "footage" { return voiceoverTranscript(s, r, from: from, to: to) }
        var lines = ["# number start text (seconds on the edited timeline)"]
        for (i, id) in r.keptWords.enumerated() {
            guard let t = r.wordTimes[id] else { continue }
            if let from, t.end < from { continue }
            if let to, t.start > to { break }
            lines.append("\(i) \(String(format: "%.2f", t.start)) \(r.transcriptWord(id)?.text ?? "")")
        }
        if lines.count == 1 { lines.append("(no words: not transcribed yet, or nothing in that stretch)") }
        return lines.joined(separator: "\n")
    }

    /// get_transcript on a voiceover video: the words heard from the voiceover, numbered in
    /// play order (the numbers `cut` takes with voiceover: true).
    private static func voiceoverTranscript(_ s: EditorSession, _ r: ResolvedVideo, from: Double?, to: Double?) -> String {
        let words = r.voiceoverWords(project: s.project)
        var lines = ["# The speech is a voiceover: these are its words as heard (the footage's own sound is muted).",
                     "# number start end text (seconds on the edited timeline). Cut them with cut + voiceover: true;",
                     "# a plain cut removes footage and would push the voiceover out of sync."]
        for (i, w) in words.enumerated() {
            if let from, w.time.end < from { continue }
            if let to, w.time.start > to { break }
            lines.append("\(i) \(String(format: "%.2f", w.time.start)) \(String(format: "%.2f", w.time.end)) \(w.word.text)")
        }
        if lines.count == 3 {
            lines.append(words.isEmpty ? "(no words: the voiceover isn't transcribed yet; try again shortly)"
                                       : "(no voiceover words in that stretch)")
        }
        return lines.joined(separator: "\n")
    }

    static func library() -> [String: Any] {
        let media = MediaLibrary.shared.entries.map { e -> [String: Any] in
            ["name": e.url.deletingPathExtension().lastPathComponent, "file": e.url.lastPathComponent, "kind": "\(e.kind)"]
        }
        let combos = ComboStore.shared.combos.map { ["name": $0.name, "contains": $0.summary] }
        return ["media": media, "combos": combos, "title_styles": TitleLibrary.all.map(\.name),
                "caption_styles": CaptionLibrary.all.map(\.name),
                "text_animations": TextAnimationLibrary.all.map { ["name": $0.name, "does": $0.summary] },
                "layouts": CameraLayoutLibrary.all.map { ["name": $0.name, "does": $0.summary] }]
    }

    // MARK: Editing

    private static func double(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
    private static func itemID(_ s: String) -> ItemID? { UUID(uuidString: s).map { ItemID($0) } }

    /// A library file by name ("logo512", "logo512.png", any case), or an existing file path.
    private static func findFile(_ name: String) -> URL? {
        let path = (name as NSString).expandingTildeInPath
        if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        let entries = MediaLibrary.shared.entries
        let wanted = name.lowercased()
        return entries.first { $0.url.lastPathComponent.lowercased() == wanted }?.url
            ?? entries.first { $0.url.deletingPathExtension().lastPathComponent.lowercased() == wanted }?.url
            ?? entries.first { $0.url.lastPathComponent.lowercased().contains(wanted) }?.url
    }

    private static func addMedia(_ args: [String: Any], session s: EditorSession) async throws -> Any {
        guard let name = args["file"] as? String, let url = findFile(name), let kind = MediaLibrary.kind(of: url) else {
            throw Failure("No library file or path matches \"\(args["file"] ?? "")\". See list_library.")
        }
        // The file's details (size, length): from the project if it's used already, else read now.
        let source: SourceMedia
        if let known = s.project.sources.first(where: { $0.location.path == url.path }) {
            source = known
        } else {
            do { source = try await s.pausingAgent { try await s.bringIn(url) } }
            catch { throw Failure("Couldn't read \(url.lastPathComponent): \(error.localizedDescription)") }
        }
        let duration = s.resolved.duration
        var start = double(args["start"]) ?? s.playhead
        var end = double(args["end"]) ?? (start + (kind == .image ? EditorSession.stillSeconds : source.duration))
        let whole = (args["whole_video"] as? Bool) == true
        if whole { start = 0; end = duration }
        start = max(0, min(start, duration)); end = min(max(end, start + 0.1), max(duration, start + 0.1))

        // Where it goes on the frame.
        var transform = EditorSession.defaultTransform(source, kind: kind, canvas: s.video.canvas)
        let aspect = source.pixelWidth > 0 ? Double(source.pixelHeight) / Double(source.pixelWidth) : 9.0 / 16
        if let raw = args["position"] as? String {
            guard let place = Placement(rawValue: raw) else { throw Failure("Unknown position \(raw).") }
            transform = place.transform(scale: double(args["scale"]) ?? 0.15, aspect: aspect, canvas: s.video.canvas)
        } else if let scale = double(args["scale"]) {
            transform = Placement.center.transform(scale: scale, aspect: aspect, canvas: s.video.canvas)
        }

        // A whole-video item stays at fixed times; otherwise it's attached to the words, like a drop.
        let anchorStart: Anchor = whole ? .absolute(start) : s.resolved.anchor(at: start)
        let anchorEnd = anchorStart.shifted(by: end - start)
        var item = Item(start: anchorStart, end: anchorEnd, content: .media(source.id, speechLocked: false), transform: transform)
        if let v = double(args["volume"]) { item.volume = abs(v - 1) < 0.005 ? nil : min(Segment.maxVolume, max(0, v)) }
        let layerKind = EditorSession.layerKind(for: kind, length: source.duration)
        if layerKind == .music { item.duck = AudioEnvelope.defaultDuck }

        var ops: [EditOperation] = []
        if s.project.source(source.id) == nil { ops.append(.addSource(source)) }
        let span = TimeRange(start, end)
        // A free layer of that kind, or a new one.
        let layerID: LayerID
        if let free = s.resolved.freeLayer(layerKind, during: span) {
            layerID = free
        } else {
            let layer = Layer(name: EditorSession.newLayerName(layerKind), kind: layerKind)
            ops.append(.addLayer(s.videoID, layer))
            layerID = layer.id
        }
        ops.append(.insertItem(s.videoID, layerID, item))
        s.perform(ops, label: "Add \(source.name)")
        return ["id": item.id.uuid.uuidString, "start": round(start), "end": round(end),
                "x": round(transform.x), "y": round(transform.y), "scale": round(transform.scale)]
    }

    private static func makeAnimation(_ args: [String: Any], session s: EditorSession) async throws -> Any {
        guard let request = (args["request"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !request.isEmpty else {
            throw Failure("Say what the animation should show.")
        }
        let duration = s.resolved.duration
        guard let start = double(args["start"]), let end = double(args["end"]), start >= 0, start < duration else {
            throw Failure("Give start and end in seconds, inside the video (0–\(round(duration)) s).")
        }
        let stop = min(end, duration, start + AnimationBrief.maxDuration)
        guard stop - start >= 1 else { throw Failure("An animation needs at least 1 s (end after start).") }
        let (placement, style) = try animationChoices(args)
        let versions = (args["versions"] as? NSNumber)?.intValue ?? 1
        guard (1...3).contains(versions) else { throw Failure("versions is 1, 2 or 3.") }
        let id: ItemID
        do {
            id = try await s.makeAnimation(request: request, range: TimeRange(start, stop),
                                          placement: placement ?? .over, style: style ?? s.animationStyle,
                                          versions: versions, stock: args["stock"] as? String)
        } catch let e as Failure { throw e } catch { throw Failure(error.localizedDescription) }
        guard let item = s.video.item(id)?.item, let t = s.resolved.itemTimes[id] else { throw Failure("The animation was made but then removed.") }
        return ["id": id.uuid.uuidString, "label": TimelineData.label(for: item, project: s.project),
                "start": round(t.start), "end": round(t.end), "cost_usd": round(item.animation?.cost ?? 0),
                "versions": item.animation?.versions?.count ?? 1]
    }

    private static func planAnimations(_ args: [String: Any], session s: EditorSession) async throws -> Any {
        guard s.hasWords else { throw Failure("There's no transcript to plan from yet.") }
        let guidance = (args["guidance"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let plan: (entries: [AnimationPlan.Entry], cost: Double)
        do { plan = try await s.askForAnimationPlan(guidance: guidance) } catch { throw Failure(error.localizedDescription) }
        guard !plan.entries.isEmpty else { throw Failure("The plan came back empty. Try other guidance.") }
        var draft = AnimationPlanDraft()
        draft.guidance = guidance
        draft.entries = plan.entries
        draft.cost = plan.cost
        s.animationPlan = draft
        s.animationPlanShown = true
        return ["shown_to_user": true, "cost_usd": round(plan.cost), "style": s.animationStyle.name,
                "animations": plan.entries.map { e -> [String: Any] in
                    var row: [String: Any] = ["start": round(e.start), "end": round(e.end), "placement": e.placement.key, "request": e.request]
                    if !e.stock.isEmpty { row["stock"] = e.stock }
                    if e.marker != nil { row["from_marker"] = true }
                    return row
                }]
    }

    private static func changeAnimation(_ args: [String: Any], session s: EditorSession) async throws -> Any {
        guard let id = (args["id"] as? String).flatMap(itemID), let item = s.video.item(id)?.item else {
            throw Failure("Unknown item id. Use the ids from get_overview.")
        }
        guard let info = item.animation else { throw Failure("That item isn't an AI animation.") }
        if let number = (args["version"] as? NSNumber)?.intValue {
            let count = info.versions?.count ?? 1
            guard (1...count).contains(number) else { throw Failure("This animation has \(count) version\(count == 1 ? "" : "s").") }
            s.useAnimationVersion(id, number - 1)
            return ["id": id.uuid.uuidString, "version": number, "label": TimelineData.label(for: s.video.item(id)?.item ?? item, project: s.project)]
        }
        let change = (args["change"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let (placement, style) = try animationChoices(args)
        guard !(change ?? "").isEmpty || placement != nil || style != nil else {
            throw Failure("Say what to change, or give a new placement or style.")
        }
        do {
            _ = try await s.remakeAnimation(id, change: (change ?? "").isEmpty ? nil : change, placement: placement, style: style)
        } catch { throw Failure(error.localizedDescription) }
        return ["id": id.uuid.uuidString, "cost_usd": round(s.video.item(id)?.item.animation?.cost ?? 0)]
    }

    /// The placement and style named in a tool call (nil = not given).
    private static func animationChoices(_ args: [String: Any]) throws -> (AnimationPlacement?, AnimationStyle?) {
        var placement: AnimationPlacement?
        if let p = args["placement"] as? String {
            guard let parsed = AnimationPlacement(key: p) else { throw Failure("placement is one of: " + AnimationPlacement.allCases.map { "\"\($0.key)\"" }.joined(separator: ", ") + ".") }
            placement = parsed
        }
        var style: AnimationStyle?
        if let name = args["style"] as? String, !name.isEmpty {
            guard let found = AnimationStyleStore.shared.style(named: name) else {
                throw Failure("No animation style called \"\(name)\". The styles are: \(AnimationStyleStore.shared.styles.map(\.name).joined(separator: ", ")).")
            }
            style = found
        }
        return (placement, style)
    }

    private static func addBroll(_ args: [String: Any], session s: EditorSession) async throws -> Any {
        guard let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespaces), !query.isEmpty else {
            throw Failure("Say what the clip should show, e.g. \"snowy street\".")
        }
        let duration = s.resolved.duration
        guard let start = double(args["start"]), let end = double(args["end"]), start >= 0, start < duration else {
            throw Failure("Give start and end in seconds, inside the video (0–\(round(duration)) s).")
        }
        let length = min(end, duration) - start
        guard length >= 1 else { throw Failure("A cut-away needs at least 1 s (end after start).") }
        guard BrollSearch.hasAnyKey else {
            throw Failure("There's no Pixabay or Coverr key, so B-roll can't be searched. The user can add one in Settings ▸ API Keys.")
        }
        let portrait = s.wantsPortraitBroll
        let results: [BrollSearch.Result]
        do { results = try await s.pausingAgent { try await BrollSearch.search(query, portrait: portrait) } }
        catch { throw Failure("B-roll search failed: \(error.localizedDescription)") }

        // Claude looks at a still of each candidate and picks (or turns them all down). Without
        // an Anthropic key (an outside agent over MCP), the most relevant long-enough clip.
        var clip: BrollSearch.Result?
        var why: String?
        let candidates = BrollChooser.candidates(results, seconds: length, portrait: portrait)
        if let anthropic = AssistantClient.testURL != nil ? "test" : APIKeyStore.key, !candidates.isEmpty {
            let stills = await s.pausingAgent { await BrollChooser.stills(for: candidates) }
            let shown = zip(candidates, stills).compactMap { c, still in still.map { (c, $0) } }
            if !shown.isEmpty {
                let said = s.spokenText(around: TimeRange(start, start + length))
                let sent = shown.map { c, still in
                    BrollChooser.Candidate(still: still, about: "\(c.credit.title) (\(c.source.name), \(Int(c.duration)) s)")
                }
                let choice: BrollChooser.Choice
                do {
                    choice = try await s.pausingAgent {
                        try await BrollChooser(apiKey: anthropic).choose(sent, shot: query, said: said, portrait: portrait)
                    }
                } catch { throw Failure("Couldn't look at the clips: \(error.localizedDescription)") }
                s.assistant.addCost(choice.cost)
                guard let n = choice.index else {
                    throw Failure("\(shown.count == 1 ? "The only clip for \"\(query)\" didn't fit" : "None of the \(shown.count) clips for \"\(query)\" fit") (\(choice.reason)). Try other words, or skip this cut-away.")
                }
                clip = shown[n - 1].0
                why = choice.reason
            }
        }
        if clip == nil { clip = BrollSearch.pick(results, seconds: length, portrait: portrait) }
        guard let clip else { throw Failure("No clips found for \"\(query)\". Try other words.") }

        let before = Set(s.video.layers.flatMap(\.items).map(\.id))
        do { try await s.insertBroll(clip, at: start, length: length) }
        catch { throw Failure("Couldn't download the clip: \(error.localizedDescription)") }
        guard let item = s.video.layers.flatMap(\.items).first(where: { !before.contains($0.id) }),
              let span = s.resolved.itemTimes[item.id] else { throw Failure("Couldn't add the clip.") }
        if clip.source == .coverr { Task { await CoverrSearch.reportUse(clip.sourceID) } }
        var out: [String: Any] = ["id": item.id.uuid.uuidString, "start": round(span.start), "end": round(span.end),
                                  "clip": clip.credit.title, "source": clip.source.name, "clip_seconds": round(clip.duration)]
        if let why { out["why"] = why }
        return out
    }

    private static func addTitle(_ args: [String: Any], session s: EditorSession) throws -> Any {
        guard let text = args["text"] as? String, !text.isEmpty else { throw Failure("A title needs text.") }
        var look: TitleStyle?
        if let style = args["style"] as? String {
            guard let found = TitleLibrary.style(named: style) else { throw Failure("Unknown style \(style).") }
            look = found
        }
        let animation = try (args["animation"] as? String).map(findAnimation)
        let start = double(args["start"]) ?? s.playhead
        s.selection = .none
        s.seek(to: start)
        s.addTitle(text: text, style: look)
        guard case .item(let id) = s.selection, let original = s.video.item(id)?.item else { throw Failure("Couldn't add the title.") }
        var item = original
        if let end = double(args["end"]) { item.end = endAnchor(end, after: item.start, session: s) }
        if let animation { item.animateIn = animation.animateIn; item.animateOut = animation.animateOut }
        if item != original { s.updateItem(item, label: "Change title") }
        return ["id": id.uuid.uuidString, "time": s.resolved.itemTimes[id].map { [round($0.start), round($0.end)] } ?? []]
    }

    /// An end anchor at `end` seconds, of the same kind as the start (same word, or fixed).
    private static func endAnchor(_ end: Double, after start: Anchor, session s: EditorSession) -> Anchor {
        switch start {
        case .word(let id, let edge, let offset):
            let startTime = s.resolved.resolve(start)
            return .word(id, edge: edge, offset: offset + max(0.1, end - startTime))
        case .absolute(let t): return .absolute(max(t + 0.1, end))
        }
    }

    private static func updateItem(_ args: [String: Any], session s: EditorSession) throws -> Any {
        guard let raw = args["id"] as? String, let id = itemID(raw), var (item, layer) = s.video.item(id) else {
            throw Failure("Unknown item id. Use the ids from get_overview.")
        }
        let original = item
        let length = (s.resolved.itemTimes[id] ?? TimeRange(0, 0)).duration
        if let start = double(args["start"]) {
            item.start = s.resolved.anchor(at: max(0, start), keepingKindOf: item.start)
            item.end = endAnchor(double(args["end"]) ?? start + length, after: item.start, session: s)
        } else if let end = double(args["end"]) {
            item.end = endAnchor(end, after: item.start, session: s)
        }
        let aspect: Double = {
            if case .media(let sid, _) = item.content, let src = s.project.source(sid), src.pixelWidth > 0 {
                return Double(src.pixelHeight) / Double(src.pixelWidth)
            }
            return 9.0 / 16
        }()
        if let raw = args["position"] as? String {
            guard let place = Placement(rawValue: raw) else { throw Failure("Unknown position \(raw).") }
            item.transform = place.transform(scale: double(args["scale"]) ?? item.transform.scale, aspect: aspect, canvas: s.video.canvas)
        } else if let scale = double(args["scale"]) {
            item.transform.scale = scale
        }
        if let x = double(args["x"]) { item.transform.x = x }
        if let y = double(args["y"]) { item.transform.y = y }
        if let text = args["text"] as? String, case .title(_, let style) = item.content { item.content = .title(text: text, style: style) }
        if let v = double(args["volume"]) { item.volume = abs(v - 1) < 0.005 ? nil : min(Segment.maxVolume, max(0, v)) }
        if let name = args["animation"] as? String {
            guard item.titleLook != nil else { throw Failure("Only titles have a text animation.") }
            let template = try findAnimation(name)
            item.animateIn = template.animateIn
            item.animateOut = template.animateOut
        }
        if let name = args["layout"] as? String {
            guard s.canUseLayout(item) else { throw Failure("layout is for a camera or other video on a layer.") }
            guard let layout = CameraLayoutLibrary.layout(named: name) else {
                throw Failure("No layout called \"\(name)\". They are: \(CameraLayoutLibrary.all.map(\.name).joined(separator: ", ")).")
            }
            item = layout.apply(to: item, aspect: s.pictureAspect(item), canvas: s.video.canvas)
        }
        if let name = args["caption_style"] as? String {
            guard case .captions(var c) = item.content else { throw Failure("caption_style is for captions items.") }
            c.style = try findCaptionStyle(name)
            item.content = .captions(c)
        }
        var stack: EditOperation.StackMove?
        if let raw = args["stack"] as? String {
            guard let choice = StackChoice(rawValue: raw) else { throw Failure("Unknown stack \(raw).") }
            guard layer.kind.isAudio == false else { throw Failure("Sounds aren't drawn, so they have no stacking.") }
            stack = choice.move
        }
        if item != original { s.updateItem(item, label: "Change \(item.label)") }
        if let stack { s.moveLayer(layer.id, stack) }
        var result: [String: Any] = ["id": raw, "time": s.resolved.itemTimes[id].map { [round($0.start), round($0.end)] } ?? []]
        // Its layer's place, front first, as get_overview lists them.
        if let i = s.video.layers.firstIndex(where: { $0.id == layer.id }) { result["layer_from_front"] = s.video.layers.count - 1 - i }
        return result
    }

    /// A text animation from the library by name (any case).
    private static func findAnimation(_ name: String) throws -> TextAnimationTemplate {
        guard let t = TextAnimationLibrary.template(named: name) else {
            throw Failure("No text animation called \"\(name)\". They are: \(TextAnimationLibrary.all.map(\.name).joined(separator: ", ")).")
        }
        return t
    }

    /// A caption style from the library by name (any case).
    private static func findCaptionStyle(_ name: String) throws -> CaptionStyle {
        guard let style = CaptionLibrary.all.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw Failure("No caption style called \"\(name)\". They are: \(CaptionLibrary.all.map(\.name).joined(separator: ", ")).")
        }
        return style
    }

    /// update_item's stack values.
    private enum StackChoice: String, CaseIterable {
        case forward, back, front = "to_front", toBack = "to_back"
        var move: EditOperation.StackMove {
            switch self {
            case .forward: .forward
            case .back: .backward
            case .front: .toFront
            case .toBack: .toBack
            }
        }
    }

    // MARK: Export

    /// export_video: starts File ▸ Export without the panel.
    private static func exportVideo(_ args: [String: Any], session s: EditorSession) throws -> Any {
        // Translated subtitles: checked first, so a wrong language is refused before anything starts.
        var codes: [String]?
        if let given = args["subtitle_languages"] as? [String] {
            for code in given where SubtitleLanguage.choice(code) == nil {
                throw Failure("\(code) isn't a language code. Use two-letter ISO 639-1 codes, e.g. \(SubtitleLanguage.choices(spoken: SpokenLanguages.current).map { "\($0.code) (\($0.name))" }.joined(separator: ", ")).")
            }
            if !given.isEmpty, APIKeyStore.key == nil { throw Failure(Translator.Failure.noKey.localizedDescription) }
            codes = given
        }
        if let name = args["video"] as? String {
            let video = try findVideo(name, in: s)
            if video.id != s.videoID { s.switchVideo(video.id) }
        }
        if let blocker = s.exportBlocker { throw Failure(blocker + " Try again when it's finished.") }
        let file: URL
        if let path = args["file"] as? String, !path.isEmpty {
            file = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard ["mp4", "mov"].contains(file.pathExtension.lowercased()) else { throw Failure("The file must end in .mp4 or .mov.") }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path, isDirectory: &isFolder), isFolder.boolValue else {
                throw Failure("The folder \(file.deletingLastPathComponent().path) doesn't exist.")
            }
            guard !FileManager.default.fileExists(atPath: file.path) else {
                throw Failure("\(file.path) already exists, and exports never overwrite. Choose another name.")
            }
        } else {
            // As the Export panel suggests: "My talk.mp4", or "My talk - Short 1.mp4" for a Short.
            let base = s.suggestedExportName
            var n = 1
            var candidate: URL
            repeat {
                candidate = URL.moviesDirectory.appending(path: (n == 1 ? base : "\(base) \(n)") + ".mp4")
                n += 1
            } while FileManager.default.fileExists(atPath: candidate.path)
            file = candidate
        }
        let codec: ExportCodec = (args["format"] as? String) == "hevc" ? .hevc : .h264
        // Default: the languages the video has translated captions in (their files always came along).
        let wanted = codes.map(Set.init) ?? SubtitleTranslations.captionLanguages(of: s.video)
        let languages = wanted.sorted().compactMap(SubtitleLanguage.choice)
        s.export(to: file, codec: codec, subtitles: (args["subtitles"] as? Bool) ?? true, languages: languages)
        guard s.exportJob.isRunning else { throw Failure(s.exportBlocker ?? "The export couldn't start.") }
        return ["started": true, "video": s.video.name, "file": file.path, "duration": round(s.resolved.duration),
                "next": "Call get_export (e.g. with wait: 30) until it's finished."]
    }

    /// get_export: the running or last export.
    private static func exportStatus(_ s: EditorSession, wait: Double) async -> Any {
        // Wait (in short steps, so the app stays responsive) while it runs.
        let until = Date().addingTimeInterval(min(max(0, wait), 50))
        await s.pausingAgent {
            while s.exportJob.isRunning, Date() < until { try? await Task.sleep(for: .milliseconds(250)) }
        }
        guard let file = s.exportJob.file else { return ["state": "none", "note": "Nothing has been exported in this project since it opened."] }
        if let progress = s.exportJob.progress {
            return ["state": "running", "file": file.path, "progress": round(progress)]
        }
        switch s.exportJob.ended {
        case (true, _)?:
            var result: [String: Any] = ["state": "finished", "file": file.path]
            if let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber {
                result["size_mb"] = round(bytes.doubleValue / 1_000_000)
            }
            let extras = ["srt", "en.srt"].map { file.deletingPathExtension().appendingPathExtension($0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.path)
            if !extras.isEmpty { result["subtitles"] = extras }
            return result
        case (false, let error)?:
            return ["state": "failed", "file": file.path, "error": error ?? "Unknown error"]
        case nil:
            return ["state": "running", "file": file.path, "progress": 0]
        }
    }

    // MARK: Projects

    /// list_projects: what's on the home screen, with links and each project's videos.
    private static func listProjects(_ s: EditorSession) -> [[String: Any]] {
        ProjectLink.knownProjects().compactMap { url -> [String: Any]? in
            guard let project = try? ProjectStore.load(from: url) else { return nil }
            let isOpen = s.isProject(at: url)
            let videos = project.videos.map { v -> [String: Any] in
                ["name": v.name, "kind": v.kind == .short ? "short" : "long-form",
                 "duration": round(ResolvedVideo(project: project, video: v).duration)]
            }
            return ["name": url.deletingPathExtension().lastPathComponent, "open": isOpen,
                    "link": ProjectLink.make(package: url, id: project.id), "path": url.path, "videos": videos]
        }
    }

    /// open_project: opens another project (or another video of it) in the window.
    private static func openProject(_ args: [String: Any], session s: EditorSession) throws -> Any {
        guard let app = AgentServer.shared.app else { throw Failure("The app isn't ready.") }
        let found: (package: URL, video: String?)
        switch ProjectLink.find(args["project"] as? String ?? "") {
        case .success(let f): found = f
        case .failure(let f): throw Failure(f.message)
        }
        let isOpen = s.isProject(at: found.package)
        if !isOpen {
            // Switching projects in the middle of an export or a recording would lose it.
            if let busy = s.busyWithFiles {
                throw Failure("The open project is busy (\(busy)). Try again when it's finished.")
            }
            app.open(found.package)
            guard app.session !== s else { throw Failure(s.lastError ?? "Couldn't open the project.") }
        }
        app.showingHome = false
        let opened = app.session
        if let name = (args["video"] as? String) ?? found.video {
            let video = try findVideo(name, in: opened)
            if video.id != opened.videoID { opened.switchVideo(video.id) }
        }
        return ["project": opened.project.name, "open": opened.video.name,
                "videos": opened.project.videos.map(\.name), "duration": round(opened.resolved.duration)]
    }

    /// A video of the project by name (any case; a unique part of the name is enough).
    private static func findVideo(_ name: String, in s: EditorSession) throws -> Video {
        let wanted = name.lowercased()
        if let exact = s.project.videos.first(where: { $0.name.lowercased() == wanted }) { return exact }
        let partial = s.project.videos.filter { $0.name.lowercased().contains(wanted) }
        guard partial.count == 1 else {
            throw Failure("No single video called \"\(name)\". The videos are: \(s.project.videos.map(\.name).joined(separator: ", ")).")
        }
        return partial[0]
    }

    /// Stretches from tool arguments (word numbers or seconds) as timeline times of `r`'s video.
    private static func stretches(_ args: [String: Any], in r: ResolvedVideo, project: Project, name: String) throws -> [TimeRange] {
        // Word numbers are those get_transcript lists: on a voiceover video, the voiceover's.
        let times: [TimeRange?] = r.video.hasVoiceover(in: project)
            ? r.voiceoverWords(project: project).map(\.time)
            : r.keptWords.map { r.wordTimes[$0] }
        var ranges: [TimeRange] = []
        for stretch in args["stretches"] as? [[String: Any]] ?? [] {
            if let a = (stretch["from_word"] as? NSNumber)?.intValue, let b = (stretch["to_word"] as? NSNumber)?.intValue {
                guard times.indices.contains(a), times.indices.contains(b), a <= b,
                      let start = times[a]?.start, let end = times[b]?.end else {
                    throw Failure("Word numbers must be between 0 and \(times.count - 1) (from get_transcript of \(name)), from ≤ to.")
                }
                ranges.append(TimeRange(start, end))
            } else if let from = double(stretch["from"]), let to = double(stretch["to"]), to > from {
                ranges.append(TimeRange(from, to))
            } else {
                throw Failure("Each stretch needs from_word/to_word or from/to.")
            }
        }
        guard !ranges.isEmpty else { throw Failure("Give at least one stretch.") }
        return ranges
    }

    private static func insertClips(_ args: [String: Any], session s: EditorSession) throws -> Any {
        let ranges = try stretches(args, in: s.resolved, project: s.project, name: s.video.name)
        let at = max(0, min(double(args["at"]) ?? 0, s.resolved.duration))
        // Each copy's length (what the video plays in that stretch), measured before the edit.
        let lengths = ranges.map { Clips.pieces($0, from: s.resolved).reduce(0) { $0 + $1.range.duration } }
        let ops = Clips.insertOperations(ranges, at: at, video: s.videoID, project: s.project)
        guard !ops.isEmpty else { throw Failure("Those stretches are empty.") }
        s.perform(ops, label: ranges.count == 1 ? "Insert copy" : "Insert \(ranges.count) copies")
        // The copies play one after another from `at`.
        var t = at, placed: [[NSDecimalNumber]] = []
        for length in lengths where length > 0 {
            placed.append([round(t), round(t + length)])
            t += length
        }
        return ["copies": placed, "total_seconds": round(t - at), "duration": round(s.resolved.duration)]
    }

    private static func createShort(_ args: [String: Any], session s: EditorSession) throws -> Any {
        let source = try (args["from_video"] as? String).map { try findVideo($0, in: s) }
            ?? s.project.videos.first { $0.kind == .longForm } ?? s.video
        let ranges = try stretches(args, in: ResolvedVideo(project: s.project, video: source), project: s.project, name: source.name)
        guard let id = s.newShort(ranges: ranges, name: args["name"] as? String, from: source.id),
              let short = s.project.video(id) else { throw Failure("Couldn't make the Short.") }
        return ["short": short.name, "duration": round(s.resolved.duration), "stretches": ranges.count]
    }

    private static func cut(_ args: [String: Any], session s: EditorSession) throws -> Any {
        if (args["voiceover"] as? Bool) == true { return try cutVoiceover(args, session: s) }
        let before = s.resolved.duration
        if let a = args["from_word"] as? Int, let b = args["to_word"] as? Int {
            // get_transcript numbers a voiceover video's voiceover words, not the footage's.
            guard !s.video.hasVoiceover(in: s.project) else {
                throw Failure("This video's speech is a voiceover, and get_transcript's word numbers are the voiceover's. Use cut with voiceover: true to take words out of the voiceover, or from/to (seconds) to cut footage.")
            }
            let words = s.resolved.keptWords
            guard words.indices.contains(a), words.indices.contains(b), a <= b else {
                throw Failure("Word numbers must be between 0 and \(words.count - 1), from ≤ to.")
            }
            s.perform(.deleteWords(s.videoID, from: words[a], through: words[b]), label: "Cut words")
        } else if let from = double(args["from"]), let to = double(args["to"]), to > from {
            s.perform(.deleteRange(s.videoID, TimeRange(from, to)), label: "Cut")
        } else {
            throw Failure("Give from/to (seconds) or from_word/to_word.")
        }
        return ["removed_seconds": round(before - s.resolved.duration), "duration": round(s.resolved.duration)]
    }

    /// cut with voiceover: true: takes words (or a stretch of time) out of the voiceover,
    /// leaving a silence; the scenes aren't touched.
    private static func cutVoiceover(_ args: [String: Any], session s: EditorSession) throws -> Any {
        let layers = s.video.voiceoverLayers(in: s.project)
        guard !layers.isEmpty else { throw Failure("This video has no voiceover.") }
        let range: TimeRange
        if let a = args["from_word"] as? Int, let b = args["to_word"] as? Int {
            let words = s.resolved.voiceoverWords(project: s.project)
            guard words.indices.contains(a), words.indices.contains(b), a <= b else {
                throw Failure(words.isEmpty ? "The voiceover isn't transcribed yet."
                              : "Voiceover word numbers must be between 0 and \(words.count - 1), from ≤ to.")
            }
            range = TimeRange(words[a].time.start, words[b].time.end)
        } else if let from = double(args["from"]), let to = double(args["to"]), to > from {
            range = TimeRange(from, to)
        } else {
            throw Failure("Give from/to (seconds) or from_word/to_word (voiceover word numbers from get_transcript).")
        }
        let ops = layers.flatMap { s.resolved.cutLayer($0, range: range) }
        guard !ops.isEmpty else { throw Failure("There's no voiceover there.") }
        s.perform(ops, label: "Cut from the voiceover")
        return ["silenced": ["start": round(range.start), "end": round(range.end)]]
    }

    private static func insertCombo(_ args: [String: Any], session s: EditorSession) throws -> Any {
        let name = (args["name"] as? String ?? "").lowercased()
        guard let combo = ComboStore.shared.combos.first(where: { $0.name.lowercased() == name })
                ?? ComboStore.shared.combos.first(where: { $0.name.lowercased().contains(name) }) else {
            throw Failure("No combo called \"\(args["name"] ?? "")\". See list_library.")
        }
        if let from = double(args["from"]), let to = double(args["to"]), to > from {
            s.selection = .range(TimeRange(from, to))
        } else {
            s.selection = .none
            s.seek(to: double(args["at"]) ?? s.playhead)
        }
        s.insertCombo(combo.id)
        return ["inserted": combo.name, "selected": s.selectedItemIDs.map(\.uuid.uuidString)]
    }

    /// The background around a phone's screen or a narrow window (REC-012), for the whole video.
    private static func setBackground(_ args: [String: Any], session s: EditorSession) throws -> Any {
        guard let text = args["background"] as? String, let background = SceneBackground(key: text) else {
            throw Failure("background is paper, blurred, black, or a colour as #RRGGBB.")
        }
        s.setBackground(background)
        let shown = s.video.spine.contains { piece in s.project.source(piece.source).map(s.showsBackground) ?? false }
        return ["background": s.video.shownBackground.key,
                "note": shown ? "Shown around the phone or window scenes in this video."
                              : "Set, but no scene in this video is a phone's screen or a narrow window yet, so it doesn't show."]
    }

    private static func setScene(_ args: [String: Any], session s: EditorSession) async throws -> Any {
        guard let at = double(args["at"]), let placed = s.scenePiece(at: at) else { throw Failure("No scene at that time.") }
        let id = placed.segment.id
        if let z = double(args["zoom"]) {
            s.setSceneZoom(id, z <= 1.001 ? nil : Zoom(amount: min(2, z), easeSeconds: EditorSession.defaultZoom.easeSeconds))
        }
        if let v = double(args["volume"]) { s.setSceneVolume(id, v) }

        // Colour (FX-002): reset, then neutralise, then the given values on top.
        let fields: [(String, WritableKeyPath<ColorAdjust, Double>)] = [
            ("temperature", \.temperature), ("tint", \.tint), ("exposure", \.exposure), ("contrast", \.contrast), ("saturation", \.saturation)]
        let wantsColour = (args["neutralise_colour"] as? Bool) == true || (args["reset_colour"] as? Bool) == true
            || fields.contains { args[$0.0] != nil }
        if wantsColour {
            guard let source = s.project.source(placed.segment.source), !source.isBlank, source.kind != .audio else {
                throw Failure("This scene has no picture to colour.")
            }
            if (args["reset_colour"] as? Bool) == true { s.setSceneColor(id, nil, label: "Reset colour") }
            if (args["neutralise_colour"] as? Bool) == true {
                guard await s.neutralise(id) != nil else { throw Failure("Couldn't measure this scene's colour (is its file missing?).") }
            }
            if fields.contains(where: { args[$0.0] != nil }) {
                var color = s.video.spine.first { $0.id == id }?.color ?? ColorAdjust()
                for (name, key) in fields { if let v = double(args[name]) { color[keyPath: key] = v } }
                s.setSceneColor(id, color)
            }
        }
        let now = s.video.spine.first { $0.id == id }
        if (args["colour_for_recording"] as? Bool) == true, let now { s.setRecordingColor(now.source, now.color) }

        var result: [String: Any] = ["scene_start": round(s.resolved.sceneTime(of: placed.index).start)]
        if let c = now?.color { result["colour"] = colourDescription(c) }
        return result
    }

    /// A scene's colour for get_overview and set_scene (only the changed values).
    static func colourDescription(_ c: ColorAdjust) -> [String: Double] {
        var d: [String: Double] = [:]
        if c.temperature != 0 { d["temperature"] = c.temperature }
        if c.tint != 0 { d["tint"] = c.tint }
        if c.exposure != 0 { d["exposure"] = c.exposure }
        if c.contrast != 0 { d["contrast"] = c.contrast }
        if c.saturation != 0 { d["saturation"] = c.saturation }
        return d
    }

    /// zoom: a zoom on a stretch of words or time only (QUICK-003).
    private static func zoomStretch(_ args: [String: Any], session s: EditorSession) throws -> Any {
        let range = try stretch(args, session: s)
        let amount = double(args["amount"]) ?? EditorSession.defaultZoom.amount
        let zoom = amount <= 1.001 ? nil : Zoom(amount: min(2, amount), easeSeconds: EditorSession.defaultZoom.easeSeconds)
        s.perform(.setRangeZoom(s.videoID, range, zoom), label: zoom == nil ? "Remove zoom" : "Zoom \(EditorSession.zoomName(zoom!.amount))")
        return ["from": round(range.start), "to": round(range.end), "zoom": zoom?.amount ?? 1]
    }

    /// save_to_library: renders a stretch into the library in the background (LIB-004).
    private static func saveToLibrary(_ args: [String: Any], session s: EditorSession) throws -> Any {
        let range = try stretch(args, session: s)
        guard range.duration > 0.1 else { throw Failure("That stretch is too short to save.") }
        if let blocker = s.saveToLibraryBlocker { throw Failure(blocker) }
        let name = EditorSession.safeFileName(args["name"] as? String ?? s.suggestedClipName(for: range))
        guard !name.isEmpty else { throw Failure("Give the clip a name.") }
        s.saveToLibrary(range, name: name)
        return ["saving": name, "from": round(range.start), "to": round(range.end),
                "note": "Rendering in the background; it appears in list_library as \(name) when it's done."]
    }

    /// get_script / set_script: the teleprompter script (REC-011), kept in the project's package.
    private static func script(_ name: String, _ args: [String: Any], session s: EditorSession) throws -> Any {
        guard let package = s.packageURL else { throw Failure("The project isn't saved yet, so it has no script.") }
        let prompter = s.recorder.prompter
        prompter.attach(to: package)
        let old = prompter.text
        if name == "set_script" {
            guard let text = args["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure("Give the script's text.")
            }
            prompter.setText(text)
            prompter.backToStart()
            return ["words": prompter.script.words.count, "sentences": prompter.script.chunks.count,
                    "reading_minutes": round(Double(prompter.script.words.count) / 140), "previous_script": old]
        }
        return ["script": old, "words": prompter.script.words.count,
                "reading_minutes": round(Double(prompter.script.words.count) / 140)]
    }

    /// A stretch of the open video from from_word/to_word (word numbers from get_transcript)
    /// or from/to (seconds).
    private static func stretch(_ args: [String: Any], session s: EditorSession) throws -> TimeRange {
        let range: TimeRange
        if let a = args["from_word"] as? Int, let b = args["to_word"] as? Int {
            guard !s.video.hasVoiceover(in: s.project) else {
                throw Failure("This video's speech is a voiceover: give from/to in seconds (the voiceover's word times from get_transcript).")
            }
            let words = s.resolved.keptWords
            guard words.indices.contains(a), words.indices.contains(b), a <= b,
                  let start = s.resolved.wordTimes[words[a]]?.start, let end = s.resolved.wordTimes[words[b]]?.end else {
                throw Failure("Word numbers must be between 0 and \(words.count - 1), from ≤ to.")
            }
            range = TimeRange(start, end)
        } else if let from = double(args["from"]), let to = double(args["to"]), to > from, from < s.resolved.duration {
            range = TimeRange(max(0, from), min(to, s.resolved.duration))
        } else {
            throw Failure("Give from_word/to_word or from/to (seconds).")
        }
        return range
    }

    private static func addCaptions(_ args: [String: Any], session s: EditorSession) throws -> Any {
        var language: Language?
        if let code = args["translate_to"] as? String {
            guard let l = SubtitleLanguage.choice(code)?.spoken else { throw Failure("\(code) isn't a language code. Use a two-letter ISO 639-1 code, e.g. en, cs, es.") }
            language = l
        }
        let style = try (args["style"] as? String).map(findCaptionStyle)
        if (args["whole_video"] as? Bool) == true {
            s.addCaptionsToWholeVideo(translateTo: language, style: style)
        } else if let from = double(args["from"]), let to = double(args["to"]) {
            // The voiceover's words when the transcript shows a voiceover, else the scenes'.
            guard to > from, s.addCaptions(between: TimeRange(from, to), translateTo: language, style: style)
            else { throw Failure("No words between those times.") }
        } else {
            throw Failure("Give from/to (seconds) or whole_video.")
        }
        return ["ok": true]
    }
}

extension Video {
    /// The spine pieces of each scene, in order.
    var sceneRanges: [Range<Int>] {
        var scenes: [Range<Int>] = []
        var i = 0
        while i < spine.count {
            let r = scene(containing: i)
            scenes.append(r)
            i = max(r.upperBound, i + 1)
        }
        return scenes
    }
}
