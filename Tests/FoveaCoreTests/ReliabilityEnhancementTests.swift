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
}
