import Foundation
import CoreGraphics
import IOKit

/// Controls Apple Silicon `IOMobileFramebufferAP` `enableDither`; macOS resets it to `true` on restart, reconnect, and wake.
@MainActor
public final class DitherService {
    public static let shared = DitherService()

    private static let enableDitherKey = "enableDither" as CFString
    private static let displayAttributesKey = "DisplayAttributes" as CFString
    private static let externalKey = "external" as CFString

    private let settings: AppSettings
    private var pendingReapplyDeadlines: [UInt64] = []
    private var scheduledReapplyTask: Task<Void, Never>?
    private var scheduledDisplaysProvider: (@MainActor () -> [DisplayInfo])?

    public convenience init() {
        self.init(settings: .shared)
    }

    public init(settings: AppSettings) {
        self.settings = settings
    }

    /// Returns `nil` when unsupported (Intel, DisplayLink, or virtual displays).
    public func isDitheringEnabled(
        for display: DisplayInfo,
        among displays: [DisplayInfo]? = nil
    ) -> Bool? {
        guard !display.isVirtual else { return nil }
        guard let entry = findFramebufferEntry(
            for: display.displayID,
            allDisplays: displays ?? DisplayManager.shared.displays
        ) else {
            return nil
        }
        defer { IOObjectRelease(entry) }
        return !settings.isGPUDitheringDisabled(for: display.displayUUID)
    }

    public func refreshDithering(
        for display: DisplayInfo,
        among displays: [DisplayInfo]? = nil
    ) {
        guard !display.isVirtual else {
            display.gpuDitheringEnabled = nil
            return
        }
        guard let entry = findFramebufferEntry(
            for: display.displayID,
            allDisplays: displays ?? DisplayManager.shared.displays
        ) else {
            display.gpuDitheringEnabled = nil
            return
        }
        defer { IOObjectRelease(entry) }

        let desiredEnabled = !settings.isGPUDitheringDisabled(for: display.displayUUID)
        if !desiredEnabled {
            writeDitherProperty(false, to: entry, displayID: display.displayID)
        }
        display.gpuDitheringEnabled = desiredEnabled
    }

    public func setDithering(
        _ enabled: Bool,
        for display: DisplayInfo,
        among displays: [DisplayInfo]? = nil
    ) {
        guard !display.isVirtual else { return }
        settings.setGPUDitheringDisabled(!enabled, for: display.displayUUID)

        guard let entry = findFramebufferEntry(
            for: display.displayID,
            allDisplays: displays ?? DisplayManager.shared.displays
        ) else {
            display.gpuDitheringEnabled = nil
            return
        }
        defer { IOObjectRelease(entry) }

        writeDitherProperty(enabled, to: entry, displayID: display.displayID)
        display.gpuDitheringEnabled = enabled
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
                    guard let entry = self.findFramebufferEntry(
                        for: display.displayID,
                        allDisplays: liveDisplays
                    ) else {
                        continue
                    }
                    defer { IOObjectRelease(entry) }
                    self.writeDitherProperty(false, to: entry, displayID: display.displayID)
                    display.gpuDitheringEnabled = false
                }
            }
        }
    }

    private func writeDitherProperty(_ enabled: Bool, to entry: io_service_t, displayID: CGDirectDisplayID) {
        let current = IORegistryEntryCreateCFProperty(
            entry,
            Self.enableDitherKey,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool

        guard current != enabled else { return }

        let result = IORegistryEntrySetCFProperty(
            entry,
            Self.enableDitherKey,
            enabled ? kCFBooleanTrue : kCFBooleanFalse
        )
        TemotoLog.hidpi.notice(
            "display \(displayID, privacy: .public): GPU dithering \(enabled ? "on" : "off", privacy: .public) (status=\(result, privacy: .public))"
        )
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
               let identity = DDCServiceMatcher.extractIdentity(from: productAttributes) {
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
                            serial: info.serialNumber
                        )
                    )
                }

            if !candidates.contains(where: { $0.id == displayID }) {
                candidates.append((
                    id: displayID,
                    identity: DDCServiceMatcher.Identity(
                        vendor: CGHelpers.vendorID(for: displayID),
                        product: CGHelpers.productID(for: displayID),
                        serial: CGHelpers.serialNumber(for: displayID)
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
