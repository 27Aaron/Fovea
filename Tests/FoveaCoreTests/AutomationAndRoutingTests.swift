import XCTest
import CoreGraphics
import Carbon.HIToolbox
@testable import FoveaCore

final class AutomationAndRoutingTests: XCTestCase {
    func testMediaKeyBrightnessTargetRouting() {
        let candidates = [
            MediaKeyTargetRouting.BrightnessCandidate(displayID: 1, uuid: "BUILTIN", isVirtual: false),
            MediaKeyTargetRouting.BrightnessCandidate(displayID: 2, uuid: "EXT-A", isVirtual: false),
            MediaKeyTargetRouting.BrightnessCandidate(displayID: 3, uuid: "EXT-B", isVirtual: false),
            MediaKeyTargetRouting.BrightnessCandidate(displayID: 4, uuid: "VIRT", isVirtual: true)
        ]

        XCTAssertEqual(
            MediaKeyTargetRouting.resolveBrightnessTargets(target: .cursor, candidates: candidates, cursorDisplayID: 2),
            [2]
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveBrightnessTargets(target: .all, candidates: candidates, cursorDisplayID: 1),
            [1, 2, 3]
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveBrightnessTargets(
                target: .displays(uuids: ["EXT-A", "EXT-B"]),
                candidates: candidates,
                cursorDisplayID: 1
            ),
            [2, 3]
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveBrightnessTargets(
                target: .displays(uuids: ["MISSING"]),
                candidates: candidates,
                cursorDisplayID: 3
            ),
            [3]
        )
    }

    func testMediaKeyVolumeTargetRouting() {
        let candidates = [
            MediaKeyTargetRouting.VolumeCandidate(displayID: 1, uuid: "BUILTIN", isVolumeEligible: false),
            MediaKeyTargetRouting.VolumeCandidate(displayID: 2, uuid: "EXT-A", isVolumeEligible: true),
            MediaKeyTargetRouting.VolumeCandidate(displayID: 3, uuid: "EXT-B", isVolumeEligible: true)
        ]

        XCTAssertEqual(
            MediaKeyTargetRouting.resolveVolumeTargets(target: .activeOutput, candidates: candidates, activeOutputDisplayID: 2),
            [2]
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveVolumeTargets(target: .activeOutput, candidates: candidates, activeOutputDisplayID: 1),
            []
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveVolumeTargets(target: .allExternal, candidates: candidates, activeOutputDisplayID: nil),
            [2, 3]
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveVolumeTargets(
                target: .displays(uuids: ["EXT-B"]),
                candidates: candidates,
                activeOutputDisplayID: 2
            ),
            [3]
        )
    }

    @MainActor
    func testCrossNamespaceHotkeyDeduplicationAndPersistence() {
        let suiteName = "com.fovea.tests.globalHotkeys.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults, notificationCenter: NotificationCenter())
        let combo = HotkeyBinding.makeValid(
            keyCode: UInt32(kVK_ANSI_B),
            carbonModifiers: HotkeyBinding.controlMask | HotkeyBinding.optionMask
        )!
        let presetID = UUID()

        XCTAssertTrue(settings.setInputHotkeyBinding(combo, for: .dp1))
        XCTAssertEqual(settings.inputHotkeyBinding(for: .dp1), combo)

        // Assigning the same combo to a global action clears the input hotkey conflict.
        XCTAssertTrue(settings.setGlobalActionHotkeyBinding(combo, for: .toggleBuiltinDisplay))
        XCTAssertNil(settings.inputHotkeyBinding(for: .dp1))
        XCTAssertEqual(settings.globalActionHotkeyBinding(for: .toggleBuiltinDisplay), combo)

        // Assigning the same combo to a preset clears the global action conflict.
        XCTAssertTrue(settings.setPresetHotkeyBinding(combo, for: presetID))
        XCTAssertNil(settings.globalActionHotkeyBinding(for: .toggleBuiltinDisplay))
        XCTAssertEqual(settings.presetHotkeyBinding(for: presetID), combo)

        settings.brightnessKeyTarget = .all
        settings.volumeKeyTarget = .allExternal
        XCTAssertEqual(settings.brightnessKeyTarget, .all)
        XCTAssertEqual(settings.volumeKeyTarget, .allExternal)
    }

    func testGlobalActionHotkeyMetadata() {
        let ids = Set(GlobalActionHotkey.allCases.map(\.carbonHotKeyID))
        XCTAssertEqual(ids.count, GlobalActionHotkey.allCases.count)
        XCTAssertTrue(GlobalActionHotkey.brightnessUp.supportsAutoRepeat)
        XCTAssertTrue(GlobalActionHotkey.volumeDown.supportsAutoRepeat)
        XCTAssertFalse(GlobalActionHotkey.muteToggle.supportsAutoRepeat)
        XCTAssertFalse(GlobalActionHotkey.toggleBuiltinDisplay.supportsAutoRepeat)
    }
}
