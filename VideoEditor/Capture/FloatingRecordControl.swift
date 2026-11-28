import AppKit
import Carbon
import SwiftUI
import EditorCore

/// The small control that floats over everything while the screen is being recorded and the
/// editor is hidden (REC-008): a red dot, the time, Pause and Stop. It's this app's window, so
/// it's left out of the recording.
@MainActor
final class FloatingRecordControl {
    private let panel: NSPanel

    init(recorder: Recorder) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 44),
                        styleMask: [.nonactivatingPanel, .hudWindow, .utilityWindow, .titled],
                        backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.contentView = NSHostingView(rootView: FloatingRecordView(recorder: recorder))
    }

    /// Shows it at the top of the screen, in the middle.
    func show() {
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - 130, y: f.maxY - 60))
        }
        panel.orderFrontRegardless()
    }

    func close() { panel.close() }
}

private struct FloatingRecordView: View {
    let recorder: Recorder

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(recorder.phase == .recording ? Color.red : Color.gray).frame(width: 10, height: 10)
            Text(Timecode.string(recorder.elapsed, decimals: 0)).monospacedDigit().font(.system(size: 13, weight: .semibold))
            Spacer()
            Button(recorder.phase == .paused ? "Resume" : "Pause") { recorder.pauseOrResume() }
                .controlSize(.small)
            Button { Task { await recorder.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
                .controlSize(.small).buttonStyle(.borderedProminent).tint(.red)
                .help("Stop recording (⌘⇧R)")
        }
        .padding(.horizontal, 12)
        .frame(width: 260, height: 44)
    }
}

/// ⌘⇧R anywhere on the Mac while the recorder is open, even with the editor hidden (REC-008).
/// Carbon's hot keys need no special permission for an app's own shortcut.
@MainActor
final class GlobalHotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated { hotKey.action() }       // hot key events arrive on the main thread
            return noErr
        }, 1, &type, me, &handler)
        RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(cmdKey | shiftKey),
                            EventHotKeyID(signature: OSType(0x5645_5243), id: 1),   // "VERC"
                            GetApplicationEventTarget(), 0, &ref)
    }

    isolated deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
