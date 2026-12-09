import Foundation
import Testing
@testable import EditorCore

/// Text animation templates in the library (LIB-009, CAP-008).
struct TextAnimationTemplateTests {
    @Test func builtInNamesAreUniqueAndCoverEveryAnimation() {
        let names = TextAnimationTemplate.builtIn.map(\.name)
        #expect(Set(names).count == names.count)
        for animation in TextAnimation.allCases {
            #expect(TextAnimationTemplate.builtIn.contains { $0.animateIn == animation })
        }
    }

    @Test func savesAndLoadsWithNoAnimation() throws {
        let template = TextAnimationTemplate(name: "Just fade out", in: nil, out: .fade)
        let back = try JSONDecoder().decode(TextAnimationTemplate.self, from: JSONEncoder().encode(template))
        #expect(back == template)
        #expect(back.matches(in: nil, out: .fade))
        #expect(!back.matches(in: .fade, out: .fade))
    }

    @Test func describesInAndOut() {
        #expect(TextAnimationTemplate.describe(in: .pop, out: .fade) == "Pop in · Fade out")
        #expect(TextAnimationTemplate.describe(in: .typewriter, out: nil) == "Typewriter in")
        #expect(TextAnimationTemplate.describe(in: nil, out: nil) == "No animation")
    }
}
