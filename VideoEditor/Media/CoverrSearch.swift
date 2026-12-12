import Foundation
import EditorCore

/// B-roll from Coverr (coverr.co): free stock video, free in monetised videos, no credit per
/// clip. The free API key (coverr.co/developers: sign in, Profile ▸ API) allows 50 requests
/// an hour. Its terms ask apps to show "Videos by Coverr" somewhere (Settings ▸ API Keys and
/// the B-roll sheet do) and to report each clip actually used (`reportUse`).
///
/// Video addresses come from each search, used straight away, never stored. (The CDN answers
/// a plain GET; a HEAD request is redirected to the home page, so don't test them with HEAD.)
/// Free keys only get the free clips: Coverr leaves premium ones out of the search itself.
enum CoverrSearch {
    private static let keychainService = "VideoEditor.CoverrAPIKey"

    /// A stand-in server for testing (`-CoverrURL http://127.0.0.1:…`), instead of Coverr.
    static var testURL: URL? { UserDefaults.app.string(forKey: "CoverrURL").flatMap(URL.init(string:)) }

    static var key: String? { testURL != nil ? "test" : Keychain.read(keychainService) }
    static func saveKey(_ key: String) { Keychain.save(keychainService, key) }

    private static var base: URL { testURL ?? URL(string: "https://api.coverr.co")! }

    enum SearchError: LocalizedError {
        case badKey, http(Int)
        var errorDescription: String? {
            switch self {
            case .badKey: "Coverr didn't accept the API key. Check it at coverr.co (Profile ▸ API) and paste it again."
            case .http(429): "That's the Coverr limit for now (50 searches an hour)."
            case .http(let code): "Coverr search didn't work (it answered \(code))."
            }
        }
    }

    /// Clips matching `words` in the frame's shape (Coverr can filter upright / wide itself).
    static func search(_ words: String, portrait: Bool) async throws -> [BrollSearch.Result] {
        guard let key else { throw BrollSearch.SearchError.noKey }
        var parts = URLComponents(url: base.appendingPathComponent("videos"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "query", value: String(words.prefix(100))),
            URLQueryItem(name: "page_size", value: "20"),
            URLQueryItem(name: "urls", value: "true"),           // include the video addresses
            URLQueryItem(name: "filter", value: "is_vertical:\(portrait)"),
        ]
        var req = URLRequest(url: parts.url!, timeoutInterval: 30)
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("Sharpee/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw [401, 403].contains(http.statusCode) ? SearchError.badKey : SearchError.http(http.statusCode)
        }
        return try results(from: data)
    }

    /// Reads Coverr's answer (separate from `search` so tests can feed it JSON). AI-made clips
    /// are left out: they're the kind of footage that looks off.
    static func results(from data: Data) throws -> [BrollSearch.Result] {
        try JSONDecoder().decode(Page.self, from: data).hits.compactMap { v in
            guard v.is_ai_generated != true, let mp4 = v.urls?.mp4.flatMap(URL.init(string:)),
                  let w = v.max_width, let h = v.max_height, w > 0, h > 0 else { return nil }
            let title = (v.title?.isEmpty == false ? v.title : nil) ?? BrollSearch.title(fromTags: v.tags?.joined(separator: ", "))
            let credit = ImageCredit(title: title, creator: nil, license: "coverr", licenseVersion: nil,
                                     licenseURL: "https://coverr.co/license",
                                     pageURL: v.slug.map { "https://coverr.co/videos/\($0)" } ?? "https://coverr.co",
                                     provider: "coverr")
            return BrollSearch.Result(id: "coverr-\(v.id)", source: .coverr, sourceID: v.id,
                                      duration: v.duration?.value ?? 0,
                                      thumbnailURL: (v.thumbnail ?? v.poster).flatMap(URL.init(string:)),
                                      previewURL: v.urls?.mp4_preview.flatMap(URL.init(string:)),
                                      files: [.init(url: mp4, width: Int(w), height: Int(h))], credit: credit)
        }
    }

    /// Tells Coverr a clip was used (a condition of its API). Best effort: a failure here
    /// doesn't stop anything.
    static func reportUse(_ id: String) async {
        guard let key else { return }
        var req = URLRequest(url: base.appendingPathComponent("videos/\(id)/stats/downloads"), timeoutInterval: 15)
        req.httpMethod = "PATCH"
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        _ = try? await URLSession.shared.data(for: req)
    }

    // Coverr's JSON (only the fields used; names as Coverr spells them).
    private struct Page: Decodable { let hits: [Raw] }
    private struct Raw: Decodable {
        let id: String
        let title: String?
        let slug: String?
        let tags: [String]?
        let duration: Number?          // "24.858167": Coverr sends it as text
        let thumbnail: String?
        let poster: String?
        let max_width: Double?
        let max_height: Double?
        let is_ai_generated: Bool?
        let urls: URLs?
    }
    private struct URLs: Decodable { let mp4: String?; let mp4_preview: String? }

    /// A number that may come as a number or as text (Coverr's docs show one, its API sends the other).
    private struct Number: Decodable {
        let value: Double
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let d = try? c.decode(Double.self) { value = d; return }
            guard let d = Double(try c.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not a number")
            }
            value = d
        }
    }
}
