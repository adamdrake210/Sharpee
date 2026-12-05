import Foundation
import EditorCore

/// Music and sound-effect search through Openverse (openverse.org, the same free service as
/// image search, no account or key): music from Jamendo, sound effects from Freesound. Only
/// the search words are sent.
///
/// Only CC0, public-domain and CC BY files are kept. Music put to a video counts as an
/// adaptation under Creative Commons, so "ND" (no derivatives) tracks can't be used at all,
/// and "SA" (share-alike) ones would force the whole video under the same licence; "NC"
/// ones forbid monetised videos.
enum AudioSearch {
    /// What to search for.
    enum Kind: String, CaseIterable, Identifiable {
        case music, soundEffect
        var id: Self { self }
        var title: String { self == .music ? "Music" : "Sound Effects" }
        /// The Openverse collection searched: Jamendo (songs) or Freesound (sounds).
        var source: String { self == .music ? "jamendo" : "freesound" }
        var providerName: String { self == .music ? "Jamendo" : "Freesound" }
    }

    /// One search result.
    struct Result: Identifiable, Hashable {
        let id: String
        /// The MP3 to play and download.
        let url: URL
        /// Length in seconds (0 if Openverse doesn't know).
        let duration: Double
        /// Music styles ("ambient", "jazzfunk"…), when known.
        let genres: [String]
        let credit: ImageCredit
    }

    enum SearchError: LocalizedError {
        case http(Int)
        var errorDescription: String? {
            switch self {
            case .http(429): "Openverse is busy (too many searches in a short time). Wait a minute and try again."
            case .http(let code): "Search didn't work (Openverse answered \(code)). Try again in a moment."
            }
        }
    }

    /// The licences a file may have to be offered (see above).
    static let usableLicenses: Set<String> = ["by", "cc0", "pdm"]

    /// Openverse's address, or a stand-in server for testing (`-AudioSearchURL http://127.0.0.1:…`).
    static var baseURL: URL {
        UserDefaults.app.string(forKey: "AudioSearchURL").flatMap(URL.init(string:))
            ?? URL(string: "https://api.openverse.org/v1/audio/")!
    }

    /// Searches for music or sound effects matching `words`.
    static func search(_ words: String, kind: Kind) async throws -> [Result] {
        var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "q", value: words),
            URLQueryItem(name: "source", value: kind.source),
            URLQueryItem(name: "license", value: usableLicenses.sorted().joined(separator: ",")),
            URLQueryItem(name: "mature", value: "false"),
            URLQueryItem(name: "page_size", value: "20"),     // the most allowed without an account
        ]
        let (data, response) = try await URLSession.shared.data(for: request(parts.url!))
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw SearchError.http(http.statusCode) }
        return try results(from: data)
    }

    /// Reads Openverse's answer (separate from `search` so tests can feed it JSON).
    static func results(from data: Data) throws -> [Result] {
        try JSONDecoder().decode(Page.self, from: data).results.compactMap { r in
            guard let url = URL(string: r.url), usableLicenses.contains(r.license.lowercased()) else { return nil }
            let credit = ImageCredit(title: r.title ?? "", creator: r.creator, license: r.license,
                                     licenseVersion: r.license_version, licenseURL: r.license_url,
                                     pageURL: r.foreign_landing_url, provider: r.provider ?? r.source)
            // Openverse gives lengths in milliseconds.
            return Result(id: r.id, url: url, duration: Double(r.duration ?? 0) / 1000,
                          genres: r.genres ?? [], credit: credit)
        }
    }

    /// Downloads a result to a temporary file (moved into the project by the caller).
    static func download(_ result: Result) async throws -> URL {
        let (temp, response) = try await URLSession.shared.download(for: request(result.url))
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            try? FileManager.default.removeItem(at: temp)
            throw SearchError.http(http.statusCode)
        }
        return temp
    }

    /// A request with a plain app name as the user agent (nothing about the user).
    private static func request(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.setValue("Sharpee/1.0", forHTTPHeaderField: "User-Agent")
        return req
    }

    // Openverse's JSON (only the fields used; names as Openverse spells them).
    private struct Page: Decodable { let results: [Raw] }
    private struct Raw: Decodable {
        let id: String
        let title: String?
        let url: String
        let creator: String?
        let license: String
        let license_version: String?
        let license_url: String?
        let foreign_landing_url: String?
        let provider: String?
        let source: String?
        let duration: Int?
        let genres: [String]?
    }
}
