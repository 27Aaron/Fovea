import Foundation

/// Pure scaling-stop model for the magnetic resolution scaling slider.
public enum ResolutionScalingMath {
    public struct ScalingStop: Equatable, Sendable {
        public let mode: DisplayMode
        public let scalePercent: Int

        public init(mode: DisplayMode, scalePercent: Int) {
            self.mode = mode
            self.scalePercent = scalePercent
        }
    }

    /// Builds ordered stops from larger text (smaller logical width) on the left to more space (larger logical width) on the right.
    public static func buildStops(
        from modes: [DisplayMode],
        nativeWidth: Int,
        preferredRefreshRate: Double? = nil
    ) -> [ScalingStop] {
        let physical = modes.filter { !$0.isVirtualMirrorStop }
        guard !physical.isEmpty else { return [] }

        let distinct = ResolutionService.distinctLogicalModes(
            from: physical,
            preferredRefreshRate: preferredRefreshRate
        )
        let hidpi = distinct.filter(\.isHiDPI)
        let pool = hidpi.count >= 3 ? hidpi : distinct

        // Deduplicate by logical width, keeping HiDPI over LoDPI and highest refresh rate.
        var byWidth: [Int: DisplayMode] = [:]
        for mode in pool {
            if let existing = byWidth[mode.width] {
                if mode.isHiDPI && !existing.isHiDPI {
                    byWidth[mode.width] = mode
                } else if mode.isHiDPI == existing.isHiDPI && mode.refreshRate > existing.refreshRate {
                    byWidth[mode.width] = mode
                }
            } else {
                byWidth[mode.width] = mode
            }
        }

        let sorted = byWidth.values.sorted { $0.width < $1.width }
        let refWidth = nativeWidth > 0 ? nativeWidth : (sorted.last?.pixelWidth ?? sorted.last?.width ?? 1)
        return sorted.map { mode in
            let ratio = mode.width > 0 ? (Double(refWidth) / Double(mode.width)) : 1.0
            let pct = max(50, min(400, Int((ratio * 100.0).rounded())))
            return ScalingStop(mode: mode, scalePercent: pct)
        }
    }

    /// Returns the index closest to the magnetic default (2x Retina logical width when available, else native width).
    public static func defaultStopIndex(in stops: [ScalingStop], nativeWidth: Int) -> Int? {
        guard !stops.isEmpty else { return nil }
        let targetWidth = nativeWidth >= 2560 ? (nativeWidth / 2) : nativeWidth
        guard targetWidth > 0 else { return stops.count / 2 }
        return stops.enumerated().min { lhs, rhs in
            abs(lhs.element.mode.width - targetWidth) < abs(rhs.element.mode.width - targetWidth)
        }?.offset
    }

    /// Maps a slider ratio (`0...1`) to a stop index, applying magnetic attraction near the default stop.
    public static func snappedIndex(
        forSliderRatio ratio: Double,
        stopCount: Int,
        defaultIndex: Int?
    ) -> Int {
        guard stopCount > 1 else { return 0 }
        let clamped = min(1.0, max(0.0, ratio))
        let rawIndex = clamped * Double(stopCount - 1)
        if let defaultIndex, defaultIndex >= 0, defaultIndex < stopCount {
            let magnetRadius = 0.35
            if abs(rawIndex - Double(defaultIndex)) <= magnetRadius {
                return defaultIndex
            }
        }
        return min(stopCount - 1, max(0, Int(rawIndex.rounded())))
    }
}
