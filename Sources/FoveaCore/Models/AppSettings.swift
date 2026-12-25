import Foundation

@MainActor
public final class AppSettings {
    public static let shared = AppSettings()

    private let defaults: UserDefaults
    private let center: NotificationCenter

    private enum Keys {
        static let interceptBrightnessKeys = "fovea.interceptBrightnessKeys"
        static let interceptVolumeKeys = "fovea.interceptVolumeKeys"
        static let allowSubZeroDimming = "fovea.allowSubZeroDimming"
        static let smoothBrightnessChanges = "fovea.smoothBrightnessChanges"
        static let showCombinedBrightnessSlider = "fovea.showCombinedBrightnessSlider"
        static let matchBrightnessByLuminance = "fovea.matchBrightnessByLuminance"
        static let combinedBuiltinBrightnessFactor = "fovea.combinedBuiltinBrightnessFactor"
        static let autoBrightnessEnabled = "fovea.autoBrightnessEnabled"
        static let autoBrightnessRelativeMode = "fovea.autoBrightnessRelativeMode"
        static let autoBrightnessSensitivity = "fovea.autoBrightnessSensitivity"
        static let keepAwakeDisplaysOn = "fovea.keepAwakeDisplaysOn"
        static let showSystemToolsBar = "fovea.showSystemToolsBar"
        static let holdBrightnessDownToBlank = "fovea.holdBrightnessDownToBlank"
        static let launchAtLogin = "fovea.launchAtLogin"
        static let showOSD = "fovea.showOSD"
        static let autoRestoreAlignmentLayout = "fovea.autoRestoreAlignmentLayout"
        static let edgeCrossingEnabled = "fovea.edgeCrossingEnabled"
        static let disconnectOnInputSwitch = "fovea.disconnectOnInputSwitch"
        static let autoDisableBuiltinWhenDocked = "fovea.autoDisableBuiltinWhenDocked"
        static let savedAlignmentProfiles = "fovea.savedAlignmentProfiles.v1"
        static let inputHotkeyBindings = "fovea.inputHotkeys.bindings.v1"
        static let inputHotkeyTarget = "fovea.inputHotkeys.target.v1"
        static let brightnessKeyTarget = "fovea.mediaKeys.brightnessTarget.v1"
        static let volumeKeyTarget = "fovea.mediaKeys.volumeTarget.v1"
        static let globalActionHotkeys = "fovea.globalHotkeys.actions.v1"
        static let presetHotkeys = "fovea.globalHotkeys.presets.v1"
        static let preferredLanguage = "fovea.preferredLanguage"

        static let ddcDisabledUUIDs = "fovea.perDisplay.ddcDisabledUUIDs"
        static let brightnessSoftwareForcedUUIDs = "fovea.perDisplay.brightnessSoftwareForcedUUIDs"
        static let extraBrightnessEnabledUUIDs = "fovea.perDisplay.extraBrightnessEnabledUUIDs"
        static let boostSwitchedHDRUUIDs = "fovea.perDisplay.boostSwitchedHDRUUIDs"
        static let volumeForcedUUIDs = "fovea.perDisplay.volumeForcedUUIDs"
        static let volumeDisabledUUIDs = "fovea.perDisplay.volumeDisabledUUIDs"
        static let volumeCapableUUIDs = "fovea.perDisplay.volumeCapableUUIDs"
        static let volumeMaxValues = "fovea.perDisplay.volumeMaxValues"
        static let preMuteVolumes = "fovea.perDisplay.preMuteVolumes"
        static let savedLastBrightness = "fovea.perDisplay.savedLastBrightness"
        static let savedLastVolume = "fovea.perDisplay.savedLastVolume"
        static let softwareDimmingFactors = "fovea.perDisplay.softwareDimmingFactors"
        static let virtualMirrorSizes = "fovea.perDisplay.virtualMirrorSizes"
        static let savedInputSources = "fovea.perDisplay.savedInputSources"
        static let cachedInputSources = "fovea.perDisplay.cachedInputSources"
        static let customInputPorts = "fovea.perDisplay.customInputPorts"
        static let hiddenInputSourceCodes = "fovea.perDisplay.hiddenInputSourceCodes"
        static let savedColorModes = "fovea.perDisplay.savedColorModes"
        static let colorModeProtectionDisabledUUIDs = "fovea.perDisplay.colorModeProtectionDisabledUUIDs"
        static let gpuDitheringDisabledUUIDs = "fovea.perDisplay.gpuDitheringDisabledUUIDs"
        static let manualDiagonalInches = "fovea.perDisplay.manualDiagonalInches"
        static let manualMaxNits = "fovea.perDisplay.manualMaxNits"
        static let collapsedDisplayCardUUIDs = "fovea.perDisplay.collapsedDisplayCardUUIDs"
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

