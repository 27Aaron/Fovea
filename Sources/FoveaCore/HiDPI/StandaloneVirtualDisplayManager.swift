import Foundation
import CoreGraphics
import CFoveaBridge
import os.log

public struct VirtualDisplayConfig: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var width: Int
    public var height: Int
    public var refreshRate: Double
    public var hiDPI: Bool
    public var autoCreate: Bool

    public static let availableRefreshRates: [Double] = [60, 90, 120, 144]

    public static let commonPresets: [(label: String, width: Int, height: Int)] = [
        ("1080p (1920×1080)", 1920, 1080),
        ("2K (2560×1440)", 2560, 1440),
        ("4K (3840×2160)", 3840, 2160),
        ("16:10 (2560×1600)", 2560, 1600),
        ("iPad 比例 (1366×1024)", 1366, 1024)
    ]

    public init(
        id: UUID = UUID(),
        name: String,
        width: Int,
        height: Int,
        refreshRate: Double = 60,
        hiDPI: Bool = true,
        autoCreate: Bool = false
    ) {
        self.id = id
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmed.isEmpty ? "Fovea 虚拟屏" : trimmed
        self.width = min(7680, max(640, width))
        self.height = min(4320, max(480, height))
        self.refreshRate = min(240, max(30, refreshRate.isFinite ? refreshRate : 60))
        self.hiDPI = hiDPI
        self.autoCreate = autoCreate
    }

    /// Deterministic product ID derived from the config UUID so macOS remembers arrangement across restarts.
    public var derivedProductID: UInt32 {
        let bytes = withUnsafeBytes(of: id.uuid) { Array($0) }
        let raw = (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
        return raw != 0 ? raw : 0x5644_0001
    }

    public var summaryLabel: String {
        let hz = Int(refreshRate.rounded())
        return "\(width)×\(height) · \(hz)Hz\(hiDPI ? " · HiDPI" : "")"
    }

    public func buildSpec() -> VirtualDisplaySpec {
        let maxW = UInt32(hiDPI ? min(16384, width * 2) : width)
        let maxH = UInt32(hiDPI ? min(16384, height * 2) : height)
        var modes: [VirtualDisplaySpec.ModeSpec] = []
        if hiDPI {
            modes.append(VirtualDisplaySpec.ModeSpec(width: maxW, height: maxH, refreshRate: refreshRate))
        }
        modes.append(VirtualDisplaySpec.ModeSpec(width: UInt32(width), height: UInt32(height), refreshRate: refreshRate))
        let widthMM = Double(width) / 110.0 * 25.4
        let heightMM = Double(height) / 110.0 * 25.4
        return VirtualDisplaySpec(
            name: name,
            maxPixelsWide: maxW,
            maxPixelsHigh: maxH,
            sizeInMillimeters: CGSize(width: max(120, widthMM), height: max(90, heightMM)),
            productID: derivedProductID,
            serialNumber: VirtualDisplayService.standaloneSerialMarker,
            hiDPI: hiDPI,
            modes: modes
        )
    }
}

/// Atomic JSON storage for standalone virtual display configurations with lossy per-entry recovery.
public enum VirtualDisplayStore {
    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("Fovea", isDirectory: true)
            .appendingPathComponent("virtual-displays.json")
    }

    public static func load(from url: URL = defaultFileURL) -> [VirtualDisplayConfig] {
        guard let data = try? Data(contentsOf: url) else {
            return []
        }
        if let decoded = try? JSONDecoder().decode([VirtualDisplayConfig].self, from: data) {
            return decoded
        }
        // Lossy entry-by-entry decode preserves readable configs and keeps a `.bad` backup.
        backupCorruptFile(at: url, data: data)
        guard let rawArray = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            return []
        }
        var recovered: [VirtualDisplayConfig] = []
        let decoder = JSONDecoder()
        for item in rawArray {
            guard JSONSerialization.isValidJSONObject(item),
                  let itemData = try? JSONSerialization.data(withJSONObject: item),
                  let config = try? decoder.decode(VirtualDisplayConfig.self, from: itemData) else {
                continue
            }
            recovered.append(config)
        }
        return recovered
    }

    @discardableResult
    public static func save(_ configs: [VirtualDisplayConfig], to url: URL = defaultFileURL) -> Bool {
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(configs)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            FoveaLog.virtualDisplay.error("Failed to save virtual displays: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private static func backupCorruptFile(at url: URL, data: Data) {
        let backupURL = url.appendingPathExtension("bad")
        try? data.write(to: backupURL, options: .atomic)
    }
}

