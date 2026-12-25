import Foundation
import AppKit
import CoreGraphics
import ApplicationServices
import IOKit.hid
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

public enum MediaKeyCode: Equatable, Hashable, Sendable {
    case brightnessUp
    case brightnessDown
    case volumeUp
    case volumeDown
    case mute

    public var isVolume: Bool {
        switch self {
        case .volumeUp, .volumeDown, .mute: return true
        case .brightnessUp, .brightnessDown: return false
        }
    }

    public var isBrightness: Bool {
        !isVolume
    }
}

public enum MediaKeyPhase: Equatable, Hashable, Sendable {
    case down
    case up
}

public struct MediaKeyModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let option = MediaKeyModifiers(rawValue: 1 << 0)
    public static let shift = MediaKeyModifiers(rawValue: 1 << 1)
    public static let command = MediaKeyModifiers(rawValue: 1 << 2)
    public static let control = MediaKeyModifiers(rawValue: 1 << 3)

    public init(cgFlags: CGEventFlags) {
        var value: UInt8 = 0
        if cgFlags.contains(.maskAlternate) { value |= Self.option.rawValue }
        if cgFlags.contains(.maskShift) { value |= Self.shift.rawValue }
        if cgFlags.contains(.maskCommand) { value |= Self.command.rawValue }
        if cgFlags.contains(.maskControl) { value |= Self.control.rawValue }
        self.rawValue = value
    }
}

public struct MediaKeyEvent: Equatable, Sendable {
    public let code: MediaKeyCode
    public let phase: MediaKeyPhase
    public let isRepeat: Bool
    public let modifiers: MediaKeyModifiers

    public init(
        code: MediaKeyCode,
        phase: MediaKeyPhase,
        isRepeat: Bool = false,
        modifiers: MediaKeyModifiers = []
    ) {
        self.code = code
        self.phase = phase
        self.isRepeat = isRepeat
        self.modifiers = modifiers
    }
}

public enum MediaKeyDecision: Equatable, Sendable {
    case passThrough
    case passThroughStrippingOption
    case consume(action: MediaKeyAction?, released: MediaKeyCode?)
}

public struct MediaKeyPolicy: Equatable, Sendable {
    private var consumedKeys: Set<MediaKeyCode> = []
    private var optionPassedKeys: Set<MediaKeyCode> = []

    public init() {}

    public func isTrackingKeyUp(for code: MediaKeyCode) -> Bool {
        consumedKeys.contains(code) || optionPassedKeys.contains(code)
    }

    public mutating func decide(event: MediaKeyEvent, canCapture: Bool) -> MediaKeyDecision {
        switch event.phase {
        case .up:
            if consumedKeys.remove(event.code) != nil {
                return .consume(action: nil, released: event.code)
            }
            if optionPassedKeys.remove(event.code) != nil {
                return .passThroughStrippingOption
            }
            return .passThrough

        case .down:
            if event.modifiers.contains(.command) || event.modifiers.contains(.control) {
                consumedKeys.remove(event.code)
                optionPassedKeys.remove(event.code)
                return .passThrough
            }

            guard canCapture else {
                consumedKeys.remove(event.code)
                optionPassedKeys.remove(event.code)
                return .passThrough
            }

            // Holding bare Option temporarily passes through to macOS without opening System Settings.
            if event.modifiers == .option {
                consumedKeys.remove(event.code)
                optionPassedKeys.insert(event.code)
                return .passThroughStrippingOption
            }

            optionPassedKeys.remove(event.code)
            consumedKeys.insert(event.code)

            let fine = event.modifiers.contains([.option, .shift])
            switch event.code {
            case .brightnessUp:
                return .consume(action: .brightnessUp(fine: fine), released: nil)
            case .brightnessDown:
                return .consume(action: .brightnessDown(fine: fine), released: nil)
            case .volumeUp:
                return .consume(action: .volumeUp(fine: fine), released: nil)
            case .volumeDown:
                return .consume(action: .volumeDown(fine: fine), released: nil)
            case .mute:
                return .consume(action: event.isRepeat ? nil : .mute, released: nil)
            }
        }
    }

    public mutating func reset() {
        consumedKeys.removeAll()
        optionPassedKeys.removeAll()
    }
}

public struct BrightnessKeyDeduplicator: Equatable, Sendable {
    private struct Key: Hashable {
        let code: MediaKeyCode
        let phase: MediaKeyPhase
    }

    public let windowSeconds: TimeInterval
    private var lastCGEventTimestamps: [Key: TimeInterval] = [:]
    private var lastHIDEventTimestamps: [Key: TimeInterval] = [:]

    public init(windowSeconds: TimeInterval = 0.040) {
        self.windowSeconds = windowSeconds
    }

