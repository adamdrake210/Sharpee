import SwiftUI
import EditorCore

/// Shows the Animate sheet while `session.animateRequest` is set.
struct AnimatePrompt: ViewModifier {
    @Bindable var session: EditorSession

    func body(content: Content) -> some View {
        content.sheet(item: $session.animateRequest) { request in
            AnimateSheet(session: session, range: request.range)
        }
    }
}

/// Selection popup ▸ Animate (ANIM-001): say what to animate over the selected words, where it
/// goes and in which style; the cost estimate shows before anything is spent. It's then made
/// in the background (a job) and lands on the Animations layer.
struct AnimateSheet: View {
    let session: EditorSession
    let range: TimeRange
    @State private var request = ""
    @State private var placement = AnimationPlacement.over
    @State private var styleName = ""
    @State private var threeVersions = false
    @State private var forProject = false
    @State private var stock = ""
    @Environment(\.dismiss) private var dismiss

    private var styles: [AnimationStyle] { AnimationStyleStore.shared.styles }
    private var length: Double { min(range.end - range.start, AnimationBrief.maxDuration) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Animate").font(.system(size: 15, weight: .semibold))
            Text(String(format: "Over the selected words (%.1f s%@).", length,
                        range.end - range.start > AnimationBrief.maxDuration ? ", the most one animation can be" : ""))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            TextField("What should it show?", text: $request, prompt: Text("e.g. draw the Charles Bridge, or a bar chart: 2%, 15%, 60%"), axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
            // A menu, not a segmented control: five long names don't fit side by side.
            Picker("Placement", selection: $placement) {
                ForEach(AnimationPlacement.allCases.filter { $0.fits(session.video.canvas) }) { Text($0.name).tag($0) }
            }
            Picker("Style", selection: $styleName) {
                ForEach(styles) { Text($0.name).tag($0.name) }
            }
            if styleName != session.animationStyle.name {
                Toggle("Use \(styleName) for every animation in this project", isOn: $forProject)
            }
            TextField("Stock pictures", text: $stock, prompt: Text("Stock pictures of… (optional, e.g. Prague castle)"))
                .textFieldStyle(.roundedBorder)
                .help("Photos from Pixabay (your Pixabay key) for the animation to use")
            Toggle("Make 3 versions to choose from", isOn: $threeVersions)
                .help("Three different takes at once; switch between them in the inspector")
            HStack {
                Text(costLine).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Make Animation") { make() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 480)
        .onAppear {
            styleName = session.animationStyle.name
            #if DEBUG
            // -testAnimate "…": fill in the request and make it (live tests).
            if let text = UserDefaults.app.string(forKey: "testAnimate") {
                request = text
                if let p = UserDefaults.app.string(forKey: "testAnimatePlacement").flatMap(AnimationPlacement.init(key:)) { placement = p }
                if UserDefaults.app.bool(forKey: "testAnimateMake") { make() }
            }
            #endif
        }
    }

    private var costLine: String {
        let model = AIProvider.chosen == .anthropic ? AssistantClient.animationModel.name.components(separatedBy: " (").first ?? "" : ""
        if let estimate = session.animationCostEstimate(count: threeVersions ? 3 : 1) { return "Costs \(estimate) with \(model). Takes about a minute." }
        return "Cost shown on your OpenAI account. Takes about a minute."
    }

    private func make() {
        let style = AnimationStyleStore.shared.style(named: styleName) ?? session.animationStyle
        if forProject, style.name != session.animationStyle.name { session.setProjectAnimationStyle(style.name) }
        session.startAnimation(request: request.trimmingCharacters(in: .whitespacesAndNewlines), range: range,
                               placement: placement, style: style, versions: threeVersions ? 3 : 1,
                               stock: stock)
        dismiss()
    }
}
