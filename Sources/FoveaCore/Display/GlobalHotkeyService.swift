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

    public static func computeTags(for entries: [DisplayBoundsEntry]) -> [CGDirectDisplayID: String] {
        analyzeLayout(for: entries).tags
    }

    /// Reading-order ranks (top-to-bottom, left-to-right).
    public static func computeSortRanks(for entries: [DisplayBoundsEntry]) -> [CGDirectDisplayID: Int] {
        analyzeLayout(for: entries).ranks
    }

    private struct LayoutResult {
        var tags: [CGDirectDisplayID: String] = [:]
        var ranks: [CGDirectDisplayID: Int] = [:]
    }

    private static let bandOverlapThreshold: CGFloat = 0.15

    private static func analyzeLayout(for entries: [DisplayBoundsEntry]) -> LayoutResult {
        let peers = entries.filter { $0.bounds.width > 0 && $0.bounds.height > 0 }
        guard peers.count >= 2 else { return LayoutResult() }

        let midXs = peers.map(\.bounds.midX)
        let midYs = peers.map(\.bounds.midY)
        let xSpread = (midXs.max() ?? 0) - (midXs.min() ?? 0)
        let ySpread = (midYs.max() ?? 0) - (midYs.min() ?? 0)

        let minXs = peers.map(\.bounds.minX)
        let minYs = peers.map(\.bounds.minY)
        let effectiveXSpread = max(xSpread, (minXs.max() ?? 0) - (minXs.min() ?? 0))
        let effectiveYSpread = max(ySpread, (minYs.max() ?? 0) - (minYs.min() ?? 0))
        guard effectiveXSpread > 1 || effectiveYSpread > 1 else { return LayoutResult() }

        let rows = partitionIntoRows(peers)
        let cols = partitionIntoColumns(peers)

        // Prefer row-first 2D grouping when displays span multiple vertical strata,
        // except for a two-display corner stagger whose horizontal separation dominates.
        if rows.count >= 2 && !(peers.count == 2 && cols.count == 2 && xSpread >= ySpread) {
            var result = LayoutResult()
            var nextRank = 0
            for (rowIndex, rowItems) in rows.enumerated() {
                let vSlot = axisSlot(index: rowIndex, count: rows.count)
                let rowCols = partitionIntoColumns(rowItems)
                for (colIndex, cellItems) in rowCols.enumerated() {
                    let hSlot = rowCols.count >= 2 ? axisSlot(index: colIndex, count: rowCols.count) : nil
                    let tag = combineTag(horizontal: hSlot, vertical: vSlot)
                    for item in cellItems {
                        if let tag { result.tags[item.displayID] = tag }
                        result.ranks[item.displayID] = nextRank
                        nextRank += 1
                    }
                }
            }
            return result
        }

        if cols.count >= 2 {
            var result = LayoutResult()
            var nextRank = 0
            for (colIndex, colItems) in cols.enumerated() {
                let hSlot = axisSlot(index: colIndex, count: cols.count)
                let colRows = partitionIntoRows(colItems)
                for (rowIndex, cellItems) in colRows.enumerated() {
                    let vSlot = colRows.count >= 2 ? axisSlot(index: rowIndex, count: colRows.count) : nil
                    let tag = combineTag(horizontal: hSlot, vertical: vSlot)
                    for item in cellItems {
                        if let tag { result.tags[item.displayID] = tag }
                        result.ranks[item.displayID] = nextRank
                        nextRank += 1
                    }
                }
            }
            return result
        }

        let isHorizontal = xSpread >= ySpread && effectiveXSpread > 1
        let ordered = peers.sorted { lhs, rhs in
            if isHorizontal {
                let lMidX = Int(lhs.bounds.midX.rounded())
                let rMidX = Int(rhs.bounds.midX.rounded())
                if lMidX != rMidX { return lMidX < rMidX }
                let lMinX = Int(lhs.bounds.minX.rounded())
                let rMinX = Int(rhs.bounds.minX.rounded())
                if lMinX != rMinX { return lMinX < rMinX }
                let lMidY = Int(lhs.bounds.midY.rounded())
                let rMidY = Int(rhs.bounds.midY.rounded())
                if lMidY != rMidY { return lMidY < rMidY }
            } else {
                let lMidY = Int(lhs.bounds.midY.rounded())
                let rMidY = Int(rhs.bounds.midY.rounded())
                if lMidY != rMidY { return lMidY < rMidY }
                let lMinY = Int(lhs.bounds.minY.rounded())
                let rMinY = Int(rhs.bounds.minY.rounded())
                if lMinY != rMinY { return lMinY < rMinY }
                let lMidX = Int(lhs.bounds.midX.rounded())
                let rMidX = Int(rhs.bounds.midX.rounded())
                if lMidX != rMidX { return lMidX < rMidX }
            }
            return lhs.displayID < rhs.displayID
        }

        var result = LayoutResult()
        for (index, item) in ordered.enumerated() {
            let slot = axisSlot(index: index, count: ordered.count)
            let tag = isHorizontal
                ? combineTag(horizontal: slot, vertical: nil)
                : combineTag(horizontal: nil, vertical: slot)
            if let tag {
                result.tags[item.displayID] = tag
            }
            result.ranks[item.displayID] = index
        }
        return result
    }

    private static func partitionIntoRows(_ items: [DisplayBoundsEntry]) -> [[DisplayBoundsEntry]] {
        partitionIntoBands(
            items,
            minValue: \.minY,
            maxValue: \.maxY,
            midValue: \.midY,
            spanValue: \.height,
            secondaryMidValue: \.midX
        )
    }

    private static func partitionIntoColumns(_ items: [DisplayBoundsEntry]) -> [[DisplayBoundsEntry]] {
        partitionIntoBands(
            items,
            minValue: \.minX,
            maxValue: \.maxX,
            midValue: \.midX,
            spanValue: \.width,
            secondaryMidValue: \.midY
        )
    }

    private static func partitionIntoBands(
        _ items: [DisplayBoundsEntry],
        minValue: (CGRect) -> CGFloat,
        maxValue: (CGRect) -> CGFloat,
        midValue: (CGRect) -> CGFloat,
        spanValue: (CGRect) -> CGFloat,
        secondaryMidValue: (CGRect) -> CGFloat
    ) -> [[DisplayBoundsEntry]] {
        let sorted = items.sorted { lhs, rhs in
            let lMin = Int(minValue(lhs.bounds).rounded())
            let rMin = Int(minValue(rhs.bounds).rounded())
            if lMin != rMin { return lMin < rMin }
            let lMid = Int(midValue(lhs.bounds).rounded())
            let rMid = Int(midValue(rhs.bounds).rounded())
            if lMid != rMid { return lMid < rMid }
            let lSec = Int(secondaryMidValue(lhs.bounds).rounded())
            let rSec = Int(secondaryMidValue(rhs.bounds).rounded())
            if lSec != rSec { return lSec < rSec }
            return lhs.displayID < rhs.displayID
        }

        var bands: [(minCoord: CGFloat, maxCoord: CGFloat, items: [DisplayBoundsEntry])] = []
        for item in sorted {
            let itemMin = minValue(item.bounds)
            let itemMax = maxValue(item.bounds)
            let itemSpan = max(1, spanValue(item.bounds))
            if var last = bands.last {
                let bandSpan = max(1, last.maxCoord - last.minCoord)
                let overlap = min(last.maxCoord, itemMax) - max(last.minCoord, itemMin)
                let minSpan = min(bandSpan, itemSpan)
                if overlap > minSpan * bandOverlapThreshold {
                    last.minCoord = min(last.minCoord, itemMin)
                    last.maxCoord = max(last.maxCoord, itemMax)
                    last.items.append(item)
                    bands[bands.count - 1] = last
                    continue
                }
            }
            bands.append((itemMin, itemMax, [item]))
        }

        return bands.map { band in
            band.items.sorted { lhs, rhs in
                let lSec = Int(secondaryMidValue(lhs.bounds).rounded())
                let rSec = Int(secondaryMidValue(rhs.bounds).rounded())
                if lSec != rSec { return lSec < rSec }
                return lhs.displayID < rhs.displayID
            }
        }
    }

    private enum AxisSlot {
        case first
        case middle
        case last
    }

    private static func axisSlot(index: Int, count: Int) -> AxisSlot? {
        guard count >= 2 else { return nil }
        if index == 0 { return .first }
        if index == count - 1 { return .last }
        if count == 3 && index == 1 { return .middle }
        return nil
    }

    private static func combineTag(horizontal: AxisSlot?, vertical: AxisSlot?) -> String? {
        switch (horizontal, vertical) {
        case (.first, nil):
            return FoveaL10n.tr("spatial.left", default: "左屏")
        case (.middle, nil):
            return FoveaL10n.tr("spatial.center", default: "中屏")
        case (.last, nil):
            return FoveaL10n.tr("spatial.right", default: "右屏")
        case (nil, .first):
            return FoveaL10n.tr("spatial.top", default: "上屏")
        case (nil, .middle):
            return FoveaL10n.tr("spatial.center", default: "中屏")
        case (nil, .last):
            return FoveaL10n.tr("spatial.bottom", default: "下屏")
        case (.first, .first):
            return FoveaL10n.tr("spatial.top_left", default: "左上屏")
        case (.middle, .first):
            return FoveaL10n.tr("spatial.top_center", default: "上中屏")
        case (.last, .first):
            return FoveaL10n.tr("spatial.top_right", default: "右上屏")
        case (.first, .middle):
            return FoveaL10n.tr("spatial.middle_left", default: "左中屏")
        case (.middle, .middle):
            return FoveaL10n.tr("spatial.center", default: "中屏")
        case (.last, .middle):
            return FoveaL10n.tr("spatial.middle_right", default: "右中屏")
        case (.first, .last):
            return FoveaL10n.tr("spatial.bottom_left", default: "左下屏")
        case (.middle, .last):
            return FoveaL10n.tr("spatial.bottom_center", default: "下中屏")
        case (.last, .last):
            return FoveaL10n.tr("spatial.bottom_right", default: "右下屏")
        case (nil, nil):
            return nil
        }
    }
}

