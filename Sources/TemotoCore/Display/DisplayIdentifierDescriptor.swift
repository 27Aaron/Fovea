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

    public init(
        displayID: CGDirectDisplayID,
        indexNumber: Int?,
        title: String,
        spatialTag: String?,
        subtitle: String,
        controlMode: ControlModeBadge,
        isBuiltin: Bool,
        isPortrait: Bool
    ) {
        self.displayID = displayID
        self.indexNumber = indexNumber
        self.title = title
        self.spatialTag = spatialTag
        self.subtitle = subtitle
        self.controlMode = controlMode
        self.isBuiltin = isBuiltin
        self.isPortrait = isPortrait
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

        return DisplayIdentifierDescriptor(
            displayID: screen.displayID,
            indexNumber: indexNumber,
            title: title,
            spatialTag: matched?.spatialTag,
            subtitle: subtitleParts.joined(separator: " · "),
            controlMode: controlMode,
            isBuiltin: isBuiltin,
            isPortrait: isPortrait
        )
    }
}
