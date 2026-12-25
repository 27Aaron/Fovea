import XCTest
import CoreGraphics
@testable import FoveaCore

final class ReliabilityEnhancementTests: XCTestCase {
    func testFineGrainedDDCTopologyChangeDiffsOnlyAffectedChannels() {
        let monitorA = DDCServiceMatcher.Identity(vendor: 0x10AC, product: 0x1001, serial: 111, location: "dispext0")
        let monitorB = DDCServiceMatcher.Identity(vendor: 0x1E6D, product: 0x2002, serial: 222, location: "dispext1")
        let monitorC = DDCServiceMatcher.Identity(vendor: 0x09D1, product: 0x3003, serial: 333, location: "dispext2")

        let prev: [CGDirectDisplayID: DDCServiceMatcher.Identity] = [10: monitorA, 20: monitorB]
        let next: [CGDirectDisplayID: DDCServiceMatcher.Identity] = [10: monitorA, 30: monitorC]

        let changed = DDCTopologyChange.changedChannels(previous: prev, current: next)
        XCTAssertEqual(changed, [20, 30])
        XCTAssertFalse(changed.contains(10))
    }

    func testVolumeMathSameModelDualDisplayFallbackAndLowByteMax() {
        XCTAssertEqual(VolumeMath.normalizedMax(from: 0xFF32), 50)
        XCTAssertEqual(VolumeMath.normalizedMax(from: 0xFF64), 100)
        XCTAssertEqual(VolumeMath.normalizedMax(from: 0xFF00), 100)
        XCTAssertEqual(VolumeMath.normalizedBaseModelName("Dell U2723QE (1)"), "Dell U2723QE")
        XCTAssertEqual(VolumeMath.normalizedBaseModelName("Dell U2723QE (2)"), "Dell U2723QE")

        let output = VolumeMath.AudioOutputDescriptor(
            name: "Dell U2723QE",
            isDisplayAudio: true,
            hasSystemVolume: false,
            matchedDisplayUUID: nil
        )
        let candidates = [
            VolumeMath.VolumeRouteCandidate(displayUUID: "uuid-1", name: "Dell U2723QE (1)"),
            VolumeMath.VolumeRouteCandidate(displayUUID: "uuid-2", name: "Dell U2723QE (2)"),
            VolumeMath.VolumeRouteCandidate(displayUUID: "uuid-3", name: "LG UltraFine")
        ]
        XCTAssertEqual(
            VolumeMath.resolveTargetDisplayUUIDs(output: output, candidates: candidates),
            ["uuid-1", "uuid-2"]
        )
    }

    @MainActor
    func testLowEndGammaBlendAndLastBrightnessVolumePersistence() {
        XCTAssertEqual(BrightnessMath.lowEndBlendGammaFactor(forHardwarePercent: 15.0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(BrightnessMath.lowEndBlendGammaFactor(forHardwarePercent: 80.0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(BrightnessMath.lowEndBlendGammaFactor(forHardwarePercent: 0.0), 0.65, accuracy: 0.0001)
        let mid = BrightnessMath.lowEndBlendGammaFactor(forHardwarePercent: 7.5)
        XCTAssertGreaterThan(mid, 0.65)
        XCTAssertLessThan(mid, 1.0)

        let suiteName = "com.fovea.tests.lastBV.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults, notificationCenter: NotificationCenter())

        XCTAssertNil(settings.savedLastBrightness(for: "EXT-1"))
        settings.setSavedLastBrightness(73, for: "EXT-1")
        settings.setSavedLastVolume(42, for: "EXT-1")
        XCTAssertEqual(settings.savedLastBrightness(for: "EXT-1"), 73)
        XCTAssertEqual(settings.savedLastVolume(for: "EXT-1"), 42)
    }

    func testTapDecisionLatchWaitsWhenMainIsAlreadyDeciding() {
        let latch = TapDecisionLatch()
        XCTAssertEqual(latch.beginOnMain(), .answerSync)

        var timedOut = false
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            latch.finishSync(result: true)
        }
        let result = latch.wait(timeout: 0.01, decidingGraceTimeout: 0.5, lateAnswer: false) {
            timedOut = true
        }
        XCTAssertTrue(result)
        XCTAssertFalse(timedOut)

        // When main has NOT claimed the key yet, timeout transitions cleanly to timedOut.
        let latch2 = TapDecisionLatch()
        var timedOut2 = false
        let res2 = latch2.wait(timeout: 0.01, decidingGraceTimeout: 0.1, lateAnswer: true) {
            timedOut2 = true
        }
        XCTAssertTrue(timedOut2)
        XCTAssertTrue(res2)
        XCTAssertEqual(latch2.beginOnMain(), .actDeferred)
    }

    func testExact16And64PipBrightnessSteps() {
        var value = 0.0
        for _ in 0..<16 {
            value = BrightnessMath.exactStepDouble(from: value, up: true, fine: false)
        }
        XCTAssertEqual(value, 100.0, accuracy: 0.0001)

        var fineValue = 0.0
        for _ in 0..<64 {
            fineValue = BrightnessMath.exactStepDouble(from: fineValue, up: true, fine: true)
        }
        XCTAssertEqual(fineValue, 100.0, accuracy: 0.0001)

        XCTAssertEqual(BrightnessMath.exactStepDouble(from: 50.0, up: false, fine: false), 43.75, accuracy: 0.0001)
    }

    func testPortraitHiDPIPanelNativeResolutionSwapsBack() {
        let landscape = HiDPIService.panelNativeResolution(nativeWidth: 3840, nativeHeight: 2160, rotation: .standard)
        XCTAssertEqual(landscape.width, 3840)
        XCTAssertEqual(landscape.height, 2160)

        let portrait90 = HiDPIService.panelNativeResolution(nativeWidth: 2160, nativeHeight: 3840, rotation: .degrees90)
        XCTAssertEqual(portrait90.width, 3840)
        XCTAssertEqual(portrait90.height, 2160)

        let portrait270 = HiDPIService.panelNativeResolution(nativeWidth: 1440, nativeHeight: 2560, rotation: .degrees270)
        XCTAssertEqual(portrait270.width, 2560)
        XCTAssertEqual(portrait270.height, 1440)
    }

    func testHiDPIOverrideScriptRecoversCorruptExistingPlistAndUsesSameDirRename() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-hidpi-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let vendorDir = HiDPIOverrideCommand.overrideDirectoryURL(vendor: 0x10AC, root: tmpRoot.path)
        let targetFile = HiDPIOverrideCommand.overrideFileURL(vendor: 0x10AC, product: 0xA001, root: tmpRoot.path)
        try FileManager.default.createDirectory(at: vendorDir, withIntermediateDirectories: true)
        try Data("not-a-valid-plist{{{".utf8).write(to: targetFile)

        let modes = HiDPIService.generateSmoothScaledModes(nativeWidth: 2560, nativeHeight: 1440)
        let script = try HiDPIOverrideCommand.install(
            vendor: 0x10AC,
            product: 0xA001,
            scaledModes: modes,
            root: tmpRoot.path,
            owner: nil
        )
        XCTAssertTrue(script.contains(".fovea-hidpi-commit."))

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-c", script]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let written = try Data(contentsOf: targetFile)
        let dict = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: written, format: nil) as? [String: Any]
        )
        let writtenModes = try XCTUnwrap(dict["scale-resolutions"] as? [Data])
        XCTAssertEqual(Set(writtenModes), Set(modes))
    }

