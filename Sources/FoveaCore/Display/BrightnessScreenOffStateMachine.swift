import Foundation
import CoreGraphics

public struct BrightnessScreenOffStateMachine: Equatable, Sendable {
    public static let defaultHoldDuration: TimeInterval = 3.0
    public static let wakeBrightnessLevel: Int = 10

    public enum Event: Equatable, Sendable {
        case downPressed(isRepeat: Bool)
        case downReleased
        case upPressed(isRepeat: Bool)
        case upReleased
        case holdTimerCompleted
        case externalBrightnessChanged(Int)
    }

    public enum Action: Equatable, Sendable {
        case none
        case setBrightness(Int, showHUD: Bool)
        case startHoldCountdown(duration: TimeInterval)
        case cancelHoldCountdown(restoreHUDAtOne: Bool)
        case enterScreenOff
    }

    private enum DownSession: Equatable, Sendable {
        case idle
        case dimmingClampedAtOne
        case holdingForScreenOff
        case ignoreUntilRelease
    }

    private enum UpSession: Equatable, Sendable {
        case idle
        case ignoreUntilRelease
    }

    public let holdDuration: TimeInterval
    private var downSession: DownSession = .idle
    private var upSession: UpSession = .idle

    public init(holdDuration: TimeInterval = Self.defaultHoldDuration) {
        self.holdDuration = holdDuration
    }

    public var isHoldingForScreenOff: Bool {
        downSession == .holdingForScreenOff
    }

    public mutating func reset() {
        downSession = .idle
        upSession = .idle
    }

    public mutating func handle(
        _ event: Event,
        currentBrightness: Int,
        isSoftBlanked: Bool = false,
        nextStep: (_ direction: Int, _ isRepeat: Bool) -> Int? = { _, _ in 6 }
    ) -> Action {
        let effectiveCurrent = isSoftBlanked ? 0 : min(max(currentBrightness, 0), 100)

        switch event {
        case .downPressed(let isRepeat):
            return handleDownPressed(isRepeat: isRepeat, current: effectiveCurrent, nextStep: nextStep)

        case .downReleased:
            let wasHolding = (downSession == .holdingForScreenOff)
            downSession = .idle
            return wasHolding ? .cancelHoldCountdown(restoreHUDAtOne: true) : .none

        case .upPressed(let isRepeat):
            return handleUpPressed(isRepeat: isRepeat, current: effectiveCurrent, nextStep: nextStep)

        case .upReleased:
            upSession = .idle
            return .none

        case .holdTimerCompleted:
            guard downSession == .holdingForScreenOff, effectiveCurrent == 1 else {
                return .none
            }
            downSession = .ignoreUntilRelease
            return .enterScreenOff

        case .externalBrightnessChanged:
            if downSession == .holdingForScreenOff {
                downSession = .ignoreUntilRelease
                return .cancelHoldCountdown(restoreHUDAtOne: false)
            }
            return .none
        }
    }

    private mutating func handleDownPressed(
        isRepeat: Bool,
        current: Int,
        nextStep: (_ direction: Int, _ isRepeat: Bool) -> Int?
    ) -> Action {
        if !isRepeat {
            if current == 0 {
                downSession = .ignoreUntilRelease
                return .setBrightness(Self.wakeBrightnessLevel, showHUD: true)
            }
            if current == 1 {
                downSession = .holdingForScreenOff
                return .startHoldCountdown(duration: holdDuration)
            }
            downSession = .dimmingClampedAtOne
            guard let step = nextStep(-1, false), step > 0 else { return .none }
            return .setBrightness(max(1, current - step), showHUD: true)
        }

        switch downSession {
        case .ignoreUntilRelease, .holdingForScreenOff:
            return .none
        case .dimmingClampedAtOne:
            guard current >= 1 else { return .none }
            guard let step = nextStep(-1, true), step > 0 else { return .none }
            return .setBrightness(max(1, current - step), showHUD: true)
        case .idle:
            // Ignore mid-hold repeats that cross onto another display.
            guard current > 1 else { return .none }
            downSession = .dimmingClampedAtOne
            guard let step = nextStep(-1, true), step > 0 else { return .none }
            return .setBrightness(max(1, current - step), showHUD: true)
        }
    }

    private mutating func handleUpPressed(
        isRepeat: Bool,
        current: Int,
        nextStep: (_ direction: Int, _ isRepeat: Bool) -> Int?
    ) -> Action {
        let cancelledHold = (downSession == .holdingForScreenOff)
        if cancelledHold {
            downSession = .ignoreUntilRelease
        }

        if !isRepeat {
            if current == 0 {
                upSession = .ignoreUntilRelease
                return .setBrightness(Self.wakeBrightnessLevel, showHUD: true)
            }
            upSession = .idle
            guard let step = nextStep(1, false), step > 0 else {
                return cancelledHold ? .cancelHoldCountdown(restoreHUDAtOne: true) : .none
            }
            return .setBrightness(min(100, max(1, current + step)), showHUD: true)
        }

        switch upSession {
        case .ignoreUntilRelease:
            return cancelledHold ? .cancelHoldCountdown(restoreHUDAtOne: true) : .none
        case .idle:
            guard current >= 1 else { return .none }
            guard let step = nextStep(1, true), step > 0 else {
                return cancelledHold ? .cancelHoldCountdown(restoreHUDAtOne: true) : .none
            }
            return .setBrightness(min(100, max(1, current + step)), showHUD: true)
        }
    }
}

