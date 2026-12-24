import XCTest
import CoreGraphics
@testable import TemotoCore

final class PolishAndSoftBlankTests: XCTestCase {
    func testHoldBrightnessDownStateMachineClampsAtOneBeforeThreeSecondBlankAndWakesToTen() {
        var sm = BrightnessScreenOffStateMachine(holdDuration: 3.0)

        // Single continuous hold down from 10% clamps at 1% and never starts blank countdown.
        let step1 = sm.handle(.downPressed(isRepeat: false), currentBrightness: 10) { _, _ in 6 }
        XCTAssertEqual(step1, .setBrightness(4, showHUD: true))
        let step2 = sm.handle(.downPressed(isRepeat: true), currentBrightness: 4) { _, _ in 6 }
        XCTAssertEqual(step2, .setBrightness(1, showHUD: true))
        let step3 = sm.handle(.downPressed(isRepeat: true), currentBrightness: 1) { _, _ in 6 }
        XCTAssertEqual(step3, .setBrightness(1, showHUD: true))
        XCTAssertFalse(sm.isHoldingForScreenOff)

        // Release at 1%, then press fresh down -> starts 3.0s hold countdown.
        XCTAssertEqual(sm.handle(.downReleased, currentBrightness: 1), .none)
        XCTAssertEqual(sm.handle(.downPressed(isRepeat: false), currentBrightness: 1), .startHoldCountdown(duration: 3.0))
        XCTAssertTrue(sm.isHoldingForScreenOff)

        // Repeats during countdown maintain hold without restarting.
        XCTAssertEqual(sm.handle(.downPressed(isRepeat: true), currentBrightness: 1), .none)

        // Early release cancels countdown and restores HUD at 1%.
        XCTAssertEqual(sm.handle(.downReleased, currentBrightness: 1), .cancelHoldCountdown(restoreHUDAtOne: true))
        XCTAssertFalse(sm.isHoldingForScreenOff)

        // Fresh press again -> complete 3s timer -> enters screen off and ignores trailing repeats.
        XCTAssertEqual(sm.handle(.downPressed(isRepeat: false), currentBrightness: 1), .startHoldCountdown(duration: 3.0))
        XCTAssertEqual(sm.handle(.holdTimerCompleted, currentBrightness: 1), .enterScreenOff)
        XCTAssertEqual(sm.handle(.downPressed(isRepeat: true), currentBrightness: 0, isSoftBlanked: true), .none)
        XCTAssertEqual(sm.handle(.downReleased, currentBrightness: 0, isSoftBlanked: true), .none)

        // Tapping brightness-up while soft-blanked wakes cleanly to 10% and ignores trailing repeats.
        XCTAssertEqual(
            sm.handle(.upPressed(isRepeat: false), currentBrightness: 0, isSoftBlanked: true),
            .setBrightness(10, showHUD: true)
        )
        XCTAssertEqual(sm.handle(.upPressed(isRepeat: true), currentBrightness: 10), .none)
        XCTAssertEqual(sm.handle(.upReleased, currentBrightness: 10), .none)

        // Tapping brightness-down while soft-blanked also wakes cleanly to 10%.
        XCTAssertEqual(
            sm.handle(.downPressed(isRepeat: false), currentBrightness: 0, isSoftBlanked: true),
            .setBrightness(10, showHUD: true)
        )
        XCTAssertEqual(sm.handle(.downReleased, currentBrightness: 10), .none)

        // External brightness slider change cancels an active countdown.
        XCTAssertEqual(sm.handle(.downPressed(isRepeat: false), currentBrightness: 1), .startHoldCountdown(duration: 3.0))
        XCTAssertEqual(
            sm.handle(.externalBrightnessChanged(45), currentBrightness: 45),
            .cancelHoldCountdown(restoreHUDAtOne: false)
        )
    }

