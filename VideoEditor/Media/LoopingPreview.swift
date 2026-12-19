import SwiftUI
import AVFoundation

/// A small muted video that plays on a loop (the clip under the pointer, in Insert B-roll and
/// the library). AVPlayerLooper
/// replays it seamlessly; the player stops when the view goes away.
struct LoopingPreview: NSViewRepresentable {
    let url: URL
    /// Fill the frame (cropping the edges); false shows the whole picture (an upright phone recording).
    var fill = true

    func makeNSView(context: Context) -> PreviewView {
        let view = PreviewView()
        let player = AVQueuePlayer()
        player.isMuted = true
        context.coordinator.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        player.play()
        return view
    }

    func updateNSView(_ view: PreviewView, context: Context) {}

    static func dismantleNSView(_ view: PreviewView, coordinator: Coordinator) {
        view.playerLayer.player?.pause()
        view.playerLayer.player = nil
        coordinator.looper = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var looper: AVPlayerLooper? }

    /// An NSView whose layer is an AVPlayerLayer.
    final class PreviewView: NSView {
        let playerLayer = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = playerLayer
        }
        required init?(coder: NSCoder) { fatalError("not used") }
    }
}
