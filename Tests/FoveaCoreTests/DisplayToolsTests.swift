import XCTest
@testable import FoveaCore

@MainActor
final class DisplayToolsTests: XCTestCase {
    func testDisplayRotationNormalizationAndLabels() {
        XCTAssertEqual(DisplayRotation(degrees: 0), .standard)
        XCTAssertEqual(DisplayRotation(degrees: 90), .degrees90)
        XCTAssertEqual(DisplayRotation(degrees: 180), .degrees180)
        XCTAssertEqual(DisplayRotation(degrees: 270), .degrees270)
        XCTAssertEqual(DisplayRotation(degrees: -90), .degrees270)
        XCTAssertEqual(DisplayRotation(degrees: 360), .standard)
        XCTAssertEqual(DisplayRotation.standard.label, "标准")
        XCTAssertEqual(DisplayRotation.degrees90.label, "90°")
    }

    func testArrangementMathTranslatesAllOriginsWhenSwitchingMainDisplay() {
        let entries = [
            ArrangementMath.DisplayOriginEntry(displayID: 1, isMain: true, originX: 0, originY: 0),
            ArrangementMath.DisplayOriginEntry(displayID: 2, isMain: false, originX: 1512, originY: -200),
            ArrangementMath.DisplayOriginEntry(displayID: 3, isMain: false, originX: -1920, originY: 100)
        ]

        // Already-main display returns nil (no-op).
        XCTAssertNil(ArrangementMath.originsForMainDisplay(targetID: 1, displays: entries))

        // Promoting display 2 shifts every origin by (-1512, +200).
        let targets = ArrangementMath.originsForMainDisplay(targetID: 2, displays: entries)
        XCTAssertEqual(targets, [
            ArrangementMath.TargetOrigin(displayID: 1, x: -1512, y: 200),
            ArrangementMath.TargetOrigin(displayID: 2, x: 0, y: 0),
            ArrangementMath.TargetOrigin(displayID: 3, x: -3432, y: 300)
        ])
    }

    func testNotchModeDetectionAndTwinSelection() {
        let nativeFull = DisplayMode(
            id: 1, width: 3024, height: 1964, pixelWidth: 3024, pixelHeight: 1964,
            refreshRate: 120, isHiDPI: false, isNative: true, isVariableRefresh: true
        )
        let notchedHiDPI = DisplayMode(
            id: 2, width: 1512, height: 982, pixelWidth: 3024, pixelHeight: 1964,
            refreshRate: 120, isHiDPI: true, isNative: false, isVariableRefresh: true
        )
        let letterbox60 = DisplayMode(
            id: 3, width: 1512, height: 945, pixelWidth: 3024, pixelHeight: 1890,
            refreshRate: 60, isHiDPI: true, isNative: false, isVariableRefresh: false
        )
        let letterbox120VRR = DisplayMode(
            id: 4, width: 1512, height: 945, pixelWidth: 3024, pixelHeight: 1890,
            refreshRate: 120, isHiDPI: true, isNative: false, isVariableRefresh: true
        )

        let modes = [nativeFull, notchedHiDPI, letterbox60, letterbox120VRR]
        let aspect = NotchModeMath.nativeAspect(from: modes, fallbackWidth: 3024, fallbackHeight: 1964)
        XCTAssertTrue(NotchModeMath.isNotchedPanelAspect(aspect))
        XCTAssertFalse(NotchModeMath.isNotchedPanelAspect(16.0 / 10.0))
        XCTAssertFalse(NotchModeMath.isNotchedPanelAspect(16.0 / 9.0))
        XCTAssertFalse(NotchModeMath.isNotchHidden(currentMode: notchedHiDPI, nativeAspect: aspect))
        XCTAssertTrue(NotchModeMath.isNotchHidden(currentMode: letterbox120VRR, nativeAspect: aspect))

        let hideTarget = NotchModeMath.targetMode(
            hidingNotch: true,
            currentMode: notchedHiDPI,
            availableModes: modes,
            nativeAspect: aspect
        )
        XCTAssertEqual(hideTarget?.id, 4)

        let showTarget = NotchModeMath.targetMode(
            hidingNotch: false,
            currentMode: letterbox120VRR,
            availableModes: modes,
            nativeAspect: aspect
        )
        XCTAssertEqual(showTarget?.id, 2)
    }
}
