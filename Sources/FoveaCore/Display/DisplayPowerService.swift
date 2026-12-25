import Foundation
import AppKit
import CoreGraphics
import IOKit
import IOKit.pwr_mgt
import CFoveaBridge
import os.log

public struct DisplayPowerSnapshot: Equatable, Identifiable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    public let isBuiltin: Bool
    public let isActive: Bool
    public let isOnline: Bool
    public let isMain: Bool
    public let isVirtual: Bool
    public let isAirPlay: Bool
    public let vendorID: UInt32
    public let productID: UInt32

    public init(
        id: CGDirectDisplayID,
        name: String,
        isBuiltin: Bool,
        isActive: Bool,
        isOnline: Bool,
        isMain: Bool = false,
        isVirtual: Bool = false,
        isAirPlay: Bool = false,
        vendorID: UInt32 = 0,
        productID: UInt32 = 0
    ) {
        self.id = id
        self.name = name
        self.isBuiltin = isBuiltin
        self.isActive = isActive
        self.isOnline = isOnline
        self.isMain = isMain
        self.isVirtual = isVirtual
        self.isAirPlay = isAirPlay
        self.vendorID = vendorID
        self.productID = productID
    }

    public var isPhysical: Bool {
        isBuiltin || (!isVirtual && !isAirPlay)
    }

    public var isPhysicalExternal: Bool {
        !isBuiltin && isPhysical
    }
}

public struct SoftDisabledDisplaySummary: Equatable, Identifiable, Sendable {
    public let displayID: CGDirectDisplayID
    public let name: String
    public let isBuiltin: Bool
    public let isOnline: Bool

    public var id: CGDirectDisplayID { displayID }

    public init(
        displayID: CGDirectDisplayID,
        name: String,
        isBuiltin: Bool,
        isOnline: Bool
    ) {
        self.displayID = displayID
        self.name = name
        self.isBuiltin = isBuiltin
        self.isOnline = isOnline
    }
}

public struct DisplayRecoveryAttempt: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let isBuiltin: Bool
    public let scopeLabel: String
    public let configureStatus: Int32
    public let commitStatus: Int32
    public let isActiveAfterCommit: Bool
}

public struct HeadlessRecoveryReport: Equatable, Sendable {
    public let targets: [CGDirectDisplayID]
    public let attempts: [DisplayRecoveryAttempt]
    public let activatedDisplayID: CGDirectDisplayID?

    public var succeeded: Bool {
        activatedDisplayID != nil
    }
}

public enum DisplayPowerPolicy {
    private static let unknownVendorFourCC: UInt32 = 0x756E_6B6E // 'unkn'
    private static let virtualModelFourCC: UInt32 = 0x7669_7274  // 'virt'
    private static let invalidSentinel: UInt32 = 0xFFFF_FFFF
    private static let appleVendorID: UInt32 = 0x0610

    public static func classifyDisplayFlags(
        isBuiltin: Bool,
        isVirtualDeviceFlag: Bool,
        isAirPlayFlag: Bool,
        isDfrFlag: Bool,
        hasIODisplayLocation: Bool,
        vendorID: UInt32,
        productID: UInt32,
        isKnownVirtualDisplay: Bool = false
    ) -> (isVirtual: Bool, isAirPlay: Bool) {
        if isBuiltin {
            return (isVirtual: false, isAirPlay: false)
        }
        if isKnownVirtualDisplay || vendorID == VirtualDisplayService.foveaVirtualVendorID {
            return (isVirtual: true, isAirPlay: false)
        }
        let hasRealThirdPartyEDID = vendorID != 0
            && vendorID != unknownVendorFourCC
            && vendorID != appleVendorID
            && vendorID != VirtualDisplayService.foveaVirtualVendorID
            && productID != virtualModelFourCC
        let isVirtual = isDfrFlag
            || vendorID == unknownVendorFourCC
            || productID == virtualModelFourCC
            || (isVirtualDeviceFlag && !hasRealThirdPartyEDID)
            || (!isAirPlayFlag && !hasIODisplayLocation && vendorID == 0 && productID == 0)
        return (isVirtual: isVirtual, isAirPlay: isAirPlayFlag)
    }

    /// Preserves built-in identity across `-1` detached states and clears it on ID reuse.
    public static func resolveBuiltinIdentity<T: FixedWidthInteger>(
        id: CGDirectDisplayID,
        rawCGBuiltin: T,
        isOnline: Bool,
        isActive: Bool,
        knownBuiltinIDs: inout Set<CGDirectDisplayID>
    ) -> Bool {
        guard id != 0 else { return false }
        let signedBuiltin = CGHelpers.signedCGBoolean(rawCGBuiltin)
        if signedBuiltin > 0 {
            knownBuiltinIDs.insert(id)
            return true
        }
        if signedBuiltin == 0 {
            if isOnline || isActive {
                knownBuiltinIDs.remove(id)
            }
            return false
        }
        return knownBuiltinIDs.contains(id)
    }

    /// Cleans `0xFFFFFFFF` sentinel values returned by CoreGraphics during headless detach transitions.
    public static func sanitizeVendorAndModel<T1: FixedWidthInteger, T2: FixedWidthInteger>(
        rawCGBuiltin: T1,
        rawCGActive: T2,
        vendorID: UInt32,
        productID: UInt32
    ) -> (vendorID: UInt32, productID: UInt32) {
        if CGHelpers.signedCGBoolean(rawCGBuiltin) < 0 || CGHelpers.signedCGBoolean(rawCGActive) < 0 {
            return (0, 0)
        }
        let cleanVendor = vendorID == invalidSentinel ? 0 : vendorID
        let cleanProduct = productID == invalidSentinel ? 0 : productID
        return (cleanVendor, cleanProduct)
    }

    public static func isValidCacheableEDID(vendorID: UInt32, productID: UInt32) -> Bool {
        vendorID != 0
            && productID != 0
            && vendorID != invalidSentinel
            && productID != invalidSentinel
            && vendorID != unknownVendorFourCC
            && productID != virtualModelFourCC
    }

