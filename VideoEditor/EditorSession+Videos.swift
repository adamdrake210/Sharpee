import Foundation
import EditorCore

/// The project's videos (PROJ-001): the long-form plus Shorts. One is open in the editor at a
/// time; the toolbar's project menu switches between them.
extension EditorSession {
    var videos: [Video] { project.videos }

    /// Opens another video of the project in the editor (transcript, timeline and preview).
    func switchVideo(_ id: VideoID) {
        guard id != videoID, project.video(id) != nil else { return }
        playback?.pause()
        selection = .none
        videoID = id
        playhead = 0
        projectChanged()              // the player plays the new video
        playback?.seek(to: 0)
    }

    /// A Short (vertical, 1080×1920) from the selected words or stretch of the timeline
    /// (SHORT-001), added to the project and opened. It starts centre-cropped.
    func newShortFromSelection() {
        guard let range = selectedTimeRange else {
            lastError = "Select the words (or a stretch of the timeline) the Short should play."
            return
        }
        newShort(ranges: [range])
    }

    /// A Short playing these stretches (in this order) of the current video, or of `source`,
    /// added as one undoable edit and opened.
    @discardableResult
    func newShort(ranges: [TimeRange], name: String? = nil, from source: VideoID? = nil) -> VideoID? {
        let from = source.flatMap { project.video($0) }.map { ResolvedVideo(project: project, video: $0) } ?? resolved
        let short = Shorts.make(from: from, ranges: ranges, name: name ?? Shorts.nextName(in: project),
                                captionStyle: CaptionLibrary.defaultStyle(translated: false, short: true),
                                subtitleStyle: CaptionLibrary.defaultStyle(translated: true, short: true))
        guard !short.spine.isEmpty else { lastError = "Those stretches are empty."; return nil }
        var ops: [EditOperation] = [.addVideo(short)]
        // Fast-paced (Settings ▸ General ▸ Shorts): silent pauses shortened to a sliver (measured
        // from the sound, so it's precise), then any gap still clearly long, e.g. with a breath
        // or an "ehm" in it, cut down too.
        // Not when the speech is a voiceover: the footage's own pauses aren't what's heard,
        // and cutting them would push the voiceover out of sync.
        if ShortsSettings.tightenPauses, !short.hasVoiceover(in: project) {
            let gap = ShortsSettings.longestPause
            var scratch = project
            let pauses = EditOperation.shortenPauses(short.id, longerThan: gap, to: gap)
            if ops.allSatisfy({ (try? scratch.apply($0)) != nil }), (try? scratch.apply(pauses)) != nil { ops.append(pauses) }
            ops.append(.tightenGaps(short.id, longerThan: max(0.3, gap), to: gap))
        }
        // The "End Card" combo at the end, in the same undo step (delete or rename the combo
        // to stop this).
        if let card = ComboStore.shared.combos.first(where: { $0.name == EndCard.comboName }) {
            var scratch = project
            if ops.allSatisfy({ (try? scratch.apply($0)) != nil }) {
                let end = ResolvedVideo(project: scratch, video: scratch.video(short.id)!).duration
                ops += card.fragment.pasteOperations(into: scratch, video: short.id, at: end, group: GroupID(),
                                                     comboName: card.name).ops
            }
        }
        perform(ops, label: "New Short \"\(short.name)\"")
        guard project.video(short.id) != nil else { return nil }
        switchVideo(short.id)
        // Animations from the long video are made again for the vertical frame (AI-015).
        fitAnimations(in: short.id)
        return short.id
    }

    /// Duplicate Video: an exact copy of a video in this project (one undo step), opened, to
    /// try another edit and compare. Returns the copy's ID.
    @discardableResult
    func duplicateVideo(_ id: VideoID, name: String? = nil) -> VideoID? {
        guard let original = project.video(id) else { return nil }
        var n = 1, fallback = "\(original.name) copy"
        while videos.contains(where: { $0.name == fallback }) { n += 1; fallback = "\(original.name) copy \(n)" }
        let wanted = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let copy = original.duplicated(name: wanted.isEmpty ? fallback : wanted)
        perform(.addVideo(copy), label: "Duplicate \"\(original.name)\"")
        guard project.video(copy.id) != nil else { return nil }
        switchVideo(copy.id)
        return copy.id
    }

