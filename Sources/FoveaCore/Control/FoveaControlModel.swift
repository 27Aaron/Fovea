import Foundation
import CoreGraphics

public enum FoveaControlSocketPath {
    /// macOS `sockaddr_un.sun_path` holds 104 bytes including the NUL terminator.
    public static let maxSunPathBytes = 103

    public static var defaultPath: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let preferred = appSupport
            .appendingPathComponent("Fovea", isDirectory: true)
            .appendingPathComponent("control.sock")
            .path
        if preferred.utf8.count <= maxSunPathBytes {
            return preferred
        }
        return "/tmp/fovea-\(geteuid()).sock"
    }
}

public enum FoveaControlSanitizer {
    /// Removes ANSI CSI/OSC escape sequences and unsafe C0/DEL control bytes for safe terminal rendering.
    public static func stripTerminalEscapes(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if scalar.value == 0x1B {
                i += 1
                if i < scalars.count {
                    let next = scalars[i].value
                    if next == 0x5B { // CSI: ESC [ ... final byte 0x40..0x7E
                        i += 1
                        while i < scalars.count {
                            let v = scalars[i].value
                            i += 1
                            if v >= 0x40 && v <= 0x7E { break }
                        }
                        continue
                    } else if next == 0x5D { // OSC: ESC ] ... BEL or ST (ESC \)
                        i += 1
                        while i < scalars.count {
                            let v = scalars[i].value
                            if v == 0x07 {
                                i += 1
                                break
                            }
                            if v == 0x1B && i + 1 < scalars.count && scalars[i + 1].value == 0x5C {
                                i += 2
                                break
                            }
                            i += 1
                        }
                        continue
                    }
                }
                continue
            }
            if scalar.value < 0x20 && scalar.value != 0x09 && scalar.value != 0x0A {
                i += 1
                continue
            }
            if scalar.value == 0x7F || (scalar.value >= 0x80 && scalar.value <= 0x9F) {
                i += 1
                continue
            }
            result.unicodeScalars.append(scalar)
            i += 1
        }
        return result
    }
}

public struct FoveaControlRequest: Codable, Equatable, Sendable {
    public let command: String
    public let display: String?
    public let value: String?
    public let flag: Bool?
    public let intValue: Int?
    public let width: Int?
    public let height: Int?
    public let refreshRate: Double?

    public init(
        command: String,
        display: String? = nil,
        value: String? = nil,
        flag: Bool? = nil,
        intValue: Int? = nil,
        width: Int? = nil,
        height: Int? = nil,
        refreshRate: Double? = nil
    ) {
        self.command = command
        self.display = display
        self.value = value
        self.flag = flag
        self.intValue = intValue
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
    }
}

public struct FoveaDisplaySnapshot: Codable, Equatable, Sendable {
    public let displayID: UInt32
    public let uuid: String
    public let name: String
    public let isBuiltin: Bool
    public let isMain: Bool
    public let isVirtual: Bool
    public let brightness: Int
    public let maxBrightness: Int
    public let brightnessMode: String
    public let volume: Int
    public let isMuted: Bool
    public let volumeSupported: Bool
    public let hdrSupported: Bool
    public let hdrEnabled: Bool
    public let extraBrightnessEnabled: Bool
    public let rotation: Int
    public let width: Int
    public let height: Int
    public let refreshRate: Double
    public let isHiDPI: Bool
    public let inputCode: UInt16?
    public let inputName: String?

    public init(
        displayID: UInt32,
        uuid: String,
        name: String,
        isBuiltin: Bool,
        isMain: Bool,
        isVirtual: Bool,
        brightness: Int,
        maxBrightness: Int,
        brightnessMode: String,
        volume: Int,
        isMuted: Bool,
        volumeSupported: Bool,
        hdrSupported: Bool,
        hdrEnabled: Bool,
        extraBrightnessEnabled: Bool,
        rotation: Int,
        width: Int,
        height: Int,
        refreshRate: Double,
        isHiDPI: Bool,
        inputCode: UInt16?,
        inputName: String?
    ) {
        self.displayID = displayID
        self.uuid = uuid
        self.name = name
        self.isBuiltin = isBuiltin
        self.isMain = isMain
        self.isVirtual = isVirtual
        self.brightness = brightness
        self.maxBrightness = maxBrightness
        self.brightnessMode = brightnessMode
        self.volume = volume
        self.isMuted = isMuted
        self.volumeSupported = volumeSupported
        self.hdrSupported = hdrSupported
        self.hdrEnabled = hdrEnabled
        self.extraBrightnessEnabled = extraBrightnessEnabled
        self.rotation = rotation
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.isHiDPI = isHiDPI
        self.inputCode = inputCode
        self.inputName = inputName
    }
}

