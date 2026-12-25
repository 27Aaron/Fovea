import Foundation
import AppKit
import CoreGraphics
@preconcurrency import ColorSync

public struct GammaTable: Equatable, Sendable {
    public let red: [CGGammaValue]
    public let green: [CGGammaValue]
    public let blue: [CGGammaValue]

    public init(red: [CGGammaValue], green: [CGGammaValue], blue: [CGGammaValue]) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public var sampleCount: UInt32 {
        UInt32(min(red.count, min(green.count, blue.count)))
    }

    public var isValid: Bool {
        sampleCount >= 2 && red.count == green.count && green.count == blue.count
    }

    public var hasNonZeroSignal: Bool {
        red.contains(where: { $0 > 0.001 })
            || green.contains(where: { $0 > 0.001 })
            || blue.contains(where: { $0 > 0.001 })
    }

    public func scaled(by factor: Double, allowZero: Bool = false) -> GammaTable {
        if allowZero && factor <= 0.0001 {
            let count = Int(sampleCount)
            let zeros = [CGGammaValue](repeating: 0.0, count: count)
            return GammaTable(red: zeros, green: zeros, blue: zeros)
        }
        let clamped = GammaService.clampFactor(factor)
        if abs(clamped - 1.0) < 0.0005 {
            return self
        }
        let gain = Float(clamped)
        return GammaTable(
            red: red.map { min(1.0, max(0.0, $0 * gain)) },
            green: green.map { min(1.0, max(0.0, $0 * gain)) },
            blue: blue.map { min(1.0, max(0.0, $0 * gain)) }
        )
    }

    public func scaledForBoost(by factor: Double) -> GammaTable {
        let clamped = min(4.0, max(1.0, factor))
        if abs(clamped - 1.0) < 0.0005 {
            return self
        }
        let gain = Float(clamped)
        return GammaTable(
            red: red.map { max(0.0, $0 * gain) },
            green: green.map { max(0.0, $0 * gain) },
            blue: blue.map { max(0.0, $0 * gain) }
        )
    }

    public static func identity(size: Int = GammaService.defaultTableSize) -> GammaTable {
        let count = max(2, size)
        let denom = Float(count - 1)
        let ramp = (0..<count).map { CGGammaValue(Float($0) / denom) }
        return GammaTable(red: ramp, green: ramp, blue: ramp)
    }
}

public protocol GammaHardware: AnyObject, Sendable {
    func captureTable(for displayID: CGDirectDisplayID) -> GammaTable?
    @discardableResult
    func applyTable(_ table: GammaTable, to displayID: CGDirectDisplayID) -> Bool
    func restoreColorSyncSettings()
}

public final class CoreGraphicsGammaHardware: GammaHardware {
    public static let shared = CoreGraphicsGammaHardware()

    private init() {}

    public func captureTable(for displayID: CGDirectDisplayID) -> GammaTable? {
        let rawCapacity = CGDisplayGammaTableCapacity(displayID)
        let capacity = rawCapacity > 0 ? rawCapacity : UInt32(GammaService.defaultTableSize)
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = [CGGammaValue](repeating: 0, count: Int(capacity))
        var blue = [CGGammaValue](repeating: 0, count: Int(capacity))
        var sampleCount: UInt32 = 0

        let status = red.withUnsafeMutableBufferPointer { rPtr in
            green.withUnsafeMutableBufferPointer { gPtr in
                blue.withUnsafeMutableBufferPointer { bPtr in
                    CGGetDisplayTransferByTable(
                        displayID,
                        capacity,
                        rPtr.baseAddress,
                        gPtr.baseAddress,
                        bPtr.baseAddress,
                        &sampleCount
                    )
                }
            }
        }
        guard status == .success, sampleCount >= 2 else { return nil }
        let count = Int(sampleCount)
        return GammaTable(
            red: Array(red.prefix(count)),
            green: Array(green.prefix(count)),
            blue: Array(blue.prefix(count))
        )
    }

