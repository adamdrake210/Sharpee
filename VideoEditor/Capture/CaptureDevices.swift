import AVFoundation
import Observation

/// The cameras and microphones the recorder can use (REC-001), kept up to date as devices are
/// plugged in or out (an iPhone coming into range, a USB mic).
///
/// Cameras: an iPhone used as the Mac's camera (Continuity Camera), the built-in camera, and
/// USB / external webcams. Microphones: every audio input macOS offers (built-in, the iPhone's
/// microphone, USB mics, audio interfaces).
@MainActor
@Observable
final class CaptureDevices {
    struct Device: Identifiable, Hashable {
        let id: String          // AVCaptureDevice.uniqueID (stable across launches)
        let name: String
    }

    private(set) var cameras: [Device] = []
    private(set) var microphones: [Device] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        refresh()
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    static func cameraDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.continuityCamera, .builtInWideAngleCamera, .external],
                                         mediaType: .video, position: .unspecified).devices
    }

    static func microphoneDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                         mediaType: .audio, position: .unspecified).devices
    }

    func refresh() {
        cameras = Self.cameraDevices().map { Device(id: $0.uniqueID, name: $0.localizedName) }
        microphones = Self.microphoneDevices().map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }
}
