import Foundation
import CoreGraphics

public struct DisplayIdentifierDescriptor: Equatable, Sendable {
    public enum ControlModeBadge: Equatable, Sendable {
        case native
        case ddcHardware
        case software

        public var label: String {
            switch self {
            case .native: return "原生控制"
            case .ddcHardware: return "DDC/CI 硬件控制"
            case .software: return "软件调光"
            }
        }
    }

    public let displayID: CGDirectDisplayID
    public let indexNumber: Int?
    public let title: String
    public let spatialTag: String?
    public let subtitle: String
    public let controlMode: ControlModeBadge
    public let isBuiltin: Bool
    public let isPortrait: Bool
    public let isMain: Bool
    public let brightnessPercent: Int?
    public let currentNits: Int?
    public let peakNits: Int?
    public let inputSourceLabel: String?
    public let colorModeLabel: String?
    public let isHDREnabled: Bool
    public let nativeResolutionLabel: String?

    public init(
        displayID: CGDirectDisplayID,
        indexNumber: Int?,
        title: String,
        spatialTag: String?,
        subtitle: String,
        controlMode: ControlModeBadge,
        isBuiltin: Bool,
        isPortrait: Bool,
        isMain: Bool = false,
        brightnessPercent: Int? = nil,
        currentNits: Int? = nil,
        peakNits: Int? = nil,
        inputSourceLabel: String? = nil,
        colorModeLabel: String? = nil,
        isHDREnabled: Bool = false,
        nativeResolutionLabel: String? = nil
    ) {
        self.displayID = displayID
        self.indexNumber = indexNumber
        self.title = title
        self.spatialTag = spatialTag
        self.subtitle = subtitle
        self.controlMode = controlMode
        self.isBuiltin = isBuiltin
        self.isPortrait = isPortrait
        self.isMain = isMain
        self.brightnessPercent = brightnessPercent
        self.currentNits = currentNits
        self.peakNits = peakNits
        self.inputSourceLabel = inputSourceLabel
        self.colorModeLabel = colorModeLabel
        self.isHDREnabled = isHDREnabled
        self.nativeResolutionLabel = nativeResolutionLabel
    }
}

public struct DisplayScreenGeometry: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let localizedName: String
    public let pointSize: CGSize
    public let backingScaleFactor: CGFloat
    public let rotationDegrees: Int
    public let isMain: Bool

    public init(
        displayID: CGDirectDisplayID,
        localizedName: String,
        pointSize: CGSize,
        backingScaleFactor: CGFloat,
        rotationDegrees: Int = 0,
        isMain: Bool = false
    ) {
        self.displayID = displayID
        self.localizedName = localizedName
        self.pointSize = pointSize
        self.backingScaleFactor = backingScaleFactor
        self.rotationDegrees = rotationDegrees
        self.isMain = isMain
    }
}

public enum DisplayIdentifierFormatter {
    @MainActor
    public static func makeDescriptor(
        for screen: DisplayScreenGeometry,
        among displays: [DisplayInfo]
    ) -> DisplayIdentifierDescriptor {
        let nonVirtual = displays.filter { !$0.isVirtual }
        let externalDisplays = nonVirtual.filter { !$0.isBuiltin }
        let matched = nonVirtual.first { $0.displayID == screen.displayID }

        let isBuiltin = matched?.isBuiltin ?? CGHelpers.isBuiltin(screen.displayID)
        let indexNumber: Int?
        if isBuiltin {
            indexNumber = nil
        } else if let idx = externalDisplays.firstIndex(where: { $0.displayID == screen.displayID }) {
            indexNumber = idx + 1
        } else {
            indexNumber = nil
        }

        let title: String
        if let name = matched?.name, !name.isEmpty {
            title = name
        } else if !screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = screen.localizedName
        } else {
            title = isBuiltin ? "内建显示屏" : "外接显示器 #\(screen.displayID)"
        }

        let normRot = CGHelpers.normalizeRotation(Double(screen.rotationDegrees))
        let isPortrait = !isBuiltin
            && (normRot == 90 || normRot == 270 || screen.pointSize.height > screen.pointSize.width)

        var subtitleParts: [String] = []
        if isBuiltin {
            subtitleParts.append("内置")
        } else if screen.isMain {
            subtitleParts.append("主屏")
        } else {
            subtitleParts.append("外接")
        }
        if isPortrait {
            subtitleParts.append("竖屏")
        }

        if let mode = matched?.currentMode {
            let resText = mode.isHiDPI
                ? "\(mode.width)×\(mode.height) HiDPI"
                : "\(mode.width)×\(mode.height)"
            if !mode.refreshLabel.isEmpty {
                subtitleParts.append("\(resText) · \(mode.refreshLabel)")
            } else {
                subtitleParts.append(resText)
            }
        } else {
            let w = max(1, Int(screen.pointSize.width.rounded()))
            let h = max(1, Int(screen.pointSize.height.rounded()))
            if screen.backingScaleFactor > 1.0 {
                subtitleParts.append("\(w)×\(h) HiDPI")
            } else {
                subtitleParts.append("\(w)×\(h)")
            }
        }

        let controlMode: DisplayIdentifierDescriptor.ControlModeBadge
        if isBuiltin || matched?.brightnessControlMode == .native {
            controlMode = .native
        } else if matched?.brightnessControlMode == .ddc && matched?.ddcSupported == true {
            controlMode = .ddcHardware
        } else {
            controlMode = .software
        }

        let brightnessPercent: Int? = matched.map { $0.brightness }
        let effectiveMaxNits: Double? = matched.flatMap { AppSettings.shared.effectiveMaxNits(for: $0)?.nits }
        let peakNits: Int? = effectiveMaxNits.map { Int($0.rounded()) }
        let currentNits: Int? = {
            guard let matched, let maxNits = effectiveMaxNits else { return nil }
            return Int(DisplayLuminanceService.estimatedCurrentNits(
                brightnessPercent: Double(matched.brightness),
                softwareDimmingFactor: matched.softwareDimmingFactor,
                effectiveMaxNits: maxNits
            ).rounded())
        }()

        let inputSourceLabel: String? = {
            guard let matched, !matched.isBuiltin, let current = matched.currentInputSource else { return nil }
            if current.isStatusOnly {
                return current.category.displayName ?? current.name
            }
            return current.name
        }()

        let colorModeLabel: String? = matched?.colorModeSnapshot?.current.compactSummary
        let isHDREnabled: Bool = matched?.isHDREnabled ?? false
        let nativeResolutionLabel: String? = {
            guard let matched, matched.nativeWidth > 0, matched.nativeHeight > 0 else { return nil }
            if let mode = matched.currentMode,
               mode.width == matched.nativeWidth && mode.height == matched.nativeHeight {
                return nil
            }
            return "\(matched.nativeWidth)×\(matched.nativeHeight)"
        }()

        return DisplayIdentifierDescriptor(
            displayID: screen.displayID,
            indexNumber: indexNumber,
            title: title,
            spatialTag: matched?.spatialTag,
            subtitle: subtitleParts.joined(separator: " · "),
            controlMode: controlMode,
            isBuiltin: isBuiltin,
            isPortrait: isPortrait,
            isMain: screen.isMain,
            brightnessPercent: brightnessPercent,
            currentNits: currentNits,
            peakNits: peakNits,
            inputSourceLabel: inputSourceLabel,
            colorModeLabel: colorModeLabel,
            isHDREnabled: isHDREnabled,
            nativeResolutionLabel: nativeResolutionLabel
        )
    }
}
