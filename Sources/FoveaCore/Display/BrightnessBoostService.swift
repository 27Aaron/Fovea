import AppKit
import CoreGraphics
import os.log

/// Coordinates Extra Brightness (EDR boost above 100%) for built-in XDR panels and external HDR displays.
@MainActor
public final class BrightnessBoostService {
    public static let shared = BrightnessBoostService()

    private var maxAnimators: [CGDirectDisplayID: BrightnessAnimator] = [:]
    private var collapsingDisplays: Set<CGDirectDisplayID> = []
    private var headroomPollTask: Task<Void, Never>?
    private var reapplyAfterReconfigTask: Task<Void, Never>?
    private var headroomLossSince: [CGDirectDisplayID: Date] = [:]
    private var fastPollUntil: Date?
    private var activeBoostDisplays: Set<CGDirectDisplayID> = []
    private var toggleRequests: [CGDirectDisplayID: (id: UUID, enabled: Bool)] = [:]
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?

    private init() {
        DisplayHDRService.shared.onBeforeDisableHDR = { [weak self] display in
            await self?.prepareForHDRDisable(for: display)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenParametersChanged()
            }
        }
    }

    deinit {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func isEnabled(for display: DisplayInfo) -> Bool {
        AppSettings.shared.isExtraBrightnessEnabled(for: display.displayUUID)
    }

    public func isEligible(_ display: DisplayInfo) -> Bool {
        guard !display.isVirtual, CGHelpers.isOnline(display.displayID) else {
            return false
        }
        if potentialHeadroom(for: display.displayID) > BrightnessBoostMath.hdrReadyThreshold {
            return true
        }
        if !display.isBuiltin && DisplayHDRService.shared.isEligibleForHDRToggle(display) {
            return true
        }
        return false
    }

    public func maximumBrightness(for display: DisplayInfo) -> Int {
        guard isEnabled(for: display), isEligible(display) else { return 100 }
        return BrightnessBoostMath.sliderMax(potentialHeadroom: potentialHeadroom(for: display.displayID))
    }

    public func refreshEligibility(for display: DisplayInfo) {
        let eligible = isEligible(display)
        let enabled = eligible && isEnabled(for: display)
        let targetMax = enabled
            ? max(100, BrightnessBoostMath.sliderMax(potentialHeadroom: potentialHeadroom(for: display.displayID)))
            : 100

        display.performBatchUpdate { d in
            d.extraBrightnessEligible = eligible
            d.isExtraBrightnessEnabled = enabled
            if !collapsingDisplays.contains(d.displayID) {
                d.maxBrightness = targetMax
            }
        }
        if enabled && targetMax > 100 {
            syncOverlay(for: display)
            startHeadroomPollIfNeeded()
        }
    }

    @discardableResult
    public func setEnabled(
        _ enabled: Bool,
        for display: DisplayInfo,
        revertOwnHDR: Bool = true
    ) async -> Bool {
        let displayID = display.displayID
        let uuid = display.displayUUID
        let requestID = UUID()
        toggleRequests[displayID] = (requestID, enabled)

        if enabled {
            BrightnessService.shared.cancelAnimation(for: displayID)
            maxAnimators[displayID]?.cancel()
            collapsingDisplays.remove(displayID)

            var switchedHDRThisAttempt = false
            if !display.isBuiltin,
               potentialHeadroom(for: displayID) <= BrightnessBoostMath.hdrReadyThreshold {
                guard DisplayHDRService.shared.isEligibleForHDRToggle(display) else {
                    return false
                }
                guard await DisplayHDRService.shared.setHDREnabled(true, for: display) else {
                    return false
                }
                switchedHDRThisAttempt = true
                // Allow WindowServer time to establish HDR link and report headroom.
                try? await Task.sleep(nanoseconds: 2_000_000_000)

                if let latest = toggleRequests[displayID], latest.id != requestID {
                    if !latest.enabled {
                        _ = await DisplayHDRService.shared.setHDREnabled(false, for: display)
                    }
                    return latest.enabled
                }
            }

            let potential = potentialHeadroom(for: displayID)
            let newMax = BrightnessBoostMath.sliderMax(potentialHeadroom: potential)
            guard newMax > 100 else {
                if switchedHDRThisAttempt {
                    _ = await DisplayHDRService.shared.setHDREnabled(false, for: display)
                }
                return false
            }

            AppSettings.shared.setExtraBrightnessEnabled(true, for: uuid)
            if switchedHDRThisAttempt {
                AppSettings.shared.setDidBoostEnableHDR(true, for: uuid)
            }
            display.performBatchUpdate { d in
                d.extraBrightnessEligible = true
                d.isExtraBrightnessEnabled = true
            }
            animateMaxBrightness(to: newMax, for: display)
            syncOverlay(for: display)
            startHeadroomPollIfNeeded()
            FoveaLog.brightness.notice(
                "display \(displayID, privacy: .public): Extra Brightness enabled (max=\(newMax, privacy: .public)%)"
            )
            return true
        } else {
            let switchedHDR = AppSettings.shared.didBoostEnableHDR(for: uuid)
            AppSettings.shared.setDidBoostEnableHDR(false, for: uuid)
            AppSettings.shared.setExtraBrightnessEnabled(false, for: uuid)
            display.isExtraBrightnessEnabled = false
            collapseAndDisable(for: display)
            if revertOwnHDR && switchedHDR && !display.isBuiltin && display.isHDREnabled {
                await waitForCollapseToFinish(for: displayID)
                _ = await DisplayHDRService.shared.setHDREnabled(false, for: display)
            }
            FoveaLog.brightness.notice("display \(displayID, privacy: .public): Extra Brightness disabled")
            return true
        }
    }

    public func syncOverlay(for display: DisplayInfo) {
        let displayID = display.displayID
        guard !collapsingDisplays.contains(displayID) else { return }

        guard display.maxBrightness > 100 else {
            if !display.isBuiltin {
                GammaService.shared.setBoostFactor(1.0, for: displayID)
            }
            activeBoostDisplays.remove(displayID)
            return
        }

        if display.isBuiltin {
            let factor = BrightnessBoostMath.overlayFactor(
                brightness: Double(display.brightness),
                sliderMax: Double(display.maxBrightness),
                currentEDR: currentHeadroom(for: displayID),
                potentialHeadroom: potentialHeadroom(for: displayID)
            )
            EDROverlayManager.shared.setFactor(factor, for: displayID)
            if factor > 1.001 {
                if activeBoostDisplays.insert(displayID).inserted {
                    fastPollUntil = Date().addingTimeInterval(3.0)
                }
            } else {
                activeBoostDisplays.remove(displayID)
            }
        } else {
            let factor = BrightnessBoostMath.externalBoostFactor(
                brightness: Double(display.brightness),
                sliderMax: Double(display.maxBrightness)
            )
            GammaService.shared.setBoostFactor(factor, for: displayID)
            if factor > 1.001 {
                activeBoostDisplays.insert(displayID)
            } else {
                activeBoostDisplays.remove(displayID)
            }
        }
        startHeadroomPollIfNeeded()
    }

    public func reapplyAll(for displays: [DisplayInfo]) {
        var anyEnabled = false
        for display in displays {
            refreshEligibility(for: display)
            if isEnabled(for: display) {
                anyEnabled = true
            }
        }
        if anyEnabled {
            startHeadroomPollIfNeeded()
        }
        EDROverlayManager.shared.rerenderAll()
    }

    public func invalidate(for displayID: CGDirectDisplayID) {
        maxAnimators[displayID]?.cancel()
        maxAnimators.removeValue(forKey: displayID)
        headroomLossSince.removeValue(forKey: displayID)
        toggleRequests.removeValue(forKey: displayID)
        collapsingDisplays.remove(displayID)
        activeBoostDisplays.remove(displayID)
        EDROverlayManager.shared.removeOverlay(for: displayID)
    }

    public func prepareForTermination() {
        headroomPollTask?.cancel()
        headroomPollTask = nil
        reapplyAfterReconfigTask?.cancel()
        reapplyAfterReconfigTask = nil
        for animator in maxAnimators.values {
            animator.cancel()
        }
        maxAnimators.removeAll()
        EDROverlayManager.shared.removeAll()
    }

    private func prepareForHDRDisable(for display: DisplayInfo) async {
        guard isEnabled(for: display) else { return }
        _ = await setEnabled(false, for: display, revertOwnHDR: false)
        await waitForCollapseToFinish(for: display.displayID)
        try? await Task.sleep(nanoseconds: 180_000_000)
    }

    private func waitForCollapseToFinish(for displayID: CGDirectDisplayID) async {
        var waited = 0
        while collapsingDisplays.contains(displayID), waited < 40 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
        }
    }

    private func animateMaxBrightness(to target: Int, for display: DisplayInfo) {
        let displayID = display.displayID
        let animator = maxAnimators[displayID] ?? BrightnessAnimator()
        maxAnimators[displayID] = animator
        animator.animate(
            from: Double(display.maxBrightness),
            to: Double(target),
            steps: max(8, Int(0.2 / 0.012)),
            duration: 0.2
        ) { [weak display] value, isLast in
            display?.maxBrightness = isLast ? target : Int(value.rounded())
        }
    }

    private func collapseAndDisable(for display: DisplayInfo) {
        let displayID = display.displayID
        let v0 = Double(display.brightness)
        let max0 = Double(display.maxBrightness)

        guard v0 > 100.0 || max0 > 100.0 else {
            finishDisable(for: display)
            return
        }

        collapsingDisplays.insert(displayID)
        let animator = maxAnimators[displayID] ?? BrightnessAnimator()
        maxAnimators[displayID] = animator
        animator.animate(
            from: 1.0,
            to: 0.0,
            steps: max(10, Int(0.35 / 0.012)),
            duration: 0.35
        ) { [weak self, weak display] p, isLast in
            guard let self else { return }
            guard let display else {
                self.collapsingDisplays.remove(displayID)
                self.maxAnimators[displayID]?.cancel()
                return
            }

            let vEnd = min(v0, 100.0)
            let nextBrightness = vEnd + p * (v0 - vEnd)
            let nextMax = 100.0 + p * (max0 - 100.0)
            display.performBatchUpdate { d in
                d.maxBrightness = isLast ? 100 : max(100, Int(nextMax.rounded()))
                d.brightness = isLast ? Int(vEnd.rounded()) : Int(nextBrightness.rounded())
            }

            if display.isBuiltin {
                let factor = BrightnessBoostMath.overlayFactor(
                    brightness: nextBrightness,
                    sliderMax: max0,
                    currentEDR: self.currentHeadroom(for: displayID),
                    potentialHeadroom: self.potentialHeadroom(for: displayID)
                )
                EDROverlayManager.shared.setFactor(factor, for: displayID)
            } else {
                let factor = BrightnessBoostMath.externalBoostFactor(
                    brightness: nextBrightness,
                    sliderMax: max0
                )
                GammaService.shared.setBoostFactor(factor, for: displayID)
            }

            if isLast {
                self.collapsingDisplays.remove(displayID)
                self.finishDisable(for: display)
            }
        }
    }

    private func finishDisable(for display: DisplayInfo) {
        let displayID = display.displayID
        activeBoostDisplays.remove(displayID)
        if !display.isBuiltin {
            GammaService.shared.setBoostFactor(1.0, for: displayID)
            return
        }
        // Delay EDR surface removal until static to prevent mode-exit flashes.
        Task { @MainActor [weak self, weak display] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self else { return }
            if let display, self.isEnabled(for: display) { return }
            EDROverlayManager.shared.removeOverlay(for: displayID)
        }
    }

    private func startHeadroomPollIfNeeded() {
        guard headroomPollTask == nil else { return }
        headroomPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let fast = self?.fastPollUntil.map { Date() < $0 } ?? false
                try? await Task.sleep(nanoseconds: fast ? 16_000_000 : 500_000_000)
                guard let self else { return }

                var anyBoosted = false
                for display in DisplayManager.shared.displays
                where display.maxBrightness > 100 || self.isEnabled(for: display) {
                    anyBoosted = true
                    self.syncOverlay(for: display)
                    guard !display.isBuiltin else { continue }

                    if self.isEnabled(for: display),
                       self.potentialHeadroom(for: display.displayID) <= BrightnessBoostMath.hdrReadyThreshold {
                        let since = self.headroomLossSince[display.displayID] ?? Date()
                        self.headroomLossSince[display.displayID] = since
                        if Date().timeIntervalSince(since) >= 1.5 {
                            self.headroomLossSince.removeValue(forKey: display.displayID)
                            await self.setEnabled(false, for: display)
                        }
                    } else {
                        self.headroomLossSince.removeValue(forKey: display.displayID)
                    }
                }

                if !anyBoosted {
                    self.headroomPollTask = nil
                    return
                }
            }
        }
    }

    private func handleScreenParametersChanged() {
        reapplyAfterReconfigTask?.cancel()
        reapplyAfterReconfigTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.reapplyAll(for: DisplayManager.shared.displays)
        }
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value == displayID
        }
    }

    private func potentialHeadroom(for displayID: CGDirectDisplayID) -> Double {
        guard let targetScreen = screen(for: displayID) else { return 1.0 }
        return Double(targetScreen.maximumPotentialExtendedDynamicRangeColorComponentValue)
    }

    private func currentHeadroom(for displayID: CGDirectDisplayID) -> Double {
        guard let targetScreen = screen(for: displayID) else { return 1.0 }
        return Double(targetScreen.maximumExtendedDynamicRangeColorComponentValue)
    }
}
