import Foundation

@MainActor
public final class AppSettings {
    public static let shared = AppSettings()

    private let defaults: UserDefaults
    private let center: NotificationCenter

    private enum Keys {
        static let interceptBrightnessKeys = "temoto.interceptBrightnessKeys"
        static let interceptVolumeKeys = "temoto.interceptVolumeKeys"
        static let allowSubZeroDimming = "temoto.allowSubZeroDimming"
        static let launchAtLogin = "temoto.launchAtLogin"
        static let showOSD = "temoto.showOSD"

        static let ddcDisabledUUIDs = "temoto.perDisplay.ddcDisabledUUIDs"
        static let volumeForcedUUIDs = "temoto.perDisplay.volumeForcedUUIDs"
        static let volumeDisabledUUIDs = "temoto.perDisplay.volumeDisabledUUIDs"
        static let volumeCapableUUIDs = "temoto.perDisplay.volumeCapableUUIDs"
        static let volumeMaxValues = "temoto.perDisplay.volumeMaxValues"
        static let preMuteVolumes = "temoto.perDisplay.preMuteVolumes"
        static let softwareDimmingFactors = "temoto.perDisplay.softwareDimmingFactors"
        static let virtualMirrorSizes = "temoto.perDisplay.virtualMirrorSizes"
        static let savedInputSources = "temoto.perDisplay.savedInputSources"
        static let cachedInputSources = "temoto.perDisplay.cachedInputSources"
        static let savedColorModes = "temoto.perDisplay.savedColorModes"
        static let colorModeProtectionDisabledUUIDs = "temoto.perDisplay.colorModeProtectionDisabledUUIDs"
        static let gpuDitheringDisabledUUIDs = "temoto.perDisplay.gpuDitheringDisabledUUIDs"
        static let collapsedDisplayCardUUIDs = "temoto.perDisplay.collapsedDisplayCardUUIDs"
    }

    public init(defaults: UserDefaults = .standard, notificationCenter: NotificationCenter = .default) {
        self.defaults = defaults
        self.center = notificationCenter
    }

    public var interceptBrightnessKeys: Bool {
        get { defaults.object(forKey: Keys.interceptBrightnessKeys) as? Bool ?? true }
        set {
            guard newValue != interceptBrightnessKeys else { return }
            defaults.set(newValue, forKey: Keys.interceptBrightnessKeys)
            postChanged()
        }
    }

    public var interceptVolumeKeys: Bool {
        get { defaults.object(forKey: Keys.interceptVolumeKeys) as? Bool ?? true }
        set {
            guard newValue != interceptVolumeKeys else { return }
            defaults.set(newValue, forKey: Keys.interceptVolumeKeys)
            postChanged()
        }
    }

    public var allowSubZeroDimming: Bool {
        get { defaults.object(forKey: Keys.allowSubZeroDimming) as? Bool ?? false }
        set {
            guard newValue != allowSubZeroDimming else { return }
            defaults.set(newValue, forKey: Keys.allowSubZeroDimming)
            postChanged()
        }
    }

    public var launchAtLogin: Bool {
        get { defaults.object(forKey: Keys.launchAtLogin) as? Bool ?? false }
        set {
            guard newValue != launchAtLogin else { return }
            defaults.set(newValue, forKey: Keys.launchAtLogin)
            postChanged()
        }
    }

    public var showOSD: Bool {
        get { defaults.object(forKey: Keys.showOSD) as? Bool ?? true }
        set {
            guard newValue != showOSD else { return }
            defaults.set(newValue, forKey: Keys.showOSD)
            postChanged()
        }
    }

    public func isDDCDisabled(for uuid: String) -> Bool {
        stringSet(forKey: Keys.ddcDisabledUUIDs).contains(uuid)
    }

