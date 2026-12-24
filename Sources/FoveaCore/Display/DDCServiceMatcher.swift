import Foundation
import CoreGraphics

/// Pairs IORegistry `IOAVService` entries with external displays. Preserve traversal order for both inputs.
public enum DDCServiceMatcher {
    public struct Identity: Equatable, Hashable, Sendable {
        public let vendor: UInt32
        public let product: UInt32
        public let serial: UInt32
        public let location: String?

        public init(
            vendor: UInt32,
            product: UInt32,
            serial: UInt32,
            location: String? = nil
        ) {
            self.vendor = vendor
            self.product = product
            self.serial = serial
            self.location = location
        }
    }

    public struct MatchResult: Equatable, Sendable {
        public let byDisplayID: [CGDirectDisplayID: Int]
        /// `true` when fallback pairing had to choose among multiple indistinguishable displays.
        public let ambiguous: Bool

        public init(byDisplayID: [CGDirectDisplayID: Int], ambiguous: Bool) {
            self.byDisplayID = byDisplayID
            self.ambiguous = ambiguous
        }
    }

    private static let displayUnitRegex = try? NSRegularExpression(
        pattern: #"(?:dispext|dcpext|disp|dcp)(\d+)"#,
        options: [.caseInsensitive]
    )

    public static func stripIOServicePrefix(_ raw: String) -> String {
        if raw.hasPrefix("IOService:") {
            return String(raw.dropFirst("IOService:".count))
        }
        return raw
    }

    /// Extracts the deepest Apple Silicon display pipeline unit token so `dispextN` pairs with `dcpextN`.
    public static func displayUnitToken(from path: String) -> String? {
        guard let regex = displayUnitRegex else { return nil }
        let lower = path.lowercased()
        let range = NSRange(lower.startIndex..<lower.endIndex, in: lower)
        let matches = regex.matches(in: lower, options: [], range: range)
        guard let deepest = matches.last,
              let fullRange = Range(deepest.range(at: 0), in: lower),
              let digitRange = Range(deepest.range(at: 1), in: lower) else {
            return nil
        }
        let token = String(lower[fullRange])
        let number = String(lower[digitRange])
        return token.contains("ext") ? "ext:\(number)" : "disp:\(number)"
    }

