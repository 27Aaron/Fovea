import Foundation
import AppKit
import CoreGraphics
import os.log

private func foveaDisplayReconfigurationCallback(
    displayID: CGDirectDisplayID,
    flags: CGDisplayChangeSummaryFlags,
    userInfo: UnsafeMutableRawPointer?
) {
    guard !flags.contains(.beginConfigurationFlag) else { return }
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            DisplayManager.shared.handleReconfigurationCallback(displayID: displayID, flags: flags)
        }
    }
}

@MainActor
public final class DisplayManager {
    public static let shared = DisplayManager()

    /// Visible connected displays, sorted with built-in panels first.
    public private(set) var displays: [DisplayInfo] = []

    /// Return `true` to hide a display (e.g. internal mirror virtuals) from `displays`.
    public var shouldExcludeDisplay: (@MainActor (CGDirectDisplayID) -> Bool)?

    public var isVirtualDisplay: (@MainActor (CGDirectDisplayID) -> Bool)?

    public var onPopulateHiDPIState: (@MainActor (DisplayInfo) -> Void)?

    /// Called on topology refresh with all online IDs, including excluded virtual displays.
    public var onTopologyChanged: (@MainActor (Set<CGDirectDisplayID>) -> Void)?

    /// Called for each non-begin CoreGraphics reconfiguration event.
    public var onRawReconfigurationEvent: (@MainActor (CGDirectDisplayID, CGDisplayChangeSummaryFlags) -> Void)?

    public var onDisplaysWillSleep: (@MainActor ([DisplayInfo]) -> Void)?

    public var onDisplaysDidWake: (@MainActor ([DisplayInfo]) -> Void)?

    public var onWillTerminate: (@MainActor () -> Void)?

    private var isStarted = false
    private var hasPreparedForTermination = false
    private var knownOnlineIDs: Set<CGDirectDisplayID> = []
    private var lastExternalChannelFingerprints: [CGDirectDisplayID: DDCServiceMatcher.Identity] = [:]
    private var wakeFreezeGate = WakeTopologyFreezeGate()
    private var reconfigDebounceTask: Task<Void, Never>?
    private var wakeRecoveryTask: Task<Void, Never>?
    private var hotplugRereadTasks: [CGDirectDisplayID: Task<Void, Never>] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var terminationObserver: NSObjectProtocol?

    private init() {
        BrightnessService.shared.displayLookup = { [weak self] displayID in
            self?.display(for: displayID)
        }
    }

    /// True during sleep or brief post-wake partial enumeration before all monitors return.
    public var isWakeTopologyFrozen: Bool {
        wakeFreezeGate.isFrozen(at: ProcessInfo.processInfo.systemUptime)
    }

    public func display(for displayID: CGDirectDisplayID) -> DisplayInfo? {
        displays.first { $0.displayID == displayID }
    }

    public func display(forUUID uuid: String) -> DisplayInfo? {
        displays.first { $0.displayUUID == uuid }
    }

    /// Idempotent.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        hasPreparedForTermination = false

        // Sync online UUIDs individually so persisted offline DDC-disabled entries stay intact.
        for id in CGHelpers.onlineDisplays() {
            let uuid = CGHelpers.stableUUID(for: id)
            DDCService.shared.setDDCDisabled(AppSettings.shared.isDDCDisabled(for: uuid), forUUID: uuid)
        }

