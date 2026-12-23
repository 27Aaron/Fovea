import Foundation
import AppKit
import CoreGraphics
import ApplicationServices
import os
import os.log

public enum MediaKeyAction: Equatable, Sendable {
    case brightnessUp(fine: Bool)
    case brightnessDown(fine: Bool)
    case volumeUp(fine: Bool)
    case volumeDown(fine: Bool)
    case mute

    public var isVolume: Bool {
        switch self {
        case .volumeUp, .volumeDown, .mute: return true
        case .brightnessUp, .brightnessDown: return false
        }
    }
}

public enum MediaKeyParser {
    public static let cgEventTypeSystemDefinedRaw: UInt32 = 14
    public static let nxSubtypeAuxControlButtons: Int16 = 8

    public static let nxKeySoundUp: Int = 0
    public static let nxKeySoundDown: Int = 1
    public static let nxKeyBrightnessUp: Int = 2
    public static let nxKeyBrightnessDown: Int = 3
    public static let nxKeyMute: Int = 7

    /// Decodes `NX_SYSDEFINED` key-down events (`subtype == 8`); returns `nil` on key-up.
    public static func parseSystemDefined(
        subtype: Int16,
        data1: Int,
        flags: CGEventFlags
    ) -> MediaKeyAction? {
        guard subtype == nxSubtypeAuxControlButtons else { return nil }
        // Bits 8..15 hold key state: 0x0A = key-down (bit 8 clear), 0x0B = key-up (bit 8 set).
        guard (data1 & 0x0100) == 0 else { return nil }

        let fine = flags.contains([.maskAlternate, .maskShift])
        let keyCode = (data1 >> 16) & 0xFF
        switch keyCode {
        case nxKeyBrightnessUp:
            return .brightnessUp(fine: fine)
        case nxKeyBrightnessDown:
            return .brightnessDown(fine: fine)
        case nxKeySoundUp:
            return .volumeUp(fine: fine)
        case nxKeySoundDown:
            return .volumeDown(fine: fine)
        case nxKeyMute:
            return .mute
        default:
            return nil
        }
    }

    /// Decodes raw brightness keycodes for clamshell mode (`144`/`145`) and F14/F15 keyboards (`107`/`113`).
    public static func parseRawKeyDown(
        keyCode: Int64,
        flags: CGEventFlags
    ) -> MediaKeyAction? {
        let fine = flags.contains([.maskAlternate, .maskShift])
        switch keyCode {
        case 144, 113:
            return .brightnessUp(fine: fine)
        case 145, 107:
            return .brightnessDown(fine: fine)
        default:
            return nil
        }
    }
}

private func temotoMediaKeyEventCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let service = Unmanaged<MediaKeyService>.fromOpaque(userInfo).takeUnretainedValue()
    return service.handleEventFromTapThread(type: type, event: event)
}

private final class TapDecisionLatch: @unchecked Sendable {
    enum StartAction {
        case answerSync
        case actDeferred
        case skip
    }

    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var timedOut = false
    private var answered = false
    private var consumed = false
    private var lateActionAllowed = false

    func beginOnMain() -> StartAction {
        lock.lock()
        defer { lock.unlock() }
        if !timedOut {
            return .answerSync
        }
        return lateActionAllowed ? .actDeferred : .skip
    }

    func finishSync(consumed: Bool) {
        lock.lock()
        self.consumed = consumed
        self.answered = true
        lock.unlock()
        semaphore.signal()
    }

    func wait(timeout: TimeInterval, lateAnswer: Bool, onTimeout: () -> Void) -> Bool {
        let waitResult = semaphore.wait(timeout: .now() + timeout)
        lock.lock()
        defer { lock.unlock() }
        if waitResult == .success && answered {
            return consumed
        }
        timedOut = true
        lateActionAllowed = lateAnswer
        onTimeout()
        return lateAnswer
    }
}

@MainActor
public final class MediaKeyService: @unchecked Sendable {
    public static let shared = MediaKeyService()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var selfRetained: Unmanaged<MediaKeyService>?
    private var disabledAt: TimeInterval = 0
    private var retryTimer: Timer?
    private var trustWatchdogTimer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?

    private static let rearmSettleDelay: TimeInterval = 3.0
    private nonisolated static let mainAnswerTimeout: TimeInterval = 0.2
    private nonisolated static let maxQueuedLatePresses = 4

    private struct SharedTapState {
        var mainIsLate = false
        var latePresses = 0
        var lastTookBrightness = false
        var lastTookVolume = false
    }
    private nonisolated let tapState = OSAllocatedUnfairLock(initialState: SharedTapState())

    // Dedicated tap thread prevents system keyboard delivery from blocking behind main-thread UI work.
    private nonisolated(unsafe) static let tapRunLoop: CFRunLoop = {
        let ready = DispatchSemaphore(value: 0)
        let storage = OSAllocatedUnfairLock<CFRunLoop?>(uncheckedState: nil)
        let thread = Thread {
            storage.withLockUnchecked { $0 = CFRunLoopGetCurrent() }
            RunLoop.current.add(NSMachPort(), forMode: .common)
            ready.signal()
            while true {
                CFRunLoopRun()
            }
        }
        thread.name = "com.temoto.app.mediakey-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return storage.withLockUnchecked { $0 }!
    }()