/// Manages user-created standalone virtual displays (dummy screens) independently of mirror HiDPI sessions.
@MainActor
public final class StandaloneVirtualDisplayManager {
    public static let shared = StandaloneVirtualDisplayManager()

    public private(set) var configs: [VirtualDisplayConfig] = []
    private var liveDisplays: [UUID: CGVirtualDisplay] = [:]
    private let fileURL: URL

    public init(fileURL: URL = VirtualDisplayStore.defaultFileURL) {
        self.fileURL = fileURL
        self.configs = VirtualDisplayStore.load(from: fileURL)
    }

    public func isActive(id: UUID) -> Bool {
        liveDisplays[id] != nil
    }

    public func displayID(for id: UUID) -> CGDirectDisplayID? {
        liveDisplays[id]?.displayID
    }

    public func autoCreateAtLaunch() {
        let toStart = configs.filter(\.autoCreate)
        guard !toStart.isEmpty else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let self else { return }
            for config in toStart where !self.isActive(id: config.id) {
                _ = await self.setActive(true, for: config.id)
            }
        }
    }

    @discardableResult
    public func add(_ config: VirtualDisplayConfig, activate: Bool = true) async -> Bool {
        configs.append(config)
        VirtualDisplayStore.save(configs, to: fileURL)
        notifyChanged()
        if activate {
            return await setActive(true, for: config.id)
        }
        return true
    }

    @discardableResult
    public func update(_ config: VirtualDisplayConfig) async -> Bool {
        guard let idx = configs.firstIndex(where: { $0.id == config.id }) else {
            return false
        }
        let wasActive = isActive(id: config.id)
        configs[idx] = config
        VirtualDisplayStore.save(configs, to: fileURL)
        if wasActive {
            _ = await setActive(false, for: config.id)
            try? await Task.sleep(nanoseconds: 300_000_000)
            return await setActive(true, for: config.id)
        }
        notifyChanged()
        return true
    }

    public func remove(id: UUID) async {
        if isActive(id: id) {
            _ = await setActive(false, for: id)
        }
        configs.removeAll { $0.id == id }
        VirtualDisplayStore.save(configs, to: fileURL)
        notifyChanged()
    }

    @discardableResult
    public func setActive(_ active: Bool, for id: UUID) async -> Bool {
        guard let config = configs.first(where: { $0.id == id }) else {
            return false
        }
        if active {
            if liveDisplays[id] != nil {
                return true
            }
            let spec = config.buildSpec()
            guard let vd = await VirtualDisplayService.shared.createVirtualDisplay(
                spec: spec,
                onTerminate: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.liveDisplays.removeValue(forKey: id)
                        self?.notifyChanged()
                    }
                }
            ) else {
                return false
            }
            liveDisplays[id] = vd
            try? await Task.sleep(nanoseconds: 350_000_000)
            DisplayManager.shared.refreshDisplays()
            notifyChanged()
            return true
        } else {
            guard let vd = liveDisplays[id] else { return true }
            let onlineOthers = CGHelpers.activeDisplays().filter { $0 != vd.displayID }
            guard !onlineOthers.isEmpty else {
                FoveaLog.virtualDisplay.notice("Refusing to disable sole active virtual display")
                return false
            }
            liveDisplays.removeValue(forKey: id)
            DisplayManager.shared.refreshDisplays()
            notifyChanged()
            return true
        }
    }

    public func tearDownAll() {
        liveDisplays.removeAll()
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .foveaSystemToolsStateDidChange, object: self)
    }
}
