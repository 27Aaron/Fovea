import Foundation
import AppKit
import CoreGraphics
import CFoveaBridge

@MainActor
public final class MirroredModeService {
    public static let shared = MirroredModeService()

    private static let maxDeclaredLogicalStops = 14

    private struct ActiveMirrorSession {
        let token: UUID
        let virtualDisplay: CGVirtualDisplay
        var declaredLogicalStops: Set<LogicalResolution>
        let maxPixelsWide: UInt32
        let maxPixelsHigh: UInt32
        let refreshRate: Double
        let preMirrorPhysicalFrame: DisplayFrame?
    }

    private var active: [CGDirectDisplayID: ActiveMirrorSession] = [:]
    private var inFlightPhysicalIDs: Set<CGDirectDisplayID> = []
    public private(set) var activePhysicalIDs: Set<CGDirectDisplayID> = []

    private var terminateObserver: NSObjectProtocol?

    private init() {
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.teardownAll()
            }
        }
    }

    public func isActive(for physicalID: CGDirectDisplayID) -> Bool {
        active[physicalID] != nil
    }

    public func virtualDisplayID(for physicalID: CGDirectDisplayID) -> CGDirectDisplayID? {
        active[physicalID]?.virtualDisplay.displayID
    }

    public nonisolated static func isMirrorVirtual(_ displayID: CGDirectDisplayID) -> Bool {
        VirtualDisplayService.isFoveaMirrorVirtualDisplay(displayID)
    }

    public func stopMode(for physicalID: CGDirectDisplayID) -> DisplayMode? {
        guard let session = active[physicalID] else { return nil }
        let virtualID = session.virtualDisplay.displayID
        guard CGDisplayMirrorsDisplay(physicalID) == virtualID,
              let shown = ResolutionService.shared.currentMode(for: virtualID) else {
            return nil
        }
        return DisplayMode.virtualMirrorStop(
            width: shown.width,
            height: shown.height,
            refreshRate: shown.refreshRate > 0 ? shown.refreshRate : session.refreshRate
        )
    }

    /// Returns at most 14 HiDPI stops (28 paired virtual modes) to stay under WindowServer's virtual mode limit.
    public nonisolated static func availableVirtualStops(
        nativeWidth: Int,
        nativeHeight: Int,
        refreshRate: Double = 60
    ) -> [DisplayMode] {
        guard nativeWidth > 0, nativeHeight > 0 else { return [] }
        let aspect = Double(nativeWidth) / Double(nativeHeight)
        let safeRate = refreshRate > 0 ? refreshRate : 60

        var stopsByWidth: [Int: Int] = [:]

        func addWidth(_ rawWidth: Int) {
            let evenW = (rawWidth / 2) * 2
            guard evenW >= 800, evenW <= 6_144 else { return }
            let h = Int((Double(evenW) / aspect).rounded())
            let evenH = (h / 2) * 2
            guard evenH >= 600, evenH <= 4_096 else { return }
            stopsByWidth[evenW] = evenH
        }

        let fractions: [Double] = [1.0, 0.9, 0.85, 0.8, 0.75, 0.67, 0.6, 0.5]
        for fraction in fractions {
            addWidth(Int((Double(nativeWidth) * fraction).rounded()))
        }

        let canonicalWidths: [Int]
        if aspect >= 3.0 {
            canonicalWidths = [5120, 3840, 3200, 2560]
        } else if aspect >= 2.1 {
            canonicalWidths = [5120, 3840, 3440, 3008, 2560, 2288, 2048, 1920, 1720]
        } else if aspect <= 1.65 {
            canonicalWidths = [2560, 2304, 1920, 1680, 1440, 1280]
        } else {
            canonicalWidths = [3840, 3360, 3008, 2560, 2304, 2048, 1920, 1600, 1440, 1280]
        }

        for w in canonicalWidths where w <= nativeWidth && w >= Int((Double(nativeWidth) * 0.45).rounded()) {
            addWidth(w)
        }

        let sortedWidths = stopsByWidth.keys.sorted(by: >)
        var picked: [LogicalResolution] = []
        for width in sortedWidths {
            if let last = picked.last, last.width - width < 64, picked.count >= 6 {
                continue
            }
            if let height = stopsByWidth[width] {
                picked.append(LogicalResolution(width: width, height: height))
            }
            if picked.count >= 14 { break }
        }

        return picked.map {
            DisplayMode.virtualMirrorStop(width: $0.width, height: $0.height, refreshRate: safeRate)
        }
    }

    public static func availableVirtualStops(for display: DisplayInfo) -> [DisplayMode] {
        guard !display.isBuiltin else { return [] }
        let nativeW = display.nativeWidth > 0 ? display.nativeWidth : (display.currentMode?.pixelWidth ?? 0)
        let nativeH = display.nativeHeight > 0 ? display.nativeHeight : (display.currentMode?.pixelHeight ?? 0)
        let rate = display.currentMode?.refreshRate ?? 60
        return availableVirtualStops(nativeWidth: nativeW, nativeHeight: nativeH, refreshRate: rate)
    }

    public nonisolated static func defaultTargetStop(nativeWidth: Int, nativeHeight: Int) -> LogicalResolution {
        guard nativeWidth > 0, nativeHeight > 0 else {
            return LogicalResolution(width: 1920, height: 1080)
        }
        let aspect = Double(nativeWidth) / Double(nativeHeight)
        let targetWidth: Int
        if nativeWidth >= 3840 {
            targetWidth = 2560
        } else if nativeWidth >= 3000 {
            targetWidth = 2560
        } else if nativeWidth >= 2560 {
            targetWidth = 1920
        } else {
            targetWidth = nativeWidth
        }
        let evenW = max(800, (targetWidth / 2) * 2)
        let evenH = max(600, (Int((Double(evenW) / aspect).rounded()) / 2) * 2)
        return LogicalResolution(width: evenW, height: evenH)
    }

    @discardableResult
    public func enableDefault(for display: DisplayInfo) async -> Bool {
        if let saved = AppSettings.shared.savedVirtualMirrorSize(for: display.displayUUID) {
            return await apply(display: display, width: saved.width, height: saved.height)
        }
        let nativeW = display.nativeWidth > 0 ? display.nativeWidth : (display.currentMode?.pixelWidth ?? 1920)
        let nativeH = display.nativeHeight > 0 ? display.nativeHeight : (display.currentMode?.pixelHeight ?? 1080)
        let stop = Self.defaultTargetStop(nativeWidth: nativeW, nativeHeight: nativeH)
        return await apply(display: display, width: stop.width, height: stop.height)
    }

    @discardableResult
    public func apply(display: DisplayInfo, width: Int, height: Int) async -> Bool {
        guard !display.isBuiltin, !display.isVirtual else { return false }
        guard width >= 640, height >= 480, width <= 8_192, height <= 8_192 else { return false }

        let physicalID = display.displayID
        guard !inFlightPhysicalIDs.contains(physicalID) else {
            FoveaLog.virtualDisplay.notice("Virtual mirror apply already in flight for physical \(physicalID, privacy: .public)")
            return false
        }
        inFlightPhysicalIDs.insert(physicalID)
        defer { inFlightPhysicalIDs.remove(physicalID) }

        let wanted = LogicalResolution(width: width, height: height)

        if var session = active[physicalID] {
            if UInt32(width * 2) > session.maxPixelsWide || UInt32(height * 2) > session.maxPixelsHigh {
                FoveaLog.virtualDisplay.info(
                    "Recreating virtual mirror for physical \(physicalID, privacy: .public): requested \(width, privacy: .public)x\(height, privacy: .public) exceeds maxPixels"
                )
                guard await restoreLocked(physicalID: physicalID) else {
                    return false
                }
            } else {
                let vdID = session.virtualDisplay.displayID
                let preResizeFrames = DisplayArrangementMath.captureActiveFrames()
                let replacingID: CGDirectDisplayID = preResizeFrames.contains(where: { $0.id == vdID })
                    ? vdID
                    : physicalID

                if !session.declaredLogicalStops.contains(wanted) {
                    var updatedStops = session.declaredLogicalStops
                    updatedStops.insert(wanted)
                    if updatedStops.count > Self.maxDeclaredLogicalStops {
                        var trimmed = updatedStops
                            .filter { $0 != wanted }
                            .sorted { ($0.width * $0.height) > ($1.width * $1.height) }
                        trimmed = Array(trimmed.prefix(Self.maxDeclaredLogicalStops - 1))
                        trimmed.insert(wanted, at: 0)
                        updatedStops = Set(trimmed)
                    }
                    let modeSpecs = Self.buildPairedVirtualModes(
                        stops: Array(updatedStops),
                        refreshRate: session.refreshRate
                    )
                    let updated = await VirtualDisplayService.shared.applySettings(
                        to: session.virtualDisplay,
                        hiDPI: true,
                        modes: modeSpecs
                    )
                    if updated {
                        session.declaredLogicalStops = updatedStops
                        active[physicalID] = session
                    }
                }

                guard await setLooksLike(width: width, height: height, on: vdID) else {
                    FoveaLog.virtualDisplay.error("Failed to switch existing virtual \(vdID, privacy: .public) to \(width, privacy: .public)x\(height, privacy: .public)")
                    return false
                }

                let origins = DisplayArrangementMath.computeOriginsForReplacement(
                    replacing: replacingID,
                    with: vdID,
                    newSize: (width: Int32(width), height: Int32(height)),
                    currentFrames: preResizeFrames
                )

                if CGDisplayMirrorsDisplay(physicalID) != vdID {
                    guard await MirrorService.shared.enableMirror(source: vdID, target: physicalID, origins: origins) else {
                        FoveaLog.virtualDisplay.error("Failed to re-arm mirror virtual \(vdID, privacy: .public) -> physical \(physicalID, privacy: .public)")
                        return false
                    }
                } else if !origins.isEmpty {
                    _ = await MirrorService.shared.applyOrigins(origins)
                }

                await verifyAndReapplyOriginsIfNeeded(origins)
                finishApply(display: display, width: width, height: height, refreshRate: session.refreshRate)
                return true
            }
        }

        let preMirrorFrames = DisplayArrangementMath.captureActiveFrames()
        let preMirrorPhysicalFrame = preMirrorFrames.first(where: { $0.id == physicalID })

        guard let session = await createMirrorSession(
            for: display,
            mustInclude: wanted,
            preMirrorPhysicalFrame: preMirrorPhysicalFrame
        ) else {
            return false
        }

        let vdID = session.virtualDisplay.displayID
        active[physicalID] = session
        activePhysicalIDs.insert(physicalID)

        guard await setLooksLike(width: width, height: height, on: vdID) else {
            FoveaLog.virtualDisplay.error("setLooksLike \(width, privacy: .public)x\(height, privacy: .public) failed on fresh virtual \(vdID, privacy: .public)")
            await restoreLocked(physicalID: physicalID)
            return false
        }

        let origins = DisplayArrangementMath.computeOriginsForReplacement(
            replacing: physicalID,
            with: vdID,
            newSize: (width: Int32(width), height: Int32(height)),
            currentFrames: preMirrorFrames
        )

        guard await MirrorService.shared.enableMirror(source: vdID, target: physicalID, origins: origins) else {
            FoveaLog.virtualDisplay.error("enableMirror failed (virtual \(vdID, privacy: .public) -> physical \(physicalID, privacy: .public))")
            await restoreLocked(physicalID: physicalID)
            return false
        }

        await verifyAndReapplyOriginsIfNeeded(origins)
        FoveaLog.virtualDisplay.info("Mirrored physical \(physicalID, privacy: .public) onto HiDPI virtual \(vdID, privacy: .public) at \(width, privacy: .public)x\(height, privacy: .public)")
        finishApply(display: display, width: width, height: height, refreshRate: session.refreshRate)
        return true
    }

    @discardableResult
    public func restore(display: DisplayInfo, forgetSaved shouldForget: Bool = true) async -> Bool {
        let ok = await restore(physicalID: display.displayID)
        if shouldForget {
            forgetSaved(for: display)
        }
        if ok {
            await ResolutionService.shared.refreshModes(for: display)
        }
        return ok
    }

    /// Unmirrors before releasing `CGVirtualDisplay`; destroying an active mirror master leaves CoreGraphics undefined.
    @discardableResult
    public func restore(physicalID: CGDirectDisplayID) async -> Bool {
        guard !inFlightPhysicalIDs.contains(physicalID) else {
            FoveaLog.virtualDisplay.notice("Virtual mirror transition already in flight for physical \(physicalID, privacy: .public)")
            return false
        }
        inFlightPhysicalIDs.insert(physicalID)
        defer { inFlightPhysicalIDs.remove(physicalID) }
        return await restoreLocked(physicalID: physicalID)
    }

    @discardableResult
    private func restoreLocked(physicalID: CGDirectDisplayID) async -> Bool {
        // Extract only value fields so no strong local reference retains `CGVirtualDisplay` past removal.
        guard let snapshot: (vdID: CGDirectDisplayID, preMirrorPhysicalFrame: DisplayFrame?) = active[physicalID].map({
            ($0.virtualDisplay.displayID, $0.preMirrorPhysicalFrame)
        }) else {
            return true
        }
        let vdID = snapshot.vdID

        FoveaLog.virtualDisplay.info("Restoring physical \(physicalID, privacy: .public): unmirroring and destroying virtual \(vdID, privacy: .public)")

        let preUnmirrorFrames = DisplayArrangementMath.captureActiveFrames()
        let isStillMirrored = CGDisplayMirrorsDisplay(physicalID) == vdID
        if isStillMirrored {
            let estimatedSize: (width: Int32, height: Int32)? = {
                if let pre = snapshot.preMirrorPhysicalFrame, pre.width > 0, pre.height > 0 {
                    return (pre.width, pre.height)
                }
                if let mode = CGDisplayCopyDisplayMode(physicalID), mode.width > 0, mode.height > 0 {
                    return (Int32(mode.width), Int32(mode.height))
                }
                return nil
            }()
            let unmirrorOrigins: [(id: CGDirectDisplayID, x: Int32, y: Int32)] = estimatedSize.map { size in
                DisplayArrangementMath.computeOriginsForReplacement(
                    replacing: vdID,
                    with: physicalID,
                    newSize: size,
                    currentFrames: preUnmirrorFrames
                )
            } ?? []

            guard await MirrorService.shared.disableMirror(displayID: physicalID, origins: unmirrorOrigins) else {
                FoveaLog.virtualDisplay.error("Failed to unmirror physical \(physicalID, privacy: .public); retaining virtual \(vdID, privacy: .public)")
                return false
            }
        }

        // Drops the sole strong reference to `CGVirtualDisplay` before awaiting WindowServer offline teardown.
        active.removeValue(forKey: physicalID)
        activePhysicalIDs.remove(physicalID)
        await waitForDisplayOffline(vdID)

        if isStillMirrored, preUnmirrorFrames.contains(where: { $0.id == vdID }) {
            let liveBounds = CGDisplayBounds(physicalID)
            let actualW = Int32(liveBounds.size.width.rounded())
            let actualH = Int32(liveBounds.size.height.rounded())
            if actualW > 0, actualH > 0 {
                let finalOrigins = DisplayArrangementMath.computeOriginsForReplacement(
                    replacing: vdID,
                    with: physicalID,
                    newSize: (width: actualW, height: actualH),
                    currentFrames: preUnmirrorFrames
                )
                await verifyAndReapplyOriginsIfNeeded(finalOrigins, persistence: .permanently)
            }
        }
        return true
    }

    public func forgetSaved(for display: DisplayInfo) {
        AppSettings.shared.setSavedVirtualMirrorSize(nil, for: display.displayUUID)
    }

    public func reapplySaved(for display: DisplayInfo) async {
        guard !display.isBuiltin,
              !display.isVirtual,
              !isActive(for: display.displayID),
              let saved = AppSettings.shared.savedVirtualMirrorSize(for: display.displayUUID) else {
            return
        }
        FoveaLog.virtualDisplay.info("Re-applying saved virtual mirror \(saved.width, privacy: .public)x\(saved.height, privacy: .public) on \(display.name, privacy: .public)")
        _ = await apply(display: display, width: saved.width, height: saved.height)
    }

    public func reconcile(online: Set<CGDirectDisplayID>) {
        for (physicalID, session) in active
        where !inFlightPhysicalIDs.contains(physicalID)
            && (!online.contains(physicalID) || !online.contains(session.virtualDisplay.displayID)) {
            if online.contains(physicalID),
               CGDisplayMirrorsDisplay(physicalID) == session.virtualDisplay.displayID {
                _ = MirrorService.shared.disableMirrorSync(displayID: physicalID)
            }
            active.removeValue(forKey: physicalID)
            activePhysicalIDs.remove(physicalID)
        }
    }

    public func recoverStrandedMirrors() {
        let trackedVirtualIDs = Set(active.values.map { $0.virtualDisplay.displayID })
        for id in CGHelpers.onlineDisplays()
        where Self.isMirrorVirtual(id) && !trackedVirtualIDs.contains(id) {
            for target in MirrorService.shared.mirrorTargets(of: id) {
                FoveaLog.virtualDisplay.notice("Recovering stranded mirror target \(target, privacy: .public) from stray virtual \(id, privacy: .public)")
                _ = MirrorService.shared.disableMirrorSync(displayID: target)
            }
        }
    }

    /// Synchronous, idempotent teardown for `applicationWillTerminate`.
    public func teardownAll() {
        guard !active.isEmpty else { return }
        for physicalID in active.keys {
            _ = MirrorService.shared.disableMirrorSync(displayID: physicalID)
        }
        active.removeAll()
        activePhysicalIDs.removeAll()
        FoveaLog.virtualDisplay.info("Tore down all Virtual HiDPI Mirror sessions")
    }

    private func finishApply(display: DisplayInfo, width: Int, height: Int, refreshRate: Double) {
        AppSettings.shared.setSavedVirtualMirrorSize((width: width, height: height), for: display.displayUUID)
        display.performBatchUpdate { info in
            info.isVirtualHiDPIMirrorActive = true
            info.isMirrored = true
            info.currentMode = DisplayMode.virtualMirrorStop(
                width: width,
                height: height,
                refreshRate: refreshRate
            )
        }
    }

    private func createMirrorSession(
        for display: DisplayInfo,
        mustInclude: LogicalResolution,
        preMirrorPhysicalFrame: DisplayFrame?
    ) async -> ActiveMirrorSession? {
        let nativeW = display.nativeWidth > 0 ? display.nativeWidth : (display.currentMode?.pixelWidth ?? mustInclude.width)
        let nativeH = display.nativeHeight > 0 ? display.nativeHeight : (display.currentMode?.pixelHeight ?? mustInclude.height)
        guard nativeW > 0, nativeH > 0 else { return nil }

        let panelRate = display.currentMode?.refreshRate ?? 60
        let rate: Double = panelRate > 0 ? panelRate : 60

        var logicalStops = Self.availableVirtualStops(
            nativeWidth: nativeW,
            nativeHeight: nativeH,
            refreshRate: rate
        ).map { LogicalResolution(width: $0.width, height: $0.height) }

        if !logicalStops.contains(mustInclude) {
            logicalStops.insert(mustInclude, at: 0)
        }
        if logicalStops.count > Self.maxDeclaredLogicalStops {
            logicalStops = Array(logicalStops.prefix(Self.maxDeclaredLogicalStops))
        }

        let maxStopW = max(nativeW, logicalStops.map(\.width).max() ?? mustInclude.width)
        let maxStopH = max(nativeH, logicalStops.map(\.height).max() ?? mustInclude.height)
        let maxPixelsWide = UInt32(maxStopW * 2)
        let maxPixelsHigh = UInt32(maxStopH * 2)

        let physicalMM = CGDisplayScreenSize(display.displayID)
        let sizeMM = (physicalMM.width > 0 && physicalMM.height > 0)
            ? physicalMM
            : CGSize(width: Double(nativeW) / 110.0 * 25.4, height: Double(nativeH) / 110.0 * 25.4)

        let productID = VirtualDisplayService.derivedProductID(
            vendorID: display.vendorID,
            productID: display.productID,
            serialNumber: display.serialNumber
        )

        let pairedModes = Self.buildPairedVirtualModes(stops: logicalStops, refreshRate: rate)
        let spec = VirtualDisplaySpec(
            name: "\(display.name) (Fovea HiDPI)",
            maxPixelsWide: maxPixelsWide,
            maxPixelsHigh: maxPixelsHigh,
            sizeInMillimeters: sizeMM,
            productID: productID,
            serialNumber: VirtualDisplayService.mirrorSerialMarker,
            hiDPI: true,
            modes: pairedModes
        )

        let physicalID = display.displayID
        let sessionToken = UUID()
        guard let vd = await VirtualDisplayService.shared.createVirtualDisplay(
            spec: spec,
            onTerminate: { [weak self] in
                Task { @MainActor in
                    guard let self,
                          let current = self.active[physicalID],
                          current.token == sessionToken else {
                        return
                    }
                    if CGDisplayMirrorsDisplay(physicalID) == current.virtualDisplay.displayID {
                        _ = MirrorService.shared.disableMirrorSync(displayID: physicalID)
                    }
                    self.active.removeValue(forKey: physicalID)
                    self.activePhysicalIDs.remove(physicalID)
                }
            }
        ) else {
            return nil
        }

        return ActiveMirrorSession(
            token: sessionToken,
            virtualDisplay: vd,
            declaredLogicalStops: Set(logicalStops),
            maxPixelsWide: maxPixelsWide,
            maxPixelsHigh: maxPixelsHigh,
            refreshRate: rate,
            preMirrorPhysicalFrame: preMirrorPhysicalFrame
        )
    }

    private func verifyAndReapplyOriginsIfNeeded(
        _ origins: [(id: CGDirectDisplayID, x: Int32, y: Int32)],
        persistence: CGConfigureOption = .forSession
    ) async {
        guard !origins.isEmpty else { return }
        let liveOrigins: () -> [(id: CGDirectDisplayID, x: Int32, y: Int32)] = {
            origins.filter { entry in
                let bounds = CGDisplayBounds(entry.id)
                return bounds.size.width > 0 && bounds.size.height > 0
            }
        }
        let allAligned: ([(id: CGDirectDisplayID, x: Int32, y: Int32)]) -> Bool = { entries in
            entries.allSatisfy { entry in
                let bounds = CGDisplayBounds(entry.id)
                let dx = abs(Int32(bounds.origin.x.rounded()) - entry.x)
                let dy = abs(Int32(bounds.origin.y.rounded()) - entry.y)
                return dx <= 2 && dy <= 2
            }
        }
        let initialLive = liveOrigins()
        guard !initialLive.isEmpty else { return }
        if !allAligned(initialLive) {
            try? await Task.sleep(nanoseconds: 150_000_000)
            let retryLive = liveOrigins()
            if !retryLive.isEmpty {
                _ = await MirrorService.shared.applyOrigins(retryLive, persistence: persistence)
            }
            return
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
        let settledLive = liveOrigins()
        if !settledLive.isEmpty, !allAligned(settledLive) {
            _ = await MirrorService.shared.applyOrigins(settledLive, persistence: persistence)
        }
    }

    /// Declares both 2x backing and 1x logical modes per stop; WindowServer requires the pair to apply HiDPI modes.
    internal nonisolated static func buildPairedVirtualModes(
        stops: [LogicalResolution],
        refreshRate: Double
    ) -> [VirtualDisplaySpec.ModeSpec] {
        let rate = refreshRate > 0 ? refreshRate : 60
        var modes: [VirtualDisplaySpec.ModeSpec] = []
        var seen = Set<VirtualDisplaySpec.ModeSpec>()

        for stop in stops where stop.width > 0 && stop.height > 0 {
            let backing = VirtualDisplaySpec.ModeSpec(
                width: UInt32(stop.width * 2),
                height: UInt32(stop.height * 2),
                refreshRate: rate
            )
            let logical = VirtualDisplaySpec.ModeSpec(
                width: UInt32(stop.width),
                height: UInt32(stop.height),
                refreshRate: rate
            )
            if seen.insert(backing).inserted { modes.append(backing) }
            if seen.insert(logical).inserted { modes.append(logical) }
        }
        return modes
    }

    private func setLooksLike(width: Int, height: Int, on virtualID: CGDirectDisplayID) async -> Bool {
        let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary

        for attempt in 0..<10 {
            if attempt > 0 {
                _ = await DisplayReconfigWaiter.shared.next(
                    for: virtualID,
                    matching: [.setModeFlag, .addFlag],
                    timeout: 0.4
                )
            }

            if let current = CGDisplayCopyDisplayMode(virtualID),
               current.width == width,
               current.height == height,
               current.pixelWidth == width * 2 {
                return true
            }

            guard let rawModes = CGDisplayCopyAllDisplayModes(virtualID, options) as? [CGDisplayMode],
                  let target = rawModes
                    .filter({ $0.width == width && $0.height == height && $0.pixelWidth == width * 2 })
                    .max(by: { $0.refreshRate < $1.refreshRate }) else {
                continue
            }

            if await ResolutionService.shared.applyCGMode(target, on: virtualID, persistence: .forSession) {
                return true
            }
        }
        return false
    }

    private func waitForDisplayOffline(_ displayID: CGDirectDisplayID) async {
        guard CGHelpers.onlineDisplays().contains(displayID) else { return }
        _ = await DisplayReconfigWaiter.shared.next(
            for: displayID,
            matching: [.removeFlag],
            timeout: 1.5
        )
    }
}