    public func setDDCDisabled(_ disabled: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.ddcDisabledUUIDs, uuid: uuid, included: disabled)
    }

    public func isVolumeForced(for uuid: String) -> Bool {
        stringSet(forKey: Keys.volumeForcedUUIDs).contains(uuid)
    }

    public func setVolumeForced(_ forced: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.volumeForcedUUIDs, uuid: uuid, included: forced)
    }

    public func isVolumeDisabled(for uuid: String) -> Bool {
        stringSet(forKey: Keys.volumeDisabledUUIDs).contains(uuid)
    }

    public func setVolumeDisabled(_ disabled: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.volumeDisabledUUIDs, uuid: uuid, included: disabled)
    }

    public func isVolumeCapable(for uuid: String) -> Bool {
        stringSet(forKey: Keys.volumeCapableUUIDs).contains(uuid)
    }

    public func setVolumeCapable(_ capable: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.volumeCapableUUIDs, uuid: uuid, included: capable)
    }

    public func volumeMaxValue(for uuid: String) -> UInt16? {
        let dict = defaults.dictionary(forKey: Keys.volumeMaxValues) as? [String: Int] ?? [:]
        return dict[uuid].flatMap(UInt16.init(exactly:))
    }

    public func setVolumeMaxValue(_ maxValue: UInt16, for uuid: String) {
        var dict = defaults.dictionary(forKey: Keys.volumeMaxValues) as? [String: Int] ?? [:]
        dict[uuid] = Int(maxValue)
        defaults.set(dict, forKey: Keys.volumeMaxValues)
    }

    public func preMuteVolume(for uuid: String) -> Int? {
        let dict = defaults.dictionary(forKey: Keys.preMuteVolumes) as? [String: Int] ?? [:]
        return dict[uuid]
    }

    public func setPreMuteVolume(_ volume: Int?, for uuid: String) {
        var dict = defaults.dictionary(forKey: Keys.preMuteVolumes) as? [String: Int] ?? [:]
        dict[uuid] = volume
        defaults.set(dict, forKey: Keys.preMuteVolumes)
    }

    public func softwareDimmingFactor(for uuid: String) -> Double {
        let dict = defaults.dictionary(forKey: Keys.softwareDimmingFactors) as? [String: Double] ?? [:]
        let raw = dict[uuid] ?? 1.0
        return min(1.0, max(0.1, raw))
    }

    public func setSoftwareDimmingFactor(_ factor: Double, for uuid: String) {
        let clamped = min(1.0, max(0.1, factor))
        var dict = defaults.dictionary(forKey: Keys.softwareDimmingFactors) as? [String: Double] ?? [:]
        if abs(clamped - 1.0) < 0.001 {
            dict.removeValue(forKey: uuid)
        } else {
            dict[uuid] = clamped
        }
        defaults.set(dict, forKey: Keys.softwareDimmingFactors)
    }

    public func savedVirtualMirrorSize(for uuid: String) -> (width: Int, height: Int)? {
        let dict = defaults.dictionary(forKey: Keys.virtualMirrorSizes) as? [String: String] ?? [:]
        guard let raw = dict[uuid] else { return nil }
        let parts = raw.split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
        return (width: parts[0], height: parts[1])
    }

    public func setSavedVirtualMirrorSize(_ size: (width: Int, height: Int)?, for uuid: String) {
        var dict = defaults.dictionary(forKey: Keys.virtualMirrorSizes) as? [String: String] ?? [:]
        if let size {
            dict[uuid] = "\(size.width)x\(size.height)"
        } else {
            dict.removeValue(forKey: uuid)
        }
        defaults.set(dict, forKey: Keys.virtualMirrorSizes)
    }

    public func savedDDCInputSource(for uuid: String) -> UInt16? {
        let dict = defaults.dictionary(forKey: Keys.savedInputSources) as? [String: Int] ?? [:]
        return dict[uuid].flatMap(UInt16.init(exactly:))
    }

    public func setSavedDDCInputSource(_ code: UInt16?, for uuid: String) {
        var dict = defaults.dictionary(forKey: Keys.savedInputSources) as? [String: Int] ?? [:]
        dict[uuid] = code.map(Int.init)
        defaults.set(dict, forKey: Keys.savedInputSources)
    }

    public func cachedInputSources(for uuid: String) -> [UInt16]? {
        let dict = defaults.dictionary(forKey: Keys.cachedInputSources) as? [String: [Int]] ?? [:]
        return dict[uuid]?.compactMap(UInt16.init(exactly:))
    }

    public func setCachedInputSources(_ codes: [UInt16], for uuid: String) {
        var dict = defaults.dictionary(forKey: Keys.cachedInputSources) as? [String: [Int]] ?? [:]
        dict[uuid] = codes.map(Int.init)
        defaults.set(dict, forKey: Keys.cachedInputSources)
    }

    public func savedColorMode(for uuid: String) -> SavedColorMode? {
        let dict = defaults.dictionary(forKey: Keys.savedColorModes) as? [String: Data] ?? [:]
        guard let data = dict[uuid] else { return nil }
        return try? JSONDecoder().decode(SavedColorMode.self, from: data)
    }

    public func setSavedColorMode(_ mode: SavedColorMode?, for uuid: String) {
        var dict = defaults.dictionary(forKey: Keys.savedColorModes) as? [String: Data] ?? [:]
        if let mode {
            guard let encoded = try? JSONEncoder().encode(mode) else { return }
            guard dict[uuid] != encoded else { return }
            dict[uuid] = encoded
        } else {
            guard dict.removeValue(forKey: uuid) != nil else { return }
        }
        defaults.set(dict, forKey: Keys.savedColorModes)
        postChanged()
    }

    /// Defaults to `true`.
    public func isColorModeProtectionEnabled(for uuid: String) -> Bool {
        !stringSet(forKey: Keys.colorModeProtectionDisabledUUIDs).contains(uuid)
    }

    public func setColorModeProtectionEnabled(_ enabled: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.colorModeProtectionDisabledUUIDs, uuid: uuid, included: !enabled)
    }

    public func isGPUDitheringDisabled(for uuid: String) -> Bool {
        stringSet(forKey: Keys.gpuDitheringDisabledUUIDs).contains(uuid)
    }

    public func setGPUDitheringDisabled(_ disabled: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.gpuDitheringDisabledUUIDs, uuid: uuid, included: disabled)
    }

    public func isDisplayCardCollapsed(for uuid: String) -> Bool {
        stringSet(forKey: Keys.collapsedDisplayCardUUIDs).contains(uuid)
    }

    public func setDisplayCardCollapsed(_ collapsed: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.collapsedDisplayCardUUIDs, uuid: uuid, included: collapsed)
    }

    private func stringSet(forKey key: String) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    private func updateStringSet(forKey key: String, uuid: String, included: Bool) {
        var set = stringSet(forKey: key)
        let changed: Bool
        if included {
            changed = set.insert(uuid).inserted
        } else {
            changed = set.remove(uuid) != nil
        }
        guard changed else { return }
        defaults.set(set.sorted(), forKey: key)
        postChanged()
    }

    private func postChanged() {
        center.post(name: .temotoSettingsDidChange, object: self)
    }
}
