import XCTest
import CoreGraphics
@testable import FoveaCore

final class DisplayPowerTests: XCTestCase {
    func testClassifyDisplayFlagsDistinguishesPhysicalVirtualDFRAndAirPlay() {
        let builtin = DisplayPowerPolicy.classifyDisplayFlags(
            isBuiltin: true,
            isVirtualDeviceFlag: true,
            isAirPlayFlag: true,
            isDfrFlag: false,
            hasIODisplayLocation: false,
            vendorID: 0,
            productID: 0
        )
        XCTAssertFalse(builtin.isVirtual)
        XCTAssertFalse(builtin.isAirPlay)

        let thirdPartyExternal = DisplayPowerPolicy.classifyDisplayFlags(
            isBuiltin: false,
            isVirtualDeviceFlag: true,
            isAirPlayFlag: false,
            isDfrFlag: false,
            hasIODisplayLocation: true,
            vendorID: 0x10AC,
            productID: 0xA1B2
        )
        XCTAssertFalse(thirdPartyExternal.isVirtual)
        XCTAssertFalse(thirdPartyExternal.isAirPlay)

        let airPlay = DisplayPowerPolicy.classifyDisplayFlags(
            isBuiltin: false,
            isVirtualDeviceFlag: false,
            isAirPlayFlag: true,
            isDfrFlag: false,
            hasIODisplayLocation: false,
            vendorID: 0,
            productID: 0
        )
        XCTAssertFalse(airPlay.isVirtual)
        XCTAssertTrue(airPlay.isAirPlay)

        let virtualPlaceholder = DisplayPowerPolicy.classifyDisplayFlags(
            isBuiltin: false,
            isVirtualDeviceFlag: false,
            isAirPlayFlag: false,
            isDfrFlag: false,
            hasIODisplayLocation: false,
            vendorID: 0,
            productID: 0
        )
        XCTAssertTrue(virtualPlaceholder.isVirtual)
        XCTAssertFalse(virtualPlaceholder.isAirPlay)

        let dfr = DisplayPowerPolicy.classifyDisplayFlags(
            isBuiltin: false,
            isVirtualDeviceFlag: false,
            isAirPlayFlag: false,
            isDfrFlag: true,
            hasIODisplayLocation: true,
            vendorID: 0x10AC,
            productID: 0x1234
        )
        XCTAssertTrue(dfr.isVirtual)

        let foveaVirtual = DisplayPowerPolicy.classifyDisplayFlags(
            isBuiltin: false,
            isVirtualDeviceFlag: true,
            isAirPlayFlag: false,
            isDfrFlag: false,
            hasIODisplayLocation: false,
            vendorID: VirtualDisplayService.foveaVirtualVendorID,
            productID: 0x0001
        )
        XCTAssertTrue(foveaVirtual.isVirtual)
        XCTAssertFalse(foveaVirtual.isAirPlay)

        let knownVirtual = DisplayPowerPolicy.classifyDisplayFlags(
            isBuiltin: false,
            isVirtualDeviceFlag: false,
            isAirPlayFlag: false,
            isDfrFlag: false,
            hasIODisplayLocation: true,
            vendorID: 0x10AC,
            productID: 0xA1B2,
            isKnownVirtualDisplay: true
        )
        XCTAssertTrue(knownVirtual.isVirtual)
    }

    func testAntiBlackoutGuardPreventsDisablingLastActivePhysicalDisplay() {
        let builtin = DisplayPowerSnapshot(id: 1, name: "Built-in", isBuiltin: true, isActive: true, isOnline: true)
        let external = DisplayPowerSnapshot(id: 2, name: "Dell", isBuiltin: false, isActive: true, isOnline: true)
        let airPlay = DisplayPowerSnapshot(id: 3, name: "iPad", isBuiltin: false, isActive: true, isOnline: true, isAirPlay: true)
        let virtual = DisplayPowerSnapshot(id: 4, name: "Dummy", isBuiltin: false, isActive: true, isOnline: true, isVirtual: true)

        XCTAssertTrue(DisplayPowerPolicy.canDisable(displayID: 1, among: [builtin, external]))
        XCTAssertTrue(DisplayPowerPolicy.canDisable(displayID: 2, among: [builtin, external]))

        XCTAssertFalse(DisplayPowerPolicy.canDisable(displayID: 1, among: [builtin, airPlay, virtual]))
        XCTAssertTrue(DisplayPowerPolicy.canDisable(displayID: 3, among: [builtin, airPlay]))

        let inactiveExternal = DisplayPowerSnapshot(id: 2, name: "Dell", isBuiltin: false, isActive: false, isOnline: true)
        XCTAssertFalse(DisplayPowerPolicy.canDisable(displayID: 2, among: [builtin, inactiveExternal]))
        XCTAssertFalse(DisplayPowerPolicy.canDisable(displayID: 1, among: [builtin, inactiveExternal]))
    }