    public mutating func recordCGEventAndShouldDispatch(
        code: MediaKeyCode,
        phase: MediaKeyPhase,
        isRepeat: Bool,
        at timestamp: TimeInterval
    ) -> Bool {
        let key = Key(code: code, phase: phase)
        if !isRepeat,
           let hidTime = lastHIDEventTimestamps[key],
           timestamp >= hidTime,
           (timestamp - hidTime) <= windowSeconds {
            lastHIDEventTimestamps.removeValue(forKey: key)
            return false
        }
        lastCGEventTimestamps[key] = timestamp
        return true
    }

    public mutating func shouldAcceptHIDEvent(
        code: MediaKeyCode,
        phase: MediaKeyPhase,
        at timestamp: TimeInterval
    ) -> Bool {
        let key = Key(code: code, phase: phase)
        if let cgTime = lastCGEventTimestamps[key],
           timestamp >= cgTime,
           (timestamp - cgTime) <= windowSeconds {
            lastCGEventTimestamps.removeValue(forKey: key)
            return false
        }
        lastHIDEventTimestamps[key] = timestamp
        return true
    }

    public mutating func reset() {
        lastCGEventTimestamps.removeAll()
        lastHIDEventTimestamps.removeAll()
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

    public static let hidPageConsumer: UInt32 = 0x0C
    public static let hidUsageBrightnessUp: UInt32 = 0x006F
    public static let hidUsageBrightnessDown: UInt32 = 0x0070

    /// Returns `nil` on key-up.
    public static func parseSystemDefined(
        subtype: Int16,
        data1: Int,
        flags: CGEventFlags
    ) -> MediaKeyAction? {
        guard let event = parseSystemDefinedEvent(subtype: subtype, data1: data1, flags: flags),
              event.phase == .down else {
            return nil
        }
        let fine = flags.contains([.maskAlternate, .maskShift])
        switch event.code {
        case .brightnessUp: return .brightnessUp(fine: fine)
        case .brightnessDown: return .brightnessDown(fine: fine)
        case .volumeUp: return .volumeUp(fine: fine)
        case .volumeDown: return .volumeDown(fine: fine)
        case .mute: return .mute
        }
    }

    public static func parseSystemDefinedEvent(
        subtype: Int16,
        data1: Int,
        flags: CGEventFlags
    ) -> MediaKeyEvent? {
        guard subtype == nxSubtypeAuxControlButtons else { return nil }
        let rawState = (data1 >> 8) & 0xFF
        let phase: MediaKeyPhase
        if rawState == 0x0A {
            phase = .down
        } else if rawState == 0x0B {
            phase = .up
        } else {
            return nil
        }

        let isRepeat = (data1 & 0x01) != 0
        let keyCode = (data1 >> 16) & 0xFF
        let mappedCode: MediaKeyCode
        switch keyCode {
        case nxKeyBrightnessUp:
            mappedCode = .brightnessUp
        case nxKeyBrightnessDown:
            mappedCode = .brightnessDown
        case nxKeySoundUp:
            mappedCode = .volumeUp
        case nxKeySoundDown:
            mappedCode = .volumeDown
        case nxKeyMute:
            mappedCode = .mute
        default:
            return nil
        }

        return MediaKeyEvent(
            code: mappedCode,
            phase: phase,
            isRepeat: phase == .down && isRepeat,
            modifiers: MediaKeyModifiers(cgFlags: flags)
        )
    }

    /// Decodes raw brightness keycodes for clamshell mode (`144`/`145`) and F14/F15 keyboards (`107`/`113`).
    public static func parseRawKeyDown(
        keyCode: Int64,
        flags: CGEventFlags
    ) -> MediaKeyAction? {
        guard let event = parseRawKeyEvent(keyCode: keyCode, isDown: true, isRepeat: false, flags: flags) else {
            return nil
        }
        let fine = flags.contains([.maskAlternate, .maskShift])
        switch event.code {
        case .brightnessUp: return .brightnessUp(fine: fine)
        case .brightnessDown: return .brightnessDown(fine: fine)
        default: return nil
        }
    }

    public static func parseRawKeyEvent(
        keyCode: Int64,
        isDown: Bool,
        isRepeat: Bool,
        flags: CGEventFlags
    ) -> MediaKeyEvent? {
        let mappedCode: MediaKeyCode
        switch keyCode {
        case 144, 113:
            mappedCode = .brightnessUp
        case 145, 107:
            mappedCode = .brightnessDown
        default:
            return nil
        }
        return MediaKeyEvent(
            code: mappedCode,
            phase: isDown ? .down : .up,
            isRepeat: isDown && isRepeat,
            modifiers: MediaKeyModifiers(cgFlags: flags)
        )
    }

    public static func parseHIDConsumerBrightness(
        usagePage: UInt32,
        usage: UInt32,
        integerValue: Int,
        flags: CGEventFlags
    ) -> MediaKeyEvent? {
        guard usagePage == hidPageConsumer else { return nil }
        let mappedCode: MediaKeyCode
        switch usage {
        case hidUsageBrightnessUp:
            mappedCode = .brightnessUp
        case hidUsageBrightnessDown:
            mappedCode = .brightnessDown
        default:
            return nil
        }
        return MediaKeyEvent(
            code: mappedCode,
            phase: integerValue != 0 ? .down : .up,
            isRepeat: false,
            modifiers: MediaKeyModifiers(cgFlags: flags)
        )
    }
}

private func foveaMediaKeyEventCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    return autoreleasepool {
        let service = Unmanaged<MediaKeyService>.fromOpaque(userInfo).takeUnretainedValue()
        return service.handleEventFromTapThread(type: type, event: event)
    }
}

