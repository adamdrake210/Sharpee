import AVFoundation
import Foundation
import NaturalLanguage
import EditorCore

/// Transcribes a recording with whisper.cpp (design doc §7, TXT-001/005).
///
/// Steps:
/// 1. Read the soundtrack as 16 kHz mono 16-bit audio (what whisper expects) with AVAssetReader.
/// 2. Measure loudness every 10 ms and cut the audio into ~25 s chunks at pauses
///    (`AudioChunker`), skipping silent ones.
/// 3. Write each chunk as a WAV file and run `whisper-cli` once over all of them, told the
///    user's non-English language if they speak one (`SpokenLanguages.whisperLanguage`; see
///    `runWhisper` for why that also works for English speech). A chunk where whisper got
///    stuck repeating itself is recognised again in the language around it (`redoLoopingChunks`).
///    whisper is shown an example of word-for-word speech (`verbatimStyle`), so it keeps
///    restarts, repeats and fillers instead of tidying them away.
/// 4. Read whisper's JSON (one word per entry) and build the transcript (`TranscriptAssembly`).
/// 5. Tag each sentence with the user's language it is in, from its text with Apple's language recogniser.
///
/// whisper.cpp runs as a separate program (Homebrew's `whisper-cli`) with Metal acceleration.
/// `nonisolated`: all of this runs in the background, off the main thread.
nonisolated struct Transcriber {
    let sourceURL: URL
    /// Scratch folder for the chunk files; deleted afterwards.
    let workFolder: URL
    /// Names and words to spell right (TXT-010): a hint for whisper, and fixes afterwards.
    var vocabulary = Vocabulary()
    /// The languages the speaker uses (Settings), read when the job is made.
    var spoken: [Language] = SpokenLanguages.current

    enum Failure: LocalizedError {
        case whisperMissing, modelMissing(URL), whisperFailed(String)
        var errorDescription: String? {
            switch self {
            case .whisperMissing: "whisper.cpp isn't installed. Install it with: brew install whisper-cpp"
            case .modelMissing(let url): "The speech model is missing (\(url.lastPathComponent)). It should be in \(url.deletingLastPathComponent().path)."
            case .whisperFailed(let detail): "Transcription failed: \(detail)"
            }
        }
    }

    static let modelURL = URL.applicationSupportDirectory
        .appending(path: "VideoEditor/models/ggml-large-v3-turbo.bin")

    static var whisperURL: URL? {
        ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"]
            .map { URL(fileURLWithPath: $0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static let sampleRate = 16_000.0

    /// The result: the words, and the quiet stretches of the audio (for the pause tools).
    struct Result: Sendable {
        var words: [Word] = []
        var pauses: [TimeRange] = []
    }

    /// Runs the whole job. `progress` is called (on a background thread) with 0…1.
    @concurrent
    func run(progress: @escaping @Sendable (Double) -> Void) async throws -> Result {
        guard let whisper = Self.whisperURL else { throw Failure.whisperMissing }
        guard FileManager.default.fileExists(atPath: Self.modelURL.path) else { throw Failure.modelMissing(Self.modelURL) }

        guard let audio = try await Self.readAudio(sourceURL) else { return Result() }   // no soundtrack: nothing to say
        progress(0.02)

        let levels = Self.levels(audio.samples)
        let pauses = WordTiming.pauses(levels, start: audio.startTime)
        let chunks = AudioChunker.chunks(levels)
        guard !chunks.isEmpty else { return Result(pauses: pauses) }

        try? FileManager.default.removeItem(at: workFolder)
        try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workFolder) }

        var files: [URL] = []
        for (i, range) in chunks.enumerated() {
            let url = workFolder.appending(path: String(format: "chunk-%04d.wav", i))
            let a = Int(range.start * Self.sampleRate), b = min(audio.samples.count, Int(range.end * Self.sampleRate))
            try Self.writeWAV(audio.samples[a..<b], to: url)
            files.append(url)
        }
        progress(0.05)

        let prompt = Self.prompt(vocabulary: vocabulary.prompt, spoken: spoken)
        let language = SpokenLanguages.whisperLanguage(spoken)
        try await Self.runWhisper(whisper, files: files, prompt: prompt, language: language.rawValue) { p in progress(0.05 + 0.9 * p) }

        // Each chunk's words (nil if whisper wrote nothing for it).
        var results: [RecognizedChunk?] = files.map { file in
            (try? Data(contentsOf: URL(fileURLWithPath: file.path + ".json"))).flatMap { try? Self.parse($0) }
        }
        try await Self.redoLoopingChunks(&results, files: files, whisper: whisper, prompt: prompt, spoken: spoken)
        progress(0.98)

        var recognized: [RecognizedChunk] = []
        for (result, range) in zip(results, chunks) {
            guard var chunk = result else { continue }
            // Chunk times are relative to the chunk; also add where the soundtrack starts in
            // the file (usually 0).
            chunk.offset = audio.startTime + range.start
            recognized.append(chunk)
        }
        // Word edges are matched to the pauses in the audio (WordTiming).
        var words = TranscriptAssembly.words(from: recognized, levels: levels, levelsStart: audio.startTime, spoken: spoken)
        let spoken = spoken
        TranscriptAssembly.tagLanguages(&words, fallback: language) { Self.sentenceLanguage($0, among: spoken) }
        // "Misheard as" fixes from the vocabulary (the words keep what was heard).
        vocabulary.correct(&words)
        progress(1)
        return Result(words: words, pauses: pauses)
    }

    /// An example of the style wanted, given to whisper as if it were the text just before each
    /// chunk. whisper learnt from tidied-up subtitles, so on its own it leaves out restarts
    /// ("I think I'm going to go with more- I think I'm going to go along…"), repeats and
    /// fillers, which are exactly the words to cut when editing. Shown speech written word for
    /// word, it keeps them (tested on a long English video and an all-Czech one; the Czech
    /// example also stopped made-up Czech loops). The examples of languages the user doesn't
    /// speak are left out.
    static let verbatimStyle = "Um, so, I- I think, uh, I am going to, I am going to go with, like, the- the plan."
    static let verbatimStyleIn: [Language: String] = [.cs: "Ahoj, tak, no, já jsem, já jsem tady, ehm."]

    /// Any vocabulary (names and words to spell right), then the style examples. They go
    /// last: whisper reads only the end of a long prompt, and the end is what it continues.
    static func prompt(vocabulary: String?, spoken: [Language] = [.en]) -> String {
        ([vocabulary, verbatimStyle] + spoken.map { verbatimStyleIn[$0] }).compactMap { $0 }.joined(separator: " ")
    }

    /// Step 3b: whisper, told e.g. Czech, sometimes gets stuck repeating made-up Czech over
    /// English speech (`WhisperLoops`), e.g. when a chunk starts with "And…" ("a" is Czech
    /// too). Such a chunk is recognised again in the language spoken around it (the chunks
    /// before and after), and the new words are kept if they loop less.
    static func redoLoopingChunks(_ results: inout [RecognizedChunk?], files: [URL], whisper: URL,
                                  prompt: String?, spoken: [Language]) async throws {
        let first = results          // the first answers (a closure can't read an inout parameter)
        let text = { (i: Int) -> [String] in first.indices.contains(i) ? (first[i]?.words.map(\.text) ?? []) : [] }
        let looping = results.indices.filter { WhisperLoops.isLooping(text($0)) }
        guard !looping.isEmpty else { return }

        // The language around each looping chunk. Unless its neighbours are clearly in the
        // language whisper was told, it's the speaker's other language (usually English).
        let told = SpokenLanguages.whisperLanguage(spoken)
        let other = spoken.first { $0 != told } ?? told
        var byLanguage: [String: [Int]] = [:]
        for i in looping {
            let around = [i - 1, i + 1].filter { !looping.contains($0) }.flatMap(text).joined(separator: " ")
            let heard = sentenceLanguage(around, among: spoken) ?? other
            byLanguage[heard.rawValue, default: []].append(i)
        }
        for (language, indices) in byLanguage {
            // Copies with their own names, so the first answers aren't overwritten.
            var retries: [URL] = []
            for i in indices {
                let copy = files[i].deletingLastPathComponent().appending(path: "retry-" + files[i].lastPathComponent)
                try? FileManager.default.removeItem(at: copy)
                try FileManager.default.copyItem(at: files[i], to: copy)
                retries.append(copy)
            }
            // The same language again needs something different to get out of the loop: no
            // carried-over context and a beam search.
            let extra = language == told.rawValue ? ["-mc", "0", "-bs", "5"] : []
            try await runWhisper(whisper, files: retries, prompt: prompt, language: language, extra: extra) { _ in }
            for (i, copy) in zip(indices, retries) {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: copy.path + ".json")),
                      let again = try? parse(data) else { continue }
                if WhisperLoops.loopedWordCount(again.words.map(\.text)) < WhisperLoops.loopedWordCount(text(i)) {
                    results[i] = again
                }
            }
        }
    }

    /// Which of the user's languages one sentence is in, or nil when the text doesn't say
    /// clearly (short sentences like "OK." or "A.I.", names). Uses Apple's NaturalLanguage
    /// framework, limited to the languages the user speaks; with just one, it's that one.
    ///
    /// Each clause (split at , ; :) is recognised on its own and votes by its length, because
    /// the recogniser weighs a few accented words heavily: "Hej Čači PT, can you speak to me
    /// in Czech and judge my level…" came out 96% Czech as one string.
    static func sentenceLanguage(_ text: String, among spoken: [Language] = SpokenLanguages.current) -> Language? {
        guard spoken.count > 1 else { return spoken.first }
        func letters<S: StringProtocol>(_ s: S) -> Int { s.unicodeScalars.filter(CharacterSet.letters.contains).count }
        let total = letters(text)
        guard total > 0 else { return nil }
        // NaturalLanguage names Chinese by script ("zh-Hans"); every other code is the same.
        let constraints = spoken.flatMap { $0 == Language(rawValue: "zh")
            ? [NLLanguage.simplifiedChinese, .traditionalChinese] : [NLLanguage(rawValue: $0.rawValue)] }
        var score: [Language: Double] = [:]
        for clause in text.split(whereSeparator: { ",;:".contains($0) }) {
            let n = Double(letters(clause))
            guard n > 0 else { continue }
            let recognizer = NLLanguageRecognizer()
            recognizer.languageConstraints = constraints
            recognizer.processString(String(clause))
            for (language, p) in recognizer.languageHypotheses(withMaximum: constraints.count) {
                score[Language(rawValue: language.rawValue), default: 0] += n * p
            }
        }
        let sum = score.values.reduce(0, +)
        guard sum > 0, let best = score.max(by: { $0.value < $1.value }) else { return nil }
        // A word or two says little ("A.I." is 78% "Czech"), so short text must be very sure.
        guard best.value / sum >= (total < 6 ? 0.9 : 0.7) else { return nil }
        return best.key
    }

    // MARK: Audio

    /// The first soundtrack as 16 kHz mono Int16 samples, and the time it starts at.
    static func readAudio(_ url: URL) async throws -> (samples: [Int16], startTime: Double)? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        // AVAssetReader converts to the format we ask for (resampling and mixing down to mono).
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure.whisperFailed("couldn't read the audio") }

        var samples: [Int16] = []
        var startTime: Double?
        while let buffer = output.copyNextSampleBuffer() {
            if startTime == nil { startTime = CMSampleBufferGetPresentationTimeStamp(buffer).seconds }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Int16>.size
            let old = samples.count
            samples.append(contentsOf: repeatElement(0, count: count))
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 2,
                                               destination: raw.baseAddress! + old * 2)
            }
        }
        if reader.status == .failed { throw reader.error ?? Failure.whisperFailed("couldn't read the audio") }
        return (samples, max(0, startTime ?? 0))
    }

    /// Loudness (dBFS) per 10 ms.
    static func levels(_ samples: [Int16]) -> AudioChunker.Levels {
        let frame = Int(sampleRate / 100)
        var db: [Float] = []
        db.reserveCapacity(samples.count / frame + 1)
        var i = 0
        while i < samples.count {
            let end = min(samples.count, i + frame)
            var sum: Float = 0
            for j in i..<end { let v = Float(samples[j]) / 32768; sum += v * v }
            let rms = (sum / Float(end - i)).squareRoot()
            db.append(20 * log10(max(rms, 1e-6)))
            i = end
        }
        return .init(db: db, frameSeconds: 0.01)
    }

    /// A plain 16-bit mono WAV file.
    static func writeWAV(_ samples: ArraySlice<Int16>, to url: URL) throws {
        var data = Data()
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); put32(36 + bytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); put32(16); put16(1); put16(1)
        put32(UInt32(sampleRate)); put32(UInt32(sampleRate) * 2); put16(2); put16(16)
        data.append(contentsOf: Array("data".utf8)); put32(bytes)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url)
    }

    // MARK: whisper.cpp

    /// Runs whisper-cli over all chunk files in one go (the model loads once).
    static func runWhisper(_ exe: URL, files: [URL], prompt: String? = nil, language: String,
                           extra: [String] = [], progress: @escaping @Sendable (Double) -> Void) async throws {
        let process = Process()
        process.executableURL = exe
        var args = [
            "-m", modelURL.path,
            // Always one fixed language (`SpokenLanguages.whisperLanguage`). whisper's own
            // language detection is unreliable for a speaker with an accent (on an all-Czech
            // video it said "English" for 15 of 23 chunks), and whatever language it's told, it
            // *writes* in, i.e. it translated those chunks. Told "Czech", it still writes
            // English speech in English (tested on a 5-minute English video), and Czech words
            // inside English come out better. (A chunk that went wrong is redone in the other
            // language: `redoLoopingChunks`.)
            "-l", language,
            "-ojf",                // write <file>.json next to each input, with token details
            "-ml", "1", "-sow",    // one entry per word, split at word boundaries
            // DTW timing: a much better start time for each token (`t_dtw`) than whisper's
            // default word times. Needs flash attention off (`-nfa`); costs ~20% more time.
            "-dtw", "large.v3.turbo", "-nfa",
            "-t", "8",
        ] + extra
        if let prompt {
            // The word-for-word example and the vocabulary (`prompt(vocabulary:)`), kept for the
            // whole of every chunk (not just its first 30 s), so whisper keeps to that style and
            // prefers those spellings (TXT-010).
            args += ["--prompt", prompt, "--carry-initial-prompt"]
        }
        for f in files { args += ["-f", f.path] }
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        process.standardError = errPipe

        // Progress: whisper writes each chunk's JSON as soon as that chunk is done, so count them.
        let tail = TailBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            tail.append(String(decoding: handle.availableData, as: UTF8.self))
        }
        let folder = files[0].deletingLastPathComponent()
        let poller = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                let done = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?
                    .filter { $0.hasSuffix(".json") }.count ?? 0
                progress(Double(done) / Double(files.count))
            }
        }
        defer { poller.cancel() }

        // Cancelling the task (the project closed) stops whisper too; otherwise it would keep
        // the GPU busy for minutes for a project that's gone. (`Process` isn't Sendable, but
        // `terminate` is safe to call from any thread.)
        nonisolated(unsafe) let running = process
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { p in
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    if p.terminationStatus == 0 { cont.resume() }
                    else { cont.resume(throwing: Failure.whisperFailed(tail.lastLines)) }
                }
                guard !Task.isCancelled else { cont.resume(throwing: CancellationError()); return }
                do { try process.run() } catch { cont.resume(throwing: error) }
            }
        } onCancel: {
            if running.isRunning { running.terminate() }
        }
    }

    /// whisper's JSON with `-ml 1 -sow`: one "transcription" entry per word, times in ms.
    /// With `-ojf -dtw`, each entry also lists its tokens with a DTW time (`t_dtw`, in 10 ms
    /// units, -1 for special tokens); the first real token's time is the word's onset.
    static func parse(_ data: Data) throws -> RecognizedChunk {
        struct Output: Decodable {
            struct Result: Decodable { let language: String? }
            struct Entry: Decodable {
                struct Offsets: Decodable { let from: Int; let to: Int }
                struct Token: Decodable { let text: String; let t_dtw: Int? }
                let offsets: Offsets
                let text: String
                let tokens: [Token]?
                var onset: Double? {
                    guard let t = tokens?.first(where: { !$0.text.hasPrefix("[_") && ($0.t_dtw ?? -1) >= 0 })?.t_dtw
                    else { return nil }
                    return Double(t) / 100
                }
            }
            let result: Result?
            let transcription: [Entry]
        }
        // Repair any broken UTF-8 (a Czech letter split across tokens) instead of failing.
        let clean = Data(String(decoding: data, as: UTF8.self).utf8)
        let out = try JSONDecoder().decode(Output.self, from: clean)
        let words = out.transcription.map {
            RecognizedWord(text: $0.text, start: Double($0.offsets.from) / 1000, end: Double($0.offsets.to) / 1000,
                           onset: $0.onset)
        }
        return RecognizedChunk(offset: 0, languageCode: out.result?.language ?? "en", words: words)
    }
}

/// Keeps the last few KB of whisper's log, for error messages.
nonisolated final class TailBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    func append(_ s: String) { lock.lock(); text = String((text + s).suffix(4000)); lock.unlock() }
    var lastLines: String {
        lock.lock(); defer { lock.unlock() }
        return text.split(separator: "\n").suffix(3).joined(separator: " · ")
    }
}
