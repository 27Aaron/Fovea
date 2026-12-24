import Foundation
import AppKit
import Carbon.HIToolbox
import CoreGraphics
import os.log

public enum InputHotkeyAction: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case dp1
    case dp2
    case hdmi1
    case hdmi2
    case usbC

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dp1: return "DisplayPort 1"
        case .dp2: return "DisplayPort 2"
        case .hdmi1: return "HDMI 1"
        case .hdmi2: return "HDMI 2"
        case .usbC: return "USB-C"
        }
    }

    public var compactName: String {
        switch self {
        case .dp1: return "DP 1"
        case .dp2: return "DP 2"
        case .hdmi1: return "HDMI 1"
        case .hdmi2: return "HDMI 2"
        case .usbC: return "USB-C"
        }
    }

    public var defaultCode: UInt16 {
        switch self {
        case .dp1: return 0x0F
        case .dp2: return 0x10
        case .hdmi1: return 0x11
        case .hdmi2: return 0x12
        case .usbC: return 0x1B
        }
    }

    public var carbonHotKeyID: UInt32 {
        switch self {
        case .dp1: return 1
        case .dp2: return 2
        case .hdmi1: return 3
        case .hdmi2: return 4
        case .usbC: return 5
        }
    }

    /// Resolves the best VCP `0x60` code for a specific display, honoring vendor USB-C codes and available sources.
    public func resolvedCode(
        forVendorID vendorID: UInt32,
        availableSources: [DDCInputSource]
    ) -> UInt16 {
        if self == .usbC {
            if let existingUSBC = availableSources.first(where: { $0.category == .usbC }) {
                return existingUSBC.code
            }
            return DDCVendorPreset.preferredUSBCCode(for: vendorID)
        }
        return defaultCode
    }
}

public struct HotkeyBinding: Codable, Equatable, Hashable, Sendable {
    public static let escapeKeyCode = UInt16(kVK_Escape)
    public static let controlMask = UInt32(controlKey)
    public static let optionMask = UInt32(optionKey)
    public static let shiftMask = UInt32(shiftKey)
    public static let commandMask = UInt32(cmdKey)

    public static let allowedModifiersMask: UInt32 = controlMask | optionMask | shiftMask | commandMask
    /// Require Control, Option, or Command so bare keys or Shift-only combos never hijack normal typing.
    public static let requiredPrimaryModifiersMask: UInt32 = controlMask | optionMask | commandMask

    public let keyCode: UInt32
    public let carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers & Self.allowedModifiersMask
    }

    private enum CodingKeys: String, CodingKey {
        case keyCode
        case carbonModifiers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKeyCode = try container.decode(UInt32.self, forKey: .keyCode)
        let decodedMods = try container.decode(UInt32.self, forKey: .carbonModifiers)
        self.init(keyCode: decodedKeyCode, carbonModifiers: decodedMods)
    }

    public static func makeValid(keyCode: UInt32, carbonModifiers: UInt32) -> HotkeyBinding? {
        let candidate = HotkeyBinding(keyCode: keyCode, carbonModifiers: carbonModifiers)
        return candidate.isValid ? candidate : nil
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        let relevant = flags.intersection(.deviceIndependentFlagsMask)
        var mask: UInt32 = 0
        if relevant.contains(.control) { mask |= Self.controlMask }
        if relevant.contains(.option) { mask |= Self.optionMask }
        if relevant.contains(.shift) { mask |= Self.shiftMask }
        if relevant.contains(.command) { mask |= Self.commandMask }
        return mask
    }

    public var hasRequiredPrimaryModifier: Bool {
        (carbonModifiers & Self.requiredPrimaryModifiersMask) != 0
    }

    public var isValid: Bool {
        hasRequiredPrimaryModifier && Self.isBindableKeyCode(keyCode)
    }

    public var modifierDisplayString: String {
        var result = ""
        if (carbonModifiers & Self.controlMask) != 0 { result.append("⌃") }
        if (carbonModifiers & Self.optionMask) != 0 { result.append("⌥") }
        if (carbonModifiers & Self.shiftMask) != 0 { result.append("⇧") }
        if (carbonModifiers & Self.commandMask) != 0 { result.append("⌘") }
        return result
    }

    public var keyDisplayString: String {
        Self.keyName(for: keyCode)
    }

    public var displayString: String {
        modifierDisplayString + keyDisplayString
    }

    public static func isBindableKeyCode(_ keyCode: UInt32) -> Bool {
        guard keyCode <= 0x7F else { return false }
        switch Int(keyCode) {
        case kVK_Escape,
             kVK_Command,
             kVK_RightCommand,
             kVK_Shift,
             kVK_RightShift,
             kVK_CapsLock,
             kVK_Option,
             kVK_RightOption,
             kVK_Control,
             kVK_RightControl,
             kVK_Function:
            return false
        default:
            return true
        }
    }

    public static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"

        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"

        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"

        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"

        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_Help: return "Help"
        case kVK_Escape: return "Esc"

        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return #"\"#
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_ISO_Section: return "§"

        case kVK_ANSI_Keypad0: return "KP0"
        case kVK_ANSI_Keypad1: return "KP1"
        case kVK_ANSI_Keypad2: return "KP2"
        case kVK_ANSI_Keypad3: return "KP3"
        case kVK_ANSI_Keypad4: return "KP4"
        case kVK_ANSI_Keypad5: return "KP5"
        case kVK_ANSI_Keypad6: return "KP6"
        case kVK_ANSI_Keypad7: return "KP7"
        case kVK_ANSI_Keypad8: return "KP8"
        case kVK_ANSI_Keypad9: return "KP9"
        case kVK_ANSI_KeypadDecimal: return "KP."
        case kVK_ANSI_KeypadMultiply: return "KP*"
        case kVK_ANSI_KeypadPlus: return "KP+"
        case kVK_ANSI_KeypadClear: return "Clear"
        case kVK_ANSI_KeypadDivide: return "KP/"
        case kVK_ANSI_KeypadEnter: return "KP↩"
        case kVK_ANSI_KeypadMinus: return "KP-"
        case kVK_ANSI_KeypadEquals: return "KP="

        default:
            return "Key\(keyCode)"
        }
    }
}