        let registerStatus = CGDisplayRegisterReconfigurationCallback(
            foveaDisplayReconfigurationCallback,
            nil
        )
        if registerStatus != .success {
            FoveaLog.display.error("CGDisplayRegisterReconfigurationCallback failed: \(registerStatus.rawValue, privacy: .public)")
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        let sleepObs = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDisplaysWillSleep()
            }
        }
        let wakeObs = wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDisplaysDidWake()
            }
        }
        let systemWakeObs = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDisplaysDidWake()
            }
        }
        workspaceObservers = [sleepObs, wakeObs, systemWakeObs]

        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.prepareForTermination()
            }
        }

        DisplayPowerService.shared.start()
        refreshDisplays()
        FoveaLog.display.notice("DisplayManager started (\(self.displays.count, privacy: .public) visible displays)")
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        _ = CGDisplayRemoveReconfigurationCallback(foveaDisplayReconfigurationCallback, nil)
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()

        if let termObs = terminationObserver {
            NotificationCenter.default.removeObserver(termObs)
            terminationObserver = nil
        }

        reconfigDebounceTask?.cancel()
        reconfigDebounceTask = nil
        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = nil
        DisplayPowerService.shared.stop()
        BrightnessService.shared.stopObservingAllNativeBrightness()
    }

    /// Stops media keys, global hotkeys, restores soft-disabled displays, tears down virtual displays, and synchronously restores gamma tables.
    public func prepareForTermination() {
        guard !hasPreparedForTermination else { return }
        hasPreparedForTermination = true
        MediaKeyService.shared.stop()
        GlobalHotkeyService.shared.stop()
        BrightnessService.shared.stopObservingAllNativeBrightness()
        BrightnessBoostService.shared.prepareForTermination()
        KeepAwakeService.shared.prepareForTermination()
        StandaloneVirtualDisplayManager.shared.tearDownAll()
        onWillTerminate?()
        BrightnessScreenOffController.shared.restoreAllSoftBlanked()
        _ = DisplayPowerService.shared.restoreTrackedDisabledSync(allowUntrackedHeadlessFallback: true)
        DisplayPowerService.shared.stop()
        GammaService.shared.restoreAllDisplaysSync()
    }

    public func refreshDisplays() {
        let onlineIDs = CGHelpers.onlineDisplays()
        let onlineSet = Set(onlineIDs)

        let currentExternalFingerprints = buildExternalChannelFingerprints(for: onlineIDs)
        let changedChannelIDs = DDCTopologyChange.changedChannels(
            previous: lastExternalChannelFingerprints,
            current: currentExternalFingerprints
        )
        lastExternalChannelFingerprints = currentExternalFingerprints
        if !changedChannelIDs.isEmpty {
            DDCService.shared.invalidateChannels(for: changedChannelIDs)
            BrightnessService.shared.invalidateTopology(for: changedChannelIDs)
        }

        // Invalidate removed IDs first so reused display IDs never inherit stale state.
        let removedIDs = knownOnlineIDs.subtracting(onlineSet)
        for removedID in removedIDs {
            invalidatePerDisplayServices(for: removedID)
        }
        knownOnlineIDs = onlineSet

        let existingByID = Dictionary(uniqueKeysWithValues: displays.map { ($0.displayID, $0) })
        let settings = AppSettings.shared
        var updatedList: [DisplayInfo] = []

        for displayID in onlineIDs {
            if shouldExcludeDisplay?(displayID) == true {
                continue
            }

            let uuid = CGHelpers.stableUUID(for: displayID)
            if let existing = existingByID[displayID], existing.displayUUID != uuid {
                invalidatePerDisplayServices(for: displayID)
            }
            let isBuiltin = CGHelpers.isBuiltin(displayID)
            let isVirtual = isVirtualDisplay?(displayID) ?? false
            let isAppleNative = BrightnessService.hasNativeBrightness(for: displayID)
            let isMirrored = CGDisplayMirrorsDisplay(displayID) != kCGNullDirectDisplay
            let isMain = CGHelpers.isMain(displayID)
            let rotation = DisplayRotation(degrees: CGDisplayRotation(displayID))
            let name = CGHelpers.displayName(for: displayID)
            let (nativeW, nativeH) = Self.detectNativeResolution(for: displayID)
            let ddcDisabled = settings.isDDCDisabled(for: uuid)
            let brightnessSoftwareForced = settings.isBrightnessSoftwareForced(for: uuid)
            DDCService.shared.setDDCDisabled(ddcDisabled, forUUID: uuid)
            let volumeForced = settings.isVolumeForced(for: uuid)
            let volumeDisabled = settings.isVolumeDisabled(for: uuid)
            let savedDimming = settings.softwareDimmingFactor(for: uuid)

            let info: DisplayInfo
            if let existing = existingByID[displayID], existing.displayUUID == uuid {
                info = existing
                info.performBatchUpdate { d in
                    d.name = name
                    d.isMirrored = isMirrored
                    d.isMain = isMain
                    d.rotation = rotation
                    d.isAppleNativeDisplay = isAppleNative
                    if nativeW > 0 { d.nativeWidth = nativeW }
                    if nativeH > 0 { d.nativeHeight = nativeH }
                    d.ddcDisabledByUser = ddcDisabled
                    d.brightnessSoftwareForcedByUser = brightnessSoftwareForced
                    d.volumeForced = volumeForced
                    d.volumeDisabled = volumeDisabled
                    if d.isBuiltin || d.isAppleNativeDisplay {
                        d.brightnessControlMode = .native
                    } else if d.isVirtual || ddcDisabled || brightnessSoftwareForced {
                        d.brightnessControlMode = .software
                    }
                }
            } else {
                let initialMode: DisplayInfo.BrightnessControlMode
                if isBuiltin || isAppleNative {
                    initialMode = .native
                } else if isVirtual || ddcDisabled || brightnessSoftwareForced {
                    initialMode = .software
                } else {
                    initialMode = .ddc
                }

                let vendorID = CGHelpers.vendorID(for: displayID)
                let cachedCodes = settings.cachedInputSources(for: uuid) ?? []
                let customPorts = settings.customInputPorts(for: uuid)
                let hiddenCodes = settings.hiddenInputSourceCodes(for: uuid)
                let savedInputCode = settings.savedDDCInputSource(for: uuid)
                let transportCategory = (isBuiltin || isVirtual)
                    ? nil
                    : CGHelpers.downstreamTransportCategory(for: displayID)
                let hdmiPortIndex = (isBuiltin || isVirtual)
                    ? nil
                    : DDCService.shared.cachedEDID(for: displayID)
                        .flatMap { DDCInputSource.parseEDIDHDMIPortIndex(from: $0) }
                let resolvedInputs = DDCInputSource.resolveSelectableInputs(
                    vendorID: vendorID,
                    capabilityCodes: cachedCodes,
                    currentCode: savedInputCode,
                    customPorts: customPorts,
                    hiddenCodes: hiddenCodes
                )
                let savedInput = savedInputCode.map { code in
                    DDCInputSource.resolveCurrentInput(
                        rawCode: code,
                        selectableInputs: resolvedInputs,
                        vendorID: vendorID,
                        transportCategory: transportCategory,
                        hdmiPortIndex: hdmiPortIndex
                    )
                }

                let initialBrightness: Int
                if isVirtual {
                    initialBrightness = GammaService.softwareBrightnessPercent(forDimmingFactor: savedDimming)
                } else {
                    initialBrightness = settings.savedLastBrightness(for: uuid) ?? 50
                }
                let initialVolume = settings.savedLastVolume(for: uuid) ?? 50

                info = DisplayInfo(
                    displayID: displayID,
                    displayUUID: uuid,
                    name: name,
                    vendorID: vendorID,
                    productID: CGHelpers.productID(for: displayID),
                    serialNumber: CGHelpers.serialNumber(for: displayID),
                    isBuiltin: isBuiltin,
                    isVirtual: isVirtual,
                    isMirrored: isMirrored,
                    isMain: isMain,
                    rotation: rotation,
                    isAppleNativeDisplay: isAppleNative,
                    nativeWidth: nativeW,
                    nativeHeight: nativeH,
                    brightness: initialBrightness,
                    softwareDimmingFactor: savedDimming,
                    brightnessControlMode: initialMode,
                    volume: initialVolume,
                    volumeSupported: !isBuiltin && !isVirtual && !ddcDisabled && !volumeDisabled
                        && (settings.isVolumeCapable(for: uuid) || volumeForced),
                    volumeForced: volumeForced,
                    volumeDisabled: volumeDisabled,
                    ddcSupported: false,
                    ddcDisabledByUser: ddcDisabled,
                    brightnessSoftwareForcedByUser: brightnessSoftwareForced,
                    currentInputSource: savedInput,
                    supportedInputSources: resolvedInputs.isEmpty ? DDCInputSource.standardSources : resolvedInputs
                )
                if !isBuiltin && !isVirtual && !isAppleNative {
                    scheduleHotplugReread(for: info)
                }
            }

            updatedList.append(info)
        }

        let spatialEntries = updatedList.filter { !$0.isVirtual }.map {
            DisplaySpatialTagging.DisplayBoundsEntry(
                displayID: $0.displayID,
                isBuiltin: $0.isBuiltin,
                bounds: CGDisplayBounds($0.displayID)
            )
        }
        let spatialTags = DisplaySpatialTagging.computeTags(for: spatialEntries)
        let spatialRanks = DisplaySpatialTagging.computeSortRanks(for: spatialEntries)
        for info in updatedList {
            let tag = spatialTags[info.displayID]
            if info.spatialTag != tag {
                info.spatialTag = tag
            }
        }

        updatedList.sort { lhs, rhs in
            if lhs.isBuiltin != rhs.isBuiltin { return lhs.isBuiltin }
            if lhs.isVirtual != rhs.isVirtual { return !lhs.isVirtual }
            let lhsRank = spatialRanks[lhs.displayID]
            let rhsRank = spatialRanks[rhs.displayID]
            if let lhsRank, let rhsRank, lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            if lhs.name != rhs.name {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return lhs.displayID < rhs.displayID
        }

        displays = updatedList
        let activePhysicalCount = updatedList.filter { !$0.isVirtual }.count
        _ = wakeFreezeGate.shouldSuppressTransientMutation(
            currentDisplayCount: activePhysicalCount,
            at: ProcessInfo.processInfo.systemUptime
        )
        DisplayPowerService.shared.syncActiveDisplays(onlineSet: onlineSet)
        DisplayPowerService.shared.scheduleHeadlessRecoveryCheck(reason: "topology-refresh")
        DisplayPowerService.shared.reconcileDockedBuiltin(displays: displays)
        onTopologyChanged?(onlineSet)
        BrightnessService.shared.startObservingNativeBrightness(for: displays)

        for display in displays {
            refreshDisplayControls(for: display)
        }

        DisplayNotifications.postDisplaysDidChange()
    }

    public func refreshDisplayControls(for display: DisplayInfo) {
        onPopulateHiDPIState?(display)
        DisplayHDRService.shared.refreshHDRState(for: display)
        BrightnessBoostService.shared.refreshEligibility(for: display)
        if !display.isVirtual && display.nominalMaxNits == nil {
            let displayID = display.displayID
            let isBuiltin = display.isBuiltin
            Task.detached(priority: .utility) {
                let metrics = DisplayLuminanceService.luminanceMetrics(displayID: displayID, isBuiltin: isBuiltin)
                guard metrics.peakNits != nil || metrics.maxFrameAverageNits != nil else { return }
                await MainActor.run { [weak display] in
                    display?.performBatchUpdate { d in
                        if let peak = metrics.peakNits {
                            d.nominalMaxNits = peak
                        }
                        if let avg = metrics.maxFrameAverageNits {
                            d.nominalMaxFrameAverageNits = avg
                        }
                    }
                }
            }
        }
        if display.brightnessControlMode == .software || display.softwareDimmingFactor < 0.999 {
            GammaService.shared.restoreSavedDimming(for: display)
        }
        BrightnessService.shared.refreshBrightness(for: display)
        VolumeService.shared.refreshVolume(for: display)
        if InputSourceService.shared.isAvailable(for: display) {
            Task { @MainActor in
                await InputSourceService.shared.refreshInputSource(for: display)
            }
        }
    }

    public func refreshAllControls() {
        for display in displays {
            refreshDisplayControls(for: display)
        }
    }

    internal func handleReconfigurationCallback(
        displayID: CGDirectDisplayID,
        flags: CGDisplayChangeSummaryFlags
    ) {
        onRawReconfigurationEvent?(displayID, flags)

        let topologyMutated = flags.contains(.addFlag)
            || flags.contains(.removeFlag)
            || flags.contains(.enabledFlag)
            || flags.contains(.disabledFlag)
            || flags.contains(.mirrorFlag)
            || flags.contains(.unMirrorFlag)

        if topologyMutated {
            let liveOnline = CGHelpers.onlineDisplays()
            let currentFingerprints = buildExternalChannelFingerprints(for: liveOnline)
            let changed = DDCTopologyChange.changedChannels(
                previous: lastExternalChannelFingerprints,
                current: currentFingerprints
            )
            lastExternalChannelFingerprints = currentFingerprints
            if !changed.isEmpty {
                DDCService.shared.invalidateChannels(for: changed)
                BrightnessService.shared.invalidateTopology(for: changed)
            }
            VolumeService.shared.forgetAudioOutputTies()
        }

        reconfigDebounceTask?.cancel()
        reconfigDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.refreshDisplays()
        }
    }

    private func buildExternalChannelFingerprints(
        for onlineIDs: [CGDirectDisplayID]
    ) -> [CGDirectDisplayID: DDCServiceMatcher.Identity] {
        var result: [CGDirectDisplayID: DDCServiceMatcher.Identity] = [:]
        for id in onlineIDs where !CGHelpers.isBuiltin(id) && (isVirtualDisplay?(id) != true) {
            result[id] = DDCServiceMatcher.Identity(
                vendor: CGHelpers.vendorID(for: id),
                product: CGHelpers.productID(for: id),
                serial: CGHelpers.serialNumber(for: id),
                location: DDCService.shared.channelLocation(for: id)
            )
        }
        return result
    }

    private func handleDisplaysWillSleep() {
        FoveaLog.display.notice("displays going to sleep")
        DisplayPowerService.shared.setScreensAsleep(true)
        wakeFreezeGate.beginSleep(expectedDisplayCount: displays.filter { !$0.isVirtual }.count)
        wakeRecoveryTask?.cancel()
        onDisplaysWillSleep?(displays)
    }

    private func scheduleHotplugReread(for display: DisplayInfo) {
        let displayID = display.displayID
        hotplugRereadTasks[displayID]?.cancel()
        hotplugRereadTasks[displayID] = Task { @MainActor [weak self, weak display] in
            // Many monitors take ~2-3s after hotplug before their DDC MCU answers reads reliably.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self, let display,
                  self.displays.contains(where: { $0.displayID == displayID }) else {
                return
            }
            self.hotplugRereadTasks.removeValue(forKey: displayID)
            BrightnessService.shared.refreshBrightness(for: display)
            VolumeService.shared.refreshVolume(for: display)
        }
    }

    private func invalidatePerDisplayServices(for displayID: CGDirectDisplayID) {
        hotplugRereadTasks.removeValue(forKey: displayID)?.cancel()
        DDCService.shared.clearCache(for: displayID)
        DisplayHDRService.shared.invalidate(for: displayID)
        BrightnessBoostService.shared.invalidate(for: displayID)
        BrightnessService.shared.invalidateState(for: displayID)
        BrightnessScreenOffController.shared.invalidate(for: displayID)
        VolumeService.shared.invalidate(for: displayID)
        InputSourceService.shared.invalidate(for: displayID)
        GammaService.shared.invalidate(for: displayID)
    }

    private func handleDisplaysDidWake() {
        FoveaLog.display.notice("displays woke; scheduling DDC & HiDPI recovery")
        DisplayPowerService.shared.setScreensAsleep(false)
        wakeFreezeGate.beginWake(at: ProcessInfo.processInfo.systemUptime)
        DDCService.shared.resetFailureStateAfterWake()
        VolumeService.shared.forgetAudioOutputTies()
        let externalIDs = Set(displays.filter { !$0.isBuiltin && !$0.isVirtual }.map(\.displayID))
        if !externalIDs.isEmpty {
            BrightnessService.shared.invalidateTopology(for: externalIDs)
        }

        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = Task { @MainActor [weak self] in
            // External monitors often take 1.5s–4s after wake before their DDC MCU responds.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }

            self.refreshDisplays()
            BrightnessBoostService.shared.reapplyAll(for: self.displays)
            _ = CoreBrightnessService.shared.reassertTrueTone()
            DisplayPowerService.shared.scheduleHeadlessRecoveryCheck(reason: "wake")
            self.onDisplaysDidWake?(self.displays)

            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            for display in self.displays where !display.isBuiltin && !display.isVirtual {
                BrightnessService.shared.refreshBrightness(for: display)
                VolumeService.shared.refreshVolume(for: display)
                if InputSourceService.shared.isAvailable(for: display) {
                    await InputSourceService.shared.refreshInputSource(for: display)
                }
            }
        }
    }

    public func diagnosticsSummary() -> String {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "arm64 (Apple Silicon)"
        #elseif arch(x86_64)
        let arch = "x86_64 (Intel)"
        #else
        let arch = "unknown"
        #endif

        var lines: [String] = [
            "Fovea Diagnostics",
            "macOS: \(osVersion)",
            "Arch: \(arch)",
            "Accessibility Trusted: \(MediaKeyService.shared.isAccessibilityTrusted)",
            "Media Key Tap Running: \(MediaKeyService.shared.isRunning)",
            DisplayPowerService.shared.diagnosticsSummary()
        ]

        if let audio = VolumeService.shared.defaultOutputDevice(matchingCandidates: displays) {
            lines.append(
                "Default Audio Output: \(audio.name ?? "Unknown") (displayAudio=\(audio.isDisplayAudio), systemVolume=\(audio.hasSystemVolume))"
            )
        }

        lines.append("Displays (\(displays.count)):")
        for d in displays {
            let modeDesc = d.currentMode.map {
                "\($0.displayLabel) (\($0.pixelWidth)×\($0.pixelHeight)\($0.isHiDPI ? " HiDPI" : "")) \($0.refreshLabel)"
            } ?? "unknown"
            let inputDesc = d.currentInputSource.map {
                "\($0.name) (0x\(String(format: "%02X", $0.code)))"
            } ?? "none"
            lines.append(
                "- \(d.name) [id=\(d.displayID), vendor=0x\(String(format: "%04X", d.vendorID)), product=0x\(String(format: "%04X", d.productID)), builtin=\(d.isBuiltin), virtual=\(d.isVirtual), mirrored=\(d.isMirrored)]"
            )
            lines.append(
                "  native=\(d.nativeWidth)×\(d.nativeHeight), mode=\(modeDesc), brightness=\(d.brightness)% (\(d.brightnessControlMode.rawValue), dim=\(String(format: "%.2f", d.softwareDimmingFactor)))"
            )
            lines.append(
                "  ddcSupported=\(d.ddcSupported), ddcDisabled=\(d.ddcDisabledByUser), volume=\(d.volume)% (supported=\(d.volumeSupported), muted=\(d.isMuted), forced=\(d.volumeForced), disabled=\(d.volumeDisabled))"
            )
            lines.append(
                "  input=\(inputDesc), hiDPIOverride=\(d.isHiDPIOverrideEnabled), virtualMirror=\(d.isVirtualHiDPIMirrorActive)"
            )
        }

        return lines.joined(separator: "\n")
    }

    public func refreshSpatialTags() {
        let spatialEntries = displays.filter { !$0.isVirtual }.map {
            DisplaySpatialTagging.DisplayBoundsEntry(
                displayID: $0.displayID,
                isBuiltin: $0.isBuiltin,
                bounds: CGDisplayBounds($0.displayID)
            )
        }
        let spatialTags = DisplaySpatialTagging.computeTags(for: spatialEntries)
        for info in displays {
            let tag = spatialTags[info.displayID]
            if info.spatialTag != tag {
                info.spatialTag = tag
            }
        }
    }

    private static func detectNativeResolution(for displayID: CGDirectDisplayID) -> (width: Int, height: Int) {
        let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        if let rawModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode],
           !rawModes.isEmpty {
            let unscaled = rawModes.filter { $0.pixelWidth == $0.width && $0.pixelHeight == $0.height }
            if let maxUnscaled = unscaled.max(by: { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }) {
                return (maxUnscaled.pixelWidth, maxUnscaled.pixelHeight)
            }
            if let maxAny = rawModes.max(by: { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }) {
                return (maxAny.pixelWidth, maxAny.pixelHeight)
            }
        }
        return (CGDisplayPixelsWide(displayID), CGDisplayPixelsHigh(displayID))
    }
}
