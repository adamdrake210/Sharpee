import Foundation
import EditorCore

/// B-roll search through Pexels (pexels.com): free stock video clips, free to use in monetised
/// videos with no credit needed. It needs a free Pexels API key (kept in the Keychain). Only
/// the search words are sent, with the key.
///
/// Pexels asks apps to show a link to Pexels wherever its results appear (the sheet does).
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
            case .noKey: "Add your Pexels API key first."
            case .badKey: "Pexels didn't accept the API key. Check it on pexels.com/api and paste it again."
            case .http(429): "That's the Pexels limit for now (200 searches an hour). Try again later."
            case .http(let code): "B-roll search didn't work (Pexels answered \(code)). Try again in a moment."
            }
        }
    }

    // MARK: The key

    private static let keychainService = "VideoEditor.PexelsAPIKey"

    /// A stand-in server for testing (`-PexelsURL http://127.0.0.1:…`), instead of Pexels.
    static var testURL: URL? { UserDefaults.app.string(forKey: "PexelsURL").flatMap(URL.init(string:)) }

    /// The saved Pexels key. With a stand-in server it's "test" and the Keychain isn't read.
    static var key: String? { testURL != nil ? "test" : Keychain.read(keychainService) }

    static func saveKey(_ key: String) { Keychain.save(keychainService, key) }

    // MARK: Searching

    /// Searches Pexels for clips matching `words`, in the frame's shape (wide for the long
    /// video, upright for a Short).
    static func search(_ words: String, portrait: Bool) async throws -> [Result] {
        guard let key else { throw SearchError.noKey }
        let base = testURL ?? URL(string: "https://api.pexels.com/v1/videos/search")!
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "query", value: words),
            URLQueryItem(name: "orientation", value: portrait ? "portrait" : "landscape"),
            URLQueryItem(name: "size", value: "medium"),         // at least Full HD
            URLQueryItem(name: "per_page", value: "24"),
        ]
        var req = URLRequest(url: parts.url!, timeoutInterval: 30)
        req.setValue(key, forHTTPHeaderField: "Authorization")      // the bare key, no "Bearer"
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw http.statusCode == 401 || http.statusCode == 403 ? SearchError.badKey : SearchError.http(http.statusCode)
        }
        return try results(from: data)
    }

    /// Reads Pexels' answer (separate from `search` so tests can feed it JSON).
    static func results(from data: Data) throws -> [Result] {
        try JSONDecoder().decode(Page.self, from: data).videos.compactMap { v in
            let files = v.video_files
                .filter { ($0.file_type ?? "video/mp4") == "video/mp4" }
                .compactMap { f -> Result.File? in
                    guard let url = URL(string: f.link), let w = f.width, let h = f.height else { return nil }
                    return Result.File(url: url, width: w, height: h)
                }
            guard !files.isEmpty else { return nil }
            let smallest = files.min { $0.width * $0.height < $1.width * $1.height }
            let credit = ImageCredit(title: title(fromPage: v.url), creator: v.user?.name, license: "pexels",
                                     licenseVersion: nil, licenseURL: "https://www.pexels.com/license/",
                                     pageURL: v.url, provider: "pexels")
            return Result(id: v.id, duration: Double(v.duration ?? 0), thumbnailURL: v.image.flatMap(URL.init(string:)),
                          previewURL: smallest?.url, files: files, credit: credit)
        }
    }

    /// Pexels clips have no title, but their page address describes them:
    /// ".../video/a-baby-crying-in-bed-855029/" → "A baby crying in bed".
    static func title(fromPage page: String?) -> String {
        guard let page, let slug = URL(string: page)?.lastPathComponent, !slug.isEmpty else { return "Pexels video" }
        var words = slug.split(separator: "-").map(String.init)
        if let last = words.last, Int(last) != nil { words.removeLast() }       // the clip's number
        guard !words.isEmpty else { return "Pexels video" }
        let text = words.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Downloads a clip to a temporary file (deleted by the caller once it's moved into the project).
    static func download(_ file: Result.File) async throws -> URL {
        let (temp, response) = try await URLSession.shared.download(from: file.url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw SearchError.http(http.statusCode) }
        return temp
    }

    // Pexels' JSON (only the fields used; names as Pexels spells them).
    private struct Page: Decodable { let videos: [Raw] }
    private struct Raw: Decodable {
        let id: Int
        let url: String?
        let image: String?
        let duration: Int?
        let user: User?
        let video_files: [RawFile]
        struct User: Decodable { let name: String? }
    }
    private struct RawFile: Decodable {
        let link: String
        let file_type: String?
        let width: Int?
        let height: Int?
    }
}
