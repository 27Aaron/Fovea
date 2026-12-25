import Foundation
import CoreGraphics
import os.log

public struct PresetApplyResult: Equatable, Sendable {
    public let appliedDisplayCount: Int
    public let warnings: [String]

    public init(appliedDisplayCount: Int, warnings: [String]) {
        self.appliedDisplayCount = appliedDisplayCount
        self.warnings = warnings
    }
}

/// Captures, persists, and restores multi-display presets across resolution, brightness, HDR, color, rotation, arrangement, and Night Shift.
@MainActor
public final class PresetService {
    public static let shared = PresetService()

    public private(set) var presets: [DisplayPreset] = []
    public private(set) var activePresetID: UUID?

    private let fileURL: URL

    public init(fileURL: URL = DisplayPresetStore.defaultFileURL) {
        self.fileURL = fileURL
        self.presets = DisplayPresetStore.load(from: fileURL)
    }

    public func noteManualChange() {
        guard activePresetID != nil else { return }
        activePresetID = nil
        postChanged()
    }

    public func captureCurrentEntries(
        from displays: [DisplayInfo],
        capture: Set<PresetCaptureAttribute>
    ) -> [DisplayPresetEntry] {
        displays.filter { !$0.isVirtual }.map { display in
            let bounds = CGDisplayBounds(display.displayID)
            let mode = display.currentMode
            let profileURL = capture.contains(.colorProfile)
                ? (display.currentColorProfileURL ?? ColorProfileService.shared.currentProfileURL(for: display.displayID))
                : nil
            let refPresetIdx = capture.contains(.colorProfile)
                ? (display.activeReferencePresetIndex ?? MonitorPanelBridge.activeReferencePresetIndex(for: display.displayID))
                : nil
            return DisplayPresetEntry(
                displayUUID: display.displayUUID,
                displayName: display.name,
                width: capture.contains(.resolution) ? mode?.width : nil,
                height: capture.contains(.resolution) ? mode?.height : nil,
                refreshRate: capture.contains(.resolution) ? mode?.refreshRate : nil,
                isHiDPI: capture.contains(.resolution) ? mode?.isHiDPI : nil,
                brightness: capture.contains(.brightness) ? display.brightness : nil,
                softwareDimmingFactor: capture.contains(.brightness) ? display.softwareDimmingFactor : nil,
                originX: capture.contains(.arrangement) ? Int(bounds.origin.x.rounded()) : nil,
                originY: capture.contains(.arrangement) ? Int(bounds.origin.y.rounded()) : nil,
                hdrEnabled: capture.contains(.hdr) && display.hdrSupported ? display.isHDREnabled : nil,
                colorProfilePath: profileURL?.path,
                referencePresetIndex: refPresetIdx,
                rotation: capture.contains(.rotation) ? display.rotation : nil
            )
        }
    }

    @discardableResult
    public func saveNewPreset(
        name: String,
        iconName: String = "display.2",
        capture: Set<PresetCaptureAttribute> = PresetCaptureAttribute.defaultAll,
        from displays: [DisplayInfo]
    ) -> DisplayPreset {
        let entries = captureCurrentEntries(from: displays, capture: capture)
        let nightShift: Bool? = capture.contains(.nightShift) && CoreBrightnessService.shared.nightShiftAvailable
            ? CoreBrightnessService.shared.nightShiftEnabled
            : nil
        let preset = DisplayPreset(
            name: name,
            iconName: iconName,
            capture: capture,
            entries: entries,
            nightShiftEnabled: nightShift
        )
        presets.append(preset)
        activePresetID = preset.id
        DisplayPresetStore.save(presets, to: fileURL)
        postChanged()
        return preset
    }

    @discardableResult
    public func updatePresetToCurrent(id: UUID, from displays: [DisplayInfo]) -> Bool {
        guard let idx = presets.firstIndex(where: { $0.id == id }) else { return false }
        var preset = presets[idx]
        let currentEntries = captureCurrentEntries(from: displays, capture: preset.capture)
        preset.entries = preset.updatedEntries(with: currentEntries)
        if preset.capture.contains(.nightShift) && CoreBrightnessService.shared.nightShiftAvailable {
            preset.nightShiftEnabled = CoreBrightnessService.shared.nightShiftEnabled
        }
        presets[idx] = preset
        DisplayPresetStore.save(presets, to: fileURL)
        postChanged()
        return true
    }

    public func deletePreset(id: UUID) {
        presets.removeAll { $0.id == id }
        if activePresetID == id {
            activePresetID = nil
        }
        DisplayPresetStore.save(presets, to: fileURL)
        postChanged()
    }

