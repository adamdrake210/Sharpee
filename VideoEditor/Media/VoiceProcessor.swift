import AVFoundation
import AudioToolbox
import Accelerate
import EditorCore

/// Voice Clean-up and the voice compressor (AUD-002/003). Makes a cleaned copy of a recording's
/// sound once, in the background, using Apple's built-in Audio Units:
///
///   original sound → (Lift quiet voices: quiet words turned up, from the transcript, `Leveller`)
///   → Sound Isolation (removes background noise and echo, keeps the voice;
///   the same engine as the Mic Mode "Voice Isolation" setting) → high-pass at 80 Hz (rumble,
///   wind) → Dynamics Processor (compressor: evens out quiet and loud words) → Peak Limiter.
///
/// The preview and the export then play that copy instead of the recording's own sound. It's
/// done ahead of time rather than live because Sound Isolation is a neural network: running
/// it once (about a second per minute of sound) keeps playback light and makes the export
/// sound exactly like the preview.
nonisolated enum VoiceProcessor {
    /// Where the cleaned copy for these settings is kept, inside the project package.
    static func cacheURL(package: URL, source: SourceID, cleanup: VoiceCleanup) -> URL {
        package.appending(path: "cache/voice/\(source)-\(cleanup.cacheKey)-v\(version).caf")
    }

    static let sampleRate = 48_000.0
    /// Raised whenever the processing changes, so older copies are made again.
    static let version = 1

    /// The finished cleaned copies for the recordings in `used` that have clean-up switched on.
    /// Copies still being made are left out: those recordings play their own sound meanwhile.
    static func readyCopies(project: Project, package: URL?, used: Set<SourceID>) -> [SourceID: URL] {
        guard let package else { return [:] }
        var copies: [SourceID: URL] = [:]
        for source in project.sources where used.contains(source.id) {
            guard let cleanup = source.voice, cleanup.isOn else { continue }
            let url = cacheURL(package: package, source: source.id, cleanup: cleanup)
            if FileManager.default.fileExists(atPath: url.path) { copies[source.id] = url }
        }
        return copies
    }

    /// Opens a cleaned copy. Keep the result while its track is used: a track whose file
    /// object has been let go of can't be put into a composition.
    static func load(_ url: URL) async -> LoadedSource? {
        try? await LoadedSource.load(url)
    }

    enum Failure: LocalizedError {
        case noSound, unavailable
        var errorDescription: String? {
            switch self {
            case .noSound: "The recording has no sound."
            case .unavailable: "This Mac's sound clean-up isn't available."
            }
        }
    }

    /// Makes the cleaned copy of `mediaURL`'s sound at `output`. `progress` gets 0…1.
    @concurrent
    /// `words`: the recording's transcribed word times, for Lift quiet voices.
    static func render(mediaURL: URL, cleanup: VoiceCleanup, words: [TimeRange] = [], to output: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        // 1. Decode the recording's sound to a plain temporary file (mono, 48 kHz).
        let decoded = output.deletingPathExtension().appendingPathExtension("decoding.caf")
        let processed = output.deletingPathExtension().appendingPathExtension("processed.caf")
        let partial = output.deletingPathExtension().appendingPathExtension("partial.caf")
        let lifted = output.deletingPathExtension().appendingPathExtension("lifted.caf")
        defer { for f in [decoded, lifted, processed, partial] { try? fm.removeItem(at: f) } }
        let loudest = try await decode(mediaURL, to: decoded) { progress($0 * 0.3) }
        try Task.checkCancellation()

        // 1b. Lift quiet voices: quiet words turned up before the other effects, so Voice Clean-up
        // and the compressor work on the evened-out sound and the limiter catches any peak.
        var effectsInput = decoded
        if cleanup.lift {
            let plan = Leveller.plan(words: words, rms: try readings(decoded))
            if !plan.isEmpty {
                try applyGain(plan, from: decoded, to: lifted)
                effectsInput = lifted
            }
        }

        // 2. Run it through the effects, faster than real time ("offline" rendering).
        let input = try AVAudioFile(forReading: effectsInput)
        let format = input.processingFormat
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        var chain: [AVAudioNode] = []
        if cleanup.noiseRemoval > 0.001 {
            let isolation = appleEffect(kAudioUnitSubType_AUSoundIsolation)
            // Parameter 0 is the wet/dry mix in percent: how much of the cleaned sound is used.
            isolation.auAudioUnit.parameterTree?.parameter(withAddress: 0)?.value = AUValue(min(1, cleanup.noiseRemoval) * 100)
            chain.append(isolation)
        }
        let highPass = AVAudioUnitEQ(numberOfBands: 1)
        highPass.bands[0].filterType = .highPass
        highPass.bands[0].frequency = 80
        highPass.bands[0].bypass = false
        chain.append(highPass)
        if cleanup.compress {
            // A gentle voice preset: words above -30 dB are turned down, then everything is
            // brought back up by 8 dB. Measured on a test take: loudness range 7.9 → 5.3 LU.
            // That would lift the background in pauses too, so below -50 dB a gentle expander
            // turns it down again (2:1); speech is untouched. Test take: pauses -60 → -74 dB.
            let compressor = appleEffect(kAudioUnitSubType_DynamicsProcessor)
            func set(_ id: AudioUnitParameterID, _ v: Float) {
                AudioUnitSetParameter(compressor.audioUnit, id, kAudioUnitScope_Global, 0, v, 0)
            }
            set(kDynamicsProcessorParam_Threshold, -30)
            set(kDynamicsProcessorParam_HeadRoom, 8)
            set(kDynamicsProcessorParam_AttackTime, 0.005)
            set(kDynamicsProcessorParam_ReleaseTime, 0.15)
            set(kDynamicsProcessorParam_ExpansionRatio, 2)
            set(kDynamicsProcessorParam_ExpansionThreshold, -50)
            set(6, 8)                           // master gain, dB (its constant is deprecated)
            chain.append(compressor)
        }
        chain.append(appleEffect(kAudioUnitSubType_PeakLimiter))

        engine.attach(player)
        chain.forEach(engine.attach)
        var previous: AVAudioNode = player
        for node in chain { engine.connect(previous, to: node, format: format); previous = node }
        engine.connect(previous, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        player.scheduleFile(input, at: nil, completionHandler: nil)   // (not the async version, which waits for playback)
        player.play()

        // The effects hold the sound back a little (Sound Isolation about 55 ms, though it reports
        // none), so render a bit past the end, then measure the delay and cut it off the start.
        let processedFile = try AVAudioFile(forWriting: processed, settings: format.settings,
                                            commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else { throw Failure.unavailable }
        let total = input.length
        let rendered = total + maxDelayFrames
        while engine.manualRenderingSampleTime < rendered {
            try Task.checkCancellation()
            let frames = AVAudioFrameCount(min(4096, rendered - engine.manualRenderingSampleTime))
            guard try engine.renderOffline(frames, to: buffer) == .success else { throw Failure.unavailable }
            try processedFile.write(from: buffer)
            if engine.manualRenderingSampleTime % (4096 * 100) == 0 {
                progress(0.3 + 0.6 * Double(engine.manualRenderingSampleTime) / Double(max(1, rendered)))
            }
        }
        engine.stop()
        let delay = try measureDelay(original: effectsInput, processed: processed, around: loudest)

        // 3. The copy: from the measured delay on, as Apple Lossless (about a third of the size
        // of plain samples, and no encoder delay, so it lines up exactly with the picture).
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: sampleRate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 16]
        let out = try AVAudioFile(forWriting: partial, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let source = try AVAudioFile(forReading: processed)
        source.framePosition = delay
        guard let chunk = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 65_536) else { throw Failure.unavailable }
        var copied: AVAudioFramePosition = 0
        while copied < total {
            try Task.checkCancellation()
            try source.read(into: chunk, frameCount: AVAudioFrameCount(min(65_536, total - copied)))
            guard chunk.frameLength > 0 else { break }
            try out.write(from: chunk)
            copied += AVAudioFramePosition(chunk.frameLength)
        }
        // Only a finished copy gets the real name, so a half-made one is never played.
        try? fm.removeItem(at: output)
        try fm.moveItem(at: partial, to: output)
        progress(1)
    }

    /// The most delay looked for: 300 ms.
    private static let maxDelayFrames = AVAudioFramePosition(0.3 * 48_000)

    /// How many samples later the processed sound is than the original: compares 8 s of the
    /// loudest speech in both at every delay up to 300 ms and takes the best match (first at a
    /// quarter of the sample rate, then exactly). 0 if nothing matches clearly.
    private static func measureDelay(original: URL, processed: URL, around second: Int) throws -> AVAudioFramePosition {
        let length = AVAudioFramePosition(8 * sampleRate)
        func read(_ url: URL, from start: AVAudioFramePosition, count: AVAudioFramePosition) throws -> [Float] {
            let file = try AVAudioFile(forReading: url)
            guard start < file.length,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)) else { return [] }
            file.framePosition = start
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(count, file.length - start)))
            return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
        let start = max(0, AVAudioFramePosition(Double(second) * sampleRate) - length / 2)
        let a = try read(original, from: start, count: length)
        let b = try read(processed, from: start, count: length + maxDelayFrames)
        // Files can read back slightly fewer samples than asked for; compare what's there.
        let n = min(a.count, b.count - Int(maxDelayFrames))
        guard n > 48_000 else { return 0 }
        func dot(_ x: [Float], _ y: [Float], at lag: Int, count: Int) -> Float {
            var r: Float = 0
            x.withUnsafeBufferPointer { xp in
                y.withUnsafeBufferPointer { yp in vDSP_dotpr(xp.baseAddress!, 1, yp.baseAddress! + lag, 1, &r, vDSP_Length(count)) }
            }
            return r
        }
        // Coarse: every 4th sample (12 kHz), averaged.
        func quarter(_ x: [Float]) -> [Float] { stride(from: 0, to: x.count - 3, by: 4).map { (x[$0] + x[$0+1] + x[$0+2] + x[$0+3]) / 4 } }
        let qa = quarter(Array(a[..<n])), qb = quarter(b)
        var best = 0, bestScore: Float = -.infinity
        for lag in 0...(Int(maxDelayFrames) / 4) {
            let score = dot(qa, qb, at: lag, count: min(qa.count, qb.count - lag))
            if score > bestScore { best = lag; bestScore = score }
        }
        guard bestScore > 0 else { return 0 }
        // Fine: around the coarse answer, sample by sample.
        var fine = best * 4, fineScore: Float = -.infinity
        for lag in max(0, best * 4 - 4)...min(Int(maxDelayFrames), best * 4 + 4) {
            let score = dot(a, b, at: lag, count: n)
            if score > fineScore { fine = lag; fineScore = score }
        }
        return AVAudioFramePosition(fine)
    }

    /// The loudness readings of a mono file for the leveller: RMS of every `Leveller.frame`.
    static func readings(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let size = Int((Leveller.frame * file.processingFormat.sampleRate).rounded())   // 480 samples
        guard size > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(size * 100)) else {
            throw Failure.unavailable
        }
        var out: [Float] = []
        out.reserveCapacity(Int(file.length) / size + 1)
        var pendingSum: Float = 0, pendingCount = 0      // the reading being added up
        while file.framePosition < file.length {
            try file.read(into: buffer)
            let n = Int(buffer.frameLength)
            guard n > 0 else { break }
            let samples = buffer.floatChannelData![0]
            // A read can return fewer samples than asked for, so a reading can span two reads:
            // its sum carries over (counting a part-reading as a whole one would slowly move
            // every later reading away from its time; it put a lift ~1 s off after 100 s).
            var i = 0
            while i < n {
                let take = min(size - pendingCount, n - i)
                var sum: Float = 0
                vDSP_svesq(samples + i, 1, &sum, vDSP_Length(take))
                pendingSum += sum
                pendingCount += take
                i += take
                if pendingCount == size {
                    out.append(sqrt(pendingSum / Float(size)))
                    pendingSum = 0
                    pendingCount = 0
                }
            }
        }
        if pendingCount > 0 { out.append(sqrt(pendingSum / Float(pendingCount))) }
        return out
    }

    /// Copies a mono file, multiplied by the leveller's gain curve.
    static func applyGain(_ plan: [Leveller.Point], from input: URL, to output: URL) throws {
        let source = try AVAudioFile(forReading: input)
        let format = source.processingFormat
        let rate = format.sampleRate
        let out = try AVAudioFile(forWriting: output, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000) else { throw Failure.unavailable }
        let block = 48           // the gain is worked out every 1 ms and goes in a straight line between
        var position: AVAudioFramePosition = 0
        while source.framePosition < source.length {
            try Task.checkCancellation()
            try source.read(into: buffer)
            let n = Int(buffer.frameLength)
            guard n > 0 else { break }
            let samples = buffer.floatChannelData![0]
            for start in stride(from: 0, to: n, by: block) {
                let count = min(block, n - start)
                let t0 = Double(position + AVAudioFramePosition(start)) / rate
                var g0 = Float(Leveller.gain(at: t0, in: plan))
                let g1 = Float(Leveller.gain(at: t0 + Double(count) / rate, in: plan))
                if g0 == 1 && g1 == 1 { continue }
                var step = (g1 - g0) / Float(count)
                // samples[i] *= g0 + i·step (Accelerate: a gain ramp in one call).
                vDSP_vrampmul(samples + start, 1, &g0, &step, samples + start, 1, vDSP_Length(count))
            }
            try out.write(from: buffer)
            position += AVAudioFramePosition(n)
        }
    }

    private static func appleEffect(_ subType: OSType) -> AVAudioUnitEffect {
        AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: subType,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    }

    /// The recording's sound as mono 48 kHz samples in a file. Starts at the recording's time 0
    /// (silence is added if the sound starts a little later than the picture), so the copy's
    /// times match the recording's.
    /// Returns the loudest second (where speech is surest), for measuring the effects' delay.
    @discardableResult
    private static func decode(_ url: URL, to output: URL, progress: (Double) -> Void) async throws -> Int {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure.noSound }
        let duration = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1])
        reader.add(readerOutput)
        guard reader.startReading() else { throw reader.error ?? Failure.noSound }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
            throw Failure.unavailable
        }
        let file = try AVAudioFile(forWriting: output, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        var written: AVAudioFramePosition = 0
        var energy: [Float] = []           // per second
        while let sample = readerOutput.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let frames = CMSampleBufferGetNumSamples(sample)
            guard frames > 0, let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            // Silence up to where this block starts (only ever at the very beginning).
            let at = AVAudioFramePosition((CMSampleBufferGetPresentationTimeStamp(sample).seconds * sampleRate).rounded())
            if at > written, let gap = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(at - written)) {
                gap.frameLength = gap.frameCapacity
                memset(gap.floatChannelData![0], 0, Int(gap.frameLength) * MemoryLayout<Float>.size)   // silence
                try file.write(from: gap)
                written = at
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { continue }
            buffer.frameLength = AVAudioFrameCount(frames)
            let status = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: frames * MemoryLayout<Float>.size,
                                                    destination: buffer.floatChannelData![0])
            guard status == kCMBlockBufferNoErr else { continue }
            try file.write(from: buffer)
            var sum: Float = 0
            vDSP_svesq(buffer.floatChannelData![0], 1, &sum, vDSP_Length(frames))
            let second = Int(Double(written) / sampleRate)
            if energy.count <= second { energy += Array(repeating: 0, count: second + 1 - energy.count) }
            energy[second] += sum
            written += AVAudioFramePosition(frames)
            if duration > 0 { progress(min(1, Double(written) / sampleRate / duration)) }
        }
        if reader.status == .failed { throw reader.error ?? Failure.noSound }
        // Silence to the end of the recording (its picture often runs a little longer than its
        // sound), so the copy covers every scene cut from it.
        let total = AVAudioFramePosition((duration * sampleRate).rounded(.up))
        if total > written, let tail = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total - written)) {
            tail.frameLength = tail.frameCapacity
            memset(tail.floatChannelData![0], 0, Int(tail.frameLength) * MemoryLayout<Float>.size)
            try file.write(from: tail)
        }
        return energy.indices.max { energy[$0] < energy[$1] } ?? 0
    }
}
