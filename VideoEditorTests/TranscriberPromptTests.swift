import Testing
import EditorCore
@testable import VideoEditor

/// What whisper is shown before each chunk: the vocabulary, then the word-for-word examples.
@Suite struct TranscriberPromptTests {
    @Test func theWordForWordExampleIsAlwaysThereAndLast() {
        #expect(Transcriber.prompt(vocabulary: nil) == Transcriber.verbatimStyle)
        let p = Transcriber.prompt(vocabulary: "Sharpee, Ahoj.", spoken: [.en, .cs])
        #expect(p.hasPrefix("Sharpee, Ahoj.") && p.hasSuffix(Transcriber.verbatimStyleIn[.cs]!))
        // Restarts and fillers in the speaker's languages, so whisper copies that style.
        #expect(p.contains("I- I") && p.contains("já jsem, já jsem"))
        // The Czech example only for someone who speaks Czech.
        #expect(!Transcriber.prompt(vocabulary: nil, spoken: [Language(rawValue: "de")]).contains("já jsem"))
    }
}
