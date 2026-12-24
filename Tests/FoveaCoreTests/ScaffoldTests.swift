import XCTest
import CoreGraphics
import CFoveaBridge
@testable import FoveaCore

final class ScaffoldTests: XCTestCase {
    func testCGSDisplayModeDescriptionSize() {
        XCTAssertEqual(MemoryLayout<CGSDisplayModeDescription>.size, 212)
    }

    func testBridgeVirtualDisplayClassAvailability() {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.name = "Fovea Test"
        descriptor.vendorID = 0x4656
        descriptor.productID = 0x0001
        descriptor.serialNum = 0x1234
        descriptor.maxPixelsWide = 3840
        descriptor.maxPixelsHigh = 2160
        XCTAssertEqual(descriptor.name, "Fovea Test")
        XCTAssertEqual(descriptor.vendorID, 0x4656)

        let mode = CGVirtualDisplayMode(width: 3840, height: 2160, refreshRate: 60.0)
        XCTAssertEqual(mode.width, 3840)
        XCTAssertEqual(mode.height, 2160)
        XCTAssertEqual(mode.refreshRate, 60.0, accuracy: 0.01)

        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = [mode]
        XCTAssertEqual(settings.hiDPI, 1)
        XCTAssertEqual(settings.modes?.count, 1)
    }

