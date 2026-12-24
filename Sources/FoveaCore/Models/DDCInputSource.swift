import Foundation

public struct CustomInputPort: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var code: UInt16
    public var label: String

    public var id: UInt16 { code }

    public init(code: UInt16, label: String) {
        self.code = code
        self.label = label
    }

    public var hexCodeString: String {
        if code <= 0xFF {
            return String(format: "0x%02X", code)
        }
        return String(format: "0x%04X", code)
    }

    /// Parses a VCP 0x60 code from hex (`0x1B`, `1B`, `0x0F`) or decimal (`27`).
    public static func parseCode(_ raw: String) -> UInt16? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let parsed: UInt16?
        if lower.hasPrefix("0x") {
            parsed = UInt16(lower.dropFirst(2), radix: 16)
        } else if lower.unicodeScalars.contains(where: { $0.value >= 97 && $0.value <= 102 }) {
            parsed = UInt16(lower, radix: 16)
        } else {
            parsed = UInt16(trimmed, radix: 10)
        }
        guard let code = parsed, code != 0 else { return nil }
        return code
    }
}

public enum DDCVendorPreset: String, Equatable, Sendable {
    case dell = "DEL"
    case lg = "GSM"
    case asus = "ACI"
    case asusAlt = "AUS"
    case aoc = "AOC"
    case benq = "BNQ"
    case samsung = "SAM"
    case xiaomi = "XMI"
    case viewSonic = "VSC"
    case hp = "HWP"
    case lenovo = "LEN"
    case acer = "ACR"
    case msi = "MSI"
    case gigabyte = "GBT"
    case generic = "GEN"

    /// Decodes a 16-bit EDID/EISA vendor number (e.g. `0x10AC`) into its 3-letter PnP code (`"DEL"`).
    public static func decodeEISACode(vendorID: UInt32) -> String? {
        let eisa = UInt16(vendorID & 0xFFFF)
        guard eisa != 0 else { return nil }
        let c1 = (eisa >> 10) & 0x1F
        let c2 = (eisa >> 5) & 0x1F
        let c3 = eisa & 0x1F
        guard (1...26).contains(c1), (1...26).contains(c2), (1...26).contains(c3) else {
            return nil
        }
        let scalars = [c1, c2, c3].compactMap { UnicodeScalar(Int($0) + 64) }
        guard scalars.count == 3 else { return nil }
        return String(String.UnicodeScalarView(scalars))
    }

    public static func from(vendorID: UInt32) -> DDCVendorPreset {
        guard let code = decodeEISACode(vendorID: vendorID) else { return .generic }
        return DDCVendorPreset(rawValue: code) ?? .generic
    }

    public static func defaultLabel(for code: UInt16, vendorID: UInt32 = 0) -> String {
        let vendor = from(vendorID: vendorID)
        switch code {
        case 0x01: return "VGA 1"
        case 0x02: return "VGA 2"
        case 0x03: return "DVI 1"
        case 0x04: return "DVI 2"
        case 0x0F: return "DisplayPort 1"
        case 0x10: return "DisplayPort 2"
        case 0x11: return "HDMI 1"
        case 0x12: return "HDMI 2"
        case 0x13: return "HDMI 3"
        case 0x14: return "HDMI 4"
        case 0x19:
            return (vendor == .benq || vendor == .lg) ? "USB-C" : "USB-C (Alt)"
        case 0x1A:
            return "USB-C 2"
        case 0x1B:
            return "USB-C"
        case 0x1C:
            return "USB-C 2"
        case 0xD0:
            return vendor == .lg ? "USB-C" : "USB-C (0xD0)"
        case 0xD1:
            return vendor == .lg ? "USB-C 2" : "USB-C (0xD1)"
        default:
            if code <= 0xFF {
                return String(format: "输入源 0x%02X", code)
            }
            return String(format: "输入源 0x%04X", code)
        }
    }

    public static func category(for code: UInt16) -> DDCInputSource.Category {
        switch code {
        case 0x01, 0x02: return .vga
        case 0x03, 0x04: return .dvi
        case 0x0F, 0x10: return .displayPort
        case 0x11, 0x12, 0x13, 0x14: return .hdmi
        case 0x19, 0x1A, 0x1B, 0x1C, 0xD0, 0xD1: return .usbC
        default: return .other
        }
    }