    /// Returns `false` for the last active physical display.
    public static func canDisable(
        displayID: CGDirectDisplayID,
        among displays: [DisplayPowerSnapshot]
    ) -> Bool {
        let activeDisplays = displays.filter(\.isActive)
        guard let target = activeDisplays.first(where: { $0.id == displayID }) else {
            return false
        }
        if target.isPhysical {
            return activeDisplays.contains { $0.id != displayID && $0.isPhysical }
        }
        return activeDisplays.count > 1
    }

    public static func shouldIncludeDisplay(
        isBuiltin: Bool,
        isActive: Bool,
        isOnline: Bool,
        isTrackedDisabled: Bool,
        isClamshellClosed: Bool
    ) -> Bool {
        if isActive || isOnline || isTrackedDisabled {
            return true
        }
        if isBuiltin {
            return !isClamshellClosed
        }
        return false
    }

    public static func shouldAutoRecoverHeadless(
        displays: [DisplayPowerSnapshot],
        isTopologyBusy: Bool,
        isClamshellClosed: Bool = false,
        knownBuiltinIDs: Set<CGDirectDisplayID> = []
    ) -> Bool {
        guard !isTopologyBusy, !isClamshellClosed else { return false }

        let hasActivePhysicalExternal = displays.contains { $0.isPhysicalExternal && $0.isActive }
        let hasActiveBuiltin = displays.contains { $0.isBuiltin && $0.isActive }

        let hasInactiveBuiltin = displays.contains { $0.isBuiltin && !$0.isActive }
            || (!hasActiveBuiltin && knownBuiltinIDs.contains { $0 != 0 })
        if hasInactiveBuiltin && !hasActivePhysicalExternal {
            return true
        }

        if !hasActiveBuiltin && !hasActivePhysicalExternal
            && displays.contains(where: { $0.isPhysicalExternal && !$0.isActive }) {
            return true
        }

        return false
    }

    /// Collects physical recovery targets in strict priority order, excluding virtual and AirPlay screens.
    public static func headlessRecoveryTargets(
        displays: [DisplayPowerSnapshot],
        trackedDisabledIDs: Set<CGDirectDisplayID>,
        knownBuiltinIDs: Set<CGDirectDisplayID> = []
    ) -> [CGDirectDisplayID] {
        guard !displays.contains(where: { ($0.isBuiltin || $0.isPhysicalExternal) && $0.isActive }) else {
            return []
        }

        var seen = Set<CGDirectDisplayID>()
        var targets: [CGDirectDisplayID] = []

        func appendUnique(_ id: CGDirectDisplayID) {
            guard id != 0, !seen.contains(id) else { return }
            seen.insert(id)
            targets.append(id)
        }

        for display in displays where display.isBuiltin && !display.isActive {
            appendUnique(display.id)
        }

        let activeIDs = Set(displays.filter(\.isActive).map(\.id))
        for id in knownBuiltinIDs.sorted() where !activeIDs.contains(id) {
            appendUnique(id)
        }

        let inactiveOnlinePhysicalIDs = Set(
            displays.filter { $0.isPhysical && $0.isOnline && !$0.isActive }.map(\.id)
        )
        for id in trackedDisabledIDs.sorted() where inactiveOnlinePhysicalIDs.contains(id) {
            appendUnique(id)
        }

        for display in displays where display.isPhysical && display.isOnline && !display.isActive {
            appendUnique(display.id)
        }

        let inactiveOfflinePhysicalIDs = Set(
            displays.filter { $0.isPhysical && !$0.isOnline && !$0.isActive }.map(\.id)
        )
        for id in trackedDisabledIDs.sorted() where inactiveOfflinePhysicalIDs.contains(id) {
            appendUnique(id)
        }

        return targets
    }

    public static func shouldFallbackToRestorePermanentConfig(
        clamshellClosed: Bool,
        hasLiveActivePhysicalDisplay: Bool
    ) -> Bool {
        !clamshellClosed && !hasLiveActivePhysicalDisplay
    }

    public static func prunedTrackedDisabledIDs(
        _ trackedDisabledIDs: Set<CGDirectDisplayID>,
        isActive: (CGDirectDisplayID) -> Bool
    ) -> Set<CGDirectDisplayID> {
        trackedDisabledIDs.filter { !isActive($0) }
    }
}

private func foveaClamshellInterestCallback(
    refcon: UnsafeMutableRawPointer?,
    service: io_service_t,
    messageType: natural_t,
    messageArgument: UnsafeMutableRawPointer?
) {
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            DisplayPowerService.shared.handlePowerDomainInterestChanged()
        }
    }
}

@MainActor
public final class DisplayPowerService {
    public static let shared = DisplayPowerService()

    private enum StorageKey {
        static let trackedDisabledIDs = "fovea.displayPower.trackedDisabledIDs"
        static let knownBuiltinIDs = "fovea.displayPower.knownBuiltinIDs"
        static let cachedNames = "fovea.displayPower.cachedNames"
    }

    private let defaults: UserDefaults
    private var trackedDisabledIDs: Set<CGDirectDisplayID> = []
    private var knownBuiltinIDs: Set<CGDirectDisplayID> = []
    private var cachedNames: [CGDirectDisplayID: String] = [:]
    private var cachedVendorIDs: [CGDirectDisplayID: UInt32] = [:]
    private var cachedProductIDs: [CGDirectDisplayID: UInt32] = [:]

    private var isStarted = false
    private var lastObservedClamshellClosed: Bool = false
    private var recoveryTask: Task<Void, Never>?
    private var returnInputByDisplayID: [CGDirectDisplayID: UInt16] = [:]
    private var dockedBuiltinPolicy = DockedBuiltinPolicy()
    private var dockedDisableTask: Task<Void, Never>?
    nonisolated(unsafe) private var notificationPort: IONotificationPortRef?
    nonisolated(unsafe) private var rootDomainInterestNotifier: io_object_t = 0

    private var topologyBusyDepth = 0
    private var isTransitionRunning = false
    private var transitionWaiters: [CheckedContinuation<Void, Never>] = []

    public var isTopologyBusy: Bool {
        topologyBusyDepth > 0
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadPersistedState()
    }

    deinit {
        if rootDomainInterestNotifier != 0 {
            IOObjectRelease(rootDomainInterestNotifier)
            rootDomainInterestNotifier = 0
        }
        if let port = notificationPort {
            let runLoopSource = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
            IONotificationPortDestroy(port)
            notificationPort = nil
        }
    }

