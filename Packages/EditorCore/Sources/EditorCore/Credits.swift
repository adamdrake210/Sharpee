import Foundation

/// Who made an image found with image search (OVL-009), a B-roll clip found on Pixabay, or
/// music or a sound effect found with audio search, and under which licence. Kept with the file's `SourceMedia`, so it travels with the project.
public struct ImageCredit: Codable, Sendable, Hashable {
    public var title: String
    public var creator: String?
    /// The licence's short code, as Openverse gives it: "by", "by-sa", "cc0", "pdm"…, or
    /// "pixabay" for the Pixabay Content License, "coverr" for Coverr's.
    public var license: String
    public var licenseVersion: String?
    public var licenseURL: String?
    /// The image's own page (e.g. on Flickr or Wikimedia Commons).
    public var pageURL: String?
    /// Where it was found ("flickr", "wikimedia"…).
    public var provider: String?

    public init(title: String, creator: String?, license: String, licenseVersion: String?,
                licenseURL: String?, pageURL: String?, provider: String?) {
        self.title = title; self.creator = creator; self.license = license
        self.licenseVersion = licenseVersion; self.licenseURL = licenseURL
        self.pageURL = pageURL; self.provider = provider
    }

    /// CC0, public-domain, Pixabay and Coverr files need no credit; every other Creative Commons licence does.
    public var needsCredit: Bool { !["cc0", "pdm", "pixabay", "coverr"].contains(license.lowercased()) }

    /// Licences that forbid commercial use (the "NC" ones). Image search never shows them
    /// (OVL-011), because the videos may be monetised.
    public var forbidsCommercialUse: Bool { license.lowercased().contains("nc") }

    /// "CC BY-SA 2.0", "CC0 1.0", "Public domain".
    public var licenseName: String {
        switch license.lowercased() {
        case "pdm": return "Public domain"
        case "pixabay": return "Pixabay Content License"
        case "cc0": return "CC0" + (licenseVersion.map { " \($0)" } ?? "")
        default: return "CC " + license.uppercased() + (licenseVersion.map { " \($0)" } ?? "")
        }
    }

    /// One line for a YouTube description, in the form Creative Commons recommends (title,
    /// author, source, licence): "“Devil's Bridge” by Jane Doe (flickr.com/…), CC BY 2.0".
    public var line: String {
        var s = "“\(title.isEmpty ? "Untitled" : title)”"
        if let creator, !creator.isEmpty { s += " by \(creator)" }
        if let pageURL { s += " (\(pageURL))" }
        s += ", " + licenseName
        if let licenseURL { s += " (\(licenseURL))" }
        return s
    }
}

/// The credits list for a video's description (TXT-008): every searched image, song or sound that needs
/// crediting, once each, in the order they first appear.
public enum Credits {
    public static func list(project: Project, resolved: ResolvedVideo) -> [ImageCredit] {
        // When each source first shows: on a layer, or as a scene.
        var firstSeen: [SourceID: Double] = [:]
        func saw(_ source: SourceID, at t: Double) { firstSeen[source] = min(firstSeen[source] ?? t, t) }
        for layer in resolved.video.layers {
            for item in layer.items {
                guard case .media(let source, _) = item.content, let t = resolved.itemTimes[item.id] else { continue }
                saw(source, at: t.start)
            }
        }
        for placed in resolved.segments { saw(placed.segment.source, at: placed.timeline.start) }

        var seen = Set<ImageCredit>()
        return project.sources
            .compactMap { s -> (Double, ImageCredit)? in
                guard let credit = s.credit, credit.needsCredit, let t = firstSeen[s.id] else { return nil }
                return (t, credit)
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
            .filter { seen.insert($0).inserted }    // the same image added twice: credited once
    }

    /// The text to paste into the description.
    public static func text(_ credits: [ImageCredit]) -> String {
        (["Credits:"] + credits.map { "• " + $0.line }).joined(separator: "\n")
    }
}

extension ResolvedVideo {
    /// The end of the sentence being spoken at a timeline time (OVL-010: a searched image
    /// lasts until then). nil if there are no words there.
    public func endOfSentence(at time: Double) -> Double? {
        guard let id = word(at: time), let start = keptWords.firstIndex(of: id) else { return nil }
        // (In the pause after a sentence, that sentence is over: the next one counts.)
        for w in keptWords[start...] where transcriptWord(w)?.sentenceEnd == true {
            if let end = wordTimes[w]?.end, end > time + 0.5 { return end }
        }
        return keptWords.last.flatMap { wordTimes[$0]?.end }
    }
}
