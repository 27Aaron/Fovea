import Foundation
import AppKit
import CoreGraphics
@preconcurrency import ColorSync

public final class GammaService: @unchecked Sendable {
    public static let shared = GammaService()

    public static let minDimmingFactor: Double = 0.1
    public static let maxDimmingFactor: Double = 1.0
    public static let defaultTableSize: Int = 256

    private let lock = NSLock()
    private var activeFactors: [CGDirectDisplayID: Double] = [:]
    private let queue = DispatchQueue(label: "com.temoto.app.gamma", qos: .userInitiated)
    private var observersInstalled = false

    private init() {
        installSystemObservers()
    }

    public static func clampFactor(_ factor: Double) -> Double {
        min(maxDimmingFactor, max(minDimmingFactor, factor))
    }

    /// Maps `0...100` software brightness linearly onto `[0.1, 1.0]`.
    public static func dimmingFactor(forSoftwareBrightnessPercent percent: Double) -> Double {
        let clamped = min(100.0, max(0.0, percent))
        return minDimmingFactor + (clamped / 100.0) * (maxDimmingFactor - minDimmingFactor)
    }

    public static func softwareBrightnessPercent(forDimmingFactor factor: Double) -> Int {
        let clamped = clampFactor(factor)
        let normalized = (clamped - minDimmingFactor) / (maxDimmingFactor - minDimmingFactor)
        return Int((normalized * 100.0).rounded())
    }

    public static func buildDimmingTable(
        factor: Double,
        tableSize: Int = defaultTableSize
    ) -> [CGGammaValue] {
        let count = max(2, tableSize)
        let clamped = Float(clampFactor(factor))
        let denom = Float(count - 1)
        return (0..<count).map { index in
            CGGammaValue((Float(index) / denom) * clamped)
        }
    }

    public func currentDimmingFactor(for displayID: CGDirectDisplayID) -> Double {
        lock.withLock { activeFactors[displayID] ?? 1.0 }
    }

    public func applyDimming(factor: Double, for displayID: CGDirectDisplayID) {
        let clamped = Self.clampFactor(factor)
        lock.withLock {
            if abs(clamped - 1.0) < 0.001 {
                activeFactors.removeValue(forKey: displayID)
            } else {
                activeFactors[displayID] = clamped
            }
        }
        queue.async {
            Self.writeTableSync(factor: clamped, for: displayID)
        }
    }

    @MainActor
    public func setDimmingFactor(
        _ factor: Double,
        for display: DisplayInfo,
        persist: Bool = true
    ) {
        let clamped = Self.clampFactor(factor)
        display.softwareDimmingFactor = clamped
        if persist {
            AppSettings.shared.setSoftwareDimmingFactor(clamped, for: display.displayUUID)
        }
        applyDimming(factor: clamped, for: display.displayID)
    }

    @MainActor
    public func restoreSavedDimming(for display: DisplayInfo) {
        let saved = AppSettings.shared.softwareDimmingFactor(for: display.displayUUID)
        display.softwareDimmingFactor = saved
        if saved < 0.999 {
            applyDimming(factor: saved, for: display.displayID)
        }
    }

    public func resetDisplay(_ displayID: CGDirectDisplayID) {
        _ = lock.withLock {
            activeFactors.removeValue(forKey: displayID)
        }
        queue.async {
            Self.writeTableSync(factor: 1.0, for: displayID)
        }
    }

    /// Drops in-memory state for a disconnected ID while keeping persisted UUID settings.
    public func invalidate(for displayID: CGDirectDisplayID) {
        _ = lock.withLock {
            activeFactors.removeValue(forKey: displayID)
        }
    }

    public func reapplyAllActive() {
        let snapshot = lock.withLock { activeFactors }
        guard !snapshot.isEmpty else { return }
        queue.async {
            for (displayID, factor) in snapshot {
                Self.writeTableSync(factor: factor, for: displayID)
            }
        }
    }

    /// Synchronously resets every online display to an identity gamma table (safe in `applicationWillTerminate`).
    public func restoreAllDisplaysSync() {
        let trackedIDs = lock.withLock { () -> Set<CGDirectDisplayID> in
            let keys = Set(activeFactors.keys)
            activeFactors.removeAll()
            return keys
        }
        let allIDs = trackedIDs.union(CGHelpers.onlineDisplays())
        for displayID in allIDs {
            Self.writeTableSync(factor: 1.0, for: displayID)
        }
    }

    private static func writeTableSync(factor: Double, for displayID: CGDirectDisplayID) {
        var table = buildDimmingTable(factor: factor)
        var green = table
        var blue = table
        _ = CGSetDisplayTransferByTable(displayID, UInt32(table.count), &table, &green, &blue)
    }

    private func installSystemObservers() {
        let shouldInstall: Bool = lock.withLock {
            guard !observersInstalled else { return false }
            observersInstalled = true
            return true
        }
        guard shouldInstall else { return }

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.restoreAllDisplaysSync()
        }

        NotificationCenter.default.addObserver(
            forName: NSScreen.colorSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reapplyAllActive()
        }

        let colorSyncNames = [
            kColorSyncDeviceProfilesNotification,
            kColorSyncDisplayDeviceProfilesNotification
        ].compactMap { $0?.takeUnretainedValue() as String? }

        for name in colorSyncNames {
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(name),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.reapplyAllActive()
            }
        }
    }
}