    public func setTopologyBusy(_ busy: Bool) {
        if busy {
            topologyBusyDepth += 1
        } else {
            topologyBusyDepth = max(0, topologyBusyDepth - 1)
        }
    }

    private func withSerializedTransition<T>(_ body: () async -> T) async -> T {
        if isTransitionRunning {
            await withCheckedContinuation { continuation in
                transitionWaiters.append(continuation)
            }
        }
        isTransitionRunning = true
        setTopologyBusy(true)
        defer {
            setTopologyBusy(false)
            if !transitionWaiters.isEmpty {
                let next = transitionWaiters.removeFirst()
                next.resume()
            } else {
                isTransitionRunning = false
            }
        }
        return await body()
    }

    public var hasTrackedDisabledDisplays: Bool {
        !trackedDisabledDisplays.isEmpty
    }

    public func isTrackedDisabled(_ displayID: CGDirectDisplayID) -> Bool {
        trackedDisabledIDs.contains(displayID)
    }

    public var trackedDisabledDisplays: [SoftDisabledDisplaySummary] {
        let clamshellClosed = Self.isClamshellClosed()
        var result: [SoftDisabledDisplaySummary] = []
        for id in trackedDisabledIDs.sorted() {
            if CGHelpers.isActive(id) {
                continue
            }
            let isBuiltin = isKnownOrLiveBuiltin(id)
            if isBuiltin && clamshellClosed {
                continue
            }
            let isOnline = CGHelpers.isOnline(id)
            let name = cachedNames[id] ?? (isBuiltin
                ? FoveaL10n.tr("display.name.builtin_short", default: "内建显示屏")
                : FoveaL10n.trFormat("display.name.external_id", default: "外接显示器 #%u", id))
            result.append(
                SoftDisabledDisplaySummary(
                    displayID: id,
                    name: name,
                    isBuiltin: isBuiltin,
                    isOnline: isOnline
                )
            )
        }
        return result
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        lastObservedClamshellClosed = Self.isClamshellClosed()

        // Recover displays left soft-disabled if a previous run terminated unexpectedly.
        _ = restoreTrackedDisabledSync(allowUntrackedHeadlessFallback: false)
        installClamshellInterestObserver()
        scheduleHeadlessRecoveryCheck(reason: "launch")
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        recoveryTask?.cancel()
        recoveryTask = nil
        uninstallClamshellInterestObserver()
    }

