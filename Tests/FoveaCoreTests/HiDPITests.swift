import XCTest
import Foundation
@testable import FoveaCore

final class HiDPITests: XCTestCase {

    func testEncodeAndDecodeScaledModeBigEndian() {
        let encoded = HiDPIService.encodeScaledMode(backingWidth: 3840, backingHeight: 2160)
        XCTAssertEqual(encoded.count, 8)
        // 3840 = 0x00000F00, 2160 = 0x00000870
        XCTAssertEqual([UInt8](encoded), [0x00, 0x00, 0x0F, 0x00, 0x00, 0x00, 0x08, 0x70])

        let decoded = HiDPIService.decodeScaledMode(encoded)
        XCTAssertEqual(decoded?.backingWidth, 3840)
        XCTAssertEqual(decoded?.backingHeight, 2160)

        let ultrawide = HiDPIService.encodeScaledMode(backingWidth: 6880, backingHeight: 2880)
        let decodedUW = HiDPIService.decodeScaledMode(ultrawide)
        XCTAssertEqual(decodedUW?.backingWidth, 6880)
        XCTAssertEqual(decodedUW?.backingHeight, 2880)

        XCTAssertNil(HiDPIService.decodeScaledMode(Data([0x01, 0x02, 0x03, 0x04])))
        XCTAssertNil(HiDPIService.decodeScaledMode(Data(repeating: 0, count: 16)))
    }

