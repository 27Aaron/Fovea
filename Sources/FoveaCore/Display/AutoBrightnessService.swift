import Foundation
import CoreGraphics
import IOKit
import IOKit.graphics

private let _autoDSGetBrightness = privateSymbol(
    PrivateFramework.displayServices,
    "DisplayServicesGetBrightness",
    as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self
)

private let _autoCoreDisplayGetBrightness = privateSymbol(
    PrivateFramework.coreDisplay,
    "CoreDisplay_Display_GetUserBrightness",
    as: (@convention(c) (CGDirectDisplayID) -> Double).self
)

public enum AutoBrightnessMath {
    public struct NitsContext: Equatable, Sendable {
        public let builtinLinear: Double
        public let builtinMaxNits: Double
        public let externalMaxNits: Double
        public let builtinAdjustment: Double
        public let softwareRoute: Bool

        public init(
            builtinLinear: Double,
            builtinMaxNits: Double,
            externalMaxNits: Double,
            builtinAdjustment: Double,
            softwareRoute: Bool
        ) {
            self.builtinLinear = builtinLinear
            self.builtinMaxNits = builtinMaxNits
            self.externalMaxNits = externalMaxNits
            self.builtinAdjustment = builtinAdjustment
            self.softwareRoute = softwareRoute
        }
    }

    public static func targetPercent(
        builtinFraction: Double,
        externalMaxBrightness: Double,
        relativeMode: Bool,
        offsetPercent: Double?,
        sensitivity: Double,
        nitsContext: NitsContext?
    ) -> Double {
        let clampedBuiltin = min(1.0, max(0.0, builtinFraction))
        let builtinPercent = clampedBuiltin * 100.0
        let safeMax = max(100.0, externalMaxBrightness)
        let safeSensitivity = sensitivity.isFinite ? min(1.5, max(0.5, sensitivity)) : 1.0

        if relativeMode {
            let offset = offsetPercent ?? 0.0
            return min(safeMax, max(0.0, builtinPercent + offset))
        }

        if let nits = nitsContext {
            let matched = CombinedBrightnessMath.externalBrightnessMatchingBuiltin(
                builtinLinear: nits.builtinLinear,
                builtinMaxNits: nits.builtinMaxNits,
                externalMaxNits: nits.externalMaxNits,
                builtinAdjustment: nits.builtinAdjustment,
                softwareRoute: nits.softwareRoute
            )
            return min(safeMax, max(0.0, matched * safeSensitivity))
        }

        return min(safeMax, max(0.0, builtinPercent * safeSensitivity))
    }
}

/// Follows built-in panel ambient brightness changes and syncs external displays smoothly.
@MainActor
public final class AutoBrightnessService {
    public static let shared = AutoBrightnessService()

    private let pollingInterval: TimeInterval = 2.0
    private let manualCooldownSeconds: TimeInterval = 30.0
    private let minChangeDelta: Double = 0.02

    private var isRunning = false
    private var lastRelativeMode: Bool = true
    private var lastAppliedBuiltin: Double = -1.0
    private var offsets: [CGDirectDisplayID: Double] = [:]
    private var needsRebaseline = false
    private var lastExternalManualAdjust: Date?
    private var pollingTask: Task<Void, Never>?
    nonisolated(unsafe) private var builtinChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var externalManualObserver: NSObjectProtocol?
    nonisolated(unsafe) private var builtinManualObserver: NSObjectProtocol?

    private init() {}

    deinit {
        pollingTask?.cancel()
        if let obs = builtinChangeObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = externalManualObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = builtinManualObserver { NotificationCenter.default.removeObserver(obs) }
    }

    public func syncWithSettings() {
        let settings = AppSettings.shared
        let enabled = settings.autoBrightnessEnabled
        let relative = settings.autoBrightnessRelativeMode

        if enabled {
            if !isRunning {
                lastRelativeMode = relative
                start()
            } else if relative != lastRelativeMode {
                lastRelativeMode = relative
                if relative {
                    needsRebaseline = true
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let reading = await Task.detached(priority: .utility) {
                        self.readBuiltinBrightness()
                    }.value
                    self.applyBrightness(builtin: reading, force: true)
                }
            }
        } else if isRunning {
            stop()
        }
    }

