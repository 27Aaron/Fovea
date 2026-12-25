import Foundation
import CoreGraphics
import IOKit
import IOKit.graphics
import os.log
import CFoveaBridge

private let _dsGetBrightness = privateSymbol(
    PrivateFramework.displayServices,
    "DisplayServicesGetBrightness",
    as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self
)

private let _dsSetBrightness = privateSymbol(
    PrivateFramework.displayServices,
    "DisplayServicesSetBrightness",
    as: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self
)

private let _dsCanChangeBrightness = privateSymbol(
    PrivateFramework.displayServices,
    "DisplayServicesCanChangeBrightness",
    as: (@convention(c) (CGDirectDisplayID) -> Bool).self
)

private let _dsGetLinearBrightness = privateSymbol(
    PrivateFramework.displayServices,
    "DisplayServicesGetLinearBrightness",
    as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self
)

private let _dsSetLinearBrightness = privateSymbol(
    PrivateFramework.displayServices,
    "DisplayServicesSetLinearBrightness",
    as: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self
)

private typealias DSBrightnessChangeCallback = @convention(c) (
    UnsafeMutableRawPointer?,
    CGDirectDisplayID,
    UnsafeMutableRawPointer?,
    UnsafeRawPointer?,
    UnsafeRawPointer?
) -> Void

private let _dsRegisterBrightnessChange = privateSymbol(
    PrivateFramework.displayServices,
    "DisplayServicesRegisterForBrightnessChangeNotifications",
    as: (@convention(c) (CGDirectDisplayID, UInt32, DSBrightnessChangeCallback) -> Int32).self
)

private let _dsUnregisterBrightnessChange = privateSymbol(
    PrivateFramework.displayServices,
    "DisplayServicesUnregisterForBrightnessChangeNotifications",
    as: (@convention(c) (CGDirectDisplayID, UInt32) -> Int32).self
)

private func _foveaNativeBrightnessChanged(
    _ passthrough: UnsafeMutableRawPointer?,
    _ displayID: CGDirectDisplayID,
    _ name: UnsafeMutableRawPointer?,
    _ sender: UnsafeRawPointer?,
    _ info: UnsafeRawPointer?
) {
    guard let getBrightness = _dsGetBrightness else { return }
    var level: Float = 0
    guard getBrightness(displayID, &level) == 0 else { return }
    let percent = Int((Double(level) * 100.0).rounded())
    Task { @MainActor in
        BrightnessService.shared.handleNativeBrightnessCallback(displayID: displayID, percent: percent)
    }
}

public enum BrightnessMath {
    public static let standardStops: [Int] = [
        0, 6, 13, 19, 25, 31, 38, 44, 50, 56, 63, 69, 75, 81, 88, 94, 100
    ]

    public static let standardStepExact: Double = 6.25
    public static let fineStepExact: Double = 1.5625
    public static let fineStepPercent: Int = 2
    public static let subZeroStandardStep: Double = 0.15
    public static let subZeroFineStep: Double = 0.04

    /// Quantized 16-pip (`6.25%`) and 64-pip (`1.5625%`) step matching macOS native HUD ticks.
    public static func exactStepDouble(
        from current: Double,
        up: Bool,
        fine: Bool,
        maxBrightness: Double = 100.0
    ) -> Double {
        let ceiling = max(100.0, min(200.0, maxBrightness))
        let clamped = min(ceiling, max(0.0, current))
        let step = fine ? fineStepExact : standardStepExact
        let epsilon = 0.01
        if up {
            let index = floor((clamped + epsilon) / step) + 1.0
            return min(ceiling, index * step)
        } else {
            let index = ceil((clamped - epsilon) / step) - 1.0
            return max(0.0, index * step)
        }
    }

    public static func ddcRawValue(forPercent percent: Int, maxValue: UInt16) -> UInt16 {
        let clamped = min(100, max(0, percent))
        let effectiveMax = maxValue > 0 ? maxValue : 100
        return UInt16((Double(clamped) / 100.0 * Double(effectiveMax)).rounded())
    }

    public static func percent(fromDDCRaw current: UInt16, maxValue: UInt16) -> Int {
        guard maxValue > 0 else { return 0 }
        let ratio = min(1.0, max(0.0, Double(current) / Double(maxValue)))
        return Int((ratio * 100.0).rounded())
    }

    public static func nextStep(from current: Int, up: Bool, fine: Bool, maxBrightness: Int = 100) -> Int {
        let ceiling = max(100, min(200, maxBrightness))
        let clamped = min(ceiling, max(0, current))
        if fine {
            return min(ceiling, max(0, clamped + (up ? fineStepPercent : -fineStepPercent)))
        }
        if clamped > 100 || (up && clamped == 100 && ceiling > 100) {
            let boostStops = stride(from: 100, through: ceiling, by: 6).map { $0 } + [ceiling]
            if up {
                return boostStops.first(where: { $0 > clamped }) ?? ceiling
            } else {
                return boostStops.last(where: { $0 < clamped }) ?? 100
            }
        }
        if up {
            return standardStops.first(where: { $0 > clamped }) ?? 100
        } else {
            return standardStops.last(where: { $0 < clamped }) ?? 0
        }
    }

    public struct StepResult: Equatable, Sendable {
        public let brightness: Int
        public let softwareDimmingFactor: Double
        public let isSubZeroActive: Bool

        public init(brightness: Int, softwareDimmingFactor: Double, isSubZeroActive: Bool) {
            self.brightness = brightness
            self.softwareDimmingFactor = softwareDimmingFactor
            self.isSubZeroActive = isSubZeroActive
        }
    }

