import Foundation
import EditorCore

/// Stock pictures for an animation (AI-017): free photos from Pixabay (the same key as B-roll
/// search), downloaded into the project's `animations/stock` folder so the page can show them
/// while it's offline. Pixabay's licence needs no credit. Only the search words are sent.
///
/// Pictures, not clips: a page is recorded by seeking it frame by frame, and a video inside it
/// can't be seeked that precisely.
enum StockPictures {
    /// A stand-in server for testing (`-PixabayImagesURL http://127.0.0.1:…`), instead of Pixabay.
    static var testURL: URL? { UserDefaults.app.string(forKey: "PixabayImagesURL").flatMap(URL.init(string:)) }

    enum Failure: LocalizedError {
        case noKey, nothingFound(String)
        var errorDescription: String? {
            switch self {
            case .noKey: "Stock pictures come from Pixabay: add a Pixabay API key in Settings (⌘,) ▸ API Keys."
            case .nothingFound(let words): "Pixabay has no pictures of \"\(words)\". Try other words, or leave stock pictures out."
            }
        }
    }

    /// Up to `count` photos of `words`, in the frame's shape first, downloaded into
    /// `<package>/animations/stock`. Returns them as the page will name them.
    static func fetch(_ words: String, count: Int = 4, portrait: Bool, package: URL) async throws -> [StockPicture] {
        guard let key = testURL != nil ? "test" : BrollSearch.key else { throw Failure.noKey }
        let base = testURL ?? URL(string: "https://pixabay.com/api/")!
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "q", value: String(words.prefix(100))),
            URLQueryItem(name: "image_type", value: "photo"),
            URLQueryItem(name: "orientation", value: portrait ? "vertical" : "horizontal"),
            URLQueryItem(name: "safesearch", value: "true"),
            URLQueryItem(name: "per_page", value: "10"),
        ]
        var request = URLRequest(url: parts.url!, timeoutInterval: 30)
        request.setValue("Sharpee/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw [400, 401, 403].contains(http.statusCode) ? BrollSearch.SearchError.badKey : BrollSearch.SearchError.http(http.statusCode)
        }
        let hits = try JSONDecoder().decode(Page.self, from: data).hits.prefix(count)
        guard !hits.isEmpty else { throw Failure.nothingFound(words) }

        let folder = package.appending(path: "animations/stock")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var pictures: [StockPicture] = []
        for hit in hits {
            // largeImageURL is at most 1280 px: plenty for part of a 1080p frame, and quick.
            guard let url = URL(string: hit.largeImageURL ?? hit.webformatURL ?? "") else { continue }
            let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension.lowercased()
            let name = "pixabay-\(hit.id).\(ext)"
            let file = folder.appending(path: name)
            if !FileManager.default.fileExists(atPath: file.path) {
                let (temp, response) = try await URLSession.shared.download(from: url)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 { continue }
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: temp, to: file)
            }
            // The large version's size (the full size scaled to at most 1280 on its long side).
            let w = hit.imageWidth ?? 1280, h = hit.imageHeight ?? 853
            let scale = min(1, 1280 / Double(max(w, h)))
            pictures.append(StockPicture(path: "stock/" + name, tags: hit.tags ?? words,
                                         width: Int((Double(w) * scale).rounded()), height: Int((Double(h) * scale).rounded())))
        }
        guard !pictures.isEmpty else { throw Failure.nothingFound(words) }
        return pictures
    }

    // Pixabay's JSON (only the fields used; names as Pixabay spells them).
    private struct Page: Decodable { let hits: [Hit] }
    private struct Hit: Decodable {
        let id: Int
        let tags: String?
        let largeImageURL: String?
        let webformatURL: String?
        let imageWidth: Int?
        let imageHeight: Int?
    }
}