    private init() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .temotoSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncWithSettings()
            }
        }
    }

    public var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    public var isRunning: Bool {
        eventTap != nil
    }

    public func requestAccessibilityPermission(openSettings: Bool = true) {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if openSettings {
            openAccessibilitySettings()
        }
        start()
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public func syncWithSettings() {
        let settings = AppSettings.shared
        let wantsTap = settings.interceptBrightnessKeys || settings.interceptVolumeKeys
        if wantsTap {
            startIfTrusted()
        } else {
            stopRetrying()
            stop()
        }
    }

    public func startIfTrusted() {
        if AXIsProcessTrusted() {
            start()
        }
    }

    /// Installs the event tap (idempotent); retries automatically if Accessibility is not yet granted.
    public func start() {
        guard eventTap == nil else { return }

        let retained = Unmanaged.passRetained(self)
        let mask = CGEventMask(1 << MediaKeyParser.cgEventTypeSystemDefinedRaw)
            | CGEventMask(1 << CGEventType.keyDown.rawValue)

        let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: temotoMediaKeyEventCallback,
            userInfo: retained.toOpaque()
        )

        guard let tap else {
            retained.release()
            scheduleRetryUntilArmed()
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        tapState.withLock {
            $0.mainIsLate = false
            $0.latePresses = 0
        }

        self.selfRetained = retained
        self.eventTap = tap
        self.runLoopSource = source

        CFRunLoopAddSource(Self.tapRunLoop, source, .commonModes)
        CFRunLoopWakeUp(Self.tapRunLoop)
        CGEvent.tapEnable(tap: tap, enable: true)

        stopRetrying()
        startTrustWatchdog()
        TemotoLog.mediaKey.notice("media key CGEventTap armed")
    }

    public func stop() {
        stopTrustWatchdog()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(Self.tapRunLoop, source, .commonModes)
                CFRunLoopWakeUp(Self.tapRunLoop)
            }
            TemotoLog.mediaKey.notice("media key CGEventTap removed")
        }
        eventTap = nil
        runLoopSource = nil
        selfRetained?.release()
        selfRetained = nil
    }

    private func scheduleRetryUntilArmed() {
        let settings = AppSettings.shared
        guard settings.interceptBrightnessKeys || settings.interceptVolumeKeys else { return }

        if retryTimer == nil {
            TemotoLog.mediaKey.notice("media key tap unavailable (Accessibility not granted); retrying every 2s")
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
                guard let self else {
                    timer.invalidate()
                    return
                }
                MainActor.assumeIsolated {
                    self.attemptRearmIfSettled()
                }
            }
        }
        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.attemptRearmIfSettled()
                }
            }
        }
    }

    private func attemptRearmIfSettled() {
        let settings = AppSettings.shared
        guard settings.interceptBrightnessKeys || settings.interceptVolumeKeys else {
            stopRetrying()
            return
        }
        guard ProcessInfo.processInfo.systemUptime - disabledAt >= Self.rearmSettleDelay else { return }
        guard AXIsProcessTrusted() else { return }
        start()
    }

    private func stopRetrying() {
        retryTimer?.invalidate()
        retryTimer = nil
        if let obs = activationObserver {
            NotificationCenter.default.removeObserver(obs)
            activationObserver = nil
        }
    }

    private func startTrustWatchdog() {
        guard trustWatchdogTimer == nil else { return }
        trustWatchdogTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated {
                guard self.eventTap != nil, !AXIsProcessTrusted() else { return }
                TemotoLog.mediaKey.notice("Accessibility trust revoked; tearing down media key tap")
                self.disabledAt = ProcessInfo.processInfo.systemUptime
                self.stop()
                self.scheduleRetryUntilArmed()
            }
        }
    }

    private func stopTrustWatchdog() {
        trustWatchdogTimer?.invalidate()
        trustWatchdogTimer = nil
    }

    nonisolated internal func handleEventFromTapThread(
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let reason = (type == .tapDisabledByTimeout) ? "timeout" : "user-input"
            TemotoLog.mediaKey.notice("event tap disabled by system (\(reason, privacy: .public)); re-arming after settle")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.disabledAt = ProcessInfo.processInfo.systemUptime
                    self.stop()
                    self.scheduleRetryUntilArmed()
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard let action = Self.extractAction(type: type, event: event) else {
            return Unmanaged.passUnretained(event)
        }

        return shouldConsume(action) ? nil : Unmanaged.passUnretained(event)
    }

    nonisolated private static func extractAction(type: CGEventType, event: CGEvent) -> MediaKeyAction? {
        if type == .keyDown {
            return MediaKeyParser.parseRawKeyDown(
                keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                flags: event.flags
            )
        }
        guard type.rawValue == MediaKeyParser.cgEventTypeSystemDefinedRaw,
              let nsEvent = NSEvent(cgEvent: event) else {
            return nil
        }
        return MediaKeyParser.parseSystemDefined(
            subtype: nsEvent.subtype.rawValue,
            data1: nsEvent.data1,
            flags: event.flags
        )
    }

    nonisolated private func shouldConsume(_ action: MediaKeyAction) -> Bool {
        let isVolume = action.isVolume
        let (isLate, lastDecision, allowQueue) = tapState.withLock { state -> (Bool, Bool, Bool) in
            let last = isVolume ? state.lastTookVolume : state.lastTookBrightness
            let room = state.mainIsLate && last && state.latePresses < Self.maxQueuedLatePresses
            if room {
                state.latePresses += 1
            }
            return (state.mainIsLate, last, room)
        }

        if isLate {
            if allowQueue {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        _ = self.routeActionOnMain(action)
                    }
                }
            }
            return lastDecision
        }

        let latch = TapDecisionLatch()
        DispatchQueue.main.async {
            let startMode = latch.beginOnMain()
            self.tapState.withLock {
                $0.mainIsLate = false
                $0.latePresses = 0
            }
            MainActor.assumeIsolated {
                switch startMode {
                case .answerSync:
                    latch.finishSync(consumed: self.routeActionOnMain(action))
                case .actDeferred:
                    _ = self.routeActionOnMain(action)
                case .skip:
                    break
                }
            }
        }

        var timedOut = false
        let consumed = latch.wait(timeout: Self.mainAnswerTimeout, lateAnswer: lastDecision) {
            timedOut = true
            tapState.withLock {
                $0.mainIsLate = true
                $0.latePresses = lastDecision ? 1 : 0
            }
        }

        if timedOut {
            TemotoLog.mediaKey.notice(
                "main thread busy; media key \(consumed ? "consumed" : "passed through", privacy: .public)"
            )
        } else {
            tapState.withLock {
                if isVolume {
                    $0.lastTookVolume = consumed
                } else {
                    $0.lastTookBrightness = consumed
                }
            }
        }
        return consumed
    }

    private func routeActionOnMain(_ action: MediaKeyAction) -> Bool {
        switch action {
        case .brightnessUp(let fine):
            return handleBrightnessKey(up: true, fine: fine)
        case .brightnessDown(let fine):
            return handleBrightnessKey(up: false, fine: fine)
        case .volumeUp(let fine):
            return handleVolumeKey(kind: .up(fine: fine))
        case .volumeDown(let fine):
            return handleVolumeKey(kind: .down(fine: fine))
        case .mute:
            return handleVolumeKey(kind: .mute)
        }
    }

    private func handleBrightnessKey(up: Bool, fine: Bool) -> Bool {
        let settings = AppSettings.shared
        guard settings.interceptBrightnessKeys else { return false }

        guard let targetDisplay = displayUnderMouseCursor() else {
            return false
        }

        if targetDisplay.isBuiltin || targetDisplay.isAppleNativeDisplay {
            let needsSubZero = settings.allowSubZeroDimming
                && (targetDisplay.softwareDimmingFactor < 0.999 || (!up && targetDisplay.brightness == 0))
            guard needsSubZero else { return false }
        }

        let osdEvent = BrightnessService.shared.stepBrightness(for: targetDisplay, up: up, fine: fine)
        if settings.showOSD {
            DisplayNotifications.postOSD(osdEvent)
        }
        return true
    }

    private enum VolumeKeyKind {
        case up(fine: Bool)
        case down(fine: Bool)
        case mute
    }

    private func handleVolumeKey(kind: VolumeKeyKind) -> Bool {
        let settings = AppSettings.shared
        guard settings.interceptVolumeKeys else { return false }

        guard let targetDisplay = VolumeService.shared.activeDDCVolumeDisplay(
            in: DisplayManager.shared.displays
        ) else {
            return false
        }

        let osdEvent: OSDEvent
        switch kind {
        case .up(let fine):
            osdEvent = VolumeService.shared.stepVolume(for: targetDisplay, up: true, fine: fine)
        case .down(let fine):
            osdEvent = VolumeService.shared.stepVolume(for: targetDisplay, up: false, fine: fine)
        case .mute:
            osdEvent = VolumeService.shared.toggleMuteWithOSD(for: targetDisplay)
        }

        if settings.showOSD {
            DisplayNotifications.postOSD(osdEvent)
        }
        return true
    }

    private func displayUnderMouseCursor() -> DisplayInfo? {
        let displays = DisplayManager.shared.displays
        guard !displays.isEmpty else { return nil }

        let mousePoint = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mousePoint, $0.frame, false) }),
           let screenNumber = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
           let matched = displays.first(where: { $0.displayID == screenNumber }) {
            return matched
        }

        let cgDisplayID = CGHelpers.displayUnderMouse()
        return displays.first(where: { $0.displayID == cgDisplayID })
    }
}
