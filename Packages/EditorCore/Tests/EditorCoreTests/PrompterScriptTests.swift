import Foundation
import Testing
@testable import EditorCore

/// The teleprompter's script (REC-011): split into pieces to scroll by, and followed from what
/// speech recognition hears.
struct PrompterScriptTests {
    let script = PrompterScript("""
        Hello and welcome back. Today we're looking at why Czech is so hard to learn.

        First, the alphabet has letters like ř, which most people can't say at all.
        Then there are seven cases — and every noun changes with each one.
        """)

    /// Reads the script word by word up to `n` words, as a recogniser would report it.
    func heard(_ n: Int, from: Int = 0) -> [String] { script.words[from..<n].map(\.text) }

    @Test func splitsIntoSentencesAndParagraphs() {
        let pieces = script.chunks.map { script.words[$0].map(\.text).joined(separator: " ") }
        #expect(pieces[0] == "Hello and welcome back.")
        #expect(pieces[1] == "Today we're looking at why Czech is so hard to learn.")
        #expect(script.startsParagraph == [true, false, true, true])     // each line starts afresh
        #expect(pieces[3].hasPrefix("Then there are seven cases"))
        #expect(script.chunk(containing: 5) == 1)
    }

    @Test func longSentencesBreakAtCommas() {
        let s = PrompterScript("One two three four five six seven eight nine, ten eleven twelve.")
        #expect(s.chunks == [0..<9, 9..<12])
        let words = (1...20).map { "w\($0)" }.joined(separator: " ")
        #expect(PrompterScript(words).chunks == [0..<16, 16..<20])
    }

    @Test func keysIgnoreCaseAccentsAndPunctuation() {
        #expect(PrompterScript.key("Říkám,") == "rikam")
        #expect(PrompterScript.key("we're") == "were")
        #expect(PrompterScript.key("—") == "")
    }

    @Test func followsStraightReading() {
        var at = 0
        for n in 1...script.words.count {
            at = ScriptFollower.position(heard: heard(n), current: at, in: script)
            // The dash isn't said: it's skipped over.
            #expect(at == n || script.words[n - 1].key.isEmpty, "after \(n) words")
        }
        #expect(at == script.words.count)
    }

    @Test func standsStillWhenAdLibbing() {
        let at = ScriptFollower.position(heard: heard(4), current: 0, in: script)
        #expect(at == 4)
        let adLib = heard(4) + ["um", "so", "anyway", "yeah", "you", "know"]
        #expect(ScriptFollower.position(heard: adLib, current: at, in: script) == at)
        // … and picks up again when the script goes on.
        let back = adLib + ["Today", "we're", "looking"]
        #expect(ScriptFollower.position(heard: back, current: at, in: script) == 7)
    }

    @Test func goesBackWhenASentenceIsStartedAgain() {
        let at = 15                                    // well into the second sentence
        let again = ["Today", "we're", "looking", "at"]
        #expect(ScriptFollower.position(heard: again, current: at, in: script) == 8)
    }

    @Test func jumpsAheadWhenASentenceIsSkipped() {
        let firstWords = script.chunks[2].lowerBound  // "First, the alphabet…"
        let skip = ["First", "the", "alphabet", "has"]
        #expect(ScriptFollower.position(heard: skip, current: 4, in: script) == firstWords + 4)
    }

    @Test func aCommonWordAloneDoesntJump() {
        // "the" turns up all over; one word heard far from here means nothing.
        #expect(ScriptFollower.position(heard: ["the"], current: 0, in: script) == 0)
        #expect(ScriptFollower.position(heard: ["Hello"], current: 0, in: script) == 1)
    }

    @Test func toleratesAMisheardWord() {
        let misheard = ["why", "check", "is", "so", "hard"]   // "Czech" heard as "check"
        let at = ScriptFollower.position(heard: misheard, current: 9, in: script)
        #expect(at == 13)                                   // next: "to"
    }
}
