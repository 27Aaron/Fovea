import Foundation
import CoreGraphics
import os.log

@MainActor
public final class InputSourceService {
    public static let shared = InputSourceService()

    private var refreshTasks: [String: Task<Void, Never>] = [:]
    private var capabilitiesTasks: [String: Task<Void, Never>] = [:]
    private var verificationTasks: [String: Task<Void, Never>] = [:]
    private var verificationTokens: [String: UUID] = [:]
    private var lastReadRawCodes: [String: UInt16] = [:]
    private var capabilitiesUnansweredAt: [CGDirectDisplayID: Date] = [:]
    private let capabilitiesRetryCooldown: TimeInterval = 600.0
    private let verificationStepDelaysNs: [UInt64] = [
        2_500_000_000,
        3_500_000_000,
        4_000_000_000
    ]

    public var onSwitchVerificationFinished: (
        (DisplayInfo, DDCInputSource, DDCInputSource.SwitchVerificationOutcome, Bool) -> Void
    )?

    private init() {}

    public func isAvailable(for display: DisplayInfo) -> Bool {
        !display.isBuiltin
            && !display.isVirtual
            && !display.isAppleNativeDisplay
            && !display.ddcDisabledByUser
    }

    /// Merges DDC capabilities, EDID brand presets, custom ports, hidden codes, and current active source.
    public func selectableInputs(for display: DisplayInfo) -> [DDCInputSource] {
        let settings = AppSettings.shared
        let uuid = display.displayUUID
        let cachedCodes = settings.cachedInputSources(for: uuid) ?? []
        let customPorts = settings.customInputPorts(for: uuid)
        let hiddenCodes = settings.hiddenInputSourceCodes(for: uuid)
        let currentCode = display.currentInputSource?.code ?? settings.savedDDCInputSource(for: uuid)

        let resolved = DDCInputSource.resolveSelectableInputs(
            vendorID: display.vendorID,
            capabilityCodes: cachedCodes,
            currentCode: currentCode,
            customPorts: customPorts,
            hiddenCodes: hiddenCodes
        )
        return resolved.isEmpty ? DDCInputSource.standardSources : resolved
    }

    /// Recomputes `display.supportedInputSources` after custom port or hidden preset edits.
    public func rebuildSelectableInputs(for display: DisplayInfo) {
        let updated = selectableInputs(for: display)
        let transportCategory = CGHelpers.downstreamTransportCategory(for: display.displayID)
        let hdmiPortIndex = DDCService.shared.cachedEDID(for: display.displayID)
            .flatMap { DDCInputSource.parseEDIDHDMIPortIndex(from: $0) }
        let rawCode = lastReadRawCodes[display.displayUUID] ?? display.currentInputSource?.code
        display.performBatchUpdate { d in
            d.supportedInputSources = updated
            if let rawCode, rawCode != 0 {
                d.currentInputSource = DDCInputSource.resolveCurrentInput(
                    rawCode: rawCode,
                    selectableInputs: updated,
                    vendorID: d.vendorID,
                    transportCategory: transportCategory,
                    hdmiPortIndex: hdmiPortIndex
                )
            }
        }
    }

