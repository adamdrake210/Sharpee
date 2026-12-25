import Foundation
import Testing
@testable import EditorCore

@Suite struct AudioEnvelopeTests {
    private func music(fadeIn: Double? = nil, fadeOut: Double? = nil, duck: Double? = nil) -> Item {
        var i = Item(start: .absolute(0), end: .absolute(20), content: .sound(name: "m"))
        i.fadeIn = fadeIn; i.fadeOut = fadeOut; i.duck = duck
        return i
    }

    @Test func fadesInAndOut() {
        let item = music(fadeIn: 2, fadeOut: 4)
        let span = TimeRange(10, 30)
        #expect(AudioEnvelope.gain(at: 10, span: span, item: item, speech: []) == 0)
        #expect(abs(AudioEnvelope.gain(at: 11, span: span, item: item, speech: []) - 0.5) < 1e-9)
        #expect(AudioEnvelope.gain(at: 20, span: span, item: item, speech: []) == 1)
        #expect(abs(AudioEnvelope.gain(at: 28, span: span, item: item, speech: []) - 0.5) < 1e-9)
        #expect(AudioEnvelope.points(span: span, item: item, speech: []).map(\.time) == [10, 12, 26, 30])
    }

    @Test func fadesNeverOverlap() {
        // 10 s fades on a 4 s item: each becomes 2 s.
        let p = AudioEnvelope.points(span: TimeRange(0, 4), item: music(fadeIn: 10, fadeOut: 10), speech: [])
        #expect(p.map(\.time) == [0, 2, 4])
        #expect(p.map(\.gain) == [0, 1, 0])
    }

    @Test func ducksUnderSpeech() {
        let item = music(duck: 0.3)
        let span = TimeRange(0, 20), speech = [TimeRange(5, 8)]
        #expect(AudioEnvelope.gain(at: 2, span: span, item: item, speech: speech) == 1)
        #expect(abs(AudioEnvelope.gain(at: 6, span: span, item: item, speech: speech) - 0.3) < 1e-9)
        // Halfway through the release, halfway back up.
        let mid = AudioEnvelope.gain(at: 8 + AudioEnvelope.duckRelease / 2, span: span, item: item, speech: speech)
        #expect(abs(mid - 0.65) < 1e-9)
        #expect(AudioEnvelope.gain(at: 12, span: span, item: item, speech: speech) == 1)
        let times = AudioEnvelope.points(span: span, item: item, speech: speech).map(\.time)
        #expect(times == [0, 5 - AudioEnvelope.duckAttack, 5, 8, 8 + AudioEnvelope.duckRelease, 20])
    }

    @Test func speechJoinsShortPausesAndSkipsMutedScenes() {
        // Ten words with 0.5 s pauses: one long stretch of speech.
        var (p, vid, _) = makeSimpleProject()
        var r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(AudioEnvelope.speech(r).count == 1)
        // Muted, nothing to duck under.
        let seg = p.videos[0].spine[0].id
        try? p.apply(.setSceneVolume(vid, seg, 0))
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(AudioEnvelope.speech(r).isEmpty)
    }

    @Test func oldProjectsLoadWithoutTheNewFields() throws {
        let item = music()
        let data = try JSONEncoder().encode(item)
        let back = try JSONDecoder().decode(Item.self, from: data)
        #expect(back.fadeIn == nil && back.duck == nil)
        #expect(!AudioEnvelope.varies(back))
    }
}

@MainActor @Suite struct VoiceCleanupTests {
    @Test func switchingOnAndOffIsUndoable() throws {
        let (p, _, _) = makeSimpleProject()
        let editor = Editor(project: p)
        let id = p.sources[0].id
        try editor.apply(.setVoiceCleanup(id, VoiceCleanup(noiseRemoval: 0.9)), label: "Voice Clean-up")
        #expect(editor.project.source(id)?.voice?.cacheKey == "s90")
        // Nothing switched on is stored as off.
        try editor.apply(.setVoiceCleanup(id, VoiceCleanup()), label: "Off")
        #expect(editor.project.source(id)?.voice == nil)
        editor.undo()
        #expect(editor.project.source(id)?.voice?.noiseRemoval == 0.9)
        #expect(VoiceCleanup(noiseRemoval: 0.5, compress: true).cacheKey == "s50-c")
    }
}

@MainActor @Suite struct FixSyncTests {
    @Test func pictureDelayIsUndoableAndKeepsTheTranscript() throws {
        let (p, _, _) = makeSimpleProject()
        let editor = Editor(project: p)
        let id = p.sources[0].id
        let words = p.transcripts.first?.words.map(\.range)
        try editor.apply(.setPictureDelay(id, 0.35), label: "Fix sync")
        #expect(editor.project.source(id)?.pictureDelay == 0.35)
        // Only the picture moves: the words (sound) keep their times.
        #expect(editor.project.transcripts.first?.words.map(\.range) == words)
        // Too big is held to a second; zero is stored as "in sync".
        try editor.apply(.setPictureDelay(id, 5), label: "Fix sync")
        #expect(editor.project.source(id)?.pictureDelay == 1)
        try editor.apply(.setPictureDelay(id, 0), label: "Fix sync")
        #expect(editor.project.source(id)?.pictureDelay == nil)
        editor.undo()
        #expect(editor.project.source(id)?.pictureDelay == 1)
        // Saved and read back.
        let data = try JSONEncoder().encode(editor.project)
        #expect(try JSONDecoder().decode(Project.self, from: data).source(id)?.pictureDelay == 1)
    }
}

