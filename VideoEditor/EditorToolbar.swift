import AppKit
import SwiftUI
import EditorCore

/// The unified title-bar toolbar (handoff §2), left to right:
/// library toggle · project/video switcher · Record ▾ · command field · jobs · agent ·
/// history · loudness · Export · inspector toggle.
///
/// Most items are visual placeholders until their features exist (recording, the command bar,
/// background jobs, agents, export). History is live: it lists real transactions.
struct EditorToolbar: ToolbarContent {
    @Bindable var session: EditorSession

    @Environment(AppState.self) private var app

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { app.goHome() } label: { Image(systemName: "house") }
                .help("All projects (⇧⌘H)")
                .accessibilityLabel("Projects")
        }
        ToolbarItem(placement: .navigation) {
            Button { session.libraryVisible.toggle() } label: { Image(systemName: "sidebar.left") }
                .help("Show or hide the library (⌃⌘S)")
                .accessibilityLabel("Toggle library")
        }
        ToolbarItem(placement: .navigation) {
            ProjectSwitcherButton(session: session)
        }

        // One principal item holding both views, so the toolbar keeps them together and centred.
        ToolbarItem(placement: .principal) {
            HStack(spacing: 10) {
                RecordMenu(session: session)
                // Titles (OVL-013): also T, or a style in the library.
                Button { session.addTitle() } label: { Label("Title", systemImage: "textformat").labelStyle(.titleAndIcon) }
                    .buttonStyle(.bordered).fixedSize()
                    .disabled(!session.canAddTitle)
                    .help("Add a title over the selected words, or at the playhead (T). It uses your default title style.")
                CommandField(session: session)
            }
        }
        .sharedBackgroundVisibility(.hidden)   // macOS 26: no glass capsule behind custom views

        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 16) {
                JobsIndicator(session: session)
                AgentIndicator(session: session)
            }
            .padding(.horizontal, 6)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .primaryAction) { HistoryButton(session: session) }
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 14) {
                LoudnessMeter(session: session)
                ExportButton(session: session)
            }
            .padding(.leading, 6)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .primaryAction) {
            Button { session.inspectorVisible.toggle() } label: { Image(systemName: "sidebar.right") }
                .help("Show or hide the inspector (⌥⌘I)")
                .accessibilityLabel("Toggle inspector")
        }
    }
}

/// Project name over "Long-form · 18:42 ▾". The menu switches between the project's videos
/// (the long-form and its Shorts, PROJ-001), makes a new Short, and renames the project.
struct ProjectSwitcherButton: View {
    let session: EditorSession

    var body: some View {
        Menu {
            Section("Videos") {
                ForEach(session.videos) { video in
                    Button {
                        session.switchVideo(video.id)
                    } label: {
                        let icon = video.id == session.videoID ? "checkmark" : (video.kind == .short ? "rectangle.portrait" : "rectangle")
                        Label(video.name, systemImage: icon)
                    }
                }
            }
            Button("New Short with AI…") { session.shortBriefShown = true }
                .help("Describe the Short; the AI picks the sentences from the long-form")
            Button("New Short from Selection") { session.newShortFromSelection() }
                .disabled(session.selectedTimeRange == nil)
                .help("Select words in the transcript (or a stretch of the timeline) first")
            // Editing templates (AI-001): a skill applied to the whole video, on a copy.
            Menu("Edit Whole Video with AI") {
                let skills = SkillStore.shared.skills
                if skills.isEmpty { Text("No skills yet: add one in Settings ▸ AI") }
                ForEach(skills, id: \.name) { skill in
                    Button(skill.name) { session.editWithSkill(skill.name) }
                }
            }
            .help("The AI edits a copy of this video the way one of your skills (Settings ▸ AI) says")
            Button("Update Skill from My Changes…") { session.updatingSkill = true }
                .help("After the AI's edit and your fixes by hand: the AI rewrites the skill so next time needs fewer fixes")
            Divider()
            Button("Duplicate Video") { session.duplicateVideo(session.videoID) }
                .help("An exact copy of this video in the project, to try another edit and compare")
            Button("Rename Video…") { session.renamingVideo = true }
            Button("Delete Video…") { session.deletingVideo = true }
                .disabled(session.videos.count < 2)
            Divider()
            Button("Rename Project…") { session.renamingProject = true }
                .disabled(session.packageURL == nil)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    Text(session.project.name).font(.system(size: 13, weight: .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color(Theme.secondaryLabel))
                }
                Text("\(session.video.name) · \(Timecode.string(session.duration, decimals: 0))")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
    }
}

struct RecordMenu: View {
    @Bindable var session: EditorSession
    /// Toolbar menus draw label images as one-colour templates. An `NSImage` with
    /// `isTemplate = false` keeps its own colour, so the dot stays red.
    private static let redDot: NSImage = {
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            Theme.recordRed.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }()

