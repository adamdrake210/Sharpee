/// Stacking order between text and pictures (QUICK-010).
///
/// `Video.layers` runs back to front, and a layer further forward is drawn over the ones
/// behind it, whatever is on it: an image on a layer in front of the captions covers them.
/// The preview draws most text as views on top of the picture (so it can be dragged and
/// restyled live); this works out which text has a picture in front of it and so has to be
/// drawn into the picture, in its place in the stack.
extension ResolvedVideo {
    /// Titles and on-video captions that have a picture (an image or a video on a layer)
    /// further forward than them, showing at the same time.
    public var textUnderPictures: Set<ItemID> {
        // Pictures on layers, with their place in the stack.
        var pictures: [(depth: Int, time: TimeRange)] = []
        for (depth, layer) in video.layers.enumerated() where !layer.kind.isAudio {
            for item in layer.items where item.isPicture {
                if let t = itemTimes[item.id] { pictures.append((depth, t)) }
            }
        }
        guard !pictures.isEmpty else { return [] }
        var under = Set<ItemID>()
        for (depth, layer) in video.layers.enumerated() where !layer.kind.isAudio {
            for item in layer.items where item.isTextOnVideo {
                guard let t = itemTimes[item.id] else { continue }
                if pictures.contains(where: { $0.depth > depth && $0.time.overlaps(t) }) { under.insert(item.id) }
            }
        }
        return under
    }
}

extension Video {
    /// Where moving a layer forward or back puts it: its index now and afterwards in `layers`
    /// (the same when it can't go further). Nil for an unknown layer.
    /// One step forward or back goes past the next *visual* layer: sound and music layers
    /// aren't drawn, so stepping past one would change nothing on screen.
    public func stackMove(_ layerID: LayerID, _ move: EditOperation.StackMove) -> (from: Int, to: Int)? {
        guard let i = layers.firstIndex(where: { $0.id == layerID }) else { return nil }
        let visual = !layers[i].kind.isAudio
        func takesPart(_ j: Int) -> Bool { !visual || !layers[j].kind.isAudio }
        let target: Int = switch move {
        case .forward: (i + 1 ..< layers.count).first(where: takesPart) ?? i
        case .backward: (0 ..< i).last(where: takesPart) ?? i
        case .toFront: layers.count - 1
        case .toBack: 0
        }
        return (i, target)
    }
}

extension Item {
    /// An image or a video drawn on the frame.
    public var isPicture: Bool {
        switch content {
        case .media, .image: true
        default: false
        }
    }

    /// A title, or captions that are drawn on the video (not only written to a file).
    public var isTextOnVideo: Bool {
        switch content {
        case .title: true
        case .captions(let c): c.onVideo
        default: false
        }
    }
}
