import AppKit
import QuartzCore

enum FoveaSpace {
    static let x1: CGFloat = 4
    static let x2: CGFloat = 8
    static let x3: CGFloat = 12
    static let x4: CGFloat = 16
    static let x5: CGFloat = 20
    static let x6: CGFloat = 24
}

enum FoveaGestalt {
    static let atomicGap: CGFloat = FoveaSpace.x1
    static let siblingGap: CGFloat = 6
    static let groupGap: CGFloat = 10
    static let cardGap: CGFloat = FoveaSpace.x2
    static let settingsCardGap: CGFloat = FoveaSpace.x3
    static let sectionGap: CGFloat = FoveaSpace.x4

    static let panelWidth: CGFloat = 364
    static let panelPadding: CGFloat = 10
    static let panelRadius: CGFloat = FoveaSpace.x4
    static let cardPadding: CGFloat = 10
    static let cardRadius: CGFloat = 13
    static let subSurfacePadding: CGFloat = FoveaSpace.x2
    static let controlRadius: CGFloat = FoveaSpace.x2
    static let inlineControlRadius: CGFloat = 6
    static let badgeRadius: CGFloat = 5
    static let windowPadding: CGFloat = FoveaSpace.x5
    static let glassBorderWidth: CGFloat = 0.5

    static let headerHeight: CGFloat = 38
    static let sliderHeight: CGFloat = 24
    static let sliderRadius: CGFloat = 12
    static let controlHeight: CGFloat = 30
    static let inlineControlHeight: CGFloat = 22
    static let compactButtonHeight: CGFloat = FoveaSpace.x6
    static let actionButtonHeight: CGFloat = 30
    static let iconButtonSize: CGFloat = 26
    static let trailingBadgeWidth: CGFloat = 42
}

enum FoveaTypography {
    static let panelTitle = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let cardTitle = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let cardSubtitle = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    static let formLabel = NSFont.systemFont(ofSize: 12, weight: .regular)
    static let control = NSFont.systemFont(ofSize: 12, weight: .regular)
    static let controlMono = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let inlineControl = NSFont.systemFont(ofSize: 12, weight: .regular)
    static let inlineControlCompact = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let inlineControlMono = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    static let actionButton = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let sliderValue = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    static let badge = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let badgeCompact = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let caption = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let microCaption = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let settingTitle = NSFont.systemFont(ofSize: 13, weight: .regular)
    static let monoMeta = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
}

enum FoveaColor {
    static func glassBorder(isDark: Bool) -> CGColor {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if isDark {
            return NSColor.white.withAlphaComponent(highContrast ? 0.28 : 0.14).cgColor
        }
        return NSColor.black.withAlphaComponent(highContrast ? 0.22 : 0.08).cgColor
    }

    static let formLabel = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor.white.withAlphaComponent(0.72)
            : NSColor.black.withAlphaComponent(0.60)
    }

    static let subtleSubtitle = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor.white.withAlphaComponent(0.66)
            : NSColor.black.withAlphaComponent(0.55)
    }

    static let subtleIcon = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor.white.withAlphaComponent(0.70)
            : NSColor.black.withAlphaComponent(0.56)
    }

    static let statusWarning = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.96, green: 0.76, blue: 0.42, alpha: 0.92)
            : NSColor(srgbRed: 0.66, green: 0.40, blue: 0.04, alpha: 0.95)
    }
}

enum FoveaMotion {
    static let cardExpandDuration: CFTimeInterval = 0.22
    static let colorModeExpandDuration: CFTimeInterval = 0.22
    static let hoverHighlightDuration: CFTimeInterval = 0.18

    static var silkyDeceleration: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    }
}