    public var smoothBrightnessChanges: Bool {
        get { defaults.object(forKey: Keys.smoothBrightnessChanges) as? Bool ?? true }
        set {
            guard newValue != smoothBrightnessChanges else { return }
            defaults.set(newValue, forKey: Keys.smoothBrightnessChanges)
            postChanged()
        }
    }

    public var showCombinedBrightnessSlider: Bool {
        get { defaults.object(forKey: Keys.showCombinedBrightnessSlider) as? Bool ?? true }
        set {
            guard newValue != showCombinedBrightnessSlider else { return }
            defaults.set(newValue, forKey: Keys.showCombinedBrightnessSlider)
            postChanged()
        }
    }

    public var matchBrightnessByLuminance: Bool {
        get { defaults.object(forKey: Keys.matchBrightnessByLuminance) as? Bool ?? true }
        set {
            guard newValue != matchBrightnessByLuminance else { return }
            defaults.set(newValue, forKey: Keys.matchBrightnessByLuminance)
            postChanged()
        }
    }

    public var combinedBuiltinBrightnessFactor: Double {
        get {
            guard let raw = defaults.object(forKey: Keys.combinedBuiltinBrightnessFactor) as? Double else {
                return CombinedBrightnessMath.defaultBuiltinAdjustment
            }
            return CombinedBrightnessMath.clampBuiltinAdjustment(raw)
        }
        set {
            let clamped = CombinedBrightnessMath.clampBuiltinAdjustment(newValue)
            guard abs(clamped - combinedBuiltinBrightnessFactor) > 0.001 else { return }
            defaults.set(clamped, forKey: Keys.combinedBuiltinBrightnessFactor)
            postChanged()
        }
    }

    public var autoBrightnessEnabled: Bool {
        get { defaults.object(forKey: Keys.autoBrightnessEnabled) as? Bool ?? false }
        set {
            guard newValue != autoBrightnessEnabled else { return }
            defaults.set(newValue, forKey: Keys.autoBrightnessEnabled)
            postChanged()
        }
    }

    public var autoBrightnessRelativeMode: Bool {
        get { defaults.object(forKey: Keys.autoBrightnessRelativeMode) as? Bool ?? true }
        set {
            guard newValue != autoBrightnessRelativeMode else { return }
            defaults.set(newValue, forKey: Keys.autoBrightnessRelativeMode)
            postChanged()
        }
    }

    public var autoBrightnessSensitivity: Double {
        get {
            guard let raw = defaults.object(forKey: Keys.autoBrightnessSensitivity) as? Double,
                  raw.isFinite else {
                return 1.0
            }
            return min(1.5, max(0.5, raw))
        }
        set {
            let clamped = newValue.isFinite ? min(1.5, max(0.5, newValue)) : 1.0
            guard abs(clamped - autoBrightnessSensitivity) > 0.001 else { return }
            defaults.set(clamped, forKey: Keys.autoBrightnessSensitivity)
            postChanged()
        }
    }

