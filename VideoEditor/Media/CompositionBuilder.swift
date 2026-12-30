import AVFoundation
import CoreImage
import EditorCore

/// A source file opened for playback, with the facts the composition needs. Loading these
/// takes a moment (AVFoundation reads the file's headers), so it's done once per file.
nonisolated struct LoadedSource {
    let asset: AVURLAsset
    let video: AVAssetTrack?
    let audio: AVAssetTrack?
    let orientation: CGImagePropertyOrientation
    /// e.g. 1/30 s. Snapped to a standard rate (see `standardFrameDuration`).
    let frameDuration: CMTime
    /// A still image (photo, logo): drawn as it is, no tracks.
    var still: CIImage?
    /// The file's length (zero for a still).
    var duration: CMTime = .zero
    /// A screen recording: if it's a very different shape from the frame (one window), it's
    /// shown whole, with black around it, instead of filling the frame and losing its edges.
    var isScreen = false
    /// "Fix sync": seconds the picture is late compared with the sound (`SourceMedia.pictureDelay`).
    var pictureDelay: Double = 0
    /// Where the picture track's frames are in the file (for "Fix sync", which moves past the ends).
    var videoRange: CMTimeRange = .invalid

    static func load(_ url: URL) async throws -> LoadedSource {
        if MediaLibrary.kind(of: url) == .image {
            // Turned the right way up from its EXIF orientation, decoded once and reused.
            guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
                throw MediaFiles.ProbeError.nothingPlayable(url.lastPathComponent)
            }
            return LoadedSource(asset: AVURLAsset(url: url), video: nil, audio: nil, orientation: .up,
                                frameDuration: CMTime(value: 1, timescale: 30), still: image)
        }
        // Precise timing: needed for frame-accurate seeks and exact durations.
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let video = try await asset.loadTracks(withMediaType: .video).first
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        var orientation = CGImagePropertyOrientation.up
        var frameDuration = CMTime(value: 1, timescale: 30)
        if let video {
            let (transform, fps) = try await video.load(.preferredTransform, .nominalFrameRate)
            orientation = CGImagePropertyOrientation(transform: transform)
            frameDuration = Self.frameDuration(fps: Double(fps))
        }
        var loaded = LoadedSource(asset: asset, video: video, audio: audio, orientation: orientation, frameDuration: frameDuration)
        if let video { loaded.videoRange = try await video.load(.timeRange) }
        loaded.duration = try await asset.load(.duration)
        return loaded
    }

    /// The frame length to use for a file whose average rate is `fps`: the nearest standard
    /// rate, or else the rate rounded (at most 60). Never the file's shortest gap between two
    /// frames: a take that lost pictures can have two frames 1/150 s apart, which once made
    /// a 12-minute export 150 fps and 8 GB.
    static func frameDuration(fps: Double) -> CMTime {
        if let standard = standardFrameDuration(fps: fps) { return standard }
        guard fps.isFinite, fps >= 1 else { return CMTime(value: 1, timescale: 30) }
        return CMTime(value: 1, timescale: Int32(min(60, fps.rounded())))
    }

    /// The file's frame rate is an average (e.g. 30.002 for joined iPhone clips, or 29.43 for
    /// a take that lost some pictures), but the composition needs the exact rate, so snap to
    /// the nearest standard one when it's within 3%.
    static func standardFrameDuration(fps: Double) -> CMTime? {
        let standard: [(Double, CMTime)] = [
            (23.976, CMTime(value: 1001, timescale: 24000)), (24, CMTime(value: 1, timescale: 24)),
            (25, CMTime(value: 1, timescale: 25)), (29.97, CMTime(value: 1001, timescale: 30000)),
            (30, CMTime(value: 1, timescale: 30)), (50, CMTime(value: 1, timescale: 50)),
            (59.94, CMTime(value: 1001, timescale: 60000)), (60, CMTime(value: 1, timescale: 60)),
        ]
        guard let best = standard.min(by: { abs($0.0 - fps) < abs($1.0 - fps) }),
              abs(best.0 - fps) < best.0 * 0.03 else { return nil }
        return best.1
    }
}

