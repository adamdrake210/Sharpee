import AVFoundation

/// For testing (`-testValidateTo file.txt`): asks AVFoundation whether a video composition is
/// valid, and writes down what's wrong with it if not (empty or overlapping instruction time
/// ranges, missing tracks…). AVFoundation itself only says "invalid" (error -11841).
enum CompositionCheck {
    @MainActor
    static func write(_ videoComposition: AVVideoComposition, asset: AVAsset, to path: String) {
        let recorder = Recorder()
        let range = CMTimeRange(start: .zero, duration: asset.duration)
        let valid = videoComposition.isValid(for: asset, timeRange: range, validationDelegate: recorder)
        var lines = ["valid: \(valid)", "asset duration: \(asset.duration.seconds)"]
        for t in asset.tracks { lines.append("track \(t.trackID) \(t.mediaType.rawValue): \(t.timeRange.start.seconds)–\(t.timeRange.end.seconds)") }
        for case let i as AVVideoCompositionInstructionProtocol in videoComposition.instructions {
            lines.append("instruction \(i.timeRange.start.seconds)–\(i.timeRange.end.seconds) tracks \(i.requiredSourceTrackIDs ?? [])")
        }
        lines += recorder.problems
        try? lines.joined(separator: "\n").write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
    }

    private final class Recorder: NSObject, AVVideoCompositionValidationHandling {
        var problems: [String] = []
        func videoComposition(_ c: AVVideoComposition, shouldContinueValidatingAfterFindingInvalidValueForKey key: String) -> Bool {
            problems.append("PROBLEM invalid value for \(key)"); return true
        }
        func videoComposition(_ c: AVVideoComposition, shouldContinueValidatingAfterFindingEmptyTimeRange range: CMTimeRange) -> Bool {
            problems.append("PROBLEM gap with no instruction: \(range.start.seconds)–\(range.end.seconds)"); return true
        }
        func videoComposition(_ c: AVVideoComposition, shouldContinueValidatingAfterFindingInvalidTimeRangeIn i: any AVVideoCompositionInstructionProtocol) -> Bool {
            problems.append("PROBLEM bad instruction time range: \(i.timeRange.start.seconds)–\(i.timeRange.end.seconds)"); return true
        }
        func videoComposition(_ c: AVVideoComposition, shouldContinueValidatingAfterFindingInvalidTrackIDIn i: any AVVideoCompositionInstructionProtocol,
                              layerInstruction: AVVideoCompositionLayerInstruction, asset: AVAsset) -> Bool {
            problems.append("PROBLEM bad track id in instruction \(i.timeRange.start.seconds)"); return true
        }
    }
}