    public var keepAwakeDisplaysOn: Bool {
        get { defaults.object(forKey: Keys.keepAwakeDisplaysOn) as? Bool ?? true }
        set {
            guard newValue != keepAwakeDisplaysOn else { return }
            defaults.set(newValue, forKey: Keys.keepAwakeDisplaysOn)
            postChanged()
        }
    }

    public var showSystemToolsBar: Bool {
        get { defaults.object(forKey: Keys.showSystemToolsBar) as? Bool ?? true }
        set {
            guard newValue != showSystemToolsBar else { return }
            defaults.set(newValue, forKey: Keys.showSystemToolsBar)
            postChanged()
        }
    }

    public var holdBrightnessDownToBlank: Bool {
        get { defaults.object(forKey: Keys.holdBrightnessDownToBlank) as? Bool ?? true }
        set {
            guard newValue != holdBrightnessDownToBlank else { return }
            defaults.set(newValue, forKey: Keys.holdBrightnessDownToBlank)
            postChanged()
        }
    }

    public var autoRestoreAlignmentLayout: Bool {
        get { defaults.object(forKey: Keys.autoRestoreAlignmentLayout) as? Bool ?? true }
        set {
            guard newValue != autoRestoreAlignmentLayout else { return }
            defaults.set(newValue, forKey: Keys.autoRestoreAlignmentLayout)
            postChanged()
        }
    }

    public var edgeCrossingEnabled: Bool {
        get { defaults.object(forKey: Keys.edgeCrossingEnabled) as? Bool ?? false }
        set {
            guard newValue != edgeCrossingEnabled else { return }
            defaults.set(newValue, forKey: Keys.edgeCrossingEnabled)
            postChanged()
        }
    }

    public var disconnectOnInputSwitch: Bool {
        get { defaults.object(forKey: Keys.disconnectOnInputSwitch) as? Bool ?? false }
        set {
            guard newValue != disconnectOnInputSwitch else { return }
            defaults.set(newValue, forKey: Keys.disconnectOnInputSwitch)
            postChanged()
        }
    }

