import Foundation

/// What shows around a picture that doesn't fill the frame: a phone's tall screen, or a
/// recorded window, centred in a landscape video (REC-012). Set per video; nil = black.
public enum SceneBackground: Codable, Sendable, Hashable {
    /// Plain black (as before there was a choice).
    case black
    /// The picture itself, enlarged to fill the frame, blurred and dimmed.
    case blurred
    /// A light paper texture.
    case paper
    /// One colour, "#RRGGBB".
    case colour(String)

    public var name: String {
        switch self {
        case .black: "Black"
        case .blurred: "Blurred picture"
        case .paper: "Paper"
        case .colour: "Colour"
        }
    }

    /// For the agent API and the inspector: "black", "blurred", "paper" or "#RRGGBB".
    public var key: String {
        switch self {
        case .black: "black"
        case .blurred: "blurred"
        case .paper: "paper"
        case .colour(let hex): hex
        }
    }

    public init?(key: String) {
        let k = key.trimmingCharacters(in: .whitespaces).lowercased()
        switch k {
        case "black": self = .black
        case "blurred", "blur": self = .blurred
        case "paper": self = .paper
        default:
            let hex = k.hasPrefix("#") ? String(k.dropFirst()) : k
            guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
            self = .colour("#" + hex.uppercased())
        }
    }

    /// What a phone take gets when its video has no background yet.
    public static let phoneDefault = SceneBackground.paper
}

extension Video {
    /// What shows around a picture that doesn't fill the frame (black when nil).
    public var shownBackground: SceneBackground { background ?? .black }
}
