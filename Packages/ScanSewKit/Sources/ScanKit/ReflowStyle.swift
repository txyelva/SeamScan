import Foundation

public struct ReflowStyle: Hashable, Sendable {
    public enum Paper: String, CaseIterable, Sendable {
        case warm, white, modern
    }

    public enum TextSize: String, CaseIterable, Sendable {
        case small, medium, large

        var points: CGFloat {
            switch self {
            case .small: 10
            case .medium: 10.65
            case .large: 13.5
            }
        }
    }

    public var paper: Paper
    public var textSize: TextSize

    public init(paper: Paper = .warm, textSize: TextSize = .medium) {
        self.paper = paper
        self.textSize = textSize
    }

    public static let standard = Self()
}