    var body: some View {
        Menu {
            ForEach(Recorder.Mode.allCases, id: \.self) { mode in
                Button(mode.name + "…") { session.recorder.overPlayback = nil; session.recorder.mode = mode; session.recorderShown = true }
                    .disabled(session.packageURL == nil)
            }
            Divider()
            Button("Screen over This…") { session.recordScreenOverSelection() }
                .disabled(session.packageURL == nil || session.duration <= 0)
                .help("Record your screen while the video plays from the selected words (or the playhead), locked to what you say")
        } label: {
            Label { Text("Record") } icon: { Image(nsImage: Self.redDot) }
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
        .help("Record yourself (iPhone or webcam), your screen, or both")
        .sheet(isPresented: $session.recorderShown) { RecorderPanel(session: session) }
    }
}

/// Looks like a search field; clicking it will open the command bar over the preview.
struct CommandField: View {
    @Bindable var session: EditorSession

    var body: some View {
        Button { session.commandBarShown.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(Color(Theme.accent))
                Text("Ask AI or run a command…").foregroundStyle(Color(Theme.secondaryLabel))
                Spacer(minLength: 8)
                Text("⌘K")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(Theme.secondaryLabel))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color(Theme.fieldFill)))
            }
            .padding(.horizontal, 10)
            .frame(width: 300, height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(Theme.fieldFill)))
        }
        .buttonStyle(.plain)
        .keyboardShortcut("k", modifiers: .command)
        .help("Ask the AI to edit: \"put the logo in the bottom right of the whole video\" (⌘K)")
        .popover(isPresented: $session.commandBarShown, arrowEdge: .bottom) { CommandBar(session: session) }
    }
}

/// Progress ring plus "2 jobs"; the popover lists each background job.
struct JobsIndicator: View {
    let session: EditorSession
    @State private var showing = false

    /// Jobs derived from the project for now: proxies being built and transcripts in progress.
    private var jobs: [(name: String, progress: Double)] {
        var list: [(String, Double)] = []
        for s in session.project.sources {
            if case .building(let p) = s.proxy { list.append(("Preview copy · \(s.name)", p)) }
        }
        for (id, p) in session.findingFaces {
            list.append(("Finding the speaker · \(session.project.source(id)?.name ?? "recording")", p))
        }
        for (id, p) in session.makingMasks {
            list.append(("Background blur · \(session.project.source(id)?.name ?? "recording")", p))
        }
        for (id, p) in session.cleaningVoice {
            list.append(("Voice Clean-up · \(session.project.source(id)?.name ?? "recording")", p))
        }
        if let p = session.exportJob.progress { list.append(("Exporting · \(session.project.name)", p)) }
        for (name, p) in session.copyingMedia.sorted(by: { $0.key < $1.key }) { list.append(("Copying off the card · \(name)", p)) }
        if let s = session.savingToLibrary { list.append(("Saving to library · \(s.name)", s.progress)) }
        for (_, p) in session.translating { list.append(("Translating subtitles", p)) }
        for job in session.makingAnimations.values.sorted(by: { $0.name < $1.name }) { list.append((job.name, job.progress)) }
        for (id, p) in session.transcribing {
            list.append(("Transcribing · \(session.project.source(id)?.name ?? "recording")", p))
        }
        return list
    }

    var body: some View {
        let jobs = self.jobs
        Button { showing.toggle() } label: {
            HStack(spacing: 5) {
                ProgressRing(progress: jobs.isEmpty ? 1 : jobs.map(\.progress).reduce(0, +) / Double(jobs.count))
                    .frame(width: 13, height: 13)
                Text(jobs.isEmpty ? "No jobs" : "\(jobs.count) job\(jobs.count == 1 ? "" : "s")")
                    .foregroundStyle(Color(Theme.secondaryLabel))
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Background jobs").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                if jobs.isEmpty { Text("Nothing running.") }
                ForEach(jobs, id: \.name) { job in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.name).font(.system(size: 12))
                        ProgressView(value: job.progress)
                    }
                }
                Text("Editing is never blocked while these run.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(width: 280)
        }
        .accessibilityLabel("Background jobs")
    }
}

struct ProgressRing: View {
    let progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color(Theme.separator), lineWidth: 2)
            Circle().trim(from: 0, to: progress)
                .stroke(Color(Theme.accent), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// Green dot plus the agent's name; shown only while an MCP agent is connected (always shown
/// in the shell, to match the mockup). The dot pulses while the agent is editing.
/// The agent API's state (AI-002): green while agents can connect, with the name of the last
/// agent that edited; it pulses for a few seconds after an agent's edit.
struct AgentIndicator: View {
    let session: EditorSession
    private let server = AgentServer.shared

    var body: some View {
        SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
            let last = session.lastAgentEdit
            let editing = last.map { context.date.timeIntervalSince($0.time) < 4 } ?? false
            HStack(spacing: 5) {
                Circle().fill(server.isRunning ? Color(Theme.statusOK) : Color.gray).frame(width: 7, height: 7)
                    .opacity(editing ? 0.4 : 1)
                    .animation(editing ? .easeInOut(duration: 0.5).repeatForever() : .default, value: editing)
                Text(last?.name ?? (server.isRunning ? "Agents" : "Agents off")).foregroundStyle(Color(Theme.secondaryLabel))
            }
            .help(server.problem ?? (server.isRunning
                  ? "AI agents (e.g. Claude Code over MCP) can edit this project. Settings ▸ Agent API shows how to connect."
                  : "The agent API is switched off (Settings ▸ Agent API)."))
        }
    }
}

