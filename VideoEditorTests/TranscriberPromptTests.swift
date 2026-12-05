import Testing
@testable import VideoEditor

/// What whisper is shown before each chunk: the vocabulary, then the word-for-word example.
@Suite struct TranscriberPromptTests {
    @Test func theWordForWordExampleIsAlwaysThereAndLast() {
        #expect(Transcriber.prompt(vocabulary: nil) == Transcriber.verbatimStyle)
        let p = Transcriber.prompt(vocabulary: "Sharpee, Ahoj.")
        #expect(p.hasPrefix("Sharpee, Ahoj.") && p.hasSuffix(Transcriber.verbatimStyle))
        // Restarts and fillers in both languages, so whisper copies that style.
        #expect(Transcriber.verbatimStyle.contains("I- I") && Transcriber.verbatimStyle.contains("já jsem, já jsem"))
    }
}
