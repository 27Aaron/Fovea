import Foundation
import CoreGraphics
import IOKit

public protocol DitherHardware: AnyObject, Sendable {
    func readDithering(for displayID: CGDirectDisplayID, among displays: [DisplayInfo]) -> Bool?
    @discardableResult
    func writeDithering(_ enabled: Bool, for displayID: CGDirectDisplayID, among displays: [DisplayInfo]) -> Bool
}

public final class IOKitDitherHardware: DitherHardware {
    public static let shared = IOKitDitherHardware()

    private static let enableDitherKey = "enableDither" as CFString
    private static let displayAttributesKey = "DisplayAttributes" as CFString
    private static let externalKey = "external" as CFString

    private init() {}

    public func readDithering(for displayID: CGDirectDisplayID, among displays: [DisplayInfo]) -> Bool? {
        guard let entry = findFramebufferEntry(for: displayID, allDisplays: displays) else {
            return nil
        }
        defer { IOObjectRelease(entry) }
        if let value = IORegistryEntryCreateCFProperty(
            entry,
            Self.enableDitherKey,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool {
            return value
        }
        return true
    }

    @discardableResult
    public func writeDithering(_ enabled: Bool, for displayID: CGDirectDisplayID, among displays: [DisplayInfo]) -> Bool {
        guard let entry = findFramebufferEntry(for: displayID, allDisplays: displays) else {
            return false
        }
        defer { IOObjectRelease(entry) }

        let current = IORegistryEntryCreateCFProperty(
            entry,
            Self.enableDitherKey,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool
        if current == enabled {
            return true
        }

        let result = IORegistryEntrySetCFProperty(
            entry,
            Self.enableDitherKey,
            enabled ? kCFBooleanTrue : kCFBooleanFalse
        )
        FoveaLog.hidpi.notice(
            "display \(displayID, privacy: .public): GPU dithering \(enabled ? "on" : "off", privacy: .public) (status=\(result, privacy: .public))"
        )
        return result == KERN_SUCCESS
    }

    /// Caller must release the returned `io_service_t` with `IOObjectRelease`.
    private func findFramebufferEntry(
        for displayID: CGDirectDisplayID,
        allDisplays: [DisplayInfo]
    ) -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOMobileFramebufferAP"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var builtin: io_service_t?
        var externals: [(entry: io_service_t, identity: DDCServiceMatcher.Identity)] = []

        while case let service = IOIteratorNext(iterator), service != 0 {
            let attributes = IORegistryEntryCreateCFProperty(
                service,
                Self.displayAttributesKey,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any]
            let isExternal = (IORegistryEntryCreateCFProperty(
                service,
                Self.externalKey,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? Bool) == true

            if isExternal,
               let productAttributes = attributes?["ProductAttributes"] as? [String: Any],
               let rawIdentity = DDCServiceMatcher.extractIdentity(from: productAttributes) {
                let path = IORegistryEntryCopyPath(service, kIOServicePlane)?.takeRetainedValue() as String?
                let identity = DDCServiceMatcher.Identity(
                    vendor: rawIdentity.vendor,
                    product: rawIdentity.product,
                    serial: rawIdentity.serial,
                    location: path
                )
                externals.append((entry: service, identity: identity))
            } else if !isExternal, attributes != nil, builtin == nil {
                builtin = service
            } else {
                IOObjectRelease(service)
            }
        }

        var matched: io_service_t?
        if CGHelpers.isBuiltin(displayID) {
            matched = builtin
            builtin = nil
        } else {
            var candidates: [(id: CGDirectDisplayID, identity: DDCServiceMatcher.Identity)] = allDisplays
                .filter { !$0.isBuiltin && !$0.isVirtual }
                .map { info in
                    (
                        id: info.displayID,
                        identity: DDCServiceMatcher.Identity(
                            vendor: info.vendorID,
                            product: info.productID,
                            serial: info.serialNumber,
                            location: CGHelpers.ioDisplayLocation(for: info.displayID)
                        )
                    )
                }

            if !candidates.contains(where: { $0.id == displayID }) {
                candidates.append((
                    id: displayID,
                    identity: DDCServiceMatcher.Identity(
                        vendor: CGHelpers.vendorID(for: displayID),
                        product: CGHelpers.productID(for: displayID),
                        serial: CGHelpers.serialNumber(for: displayID),
                        location: CGHelpers.ioDisplayLocation(for: displayID)
                    )
                ))
            }

            let result = DDCServiceMatcher.match(
                services: externals.map { Optional($0.identity) },
                displays: candidates
            )
            if let index = result.byDisplayID[displayID], !result.ambiguous {
                matched = externals[index].entry
            }
        }

        if let builtin {
            IOObjectRelease(builtin)
        }
        for item in externals where item.entry != matched {
            IOObjectRelease(item.entry)
        }
        return matched
    }
}

/// Controls Apple Silicon `IOMobileFramebufferAP` `enableDither`; macOS resets it to `true` on restart, reconnect, and wake.
@MainActor
public final class DitherService {
    public static let shared = DitherService()

    private let settings: AppSettings
    private let hardware: DitherHardware
    private var pendingReapplyDeadlines: [UInt64] = []
    private var scheduledReapplyTask: Task<Void, Never>?
    private var scheduledDisplaysProvider: (@MainActor () -> [DisplayInfo])?

    public convenience init() {
        self.init(settings: .shared, hardware: IOKitDitherHardware.shared)
    }

    public init(settings: AppSettings, hardware: DitherHardware = IOKitDitherHardware.shared) {
        self.settings = settings
        self.hardware = hardware
    }

    /// Returns `nil` when unsupported (Intel, DisplayLink, or virtual displays).
    public func isDitheringEnabled(
        for display: DisplayInfo,
        among displays: [DisplayInfo]? = nil
    ) -> Bool? {
        guard !display.isVirtual else { return nil }
        return hardware.readDithering(
            for: display.displayID,
            among: displays ?? DisplayManager.shared.displays
        )
    }

    public func refreshDithering(
        for display: DisplayInfo,
        among displays: [DisplayInfo]? = nil
    ) {
        guard !display.isVirtual else {
            display.gpuDitheringEnabled = nil
            return
        }
        let pool = displays ?? DisplayManager.shared.displays
        guard let currentHardware = hardware.readDithering(for: display.displayID, among: pool) else {
            display.gpuDitheringEnabled = nil
            return
        }

        let desiredEnabled = !settings.isGPUDitheringDisabled(for: display.displayUUID)
        if !desiredEnabled && currentHardware {
            if hardware.writeDithering(false, for: display.displayID, among: pool) {
                display.gpuDitheringEnabled = false
            } else {
                display.gpuDitheringEnabled = currentHardware
            }
        } else {
            display.gpuDitheringEnabled = currentHardware
        }
    }

    @discardableResult
    public func setDithering(
        _ enabled: Bool,
        for display: DisplayInfo,
        among displays: [DisplayInfo]? = nil
    ) -> Bool {
        guard !display.isVirtual else { return false }
        let pool = displays ?? DisplayManager.shared.displays
        guard hardware.readDithering(for: display.displayID, among: pool) != nil else {
            display.gpuDitheringEnabled = nil
            return false
        }

        let ok = hardware.writeDithering(enabled, for: display.displayID, among: pool)
        guard ok else {
            display.gpuDitheringEnabled = hardware.readDithering(for: display.displayID, among: pool)
            return false
        }
        settings.setGPUDitheringDisabled(!enabled, for: display.displayUUID)
        display.gpuDitheringEnabled = enabled
        return true
    }

    public func reapply(for displays: [DisplayInfo], afterDelay delay: TimeInterval = 0) {
        let hasTargets = displays.contains {
            !$0.isVirtual && settings.isGPUDitheringDisabled(for: $0.displayUUID)
        }
        guard hasTargets else { return }
        scheduleReapply(
            using: {
                let live = DisplayManager.shared.displays
                return live.isEmpty ? displays : live
            },
            delays: [delay]
        )
    }

    public func scheduleReapply(
        using displaysProvider: @escaping @MainActor () -> [DisplayInfo],
        delays: [TimeInterval]
    ) {
        guard !delays.isEmpty else { return }

        let now = DispatchTime.now().uptimeNanoseconds
        let incoming = delays.map { now &+ UInt64(max(0, $0) * 1_000_000_000) }
        pendingReapplyDeadlines = DisplayColorModeService.mergeDeadlines(
            existing: pendingReapplyDeadlines,
            incoming: incoming,
            now: now
        )
        scheduledDisplaysProvider = displaysProvider

        scheduledReapplyTask?.cancel()
        scheduledReapplyTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                guard let nextDeadline = self.pendingReapplyDeadlines.first else { break }
                let currentNow = DispatchTime.now().uptimeNanoseconds
                if nextDeadline > currentNow {
                    do {
                        try await Task.sleep(nanoseconds: nextDeadline - currentNow)
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                self.pendingReapplyDeadlines.removeAll { $0 <= nextDeadline }

                let liveDisplays = self.scheduledDisplaysProvider?() ?? []
                for display in liveDisplays where !Task.isCancelled {
                    guard !display.isVirtual,
                          self.settings.isGPUDitheringDisabled(for: display.displayUUID) else {
                        continue
                    }
                    if self.hardware.writeDithering(false, for: display.displayID, among: liveDisplays) {
                        display.gpuDitheringEnabled = false
                    }
                }
            }
            if let self, !Task.isCancelled, self.pendingReapplyDeadlines.isEmpty {
                self.scheduledDisplaysProvider = nil
            }
        }
    }
}