    /// Brand-specific VCP `0x60` fallback codes when a monitor omits DDC capabilities.
    public static func presetCodes(for vendorID: UInt32) -> [UInt16] {
        switch from(vendorID: vendorID) {
        case .benq:
            return [0x0F, 0x11, 0x12, 0x19]
        case .dell, .lg:
            return [0x0F, 0x11, 0x12, 0x1B]
        case .asus, .asusAlt, .aoc, .samsung, .xiaomi, .viewSonic, .msi, .gigabyte:
            return [0x0F, 0x10, 0x11, 0x12, 0x1B]
        case .hp, .lenovo, .acer, .generic:
            return [0x0F, 0x10, 0x11, 0x12, 0x13, 0x1B]
        }
    }

    public static func preferredUSBCCode(for vendorID: UInt32) -> UInt16 {
        switch from(vendorID: vendorID) {
        case .benq: return 0x19
        default: return 0x1B
        }
    }
}

public struct DDCInputSource: Identifiable, Equatable, Hashable, Sendable {
    public static let vcpCode: UInt8 = 0x60

    public enum Category: String, Codable, Equatable, Hashable, Sendable {
        case displayPort
        case hdmi
        case usbC
        case dvi
        case vga
        case other

        public var displayName: String? {
            switch self {
            case .displayPort: return "DisplayPort"
            case .hdmi: return "HDMI"
            case .usbC: return "USB-C"
            case .dvi: return "DVI"
            case .vga: return "VGA"
            case .other: return nil
            }
        }
    }

    public enum RevertReason: Equatable, Sendable {
        case noSignalOrFallback
        case unchanged
    }

    public enum SwitchVerificationOutcome: Equatable, Sendable {
        case confirmed(DDCInputSource)
        case reverted(actual: DDCInputSource, reason: RevertReason)
        case pending
    }

    public let code: UInt16
    public let name: String
    public let category: Category
    /// True when the label represents a detected active transport rather than a writable VCP 0x60 preset.
    public let isStatusOnly: Bool

    public var id: UInt16 { code }

    public init(code: UInt16, name: String, category: Category = .other, isStatusOnly: Bool = false) {
        self.code = code
        self.name = name
        self.category = category
        self.isStatusOnly = isStatusOnly
    }

    public static let vga1 = DDCInputSource(code: 0x01, name: "VGA 1", category: .vga)
    public static let vga2 = DDCInputSource(code: 0x02, name: "VGA 2", category: .vga)
    public static let dvi1 = DDCInputSource(code: 0x03, name: "DVI 1", category: .dvi)
    public static let dvi2 = DDCInputSource(code: 0x04, name: "DVI 2", category: .dvi)
    public static let displayPort1 = DDCInputSource(code: 0x0F, name: "DisplayPort 1", category: .displayPort)
    public static let displayPort2 = DDCInputSource(code: 0x10, name: "DisplayPort 2", category: .displayPort)
    public static let hdmi1 = DDCInputSource(code: 0x11, name: "HDMI 1", category: .hdmi)
    public static let hdmi2 = DDCInputSource(code: 0x12, name: "HDMI 2", category: .hdmi)
    public static let hdmi3 = DDCInputSource(code: 0x13, name: "HDMI 3", category: .hdmi)
    public static let hdmi4 = DDCInputSource(code: 0x14, name: "HDMI 4", category: .hdmi)
    // Vendor-specific USB-C / Thunderbolt codes outside base MCCS.
    public static let usbC = DDCInputSource(code: 0x1B, name: "USB-C", category: .usbC)
    public static let usbCAlt = DDCInputSource(code: 0x19, name: "USB-C (Alt)", category: .usbC)
    public static let usbCAlt2 = DDCInputSource(code: 0x1A, name: "USB-C 2", category: .usbC)
    public static let usbC2 = DDCInputSource(code: 0x1C, name: "USB-C 2", category: .usbC)
    public static let usbCLG = DDCInputSource(code: 0xD0, name: "USB-C (0xD0)", category: .usbC)
    public static let usbCLG2 = DDCInputSource(code: 0xD1, name: "USB-C (0xD1)", category: .usbC)