    func renameVideo(_ id: VideoID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, project.video(id)?.name != clean else { return }
        perform(.renameVideo(id, clean), label: "Rename video")
    }

    /// Deletes a video (one undo step). The editor moves to the long-form (or the first video).
    func deleteVideo(_ id: VideoID) {
        guard videos.count > 1 else { return }
        if id == videoID, let other = videos.first(where: { $0.id != id && $0.kind == .longForm }) ?? videos.first(where: { $0.id != id }) {
            switchVideo(other.id)
        }
        perform(.deleteVideo(id), label: "Delete video")
    }
}

import SwiftUI

/// Rename Video and Delete Video (toolbar ▸ project name menu).
struct VideoPrompts: ViewModifier {
    @Bindable var session: EditorSession
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename Video", isPresented: $session.renamingVideo) {
                TextField("Name", text: $name)
                Button("Rename") { session.renameVideo(session.videoID, to: name) }
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: session.renamingVideo) { if session.renamingVideo { name = session.video.name } }
            .sheet(isPresented: $session.shortBriefShown) { ShortBriefSheet(session: session) }
            .sheet(isPresented: $session.updatingSkill) { SkillFeedbackSheet(session: session) }
            .confirmationDialog("Delete \"\(session.video.name)\"?", isPresented: $session.deletingVideo) {
                Button("Delete Video", role: .destructive) { session.deleteVideo(session.videoID) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its cuts, titles and captions go; the recordings, transcript and the other videos stay. ⌘Z brings it back.")
            }
    }
}

// MARK: - A Short made by the AI from a brief (SHORT-002, SHORT-003)

extension EditorSession {
    /// Asks Claude to make a Short from the long-form, following `brief` ("the bit about my first
    /// job, hook first"). It reads the transcript, picks the sentences and calls
    /// `create_short`; progress shows in the command bar. One undo step.
    func makeShortWithAI(brief: String, maxSeconds: Int = 60) {
        let long = videos.first { $0.kind == .longForm } ?? video
        let instruction = """
            Make a YouTube Short (vertical, at most \(maxSeconds) seconds) from the video "\(long.name)".
            The user's brief: \(brief.isEmpty ? "pick the most interesting, self-contained moment" : brief)

            If one of the user's skills is about Shorts, read it first with read_skill and follow it \
            (it overrides the advice below). Read the transcript with get_transcript (video: "\(long.name)"). Choose whole sentences that \
            make sense on their own; open with a strong hook (a stretch from later in the video may go \
            first). Keep the total under \(maxSeconds) seconds (word start times show the length). Then \
            call create_short once with the stretches as word numbers, in play order, and a short name \
            that says what it's about. Finally say in one or two sentences what you chose and why.
            """
        commandBarShown = true
        assistant.start(instruction, session: self)
    }

    /// Edits the whole open video the way one of the user's skills says (an editing template,
    /// AI-001, e.g. "Talking-head monologue"): on a copy, so their version stays as it is. Progress
    /// shows in the command bar; the edit is one undo step.
    func editWithSkill(_ skill: String) {
        let instruction = """
            Edit the whole video "\(video.name)" following the user's skill "\(skill)". First call duplicate_video \
            with the name "\(video.name) · \(skill)" so the user's version stays as it is, then read_skill "\(skill)" \
            and do every step it describes on the copy, in order. Read the whole transcript before choosing \
            anything. When a step can't be done (e.g. a combo or key is missing), skip it and carry on. \
            Finish with get_overview to check, then say briefly what you did at which times, and what \
            you skipped and why.
            """
        commandBarShown = true
        assistant.start(instruction, session: self, effort: "medium", maxRounds: AssistantRun.maxRoundsForWholeVideo)
    }

