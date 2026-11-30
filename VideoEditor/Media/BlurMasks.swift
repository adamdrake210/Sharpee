import Accelerate
import AVFoundation
import CoreImage
import Vision
import EditorCore

/// Background blur's prepared outlines (FX-001, part 2). Finding the person live (`PersonSegmenter`)
/// has to use Vision's quicker `.balanced` quality, whose edges are a bit soft. So, in the
/// background, every frame of a blurred recording is looked at once with the best quality
/// (`.accurate`, which gets hair right but is too slow to do while playing), and the result
/// is saved in the project. The preview and the export then just read it, which is also
/// much faster than running Vision on every frame.
///
/// The outlines ("masks") are black-and-white pictures, white where the person is, 512 pixels
/// wide, one per frame of the file, kept by their time in the recording, so cutting and
/// moving scenes never makes them wrong. Each is compressed (LZFSE: they're mostly flat
/// black and white, ~5 KB each), about 280 MB per 30 minutes of video, in
/// `<project>/cache/masks/<recording>-v1.masks`.
///
/// The file: the compressed masks one after another, then a list of (time, where, how big)
/// for each, then a footer saying where the list starts. Written to a `.partial` file and
/// renamed when complete, so a half-finished file is never used.
nonisolated final class MaskStore: Sendable {
    static let version = 1
    static let width = 512

    private let data: Data
    private let times: [Double]
    private let spans: [(offset: Int, length: Int)]
    let size: (width: Int, height: Int)
    /// The usual time between frames.
    private let interval: Double

    static func cacheURL(package: URL, source: SourceID) -> URL {
        package.appending(path: "cache/masks/\(source)-v\(version).masks")
    }

    /// Opens a finished mask file, or nil if there isn't one (or it's damaged). The file is
    /// "mapped": it stays on disk and parts are read only when they're needed.
    static func open(package: URL, source: SourceID) -> MaskStore? {
        guard let data = try? Data(contentsOf: cacheURL(package: package, source: source), options: .alwaysMapped) else { return nil }
        return MaskStore(data: data)
    }

    private init?(data: Data) {
        // Footer: index offset (8 bytes), count, width, height (4 bytes each), "VEMK".
        let footer = 8 + 4 * 3 + 4
        guard data.count >= footer, data.suffix(4).elementsEqual("VEMK".utf8) else { return nil }
        let f = data.count - footer
        let indexStart = Int(data.readInt(UInt64.self, at: f))
        let count = Int(data.readInt(UInt32.self, at: f + 8))
        let width = Int(data.readInt(UInt32.self, at: f + 12)), height = Int(data.readInt(UInt32.self, at: f + 16))
        guard count > 0, width > 0, height > 0, indexStart + count * 20 == f else { return nil }
        var times: [Double] = [], spans: [(Int, Int)] = []
        times.reserveCapacity(count); spans.reserveCapacity(count)
        for i in 0..<count {
            let at = indexStart + i * 20
            times.append(Double(bitPattern: data.readInt(UInt64.self, at: at)))
            spans.append((Int(data.readInt(UInt64.self, at: at + 8)), Int(data.readInt(UInt32.self, at: at + 16))))
        }
        self.data = data; self.times = times; self.spans = spans; self.size = (width, height)
        interval = count > 1 ? max(0.001, (times[count - 1] - times[0]) / Double(count - 1)) : 1.0 / 30
    }

    /// The mask of the frame showing at `time` (seconds into the recording): the last frame at
    /// or before it, as AVFoundation shows. nil if there's none close enough.
    func mask(at time: Double) -> CIImage? {
        // Binary search for the first frame after time (+1 ms, for rounding).
        var lo = 0, hi = times.count
        while lo < hi { let mid = (lo + hi) / 2; if times[mid] <= time + 0.001 { lo = mid + 1 } else { hi = mid } }
        let i = lo - 1
        guard i >= 0, time - times[i] < interval * 1.5 else { return nil }
        let span = spans[i]
        guard let raw = try? (data.subdata(in: span.offset..<span.offset + span.length) as NSData).decompressed(using: .lzfse) as Data,
              raw.count == size.width * size.height else { return nil }
        // .L8: one 8-bit channel. No colour space: a mask is data, not a colour, so Core
        // Image mustn't colour-manage it.
        return CIImage(bitmapData: raw, bytesPerRow: size.width, size: CGSize(width: size.width, height: size.height),
                       format: .L8, colorSpace: nil)
    }

    // MARK: Making them

    /// Looks at every frame of the recording with Vision's best person finder and saves the
    /// masks. `progress` gets 0…1. Runs at about real time (the M0 spike: 0.98× at 1080p).
    @concurrent
    static func make(mediaURL: URL, package: URL, source: SourceID,
                     progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: mediaURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "The recording has no picture."])
        }
        let duration = try await asset.load(.duration).seconds
        let natural = try await track.load(.naturalSize)
        let reader = try AVAssetReader(asset: asset)
        // 8-bit frames are plenty to find a person (HDR 10-bit files are converted).
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }

        // The mask keeps the frame's shape (as stored in the file, before turning it upright,
        // like the frames the compositor gets).
        let width = Self.width
        let height = max(2, Int((Double(width) * natural.height / max(1, natural.width)).rounded()))
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        // A sequence handler smooths the mask from one frame to the next.
        let handler = VNSequenceRequestHandler()

        let final = cacheURL(package: package, source: source)
        try FileManager.default.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = final.appendingPathExtension("partial")
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        let file = try FileHandle(forWritingTo: partial)
        defer { try? file.close() }
        var index = Data()
        var written = 0, count = 0
        var small = [UInt8](repeating: 0, count: width * height)

        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let frame = sample.imageBuffer else { continue }
            let time = sample.presentationTimeStamp.seconds
            try handler.perform([request], on: frame)
            guard let mask = request.results?.first?.pixelBuffer else { continue }
            shrink(mask, into: &small, width: width, height: height)
            guard let packed = try? (Data(small) as NSData).compressed(using: .lzfse) as Data else { continue }
            try file.write(contentsOf: packed)
            index.appendInt(time.bitPattern)
            index.appendInt(UInt64(written))
            index.appendInt(UInt32(packed.count))
            written += packed.count
            count += 1
            if count % 30 == 0, duration > 0 { progress(min(1, time / duration)) }
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
        guard count > 0 else { throw CocoaError(.fileReadCorruptFile) }
        // The list and the footer, then the finished file takes its real name.
        var footer = Data()
        footer.appendInt(UInt64(written))
        footer.appendInt(UInt32(count)); footer.appendInt(UInt32(width)); footer.appendInt(UInt32(height))
        footer.append(contentsOf: "VEMK".utf8)
        try file.write(contentsOf: index + footer)
        try file.close()
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: partial, to: final)
    }

    /// Scales Vision's mask (e.g. 2016×1512, any shape) to width×height. The mask covers the
    /// whole frame whatever its shape, so it's stretched in each direction separately.
    private static func shrink(_ mask: CVPixelBuffer, into out: inout [UInt8], width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return }
        var source = vImage_Buffer(data: base, height: vImagePixelCount(CVPixelBufferGetHeight(mask)),
                                   width: vImagePixelCount(CVPixelBufferGetWidth(mask)),
                                   rowBytes: CVPixelBufferGetBytesPerRow(mask))
        out.withUnsafeMutableBytes { bytes in
            var dest = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(height),
                                     width: vImagePixelCount(width), rowBytes: width)
            _ = vImageScale_Planar8(&source, &dest, nil, vImage_Flags(kvImageHighQualityResampling))
        }
    }
}

// Little helpers for reading and writing numbers in the mask file (little-endian).
private extension Data {
    nonisolated func readInt<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
        var value: T = 0
        _ = Swift.withUnsafeMutableBytes(of: &value) { copyBytes(to: $0, from: (startIndex + offset)..<(startIndex + offset + MemoryLayout<T>.size)) }
        return T(littleEndian: value)
    }
    nonisolated mutating func appendInt<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
