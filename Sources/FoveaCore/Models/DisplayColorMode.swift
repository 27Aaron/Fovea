import Foundation

public struct DisplayColorMode: Identifiable, Equatable, Hashable, Sendable {
    public let id: UInt64
    public let width: Int
    public let height: Int
    public let refreshRate: Double
    public let bitDepth: Int
    public let colorMode: String
    public let hdrMode: String
    public let isVRR: Bool
    public let isPreferred: Bool

    public init(
        id: UInt64,
        width: Int,
        height: Int,
        refreshRate: Double,
        bitDepth: Int,
        colorMode: String,
        hdrMode: String,
        isVRR: Bool = false,
        isPreferred: Bool = false
    ) {
        self.id = id
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.bitDepth = bitDepth
        self.colorMode = colorMode
        self.hdrMode = hdrMode
        self.isVRR = isVRR
        self.isPreferred = isPreferred
    }

    public var bitDepthLabel: String {
        "\(bitDepth)-bit"
    }

    public var chromaSubsampling: String? {
        if colorMode.contains("444") { return "4:4:4" }
        if colorMode.contains("422") { return "4:2:2" }
        if colorMode.contains("420") { return "4:2:0" }
        return nil
    }

    public var baseEncoding: String {
        if chromaSubsampling != nil || colorMode.localizedCaseInsensitiveContains("YCbCr") {
            return "YCbCr"
        }
        if colorMode.localizedCaseInsensitiveContains("RGB") {
            return "RGB"
        }
        return colorMode
    }

    public var colorEncoding: String {
        if let subsampling = chromaSubsampling {
            return "YCbCr \(subsampling)"
        }
        return baseEncoding
    }

    public var isFullRange: Bool? {
        if colorMode.localizedCaseInsensitiveContains("FullRange") { return true }
        if colorMode.localizedCaseInsensitiveContains("LimitedRange") { return false }
        return nil
    }

    public var rangeLabel: String? {
        switch isFullRange {
        case .some(true): return FoveaL10n.tr("color.range.full", default: "全范围")
        case .some(false): return FoveaL10n.tr("color.range.limited", default: "有限范围")
        case .none: return nil
        }
    }

    public var isHDR: Bool {
        let normalized = hdrMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty || normalized == "sdr" || normalized == "none" || normalized == "off" {
            return false
        }
        return true
    }