    /// Update Skill from My Changes (AI-006): the open video as the AI's "Edit Whole Video with
    /// AI" run left it (rebuilt from the audit log), and what the user has changed since. nil when no
    /// AI run made this video.
    func skillFeedback() -> (edit: SkillFeedback.AIEdit, changes: [String])? {
        // The log on disk covers earlier sessions too; without one (tests, a new project that
        // was never saved), this session's undo history has the same edits.
        var log = packageURL.map { ProjectStore.readLog(in: $0) } ?? []
        if log.isEmpty { log = editor.history }
        guard let edit = SkillFeedback.aiEdit(of: videoID, project: project, log: log) else { return nil }
        return (edit, SkillFeedback.changes(from: edit.video, to: video, project: project))
    }

}

/// New Short with AI…: what the Short should be about (SHORT-002).
struct ShortBriefSheet: View {
    @Bindable var session: EditorSession
    @State private var brief = ""
    @State private var seconds = 60
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Short with AI").font(.system(size: 15, weight: .semibold))
            Text("Describe the Short: which part, the hook, anything to leave out. The AI picks the sentences from the long-form and makes a vertical Short that follows your face.")
                .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $brief)
                .font(.system(size: 13))
                .frame(minHeight: 160, maxHeight: 320)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(Theme.controlBorder)))
                .overlay(alignment: .topLeading) {
                    if brief.isEmpty {
                        Text("e.g. the bit about my first job, start with the line about the interview")
                            .font(.system(size: 13)).foregroundStyle(.tertiary).padding(6).allowsHitTesting(false)
                    }
                }
            Picker("Length", selection: $seconds) {
                Text("Up to 30 s").tag(30); Text("Up to 45 s").tag(45); Text("Up to 60 s").tag(60); Text("Up to 90 s").tag(90)
            }
            .pickerStyle(.segmented)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Make Short") {
                    session.makeShortWithAI(brief: brief.trimmingCharacters(in: .whitespacesAndNewlines), maxSeconds: seconds)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(AssistantClient.testURL == nil && APIKeyStore.key == nil)
            }
            if AssistantClient.testURL == nil && APIKeyStore.key == nil {
                Text("Add your \(AIProvider.chosen.name) API key in Settings (⌘,) ▸ API Keys first.").font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}


/// Settings for new Shorts (Settings ▸ General ▸ Shorts): Shorts are cut tight, with hardly any
/// silence between sentences, for a quick, punchy rhythm.
@MainActor
enum ShortsSettings {
    static var tightenPauses: Bool {
        get { UserDefaults.app.object(forKey: "ShortsTightenPauses") as? Bool ?? true }
        set { UserDefaults.app.set(newValue, forKey: "ShortsTightenPauses") }
    }
    /// The longest pause left between words, in seconds.
    static var longestPause: Double {
        get { UserDefaults.app.object(forKey: "ShortsLongestPause") as? Double ?? 0.1 }
        set { UserDefaults.app.set(newValue, forKey: "ShortsLongestPause") }
    }
}

/// Settings ▸ General ▸ Shorts.
struct ShortsPacingSettings: View {
    @State private var tighten = ShortsSettings.tightenPauses
    @State private var gap = ShortsSettings.longestPause

    var body: some View {
        Section {
            Toggle("Tighten pauses in new Shorts", isOn: $tighten)
                .onChange(of: tighten) { ShortsSettings.tightenPauses = tighten }
            HStack {
                Text("Longest pause")
                Slider(value: $gap, in: 0.03...0.5, step: 0.01)
                    .onChange(of: gap) { ShortsSettings.longestPause = gap }
                Text(String(format: "%.2f s", gap)).monospacedDigit().frame(width: 52, alignment: .trailing)
            }
            .disabled(!tighten)
        } header: {
            Text("Shorts")
        } footer: {
            Text("New Shorts are cut tight: every gap between words is cut down to this, breaths and \"ehm\"s included, for a quick rhythm.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