    /// Reads VCP `0x60` directly (bypasses read cache because hardware OSD switches happen out-of-band).
    public func refreshInputSource(for display: DisplayInfo) async {
        guard isAvailable(for: display) else { return }

        let uuid = display.displayUUID
        let displayID = display.displayID

        display.supportedInputSources = selectableInputs(for: display)

        if let existingTask = refreshTasks[uuid] {
            await existingTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            defer { self?.refreshTasks[uuid] = nil }
            let transportCategory = CGHelpers.downstreamTransportCategory(for: displayID)
            let edid = await DDCService.shared.readEDID(displayID: displayID)
            let hdmiPortIndex = edid.flatMap { DDCInputSource.parseEDIDHDMIPortIndex(from: $0) }
            if let reply = await DDCService.shared.read(
                displayID: displayID,
                command: DDCService.inputSourceVCP,
                bypassCache: true
            ) {
                let code = DDCInputSource.currentCode(fromReply: reply.current)
                self?.lastReadRawCodes[uuid] = code
                AppSettings.shared.setSavedDDCInputSource(code, for: uuid)

                let updatedList = self?.selectableInputs(for: display) ?? display.supportedInputSources
                let source = DDCInputSource.resolveCurrentInput(
                    rawCode: code,
                    selectableInputs: updatedList,
                    vendorID: display.vendorID,
                    transportCategory: transportCategory,
                    hdmiPortIndex: hdmiPortIndex
                )

                display.performBatchUpdate { d in
                    d.ddcSupported = true
                    d.currentInputSource = source
                    if !source.isStatusOnly && !updatedList.contains(where: { $0.code == source.code }) {
                        d.supportedInputSources = updatedList + [source]
                    } else {
                        d.supportedInputSources = updatedList
                    }
                }
                TemotoLog.input.debug(
                    "\(display.name, privacy: .public): current input source \(source.name, privacy: .public) (0x\(String(format: "%02X", code), privacy: .public))"
                )
            } else if display.currentInputSource == nil,
                      let savedCode = AppSettings.shared.savedDDCInputSource(for: uuid) {
                let list = self?.selectableInputs(for: display) ?? display.supportedInputSources
                let fallback = DDCInputSource.resolveCurrentInput(
                    rawCode: savedCode,
                    selectableInputs: list,
                    vendorID: display.vendorID,
                    transportCategory: transportCategory,
                    hdmiPortIndex: hdmiPortIndex
                )
                display.currentInputSource = fallback
            }
        }
        refreshTasks[uuid] = task
        await task.value
    }

    /// Probes the DDC/CI capabilities string once per UUID to discover monitor-specific VCP `0x60` codes.
    public func refreshSupportedInputsFromCapabilities(for display: DisplayInfo) async {
        guard isAvailable(for: display) else { return }
        let uuid = display.displayUUID
        let displayID = display.displayID

        if let cached = AppSettings.shared.cachedInputSources(for: uuid), !cached.isEmpty {
            display.supportedInputSources = selectableInputs(for: display)
            return
        }
        if let lastMiss = capabilitiesUnansweredAt[displayID],
           Date().timeIntervalSince(lastMiss) < capabilitiesRetryCooldown {
            return
        }
        if let existingTask = capabilitiesTasks[uuid] {
            await existingTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            defer { self?.capabilitiesTasks[uuid] = nil }
            guard let caps = await DDCService.shared.readCapabilities(displayID: displayID) else {
                self?.capabilitiesUnansweredAt[displayID] = Date()
                return
            }
            guard let parsed = DDCInputSource.parseCapabilities(caps), !parsed.isEmpty else {
                self?.capabilitiesUnansweredAt[displayID] = Date()
                return
            }

            let codes = parsed.map(\.code)
            AppSettings.shared.setCachedInputSources(codes, for: uuid)
            self?.rebuildSelectableInputs(for: display)
            TemotoLog.input.notice(
                "\(display.name, privacy: .public): discovered \(display.supportedInputSources.count, privacy: .public) inputs from capabilities"
            )
        }
        capabilitiesTasks[uuid] = task
        await task.value
    }

    @discardableResult
    public func setInputSource(
        _ source: DDCInputSource,
        for display: DisplayInfo,
        initiatedByDisplayUUID: String? = nil
    ) async -> Bool {
        guard isAvailable(for: display) else { return false }
        let displayID = display.displayID
        let uuid = display.displayUUID
        let isInitiatingDisplay = (initiatedByDisplayUUID == nil) || (initiatedByDisplayUUID == uuid)

        verificationTasks[uuid]?.cancel()
        verificationTasks[uuid] = nil
        verificationTokens[uuid] = nil

        let previousRawCode = lastReadRawCodes[uuid] ?? display.currentInputSource?.code

        let ok = await DDCService.shared.write(
            displayID: displayID,
            command: DDCService.inputSourceVCP,
            value: source.code
        )
        if ok {
            TemotoLog.input.notice(
                "\(display.name, privacy: .public): sent input switch \(source.name, privacy: .public) (0x\(String(format: "%02X", source.code), privacy: .public))"
            )
            scheduleSwitchVerification(
                for: display,
                requested: source,
                previousRawCode: previousRawCode,
                isInitiatingDisplay: isInitiatingDisplay
            )
        } else {
            TemotoLog.input.error(
                "\(display.name, privacy: .public): failed to switch input to \(source.name, privacy: .public)"
            )
        }
        return ok
    }

