import SwiftUI
import EditorCore

/// The Pauses… tool in the transcript header (EDIT-003/004): shorten or remove every pause
/// longer than a threshold, as one undoable edit. Lengths are as heard between two words,
/// the same as the transcript's gap pills. Only quiet audio is ever removed (EDIT-005).
struct PausesPopover: View {
    let session: EditorSession
    @Environment(\.dismiss) private var dismiss

    // Remembered between uses.
    @AppStorage("PausesMinimum", store: .app) private var minimum = 1.0
    @AppStorage("PausesRemove", store: .app) private var remove = false
    @AppStorage("PausesLength", store: .app) private var length = 0.4

    private var target: Double { remove ? 0 : length }

    var body: some View {
        let found = session.pauses.filter { $0.length > minimum + 0.001 }
        let saved = found.reduce(0.0) { $0 + max(0, $1.length - max(target, 2 * WordTiming.pad)) }

        VStack(alignment: .leading, spacing: 14) {
            Text("Pauses").font(.headline)

            HStack(spacing: 6) {
                Text("Pauses longer than")
                secondsField($minimum, range: 0.2...10)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    radio(selected: !remove) { remove = false }
                    Text("Shorten to")
                    secondsField($length, range: 0.1...5).disabled(remove)
                }
                HStack(spacing: 6) {
                    radio(selected: remove) { remove = true }
                    Text("Remove")
                    Text("(keeps 0.1 s so words don't collide)")
                        .foregroundStyle(.secondary).font(.system(size: 11))
                }
            }

            Group {
                if !session.hasPauseData {
                    Text("Transcribe again (Edit Video menu) to find pauses in this project.")
                } else if found.isEmpty {
                    Text("No pauses that long.")
                } else {
                    Text("\(found.count) pauses · \(Self.seconds(saved)) shorter")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(remove ? "Remove" : "Shorten") {
                    session.shortenPauses(longerThan: minimum, to: target)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(found.isEmpty || (!remove && length > minimum))
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    /// A small number field with a stepper, in seconds.
    private func secondsField(_ value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 2) {
            TextField("", value: value, format: .number.precision(.fractionLength(1)))
                .multilineTextAlignment(.trailing)
                .frame(width: 44)
            Stepper("", value: value, in: range, step: 0.1).labelsHidden()
            Text("s")
        }
    }

    private func radio(selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(selected ? Color.accentColor : .secondary)
        }
        .buttonStyle(.plain)
    }

    static func seconds(_ s: Double) -> String {
        s >= 60 ? "\(Int(s) / 60) min \(Int(s) % 60) s" : String(format: "%.1f s", s)
    }
}
