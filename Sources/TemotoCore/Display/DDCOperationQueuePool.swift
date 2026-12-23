import Foundation
import CoreGraphics

/// One serial queue per display so a slow I2C channel cannot stall other displays.
public final class DDCOperationQueuePool: @unchecked Sendable {
    private let lock = NSLock()
    private var queues: [CGDirectDisplayID: DispatchQueue] = [:]
    private var activeHoldReleaseSemaphore: DispatchSemaphore?
    private var activeHoldTimeout: TimeInterval = 0

    public init() {}

    public func queue(for displayID: CGDirectDisplayID) -> DispatchQueue {
        lock.lock()
        defer { lock.unlock() }
        if let existing = queues[displayID] {
            return existing
        }
        let q = DispatchQueue(
            label: "com.temoto.app.ddc.display.\(displayID)",
            qos: .userInitiated
        )
        queues[displayID] = q
        if let sem = activeHoldReleaseSemaphore {
            let timeout = activeHoldTimeout
            q.async {
                _ = sem.wait(timeout: .now() + timeout)
            }
        }
        return q
    }

    public func removeQueue(for displayID: CGDirectDisplayID) {
        lock.lock()
        queues.removeValue(forKey: displayID)
        lock.unlock()
    }

    /// Pauses all display queues until the returned closure runs or `timeout` elapses.
    /// Calls `onDrained` once queued work finishes or `timeout` expires.
    public func hold(
        timeout: TimeInterval = 15.0,
        onDrained: @escaping @Sendable () -> Void
    ) -> @Sendable () -> Void {
        let clampedTimeout = max(0.1, timeout)
        let releaseGate = HoldReleaseGate()

        let snapshot: [DispatchQueue]
        lock.lock()
        snapshot = Array(queues.values)
        let newQueueSem = DispatchSemaphore(value: 0)
        activeHoldReleaseSemaphore = newQueueSem
        activeHoldTimeout = clampedTimeout
        lock.unlock()

        let drainedGroup = DispatchGroup()
        var perQueueSemaphores: [DispatchSemaphore] = []
        perQueueSemaphores.reserveCapacity(snapshot.count)

        for q in snapshot {
            let sem = DispatchSemaphore(value: 0)
            perQueueSemaphores.append(sem)
            drainedGroup.enter()
            q.async {
                drainedGroup.leave()
                _ = sem.wait(timeout: .now() + clampedTimeout)
            }
        }

        let allSemaphores = perQueueSemaphores
        let releaseBlock: @Sendable () -> Void = { [weak self] in
            guard releaseGate.claim() else { return }
            self?.lock.lock()
            if self?.activeHoldReleaseSemaphore === newQueueSem {
                self?.activeHoldReleaseSemaphore = nil
                self?.activeHoldTimeout = 0
            }
            self?.lock.unlock()
            for sem in allSemaphores {
                sem.signal()
            }
            // Unblock queues created while the hold was active.
            for _ in 0..<16 {
                newQueueSem.signal()
            }
        }

        DispatchQueue.global(qos: .userInitiated).async {
            _ = drainedGroup.wait(timeout: .now() + clampedTimeout)
            onDrained()
        }

        return releaseBlock
    }
}

private final class HoldReleaseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var released = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !released else { return false }
        released = true
        return true
    }
}

public struct DDCOperationGeneration: Sendable {
    public struct Token: Equatable, Sendable {
        public let topology: UInt64
        public let request: UInt64
    }

    private var topologyByDisplay: [CGDirectDisplayID: UInt64] = [:]
    private var requestByDisplay: [CGDirectDisplayID: UInt64] = [:]

    public init() {}

    public func currentToken(for displayID: CGDirectDisplayID) -> Token {
        Token(
            topology: topologyByDisplay[displayID] ?? 0,
            request: requestByDisplay[displayID] ?? 0
        )
    }

    @discardableResult
    public mutating func nextRequest(for displayID: CGDirectDisplayID) -> Token {
        let topology = topologyByDisplay[displayID] ?? 0
        let next = (requestByDisplay[displayID] ?? 0) &+ 1
        requestByDisplay[displayID] = next
        return Token(topology: topology, request: next)
    }

    public mutating func invalidate(displayID: CGDirectDisplayID) {
        topologyByDisplay[displayID] = (topologyByDisplay[displayID] ?? 0) &+ 1
        requestByDisplay[displayID] = (requestByDisplay[displayID] ?? 0) &+ 1
    }

    public func isCurrentTopology(_ token: Token, for displayID: CGDirectDisplayID) -> Bool {
        (topologyByDisplay[displayID] ?? 0) == token.topology
    }

    public func isLatestRequest(_ token: Token, for displayID: CGDirectDisplayID) -> Bool {
        isCurrentTopology(token, for: displayID)
            && (requestByDisplay[displayID] ?? 0) == token.request
    }
}