@Suite struct LoudnessTests {
    /// Stereo sine, `seconds` long, at `dBFS` (peak), followed by `silence` seconds.
    private func sine(_ dBFS: Double, seconds: Double, silence: Double = 0, hz: Double = 997) -> [Float] {
        let a = Float(pow(10, dBFS / 20)), n = Int(seconds * 48_000), quiet = Int(silence * 48_000)
        var out = [Float](repeating: 0, count: 2 * (n + quiet))
        for i in 0..<n {
            let x = a * Float(sin(2 * Double.pi * hz * Double(i) / 48_000))
            out[2 * i] = x; out[2 * i + 1] = x
        }
        return out
    }

    @Test func ebuReferenceSineMeasuresMinus23() {
        // EBU Tech 3341 test 1: stereo 1 kHz sine at −23 dBFS reads −23.0 LUFS.
        var m = LoudnessAnalyzer()
        m.add(sine(-23, seconds: 20))
        #expect(abs(m.integrated! - -23) < 0.1)
        #expect(abs(m.peakDB - -23) < 0.01)
    }

    @Test func pausesDontCount() {
        var m = LoudnessAnalyzer()
        m.add(sine(-23, seconds: 10, silence: 10))
        #expect(abs(m.integrated! - -23) < 0.1)
        var quiet = LoudnessAnalyzer()
        quiet.add([Float](repeating: 0, count: 96_000))
        #expect(quiet.integrated == nil)
    }

    @Test func normalisesToTargetUnderTheCeiling() {
        // A quiet mix (−30) with a loud click every second: turned up to −14, peaks held at −1.5.
        var samples = sine(-30, seconds: 10)
        for s in stride(from: 24_000, to: samples.count / 2, by: 48_000) { samples[2 * s] = 0.9; samples[2 * s + 1] = -0.9 }
        var m = LoudnessAnalyzer()
        m.add(samples)
        let n = m.normalizer(target: -14, ceiling: -1.5)!
        samples.withUnsafeMutableBufferPointer { n.apply($0.baseAddress!, frames: $0.count / 2, channels: 2, firstFrame: 0) }
        var after = LoudnessAnalyzer()
        after.add(samples)
        #expect(abs(after.integrated! - -14) < 0.5)
        #expect(after.peakDB <= -1.5 + 0.001)
    }
}

@Suite struct SceneLevelTests {
    @Test func bringsScenesToTheMiddleOne() {
        // −20, −26, −23 twice (the middle), −40 (only turned up as far as allowed), silent.
        let v = SceneLevels.volumes(loudness: [-20, -26, -23, -40, -23, nil])
        #expect(v[0] == 0.71)        // −3 dB
        #expect(v[1] == 1.41)        // +3 dB
        #expect(v[2] == 1)
        #expect(v[3] == 2)           // capped at +6 dB
        #expect(v[4] == 1)
        #expect(v[5] == nil)
    }

    @Test func measuresOnlyTheSceneParts() {
        // 10 s at one level then 10 s 6 dB quieter, as 100 ms steps.
        let loud = [Double](repeating: 0.01, count: 100), quiet = [Double](repeating: 0.0025, count: 100)
        let steps = loud + quiet
        let a = SceneLevels.loudness(steps: steps, ranges: [TimeRange(0, 10)])!
        let b = SceneLevels.loudness(steps: steps, ranges: [TimeRange(10, 20)])!
        #expect(abs((a - b) - 6.02) < 0.01)
    }
}

@Suite struct SyncCheckTests {
    /// A clap at 2.0 s heard at once; pictures 30 a second, late by `delay`, with the hands
    /// moving faster and faster until they meet at the clap, then still.
    func clap(delay: Double, noise: Double = 0.01) -> (sound: [SyncCheck.Level], motion: [SyncCheck.Level]) {
        var sound: [SyncCheck.Level] = []
        for i in 0..<1000 {                                     // a reading every 5 ms for 5 s
            let t = Double(i) * 0.005
            let v = t >= 2.0 && t < 2.06 ? 0.8 : noise * Double((i * 7) % 5 + 1)
            sound.append(.init(time: t, value: v))
        }
        var motion: [SyncCheck.Level] = []
        for f in 0..<150 {
            let taken = Double(f) / 30 + 0.004                 // when the iPhone took it
            // Movement between this picture and the one before: hands closing in the last 0.4 s.
            let v = taken < 1.6 || taken > 2.0 + 1.0 / 30 ? 1.0 : 1 + 40 * (taken - 1.6)
            motion.append(.init(time: taken + delay, value: v))  // timed when it arrived
        }
        return (sound, motion)
    }

    @Test func measuresHowLateThePictureIs() throws {
        for delay in [0.0, 0.12, 0.35, 0.6] {
            let (s, m) = clap(delay: delay)
            let measured = try SyncCheck.pictureDelay(sound: s, motion: m)
            #expect(abs(measured - delay) < 0.035, "delay \(delay) measured \(measured)")   // within a frame
        }
    }

    @Test func noClapIsReported() {
        let quiet = (0..<500).map { SyncCheck.Level(time: Double($0) * 0.01, value: 0.02) }
        let still = (0..<150).map { SyncCheck.Level(time: Double($0) / 30, value: 1) }
        #expect(throws: SyncCheck.Failure.noClapHeard) { try SyncCheck.pictureDelay(sound: quiet, motion: still) }
        let (s, _) = clap(delay: 0.3)
        #expect(throws: SyncCheck.Failure.noClapSeen) { try SyncCheck.pictureDelay(sound: s, motion: still) }
    }
}
