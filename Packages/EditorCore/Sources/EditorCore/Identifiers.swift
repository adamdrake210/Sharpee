import Foundation

/// A typed ID. `Identifier<Word>` and `Identifier<Layer>` are different types, so the compiler
/// stops us passing a layer ID where a word ID is expected. In JSON it is just a UUID string.
public struct Identifier<Tag>: Hashable, Codable, Sendable, CustomStringConvertible {
    public let uuid: UUID

    public init() { uuid = UUID() }
    public init(_ uuid: UUID) { self.uuid = uuid }

    // Encode as a bare string ("3F2A…") rather than {"uuid": "3F2A…"}, to keep project.json readable.
    public init(from decoder: Decoder) throws {
        uuid = try decoder.singleValueContainer().decode(UUID.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(uuid)
    }

    public var description: String { String(uuid.uuidString.prefix(8)) }
}

public typealias ProjectID = Identifier<Project>
public typealias SourceID = Identifier<SourceMedia>
public typealias WordID = Identifier<Word>
public typealias VideoID = Identifier<Video>
public typealias SegmentID = Identifier<Segment>
public typealias LayerID = Identifier<Layer>
public typealias ItemID = Identifier<Item>
public typealias GroupID = Identifier<ItemGroupTag>
public typealias StyleID = Identifier<StyleTag>

/// Tags for IDs whose types don't exist yet (groups come from combos; styles live in the library).
public enum ItemGroupTag {}
public enum StyleTag {}