public enum InputHotkeyTarget: Codable, Equatable, Hashable, Sendable {
    case cursor
    case allExternal
    case display(uuid: String)
}

public enum InputHotkeyRouting {
    public struct DisplayCandidate: Equatable, Sendable {
        public let displayID: CGDirectDisplayID
        public let uuid: String
        public let isInputEligible: Bool

        public init(displayID: CGDirectDisplayID, uuid: String, isInputEligible: Bool) {
            self.displayID = displayID
            self.uuid = uuid
            self.isInputEligible = isInputEligible
        }
    }

    /// Resolves which DDC-capable displays should switch inputs when a global hotkey fires.
    public static func resolveHotkeyTargets(
        target: InputHotkeyTarget,
        candidates: [DisplayCandidate],
        cursorDisplayID: CGDirectDisplayID?
    ) -> [CGDirectDisplayID] {
        let eligible = candidates.filter(\.isInputEligible)
        guard !eligible.isEmpty else { return [] }

        switch target {
        case .allExternal:
            return eligible.map(\.displayID)
        case .cursor:
            if let cursorDisplayID,
               let match = eligible.first(where: { $0.displayID == cursorDisplayID }) {
                return [match.displayID]
            }
            return [eligible[0].displayID]
        case .display(let uuid):
            if let exact = eligible.first(where: { $0.uuid == uuid }) {
                return [exact.displayID]
            }
            return [eligible[0].displayID]
        }
    }
}

public enum DisplaySpatialTagging {
    public struct DisplayBoundsEntry: Equatable, Sendable {
        public let displayID: CGDirectDisplayID
        public let isBuiltin: Bool
        public let bounds: CGRect

        public init(displayID: CGDirectDisplayID, isBuiltin: Bool, bounds: CGRect) {
            self.displayID = displayID
            self.isBuiltin = isBuiltin
            self.bounds = bounds
        }
    }

    /// Computes intuitive spatial tags (left/center/right or top/center/bottom) when 2+ external displays have distinct bounds.
    public static func computeTags(for entries: [DisplayBoundsEntry]) -> [CGDirectDisplayID: String] {
        guard let ordered = orderedExternalPeers(from: entries) else { return [:] }
        var result: [CGDirectDisplayID: String] = [:]
        for (index, item) in ordered.peers.enumerated() {
            if ordered.isHorizontal {
                if index == 0 {
                    result[item.displayID] = "左屏"
                } else if index == ordered.peers.count - 1 {
                    result[item.displayID] = "右屏"
                } else if ordered.peers.count == 3 && index == 1 {
                    result[item.displayID] = "中屏"
                }
            } else {
                if index == 0 {
                    result[item.displayID] = "上屏"
                } else if index == ordered.peers.count - 1 {
                    result[item.displayID] = "下屏"
                } else if ordered.peers.count == 3 && index == 1 {
                    result[item.displayID] = "中屏"
                }
            }
        }
        return result
    }

    /// Computes spatial display sort ranks (left-to-right or top-to-bottom) for ordering external display cards.
    public static func computeSortRanks(for entries: [DisplayBoundsEntry]) -> [CGDirectDisplayID: Int] {
        guard let ordered = orderedExternalPeers(from: entries) else { return [:] }
        var ranks: [CGDirectDisplayID: Int] = [:]
        for (index, item) in ordered.peers.enumerated() {
            ranks[item.displayID] = index
        }
        return ranks
    }

