import AVFoundation
import CoreMediaIO
import Observation

/// The cameras and microphones the recorder can use (REC-001), kept up to date as devices are
/// plugged in or out (an iPhone coming into range, a USB mic).
///
/// Cameras: an iPhone used as the Mac's camera (Continuity Camera), the built-in camera, and
/// USB / external webcams. Microphones: every audio input macOS offers (built-in, the iPhone's
/// microphone, USB mics, audio interfaces). Phones: an iPhone or iPad plugged in with a cable,
/// whose screen (and sound) can be recorded (REC-012).
@MainActor
@Observable
final class CaptureDevices {
    struct Device: Identifiable, Hashable {
        let id: String          // AVCaptureDevice.uniqueID (stable across launches)
        let name: String
    }

    private(set) var cameras: [Device] = []
    private(set) var microphones: [Device] = []
    private(set) var phones: [Device] = []
    /// Called after the lists change (a device plugged in or out).
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        Self.allowPhoneScreens()
        refresh()
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh(); self?.onChange?() }
            })
        }
    }

    static func cameraDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.continuityCamera, .builtInWideAngleCamera, .external],
                                         mediaType: .video, position: .unspecified).devices
            .filter { !$0.hasMediaType(.muxed) }          // a plugged-in phone's screen isn't a camera
    }

    /// Plugged-in iPhones and iPads, as devices giving their screen and sound together ("muxed").
    static func phoneDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices
    }

    /// macOS only offers an iPhone's screen as a capture device to apps that ask for it (the
    /// way QuickTime's New Movie Recording does). Asked once; a phone that's already plugged in
    /// then turns up a moment later, with a "connected" notification.
    private static var askedForPhones = false
    static func allowPhoneScreens() {
        guard !askedForPhones else { return }
        askedForPhones = true
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
                                                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow)
    }

    static func microphoneDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                         mediaType: .audio, position: .unspecified).devices
    }

    func refresh() {
        cameras = Self.cameraDevices().map { Device(id: $0.uniqueID, name: $0.localizedName) }
        microphones = Self.microphoneDevices().map { Device(id: $0.uniqueID, name: $0.localizedName) }
        phones = Self.phoneDevices().map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }
}
