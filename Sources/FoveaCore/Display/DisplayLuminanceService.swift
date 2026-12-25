import Foundation
import CoreGraphics
import IOKit
import os.log

private let _coreDisplayCreateInfoDictionary = privateSymbol(
    PrivateFramework.coreDisplay,
    "CoreDisplay_DisplayCreateInfoDictionary",
    as: (@convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?).self
)

public enum DisplayLuminanceService {
    public struct LuminanceMetrics: Equatable, Sendable {
        public let peakNits: Double?
        public let maxFrameAverageNits: Double?

        public init(peakNits: Double? = nil, maxFrameAverageNits: Double? = nil) {
            self.peakNits = peakNits
            self.maxFrameAverageNits = maxFrameAverageNits
        }
    }

    private static let plausibleNits: ClosedRange<Double> = 40.0...10_000.0

    private struct RegistryNode {
        let identity: DDCServiceMatcher.Identity?
        let metrics: LuminanceMetrics
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var nodes: [RegistryNode] = []
        var capturedAt: Date = .distantPast
        var onlineIDs: [CGDirectDisplayID] = []
    }

    private static let cache = Cache()

    public static func luminanceMetrics(displayID: CGDirectDisplayID, isBuiltin: Bool) -> LuminanceMetrics {
        let metrics = isBuiltin
            ? LuminanceMetrics(peakNits: builtinMaximumSDRNits(displayID: displayID))
            : externalLuminanceMetrics(displayID: displayID)
        if let nits = metrics.peakNits {
            if let avg = metrics.maxFrameAverageNits {
                FoveaLog.brightness.info(
                    "display \(displayID, privacy: .public): nominal peak \(Int(nits.rounded()), privacy: .public) nits, frame-avg \(Int(avg.rounded()), privacy: .public) nits"
                )
            } else {
                FoveaLog.brightness.info(
                    "display \(displayID, privacy: .public): nominal peak \(Int(nits.rounded()), privacy: .public) nits"
                )
            }
        }
        return metrics
    }

    public static func maximumSDRNits(displayID: CGDirectDisplayID, isBuiltin: Bool) -> Double? {
        luminanceMetrics(displayID: displayID, isBuiltin: isBuiltin).peakNits
    }

    public static func estimatedCurrentNits(
        brightnessPercent: Double,
        softwareDimmingFactor: Double = 1.0,
        effectiveMaxNits: Double
    ) -> Double {
        guard effectiveMaxNits.isFinite, effectiveMaxNits > 0 else { return 0 }
        let clampedBrightness = max(0.0, min(200.0, brightnessPercent))
        let clampedDimming = softwareDimmingFactor.isFinite ? max(0.0, min(1.0, softwareDimmingFactor)) : 1.0
        return (clampedBrightness / 100.0) * clampedDimming * effectiveMaxNits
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

    private static func externalLuminanceMetrics(displayID: CGDirectDisplayID) -> LuminanceMetrics {
        let nodes = registryNodes()
        guard !nodes.isEmpty else { return LuminanceMetrics() }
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
        guard let matchedIndex = result.byDisplayID[displayID] else { return LuminanceMetrics() }
        return nodes[matchedIndex].metrics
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
                let peakNits = parseMaximumNits(rawValue: numericValue(luminance?["Max"]))
                let avgNits = parseMaximumNits(rawValue: numericValue(luminance?["MaxFrameAverage"]))
                nodes.append(RegistryNode(
                    identity: identity,
                    metrics: LuminanceMetrics(peakNits: peakNits, maxFrameAverageNits: avgNits)
                ))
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