    private func scheduleSwitchVerification(
        for display: DisplayInfo,
        requested: DDCInputSource,
        previousRawCode: UInt16?,
        isInitiatingDisplay: Bool
    ) {
        let uuid = display.displayUUID
        let displayID = display.displayID
        let delays = verificationStepDelaysNs
        let token = UUID()

        verificationTasks[uuid]?.cancel()
        verificationTokens[uuid] = token
        verificationTasks[uuid] = Task { @MainActor [weak self] in
            defer {
                if self?.verificationTokens[uuid] == token {
                    self?.verificationTasks[uuid] = nil
                    self?.verificationTokens[uuid] = nil
                }
            }

            for delayNs in delays {
                do {
                    try await Task.sleep(nanoseconds: delayNs)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }

                // If the display dropped off macOS, the monitor genuinely switched away to another input.
                if !CGHelpers.isOnline(displayID) {
                    AppSettings.shared.setSavedDDCInputSource(requested.code, for: uuid)
                    self.lastReadRawCodes[uuid] = requested.code
                    display.currentInputSource = requested
                    self.onSwitchVerificationFinished?(display, requested, .confirmed(requested), isInitiatingDisplay)
                    return
                }

                let reply = await DDCService.shared.read(
                    displayID: displayID,
                    command: DDCService.inputSourceVCP,
                    bypassCache: true
                )
                guard !Task.isCancelled else { return }

                let observedCode = reply.map { DDCInputSource.currentCode(fromReply: $0.current) }
                let transportCategory = CGHelpers.downstreamTransportCategory(for: displayID)
                let edid = await DDCService.shared.readEDID(displayID: displayID)
                let hdmiPortIndex = edid.flatMap { DDCInputSource.parseEDIDHDMIPortIndex(from: $0) }
                let selectable = self.selectableInputs(for: display)
                let outcome = DDCInputSource.evaluateSwitchVerification(
                    requested: requested,
                    previousRawCode: previousRawCode,
                    observedRawCode: observedCode,
                    selectableInputs: selectable,
                    vendorID: display.vendorID,
                    transportCategory: transportCategory,
                    hdmiPortIndex: hdmiPortIndex
                )

                switch outcome {
                case .pending:
                    continue
                case .confirmed(let actual):
                    if let observedCode {
                        self.lastReadRawCodes[uuid] = observedCode
                        AppSettings.shared.setSavedDDCInputSource(observedCode, for: uuid)
                    } else {
                        AppSettings.shared.setSavedDDCInputSource(actual.code, for: uuid)
                    }
                    display.performBatchUpdate { d in
                        d.currentInputSource = actual
                        d.supportedInputSources = selectable
                    }
                    TemotoLog.input.notice(
                        "\(display.name, privacy: .public): confirmed input switch -> \(actual.name, privacy: .public)"
                    )
                    self.onSwitchVerificationFinished?(display, requested, .confirmed(actual), isInitiatingDisplay)
                    return
                case .reverted(let actual, let reason):
                    if let observedCode {
                        self.lastReadRawCodes[uuid] = observedCode
                        AppSettings.shared.setSavedDDCInputSource(observedCode, for: uuid)
                    }
                    display.performBatchUpdate { d in
                        d.currentInputSource = actual
                        d.supportedInputSources = selectable
                    }
                    TemotoLog.input.notice(
                        "\(display.name, privacy: .public): input switch reverted/unchanged -> \(actual.name, privacy: .public)"
                    )
                    self.onSwitchVerificationFinished?(display, requested, .reverted(actual: actual, reason: reason), isInitiatingDisplay)
                    return
                }
            }
        }
    }

    @discardableResult
    public func setInputSource(code: UInt16, for display: DisplayInfo) async -> Bool {
        let list = selectableInputs(for: display)
        let source = list.first(where: { $0.code == code })
            ?? DDCInputSource.from(code: code, vendorID: display.vendorID)
        return await setInputSource(source, for: display)
    }