    public func start() {
        stop()
        isRunning = true
        needsRebaseline = true
        lastAppliedBuiltin = -1.0
        lastExternalManualAdjust = nil

        pollingTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let reading = self.readBuiltinBrightness()
                await self.applyBrightness(builtin: reading, force: false)
                try? await Task.sleep(nanoseconds: UInt64(self.pollingInterval * 1_000_000_000))
            }
        }

        builtinChangeObserver = NotificationCenter.default.addObserver(
            forName: .foveaBuiltinBrightnessDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning else { return }
                    let reading = await Task.detached(priority: .utility) {
                        self.readBuiltinBrightness()
                    }.value
                    self.applyBrightness(builtin: reading, force: false)
                }
            }
        }

        // Synchronous handlers update offsets/rebaseline before ambient notifications run.
        externalManualObserver = NotificationCenter.default.addObserver(
            forName: .foveaExternalBrightnessManualAdjust,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let id = note.userInfo?[DisplayNotificationKey.displayID] as? CGDirectDisplayID,
                  let value = note.userInfo?[DisplayNotificationKey.brightnessValue] as? Double else {
                return
            }
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                self.lastExternalManualAdjust = Date()
                guard AppSettings.shared.autoBrightnessRelativeMode else { return }
                let builtinPct = (self.readBuiltinBrightness() ?? max(0.0, self.lastAppliedBuiltin)) * 100.0
                self.offsets[id] = value - builtinPct
            }
        }

        builtinManualObserver = NotificationCenter.default.addObserver(
            forName: .foveaBuiltinBrightnessManualAdjust,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, AppSettings.shared.autoBrightnessRelativeMode else { return }
                self.needsRebaseline = true
            }
        }
    }

    public func stop() {
        isRunning = false
        pollingTask?.cancel()
        pollingTask = nil
        if let obs = builtinChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            builtinChangeObserver = nil
        }
        if let obs = externalManualObserver {
            NotificationCenter.default.removeObserver(obs)
            externalManualObserver = nil
        }
        if let obs = builtinManualObserver {
            NotificationCenter.default.removeObserver(obs)
            builtinManualObserver = nil
        }
    }

    /// Reads built-in panel brightness (`0.0...1.0`), trusting `0.0` when DisplayServices succeeds.
    public nonisolated func readBuiltinBrightness() -> Double? {
        guard let builtinID = CGHelpers.activeDisplays().first(where: { CGHelpers.isBuiltin($0) }) else {
            return nil
        }
        if let getDS = _autoDSGetBrightness {
            var value: Float = 0
            guard getDS(builtinID, &value) == 0 else { return nil }
            return min(1.0, max(0.0, Double(value)))
        }
        if let getCD = _autoCoreDisplayGetBrightness {
            let value = getCD(builtinID)
            if value > 0 {
                return min(1.0, max(0.0, value))
            }
        }
        return nil
    }

    private func applyBrightness(builtin: Double?, force: Bool) {
        guard isRunning, let builtin else { return }
        guard force || abs(builtin - lastAppliedBuiltin) >= minChangeDelta else { return }

        let settings = AppSettings.shared
        let relativeMode = settings.autoBrightnessRelativeMode
        if !force, !relativeMode, let lastManual = lastExternalManualAdjust,
           Date().timeIntervalSince(lastManual) < manualCooldownSeconds {
            return
        }

        let builtinPct = builtin * 100.0
        let rebaselineNow = relativeMode && needsRebaseline
        needsRebaseline = false

        let displays = DisplayManager.shared.displays
        let builtinDisplay = displays.first(where: { $0.isBuiltin })
        let builtinLinear = builtinDisplay.flatMap {
            BrightnessService.shared.linearBrightness(for: $0.displayID)
        }

        for display in displays where !display.isBuiltin && !display.isVirtual {
            if relativeMode {
                if rebaselineNow || offsets[display.displayID] == nil {
                    offsets[display.displayID] = Double(display.brightness) - builtinPct
                }
            }

            let nitsContext: AutoBrightnessMath.NitsContext?
            if !relativeMode,
               settings.matchBrightnessByLuminance,
               let builtinLinear,
               let builtinMaxNits = builtinDisplay?.nominalMaxNits,
               let externalMaxNits = display.nominalMaxNits {
                nitsContext = AutoBrightnessMath.NitsContext(
                    builtinLinear: builtinLinear,
                    builtinMaxNits: builtinMaxNits,
                    externalMaxNits: externalMaxNits,
                    builtinAdjustment: settings.combinedBuiltinBrightnessFactor,
                    softwareRoute: BrightnessService.shared.isUsingSoftwareRoute(for: display)
                )
            } else {
                nitsContext = nil
            }

            let target = AutoBrightnessMath.targetPercent(
                builtinFraction: builtin,
                externalMaxBrightness: Double(display.maxBrightness),
                relativeMode: relativeMode,
                offsetPercent: offsets[display.displayID],
                sensitivity: settings.autoBrightnessSensitivity,
                nitsContext: nitsContext
            )

            if abs(Double(display.brightness) - target) >= 2.0 {
                BrightnessService.shared.setBrightnessSmooth(
                    target,
                    for: display,
                    duration: 0.4,
                    isAutoAdjust: true
                )
            }
        }

        lastAppliedBuiltin = builtin
    }
}