@MainActor
public final class BrightnessScreenOffController {
    public static let shared = BrightnessScreenOffController()

    private var machines: [CGDirectDisplayID: BrightnessScreenOffStateMachine] = [:]
    private var softBlankedDisplayIDs: Set<CGDirectDisplayID> = []
    private var activeHoldDisplayID: CGDirectDisplayID?
    private var holdStartUptime: TimeInterval = 0
    private var holdDuration: TimeInterval = BrightnessScreenOffStateMachine.defaultHoldDuration
    nonisolated(unsafe) private var holdTickTimer: Timer?

    private init() {}

    deinit {
        holdTickTimer?.invalidate()
    }

    public func isSoftBlanked(_ displayID: CGDirectDisplayID) -> Bool {
        softBlankedDisplayIDs.contains(displayID)
    }

    public func handleBrightnessKeyEvent(_ event: MediaKeyEvent) -> Bool {
        let settings = AppSettings.shared
        guard settings.holdBrightnessDownToBlank, !settings.allowSubZeroDimming else {
            return false
        }
        let cursorDisplay = MediaKeyService.shared.displayUnderMouseCursor()
        if event.phase == .up, (event.code == .brightnessDown || event.code == .brightnessUp) {
            // Deliver key-up to the display with an active hold even if the pointer moved elsewhere.
            if let holdID = activeHoldDisplayID,
               holdID != cursorDisplay?.displayID,
               let holdDisplay = DisplayManager.shared.display(for: holdID) {
                var holdMachine = machines[holdID] ?? BrightnessScreenOffStateMachine()
                let releaseEvent: BrightnessScreenOffStateMachine.Event =
                    (event.code == .brightnessDown) ? .downReleased : .upReleased
                let holdAction = holdMachine.handle(
                    releaseEvent,
                    currentBrightness: holdDisplay.brightness,
                    isSoftBlanked: softBlankedDisplayIDs.contains(holdID)
                )
                machines[holdID] = holdMachine
                execute(action: holdAction, for: holdDisplay, wasBlanked: softBlankedDisplayIDs.contains(holdID))
            } else if activeHoldDisplayID != nil && cursorDisplay == nil {
                if let holdID = activeHoldDisplayID {
                    var holdMachine = machines[holdID] ?? BrightnessScreenOffStateMachine()
                    _ = holdMachine.handle(.downReleased, currentBrightness: 1)
                    machines[holdID] = holdMachine
                }
                cancelActiveHoldTimer()
            }
        }

        guard let display = cursorDisplay,
              !display.isBuiltin,
              !display.isVirtual,
              !display.isAppleNativeDisplay else {
            if event.phase == .up {
                if let holdID = activeHoldDisplayID {
                    var holdMachine = machines[holdID] ?? BrightnessScreenOffStateMachine()
                    _ = holdMachine.handle(.downReleased, currentBrightness: 1)
                    machines[holdID] = holdMachine
                }
                cancelActiveHoldTimer()
            }
            return false
        }

        let id = display.displayID
        var machine = machines[id] ?? BrightnessScreenOffStateMachine()
        let fine = event.modifiers.contains([.option, .shift])

        let smEvent: BrightnessScreenOffStateMachine.Event
        switch (event.code, event.phase) {
        case (.brightnessDown, .down):
            smEvent = .downPressed(isRepeat: event.isRepeat)
        case (.brightnessDown, .up):
            smEvent = .downReleased
        case (.brightnessUp, .down):
            smEvent = .upPressed(isRepeat: event.isRepeat)
        case (.brightnessUp, .up):
            smEvent = .upReleased
        default:
            return false
        }

        let wasBlanked = softBlankedDisplayIDs.contains(id)
        let effectiveBrightness = BrightnessService.shared.inFlightTarget(for: id)
            .map { Int($0.rounded()) } ?? display.brightness
        let action = machine.handle(
            smEvent,
            currentBrightness: effectiveBrightness,
            isSoftBlanked: wasBlanked
        ) { direction, _ in
            if fine {
                return BrightnessMath.fineStepPercent
            }
            let next = BrightnessMath.nextStep(from: effectiveBrightness, up: direction > 0, fine: false)
            return max(1, abs(next - effectiveBrightness))
        }
        machines[id] = machine

        execute(action: action, for: display, wasBlanked: wasBlanked)
        return true
    }