private func foveaHIDBrightnessCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    value: IOHIDValue
) {
    guard let context else { return }
    autoreleasepool {
        let service = Unmanaged<MediaKeyService>.fromOpaque(context).takeUnretainedValue()
        service.handleHIDValueOnTapThread(value)
    }
}

/// Coordinates synchronous main-thread media key decisions with the tap thread without double-firing.
public final class TapDecisionLatch: @unchecked Sendable {
    public enum StartAction: Equatable, Sendable {
        case answerSync
        case actDeferred
        case skip
    }

    private enum State {
        case waiting
        case deciding
        case answered(Bool)
        case timedOut(lateActionAllowed: Bool)
    }

    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var state: State = .waiting

    public init() {}

    public func beginOnMain() -> StartAction {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .waiting:
            state = .deciding
            return .answerSync
        case .deciding, .answered:
            return .skip
        case .timedOut(let lateActionAllowed):
            return lateActionAllowed ? .actDeferred : .skip
        }
    }

    public func finishSync(result: Bool) {
        lock.lock()
        state = .answered(result)
        lock.unlock()
        semaphore.signal()
    }

    public func wait(
        timeout: TimeInterval,
        decidingGraceTimeout: TimeInterval = 1.2,
        lateAnswer: Bool,
        onTimeout: () -> Void
    ) -> Bool {
        let initialWait = semaphore.wait(timeout: .now() + timeout)
        lock.lock()
        if case .answered(let result) = state {
            lock.unlock()
            return result
        }
        if initialWait == .timedOut, case .deciding = state {
            // Main thread already claimed the key; wait for it to finish so macOS never double-handles the same press.
            lock.unlock()
            _ = semaphore.wait(timeout: .now() + decidingGraceTimeout)
            lock.lock()
            defer { lock.unlock() }
            if case .answered(let result) = state {
                return result
            }
            onTimeout()
            return true
        }
        state = .timedOut(lateActionAllowed: lateAnswer)
        lock.unlock()
        onTimeout()
        return lateAnswer
    }
}

@MainActor
public final class MediaKeyService: @unchecked Sendable {
    public static let shared = MediaKeyService()

    public var onBrightnessKeyEvent: (@MainActor (MediaKeyEvent) -> Bool)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var hidManager: IOHIDManager?
    private var selfRetained: Unmanaged<MediaKeyService>?
    private var disabledAt: TimeInterval = 0
    private var retryTimer: Timer?
    private var trustWatchdogTimer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?

    private static let rearmSettleDelay: TimeInterval = 3.0
    // Keep polling well below WindowServer's ~1s tap-disable window on trust revocation.
    private static let trustWatchdogInterval: TimeInterval = 0.5
    private nonisolated static let mainAnswerTimeout: TimeInterval = 0.2
    private nonisolated static let maxQueuedLatePresses = 4
    // Strips device-independent Option plus left/right physical Option bits so macOS skips System Settings.
    private nonisolated static let optionStripMask = CGEventFlags(
        rawValue: CGEventFlags.maskAlternate.rawValue | 0x0000_0020 | 0x0000_0040
    )

    private struct SharedTapState {
        var mainIsLate = false
        var latePresses = 0
        var lateRecoveryScheduled = false
        var lastTookBrightness = false
        var lastTookVolume = false
        var policy = MediaKeyPolicy()
        var brightnessDedup = BrightnessKeyDeduplicator()
        var hidCapturedBrightnessKeys: Set<MediaKeyCode> = []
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
        thread.name = "com.fovea.app.mediakey-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return storage.withLockUnchecked { $0 }!
    }()

    private init() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .foveaSettingsDidChange,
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

