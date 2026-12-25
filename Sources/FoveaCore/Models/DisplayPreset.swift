import Foundation

public enum PresetCaptureAttribute: String, CaseIterable, Codable, Hashable, Sendable {
    case resolution
    case brightness
    case arrangement
    case hdr
    case colorProfile
    case rotation
    case nightShift

    public var label: String {
        switch self {
        case .resolution: return FoveaL10n.tr("preset.attr.resolution", default: "分辨率与刷新率")
        case .brightness: return FoveaL10n.tr("preset.attr.brightness", default: "亮度与调光")
        case .arrangement: return FoveaL10n.tr("preset.attr.arrangement", default: "多屏排布坐标")
        case .hdr: return FoveaL10n.tr("preset.attr.hdr", default: "HDR 开关")
        case .colorProfile: return FoveaL10n.tr("preset.attr.color_profile", default: "色彩描述与参考预设")
        case .rotation: return FoveaL10n.tr("preset.attr.rotation", default: "屏幕旋转")
        case .nightShift: return FoveaL10n.tr("preset.attr.night_shift", default: "系统夜览")
        }
    }

    public static let defaultAll: Set<PresetCaptureAttribute> = Set(allCases)
}

public struct DisplayPresetEntry: Codable, Equatable, Sendable {
    public let displayUUID: String
    public var displayName: String
    public var width: Int?
    public var height: Int?
    public var refreshRate: Double?
    public var isHiDPI: Bool?
    public var brightness: Int?
    public var softwareDimmingFactor: Double?
    public var originX: Int?
    public var originY: Int?
    public var hdrEnabled: Bool?
    public var colorProfilePath: String?
    public var referencePresetIndex: Int?
    public var rotation: DisplayRotation?

    public init(
        displayUUID: String,
        displayName: String,
        width: Int? = nil,
        height: Int? = nil,
        refreshRate: Double? = nil,
        isHiDPI: Bool? = nil,
        brightness: Int? = nil,
        softwareDimmingFactor: Double? = nil,
        originX: Int? = nil,
        originY: Int? = nil,
        hdrEnabled: Bool? = nil,
        colorProfilePath: String? = nil,
        referencePresetIndex: Int? = nil,
        rotation: DisplayRotation? = nil
    ) {
        self.displayUUID = displayUUID
        self.displayName = displayName
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.isHiDPI = isHiDPI
        self.brightness = brightness
        self.softwareDimmingFactor = softwareDimmingFactor
        self.originX = originX
        self.originY = originY
        self.hdrEnabled = hdrEnabled
        self.colorProfilePath = colorProfilePath
        self.referencePresetIndex = referencePresetIndex
        self.rotation = rotation
    }
}

public struct DisplayPreset: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var iconName: String
    public var capture: Set<PresetCaptureAttribute>
    public var entries: [DisplayPresetEntry]
    public var nightShiftEnabled: Bool?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        iconName: String = "display.2",
        capture: Set<PresetCaptureAttribute> = PresetCaptureAttribute.defaultAll,
        entries: [DisplayPresetEntry],
        nightShiftEnabled: Bool? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmed.isEmpty ? FoveaL10n.tr("preset.unnamed", default: "未命名预设") : trimmed
        self.iconName = iconName.isEmpty ? "display.2" : iconName
        self.capture = capture.isEmpty ? PresetCaptureAttribute.defaultAll : capture
        self.entries = entries
        self.nightShiftEnabled = nightShiftEnabled
        self.createdAt = createdAt
    }

    /// Merges `currentEntries` by display UUID while retaining entries for unplugged displays.
    public func updatedEntries(with currentEntries: [DisplayPresetEntry]) -> [DisplayPresetEntry] {
        var byUUID: [String: DisplayPresetEntry] = [:]
        var order: [String] = []
        for existing in entries {
            byUUID[existing.displayUUID] = existing
            order.append(existing.displayUUID)
        }
        for incoming in currentEntries {
            if byUUID[incoming.displayUUID] == nil {
                order.append(incoming.displayUUID)
            }
            byUUID[incoming.displayUUID] = incoming
        }
        return order.compactMap { byUUID[$0] }
    }
}

public enum DisplayPresetStore {
    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("Fovea", isDirectory: true)
            .appendingPathComponent("presets.json")
    }

    public static func load(from url: URL = defaultFileURL) -> [DisplayPreset] {
        guard let data = try? Data(contentsOf: url) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([DisplayPreset].self, from: data) {
            return decoded
        }

        let backupURL = url.appendingPathExtension("bad")
        try? data.write(to: backupURL, options: .atomic)

        guard let rawArray = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            return []
        }
        var recovered: [DisplayPreset] = []
        for item in rawArray {
            guard JSONSerialization.isValidJSONObject(item),
                  let itemData = try? JSONSerialization.data(withJSONObject: item),
                  let preset = try? decoder.decode(DisplayPreset.self, from: itemData) else {
                continue
            }
            recovered.append(preset)
        }
        return recovered
    }

    @discardableResult
    public static func save(_ presets: [DisplayPreset], to url: URL = defaultFileURL) -> Bool {
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(presets)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            FoveaLog.display.error("Failed to save presets: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
