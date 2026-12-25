import Foundation

/// Pure geometry helpers for detecting notched built-in panels and finding their 16:10 twin modes.
public enum NotchModeMath {
    public static func nativeAspect(
        from modes: [DisplayMode],
        fallbackWidth: Int,
        fallbackHeight: Int
    ) -> Double {
        let unscaled = modes.filter { $0.pixelWidth == $0.width && $0.pixelHeight == $0.height }
        let candidates = unscaled.isEmpty ? modes : unscaled
        if let largest = candidates.max(by: { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }),
           largest.height > 0 {
            return Double(largest.width) / Double(largest.height)
        }
        guard fallbackHeight > 0 else { return 0 }
        return Double(fallbackWidth) / Double(fallbackHeight)
    }

    /// Built-in notched panels are taller than 16:10 (~1.54 vs 1.60); portrait ratios (<= 1.0) are excluded.
    public static func isNotchedPanelAspect(_ nativeAspect: Double) -> Bool {
        let sixteenTen = 16.0 / 10.0
        return nativeAspect > 1.0 && (sixteenTen - nativeAspect) / sixteenTen >= 0.02
    }

    public static func matchesNativeAspect(width: Int, height: Int, nativeAspect: Double) -> Bool {
        guard height > 0, nativeAspect > 0 else { return false }
        return abs(Double(width) / Double(height) - nativeAspect) / nativeAspect < 0.02
    }

    public static func isNotchHidden(currentMode: DisplayMode, nativeAspect: Double) -> Bool {
        !matchesNativeAspect(
            width: currentMode.width,
            height: currentMode.height,
            nativeAspect: nativeAspect
        )
    }

    /// Selects the twin mode in the opposite aspect family preserving HiDPI, width, refresh rate, and VRR.
    public static func targetMode(
        hidingNotch: Bool,
        currentMode: DisplayMode,
        availableModes: [DisplayMode],
        nativeAspect: Double
    ) -> DisplayMode? {
        availableModes
            .filter { mode in
                mode.isHiDPI == currentMode.isHiDPI
                    && !mode.isVirtualMirrorStop
                    && matchesNativeAspect(width: mode.width, height: mode.height, nativeAspect: nativeAspect) != hidingNotch
            }
            .min { lhs, rhs in
                let dwL = abs(lhs.width - currentMode.width)
                let dwR = abs(rhs.width - currentMode.width)
                if dwL != dwR { return dwL < dwR }

                let drL = abs(lhs.refreshRate - currentMode.refreshRate)
                let drR = abs(rhs.refreshRate - currentMode.refreshRate)
                if abs(drL - drR) > 0.01 { return drL < drR }

                return lhs.isVariableRefresh == currentMode.isVariableRefresh
                    && rhs.isVariableRefresh != currentMode.isVariableRefresh
            }
    }
}

@MainActor
public enum NotchModeService {
    public static func nativeAspect(for display: DisplayInfo) -> Double {
        NotchModeMath.nativeAspect(
            from: display.availableModes,
            fallbackWidth: display.nativeWidth,
            fallbackHeight: display.nativeHeight
        )
    }

    public static func hasNotch(_ display: DisplayInfo) -> Bool {
        guard display.isBuiltin, !display.isVirtual else { return false }
        let aspect = nativeAspect(for: display)
        return NotchModeMath.isNotchedPanelAspect(aspect)
    }

    public static func isNotchHidden(_ display: DisplayInfo) -> Bool {
        guard hasNotch(display), let current = display.currentMode else { return false }
        return NotchModeMath.isNotchHidden(currentMode: current, nativeAspect: nativeAspect(for: display))
    }

    @discardableResult
    public static func setNotchHidden(_ hide: Bool, for display: DisplayInfo) async -> Bool {
        guard hasNotch(display), let current = display.currentMode else { return false }
        let aspect = nativeAspect(for: display)
        guard hide != NotchModeMath.isNotchHidden(currentMode: current, nativeAspect: aspect) else {
            return true
        }
        guard let target = NotchModeMath.targetMode(
            hidingNotch: hide,
            currentMode: current,
            availableModes: display.availableModes,
            nativeAspect: aspect
        ) else {
            return false
        }
        return await ResolutionService.shared.applyMode(target, to: display)
    }
}