/// Undo history and AI runs, each with "Revert to before this run" (AI-009).
struct HistoryButton: View {
    let session: EditorSession
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { Image(systemName: "clock.arrow.circlepath") }
            .help("History")
            .accessibilityLabel("History")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                HistoryPopover(session: session) { showing = false }
            }
    }
}

struct HistoryPopover: View {
    let session: EditorSession
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("History").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            if session.editor.history.isEmpty {
                Text("No edits yet.").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(session.editor.history.reversed()) { tx in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(tx.label).font(.system(size: 12))
                                Text(originText(tx.origin) + " · " + tx.timestamp.formatted(date: .omitted, time: .shortened))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Revert") { session.editor.revert(to: tx.id); dismiss() }
                                .controlSize(.small)
                                .help("Revert to before this edit")
                        }
                    }
                }
            }
            .frame(maxHeight: 320)
        }
        .padding(14)
        .frame(width: 320)
    }

    private func originText(_ origin: Origin) -> String {
        switch origin {
        case .user: "You"
        case .assistant(let cost): "AI" + (cost.map { String(format: " · $%.3f", $0) } ?? "")
        case .agent(let name): name
        case .recorder: "Recorder"
        }
    }
}

/// 64×6 level bar with a tick at the −14 LUFS target, and the value in mono (AUD-006): how
/// loud the edit's mix is, measured a few seconds after the last edit. Click for details and
/// the "Make YouTube-ready" switch.
struct LoudnessMeter: View {
    let session: EditorSession
    @AppStorage("YouTubeLoudness", store: .app) private var youTubeReady = true
    @AppStorage("LoudnessTarget", store: .app) private var target = -14.0
    @State private var showing = false

    private var lufs: Double? { session.playback?.mixLoudness }
    private var measuring: Bool { session.playback?.measuringLoudness == true }

    var body: some View {
        Button { showing.toggle() } label: { bar }
            .buttonStyle(.plain)
            .help("How loud the video is, against the YouTube target (\(Self.format(target)))")
            .popover(isPresented: $showing, arrowEdge: .bottom) { details }
    }

    static func format(_ v: Double) -> String {
        String(format: "%.1f LUFS", v).replacingOccurrences(of: "-", with: "−")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Loudness").font(.system(size: 13, weight: .semibold))
            if let lufs {
                Text("Your edit: **\(Self.format(lufs))**" + (session.playback?.mixPeak.map { String(format: ", peaks at %.1f dB", $0) } ?? ""))
                    .font(.system(size: 12))
            } else {
                Text(measuring ? "Measuring…" : "Not measured yet (it's measured a few seconds after you edit).")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Text("YouTube plays videos at about \(Self.format(target)): louder ones are turned down, quieter ones stay quiet.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Make YouTube-ready when exporting", isOn: $youTubeReady)
                .font(.system(size: 12))
            Text("Brings the whole video to \(Self.format(target)) and keeps peaks under −1.5 dB. The target can be changed in Settings.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 300)
    }

    private var bar: some View {
        HStack(spacing: 6) {
            Canvas { ctx, size in
                // Map −30…0 LUFS onto the bar.
                func x(_ v: Double) -> CGFloat { CGFloat((v + 30) / 30) * size.width }
                let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3)
                ctx.fill(track, with: .color(Color(Theme.fieldFill)))
                if let lufs {
                    // Green near the target, orange when it's well off.
                    let level = Path(roundedRect: CGRect(x: 0, y: 0, width: max(0, min(size.width, x(lufs))), height: size.height), cornerRadius: 3)
                    ctx.fill(level, with: .color(abs(lufs - target) <= 1.5 ? Color(Theme.statusOK) : .orange))
                }
                ctx.fill(Path(CGRect(x: x(target) - 1, y: -2, width: 2, height: size.height + 4)),
                         with: .color(Color(Theme.label)))
            }
            .frame(width: 64, height: 6)
            Text(lufs.map(Self.format) ?? (measuring ? "… LUFS" : "— LUFS"))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color(Theme.secondaryLabel))
            if youTubeReady, lufs.map({ abs($0 - target) > 0.5 }) == true {
                // What the export will be.
                Text("→ \(Int(target.rounded()))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(Theme.statusOK))
            }
        }
        .contentShape(Rectangle())
    }
}

/// Filled accent button. Drawn by hand because toolbar buttons are restyled by the system.
struct ExportButton: View {
    @Bindable var session: EditorSession

    var body: some View {
        Button { session.showExportPanel = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.and.arrow.up")
                Text("Export")
            }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(Theme.accent)))
        }
        .buttonStyle(.plain)
        .help("Export the video (⌘E)")
        .popover(isPresented: $session.showExportPanel, arrowEdge: .bottom) { ExportPanel(session: session) }
    }
}