    @discardableResult
    public func applyTable(_ table: GammaTable, to displayID: CGDirectDisplayID) -> Bool {
        guard table.isValid else { return false }
        let status = table.red.withUnsafeBufferPointer { rPtr in
            table.green.withUnsafeBufferPointer { gPtr in
                table.blue.withUnsafeBufferPointer { bPtr in
                    CGSetDisplayTransferByTable(
                        displayID,
                        table.sampleCount,
                        rPtr.baseAddress,
                        gPtr.baseAddress,
                        bPtr.baseAddress
                    )
                }
            }
        }
        return status == .success
    }

    public func restoreColorSyncSettings() {
        CGDisplayRestoreColorSyncSettings()
    }
}

public final class GammaService: @unchecked Sendable {
    public static let shared = GammaService()

    public static let minDimmingFactor: Double = 0.1
    public static let maxDimmingFactor: Double = 1.0
    public static let defaultTableSize: Int = 256

    private let hardware: GammaHardware
    private let lock = NSLock()
    private var activeFactors: [CGDirectDisplayID: Double] = [:]
    private var activeBoostFactors: [CGDirectDisplayID: Double] = [:]
    private var blankedDisplays: Set<CGDirectDisplayID> = []
    private var displayGenerations: [CGDirectDisplayID: UInt64] = [:]
    private var baselineTables: [CGDirectDisplayID: GammaTable] = [:]
    private var lastAppliedTables: [CGDirectDisplayID: GammaTable] = [:]
    private let queue = DispatchQueue(label: "com.fovea.app.gamma", qos: .userInitiated)
    private var observersInstalled = false
    private var notificationTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []

