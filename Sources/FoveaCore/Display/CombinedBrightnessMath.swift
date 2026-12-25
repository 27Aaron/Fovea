import Foundation

/// Absolute-luminance mapping for combined multi-display brightness and built-in ambient sync.
public enum CombinedBrightnessMath {
    public static let builtinAdjustmentRange: ClosedRange<Double> = 0.1...1.5
    public static let defaultBuiltinAdjustment: Double = 1.0

    public struct DisplayState: Equatable, Sendable {
        public let isBuiltin: Bool
        public let brightness: Double
        public let maxBrightness: Double
        public let nominalMaxNits: Double?
        public let usesGammaCurve: Bool

        public init(
            isBuiltin: Bool,
            brightness: Double,
            maxBrightness: Double = 100.0,
            nominalMaxNits: Double? = nil,
            usesGammaCurve: Bool = false
        ) {
            self.isBuiltin = isBuiltin
            self.brightness = brightness
            self.maxBrightness = maxBrightness
            self.nominalMaxNits = nominalMaxNits
            self.usesGammaCurve = usesGammaCurve
        }
    }

    public enum DisplayTarget: Equatable, Sendable {
        case brightness(Double)
        case builtinLinear(Double)
    }

    public static func clampBuiltinAdjustment(_ value: Double) -> Double {
        guard value.isFinite else { return defaultBuiltinAdjustment }
        return min(builtinAdjustmentRange.upperBound, max(builtinAdjustmentRange.lowerBound, value))
    }

    public static func targetNits(combined: Double, referenceMaxNits: Double) -> Double {
        guard combined.isFinite, referenceMaxNits.isFinite, referenceMaxNits > 0 else { return 0 }
        return min(100.0, max(0.0, combined)) / 100.0 * referenceMaxNits
    }

    public static func targetBrightness(
        combined: Double,
        maxBrightness: Double,
        displayMaxNits: Double?,
        referenceMaxNits: Double?
    ) -> Double {
        guard maxBrightness.isFinite, maxBrightness > 0, combined.isFinite else { return 0 }
        let sdrMax = min(maxBrightness, 100.0)
        guard let displayMaxNits, displayMaxNits.isFinite, displayMaxNits > 0,
              let referenceMaxNits, referenceMaxNits.isFinite, referenceMaxNits > 0 else {
            return min(sdrMax, max(0.0, combined / 100.0 * sdrMax))
        }
        let fraction = targetNits(combined: combined, referenceMaxNits: referenceMaxNits) / displayMaxNits
        return min(sdrMax, max(0.0, fraction * 100.0))
    }

    public static func controlValue(
        brightness: Double,
        maxBrightness: Double,
        displayMaxNits: Double?,
        referenceMaxNits: Double?
    ) -> Double {
        guard brightness.isFinite, maxBrightness.isFinite, maxBrightness > 0 else { return 0 }
        let sdrMax = min(maxBrightness, 100.0)
        let clampedBrightness = min(sdrMax, max(0.0, brightness))
        guard let displayMaxNits, displayMaxNits.isFinite, displayMaxNits > 0,
              let referenceMaxNits, referenceMaxNits.isFinite, referenceMaxNits > 0 else {
            return min(100.0, max(0.0, clampedBrightness / sdrMax * 100.0))
        }
        let nits = (clampedBrightness / 100.0) * displayMaxNits
        return min(100.0, max(0.0, nits / referenceMaxNits * 100.0))
    }

    /// Maps target luminance onto a pure software-gamma display whose luminance scales roughly with factor^2.
    public static func softwareTargetBrightness(
        combined: Double,
        maxBrightness: Double,
        displayMaxNits: Double?,
        referenceMaxNits: Double?
    ) -> Double {
        guard maxBrightness.isFinite, maxBrightness > 0, combined.isFinite else { return 0 }
        let sdrMax = min(maxBrightness, 100.0)
        if let displayMaxNits, displayMaxNits.isFinite, displayMaxNits > 0,
           let referenceMaxNits, referenceMaxNits.isFinite, referenceMaxNits > 0 {
            let fraction = targetNits(combined: combined, referenceMaxNits: referenceMaxNits) / displayMaxNits
            return min(sdrMax, max(0.0, sqrt(min(1.0, max(0.0, fraction))) * 100.0))
        }
        let proportional = min(1.0, max(0.0, combined / 100.0))
        return min(sdrMax, max(0.0, sqrt(proportional) * sdrMax))
    }

    public static func softwareControlValue(
        brightness: Double,
        displayMaxNits: Double?,
        referenceMaxNits: Double?
    ) -> Double {
        guard brightness.isFinite else { return 0 }
        let factor = min(1.0, max(0.0, brightness / 100.0))
        guard let displayMaxNits, displayMaxNits.isFinite, displayMaxNits > 0,
              let referenceMaxNits, referenceMaxNits.isFinite, referenceMaxNits > 0 else {
            return factor * factor * 100.0
        }
        let nits = factor * factor * displayMaxNits
        return min(100.0, max(0.0, nits / referenceMaxNits * 100.0))
    }