    public var dynamicRangeLabel: String {
        guard isHDR else { return "SDR" }
        if hdrMode.localizedCaseInsensitiveContains("Dolby") { return "Dolby Vision" }
        if hdrMode.localizedCaseInsensitiveContains("HDR10") { return "HDR10" }
        if hdrMode.localizedCaseInsensitiveContains("HLG") { return "HLG" }
        return hdrMode.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var compactSummary: String {
        if isHDR {
            return "\(bitDepthLabel) \(baseEncoding) \(dynamicRangeLabel)"
        }
        return "\(bitDepthLabel) \(baseEncoding)"
    }

    public var fullSummary: String {
        [bitDepthLabel, colorEncoding, rangeLabel ?? "", dynamicRangeLabel]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public var formatKey: String {
        "\(bitDepth)|\(colorMode.lowercased())|\(hdrMode.lowercased())"
    }

    public func withPreferred(_ preferred: Bool) -> DisplayColorMode {
        DisplayColorMode(
            id: id,
            width: width,
            height: height,
            refreshRate: refreshRate,
            bitDepth: bitDepth,
            colorMode: colorMode,
            hdrMode: hdrMode,
            isVRR: isVRR,
            isPreferred: preferred
        )
    }

    /// Matches resolution, refresh rate (within 0.02 Hz), and VRR; includes SDR/HDR variants when `includeHDRDifference` is `true`.
    public func sameTiming(as other: DisplayColorMode, includeHDRDifference: Bool = true) -> Bool {
        guard width == other.width,
              height == other.height,
              abs(refreshRate - other.refreshRate) < 0.02,
              isVRR == other.isVRR else {
            return false
        }
        if includeHDRDifference {
            return true
        }
        return hdrMode.caseInsensitiveCompare(other.hdrMode) == .orderedSame
    }

    public static func automatic(in modes: [DisplayColorMode], preferred: DisplayColorMode) -> DisplayColorMode? {
        if let exact = modes.first(where: {
            $0.bitDepth == preferred.bitDepth
                && $0.colorMode.caseInsensitiveCompare(preferred.colorMode) == .orderedSame
                && $0.hdrMode.caseInsensitiveCompare(preferred.hdrMode) == .orderedSame
        }) {
            return exact
        }
        return modes.first {
            $0.bitDepth == preferred.bitDepth
                && $0.colorMode.caseInsensitiveCompare(preferred.colorMode) == .orderedSame
        }
    }

    /// Orders SDR before HDR, RGB before YCbCr (4:4:4 > 4:2:2 > 4:2:0), higher bit depth, full range, then preferred.
    public static func menuOrder(_ lhs: DisplayColorMode, _ rhs: DisplayColorMode) -> Bool {
        if lhs.isHDR != rhs.isHDR {
            return !lhs.isHDR
        }
        if lhs.isHDR && rhs.isHDR {
            let hdrRank: (DisplayColorMode) -> Int = { mode in
                if mode.dynamicRangeLabel == "HDR10" { return 0 }
                if mode.dynamicRangeLabel == "Dolby Vision" { return 1 }
                if mode.dynamicRangeLabel == "HLG" { return 2 }
                return 3
            }
            let hL = hdrRank(lhs)
            let hR = hdrRank(rhs)
            if hL != hR { return hL < hR }
        }

        let encodingRank: [String: Int] = [
            "RGB": 0,
            "YCbCr 4:4:4": 1,
            "YCbCr 4:2:2": 2,
            "YCbCr 4:2:0": 3,
            "YCbCr": 4
        ]
        let rL = encodingRank[lhs.colorEncoding] ?? 5
        let rR = encodingRank[rhs.colorEncoding] ?? 5
        if rL != rR { return rL < rR }

        if lhs.bitDepth != rhs.bitDepth {
            return lhs.bitDepth > rhs.bitDepth
        }

        let rangeRank: (Bool?) -> Int = { isFull in
            switch isFull {
            case .some(true): return 0
            case .none: return 1
            case .some(false): return 2
            }
        }
        let rngL = rangeRank(lhs.isFullRange)
        let rngR = rangeRank(rhs.isFullRange)
        if rngL != rngR { return rngL < rngR }

        if lhs.isPreferred != rhs.isPreferred {
            return lhs.isPreferred
        }
        return lhs.id < rhs.id
    }
}

public struct OtherRefreshColorMode: Equatable, Hashable, Sendable {
    public let mode: DisplayColorMode
    public let refreshRates: [Double]

    public init(mode: DisplayColorMode, refreshRates: [Double]) {
        self.mode = mode
        self.refreshRates = refreshRates
    }

    public var highestRefreshRate: Double {
        refreshRates.first ?? mode.refreshRate
    }

    public var compactRefreshLabel: String {
        let formatted = Self.formatHz(highestRefreshRate)
        return refreshRates.count > 1 ? "≤\(formatted)" : formatted
    }

    public var allRefreshRatesSummary: String {
        let rates = refreshRates.isEmpty ? [mode.refreshRate] : refreshRates
        return rates.map(Self.formatHz).joined(separator: " / ")
    }

    private static func formatHz(_ hz: Double) -> String {
        let rounded = hz.rounded()
        if abs(hz - rounded) < 0.05 {
            return "\(Int(rounded))Hz"
        }
        return String(format: "%.2fHz", hz)
    }
}

public struct DisplayColorModeSnapshot: Equatable, Sendable {
    public let current: DisplayColorMode
    public let compatibleModes: [DisplayColorMode]
    public let otherRefreshModeCount: Int
    public let otherRefreshModes: [OtherRefreshColorMode]

    public var canSet: Bool {
        compatibleModes.contains { $0.id != current.id }
    }

    public init(
        current: DisplayColorMode,
        compatibleModes: [DisplayColorMode],
        otherRefreshModeCount: Int? = nil,
        otherRefreshModes: [OtherRefreshColorMode] = []
    ) {
        self.current = current
        self.compatibleModes = compatibleModes
        self.otherRefreshModes = otherRefreshModes
        self.otherRefreshModeCount = max(0, otherRefreshModeCount ?? otherRefreshModes.count)
    }
}

public struct DisplayTiming: Codable, Equatable, Hashable, Sendable {
    public let width: Int
    public let height: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double

    public init(
        width: Int,
        height: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        refreshRate: Double
    ) {
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
    }

    /// Ignores refresh rate.
    public func matches(_ other: DisplayTiming) -> Bool {
        width == other.width
            && height == other.height
            && pixelWidth == other.pixelWidth
            && pixelHeight == other.pixelHeight
    }
}

public struct SavedColorMode: Codable, Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let refreshRate: Double
    public let bitDepth: Int
    public let colorMode: String
    public let hdrMode: String
    public let timing: DisplayTiming?

    public init(_ mode: DisplayColorMode, timing: DisplayTiming? = nil) {
        self.width = mode.width
        self.height = mode.height
        self.refreshRate = mode.refreshRate
        self.bitDepth = mode.bitDepth
        self.colorMode = mode.colorMode
        self.hdrMode = mode.hdrMode
        self.timing = timing
    }

    public init(
        width: Int,
        height: Int,
        refreshRate: Double,
        bitDepth: Int,
        colorMode: String,
        hdrMode: String,
        timing: DisplayTiming? = nil
    ) {
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.bitDepth = bitDepth
        self.colorMode = colorMode
        self.hdrMode = hdrMode
        self.timing = timing
    }

    /// Returns `true` when no timing was saved.
    public func matchesCurrentTiming(_ current: DisplayTiming?) -> Bool {
        guard let timing else { return true }
        guard let current else { return false }
        return timing.matches(current)
    }

    /// Matches size and color format across refresh rates.
    public func matches(_ mode: DisplayColorMode) -> Bool {
        width == mode.width
            && height == mode.height
            && bitDepth == mode.bitDepth
            && colorMode.caseInsensitiveCompare(mode.colorMode) == .orderedSame
            && hdrMode.caseInsensitiveCompare(mode.hdrMode) == .orderedSame
    }
}