    public func handleExternalBrightnessChange(for displayID: CGDirectDisplayID, brightness: Int) {
        if brightness > 0 && softBlankedDisplayIDs.remove(displayID) != nil {
            if let display = DisplayManager.shared.display(for: displayID) {
                GammaService.shared.setDimmingFactor(1.0, for: display, persist: true)
            } else {
                GammaService.shared.applyDimming(factor: 1.0, for: displayID)
            }
        }
        if var machine = machines[displayID] {
            let action = machine.handle(.externalBrightnessChanged(brightness), currentBrightness: brightness)
            machines[displayID] = machine
            if case .cancelHoldCountdown = action, activeHoldDisplayID == displayID {
                cancelActiveHoldTimer()
            }
        }
    }

    public func invalidate(for displayID: CGDirectDisplayID) {
        machines.removeValue(forKey: displayID)
        softBlankedDisplayIDs.remove(displayID)
        if activeHoldDisplayID == displayID {
            cancelActiveHoldTimer()
        }
    }

    public func restoreAllSoftBlanked() {
        cancelActiveHoldTimer()
        for id in softBlankedDisplayIDs {
            GammaService.shared.applyDimming(factor: 1.0, for: id)
        }
        softBlankedDisplayIDs.removeAll()
        machines.removeAll()
    }

    private func execute(
        action: BrightnessScreenOffStateMachine.Action,
        for display: DisplayInfo,
        wasBlanked: Bool
    ) {
        let id = display.displayID
        switch action {
        case .none:
            return

        case .setBrightness(let level, let showHUD):
            if activeHoldDisplayID == id {
                cancelActiveHoldTimer()
            }
            if wasBlanked {
                softBlankedDisplayIDs.remove(id)
                GammaService.shared.setDimmingFactor(1.0, for: display, persist: true)
            }
            BrightnessService.shared.setBrightnessSmooth(Double(level), for: display, duration: 0.18)
            if showHUD {
                DisplayNotifications.postOSD(
                    OSDEvent(
                        kind: .brightness,
                        displayID: id,
                        displayName: display.name,
                        value: Double(level) / 100.0,
                        subtitle: wasBlanked ? FoveaL10n.trFormat("hud.osd.woken", default: "已唤醒 · %d%%", level) : nil
                    )
                )
            }

        case .startHoldCountdown(let duration):
            startHoldCountdown(for: display, duration: duration)

        case .cancelHoldCountdown(let restoreHUDAtOne):
            if activeHoldDisplayID == id {
                cancelActiveHoldTimer()
            }
            if restoreHUDAtOne {
                DisplayNotifications.postOSD(
                    OSDEvent(
                        kind: .brightness,
                        displayID: id,
                        displayName: display.name,
                        value: 0.01,
                        subtitle: "1%"
                    )
                )
            }

        case .enterScreenOff:
            cancelActiveHoldTimer()
            softBlankedDisplayIDs.insert(id)
            BrightnessService.shared.setBrightness(0, for: display)
            GammaService.shared.applySoftwareBlanking(for: id)
            DisplayNotifications.postOSD(
                OSDEvent(
                    kind: .softwareDimming,
                    displayID: id,
                    displayName: display.name,
                    value: 0.0,
                    subtitle: FoveaL10n.tr("hud.osd.soft_blanked", default: "已熄屏 · 按亮度键唤醒")
                )
            )
            FoveaFileLogger.shared.info("Soft-blanked display \(display.name) (id=\(id)) via 3s hold", category: .display)
        }
    }

    private func startHoldCountdown(for display: DisplayInfo, duration: TimeInterval) {
        cancelActiveHoldTimer()
        activeHoldDisplayID = display.displayID
        holdStartUptime = ProcessInfo.processInfo.systemUptime
        holdDuration = max(0.2, duration)

        postCountdownHUD(for: display, remaining: holdDuration, progress: 0.0)
        holdTickTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickHoldCountdown()
            }
        }
    }

    private func tickHoldCountdown() {
        guard let id = activeHoldDisplayID,
              let display = DisplayManager.shared.display(for: id) else {
            cancelActiveHoldTimer()
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - holdStartUptime
        if elapsed >= holdDuration {
            cancelActiveHoldTimer()
            var machine = machines[id] ?? BrightnessScreenOffStateMachine()
            let action = machine.handle(.holdTimerCompleted, currentBrightness: display.brightness)
            machines[id] = machine
            execute(action: action, for: display, wasBlanked: false)
            return
        }
        let remaining = max(0.1, holdDuration - elapsed)
        let progress = min(1.0, max(0.0, elapsed / holdDuration))
        postCountdownHUD(for: display, remaining: remaining, progress: progress)
    }

    private func postCountdownHUD(for display: DisplayInfo, remaining: TimeInterval, progress: Double) {
        let label = FoveaL10n.trFormat("hud.osd.hold_blank_countdown", default: "按住熄屏 %.1fs", remaining)
        DisplayNotifications.postOSD(
            OSDEvent(
                kind: .softwareDimming,
                displayID: display.displayID,
                displayName: display.name,
                value: 1.0 - progress,
                subtitle: label
            )
        )
    }

    private func cancelActiveHoldTimer() {
        holdTickTimer?.invalidate()
        holdTickTimer = nil
        activeHoldDisplayID = nil
    }
}