    /// Fallback inputs when a monitor exposes no DDC capabilities string.
    public static let standardSources: [DDCInputSource] = [
        .displayPort1,
        .displayPort2,
        .hdmi1,
        .hdmi2,
        .hdmi3,
        .usbC
    ]

    public static let allKnownSources: [DDCInputSource] = [
        .vga1, .vga2,
        .dvi1, .dvi2,
        .displayPort1, .displayPort2,
        .hdmi1, .hdmi2, .hdmi3, .hdmi4,
        .usbC, .usbCAlt, .usbCAlt2, .usbC2, .usbCLG, .usbCLG2
    ]

    private static let catalogByCode: [UInt16: DDCInputSource] = {
        Dictionary(uniqueKeysWithValues: allKnownSources.map { ($0.code, $0) })
    }()

    public static func from(code: UInt16, vendorID: UInt32 = 0) -> DDCInputSource {
        if vendorID != 0 {
            return DDCInputSource(
                code: code,
                name: DDCVendorPreset.defaultLabel(for: code, vendorID: vendorID),
                category: DDCVendorPreset.category(for: code)
            )
        }
        if let known = catalogByCode[code] {
            return known
        }
        let format = code > 0xFF ? "输入源 0x%04X" : "输入源 0x%02X"
        return DDCInputSource(
            code: code,
            name: String(format: format, code),
            category: DDCVendorPreset.category(for: code)
        )
    }

    /// Merges capabilities codes, EDID brand presets, custom ports, hidden preset exclusions, and active input.
    public static func resolveSelectableInputs(
        vendorID: UInt32,
        capabilityCodes: [UInt16],
        currentCode: UInt16?,
        customPorts: [CustomInputPort],
        hiddenCodes: Set<UInt16>
    ) -> [DDCInputSource] {
        let customByCode = Dictionary(customPorts.map { ($0.code, $0) }, uniquingKeysWith: { _, latest in latest })
        let baseCodes = capabilityCodes.isEmpty
            ? DDCVendorPreset.presetCodes(for: vendorID)
            : capabilityCodes

        var ordered: [DDCInputSource] = []
        var seen = Set<UInt16>()

        func appendCode(_ code: UInt16) {
            guard code != 0, seen.insert(code).inserted else { return }
            let customLabel = customByCode[code]?.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (customLabel?.isEmpty == false)
                ? customLabel!
                : DDCVendorPreset.defaultLabel(for: code, vendorID: vendorID)
            ordered.append(
                DDCInputSource(
                    code: code,
                    name: name,
                    category: DDCVendorPreset.category(for: code)
                )
            )
        }

        for code in baseCodes where !hiddenCodes.contains(code) || customByCode[code] != nil {
            appendCode(code)
        }

        if let currentCode, currentCode != 0, !seen.contains(currentCode) {
            let isKnownCategory = DDCVendorPreset.category(for: currentCode) != .other
            let isCustom = customByCode[currentCode] != nil
            // Do not pollute capability-backed menus with non-standard scaler readback codes (e.g. MStar 0x06/0x08).
            if capabilityCodes.isEmpty || isKnownCategory || isCustom {
                appendCode(currentCode)
            }
        }

        for port in customPorts where !seen.contains(port.code) {
            appendCode(port.code)
        }

        return ordered
    }