    /// Counts leading matching `/` segments between two IORegistry paths.
    public static func commonPrefixSegmentCount(_ lhs: String, _ rhs: String) -> Int {
        let segA = stripIOServicePrefix(lhs).split(separator: "/")
        let segB = stripIOServicePrefix(rhs).split(separator: "/")
        var count = 0
        for (a, b) in zip(segA, segB) {
            if a == b {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    private static func stripTrailingSlashes(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    /// Decodes a 3-letter EISA PNP manufacturer code (e.g. `"DEL"` -> `0x10AC`).
    public static func decodeEISA(manufacturerCode: String) -> UInt32? {
        let trimmed = manufacturerCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let bytes = Array(trimmed.utf8)
        guard bytes.count == 3, bytes.allSatisfy({ $0 >= 65 && $0 <= 90 }) else {
            return nil
        }
        return (UInt32(bytes[0] - 64) << 10)
            | (UInt32(bytes[1] - 64) << 5)
            | UInt32(bytes[2] - 64)
    }

    /// Matches by location containment, pipeline unit (`dispextN <-> dcpextN`), shared parent prefix,
    /// `(vendor, product, serial)`, `(vendor, product)`, then display-ID order.
    public static func match(
        services: [Identity?],
        displays: [(id: CGDirectDisplayID, identity: Identity)]
    ) -> MatchResult {
        var serviceByDisplayID: [CGDirectDisplayID: Int] = [:]
        var usedServices = Set<Int>()
        var usedDisplays = Set<CGDirectDisplayID>()

        func claim(serviceIndex: Int, displayID: CGDirectDisplayID) {
            serviceByDisplayID[displayID] = serviceIndex
            usedServices.insert(serviceIndex)
            usedDisplays.insert(displayID)
        }

        // Pass 1: exact or ancestor/descendant IORegistry location match on path-segment boundaries.
        for index in services.indices where !usedServices.contains(index) {
            guard let rawSvcLoc = services[index]?.location?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawSvcLoc.isEmpty else { continue }
            let svcLoc = stripTrailingSlashes(stripIOServicePrefix(rawSvcLoc))
            let matches = displays.filter { candidate in
                guard !usedDisplays.contains(candidate.id),
                      let rawDispLoc = candidate.identity.location?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawDispLoc.isEmpty else { return false }
                let dispLoc = stripTrailingSlashes(stripIOServicePrefix(rawDispLoc))
                return svcLoc == dispLoc
                    || svcLoc.hasPrefix(dispLoc + "/")
                    || dispLoc.hasPrefix(svcLoc + "/")
            }
            if matches.count == 1, let only = matches.first {
                claim(serviceIndex: index, displayID: only.id)
            }
        }

        // Pass 2: Apple Silicon pipeline unit token (`dispextN` <-> `dcpextN`).
        for index in services.indices where !usedServices.contains(index) {
            guard let svcLoc = services[index]?.location,
                  let svcUnit = displayUnitToken(from: svcLoc) else { continue }
            let matches = displays.filter { candidate in
                guard !usedDisplays.contains(candidate.id),
                      let dispLoc = candidate.identity.location else { return false }
                return displayUnitToken(from: dispLoc) == svcUnit
            }
            if matches.count == 1, let only = matches.first {
                claim(serviceIndex: index, displayID: only.id)
            } else if matches.count > 1 {
                let scored = matches.map { ($0, commonPrefixSegmentCount(svcLoc, $0.identity.location ?? "")) }
                if let bestScore = scored.map(\.1).max() {
                    let top = scored.filter { $0.1 == bestScore }
                    if top.count == 1, let only = top.first {
                        claim(serviceIndex: index, displayID: only.0.id)
                    }
                }
            }
        }

        // Pass 3: unique longest common parent subtree (>= 4 segments).
        for index in services.indices where !usedServices.contains(index) {
            guard let svcLoc = services[index]?.location, !svcLoc.isEmpty else { continue }
            let scored = displays.compactMap { candidate -> (CGDirectDisplayID, Int)? in
                guard !usedDisplays.contains(candidate.id),
                      let dispLoc = candidate.identity.location, !dispLoc.isEmpty else { return nil }
                return (candidate.id, commonPrefixSegmentCount(svcLoc, dispLoc))
            }
            if let bestScore = scored.map(\.1).max(), bestScore >= 4 {
                let top = scored.filter { $0.1 == bestScore }
                if top.count == 1, let only = top.first {
                    claim(serviceIndex: index, displayID: only.0)
                }
            }
        }

        // Pass 4: exact EDID `(vendor, product, serial)` with non-zero serial.
        for index in services.indices where !usedServices.contains(index) {
            guard let svc = services[index],
                  svc.vendor != 0, svc.product != 0, svc.serial != 0 else { continue }
            if let matched = displays.first(where: { candidate in
                !usedDisplays.contains(candidate.id)
                    && candidate.identity.vendor == svc.vendor
                    && candidate.identity.product == svc.product
                    && candidate.identity.serial == svc.serial
            }) {
                claim(serviceIndex: index, displayID: matched.id)
            }
        }

        // Pass 5: EDID `(vendor, product)` fallback.
        for index in services.indices where !usedServices.contains(index) {
            guard let svc = services[index], svc.vendor != 0, svc.product != 0 else { continue }
            if let matched = displays.first(where: { candidate in
                !usedDisplays.contains(candidate.id)
                    && candidate.identity.vendor == svc.vendor
                    && candidate.identity.product == svc.product
            }) {
                claim(serviceIndex: index, displayID: matched.id)
            }
        }

        // Pass 6: deterministic display-ID order fallback for remaining entries.
        let unmatchedServiceIndices = services.indices.filter { !usedServices.contains($0) }
        let leftoverDisplayIDs = displays.map(\.id)
            .filter { !usedDisplays.contains($0) }
            .sorted()

        for (offset, serviceIndex) in unmatchedServiceIndices.enumerated() where offset < leftoverDisplayIDs.count {
            serviceByDisplayID[leftoverDisplayIDs[offset]] = serviceIndex
        }

        let ambiguous = !unmatchedServiceIndices.isEmpty && leftoverDisplayIDs.count > 1
        return MatchResult(byDisplayID: serviceByDisplayID, ambiguous: ambiguous)
    }

    /// Parses IORegistry `ProductAttributes`, converting negative signed `Int` values as raw 32-bit patterns.
    public static func extractIdentity(
        from productAttributes: [String: Any],
        location: String? = nil
    ) -> Identity? {
        func parseUInt32(_ value: Any?) -> UInt32? {
            if let v = value as? UInt32 { return v }
            if let v = value as? Int { return UInt32(bitPattern: Int32(truncatingIfNeeded: v)) }
            if let v = value as? NSNumber { return v.uint32Value }
            return nil
        }

        let vendor = parseUInt32(productAttributes["LegacyManufacturerID"])
            ?? (productAttributes["ManufacturerID"] as? String).flatMap(decodeEISA(manufacturerCode:))
        guard let vendor,
              let product = parseUInt32(productAttributes["ProductID"]) else {
            return nil
        }
        let serial = parseUInt32(productAttributes["SerialNumber"]) ?? 0
        return Identity(vendor: vendor, product: product, serial: serial, location: location)
    }
}
