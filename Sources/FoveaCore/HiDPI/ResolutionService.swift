import Foundation
import CoreGraphics
import IOKit
import CFoveaBridge

private let _slsSetDisplayRotation = privateSymbol(
    PrivateFramework.skyLight,
    "SLSSetDisplayRotation",
    as: (@convention(c) (CGDirectDisplayID, Int32) -> CGError).self
)

public struct LogicalResolution: Equatable, Hashable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var label: String {
        "\(width)×\(height)"
    }
}

public struct DisplayModeSnapshot: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let isHiDPI: Bool
    public let isVirtualMirrorStop: Bool
    public let modeID: Int32

    public init(
        width: Int,
        height: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        refreshRate: Double,
        isHiDPI: Bool,
        isVirtualMirrorStop: Bool,
        modeID: Int32
    ) {
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.isHiDPI = isHiDPI
        self.isVirtualMirrorStop = isVirtualMirrorStop
        self.modeID = modeID
    }

    public init(mode: DisplayMode) {
        self.width = mode.width
        self.height = mode.height
        self.pixelWidth = mode.pixelWidth
        self.pixelHeight = mode.pixelHeight
        self.refreshRate = mode.refreshRate
        self.isHiDPI = mode.isHiDPI
        self.isVirtualMirrorStop = mode.isVirtualMirrorStop
        self.modeID = mode.id
    }
}

public struct CGSModeRecord: Equatable, Sendable {
    public let id: Int32
    public let width: Int
    public let height: Int
    public let freq: Int
    public let density: Float
    public let flags: UInt32

    public init(id: Int32, width: Int, height: Int, freq: Int, density: Float, flags: UInt32) {
        self.id = id
        self.width = width
        self.height = height
        self.freq = freq
        self.density = density
        self.flags = flags
    }
}

public final class ResolutionService: @unchecked Sendable {
    public static let shared = ResolutionService()

    private typealias IsDisplayModeVRRFn = @convention(c) (CGDirectDisplayID, Int32) -> Bool

    private static let slsIsDisplayModeVRR: IsDisplayModeVRRFn? = privateSymbol(
        PrivateFramework.skyLight,
        "SLSIsDisplayModeVRR",
        as: IsDisplayModeVRRFn.self
    )

    private static let cgsUnusableDesktopFlag: UInt32 = 0x4000_0000

    private let snapshotLock = NSLock()
    private var sleepSnapshots: [String: DisplayModeSnapshot] = [:]
    private var sleepTopologyUUIDs: Set<String>?

    @MainActor
    private var scheduledRefreshTasks: [CGDirectDisplayID: (token: UUID, task: Task<Void, Never>)] = [:]
    @MainActor
    private var refreshGenerationByDisplay: [CGDirectDisplayID: UInt64] = [:]
    @MainActor
    private var wakeRestoreTask: Task<Void, Never>?

    private init() {}

