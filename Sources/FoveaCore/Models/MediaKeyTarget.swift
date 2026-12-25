import Foundation
import CoreGraphics

public enum BrightnessKeyTarget: Codable, Equatable, Hashable, Sendable {
    case cursor
    case all
    case displays(uuids: [String])
}

public enum VolumeKeyTarget: Codable, Equatable, Hashable, Sendable {
    case activeOutput
    case allExternal
    case displays(uuids: [String])
}

public enum GlobalActionHotkey: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case brightnessUp
    case brightnessDown
    case volumeUp
    case volumeDown
    case muteToggle
    case toggleBuiltinDisplay
    case toggleCursorHiDPI
    case toggleDarkMode
    case toggleNightShift
    case toggleKeepAwake

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .brightnessUp: return FoveaL10n.tr("hotkey.action.brightness_up", default: "亮度增加")
        case .brightnessDown: return FoveaL10n.tr("hotkey.action.brightness_down", default: "亮度降低")
        case .volumeUp: return FoveaL10n.tr("hotkey.action.volume_up", default: "音量增加")
        case .volumeDown: return FoveaL10n.tr("hotkey.action.volume_down", default: "音量降低")
        case .muteToggle: return FoveaL10n.tr("hotkey.action.mute_toggle", default: "静音切换")
        case .toggleBuiltinDisplay: return FoveaL10n.tr("hotkey.action.toggle_builtin", default: "开关内置显示器")
        case .toggleCursorHiDPI: return FoveaL10n.tr("hotkey.action.toggle_hidpi", default: "切换光标屏 HiDPI")
        case .toggleDarkMode: return FoveaL10n.tr("hotkey.action.toggle_dark", default: "切换深色模式")
        case .toggleNightShift: return FoveaL10n.tr("hotkey.action.toggle_night_shift", default: "切换夜览")
        case .toggleKeepAwake: return FoveaL10n.tr("hotkey.action.toggle_keep_awake", default: "切换保持唤醒")
        }
    }

    public var carbonHotKeyID: UInt32 {
        switch self {
        case .brightnessUp: return 101
        case .brightnessDown: return 102
        case .volumeUp: return 103
        case .volumeDown: return 104
        case .muteToggle: return 105
        case .toggleBuiltinDisplay: return 106
        case .toggleCursorHiDPI: return 107
        case .toggleDarkMode: return 108
        case .toggleNightShift: return 109
        case .toggleKeepAwake: return 110
        }
    }

    public var supportsAutoRepeat: Bool {
        switch self {
        case .brightnessUp, .brightnessDown, .volumeUp, .volumeDown:
            return true
        case .muteToggle, .toggleBuiltinDisplay, .toggleCursorHiDPI, .toggleDarkMode, .toggleNightShift, .toggleKeepAwake:
            return false
        }
    }
}

public enum MediaKeyTargetRouting {
    public struct BrightnessCandidate: Equatable, Sendable {
        public let displayID: CGDirectDisplayID
        public let uuid: String
        public let isVirtual: Bool

        public init(displayID: CGDirectDisplayID, uuid: String, isVirtual: Bool = false) {
            self.displayID = displayID
            self.uuid = uuid
            self.isVirtual = isVirtual
        }
    }

    public struct VolumeCandidate: Equatable, Sendable {
        public let displayID: CGDirectDisplayID
        public let uuid: String
        public let isVolumeEligible: Bool

        public init(displayID: CGDirectDisplayID, uuid: String, isVolumeEligible: Bool) {
            self.displayID = displayID
            self.uuid = uuid
            self.isVolumeEligible = isVolumeEligible
        }
    }

    public static func resolveBrightnessTargets(
        target: BrightnessKeyTarget,
        candidates: [BrightnessCandidate],
        cursorDisplayID: CGDirectDisplayID?
    ) -> [CGDirectDisplayID] {
        let physical = candidates.filter { !$0.isVirtual }
        let pool = physical.isEmpty ? candidates : physical
        guard !pool.isEmpty else { return [] }

        switch target {
        case .cursor:
            if let cursorDisplayID,
               let match = pool.first(where: { $0.displayID == cursorDisplayID }) {
                return [match.displayID]
            }
            return [pool[0].displayID]
        case .all:
            return pool.map(\.displayID)
        case .displays(let uuids):
            let wanted = Set(uuids)
            let matched = pool.filter { wanted.contains($0.uuid) }.map(\.displayID)
            if !matched.isEmpty {
                return matched
            }
            if let cursorDisplayID,
               let fallback = pool.first(where: { $0.displayID == cursorDisplayID }) {
                return [fallback.displayID]
            }
            return [pool[0].displayID]
        }
    }

    public static func resolveVolumeTargets(
        target: VolumeKeyTarget,
        candidates: [VolumeCandidate],
        activeOutputDisplayID: CGDirectDisplayID?
    ) -> [CGDirectDisplayID] {
        let eligible = candidates.filter(\.isVolumeEligible)
        guard !eligible.isEmpty else { return [] }

        switch target {
        case .activeOutput:
            if let activeOutputDisplayID,
               let match = eligible.first(where: { $0.displayID == activeOutputDisplayID }) {
                return [match.displayID]
            }
            return []
        case .allExternal:
            return eligible.map(\.displayID)
        case .displays(let uuids):
            let wanted = Set(uuids)
            let matched = eligible.filter { wanted.contains($0.uuid) }.map(\.displayID)
            if !matched.isEmpty {
                return matched
            }
            if let activeOutputDisplayID,
               let fallback = eligible.first(where: { $0.displayID == activeOutputDisplayID }) {
                return [fallback.displayID]
            }
            return []
        }
    }
}
