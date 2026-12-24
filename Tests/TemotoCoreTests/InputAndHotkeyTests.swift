import XCTest
import CoreGraphics
import Carbon.HIToolbox
@testable import TemotoCore

final class InputAndHotkeyTests: XCTestCase {
    func testVendorPresetEISADecodingAndBrandUSBCLabels() {
        XCTAssertEqual(DDCVendorPreset.decodeEISACode(vendorID: 0x10AC), "DEL")
        XCTAssertEqual(DDCVendorPreset.from(vendorID: 0x10AC), .dell)

        // BenQ ('BNQ': B=2, N=14, Q=17 -> (2<<10)|(14<<5)|17 = 0x09D1) uses 0x19 for USB-C.
        let benqVendor: UInt32 = (2 << 10) | (14 << 5) | 17
        XCTAssertEqual(DDCVendorPreset.decodeEISACode(vendorID: benqVendor), "BNQ")
        XCTAssertEqual(DDCVendorPreset.defaultLabel(for: 0x19, vendorID: benqVendor), "USB-C")
        XCTAssertEqual(DDCVendorPreset.preferredUSBCCode(for: benqVendor), 0x19)
        XCTAssertTrue(DDCVendorPreset.presetCodes(for: benqVendor).contains(0x19))

        // LG ('GSM': G=7, S=19, M=13 -> 0x1E6D) uses 0xD0/0xD1 on some models.
        let lgVendor: UInt32 = (7 << 10) | (19 << 5) | 13
        XCTAssertEqual(DDCVendorPreset.decodeEISACode(vendorID: lgVendor), "GSM")
        XCTAssertEqual(DDCVendorPreset.defaultLabel(for: 0xD0, vendorID: lgVendor), "USB-C")
    }

    func testCustomInputPortCodeParsingAndSelectableInputResolution() {
        XCTAssertEqual(CustomInputPort.parseCode("0x1B"), 0x1B)
        XCTAssertEqual(CustomInputPort.parseCode("1b"), 0x1B)
        XCTAssertEqual(CustomInputPort.parseCode("27"), 27)
        XCTAssertEqual(CustomInputPort.parseCode("0x00D0"), 0xD0)
        XCTAssertNil(CustomInputPort.parseCode("0"))
        XCTAssertNil(CustomInputPort.parseCode("not-a-code"))

        let resolved = DDCInputSource.resolveSelectableInputs(
            vendorID: 0x10AC,
            capabilityCodes: [0x0F, 0x11, 0x12, 0x1B],
            currentCode: 0x13,
            customPorts: [
                CustomInputPort(code: 0x11, label: "PS5"),
                CustomInputPort(code: 0xD0, label: "雷电坞")
            ],
            hiddenCodes: [0x12]
        )

        // 0x12 hidden, 0x11 renamed to PS5, current 0x13 preserved, extra custom 0xD0 appended.
        XCTAssertEqual(resolved.map(\.code), [0x0F, 0x11, 0x1B, 0x13, 0xD0])
        XCTAssertEqual(resolved.first(where: { $0.code == 0x11 })?.name, "PS5")
        XCTAssertEqual(resolved.first(where: { $0.code == 0xD0 })?.name, "雷电坞")
    }

    func testHotkeyBindingValidationAndFormatting() {
        // Bare key and Shift-only combos are rejected.
        XCTAssertNil(HotkeyBinding.makeValid(keyCode: UInt32(kVK_ANSI_1), carbonModifiers: 0))
        XCTAssertNil(HotkeyBinding.makeValid(keyCode: UInt32(kVK_ANSI_1), carbonModifiers: HotkeyBinding.shiftMask))
        // Escape and modifier keys cannot be bound.
        XCTAssertNil(HotkeyBinding.makeValid(keyCode: UInt32(kVK_Escape), carbonModifiers: HotkeyBinding.commandMask))
        XCTAssertNil(HotkeyBinding.makeValid(keyCode: UInt32(kVK_Command), carbonModifiers: HotkeyBinding.controlMask))

        let binding = HotkeyBinding.makeValid(
            keyCode: UInt32(kVK_ANSI_1),
            carbonModifiers: HotkeyBinding.controlMask | HotkeyBinding.optionMask | 0xFF00_0000
        )
        XCTAssertNotNil(binding)
        XCTAssertEqual(binding?.carbonModifiers, HotkeyBinding.controlMask | HotkeyBinding.optionMask)
        XCTAssertEqual(binding?.displayString, "⌃⌥1")
    }

