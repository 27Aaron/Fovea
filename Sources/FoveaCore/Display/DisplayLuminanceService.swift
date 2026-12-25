import Foundation
import CoreGraphics
import IOKit
import os.log

private let _coreDisplayCreateInfoDictionary = privateSymbol(
    PrivateFramework.coreDisplay,
    "CoreDisplay_DisplayCreateInfoDictionary",
    as: (@convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?).self
)

/// Discovers each display's nominal SDR peak luminance (in nits) so combined and auto brightness
/// can align built-in Apple panels and external DDC monitors on a shared physical luminance scale.
public enum DisplayLuminanceService {
    private static let plausibleNits: ClosedRange<Double> = 40.0...10_000.0

    private struct RegistryNode {
        let identity: DDCServiceMatcher.Identity?
        let nits: Double?
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var nodes: [RegistryNode] = []
        var capturedAt: Date = .distantPast
        var onlineIDs: [CGDirectDisplayID] = []
    }

    private static let cache = Cache()

    public static func maximumSDRNits(displayID: CGDirectDisplayID, isBuiltin: Bool) -> Double? {
        let nits = isBuiltin
            ? builtinMaximumSDRNits(displayID: displayID)
            : externalMaximumNits(displayID: displayID)
        if let nits {
            FoveaLog.brightness.info(
                "display \(displayID, privacy: .public): nominal peak \(Int(nits.rounded()), privacy: .public) nits"
            )
        }
        return nits
    }

    public static func parseMaximumNits(rawValue: Double?) -> Double? {
        guard let raw = rawValue, raw.isFinite, raw > 0 else { return nil }
        // IORegistry DisplayAttributes.Luminance.Max is often encoded as unsigned 16.16 fixed point.
        let nits = raw > 10_000.0 ? raw / 65_536.0 : raw
        return plausibleNits.contains(nits) ? nits : nil
    }

    private static func builtinMaximumSDRNits(displayID: CGDirectDisplayID) -> Double? {
        guard let dict = _coreDisplayCreateInfoDictionary?(displayID)?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        for key in ["NonReferencePeakSDRLuminance", "ReferencePeakSDRLuminance"] {
            if let value = numericValue(dict[key]), plausibleNits.contains(value) {
                return value
            }
        }
        return nil
    }

    private static func externalMaximumNits(displayID: CGDirectDisplayID) -> Double? {
        let nodes = registryNodes()
        guard !nodes.isEmpty else { return nil }
        let externals = CGHelpers.onlineDisplays()
            .filter { !CGHelpers.isBuiltin($0) }
            .map { id in
                (
                    id: id,
                    identity: DDCServiceMatcher.Identity(
                        vendor: CGHelpers.vendorID(for: id),
                        product: CGHelpers.productID(for: id),
                        serial: CGHelpers.serialNumber(for: id),
                        location: CGHelpers.ioDisplayLocation(for: id)
                    )
                )
            }
        let result = DDCServiceMatcher.match(services: nodes.map(\.identity), displays: externals)
        guard let matchedIndex = result.byDisplayID[displayID] else { return nil }
        return nodes[matchedIndex].nits
    }

    private static func registryNodes() -> [RegistryNode] {
        cache.lock.lock()
        defer { cache.lock.unlock() }

        let online = CGHelpers.onlineDisplays()
        if online == cache.onlineIDs, Date().timeIntervalSince(cache.capturedAt) < 5.0 {
            return cache.nodes
        }
        cache.onlineIDs = online

        var nodes: [RegistryNode] = []
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }

        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(
            root,
            kIOServicePlane,
            IOOptionBits(kIORegistryIterateRecursively),
            &iterator
        ) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var entry = IOIteratorNext(iterator)
        while entry != IO_OBJECT_NULL {
            if let attributes = IORegistryEntryCreateCFProperty(
                entry,
                "DisplayAttributes" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any],
               let product = attributes["ProductAttributes"] as? [String: Any] {
                var pathBuf = [CChar](repeating: 0, count: 1024)
                let path: String? = IORegistryEntryGetPath(entry, kIOServicePlane, &pathBuf) == KERN_SUCCESS
                    ? String(cString: pathBuf)
                    : nil
                let identity = DDCServiceMatcher.extractIdentity(from: product, location: path)
                let luminance = attributes["Luminance"] as? [String: Any]
                let nits = parseMaximumNits(rawValue: numericValue(luminance?["Max"]))
                nodes.append(RegistryNode(identity: identity, nits: nits))
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }

        cache.nodes = nodes
        cache.capturedAt = Date()
        return nodes
    }

    private static func numericValue(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }
}