    func testHeadlessRecoveryRespectsClamshellAndPrioritizesBuiltinThenOnlinePhysical() {
        let inactiveBuiltin = DisplayPowerSnapshot(id: 1, name: "Built-in", isBuiltin: true, isActive: false, isOnline: false)
        let inactiveOnlineExt = DisplayPowerSnapshot(id: 20, name: "Dell", isBuiltin: false, isActive: false, isOnline: true)
        let inactiveOfflineExt = DisplayPowerSnapshot(id: 30, name: "LG", isBuiltin: false, isActive: false, isOnline: false)
        let activeVirtual = DisplayPowerSnapshot(id: 99, name: "Virtual", isBuiltin: false, isActive: true, isOnline: true, isVirtual: true)
        let activeAirPlay = DisplayPowerSnapshot(id: 100, name: "Sidecar", isBuiltin: false, isActive: true, isOnline: true, isAirPlay: true)

        let headlessDisplays = [inactiveBuiltin, inactiveOnlineExt, inactiveOfflineExt, activeVirtual, activeAirPlay]

        XCTAssertFalse(DisplayPowerPolicy.shouldAutoRecoverHeadless(
            displays: headlessDisplays,
            isTopologyBusy: false,
            isClamshellClosed: true
        ))
        XCTAssertFalse(DisplayPowerPolicy.shouldAutoRecoverHeadless(
            displays: headlessDisplays,
            isTopologyBusy: true,
            isClamshellClosed: false
        ))

        XCTAssertTrue(DisplayPowerPolicy.shouldAutoRecoverHeadless(
            displays: headlessDisplays,
            isTopologyBusy: false,
            isClamshellClosed: false
        ))

        let targets = DisplayPowerPolicy.headlessRecoveryTargets(
            displays: headlessDisplays,
            trackedDisabledIDs: [30, 20, 99, 100],
            knownBuiltinIDs: [1, 2]
        )
        XCTAssertEqual(targets, [1, 2, 20, 30])

        XCTAssertTrue(DisplayPowerPolicy.shouldFallbackToRestorePermanentConfig(
            clamshellClosed: false,
            hasLiveActivePhysicalDisplay: false
        ))
        XCTAssertFalse(DisplayPowerPolicy.shouldFallbackToRestorePermanentConfig(
            clamshellClosed: true,
            hasLiveActivePhysicalDisplay: false
        ))
        XCTAssertFalse(DisplayPowerPolicy.shouldFallbackToRestorePermanentConfig(
            clamshellClosed: false,
            hasLiveActivePhysicalDisplay: true
        ))
    }

    func testResolveBuiltinIdentityHandlesNegativeSentinelAndIDReuse() {
        var knownBuiltins: Set<CGDirectDisplayID> = []

        XCTAssertTrue(DisplayPowerPolicy.resolveBuiltinIdentity(
            id: 1,
            rawCGBuiltin: Int32(1),
            isOnline: true,
            isActive: true,
            knownBuiltinIDs: &knownBuiltins
        ))
        XCTAssertEqual(knownBuiltins, [1])

        XCTAssertTrue(DisplayPowerPolicy.resolveBuiltinIdentity(
            id: 1,
            rawCGBuiltin: UInt32.max,
            isOnline: false,
            isActive: false,
            knownBuiltinIDs: &knownBuiltins
        ))
        XCTAssertFalse(DisplayPowerPolicy.resolveBuiltinIdentity(
            id: 77,
            rawCGBuiltin: UInt32.max,
            isOnline: false,
            isActive: false,
            knownBuiltinIDs: &knownBuiltins
        ))
        XCTAssertEqual(knownBuiltins, [1])

        XCTAssertFalse(DisplayPowerPolicy.resolveBuiltinIdentity(
            id: 1,
            rawCGBuiltin: Int32(0),
            isOnline: true,
            isActive: true,
            knownBuiltinIDs: &knownBuiltins
        ))
        XCTAssertTrue(knownBuiltins.isEmpty)

        let pruned = DisplayPowerPolicy.prunedTrackedDisabledIDs([1, 2, 3]) { id in id == 2 }
        XCTAssertEqual(pruned, [1, 3])
    }
}
