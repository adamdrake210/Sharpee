import AppKit
import EditorCore

/// Image search (OVL-007/008/011) through Openverse (openverse.org, run by WordPress): hundreds
/// of millions of Creative Commons and public-domain images from Flickr, Wikimedia Commons,
/// museums and others. Free and without an account or key. Only the search words are sent.
///
/// Only images that may be used commercially are asked for (`license_type=commercial`),
/// because the videos may be monetised; any "NC" licence that slips through is dropped too.
enum ImageSearch {
    /// One search result.
    struct Result: Identifiable, Hashable {
        let id: String
        /// The full-size image (on its own site, e.g. live.staticflickr.com).
        let imageURL: URL
        /// A small preview served by Openverse.
        let thumbnailURL: URL?
        let width: Int?
        let height: Int?
        let credit: ImageCredit
    }

    enum SearchError: LocalizedError {
        case http(Int)
        var errorDescription: String? {
            switch self {
            case .http(429): "Openverse is busy (too many searches in a short time). Wait a minute and try again."
            case .http(let code): "Image search didn't work (Openverse answered \(code)). Try again in a moment."
            }
        }
    }

    /// Openverse's address, or a stand-in server for testing (`-ImageSearchURL http://127.0.0.1:…`).
    static var baseURL: URL {
        UserDefaults.app.string(forKey: "ImageSearchURL").flatMap(URL.init(string:))
            ?? URL(string: "https://api.openverse.org/v1/images/")!
    }

    /// Searches for images matching `words`.
    static func search(_ words: String) async throws -> [Result] {
        var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "q", value: words),
            URLQueryItem(name: "license_type", value: "commercial"),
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
            guard let url = URL(string: r.url) else { return nil }
            let credit = ImageCredit(title: r.title ?? "", creator: r.creator, license: r.license,
                                     licenseVersion: r.license_version, licenseURL: r.license_url,
                                     pageURL: r.foreign_landing_url, provider: r.provider ?? r.source)
            guard !credit.forbidsCommercialUse else { return nil }
            return Result(id: r.id, imageURL: url, thumbnailURL: r.thumbnail.flatMap(URL.init(string:)),
                          width: r.width, height: r.height, credit: credit)
        }
    }

    /// Downloads a result's full-size image. Returns its bytes and a file extension to save it
    /// with: JPEG and PNG are kept as they are; anything else (WebP, GIF, TIFF…) becomes PNG.
    static func download(_ result: Result) async throws -> (data: Data, fileExtension: String) {
        let (data, response) = try await URLSession.shared.data(for: request(result.imageURL))
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw SearchError.http(http.statusCode) }
        let type = (response.mimeType ?? "").lowercased()
        if type == "image/jpeg" { return (data, "jpg") }
        if type == "image/png" { return (data, "png") }
        guard let image = NSImage(data: data), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (png, "png")
    }

    /// A request with a plain app name as the user agent (nothing about the user).
    private static func request(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("Sharpee/1.0", forHTTPHeaderField: "User-Agent")
        return req
    }

    // Openverse's JSON (only the fields used; names as Openverse spells them).
    private struct Page: Decodable { let results: [Raw] }
    private struct Raw: Decodable {
        let id: String
        let title: String?
        let url: String
        let thumbnail: String?
        let creator: String?
        let license: String
        let license_version: String?
        let license_url: String?
        let foreign_landing_url: String?
        let provider: String?
        let source: String?
        let width: Int?
        let height: Int?
    }
}