    func testWakeTopologyFreezeGateSuppressesTransientPartialWakeAndAutoReleases() {
        var gate = WakeTopologyFreezeGate(freezeDuration: 8.0)

        XCTAssertFalse(gate.shouldSuppressTransientMutation(currentDisplayCount: 1, at: 100.0))

        gate.beginSleep(expectedDisplayCount: 2)
        XCTAssertTrue(gate.isFrozen(at: 100.0))
        XCTAssertTrue(gate.shouldSuppressTransientMutation(currentDisplayCount: 1, at: 101.0))

        gate.beginWake(at: 110.0)
        // Only 1 of 2 displays awake at t=112s -> suppress destructive reconciliation.
        XCTAssertTrue(gate.shouldSuppressTransientMutation(currentDisplayCount: 1, at: 112.0))
        XCTAssertTrue(gate.isFrozen(at: 112.0))

        // Both displays return at t=114s -> immediately unfreezes.
        XCTAssertFalse(gate.shouldSuppressTransientMutation(currentDisplayCount: 2, at: 114.0))
        XCTAssertFalse(gate.isFrozen(at: 114.5))

        // If the second display stays unplugged, freeze expires cleanly at deadline.
        gate.beginSleep(expectedDisplayCount: 2)
        gate.beginWake(at: 200.0)
        XCTAssertTrue(gate.shouldSuppressTransientMutation(currentDisplayCount: 1, at: 207.9))
        XCTAssertFalse(gate.shouldSuppressTransientMutation(currentDisplayCount: 1, at: 208.1))
    }

    func testManualDiagonalInchesOverrideAndAirPlaySidecarCalibratability() {
        let landscape27 = DisplayFrame(id: 10, originX: 0, originY: 0, width: 2560, height: 1440)
        let sizeMM = AlignedDisplaySnapshot.physicalSizeMM(forDiagonalInches: 27.0, frame: landscape27)
        XCTAssertNotNil(sizeMM)
        // 27" 16:9 panel is ~597.7mm x 336.2mm.
        XCTAssertEqual(Double(sizeMM?.width ?? 0), 597.73, accuracy: 0.5)
        XCTAssertEqual(Double(sizeMM?.height ?? 0), 336.22, accuracy: 0.5)

        let portrait27 = DisplayFrame(id: 11, originX: 2560, originY: 0, width: 1440, height: 2560)
        let portraitSnap = AlignedDisplaySnapshot(
            displayID: 11,
            name: "Portrait 27",
            frame: portrait27,
            physicalSizeMM: CGSize(width: 600, height: 340),
            rotationDegrees: 90,
            manualDiagonalInches: 27.0
        )
        XCTAssertLessThan(portraitSnap.physicalSizeMM.width, portraitSnap.physicalSizeMM.height)
        XCTAssertEqual(Double(portraitSnap.physicalSizeMM.height), 597.73, accuracy: 0.5)

        // Sidecar / AirPlay extended displays >= 320x240 are calibratable; dummy virtuals and tiny frames are excluded.
        let iPadFrame = DisplayFrame(id: 20, originX: 2560, originY: 0, width: 1194, height: 834)
        XCTAssertTrue(AlignedDisplaySnapshot.isWorkspaceCalibratable(
            isBuiltin: false,
            isVirtual: false,
            isAirPlay: true,
            frame: iPadFrame
        ))
        XCTAssertFalse(AlignedDisplaySnapshot.isWorkspaceCalibratable(
            isBuiltin: false,
            isVirtual: true,
            isAirPlay: false,
            frame: iPadFrame
        ))
        let tinyFrame = DisplayFrame(id: 21, originX: 0, originY: 0, width: 200, height: 100)
        XCTAssertFalse(AlignedDisplaySnapshot.isWorkspaceCalibratable(
            isBuiltin: false,
            isVirtual: false,
            isAirPlay: true,
            frame: tinyFrame
        ))
    }

    @MainActor
    func testAppSettingsPersistsDiagonalOverrideAndHoldToBlankToggle() {
        let suiteName = "com.temoto.tests.polish.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults, notificationCenter: NotificationCenter())
        XCTAssertTrue(settings.holdBrightnessDownToBlank)
        settings.holdBrightnessDownToBlank = false
        XCTAssertFalse(settings.holdBrightnessDownToBlank)

        XCTAssertNil(settings.manualDiagonalInches(for: "DISP-1"))
        settings.setManualDiagonalInches(31.5, for: "DISP-1")
        XCTAssertEqual(settings.manualDiagonalInches(for: "DISP-1"), 31.5)
        settings.setManualDiagonalInches(nil, for: "DISP-1")
        XCTAssertNil(settings.manualDiagonalInches(for: "DISP-1"))

        XCTAssertTrue(settings.autoRestoreAlignmentLayout)
        settings.autoRestoreAlignmentLayout = false
        XCTAssertFalse(settings.autoRestoreAlignmentLayout)
    }