    /// Installs the event tap and HID fallback (idempotent); retries automatically until Accessibility is granted.
    public func start() {
        guard eventTap == nil else { return }

        let retained = Unmanaged.passRetained(self)
        let mask = CGEventMask(1 << MediaKeyParser.cgEventTypeSystemDefinedRaw)
            | CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)

        let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: foveaMediaKeyEventCallback,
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
            $0.policy.reset()
            $0.brightnessDedup.reset()
        }

        self.selfRetained = retained
        self.eventTap = tap
        self.runLoopSource = source

        CFRunLoopAddSource(Self.tapRunLoop, source, .commonModes)
        startHIDBrightnessListener(context: retained.toOpaque())
        CFRunLoopWakeUp(Self.tapRunLoop)
        CGEvent.tapEnable(tap: tap, enable: true)

        stopRetrying()
        startTrustWatchdog()
        FoveaLog.mediaKey.notice("media key CGEventTap armed")
    }

    public func stop() {
        stopTrustWatchdog()

        let tapToClose = eventTap
        let sourceToRemove = runLoopSource
        let managerToClose = hidManager
        eventTap = nil
        runLoopSource = nil
        hidManager = nil

        if tapToClose != nil || sourceToRemove != nil || managerToClose != nil {
            let done = DispatchSemaphore(value: 0)
            CFRunLoopPerformBlock(Self.tapRunLoop, CFRunLoopMode.commonModes.rawValue) {
                if let manager = managerToClose {
                    IOHIDManagerRegisterInputValueCallback(manager, nil, nil)
                    IOHIDManagerUnscheduleFromRunLoop(manager, Self.tapRunLoop, CFRunLoopMode.commonModes.rawValue)
                    IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
                }
                if let tap = tapToClose {
                    CGEvent.tapEnable(tap: tap, enable: false)
                    CFMachPortInvalidate(tap)
                }
                if let source = sourceToRemove {
                    CFRunLoopRemoveSource(Self.tapRunLoop, source, .commonModes)
                }
                done.signal()
            }
            CFRunLoopWakeUp(Self.tapRunLoop)
            _ = done.wait(timeout: .now() + 1.0)
            if tapToClose != nil {
                FoveaLog.mediaKey.notice("media key CGEventTap removed")
            }
        }

        tapState.withLock {
            $0.mainIsLate = false
            $0.latePresses = 0
            $0.lateRecoveryScheduled = false
            $0.policy.reset()
            $0.brightnessDedup.reset()
            $0.hidCapturedBrightnessKeys.removeAll()
        }
        selfRetained?.release()
        selfRetained = nil
    }

    private func startHIDBrightnessListener(context: UnsafeMutableRawPointer) {
        guard hidManager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: CFDictionary = [
            kIOHIDDeviceUsagePageKey as String: Int(MediaKeyParser.hidPageConsumer)
        ] as CFDictionary
        IOHIDManagerSetDeviceMatching(manager, matching)
        IOHIDManagerRegisterInputValueCallback(manager, foveaHIDBrightnessCallback, context)
        IOHIDManagerScheduleWithRunLoop(manager, Self.tapRunLoop, CFRunLoopMode.commonModes.rawValue)

        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult != kIOReturnSuccess {
            IOHIDManagerRegisterInputValueCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, Self.tapRunLoop, CFRunLoopMode.commonModes.rawValue)
            FoveaLog.mediaKey.debug("IOHIDManager brightness listener unavailable (code \(openResult, privacy: .public))")
            return
        }
        hidManager = manager
    }

    private func scheduleRetryUntilArmed() {
        let settings = AppSettings.shared
        guard settings.interceptBrightnessKeys || settings.interceptVolumeKeys else { return }

        if retryTimer == nil {
            FoveaLog.mediaKey.notice("media key tap unavailable (Accessibility not granted); retrying every 2s")
            let timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
                guard let self else {
                    timer.invalidate()
                    return
                }
                MainActor.assumeIsolated {
                    self.attemptRearmIfSettled()
                }
            }
            timer.tolerance = 0.4
            retryTimer = timer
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
        let timer = Timer.scheduledTimer(withTimeInterval: Self.trustWatchdogInterval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated {
                guard self.eventTap != nil, !AXIsProcessTrusted() else { return }
                FoveaLog.mediaKey.notice("Accessibility trust revoked; tearing down media key tap")
                self.disabledAt = ProcessInfo.processInfo.systemUptime
                self.stop()
                self.scheduleRetryUntilArmed()
            }
        }
        timer.tolerance = 0.1
        trustWatchdogTimer = timer
    }

    private func stopTrustWatchdog() {
        trustWatchdogTimer?.invalidate()
        trustWatchdogTimer = nil
    }

    nonisolated internal func handleHIDValueOnTapThread(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let usagePage = IOHIDElementGetUsagePage(element)
        guard usagePage == MediaKeyParser.hidPageConsumer else { return }
        let usage = IOHIDElementGetUsage(element)
        guard usage == MediaKeyParser.hidUsageBrightnessUp
            || usage == MediaKeyParser.hidUsageBrightnessDown else {
            return
        }

        let integerValue = IOHIDValueGetIntegerValue(value)
        let flags = CGEventSource.flagsState(.combinedSessionState)
        guard let keyEvent = MediaKeyParser.parseHIDConsumerBrightness(
            usagePage: usagePage,
            usage: usage,
            integerValue: integerValue,
            flags: flags
        ) else {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let shouldAccept = tapState.withLock {
            $0.brightnessDedup.shouldAcceptHIDEvent(code: keyEvent.code, phase: keyEvent.phase, at: now)
        }
        guard shouldAccept else { return }

        if keyEvent.phase == .up {
            let shouldRelease = tapState.withLock { state -> Bool in
                let hidMatched = state.hidCapturedBrightnessKeys.remove(keyEvent.code) != nil
                let decision = state.policy.decide(event: keyEvent, canCapture: false)
                if case .consume(_, let released) = decision, released != nil {
                    return true
                }
                return hidMatched
            }
            if shouldRelease {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.eventTap != nil else { return }
                        _ = self.onBrightnessKeyEvent?(keyEvent)
                    }
                }
            }
            return
        }

        guard !keyEvent.modifiers.contains(.command),
              !keyEvent.modifiers.contains(.control),
              keyEvent.modifiers != .option else {
            return
        }

        tapState.withLock { state in
            _ = state.hidCapturedBrightnessKeys.insert(keyEvent.code)
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard self.eventTap != nil else { return }
                let fine = keyEvent.modifiers.contains([.option, .shift])
                let canHandle = self.canCaptureOnMain(code: keyEvent.code, fine: fine)
                guard canHandle else {
                    self.tapState.withLock { _ = $0.hidCapturedBrightnessKeys.remove(keyEvent.code) }
                    return
                }
                let action: MediaKeyAction = keyEvent.code == .brightnessUp
                    ? .brightnessUp(fine: fine)
                    : .brightnessDown(fine: fine)
                if self.onBrightnessKeyEvent?(keyEvent) != true {
                    _ = self.routeActionOnMain(action)
                }
            }
        }
    }

    nonisolated internal func handleEventFromTapThread(
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let reason = (type == .tapDisabledByTimeout) ? "timeout" : "user-input"
            FoveaLog.mediaKey.notice("event tap disabled by system (\(reason, privacy: .public)); re-arming after settle")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.disabledAt = ProcessInfo.processInfo.systemUptime
                    self.stop()
                    self.scheduleRetryUntilArmed()
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard let keyEvent = Self.extractEvent(type: type, event: event) else {
            return Unmanaged.passUnretained(event)
        }

        let shouldDispatch: Bool
        if keyEvent.code.isBrightness {
            shouldDispatch = tapState.withLock {
                $0.brightnessDedup.recordCGEventAndShouldDispatch(
                    code: keyEvent.code,
                    phase: keyEvent.phase,
                    isRepeat: keyEvent.isRepeat,
                    at: ProcessInfo.processInfo.systemUptime
                )
            }
        } else {
            shouldDispatch = true
        }

        // Key-up never needs to wait for main thread; reply immediately from tracked key state.
        if keyEvent.phase == .up {
            let decision = tapState.withLock { $0.policy.decide(event: keyEvent, canCapture: false) }
            switch decision {
            case .passThrough:
                return Unmanaged.passUnretained(event)
            case .passThroughStrippingOption:
                var stripped = event.flags
                stripped.subtract(Self.optionStripMask)
                event.flags = stripped
                return Unmanaged.passUnretained(event)
            case .consume(_, let released):
                if shouldDispatch, let released, released.isBrightness {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard self.eventTap != nil else { return }
                            _ = self.onBrightnessKeyEvent?(keyEvent)
                        }
                    }
                }
                return nil
            }
        }

        if keyEvent.modifiers.contains(.command) || keyEvent.modifiers.contains(.control) {
            _ = tapState.withLock { $0.policy.decide(event: keyEvent, canCapture: false) }
            return Unmanaged.passUnretained(event)
        }

        let canCapture = evaluateCaptureOnMain(for: keyEvent, dispatchActionIfConsumed: shouldDispatch)
        let decision = tapState.withLock { $0.policy.decide(event: keyEvent, canCapture: canCapture) }

        switch decision {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .passThroughStrippingOption:
            var stripped = event.flags
            stripped.subtract(Self.optionStripMask)
            event.flags = stripped
            return Unmanaged.passUnretained(event)
        case .consume:
            return nil
        }
    }

    nonisolated private static func extractEvent(type: CGEventType, event: CGEvent) -> MediaKeyEvent? {
        if type == .keyDown || type == .keyUp {
            return MediaKeyParser.parseRawKeyEvent(
                keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                isDown: type == .keyDown,
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                flags: event.flags
            )
        }
        guard type.rawValue == MediaKeyParser.cgEventTypeSystemDefinedRaw,
              let nsEvent = NSEvent(cgEvent: event) else {
            return nil
        }
        return MediaKeyParser.parseSystemDefinedEvent(
            subtype: nsEvent.subtype.rawValue,
            data1: nsEvent.data1,
            flags: event.flags
        )
    }

    nonisolated private func evaluateCaptureOnMain(
        for keyEvent: MediaKeyEvent,
        dispatchActionIfConsumed: Bool
    ) -> Bool {
        let isVolume = keyEvent.code.isVolume
        let isBareOption = (keyEvent.modifiers == .option)
        let fine = keyEvent.modifiers.contains([.option, .shift])

        let (isLate, lastDecision, allowQueue, needRecoveryProbe) = tapState.withLock { state -> (Bool, Bool, Bool, Bool) in
            let last = isVolume ? state.lastTookVolume : state.lastTookBrightness
            let room = state.mainIsLate && last && !isBareOption && dispatchActionIfConsumed
                && state.latePresses < Self.maxQueuedLatePresses
            if room {
                state.latePresses += 1
            }
            let scheduleProbe = state.mainIsLate && !room && !state.lateRecoveryScheduled
            if scheduleProbe {
                state.lateRecoveryScheduled = true
            }
            return (state.mainIsLate, last, room, scheduleProbe)
        }

        if isLate {
            if allowQueue, let action = Self.action(for: keyEvent, fine: fine) {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        defer {
                            self.tapState.withLock {
                                $0.mainIsLate = false
                                $0.latePresses = 0
                                $0.lateRecoveryScheduled = false
                            }
                        }
                        guard self.eventTap != nil else { return }
                        if keyEvent.code.isBrightness, self.onBrightnessKeyEvent?(keyEvent) == true {
                            return
                        }
                        _ = self.routeActionOnMain(action)
                    }
                }
            } else if needRecoveryProbe {
                DispatchQueue.main.async {
                    self.tapState.withLock {
                        $0.mainIsLate = false
                        $0.latePresses = 0
                        $0.lateRecoveryScheduled = false
                    }
                }
            }
            return lastDecision
        }

        let latch = TapDecisionLatch()
        DispatchQueue.main.async {
            let startMode = latch.beginOnMain()
            defer {
                self.tapState.withLock {
                    $0.mainIsLate = false
                    $0.latePresses = 0
                    $0.lateRecoveryScheduled = false
                }
            }
            MainActor.assumeIsolated {
                guard self.eventTap != nil else {
                    if case .answerSync = startMode {
                        latch.finishSync(result: false)
                    }
                    return
                }
                switch startMode {
                case .answerSync:
                    if isBareOption {
                        latch.finishSync(result: self.canCaptureOnMain(code: keyEvent.code, fine: false))
                    } else if !dispatchActionIfConsumed {
                        latch.finishSync(result: self.canCaptureOnMain(code: keyEvent.code, fine: fine))
                    } else if keyEvent.code == .mute && keyEvent.isRepeat {
                        latch.finishSync(result: self.canCaptureOnMain(code: .mute, fine: false))
                    } else if keyEvent.code.isBrightness && self.onBrightnessKeyEvent?(keyEvent) == true {
                        latch.finishSync(result: true)
                    } else if let action = Self.action(for: keyEvent, fine: fine) {
                        latch.finishSync(result: self.routeActionOnMain(action))
                    } else {
                        latch.finishSync(result: false)
                    }
                case .actDeferred:
                    guard !isBareOption, dispatchActionIfConsumed else { break }
                    if keyEvent.code.isBrightness && self.onBrightnessKeyEvent?(keyEvent) == true {
                        break
                    }
                    if let action = Self.action(for: keyEvent, fine: fine) {
                        _ = self.routeActionOnMain(action)
                    }
                case .skip:
                    break
                }
            }
        }

        var timedOut = false
        let captured = latch.wait(timeout: Self.mainAnswerTimeout, lateAnswer: lastDecision) {
            timedOut = true
            tapState.withLock {
                $0.mainIsLate = true
                $0.latePresses = lastDecision ? 1 : 0
            }
        }

        if timedOut {
            FoveaLog.mediaKey.notice(
                "main thread busy; media key \(captured ? "consumed" : "passed through", privacy: .public)"
            )
        } else {
            tapState.withLock {
                if isVolume {
                    $0.lastTookVolume = captured
                } else {
                    $0.lastTookBrightness = captured
                }
            }
        }
        return captured
    }

    nonisolated private static func action(for event: MediaKeyEvent, fine: Bool) -> MediaKeyAction? {
        switch event.code {
        case .brightnessUp: return .brightnessUp(fine: fine)
        case .brightnessDown: return .brightnessDown(fine: fine)
        case .volumeUp: return .volumeUp(fine: fine)
        case .volumeDown: return .volumeDown(fine: fine)
        case .mute: return event.isRepeat ? nil : .mute
        }
    }

    private func resolveBrightnessTargets() -> [DisplayInfo] {
        let displays = DisplayManager.shared.displays
        guard !displays.isEmpty else { return [] }
        let candidates = displays.map {
            MediaKeyTargetRouting.BrightnessCandidate(
                displayID: $0.displayID,
                uuid: $0.displayUUID,
                isVirtual: $0.isVirtual
            )
        }
        let cursorID = displayUnderMouseCursor()?.displayID
        let targetIDs = MediaKeyTargetRouting.resolveBrightnessTargets(
            target: AppSettings.shared.brightnessKeyTarget,
            candidates: candidates,
            cursorDisplayID: cursorID
        )
        let byID = Dictionary(uniqueKeysWithValues: displays.map { ($0.displayID, $0) })
        return targetIDs.compactMap { byID[$0] }
    }

    private func resolveVolumeTargets() -> [DisplayInfo] {
        let displays = DisplayManager.shared.displays
        guard !displays.isEmpty else { return [] }
        let activeDisplays = VolumeService.shared.activeDDCVolumeDisplays(in: displays)
        if case .activeOutput = AppSettings.shared.volumeKeyTarget {
            return activeDisplays
        }
        let candidates = displays.map { display in
            let eligible = !display.isBuiltin && !display.isVirtual
                && display.volumeSupported
                && !AppSettings.shared.isVolumeDisabled(for: display.displayUUID)
                && !AppSettings.shared.isDDCDisabled(for: display.displayUUID)
            return MediaKeyTargetRouting.VolumeCandidate(
                displayID: display.displayID,
                uuid: display.displayUUID,
                isVolumeEligible: eligible
            )
        }
        let targetIDs = MediaKeyTargetRouting.resolveVolumeTargets(
            target: AppSettings.shared.volumeKeyTarget,
            candidates: candidates,
            activeOutputDisplayID: activeDisplays.first?.displayID
        )
        let byID = Dictionary(uniqueKeysWithValues: displays.map { ($0.displayID, $0) })
        return targetIDs.compactMap { byID[$0] }
    }

    private func canCaptureOnMain(code: MediaKeyCode, fine: Bool) -> Bool {
        let settings = AppSettings.shared
        switch code {
        case .brightnessUp, .brightnessDown:
            guard settings.interceptBrightnessKeys else { return false }
            let targets = resolveBrightnessTargets()
            guard !targets.isEmpty else { return false }
            if targets.count > 1 {
                return true
            }
            let targetDisplay = targets[0]
            if targetDisplay.isBuiltin || targetDisplay.isAppleNativeDisplay {
                let up = (code == .brightnessUp)
                let needsSubZero = settings.allowSubZeroDimming
                    && (targetDisplay.softwareDimmingFactor < 0.999 || (!up && targetDisplay.brightness == 0))
                return needsSubZero
            }
            return true
        case .volumeUp, .volumeDown, .mute:
            guard settings.interceptVolumeKeys else { return false }
            return !resolveVolumeTargets().isEmpty
        }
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

    /// Invoked by global Carbon hotkeys and automation to adjust brightness using the active routing policy.
    @discardableResult
    public func triggerBrightnessStep(up: Bool, fine: Bool = false) -> Bool {
        let targets = resolveBrightnessTargets()
        guard !targets.isEmpty else { return false }
        return applyBrightnessStep(to: targets, up: up, fine: fine, showOSD: AppSettings.shared.showOSD)
    }

    /// Invoked by global Carbon hotkeys and automation to adjust volume using the active routing policy.
    @discardableResult
    public func triggerVolumeStep(up: Bool, fine: Bool = false) -> Bool {
        var targets = resolveVolumeTargets()
        if targets.isEmpty, let active = VolumeService.shared.activeDDCVolumeDisplay(in: DisplayManager.shared.displays) {
            targets = [active]
        }
        guard !targets.isEmpty else { return false }
        return applyVolumeKey(kind: up ? .up(fine: fine) : .down(fine: fine), to: targets, showOSD: AppSettings.shared.showOSD)
    }

    /// Invoked by global Carbon hotkeys and automation to toggle mute using the active routing policy.
    @discardableResult
    public func triggerMuteToggle() -> Bool {
        var targets = resolveVolumeTargets()
        if targets.isEmpty, let active = VolumeService.shared.activeDDCVolumeDisplay(in: DisplayManager.shared.displays) {
            targets = [active]
        }
        guard !targets.isEmpty else { return false }
        return applyVolumeKey(kind: .mute, to: targets, showOSD: AppSettings.shared.showOSD)
    }

    private func handleBrightnessKey(up: Bool, fine: Bool) -> Bool {
        let settings = AppSettings.shared
        guard settings.interceptBrightnessKeys else { return false }

        let targets = resolveBrightnessTargets()
        guard !targets.isEmpty else { return false }

        if targets.count == 1 {
            let targetDisplay = targets[0]
            if targetDisplay.isBuiltin || targetDisplay.isAppleNativeDisplay {
                let needsSubZero = settings.allowSubZeroDimming
                    && (targetDisplay.softwareDimmingFactor < 0.999 || (!up && targetDisplay.brightness == 0))
                guard needsSubZero else { return false }
            }
        }

        return applyBrightnessStep(to: targets, up: up, fine: fine, showOSD: settings.showOSD)
    }

    private func applyBrightnessStep(
        to targets: [DisplayInfo],
        up: Bool,
        fine: Bool,
        showOSD: Bool
    ) -> Bool {
        guard !targets.isEmpty else { return false }
        let settings = AppSettings.shared

        if targets.count > 1 && settings.matchBrightnessByLuminance {
            let current = CombinedBrightnessService.shared.groupControlValue(for: targets)
            let next = BrightnessMath.exactStepDouble(from: current, up: up, fine: fine, maxBrightness: 100.0)
            CombinedBrightnessService.shared.applyCombinedBrightness(next, to: targets, smooth: settings.smoothBrightnessChanges)
            if showOSD, let primary = displayUnderMouseCursor() ?? targets.first {
                let event = OSDEvent(
                    kind: .brightness,
                    displayID: primary.displayID,
                    displayName: "全部显示器 (\(targets.count))",
                    value: next / 100.0,
                    isMuted: false,
                    subtitle: nil
                )
                DisplayNotifications.postOSD(event)
            }
            return true
        }

        var primaryEvent: OSDEvent?
        let cursorID = displayUnderMouseCursor()?.displayID
        for display in targets {
            let event = BrightnessService.shared.stepBrightness(for: display, up: up, fine: fine)
            if display.displayID == cursorID || primaryEvent == nil {
                primaryEvent = event
            }
        }
        if showOSD, let primaryEvent {
            if targets.count > 1 {
                let multiEvent = OSDEvent(
                    kind: primaryEvent.kind,
                    displayID: primaryEvent.displayID,
                    displayName: "全部显示器 (\(targets.count))",
                    value: primaryEvent.value,
                    isMuted: primaryEvent.isMuted,
                    subtitle: primaryEvent.subtitle
                )
                DisplayNotifications.postOSD(multiEvent)
            } else {
                DisplayNotifications.postOSD(primaryEvent)
            }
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

        let targets = resolveVolumeTargets()
        guard !targets.isEmpty else { return false }

        return applyVolumeKey(kind: kind, to: targets, showOSD: settings.showOSD)
    }

    private func applyVolumeKey(kind: VolumeKeyKind, to targets: [DisplayInfo], showOSD: Bool) -> Bool {
        guard !targets.isEmpty else { return false }
        var primaryEvent: OSDEvent?
        for display in targets {
            let osdEvent: OSDEvent
            switch kind {
            case .up(let fine):
                osdEvent = VolumeService.shared.stepVolume(for: display, up: true, fine: fine)
            case .down(let fine):
                osdEvent = VolumeService.shared.stepVolume(for: display, up: false, fine: fine)
            case .mute:
                osdEvent = VolumeService.shared.toggleMuteWithOSD(for: display)
            }
            if primaryEvent == nil {
                primaryEvent = osdEvent
            }
        }

        if showOSD, let primaryEvent {
            if targets.count > 1 {
                let multiEvent = OSDEvent(
                    kind: primaryEvent.kind,
                    displayID: primaryEvent.displayID,
                    displayName: "外接显示器 (\(targets.count))",
                    value: primaryEvent.value,
                    isMuted: primaryEvent.isMuted,
                    subtitle: primaryEvent.subtitle
                )
                DisplayNotifications.postOSD(multiEvent)
            } else {
                DisplayNotifications.postOSD(primaryEvent)
            }
        }
        return true
    }

    public func displayUnderMouseCursor() -> DisplayInfo? {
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
