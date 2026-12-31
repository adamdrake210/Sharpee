import SwiftUI
import EditorCore

/// Shows the Plan Animations sheet while `session.animationPlanShown` is set.
struct AnimationPlanPrompt: ViewModifier {
    @Bindable var session: EditorSession

    func body(content: Content) -> some View {
        content.sheet(isPresented: $session.animationPlanShown) {
            AnimationPlanSheet(session: session)
        }
    }
}

/// Insert ▸ Plan Animations… (ANIM-005): say what you'd like ("mostly full screen, about 8"),
/// the AI suggests animations for the whole video (your markers included), and you change,
/// untick or remove rows before having them all made. Closing keeps the plan.
struct AnimationPlanSheet: View {
    @Bindable var session: EditorSession
    @Environment(\.dismiss) private var dismiss

    private var plan: AnimationPlanDraft { session.animationPlan ?? AnimationPlanDraft() }
    private var markersToDo: Int { session.video.markers.filter { $0.status == .todo }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Plan Animations").font(.system(size: 15, weight: .semibold))
            Text("The AI reads the whole transcript\(markersToDo > 0 ? " and your \(markersToDo) marker\(markersToDo == 1 ? "" : "s")" : "") and suggests where animations go. Check the list, then make them all at once.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("What would you like?", text: guidance,
                          prompt: Text("e.g. mostly full screen, about 8, a map whenever a place comes up"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if !plan.planning { session.suggestAnimationPlan() } }
                Button(plan.entries.isEmpty ? "Suggest" : "Suggest Again") { session.suggestAnimationPlan() }
                    .disabled(plan.planning || !session.hasWords)
                    .help(session.animationPlanCostEstimate.map { "Asking for a plan costs \($0)" } ?? "Asks the AI for a plan")
            }
            StyleRow(session: session)
            if plan.planning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the transcript and planning…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            } else if let error = plan.error {
                Text(error).font(.system(size: 12)).foregroundStyle(.red)
            }
            if !plan.entries.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(entryIndices, id: \.self) { i in
                            PlanRow(session: session, index: i)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 260, maxHeight: 460)
            }
            HStack {
                Text(footer).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if !plan.entries.isEmpty {
                    Button("Discard Plan") { session.animationPlan = nil; dismiss() }
                }
                Button("Close", role: .cancel) { dismiss() }
                Button(session.plannedToMake.isEmpty ? "Make Animations" : "Make \(session.plannedToMake.count) Animation\(session.plannedToMake.count == 1 ? "" : "s")") {
                    session.makePlannedAnimations()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(session.plannedToMake.isEmpty || plan.planning)
            }
        }
        .padding(18)
        .frame(width: 680)
        #if DEBUG
        .onChange(of: plan.planning) { _, planning in
            if !planning, UserDefaults.app.bool(forKey: "testAnimationPlanMake") { session.makePlannedAnimations() }
        }
        #endif
        .onAppear {
            #if DEBUG
            // -testAnimationPlan "…": ask for a plan with this guidance (live tests).
            if let text = UserDefaults.app.string(forKey: "testAnimationPlan"), plan.entries.isEmpty, !plan.planning {
                session.animationPlan?.guidance = text
                session.suggestAnimationPlan()
            }
            #endif
        }
    }

    private var entryIndices: [Int] { Array(plan.entries.indices) }

    private var guidance: Binding<String> {
        Binding(get: { session.animationPlan?.guidance ?? "" }, set: { session.animationPlan?.guidance = $0 })
    }

    private var footer: String {
        var parts: [String] = []
        if let cost = plan.cost, cost > 0 { parts.append(String(format: "The plan cost $%.2f.", cost)) }
        let count = session.plannedToMake.count
        if count > 0 {
            let model = AssistantClient.animationModel.name.components(separatedBy: " (").first ?? ""
            if let estimate = session.animationCostEstimate(count: count) {
                parts.append("\(count) animation\(count == 1 ? "" : "s"): \(estimate) with \(model).")
            }
            parts.append("\(EditorSession.planAtOnce) are made at a time.")
        } else if plan.entries.isEmpty, let estimate = session.animationPlanCostEstimate {
            parts.append("Asking for a plan costs \(estimate).")
        }
        return parts.joined(separator: " ")
    }
}

/// The style the animations are made in: the project's (a menu), with a way back to the default.
private struct StyleRow: View {
    let session: EditorSession
    var body: some View {
        let store = AnimationStyleStore.shared
        Picker("Style for this project", selection: Binding(
            get: { session.project.animationStyle ?? "" },
            set: { session.setProjectAnimationStyle($0.isEmpty ? nil : $0) })) {
            Text("Default (\(store.defaultStyle.name))").tag("")
            ForEach(store.styles) { Text($0.name).tag($0.name) }
        }
        .help("The style every animation in this project uses unless you pick another (Settings ▸ AI ▸ Animation styles)")
    }
}

/// One suggested animation: tick, time and words (click to go there), placement, what it
/// shows, stock pictures, remove.
private struct PlanRow: View {
    @Bindable var session: EditorSession
    let index: Int

    private var entry: AnimationPlan.Entry? {
        guard let entries = session.animationPlan?.entries, entries.indices.contains(index) else { return nil }
        return entries[index]
    }

    private func binding<T>(_ path: WritableKeyPath<AnimationPlan.Entry, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { entry?[keyPath: path] ?? fallback },
                set: { value in
                    guard session.animationPlan?.entries.indices.contains(index) == true else { return }
                    session.animationPlan?.entries[index][keyPath: path] = value
                })
    }

    var body: some View {
        if let entry {
            HStack(alignment: .top, spacing: 10) {
                Toggle("", isOn: binding(\.include, true)).labelsHidden().toggleStyle(.checkbox)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Button(Self.time(entry.start) + "–" + Self.time(entry.end)) { session.seek(to: entry.start) }
                            .buttonStyle(.link)
                            .help("Go there")
                        if entry.marker != nil {
                            Label("From your marker", systemImage: "mappin").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: binding(\.placement, .over)) {
                            ForEach(AnimationPlacement.allCases.filter { $0.fits(session.video.canvas) }) { Text($0.name).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 230)
                        Button { session.animationPlan?.entries.remove(at: index) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Remove this one")
                    }
                    Text("“\(entry.quote)”").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    TextField("What it shows", text: binding(\.request, ""), axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                    TextField("Stock pictures", text: binding(\.stock, ""), prompt: Text("Stock pictures of… (optional)"))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(Theme.separator).opacity(0.25)))
            .opacity(entry.include ? 1 : 0.55)
        }
    }

    static func time(_ t: Double) -> String {
        String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }
}
