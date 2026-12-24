import Foundation
import CoreGraphics
import ColorSync
import IOKit
import IOKit.graphics
import AppKit

public enum CGHelpers {
    public static let appleVendorID: UInt32 = 0x0610

    private typealias CoreDisplayInfoFn = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    private static let coreDisplayCreateInfoDictionary: CoreDisplayInfoFn? = privateSymbol(
        PrivateFramework.coreDisplay,
        "CoreDisplay_DisplayCreateInfoDictionary",
        as: CoreDisplayInfoFn.self
    )

    public static func onlineDisplays() -> [CGDirectDisplayID] {
        enumerateDisplays(CGGetOnlineDisplayList)
    }

    public static func activeDisplays() -> [CGDirectDisplayID] {
        enumerateDisplays(CGGetActiveDisplayList)
    }

    private static func enumerateDisplays(
        _ fetch: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError
    ) -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard fetch(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard fetch(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// Returns `nil` while the display is offline or disabled.
    public static func uuidString(for displayID: CGDirectDisplayID) -> String? {
        guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID) else { return nil }
        return CFUUIDCreateString(nil, cfUUID.takeRetainedValue()) as String?
    }

    /// Falls back to a vendor/product/serial/id string when CoreGraphics has no UUID.
    public static func stableUUID(for displayID: CGDirectDisplayID) -> String {
        if let uuid = uuidString(for: displayID), !uuid.isEmpty {
            return uuid
        }
        return String(
            format: "fallback-%04X-%04X-%08X-%u",
            vendorID(for: displayID),
            productID(for: displayID),
            serialNumber(for: displayID),
            displayID
        )
    }

    public static func vendorID(for displayID: CGDirectDisplayID) -> UInt32 {
        CGDisplayVendorNumber(displayID)
    }

    public static func productID(for displayID: CGDirectDisplayID) -> UInt32 {
        CGDisplayModelNumber(displayID)
    }

    public static func serialNumber(for displayID: CGDirectDisplayID) -> UInt32 {
        CGDisplaySerialNumber(displayID)
    }

    /// Reinterprets a CoreGraphics `boolean_t` (`Int32` on arm64, `UInt32` on x86_64) as signed `Int32`.
    /// During WindowServer transitions, queries can return `0xFFFFFFFF` (-1) instead of `0`.
    public static func signedCGBoolean<T: FixedWidthInteger>(_ raw: T) -> Int32 {
        Int32(bitPattern: UInt32(truncatingIfNeeded: raw))
    }

    public static func isCGBooleanTrue<T: FixedWidthInteger>(_ raw: T) -> Bool {
        signedCGBoolean(raw) > 0
    }

    public static func isBuiltin(_ displayID: CGDirectDisplayID) -> Bool {
        isCGBooleanTrue(CGDisplayIsBuiltin(displayID))
    }

    public static func isActive(_ displayID: CGDirectDisplayID) -> Bool {
        isCGBooleanTrue(CGDisplayIsActive(displayID))
    }

    public static func isOnline(_ displayID: CGDirectDisplayID) -> Bool {
        isCGBooleanTrue(CGDisplayIsOnline(displayID))
    }

    public static func isMain(_ displayID: CGDirectDisplayID) -> Bool {
        isCGBooleanTrue(CGDisplayIsMain(displayID))
    }

    /// Normalizes a raw rotation angle in degrees to 0, 90, 180, or 270.
    public static func normalizeRotation(_ rawDegrees: Double) -> Int {
        guard rawDegrees.isFinite else { return 0 }
        let reduced = rawDegrees.truncatingRemainder(dividingBy: 360.0)
        let rounded = Int(reduced.rounded())
        let mod = ((rounded % 360) + 360) % 360
        return (((mod + 45) / 90) * 90) % 360
    }

    public static func rotationDegrees(for displayID: CGDirectDisplayID) -> Int {
        normalizeRotation(CGDisplayRotation(displayID))
    }

    public static func isAppleVendor(_ displayID: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(displayID) == appleVendorID
    }

    public static func displayInfoDictionary(for displayID: CGDirectDisplayID) -> [String: Any]? {
        guard let cfDict = coreDisplayCreateInfoDictionary?(displayID)?.takeRetainedValue() else {
            return nil
        }
        return cfDict as? [String: Any]
    }

    public static func ioDisplayLocation(for displayID: CGDirectDisplayID) -> String? {
        displayInfoDictionary(for: displayID)?[kIODisplayLocationKey] as? String
    }

    /// Reads the physical connector transport (`HDMI`, `DP`, etc.) reported by IORegistry for an external display.
    public static func downstreamTransportCategory(for displayID: CGDirectDisplayID) -> DDCInputSource.Category? {
        guard let location = ioDisplayLocation(for: displayID), !location.isEmpty else {
            return nil
        }
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, location)
        guard entry != IO_OBJECT_NULL else {
            return nil
        }
        defer { IOObjectRelease(entry) }

        let transportDict: [String: Any]? = {
            if let direct = IORegistryEntryCreateCFProperty(
                entry,
                "Transport" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] {
                return direct
            }
            return IORegistryEntrySearchCFProperty(
                entry,
                kIOServicePlane,
                "Transport" as CFString,
                kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            ) as? [String: Any]
        }()

        guard let transportDict else { return nil }
        if let downstream = transportDict["Downstream"] as? String,
           let category = DDCInputSource.category(fromTransportName: downstream) {
            return category
        }
        if let upstream = transportDict["Upstream"] as? String,
           let category = DDCInputSource.category(fromTransportName: upstream) {
            return category
        }
        return nil
    }

