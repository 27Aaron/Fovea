import Foundation
import CoreGraphics
import Darwin

public struct DisplayReferencePreset: Identifiable, Equatable, Hashable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let name: String

    public init(index: Int, name: String) {
        self.index = index
        self.name = name
    }
}

/// Lazily loads MonitorPanel.framework and exposes per-display HDR and reference-preset controls.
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

    public static func referencePresets(for displayID: CGDirectDisplayID) -> [DisplayReferencePreset] {
        guard let display = mpDisplay(for: displayID),
              display.value(forKey: "hasPresets") as? Bool == true,
              let list = display.value(forKey: "presets") as? [NSObject] else {
            return []
        }
        return list.compactMap { preset in
            guard preset.value(forKey: "isValid") as? Bool == true,
                  let name = preset.value(forKey: "presetName") as? String,
                  let index = preset.value(forKey: "presetIndex") as? Int else {
                return nil
            }
            return DisplayReferencePreset(index: index, name: name)
        }
    }

    public static func activeReferencePresetIndex(for displayID: CGDirectDisplayID) -> Int? {
        guard let display = mpDisplay(for: displayID) else { return nil }
        return (display.value(forKey: "activePreset") as? NSObject)?.value(forKey: "presetIndex") as? Int
    }

    @discardableResult
    public static func setActiveReferencePreset(index: Int, for displayID: CGDirectDisplayID) -> Bool {
        guard let display = mpDisplay(for: displayID),
              let list = display.value(forKey: "presets") as? [NSObject],
              let target = list.first(where: { ($0.value(forKey: "presetIndex") as? Int) == index }) else {
            return false
        }
        let selector = NSSelectorFromString("setActivePreset:")
        guard display.responds(to: selector) else { return false }
        _ = display.perform(selector, with: target)
        return true
    }
}