    /// Switches one display or all eligible external displays simultaneously when multi-display sync is enabled.
    public func setInputSourceSynchronized(
        _ source: DDCInputSource,
        initiatedOn display: DisplayInfo,
        among displays: [DisplayInfo]
    ) async -> (succeeded: [DisplayInfo], failed: [DisplayInfo]) {
        let candidates = displays.map {
            InputHotkeyRouting.DisplayCandidate(
                displayID: $0.displayID,
                uuid: $0.displayUUID,
                isInputEligible: isAvailable(for: $0)
            )
        }
        let targetIDs = InputHotkeyRouting.resolvePanelTargets(
            syncEnabled: AppSettings.shared.syncInputSwitchAcrossDisplays,
            candidates: candidates,
            initiatedDisplayID: display.displayID
        )
        let targetDisplays = targetIDs.compactMap { id in displays.first(where: { $0.displayID == id }) }
        guard !targetDisplays.isEmpty else {
            return ([], [display])
        }

        var succeeded: [DisplayInfo] = []
        var failed: [DisplayInfo] = []
        for target in targetDisplays {
            let resolvedSource: DDCInputSource
            if target.displayID == display.displayID {
                resolvedSource = source
            } else if source.category == .usbC {
                let targetInputs = selectableInputs(for: target)
                resolvedSource = targetInputs.first(where: { $0.category == .usbC })
                    ?? DDCInputSource.from(
                        code: DDCVendorPreset.preferredUSBCCode(for: target.vendorID),
                        vendorID: target.vendorID
                    )
            } else {
                let targetInputs = selectableInputs(for: target)
                resolvedSource = targetInputs.first(where: { $0.code == source.code })
                    ?? DDCInputSource.from(code: source.code, vendorID: target.vendorID)
            }

            if await setInputSource(
                resolvedSource,
                for: target,
                initiatedByDisplayUUID: display.displayUUID
            ) {
                succeeded.append(target)
            } else {
                failed.append(target)
            }
        }
        return (succeeded, failed)
    }

    /// Executes a Carbon global input-switch hotkey and displays OSD feedback on the target screen.
    public func triggerInputHotkey(
        _ action: InputHotkeyAction,
        displays: [DisplayInfo],
        cursorDisplayID: CGDirectDisplayID?
    ) async {
        let candidates = displays.map {
            InputHotkeyRouting.DisplayCandidate(
                displayID: $0.displayID,
                uuid: $0.displayUUID,
                isInputEligible: isAvailable(for: $0)
            )
        }
        let targetIDs = InputHotkeyRouting.resolveHotkeyTargets(
            target: AppSettings.shared.inputHotkeyTarget,
            candidates: candidates,
            cursorDisplayID: cursorDisplayID
        )
        let targets = targetIDs.compactMap { id in displays.first(where: { $0.displayID == id }) }
        guard let primary = targets.first else {
            return
        }

        var successCount = 0
        var lastLabel = action.compactName
        for target in targets {
            let inputs = selectableInputs(for: target)
            let code = action.resolvedCode(forVendorID: target.vendorID, availableSources: inputs)
            let source = inputs.first(where: { $0.code == code })
                ?? DDCInputSource.from(code: code, vendorID: target.vendorID)
            lastLabel = source.name
            if await setInputSource(source, for: target) {
                successCount += 1
            }
        }

        let title: String
        if targets.count > 1 {
            title = "同步切换 \(targets.count) 台屏幕"
        } else if let tag = primary.spatialTag {
            title = "\(primary.name)（\(tag)）"
        } else {
            title = primary.name
        }
        let subtitle = successCount > 0 ? lastLabel : "\(lastLabel) 切换失败"
        DisplayNotifications.postOSD(
            OSDEvent(
                kind: .inputSource,
                displayID: primary.displayID,
                displayName: title,
                value: successCount > 0 ? 1.0 : 0.0,
                isMuted: successCount == 0,
                subtitle: subtitle
            )
        )
    }

    public func invalidate(for displayID: CGDirectDisplayID) {
        capabilitiesUnansweredAt.removeValue(forKey: displayID)
    }
}