    public var autoDisableBuiltinWhenDocked: Bool {
        get { defaults.object(forKey: Keys.autoDisableBuiltinWhenDocked) as? Bool ?? false }
        set {
            guard newValue != autoDisableBuiltinWhenDocked else { return }
            defaults.set(newValue, forKey: Keys.autoDisableBuiltinWhenDocked)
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

    public var inputHotkeyTarget: InputHotkeyTarget {
        get {
            guard let data = defaults.data(forKey: Keys.inputHotkeyTarget),
                  let decoded = try? JSONDecoder().decode(InputHotkeyTarget.self, from: data) else {
                return .cursor
            }
            return decoded
        }
        set {
            guard newValue != inputHotkeyTarget else { return }
            if let encoded = try? JSONEncoder().encode(newValue) {
                defaults.set(encoded, forKey: Keys.inputHotkeyTarget)
                postChanged()
            }
        }
    }

    public var brightnessKeyTarget: BrightnessKeyTarget {
        get {
            guard let data = defaults.data(forKey: Keys.brightnessKeyTarget),
                  let decoded = try? JSONDecoder().decode(BrightnessKeyTarget.self, from: data) else {
                return .cursor
            }
            return decoded
        }
        set {
            guard newValue != brightnessKeyTarget else { return }
            if let encoded = try? JSONEncoder().encode(newValue) {
                defaults.set(encoded, forKey: Keys.brightnessKeyTarget)
                postChanged()
            }
        }
    }

    public var volumeKeyTarget: VolumeKeyTarget {
        get {
            guard let data = defaults.data(forKey: Keys.volumeKeyTarget),
                  let decoded = try? JSONDecoder().decode(VolumeKeyTarget.self, from: data) else {
                return .activeOutput
            }
            return decoded
        }
        set {
            guard newValue != volumeKeyTarget else { return }
            if let encoded = try? JSONEncoder().encode(newValue) {
                defaults.set(encoded, forKey: Keys.volumeKeyTarget)
                postChanged()
            }
        }
    }

    /// Explicit locale override (`"zh-Hans"`, `"en"`, `"zh-Hant"`), or `nil` for system locale.
    public var preferredLanguage: String? {
        get {
            let raw = defaults.string(forKey: Keys.preferredLanguage)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (raw?.isEmpty == false) ? raw : nil
        }
        set {
            let normalized = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleaned = (normalized?.isEmpty == false) ? normalized : nil
            guard cleaned != preferredLanguage else { return }
            if let cleaned {
                defaults.set(cleaned, forKey: Keys.preferredLanguage)
            } else {
                defaults.removeObject(forKey: Keys.preferredLanguage)
            }
            postChanged()
        }
    }

    public func inputHotkeyBindings() -> [InputHotkeyAction: HotkeyBinding] {
        guard let data = defaults.data(forKey: Keys.inputHotkeyBindings),
              let rawMap = try? JSONDecoder().decode([String: HotkeyBinding].self, from: data) else {
            return [:]
        }
        var result: [InputHotkeyAction: HotkeyBinding] = [:]
        var usedCombos = Set<HotkeyBinding>()
        for action in InputHotkeyAction.allCases {
            if let binding = rawMap[action.rawValue],
               binding.isValid,
               !usedCombos.contains(binding) {
                result[action] = binding
                usedCombos.insert(binding)
            }
        }
        return result
    }

    public func inputHotkeyBinding(for action: InputHotkeyAction) -> HotkeyBinding? {
        inputHotkeyBindings()[action]
    }

    @discardableResult
    public func setInputHotkeyBinding(_ binding: HotkeyBinding?, for action: InputHotkeyAction) -> Bool {
        var current = inputHotkeyBindings()
        if let binding {
            guard binding.isValid else { return false }
            removeConflictingCombo(binding, excludingInput: action)
            for (otherAction, otherBinding) in current where otherAction != action && otherBinding == binding {
                current.removeValue(forKey: otherAction)
            }
            current[action] = binding
        } else {
            current.removeValue(forKey: action)
        }
        persistInputHotkeyBindings(current)
        postChanged()
        return true
    }

    public func globalActionHotkeyBindings() -> [GlobalActionHotkey: HotkeyBinding] {
        guard let data = defaults.data(forKey: Keys.globalActionHotkeys),
              let rawMap = try? JSONDecoder().decode([String: HotkeyBinding].self, from: data) else {
            return [:]
        }
        var result: [GlobalActionHotkey: HotkeyBinding] = [:]
        var usedCombos = Set<HotkeyBinding>()
        for action in GlobalActionHotkey.allCases {
            if let binding = rawMap[action.rawValue],
               binding.isValid,
               !usedCombos.contains(binding) {
                result[action] = binding
                usedCombos.insert(binding)
            }
        }
        return result
    }

    public func globalActionHotkeyBinding(for action: GlobalActionHotkey) -> HotkeyBinding? {
        globalActionHotkeyBindings()[action]
    }

    @discardableResult
    public func setGlobalActionHotkeyBinding(_ binding: HotkeyBinding?, for action: GlobalActionHotkey) -> Bool {
        var current = globalActionHotkeyBindings()
        if let binding {
            guard binding.isValid else { return false }
            removeConflictingCombo(binding, excludingGlobal: action)
            for (otherAction, otherBinding) in current where otherAction != action && otherBinding == binding {
                current.removeValue(forKey: otherAction)
            }
            current[action] = binding
        } else {
            current.removeValue(forKey: action)
        }
        persistGlobalActionHotkeyBindings(current)
        postChanged()
        return true
    }

    public func presetHotkeyBindings() -> [UUID: HotkeyBinding] {
        guard let data = defaults.data(forKey: Keys.presetHotkeys),
              let rawMap = try? JSONDecoder().decode([String: HotkeyBinding].self, from: data) else {
            return [:]
        }
        var result: [UUID: HotkeyBinding] = [:]
        var usedCombos = Set<HotkeyBinding>()
        for key in rawMap.keys.sorted() {
            if let uuid = UUID(uuidString: key),
               let binding = rawMap[key],
               binding.isValid,
               !usedCombos.contains(binding) {
                result[uuid] = binding
                usedCombos.insert(binding)
            }
        }
        return result
    }

    public func presetHotkeyBinding(for presetID: UUID) -> HotkeyBinding? {
        presetHotkeyBindings()[presetID]
    }

    @discardableResult
    public func setPresetHotkeyBinding(_ binding: HotkeyBinding?, for presetID: UUID) -> Bool {
        var current = presetHotkeyBindings()
        if let binding {
            guard binding.isValid else { return false }
            removeConflictingCombo(binding, excludingPreset: presetID)
            for (otherID, otherBinding) in current where otherID != presetID && otherBinding == binding {
                current.removeValue(forKey: otherID)
            }
            current[presetID] = binding
        } else {
            current.removeValue(forKey: presetID)
        }
        persistPresetHotkeyBindings(current)
        postChanged()
        return true
    }

    private func removeConflictingCombo(
        _ combo: HotkeyBinding,
        excludingInput: InputHotkeyAction? = nil,
        excludingGlobal: GlobalActionHotkey? = nil,
        excludingPreset: UUID? = nil
    ) {
        var inputMap = inputHotkeyBindings()
        var inputChanged = false
        for (act, bind) in inputMap where act != excludingInput && bind == combo {
            inputMap.removeValue(forKey: act)
            inputChanged = true
        }
        if inputChanged {
            persistInputHotkeyBindings(inputMap)
        }

        var globalMap = globalActionHotkeyBindings()
        var globalChanged = false
        for (act, bind) in globalMap where act != excludingGlobal && bind == combo {
            globalMap.removeValue(forKey: act)
            globalChanged = true
        }
        if globalChanged {
            persistGlobalActionHotkeyBindings(globalMap)
        }

        var presetMap = presetHotkeyBindings()
        var presetChanged = false
        for (pid, bind) in presetMap where pid != excludingPreset && bind == combo {
            presetMap.removeValue(forKey: pid)
            presetChanged = true
        }
        if presetChanged {
            persistPresetHotkeyBindings(presetMap)
        }
    }

    private func persistInputHotkeyBindings(_ current: [InputHotkeyAction: HotkeyBinding]) {
        if current.isEmpty {
            defaults.removeObject(forKey: Keys.inputHotkeyBindings)
        } else {
            var rawMap: [String: HotkeyBinding] = [:]
            for (act, bind) in current where bind.isValid {
                rawMap[act.rawValue] = bind
            }
            if let encoded = try? JSONEncoder().encode(rawMap) {
                defaults.set(encoded, forKey: Keys.inputHotkeyBindings)
            }
        }
    }

    private func persistGlobalActionHotkeyBindings(_ current: [GlobalActionHotkey: HotkeyBinding]) {
        if current.isEmpty {
            defaults.removeObject(forKey: Keys.globalActionHotkeys)
        } else {
            var rawMap: [String: HotkeyBinding] = [:]
            for (act, bind) in current where bind.isValid {
                rawMap[act.rawValue] = bind
            }
            if let encoded = try? JSONEncoder().encode(rawMap) {
                defaults.set(encoded, forKey: Keys.globalActionHotkeys)
            }
        }
    }

    private func persistPresetHotkeyBindings(_ current: [UUID: HotkeyBinding]) {
        if current.isEmpty {
            defaults.removeObject(forKey: Keys.presetHotkeys)
        } else {
            var rawMap: [String: HotkeyBinding] = [:]
            for (pid, bind) in current where bind.isValid {
                rawMap[pid.uuidString] = bind
            }
            if let encoded = try? JSONEncoder().encode(rawMap) {
                defaults.set(encoded, forKey: Keys.presetHotkeys)
            }
        }
    }

    public func isDDCDisabled(for uuid: String) -> Bool {
        stringSet(forKey: Keys.ddcDisabledUUIDs).contains(uuid)
    }

    public func setDDCDisabled(_ disabled: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.ddcDisabledUUIDs, uuid: uuid, included: disabled)
    }

    public func isBrightnessSoftwareForced(for uuid: String) -> Bool {
        stringSet(forKey: Keys.brightnessSoftwareForcedUUIDs).contains(uuid)
    }

    public func setBrightnessSoftwareForced(_ forced: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.brightnessSoftwareForcedUUIDs, uuid: uuid, included: forced)
    }

