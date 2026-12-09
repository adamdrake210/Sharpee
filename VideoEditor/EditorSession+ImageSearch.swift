import AppKit
import EditorCore

/// Image search (OVL-007–011) and the image credits list (TXT-008).
extension EditorSession {
    /// Opens image search for a spot on the timeline (the right-clicked time, or the playhead).
    func openImageSearch(at time: Double? = nil) {
        imageSearchTime = min(max(0, time ?? playhead), duration)
    }

    /// How long a searched image placed at `time` lasts: until the end of the sentence being
    /// spoken there (OVL-010), at least 2 s and at most 15 s. 5 s where nobody speaks.
    func searchedImageLength(at time: Double) -> Double {
        guard let end = resolved.endOfSentence(at: time) else { return Self.stillSeconds }
        return min(max(end - time, 2), 15)
    }

    /// Downloads a search result into the project and puts it on an image layer at `time`,
    /// keeping its credit (OVL-008/009). One undoable edit.
    func insertSearchedImage(_ result: ImageSearch.Result, at time: Double) async throws {
        let (data, ext) = try await ImageSearch.download(result)
        try await insertImage(data, named: Self.fileName(for: result.credit.title), fileExtension: ext,
                              credit: result.credit, at: time, length: searchedImageLength(at: time),
                              label: "Insert image")
    }

    /// A file name from an image's title: no slashes or colons, not too long.
    static func fileName(for title: String) -> String {
        let clean = title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n\r\t")).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Image" : String(clean.prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Credits (TXT-008)

    /// Searched images in this video that need crediting, in the order they appear.
    var imageCredits: [ImageCredit] { Credits.list(project: project, resolved: resolved) }

    /// Copies the image credits for the YouTube description.
    func copyImageCredits() {
        let credits = imageCredits
        guard !credits.isEmpty else {
            notice = ("Nothing to credit", "Images, music and sound effects found with search (right-click the timeline ▸ Insert Image…, Insert Music… or Insert Sound Effect…) are credited here. Your own files, and public-domain, CC0 or Pixabay ones, need no credit.")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Credits.text(credits), forType: .string)
    }

    /// The chapters, a blank line, then the image credits: the description's two lists in one go.
    func copyChaptersAndCredits() {
        let list = chapters, credits = imageCredits
        var parts: [String] = []
        if !list.isEmpty { parts.append(Chapters.text(list, duration: duration)) }
        if !credits.isEmpty { parts.append(Credits.text(credits)) }
        guard !parts.isEmpty else {
            notice = ("Nothing to copy yet", "Chapters come from titles (T); credits from images, music and sounds found with search.")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(parts.joined(separator: "\n\n"), forType: .string)
    }
}

// MARK: - Add to Library (LIB-007)

extension EditorSession {
    /// The file of an image or video on a layer, if it can be added to the library (a file that is
    /// there and isn't in the library already).
    func libraryFile(for item: ItemID) -> URL? {
        guard case .media(let sourceID, _)? = video.item(item)?.item.content,
              let source = project.source(sourceID), !source.isBlank,
              let url = MediaFiles.url(for: source, package: packageURL),
              !url.standardizedFileURL.path.hasPrefix(MediaLibrary.folder.standardizedFileURL.path + "/") else { return nil }
        return url
    }

    /// Right-click an image or video ▸ Add to Library: copies its file into the library folder, so it
    /// can be used in every project (e.g. a logo). The project keeps using its own copy.
    func addToLibrary(_ item: ItemID) {
        guard let url = libraryFile(for: item) else { return }
        do {
            try MediaLibrary.shared.add([url])
            libraryVisible = true
        } catch {
            lastError = error.localizedDescription
        }
    }
}
