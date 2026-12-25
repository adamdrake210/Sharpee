import Foundation
import Testing
@testable import EditorCore

/// "Lift quiet voices" (AUD-003): the leveller's gain curve.
@Suite struct LevellerTests {
    /// Loudness readings for a recording: `db` over each (start, end), silence (-70 dB) elsewhere.
    private func readings(_ length: Double, _ parts: [(Double, Double, Double)]) -> [Float] {
        var rms = [Float](repeating: Float(pow(10, -70.0 / 20)), count: Int(length / Leveller.frame))
        for (a, b, db) in parts {
            for i in Int(a / Leveller.frame)..<min(rms.count, Int(b / Leveller.frame)) { rms[i] = Float(pow(10, db / 20)) }
        }
        return rms
    }

    /// Words every 0.4 s (0.3 s long) from `start` to `end`.
    private func words(_ start: Double, _ end: Double) -> [TimeRange] {
        stride(from: start, to: end - 0.29, by: 0.4).map { TimeRange($0, $0 + 0.3) }
    }

    private func dB(_ gain: Double) -> Double { 20 * log10(gain) }

    /// The case it's for: the speaker at -20 dB, ChatGPT on the phone at -42 dB, then the speaker again.
    @Test func liftsTheQuietVoiceToTheMainOne() {
        let me1 = words(0, 10), phone = words(12, 18), me2 = words(20, 30)
        let rms = readings(31, (me1 + phone + me2).map { w in (w.start, w.end, phone.contains(w) ? -42 : -20) })
        let plan = Leveller.plan(words: me1 + phone + me2, rms: rms)
        // The phone's words come up by about the 22 dB difference.
        #expect(abs(dB(Leveller.gain(at: 15.1, in: plan)) - 22) < 0.5)
        // Between its words too (no pumping)…
        #expect(abs(dB(Leveller.gain(at: 15.35, in: plan)) - 22) < 0.5)
        // …but the speaker's words and the pauses either side stay as they are.
        #expect(Leveller.gain(at: 5.1, in: plan) == 1)
        #expect(Leveller.gain(at: 11, in: plan) == 1)
        #expect(Leveller.gain(at: 19, in: plan) == 1)
        #expect(Leveller.gain(at: 25.1, in: plan) == 1)
    }

    @Test func normalUpsAndDownsAreLeftAlone() {
        let all = words(0, 20)
        // Every other second 4 dB softer: within the voice's normal range.
        let rms = readings(21, all.map { w in (w.start, w.end, Int(w.start) % 2 == 0 ? -20 : -24) })
        #expect(Leveller.plan(words: all, rms: rms).isEmpty)
    }

    @Test func theLiftIsCapped() {
        let me = words(0, 10), faint = words(12, 16)
        let rms = readings(17, me.map { ($0.start, $0.end, -18) } + faint.map { ($0.start, $0.end, -55) })
        let plan = Leveller.plan(words: me + faint, rms: rms)
        #expect(abs(dB(Leveller.gain(at: 14.1, in: plan)) - Leveller.maxLift) < 0.01)
    }

    /// A breath or the room transcribed as a word isn't speech: it isn't lifted.
    @Test func nearSilenceIsNotLifted() {
        let me = words(0, 10), room = words(12, 14)
        let rms = readings(15, me.map { ($0.start, $0.end, -20) })     // the "words" at 12–14 s are silence
        #expect(Leveller.gain(at: 13.1, in: Leveller.plan(words: me + room, rms: rms)) == 1)
    }

    /// The lift comes in just before the first quiet word and goes out just after the last,
    /// with a short ramp, never reaching into the main voice's words.
    @Test func theLiftRampsInAndOutAroundTheQuietStretch() {
        let me = words(0, 10), phone = words(10.2, 14)
        let rms = readings(15, me.map { ($0.start, $0.end, -20) } + phone.map { ($0.start, $0.end, -40) })
        let plan = Leveller.plan(words: me + phone, rms: rms)
        let first = phone[0].start
        #expect(Leveller.gain(at: first, in: plan) > 9)
        #expect(Leveller.gain(at: me.last!.end - 0.001, in: plan) == 1)
        // Times only ever go forward.
        #expect(zip(plan, plan.dropFirst()).allSatisfy { $0.time <= $1.time })
    }

    /// Regression (a real Take 4 at 243 s): "…správný. Wow. Super." with "Wow." at the speaker's level
    /// (-19 dB) among ChatGPT's quiet words. Judged with its neighbours it was lifted ~20 dB, to
    /// -11 dB. A word that's loud itself is never lifted.
    @Test func aLoudWordAmongQuietOnesIsNotLifted() {
        let me = words(0, 20), before = words(22, 25), loud = [TimeRange(25.0, 25.3)], after = words(25.4, 26.6)
        let all = me + before + loud + after
        let rms = readings(27, all.map { w in (w.start, w.end, me.contains(w) || w == loud[0] ? -20 : -42) })
        let plan = Leveller.plan(words: all, rms: rms)
        #expect(Leveller.gain(at: before[1].start + 0.1, in: plan) > 9)
        #expect(Leveller.gain(at: 25.15, in: plan) == 1)
    }

    @Test func noWordsNoPlan() {
        #expect(Leveller.plan(words: [], rms: readings(5, [])).isEmpty)
        #expect(Leveller.gain(at: 1, in: []) == 1)
    }

    /// Projects saved before the leveller existed still open, with it off.
    @Test func oldVoiceSettingsStillOpen() throws {
        let old = try JSONDecoder().decode(VoiceCleanup.self, from: Data(#"{"studioSound":0,"compress":true}"#.utf8))
        #expect(old == VoiceCleanup(compress: true))
        #expect(VoiceCleanup(lift: true).isOn)
        #expect(VoiceCleanup(noiseRemoval: 0.9, compress: true, lift: true).cacheKey == "s90-c-l")
    }
}
