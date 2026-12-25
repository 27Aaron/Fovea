import Foundation
import CoreGraphics

@MainActor
public final class CombinedBrightnessService {
    public static let shared = CombinedBrightnessService()

    private init() {}

    public func isLuminanceMatchingActive(for displays: [DisplayInfo]) -> Bool {
        referenceMaxNits(for: displays) != nil
    }

    public func referenceMaxNits(for displays: [DisplayInfo]) -> Double? {
        let physical = displays.filter { !$0.isVirtual }
        guard AppSettings.shared.matchBrightnessByLuminance, physical.count >= 2 else {
            return nil
        }
        let states = makeStates(for: physical)
        return CombinedBrightnessMath.referenceMaxNits(for: states, matchByLuminance: true)
    }

    public func groupControlValue(for displays: [DisplayInfo]) -> Double {
        let physical = displays.filter { !$0.isVirtual }
        guard !physical.isEmpty else { return 50.0 }
        let states = makeStates(for: physical)
        return CombinedBrightnessMath.groupControlValue(
            for: states,
            matchByLuminance: AppSettings.shared.matchBrightnessByLuminance
        )
    }

    public func applyCombinedBrightness(
        _ combined: Double,
        to displays: [DisplayInfo],
        smooth: Bool
    ) {
        let physical = displays.filter { !$0.isVirtual }
        guard !physical.isEmpty else { return }

        let settings = AppSettings.shared
        let matchByLuminance = settings.matchBrightnessByLuminance
        let adjustment = settings.combinedBuiltinBrightnessFactor
        let supportsLinear = BrightnessService.shared.supportsLinearBrightness
        let states = makeStates(for: physical)
        let refNits = CombinedBrightnessMath.referenceMaxNits(
            for: states,
            matchByLuminance: matchByLuminance
        )

        for (display, state) in zip(physical, states) {
            let target = CombinedBrightnessMath.groupTarget(
                combined: combined,
                for: state,
                referenceMaxNits: refNits,
                matchByLuminance: matchByLuminance,
                builtinAdjustment: adjustment,
                supportsBuiltinLinear: supportsLinear
            )

            switch target {
            case .builtinLinear(let linear):
                if smooth {
                    BrightnessService.shared.setBuiltinLinearBrightnessSmooth(
                        linear,
                        for: display,
                        duration: 0.20
                    )
                } else {
                    BrightnessService.shared.setBuiltinLinearBrightness(linear, for: display)
                }
            case .brightness(let percent):
                if smooth {
                    BrightnessService.shared.setBrightnessSmooth(percent, for: display, duration: 0.20)
                } else {
                    BrightnessService.shared.setBrightness(Int(percent.rounded()), for: display)
                }
            }
        }
    }

    private func makeStates(for displays: [DisplayInfo]) -> [CombinedBrightnessMath.DisplayState] {
        let settings = AppSettings.shared
        return displays.map { display in
            CombinedBrightnessMath.DisplayState(
                isBuiltin: display.isBuiltin,
                brightness: Double(display.brightness),
                maxBrightness: Double(display.maxBrightness),
                nominalMaxNits: settings.effectiveMaxNits(for: display)?.nits,
                usesGammaCurve: BrightnessService.shared.isUsingSoftwareRoute(for: display)
            )
        }
    }
}