    public init(
        hardware: GammaHardware = CoreGraphicsGammaHardware.shared,
        observeSystemNotifications: Bool = true
    ) {
        self.hardware = hardware
        if observeSystemNotifications {
            installSystemObservers()
        }
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        for token in distributedTokens {
            DistributedNotificationCenter.default().removeObserver(token)
        }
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

    public func currentBoostFactor(for displayID: CGDirectDisplayID) -> Double {
        lock.withLock { activeBoostFactors[displayID] ?? 1.0 }
    }

    /// Scales an external HDR display's transfer table above 1.0 while preserving its ICC baseline LUT.
    public func setBoostFactor(_ factor: Double, for displayID: CGDirectDisplayID) {
        let clamped = min(4.0, max(1.0, factor))
        let isIdentity = abs(clamped - 1.0) < 0.001

        let (generation, dimFactor, isBlanked): (UInt64, Double, Bool) = lock.withLock {
            if isIdentity {
                activeBoostFactors.removeValue(forKey: displayID)
            } else {
                activeBoostFactors[displayID] = clamped
            }
            return (
                displayGenerations[displayID] ?? 0,
                activeFactors[displayID] ?? 1.0,
                blankedDisplays.contains(displayID)
            )
        }

        queue.async { [self] in
            guard self.isCurrentGeneration(generation, for: displayID) else { return }
            guard !isBlanked else { return }
            if isIdentity && abs(dimFactor - 1.0) < 0.001 {
                self.restoreDisplayOnQueue(displayID)
            } else if !isIdentity {
                self.applyBoostOnQueue(factor: clamped, for: displayID)
            } else {
                self.applyDimmingOnQueue(factor: dimFactor, for: displayID)
            }
        }
    }

    public func applyDimming(factor: Double, for displayID: CGDirectDisplayID) {
        let clamped = Self.clampFactor(factor)
        let shouldRestore = abs(clamped - 1.0) < 0.001

        let (generation, activeBoost): (UInt64, Double) = lock.withLock {
            blankedDisplays.remove(displayID)
            if shouldRestore {
                activeFactors.removeValue(forKey: displayID)
            } else {
                activeFactors[displayID] = clamped
            }
            return (displayGenerations[displayID] ?? 0, activeBoostFactors[displayID] ?? 1.0)
        }

        queue.async { [self] in
            guard self.isCurrentGeneration(generation, for: displayID) else { return }
            if shouldRestore {
                if activeBoost > 1.001 {
                    self.applyBoostOnQueue(factor: activeBoost, for: displayID)
                } else {
                    self.restoreDisplayOnQueue(displayID)
                }
            } else {
                self.applyDimmingOnQueue(factor: clamped, for: displayID)
            }
        }
    }

    /// Applies an all-zero gamma table while preserving the unmodified ICC baseline LUT for later restoration.
    public func applySoftwareBlanking(for displayID: CGDirectDisplayID) {
        let generation: UInt64 = lock.withLock {
            blankedDisplays.insert(displayID)
            return displayGenerations[displayID] ?? 0
        }
        queue.async { [self] in
            guard self.isCurrentGeneration(generation, for: displayID) else { return }
            self.applyBlankingOnQueue(for: displayID)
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
        let generation: UInt64 = lock.withLock {
            activeFactors.removeValue(forKey: displayID)
            activeBoostFactors.removeValue(forKey: displayID)
            blankedDisplays.remove(displayID)
            return displayGenerations[displayID] ?? 0
        }
        queue.async { [self] in
            guard self.isCurrentGeneration(generation, for: displayID) else { return }
            self.restoreDisplayOnQueue(displayID)
        }
    }

    /// Drops in-memory state for a disconnected ID; persisted UUID settings stay intact.
    public func invalidate(for displayID: CGDirectDisplayID) {
        lock.withLock {
            displayGenerations[displayID] = (displayGenerations[displayID] ?? 0) &+ 1
            activeFactors.removeValue(forKey: displayID)
            activeBoostFactors.removeValue(forKey: displayID)
            blankedDisplays.remove(displayID)
        }
        queue.async { [self] in
            self.lock.withLock {
                self.baselineTables.removeValue(forKey: displayID)
                self.lastAppliedTables.removeValue(forKey: displayID)
            }
        }
    }

    /// Re-captures fresh ICC baselines when macOS updates color profiles, then reapplies active dimming, boost, or blanking.
    public func reapplyAllActive() {
        queue.async { [self] in
            let (factors, boosts, blanked) = self.lock.withLock {
                (self.activeFactors, self.activeBoostFactors, self.blankedDisplays)
            }
            let allIDs = Set(factors.keys).union(boosts.keys).union(blanked)
            guard !allIDs.isEmpty else { return }
            for displayID in allIDs {
                if let live = self.hardware.captureTable(for: displayID), live.isValid, live.hasNonZeroSignal {
                    let lastApplied = self.lock.withLock { self.lastAppliedTables[displayID] }
                    if lastApplied == nil || !Self.tablesApproximatelyEqual(live, lastApplied!) {
                        self.lock.withLock {
                            self.baselineTables[displayID] = live
                        }
                    }
                }
                if blanked.contains(displayID) {
                    self.applyBlankingOnQueue(for: displayID)
                } else if let boost = boosts[displayID], boost > 1.001 {
                    self.applyBoostOnQueue(factor: boost, for: displayID)
                } else if let factor = factors[displayID] {
                    self.applyDimmingOnQueue(factor: factor, for: displayID)
                }
            }
        }
    }

    public func flushSync() {
        queue.sync {}
    }

    /// Synchronously restores every dimmed display to its captured ICC baseline LUT (safe in `applicationWillTerminate`).
    public func restoreAllDisplaysSync() {
        queue.sync {
            let baselines: [CGDirectDisplayID: GammaTable] = self.lock.withLock {
                let copy = self.baselineTables
                self.activeFactors.removeAll()
                self.activeBoostFactors.removeAll()
                self.blankedDisplays.removeAll()
                self.baselineTables.removeAll()
                self.lastAppliedTables.removeAll()
                return copy
            }
            guard !baselines.isEmpty else { return }
            var anyFailed = false
            for (displayID, table) in baselines {
                if !self.hardware.applyTable(table, to: displayID) {
                    anyFailed = true
                }
            }
            if anyFailed {
                self.hardware.restoreColorSyncSettings()
            }
        }
    }

    private func isCurrentGeneration(_ generation: UInt64, for displayID: CGDirectDisplayID) -> Bool {
        lock.withLock { (displayGenerations[displayID] ?? 0) == generation }
    }

    private func ensureBaselineOnQueue(for displayID: CGDirectDisplayID) -> GammaTable {
        if let cached = lock.withLock({ baselineTables[displayID] }) {
            return cached
        }
        let captured = hardware.captureTable(for: displayID)
        let baseline = (captured?.isValid == true && captured?.hasNonZeroSignal == true)
            ? captured!
            : GammaTable.identity()
        return lock.withLock {
            if let existing = baselineTables[displayID] {
                return existing
            }
            baselineTables[displayID] = baseline
            return baseline
        }
    }

    private func applyDimmingOnQueue(factor: Double, for displayID: CGDirectDisplayID) {
        let baseline = ensureBaselineOnQueue(for: displayID)
        let scaled = baseline.scaled(by: factor)
        if hardware.applyTable(scaled, to: displayID) {
            lock.withLock {
                lastAppliedTables[displayID] = scaled
            }
        }
    }

    private func applyBoostOnQueue(factor: Double, for displayID: CGDirectDisplayID) {
        let baseline = ensureBaselineOnQueue(for: displayID)
        let boosted = baseline.scaledForBoost(by: factor)
        if hardware.applyTable(boosted, to: displayID) {
            lock.withLock {
                lastAppliedTables[displayID] = boosted
            }
        }
    }

    private func applyBlankingOnQueue(for displayID: CGDirectDisplayID) {
        let baseline = ensureBaselineOnQueue(for: displayID)
        let blanked = baseline.scaled(by: 0.0, allowZero: true)
        if hardware.applyTable(blanked, to: displayID) {
            lock.withLock {
                lastAppliedTables[displayID] = blanked
            }
        }
    }

    private func restoreDisplayOnQueue(_ displayID: CGDirectDisplayID) {
        let saved: GammaTable? = lock.withLock {
            lastAppliedTables.removeValue(forKey: displayID)
            return baselineTables.removeValue(forKey: displayID)
        }
        guard let saved else { return }
        if !hardware.applyTable(saved, to: displayID) {
            hardware.restoreColorSyncSettings()
        }
    }

    private static func tablesApproximatelyEqual(_ lhs: GammaTable, _ rhs: GammaTable) -> Bool {
        guard lhs.sampleCount == rhs.sampleCount else { return false }
        let tolerance: Float = 0.002
        for i in 0..<Int(lhs.sampleCount) {
            if abs(lhs.red[i] - rhs.red[i]) > tolerance
                || abs(lhs.green[i] - rhs.green[i]) > tolerance
                || abs(lhs.blue[i] - rhs.blue[i]) > tolerance {
                return false
            }
        }
        return true
    }

    private func installSystemObservers() {
        let shouldInstall: Bool = lock.withLock {
            guard !observersInstalled else { return false }
            observersInstalled = true
            return true
        }
        guard shouldInstall else { return }

        let termToken = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.restoreAllDisplaysSync()
        }

        let spaceToken = NotificationCenter.default.addObserver(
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

        var distTokens: [NSObjectProtocol] = []
        for name in colorSyncNames {
            let token = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(name),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.reapplyAllActive()
            }
            distTokens.append(token)
        }

        lock.withLock {
            notificationTokens = [termToken, spaceToken]
            distributedTokens = distTokens
        }
    }
}
