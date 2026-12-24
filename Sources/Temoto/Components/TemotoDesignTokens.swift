import AppKit
import QuartzCore

enum TemotoSpace {
    static let x1: CGFloat = 4
    static let x2: CGFloat = 8
    static let x3: CGFloat = 12
    static let x4: CGFloat = 16
    static let x5: CGFloat = 20
    static let x6: CGFloat = 24
}

enum TemotoGestalt {
    static let atomicGap: CGFloat = TemotoSpace.x1
    static let siblingGap: CGFloat = 6
    static let groupGap: CGFloat = 10
    static let cardGap: CGFloat = TemotoSpace.x2
    static let settingsCardGap: CGFloat = TemotoSpace.x3
    static let sectionGap: CGFloat = TemotoSpace.x4

    static let panelWidth: CGFloat = 304
    static let panelPadding: CGFloat = 10
    static let panelRadius: CGFloat = TemotoSpace.x4
    static let cardPadding: CGFloat = 10
    static let cardRadius: CGFloat = 13
    static let subSurfacePadding: CGFloat = TemotoSpace.x2
    static let controlRadius: CGFloat = TemotoSpace.x2
    static let inlineControlRadius: CGFloat = 6
    static let badgeRadius: CGFloat = 5
    static let windowPadding: CGFloat = TemotoSpace.x5
    static let glassBorderWidth: CGFloat = 0.5

    static let headerHeight: CGFloat = 42
    static let sliderHeight: CGFloat = 28
    static let sliderRadius: CGFloat = 14
    static let controlHeight: CGFloat = 28
    static let inlineControlHeight: CGFloat = 22
    static let compactButtonHeight: CGFloat = TemotoSpace.x6
    static let actionButtonHeight: CGFloat = 30
    static let iconButtonSize: CGFloat = 26
    static let trailingBadgeWidth: CGFloat = 38
}

enum TemotoTypography {
    static let panelTitle = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    static let cardTitle = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    static let cardSubtitle = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    static let formLabel = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let control = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let controlMono = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
    static let inlineControl = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let inlineControlCompact = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let inlineControlMono = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    static let actionButton = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let sliderValue = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    static let badge = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let badgeCompact = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
    static let caption = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let microCaption = NSFont.systemFont(ofSize: 10.5, weight: .regular)
    static let settingTitle = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    static let monoMeta = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
}

enum TemotoColor {
    static func glassBorder(isDark: Bool) -> CGColor {
        (isDark ? NSColor.white : NSColor.black)
            .withAlphaComponent(isDark ? 0.16 : 0.10).cgColor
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

enum TemotoMotion {
    static let hoverSwitchDwell: TimeInterval = 0.24
    static let postSwitchCooldown: CFTimeInterval = 0.38
    static let cardExpandDuration: CFTimeInterval = 0.22
    static let colorModeExpandDuration: CFTimeInterval = 0.20
    static let hoverHighlightDuration: CFTimeInterval = 0.18

    static var silkyDeceleration: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    }
}