    /// Steps hardware brightness (including EDR boost above 100%) and, when `allowSubZero` is true, gamma dimming below 0%.
    public static func stepCombined(
        brightness: Int,
        softwareDimmingFactor: Double,
        up: Bool,
        fine: Bool,
        allowSubZero: Bool,
        maxBrightness: Int = 100
    ) -> StepResult {
        let ceiling = max(100, min(200, maxBrightness))
        let clampedBrightness = min(ceiling, max(0, brightness))
        let clampedFactor = GammaService.clampFactor(softwareDimmingFactor)
        let dimStep = fine ? subZeroFineStep : subZeroStandardStep

        if allowSubZero {
            if !up && clampedBrightness == 0 {
                let nextFactor = GammaService.clampFactor(clampedFactor - dimStep)
                return StepResult(
                    brightness: 0,
                    softwareDimmingFactor: nextFactor,
                    isSubZeroActive: nextFactor < 0.999
                )
            }
            if up && clampedFactor < 0.999 {
                let nextFactor = GammaService.clampFactor(clampedFactor + dimStep)
                let stillSubZero = nextFactor < 0.999
                return StepResult(
                    brightness: 0,
                    softwareDimmingFactor: stillSubZero ? nextFactor : 1.0,
                    isSubZeroActive: stillSubZero
                )
            }
        }

        let nextBrightness = nextStep(from: clampedBrightness, up: up, fine: fine, maxBrightness: ceiling)
        return StepResult(
            brightness: nextBrightness,
            softwareDimmingFactor: 1.0,
            isSubZeroActive: false
        )
    }

    /// Smoothly blends software gamma below 15% DDC brightness so 0% hardware output feels genuinely dim.
    public static func lowEndBlendGammaFactor(forHardwarePercent percent: Double) -> Double {
        let threshold = 15.0
        guard percent < threshold else { return 1.0 }
        let ratio = min(1.0, max(0.0, percent / threshold))
        return 0.65 + (0.35 * ratio)
    }

    public static func combinedLuminance(
        hardwarePercent: Int,
        softwareDimmingFactor: Double
    ) -> Double {
        let hw = Double(min(100, max(0, hardwarePercent))) / 100.0
        let dim = GammaService.clampFactor(softwareDimmingFactor)
        return hw * dim
    }
}

public final class BrightnessService: @unchecked Sendable {
    public static let shared = BrightnessService()

    private let ioQueue = DispatchQueue(label: "com.fovea.app.brightness", qos: .userInitiated)
    private static nonisolated(unsafe) let ioDisplayBrightnessKey = "brightness" as CFString

    // MCCS requires >= 50ms between DDC writes to one display.
    private let minDDCWriteInterval: TimeInterval = 0.05

    private struct PendingDDCTarget {
        let percent: Int
        let token: DDCOperationGeneration.Token
    }

    private let ddcLock = NSLock()
    private var ddcAvailable: [CGDirectDisplayID: Bool] = [:]
    private var ddcMaxBrightness: [CGDirectDisplayID: UInt16] = [:]
    private var ddcFailStreak: [CGDirectDisplayID: Int] = [:]
    private var pendingDDCTarget: [CGDirectDisplayID: PendingDDCTarget] = [:]
    private var ddcPumpActive: Set<CGDirectDisplayID> = []
    private var lastDDCWriteInstant: [CGDirectDisplayID: DispatchTime] = [:]
    private var operationGeneration = DDCOperationGeneration()

    @MainActor
    private var observedNativeDisplayIDs: Set<CGDirectDisplayID> = []

    @MainActor
    private var hdrDimmedDisplays: Set<CGDirectDisplayID> = []

    @MainActor
    private var hdrNativeDisplays: Set<CGDirectDisplayID> = []

    @MainActor
    private var ddcPreviewDisplays: Set<CGDirectDisplayID> = []

    @MainActor
    private var animators: [CGDirectDisplayID: BrightnessAnimator] = [:]

    @MainActor
    private var liveAnimationValue: [CGDirectDisplayID: Double] = [:]

    @MainActor
    internal var displayLookup: ((CGDirectDisplayID) -> DisplayInfo?)?

    private init() {}

    /// Includes built-in panels and Apple external displays.
    public static func hasNativeBrightness(for displayID: CGDirectDisplayID) -> Bool {
        if CGHelpers.isBuiltin(displayID) {
            return true
        }
        guard CGHelpers.isAppleVendor(displayID),
              _dsCanChangeBrightness?(displayID) == true else {
            return false
        }
        return true
    }

    /// Cached DDC availability (`nil` until first read or write settles).
    public func isDDCAvailable(for displayID: CGDirectDisplayID) -> Bool? {
        ddcLock.withLock { ddcAvailable[displayID] }
    }

    public var supportsLinearBrightness: Bool {
        _dsGetLinearBrightness != nil && _dsSetLinearBrightness != nil
    }

    /// Reads native linear luminance (`0.0...1.0`), safe to call off-main.
    public func linearBrightness(for displayID: CGDirectDisplayID) -> Double? {
        guard let getLinear = _dsGetLinearBrightness else { return nil }
        var value: Float = 0
        guard getLinear(displayID, &value) == 0 else { return nil }
        return min(1.0, max(0.0, Double(value)))
    }

    @MainActor
    public func setBuiltinLinearBrightness(_ linear: Double, for display: DisplayInfo) {
        let clamped = min(1.0, max(0.0, linear))
        let displayID = display.displayID
        cancelAnimation(for: displayID)
        applyBuiltinLinearStep(clamped, for: display, persistSoftware: true)
    }

