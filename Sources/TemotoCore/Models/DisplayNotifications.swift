import Foundation
import CoreGraphics

public extension Notification.Name {
    static let temotoDisplaysDidChange = Notification.Name("com.temoto.app.displaysDidChange")
    static let temotoDisplayStateDidChange = Notification.Name("com.temoto.app.displayStateDidChange")
    static let temotoOSDShouldShow = Notification.Name("com.temoto.app.osdShouldShow")
    static let temotoPanelSuppressDismissChanged = Notification.Name("com.temoto.app.panelSuppressDismissChanged")
    static let temotoSettingsDidChange = Notification.Name("com.temoto.app.settingsDidChange")
}

public enum DisplayNotificationKey {
    public static let displayID = "displayID"
    public static let displayUUID = "displayUUID"
    public static let osdEvent = "osdEvent"
    public static let suppressDismiss = "suppressDismiss"
}

public struct OSDEvent: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case brightness
        case softwareDimming
        case volume
        case mute
        case inputSource
    }

    public let kind: Kind
    public let displayID: CGDirectDisplayID
    public let displayName: String
    /// Clamped to `0.0...1.0`.
    public let value: Double
    public let isMuted: Bool
    public let subtitle: String?

    public init(
        kind: Kind,
        displayID: CGDirectDisplayID,
        displayName: String,
        value: Double,
        isMuted: Bool = false,
        subtitle: String? = nil
    ) {
        self.kind = kind
        self.displayID = displayID
        self.displayName = displayName
        self.value = min(1.0, max(0.0, value))
        self.isMuted = isMuted
        self.subtitle = subtitle
    }
}

public enum DisplayNotifications {
    public static func postDisplaysDidChange(center: NotificationCenter = .default) {
        center.post(name: .temotoDisplaysDidChange, object: nil)
    }

    public static func postDisplayStateDidChange(
        displayID: CGDirectDisplayID,
        displayUUID: String,
        object: Any? = nil,
        center: NotificationCenter = .default
    ) {
        center.post(
            name: .temotoDisplayStateDidChange,
            object: object,
            userInfo: [
                DisplayNotificationKey.displayID: displayID,
                DisplayNotificationKey.displayUUID: displayUUID
            ]
        )
    }

    public static func postOSD(_ event: OSDEvent, center: NotificationCenter = .default) {
        center.post(
            name: .temotoOSDShouldShow,
            object: nil,
            userInfo: [DisplayNotificationKey.osdEvent: event]
        )
    }

    public static func osdEvent(from notification: Notification) -> OSDEvent? {
        notification.userInfo?[DisplayNotificationKey.osdEvent] as? OSDEvent
    }

    public static func postPanelSuppressDismiss(_ suppress: Bool, center: NotificationCenter = .default) {
        center.post(
            name: .temotoPanelSuppressDismissChanged,
            object: nil,
            userInfo: [DisplayNotificationKey.suppressDismiss: suppress]
        )
    }

    public static func suppressDismissValue(from notification: Notification) -> Bool? {
        notification.userInfo?[DisplayNotificationKey.suppressDismiss] as? Bool
    }
}
