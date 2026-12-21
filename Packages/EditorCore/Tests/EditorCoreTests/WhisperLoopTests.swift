import Testing
@testable import EditorCore

@Suite struct WhisperLoopTests {
    func words(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }

    @Test func spotsALoop() {
        // What whisper wrote for 18 s of English in a long test video.
        let loop = words("A to je mi hodně výsledky, a je mi hodně výsledky, a je mi hodně výsledky, a je mi hodně výsledky, a je mi hodně výsledky, a je mi hodně výsledky.")
        #expect(WhisperLoops.isLooping(loop))
        #expect(WhisperLoops.loopedWordCount(loop) == 20)       // 4 extra copies of a 5-word phrase
        #expect(WhisperLoops.isLooping(words("kterým důležitě, kterým důležitě, kterým důležitě, kterým důležitě, kterým důležitě.")))
    }

    @Test func ordinaryRepeatsAreSpeech() {
        #expect(!WhisperLoops.isLooping(words("If you're new to the channel, if you're new to the channel, I'm going to be doing the C1 exam.")))
        #expect(!WhisperLoops.isLooping(words("my soul is just crying at me saying stop, stop, stop. But at the same time")))
        #expect(!WhisperLoops.isLooping(words("and it gave me a nice plan it gave me a week by week thing to do and also it gave me what to do")))
        #expect(!WhisperLoops.isLooping([]))
    }
}
