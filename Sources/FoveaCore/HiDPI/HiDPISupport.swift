import Foundation
import CoreGraphics

/// Reference-counted suppression for menu panel auto-dismiss notifications.
@MainActor
public final class PanelDismissSuppressor {
    public static let shared = PanelDismissSuppressor()

    private let center: NotificationCenter
    private var activeTokens: Set<UUID> = []

    public init(notificationCenter: NotificationCenter = .default) {
        self.center = notificationCenter
    }

    public var isSuppressed: Bool {
        !activeTokens.isEmpty
    }

    @discardableResult
    public func beginSuppression() -> UUID {
        let wasSuppressed = !activeTokens.isEmpty
        let token = UUID()
        activeTokens.insert(token)
        if !wasSuppressed {
            DisplayNotifications.postPanelSuppressDismiss(true, center: center)
        }
        return token
    }

    public func endSuppression(_ token: UUID, lingerNanoseconds: UInt64 = 500_000_000) {
        guard activeTokens.contains(token) else { return }
        if lingerNanoseconds == 0 {
            endSuppressionImmediately(token)
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: lingerNanoseconds)
            self?.endSuppressionImmediately(token)
        }
    }

    public func endSuppressionImmediately(_ token: UUID) {
        guard activeTokens.remove(token) != nil else { return }
        if activeTokens.isEmpty {
            DisplayNotifications.postPanelSuppressDismiss(false, center: center)
        }
    }
}

internal struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) {
        self.value = value
    }
}

private func foveaHiDPIReconfigCallback(
    _ displayID: CGDirectDisplayID,
    _ flags: CGDisplayChangeSummaryFlags,
    _ userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo else { return }
    let waiter = Unmanaged<DisplayReconfigWaiter>.fromOpaque(userInfo).takeUnretainedValue()
    waiter.handleReconfig(displayID: displayID, flags: flags)
}

internal final class DisplayReconfigWaiter: @unchecked Sendable {
    static let shared = DisplayReconfigWaiter()

    private final class PendingWaiter: @unchecked Sendable {
        let id = UUID()
        let displayID: CGDirectDisplayID
        let matchingFlags: CGDisplayChangeSummaryFlags
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?

        init(
            displayID: CGDirectDisplayID,
            matchingFlags: CGDisplayChangeSummaryFlags,
            continuation: CheckedContinuation<Bool, Never>
        ) {
            self.displayID = displayID
            self.matchingFlags = matchingFlags
            self.continuation = continuation
        }

        func matches(displayID: CGDirectDisplayID, flags: CGDisplayChangeSummaryFlags) -> Bool {
            guard self.displayID == displayID else { return false }
            if matchingFlags.isEmpty { return true }
            return !flags.intersection(matchingFlags).isEmpty
        }

        func finish(_ matched: Bool) {
            let cont: CheckedContinuation<Bool, Never>? = lock.withLock {
                let c = continuation
                continuation = nil
                return c
            }
            cont?.resume(returning: matched)
        }
    }

    private let lock = NSLock()
    private let registrationLock = NSLock()
    private var registered = false
    private var waiters: [UUID: PendingWaiter] = [:]

    private init() {}

    private func ensureRegistered() {
        registrationLock.lock()
        defer { registrationLock.unlock() }
        guard !registered else { return }
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        if CGDisplayRegisterReconfigurationCallback(foveaHiDPIReconfigCallback, pointer) == .success {
            registered = true
        }
    }

    @discardableResult
    func next(
        for displayID: CGDirectDisplayID,
        matching flags: CGDisplayChangeSummaryFlags,
        timeout: TimeInterval
    ) async -> Bool {
        ensureRegistered()
        return await withCheckedContinuation { continuation in
            let waiter = PendingWaiter(
                displayID: displayID,
                matchingFlags: flags,
                continuation: continuation
            )
            lock.withLock {
                waiters[waiter.id] = waiter
            }

            let delay = max(0.05, timeout)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else {
                    waiter.finish(false)
                    return
                }
                let removed = self.lock.withLock { self.waiters.removeValue(forKey: waiter.id) }
                removed?.finish(false)
            }
        }
    }

    fileprivate func handleReconfig(displayID: CGDirectDisplayID, flags: CGDisplayChangeSummaryFlags) {
        if flags.contains(.beginConfigurationFlag) {
            return
        }
        let matched: [PendingWaiter] = lock.withLock {
            var hit: [PendingWaiter] = []
            for (id, waiter) in waiters where waiter.matches(displayID: displayID, flags: flags) {
                hit.append(waiter)
                waiters.removeValue(forKey: id)
            }
            return hit
        }
        for waiter in matched {
            waiter.finish(true)
        }
    }
}