nonisolated enum CompositionBuilder {
    /// Turns the edit into something AVPlayer can play: an `AVMutableComposition` that lists
    /// which stretch of which file plays when (no media is copied), and a video composition
    /// that sends every frame through `VideoCompositor`.
    ///
    /// Segments whose file is missing play as black silence, so the timing still matches.
    /// `captions` are titles and captions drawn into the picture, in their place among the
    /// layers: all of them for export; in the preview only those with a picture in front of
    /// them (the rest are views on top, see ItemOverlays). The audio mix sets each scene's
    /// volume (nil when every scene is at 100%).
    /// `voices`: cleaned-up sound (Voice Clean-up, compressor) to play instead of a recording's own.
    static func build(_ resolved: ResolvedVideo, sources: [SourceID: LoadedSource],
                      voices: [SourceID: AVAssetTrack] = [:], captions: CaptionOverlays? = nil,
                      faces: [SourceID: FaceTrack] = [:], masks: [SourceID: MaskStore] = [:]) throws
        -> (AVMutableComposition, AVMutableVideoComposition, AVAudioMix?)
    {
        let composition = AVMutableComposition()
        let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        guard let videoTrack else { throw NSError(domain: "CompositionBuilder", code: 1) }

        var instructions: [SegmentInstruction] = []
        var cursor = CMTime.zero
        var frameDuration: CMTime?
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600_000) }

        // Crossfades (OVL-003) need two pictures at once. During a fade the main video track
        // keeps playing the outgoing scene past the cut, and a second video track plays the
        // incoming scene from a little before its start. Neither track changes clip inside
        // the fade, so no frame is taken from the wrong side of the cut. The audio still cuts
        // straight at the cut.
        let blendTrack = resolved.transitions.isEmpty ? nil
            : composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        // Per segment index: the fade into it and the fade out of it.
        var into: [Int: ResolvedVideo.PlacedTransition] = [:], outOf: [Int: ResolvedVideo.PlacedTransition] = [:]
        for t in resolved.transitions { into[t.index] = t; outOf[t.index - 1] = t }
        var blendTrackEnd = CMTime.zero

        func picture(_ placed: ResolvedVideo.PlacedSegment, track: AVMutableCompositionTrack?, start: CMTime) -> SegmentInstruction.Picture {
            let file = sources[placed.segment.source]
            let trackID = file?.video == nil ? kCMPersistentTrackID_Invalid : (track?.trackID ?? kCMPersistentTrackID_Invalid)
            let scene = resolved.sceneTime(of: placed.index)
            // A zoom eases in from the start of its scene, so a cut inside a zoomed scene
            // doesn't make it zoom in again.
            // A vertical Short's crop: set by hand for the scene, or following the face.
            var crop: SegmentInstruction.Picture.Crop?
            // Recording time = composition time × rate + offset (rate 2 at double speed).
            let rate = placed.segment.rate
            let offset = placed.segment.range.start + (file?.pictureDelay ?? 0) - start.seconds * rate
            if placed.segment.cropX != nil || resolved.video.followsFace {
                crop = .init(fixed: placed.segment.cropX,
                             track: resolved.video.followsFace ? faces[placed.segment.source] : nil,
                             sourceOffset: offset, sourceRate: rate)
            }
            return SegmentInstruction.Picture(trackID: trackID, zoom: placed.segment.zoom,
                                              orientation: file?.orientation ?? .up, segmentStart: time(resolved.zoomStart(of: placed.index)),
                                              still: file?.still, kenBurns: placed.segment.kenBurns,
                                              scene: CMTimeRange(start: time(scene.start), end: time(scene.end)),
                                              crop: crop, fitsOddShape: file?.isScreen ?? false,
                                              blur: placed.segment.blur?.radius,
                                              masks: placed.segment.blur == nil ? nil : masks[placed.segment.source],
                                              sourceOffset: offset, sourceRate: rate,
                                              color: placed.segment.color, background: resolved.video.background)
        }

        var layerVolumes: [VolumeTrack] = []
        let layers = try buildLayers(resolved, sources: sources, voices: voices, masks: masks,
                                     composition: composition, volumes: &layerVolumes)

        // Volumes (AUD-001): the main audio track gets a level per piece (scene volume, or a
        // muted stretch of a clip). Not `setVolume(_:at:)`: AVFoundation slides the volume
        // gradually from one of those points to the next, so a muted scene faded back up.
        // AVAudioMix volumes go from 0 to 1; louder than 100% is done by a tap (`GainSchedule`).
        let needsVolumes = resolved.segments.contains { $0.segment.volume != nil }

        // The scenes' sound goes on one audio track per sound file (and one for silence), not
        // all on one track. AVPlayer can't switch one track between different kinds of sound:
        // after a mono recording, a stereo intro (or a Voice Clean-up copy, which is Apple
        // Lossless) silenced the rest of the preview, and a volume boost's tap stopped there.
        // Only one of these tracks sounds at any moment; the others are empty there.
        var sceneAudio: [ObjectIdentifier: (track: AVMutableCompositionTrack, volumes: VolumeTrack?)] = [:]
        var sceneAudioOrder: [ObjectIdentifier] = []
        func sceneAudioTrack(for file: AVAssetTrack?) throws -> (track: AVMutableCompositionTrack, volumes: VolumeTrack?) {
            let key = file.map(ObjectIdentifier.init) ?? ObjectIdentifier(Silence.self)
            if let existing = sceneAudio[key] { return existing }
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw NSError(domain: "CompositionBuilder", code: 1) }
            let made = (track: track, volumes: needsVolumes ? VolumeTrack(track: track) : nil)
            sceneAudio[key] = made
            sceneAudioOrder.append(key)
            return made
        }

        for placed in resolved.segments {
            let seg = placed.segment
            // Times as CMTime with a fine timescale. The same values are used for the tracks
            // and the instructions, so the instructions tile the timeline exactly.
            let start = time(seg.range.start)
            // How long it plays (`duration`, timeline) and how much of the recording that is
            // (`sourceDuration`): different at another speed or for a freeze frame.
            let duration = time(seg.length)
            let sourceDuration = time(seg.range.duration)
            let rate = seg.rate
            guard duration > .zero else { continue }
            let file = sources[seg.source]
            let end = cursor + duration

            // insertTimeRange doesn't copy anything; it records "this part of the timeline
            // comes from that part of the file". At another speed the inserted stretch is then
            // scaled to its new length (scaleTimeRange); the player and the exporter keep the
            // sound's pitch (`audioTimePitchAlgorithm`). A freeze frame is silent.
            let sound = seg.hold == nil ? voices[seg.source] ?? file?.audio : nil
            let audio = try sceneAudioTrack(for: sound)
            audio.volumes?.set(seg.volume ?? 1, over: CMTimeRange(start: cursor, duration: duration))
            if let sound {
                try audio.track.insertTimeRange(CMTimeRange(start: start, duration: sourceDuration), of: sound, at: cursor)
                if rate != 1 { audio.track.scaleTimeRange(CMTimeRange(start: cursor, duration: sourceDuration), toDuration: duration) }
            } else {
                try Silence.fill(CMTimeRange(start: cursor, duration: duration), in: audio.track)  // a photo, a blank scene, a freeze
            }

            // The picture: shifted by any fades (its first part belongs to the previous fade,
            // and it runs on past its end into the next one). The fades are timeline times;
            // × rate gives the recording's.
            let fadeIn = into[placed.index].map { time($0.window.end - $0.cut) } ?? .zero
            let fadeOutBefore = outOf[placed.index].map { time($0.cut - $0.window.start) } ?? .zero
            let fadeOutAfter = outOf[placed.index].map { time($0.window.end - $0.cut) } ?? .zero
            let shown = CMTimeRange(start: cursor + fadeIn, end: end + fadeOutAfter)    // on the timeline
            let pictureRange = CMTimeRange(start: start + time(fadeIn.seconds * rate),
                                           end: start + sourceDuration + time(fadeOutAfter.seconds * rate))
            if let file, file.video != nil {
                try insertPicture(pictureRange, of: file, into: videoTrack, at: shown.start)
                if rate != 1 { videoTrack.scaleTimeRange(CMTimeRange(start: shown.start, duration: pictureRange.duration), toDuration: shown.duration) }
            } else {
                videoTrack.insertEmptyTimeRange(shown)
            }

            let main = picture(placed, track: videoTrack, start: cursor)
            let plain = CMTimeRange(start: cursor + fadeIn, end: end - fadeOutBefore)
            if plain.duration > .zero {
                instructions.append(SegmentInstruction(timeRange: plain, main: main, layers: layers, captions: captions))
            }

            if let t = outOf[placed.index] {
                // The fade into the next scene, across the cut at `end`.
                let window = CMTimeRange(start: end - fadeOutBefore, end: end + fadeOutAfter)
                let incoming = resolved.segments[t.index]
                if let blendTrack {
                    if window.start > blendTrackEnd {
                        blendTrack.insertEmptyTimeRange(CMTimeRange(start: blendTrackEnd, end: window.start))
                    }
                    // The incoming scene, starting `fadeOutBefore` early.
                    let inRate = incoming.segment.rate
                    let incomingStart = time(incoming.segment.range.start) - time(fadeOutBefore.seconds * inRate)
                    if let file = sources[incoming.segment.source], file.video != nil {
                        let wanted = time(window.duration.seconds * inRate)
                        try insertPicture(CMTimeRange(start: incomingStart, duration: wanted),
                                          of: file, into: blendTrack, at: window.start)
                        if inRate != 1 { blendTrack.scaleTimeRange(CMTimeRange(start: window.start, duration: wanted), toDuration: window.duration) }
                    } else {
                        blendTrack.insertEmptyTimeRange(window)
                    }
                    blendTrackEnd = window.end
                }
                instructions.append(SegmentInstruction(
                    timeRange: window, main: main,
                    blend: .init(picture: picture(incoming, track: blendTrack, start: end), window: window,
                                 incomingIsSecond: true, kind: t.transition.kind),
                    layers: layers, captions: captions))
            }
            if frameDuration == nil, file?.video != nil { frameDuration = file?.frameDuration }
            cursor = end
        }

        // AVMutableVideoComposition is deprecated in macOS 26 in favour of
        // AVVideoComposition.Configuration, but still works (spike gotcha 11).
        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = VideoCompositor.self
        videoComposition.renderSize = CGSize(width: resolved.video.canvas.width, height: resolved.video.canvas.height)
        // The output frame rate follows the first recording (EXP-001).
        videoComposition.frameDuration = frameDuration ?? CMTime(value: 1, timescale: 30)
        // Colour properties stay unset on purpose: the compositor receives the source's own
        // HDR frames and tone-maps them itself (spike gotcha 1).
        videoComposition.instructions = instructions
        var audioMix: AVMutableAudioMix?
        let tracks = sceneAudioOrder.compactMap { sceneAudio[$0]?.volumes } + layerVolumes
        for t in tracks { t.finish() }
        let params = tracks.map(\.parameters)
        if !params.isEmpty {
            audioMix = AVMutableAudioMix()
            audioMix?.inputParameters = params
        }
        return (composition, videoComposition, audioMix)
    }

    /// Puts `range` of a file's picture on `track` at `at`. Normally that's just the same stretch
    /// of the file. With "Fix sync" (the picture recorded late) the picture is taken from
    /// `pictureDelay` seconds later in the file, so it lines up with the sound, which isn't
    /// moved. Near the end of the file there's then no picture left for the last moment: the
    /// last frame is held for it (and, for a picture that's early, the first frame at the start).
    private static func insertPicture(_ range: CMTimeRange, of file: LoadedSource,
                                      into track: AVMutableCompositionTrack, at: CMTime) throws {
        guard let v = file.video else { return }
        guard file.pictureDelay != 0, file.videoRange.isValid, file.videoRange.duration > .zero else {
            try track.insertTimeRange(range, of: v, at: at)
            return
        }
        let have = file.videoRange
        let wanted = CMTimeRange(start: range.start + CMTime(seconds: file.pictureDelay, preferredTimescale: 600_000),
                                 duration: range.duration)
        // One frame, for holding a picture still.
        let frame = CMTimeMinimum(file.frameDuration, have.duration)
        // Shows the frame starting at `source` for `length`, at `position` (a one-frame
        // stretch slowed down to fill the time).
        func hold(_ source: CMTime, for length: CMTime, at position: CMTime) throws {
            guard length > .zero else { return }
            try track.insertTimeRange(CMTimeRange(start: source, duration: frame), of: v, at: position)
            track.scaleTimeRange(CMTimeRange(start: position, duration: frame), toDuration: length)
        }
        // Before the file's first picture (only if the picture was early).
        let before = CMTimeMinimum(CMTimeMaximum(have.start - wanted.start, .zero), wanted.duration)
        try hold(have.start, for: before, at: at)
        // The part the file has.
        let inside = wanted.intersection(have)
        if inside.duration > .zero {
            try track.insertTimeRange(inside, of: v, at: at + (inside.start - wanted.start))
        }
        // After its last picture.
        let afterStart = CMTimeMaximum(have.end, wanted.start)
        if wanted.end > afterStart {
            try hold(have.end - frame, for: wanted.end - afterStart, at: at + (afterStart - wanted.start))
        }
    }

    /// Puts the videos and sounds on layers into the composition, each on a track of its own
    /// for as long as it plays (items that overlap in time get different tracks), and
    /// returns what the compositor needs to draw the pictures. Sound from layer videos and
    /// sound/music items plays along with the scenes' sound.
    private static func buildLayers(_ resolved: ResolvedVideo, sources: [SourceID: LoadedSource],
                                    voices: [SourceID: AVAssetTrack], masks: [SourceID: MaskStore],
                                    composition: AVMutableComposition, volumes: inout [VolumeTrack]) throws -> LayerOverlays? {
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600_000) }
        // Tracks with the time each one is free from.
        var videoLanes: [(track: AVMutableCompositionTrack, free: CMTime)] = []
        // Sound tracks, each for one sound file only: AVPlayer goes silent when a track switches
        // between kinds of sound (a stereo music item, then a mono camera on the same track: the
        // Duolingo phone take's voice was silent in the preview, 2026-12-18).
        var audioLanes: [(track: AVMutableCompositionTrack, free: CMTime, file: ObjectIdentifier)] = []
        func audioLane(for file: AVAssetTrack, at start: CMTime) -> AVMutableCompositionTrack? {
            let key = ObjectIdentifier(file)
            if let i = audioLanes.firstIndex(where: { $0.file == key && $0.free <= start }) { return audioLanes[i].track }
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
            audioLanes.append((track, .zero, key))
            return track
        }
        func lane(_ lanes: inout [(track: AVMutableCompositionTrack, free: CMTime)], type: AVMediaType,
                  at start: CMTime) -> AVMutableCompositionTrack? {
            if let i = lanes.firstIndex(where: { $0.free <= start }) { return lanes[i].track }
            guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
            lanes.append((track, .zero))
            return track
        }
        func markUsed(_ lanes: inout [(track: AVMutableCompositionTrack, free: CMTime)], _ track: AVMutableCompositionTrack, until end: CMTime) {
            if let i = lanes.firstIndex(where: { $0.track === track }) { lanes[i].free = end }
        }

        // Where the picture ends: the scenes' lengths, rounded and added up exactly as `build`
        // lays them down.
        let pictureEnd = resolved.segments.reduce(CMTime.zero) { end, placed in
            let d = time(placed.segment.length)
            return d > .zero ? end + d : end
        }

        var overlays: [LayerOverlays.Overlay] = []
        // Items whose level isn't a plain 100%: their volume, and how it changes over time
        // (fades, lower under speech), per track.
        typealias Shaped = (range: CMTimeRange, volume: Double, points: [(time: Double, gain: Double)])
        var shaped: [CMPersistentTrackID: (track: AVMutableCompositionTrack, items: [Shaped])] = [:]
        // When someone speaks (only worked out if an item ducks under speech).
        let ducking = resolved.video.layers.contains { $0.items.contains { $0.duck != nil } }
        let speech = ducking ? AudioEnvelope.speech(resolved) : []
        for (depth, layer) in resolved.video.layers.enumerated() where layer.kind != .caption {
            for item in layer.items {
                guard case .media(let id, _) = item.content, let file = sources[id],
                      var span = resolved.itemTimes[item.id] else { continue }
                // Nothing plays past the end of the video: a track running on past the last
                // scene would make the composition longer than its picture, and AVFoundation
                // then refuses to play or export it (error -11841), e.g. music near the end.
                // The limit is the picture's exact end (`pictureEnd`): even a few microseconds
                // of sound past it counts as a gap with no picture.
                span = TimeRange(span.start, min(span.end, resolved.duration))
                guard span.duration > 0.01 else { continue }
                let start = time(span.start)
                let length = CMTimeMinimum(time(span.duration), pictureEnd - start)
                guard length > .zero else { continue }

                if let still = file.still {
                    guard !layer.kind.isAudio else { continue }
                    overlays.append(.init(time: CMTimeRange(start: start, duration: length), trackID: kCMPersistentTrackID_Invalid,
                                          still: still, orientation: .up, transform: item.transform, chromaKey: item.chromaKey,
                                          depth: depth, shape: item.shape, kenBurns: item.kenBurns,
                                          blendsLikeAWebPage: item.animation != nil,
                                          stage: item.animation?.placement.movesSpeaker == true ? item.animation?.placement : nil,
                                          solid: item.animation.map { $0.placement != .over } ?? false))
                    continue
                }
                // What plays when: normally one stretch from the item's in-point (the start of the
                // file unless its start was trimmed); a screen share locked to speech (REC-010)
                // plays each part of its recording wherever that speech now is.
                var plays: [(start: CMTime, offset: CMTime, length: CMTime)] = []
                if let pieces = resolved.lockedPieces[item.id] {
                    for piece in pieces {
                        let pieceStart = time(piece.timeline.start)
                        let pieceLength = CMTimeMinimum(time(piece.timeline.duration), pictureEnd - pieceStart)
                        if pieceLength > .zero { plays.append((pieceStart, time(piece.recordingStart), pieceLength)) }
                    }
                } else {
                    plays = [(start, time(max(0, item.mediaOffset ?? 0)), length)]
                }
                for play in plays {
                    let start = play.start, offset = play.offset
                    var length = play.length
                    if file.duration > .zero {
                        guard file.duration > offset else { continue }
                        length = CMTimeMinimum(length, file.duration - offset)
                    }
                    let range = CMTimeRange(start: offset, duration: length)
                    var trackID = kCMPersistentTrackID_Invalid
                    if file.video != nil, !layer.kind.isAudio, let track = lane(&videoLanes, type: .video, at: start) {
                        try insertPicture(range, of: file, into: track, at: start)
                        markUsed(&videoLanes, track, until: start + length)
                        trackID = track.trackID
                    }
                    // A voiceover with Voice Clean-up plays its cleaned-up copy (same timing as the file).
                    if let a = voices[id] ?? file.audio, let track = audioLane(for: a, at: start) {
                        try track.insertTimeRange(range, of: a, at: start)
                        if let i = audioLanes.firstIndex(where: { $0.track === track }) { audioLanes[i].free = start + length }
                        // The item's own level, fades and ducking (only tracks that need them).
                        let volume = item.volume ?? 1
                        let varies = AudioEnvelope.varies(item) && item.speechSync == nil
                        if volume != 1 || varies {
                            let playing = TimeRange(start.seconds, (start + length).seconds)
                            let points = varies ? AudioEnvelope.points(span: playing, item: item, speech: speech) : []
                            shaped[track.trackID, default: (track, [])].items.append((CMTimeRange(start: start, duration: length), volume, points))
                        }
                    }
                    // "Screen only" layout: the camera is heard (its track's sound) but not seen.
                    if trackID != kCMPersistentTrackID_Invalid, item.hidesPicture != true {
                        // Background blur: the strength, the recording's prepared outlines (if
                        // made yet), and how to turn composition time into recording time (the
                        // picture is taken `pictureDelay` later in the file, see insertPicture).
                        overlays.append(.init(time: CMTimeRange(start: start, duration: length), trackID: trackID, still: nil,
                                              orientation: file.orientation, transform: item.transform, chromaKey: item.chromaKey,
                                              blur: item.blur?.radius, masks: item.blur == nil ? nil : masks[id],
                                              sourceOffset: offset.seconds + file.pictureDelay - start.seconds,
                                              depth: depth, shape: item.shape, kenBurns: item.kenBurns,
                                          blendsLikeAWebPage: item.animation != nil,
                                          stage: item.animation?.placement.movesSpeaker == true ? item.animation?.placement : nil,
                                          solid: item.animation.map { $0.placement != .over } ?? false))
                    }
                }
            }
        }
        // Levels go onto each track in time order.
        for (_, entry) in shaped {
            let vt = VolumeTrack(track: entry.track)
            for s in entry.items.sorted(by: { $0.range.start < $1.range.start }) {
                vt.set(s.volume, shape: s.points, over: s.range)
            }
            volumes.append(vt)
        }
        return overlays.isEmpty ? nil : LayerOverlays(overlays: overlays)
    }
}

