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

    func testInputHotkeyRouting() {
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
    }

    func testDisplaySpatialTaggingHorizontalVerticalAndEdgeCases() {
        // Pure horizontal row of 3 external displays.
        let horizontalEntries: [DisplaySpatialTagging.DisplayBoundsEntry] = [
            .init(displayID: 2, isBuiltin: false, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440)),
            .init(displayID: 3, isBuiltin: false, bounds: CGRect(x: 2560, y: 0, width: 2560, height: 1440)),
            .init(displayID: 4, isBuiltin: false, bounds: CGRect(x: 5120, y: 0, width: 2560, height: 1440))
        ]
        let horizontal = DisplaySpatialTagging.computeTags(for: horizontalEntries)
        let horizontalRanks = DisplaySpatialTagging.computeSortRanks(for: horizontalEntries)
        XCTAssertEqual(horizontal[2], "左屏")
        XCTAssertEqual(horizontal[3], "中屏")
        XCTAssertEqual(horizontal[4], "右屏")
        XCTAssertEqual(horizontalRanks[2], 0)
        XCTAssertEqual(horizontalRanks[3], 1)
        XCTAssertEqual(horizontalRanks[4], 2)

        // Two stacked displays (top external + bottom built-in).
        let verticalEntries: [DisplaySpatialTagging.DisplayBoundsEntry] = [
            .init(displayID: 10, isBuiltin: false, bounds: CGRect(x: -416, y: -1440, width: 2560, height: 1440)),
            .init(displayID: 11, isBuiltin: true, bounds: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        ]
        let vertical = DisplaySpatialTagging.computeTags(for: verticalEntries)
        let verticalRanks = DisplaySpatialTagging.computeSortRanks(for: verticalEntries)
        XCTAssertEqual(vertical[10], "上屏")
        XCTAssertEqual(vertical[11], "下屏")
        XCTAssertEqual(verticalRanks[10], 0)
        XCTAssertEqual(verticalRanks[11], 1)

        // 2D inverted-T layout: two side-by-side externals above built-in display.
        let invertedTEntries: [DisplaySpatialTagging.DisplayBoundsEntry] = [
            .init(displayID: 1, isBuiltin: true, bounds: CGRect(x: 0, y: 0, width: 1728, height: 1117)),
            .init(displayID: 2, isBuiltin: false, bounds: CGRect(x: -1409, y: -1440, width: 3440, height: 1440)),
            .init(displayID: 3, isBuiltin: false, bounds: CGRect(x: 2031, y: -1440, width: 1920, height: 1080))
        ]
        let invertedT = DisplaySpatialTagging.computeTags(for: invertedTEntries)
        let invertedTRanks = DisplaySpatialTagging.computeSortRanks(for: invertedTEntries)
        XCTAssertEqual(invertedT[2], "左上屏")
        XCTAssertEqual(invertedT[3], "右上屏")
        XCTAssertEqual(invertedT[1], "下屏")
        XCTAssertEqual(invertedTRanks[2], 0)
        XCTAssertEqual(invertedTRanks[3], 1)
        XCTAssertEqual(invertedTRanks[1], 2)

        // 2D L-shape: tall portrait display on left + two stacked landscape displays on right.
        let lShapeEntries: [DisplaySpatialTagging.DisplayBoundsEntry] = [
            .init(displayID: 30, isBuiltin: false, bounds: CGRect(x: -1440, y: 0, width: 1440, height: 2560)),
            .init(displayID: 31, isBuiltin: false, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1280)),
            .init(displayID: 32, isBuiltin: false, bounds: CGRect(x: 0, y: 1280, width: 2560, height: 1280))
        ]
        let lShape = DisplaySpatialTagging.computeTags(for: lShapeEntries)
        XCTAssertEqual(lShape[30], "左屏")
        XCTAssertEqual(lShape[31], "右上屏")
        XCTAssertEqual(lShape[32], "右下屏")

        // 2x2 grid.
        let gridEntries: [DisplaySpatialTagging.DisplayBoundsEntry] = [
            .init(displayID: 40, isBuiltin: false, bounds: CGRect(x: 0, y: -1080, width: 1920, height: 1080)),
            .init(displayID: 41, isBuiltin: false, bounds: CGRect(x: 1920, y: -1080, width: 1920, height: 1080)),
            .init(displayID: 42, isBuiltin: false, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)),
            .init(displayID: 43, isBuiltin: false, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080))
        ]
        let grid = DisplaySpatialTagging.computeTags(for: gridEntries)
        XCTAssertEqual(grid[40], "左上屏")
        XCTAssertEqual(grid[41], "右上屏")
        XCTAssertEqual(grid[42], "左下屏")
        XCTAssertEqual(grid[43], "右下屏")

        // Single physical display or mirrored overlapping bounds return no spatial tags or ranks.
        let singleEntry: [DisplaySpatialTagging.DisplayBoundsEntry] = [
            .init(displayID: 19, isBuiltin: true, bounds: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        ]
        XCTAssertTrue(DisplaySpatialTagging.computeTags(for: singleEntry).isEmpty)

        let mirroredEntries: [DisplaySpatialTagging.DisplayBoundsEntry] = [
            .init(displayID: 20, isBuiltin: false, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440)),
            .init(displayID: 21, isBuiltin: false, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        ]
        XCTAssertTrue(DisplaySpatialTagging.computeTags(for: mirroredEntries).isEmpty)
        XCTAssertTrue(DisplaySpatialTagging.computeSortRanks(for: mirroredEntries).isEmpty)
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

    func testTransportParsingAndNonStandardReadbackFiltering() {
        XCTAssertEqual(DDCInputSource.category(fromTransportName: "HDMI"), .hdmi)
        XCTAssertEqual(DDCInputSource.category(fromTransportName: "DP"), .displayPort)
        XCTAssertEqual(DDCInputSource.category(fromTransportName: "DisplayPort"), .displayPort)
        XCTAssertEqual(DDCInputSource.category(fromTransportName: "USB-C"), .usbC)
        XCTAssertEqual(DDCInputSource.category(fromTransportName: "Thunderbolt"), .usbC)
        XCTAssertEqual(DDCInputSource.category(fromTransportName: "DVI"), .dvi)
        XCTAssertEqual(DDCInputSource.category(fromTransportName: "VGA"), .vga)
        XCTAssertNil(DDCInputSource.category(fromTransportName: "Unknown"))

        // MStar scalers often advertise [0x11, 0x12, 0x0F, 0x10] but report 0x06 or 0x08 on GetVCP 0x60.
        let mstarCapabilities: [UInt16] = [0x11, 0x12, 0x0F, 0x10]
        let selectable = DDCInputSource.resolveSelectableInputs(
            vendorID: 0x61A9,
            capabilityCodes: mstarCapabilities,
            currentCode: 0x06,
            customPorts: [],
            hiddenCodes: []
        )
        XCTAssertEqual(selectable.map(\.code), mstarCapabilities)

        // When multiple HDMI ports exist, unrecognized 0x06 resolves to a status-only HDMI indicator.
        let currentHDMI = DDCInputSource.resolveCurrentInput(
            rawCode: 0x06,
            selectableInputs: selectable,
            vendorID: 0x61A9,
            transportCategory: .hdmi
        )
        XCTAssertEqual(currentHDMI.code, 0x06)
        XCTAssertEqual(currentHDMI.name, "HDMI（当前）")
        XCTAssertEqual(currentHDMI.category, .hdmi)
        XCTAssertTrue(currentHDMI.isStatusOnly)

        // When only a single DP port exists in capabilities, transport resolves unambiguously to it.
        let singleDPSelectable = DDCInputSource.resolveSelectableInputs(
            vendorID: 0x20A3,
            capabilityCodes: [0x11, 0x0F],
            currentCode: 0x08,
            customPorts: [],
            hiddenCodes: []
        )
        let currentDP = DDCInputSource.resolveCurrentInput(
            rawCode: 0x08,
            selectableInputs: singleDPSelectable,
            vendorID: 0x20A3,
            transportCategory: .displayPort
        )
        XCTAssertEqual(currentDP.code, 0x0F)
        XCTAssertEqual(currentDP.name, "DisplayPort 1")
        XCTAssertFalse(currentDP.isStatusOnly)

        // Explicit custom port mapping for 0x06 is still respected and selectable.
        let customSelectable = DDCInputSource.resolveSelectableInputs(
            vendorID: 0x61A9,
            capabilityCodes: mstarCapabilities,
            currentCode: 0x06,
            customPorts: [CustomInputPort(code: 0x06, label: "主机 HDMI")],
            hiddenCodes: []
        )
        XCTAssertTrue(customSelectable.contains(where: { $0.code == 0x06 && $0.name == "主机 HDMI" }))
    }

    func testInputSwitchVerificationDetectsFallbacksAndConfirmations() {
        let mstarInputs = DDCInputSource.resolveSelectableInputs(
            vendorID: 0x61A9,
            capabilityCodes: [0x11, 0x12, 0x0F, 0x10],
            currentCode: 0x06,
            customPorts: [],
            hiddenCodes: []
        )

        // Mid-blackout read failure stays pending.
        let pending = DDCInputSource.evaluateSwitchVerification(
            requested: .displayPort1,
            previousRawCode: 0x06,
            observedRawCode: nil,
            selectableInputs: mstarInputs,
            vendorID: 0x61A9,
            transportCategory: .hdmi
        )
        XCTAssertEqual(pending, .pending)

        // Monitor tried DP1, found no signal, and fell back to HDMI (0x06).
        let fallback = DDCInputSource.evaluateSwitchVerification(
            requested: .displayPort1,
            previousRawCode: 0x06,
            observedRawCode: 0x06,
            selectableInputs: mstarInputs,
            vendorID: 0x61A9,
            transportCategory: .hdmi
        )
        guard case .reverted(let actualFallback, let fallbackReason) = fallback else {
            return XCTFail("Expected reverted outcome, got \(fallback)")
        }
        XCTAssertEqual(actualFallback.name, "HDMI（当前）")
        XCTAssertEqual(fallbackReason, .noSignalOrFallback)

        // Same-category request that stayed on 0x06 is reported as unchanged.
        let unchanged = DDCInputSource.evaluateSwitchVerification(
            requested: .hdmi2,
            previousRawCode: 0x06,
            observedRawCode: 0x06,
            selectableInputs: mstarInputs,
            vendorID: 0x61A9,
            transportCategory: .hdmi
        )
        guard case .reverted(let actualUnchanged, let unchangedReason) = unchanged else {
            return XCTFail("Expected unchanged outcome, got \(unchanged)")
        }
        XCTAssertEqual(actualUnchanged.name, "HDMI（当前）")
        XCTAssertEqual(unchangedReason, .unchanged)

        // Switching to another active port on the same host (0x06 -> 0x08 on DP) is confirmed.
        let switchedOnMStar = DDCInputSource.evaluateSwitchVerification(
            requested: .displayPort1,
            previousRawCode: 0x06,
            observedRawCode: 0x08,
            selectableInputs: mstarInputs,
            vendorID: 0x61A9,
            transportCategory: .displayPort
        )
        guard case .confirmed(let confirmedMStar) = switchedOnMStar else {
            return XCTFail("Expected confirmed outcome, got \(switchedOnMStar)")
        }
        XCTAssertEqual(confirmedMStar.name, "DisplayPort（当前）")

        // Standard MCCS monitor confirms exact code match and detects fallback to USB-C.
        let standardInputs: [DDCInputSource] = [.displayPort1, .hdmi1, .usbC]
        let standardConfirmed = DDCInputSource.evaluateSwitchVerification(
            requested: .hdmi1,
            previousRawCode: 0x1B,
            observedRawCode: 0x11,
            selectableInputs: standardInputs,
            vendorID: 0x10AC,
            transportCategory: .hdmi
        )
        XCTAssertEqual(standardConfirmed, .confirmed(.hdmi1))

        let standardFallback = DDCInputSource.evaluateSwitchVerification(
            requested: .hdmi1,
            previousRawCode: 0x1B,
            observedRawCode: 0x1B,
            selectableInputs: standardInputs,
            vendorID: 0x10AC,
            transportCategory: .usbC
        )
        XCTAssertEqual(standardFallback, .reverted(actual: .usbC, reason: .noSignalOrFallback))
    }

    func testEDIDHDMIPhysicalAddressResolvesExactPortAndDetectsSameCategoryFallback() {
        func makeEDID(vsdbPayload: [UInt8]) -> Data {
            var bytes = [UInt8](repeating: 0, count: 256)
            bytes[126] = 1
            // CEA-861 extension header
            bytes[128] = 0x02
            bytes[129] = 0x03
            let blockLen = vsdbPayload.count
            bytes[130] = UInt8(4 + 1 + blockLen)
            bytes[132] = UInt8((3 << 5) | (blockLen & 0x1F))
            for (idx, b) in vsdbPayload.enumerated() {
                bytes[133 + idx] = b
            }
            return Data(bytes)
        }

        // Direct HDMI 2 (CEC physical address 2.0.0.0 -> 0x20 0x00)
        let hdmi2EDID = makeEDID(vsdbPayload: [0x03, 0x0C, 0x00, 0x20, 0x00])
        XCTAssertEqual(DDCInputSource.parseEDIDHDMIPortIndex(from: hdmi2EDID), 2)

        // Direct HDMI 1 (1.0.0.0) and AVR on HDMI 3 (3.1.0.0)
        XCTAssertEqual(
            DDCInputSource.parseEDIDHDMIPortIndex(from: makeEDID(vsdbPayload: [0x03, 0x0C, 0x00, 0x10, 0x00])),
            1
        )
        XCTAssertEqual(
            DDCInputSource.parseEDIDHDMIPortIndex(from: makeEDID(vsdbPayload: [0x03, 0x0C, 0x00, 0x31, 0x00])),
            3
        )

        // Non-HDMI VSDB (e.g. AMD FreeSync OUI 00-00-1A) and invalid 0.0.0.0 return nil.
        XCTAssertNil(
            DDCInputSource.parseEDIDHDMIPortIndex(from: makeEDID(vsdbPayload: [0x1A, 0x00, 0x00, 0x02, 0x09]))
        )
        XCTAssertNil(
            DDCInputSource.parseEDIDHDMIPortIndex(from: makeEDID(vsdbPayload: [0x03, 0x0C, 0x00, 0x00, 0x00]))
        )

        // MStar readback 0x06 + EDID HDMI port 2 resolves directly to HDMI 2 (0x12).
        let mstarInputs = DDCInputSource.resolveSelectableInputs(
            vendorID: 0x61A9,
            capabilityCodes: [0x11, 0x12, 0x0F, 0x10],
            currentCode: 0x06,
            customPorts: [],
            hiddenCodes: []
        )
        let exact = DDCInputSource.resolveCurrentInput(
            rawCode: 0x06,
            selectableInputs: mstarInputs,
            vendorID: 0x61A9,
            transportCategory: .hdmi,
            hdmiPortIndex: 2
        )
        XCTAssertEqual(exact, .hdmi2)
        XCTAssertFalse(exact.isStatusOnly)

        // Trying HDMI 1 while on HDMI 2 and falling back to 0x06 reports noSignalOrFallback to HDMI 2.
        let hdmi1Fallback = DDCInputSource.evaluateSwitchVerification(
            requested: .hdmi1,
            previousRawCode: 0x06,
            observedRawCode: 0x06,
            selectableInputs: mstarInputs,
            vendorID: 0x61A9,
            transportCategory: .hdmi,
            hdmiPortIndex: 2
        )
        XCTAssertEqual(hdmi1Fallback, .reverted(actual: .hdmi2, reason: .noSignalOrFallback))

        // Re-selecting HDMI 2 while already on HDMI 2 reports unchanged.
        let hdmi2Unchanged = DDCInputSource.evaluateSwitchVerification(
            requested: .hdmi2,
            previousRawCode: 0x06,
            observedRawCode: 0x06,
            selectableInputs: mstarInputs,
            vendorID: 0x61A9,
            transportCategory: .hdmi,
            hdmiPortIndex: 2
        )
        XCTAssertEqual(hdmi2Unchanged, .reverted(actual: .hdmi2, reason: .unchanged))
    }
}