    public func isExtraBrightnessEnabled(for uuid: String) -> Bool {
        stringSet(forKey: Keys.extraBrightnessEnabledUUIDs).contains(uuid)
    }

    public func setExtraBrightnessEnabled(_ enabled: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.extraBrightnessEnabledUUIDs, uuid: uuid, included: enabled)
    }

    public func didBoostEnableHDR(for uuid: String) -> Bool {
        stringSet(forKey: Keys.boostSwitchedHDRUUIDs).contains(uuid)
    }

    public func setDidBoostEnableHDR(_ switched: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.boostSwitchedHDRUUIDs, uuid: uuid, included: switched)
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

    public func savedLastBrightness(for uuid: String) -> Int? {
        let dict = defaults.dictionary(forKey: Keys.savedLastBrightness) as? [String: Int] ?? [:]
        guard let value = dict[uuid] else { return nil }
        return min(100, max(0, value))
    }

    public func setSavedLastBrightness(_ brightness: Int, for uuid: String) {
        let clamped = min(100, max(0, brightness))
        var dict = defaults.dictionary(forKey: Keys.savedLastBrightness) as? [String: Int] ?? [:]
        guard dict[uuid] != clamped else { return }
        dict[uuid] = clamped
        defaults.set(dict, forKey: Keys.savedLastBrightness)
    }

