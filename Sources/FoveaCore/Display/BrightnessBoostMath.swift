import Foundation

public enum BrightnessBoostMath {
    public static let hdrReadyThreshold: Double = 1.05
    /// Slight factor above 1.0 prompts macOS to ramp active EDR headroom.
    public static let pendingHDRBrightnessFactor: Double = 1.12
    public static let externalBoostCeilingLuminance: Double = 4.0
    public static let externalDisplayGamma: Double = 2.2

    public static func sliderMax(potentialHeadroom: Double) -> Int {
        guard potentialHeadroom.isFinite, potentialHeadroom > hdrReadyThreshold else {
            return 100
        }
        return max(100, min(200, Int((100.0 * min(potentialHeadroom, 2.0)).rounded())))
    }

    public static func overlayFactor(
        brightness: Double,
        sliderMax: Double,
        currentEDR: Double,
        potentialHeadroom: Double
    ) -> Double {
        guard brightness > 100.0, sliderMax > 100.0 else { return 1.0 }
        guard potentialHeadroom.isFinite, potentialHeadroom > hdrReadyThreshold else { return 1.0 }
        guard currentEDR.isFinite, currentEDR > hdrReadyThreshold else {
            return pendingHDRBrightnessFactor
        }
        let t = min(1.0, max(0.0, (brightness - 100.0) / (sliderMax - 100.0)))
        return pow(currentEDR, t)
    }

    public static func externalBoostFactor(brightness: Double, sliderMax: Double) -> Double {
        guard brightness > 100.0, sliderMax > 100.0 else { return 1.0 }
        let t = min(1.0, max(0.0, (brightness - 100.0) / (sliderMax - 100.0)))
        let encodedCeiling = pow(externalBoostCeilingLuminance, 1.0 / externalDisplayGamma)
        return pow(encodedCeiling, t)
    }
}
