import Foundation
import CoreGraphics

public extension Notification.Name {
    static let foveaDisplaysDidChange = Notification.Name("com.fovea.app.displaysDidChange")
    static let foveaDisplayStateDidChange = Notification.Name("com.fovea.app.displayStateDidChange")
    static let foveaOSDShouldShow = Notification.Name("com.fovea.app.osdShouldShow")
    static let foveaPanelSuppressDismissChanged = Notification.Name("com.fovea.app.panelSuppressDismissChanged")
    static let foveaSettingsDidChange = Notification.Name("com.fovea.app.settingsDidChange")
    static let foveaBuiltinBrightnessDidChange = Notification.Name("com.fovea.app.builtinBrightnessDidChange")
    static let foveaExternalBrightnessManualAdjust = Notification.Name("com.fovea.app.externalBrightnessManualAdjust")
    static let foveaBuiltinBrightnessManualAdjust = Notification.Name("com.fovea.app.builtinBrightnessManualAdjust")
    static let foveaSystemToolsStateDidChange = Notification.Name("com.fovea.app.systemToolsStateDidChange")
}

public enum DisplayNotificationKey {
    public static let displayID = "displayID"
    public static let displayUUID = "displayUUID"
    public static let osdEvent = "osdEvent"
    public static let suppressDismiss = "suppressDismiss"
    public static let brightnessValue = "brightnessValue"
}

public struct OSDEvent: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case brightness
        case softwareDimming
        case volume
        case mute
        case inputSource
        case status
    }

    public enum Accent: String, Equatable, Sendable {
        case accent
        case orange
        case indigo
        case teal
        case green
        case neutral
    }

    public let kind: Kind
    public let displayID: CGDirectDisplayID
    public let displayName: String
    /// Clamped to `0.0...1.0`.
    public let value: Double
    public let isMuted: Bool
    public let subtitle: String?
    public let symbolName: String?
    public let accent: Accent?

    public init(
        kind: Kind,
        displayID: CGDirectDisplayID,
        displayName: String,
        value: Double,
        isMuted: Bool = false,
        subtitle: String? = nil,
        symbolName: String? = nil,
        accent: Accent? = nil
    ) {
        self.kind = kind
        self.displayID = displayID
        self.displayName = displayName
        self.value = min(1.0, max(0.0, value))
        self.isMuted = isMuted
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.accent = accent
    }
}

public enum DisplayNotifications {
    public static func postDisplaysDidChange(center: NotificationCenter = .default) {
        center.post(name: .foveaDisplaysDidChange, object: nil)
    }

    public static func postDisplayStateDidChange(
        displayID: CGDirectDisplayID,
        displayUUID: String,
        object: Any? = nil,
        center: NotificationCenter = .default
    ) {
        center.post(
            name: .foveaDisplayStateDidChange,
            object: object,
            userInfo: [
                DisplayNotificationKey.displayID: displayID,
                DisplayNotificationKey.displayUUID: displayUUID
            ]
        )
    }

    public static func postOSD(_ event: OSDEvent, center: NotificationCenter = .default) {
        center.post(
            name: .foveaOSDShouldShow,
            object: nil,
            userInfo: [DisplayNotificationKey.osdEvent: event]
        )
    }

    public static func osdEvent(from notification: Notification) -> OSDEvent? {
        notification.userInfo?[DisplayNotificationKey.osdEvent] as? OSDEvent
    }

    public static func postPanelSuppressDismiss(_ suppress: Bool, center: NotificationCenter = .default) {
        center.post(
            name: .foveaPanelSuppressDismissChanged,
            object: nil,
            userInfo: [DisplayNotificationKey.suppressDismiss: suppress]
        )
    }

    public static func suppressDismissValue(from notification: Notification) -> Bool? {
        notification.userInfo?[DisplayNotificationKey.suppressDismiss] as? Bool
    }

    public static func postBuiltinBrightnessDidChange(
        displayID: CGDirectDisplayID,
        percent: Double,
        center: NotificationCenter = .default
    ) {
        center.post(
            name: .foveaBuiltinBrightnessDidChange,
            object: nil,
            userInfo: [
                DisplayNotificationKey.displayID: displayID,
                DisplayNotificationKey.brightnessValue: percent
            ]
        )
    }

    public static func postExternalBrightnessManualAdjust(
        displayID: CGDirectDisplayID,
        value: Double,
        center: NotificationCenter = .default
    ) {
        center.post(
            name: .foveaExternalBrightnessManualAdjust,
            object: nil,
            userInfo: [
                DisplayNotificationKey.displayID: displayID,
                DisplayNotificationKey.brightnessValue: value
            ]
        )
    }

    public static func postBuiltinBrightnessManualAdjust(
        displayID: CGDirectDisplayID,
        value: Double,
        center: NotificationCenter = .default
    ) {
        center.post(
            name: .foveaBuiltinBrightnessManualAdjust,
            object: nil,
            userInfo: [
                DisplayNotificationKey.displayID: displayID,
                DisplayNotificationKey.brightnessValue: value
            ]
        )
    }
}