    @MainActor
    public func setBuiltinLinearBrightnessSmooth(
        _ targetLinear: Double,
        for display: DisplayInfo,
        duration: TimeInterval = 0.20
    ) {
        let clampedTarget = min(1.0, max(0.0, targetLinear))
        let displayID = display.displayID
        let start = linearBrightness(for: displayID) ?? pow(Double(min(100, display.brightness)) / 100.0, 2.0)

        guard AppSettings.shared.smoothBrightnessChanges,
              abs(clampedTarget - start) > 0.005,
              duration > 0 else {
            setBuiltinLinearBrightness(clampedTarget, for: display)
            return
        }

        let animator = animators[displayID] ?? BrightnessAnimator()
        animators[displayID] = animator
        let steps = max(8, Int((duration / 0.012).rounded()))
        let estimatedTargetPct = CombinedBrightnessMath.estimatedBuiltinPercent(forLinear: clampedTarget)
        animator.animate(
            from: start,
            to: clampedTarget,
            reportedTarget: estimatedTargetPct,
            steps: steps,
            duration: duration
        ) { [weak self, weak display] currentLinear, isLast in
            guard let self, let display else { return }
            self.applyBuiltinLinearStep(currentLinear, for: display, persistSoftware: isLast)
        }
    }

    @MainActor
    private func applyBuiltinLinearStep(
        _ linear: Double,
        for display: DisplayInfo,
        persistSoftware: Bool
    ) {
        let clamped = min(1.0, max(0.0, linear))
        let displayID = display.displayID
        display.brightnessControlMode = .native
        _ = ddcLock.withLock { operationGeneration.nextRequest(for: displayID) }
        if clamped > 0.001 && display.softwareDimmingFactor < 0.999 {
            GammaService.shared.setDimmingFactor(1.0, for: display, persist: persistSoftware)
        }
        let estimated = Int(CombinedBrightnessMath.estimatedBuiltinPercent(forLinear: clamped).rounded())
        display.brightness = estimated
        if display.maxBrightness > 100 {
            BrightnessBoostService.shared.syncOverlay(for: display)
        }
        ioQueue.async { [weak self, weak display] in
            if let setLinear = _dsSetLinearBrightness, setLinear(displayID, Float(clamped)) == 0 {
                if let actual = self?.readNativeBrightnessSync(for: displayID) {
                    Task { @MainActor in
                        display?.brightness = actual
                    }
                }
            } else {
                self?.writeNativeBrightnessSync(Float(estimated) / 100.0, for: displayID)
            }
        }
    }

    @MainActor
    public func isUsingSoftwareRoute(for display: DisplayInfo) -> Bool {
        resolvedRoute(for: display) == .software || resolvedRoute(for: display) == .hdrSoftware
    }

    @MainActor
    public func resolvedRoute(for display: DisplayInfo) -> BrightnessRoutePolicy.ResolvedRoute {
        let displayID = display.displayID
        let cachedDDC = ddcLock.withLock { ddcAvailable[displayID] }
        let hdrActive = hdrNativeDisplays.contains(displayID) || hdrDimmedDisplays.contains(displayID)
        let canNative = hdrNativeDisplays.contains(displayID)
        return BrightnessRoutePolicy.resolve(
            isBuiltin: display.isBuiltin,
            isAppleNativeDisplay: display.isAppleNativeDisplay,
            isVirtual: display.isVirtual,
            ddcDisabledByUser: display.ddcDisabledByUser,
            brightnessSoftwareForced: display.brightnessSoftwareForcedByUser,
            isHDRActive: hdrActive,
            canUseNativeBrightness: canNative,
            ddcAvailable: cachedDDC
        )
    }

    @MainActor
    public func setHDRBrightnessRouting(_ hdrActive: Bool, for display: DisplayInfo) {
        let displayID = display.displayID
        guard !display.isBuiltin, !display.isAppleNativeDisplay, !display.isVirtual else { return }

        if hdrActive {
            let canNative = (_dsCanChangeBrightness?(displayID) == true)
            if canNative {
                let wasDimmed = hdrDimmedDisplays.remove(displayID) != nil
                let newlyNative = hdrNativeDisplays.insert(displayID).inserted
                if wasDimmed || display.softwareDimmingFactor < 0.999 {
                    GammaService.shared.setDimmingFactor(1.0, for: display, persist: false)
                }
                display.brightnessControlMode = .native
                if newlyNative {
                    if let register = _dsRegisterBrightnessChange,
                       observedNativeDisplayIDs.insert(displayID).inserted {
                        _ = register(displayID, displayID, _foveaNativeBrightnessChanged)
                    }
                    refreshBrightness(for: display)
                }
            } else {
                let wasNative = hdrNativeDisplays.remove(displayID) != nil
                let newlyDimmed = hdrDimmedDisplays.insert(displayID).inserted
                if wasNative, observedNativeDisplayIDs.remove(displayID) != nil {
                    _ = _dsUnregisterBrightnessChange?(displayID, displayID)
                }
                display.brightnessControlMode = .software
                if newlyDimmed {
                    let factor = GammaService.dimmingFactor(forSoftwareBrightnessPercent: Double(display.brightness))
                    GammaService.shared.setDimmingFactor(factor, for: display, persist: false)
                }
            }
        } else {
            let wasDimmed = hdrDimmedDisplays.remove(displayID) != nil
            let wasNative = hdrNativeDisplays.remove(displayID) != nil
            guard wasDimmed || wasNative else { return }
            if wasNative, observedNativeDisplayIDs.remove(displayID) != nil {
                _ = _dsUnregisterBrightnessChange?(displayID, displayID)
            }
            if wasDimmed && !display.ddcDisabledByUser && !display.brightnessSoftwareForcedByUser {
                GammaService.shared.setDimmingFactor(1.0, for: display, persist: true)
            }
            let nextRoute = resolvedRoute(for: display)
            display.brightnessControlMode = (nextRoute == .software) ? .software : .ddc
            refreshBrightness(for: display)
        }
    }

