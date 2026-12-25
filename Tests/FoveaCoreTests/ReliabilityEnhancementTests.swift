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
}
