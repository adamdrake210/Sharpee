import Foundation
import Testing
@testable import EditorCore

/// Image credits (OVL-009, TXT-008) and how long a searched image lasts (OVL-010).
@Suite struct CreditTests {
    static func credit(_ title: String, license: String = "by") -> ImageCredit {
        ImageCredit(title: title, creator: "Jane Doe", license: license, licenseVersion: license == "pdm" ? nil : "2.0",
                    licenseURL: "https://creativecommons.org/licenses/\(license)/2.0/",
                    pageURL: "https://www.flickr.com/photos/x/1", provider: "flickr")
    }

    /// Adds an image with a credit on a layer at `at` seconds.
    static func addImage(_ p: inout Project, _ vid: VideoID, credit: ImageCredit?, at: Double) throws {
        var src = SourceMedia(name: "img.jpg", location: .collected(relativePath: "media/img.jpg"), kind: .image,
                              duration: SourceMedia.stillDuration, fps: 30, pixelWidth: 800, pixelHeight: 600)
        src.credit = credit
        let layer = Layer(name: "Images", kind: .image,
                          items: [Item(start: .absolute(at), end: .absolute(at + 2), content: .media(src.id, speechLocked: false))])
        try p.apply(.addSource(src))
        try p.apply(.addLayer(vid, layer))
    }

    @Test func creditsAreInOrderOfAppearanceAndSkipFreeImages() throws {
        var (p, vid, _) = makeSimpleProject()
        try Self.addImage(&p, vid, credit: Self.credit("Second"), at: 8)
        try Self.addImage(&p, vid, credit: Self.credit("First"), at: 2)
        try Self.addImage(&p, vid, credit: Self.credit("Free", license: "cc0"), at: 4)
        try Self.addImage(&p, vid, credit: nil, at: 5)                  // a pasted image
        let list = Credits.list(project: p, resolved: ResolvedVideo(project: p, video: p.videos[0]))
        #expect(list.map(\.title) == ["First", "Second"])
        let text = Credits.text(list)
        #expect(text.hasPrefix("Credits:\n• “First” by Jane Doe (https://www.flickr.com/photos/x/1), CC BY 2.0"))
    }

    @Test func licenceNames() {
        #expect(Self.credit("a", license: "by-sa").licenseName == "CC BY-SA 2.0")
        #expect(Self.credit("a", license: "pdm").licenseName == "Public domain")
        #expect(!Self.credit("a", license: "cc0").needsCredit)
        #expect(Self.credit("a", license: "by-nc").forbidsCommercialUse)
        #expect(!Self.credit("a", license: "by-nd").forbidsCommercialUse)
        #expect(Self.credit("a", license: "pixabay").licenseName == "Pixabay Content License")
        #expect(!Self.credit("a", license: "pixabay").needsCredit)
        #expect(!Self.credit("a", license: "coverr").needsCredit)
    }

    /// Projects saved before credits existed still open.
    @Test func oldSourcesDecodeWithoutACredit() throws {
        let src = SourceMedia(name: "a.png", location: .collected(relativePath: "media/a.png"), kind: .image,
                              duration: 3600, fps: 30, pixelWidth: 10, pixelHeight: 10)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(src)) as! [String: Any]
        json["credit"] = nil
        let back = try JSONDecoder().decode(SourceMedia.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back.credit == nil)
    }

    @Test func aSearchedImageLastsUntilTheEndOfTheSentence() {
        var (p, _, _) = makeSimpleProject()
        // Sentences end at w3 (ends 5.5 s) and w9 (ends 14.5 s).
        var t = p.transcripts[0]
        t.words[3].sentenceEnd = true
        t.words[9].sentenceEnd = true
        p.transcripts = [t]
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.endOfSentence(at: 1.6) == 5.5)          // during w1
        #expect(r.endOfSentence(at: 5.4) == 14.5)         // too close to w3's end: the next sentence
        #expect(r.endOfSentence(at: 5.8) == 14.5)         // in the pause after the sentence
    }
}