    @MainActor
    func testSavedAlignmentProfilePersistenceAndRelativeMainRestoration() {
        let suiteName = "com.temoto.tests.alignProfile.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults, notificationCenter: NotificationCenter())

        let calibrated: [AlignedDisplaySnapshot] = [
            .init(
                displayID: 1, uuid: "UUID-B", name: "Built-in",
                frame: DisplayFrame(id: 1, originX: 0, originY: 0, width: 1728, height: 1117),
                physicalSizeMM: CGSize(width: 345, height: 223)
            ),
            .init(
                displayID: 2, uuid: "UUID-A", name: "Mi Monitor",
                frame: DisplayFrame(id: 2, originX: -1409, originY: -1440, width: 3440, height: 1440),
                physicalSizeMM: CGSize(width: 800, height: 335)
            ),
            .init(
                displayID: 3, uuid: "UUID-C", name: "27G7S-PRO",
                frame: DisplayFrame(id: 3, originX: 2031, originY: -1440, width: 1920, height: 1080),
                physicalSizeMM: CGSize(width: 597, height: 336)
            )
        ]

        guard let profile = DisplayAlignmentMath.makeProfile(from: calibrated) else {
            return XCTFail("Expected valid profile")
        }
        XCTAssertEqual(profile.topologyKey, "UUID-A|UUID-B|UUID-C")
        settings.saveAlignmentProfile(profile)
        XCTAssertEqual(settings.savedAlignmentProfile(forTopologyKey: profile.topologyKey), profile)

        // Exact match returns nil (no redundant apply).
        XCTAssertNil(DisplayAlignmentMath.applySavedProfile(profile, to: calibrated))

        // Drifted external origins restore cleanly.
        var drifted = calibrated
        drifted[1].frame = DisplayFrame(id: 2, originX: -1200, originY: -1440, width: 3440, height: 1440)
        guard let restored = DisplayAlignmentMath.applySavedProfile(profile, to: drifted) else {
            return XCTFail("Expected drifted layout to produce restored snapshots")
        }
        XCTAssertEqual(restored[1].frame.originX, -1409)
        XCTAssertEqual(restored[1].frame.originY, -1440)

        // Switching which display is primary preserves relative offsets around the new (0, 0) main display.
        let switchedPrimary: [AlignedDisplaySnapshot] = [
            .init(
                displayID: 2, uuid: "UUID-A", name: "Mi Monitor",
                frame: DisplayFrame(id: 2, originX: 0, originY: 0, width: 3440, height: 1440),
                physicalSizeMM: CGSize(width: 800, height: 335)
            ),
            .init(
                displayID: 1, uuid: "UUID-B", name: "Built-in",
                frame: DisplayFrame(id: 1, originX: 500, originY: 1440, width: 1728, height: 1117),
                physicalSizeMM: CGSize(width: 345, height: 223)
            ),
            .init(
                displayID: 3, uuid: "UUID-C", name: "27G7S-PRO",
                frame: DisplayFrame(id: 3, originX: 3440, originY: 200, width: 1920, height: 1080),
                physicalSizeMM: CGSize(width: 597, height: 336)
            )
        ]
        guard let shifted = DisplayAlignmentMath.applySavedProfile(profile, to: switchedPrimary) else {
            return XCTFail("Expected relative restoration around new primary")
        }
        XCTAssertEqual(shifted[0].frame.originX, 0)
        XCTAssertEqual(shifted[0].frame.originY, 0)
        XCTAssertEqual(shifted[1].frame.originX, 1409)
        XCTAssertEqual(shifted[1].frame.originY, 1440)
        XCTAssertEqual(shifted[2].frame.originX, 3440)
        XCTAssertEqual(shifted[2].frame.originY, 0)
    }
}
