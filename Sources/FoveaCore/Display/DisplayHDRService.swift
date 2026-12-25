import Foundation
import AppKit
import CoreGraphics
import os.log

public enum BrightnessRoutePolicy {
    public enum ResolvedRoute: Equatable, Sendable {
        case native
        case hdrNative
        case hdrSoftware
        case ddc
        case software
    }

    /// Resolves which backend owns brightness for a display, prioritizing native panels and HDR routing.
    public static func resolve(
        isBuiltin: Bool,
        isAppleNativeDisplay: Bool,
        isVirtual: Bool,
        ddcDisabledByUser: Bool,
        brightnessSoftwareForced: Bool,
        isHDRActive: Bool,
        canUseNativeBrightness: Bool,
        ddcAvailable: Bool?
    ) -> ResolvedRoute {
        if isBuiltin || isAppleNativeDisplay {
            return .native
        }
        if isVirtual {
            return .software
        }
        if isHDRActive {
            return canUseNativeBrightness ? .hdrNative : .hdrSoftware
        }
        if ddcDisabledByUser || brightnessSoftwareForced || ddcAvailable == false {
            return .software
        }
        return .ddc
    }
}

/// Manages per-display HDR toggle state and coordinates HDR brightness routing with DisplayColorModeService.
@MainActor
public final class DisplayHDRService {
    public static let shared = DisplayHDRService()

    /// Optional pre-disable hook (used by EDR boost to collapse before leaving HDR).
    public var onBeforeDisableHDR: (@MainActor (DisplayInfo) async -> Void)?

    /// Optional callback invoked after HDR routing sync completes.
    public var onHDRStateDidSync: (@MainActor (DisplayInfo, Bool) -> Void)?

    private var hdrSupportCache: [CGDirectDisplayID: Bool] = [:]
    private var lastHDRState: [CGDirectDisplayID: Bool] = [:]
    private var requestTokens: [CGDirectDisplayID: UUID] = [:]
    private var screenParamsObserver: NSObjectProtocol?
    private var resyncTask: Task<Void, Never>?

    private init() {
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenParametersChanged()
            }
        }
    }

    public func isEligibleForHDRToggle(_ display: DisplayInfo) -> Bool {
        let id = display.displayID
        guard !display.isBuiltin,
              !display.isVirtual,
              CGHelpers.isOnline(id) else {
            return false
        }
        return supportsHDRModes(id)
    }

    public func supportsHDRModes(_ displayID: CGDirectDisplayID) -> Bool {
        if let cached = hdrSupportCache[displayID] {
            return cached
        }
        let supported = MonitorPanelBridge.supportsHDRModes(for: displayID)
        hdrSupportCache[displayID] = supported
        return supported
    }

    public func isHDREnabled(for display: DisplayInfo) -> Bool {
        guard isEligibleForHDRToggle(display) else { return false }
        return MonitorPanelBridge.isHDREnabled(for: display.displayID)
    }

    public func refreshHDRState(for display: DisplayInfo) {
        if display.isBuiltin || display.isVirtual {
            display.performBatchUpdate { d in
                d.hdrSupported = false
                d.isHDREnabled = false
            }
            return
        }

        let supported = isEligibleForHDRToggle(display)
        let active = supported ? MonitorPanelBridge.isHDREnabled(for: display.displayID) : false

        display.performBatchUpdate { d in
            d.hdrSupported = supported
            d.isHDREnabled = active
        }

        BrightnessService.shared.setHDRBrightnessRouting(active, for: display)

        if let previous = lastHDRState.updateValue(active, forKey: display.displayID),
           previous != active {
            FoveaLog.display.notice(
                "display \(display.displayID, privacy: .public): HDR state changed \(previous, privacy: .public) -> \(active, privacy: .public)"
            )
            DisplayColorModeService.shared.reapplyProtectedModes(for: [display], afterDelay: 0.4)
        }

        onHDRStateDidSync?(display, active)
    }

    public func syncAllHDRRouting(for displays: [DisplayInfo]) {
        for display in displays {
            refreshHDRState(for: display)
        }
    }

    @discardableResult
    public func setHDREnabled(_ enabled: Bool, for display: DisplayInfo) async -> Bool {
        let displayID = display.displayID
        let expectedUUID = display.displayUUID
        guard isEligibleForHDRToggle(display) else { return false }

        let token = UUID()
        requestTokens[displayID] = token

        if !enabled {
            await onBeforeDisableHDR?(display)
        }

        guard requestTokens[displayID] == token,
              CGHelpers.isOnline(displayID),
              CGHelpers.stableUUID(for: displayID) == expectedUUID else {
            return false
        }

        guard MonitorPanelBridge.setHDREnabled(enabled, for: displayID) else {
            return false
        }

        FoveaLog.display.notice(
            "display \(displayID, privacy: .public): requested HDR \(enabled ? "on" : "off", privacy: .public)"
        )

        display.isHDREnabled = enabled
        lastHDRState[displayID] = enabled
        BrightnessService.shared.setHDRBrightnessRouting(enabled, for: display)
        DisplayColorModeService.shared.reapplyProtectedModes(for: [display], afterDelay: 0.6)
        onHDRStateDidSync?(display, enabled)
        return true
    }

    public func invalidate(for displayID: CGDirectDisplayID) {
        hdrSupportCache.removeValue(forKey: displayID)
        lastHDRState.removeValue(forKey: displayID)
        requestTokens.removeValue(forKey: displayID)
    }

    private func handleScreenParametersChanged() {
        hdrSupportCache.removeAll()
        resyncTask?.cancel()
        resyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, let self else { return }
            self.syncAllHDRRouting(for: DisplayManager.shared.displays)
        }
    }
}