    private static func orderedExternalPeers(
        from entries: [DisplayBoundsEntry]
    ) -> (peers: [DisplayBoundsEntry], isHorizontal: Bool)? {
        let peers = entries.filter { !$0.isBuiltin && $0.bounds.width > 0 && $0.bounds.height > 0 }
        guard peers.count >= 2 else { return nil }

        let midXs = peers.map(\.bounds.midX)
        let midYs = peers.map(\.bounds.midY)
        let xSpread = (midXs.max() ?? 0) - (midXs.min() ?? 0)
        let ySpread = (midYs.max() ?? 0) - (midYs.min() ?? 0)

        let minXs = peers.map(\.bounds.minX)
        let minYs = peers.map(\.bounds.minY)
        let effectiveXSpread = max(xSpread, (minXs.max() ?? 0) - (minXs.min() ?? 0))
        let effectiveYSpread = max(ySpread, (minYs.max() ?? 0) - (minYs.min() ?? 0))
        guard effectiveXSpread > 1 || effectiveYSpread > 1 else { return nil }

        if xSpread >= ySpread && effectiveXSpread > 1 {
            let ordered = peers.sorted { lhs, rhs in
                if abs(lhs.bounds.midX - rhs.bounds.midX) > 1 {
                    return lhs.bounds.midX < rhs.bounds.midX
                }
                if abs(lhs.bounds.minX - rhs.bounds.minX) > 1 {
                    return lhs.bounds.minX < rhs.bounds.minX
                }
                if abs(lhs.bounds.midY - rhs.bounds.midY) > 1 {
                    return lhs.bounds.midY < rhs.bounds.midY
                }
                return lhs.displayID < rhs.displayID
            }
            return (ordered, true)
        }

        if effectiveYSpread > 1 {
            let ordered = peers.sorted { lhs, rhs in
                if abs(lhs.bounds.midY - rhs.bounds.midY) > 1 {
                    return lhs.bounds.midY < rhs.bounds.midY
                }
                if abs(lhs.bounds.minY - rhs.bounds.minY) > 1 {
                    return lhs.bounds.minY < rhs.bounds.minY
                }
                if abs(lhs.bounds.midX - rhs.bounds.midX) > 1 {
                    return lhs.bounds.midX < rhs.bounds.midX
                }
                return lhs.displayID < rhs.displayID
            }
            return (ordered, false)
        }

        return nil
    }
}

/// Zero-Accessibility global hotkey manager backed by Carbon `RegisterEventHotKey`.
@MainActor
public final class GlobalHotkeyService {
    public static let shared = GlobalHotkeyService()

    private static let hotKeySignature: OSType = 0x544D_484B // 'TMHK'

    public var onTrigger: ((InputHotkeyAction) -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var registeredRefs: [UInt32: EventHotKeyRef] = [:]
    private var idToAction: [UInt32: InputHotkeyAction] = [:]
    private var currentBindings: [InputHotkeyAction: HotkeyBinding] = [:]
    public private(set) var isSuspended = false

    private init() {}

    public func apply(bindings: [InputHotkeyAction: HotkeyBinding]) {
        currentBindings = bindings.filter { $0.value.isValid }
        guard !isSuspended else { return }
        rebuildRegistrations()
    }

    public func syncWithSettings(_ settings: AppSettings? = nil) {
        apply(bindings: (settings ?? .shared).inputHotkeyBindings())
    }

    /// Temporarily unregisters active hotkeys while the user records a new key combo.
    public func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        unregisterAll()
    }

    public func resume() {
        guard isSuspended else { return }
        isSuspended = false
        rebuildRegistrations()
    }

    public func stop() {
        unregisterAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, eventRef, userData -> OSStatus in
            guard let eventRef, let userData else {
                return OSStatus(eventNotHandledErr)
            }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr else { return status }
            guard hotKeyID.signature == GlobalHotkeyService.hotKeySignature else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<GlobalHotkeyService>.fromOpaque(userData).takeUnretainedValue()
            let id = hotKeyID.id
            MainActor.assumeIsolated {
                manager.dispatchHotKey(id: id)
            }
            return noErr
        }
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        if status != noErr {
            TemotoLog.input.error("InstallEventHandler for Carbon hotkeys failed: \(status, privacy: .public)")
        }
    }

    private func dispatchHotKey(id: UInt32) {
        guard !isSuspended, let action = idToAction[id] else { return }
        onTrigger?(action)
    }

    private func rebuildRegistrations() {
        unregisterAll()
        guard !currentBindings.isEmpty else { return }
        installHandlerIfNeeded()

        for action in InputHotkeyAction.allCases {
            guard let binding = currentBindings[action], binding.isValid else { continue }
            let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: action.carbonHotKeyID)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                binding.keyCode,
                binding.carbonModifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                registeredRefs[action.carbonHotKeyID] = ref
                idToAction[action.carbonHotKeyID] = action
            } else {
                TemotoLog.input.error(
                    "RegisterEventHotKey failed for \(action.rawValue, privacy: .public) (\(binding.displayString, privacy: .public)): \(status, privacy: .public)"
                )
            }
        }
    }

    private func unregisterAll() {
        for (_, ref) in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        idToAction.removeAll()
    }
}