    @MainActor
    public func setBrightnessSoftwareForced(_ forced: Bool, for display: DisplayInfo) {
        let id = display.displayID
        AppSettings.shared.setBrightnessSoftwareForced(forced, for: display.displayUUID)
        display.brightnessSoftwareForcedByUser = forced
        cancelAnimation(for: id)

        guard !display.isBuiltin, !display.isAppleNativeDisplay, !display.isVirtual else { return }
        if hdrNativeDisplays.contains(id) || hdrDimmedDisplays.contains(id) {
            return
        }

        if forced {
            display.brightnessControlMode = .software
            let factor = GammaService.dimmingFactor(forSoftwareBrightnessPercent: Double(display.brightness))
            GammaService.shared.setDimmingFactor(factor, for: display, persist: true)
        } else if !display.ddcDisabledByUser {
            DDCService.shared.clearDeafWrites(for: id)
            ddcLock.withLock {
                ddcAvailable.removeValue(forKey: id)
                ddcFailStreak.removeValue(forKey: id)
            }
            GammaService.shared.setDimmingFactor(1.0, for: display, persist: true)
            display.brightnessControlMode = .ddc
            refreshBrightness(for: display)
        }
    }

    @MainActor
    public func startObservingNativeBrightness(for displays: [DisplayInfo]) {
        guard let register = _dsRegisterBrightnessChange,
              let unregister = _dsUnregisterBrightnessChange else {
            return
        }
        let wanted = Set(
            displays
                .filter { $0.isBuiltin || $0.isAppleNativeDisplay || hdrNativeDisplays.contains($0.displayID) }
                .map(\.displayID)
        )
        for removed in observedNativeDisplayIDs.subtracting(wanted) {
            _ = unregister(removed, removed)
        }
        for added in wanted.subtracting(observedNativeDisplayIDs) {
            _ = register(added, added, _foveaNativeBrightnessChanged)
        }
        observedNativeDisplayIDs = wanted
    }

    @MainActor
    public func stopObservingAllNativeBrightness() {
        guard let unregister = _dsUnregisterBrightnessChange else {
            observedNativeDisplayIDs.removeAll()
            return
        }
        for id in observedNativeDisplayIDs {
            _ = unregister(id, id)
        }
        observedNativeDisplayIDs.removeAll()
    }

    @MainActor
    internal func handleNativeBrightnessCallback(displayID: CGDirectDisplayID, percent: Int) {
        guard let display = displayLookup?(displayID) else { return }
        let clamped = min(100, max(0, percent))
        // Keep boosted level intact when hardware stays pinned at 100% under EDR boost.
        if display.brightness > 100 && clamped == 100 {
            return
        }
        if display.brightness != clamped {
            display.brightness = clamped
            if display.maxBrightness > 100 {
                BrightnessBoostService.shared.syncOverlay(for: display)
            }
        }
        if display.isBuiltin {
            DisplayNotifications.postBuiltinBrightnessDidChange(
                displayID: displayID,
                percent: Double(clamped)
            )
        }
    }

    @MainActor
    public func refreshBrightness(for display: DisplayInfo) {
        let displayID = display.displayID
        let route = resolvedRoute(for: display)

        if route == .native || route == .hdrNative {
            display.brightnessControlMode = .native
            let token = ddcLock.withLock { operationGeneration.nextRequest(for: displayID) }
            ioQueue.async { [weak self] in
                guard let self, let value = self.readNativeBrightnessSync(for: displayID) else { return }
                let stillLatest = self.ddcLock.withLock {
                    self.operationGeneration.isLatestRequest(token, for: displayID)
                }
                guard stillLatest else { return }
                Task { @MainActor in
                    let confirmed = self.ddcLock.withLock {
                        self.operationGeneration.isLatestRequest(token, for: displayID)
                    }
                    guard confirmed else { return }
                    display.brightness = value
                }
            }
            return
        }

        if route == .hdrSoftware {
            display.brightnessControlMode = .software
            return
        }

        if display.isVirtual || display.ddcDisabledByUser || display.brightnessSoftwareForcedByUser {
            display.brightnessControlMode = .software
            let savedFactor = AppSettings.shared.softwareDimmingFactor(for: display.displayUUID)
            display.softwareDimmingFactor = savedFactor
            display.brightness = GammaService.softwareBrightnessPercent(forDimmingFactor: savedFactor)
            return
        }

        let knownUnavailable: Bool = ddcLock.withLock { ddcAvailable[displayID] == false }
        if knownUnavailable {
            display.brightnessControlMode = .software
            return
        }

        let readToken = ddcLock.withLock { operationGeneration.currentToken(for: displayID) }
        DDCService.shared.readAsync(displayID: displayID, command: DDCService.brightnessVCP) { [weak self] reply in
            guard let self, let reply, reply.max > 0 else { return }
            let percent = BrightnessMath.percent(fromDDCRaw: reply.current, maxValue: reply.max)
            let accepted: Bool = self.ddcLock.withLock {
                guard self.operationGeneration.isCurrentTopology(readToken, for: displayID) else {
                    return false
                }
                self.ddcAvailable[displayID] = true
                self.ddcMaxBrightness[displayID] = reply.max
                return true
            }
            guard accepted else { return }

            Task { @MainActor in
                let isLatest = self.ddcLock.withLock {
                    self.operationGeneration.isLatestRequest(readToken, for: displayID)
                }
                let currentRoute = self.resolvedRoute(for: display)
                display.performBatchUpdate { d in
                    d.ddcSupported = true
                    if currentRoute == .ddc {
                        d.brightnessControlMode = .ddc
                        if isLatest {
                            d.brightness = percent
                            AppSettings.shared.setSavedLastBrightness(percent, for: d.displayUUID)
                        }
                    }
                }
            }
        }
    }