    func testInputHotkeyAndPanelSyncRouting() {
        let candidates = [
            InputHotkeyRouting.DisplayCandidate(displayID: 1, uuid: "BUILTIN", isInputEligible: false),
            InputHotkeyRouting.DisplayCandidate(displayID: 2, uuid: "EXT-L", isInputEligible: true),
            InputHotkeyRouting.DisplayCandidate(displayID: 3, uuid: "EXT-R", isInputEligible: true)
        ]

        // Cursor on EXT-R selects EXT-R; cursor on BUILTIN falls back to first external (EXT-L).
        XCTAssertEqual(
            InputHotkeyRouting.resolveHotkeyTargets(target: .cursor, candidates: candidates, cursorDisplayID: 3),
            [3]
        )
        XCTAssertEqual(
            InputHotkeyRouting.resolveHotkeyTargets(target: .cursor, candidates: candidates, cursorDisplayID: 1),
            [2]
        )
        XCTAssertEqual(
            InputHotkeyRouting.resolveHotkeyTargets(target: .allExternal, candidates: candidates, cursorDisplayID: 1),
            [2, 3]
        )
        XCTAssertEqual(
            InputHotkeyRouting.resolveHotkeyTargets(target: .display(uuid: "EXT-R"), candidates: candidates, cursorDisplayID: 2),
            [3]
        )

        // Panel sync off targets initiated display; sync on with >= 2 eligible displays targets all.
        XCTAssertEqual(
            InputHotkeyRouting.resolvePanelTargets(syncEnabled: false, candidates: candidates, initiatedDisplayID: 3),
            [3]
        )
        XCTAssertEqual(
            InputHotkeyRouting.resolvePanelTargets(syncEnabled: true, candidates: candidates, initiatedDisplayID: 3),
            [2, 3]
        )
    }

    func testDisplaySpatialTaggingHorizontalVerticalAndEdgeCases() {
        let horizontal = DisplaySpatialTagging.computeTags(for: [
            .init(displayID: 1, isBuiltin: true, bounds: CGRect(x: 0, y: 1440, width: 1512, height: 982)),
            .init(displayID: 2, isBuiltin: false, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440)),
            .init(displayID: 3, isBuiltin: false, bounds: CGRect(x: 2560, y: 0, width: 2560, height: 1440)),
            .init(displayID: 4, isBuiltin: false, bounds: CGRect(x: 5120, y: 0, width: 2560, height: 1440))
        ])
        XCTAssertNil(horizontal[1])
        XCTAssertEqual(horizontal[2], "左屏")
        XCTAssertEqual(horizontal[3], "中屏")
        XCTAssertEqual(horizontal[4], "右屏")

        let vertical = DisplaySpatialTagging.computeTags(for: [
            .init(displayID: 10, isBuiltin: false, bounds: CGRect(x: 0, y: -1440, width: 2560, height: 1440)),
            .init(displayID: 11, isBuiltin: false, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        ])
        XCTAssertEqual(vertical[10], "上屏")
        XCTAssertEqual(vertical[11], "下屏")

        // Single external or mirrored overlapping bounds return no spatial tags.
        let mirrored = DisplaySpatialTagging.computeTags(for: [
            .init(displayID: 20, isBuiltin: false, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440)),
            .init(displayID: 21, isBuiltin: false, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        ])
        XCTAssertTrue(mirrored.isEmpty)
    }

    @MainActor
    func testAppSettingsHotkeyDeduplicationAndCustomPortPersistence() {
        let suiteName = "com.temoto.tests.inputHotkeys.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults, notificationCenter: NotificationCenter())
        let combo = HotkeyBinding.makeValid(keyCode: UInt32(kVK_ANSI_1), carbonModifiers: HotkeyBinding.controlMask | HotkeyBinding.optionMask)!

        XCTAssertTrue(settings.setInputHotkeyBinding(combo, for: .dp1))
        XCTAssertEqual(settings.inputHotkeyBinding(for: .dp1), combo)

        // Assigning the same combo to HDMI 1 automatically unbinds DP 1.
        XCTAssertTrue(settings.setInputHotkeyBinding(combo, for: .hdmi1))
        XCTAssertNil(settings.inputHotkeyBinding(for: .dp1))
        XCTAssertEqual(settings.inputHotkeyBinding(for: .hdmi1), combo)

        let ports = [CustomInputPort(code: 0x19, label: "MacBook USB-C")]
        settings.setCustomInputPorts(ports, for: "UUID-A")
        settings.setHiddenInputSourceCodes([0x12, 0x13], for: "UUID-A")

        XCTAssertEqual(settings.customInputPorts(for: "UUID-A"), ports)
        XCTAssertEqual(settings.hiddenInputSourceCodes(for: "UUID-A"), [0x12, 0x13])
    }
}