    func testSLSGetDisplayListResolvesCleanly() {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        let err = FoveaSLSGetDisplayList(16, &ids, &count)
        XCTAssertTrue(err == .success || err == .notImplemented)
    }

#if arch(arm64)
    func testIOAVServiceBridgeSymbolsLinkOnArm64() {
        let createFn: (CFAllocator?, io_service_t) -> Unmanaged<IOAVService>? = IOAVServiceCreateWithService
        let readFn: (IOAVService, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn = IOAVServiceReadI2C
        let writeFn: (IOAVService, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn = IOAVServiceWriteI2C
        _ = (createFn, readFn, writeFn)
    }
#endif

    func testPrivateSymbolLoaderHandlesValidAndMissingSymbols() {
        typealias MainDisplayFn = @convention(c) () -> CGDirectDisplayID
        let fn = privateSymbol(PrivateFramework.coreGraphics, "CGMainDisplayID", as: MainDisplayFn.self)
        XCTAssertNotNil(fn)

        let missing = privateSymbol(PrivateFramework.coreGraphics, "FoveaNonExistentSymbol_XYZ", as: MainDisplayFn.self)
        XCTAssertNil(missing)
    }

    func testDisplayModeFormattingAndVirtualStop() {
        let mode = DisplayMode(
            id: 42,
            width: 2560,
            height: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            refreshRate: 120.0,
            isHiDPI: true,
            isNative: true
        )
        XCTAssertEqual(mode.displayLabel, "2560×1440")
        XCTAssertEqual(mode.refreshLabel, "120 Hz")
        XCTAssertEqual(mode.scaleFactor, 2.0, accuracy: 0.001)

        let fractional = DisplayMode(
            id: 43,
            width: 3840,
            height: 2160,
            pixelWidth: 3840,
            pixelHeight: 2160,
            refreshRate: 59.94,
            isHiDPI: false,
            isNative: true
        )
        XCTAssertEqual(fractional.refreshLabel, "59.94 Hz")

        let vrr = DisplayMode(
            id: 44,
            width: 2560,
            height: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            refreshRate: 144.0,
            isHiDPI: true,
            isNative: false,
            isVariableRefresh: true
        )
        XCTAssertEqual(vrr.refreshLabel, "可变 (最高 144 Hz)")
        XCTAssertEqual(vrr.compactRefreshLabel, "可变 144 Hz")
        XCTAssertEqual(mode.compactRefreshLabel, "120 Hz")
        XCTAssertEqual(fractional.compactRefreshLabel, "59.94 Hz")

        let stop = DisplayMode.virtualMirrorStop(width: 2560, height: 1440, refreshRate: 60)
        XCTAssertLessThan(stop.id, 0)
        XCTAssertTrue(stop.isVirtualMirrorStop)
        XCTAssertTrue(stop.isHiDPI)
        XCTAssertEqual(stop.pixelWidth, 5120)
        XCTAssertEqual(stop.pixelHeight, 2880)
    }

    func testDDCInputSourceParsingAndCatalog() {
        XCTAssertEqual(DDCInputSource.from(code: 0x0F), .displayPort1)
        XCTAssertEqual(DDCInputSource.from(code: 0x11), .hdmi1)
        XCTAssertEqual(DDCInputSource.from(code: 0x1B), .usbC)
        XCTAssertEqual(DDCInputSource.currentCode(fromReply: 0x0F11), 0x11)

        let caps = "(prot(monitor)type(LCD)vcp(10 60(0F 10 11 12 1B) 62)mswhql(1))"
        let parsed = DDCInputSource.parseCapabilities(caps)
        XCTAssertEqual(parsed?.map(\.code), [0x0F, 0x10, 0x11, 0x12, 0x1B])

        let packedCaps = "(vcp(60(0F111B)))"
        XCTAssertEqual(DDCInputSource.parseCapabilities(packedCaps)?.map(\.code), [0x0F, 0x11, 0x1B])

        XCTAssertEqual(DDCInputSource.parse(text: "HDMI 2")?.code, 0x12)
        XCTAssertEqual(DDCInputSource.parse(text: "dp1")?.code, 0x0F)
        XCTAssertEqual(DDCInputSource.parse(text: "USB-C")?.code, 0x1B)
        XCTAssertEqual(DDCInputSource.parse(text: "0x13")?.code, 0x13)
        XCTAssertEqual(DDCInputSource.parse(text: "17")?.code, 0x11)
        XCTAssertNil(DDCInputSource.parse(text: "0"))
    }

    @MainActor
    func testDisplayInfoBatchUpdateAndClamping() {
        let center = NotificationCenter()
        var notifCount = 0
        let obs = center.addObserver(forName: .foveaDisplayStateDidChange, object: nil, queue: nil) { _ in
            notifCount += 1
        }
        defer { center.removeObserver(obs) }

        let display = DisplayInfo(
            displayID: 1,
            displayUUID: "TEST-UUID-1",
            name: "Test Display",
            vendorID: 0x10AC,
            productID: 0x4200,
            isBuiltin: false,
            notificationCenter: center
        )

        var callbackCount = 0
        let token = display.addObserver { _ in callbackCount += 1 }

        display.performBatchUpdate { d in
            d.brightness = 150
            d.softwareDimmingFactor = 0.02
            d.volume = -10
            d.ddcSupported = true
        }

        XCTAssertEqual(display.brightness, 100)
        XCTAssertEqual(display.softwareDimmingFactor, 0.1, accuracy: 0.0001)
        XCTAssertEqual(display.volume, 0)
        XCTAssertTrue(display.ddcSupported)
        XCTAssertEqual(notifCount, 1)
        XCTAssertEqual(callbackCount, 1)

        display.removeObserver(token)
        display.volume = 42
        XCTAssertEqual(notifCount, 2)
        XCTAssertEqual(callbackCount, 1)
    }

    @MainActor
    func testAppSettingsPerUUIDPersistence() {
        let suiteName = "com.fovea.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults, notificationCenter: NotificationCenter())
        XCTAssertTrue(settings.interceptBrightnessKeys)
        XCTAssertTrue(settings.interceptVolumeKeys)
        XCTAssertFalse(settings.allowSubZeroDimming)
        XCTAssertTrue(settings.showOSD)

        settings.allowSubZeroDimming = true
        XCTAssertTrue(settings.allowSubZeroDimming)

        let uuid = "DISPLAY-UUID-ABC"
        XCTAssertFalse(settings.isDDCDisabled(for: uuid))
        settings.setDDCDisabled(true, for: uuid)
        XCTAssertTrue(settings.isDDCDisabled(for: uuid))

        settings.setVolumeForced(true, for: uuid)
        XCTAssertTrue(settings.isVolumeForced(for: uuid))

        settings.setVolumeMaxValue(100, for: uuid)
        XCTAssertEqual(settings.volumeMaxValue(for: uuid), 100)

        settings.setSoftwareDimmingFactor(0.45, for: uuid)
        XCTAssertEqual(settings.softwareDimmingFactor(for: uuid), 0.45, accuracy: 0.001)

        settings.setSavedVirtualMirrorSize((width: 2560, height: 1440), for: uuid)
        let saved = settings.savedVirtualMirrorSize(for: uuid)
        XCTAssertEqual(saved?.width, 2560)
        XCTAssertEqual(saved?.height, 1440)

        XCTAssertFalse(settings.isDisplayCardCollapsed(for: uuid))
        settings.setDisplayCardCollapsed(true, for: uuid)
        XCTAssertTrue(settings.isDisplayCardCollapsed(for: uuid))
        settings.setDisplayCardCollapsed(false, for: uuid)
        XCTAssertFalse(settings.isDisplayCardCollapsed(for: uuid))
    }

    func testResolvedBuiltinAndExternalDisplayNames() {
        XCTAssertEqual(
            CGHelpers.resolvedDisplayName(rawName: "Color LCD", isBuiltin: true, isRetina: true, displayID: 1),
            "内建视网膜显示屏"
        )
        XCTAssertEqual(
            CGHelpers.resolvedDisplayName(rawName: "built-in display", isBuiltin: true, isRetina: true, displayID: 1),
            "内建视网膜显示屏"
        )
        XCTAssertEqual(
            CGHelpers.resolvedDisplayName(rawName: "", isBuiltin: true, isRetina: false, displayID: 1),
            "内置显示屏"
        )
        XCTAssertEqual(
            CGHelpers.resolvedDisplayName(rawName: "Color LCD", isBuiltin: true, isRetina: false, displayID: 1),
            "内置显示屏"
        )
        XCTAssertEqual(
            CGHelpers.resolvedDisplayName(rawName: "27G7S-PRO", isBuiltin: false, isRetina: true, displayID: 2),
            "27G7S-PRO"
        )
        XCTAssertEqual(
            CGHelpers.resolvedDisplayName(rawName: "Color LCD", isBuiltin: false, isRetina: true, displayID: 2),
            "Color LCD"
        )
        XCTAssertEqual(
            CGHelpers.resolvedDisplayName(rawName: nil, isBuiltin: false, isRetina: false, displayID: 3),
            "外接显示器 #3"
        )
    }

    func testRunWithTimeoutReturnsValueAndFallback() async {
        let fast = await CGHelpers.runWithTimeout(seconds: 2.0, fallback: -1) {
            return 42
        }
        XCTAssertEqual(fast, 42)

        let unblockWorker = DispatchSemaphore(value: 0)
        let workerDone = DispatchSemaphore(value: 0)
        let slow = await CGHelpers.runWithTimeout(seconds: 0.05, fallback: -1) {
            defer { workerDone.signal() }
            _ = unblockWorker.wait(timeout: .now() + 2.0)
            return 99
        }
        XCTAssertEqual(slow, -1)
        unblockWorker.signal()
        XCTAssertEqual(workerDone.wait(timeout: .now() + 2.0), .success)
    }

    func testDisplayColorModeHelpersAndMenuOrder() {
        let rgb10FullSDR = DisplayColorMode(
            id: 1, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "SDR", isPreferred: true
        )
        let rgb10LimitedSDR = DisplayColorMode(
            id: 2, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 10, colorMode: "RGBLimitedRange", hdrMode: "SDR"
        )
        let rgb8FullSDR = DisplayColorMode(
            id: 3, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 8, colorMode: "RGBFullRange", hdrMode: "SDR"
        )
        let ycbcr444 = DisplayColorMode(
            id: 4, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 10, colorMode: "YCbCr444LimitedRange", hdrMode: "SDR"
        )
        let ycbcr422 = DisplayColorMode(
            id: 5, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 10, colorMode: "YCbCr422LimitedRange", hdrMode: "SDR"
        )
        let ycbcr420 = DisplayColorMode(
            id: 6, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 8, colorMode: "YCbCr420LimitedRange", hdrMode: "SDR"
        )
        let rgb10HDR = DisplayColorMode(
            id: 7, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "HDR10"
        )

        XCTAssertEqual(rgb10FullSDR.bitDepthLabel, "10-bit")
        XCTAssertEqual(rgb10FullSDR.colorEncoding, "RGB")
        XCTAssertNil(rgb10FullSDR.chromaSubsampling)
        XCTAssertEqual(rgb10FullSDR.baseEncoding, "RGB")
        XCTAssertEqual(rgb10FullSDR.isFullRange, true)
        XCTAssertEqual(rgb10FullSDR.rangeLabel, "全范围")
        XCTAssertFalse(rgb10FullSDR.isHDR)
        XCTAssertEqual(rgb10FullSDR.dynamicRangeLabel, "SDR")
        XCTAssertEqual(rgb10FullSDR.compactSummary, "10-bit RGB")

        XCTAssertEqual(ycbcr422.colorEncoding, "YCbCr 4:2:2")
        XCTAssertEqual(ycbcr422.chromaSubsampling, "4:2:2")
        XCTAssertEqual(ycbcr422.baseEncoding, "YCbCr")
        XCTAssertEqual(ycbcr422.isFullRange, false)
        XCTAssertEqual(ycbcr422.rangeLabel, "有限范围")
        XCTAssertEqual(ycbcr422.compactSummary, "10-bit YCbCr")

        XCTAssertTrue(rgb10HDR.isHDR)
        XCTAssertEqual(rgb10HDR.dynamicRangeLabel, "HDR10")
        XCTAssertTrue(rgb10FullSDR.sameTiming(as: rgb10HDR, includeHDRDifference: true))
        XCTAssertFalse(rgb10FullSDR.sameTiming(as: rgb10HDR, includeHDRDifference: false))

        let sorted = [rgb10HDR, ycbcr420, rgb8FullSDR, ycbcr422, rgb10LimitedSDR, ycbcr444, rgb10FullSDR]
            .sorted(by: DisplayColorMode.menuOrder)
        XCTAssertEqual(sorted.map(\.id), [1, 2, 3, 4, 5, 6, 7])

        let snapshot = DisplayColorModeSnapshot(current: rgb10FullSDR, compatibleModes: sorted, otherRefreshModeCount: 2)
        XCTAssertTrue(snapshot.canSet)
        XCTAssertEqual(snapshot.otherRefreshModeCount, 2)
    }

    @MainActor
    func testColorModeAndDitherSettingsPersistence() {
        let suiteName = "com.fovea.tests.color.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults, notificationCenter: NotificationCenter())
        let uuid = "COLOR-UUID-1"

        XCTAssertTrue(settings.isColorModeProtectionEnabled(for: uuid))
        XCTAssertFalse(settings.isGPUDitheringDisabled(for: uuid))
        XCTAssertNil(settings.savedColorMode(for: uuid))

        let mode60 = DisplayColorMode(
            id: 10, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "SDR"
        )
        let mode120 = DisplayColorMode(
            id: 11, width: 3840, height: 2160, refreshRate: 120.0,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "SDR"
        )
        let timing60 = DisplayTiming(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60.0)
        let timing120 = DisplayTiming(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 120.0)
        let saved = SavedColorMode(mode60, timing: timing60)

        settings.setSavedColorMode(saved, for: uuid)
        let loaded = settings.savedColorMode(for: uuid)
        XCTAssertEqual(loaded, saved)
        XCTAssertTrue(loaded?.matches(mode120) == true)
        XCTAssertTrue(loaded?.matchesCurrentTiming(timing120) == true)

        settings.setColorModeProtectionEnabled(false, for: uuid)
        XCTAssertFalse(settings.isColorModeProtectionEnabled(for: uuid))

        settings.setGPUDitheringDisabled(true, for: uuid)
        XCTAssertTrue(settings.isGPUDitheringDisabled(for: uuid))

        let info = DisplayInfo(
            displayID: 9,
            displayUUID: uuid,
            name: "4K Monitor",
            vendorID: 0x10AC,
            productID: 0x4201,
            isBuiltin: false
        )
        info.isColorModeProtected = true
        info.gpuDitheringEnabled = false
        info.colorModeSnapshot = DisplayColorModeSnapshot(current: mode60, compatibleModes: [mode60], otherRefreshModeCount: 0)
        XCTAssertTrue(info.isColorModeProtected)
        XCTAssertEqual(info.gpuDitheringEnabled, false)
        XCTAssertEqual(info.colorModeSnapshot?.current, mode60)
    }

    @MainActor
    func testReviewRegressionEdgeCases() {
        // DisplayInfo clamped bounds do not emit spurious notifications and reject NaN.
        let info = DisplayInfo(
            displayID: 10,
            displayUUID: "TEST-CLAMP-UUID",
            name: "Clamp Monitor",
            vendorID: 0x10AC,
            productID: 0x4201,
            isBuiltin: false,
            brightness: 100,
            softwareDimmingFactor: .nan,
            volume: 0
        )
        XCTAssertEqual(info.softwareDimmingFactor, 1.0, accuracy: 0.0001)
        var emitCount = 0
        _ = info.addObserver { _ in emitCount += 1 }
        info.brightness = 105
        info.volume = -10
        info.softwareDimmingFactor = .nan
        XCTAssertEqual(emitCount, 0)
        XCTAssertEqual(info.softwareDimmingFactor, 1.0, accuracy: 0.0001)

        // CGHelpers.normalizeRotation handles huge finite values without trapping.
        XCTAssertEqual(CGHelpers.normalizeRotation(1e30), 0)
        XCTAssertEqual(CGHelpers.normalizeRotation(-90.0), 270)

        // DDCInputSource catalog includes 0x1A and parses capabilities with space before '('.
        XCTAssertEqual(DDCInputSource.from(code: 0x1A).name, "USB-C 2")
        XCTAssertEqual(DDCInputSource.from(code: 0x1234).name, "输入源 0x1234")
        let spacedCaps = DDCInputSource.parseCapabilities("(vcp(10 60 (0F 11 1A)))")
        XCTAssertEqual(spacedCaps?.map(\.code), [0x0F, 0x11, 0x1A])

        // DDCServiceMatcher Pass 1 respects path-segment boundaries (dispext1 != dispext10).
        let svc10 = DDCServiceMatcher.Identity(vendor: 0, product: 0, serial: 0, location: "IOService:/arm-io/dispext10/dcp")
        let disp1 = DDCServiceMatcher.Identity(vendor: 0x10AC, product: 0x1000, serial: 0, location: "IOService:/arm-io/dispext1")
        let disp10 = DDCServiceMatcher.Identity(vendor: 0x10AC, product: 0x1000, serial: 0, location: "IOService:/arm-io/dispext10")
        let match = DDCServiceMatcher.match(
            services: [svc10],
            displays: [(id: 1, identity: disp1), (id: 10, identity: disp10)]
        )
        XCTAssertEqual(match.byDisplayID[10], 0)
        XCTAssertNil(match.byDisplayID[1])

        // DisplayAlignmentMath handles 3-display swapSides without overlap and guards rulerTicks/applySavedProfile.
        let left = AlignedDisplaySnapshot(
            displayID: 1, uuid: "L", name: "Left", spatialTag: nil,
            frame: DisplayFrame(id: 1, originX: -1920, originY: 0, width: 1920, height: 1080),
            physicalSizeMM: CGSize(width: 600, height: 340)
        )
        let main = AlignedDisplaySnapshot(
            displayID: 2, uuid: "M", name: "Main", spatialTag: nil,
            frame: DisplayFrame(id: 2, originX: 0, originY: 0, width: 1920, height: 1080),
            physicalSizeMM: CGSize(width: 600, height: 340)
        )
        let right = AlignedDisplaySnapshot(
            displayID: 3, uuid: "R", name: "Right", spatialTag: nil,
            frame: DisplayFrame(id: 3, originX: 1920, originY: 0, width: 1920, height: 1080),
            physicalSizeMM: CGSize(width: 600, height: 340)
        )
        let seams = DisplayAlignmentMath.detectSeams(in: [left, main, right])
        let lmSeam = seams.first { ($0.displayA == 1 && $0.displayB == 2) || ($0.displayA == 2 && $0.displayB == 1) }!
        let swapped = DisplayAlignmentMath.swapSides(seam: lmSeam, in: [left, main, right])
        let swappedLeft = swapped.first { $0.displayID == 1 }!.frame
        let swappedRight = swapped.first { $0.displayID == 3 }!.frame
        XCTAssertEqual(swappedLeft.originX, 1920)
        XCTAssertEqual(swappedRight.originX, 3840)

        XCTAssertTrue(DisplayAlignmentMath.rulerTicks(for: main, along: .right, anchorWorldPt: .infinity).isEmpty)
        XCTAssertTrue(DisplayAlignmentMath.rulerTicks(for: main, along: .right, minorStepMM: 0.0001).isEmpty)

        let extremeProfile = SavedAlignmentProfile(
            topologyKey: DisplayAlignmentMath.topologyKey(forUUIDs: ["L", "M"])!,
            origins: ["L": SavedDisplayOrigin(x: Int32.min, y: 0), "M": SavedDisplayOrigin(x: Int32.min, y: 0)],
            savedAt: Date()
        )
        XCTAssertNotNil(DisplayAlignmentMath.applySavedProfile(extremeProfile, to: [left, main]))
    }
}
