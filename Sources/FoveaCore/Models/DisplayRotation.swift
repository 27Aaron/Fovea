import Foundation

public enum DisplayRotation: Int, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case standard = 0
    case degrees90 = 90
    case degrees180 = 180
    case degrees270 = 270

    public init(degrees: Double) {
        let normalized = CGHelpers.normalizeRotation(degrees)
        self = DisplayRotation(rawValue: normalized) ?? .standard
    }

    public var label: String {
        switch self {
        case .standard: return FoveaL10n.tr("panel.card.rotation_standard", default: "标准")
        case .degrees90: return "90°"
        case .degrees180: return "180°"
        case .degrees270: return "270°"
        }
    }
}
