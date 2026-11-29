import AppKit
import ScreenCaptureKit

/// Records a display, one app, or one window (REC-001 Screen modes, REC-007): ScreenCaptureKit
/// at native Retina resolution, 30 pictures a second, with the pointer, leaving out this app's
/// own windows (so the floating recording control never appears in the recording). Pictures go
/// to the writer while recording.
///
/// - A **display**: everything on it.
/// - An **app** (Chrome, Zed, Slack): the display it's on, showing only that app's windows (the
///   rest of the screen is empty).
/// - A **window**: just that window, at its own size, even when it's moved or covered. (A browser
///   tab can't be picked on its own: its window records whichever tab is showing.)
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

    /// What to record.
    enum Target: Hashable, Sendable {
        case display(CGDirectDisplayID)
        case app(bundleID: String)
        case window(CGWindowID)

        /// As text, to be remembered between recordings ("display:3", "app:com.google.Chrome", "window:812").
        var key: String {
            switch self {
            case .display(let id): "display:\(id)"
            case .app(let bundle): "app:\(bundle)"
            case .window(let id): "window:\(id)"
            }
        }

        init?(key: String) {
            let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            switch parts[0] {
            case "display": guard let id = UInt32(parts[1]) else { return nil }; self = .display(id)
            case "app": self = .app(bundleID: parts[1])
            case "window": guard let id = UInt32(parts[1]) else { return nil }; self = .window(id)
            default: return nil
            }
        }
    }

    /// An app or window that can be picked, with a name for the menu.
    struct Choice: Identifiable, Hashable {
        let target: Target
        let name: String
        var id: String { target.key }
    }

    /// The apps with windows on screen (not this one), by name, and their windows: titled,
    /// normal windows big enough to be worth recording, by app then title.
    static func appsAndWindows() async throws -> (apps: [Choice], windows: [Choice]) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let me = ProcessInfo.processInfo.processIdentifier
        let windows = content.windows.filter { w in
            guard let app = w.owningApplication, app.processID != me, w.windowLayer == 0,
                  w.frame.width >= 120, w.frame.height >= 80 else { return false }
            return !(w.title ?? "").isEmpty
        }
        var apps: [String: String] = [:]                              // bundle ID → name
        for w in windows { if let app = w.owningApplication { apps[app.bundleIdentifier] = app.applicationName } }
        let appChoices = apps.map { Choice(target: .app(bundleID: $0.key), name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let windowChoices = windows.map { w -> Choice in
            let app = w.owningApplication?.applicationName ?? ""
            var title = w.title ?? ""
            if title.count > 60 { title = String(title.prefix(57)) + "…" }
            return Choice(target: .window(w.windowID), name: "\(app) — \(title)")
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return (appChoices, windowChoices)
    }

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

    /// Starts capturing a display, app or window (pictures are dropped until there's a writer).
    func start(_ target: Target) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        func gone(_ what: String) -> Error {
            CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: what])
        }
        let filter: SCContentFilter
        switch target {
        case .display(let displayID):
            guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                throw gone("No display to record.")
            }
            let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        case .app(let bundleID):
            let apps = content.applications.filter { $0.bundleIdentifier == bundleID }
            guard !apps.isEmpty else { throw gone("That app isn't open any more. Pick another screen, app or window.") }
            // The display most of its windows are on.
            let theirs = content.windows.filter { w in apps.contains { $0.processID == w.owningApplication?.processID } && w.isOnScreen }
            let display = content.displays.max { a, b in
                theirs.filter { a.frame.intersects($0.frame) }.count < theirs.filter { b.frame.intersects($0.frame) }.count
            } ?? content.displays.first
            guard let display else { throw gone("No display to record.") }
            filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
        case .window(let windowID):
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                throw gone("That window isn't open any more (or is minimised). Pick another screen, app or window.")
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
        }
        let config = SCStreamConfiguration()
        // The size in pixels of what's recorded (a display, or the window), at Retina resolution.
        let size = filter.contentRect.size
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(2, Int((size.width * scale).rounded()) / 2 * 2)        // even, for HEVC
        config.height = max(2, Int((size.height * scale).rounded()) / 2 * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.showsCursor = true
        config.queueDepth = 6
        if case .window = target {
            // If the window is resized while recording, it's scaled to fit the picture (keeping its shape).
            config.scalesToFit = true
            config.preservesAspectRatio = true
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func start(display displayID: CGDirectDisplayID) async throws { try await start(.display(displayID)) }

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
