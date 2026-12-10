import Foundation
import EditorCore

/// B-roll search through Pixabay (pixabay.com): free stock video clips, free to use in
/// monetised videos with no credit needed. It needs a free Pixabay API key (kept in the
/// Keychain; shown at pixabay.com/api/docs once logged in). Only the search words are sent,
/// with the key.
///
/// Pixabay asks apps to show where clips come from wherever its results appear (the sheet does).
enum BrollSearch {
    /// One clip from a search.
    struct Result: Identifiable, Hashable {
        let id: Int
        let duration: Double
        /// A still from the clip, for the grid.
        let thumbnailURL: URL?
        /// A small version to play while the pointer is over the clip.
        let previewURL: URL?
        /// The versions of the clip (sizes) that can be downloaded.
        let files: [File]
        let credit: ImageCredit

        struct File: Hashable {
            let url: URL
            let width: Int
            let height: Int
        }

        /// Whether the clip is upright (taller than wide), judged from its biggest version.
        var isPortrait: Bool {
            guard let f = files.max(by: { $0.width < $1.width }) else { return false }
            return f.height > f.width
        }

        /// The version to download for a frame of this shape: the smallest one at least
        /// 1080 pixels on its short side (enough for a 1080p export, and quick to download), or
        /// the biggest there is if none is that big.
        func bestFile() -> File? {
            let short = { (f: File) in min(f.width, f.height) }
            return files.filter { short($0) >= 1080 }.min { short($0) < short($1) }
                ?? files.max { short($0) < short($1) }
        }
    }

    enum SearchError: LocalizedError {
        case noKey, badKey, http(Int)
        var errorDescription: String? {
            switch self {
            case .noKey: "Add your Pixabay API key first."
            case .badKey: "Pixabay didn't accept the API key. Check it on pixabay.com/api/docs and paste it again."
            case .http(429): "That's the Pixabay limit for now (100 searches a minute). Wait a minute and try again."
            case .http(let code): "B-roll search didn't work (Pixabay answered \(code)). Try again in a moment."
            }
        }
    }

    // MARK: The key

    private static let keychainService = "VideoEditor.PixabayAPIKey"

    /// A stand-in server for testing (`-PixabayURL http://127.0.0.1:…`), instead of Pixabay.
    static var testURL: URL? { UserDefaults.app.string(forKey: "PixabayURL").flatMap(URL.init(string:)) }

    /// The saved Pixabay key. With a stand-in server it's "test" and the Keychain isn't read.
    static var key: String? { testURL != nil ? "test" : Keychain.read(keychainService) }

    static func saveKey(_ key: String) { Keychain.save(keychainService, key) }

    // MARK: Searching

    /// Searches Pixabay for clips matching `words`. Pixabay can't filter by shape, so clips in
    /// the frame's shape (upright for a Short, wide for the long video) are listed first.
    static func search(_ words: String, portrait: Bool) async throws -> [Result] {
        guard let key else { throw SearchError.noKey }
        let base = testURL ?? URL(string: "https://pixabay.com/api/videos/")!
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "key", value: key),                 // Pixabay takes the key in the address
            URLQueryItem(name: "q", value: String(words.prefix(100))),   // at most 100 characters
            URLQueryItem(name: "video_type", value: "film"),       // real footage, not animations
            URLQueryItem(name: "safesearch", value: "true"),
            URLQueryItem(name: "per_page", value: "24"),
        ]
        // Pixabay asks apps to cache searches for 24 hours; the shared URL cache keeps answers as
        // long as Pixabay's own headers allow, and the sheet keeps the last search too.
        var req = URLRequest(url: parts.url!, timeoutInterval: 30)
        req.setValue("Sharpee/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            // A wrong key is answered with 400 ("Invalid or missing API key").
            throw [400, 401, 403].contains(http.statusCode) ? SearchError.badKey : SearchError.http(http.statusCode)
        }
        let all = try results(from: data)
        return all.filter { $0.isPortrait == portrait } + all.filter { $0.isPortrait != portrait }
    }

    /// Reads Pixabay's answer (separate from `search` so tests can feed it JSON).
    static func results(from data: Data) throws -> [Result] {
        try JSONDecoder().decode(Page.self, from: data).hits.compactMap { v in
            // Up to four sizes (large is often missing: an empty address and 0 × 0).
            let sizes = [v.videos.large, v.videos.medium, v.videos.small, v.videos.tiny].compactMap { $0 }
            let files = sizes.compactMap { f -> Result.File? in
                guard let url = URL(string: f.url), let w = f.width, let h = f.height, w > 0, h > 0 else { return nil }
                return Result.File(url: url, width: w, height: h)
            }
            guard !files.isEmpty else { return nil }
            let smallest = files.min { $0.width * $0.height < $1.width * $1.height }
            let still = [v.videos.medium, v.videos.small, v.videos.tiny, v.videos.large]
                .compactMap { $0?.thumbnail }.first { !$0.isEmpty }
            let credit = ImageCredit(title: title(fromTags: v.tags), creator: v.user, license: "pixabay",
                                     licenseVersion: nil, licenseURL: "https://pixabay.com/service/license-summary/",
                                     pageURL: v.pageURL, provider: "pixabay")
            return Result(id: v.id, duration: Double(v.duration ?? 0), thumbnailURL: still.flatMap(URL.init(string:)),
                          previewURL: smallest?.url, files: files, credit: credit)
        }
    }

    /// The clip to use for a stretch of `seconds` when there's no one to choose (the AI's
    /// add_broll): the most relevant one in the frame's shape that's long enough; else the
    /// longest in that shape; else any that can be downloaded.
    static func pick(_ results: [Result], seconds: Double, portrait: Bool) -> Result? {
        let usable = results.filter { $0.bestFile() != nil }
        let shaped = usable.filter { $0.isPortrait == portrait }
        return shaped.first { $0.duration >= seconds } ?? shaped.max { $0.duration < $1.duration } ?? usable.first
    }

    /// Pixabay clips have no title, only tags: "baby, crying, child" → "Baby, crying, child".
    static func title(fromTags tags: String?) -> String {
        let text = (tags ?? "").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return "Pixabay video" }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Downloads a clip to a temporary file (deleted by the caller once it's moved into the project).
    static func download(_ file: Result.File) async throws -> URL {
        let (temp, response) = try await URLSession.shared.download(from: file.url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw SearchError.http(http.statusCode) }
        return temp
    }

    // Pixabay's JSON (only the fields used; names as Pixabay spells them).
    private struct Page: Decodable { let hits: [Raw] }
    private struct Raw: Decodable {
        let id: Int
        let pageURL: String?
        let tags: String?
        let duration: Int?
        let user: String?
        let videos: Sizes
    }
    private struct Sizes: Decodable { let large, medium, small, tiny: RawFile? }
    private struct RawFile: Decodable {
        let url: String
        let width: Int?
        let height: Int?
        let thumbnail: String?
    }
}