    /// Maps an IORegistry `Transport` downstream/upstream label (`"HDMI"`, `"DP"`, etc.) to an input category.
    public static func category(fromTransportName raw: String) -> Category? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        if normalized.contains("hdmi") {
            return .hdmi
        }
        if normalized == "dp" || normalized == "edp" || normalized.contains("displayport") {
            return .displayPort
        }
        if normalized.contains("usb-c") || normalized.contains("usbc")
            || normalized.contains("type-c") || normalized.contains("typec")
            || normalized.contains("thunderbolt") {
            return .usbC
        }
        if normalized.contains("dvi") {
            return .dvi
        }
        if normalized.contains("vga") {
            return .vga
        }
        return nil
    }

    /// Extracts the 1-based HDMI port index (`1...4`) from the CEA-861 HDMI VSDB (`OUI 00-0C-03`)
    /// CEC Physical Address in a monitor's EDID, or `nil` for DisplayPort/non-HDMI EDIDs.
    public static func parseEDIDHDMIPortIndex(from edid: Data) -> Int? {
        let bytes = [UInt8](edid)
        guard bytes.count >= 256 else { return nil }
        let blockCount = bytes.count / 128

        for blockIndex in 1..<blockCount {
            let base = blockIndex * 128
            guard bytes[base] == 0x02, bytes[base + 1] >= 0x03 else { continue }
            let dtdOffset = Int(bytes[base + 2])
            guard dtdOffset >= 4, dtdOffset <= 127 else { continue }

            var offset = base + 4
            let limit = base + dtdOffset
            while offset < limit {
                let header = bytes[offset]
                let tag = (header >> 5) & 0x07
                let length = Int(header & 0x1F)
                let payloadStart = offset + 1
                let payloadEnd = payloadStart + length
                guard payloadEnd <= limit else { break }

                if tag == 3,
                   length >= 5,
                   bytes[payloadStart] == 0x03,
                   bytes[payloadStart + 1] == 0x0C,
                   bytes[payloadStart + 2] == 0x00 {
                    let topPort = Int((bytes[payloadStart + 3] >> 4) & 0x0F)
                    if (1...4).contains(topPort) {
                        return topPort
                    }
                }
                offset = payloadEnd
            }
        }
        return nil
    }

    /// Resolves a raw VCP `0x60` readback into a displayable input source, using macOS transport info
    /// and EDID HDMI physical address when monitor firmware returns non-MCCS internal values (e.g. MStar `0x06`/`0x08`).
    public static func resolveCurrentInput(
        rawCode: UInt16,
        selectableInputs: [DDCInputSource],
        vendorID: UInt32 = 0,
        transportCategory: Category? = nil,
        hdmiPortIndex: Int? = nil
    ) -> DDCInputSource {
        if let exact = selectableInputs.first(where: { $0.code == rawCode }) {
            return exact
        }
        if DDCVendorPreset.category(for: rawCode) != .other {
            return from(code: rawCode, vendorID: vendorID)
        }
        if let transportCategory, transportCategory != .other {
            let sameCategory = selectableInputs.filter { $0.category == transportCategory }
            if transportCategory == .hdmi, let hdmiPortIndex, (1...4).contains(hdmiPortIndex) {
                let standardCode = UInt16(0x10 + hdmiPortIndex)
                if let exactHDMI = selectableInputs.first(where: { $0.code == standardCode }) {
                    return exactHDMI
                }
                if hdmiPortIndex <= sameCategory.count {
                    return sameCategory[hdmiPortIndex - 1]
                }
            }
            if sameCategory.count == 1 {
                return sameCategory[0]
            }
            if let transportName = transportCategory.displayName {
                return DDCInputSource(
                    code: rawCode,
                    name: "\(transportName)（当前）",
                    category: transportCategory,
                    isStatusOnly: true
                )
            }
        }
        return DDCInputSource(
            code: rawCode,
            name: DDCVendorPreset.defaultLabel(for: rawCode, vendorID: vendorID),
            category: .other,
            isStatusOnly: !selectableInputs.isEmpty
        )
    }

    /// Evaluates a post-switch VCP `0x60` readback to distinguish confirmed switches from monitor fallbacks.
    public static func evaluateSwitchVerification(
        requested: DDCInputSource,
        previousRawCode: UInt16?,
        observedRawCode: UInt16?,
        selectableInputs: [DDCInputSource],
        vendorID: UInt32 = 0,
        transportCategory: Category? = nil,
        hdmiPortIndex: Int? = nil
    ) -> SwitchVerificationOutcome {
        guard let observedRawCode, observedRawCode != 0 else {
            return .pending
        }

        let resolved = resolveCurrentInput(
            rawCode: observedRawCode,
            selectableInputs: selectableInputs,
            vendorID: vendorID,
            transportCategory: transportCategory,
            hdmiPortIndex: hdmiPortIndex
        )

        if observedRawCode == requested.code {
            return .confirmed(resolved)
        }

        let categoryMismatch = requested.category != .other
            && resolved.category != .other
            && requested.category != resolved.category
        let knownPortMismatch = !resolved.isStatusOnly && requested.code != resolved.code

        if let previousRawCode {
            if observedRawCode == previousRawCode {
                return .reverted(
                    actual: resolved,
                    reason: (categoryMismatch || knownPortMismatch) ? .noSignalOrFallback : .unchanged
                )
            }
            if categoryMismatch || knownPortMismatch {
                return .reverted(actual: resolved, reason: .noSignalOrFallback)
            }
            return .confirmed(resolved)
        }

        return .reverted(
            actual: resolved,
            reason: (categoryMismatch || knownPortMismatch) ? .noSignalOrFallback : .unchanged
        )
    }

    /// Extracts the low byte; some monitors set vendor flags in the high byte of VCP `0x60` replies.
    public static func currentCode(fromReply rawValue: UInt16) -> UInt16 {
        rawValue & 0xFF
    }

    /// Extracts VCP `0x60` input codes from a DDC/CI capabilities string.
    public static func parseCapabilities(_ capabilities: String) -> [DDCInputSource]? {
        let chars = Array(capabilities.uppercased())
        guard let vcpStart = findVCPListStart(in: chars) else { return nil }

        var depth = 1
        var token = ""
        var lastToken = ""
        var idx = vcpStart

        while idx < chars.count, depth > 0 {
            let ch = chars[idx]
            idx += 1
            switch ch {
            case "(":
                let candidate = token.isEmpty ? lastToken : token
                let codeToken = String(candidate.suffix(2))
                token = ""
                lastToken = ""
                var inner = ""
                var innerDepth = 1
                while idx < chars.count {
                    let next = chars[idx]
                    idx += 1
                    if next == "(" {
                        innerDepth += 1
                    } else if next == ")" {
                        innerDepth -= 1
                        if innerDepth == 0 { break }
                    }
                    inner.append(next)
                }
                if codeToken == "60" {
                    let codes = parseHexByteList(inner)
                    return codes.map { from(code: $0) }
                }
            case ")":
                depth -= 1
            case " ", "\t", "\n", "\r":
                if !token.isEmpty {
                    lastToken = token
                    token = ""
                }
            default:
                token.append(ch)
            }
        }
        return nil
    }

    /// Accepts names (`"HDMI 1"`, `"dp2"`, `"usb-c"`), decimal, or `0x`-prefixed hex.
    public static func parse(text: String) -> DDCInputSource? {
        let normalized = text.lowercased().filter { !" -_".contains($0) }
        guard !normalized.isEmpty else { return nil }
        if let aliasCode = textAliases[normalized] {
            return from(code: aliasCode)
        }
        let parsed: UInt16?
        if normalized.hasPrefix("0x") {
            parsed = UInt16(normalized.dropFirst(2), radix: 16)
        } else {
            parsed = UInt16(normalized)
        }
        guard let code = parsed, code != 0 else { return nil }
        return from(code: code)
    }

    private static let textAliases: [String: UInt16] = [
        "vga": 0x01, "vga1": 0x01, "vga2": 0x02,
        "dvi": 0x03, "dvi1": 0x03, "dvi2": 0x04,
        "dp": 0x0F, "dp1": 0x0F, "displayport": 0x0F, "displayport1": 0x0F,
        "dp2": 0x10, "displayport2": 0x10,
        "hdmi": 0x11, "hdmi1": 0x11,
        "hdmi2": 0x12,
        "hdmi3": 0x13,
        "hdmi4": 0x14,
        "usbc": 0x1B, "typec": 0x1B, "usbc1": 0x1B,
        "usbc2": 0x1C, "usbcalt": 0x19
    ]

    private static func findVCPListStart(in chars: [Character]) -> Int? {
        let marker: [Character] = ["V", "C", "P", "("]
        guard chars.count >= marker.count else { return nil }
        for i in 0...(chars.count - marker.count) {
            if Array(chars[i..<(i + marker.count)]) == marker {
                if i > 0, chars[i - 1].isLetter { continue }
                return i + marker.count
            }
        }
        return nil
    }

    private static func parseHexByteList(_ text: String) -> [UInt16] {
        var result: [UInt16] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            let digits = Array(word)
            guard digits.count >= 2, digits.count.isMultiple(of: 2) else { continue }
            for i in stride(from: 0, to: digits.count, by: 2) {
                if let value = UInt16(String(digits[i...(i + 1)]), radix: 16),
                   value != 0,
                   !result.contains(value) {
                    result.append(value)
                }
            }
        }
        return result
    }
}
