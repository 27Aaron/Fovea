import Foundation
import CoreGraphics
import Darwin

/// Lazily loads MonitorPanel.framework and exposes per-display HDR mode controls.
@MainActor
public enum MonitorPanelBridge {
    private static let sharedManager: NSObject? = {
        guard dlopen(PrivateFramework.monitorPanel, RTLD_LAZY) != nil,
              let cls = NSClassFromString("MPDisplayMgr") as? NSObject.Type else {
            return nil
        }
        // Drains temporary mode strings allocated during MPDisplayMgr initialization.
        return autoreleasepool { cls.init() }
    }()

    public static var isAvailable: Bool {
        sharedManager != nil
    }

    public static func mpDisplay(for displayID: CGDirectDisplayID) -> NSObject? {
        guard let displays = sharedManager?.value(forKey: "displays") as? [NSObject] else {
            return nil
        }
        return displays.first { ($0.value(forKey: "displayID") as? UInt32) == displayID }
    }

    public static func supportsHDRModes(for displayID: CGDirectDisplayID) -> Bool {
        guard let display = mpDisplay(for: displayID) else { return false }
        return (display.value(forKey: "hasHDRModes") as? Bool) == true
    }

    public static func isHDREnabled(for displayID: CGDirectDisplayID) -> Bool {
        guard let display = mpDisplay(for: displayID) else { return false }
        return (display.value(forKey: "preferHDRModes") as? Bool) == true
    }

    @discardableResult
    public static func setHDREnabled(_ enabled: Bool, for displayID: CGDirectDisplayID) -> Bool {
        guard let display = mpDisplay(for: displayID) else { return false }
        let selector = NSSelectorFromString("setPreferHDRModes:")
        guard display.responds(to: selector) else { return false }
        typealias SetPreferHDRFn = @convention(c) (NSObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(display.method(for: selector), to: SetPreferHDRFn.self)
        fn(display, selector, enabled)
        return true
    }
}
