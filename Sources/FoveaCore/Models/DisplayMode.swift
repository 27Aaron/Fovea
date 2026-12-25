import Foundation

public struct DisplayMode: Identifiable, Equatable, Hashable, Sendable {
    public let id: Int32
    public let width: Int
    public let height: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let isHiDPI: Bool
    public let isNative: Bool
    public let isVirtualMirrorStop: Bool
    public let isVariableRefresh: Bool
    public let minVariableRefreshRate: Double?
    public let isBuiltinProMotion: Bool

    public init(
        id: Int32,
        width: Int,
        height: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        refreshRate: Double,
        isHiDPI: Bool,
        isNative: Bool,
        isVirtualMirrorStop: Bool = false,
        isVariableRefresh: Bool = false,
        minVariableRefreshRate: Double? = nil,
        isBuiltinProMotion: Bool = false
    ) {
        self.id = id
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.isHiDPI = isHiDPI
        self.isNative = isNative
        self.isVirtualMirrorStop = isVirtualMirrorStop
        self.isVariableRefresh = isVariableRefresh
        self.minVariableRefreshRate = minVariableRefreshRate
        self.isBuiltinProMotion = isBuiltinProMotion
    }

    public var displayLabel: String {
        "\(width)×\(height)"
    }

    /// Empty when `refreshRate <= 0`.
    public var refreshLabel: String {
        guard let numberText = formattedRefreshNumber else { return "" }
        if isVariableRefresh {
            let prefix = isBuiltinProMotion ? "ProMotion" : FoveaL10n.tr("mode.vrr", default: "可变")
            if let minRate = formattedMinRefreshNumber {
                return "\(prefix) (\(minRate)–\(numberText) Hz)"
            }
            return FoveaL10n.trFormat("mode.vrr_up_to", default: "%@ (最高 %@ Hz)", prefix, numberText)
        }
        return "\(numberText) Hz"
    }

    /// Empty when `refreshRate <= 0`.
    public var compactRefreshLabel: String {
        guard let numberText = formattedRefreshNumber else { return "" }
        if isVariableRefresh {
            if isBuiltinProMotion {
                return "ProMotion"
            }
            if let minRate = formattedMinRefreshNumber {
                return "\(minRate)–\(numberText) Hz"
            }
            return FoveaL10n.trFormat("mode.vrr_compact", default: "可变 %@ Hz", numberText)
        }
        return "\(numberText) Hz"
    }

    private var formattedMinRefreshNumber: String? {
        guard let minRate = minVariableRefreshRate, minRate > 0, minRate < refreshRate - 0.5 else {
            return nil
        }
        let rounded = minRate.rounded()
        if abs(minRate - rounded) < 0.05 {
            return "\(Int(rounded))"
        }
        return String(format: "%.1f", minRate)
    }

    private var formattedRefreshNumber: String? {
        guard refreshRate > 0 else { return nil }
        let rounded = refreshRate.rounded()
        if abs(refreshRate - rounded) < 0.05 {
            return "\(Int(rounded))"
        }
        return String(format: "%.2f", refreshRate)
    }

    public var scaleFactor: Double {
        guard width > 0 else { return 1.0 }
        return Double(pixelWidth) / Double(width)
    }

    /// Uses a negative `id` to distinguish virtual mirror stops from physical CGS mode IDs.
    public static func virtualMirrorStop(width: Int, height: Int, refreshRate: Double = 60) -> DisplayMode {
        let clampedW = max(1, min(width, 0x7FFF))
        let clampedH = max(1, min(height, 0x7FFF))
        let syntheticID = -Int32((clampedW << 15) | clampedH)
        return DisplayMode(
            id: syntheticID,
            width: width,
            height: height,
            pixelWidth: width * 2,
            pixelHeight: height * 2,
            refreshRate: refreshRate,
            isHiDPI: true,
            isNative: false,
            isVirtualMirrorStop: true,
            isVariableRefresh: false
        )
    }
}
