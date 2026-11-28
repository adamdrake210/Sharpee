import AppKit
import ScreenCaptureKit

/// Records a display (REC-001 Screen modes, REC-007): ScreenCaptureKit at the display's native
/// Retina resolution, 30 pictures a second, with the pointer, leaving out this app's own
/// windows (so the floating recording control never appears in the recording). Pictures go to
/// the writer while recording.
nonisolated final class ScreenCapture: NSObject, @unchecked Sendable, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "VideoEditor.ScreenCapture")
    private let lock = NSLock()
    private var _writer: RecordingWriter?
    var writer: RecordingWriter? {
        get { lock.lock(); defer { lock.unlock() }; return _writer }
        set { lock.lock(); _writer = newValue; lock.unlock() }
    }
    /// Why it stopped by itself (e.g. permission taken away), if it did.
    private(set) var stoppedWithError: Error?

    struct Display: Identifiable, Hashable {
        let id: CGDirectDisplayID
        let name: String
        let pixelWidth: Int, pixelHeight: Int
    }

    /// The displays that can be recorded, with names ("Built-in Retina Display") and sizes in pixels.
    static func displays() async throws -> [Display] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return await MainActor.run {
            content.displays.map { d in
                let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == d.displayID }
                let scale = screen?.backingScaleFactor ?? 2
                return Display(id: d.displayID, name: screen?.localizedName ?? "Display \(d.displayID)",
                               pixelWidth: Int(CGFloat(d.width) * scale), pixelHeight: Int(CGFloat(d.height) * scale))
            }
        }
    }

    /// Whether macOS lets the app record the screen (asks the first time).
    static func allowed() -> Bool {
        CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
    }

    /// Starts capturing a display (pictures are dropped until there's a writer).
    func start(display displayID: CGDirectDisplayID) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "No display to record."])
        }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let pixels = try await Self.displays().first { $0.id == display.displayID }
        config.width = pixels?.pixelWidth ?? display.width * 2
        config.height = pixels?.pixelHeight ?? display.height * 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.showsCursor = true
        config.queueDepth = 6
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let writer, sampleBuffer.isValid,
              // Only complete pictures (when nothing changes, ScreenCaptureKit sends "idle" ones).
              let info = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        writer.appendVideo(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { stoppedWithError = error }
}