    public static func displayName(for displayID: CGDirectDisplayID) -> String {
        var rawName: String?
        if let info = displayInfoDictionary(for: displayID),
           let names = info[kDisplayProductName] as? [String: String],
           let preferred = preferredLocalizedName(from: names),
           !preferred.isEmpty {
            rawName = preferred
        } else if Thread.isMainThread {
            if let screenName = MainActor.assumeIsolated({
                NSScreen.screens.first { screen in
                    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
                }?.localizedName
            }), !screenName.isEmpty {
                rawName = screenName
            }
        }
        let builtin = isBuiltin(displayID)
        return resolvedDisplayName(
            rawName: rawName,
            isBuiltin: builtin,
            isRetina: builtin ? hasRetinaSupport(for: displayID) : false,
            displayID: displayID
        )
    }

    public static func resolvedDisplayName(
        rawName: String?,
        isBuiltin: Bool,
        isRetina: Bool,
        displayID: CGDirectDisplayID
    ) -> String {
        let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isBuiltin {
            let lowered = trimmed.lowercased()
            if trimmed.isEmpty || lowered == "color lcd" || lowered == "built-in display" {
                return isRetina ? "内建视网膜显示屏" : "内置显示屏"
            }
            return trimmed
        }
        return trimmed.isEmpty ? "外接显示器 #\(displayID)" : trimmed
    }

    private static func hasRetinaSupport(for displayID: CGDirectDisplayID) -> Bool {
        if let current = CGDisplayCopyDisplayMode(displayID), current.pixelWidth > current.width {
            return true
        }
        let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        if let modes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] {
            return modes.contains { $0.pixelWidth > $0.width }
        }
        return false
    }

    private static func preferredLocalizedName(from names: [String: String]) -> String? {
        for language in Locale.preferredLanguages {
            if let match = names[language], !match.isEmpty { return match }
            let underscored = language.replacingOccurrences(of: "-", with: "_")
            if let match = names[underscored], !match.isEmpty { return match }
            let parts = language.split(separator: "-")
            if parts.count >= 2 {
                let langRegion = "\(parts[0])_\(parts.last!)"
                if let match = names[langRegion], !match.isEmpty { return match }
            }
            if let prefix = parts.first.map(String.init), let match = names[prefix], !match.isEmpty {
                return match
            }
        }
        if let english = names["en_US"] ?? names["en"], !english.isEmpty {
            return english
        }
        for key in names.keys.sorted() {
            if let value = names[key], !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// Expects `point` in Quartz global display coordinates.
    public static func displayAtPoint(_ point: CGPoint) -> CGDirectDisplayID? {
        var displayID: CGDirectDisplayID = kCGNullDirectDisplay
        var count: UInt32 = 0
        let err = CGGetDisplaysWithPoint(point, 1, &displayID, &count)
        guard err == .success, count > 0, displayID != kCGNullDirectDisplay else {
            return nil
        }
        return displayID
    }

    /// Falls back to `CGMainDisplayID()`.
    public static func displayUnderMouse() -> CGDirectDisplayID {
        if let location = CGEvent(source: nil)?.location,
           let id = displayAtPoint(location) {
            return id
        }
        return CGMainDisplayID()
    }

    /// Runs `operation` on a background queue; returns `fallback` after `seconds` (background work continues to completion).
    public static func runWithTimeout<T: Sendable>(
        seconds: Double,
        fallback: T,
        operation: @escaping @Sendable () -> T
    ) async -> T {
        let clampedSeconds = seconds.isFinite ? min(3600.0, max(0.01, seconds)) : 30.0
        let gate = OneShotGate()
        let timeoutBox = TimeoutWorkItemBox()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let timeoutItem = DispatchWorkItem {
                    if gate.claim() {
                        continuation.resume(returning: fallback)
                    }
                }
                timeoutBox.store(timeoutItem)

                if Task.isCancelled {
                    timeoutItem.cancel()
                    if gate.claim() {
                        continuation.resume(returning: fallback)
                    }
                    return
                }

                DispatchQueue.global(qos: .userInitiated).async {
                    let value = operation()
                    timeoutBox.cancel()
                    if gate.claim() {
                        continuation.resume(returning: value)
                    }
                }

                DispatchQueue.global().asyncAfter(deadline: .now() + clampedSeconds, execute: timeoutItem)
            }
        } onCancel: {
            timeoutBox.cancel()
        }
    }
}

private final class TimeoutWorkItemBox: @unchecked Sendable {
    private let lock = NSLock()
    private var item: DispatchWorkItem?
    private var cancelled = false

    func store(_ workItem: DispatchWorkItem) {
        lock.lock()
        let alreadyCancelled = cancelled
        if !alreadyCancelled {
            item = workItem
        }
        lock.unlock()
        if alreadyCancelled {
            workItem.cancel()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = item
        item = nil
        lock.unlock()
        current?.cancel()
    }
}

private final class OneShotGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