    func testSmoothScalingLadderFor1080p() {
        let sizes = HiDPIService.smoothScaledLogicalSizes(nativeWidth: 1920, nativeHeight: 1080)
        XCTAssertFalse(sizes.isEmpty)
        XCTAssertEqual(sizes.first, LogicalResolution(width: 1920, height: 1080))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 1600, height: 900)))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 1440, height: 810)))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 1280, height: 720)))
        assertStrictlyDescendingAndAspectMatched(sizes, nativeWidth: 1920, nativeHeight: 1080)

        let blobs = HiDPIService.generateSmoothScaledModes(nativeWidth: 1920, nativeHeight: 1080)
        XCTAssertEqual(blobs.count, sizes.count)
        let firstDecoded = HiDPIService.decodeScaledMode(blobs[0])
        XCTAssertEqual(firstDecoded?.backingWidth, 3840)
        XCTAssertEqual(firstDecoded?.backingHeight, 2160)
    }

    func testSmoothScalingLadderFor1440p() {
        let sizes = HiDPIService.smoothScaledLogicalSizes(nativeWidth: 2560, nativeHeight: 1440)
        XCTAssertEqual(sizes.first, LogicalResolution(width: 2560, height: 1440))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 2048, height: 1152)))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 1920, height: 1080)))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 1600, height: 900)))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 1280, height: 720)))
        assertStrictlyDescendingAndAspectMatched(sizes, nativeWidth: 2560, nativeHeight: 1440)
    }

    func testSmoothScalingLadderFor4K() {
        let sizes = HiDPIService.smoothScaledLogicalSizes(nativeWidth: 3840, nativeHeight: 2160)
        XCTAssertEqual(sizes.first, LogicalResolution(width: 3840, height: 2160))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 3360, height: 1890)))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 3008, height: 1692)))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 2560, height: 1440)))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 1920, height: 1080)))
        assertStrictlyDescendingAndAspectMatched(sizes, nativeWidth: 3840, nativeHeight: 2160)
    }

    func testSmoothScalingLadderForUltrawide3440x1440() {
        let sizes = HiDPIService.smoothScaledLogicalSizes(nativeWidth: 3440, nativeHeight: 1440)
        XCTAssertEqual(sizes.first, LogicalResolution(width: 3440, height: 1440))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 2560, height: 1072)))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 1720, height: 720)))
        assertStrictlyDescendingAndAspectMatched(sizes, nativeWidth: 3440, nativeHeight: 1440)
    }

    func testSmoothScalingLadderForSuperUltrawide5120x1440() {
        let sizes = HiDPIService.smoothScaledLogicalSizes(nativeWidth: 5120, nativeHeight: 1440)
        XCTAssertEqual(sizes.first, LogicalResolution(width: 5120, height: 1440))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 3840, height: 1080)))
        XCTAssertTrue(sizes.contains(LogicalResolution(width: 2560, height: 720)))
        assertStrictlyDescendingAndAspectMatched(sizes, nativeWidth: 5120, nativeHeight: 1440)
    }

    func testSmoothScalingLadderRejectsZeroDimensions() {
        XCTAssertTrue(HiDPIService.smoothScaledLogicalSizes(nativeWidth: 0, nativeHeight: 0).isEmpty)
        XCTAssertTrue(HiDPIService.smoothScaledLogicalSizes(nativeWidth: 1920, nativeHeight: 0).isEmpty)
        XCTAssertTrue(HiDPIService.smoothScaledLogicalSizes(nativeWidth: -100, nativeHeight: 1080).isEmpty)
    }

    func testOverrideCommandValidationRejectsInvalidInputs() {
        let validMode = HiDPIService.encodeScaledMode(backingWidth: 3840, backingHeight: 2160)

        XCTAssertThrowsError(try HiDPIOverrideCommand.install(
            vendor: 0, product: 0x1234, scaledModes: [validMode], root: "/tmp/test", owner: nil
        )) { error in
            XCTAssertEqual(error as? HiDPIOverrideError, .invalidVendorOrProduct)
        }

        XCTAssertThrowsError(try HiDPIOverrideCommand.install(
            vendor: 0x1e6d, product: 0x5b55, scaledModes: [], root: "/tmp/test", owner: nil
        )) { error in
            XCTAssertEqual(error as? HiDPIOverrideError, .emptyScaledModes)
        }

        XCTAssertThrowsError(try HiDPIOverrideCommand.install(
            vendor: 0x1e6d, product: 0x5b55, scaledModes: [Data([0x01, 0x02, 0x03])], root: "/tmp/test", owner: nil
        )) { error in
            XCTAssertEqual(error as? HiDPIOverrideError, .invalidModeByteLength(index: 0, count: 3))
        }

        let tooSmall = HiDPIService.encodeScaledMode(backingWidth: 100, backingHeight: 100)
        XCTAssertThrowsError(try HiDPIOverrideCommand.install(
            vendor: 0x1e6d, product: 0x5b55, scaledModes: [tooSmall], root: "/tmp/test", owner: nil
        )) { error in
            XCTAssertEqual(error as? HiDPIOverrideError, .invalidModeDimensions(index: 0, width: 100, height: 100))
        }

        let tooLarge = HiDPIService.encodeScaledMode(backingWidth: 20_000, backingHeight: 20_000)
        XCTAssertThrowsError(try HiDPIOverrideCommand.install(
            vendor: 0x1e6d, product: 0x5b55, scaledModes: [tooLarge], root: "/tmp/test", owner: nil
        )) { error in
            XCTAssertEqual(error as? HiDPIOverrideError, .invalidModeDimensions(index: 0, width: 20_000, height: 20_000))
        }

        XCTAssertThrowsError(try HiDPIOverrideCommand.install(
            vendor: 0x1e6d, product: 0x5b55, scaledModes: [validMode], root: "relative/path", owner: nil
        )) { error in
            XCTAssertEqual(error as? HiDPIOverrideError, .invalidRootPath("relative/path"))
        }

        XCTAssertThrowsError(try HiDPIOverrideCommand.install(
            vendor: 0x1e6d, product: 0x5b55, scaledModes: [validMode], root: "/tmp/test/", owner: nil
        )) { error in
            XCTAssertEqual(error as? HiDPIOverrideError, .invalidRootPath("/tmp/test/"))
        }

        XCTAssertThrowsError(try HiDPIOverrideCommand.install(
            vendor: 0x1e6d, product: 0x5b55, scaledModes: [validMode], root: "/tmp/a/../b", owner: nil
        )) { error in
            XCTAssertEqual(error as? HiDPIOverrideError, .invalidRootPath("/tmp/a/../b"))
        }

        XCTAssertThrowsError(try HiDPIOverrideCommand.install(
            vendor: 0x1e6d, product: 0x5b55, scaledModes: [validMode], root: "/tmp/a\r\nb", owner: nil
        )) { error in
            XCTAssertEqual(error as? HiDPIOverrideError, .invalidRootPath("/tmp/a\r\nb"))
        }

        XCTAssertThrowsError(try HiDPIOverrideCommand.install(
            vendor: 0x1e6d, product: 0x5b55, scaledModes: [validMode], root: "/tmp/test", owner: "root:wheel; rm -rf /"
        )) { error in
            XCTAssertEqual(error as? HiDPIOverrideError, .invalidOwner("root:wheel; rm -rf /"))
        }
    }

    func testAppleScriptLiteralEscaping() {
        let escaped = HiDPIOverrideCommand.appleScriptLiteral("echo \"hi\"\nprintf '\\t'")
        XCTAssertEqual(escaped, "echo \\\"hi\\\"\\nprintf '\\\\t'")

        // Grapheme clusters with combining marks and CRLF must be escaped at scalar granularity.
        let combining = "\"\u{0301}\\\u{0301}\r\n"
        let escapedCombining = HiDPIOverrideCommand.appleScriptLiteral(combining)
        XCTAssertEqual(escapedCombining, "\\\"\u{0301}\\\\\u{0301}\\r\\n")
    }

    @MainActor
    func testOverrideInstallMergeAndRemoveInTempDirectory() throws {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-hidpi-test-\(UUID().uuidString)")
        let overridesRoot = tempBase.appendingPathComponent("Overrides With Spaces").path
        try FileManager.default.createDirectory(atPath: overridesRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let vendor: UInt32 = 0x1e6d
        let product: UInt32 = 0x5b55
        let modes1440 = HiDPIService.generateSmoothScaledModes(nativeWidth: 2560, nativeHeight: 1440)
        let service = HiDPIService(overridesRoot: overridesRoot, owner: nil)

        XCTAssertFalse(service.isHiDPIEnabled(vendor: vendor, product: product))
        XCTAssertTrue(service.smoothScalingWouldPrompt(vendor: vendor, product: product, nativeWidth: 2560, nativeHeight: 1440))

        let installScript = try HiDPIOverrideCommand.install(
            vendor: vendor,
            product: product,
            scaledModes: modes1440,
            root: overridesRoot,
            owner: nil
        )
        let installResult = try runShellScript(installScript)
        XCTAssertEqual(installResult.status, 0, "Install failed: \(installResult.stderr)")

        let targetURL = HiDPIOverrideCommand.overrideFileURL(vendor: vendor, product: product, root: overridesRoot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetURL.path))
        XCTAssertTrue(service.isHiDPIEnabled(vendor: vendor, product: product))
        XCTAssertTrue(service.overridePlistMatches(vendor: vendor, product: product, scaledModes: modes1440))
        XCTAssertFalse(service.smoothScalingWouldPrompt(vendor: vendor, product: product, nativeWidth: 2560, nativeHeight: 1440))

        let vendorDir = HiDPIOverrideCommand.overrideDirectoryURL(vendor: vendor, root: overridesRoot)
        let vendorContents = try FileManager.default.contentsOfDirectory(atPath: vendorDir.path)
        XCTAssertEqual(vendorContents, ["DisplayProductID-5b55"])

        let removeScript = try HiDPIOverrideCommand.remove(
            vendor: vendor,
            product: product,
            root: overridesRoot,
            owner: nil
        )
        let removeResult = try runShellScript(removeScript)
        XCTAssertEqual(removeResult.status, 0, "Remove failed: \(removeResult.stderr)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vendorDir.path))
        XCTAssertFalse(service.isHiDPIEnabled(vendor: vendor, product: product))

        let removeAgain = try runShellScript(removeScript)
        XCTAssertEqual(removeAgain.status, 0)
    }

    @MainActor
    func testOverrideMergePreservesUnrelatedKeysOnInstallAndRemove() throws {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-hidpi-merge-\(UUID().uuidString)")
        let overridesRoot = tempBase.path
        let vendor: UInt32 = 0x10ac
        let product: UInt32 = 0xa0b1

        let vendorDir = HiDPIOverrideCommand.overrideDirectoryURL(vendor: vendor, root: overridesRoot)
        let targetURL = HiDPIOverrideCommand.overrideFileURL(vendor: vendor, product: product, root: overridesRoot)
        try FileManager.default.createDirectory(at: vendorDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let customEDID = Data([0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00])
        let existingPlist: [String: Any] = [
            "DisplayVendorID": NSNumber(value: vendor),
            "DisplayProductID": NSNumber(value: product),
            "DisplayProductName": "Dell UltraSharp Custom",
            "IODisplayEDID": customEDID,
            "CustomToolFlag": NSNumber(value: true),
            "scale-resolutions": [HiDPIService.encodeScaledMode(backingWidth: 1600, backingHeight: 900)]
        ]
        let existingBytes = try PropertyListSerialization.data(
            fromPropertyList: existingPlist,
            format: .xml,
            options: 0
        )
        try existingBytes.write(to: targetURL)

        let newModes = [
            HiDPIService.encodeScaledMode(backingWidth: 5120, backingHeight: 2880),
            HiDPIService.encodeScaledMode(backingWidth: 3840, backingHeight: 2160)
        ]
        let installScript = try HiDPIOverrideCommand.install(
            vendor: vendor,
            product: product,
            scaledModes: newModes,
            root: overridesRoot,
            owner: nil
        )
        let installRun = try runShellScript(installScript)
        XCTAssertEqual(installRun.status, 0, "Merge install failed: \(installRun.stderr)")

        let mergedDict = try readPlistDict(at: targetURL)
        XCTAssertEqual(mergedDict["DisplayProductName"] as? String, "Dell UltraSharp Custom")
        XCTAssertEqual(mergedDict["IODisplayEDID"] as? Data, customEDID)
        XCTAssertEqual((mergedDict["CustomToolFlag"] as? NSNumber)?.boolValue, true)
        XCTAssertEqual(mergedDict["scale-resolutions"] as? [Data], newModes)

        let removeScript = try HiDPIOverrideCommand.remove(
            vendor: vendor,
            product: product,
            root: overridesRoot,
            owner: nil
        )
        let removeRun = try runShellScript(removeScript)
        XCTAssertEqual(removeRun.status, 0, "Merge remove failed: \(removeRun.stderr)")

        XCTAssertTrue(FileManager.default.fileExists(atPath: targetURL.path))
        let afterRemoveDict = try readPlistDict(at: targetURL)
        XCTAssertNil(afterRemoveDict["scale-resolutions"])
        XCTAssertEqual(afterRemoveDict["DisplayProductName"] as? String, "Dell UltraSharp Custom")
        XCTAssertEqual(afterRemoveDict["IODisplayEDID"] as? Data, customEDID)
        XCTAssertEqual((afterRemoveDict["CustomToolFlag"] as? NSNumber)?.boolValue, true)
    }

    func testOverrideScriptsRefuseSymlinkTargets() throws {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-hidpi-symlink-\(UUID().uuidString)")
        let overridesRoot = tempBase.appendingPathComponent("Overrides").path
        let decoyFile = tempBase.appendingPathComponent("decoy.txt")
        let vendor: UInt32 = 0x1e6d
        let product: UInt32 = 0x9999

        let vendorDir = HiDPIOverrideCommand.overrideDirectoryURL(vendor: vendor, root: overridesRoot)
        let targetURL = HiDPIOverrideCommand.overrideFileURL(vendor: vendor, product: product, root: overridesRoot)
        try FileManager.default.createDirectory(at: vendorDir, withIntermediateDirectories: true)
        try "UNTAMPERED".write(to: decoyFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: targetURL, withDestinationURL: decoyFile)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let modes = [HiDPIService.encodeScaledMode(backingWidth: 3840, backingHeight: 2160)]
        let installScript = try HiDPIOverrideCommand.install(
            vendor: vendor, product: product, scaledModes: modes, root: overridesRoot, owner: nil
        )
        let installRun = try runShellScript(installScript)
        XCTAssertNotEqual(installRun.status, 0, "Install must refuse symlink target")
        XCTAssertEqual(try String(contentsOf: decoyFile, encoding: .utf8), "UNTAMPERED")

        let removeScript = try HiDPIOverrideCommand.remove(
            vendor: vendor, product: product, root: overridesRoot, owner: nil
        )
        let removeRun = try runShellScript(removeScript)
        XCTAssertNotEqual(removeRun.status, 0, "Remove must refuse symlink target")
        XCTAssertEqual(try String(contentsOf: decoyFile, encoding: .utf8), "UNTAMPERED")
    }

    func testDisplayModeDeduplicationAndSorting() {
        let modes: [DisplayMode] = [
            DisplayMode(id: 10, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60, isHiDPI: true, isNative: true),
            DisplayMode(id: 10, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60, isHiDPI: true, isNative: true),
            DisplayMode(id: 20, width: 2560, height: 1440, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60.0, isHiDPI: true, isNative: false),
            DisplayMode(id: 21, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60.02, isHiDPI: true, isNative: true),
            DisplayMode(id: 22, width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 60, isHiDPI: false, isNative: false),
            DisplayMode(id: 23, width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 120, isHiDPI: false, isNative: false),
            DisplayMode(id: 24, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 120, isHiDPI: true, isNative: true, isVariableRefresh: false),
            DisplayMode(id: 25, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 120, isHiDPI: true, isNative: true, isVariableRefresh: true),
            DisplayMode(id: 30, width: 3840, height: 2160, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60, isHiDPI: false, isNative: true)
        ]

        let sorted = ResolutionService.deduplicateAndSort(modes)
        XCTAssertEqual(sorted.map(\.id), [30, 25, 24, 21, 23, 22, 10])
    }

    func testRefreshRateMatchingAndDistinctLogicalModes() {
        let modes: [DisplayMode] = [
            DisplayMode(id: 1, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60, isHiDPI: true, isNative: true),
            DisplayMode(id: 2, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 120, isHiDPI: true, isNative: true),
            DisplayMode(id: 3, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 144, isHiDPI: true, isNative: true),
            DisplayMode(id: 4, width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 144, isHiDPI: false, isNative: false),
            DisplayMode(id: 5, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60, isHiDPI: true, isNative: false),
            DisplayMode(id: 6, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 120, isHiDPI: true, isNative: false)
        ]

        let rates = ResolutionService.refreshRates(forWidth: 2560, height: 1440, isHiDPI: true, in: modes)
        XCTAssertEqual(rates.map(\.refreshRate), [144, 120, 60])

        let match120 = ResolutionService.bestMatchingMode(
            forWidth: 2560, height: 1440, preferHiDPI: true, preferredRefreshRate: 119.88, in: modes
        )
        XCTAssertEqual(match120?.id, 2)

        let matchMax = ResolutionService.bestMatchingMode(
            forWidth: 2560, height: 1440, preferHiDPI: true, preferredRefreshRate: nil, in: modes
        )
        XCTAssertEqual(matchMax?.id, 3)

        let fallback = ResolutionService.bestMatchingMode(
            forWidth: 1920, height: 1080, preferHiDPI: false, preferredRefreshRate: 60, in: modes
        )
        XCTAssertEqual(fallback?.id, 5)

        let distinct = ResolutionService.distinctLogicalModes(from: modes, preferredRefreshRate: 120)
        XCTAssertEqual(distinct.map(\.id), [2, 4, 6])
    }

    func testWakeSnapshotResolutionAndVRRDetection() {
        let available: [DisplayMode] = [
            DisplayMode(id: 100, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60, isHiDPI: true, isNative: true),
            DisplayMode(id: 101, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 120, isHiDPI: true, isNative: true)
        ]

        let snapExact = DisplayModeSnapshot(
            width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880,
            refreshRate: 120, isHiDPI: true, isVirtualMirrorStop: false, modeID: 101
        )
        XCTAssertEqual(ResolutionService.resolveRestoreMode(for: snapExact, from: available)?.id, 101)

        let snapRenumbered = DisplayModeSnapshot(
            width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880,
            refreshRate: 120, isHiDPI: true, isVirtualMirrorStop: false, modeID: 999
        )
        XCTAssertEqual(ResolutionService.resolveRestoreMode(for: snapRenumbered, from: available)?.id, 101)

        let records = [
            CGSModeRecord(id: 1, width: 2560, height: 1440, freq: 120, density: 2.0, flags: 0x0000_0007),
            CGSModeRecord(id: 2, width: 2560, height: 1440, freq: 120, density: 2.0, flags: 0x0000_0087),
            CGSModeRecord(id: 3, width: 2560, height: 1440, freq: 60, density: 2.0, flags: 0x0000_0007)
        ]
        XCTAssertEqual(ResolutionService.detectVariableRefreshModeIDs(from: records, isVRR: nil), [2])
        XCTAssertEqual(ResolutionService.detectVariableRefreshModeIDs(from: records, isVRR: { $0 == 1 }), [1])
    }

    @MainActor
    func testVirtualMirrorStopsAndPairedModes() {
        for (w, h) in [(1920, 1080), (2560, 1440), (3840, 2160), (3440, 1440)] {
            let stops = MirroredModeService.availableVirtualStops(nativeWidth: w, nativeHeight: h, refreshRate: 60)
            XCTAssertFalse(stops.isEmpty, "Expected virtual stops for \(w)x\(h)")
            XCTAssertLessThanOrEqual(stops.count, 14)
            for stop in stops {
                XCTAssertTrue(stop.isVirtualMirrorStop)
                XCTAssertTrue(stop.isHiDPI)
                XCTAssertEqual(stop.pixelWidth, stop.width * 2)
                XCTAssertEqual(stop.pixelHeight, stop.height * 2)
            }

            let logicals = stops.map { LogicalResolution(width: $0.width, height: $0.height) }
            let paired = MirroredModeService.buildPairedVirtualModes(stops: logicals, refreshRate: 60)
            for stop in logicals {
                XCTAssertTrue(paired.contains(.init(width: UInt32(stop.width * 2), height: UInt32(stop.height * 2), refreshRate: 60)))
                XCTAssertTrue(paired.contains(.init(width: UInt32(stop.width), height: UInt32(stop.height), refreshRate: 60)))
            }
        }

        XCTAssertEqual(MirroredModeService.defaultTargetStop(nativeWidth: 3840, nativeHeight: 2160), LogicalResolution(width: 2560, height: 1440))
        XCTAssertEqual(MirroredModeService.defaultTargetStop(nativeWidth: 2560, nativeHeight: 1440), LogicalResolution(width: 1920, height: 1080))
        XCTAssertEqual(MirroredModeService.defaultTargetStop(nativeWidth: 1920, nativeHeight: 1080), LogicalResolution(width: 1920, height: 1080))
        XCTAssertEqual(MirroredModeService.defaultTargetStop(nativeWidth: 3440, nativeHeight: 1440), LogicalResolution(width: 2560, height: 1072))
    }

    @MainActor
    func testPanelDismissSuppressorReferenceCounting() {
        let center = NotificationCenter()
        let suppressor = PanelDismissSuppressor(notificationCenter: center)
        var events: [Bool] = []
        let observer = center.addObserver(forName: .foveaPanelSuppressDismissChanged, object: nil, queue: nil) { note in
            if let value = DisplayNotifications.suppressDismissValue(from: note) {
                events.append(value)
            }
        }
        defer { center.removeObserver(observer) }

        let t1 = suppressor.beginSuppression()
        let t2 = suppressor.beginSuppression()
        XCTAssertTrue(suppressor.isSuppressed)
        XCTAssertEqual(events, [true])

        suppressor.endSuppressionImmediately(t1)
        XCTAssertTrue(suppressor.isSuppressed)
        XCTAssertEqual(events, [true])

        suppressor.endSuppressionImmediately(t2)
        XCTAssertFalse(suppressor.isSuppressed)
        XCTAssertEqual(events, [true, false])
    }

    func testDisplayColorModeParsingBadgesAndSummary() {
        let rgb10Full = DisplayColorMode(
            id: 1, width: 3840, height: 2160, refreshRate: 60,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "SDR"
        )
        XCTAssertEqual(rgb10Full.bitDepthLabel, "10-bit")
        XCTAssertEqual(rgb10Full.baseEncoding, "RGB")
        XCTAssertNil(rgb10Full.chromaSubsampling)
        XCTAssertEqual(rgb10Full.colorEncoding, "RGB")
        XCTAssertEqual(rgb10Full.isFullRange, true)
        XCTAssertEqual(rgb10Full.rangeLabel, "全范围")
        XCTAssertFalse(rgb10Full.isHDR)
        XCTAssertEqual(rgb10Full.dynamicRangeLabel, "SDR")
        XCTAssertEqual(rgb10Full.compactSummary, "10-bit RGB")

        let ycbcr422Limited = DisplayColorMode(
            id: 2, width: 3840, height: 2160, refreshRate: 144,
            bitDepth: 8, colorMode: "YCbCr422LimitedRange", hdrMode: "SDR"
        )
        XCTAssertEqual(ycbcr422Limited.bitDepthLabel, "8-bit")
        XCTAssertEqual(ycbcr422Limited.baseEncoding, "YCbCr")
        XCTAssertEqual(ycbcr422Limited.chromaSubsampling, "4:2:2")
        XCTAssertEqual(ycbcr422Limited.colorEncoding, "YCbCr 4:2:2")
        XCTAssertEqual(ycbcr422Limited.isFullRange, false)
        XCTAssertEqual(ycbcr422Limited.rangeLabel, "有限范围")
        XCTAssertEqual(ycbcr422Limited.compactSummary, "8-bit YCbCr")

        let hdr10Mode = DisplayColorMode(
            id: 3, width: 3840, height: 2160, refreshRate: 120,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "HDR10"
        )
        XCTAssertTrue(hdr10Mode.isHDR)
        XCTAssertEqual(hdr10Mode.dynamicRangeLabel, "HDR10")
        XCTAssertEqual(hdr10Mode.compactSummary, "10-bit RGB HDR10")

        let ycbcr420 = DisplayColorMode(
            id: 4, width: 3840, height: 2160, refreshRate: 120,
            bitDepth: 10, colorMode: "YCbCr420", hdrMode: "DolbyVision"
        )
        XCTAssertEqual(ycbcr420.chromaSubsampling, "4:2:0")
        XCTAssertEqual(ycbcr420.colorEncoding, "YCbCr 4:2:0")
        XCTAssertNil(ycbcr420.isFullRange)
        XCTAssertNil(ycbcr420.rangeLabel)
        XCTAssertEqual(ycbcr420.dynamicRangeLabel, "Dolby Vision")
    }

    func testDisplayColorModeSnapshotSortingPreferredAndOtherRefreshCount() {
        let rgb8Full120 = DisplayColorMode(
            id: 10, width: 3840, height: 2160, refreshRate: 120.0,
            bitDepth: 8, colorMode: "RGBFullRange", hdrMode: "SDR", isVRR: false
        )
        let rgb8Lim120 = DisplayColorMode(
            id: 11, width: 3840, height: 2160, refreshRate: 120.0,
            bitDepth: 8, colorMode: "RGBLimitedRange", hdrMode: "SDR", isVRR: false
        )
        let y444_10_120 = DisplayColorMode(
            id: 12, width: 3840, height: 2160, refreshRate: 120.0,
            bitDepth: 10, colorMode: "YCbCr444FullRange", hdrMode: "SDR", isVRR: false
        )
        let y422_8_120 = DisplayColorMode(
            id: 13, width: 3840, height: 2160, refreshRate: 120.0,
            bitDepth: 8, colorMode: "YCbCr422LimitedRange", hdrMode: "SDR", isVRR: false
        )
        let hdr10_120 = DisplayColorMode(
            id: 14, width: 3840, height: 2160, refreshRate: 120.0,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "HDR10", isVRR: false
        )
        let vrr120 = DisplayColorMode(
            id: 15, width: 3840, height: 2160, refreshRate: 120.0,
            bitDepth: 8, colorMode: "RGBFullRange", hdrMode: "SDR", isVRR: true
        )
        let rgb10Full60 = DisplayColorMode(
            id: 20, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "SDR", isVRR: false
        )
        let rgb10Full60VRR = DisplayColorMode(
            id: 21, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "SDR", isVRR: true
        )
        let y420HDR60 = DisplayColorMode(
            id: 22, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 10, colorMode: "YCbCr420LimitedRange", hdrMode: "HDR10", isVRR: false
        )
        let rgb8Full60 = DisplayColorMode(
            id: 23, width: 3840, height: 2160, refreshRate: 60.0,
            bitDepth: 8, colorMode: "RGBFullRange", hdrMode: "SDR", isVRR: false
        )
        let otherRes = DisplayColorMode(
            id: 30, width: 1920, height: 1080, refreshRate: 60.0,
            bitDepth: 12, colorMode: "RGBFullRange", hdrMode: "SDR", isVRR: false
        )

        let snapshot = DisplayColorModeService.buildSnapshot(
            current: y422_8_120,
            availableModes: [
                hdr10_120, y422_8_120, rgb8Lim120, y444_10_120, rgb8Full120,
                vrr120, rgb10Full60, rgb10Full60VRR, y420HDR60, rgb8Full60, otherRes
            ],
            preferredMode: rgb8Full60
        )

        XCTAssertEqual(snapshot.compatibleModes.map(\.id), [10, 11, 12, 13, 14])
        XCTAssertTrue(snapshot.compatibleModes[0].isPreferred)
        XCTAssertFalse(snapshot.compatibleModes[1].isPreferred)
        XCTAssertFalse(snapshot.compatibleModes[4].isPreferred)
        XCTAssertEqual(snapshot.current.id, 13)
        XCTAssertTrue(snapshot.canSet)
        XCTAssertEqual(snapshot.otherRefreshModeCount, 2)

        let single = DisplayColorModeService.buildSnapshot(
            current: rgb8Full120,
            availableModes: [rgb8Full120],
            preferredMode: rgb8Full120
        )
        XCTAssertFalse(single.canSet)
        XCTAssertTrue(single.current.isPreferred)
        XCTAssertEqual(single.otherRefreshModeCount, 0)
    }

    func testSavedColorModeRestoresAcrossResolutionRefreshAndBitDepthFallback() {
        let timingSaved = DisplayTiming(width: 2048, height: 858, pixelWidth: 4096, pixelHeight: 1716, refreshRate: 100)
        let timingNewRes = DisplayTiming(width: 1920, height: 804, pixelWidth: 3840, pixelHeight: 1608, refreshRate: 100)
        let timingNewRefresh = DisplayTiming(width: 2048, height: 858, pixelWidth: 4096, pixelHeight: 1716, refreshRate: 60)

        let savedRGB8 = SavedColorMode(
            DisplayColorMode(
                id: 1, width: 4096, height: 1716, refreshRate: 100,
                bitDepth: 8, colorMode: "RGBFullRange", hdrMode: "SDR"
            ),
            timing: timingSaved
        )

        let rgb8AtNewRes = DisplayColorMode(
            id: 10, width: 3440, height: 1440, refreshRate: 100,
            bitDepth: 8, colorMode: "rgbfullrange", hdrMode: "sdr"
        )
        let ycbcr8Limited = DisplayColorMode(
            id: 11, width: 3440, height: 1440, refreshRate: 100,
            bitDepth: 8, colorMode: "YCbCr444LimitedRange", hdrMode: "SDR", isPreferred: true
        )

        let driftedAfterReplug = DisplayColorModeSnapshot(
            current: ycbcr8Limited,
            compatibleModes: [rgb8AtNewRes, ycbcr8Limited]
        )
        XCTAssertEqual(
            DisplayColorModeService.selectRestoreCandidate(
                saved: savedRGB8,
                currentTiming: timingNewRes,
                snapshot: driftedAfterReplug
            )?.id,
            10
        )

        let rgb8At60 = DisplayColorMode(
            id: 12, width: 4096, height: 1716, refreshRate: 60,
            bitDepth: 8, colorMode: "RGBFullRange", hdrMode: "SDR"
        )
        let driftedAt60 = DisplayColorModeSnapshot(
            current: DisplayColorMode(
                id: 13, width: 4096, height: 1716, refreshRate: 60,
                bitDepth: 8, colorMode: "YCbCr444LimitedRange", hdrMode: "SDR"
            ),
            compatibleModes: [rgb8At60, ycbcr8Limited]
        )
        XCTAssertEqual(
            DisplayColorModeService.selectRestoreCandidate(
                saved: savedRGB8,
                currentTiming: timingNewRefresh,
                snapshot: driftedAt60
            )?.id,
            12
        )

        let alignedDifferentID = DisplayColorModeSnapshot(
            current: rgb8AtNewRes,
            compatibleModes: [rgb8AtNewRes, ycbcr8Limited]
        )
        XCTAssertNil(
            DisplayColorModeService.selectRestoreCandidate(
                saved: savedRGB8,
                currentTiming: timingNewRes,
                snapshot: alignedDifferentID
            )
        )

        let savedRGB12 = SavedColorMode(
            DisplayColorMode(
                id: 20, width: 3840, height: 2160, refreshRate: 60,
                bitDepth: 12, colorMode: "RGBFullRange", hdrMode: "SDR"
            ),
            timing: timingSaved
        )
        let rgb8Fallback = DisplayColorMode(
            id: 21, width: 3840, height: 2160, refreshRate: 144,
            bitDepth: 8, colorMode: "RGBFullRange", hdrMode: "SDR"
        )
        let rgb10Fallback = DisplayColorMode(
            id: 22, width: 3840, height: 2160, refreshRate: 144,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "SDR"
        )
        let hdr10RGB = DisplayColorMode(
            id: 23, width: 3840, height: 2160, refreshRate: 144,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "HDR10"
        )
        let fallbackDrifted = DisplayColorModeSnapshot(
            current: ycbcr8Limited,
            compatibleModes: [rgb8Fallback, ycbcr8Limited, rgb10Fallback, hdr10RGB]
        )
        XCTAssertEqual(
            DisplayColorModeService.selectRestoreCandidate(
                saved: savedRGB12,
                currentTiming: timingNewRes,
                snapshot: fallbackDrifted
            )?.id,
            22
        )

        let fallbackAlreadyActive = DisplayColorModeSnapshot(
            current: rgb10Fallback,
            compatibleModes: [rgb8Fallback, rgb10Fallback, ycbcr8Limited]
        )
        XCTAssertNil(
            DisplayColorModeService.selectRestoreCandidate(
                saved: savedRGB12,
                currentTiming: timingNewRes,
                snapshot: fallbackAlreadyActive
            )
        )
    }

    func testScheduleDeadlineMergingPreservesLongerHorizon() {
        let now: UInt64 = 1_000_000_000
        let initial: [UInt64] = [
            now + 500_000_000,
            now + 1_500_000_000,
            now + 3_000_000_000,
            now + 5_000_000_000
        ]
        let laterShort: [UInt64] = [
            now + 1_100_000_000,
            now + 1_600_000_000
        ]
        let merged = DisplayColorModeService.mergeDeadlines(
            existing: initial,
            incoming: laterShort,
            now: now + 700_000_000
        )
        XCTAssertEqual(merged, [
            now + 1_100_000_000,
            now + 1_600_000_000,
            now + 3_000_000_000,
            now + 5_000_000_000
        ])
    }

    func testArrangementSecondaryLeftOfMainPreservesEdgeAndAlignments() {
        let main = DisplayFrame(id: 1, originX: 0, originY: 0, width: 2560, height: 1440)

        let leftTop = DisplayFrame(id: 2, originX: -1920, originY: 0, width: 1920, height: 804)
        let originsTop = DisplayArrangementMath.computeOriginsForReplacement(
            replacing: 2, with: 99, newSize: (2560, 1072), currentFrames: [main, leftTop]
        )
        XCTAssertEqual(originFor(99, in: originsTop)?.x, -2560)
        XCTAssertEqual(originFor(99, in: originsTop)?.y, 0)
        XCTAssertEqual(originFor(1, in: originsTop)?.x, 0)
        XCTAssertEqual(originFor(1, in: originsTop)?.y, 0)

        let leftBottom = DisplayFrame(id: 2, originX: -1920, originY: 636, width: 1920, height: 804)
        let originsBottom = DisplayArrangementMath.computeOriginsForReplacement(
            replacing: 2, with: 99, newSize: (2560, 1072), currentFrames: [main, leftBottom]
        )
        XCTAssertEqual(originFor(99, in: originsBottom)?.x, -2560)
        XCTAssertEqual(originFor(99, in: originsBottom)?.y, 368)

        let leftCentered = DisplayFrame(id: 2, originX: -1920, originY: 318, width: 1920, height: 804)
        let originsCentered = DisplayArrangementMath.computeOriginsForReplacement(
            replacing: 2, with: 99, newSize: (2560, 1072), currentFrames: [main, leftCentered]
        )
        XCTAssertEqual(originFor(99, in: originsCentered)?.x, -2560)
        XCTAssertEqual(originFor(99, in: originsCentered)?.y, 184)
    }

    func testArrangementSecondaryRightAboveAndBelowMain() {
        let main = DisplayFrame(id: 1, originX: 0, originY: 0, width: 2560, height: 1440)

        let rightBottom = DisplayFrame(id: 2, originX: 2560, originY: 636, width: 1920, height: 804)
        let originsRight = DisplayArrangementMath.computeOriginsForReplacement(
            replacing: 2, with: 99, newSize: (2560, 1072), currentFrames: [main, rightBottom]
        )
        XCTAssertEqual(originFor(99, in: originsRight)?.x, 2560)
        XCTAssertEqual(originFor(99, in: originsRight)?.y, 368)

        let aboveCentered = DisplayFrame(id: 2, originX: 320, originY: -804, width: 1920, height: 804)
        let originsAbove = DisplayArrangementMath.computeOriginsForReplacement(
            replacing: 2, with: 99, newSize: (2560, 1072), currentFrames: [main, aboveCentered]
        )
        XCTAssertEqual(originFor(99, in: originsAbove)?.x, 0)
        XCTAssertEqual(originFor(99, in: originsAbove)?.y, -1072)

        let belowRightAligned = DisplayFrame(id: 2, originX: 640, originY: 1440, width: 1920, height: 804)
        let originsBelow = DisplayArrangementMath.computeOriginsForReplacement(
            replacing: 2, with: 99, newSize: (1600, 900), currentFrames: [main, belowRightAligned]
        )
        XCTAssertEqual(originFor(99, in: originsBelow)?.x, 960)
        XCTAssertEqual(originFor(99, in: originsBelow)?.y, 1440)
    }

    func testArrangementMainDisplayReplacementShiftsNeighborsCleanly() {
        let main = DisplayFrame(id: 1, originX: 0, originY: 0, width: 1920, height: 804)
        let right = DisplayFrame(id: 2, originX: 1920, originY: -636, width: 2560, height: 1440)
        let below = DisplayFrame(id: 3, originX: 0, originY: 804, width: 1920, height: 1080)

        let origins = DisplayArrangementMath.computeOriginsForReplacement(
            replacing: 1, with: 99, newSize: (2560, 1072), currentFrames: [main, right, below]
        )

        XCTAssertEqual(originFor(99, in: origins)?.x, 0)
        XCTAssertEqual(originFor(99, in: origins)?.y, 0)
        XCTAssertEqual(originFor(2, in: origins)?.x, 2560)
        XCTAssertEqual(originFor(2, in: origins)?.y, -368)
        XCTAssertEqual(originFor(3, in: origins)?.x, 0)
        XCTAssertEqual(originFor(3, in: origins)?.y, 1072)
    }

    func testArrangementUnmirrorRestorePreservesVirtualPositionBackToPhysical() {
        let main = DisplayFrame(id: 1, originX: 0, originY: 0, width: 2560, height: 1440)
        let virtualMirror = DisplayFrame(id: 99, originX: -2560, originY: 368, width: 2560, height: 1072)

        let origins = DisplayArrangementMath.computeOriginsForReplacement(
            replacing: 99, with: 2, newSize: (1920, 804), currentFrames: [main, virtualMirror]
        )
        XCTAssertEqual(originFor(2, in: origins)?.x, -1920)
        XCTAssertEqual(originFor(2, in: origins)?.y, 636)
        XCTAssertEqual(originFor(1, in: origins)?.x, 0)
        XCTAssertEqual(originFor(1, in: origins)?.y, 0)
    }

    private func originFor(
        _ id: CGDirectDisplayID,
        in origins: [(id: CGDirectDisplayID, x: Int32, y: Int32)]
    ) -> (x: Int32, y: Int32)? {
        origins.first(where: { $0.id == id }).map { ($0.x, $0.y) }
    }

    func testAlignmentDetectSeamsSideBySideStackedAndThreeMonitors() {
        let main = AlignedDisplaySnapshot(
            displayID: 1, name: "27G7S-PRO",
            frame: DisplayFrame(id: 1, originX: 0, originY: 0, width: 2560, height: 1440),
            physicalSizeMM: CGSize(width: 597, height: 336)
        )
        let left = AlignedDisplaySnapshot(
            displayID: 2, name: "Mi Monitor",
            frame: DisplayFrame(id: 2, originX: -1920, originY: 318, width: 1920, height: 804),
            physicalSizeMM: CGSize(width: 797, height: 334)
        )
        let above = AlignedDisplaySnapshot(
            displayID: 3, name: "Top Panel",
            frame: DisplayFrame(id: 3, originX: 320, originY: -1080, width: 1920, height: 1080),
            physicalSizeMM: CGSize(width: 527, height: 296)
        )

        let seams = DisplayAlignmentMath.detectSeams(in: [left, main, above])
        XCTAssertEqual(seams.count, 2)

        let vertical = seams.first { $0.isVerticalSeam }
        XCTAssertEqual(vertical?.displayA, 2)
        XCTAssertEqual(vertical?.edgeA, .right)
        XCTAssertEqual(vertical?.displayB, 1)
        XCTAssertEqual(vertical?.edgeB, .left)
        XCTAssertEqual(vertical?.seamCoordinate, 0)
        XCTAssertEqual(vertical?.passableRange, 318.0...1122.0)

        let horizontal = seams.first { !$0.isVerticalSeam }
        XCTAssertEqual(horizontal?.displayA, 3)
        XCTAssertEqual(horizontal?.edgeA, .bottom)
        XCTAssertEqual(horizontal?.displayB, 1)
        XCTAssertEqual(horizontal?.edgeB, .top)
        XCTAssertEqual(horizontal?.seamCoordinate, 0)
        XCTAssertEqual(horizontal?.passableRange, 320.0...2240.0)
    }

    func testAlignmentPreviewDragClampMagneticSnapAndDraggingMain() {
        let main = AlignedDisplaySnapshot(
            displayID: 1, name: "Main",
            frame: DisplayFrame(id: 1, originX: 0, originY: 0, width: 2560, height: 1440),
            physicalSizeMM: CGSize(width: 600, height: 340)
        )
        let secondary = AlignedDisplaySnapshot(
            displayID: 2, name: "Left",
            frame: DisplayFrame(id: 2, originX: -1920, originY: 300, width: 1920, height: 800),
            physicalSizeMM: CGSize(width: 800, height: 320)
        )
        let displays = [main, secondary]
        let seam = DisplayAlignmentMath.detectSeams(in: displays)[0]

        let snappedCenter = DisplayAlignmentMath.previewDrag(
            draggingDisplayID: 2, along: seam, deltaPoints: 16, snapEnabled: true, in: displays
        )
        XCTAssertEqual(snappedCenter.displays[1].frame.originY, 320)
        XCTAssertEqual(snappedCenter.snapLabel, "居中对齐")
        XCTAssertEqual(snappedCenter.appliedDeltaPoints, 20, accuracy: 0.01)
        XCTAssertEqual(snappedCenter.appliedDeltaMM, 8.0, accuracy: 0.01)

        let unsnapped = DisplayAlignmentMath.previewDrag(
            draggingDisplayID: 2, along: seam, deltaPoints: 16, snapEnabled: false, in: displays
        )
        XCTAssertEqual(unsnapped.displays[1].frame.originY, 316)
        XCTAssertNil(unsnapped.snapLabel)

        let clampedBottom = DisplayAlignmentMath.previewDrag(
            draggingDisplayID: 2, along: seam, deltaPoints: 5000, snapEnabled: false, minOverlap: 48, in: displays
        )
        XCTAssertEqual(clampedBottom.displays[1].frame.originY, 1392)

        let clampedTop = DisplayAlignmentMath.previewDrag(
            draggingDisplayID: 2, along: seam, deltaPoints: -5000, snapEnabled: false, minOverlap: 48, in: displays
        )
        XCTAssertEqual(clampedTop.displays[1].frame.originY, -752)

        let dragMain = DisplayAlignmentMath.previewDrag(
            draggingDisplayID: 1, along: seam, deltaPoints: 30, snapEnabled: false, in: displays
        )
        XCTAssertEqual(dragMain.displays[0].frame.originX, 0)
        XCTAssertEqual(dragMain.displays[0].frame.originY, 0)
        XCTAssertEqual(dragMain.displays[1].frame.originY, 270)
        XCTAssertEqual(dragMain.appliedDeltaPoints, 30, accuracy: 0.01)
    }

    func testAlignmentQuickAlignAndSwapSides() {
        let main = AlignedDisplaySnapshot(
            displayID: 1, name: "Main",
            frame: DisplayFrame(id: 1, originX: 0, originY: 0, width: 2560, height: 1440),
            physicalSizeMM: CGSize(width: 600, height: 340)
        )
        let secondary = AlignedDisplaySnapshot(
            displayID: 2, name: "Side",
            frame: DisplayFrame(id: 2, originX: -1920, originY: 200, width: 1920, height: 804),
            physicalSizeMM: CGSize(width: 800, height: 334)
        )
        let displays = [main, secondary]
        let seam = DisplayAlignmentMath.detectSeams(in: displays)[0]

        let topAligned = DisplayAlignmentMath.quickAlign(seam: seam, mode: .leading, in: displays)
        XCTAssertEqual(topAligned[0].frame.originY, 0)
        XCTAssertEqual(topAligned[1].frame.originY, 0)

        let centerAligned = DisplayAlignmentMath.quickAlign(seam: seam, mode: .center, in: displays)
        XCTAssertEqual(centerAligned[1].frame.originY, 318)

        let bottomAligned = DisplayAlignmentMath.quickAlign(seam: seam, mode: .trailing, in: displays)
        XCTAssertEqual(bottomAligned[1].frame.originY, 636)

        let swappedToRight = DisplayAlignmentMath.swapSides(seam: seam, in: centerAligned)
        XCTAssertEqual(swappedToRight[0].frame.originX, 0)
        XCTAssertEqual(swappedToRight[0].frame.originY, 0)
        XCTAssertEqual(swappedToRight[1].frame.originX, 2560)
        XCTAssertEqual(swappedToRight[1].frame.originY, 318)

        let swappedSeam = DisplayAlignmentMath.detectSeams(in: swappedToRight)[0]
        XCTAssertEqual(swappedSeam.id, seam.id)
        let swappedBack = DisplayAlignmentMath.swapSides(seam: swappedSeam, in: swappedToRight)
        XCTAssertEqual(swappedBack[1].frame.originX, -1920)
        XCTAssertEqual(swappedBack[1].frame.originY, 318)
    }

    func testAlignmentRulerTicksWorldAlignedAcrossBezels() {
        let displayA = AlignedDisplaySnapshot(
            displayID: 1, name: "A",
            frame: DisplayFrame(id: 1, originX: 0, originY: 0, width: 2000, height: 1000),
            physicalSizeMM: CGSize(width: 500, height: 250)
        )
        let displayB = AlignedDisplaySnapshot(
            displayID: 2, name: "B",
            frame: DisplayFrame(id: 2, originX: -2000, originY: 40, width: 2000, height: 1000),
            physicalSizeMM: CGSize(width: 500, height: 250)
        )

        let ticksA = DisplayAlignmentMath.rulerTicks(for: displayA, along: .left, minorStepMM: 2.0, majorEvery: 5)
        let ticksB = DisplayAlignmentMath.rulerTicks(for: displayB, along: .right, minorStepMM: 2.0, majorEvery: 5)

        XCTAssertEqual(ticksA.first?.worldMM, 0)
        XCTAssertEqual(ticksA.first?.localOffsetPt, 0)
        XCTAssertEqual(ticksA.first?.isMajor, true)
        XCTAssertEqual(ticksA.last?.worldMM, 250)

        let tick10A = ticksA.first { $0.worldMM == 10 }
        let tick10B = ticksB.first { $0.worldMM == 10 }
        XCTAssertEqual(tick10A?.localOffsetPt, 40)
        XCTAssertEqual(tick10B?.localOffsetPt, 0)
        XCTAssertEqual(tick10A?.isMajor, true)
        XCTAssertEqual(tick10B?.isMajor, true)

        let fineTicks = DisplayAlignmentMath.rulerTicks(for: displayA, along: .left, minorStepMM: 1.0, majorEvery: 10)
        XCTAssertEqual(fineTicks.first(where: { $0.worldMM == 5 })?.isMedium, true)
        XCTAssertEqual(fineTicks.first(where: { $0.worldMM == 10 })?.isMajor, true)
    }

    func testAlignmentThreeDisplayCollisionClampAndSeamAnchoredTicks() {
        // Inverted-T desk layout: two top displays above a bottom main display.
        let mainBottom = AlignedDisplaySnapshot(
            displayID: 1, uuid: "BUILTIN", name: "Built-in",
            frame: DisplayFrame(id: 1, originX: 0, originY: 0, width: 1728, height: 1117),
            physicalSizeMM: CGSize(width: 345, height: 223)
        )
        let topLeft = AlignedDisplaySnapshot(
            displayID: 2, uuid: "MI", name: "Mi Monitor",
            frame: DisplayFrame(id: 2, originX: -1409, originY: -1440, width: 3440, height: 1440),
            physicalSizeMM: CGSize(width: 800, height: 335)
        )
        let topRight = AlignedDisplaySnapshot(
            displayID: 3, uuid: "G7S", name: "27G7S-PRO",
            frame: DisplayFrame(id: 3, originX: 2031, originY: -1440, width: 1920, height: 1080),
            physicalSizeMM: CGSize(width: 597, height: 336)
        )
        let displays = [mainBottom, topLeft, topRight]
        let seams = DisplayAlignmentMath.detectSeams(in: displays)

        guard let topVerticalSeam = seams.first(where: { $0.isVerticalSeam }),
              let bottomHorizontalSeam = seams.first(where: { !$0.isVerticalSeam }) else {
            return XCTFail("Expected both top vertical seam and bottom horizontal seam")
        }

        // Dragging topLeft downward along topVerticalSeam must stop at y = -1440 (not penetrate mainBottom at y = 0).
        let clampedDown = DisplayAlignmentMath.previewDrag(
            draggingDisplayID: 2,
            along: topVerticalSeam,
            deltaPoints: 500,
            snapEnabled: false,
            in: displays
        )
        XCTAssertEqual(clampedDown.displays[1].frame.maxY, 0)

        // Dragging topLeft rightward along bottomHorizontalSeam must stop at topRight.minX (2031) without overlap.
        let clampedRight = DisplayAlignmentMath.previewDrag(
            draggingDisplayID: 2,
            along: bottomHorizontalSeam,
            deltaPoints: 600,
            snapEnabled: false,
            in: displays
        )
        XCTAssertEqual(clampedRight.displays[1].frame.maxX, 2031)

        // Quick-aligning topLeft to center on bottomHorizontalSeam also respects topRight collision limit.
        let alignedCenter = DisplayAlignmentMath.quickAlign(
            seam: bottomHorizontalSeam,
            mode: .center,
            in: displays
        )
        XCTAssertLessThanOrEqual(alignedCenter[1].frame.maxX, 2031)

        // Seam-anchored ticks place 0mm at the exact same world anchor on both sides despite differing PPIs.
        let seamMidX = (bottomHorizontalSeam.passableRange.lowerBound + bottomHorizontalSeam.passableRange.upperBound) * 0.5
        let ticksTop = DisplayAlignmentMath.rulerTicks(
            for: topLeft, along: .bottom, anchorWorldPt: seamMidX, minorStepMM: 10.0, majorEvery: 5
        )
        let ticksBottom = DisplayAlignmentMath.rulerTicks(
            for: mainBottom, along: .top, anchorWorldPt: seamMidX, minorStepMM: 10.0, majorEvery: 5
        )
        let zeroTop = ticksTop.first { $0.worldMM == 0 }
        let zeroBottom = ticksBottom.first { $0.worldMM == 0 }
        XCTAssertNotNil(zeroTop)
        XCTAssertNotNil(zeroBottom)
        XCTAssertEqual(Double(topLeft.frame.minX) + Double(zeroTop!.localOffsetPt), seamMidX, accuracy: 0.5)
        XCTAssertEqual(Double(mainBottom.frame.minX) + Double(zeroBottom!.localOffsetPt), seamMidX, accuracy: 0.5)
    }

    func testSignedCGBooleanAndPortraitPhysicalSizeNormalization() {
        XCTAssertFalse(CGHelpers.isCGBooleanTrue(Int32(0)))
        XCTAssertTrue(CGHelpers.isCGBooleanTrue(Int32(1)))
        XCTAssertFalse(CGHelpers.isCGBooleanTrue(Int32(-1)))
        XCTAssertFalse(CGHelpers.isCGBooleanTrue(UInt32.max))
        XCTAssertEqual(CGHelpers.signedCGBoolean(UInt32.max), -1)

        XCTAssertEqual(CGHelpers.normalizeRotation(0), 0)
        XCTAssertEqual(CGHelpers.normalizeRotation(90), 90)
        XCTAssertEqual(CGHelpers.normalizeRotation(-90), 270)
        XCTAssertEqual(CGHelpers.normalizeRotation(270), 270)
        XCTAssertEqual(CGHelpers.normalizeRotation(360), 0)
        XCTAssertEqual(CGHelpers.normalizeRotation(.nan), 0)

        let portraitFrame = DisplayFrame(id: 10, originX: 0, originY: 0, width: 1440, height: 2560)
        let portrait = AlignedDisplaySnapshot(
            displayID: 10,
            name: "Portrait 27",
            frame: portraitFrame,
            physicalSizeMM: CGSize(width: 597, height: 336),
            rotationDegrees: 90
        )
        XCTAssertEqual(portrait.physicalSizeMM.width, 336, accuracy: 0.01)
        XCTAssertEqual(portrait.physicalSizeMM.height, 597, accuracy: 0.01)
        XCTAssertEqual(portrait.pointsPerMM(along: .left), 2560.0 / 597.0, accuracy: 0.01)

        let landscapeFrame = DisplayFrame(id: 11, originX: 0, originY: 0, width: 2560, height: 1440)
        let landscape = AlignedDisplaySnapshot(
            displayID: 11,
            name: "Landscape 27",
            frame: landscapeFrame,
            physicalSizeMM: CGSize(width: 336, height: 597),
            rotationDegrees: 0
        )
        XCTAssertEqual(landscape.physicalSizeMM.width, 597, accuracy: 0.01)
        XCTAssertEqual(landscape.physicalSizeMM.height, 336, accuracy: 0.01)

        let zeroFallback = AlignedDisplaySnapshot(
            displayID: 12,
            name: "Unknown Size",
            frame: portraitFrame,
            physicalSizeMM: .zero
        )
        XCTAssertLessThan(zeroFallback.physicalSizeMM.width, zeroFallback.physicalSizeMM.height)
    }

    @MainActor
    func testColorModeProtectionAndDitheringSettingsPersistence() throws {
        final class FakeDitherHardware: DitherHardware, @unchecked Sendable {
            private let lock = NSLock()
            private var states: [CGDirectDisplayID: Bool] = [99_999: true]
            private var failWrites = false

            func setFailWrites(_ fail: Bool) {
                lock.withLock { failWrites = fail }
            }

            func readDithering(for displayID: CGDirectDisplayID, among displays: [DisplayInfo]) -> Bool? {
                lock.withLock { states[displayID] }
            }

            func writeDithering(_ enabled: Bool, for displayID: CGDirectDisplayID, among displays: [DisplayInfo]) -> Bool {
                lock.withLock {
                    guard !failWrites, states[displayID] != nil else { return false }
                    states[displayID] = enabled
                    return true
                }
            }
        }

        let suiteName = "com.fovea.tests.colormode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults, notificationCenter: NotificationCenter())
        let colorService = DisplayColorModeService(settings: settings)
        let fakeHardware = FakeDitherHardware()
        let ditherService = DitherService(settings: settings, hardware: fakeHardware)

        let uuid = "TEST-EXT-DISPLAY-UUID"
        let current = DisplayColorMode(
            id: 42, width: 3840, height: 2160, refreshRate: 60,
            bitDepth: 10, colorMode: "RGBFullRange", hdrMode: "SDR"
        )
        let display = DisplayInfo(
            displayID: 99_999,
            displayUUID: uuid,
            name: "Test 4K",
            vendorID: 0x1e6d,
            productID: 0x5b55,
            isBuiltin: false,
            isVirtual: false,
            colorModeSnapshot: DisplayColorModeSnapshot(current: current, compatibleModes: [current])
        )

        XCTAssertTrue(colorService.isProtectionEnabled(for: display))
        XCTAssertFalse(colorService.hasSavedColorMode(for: display))

        colorService.setColorModeProtection(false, for: display)
        XCTAssertFalse(display.isColorModeProtected)
        XCTAssertFalse(colorService.isProtectionEnabled(for: display))

        colorService.setColorModeProtection(true, for: display)
        XCTAssertTrue(display.isColorModeProtected)
        XCTAssertTrue(colorService.hasSavedColorMode(for: display))
        XCTAssertEqual(settings.savedColorMode(for: uuid)?.bitDepth, 10)
        XCTAssertEqual(settings.savedColorMode(for: uuid)?.colorMode, "RGBFullRange")

        let virtualDisplay = DisplayInfo(
            displayID: 88_888,
            displayUUID: "TEST-VIRTUAL-UUID",
            name: "Virtual HiDPI",
            vendorID: VirtualDisplayService.foveaVirtualVendorID,
            productID: 0x4656,
            isBuiltin: false,
            isVirtual: true
        )
        ditherService.refreshDithering(for: virtualDisplay, among: [virtualDisplay])
        XCTAssertNil(virtualDisplay.gpuDitheringEnabled)
        XCTAssertNil(ditherService.isDitheringEnabled(for: virtualDisplay, among: [virtualDisplay]))

        XCTAssertFalse(settings.isGPUDitheringDisabled(for: uuid))
        XCTAssertTrue(ditherService.setDithering(false, for: display, among: [display]))
        XCTAssertTrue(settings.isGPUDitheringDisabled(for: uuid))
        XCTAssertEqual(display.gpuDitheringEnabled, false)

        fakeHardware.setFailWrites(true)
        XCTAssertFalse(ditherService.setDithering(true, for: display, among: [display]))
        XCTAssertTrue(settings.isGPUDitheringDisabled(for: uuid))
        XCTAssertEqual(display.gpuDitheringEnabled, false)

        fakeHardware.setFailWrites(false)
        XCTAssertTrue(ditherService.setDithering(true, for: display, among: [display]))
        XCTAssertFalse(settings.isGPUDitheringDisabled(for: uuid))
        XCTAssertEqual(display.gpuDitheringEnabled, true)
    }

    private func assertStrictlyDescendingAndAspectMatched(
        _ sizes: [LogicalResolution],
        nativeWidth: Int,
        nativeHeight: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let nativeAspect = Double(nativeWidth) / Double(nativeHeight)
        var previousWidth = Int.max
        for size in sizes {
            XCTAssertLessThan(size.width, previousWidth, "Widths must strictly descend", file: file, line: line)
            XCTAssertGreaterThanOrEqual(size.width, 800, file: file, line: line)
            XCTAssertGreaterThanOrEqual(size.height, 600, file: file, line: line)
            let aspect = Double(size.width) / Double(size.height)
            XCTAssertLessThan(abs(aspect - nativeAspect) / nativeAspect, 0.015, "Aspect mismatch for \(size.label)", file: file, line: line)
            previousWidth = size.width
        }
    }

    private func runShellScript(_ script: String) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, stdout, stderr)
    }

    private func readPlistDict(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        let obj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        return try XCTUnwrap(obj as? [String: Any])
    }
}