/// Zero-Accessibility global hotkey manager backed by Carbon `RegisterEventHotKey`.
@MainActor
public final class GlobalHotkeyService {
    public static let shared = GlobalHotkeyService()

    private static let hotKeySignature: OSType = 0x4656_484B // 'FVHK'
    private static let presetIDBase: UInt32 = 1000
    private static let autoRepeatInitialDelay: TimeInterval = 0.35
    private static let autoRepeatInterval: TimeInterval = 0.08

    public var onTrigger: ((InputHotkeyAction) -> Void)?
    public var onGlobalActionTrigger: ((GlobalActionHotkey) -> Void)?
    public var onPresetTrigger: ((UUID) -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var registeredRefs: [UInt32: EventHotKeyRef] = [:]
    private var idToInputAction: [UInt32: InputHotkeyAction] = [:]
    private var idToGlobalAction: [UInt32: GlobalActionHotkey] = [:]
    private var idToPresetID: [UInt32: UUID] = [:]

    private var currentInputBindings: [InputHotkeyAction: HotkeyBinding] = [:]
    private var currentGlobalBindings: [GlobalActionHotkey: HotkeyBinding] = [:]
    private var currentPresetBindings: [UUID: HotkeyBinding] = [:]

    private var activeRepeatID: UInt32?
    private var repeatDelayWorkItem: DispatchWorkItem?
    private var repeatTimer: Timer?

    public private(set) var isSuspended = false

    private init() {}

    public func apply(bindings: [InputHotkeyAction: HotkeyBinding]) {
        currentInputBindings = bindings.filter { $0.value.isValid }
        guard !isSuspended else { return }
        rebuildRegistrations()
    }

    public func applyAll(
        inputBindings: [InputHotkeyAction: HotkeyBinding],
        globalBindings: [GlobalActionHotkey: HotkeyBinding],
        presetBindings: [UUID: HotkeyBinding]
    ) {
        currentInputBindings = inputBindings.filter { $0.value.isValid }
        currentGlobalBindings = globalBindings.filter { $0.value.isValid }
        currentPresetBindings = presetBindings.filter { $0.value.isValid }
        guard !isSuspended else { return }
        rebuildRegistrations()
    }

    public func syncWithSettings(_ settings: AppSettings? = nil) {
        let resolved = settings ?? .shared
        applyAll(
            inputBindings: resolved.inputHotkeyBindings(),
            globalBindings: resolved.globalActionHotkeyBindings(),
            presetBindings: resolved.presetHotkeyBindings()
        )
    }

    public func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        stopAutoRepeat()
        unregisterAll()
    }