    /// Returns `(0, 0)` when unavailable.
    public func nativeResolution(for displayID: CGDirectDisplayID) -> (width: Int, height: Int) {
        let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode],
              !rawModes.isEmpty else {
            if let cur = CGDisplayCopyDisplayMode(displayID) {
                return (cur.pixelWidth, cur.pixelHeight)
            }
            return (0, 0)
        }
        return Self.nativePixelDimensions(from: rawModes)
    }

    public func availableModes(for displayID: CGDirectDisplayID) -> [DisplayMode] {
        let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode],
              !rawModes.isEmpty else {
            return []
        }

        let (nativeW, nativeH) = Self.nativePixelDimensions(from: rawModes)
        let nativeAspect = nativeH > 0 ? Double(nativeW) / Double(nativeH) : 0
        let cgsRecords = Self.readCGSModeRecords(for: displayID)
        let variableIDs = Self.detectVariableRefreshModeIDs(
            from: cgsRecords,
            isVRR: Self.slsIsDisplayModeVRR.map { fn in { id in fn(displayID, id) } }
        )
        let isBuiltin = CGHelpers.isBuiltin(displayID)
        let minVRRRate = variableIDs.isEmpty ? nil : Self.readMinVariableRefreshRate(for: displayID)

        var seenIDs = Set<Int32>()
        var modes: [DisplayMode] = []
        modes.reserveCapacity(rawModes.count + cgsRecords.count)

        for raw in rawModes {
            let modeID = raw.ioDisplayModeID
            guard seenIDs.insert(modeID).inserted else { continue }
            guard raw.isUsableForDesktopGUI() else { continue }

            let w = raw.width
            let h = raw.height
            let pw = raw.pixelWidth
            let ph = raw.pixelHeight
            guard w > 0, h > 0, pw > 0, ph > 0 else { continue }
            let isVRR = variableIDs.contains(modeID)

            modes.append(DisplayMode(
                id: modeID,
                width: w,
                height: h,
                pixelWidth: pw,
                pixelHeight: ph,
                refreshRate: raw.refreshRate,
                isHiDPI: pw > w,
                isNative: nativeW > 0 && pw >= nativeW && ph >= nativeH,
                isVirtualMirrorStop: false,
                isVariableRefresh: isVRR,
                minVariableRefreshRate: isVRR ? minVRRRate : nil,
                isBuiltinProMotion: isVRR && isBuiltin && raw.refreshRate >= 100.0
            ))
        }

        for record in cgsRecords {
            if (record.flags & Self.cgsUnusableDesktopFlag) != 0 { continue }
            guard record.density.isFinite, record.density >= 1.5, record.density <= 8.0 else { continue }
            guard !seenIDs.contains(record.id) else { continue }
            guard record.width > 0, record.height > 0 else { continue }

            // Drop off-aspect hidden modes (e.g. 4:3 on 16:9) that render pillar-boxed.
            if nativeAspect > 0 {
                let modeAspect = Double(record.width) / Double(record.height)
                if abs(modeAspect - nativeAspect) / nativeAspect >= 0.02 {
                    continue
                }
            }

            let pw = Int((Float(record.width) * record.density).rounded())
            let ph = Int((Float(record.height) * record.density).rounded())
            guard pw > record.width else { continue }

            seenIDs.insert(record.id)
            let isVRR = variableIDs.contains(record.id)
            let rate = Double(record.freq)
            modes.append(DisplayMode(
                id: record.id,
                width: record.width,
                height: record.height,
                pixelWidth: pw,
                pixelHeight: ph,
                refreshRate: rate,
                isHiDPI: true,
                isNative: nativeW > 0 && pw >= nativeW && ph >= nativeH,
                isVirtualMirrorStop: false,
                isVariableRefresh: isVRR,
                minVariableRefreshRate: isVRR ? minVRRRate : nil,
                isBuiltinProMotion: isVRR && isBuiltin && rate >= 100.0
            ))
        }

        return Self.deduplicateAndSort(modes)
    }

    public func currentMode(for displayID: CGDirectDisplayID) -> DisplayMode? {
        guard let mode = CGDisplayCopyDisplayMode(displayID) else { return nil }

        let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let allRaw = (CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode]) ?? []
        let (nativeW, nativeH) = Self.nativePixelDimensions(from: allRaw)

        let modeID = mode.ioDisplayModeID
        let cgsRecords = Self.readCGSModeRecords(for: displayID)
        let variableIDs = Self.detectVariableRefreshModeIDs(
            from: cgsRecords,
            isVRR: Self.slsIsDisplayModeVRR.map { fn in { id in fn(displayID, id) } }
        )

        let isVRR = variableIDs.contains(modeID)
        let isBuiltin = CGHelpers.isBuiltin(displayID)
        let minVRRRate = isVRR ? Self.readMinVariableRefreshRate(for: displayID) : nil

        return DisplayMode(
            id: modeID,
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate,
            isHiDPI: mode.pixelWidth > mode.width,
            isNative: nativeW > 0 && mode.pixelWidth >= nativeW && mode.pixelHeight >= nativeH,
            isVirtualMirrorStop: false,
            isVariableRefresh: isVRR,
            minVariableRefreshRate: minVRRRate,
            isBuiltinProMotion: isVRR && isBuiltin && mode.refreshRate >= 100.0
        )
    }

    @discardableResult
    public func applyCGMode(
        _ cgMode: CGDisplayMode,
        on displayID: CGDirectDisplayID,
        persistence: CGConfigureOption = .permanently
    ) async -> Bool {
        let modeBox = UncheckedSendableBox(cgMode)
        return await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
                return false
            }
            let configureStatus = CGConfigureDisplayWithDisplayMode(cfg, displayID, modeBox.value, nil)
            guard configureStatus == .success else {
                CGCancelDisplayConfiguration(cfg)
                return false
            }
            return CGCompleteDisplayConfiguration(cfg, persistence) == .success
        }
    }

    @discardableResult
    public func applyPhysicalMode(
        _ mode: DisplayMode,
        on displayID: CGDirectDisplayID,
        persistence: CGConfigureOption = .permanently
    ) async -> Bool {
        let modeID = mode.id
        // Hardware-mirrored targets ignore direct mode switches; redirect to the mirror source display.
        let mirrorSource = CGDisplayMirrorsDisplay(displayID)
        let targetID = (mirrorSource != kCGNullDirectDisplay) ? mirrorSource : displayID
        return await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
            if let allModes = CGDisplayCopyAllDisplayModes(targetID, options) as? [CGDisplayMode],
               let target = allModes.first(where: { $0.ioDisplayModeID == modeID }) {
                var config: CGDisplayConfigRef?
                if CGBeginDisplayConfiguration(&config) == .success, let cfg = config {
                    let setErr = CGConfigureDisplayWithDisplayMode(cfg, targetID, target, nil)
                    if setErr == .success {
                        if CGCompleteDisplayConfiguration(cfg, persistence) == .success {
                            return Self.verifyAppliedMode(mode, on: targetID)
                        }
                    } else {
                        CGCancelDisplayConfiguration(cfg)
                    }
                }
            }

            var cgsConfig: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&cgsConfig) == .success, let cfg = cgsConfig else {
                return false
            }
            let cgsSetErr = CGSConfigureDisplayMode(cfg, targetID, modeID)
            guard cgsSetErr == .success else {
                CGCancelDisplayConfiguration(cfg)
                return false
            }
            guard CGCompleteDisplayConfiguration(cfg, persistence) == .success else {
                return false
            }
            return Self.verifyAppliedMode(mode, on: targetID)
        }
    }

    private static func verifyAppliedMode(_ expected: DisplayMode, on displayID: CGDirectDisplayID) -> Bool {
        guard let current = CGDisplayCopyDisplayMode(displayID) else { return true }
        if current.ioDisplayModeID == expected.id {
            return true
        }
        return current.width == expected.width
            && current.height == expected.height
            && (current.pixelWidth > current.width) == expected.isHiDPI
    }

    /// Tears down any active virtual mirror before switching to a physical mode.
    @MainActor
    @discardableResult
    public func applyMode(_ mode: DisplayMode, to display: DisplayInfo) async -> Bool {
        if mode.isVirtualMirrorStop {
            return await MirroredModeService.shared.apply(
                display: display,
                width: mode.width,
                height: mode.height
            )
        }

        if MirroredModeService.shared.isActive(for: display.displayID) {
            let restored = await MirroredModeService.shared.restore(display: display, forgetSaved: true)
            if !restored {
                FoveaLog.hidpi.error("Failed to tear down virtual mirror before applying physical mode on \(display.displayID, privacy: .public)")
                return false
            }
        }

        let persistence: CGConfigureOption = display.isVirtual ? .forSession : .permanently
        let applied = await applyPhysicalMode(mode, on: display.displayID, persistence: persistence)
        if applied {
            FoveaLog.hidpi.info("Applied mode \(mode.displayLabel, privacy: .public) (\(mode.isHiDPI ? "HiDPI" : "LoDPI", privacy: .public), \(mode.refreshRate, privacy: .public)Hz) on display \(display.displayID, privacy: .public)")
            if !display.isVirtual {
                recordSnapshot(DisplayModeSnapshot(mode: mode), for: display.displayUUID)
            }
            await refreshModes(for: display)
            DisplayColorModeService.shared.refreshColorModes(for: display)
            _ = await DisplayColorModeService.shared.restoreProtectedModeIfNeeded(for: display)
        } else {
            FoveaLog.hidpi.error("Failed to apply mode id=\(mode.id, privacy: .public) (\(mode.displayLabel, privacy: .public)) on display \(display.displayID, privacy: .public)")
        }
        return applied
    }

    @MainActor
    public func refreshModes(for display: DisplayInfo) async {
        let displayID = display.displayID
        let vendor = display.vendorID
        let product = display.productID
        let generation = (refreshGenerationByDisplay[displayID] ?? 0) &+ 1
        refreshGenerationByDisplay[displayID] = generation

        let result = await Task.detached(priority: .userInitiated) { [weak self] () -> (native: (Int, Int), modes: [DisplayMode], current: DisplayMode?) in
            guard let self else { return ((0, 0), [], nil) }
            let native = self.nativeResolution(for: displayID)
            let modes = self.availableModes(for: displayID)
            let current = self.currentMode(for: displayID)
            return (native, modes, current)
        }.value

        guard refreshGenerationByDisplay[displayID] == generation else { return }

        let isMirrorActive = MirroredModeService.shared.isActive(for: displayID)
        let mirrorStop = isMirrorActive ? MirroredModeService.shared.stopMode(for: displayID) : nil
        let isOverrideEnabled = HiDPIService.shared.isHiDPIEnabled(vendor: vendor, product: product)

        display.performBatchUpdate { info in
            if result.native.0 > 0, result.native.1 > 0 {
                info.nativeWidth = result.native.0
                info.nativeHeight = result.native.1
            }
            info.availableModes = result.modes
            info.currentMode = mirrorStop ?? result.current
            info.isHiDPIOverrideEnabled = isOverrideEnabled
            info.isVirtualHiDPIMirrorActive = isMirrorActive
            info.isMirrored = isMirrorActive || (MirrorService.shared.mirrorSource(for: displayID) != nil)
        }
    }

    /// Cancels any pending refresh for the same display.
    @MainActor
    public func scheduleRefreshModes(for display: DisplayInfo, delayNanoseconds: UInt64 = 500_000_000) {
        let displayID = display.displayID
        scheduledRefreshTasks[displayID]?.task.cancel()
        let token = UUID()
        let task = Task { @MainActor [weak self, weak display] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard let self, let display, !Task.isCancelled else { return }
            await self.refreshModes(for: display)
            if self.scheduledRefreshTasks[displayID]?.token == token {
                self.scheduledRefreshTasks.removeValue(forKey: displayID)
            }
        }
        scheduledRefreshTasks[displayID] = (token: token, task: task)
    }

    @MainActor
    public func canRotate(_ display: DisplayInfo) -> Bool {
        #if arch(arm64)
        guard !display.isVirtual,
              !display.isVirtualHiDPIMirrorActive,
              CGHelpers.isOnline(display.displayID) else {
            return false
        }
        return _slsSetDisplayRotation != nil
        #else
        _ = display
        return false
        #endif
    }

    /// Rotates a physical Apple Silicon display outside any CGDisplayConfig transaction.
    @MainActor
    @discardableResult
    public func setRotation(_ rotation: DisplayRotation, for display: DisplayInfo) async -> Bool {
        guard canRotate(display), let setRotationFn = _slsSetDisplayRotation else {
            return false
        }
        let displayID = display.displayID
        let degrees = Int32(rotation.rawValue)
        let ok = await CGHelpers.runWithTimeout(seconds: 10.0, fallback: false) {
            setRotationFn(displayID, degrees) == .success
        }
        if ok {
            display.rotation = rotation
            FoveaLog.hidpi.notice(
                "display \(displayID, privacy: .public): rotated to \(rotation.rawValue, privacy: .public)°"
            )
            DisplayManager.shared.refreshDisplays()
        }
        return ok
    }

    @MainActor
    public func snapshotModes(for displays: [DisplayInfo]) {
        var captured: [String: DisplayModeSnapshot] = [:]
        var physicalUUIDs = Set<String>()
        for display in displays where !display.isVirtual {
            physicalUUIDs.insert(display.displayUUID)
            if let mirrorStop = MirroredModeService.shared.stopMode(for: display.displayID) {
                captured[display.displayUUID] = DisplayModeSnapshot(mode: mirrorStop)
            } else if let current = currentMode(for: display.displayID) ?? display.currentMode {
                captured[display.displayUUID] = DisplayModeSnapshot(mode: current)
            }
        }
        snapshotLock.withLock {
            sleepTopologyUUIDs = physicalUUIDs
            for (uuid, snap) in captured {
                sleepSnapshots[uuid] = snap
            }
        }
        FoveaLog.hidpi.info("Captured sleep mode snapshots for \(captured.count, privacy: .public) display(s)")
    }

    public static func shouldApplyWakeRestore(
        savedTopologyUUIDs: Set<String>?,
        currentPhysicalUUIDs: Set<String>
    ) -> Bool {
        guard !currentPhysicalUUIDs.isEmpty else { return false }
        guard let saved = savedTopologyUUIDs, !saved.isEmpty else { return true }
        return saved == currentPhysicalUUIDs
    }

    /// Runs three wake-recovery passes (2.5s / 6.5s / 14.5s), strictly serializing color mode restore after mode restore.
    @MainActor
    public func scheduleMultiPassWakeRestore(
        using displaysProvider: @escaping @MainActor () -> [DisplayInfo]
    ) {
        wakeRestoreTask?.cancel()
        wakeRestoreTask = Task { @MainActor [weak self] in
            let intervalsNs: [UInt64] = [2_500_000_000, 4_000_000_000, 8_000_000_000]
            for delayNs in intervalsNs {
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled, let self else { return }
                let liveDisplays = displaysProvider()
                await self.restoreModesAfterWake(for: liveDisplays)
                for display in liveDisplays where !Task.isCancelled {
                    _ = await DisplayColorModeService.shared.restoreProtectedModeIfNeeded(for: display)
                }
            }
        }
    }

    @MainActor
    public func restoreModesAfterWake(for displays: [DisplayInfo]) async {
        let currentPhysicalUUIDs = Set(displays.filter { !$0.isVirtual }.map(\.displayUUID))
        let savedTopology = snapshotLock.withLock { sleepTopologyUUIDs }
        guard Self.shouldApplyWakeRestore(
            savedTopologyUUIDs: savedTopology,
            currentPhysicalUUIDs: currentPhysicalUUIDs
        ) else {
            FoveaLog.hidpi.notice("Wake restore skipped: connected display topology changed during sleep")
            return
        }

        for display in displays where !display.isVirtual {
            guard let snap = snapshot(for: display.displayUUID) else { continue }

            if snap.isVirtualMirrorStop {
                let currentStop = MirroredModeService.shared.stopMode(for: display.displayID)
                if currentStop?.width != snap.width || currentStop?.height != snap.height {
                    FoveaLog.hidpi.info("Wake restore: re-applying virtual mirror \(snap.width, privacy: .public)x\(snap.height, privacy: .public) on \(display.name, privacy: .public)")
                    _ = await MirroredModeService.shared.apply(
                        display: display,
                        width: snap.width,
                        height: snap.height
                    )
                }
                continue
            }

            let current = currentMode(for: display.displayID)
            let sameSize = current?.width == snap.width && current?.height == snap.height
            let sameHiDPI = current?.isHiDPI == snap.isHiDPI
            let sameRate: Bool = {
                guard let curRate = current?.refreshRate else { return false }
                if snap.refreshRate <= 0 || curRate <= 0 { return true }
                return abs(curRate - snap.refreshRate) < 0.5
            }()
            if sameSize && sameHiDPI && sameRate {
                continue
            }

            let modes = availableModes(for: display.displayID)
            guard let target = Self.resolveRestoreMode(for: snap, from: modes) else {
                FoveaLog.hidpi.notice("Wake restore: no matching mode for \(snap.width, privacy: .public)x\(snap.height, privacy: .public) on \(display.name, privacy: .public)")
                continue
            }
            FoveaLog.hidpi.info("Wake restore: restoring \(target.displayLabel, privacy: .public) (\(target.isHiDPI ? "HiDPI" : "LoDPI", privacy: .public), \(target.refreshRate, privacy: .public)Hz) on \(display.name, privacy: .public)")
            _ = await applyMode(target, to: display)
        }
    }

    public func snapshot(for displayUUID: String) -> DisplayModeSnapshot? {
        snapshotLock.withLock { sleepSnapshots[displayUUID] }
    }

    public func recordSnapshot(_ snapshot: DisplayModeSnapshot, for displayUUID: String) {
        snapshotLock.withLock { sleepSnapshots[displayUUID] = snapshot }
    }

    public func clearSnapshot(for displayUUID: String) {
        _ = snapshotLock.withLock { sleepSnapshots.removeValue(forKey: displayUUID) }
    }

    public func clearAllSnapshots() {
        snapshotLock.withLock { sleepSnapshots.removeAll() }
    }

    public static func deduplicateAndSort(_ modes: [DisplayMode]) -> [DisplayMode] {
        var byID: [Int32: DisplayMode] = [:]
        var uniqueByID: [DisplayMode] = []
        uniqueByID.reserveCapacity(modes.count)
        for mode in modes {
            if byID[mode.id] == nil {
                byID[mode.id] = mode
                uniqueByID.append(mode)
            }
        }

        struct SemanticKey: Hashable {
            let width: Int
            let height: Int
            let isHiDPI: Bool
            let isVariableRefresh: Bool
            let isVirtualMirrorStop: Bool
            let refreshDeciHz: Int
        }

        var winners: [SemanticKey: DisplayMode] = [:]
        for mode in uniqueByID {
            let key = SemanticKey(
                width: mode.width,
                height: mode.height,
                isHiDPI: mode.isHiDPI,
                isVariableRefresh: mode.isVariableRefresh,
                isVirtualMirrorStop: mode.isVirtualMirrorStop,
                refreshDeciHz: Int((mode.refreshRate * 10.0).rounded())
            )
            if let existing = winners[key] {
                if isPreferredDuplicate(mode, over: existing) {
                    winners[key] = mode
                }
            } else {
                winners[key] = mode
            }
        }

        return winners.values.sorted { lhs, rhs in
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            if lhs.height != rhs.height { return lhs.height > rhs.height }
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI }
            let lRate = Int((lhs.refreshRate * 20.0).rounded())
            let rRate = Int((rhs.refreshRate * 20.0).rounded())
            if lRate != rRate { return lRate > rRate }
            if lhs.isVariableRefresh != rhs.isVariableRefresh { return lhs.isVariableRefresh }
            if lhs.isNative != rhs.isNative { return lhs.isNative }
            return lhs.id < rhs.id
        }
    }

    /// Picks one mode per `(width, height, isHiDPI)`, preferring `preferredRefreshRate` or the highest rate.
    public static func distinctLogicalModes(
        from modes: [DisplayMode],
        preferredRefreshRate: Double? = nil
    ) -> [DisplayMode] {
        struct SizeKey: Hashable {
            let width: Int
            let height: Int
            let isHiDPI: Bool
        }

        let sorted = deduplicateAndSort(modes)
        var groups: [SizeKey: [DisplayMode]] = [:]
        var orderedKeys: [SizeKey] = []

        for mode in sorted {
            let key = SizeKey(width: mode.width, height: mode.height, isHiDPI: mode.isHiDPI)
            if groups[key] == nil {
                orderedKeys.append(key)
            }
            groups[key, default: []].append(mode)
        }

        return orderedKeys.compactMap { key in
            guard let candidates = groups[key] else { return nil }
            if let preferred = preferredRefreshRate, preferred > 0 {
                return candidates.min { lhs, rhs in
                    let dl = Int((abs(lhs.refreshRate - preferred) * 20.0).rounded())
                    let dr = Int((abs(rhs.refreshRate - preferred) * 20.0).rounded())
                    if dl != dr { return dl < dr }
                    if lhs.refreshRate != rhs.refreshRate { return lhs.refreshRate > rhs.refreshRate }
                    if lhs.isVariableRefresh != rhs.isVariableRefresh { return lhs.isVariableRefresh }
                    return lhs.id < rhs.id
                }
            }
            return candidates.first
        }
    }

    public static func refreshRates(
        forWidth width: Int,
        height: Int,
        isHiDPI: Bool,
        in modes: [DisplayMode]
    ) -> [DisplayMode] {
        deduplicateAndSort(modes).filter {
            $0.width == width && $0.height == height && $0.isHiDPI == isHiDPI
        }
    }

    public static func bestMatchingMode(
        forWidth width: Int,
        height: Int,
        preferHiDPI: Bool = true,
        preferredRefreshRate: Double? = nil,
        in modes: [DisplayMode]
    ) -> DisplayMode? {
        let sameSize = deduplicateAndSort(modes).filter { $0.width == width && $0.height == height }
        guard !sameSize.isEmpty else { return nil }

        let matchingHiDPI = sameSize.filter { $0.isHiDPI == preferHiDPI }
        let pool = matchingHiDPI.isEmpty ? sameSize : matchingHiDPI

        if let targetRate = preferredRefreshRate, targetRate > 0 {
            return pool.min { lhs, rhs in
                let dl = Int((abs(lhs.refreshRate - targetRate) * 20.0).rounded())
                let dr = Int((abs(rhs.refreshRate - targetRate) * 20.0).rounded())
                if dl != dr { return dl < dr }
                let lRate = Int((lhs.refreshRate * 20.0).rounded())
                let rRate = Int((rhs.refreshRate * 20.0).rounded())
                if lRate != rRate { return lRate > rRate }
                if lhs.isNative != rhs.isNative { return lhs.isNative }
                return lhs.id < rhs.id
            }
        }
        return pool.first
    }

    public static func resolveRestoreMode(
        for snapshot: DisplayModeSnapshot,
        from availableModes: [DisplayMode]
    ) -> DisplayMode? {
        if let exactID = availableModes.first(where: {
            $0.id == snapshot.modeID
                && $0.width == snapshot.width
                && $0.height == snapshot.height
                && $0.isHiDPI == snapshot.isHiDPI
        }) {
            return exactID
        }
        return bestMatchingMode(
            forWidth: snapshot.width,
            height: snapshot.height,
            preferHiDPI: snapshot.isHiDPI,
            preferredRefreshRate: snapshot.refreshRate > 0 ? snapshot.refreshRate : nil,
            in: availableModes
        )
    }

    public static func detectVariableRefreshModeIDs(
        from records: [CGSModeRecord],
        isVRR: ((Int32) -> Bool)? = nil
    ) -> Set<Int32> {
        if let isVRR {
            var result = Set<Int32>()
            for record in records where isVRR(record.id) {
                result.insert(record.id)
            }
            return result
        }

        // Fallback when SLSIsDisplayModeVRR is absent: duplicate timing entries with distinct flags indicate a VRR pair.
        struct ModeGroupKey: Hashable {
            let width: Int
            let height: Int
            let freq: Int
            let densityTenths: Int
        }

        var grouped: [ModeGroupKey: [CGSModeRecord]] = [:]
        for record in records where (record.flags & cgsUnusableDesktopFlag) == 0 {
            let key = ModeGroupKey(
                width: record.width,
                height: record.height,
                freq: record.freq,
                densityTenths: Int((record.density * 10).rounded())
            )
            grouped[key, default: []].append(record)
        }

        var vrrIDs = Set<Int32>()
        for group in grouped.values where group.count >= 2 && group[0].freq >= 60 {
            let distinctFlags = Set(group.map(\.flags))
            guard distinctFlags.count >= 2 else { continue }
            if let highestFlags = group.max(by: { $0.flags < $1.flags }) {
                vrrIDs.insert(highestFlags.id)
            }
        }
        return vrrIDs
    }

    private static func isPreferredDuplicate(_ candidate: DisplayMode, over existing: DisplayMode) -> Bool {
        if candidate.isNative != existing.isNative { return candidate.isNative }
        if candidate.pixelWidth != existing.pixelWidth { return candidate.pixelWidth > existing.pixelWidth }
        if candidate.pixelHeight != existing.pixelHeight { return candidate.pixelHeight > existing.pixelHeight }
        if abs(candidate.refreshRate - existing.refreshRate) >= 0.001 {
            return candidate.refreshRate > existing.refreshRate
        }
        return candidate.id < existing.id
    }

    private static func nativePixelDimensions(from rawModes: [CGDisplayMode]) -> (width: Int, height: Int) {
        if let native1x = rawModes
            .filter({ $0.pixelWidth == $0.width && $0.pixelHeight == $0.height })
            .max(by: { ($0.pixelWidth * $0.pixelHeight) < ($1.pixelWidth * $1.pixelHeight) }) {
            return (native1x.pixelWidth, native1x.pixelHeight)
        }
        if let maxMode = rawModes.max(by: { ($0.pixelWidth * $0.pixelHeight) < ($1.pixelWidth * $1.pixelHeight) }) {
            return (maxMode.pixelWidth, maxMode.pixelHeight)
        }
        return (0, 0)
    }

    public static func parseMinVariableRefreshRateQ16(_ rawFixed: Int64) -> Double? {
        guard rawFixed > 0 else { return nil }
        let hz = Double(rawFixed) / 65_536.0
        guard hz >= 10.0 && hz <= 240.0 else { return nil }
        return hz
    }

    /// Reads the panel minimum VRR frequency from IORegistry `TimingElements` (`MinimumVariableRefreshRate` Q16.16).
    private static func readMinVariableRefreshRate(for displayID: CGDirectDisplayID) -> Double? {
        #if arch(arm64)
        let targetLocation = CGHelpers.ioDisplayLocation(for: displayID)
        let targetUnit = targetLocation.flatMap(DDCServiceMatcher.displayUnitToken(from:))
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOMobileFramebufferShim"),
            &iterator
        ) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var fallbackMin: Double?
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }
            guard let timingElements = IORegistryEntryCreateCFProperty(
                entry,
                "TimingElements" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [[String: Any]] else {
                continue
            }
            var candidateMin: Double?
            for elem in timingElements {
                if let rawNum = elem["MinimumVariableRefreshRate"] as? NSNumber,
                   let parsed = parseMinVariableRefreshRateQ16(rawNum.int64Value) {
                    if let current = candidateMin {
                        candidateMin = min(current, parsed)
                    } else {
                        candidateMin = parsed
                    }
                }
            }
            guard let candidateMin else { continue }
            var pathBuf = [CChar](repeating: 0, count: 512)
            if IORegistryEntryGetPath(entry, kIOServicePlane, &pathBuf) == KERN_SUCCESS {
                let path = String(cString: pathBuf)
                if let targetUnit, DDCServiceMatcher.displayUnitToken(from: path) == targetUnit {
                    return candidateMin
                }
                if CGHelpers.isBuiltin(displayID) && path.lowercased().contains("disp0") {
                    return candidateMin
                }
            }
            if fallbackMin == nil {
                fallbackMin = candidateMin
            }
        }
        return fallbackMin
        #else
        _ = displayID
        return nil
        #endif
    }

    private static func readCGSModeRecords(for displayID: CGDirectDisplayID) -> [CGSModeRecord] {
        var count: Int32 = 0
        guard CGSGetNumberOfDisplayModes(displayID, &count) == .success, count > 0 else {
            return []
        }
        let length = Int32(MemoryLayout<CGSDisplayModeDescription>.size)
        var out: [CGSModeRecord] = []
        out.reserveCapacity(Int(count))

        for index in 0..<count {
            var desc = CGSDisplayModeDescription()
            guard CGSGetDisplayModeDescriptionOfLength(displayID, index, &desc, length) == .success else {
                continue
            }
            out.append(CGSModeRecord(
                id: Int32(bitPattern: desc.modeNumber),
                width: Int(desc.width),
                height: Int(desc.height),
                freq: Int(desc.freq),
                density: desc.density,
                flags: desc.flags
            ))
        }
        return out
    }
}