    @MainActor
    public func inFlightTarget(for displayID: CGDirectDisplayID) -> Double? {
        animators[displayID]?.pendingTarget
    }

    @MainActor
    public func cancelAnimation(for displayID: CGDirectDisplayID) {
        animators[displayID]?.cancel()
        liveAnimationValue.removeValue(forKey: displayID)
    }

    @MainActor
    public func setBrightness(
        _ percent: Int,
        for display: DisplayInfo,
        isAutoAdjust: Bool = false
    ) {
        cancelAnimation(for: display.displayID)
        notifyManualAdjustmentIfNeeded(Double(percent), for: display, isAutoAdjust: isAutoAdjust)
        applyBrightnessStep(Double(percent), for: display, persistSoftware: true)
    }

    /// Glides brightness smoothly when enabled; falls back to an immediate write when disabled.
    @MainActor
    public func setBrightnessSmooth(
        _ percent: Double,
        for display: DisplayInfo,
        duration: TimeInterval = 0.22,
        isAutoAdjust: Bool = false
    ) {
        let maxLevel = Double(display.maxBrightness)
        let clampedTarget = min(maxLevel, max(0.0, percent))
        let displayID = display.displayID
        let start = liveAnimationValue[displayID] ?? Double(display.brightness)

        guard AppSettings.shared.smoothBrightnessChanges,
              abs(clampedTarget - start) > 0.5,
              duration > 0 else {
            setBrightness(Int(clampedTarget.rounded()), for: display, isAutoAdjust: isAutoAdjust)
            return
        }

        notifyManualAdjustmentIfNeeded(clampedTarget, for: display, isAutoAdjust: isAutoAdjust)

        let animator = animators[displayID] ?? BrightnessAnimator()
        animators[displayID] = animator
        let steps = max(8, Int((duration / 0.012).rounded()))
        var lastDDCWritten: Int? = nil

        animator.animate(
            from: start,
            to: clampedTarget,
            reportedTarget: clampedTarget,
            steps: steps,
            duration: duration
        ) { [weak self, weak display] current, isLast in
            guard let self, let display else { return }
            if isLast {
                self.liveAnimationValue.removeValue(forKey: displayID)
            } else {
                self.liveAnimationValue[displayID] = current
            }
            self.applyBrightnessStep(
                current,
                for: display,
                persistSoftware: isLast,
                skipDuplicateDDC: &lastDDCWritten
            )
        }
    }

    @MainActor
    private func notifyManualAdjustmentIfNeeded(
        _ targetPercent: Double,
        for display: DisplayInfo,
        isAutoAdjust: Bool
    ) {
        guard !isAutoAdjust else { return }
        let clamped = min(Double(display.maxBrightness), max(0.0, targetPercent))
        if display.isBuiltin {
            DisplayNotifications.postBuiltinBrightnessManualAdjust(
                displayID: display.displayID,
                value: clamped
            )
        } else if !display.isVirtual {
            DisplayNotifications.postExternalBrightnessManualAdjust(
                displayID: display.displayID,
                value: clamped
            )
        }
    }

    @MainActor
    private func applyBrightnessStep(
        _ rawPercent: Double,
        for display: DisplayInfo,
        persistSoftware: Bool
    ) {
        var unusedLastDDC: Int? = nil
        applyBrightnessStep(
            rawPercent,
            for: display,
            persistSoftware: persistSoftware,
            skipDuplicateDDC: &unusedLastDDC
        )
    }

