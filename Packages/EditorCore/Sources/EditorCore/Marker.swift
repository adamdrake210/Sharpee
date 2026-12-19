import Foundation

/// Markers with instructions (FLOW-002): while watching, the user drops a marker at a moment with
/// a short note ("rock intro here", "title: Why Czech is hard + boom", "caption this
/// sentence"). "Run Markers" then has the AI carry out every marker still to do in one go,
/// and each marker shows whether it was done or why it couldn't be.
///
/// A marker is attached to the speech like a title (`Anchor`), so it stays at the same words
/// when earlier parts are cut. It isn't played or exported.
public struct Marker: Codable, Sendable, Identifiable, Hashable {
    public enum Status: String, Codable, Sendable { case todo, done, failed }

    public var id = MarkerID()
    /// Where it is.
    public var at: Anchor
    /// The instruction, as typed or dictated.
    public var note: String
    public var status: Status = .todo
    /// What the AI did, or why it couldn't (shown under the note).
    public var reply: String?

    public init(at: Anchor, note: String) { self.at = at; self.note = note }
}

public typealias MarkerID = Identifier<Marker>

extension Video {
    /// The video's markers (stored only when there are some, so older project files read as
    /// "no markers").
    public var markers: [Marker] {
        get { markerList ?? [] }
        set { markerList = newValue.isEmpty ? nil : newValue }
    }

    public func marker(_ id: MarkerID) -> Marker? { markers.first { $0.id == id } }
}

extension ResolvedVideo {
    /// The video's markers with their timeline times, in time order.
    public var placedMarkers: [(marker: Marker, time: Double)] {
        video.markers.map { ($0, min(max(0, resolve($0.at)), duration)) }.sorted { $0.time < $1.time }
    }
}