    @discardableResult
    public func applyPreset(
        _ preset: DisplayPreset,
        to displays: [DisplayInfo]
    ) async -> PresetApplyResult {
        var appliedCount = 0
        var warnings: [String] = []
        var originTargets: [ArrangementMath.TargetOrigin] = []

        for entry in preset.entries {
            guard let display = displays.first(where: { $0.displayUUID == entry.displayUUID }) else {
                continue
            }
            appliedCount += 1

            // 1. Rotation
            if preset.capture.contains(.rotation),
               let targetRotation = entry.rotation,
               targetRotation != display.rotation,
               ResolutionService.shared.canRotate(display) {
                let ok = await ResolutionService.shared.setRotation(targetRotation, for: display)
                if !ok {
                    warnings.append("\(display.name)：旋转方向未生效")
                }
            }

            // 2. Resolution
            if preset.capture.contains(.resolution),
               let targetW = entry.width,
               let targetH = entry.height {
                let targetHiDPI = entry.isHiDPI ?? true
                let targetRate = entry.refreshRate ?? 60.0
                if let matched = matchMode(
                    width: targetW,
                    height: targetH,
                    isHiDPI: targetHiDPI,
                    refreshRate: targetRate,
                    in: display.availableModes
                ) {
                    if display.currentMode?.id != matched.id {
                        let ok = await ResolutionService.shared.applyMode(matched, to: display)
                        if !ok {
                            warnings.append("\(display.name)：分辨率 \(targetW)×\(targetH) 切换失败")
                        }
                    }
                }
            }

            // 3. Color profile / reference preset (before brightness since reference presets can lock brightness).
            if preset.capture.contains(.colorProfile) {
                if let refIndex = entry.referencePresetIndex {
                    _ = MonitorPanelBridge.setActiveReferencePreset(index: refIndex, for: display.displayID)
                    display.activeReferencePresetIndex = refIndex
                } else if let path = entry.colorProfilePath {
                    let url = URL(fileURLWithPath: path)
                    if let profile = ColorProfileService.makeProfile(from: url), profile.isDisplayProfile {
                        _ = ColorProfileService.shared.setProfile(profile, for: display.displayID)
                        display.currentColorProfileURL = url
                    }
                }
            }

            // 4. HDR toggle
            if preset.capture.contains(.hdr),
               let targetHDR = entry.hdrEnabled,
               DisplayHDRService.shared.isEligibleForHDRToggle(display),
               targetHDR != display.isHDREnabled {
                let ok = await DisplayHDRService.shared.setHDREnabled(targetHDR, for: display)
                if !ok {
                    warnings.append("\(display.name)：HDR 状态切换失败")
                }
            }

            // 5. Brightness & software dimming
            if preset.capture.contains(.brightness), let targetBrightness = entry.brightness {
                if let dimFactor = entry.softwareDimmingFactor,
                   dimFactor < 0.995,
                   display.brightnessControlMode != .software,
                   AppSettings.shared.allowSubZeroDimming {
                    BrightnessService.shared.setBrightness(0, for: display)
                    BrightnessService.shared.setSoftwareDimming(dimFactor, for: display)
                } else {
                    if display.brightnessControlMode != .software && display.softwareDimmingFactor < 0.999 {
                        BrightnessService.shared.setSoftwareDimming(1.0, for: display)
                    }
                    BrightnessService.shared.setBrightnessSmooth(
                        Double(targetBrightness),
                        for: display,
                        duration: 0.25
                    )
                }
            }

            // Collect arrangement origins for one atomic transaction.
            if preset.capture.contains(.arrangement),
               let ox = entry.originX,
               let oy = entry.originY {
                originTargets.append(ArrangementMath.TargetOrigin(displayID: display.displayID, x: ox, y: oy))
            }
        }

        // 6. Arrangement (apply only when at least 2 active displays matched).
        if originTargets.count >= 2 {
            let ok = await ArrangementService.shared.applyOrigins(originTargets)
            if !ok {
                warnings.append("多屏排布坐标恢复未生效")
            }
        }

        // 7. System Night Shift
        if preset.capture.contains(.nightShift),
           let nightShift = preset.nightShiftEnabled,
           CoreBrightnessService.shared.nightShiftAvailable {
            CoreBrightnessService.shared.setNightShift(nightShift)
        }

        activePresetID = preset.id
        postChanged()
        FoveaLog.display.notice(
            "Applied preset '\(preset.name, privacy: .public)' to \(appliedCount, privacy: .public) display(s)"
        )
        return PresetApplyResult(appliedDisplayCount: appliedCount, warnings: warnings)
    }

    private func matchMode(
        width: Int,
        height: Int,
        isHiDPI: Bool,
        refreshRate: Double,
        in modes: [DisplayMode]
    ) -> DisplayMode? {
        let sameSize = modes.filter { !$0.isVirtualMirrorStop && $0.width == width && $0.height == height }
        guard !sameSize.isEmpty else { return nil }
        let sameHiDPI = sameSize.filter { $0.isHiDPI == isHiDPI }
        let pool = sameHiDPI.isEmpty ? sameSize : sameHiDPI
        return pool.min { abs($0.refreshRate - refreshRate) < abs($1.refreshRate - refreshRate) }
    }

    private func postChanged() {
        NotificationCenter.default.post(name: .foveaSystemToolsStateDidChange, object: self)
    }
}