/// The sound level of one composition audio track over time (AUD-001). Each stretch gets a
/// flat level; where the level changes, it moves over 15 ms instead of jumping, so there's
/// no click. Stretches must be set in time order; anything not set plays at 100%.
/// Levels above 100% (up to 200%) are done by a `GainSchedule` tap; call `finish()` once all
/// stretches are set.
nonisolated final class VolumeTrack {
    let parameters: AVMutableAudioMixInputParameters
    let trackID: CMPersistentTrackID
    private var level: Float = 1
    private var end: CMTime = .zero

    init(track: AVMutableCompositionTrack) {
        parameters = AVMutableAudioMixInputParameters(track: track)
        trackID = track.trackID
    }

    private var boosts: [(start: Double, end: Double, gain: Float)] = []

    func set(_ volume: Double, over range: CMTimeRange) {
        // The mix does 0…100%; anything above is a boost by the tap.
        if volume > 1.001 { boosts.append((range.start.seconds, range.end.seconds, Float(min(volume, 2)))) }
        let v = Float(min(volume, 1))
        // Back to 100% in the gap since the last stretch.
        if range.start > end, level != 1 {
            ramp(level, 1, CMTimeRange(start: end, end: range.start))
            level = 1
        }
        let fade = CMTimeMinimum(CMTime(seconds: 0.015, preferredTimescale: 600_000), range.duration)
        if v != level, fade > .zero {
            ramp(level, v, CMTimeRange(start: range.start, duration: fade))
            ramp(v, v, CMTimeRange(start: range.start + fade, end: range.end))
        } else {
            ramp(v, v, range)
        }
        level = v
        end = range.end
    }

    /// Like `set`, but the level also slides along `points` (timeline seconds, a factor 0…1 on
    /// top of `volume`): fades and ducking. Each straight stretch between two points is one ramp.
    func set(_ volume: Double, shape points: [(time: Double, gain: Double)], over range: CMTimeRange) {
        guard points.count >= 2 else { set(volume, over: range); return }
        if volume > 1.001 { boosts.append((range.start.seconds, range.end.seconds, Float(min(volume, 2)))) }
        let v = min(volume, 1)
        if range.start > end, level != 1 {
            ramp(level, 1, CMTimeRange(start: end, end: range.start))
        }
        func t(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600_000) }
        for (a, b) in zip(points, points.dropFirst()) {
            ramp(Float(a.gain * v), Float(b.gain * v), CMTimeRange(start: t(a.time), end: t(b.time)))
        }
        level = Float(points[points.count - 1].gain * v)
        end = range.end
    }

    /// Attaches the boost tap, if any stretch is louder than 100%.
    func finish() {
        guard !boosts.isEmpty else { return }
        parameters.audioTapProcessor = GainSchedule(boosts).makeTap()
    }

    private func ramp(_ from: Float, _ to: Float, _ range: CMTimeRange) {
        guard range.duration > .zero else { return }
        parameters.setVolumeRamp(fromStartVolume: from, toEndVolume: to, timeRange: range)
    }
}