    @MainActor
    private func applyBrightnessStep(
        _ rawPercent: Double,
        for display: DisplayInfo,
        persistSoftware: Bool,
        skipDuplicateDDC: inout Int?
    ) {
        let maxLevel = Double(display.maxBrightness)
        let clampedDouble = min(maxLevel, max(0.0, rawPercent))
        let clamped = Int(clampedDouble.rounded())
        let hardwareDouble = min(100.0, clampedDouble)
        let hardwareInt = Int(hardwareDouble.rounded())
        let displayID = display.displayID
        display.brightness = clamped
        if clamped > 0 {
            BrightnessScreenOffController.shared.handleExternalBrightnessChange(
                for: displayID,
                brightness: min(100, clamped)
            )
        }

        let route = resolvedRoute(for: display)

        switch route {
        case .native, .hdrNative:
            display.brightnessControlMode = .native
            _ = ddcLock.withLock { operationGeneration.nextRequest(for: displayID) }
            if clamped > 0 && display.softwareDimmingFactor < 0.999 {
                GammaService.shared.setDimmingFactor(1.0, for: display, persist: persistSoftware)
            }
            let normalized = Float(hardwareDouble / 100.0)
            ioQueue.async { [weak self] in
                self?.writeNativeBrightnessSync(normalized, for: displayID)
            }
            if display.maxBrightness > 100 {
                BrightnessBoostService.shared.syncOverlay(for: display)
            }
            return

        case .hdrSoftware:
            display.brightnessControlMode = .software
            if clampedDouble > 100.0 {
                if display.softwareDimmingFactor < 0.999 {
                    GammaService.shared.setDimmingFactor(1.0, for: display, persist: false)
                }
                BrightnessBoostService.shared.syncOverlay(for: display)
            } else {
                if display.maxBrightness > 100 {
                    BrightnessBoostService.shared.syncOverlay(for: display)
                }
                let factor = GammaService.dimmingFactor(forSoftwareBrightnessPercent: hardwareDouble)
                GammaService.shared.setDimmingFactor(factor, for: display, persist: false)
            }
            return

        case .software:
            display.brightnessControlMode = .software
            let factor = GammaService.dimmingFactor(forSoftwareBrightnessPercent: hardwareDouble)
            GammaService.shared.setDimmingFactor(factor, for: display, persist: persistSoftware)
            if display.maxBrightness > 100 {
                BrightnessBoostService.shared.syncOverlay(for: display)
            }
            return

        case .ddc:
            display.brightnessControlMode = .ddc
            if persistSoftware {
                AppSettings.shared.setSavedLastBrightness(hardwareInt, for: display.displayUUID)
            }
            let ddcKnown = ddcLock.withLock { ddcAvailable[displayID] }
            if ddcKnown == nil {
                // Immediate visual feedback via temporary gamma until the first DDC ACK settles.
                ddcPreviewDisplays.insert(displayID)
                let previewFactor = GammaService.dimmingFactor(forSoftwareBrightnessPercent: hardwareDouble)
                GammaService.shared.setDimmingFactor(previewFactor, for: display, persist: false)
            } else if hardwareDouble < 15.0 && display.softwareDimmingFactor >= 0.64 {
                let blendFactor = BrightnessMath.lowEndBlendGammaFactor(forHardwarePercent: hardwareDouble)
                GammaService.shared.setDimmingFactor(blendFactor, for: display, persist: false)
            } else if clamped > 0 && display.softwareDimmingFactor < 0.999 {
                GammaService.shared.setDimmingFactor(1.0, for: display, persist: persistSoftware)
            }
            if skipDuplicateDDC != hardwareInt {
                skipDuplicateDDC = hardwareInt
                writeDDCBrightnessCoalesced(percent: hardwareInt, for: display)
            }
            if display.maxBrightness > 100 {
                BrightnessBoostService.shared.syncOverlay(for: display)
            }
        }
    }

    @MainActor
    public func setSoftwareDimming(_ factor: Double, for display: DisplayInfo) {
        GammaService.shared.setDimmingFactor(factor, for: display, persist: true)
    }

    @MainActor
    @discardableResult
    public func stepBrightness(
        for display: DisplayInfo,
        up: Bool,
        fine: Bool = false
    ) -> OSDEvent {
        let allowSubZero = AppSettings.shared.allowSubZeroDimming
            && display.brightnessControlMode != .software
        let effectiveBrightness = inFlightTarget(for: display.displayID)
            .map { Int($0.rounded()) } ?? display.brightness
        let stepped = BrightnessMath.stepCombined(
            brightness: effectiveBrightness,
            softwareDimmingFactor: display.softwareDimmingFactor,
            up: up,
            fine: fine,
            allowSubZero: allowSubZero,
            maxBrightness: display.maxBrightness
        )

        if stepped.isSubZeroActive {
            if display.brightness != 0 {
                setBrightness(0, for: display)
            }
            setSoftwareDimming(stepped.softwareDimmingFactor, for: display)
            let normalizedDim = (stepped.softwareDimmingFactor - GammaService.minDimmingFactor)
                / (GammaService.maxDimmingFactor - GammaService.minDimmingFactor)
            return OSDEvent(
                kind: .softwareDimming,
                displayID: display.displayID,
                displayName: display.name,
                value: normalizedDim,
                isMuted: false,
                subtitle: "夜间调光 \(Int((stepped.softwareDimmingFactor * 100.0).rounded()))%"
            )
        }

        if display.softwareDimmingFactor < 0.999 && display.brightnessControlMode != .software {
            setSoftwareDimming(1.0, for: display)
        }
        setBrightnessSmooth(Double(stepped.brightness), for: display, duration: 0.18)
        let isBoosted = stepped.brightness > 100
        let normalizedValue = Double(stepped.brightness) / Double(max(100, display.maxBrightness))
        let subtitle: String?
        if isBoosted {
            subtitle = "超亮 \(stepped.brightness)%"
        } else if display.brightnessControlMode == .software {
            subtitle = "软件调光"
        } else {
            subtitle = nil
        }
        return OSDEvent(
            kind: .brightness,
            displayID: display.displayID,
            displayName: display.name,
            value: normalizedValue,
            isMuted: false,
            subtitle: subtitle
        )
    }