public struct FoveaPresetSnapshot: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let displayCount: Int
    public let isActive: Bool

    public init(id: String, name: String, displayCount: Int, isActive: Bool) {
        self.id = id
        self.name = name
        self.displayCount = displayCount
        self.isActive = isActive
    }
}

public struct FoveaVirtualDisplaySnapshot: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let width: Int
    public let height: Int
    public let refreshRate: Double
    public let isRunning: Bool

    public init(id: String, name: String, width: Int, height: Int, refreshRate: Double, isRunning: Bool) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.isRunning = isRunning
    }
}

public struct FoveaInputSnapshot: Codable, Equatable, Sendable {
    public let code: UInt16
    public let hexCode: String
    public let name: String
    public let isCurrent: Bool

    public init(code: UInt16, hexCode: String, name: String, isCurrent: Bool) {
        self.code = code
        self.hexCode = hexCode
        self.name = name
        self.isCurrent = isCurrent
    }
}

public struct FoveaSystemToolsSnapshot: Codable, Equatable, Sendable {
    public let darkMode: Bool
    public let nightShift: Bool
    public let nightShiftAvailable: Bool
    public let trueTone: Bool
    public let trueToneAvailable: Bool
    public let keepAwake: Bool
    public let keepAwakeDuration: String

    public init(
        darkMode: Bool,
        nightShift: Bool,
        nightShiftAvailable: Bool,
        trueTone: Bool,
        trueToneAvailable: Bool,
        keepAwake: Bool,
        keepAwakeDuration: String
    ) {
        self.darkMode = darkMode
        self.nightShift = nightShift
        self.nightShiftAvailable = nightShiftAvailable
        self.trueTone = trueTone
        self.trueToneAvailable = trueToneAvailable
        self.keepAwake = keepAwake
        self.keepAwakeDuration = keepAwakeDuration
    }
}

public struct FoveaControlResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let message: String?
    public let error: String?
    public let displays: [FoveaDisplaySnapshot]?
    public let presets: [FoveaPresetSnapshot]?
    public let virtualDisplays: [FoveaVirtualDisplaySnapshot]?
    public let inputs: [FoveaInputSnapshot]?
    public let tools: FoveaSystemToolsSnapshot?

    public init(
        ok: Bool,
        message: String? = nil,
        error: String? = nil,
        displays: [FoveaDisplaySnapshot]? = nil,
        presets: [FoveaPresetSnapshot]? = nil,
        virtualDisplays: [FoveaVirtualDisplaySnapshot]? = nil,
        inputs: [FoveaInputSnapshot]? = nil,
        tools: FoveaSystemToolsSnapshot? = nil
    ) {
        self.ok = ok
        self.message = message
        self.error = error
        self.displays = displays
        self.presets = presets
        self.virtualDisplays = virtualDisplays
        self.inputs = inputs
        self.tools = tools
    }

    public static func success(_ message: String? = nil) -> FoveaControlResponse {
        FoveaControlResponse(ok: true, message: message)
    }

    public static func failure(_ error: String) -> FoveaControlResponse {
        FoveaControlResponse(ok: false, error: error)
    }
}

public enum FoveaControlDisplaySelector {
    public struct Item: Equatable, Sendable {
        public let displayID: UInt32
        public let uuid: String
        public let name: String
        public let isBuiltin: Bool
        public let isMain: Bool

        public init(displayID: UInt32, uuid: String, name: String, isBuiltin: Bool, isMain: Bool) {
            self.displayID = displayID
            self.uuid = uuid
            self.name = name
            self.isBuiltin = isBuiltin
            self.isMain = isMain
        }
    }

    public static func resolve(
        query: String?,
        items: [Item],
        cursorDisplayID: UInt32? = nil
    ) -> [Item] {
        guard !items.isEmpty else { return [] }
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare("cursor") == .orderedSame {
            if let cursorDisplayID, let match = items.first(where: { $0.displayID == cursorDisplayID }) {
                return [match]
            }
            if let main = items.first(where: \.isMain) {
                return [main]
            }
            return [items[0]]
        }

        let lower = trimmed.lowercased()
        if lower == "all" {
            return items
        }
        if lower == "external" {
            return items.filter { !$0.isBuiltin }
        }
        if lower == "builtin" || lower == "internal" {
            return items.filter(\.isBuiltin)
        }
        if lower == "main" {
            return items.first(where: \.isMain).map { [$0] } ?? []
        }

        if let numericID = UInt32(trimmed), let exactID = items.first(where: { $0.displayID == numericID }) {
            return [exactID]
        }
        if let exactUUID = items.first(where: { $0.uuid.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return [exactUUID]
        }
        if let exactName = items.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return [exactName]
        }
        if let partialName = items.first(where: { $0.name.localizedCaseInsensitiveContains(trimmed) }) {
            return [partialName]
        }
        if let index = Int(trimmed), index >= 1, index <= items.count {
            return [items[index - 1]]
        }
        return []
    }
}
