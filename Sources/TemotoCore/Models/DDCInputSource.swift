import Foundation

public struct DDCInputSource: Identifiable, Equatable, Hashable, Sendable {
    public static let vcpCode: UInt8 = 0x60

    public enum Category: String, Codable, Equatable, Hashable, Sendable {
        case displayPort
        case hdmi
        case usbC
        case dvi
        case vga
        case other
    }

    public let code: UInt16
    public let name: String
    public let category: Category

    public var id: UInt16 { code }

    public init(code: UInt16, name: String, category: Category = .other) {
        self.code = code
        self.name = name
        self.category = category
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
    // Vendor-specific USB-C / Thunderbolt codes outside base MCCS.
    public static let usbC = DDCInputSource(code: 0x1B, name: "USB-C", category: .usbC)
    public static let usbCAlt = DDCInputSource(code: 0x19, name: "USB-C (Alt)", category: .usbC)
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
        .hdmi1, .hdmi2, .hdmi3,
        .usbC, .usbCAlt, .usbC2, .usbCLG, .usbCLG2
    ]

    private static let catalogByCode: [UInt16: DDCInputSource] = {
        Dictionary(uniqueKeysWithValues: allKnownSources.map { ($0.code, $0) })
    }()

    public static func from(code: UInt16) -> DDCInputSource {
        if let known = catalogByCode[code] {
            return known
        }
        return DDCInputSource(
            code: code,
            name: String(format: "输入源 0x%02X", code),
            category: .other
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
        var idx = vcpStart

        while idx < chars.count, depth > 0 {
            let ch = chars[idx]
            idx += 1
            switch ch {
            case "(":
                let codeToken = String(token.suffix(2))
                token = ""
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
                token = ""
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