    @MainActor
    public func setDDCDisabled(_ disabled: Bool, for display: DisplayInfo) {
        let id = display.displayID
        AppSettings.shared.setDDCDisabled(disabled, for: display.displayUUID)
        DDCService.shared.setDDCDisabled(disabled, forUUID: display.displayUUID)
        DDCService.shared.clearCache(for: id)
        invalidateTopology(for: [id])

        display.ddcDisabledByUser = disabled
        if disabled {
            display.performBatchUpdate { d in
                d.brightnessControlMode = .software
                d.ddcSupported = false
                d.volumeSupported = false
            }
            let factor = GammaService.dimmingFactor(forSoftwareBrightnessPercent: Double(display.brightness))
            GammaService.shared.setDimmingFactor(factor, for: display, persist: true)
        } else {
            DDCService.shared.clearDeafWrites(for: id)
            GammaService.shared.setDimmingFactor(1.0, for: display, persist: true)
            display.brightnessControlMode = .ddc
            refreshBrightness(for: display)
            VolumeService.shared.refreshVolume(for: display)
            Task { @MainActor in
                await InputSourceService.shared.refreshInputSource(for: display)
            }
        }
    }

    /// Clears volatile DDC state on topology change while keeping persisted preferences.
    @MainActor
    public func invalidateTopology(for displayIDs: Set<CGDirectDisplayID>) {
        for id in displayIDs {
            cancelAnimation(for: id)
        }
        ddcLock.withLock {
            for id in displayIDs {
                operationGeneration.invalidate(displayID: id)
                pendingDDCTarget.removeValue(forKey: id)
                ddcPumpActive.remove(id)
                ddcFailStreak.removeValue(forKey: id)
                lastDDCWriteInstant.removeValue(forKey: id)
                ddcAvailable.removeValue(forKey: id)
                ddcMaxBrightness.removeValue(forKey: id)
            }
        }
    }

    @MainActor
    public func invalidateState(for displayID: CGDirectDisplayID) {
        invalidateTopology(for: [displayID])
        animators.removeValue(forKey: displayID)
        hdrDimmedDisplays.remove(displayID)
        hdrNativeDisplays.remove(displayID)
        ddcPreviewDisplays.remove(displayID)
        if observedNativeDisplayIDs.remove(displayID) != nil {
            _ = _dsUnregisterBrightnessChange?(displayID, displayID)
        }
    }

    @MainActor
    private func writeDDCBrightnessCoalesced(percent: Int, for display: DisplayInfo) {
        let displayID = display.displayID
        let (token, shouldStartPump): (DDCOperationGeneration.Token, Bool) = ddcLock.withLock {
            let tok = operationGeneration.nextRequest(for: displayID)
            pendingDDCTarget[displayID] = PendingDDCTarget(percent: percent, token: tok)
            let alreadyActive = ddcPumpActive.contains(displayID)
            if !alreadyActive {
                ddcPumpActive.insert(displayID)
            }
            return (tok, !alreadyActive)
        }
        if shouldStartPump {
            pumpDDCWrite(for: displayID, topology: token)
        }
    }

    private func pumpDDCWrite(
        for displayID: CGDirectDisplayID,
        topology: DDCOperationGeneration.Token
    ) {
        ddcLock.lock()
        guard operationGeneration.isCurrentTopology(topology, for: displayID) else {
            ddcLock.unlock()
            return
        }
        guard pendingDDCTarget[displayID] != nil else {
            ddcPumpActive.remove(displayID)
            ddcLock.unlock()
            return
        }
        let lastWrite = lastDDCWriteInstant[displayID]
        ddcLock.unlock()

        if let lastWrite {
            let now = DispatchTime.now()
            let elapsed = now.uptimeNanoseconds >= lastWrite.uptimeNanoseconds
                ? Double(now.uptimeNanoseconds - lastWrite.uptimeNanoseconds) / 1_000_000_000.0
                : minDDCWriteInterval
            let remaining = minDDCWriteInterval - elapsed
            if remaining > 0 {
                ioQueue.asyncAfter(deadline: .now() + remaining) { [weak self] in
                    self?.pumpDDCWrite(for: displayID, topology: topology)
                }
                return
            }
        }

        ddcLock.lock()
        guard operationGeneration.isCurrentTopology(topology, for: displayID) else {
            ddcLock.unlock()
            return
        }
        guard let target = pendingDDCTarget.removeValue(forKey: displayID) else {
            ddcPumpActive.remove(displayID)
            ddcLock.unlock()
            return
        }
        lastDDCWriteInstant[displayID] = .now()
        let maxValue = ddcMaxBrightness[displayID] ?? 100
        let rawValue = BrightnessMath.ddcRawValue(forPercent: target.percent, maxValue: maxValue)
        // Enqueue while holding ddcLock so topology invalidation cannot reorder a stale write behind a fresh one.
        DDCService.shared.writeAsync(
            displayID: displayID,
            command: DDCService.brightnessVCP,
            value: rawValue
        ) { [weak self] success in
            guard let self else { return }
            if success {
                self.handleDDCWriteSuccess(target: target, for: displayID)
            } else {
                self.handleDDCWriteFailure(target: target, for: displayID)
            }
        }
        ddcLock.unlock()
    }

    private func handleDDCWriteSuccess(target: PendingDDCTarget, for displayID: CGDirectDisplayID) {
        let shouldUpdateModel: Bool? = ddcLock.withLock {
            guard operationGeneration.isCurrentTopology(target.token, for: displayID) else {
                return nil
            }
            let wasConfirmed = ddcAvailable[displayID] == true
            ddcAvailable[displayID] = true
            ddcFailStreak[displayID] = 0
            return !wasConfirmed
        }
        guard let becameConfirmed = shouldUpdateModel else { return }

        if becameConfirmed {
            FoveaLog.brightness.notice("display \(displayID, privacy: .public): DDC brightness confirmed")
            Task { @MainActor in
                if let display = self.displayLookup?(displayID) {
                    let wasPreviewing = self.ddcPreviewDisplays.remove(displayID) != nil
                    if wasPreviewing {
                        let targetFactor = BrightnessMath.lowEndBlendGammaFactor(
                            forHardwarePercent: Double(min(100, display.brightness))
                        )
                        GammaService.shared.setDimmingFactor(targetFactor, for: display, persist: false)
                    }
                    display.performBatchUpdate { d in
                        d.ddcSupported = true
                        if !d.ddcDisabledByUser {
                            d.brightnessControlMode = .ddc
                        }
                    }
                }
            }
        }
        pumpDDCWrite(for: displayID, topology: target.token)
    }