    func testVRRRangeFormattingProMotionAndWakeTopologyGuard() {
        let minHz = ResolutionService.parseMinVariableRefreshRateQ16(48 * 65_536)
        XCTAssertEqual(minHz ?? 0, 48.0, accuracy: 0.01)

        let extVRR = DisplayMode(
            id: 1,
            width: 2560,
            height: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            refreshRate: 180,
            isHiDPI: true,
            isNative: true,
            isVariableRefresh: true,
            minVariableRefreshRate: 48,
            isBuiltinProMotion: false
        )
        XCTAssertEqual(extVRR.refreshLabel, "可变 (48–180 Hz)")
        XCTAssertEqual(extVRR.compactRefreshLabel, "48–180 Hz")

        let proMotion = DisplayMode(
            id: 2,
            width: 1728,
            height: 1117,
            pixelWidth: 3456,
            pixelHeight: 2234,
            refreshRate: 120,
            isHiDPI: true,
            isNative: true,
            isVariableRefresh: true,
            minVariableRefreshRate: 24,
            isBuiltinProMotion: true
        )
        XCTAssertEqual(proMotion.refreshLabel, "ProMotion (24–120 Hz)")
        XCTAssertEqual(proMotion.compactRefreshLabel, "ProMotion")

        XCTAssertTrue(
            ResolutionService.shouldApplyWakeRestore(
                savedTopologyUUIDs: ["A", "B"],
                currentPhysicalUUIDs: ["B", "A"]
            )
        )
        XCTAssertFalse(
            ResolutionService.shouldApplyWakeRestore(
                savedTopologyUUIDs: ["A", "B"],
                currentPhysicalUUIDs: ["A"]
            )
        )
    }

    func testSingleInstanceLockAndUUIDAnonymizationAndScalingSliderMath() {
        let lockPath = "/tmp/fovea-lock-test-\(UUID().uuidString.prefix(8)).lock"
        defer { try? FileManager.default.removeItem(atPath: lockPath) }

        let lockA = SingleInstanceLock(lockFilePath: lockPath)
        let lockB = SingleInstanceLock(lockFilePath: lockPath)
        XCTAssertTrue(lockA.acquire())
        XCTAssertFalse(lockB.acquire())
        lockA.release()
        XCTAssertTrue(lockB.acquire())
        lockB.release()

        let rawLog = """
        display 1 uuid=11111111-2222-3333-4444-555555555555
        display 2 uuid=AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE
        again 11111111-2222-3333-4444-555555555555
        """
        let anon = FoveaBuildInfo.anonymizeUUIDs(rawLog)
        XCTAssertTrue(anon.contains("uuid-1"))
        XCTAssertTrue(anon.contains("uuid-2"))
        XCTAssertFalse(anon.contains("11111111-2222"))
        XCTAssertFalse(anon.contains("AAAAAAAA-BBBB"))

        let modes = [
            DisplayMode(id: 1, width: 1440, height: 810, pixelWidth: 2880, pixelHeight: 1620, refreshRate: 60, isHiDPI: true, isNative: false),
            DisplayMode(id: 2, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60, isHiDPI: true, isNative: true),
            DisplayMode(id: 3, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60, isHiDPI: true, isNative: false),
            DisplayMode(id: 4, width: 3840, height: 2160, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60, isHiDPI: false, isNative: true)
        ]
        let stops = ResolutionScalingMath.buildStops(from: modes, nativeWidth: 3840)
        XCTAssertEqual(stops.map(\.mode.width), [1440, 1920, 2560])
        let defIdx = ResolutionScalingMath.defaultStopIndex(in: stops, nativeWidth: 3840)
        XCTAssertEqual(defIdx, 1)
        // Magnetic snap pulls near-default ratios onto default index 1.
        XCTAssertEqual(
            ResolutionScalingMath.snappedIndex(forSliderRatio: 0.42, stopCount: 3, defaultIndex: 1),
            1
        )
    }
}
