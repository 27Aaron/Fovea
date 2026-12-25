import Foundation
import IOKit.pwr_mgt

public enum KeepAwakeDuration: String, CaseIterable, Codable, Equatable, Sendable {
    case untilTurnedOff
    case minutes15
    case minutes30
    case hour1
    case hours2
    case hours4
    case hours8

    public var seconds: TimeInterval? {
        switch self {
        case .untilTurnedOff: return nil
        case .minutes15: return 15 * 60
        case .minutes30: return 30 * 60
        case .hour1: return 60 * 60
        case .hours2: return 2 * 60 * 60
        case .hours4: return 4 * 60 * 60
        case .hours8: return 8 * 60 * 60
        }
    }

    public var label: String {
        switch self {
        case .untilTurnedOff: return FoveaL10n.tr("awake.duration.indefinite", default: "持续保持唤醒")
        case .minutes15: return FoveaL10n.tr("awake.duration.15m", default: "15 分钟")
        case .minutes30: return FoveaL10n.tr("awake.duration.30m", default: "30 分钟")
        case .hour1: return FoveaL10n.tr("awake.duration.1h", default: "1 小时")
        case .hours2: return FoveaL10n.tr("awake.duration.2h", default: "2 小时")
        case .hours4: return FoveaL10n.tr("awake.duration.4h", default: "4 小时")
        case .hours8: return FoveaL10n.tr("awake.duration.8h", default: "8 小时")
        }
    }

    public var shortTag: String {
        switch self {
        case .untilTurnedOff: return FoveaL10n.tr("awake.short.indefinite", default: "常亮")
        case .minutes15: return FoveaL10n.tr("awake.short.15m", default: "15分")
        case .minutes30: return FoveaL10n.tr("awake.short.30m", default: "30分")
        case .hour1: return FoveaL10n.tr("awake.short.1h", default: "1时")
        case .hours2: return FoveaL10n.tr("awake.short.2h", default: "2时")
        case .hours4: return FoveaL10n.tr("awake.short.4h", default: "4时")
        case .hours8: return FoveaL10n.tr("awake.short.8h", default: "8时")
        }
    }
}

@MainActor
public final class KeepAwakeService {
    public static let shared = KeepAwakeService()

    public private(set) var isActive: Bool = false
    public private(set) var duration: KeepAwakeDuration = .untilTurnedOff
    public private(set) var expiresAt: Date?

    private var assertionID: IOPMAssertionID = 0
    nonisolated(unsafe) private var expiryTimer: Timer?

    private init() {}

    deinit {
        expiryTimer?.invalidate()
    }

    /// Controlled by managed preference `fovea.disableKeepAwake`.
    public static func isDisabledByPolicy(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: "fovea.disableKeepAwake")
    }

    public var isDisabledByPolicy: Bool {
        Self.isDisabledByPolicy()
    }

    public func setActive(_ active: Bool) {
        guard active != isActive else { return }
        clearExpiryTimer()
        if active {
            guard !isDisabledByPolicy, createAssertion() else { return }
            isActive = true
        } else {
            releaseAssertion()
            isActive = false
        }
        postStateChanged()
    }

    public func start(duration: KeepAwakeDuration) {
        setActive(true)
        guard isActive else { return }
        clearExpiryTimer()
        self.duration = duration
        if let seconds = duration.seconds {
            let endDate = Date().addingTimeInterval(seconds)
            expiresAt = endDate
            // Fire-date timers still expire promptly if the Mac sleeps past the target time.
            let timer = Timer(fire: endDate, interval: 0, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setActive(false)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            expiryTimer = timer
        }
        postStateChanged()
    }

    public func toggle() {
        if isActive {
            setActive(false)
        } else {
            start(duration: .untilTurnedOff)
        }
    }

    /// Creates the new assertion before releasing the old one so sleep prevention has no gap.
    public func syncAssertionType() {
        guard isActive else { return }
        let oldID = assertionID
        if createAssertion(), oldID != 0 {
            IOPMAssertionRelease(oldID)
        }
    }

    public func prepareForTermination() {
        clearExpiryTimer()
        releaseAssertion()
        isActive = false
    }

    private func createAssertion() -> Bool {
        let assertionType = AppSettings.shared.keepAwakeDisplaysOn
            ? kIOPMAssertionTypePreventUserIdleDisplaySleep
            : kIOPMAssertionTypePreventUserIdleSystemSleep
        var newID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            assertionType as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Fovea Keep Awake" as CFString,
            &newID
        )
        guard status == kIOReturnSuccess else { return false }
        assertionID = newID
        return true
    }

    private func releaseAssertion() {
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
    }

    private func clearExpiryTimer() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        expiresAt = nil
        duration = .untilTurnedOff
    }

    private func postStateChanged() {
        NotificationCenter.default.post(name: .foveaSystemToolsStateDidChange, object: self)
    }
}
