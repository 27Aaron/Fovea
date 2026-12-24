import Foundation
import CoreGraphics

/// One serial queue per display so a slow I2C channel cannot stall other displays.
public final class DDCOperationQueuePool: @unchecked Sendable {
    private final class HoldEpoch: @unchecked Sendable {
        var depth: Int = 1
        var isDrained: Bool = false
        var barrierSemaphores: [DispatchSemaphore] = []
        var drainedWaiters: [@Sendable () -> Void] = []
        let drainedGroup = DispatchGroup()
        let timeout: TimeInterval
        var expiryWorkItem: DispatchWorkItem?

        init(timeout: TimeInterval, initialWaiter: @escaping @Sendable () -> Void) {
            self.timeout = timeout
            self.drainedWaiters = [initialWaiter]
        }
    }

    private let lock = NSLock()
    private var queues: [CGDirectDisplayID: DispatchQueue] = [:]
    private var activeEpoch: HoldEpoch?

    public init() {}

    public func queue(for displayID: CGDirectDisplayID) -> DispatchQueue {
        lock.lock()
        defer { lock.unlock() }
        if let existing = queues[displayID] {
            return existing
        }
        let q = DispatchQueue(
            label: "com.fovea.app.ddc.display.\(displayID)",
            qos: .userInitiated
        )
        queues[displayID] = q
        if let epoch = activeEpoch {
            let sem = DispatchSemaphore(value: 0)
            epoch.barrierSemaphores.append(sem)
            let timeout = epoch.timeout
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

        lock.lock()
        if let existing = activeEpoch {
            existing.depth += 1
            let alreadyDrained = existing.isDrained
            if !alreadyDrained {
                existing.drainedWaiters.append(onDrained)
            }
            lock.unlock()

            if alreadyDrained {
                DispatchQueue.global(qos: .userInitiated).async {
                    onDrained()
                }
            }
            return makeReleaseBlock(for: existing, gate: releaseGate)
        }

        let epoch = HoldEpoch(timeout: clampedTimeout, initialWaiter: onDrained)
        activeEpoch = epoch
        let snapshot = Array(queues.values)
        epoch.barrierSemaphores.reserveCapacity(snapshot.count)

        var pairs: [(DispatchQueue, DispatchSemaphore)] = []
        pairs.reserveCapacity(snapshot.count)
        for q in snapshot {
            let sem = DispatchSemaphore(value: 0)
            epoch.barrierSemaphores.append(sem)
            epoch.drainedGroup.enter()
            pairs.append((q, sem))
        }

        let expiryItem = DispatchWorkItem { [weak self, weak epoch] in
            guard let self, let epoch else { return }
            self.expireEpochIfActive(epoch)
        }
        epoch.expiryWorkItem = expiryItem
        lock.unlock()

        for (q, sem) in pairs {
            q.async {
                epoch.drainedGroup.leave()
                _ = sem.wait(timeout: .now() + clampedTimeout)
            }
        }

        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + clampedTimeout,
            execute: expiryItem
        )

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = epoch.drainedGroup.wait(timeout: .now() + clampedTimeout)
            guard let self else {
                onDrained()
                return
            }
            let waiters: [@Sendable () -> Void]
            self.lock.lock()
            epoch.isDrained = true
            waiters = epoch.drainedWaiters
            epoch.drainedWaiters.removeAll()
            self.lock.unlock()
            for waiter in waiters {
                waiter()
            }
        }

        return makeReleaseBlock(for: epoch, gate: releaseGate)
    }

    private func makeReleaseBlock(
        for epoch: HoldEpoch,
        gate: HoldReleaseGate
    ) -> @Sendable () -> Void {
        { [weak self] in
            guard gate.claim(), let self else { return }
            var semaphoresToSignal: [DispatchSemaphore] = []
            var expiryToCancel: DispatchWorkItem?

            self.lock.lock()
            if epoch.depth > 0 {
                epoch.depth -= 1
            }
            if epoch.depth == 0 {
                if self.activeEpoch === epoch {
                    self.activeEpoch = nil
                }
                semaphoresToSignal = epoch.barrierSemaphores
                epoch.barrierSemaphores.removeAll()
                expiryToCancel = epoch.expiryWorkItem
                epoch.expiryWorkItem = nil
            }
            self.lock.unlock()

            expiryToCancel?.cancel()
            for sem in semaphoresToSignal {
                sem.signal()
            }
        }
    }

    private func expireEpochIfActive(_ epoch: HoldEpoch) {
        var semaphoresToSignal: [DispatchSemaphore] = []
        lock.lock()
        if activeEpoch === epoch {
            activeEpoch = nil
            semaphoresToSignal = epoch.barrierSemaphores
            epoch.barrierSemaphores.removeAll()
            epoch.expiryWorkItem = nil
        }
        lock.unlock()
        for sem in semaphoresToSignal {
            sem.signal()
        }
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
