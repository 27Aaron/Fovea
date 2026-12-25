import XCTest
import CoreGraphics
@testable import FoveaCore

final class DisplayIdentifierTests: XCTestCase {
    @MainActor
    func testFormatterBuildsBuiltinAndIndexedExternalDescriptors() {
        let builtin = DisplayInfo(
            displayID: 1,
            displayUUID: "BUILTIN-UUID",
            name: "内建视网膜显示屏",
            vendorID: 0x0610,
            productID: 0xA050,
            isBuiltin: true,
            brightnessControlMode: .native
        )
        let ext1 = DisplayInfo(
            displayID: 2,
            displayUUID: "EXT-1",
            name: "Dell U2723QE",
            vendorID: 0x10AC,
            productID: 0x4230,
            isBuiltin: false,
            currentMode: DisplayMode(
                id: 1,
                width: 2560,
                height: 1440,
                pixelWidth: 5120,
                pixelHeight: 2880,
                refreshRate: 60,
                isHiDPI: true,
                isNative: false
            ),
            brightnessControlMode: .ddc,
            ddcSupported: true,
            spatialTag: "左屏"
        )
        let ext2 = DisplayInfo(
            displayID: 3,
            displayUUID: "EXT-2",
            name: "LG 27UP850",
            vendorID: 0x1E6D,
            productID: 0x5B9F,
            isBuiltin: false,
            brightnessControlMode: .software,
            ddcSupported: false,
            spatialTag: "右屏"
        )

        let displays = [builtin, ext1, ext2]

        let builtinDesc = DisplayIdentifierFormatter.makeDescriptor(
            for: DisplayScreenGeometry(
                displayID: 1,
                localizedName: "Built-in Retina Display",
                pointSize: CGSize(width: 1512, height: 982),
                backingScaleFactor: 2.0,
                isMain: false
            ),
            among: displays
        )
        XCTAssertNil(builtinDesc.indexNumber)
        XCTAssertTrue(builtinDesc.isBuiltin)
        XCTAssertEqual(builtinDesc.controlMode, .native)
        XCTAssertEqual(builtinDesc.subtitle, "内置 · 1512×982 HiDPI")

        let ext1Desc = DisplayIdentifierFormatter.makeDescriptor(
            for: DisplayScreenGeometry(
                displayID: 2,
                localizedName: "Dell U2723QE",
                pointSize: CGSize(width: 2560, height: 1440),
                backingScaleFactor: 2.0,
                isMain: true
            ),
            among: displays
        )
        XCTAssertEqual(ext1Desc.indexNumber, 1)
        XCTAssertEqual(ext1Desc.spatialTag, "左屏")
        XCTAssertEqual(ext1Desc.controlMode, .ddcHardware)
        XCTAssertTrue(ext1Desc.subtitle.contains("主屏"))
        XCTAssertTrue(ext1Desc.subtitle.contains("2560×1440 HiDPI"))

        let ext2Desc = DisplayIdentifierFormatter.makeDescriptor(
            for: DisplayScreenGeometry(
                displayID: 3,
                localizedName: "LG 27UP850",
                pointSize: CGSize(width: 1440, height: 2560),
                backingScaleFactor: 1.0,
                rotationDegrees: 90,
                isMain: false
            ),
            among: displays
        )
        XCTAssertEqual(ext2Desc.indexNumber, 2)
        XCTAssertEqual(ext2Desc.spatialTag, "右屏")
        XCTAssertTrue(ext2Desc.isPortrait)
        XCTAssertEqual(ext2Desc.controlMode, .software)
        XCTAssertTrue(ext2Desc.subtitle.contains("竖屏"))
    }

    @MainActor
    func testFormatterPopulatesTelemetryFields() {
        let ext = DisplayInfo(
            displayID: 9,
            displayUUID: "EXT-TELEMETRY",
            name: "27G7S-PRO",
            vendorID: 0x1E6D,
            productID: 0x5B11,
            isBuiltin: false,
            isMain: true,
            nativeWidth: 3840,
            nativeHeight: 2160,
            currentMode: DisplayMode(
                id: 1,
                width: 1920,
                height: 1080,
                pixelWidth: 3840,
                pixelHeight: 2160,
                refreshRate: 180,
                isHiDPI: true,
                isNative: false
            ),
            brightness: 50,
            brightnessControlMode: .ddc,
            ddcSupported: true,
            hdrSupported: true,
            isHDREnabled: true,
            nominalMaxNits: 1600,
            currentInputSource: DDCInputSource(code: 0x0F, name: "DisplayPort 1"),
            spatialTag: "右屏"
        )

        let desc = DisplayIdentifierFormatter.makeDescriptor(
            for: DisplayScreenGeometry(
                displayID: 9,
                localizedName: "27G7S-PRO",
                pointSize: CGSize(width: 1920, height: 1080),
                backingScaleFactor: 2.0,
                isMain: true
            ),
            among: [ext]
        )

        XCTAssertTrue(desc.isMain)
        XCTAssertEqual(desc.brightnessPercent, 50)
        XCTAssertEqual(desc.peakNits, 1600)
        XCTAssertEqual(desc.currentNits, 800)
        XCTAssertEqual(desc.inputSourceLabel, "DisplayPort 1")
        XCTAssertTrue(desc.isHDREnabled)
        XCTAssertEqual(desc.nativeResolutionLabel, "3840×2160")
    }
}
