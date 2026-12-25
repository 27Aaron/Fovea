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
}
