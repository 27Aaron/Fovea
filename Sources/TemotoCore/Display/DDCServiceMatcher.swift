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

    /// Matches by IORegistry location, then `(vendor, product, serial)`, then `(vendor, product)`, then display-ID order.
    public static func match(
        services: [Identity?],
        displays: [(id: CGDirectDisplayID, identity: Identity)]
    ) -> MatchResult {
        var serviceByDisplayID: [CGDirectDisplayID: Int] = [:]
        var usedDisplays = Set<CGDirectDisplayID>()
        var unmatchedServiceIndices: [Int] = []

        for index in services.indices {
            guard let serviceIdentity = services[index] else {
                unmatchedServiceIndices.append(index)
                continue
            }

            let byLocation = displays.first { candidate in
                guard !usedDisplays.contains(candidate.id),
                      let svcLoc = serviceIdentity.location, !svcLoc.isEmpty,
                      let dispLoc = candidate.identity.location, !dispLoc.isEmpty
                else { return false }
                return svcLoc == dispLoc
            }

            let byExactSerial = byLocation ?? displays.first { candidate in
                !usedDisplays.contains(candidate.id)
                    && serviceIdentity.serial != 0
                    && candidate.identity.serial != 0
                    && candidate.identity.vendor == serviceIdentity.vendor
                    && candidate.identity.product == serviceIdentity.product
                    && candidate.identity.serial == serviceIdentity.serial
            }

            let byVendorProduct = byExactSerial ?? displays.first { candidate in
                !usedDisplays.contains(candidate.id)
                    && candidate.identity.vendor == serviceIdentity.vendor
                    && candidate.identity.product == serviceIdentity.product
            }

            if let matched = byVendorProduct {
                serviceByDisplayID[matched.id] = index
                usedDisplays.insert(matched.id)
            } else {
                unmatchedServiceIndices.append(index)
            }
        }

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

        guard let vendor = parseUInt32(productAttributes["LegacyManufacturerID"]),
              let product = parseUInt32(productAttributes["ProductID"]) else {
            return nil
        }
        let serial = parseUInt32(productAttributes["SerialNumber"]) ?? 0
        return Identity(vendor: vendor, product: product, serial: serial, location: location)
    }
}