    public func resume() {
        guard isSuspended else { return }
        isSuspended = false
        rebuildRegistrations()
    }

    public func stop() {
        stopAutoRepeat()
        unregisterAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpecs = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            )
        ]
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
            let eventKind = GetEventKind(eventRef)
            let manager = Unmanaged<GlobalHotkeyService>.fromOpaque(userData).takeUnretainedValue()
            let id = hotKeyID.id
            MainActor.assumeIsolated {
                if eventKind == UInt32(kEventHotKeyPressed) {
                    manager.dispatchHotKeyPressed(id: id)
                } else if eventKind == UInt32(kEventHotKeyReleased) {
                    manager.dispatchHotKeyReleased(id: id)
                }
            }
            return noErr
        }
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            eventSpecs.count,
            &eventSpecs,
            selfPtr,
            &eventHandlerRef
        )
        if status != noErr {
            FoveaLog.input.error("InstallEventHandler for Carbon hotkeys failed: \(status, privacy: .public)")
        }
    }

    private func dispatchHotKeyPressed(id: UInt32) {
        guard !isSuspended else { return }
        if let inputAction = idToInputAction[id] {
            stopAutoRepeat()
            onTrigger?(inputAction)
            return
        }
        if let globalAction = idToGlobalAction[id] {
            onGlobalActionTrigger?(globalAction)
            if globalAction.supportsAutoRepeat {
                startAutoRepeat(forID: id, action: globalAction)
            } else {
                stopAutoRepeat()
            }
            return
        }
        if let presetID = idToPresetID[id] {
            stopAutoRepeat()
            onPresetTrigger?(presetID)
        }
    }

    private func dispatchHotKeyReleased(id: UInt32) {
        if activeRepeatID == id {
            stopAutoRepeat()
        }
    }

    private func startAutoRepeat(forID id: UInt32, action: GlobalActionHotkey) {
        stopAutoRepeat()
        activeRepeatID = id
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.activeRepeatID == id, !self.isSuspended else { return }
                let timer = Timer.scheduledTimer(withTimeInterval: Self.autoRepeatInterval, repeats: true) { [weak self] t in
                    MainActor.assumeIsolated {
                        guard let self, self.activeRepeatID == id, !self.isSuspended else {
                            t.invalidate()
                            return
                        }
                        self.onGlobalActionTrigger?(action)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                self.repeatTimer = timer
            }
        }
        repeatDelayWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoRepeatInitialDelay, execute: work)
    }

    private func stopAutoRepeat() {
        repeatDelayWorkItem?.cancel()
        repeatDelayWorkItem = nil
        repeatTimer?.invalidate()
        repeatTimer = nil
        activeRepeatID = nil
    }

    private func rebuildRegistrations() {
        stopAutoRepeat()
        unregisterAll()
        guard !currentInputBindings.isEmpty || !currentGlobalBindings.isEmpty || !currentPresetBindings.isEmpty else {
            return
        }
        installHandlerIfNeeded()
        guard eventHandlerRef != nil else { return }

        var claimedCombos = Set<HotkeyBinding>()

        for action in InputHotkeyAction.allCases {
            guard let binding = currentInputBindings[action], binding.isValid, !claimedCombos.contains(binding) else {
                continue
            }
            if registerHotKey(id: action.carbonHotKeyID, binding: binding, label: action.rawValue) {
                idToInputAction[action.carbonHotKeyID] = action
                claimedCombos.insert(binding)
            }
        }

        for action in GlobalActionHotkey.allCases {
            guard let binding = currentGlobalBindings[action], binding.isValid, !claimedCombos.contains(binding) else {
                continue
            }
            if registerHotKey(id: action.carbonHotKeyID, binding: binding, label: action.rawValue) {
                idToGlobalAction[action.carbonHotKeyID] = action
                claimedCombos.insert(binding)
            }
        }

        let sortedPresetIDs = currentPresetBindings.keys.sorted { $0.uuidString < $1.uuidString }
        for (offset, presetID) in sortedPresetIDs.enumerated() {
            guard let binding = currentPresetBindings[presetID], binding.isValid, !claimedCombos.contains(binding) else {
                continue
            }
            let hotkeyID = Self.presetIDBase + UInt32(offset)
            if registerHotKey(id: hotkeyID, binding: binding, label: "preset:\(presetID.uuidString)") {
                idToPresetID[hotkeyID] = presetID
                claimedCombos.insert(binding)
            }
        }
    }

    private func registerHotKey(id: UInt32, binding: HotkeyBinding, label: String) -> Bool {
        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: id)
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
            registeredRefs[id] = ref
            return true
        }
        FoveaLog.input.error(
            "RegisterEventHotKey failed for \(label, privacy: .public) (\(binding.displayString, privacy: .public)): \(status, privacy: .public)"
        )
        return false
    }

    private func unregisterAll() {
        for (_, ref) in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        idToInputAction.removeAll()
        idToGlobalAction.removeAll()
        idToPresetID.removeAll()
    }
}