    private func handleDDCWriteFailure(target: PendingDDCTarget, for displayID: CGDirectDisplayID) {
        enum FailureAction {
            case staleTopology
            case continuePump
            case fallback(PendingDDCTarget)
        }

        let action: FailureAction = ddcLock.withLock {
            guard operationGeneration.isCurrentTopology(target.token, for: displayID) else {
                return .staleTopology
            }
            let streak = (ddcFailStreak[displayID] ?? 0) + 1
            ddcFailStreak[displayID] = streak
            guard streak >= 3 else { return .continuePump }

            ddcAvailable[displayID] = false
            let latest = pendingDDCTarget.removeValue(forKey: displayID) ?? target
            ddcPumpActive.remove(displayID)
            return .fallback(latest)
        }

        let fallback: PendingDDCTarget
        switch action {
        case .staleTopology:
            return
        case .continuePump:
            pumpDDCWrite(for: displayID, topology: target.token)
            return
        case .fallback(let targetToFallback):
            fallback = targetToFallback
        }

        FoveaLog.brightness.notice(
            "display \(displayID, privacy: .public): 3 consecutive DDC brightness writes failed; falling back to software gamma"
        )
        Task { @MainActor in
            let isSoftBlanked = BrightnessScreenOffController.shared.isSoftBlanked(displayID)
            guard let display = self.displayLookup?(displayID) else {
                if !isSoftBlanked {
                    let factor = GammaService.dimmingFactor(forSoftwareBrightnessPercent: Double(fallback.percent))
                    GammaService.shared.applyDimming(factor: factor, for: displayID)
                }
                return
            }
            display.performBatchUpdate { d in
                d.ddcSupported = false
                d.brightnessControlMode = .software
            }
            if !isSoftBlanked {
                let factor = GammaService.dimmingFactor(forSoftwareBrightnessPercent: Double(fallback.percent))
                GammaService.shared.setDimmingFactor(factor, for: display, persist: true)
            }
        }
    }

    private func readNativeBrightnessSync(for displayID: CGDirectDisplayID) -> Int? {
        if let get = _dsGetBrightness {
            var value: Float = 0
            if get(displayID, &value) == 0 {
                return min(100, max(0, Int((Double(value) * 100.0).rounded())))
            }
        }
        guard CGHelpers.isBuiltin(displayID) else { return nil }
        let port = FoveaCGDisplayIOServicePort(displayID)
        if port != MACH_PORT_NULL && port != 0 {
            var value: Float = 0
            if IODisplayGetFloatParameter(port, 0, Self.ioDisplayBrightnessKey, &value) == KERN_SUCCESS {
                return min(100, max(0, Int((Double(value) * 100.0).rounded())))
            }
        }
        return readBuiltinBrightnessViaIODisplayConnect()
    }

    private func writeNativeBrightnessSync(_ normalized: Float, for displayID: CGDirectDisplayID) {
        let clamped = min(1.0, max(0.0, normalized))
        if let set = _dsSetBrightness, set(displayID, clamped) == 0 {
            return
        }
        guard CGHelpers.isBuiltin(displayID) else { return }
        let port = FoveaCGDisplayIOServicePort(displayID)
        if port != MACH_PORT_NULL && port != 0,
           IODisplaySetFloatParameter(port, 0, Self.ioDisplayBrightnessKey, clamped) == KERN_SUCCESS {
            return
        }
        writeBuiltinBrightnessViaIODisplayConnect(clamped)
    }

    /// Third-tier IOKit fallback for legacy Intel Mac built-in panels when DisplayServices and CGDisplayIOServicePort fail.
    private func readBuiltinBrightnessViaIODisplayConnect() -> Int? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IODisplayConnect"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            guard isInternalIODisplayConnect(service) else { continue }
            var value: Float = 0
            if IODisplayGetFloatParameter(service, 0, Self.ioDisplayBrightnessKey, &value) == KERN_SUCCESS {
                return min(100, max(0, Int((Double(value) * 100.0).rounded())))
            }
        }
        return nil
    }

    private func writeBuiltinBrightnessViaIODisplayConnect(_ normalized: Float) {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IODisplayConnect"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            guard isInternalIODisplayConnect(service) else { continue }
            if IODisplaySetFloatParameter(service, 0, Self.ioDisplayBrightnessKey, normalized) == KERN_SUCCESS {
                return
            }
        }
    }

    private func isInternalIODisplayConnect(_ service: io_service_t) -> Bool {
        var pathBuf = [CChar](repeating: 0, count: 512)
        if IORegistryEntryGetPath(service, kIOServicePlane, &pathBuf) == KERN_SUCCESS {
            let path = String(cString: pathBuf).lowercased()
            if path.contains("external") || path.contains("dispext") || path.contains("hdmi") || path.contains("dp") {
                return false
            }
        }
        return true
    }
}