    public static func isClamshellClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        guard let prop = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return false
        }
        if CFGetTypeID(prop) == CFBooleanGetTypeID() {
            return CFBooleanGetValue((prop as! CFBoolean))
        }
        return (prop as? Bool) ?? false
    }

    public func currentSnapshots() -> [DisplayPowerSnapshot] {
        let clamshellClosed = Self.isClamshellClosed()
        var candidateIDs = collectSystemKnownDisplayIDs()
        candidateIDs.formUnion(trackedDisabledIDs)
        if !clamshellClosed {
            candidateIDs.formUnion(knownBuiltinIDs)
        }

        var snapshots: [DisplayPowerSnapshot] = []
        var mutatedTracked = trackedDisabledIDs
        var mutatedKnownBuiltin = knownBuiltinIDs

        for id in candidateIDs.sorted() where id != 0 {
            let rawActive = CGDisplayIsActive(id)
            let rawOnline = CGDisplayIsOnline(id)
            let rawBuiltin = CGDisplayIsBuiltin(id)
            let rawMain = CGDisplayIsMain(id)

            let isActive = CGHelpers.isCGBooleanTrue(rawActive)
            let isOnline = CGHelpers.isCGBooleanTrue(rawOnline)
            let isBuiltin = DisplayPowerPolicy.resolveBuiltinIdentity(
                id: id,
                rawCGBuiltin: rawBuiltin,
                isOnline: isOnline,
                isActive: isActive,
                knownBuiltinIDs: &mutatedKnownBuiltin
            )

            if isActive {
                mutatedTracked.remove(id)
            }
            let isTrackedDisabled = mutatedTracked.contains(id)
            guard DisplayPowerPolicy.shouldIncludeDisplay(
                isBuiltin: isBuiltin,
                isActive: isActive,
                isOnline: isOnline,
                isTrackedDisabled: isTrackedDisabled,
                isClamshellClosed: clamshellClosed
            ) else {
                continue
            }

            let sanitized = DisplayPowerPolicy.sanitizeVendorAndModel(
                rawCGBuiltin: rawBuiltin,
                rawCGActive: rawActive,
                vendorID: CGDisplayVendorNumber(id),
                productID: CGDisplayModelNumber(id)
            )
            let vendorID: UInt32
            let productID: UInt32
            if DisplayPowerPolicy.isValidCacheableEDID(vendorID: sanitized.vendorID, productID: sanitized.productID) {
                vendorID = sanitized.vendorID
                productID = sanitized.productID
                if !isBuiltin {
                    cachedVendorIDs[id] = vendorID
                    cachedProductIDs[id] = productID
                }
            } else if !isBuiltin, isTrackedDisabled,
                      let cachedV = cachedVendorIDs[id],
                      let cachedP = cachedProductIDs[id] {
                vendorID = cachedV
                productID = cachedP
            } else {
                vendorID = sanitized.vendorID
                productID = sanitized.productID
                if isActive && !isTrackedDisabled {
                    cachedVendorIDs.removeValue(forKey: id)
                    cachedProductIDs.removeValue(forKey: id)
                }
            }

            let signedBuiltin = CGHelpers.signedCGBoolean(rawBuiltin)
            let signedActive = CGHelpers.signedCGBoolean(rawActive)
            let infoDict = (signedBuiltin < 0 && signedActive < 0) ? nil : CGHelpers.displayInfoDictionary(for: id)
            let flags = DisplayPowerPolicy.classifyDisplayFlags(
                isBuiltin: isBuiltin,
                isVirtualDeviceFlag: Self.boolFlag(in: infoDict, key: "kCGDisplayIsVirtualDevice"),
                isAirPlayFlag: Self.boolFlag(in: infoDict, key: "kCGDisplayIsAirPlay"),
                isDfrFlag: Self.boolFlag(in: infoDict, key: "kCGDisplayIsDFR"),
                hasIODisplayLocation: Self.hasIODisplayLocation(in: infoDict),
                vendorID: vendorID,
                productID: productID,
                isKnownVirtualDisplay: VirtualDisplayService.isFoveaVirtualDisplay(id)
            )

            let name: String
            if isActive || isOnline {
                let liveName = CGHelpers.displayName(for: id)
                cachedNames[id] = liveName
                name = liveName
            } else {
                name = cachedNames[id] ?? (isBuiltin
                    ? FoveaL10n.tr("display.name.builtin_short", default: "内建显示屏")
                    : FoveaL10n.trFormat("display.name.external_id", default: "外接显示器 #%u", id))
            }

            snapshots.append(
                DisplayPowerSnapshot(
                    id: id,
                    name: name,
                    isBuiltin: isBuiltin,
                    isActive: isActive,
                    isOnline: isOnline,
                    isMain: CGHelpers.isCGBooleanTrue(rawMain),
                    isVirtual: flags.isVirtual,
                    isAirPlay: flags.isAirPlay,
                    vendorID: vendorID,
                    productID: productID
                )
            )
        }

        updatePersistedState(tracked: mutatedTracked, knownBuiltin: mutatedKnownBuiltin)
        return snapshots
    }

    public func syncActiveDisplays(onlineSet: Set<CGDirectDisplayID>) {
        var nextKnownBuiltin = knownBuiltinIDs
        for id in onlineSet where id != 0 {
            let isActive = CGHelpers.isActive(id)
            _ = DisplayPowerPolicy.resolveBuiltinIdentity(
                id: id,
                rawCGBuiltin: CGDisplayIsBuiltin(id),
                isOnline: true,
                isActive: isActive,
                knownBuiltinIDs: &nextKnownBuiltin
            )
            if isActive {
                cachedNames[id] = CGHelpers.displayName(for: id)
            }
        }
        let nextTracked = DisplayPowerPolicy.prunedTrackedDisabledIDs(trackedDisabledIDs) { id in
            CGHelpers.isActive(id)
        }
        updatePersistedState(tracked: nextTracked, knownBuiltin: nextKnownBuiltin)
    }

    private struct PeerModeSnapshot: Equatable {
        let uuid: String
        let width: Int
        let height: Int
        let refreshRate: Double
        let isHiDPI: Bool
        let rotation: DisplayRotation
    }

    private var peerSnapshotsOnDisable: [CGDirectDisplayID: [PeerModeSnapshot]] = [:]
    public private(set) var screensAsleep: Bool = false

    public func setScreensAsleep(_ asleep: Bool) {
        screensAsleep = asleep
    }

    public func canDisable(displayID: CGDirectDisplayID) -> Bool {
        DisplayPowerPolicy.canDisable(displayID: displayID, among: currentSnapshots())
    }

    public func returnInputCode(for displayID: CGDirectDisplayID) -> UInt16? {
        returnInputByDisplayID[displayID]
    }

    public func reconcileDockedBuiltin(displays: [DisplayInfo]) {
        #if arch(arm64)
        let isAppleSilicon = true
        #else
        let isAppleSilicon = false
        #endif

        let physical = displays.filter { !$0.isVirtual }
        let activeBuiltin = physical.first(where: { $0.isBuiltin })
        let activeExternals = physical.filter { !$0.isBuiltin }

        let action = dockedBuiltinPolicy.evaluate(
            autoDisableEnabled: AppSettings.shared.autoDisableBuiltinWhenDocked,
            isAppleSilicon: isAppleSilicon,
            hasActiveBuiltin: activeBuiltin != nil,
            activeExternalCount: activeExternals.count
        )

        dockedDisableTask?.cancel()
        dockedDisableTask = nil

        guard action == .disableBuiltin, let builtinID = activeBuiltin?.displayID else {
            return
        }

        dockedDisableTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self else { return }
            guard AppSettings.shared.autoDisableBuiltinWhenDocked,
                  self.canDisable(displayID: builtinID) else {
                return
            }
            _ = await self.setDisplayEnabled(builtinID, enabled: false, userInitiated: false)
        }
    }

    /// Enables or disables a single display for the current session only (`.forSession`).
    @discardableResult
    public func setDisplayEnabled(
        _ displayID: CGDirectDisplayID,
        enabled: Bool,
        returnInputCode: UInt16? = nil,
        userInitiated: Bool = true
    ) async -> Bool {
        let pendingReturnInput: UInt16? = enabled ? returnInputByDisplayID[displayID] : nil

        let ok = await withSerializedTransition {
            let snapshots = currentSnapshots()
            if !enabled && !DisplayPowerPolicy.canDisable(displayID: displayID, among: snapshots) {
                FoveaLog.display.notice("Blocked disabling display \(displayID, privacy: .public): last active physical display")
                return false
            }

            if !enabled {
                if let snap = snapshots.first(where: { $0.id == displayID }) {
                    cachedNames[displayID] = snap.name
                } else if CGHelpers.isOnline(displayID) || CGHelpers.isActive(displayID) {
                    cachedNames[displayID] = CGHelpers.displayName(for: displayID)
                }
            }

            let suppressToken = PanelDismissSuppressor.shared.beginSuppression()
            defer {
                PanelDismissSuppressor.shared.endSuppression(suppressToken, lingerNanoseconds: 800_000_000)
            }

            // Pause DDC queues across SkyLight display power transitions to prevent I2C deadlocks.
            let releaseDDC = await DDCService.shared.hold()
            defer { releaseDDC() }

            // Re-validate after awaiting DDC hold in case topology changed while draining.
            if !enabled && !DisplayPowerPolicy.canDisable(displayID: displayID, among: currentSnapshots()) {
                FoveaLog.display.notice("Blocked disabling display \(displayID, privacy: .public) after DDC drain: last active physical display")
                return false
            }

            let peerSnapshots: [PeerModeSnapshot] = enabled ? [] : Self.capturePeerSnapshots(excluding: displayID)

            let committed = await Self.commitDisplayEnabledAsync(displayID, enabled: enabled, option: .forSession)
            if committed {
                var nextTracked = trackedDisabledIDs
                if enabled {
                    nextTracked.remove(displayID)
                    returnInputByDisplayID.removeValue(forKey: displayID)
                    peerSnapshotsOnDisable.removeValue(forKey: displayID)
                    if userInitiated && knownBuiltinIDs.contains(displayID) {
                        let externalCount = DisplayManager.shared.displays.filter { !$0.isVirtual && !$0.isBuiltin }.count
                        dockedBuiltinPolicy.noteManualBuiltinEnable(externalCount: externalCount)
                    }
                } else {
                    nextTracked.insert(displayID)
                    if !peerSnapshots.isEmpty {
                        peerSnapshotsOnDisable[displayID] = peerSnapshots
                    }
                    if let returnInputCode, returnInputCode != 0 {
                        returnInputByDisplayID[displayID] = returnInputCode
                    }
                }
                updatePersistedState(tracked: nextTracked, knownBuiltin: knownBuiltinIDs)
                FoveaLog.display.notice("Display soft power updated: id=\(displayID, privacy: .public) enabled=\(enabled, privacy: .public)")
                DisplayManager.shared.refreshDisplays()
                if !enabled && !peerSnapshots.isEmpty {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        await Self.restorePeerSnapshotsIfDrifted(peerSnapshots)
                    }
                }
            } else {
                FoveaLog.display.error("Display soft power failed: id=\(displayID, privacy: .public) enabled=\(enabled, privacy: .public)")
            }
            return committed
        }

        if ok && enabled && userInitiated, let returnCode = pendingReturnInput {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 700_000_000)
                _ = await DDCService.shared.write(
                    displayID: displayID,
                    command: DDCService.inputSourceVCP,
                    value: returnCode
                )
            }
        }
        return ok
    }

    @discardableResult
    public func restoreAllTrackedDisabled() async -> Bool {
        await withSerializedTransition {
            let pending = trackedDisabledDisplays
            guard !pending.isEmpty else { return true }

            let suppressToken = PanelDismissSuppressor.shared.beginSuppression()
            defer {
                PanelDismissSuppressor.shared.endSuppression(suppressToken, lingerNanoseconds: 800_000_000)
            }

            let releaseDDC = await DDCService.shared.hold()
            defer { releaseDDC() }

            let ok = restoreTrackedDisabledSync(allowUntrackedHeadlessFallback: false)
            DisplayManager.shared.refreshDisplays()
            return ok
        }
    }

    public func scheduleHeadlessRecoveryCheck(reason: String) {
        recoveryTask?.cancel()
        recoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let roundDelaysNs: [UInt64] = [150_000_000, 500_000_000, 1_400_000_000]
            for (roundIndex, delayNs) in roundDelaysNs.enumerated() {
                if delayNs > 0 {
                    try? await Task.sleep(nanoseconds: delayNs)
                }
                guard !Task.isCancelled else { return }
                guard !self.screensAsleep else {
                    FoveaLog.display.debug("Skipping headless recovery check while displays are asleep")
                    return
                }

                let snapshots = self.currentSnapshots()
                let clamshellClosed = Self.isClamshellClosed()
                guard DisplayPowerPolicy.shouldAutoRecoverHeadless(
                    displays: snapshots,
                    isTopologyBusy: self.isTopologyBusy,
                    isClamshellClosed: clamshellClosed,
                    knownBuiltinIDs: self.knownBuiltinIDs
                ) else {
                    return
                }

                FoveaLog.display.notice(
                    "Headless state detected (\(reason, privacy: .public), round \(roundIndex + 1, privacy: .public)); attempting recovery"
                )
                let report = await self.performHeadlessRecovery(
                    currentSnapshots: snapshots,
                    allowPermanentBuiltinFallback: roundIndex >= 2
                )
                if report.succeeded {
                    DisplayManager.shared.refreshDisplays()
                    return
                }
            }
        }
    }

    /// Bypasses transition serialization and DDC holds so stuck I2C never blocks recovery.
    public func performHeadlessRecovery(
        currentSnapshots: [DisplayPowerSnapshot]? = nil,
        allowPermanentBuiltinFallback: Bool = false
    ) async -> HeadlessRecoveryReport {
        let snapshots = currentSnapshots ?? self.currentSnapshots()
        let targets = DisplayPowerPolicy.headlessRecoveryTargets(
            displays: snapshots,
            trackedDisabledIDs: trackedDisabledIDs,
            knownBuiltinIDs: knownBuiltinIDs
        )
        guard !targets.isEmpty else {
            return HeadlessRecoveryReport(targets: [], attempts: [], activatedDisplayID: nil)
        }

        return await performHeadlessRecoveryLocked(
            snapshots: snapshots,
            targets: targets,
            allowPermanentBuiltinFallback: allowPermanentBuiltinFallback
        )
    }

    private func performHeadlessRecoveryLocked(
        snapshots: [DisplayPowerSnapshot],
        targets: [CGDirectDisplayID],
        allowPermanentBuiltinFallback: Bool
    ) async -> HeadlessRecoveryReport {

        let clamshellClosed = Self.isClamshellClosed()
        let snapshotByID = Dictionary(snapshots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var attempts: [DisplayRecoveryAttempt] = []
        var activatedDisplayID: CGDirectDisplayID?

        for id in targets {
            let isBuiltin = snapshotByID[id]?.isBuiltin ?? isKnownOrLiveBuiltin(id)
            if isBuiltin && clamshellClosed {
                continue
            }

            let attempt = Self.attemptEnableSingleDisplay(
                id,
                isBuiltin: isBuiltin,
                option: .forSession,
                scopeLabel: "forSession"
            )
            attempts.append(attempt)

            if attempt.isActiveAfterCommit {
                var nextTracked = trackedDisabledIDs
                nextTracked.remove(id)
                updatePersistedState(tracked: nextTracked, knownBuiltin: knownBuiltinIDs)
                activatedDisplayID = id
                break
            }
            if let liveID = findLiveActivePhysicalDisplayID(preferBuiltin: isBuiltin) {
                var nextTracked = trackedDisabledIDs
                nextTracked.remove(id)
                nextTracked.remove(liveID)
                updatePersistedState(tracked: nextTracked, knownBuiltin: knownBuiltinIDs)
                activatedDisplayID = liveID
                break
            }
        }

        if activatedDisplayID == nil && DisplayPowerPolicy.shouldFallbackToRestorePermanentConfig(
            clamshellClosed: clamshellClosed,
            hasLiveActivePhysicalDisplay: findLiveActivePhysicalDisplayID(preferBuiltin: false) != nil
        ) {
            let builtinTargetID = targets.first { id in
                snapshotByID[id]?.isBuiltin == true || isKnownOrLiveBuiltin(id)
            } ?? knownBuiltinIDs.sorted().first
            let anchorID = builtinTargetID ?? targets.first ?? 0
            let anchorIsBuiltin = builtinTargetID != nil

            FoveaLog.display.notice("Headless recovery falling back to CGRestorePermanentDisplayConfiguration()")
            CGRestorePermanentDisplayConfiguration()

            var restoredActiveID: CGDirectDisplayID?
            for _ in 0..<4 {
                if let liveID = findLiveActivePhysicalDisplayID(preferBuiltin: anchorIsBuiltin) {
                    restoredActiveID = liveID
                    break
                }
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            if restoredActiveID == nil {
                restoredActiveID = findLiveActivePhysicalDisplayID(preferBuiltin: anchorIsBuiltin)
            }

            attempts.append(
                DisplayRecoveryAttempt(
                    displayID: anchorID,
                    isBuiltin: anchorIsBuiltin,
                    scopeLabel: "restorePermanentConfig",
                    configureStatus: 0,
                    commitStatus: 0,
                    isActiveAfterCommit: restoredActiveID != nil
                )
            )

            if let restoredActiveID {
                var nextKnown = knownBuiltinIDs
                let restoredIsBuiltin = CGHelpers.isBuiltin(restoredActiveID)
                if restoredIsBuiltin {
                    nextKnown.insert(restoredActiveID)
                }
                let nextTracked = DisplayPowerPolicy.prunedTrackedDisabledIDs(trackedDisabledIDs) { id in
                    id == restoredActiveID
                        || (restoredIsBuiltin && nextKnown.contains(id))
                        || CGHelpers.isActive(id)
                }
                updatePersistedState(tracked: nextTracked, knownBuiltin: nextKnown)
                activatedDisplayID = restoredActiveID
            }
        }

        if activatedDisplayID == nil && allowPermanentBuiltinFallback && !clamshellClosed {
            let candidates = Set(targets).union(collectSystemKnownDisplayIDs()).sorted()
            for id in candidates where CGHelpers.isBuiltin(id) && !CGHelpers.isActive(id) {
                let attempt = Self.attemptEnableSingleDisplay(
                    id,
                    isBuiltin: true,
                    option: .permanently,
                    scopeLabel: "permanently"
                )
                attempts.append(attempt)
                if attempt.isActiveAfterCommit {
                    var nextKnown = knownBuiltinIDs
                    nextKnown.insert(id)
                    var nextTracked = trackedDisabledIDs
                    nextTracked.remove(id)
                    updatePersistedState(tracked: nextTracked, knownBuiltin: nextKnown)
                    activatedDisplayID = id
                    break
                }
            }
        }

        if let activatedDisplayID {
            FoveaLog.display.notice("Headless recovery activated display \(activatedDisplayID, privacy: .public)")
        }
        return HeadlessRecoveryReport(
            targets: targets,
            attempts: attempts,
            activatedDisplayID: activatedDisplayID
        )
    }

    @discardableResult
    public func restoreTrackedDisabledSync(allowUntrackedHeadlessFallback: Bool = false) -> Bool {
        let ids = trackedDisabledIDs
        let clamshellClosed = Self.isClamshellClosed()

        if ids.isEmpty {
            guard allowUntrackedHeadlessFallback else { return true }
            guard DisplayPowerPolicy.shouldFallbackToRestorePermanentConfig(
                clamshellClosed: clamshellClosed,
                hasLiveActivePhysicalDisplay: findLiveActivePhysicalDisplayID(preferBuiltin: false) != nil
            ) else {
                return true
            }

            let builtinCandidates = knownBuiltinIDs.union(
                collectSystemKnownDisplayIDs().filter { CGHelpers.isBuiltin($0) }
            ).sorted()
            for id in builtinCandidates where id != 0 {
                let attempt = Self.attemptEnableSingleDisplay(
                    id,
                    isBuiltin: true,
                    option: .forSession,
                    scopeLabel: "forSession"
                )
                if attempt.isActiveAfterCommit || findLiveActivePhysicalDisplayID(preferBuiltin: true) != nil {
                    return true
                }
            }

            CGRestorePermanentDisplayConfiguration()
            usleep(120_000)
            return findLiveActivePhysicalDisplayID(preferBuiltin: true) != nil
        }

        let knownIDs = collectSystemKnownDisplayIDs()
        var nextTracked = trackedDisabledIDs
        var pending: [CGDirectDisplayID] = []

        for id in ids.sorted() {
            if CGHelpers.isActive(id) {
                nextTracked.remove(id)
            } else if !knownIDs.contains(id) && !isKnownOrLiveBuiltin(id) {
                nextTracked.remove(id)
            } else {
                pending.append(id)
            }
        }

        var allSucceeded = true
        for id in pending {
            let isBuiltin = isKnownOrLiveBuiltin(id)
            if isBuiltin && clamshellClosed {
                allSucceeded = false
                continue
            }
            let attempt = Self.attemptEnableSingleDisplay(
                id,
                isBuiltin: isBuiltin,
                option: .forSession,
                scopeLabel: "forSession"
            )
            if attempt.isActiveAfterCommit {
                nextTracked.remove(id)
            } else {
                allSucceeded = false
                if !isBuiltin && !knownIDs.contains(id) {
                    nextTracked.remove(id)
                }
            }
        }

        if !allSucceeded && DisplayPowerPolicy.shouldFallbackToRestorePermanentConfig(
            clamshellClosed: clamshellClosed,
            hasLiveActivePhysicalDisplay: findLiveActivePhysicalDisplayID(preferBuiltin: false) != nil
        ) {
            CGRestorePermanentDisplayConfiguration()
            usleep(120_000)
            nextTracked = DisplayPowerPolicy.prunedTrackedDisabledIDs(nextTracked) { CGHelpers.isActive($0) }
            allSucceeded = findLiveActivePhysicalDisplayID(preferBuiltin: true) != nil
        }

        updatePersistedState(tracked: nextTracked, knownBuiltin: knownBuiltinIDs)
        return allSucceeded
    }

    public func diagnosticsSummary() -> String {
        let clamshell = Self.isClamshellClosed() ? "closed" : "open"
        let tracked = trackedDisabledIDs.sorted().map(String.init).joined(separator: ",")
        let builtins = knownBuiltinIDs.sorted().map(String.init).joined(separator: ",")
        return "DisplayPower: clamshell=\(clamshell), trackedDisabled=[\(tracked)], knownBuiltin=[\(builtins)]"
    }

    internal func handlePowerDomainInterestChanged() {
        let nowClosed = Self.isClamshellClosed()
        let opened = lastObservedClamshellClosed && !nowClosed
        lastObservedClamshellClosed = nowClosed
        if opened {
            FoveaLog.display.notice("Clamshell opened; checking for headless display recovery")
            scheduleHeadlessRecoveryCheck(reason: "clamshell-open")
        }
    }

    private func installClamshellInterestObserver() {
        uninstallClamshellInterestObserver()
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != 0 else { return }
        defer { IOObjectRelease(rootDomain) }

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        let runLoopSource = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)

        var notifier: io_object_t = 0
        let status = IOServiceAddInterestNotification(
            port,
            rootDomain,
            kIOGeneralInterest,
            foveaClamshellInterestCallback,
            nil,
            &notifier
        )
        if status == KERN_SUCCESS {
            notificationPort = port
            rootDomainInterestNotifier = notifier
        } else {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
            IONotificationPortDestroy(port)
        }
    }

    private func uninstallClamshellInterestObserver() {
        if rootDomainInterestNotifier != 0 {
            IOObjectRelease(rootDomainInterestNotifier)
            rootDomainInterestNotifier = 0
        }
        if let port = notificationPort {
            let runLoopSource = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
            IONotificationPortDestroy(port)
            notificationPort = nil
        }
    }

    private func collectSystemKnownDisplayIDs() -> Set<CGDirectDisplayID> {
        var ids = Set<CGDirectDisplayID>()
        var slsBuffer = [CGDirectDisplayID](repeating: 0, count: 32)
        var slsCount: UInt32 = 0
        if FoveaSLSGetDisplayList(32, &slsBuffer, &slsCount) == .success {
            for idx in 0..<Int(min(slsCount, 32)) where slsBuffer[idx] != 0 {
                ids.insert(slsBuffer[idx])
            }
        }
        for id in CGHelpers.onlineDisplays() where id != 0 {
            ids.insert(id)
        }
        return ids
    }

    private func isKnownOrLiveBuiltin(_ id: CGDirectDisplayID) -> Bool {
        let raw = CGHelpers.signedCGBoolean(CGDisplayIsBuiltin(id))
        if raw > 0 { return true }
        if raw == 0 { return false }
        return knownBuiltinIDs.contains(id)
    }

    private func findLiveActivePhysicalDisplayID(preferBuiltin: Bool) -> CGDirectDisplayID? {
        let activeIDs = CGHelpers.activeDisplays()
        var firstPhysicalExternal: CGDirectDisplayID?
        for id in activeIDs where id != 0 {
            guard CGHelpers.isActive(id) else { continue }
            if CGHelpers.isBuiltin(id) {
                return id
            }
            let sanitized = DisplayPowerPolicy.sanitizeVendorAndModel(
                rawCGBuiltin: CGDisplayIsBuiltin(id),
                rawCGActive: CGDisplayIsActive(id),
                vendorID: CGDisplayVendorNumber(id),
                productID: CGDisplayModelNumber(id)
            )
            let infoDict = CGHelpers.displayInfoDictionary(for: id)
            let flags = DisplayPowerPolicy.classifyDisplayFlags(
                isBuiltin: false,
                isVirtualDeviceFlag: Self.boolFlag(in: infoDict, key: "kCGDisplayIsVirtualDevice"),
                isAirPlayFlag: Self.boolFlag(in: infoDict, key: "kCGDisplayIsAirPlay"),
                isDfrFlag: Self.boolFlag(in: infoDict, key: "kCGDisplayIsDFR"),
                hasIODisplayLocation: Self.hasIODisplayLocation(in: infoDict),
                vendorID: sanitized.vendorID,
                productID: sanitized.productID,
                isKnownVirtualDisplay: VirtualDisplayService.isFoveaVirtualDisplay(id)
            )
            if !flags.isVirtual && !flags.isAirPlay && firstPhysicalExternal == nil {
                firstPhysicalExternal = id
                if !preferBuiltin {
                    return id
                }
            }
        }
        return firstPhysicalExternal
    }

    private static func capturePeerSnapshots(excluding targetDisplayID: CGDirectDisplayID) -> [PeerModeSnapshot] {
        DisplayManager.shared.displays.compactMap { display in
            guard display.displayID != targetDisplayID,
                  !display.isVirtual,
                  let mode = display.currentMode else {
                return nil
            }
            return PeerModeSnapshot(
                uuid: display.displayUUID,
                width: mode.width,
                height: mode.height,
                refreshRate: mode.refreshRate,
                isHiDPI: mode.isHiDPI,
                rotation: display.rotation
            )
        }
    }

    private static func restorePeerSnapshotsIfDrifted(_ snapshots: [PeerModeSnapshot]) async {
        let live = DisplayManager.shared.displays
        for snap in snapshots {
            guard let display = live.first(where: { $0.displayUUID == snap.uuid }) else { continue }
            if display.rotation != snap.rotation && ResolutionService.shared.canRotate(display) {
                _ = await ResolutionService.shared.setRotation(snap.rotation, for: display)
            }
            let current = display.currentMode
            let drifted = current == nil
                || current?.width != snap.width
                || current?.height != snap.height
                || current?.isHiDPI != snap.isHiDPI
            if drifted {
                let candidates = display.availableModes.filter {
                    !$0.isVirtualMirrorStop && $0.width == snap.width && $0.height == snap.height
                }
                let pool = candidates.filter { $0.isHiDPI == snap.isHiDPI }
                let chosen = (pool.isEmpty ? candidates : pool).min {
                    abs($0.refreshRate - snap.refreshRate) < abs($1.refreshRate - snap.refreshRate)
                }
                if let chosen {
                    _ = await ResolutionService.shared.applyMode(chosen, to: display)
                }
            }
        }
    }

    private nonisolated static func commitDisplayEnabledAsync(
        _ displayID: CGDirectDisplayID,
        enabled: Bool,
        option: CGConfigureOption,
        timeout: TimeInterval = 10.0
    ) async -> Bool {
        let finished = DispatchSemaphore(value: 0)
        final class BoolBox: @unchecked Sendable { var value = false }
        let box = BoolBox()

        DispatchQueue.global(qos: .userInitiated).async {
            let committed = commitDisplayEnabled(displayID, enabled: enabled, option: option)
            let isActiveNow = CGHelpers.activeDisplays().contains(displayID)
            let isOnlineNow = CGHelpers.onlineDisplays().contains(displayID)
            if enabled {
                box.value = committed || isActiveNow
            } else {
                box.value = committed && (!isActiveNow || !isOnlineNow)
            }
            finished.signal()
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let waited = finished.wait(timeout: .now() + max(0.5, timeout))
                if waited == .timedOut {
                    FoveaLog.display.error(
                        "Display power commit timed out after \(Int(timeout), privacy: .public)s for display \(displayID, privacy: .public)"
                    )
                    let activeNow = CGHelpers.activeDisplays().contains(displayID)
                    continuation.resume(returning: enabled ? activeNow : !activeNow)
                } else {
                    continuation.resume(returning: box.value)
                }
            }
        }
    }

    private nonisolated static func commitDisplayEnabled(
        _ displayID: CGDirectDisplayID,
        enabled: Bool,
        option: CGConfigureOption
    ) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else {
            return false
        }
        let status = FoveaSLSConfigureDisplayEnabled(config, displayID, enabled)
        guard status == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, option) == .success
    }

    private static func attemptEnableSingleDisplay(
        _ id: CGDirectDisplayID,
        isBuiltin: Bool,
        option: CGConfigureOption,
        scopeLabel: String
    ) -> DisplayRecoveryAttempt {
        var config: CGDisplayConfigRef?
        let beginStatus = CGBeginDisplayConfiguration(&config)
        guard beginStatus == .success, let config else {
            return DisplayRecoveryAttempt(
                displayID: id,
                isBuiltin: isBuiltin,
                scopeLabel: scopeLabel,
                configureStatus: beginStatus.rawValue,
                commitStatus: CGError.cannotComplete.rawValue,
                isActiveAfterCommit: CGHelpers.isActive(id)
            )
        }

        let configureStatus = FoveaSLSConfigureDisplayEnabled(config, id, true)
        guard configureStatus == .success else {
            CGCancelDisplayConfiguration(config)
            return DisplayRecoveryAttempt(
                displayID: id,
                isBuiltin: isBuiltin,
                scopeLabel: scopeLabel,
                configureStatus: configureStatus.rawValue,
                commitStatus: CGError.cannotComplete.rawValue,
                isActiveAfterCommit: CGHelpers.isActive(id)
            )
        }

        let commitStatus = CGCompleteDisplayConfiguration(config, option)
        return DisplayRecoveryAttempt(
            displayID: id,
            isBuiltin: isBuiltin,
            scopeLabel: scopeLabel,
            configureStatus: configureStatus.rawValue,
            commitStatus: commitStatus.rawValue,
            isActiveAfterCommit: CGHelpers.isActive(id)
        )
    }

    private static func boolFlag(in dict: [String: Any]?, key: String) -> Bool {
        guard let raw = dict?[key] else { return false }
        if let boolValue = raw as? Bool { return boolValue }
        if let num = raw as? NSNumber { return num.intValue != 0 }
        return false
    }

    private static func hasIODisplayLocation(in dict: [String: Any]?) -> Bool {
        guard let location = dict?[kIODisplayLocationKey] as? String else { return false }
        return !location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func loadPersistedState() {
        if let rawTracked = defaults.array(forKey: StorageKey.trackedDisabledIDs) as? [NSNumber] {
            trackedDisabledIDs = Set(rawTracked.map { CGDirectDisplayID($0.uint32Value) }.filter { $0 != 0 })
        }
        if let rawBuiltins = defaults.array(forKey: StorageKey.knownBuiltinIDs) as? [NSNumber] {
            knownBuiltinIDs = Set(rawBuiltins.map { CGDirectDisplayID($0.uint32Value) }.filter { $0 != 0 })
        }
        if let rawNames = defaults.dictionary(forKey: StorageKey.cachedNames) as? [String: String] {
            var decoded: [CGDirectDisplayID: String] = [:]
            for (k, v) in rawNames {
                if let id = UInt32(k), id != 0 {
                    decoded[id] = v
                }
            }
            cachedNames = decoded
        }
    }

    private func updatePersistedState(
        tracked: Set<CGDirectDisplayID>,
        knownBuiltin: Set<CGDirectDisplayID>
    ) {
        let trackedChanged = tracked != trackedDisabledIDs
        let builtinChanged = knownBuiltin != knownBuiltinIDs
        trackedDisabledIDs = tracked
        knownBuiltinIDs = knownBuiltin

        if trackedChanged {
            defaults.set(tracked.sorted().map { NSNumber(value: $0) }, forKey: StorageKey.trackedDisabledIDs)
        }
        if builtinChanged {
            defaults.set(knownBuiltin.sorted().map { NSNumber(value: $0) }, forKey: StorageKey.knownBuiltinIDs)
        }

        let retained = tracked.union(knownBuiltin).union(Set(CGHelpers.onlineDisplays()))
        cachedNames = cachedNames.filter { retained.contains($0.key) }
        var encodedNames: [String: String] = [:]
        for (id, name) in cachedNames where tracked.contains(id) || knownBuiltin.contains(id) {
            encodedNames[String(id)] = name
        }
        defaults.set(encodedNames, forKey: StorageKey.cachedNames)
    }
}