    public static func builtinLinearTarget(
        combined: Double,
        referenceMaxNits: Double,
        builtinMaxNits: Double,
        adjustment: Double
    ) -> Double {
        guard builtinMaxNits.isFinite, builtinMaxNits > 0 else { return 0 }
        let safeAdjustment = clampBuiltinAdjustment(adjustment)
        let nits = targetNits(combined: combined, referenceMaxNits: referenceMaxNits) * safeAdjustment
        return min(1.0, max(0.0, nits / builtinMaxNits))
    }

    public static func estimatedBuiltinPercent(forLinear linear: Double) -> Double {
        guard linear.isFinite else { return 0 }
        return sqrt(min(1.0, max(0.0, linear))) * 100.0
    }

    public static func externalBrightnessMatchingBuiltin(
        builtinLinear: Double,
        builtinMaxNits: Double,
        externalMaxNits: Double,
        builtinAdjustment: Double,
        softwareRoute: Bool = false
    ) -> Double {
        guard builtinLinear.isFinite,
              builtinMaxNits.isFinite, builtinMaxNits > 0,
              externalMaxNits.isFinite, externalMaxNits > 0 else {
            return 0
        }
        let safeAdjustment = clampBuiltinAdjustment(builtinAdjustment)
        let externalNits = max(0.0, builtinLinear) * builtinMaxNits / safeAdjustment
        let fraction = min(1.0, max(0.0, externalNits / externalMaxNits))
        if softwareRoute {
            return sqrt(fraction) * 100.0
        }
        return fraction * 100.0
    }

    public static func referenceDisplays(in states: [DisplayState]) -> [DisplayState] {
        let externals = states.filter { !$0.isBuiltin }
        return externals.isEmpty ? states : externals
    }

    public static func referenceMaxNits(
        for states: [DisplayState],
        matchByLuminance: Bool
    ) -> Double? {
        guard matchByLuminance else { return nil }
        let values = referenceDisplays(in: states)
            .compactMap(\.nominalMaxNits)
            .filter { $0.isFinite && $0 > 0 }
        guard !values.isEmpty else { return nil }
        return values.reduce(0.0, +) / Double(values.count)
    }

    public static func groupControlValue(
        for states: [DisplayState],
        matchByLuminance: Bool
    ) -> Double {
        let refs = referenceDisplays(in: states)
        guard !refs.isEmpty else { return 50.0 }
        let refNits = referenceMaxNits(for: states, matchByLuminance: matchByLuminance)
        let total = refs.reduce(0.0) { sum, state in
            if matchByLuminance && state.usesGammaCurve {
                return sum + softwareControlValue(
                    brightness: state.brightness,
                    displayMaxNits: state.nominalMaxNits,
                    referenceMaxNits: refNits
                )
            }
            return sum + controlValue(
                brightness: state.brightness,
                maxBrightness: state.maxBrightness,
                displayMaxNits: state.nominalMaxNits,
                referenceMaxNits: refNits
            )
        }
        return min(100.0, max(0.0, total / Double(refs.count)))
    }

    public static func groupTarget(
        combined: Double,
        for state: DisplayState,
        referenceMaxNits: Double?,
        matchByLuminance: Bool,
        builtinAdjustment: Double,
        supportsBuiltinLinear: Bool
    ) -> DisplayTarget {
        if state.isBuiltin {
            if matchByLuminance,
               supportsBuiltinLinear,
               let ref = referenceMaxNits,
               let builtinNits = state.nominalMaxNits,
               builtinNits.isFinite, builtinNits > 0 {
                return .builtinLinear(
                    builtinLinearTarget(
                        combined: combined,
                        referenceMaxNits: ref,
                        builtinMaxNits: builtinNits,
                        adjustment: builtinAdjustment
                    )
                )
            }
            return .brightness(
                targetBrightness(
                    combined: combined,
                    maxBrightness: state.maxBrightness,
                    displayMaxNits: nil,
                    referenceMaxNits: nil
                )
            )
        }

        if matchByLuminance && state.usesGammaCurve {
            return .brightness(
                softwareTargetBrightness(
                    combined: combined,
                    maxBrightness: state.maxBrightness,
                    displayMaxNits: state.nominalMaxNits,
                    referenceMaxNits: referenceMaxNits
                )
            )
        }
        return .brightness(
            targetBrightness(
                combined: combined,
                maxBrightness: state.maxBrightness,
                displayMaxNits: state.nominalMaxNits,
                referenceMaxNits: referenceMaxNits
            )
        )
    }
}