    public func savedLastVolume(for uuid: String) -> Int? {
        let dict = defaults.dictionary(forKey: Keys.savedLastVolume) as? [String: Int] ?? [:]
        guard let value = dict[uuid] else { return nil }
        return min(100, max(0, value))
    }

    public func setSavedLastVolume(_ volume: Int, for uuid: String) {
        let clamped = min(100, max(0, volume))
        var dict = defaults.dictionary(forKey: Keys.savedLastVolume) as? [String: Int] ?? [:]
        guard dict[uuid] != clamped else { return }
        dict[uuid] = clamped
        defaults.set(dict, forKey: Keys.savedLastVolume)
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

    public func customInputPorts(for uuid: String) -> [CustomInputPort] {
        let dict = defaults.dictionary(forKey: Keys.customInputPorts) as? [String: Data] ?? [:]
        guard let data = dict[uuid],
              let decoded = try? JSONDecoder().decode([CustomInputPort].self, from: data) else {
            return []
        }
        return decoded
    }

    public func setCustomInputPorts(_ ports: [CustomInputPort], for uuid: String) {
        var dict = defaults.dictionary(forKey: Keys.customInputPorts) as? [String: Data] ?? [:]
        if ports.isEmpty {
            dict.removeValue(forKey: uuid)
        } else if let encoded = try? JSONEncoder().encode(ports) {
            dict[uuid] = encoded
        }
        defaults.set(dict, forKey: Keys.customInputPorts)
        postChanged()
    }

    public func hiddenInputSourceCodes(for uuid: String) -> Set<UInt16> {
        let dict = defaults.dictionary(forKey: Keys.hiddenInputSourceCodes) as? [String: [Int]] ?? [:]
        guard let raw = dict[uuid] else { return [] }
        return Set(raw.compactMap(UInt16.init(exactly:)))
    }

    public func setHiddenInputSourceCodes(_ codes: Set<UInt16>, for uuid: String) {
        var dict = defaults.dictionary(forKey: Keys.hiddenInputSourceCodes) as? [String: [Int]] ?? [:]
        if codes.isEmpty {
            dict.removeValue(forKey: uuid)
        } else {
            dict[uuid] = codes.sorted().map(Int.init)
        }
        defaults.set(dict, forKey: Keys.hiddenInputSourceCodes)
        postChanged()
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

    public func manualDiagonalInches(for uuid: String) -> Double? {
        let dict = defaults.dictionary(forKey: Keys.manualDiagonalInches) as? [String: Double] ?? [:]
        guard let value = dict[uuid], value.isFinite, value >= 5.0, value <= 120.0 else {
            return nil
        }
        return value
    }

    public func setManualDiagonalInches(_ inches: Double?, for uuid: String) {
        var dict = defaults.dictionary(forKey: Keys.manualDiagonalInches) as? [String: Double] ?? [:]
        if let inches, inches.isFinite, inches >= 5.0, inches <= 120.0 {
            dict[uuid] = inches
        } else {
            dict.removeValue(forKey: uuid)
        }
        defaults.set(dict, forKey: Keys.manualDiagonalInches)
        postChanged()
    }

    public func manualMaxNits(for uuid: String) -> Double? {
        let dict = defaults.dictionary(forKey: Keys.manualMaxNits) as? [String: Double] ?? [:]
        guard let value = dict[uuid], value.isFinite, value >= 40.0, value <= 10_000.0 else {
            return nil
        }
        return value
    }

    public func setManualMaxNits(_ nits: Double?, for uuid: String) {
        var dict = defaults.dictionary(forKey: Keys.manualMaxNits) as? [String: Double] ?? [:]
        if let nits, nits.isFinite, nits >= 40.0, nits <= 10_000.0 {
            dict[uuid] = nits
        } else {
            dict.removeValue(forKey: uuid)
        }
        defaults.set(dict, forKey: Keys.manualMaxNits)
        postChanged()
    }

    public func effectiveMaxNits(for display: DisplayInfo) -> (nits: Double, isManual: Bool)? {
        if let manual = manualMaxNits(for: display.displayUUID) {
            return (manual, true)
        }
        if let auto = display.nominalMaxNits, auto.isFinite, auto >= 40.0, auto <= 10_000.0 {
            return (auto, false)
        }
        return nil
    }

    public func isDisplayCardCollapsed(for uuid: String) -> Bool {
        stringSet(forKey: Keys.collapsedDisplayCardUUIDs).contains(uuid)
    }

    public func setDisplayCardCollapsed(_ collapsed: Bool, for uuid: String) {
        updateStringSet(forKey: Keys.collapsedDisplayCardUUIDs, uuid: uuid, included: collapsed)
    }

    public func savedAlignmentProfile(forTopologyKey key: String) -> SavedAlignmentProfile? {
        allSavedAlignmentProfiles()[key]
    }

    public func saveAlignmentProfile(_ profile: SavedAlignmentProfile) {
        var profiles = allSavedAlignmentProfiles()
        profiles[profile.topologyKey] = profile
        persistAlignmentProfiles(profiles)
    }

    public func removeAlignmentProfile(forTopologyKey key: String) {
        var profiles = allSavedAlignmentProfiles()
        guard profiles.removeValue(forKey: key) != nil else { return }
        persistAlignmentProfiles(profiles)
    }

    private func allSavedAlignmentProfiles() -> [String: SavedAlignmentProfile] {
        guard let data = defaults.data(forKey: Keys.savedAlignmentProfiles),
              let decoded = try? JSONDecoder().decode([String: SavedAlignmentProfile].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func persistAlignmentProfiles(_ profiles: [String: SavedAlignmentProfile]) {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: Keys.savedAlignmentProfiles)
            postChanged()
        }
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
        center.post(name: .foveaSettingsDidChange, object: self)
    }
}
