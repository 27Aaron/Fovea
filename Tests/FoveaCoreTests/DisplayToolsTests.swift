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

        XCTAssertNil(ArrangementMath.originsForMainDisplay(targetID: 1, displays: entries))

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

    func testICCProfileHeaderParsingAndDisplaySafetyFilter() {
        // "mntr" and "RGB " in little-endian 4CC order.
        var header = [UInt8](repeating: 0, count: 24)
        header[12] = 0x72; header[13] = 0x74; header[14] = 0x6E; header[15] = 0x6D
        header[16] = 0x20; header[17] = 0x42; header[18] = 0x47; header[19] = 0x52
        let sigs = ColorProfileService.parseHeaderSignatures(from: Data(header))
        XCTAssertEqual(sigs.deviceClass, "mntr")
        XCTAssertEqual(sigs.colorSpace, "RGB")

        let safeMonitor = ICCProfile(
            name: "Display P3",
            path: URL(fileURLWithPath: "/System/Library/ColorSync/Profiles/Display P3.icc"),
            colorSpaceType: "RGB",
            deviceClass: "mntr"
        )
        let safeSpace = ICCProfile(
            name: "sRGB",
            path: URL(fileURLWithPath: "/System/Library/ColorSync/Profiles/sRGB Profile.icc"),
            colorSpaceType: "RGB",
            deviceClass: "spac"
        )
        let unsafePrinter = ICCProfile(
            name: "CMYK Printer",
            path: URL(fileURLWithPath: "/tmp/cmyk.icc"),
            colorSpaceType: "CMYK",
            deviceClass: "prtr"
        )
        let unsafeScanner = ICCProfile(
            name: "Scanner",
            path: URL(fileURLWithPath: "/tmp/scanner.icc"),
            colorSpaceType: "RGB",
            deviceClass: "scnr"
        )

        XCTAssertTrue(safeMonitor.isDisplayProfile)
        XCTAssertTrue(safeSpace.isDisplayProfile)
        XCTAssertFalse(unsafePrinter.isDisplayProfile)
        XCTAssertFalse(unsafeScanner.isDisplayProfile)
    }

    func testKeepAwakeDurationAndManagedPolicyFlag() {
        XCTAssertNil(KeepAwakeDuration.untilTurnedOff.seconds)
        XCTAssertEqual(KeepAwakeDuration.minutes15.seconds, 900)
        XCTAssertEqual(KeepAwakeDuration.minutes30.seconds, 1800)
        XCTAssertEqual(KeepAwakeDuration.hour1.seconds, 3600)
        XCTAssertEqual(KeepAwakeDuration.hours8.seconds, 28_800)
        XCTAssertEqual(KeepAwakeDuration.allCases.count, 7)

        let suiteName = "com.fovea.tests.keepawake.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        XCTAssertFalse(KeepAwakeService.isDisabledByPolicy(defaults: defaults))
        defaults.set(true, forKey: "fovea.disableKeepAwake")
        XCTAssertTrue(KeepAwakeService.isDisabledByPolicy(defaults: defaults))
    }

    func testEdgeCrossingMathAndReturnOrigin() {
        let tallLeft = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let smallRight = CGRect(x: 2560, y: 400, width: 1512, height: 982)
        let displays = [tallLeft, smallRight]

        let target = EdgeCrossingMath.target(
            from: CGPoint(x: 2559.5, y: 100),
            delta: CGVector(dx: 5, dy: 0),
            displays: displays
        )
        XCTAssertEqual(target, CGPoint(x: 2560, y: 400))

        XCTAssertNil(
            EdgeCrossingMath.target(
                from: CGPoint(x: 2559.5, y: 600),
                delta: CGVector(dx: 5, dy: 0),
                displays: displays
            )
        )

        let tracker = EdgeReturnTracker(
            origin: CGPoint(x: 2559.5, y: 100),
            fromRect: tallLeft,
            landing: CGPoint(x: 2560, y: 400)
        )
        XCTAssertEqual(
            tracker.step(at: CGPoint(x: 2560, y: 400), delta: CGVector(dx: -4, dy: 0)),
            .back(CGPoint(x: 2559.5, y: 100))
        )
        XCTAssertEqual(
            tracker.step(at: CGPoint(x: 2750, y: 400), delta: CGVector(dx: -4, dy: 0)),
            .expire
        )
    }

    func testKVMReturnInputAndDockedBuiltinPolicies() {
        XCTAssertEqual(
            KVMReturnInputPolicy.returnInputForDisconnect(
                disconnectEnabled: true,
                isBuiltin: false,
                isVirtual: false,
                canDisable: true,
                requestedCode: 0x11,
                previousCode: 0x0F
            ),
            0x0F
        )
        XCTAssertNil(
            KVMReturnInputPolicy.returnInputForDisconnect(
                disconnectEnabled: true,
                isBuiltin: false,
                isVirtual: false,
                canDisable: false,
                requestedCode: 0x11,
                previousCode: 0x0F
            )
        )
        XCTAssertNil(
            KVMReturnInputPolicy.returnInputForDisconnect(
                disconnectEnabled: true,
                isBuiltin: false,
                isVirtual: false,
                canDisable: true,
                requestedCode: 0x0F,
                previousCode: 0x0F
            )
        )

        var docked = DockedBuiltinPolicy()
        XCTAssertEqual(
            docked.evaluate(autoDisableEnabled: true, isAppleSilicon: true, hasActiveBuiltin: true, activeExternalCount: 1),
            .disableBuiltin
        )
        docked.noteManualBuiltinEnable(externalCount: 1)
        XCTAssertEqual(
            docked.evaluate(autoDisableEnabled: true, isAppleSilicon: true, hasActiveBuiltin: true, activeExternalCount: 1),
            .none
        )
        XCTAssertEqual(
            docked.evaluate(autoDisableEnabled: true, isAppleSilicon: true, hasActiveBuiltin: true, activeExternalCount: 0),
            .none
        )
        XCTAssertEqual(
            docked.evaluate(autoDisableEnabled: true, isAppleSilicon: true, hasActiveBuiltin: true, activeExternalCount: 1),
            .disableBuiltin
        )
    }

    func testVirtualDisplayConfigSpecAndLossyStoreRecovery() throws {
        let fixedID = UUID(uuidString: "12345678-1234-5678-9ABC-DEF012345678")!
        let config = VirtualDisplayConfig(
            id: fixedID,
            name: "  测试虚拟屏  ",
            width: 2560,
            height: 1440,
            refreshRate: 120,
            hiDPI: true,
            autoCreate: true
        )
        XCTAssertEqual(config.name, "测试虚拟屏")
        XCTAssertEqual(config.derivedProductID, 0x1234_5678)

        let spec = config.buildSpec()
        XCTAssertEqual(spec.maxPixelsWide, 5120)
        XCTAssertEqual(spec.maxPixelsHigh, 2880)
        XCTAssertEqual(spec.serialNumber, VirtualDisplayService.standaloneSerialMarker)
        XCTAssertEqual(spec.modes.count, 2)
        XCTAssertEqual(spec.modes[0].refreshRate, 120)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-vd-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("virtual-displays.json")

        XCTAssertTrue(VirtualDisplayStore.save([config], to: fileURL))
        let loaded = VirtualDisplayStore.load(from: fileURL)
        XCTAssertEqual(loaded, [config])

        let validData = try JSONEncoder().encode(config)
        let validJSON = String(data: validData, encoding: .utf8)!
        let corruptJSON = "[\(validJSON), {\"bad\": 123}]"
        try corruptJSON.data(using: .utf8)!.write(to: fileURL)

        let recovered = VirtualDisplayStore.load(from: fileURL)
        XCTAssertEqual(recovered, [config])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.appendingPathExtension("bad").path))
    }

    func testDisplayPresetUpdatePreservesUnpluggedAndLossyStoreRecovers() throws {
        let entryA = DisplayPresetEntry(displayUUID: "uuid-a", displayName: "Built-in", brightness: 70)
        let entryB = DisplayPresetEntry(displayUUID: "uuid-b", displayName: "Office 4K", brightness: 85, hdrEnabled: true)
        let preset = DisplayPreset(name: "Work", entries: [entryA, entryB], nightShiftEnabled: false)

        let updatedEntryA = DisplayPresetEntry(displayUUID: "uuid-a", displayName: "Built-in", brightness: 50)
        let merged = preset.updatedEntries(with: [updatedEntryA])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].brightness, 50)
        XCTAssertEqual(merged[1], entryB)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-preset-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("presets.json")

        XCTAssertTrue(DisplayPresetStore.save([preset], to: fileURL))
        let loaded = DisplayPresetStore.load(from: fileURL)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].name, "Work")
        XCTAssertEqual(loaded[0].entries.count, 2)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let validJSON = String(data: try encoder.encode(preset), encoding: .utf8)!
        try "[\(validJSON), {\"corrupt\": true}]".data(using: .utf8)!.write(to: fileURL)

        let recovered = DisplayPresetStore.load(from: fileURL)
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered[0].id, preset.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.appendingPathExtension("bad").path))
    }
}
