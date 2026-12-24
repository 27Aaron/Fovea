import XCTest
import CoreGraphics
@testable import FoveaCore

final class DDCAndControlTests: XCTestCase {
    func testDDCChecksumXOR() {
        XCTAssertEqual(DDCPacket.checksum(seed: 0x6E, bytes: []), 0x6E)
        let bytes: [UInt8] = [0x51, 0x82, 0x01, 0x10]
        let expected: UInt8 = 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10
        XCTAssertEqual(DDCPacket.checksum(seed: 0x6E, bytes: bytes), expected)
    }

    func testSetVCPPayloadAndIntelFrame() {
        let payload = DDCPacket.setVCPPayload(command: DDCService.brightnessVCP, value: 75)
        XCTAssertEqual(payload.count, 6)
        XCTAssertEqual(Array(payload[0..<5]), [0x84, 0x03, 0x10, 0x00, 0x4B])
        let expectedChecksum: UInt8 = 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x4B
        XCTAssertEqual(payload[5], expectedChecksum)

        let frame = DDCPacket.setVCPFrame(command: DDCService.brightnessVCP, value: 75)
        XCTAssertEqual(frame.first, 0x51)
        XCTAssertEqual(Array(frame.dropFirst()), payload)

        let highLowPayload = DDCPacket.setVCPPayload(command: DDCService.volumeVCP, value: 0x012C)
        XCTAssertEqual(highLowPayload[2], 0x62)
        XCTAssertEqual(highLowPayload[3], 0x01)
        XCTAssertEqual(highLowPayload[4], 0x2C)
    }

    func testGetVCPPayloadAndIntelFrame() {
        let payload = DDCPacket.getVCPPayload(command: DDCService.volumeVCP)
        XCTAssertEqual(payload.count, 4)
        XCTAssertEqual(Array(payload[0..<3]), [0x82, 0x01, 0x62])
        let expectedChecksum: UInt8 = 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x62
        XCTAssertEqual(payload[3], expectedChecksum)

        let frame = DDCPacket.getVCPFrame(command: DDCService.volumeVCP)
        XCTAssertEqual(frame, [0x51] + payload)
    }

    func testParseGetVCPReplyValidAndRejections() {
        func makeReply(
            source: UInt8 = 0x6E,
            length: UInt8 = 0x88,
            opcode: UInt8 = 0x02,
            resultCode: UInt8 = 0x00,
            vcpEcho: UInt8,
            type: UInt8 = 0x00,
            max: UInt16,
            current: UInt16,
            corruptChecksum: Bool = false
        ) -> [UInt8] {
            var bytes: [UInt8] = [
                source,
                length,
                opcode,
                resultCode,
                vcpEcho,
                type,
                UInt8((max >> 8) & 0xFF),
                UInt8(max & 0xFF),
                UInt8((current >> 8) & 0xFF),
                UInt8(current & 0xFF)
            ]
            var cs = DDCPacket.checksum(seed: 0x50, bytes: bytes)
            if corruptChecksum { cs ^= 0xFF }
            bytes.append(cs)
            return bytes
        }

        let validBrightness = makeReply(vcpEcho: 0x10, max: 100, current: 65)
        XCTAssertEqual(
            DDCPacket.parseGetVCPReply(validBrightness, expectedCommand: 0x10),
            VCPValue(current: 65, max: 100)
        )

        let wideReply = makeReply(vcpEcho: 0x62, max: 255, current: 128)
        XCTAssertEqual(
            DDCPacket.parseGetVCPReply(wideReply, expectedCommand: 0x62),
            VCPValue(current: 128, max: 255)
        )

        let badCS = makeReply(vcpEcho: 0x10, max: 100, current: 65, corruptChecksum: true)
        XCTAssertNil(DDCPacket.parseGetVCPReply(badCS, expectedCommand: 0x10))

        XCTAssertNil(DDCPacket.parseGetVCPReply(validBrightness, expectedCommand: 0x62))

        let unsupported = makeReply(resultCode: 0x01, vcpEcho: 0x62, max: 100, current: 50)
        XCTAssertNil(DDCPacket.parseGetVCPReply(unsupported, expectedCommand: 0x62))

        let wrongSource = makeReply(source: 0x00, vcpEcho: 0x10, max: 100, current: 50)
        XCTAssertNil(DDCPacket.parseGetVCPReply(wrongSource, expectedCommand: 0x10))
        let wrongOpcode = makeReply(opcode: 0x03, vcpEcho: 0x10, max: 100, current: 50)
        XCTAssertNil(DDCPacket.parseGetVCPReply(wrongOpcode, expectedCommand: 0x10))

        let zeroMaxBrightness = makeReply(vcpEcho: 0x10, max: 0, current: 50)
        XCTAssertNil(DDCPacket.parseGetVCPReply(zeroMaxBrightness, expectedCommand: 0x10))

        let zeroMaxInput = makeReply(vcpEcho: 0x60, max: 0, current: 0x0F11)
        XCTAssertEqual(
            DDCPacket.parseGetVCPReply(zeroMaxInput, expectedCommand: 0x60),
            VCPValue(current: 0x0F11, max: 0)
        )

        XCTAssertNil(DDCPacket.parseGetVCPReply(Array(validBrightness.prefix(10)), expectedCommand: 0x10))
    }

    func testCapabilitiesRequestAndReplyParsing() {
        let req = DDCPacket.capabilitiesRequestPayload(offset: 0x0020)
        XCTAssertEqual(Array(req[0..<4]), [0x83, 0xF3, 0x00, 0x20])
        XCTAssertEqual(req[4], DDCPacket.checksum(seed: 0x6E, bytes: [0x51, 0x83, 0xF3, 0x00, 0x20]))

        let chunkText = Array("(vcp(10 60(0F 11)))".utf8)
        let lengthByte = UInt8(0x80 | (chunkText.count + 3))
        var reply: [UInt8] = [0x6E, lengthByte, 0xE3, 0x00, 0x20] + chunkText
        reply.append(DDCPacket.checksum(seed: 0x50, bytes: reply))

        XCTAssertEqual(DDCPacket.parseCapabilitiesReply(reply, expectedOffset: 0x0020), chunkText)
        XCTAssertNil(DDCPacket.parseCapabilitiesReply(reply, expectedOffset: 0x0000))

        var emptyReply: [UInt8] = [0x6E, 0x83, 0xE3, 0x00, 0x40]
        emptyReply.append(DDCPacket.checksum(seed: 0x50, bytes: emptyReply))
        XCTAssertEqual(DDCPacket.parseCapabilitiesReply(emptyReply, expectedOffset: 0x0040), [])

        var badReply = reply
        badReply[badReply.count - 1] ^= 0x01
        XCTAssertNil(DDCPacket.parseCapabilitiesReply(badReply, expectedOffset: 0x0020))
    }

    func testDDCServiceMatcherPrefersExactLocationForIdenticalMonitors() {
        let locA = "IOService:/AppleARMPE/arm-io/dispext0/AppleCLCD2"
        let locB = "IOService:/AppleARMPE/arm-io/dispext1/AppleCLCD2"

        let services: [DDCServiceMatcher.Identity?] = [
            .init(vendor: 0x10AC, product: 0xD0B4, serial: 0, location: locB),
            .init(vendor: 0x10AC, product: 0xD0B4, serial: 0, location: locA)
        ]
        let displays: [(id: CGDirectDisplayID, identity: DDCServiceMatcher.Identity)] = [
            (id: 2, identity: .init(vendor: 0x10AC, product: 0xD0B4, serial: 0, location: locA)),
            (id: 3, identity: .init(vendor: 0x10AC, product: 0xD0B4, serial: 0, location: locB))
        ]

        let result = DDCServiceMatcher.match(services: services, displays: displays)
        XCTAssertEqual(result.byDisplayID, [2: 1, 3: 0])
        XCTAssertFalse(result.ambiguous)
    }

    func testDDCServiceMatcherPairsDualIdenticalMonitorsByAppleSiliconUnitToken() {
        let proxyPath1 = "IOService:/AppleARMPE/arm-io@10F00000/AppleT602xIO/dcpext1@89A00000/DCPAVServiceProxy"
        let proxyPath0 = "IOService:/AppleARMPE/arm-io@10F00000/AppleT602xIO/dcpext0@89000000/DCPAVServiceProxy"
        let dispLoc0 = "IOService:/AppleARMPE/arm-io@10F00000/AppleT602xIO/dispext0@88000000/AppleCLCD2"
        let dispLoc1 = "IOService:/AppleARMPE/arm-io@10F00000/AppleT602xIO/dispext1@88800000/AppleCLCD2"

        XCTAssertEqual(DDCServiceMatcher.displayUnitToken(from: proxyPath0), "ext:0")
        XCTAssertEqual(DDCServiceMatcher.displayUnitToken(from: dispLoc0), "ext:0")
        XCTAssertEqual(DDCServiceMatcher.displayUnitToken(from: proxyPath1), "ext:1")
        XCTAssertEqual(DDCServiceMatcher.displayUnitToken(from: dispLoc1), "ext:1")

        let services: [DDCServiceMatcher.Identity?] = [
            .init(vendor: 0, product: 0, serial: 0, location: proxyPath1),
            .init(vendor: 0, product: 0, serial: 0, location: proxyPath0)
        ]
        let displays: [(id: CGDirectDisplayID, identity: DDCServiceMatcher.Identity)] = [
            (id: 100, identity: .init(vendor: 0x61A9, product: 0x27B3, serial: 0, location: dispLoc0)),
            (id: 200, identity: .init(vendor: 0x61A9, product: 0x27B3, serial: 0, location: dispLoc1))
        ]

        let result = DDCServiceMatcher.match(services: services, displays: displays)
        XCTAssertEqual(result.byDisplayID, [100: 1, 200: 0])
        XCTAssertFalse(result.ambiguous)
    }

    func testDDCServiceMatcherDecodesEISAManufacturerFallback() {
        XCTAssertEqual(DDCServiceMatcher.decodeEISA(manufacturerCode: "DEL"), 0x10AC)
        XCTAssertNil(DDCServiceMatcher.decodeEISA(manufacturerCode: "12"))

        let attrs: [String: Any] = [
            "ManufacturerID": "DEL",
            "ProductID": 0x41F2
        ]
        let identity = DDCServiceMatcher.extractIdentity(from: attrs, location: "/dcpext0")
        XCTAssertEqual(identity?.vendor, 0x10AC)
        XCTAssertEqual(identity?.product, 0x41F2)
        XCTAssertEqual(identity?.serial, 0)
        XCTAssertEqual(identity?.location, "/dcpext0")
    }

    func testDDCServiceMatcherMatchesBySerialThenVendorProductThenOrder() {
        let services: [DDCServiceMatcher.Identity?] = [
            .init(vendor: 0x1E6D, product: 0x5B7F, serial: 9999),
            .init(vendor: 0x1E6D, product: 0x5B7F, serial: 1111),
            nil
        ]
        let displays: [(id: CGDirectDisplayID, identity: DDCServiceMatcher.Identity)] = [
            (id: 10, identity: .init(vendor: 0x1E6D, product: 0x5B7F, serial: 1111)),
            (id: 11, identity: .init(vendor: 0x1E6D, product: 0x5B7F, serial: 9999)),
            (id: 12, identity: .init(vendor: 0x0469, product: 0x2001, serial: 0))
        ]

        let result = DDCServiceMatcher.match(services: services, displays: displays)
        XCTAssertEqual(result.byDisplayID, [10: 1, 11: 0, 12: 2])
        XCTAssertFalse(result.ambiguous)
    }

    func testDDCServiceMatcherFlagsAmbiguousFallback() {
        let services: [DDCServiceMatcher.Identity?] = [nil, nil]
        let displays: [(id: CGDirectDisplayID, identity: DDCServiceMatcher.Identity)] = [
            (id: 20, identity: .init(vendor: 0x10AC, product: 0x1000, serial: 0)),
            (id: 10, identity: .init(vendor: 0x10AC, product: 0x1000, serial: 0))
        ]

        let result = DDCServiceMatcher.match(services: services, displays: displays)
        XCTAssertEqual(result.byDisplayID, [10: 0, 20: 1])
        XCTAssertTrue(result.ambiguous)
    }

    func testExtractIdentityHandlesSignedNegativeIntBitPatterns() {
        let negativeSerial = Int(Int32(bitPattern: 0xFEDC_BA98))
        let attrs: [String: Any] = [
            "LegacyManufacturerID": NSNumber(value: 0x10AC),
            "ProductID": 0x4123,
            "SerialNumber": negativeSerial
        ]
        let identity = DDCServiceMatcher.extractIdentity(from: attrs, location: "/dispext0")
        XCTAssertEqual(
            identity,
            DDCServiceMatcher.Identity(
                vendor: 0x10AC,
                product: 0x4123,
                serial: 0xFEDC_BA98,
                location: "/dispext0"
            )
        )
        XCTAssertNil(DDCServiceMatcher.extractIdentity(from: ["LegacyManufacturerID": 0x10AC]))
    }

    func testVolumeScalingAndNormalizedMax() {
        XCTAssertEqual(VolumeMath.normalizedMax(from: 0), 100)
        XCTAssertEqual(VolumeMath.normalizedMax(from: 50), 50)
        XCTAssertEqual(VolumeMath.normalizedMax(from: 100), 100)
        XCTAssertEqual(VolumeMath.normalizedMax(from: 255), 255)
        XCTAssertEqual(VolumeMath.normalizedMax(from: 300), 100)

        XCTAssertEqual(VolumeMath.ddcRawValue(forPercent: 50, maxValue: 64), 32)
        XCTAssertEqual(VolumeMath.ddcRawValue(forPercent: 100, maxValue: 50), 50)
        XCTAssertEqual(VolumeMath.ddcRawValue(forPercent: -10, maxValue: 100), 0)
        XCTAssertEqual(VolumeMath.ddcRawValue(forPercent: 150, maxValue: 100), 100)

        XCTAssertEqual(VolumeMath.percent(fromDDCRaw: 32, maxValue: 64), 50)
        XCTAssertEqual(VolumeMath.percent(fromDDCRaw: 25, maxValue: 50), 50)
        XCTAssertEqual(VolumeMath.percent(fromDDCRaw: 120, maxValue: 100), 100)
    }

    func testVolumeMuteStateMachine() {
        let muted = VolumeMath.toggleMuteState(currentVolume: 64, isMuted: false, savedPreMuteVolume: nil)
        XCTAssertEqual(muted, VolumeMath.MuteTransition(volume: 0, isMuted: true, preMuteVolume: 64))

        let unmuted = VolumeMath.toggleMuteState(currentVolume: 0, isMuted: true, savedPreMuteVolume: 64)
        XCTAssertEqual(unmuted, VolumeMath.MuteTransition(volume: 64, isMuted: false, preMuteVolume: 64))

        let unmutedDefault = VolumeMath.toggleMuteState(currentVolume: 0, isMuted: true, savedPreMuteVolume: nil)
        XCTAssertEqual(unmutedDefault, VolumeMath.MuteTransition(volume: 25, isMuted: false, preMuteVolume: 25))

        let unmutedZeroSaved = VolumeMath.toggleMuteState(currentVolume: 0, isMuted: true, savedPreMuteVolume: 0)
        XCTAssertEqual(unmutedZeroSaved.volume, 25)
        XCTAssertFalse(unmutedZeroSaved.isMuted)

        XCTAssertEqual(VolumeMath.parseMuteVCPReply(0x0001), true)
        XCTAssertEqual(VolumeMath.parseMuteVCPReply(0x0002), false)
        XCTAssertEqual(VolumeMath.parseMuteVCPReply(0xFF01), true)
        XCTAssertNil(VolumeMath.parseMuteVCPReply(0x0000))

        XCTAssertEqual(
            VolumeMath.resolveMuteToggle(
                supportsMuteVCP: true,
                currentVolume: 64,
                isMuted: false,
                savedPreMuteVolume: nil
            ),
            .writeMuteVCP(DDCService.muteVCPValueMuted, isMuted: true)
        )
        XCTAssertEqual(
            VolumeMath.resolveMuteToggle(
                supportsMuteVCP: true,
                currentVolume: 64,
                isMuted: true,
                savedPreMuteVolume: nil
            ),
            .writeMuteVCP(DDCService.muteVCPValueUnmuted, isMuted: false)
        )
        XCTAssertEqual(
            VolumeMath.resolveMuteToggle(
                supportsMuteVCP: false,
                currentVolume: 64,
                isMuted: false,
                savedPreMuteVolume: nil
            ),
            .writeVolumePercent(0, isMuted: true, preMuteVolume: 64)
        )

        var muteReplyBytes: [UInt8] = [0x6E, 0x88, 0x02, 0x00, DDCService.muteVCP, 0x01, 0x00, 0x00, 0x00, 0x01]
        muteReplyBytes.append(DDCPacket.checksum(seed: 0x50, bytes: muteReplyBytes))
        XCTAssertEqual(
            DDCPacket.parseGetVCPReply(muteReplyBytes, expectedCommand: DDCService.muteVCP),
            VCPValue(current: 1, max: 0)
        )
    }

    func testVolumeAudioRoutingAndControllerExtraction() {
        XCTAssertEqual(
            VolumeMath.displayController(inRegistryPath: "IOService:/AppleARMPE/arm-io@10F00000/dispext1@800000/DCPAVAudioDriver"),
            "dispext1"
        )
        XCTAssertEqual(
            VolumeMath.displayController(inRegistryPath: "IOService:/AppleARMPE/arm-io/disp0/AppleCLCD2"),
            "disp0"
        )
        XCTAssertNil(VolumeMath.displayController(inRegistryPath: "IOService:/AppleARMPE/usb-audio"))

        let candidates = [
            VolumeMath.VolumeRouteCandidate(displayUUID: "uuid-dell", name: "DELL U2723QE"),
            VolumeMath.VolumeRouteCandidate(displayUUID: "uuid-lg", name: "LG UltraFine")
        ]

        let speakers = VolumeMath.AudioOutputDescriptor(
            name: "MacBook Pro Speakers",
            isDisplayAudio: false,
            hasSystemVolume: true
        )
        XCTAssertNil(VolumeMath.resolveTargetDisplayUUID(output: speakers, candidates: candidates))

        let hdmiExact = VolumeMath.AudioOutputDescriptor(
            name: "Generic HDMI Audio",
            isDisplayAudio: true,
            hasSystemVolume: false,
            matchedDisplayUUID: "uuid-lg"
        )
        XCTAssertEqual(VolumeMath.resolveTargetDisplayUUID(output: hdmiExact, candidates: candidates), "uuid-lg")

        let dpByName = VolumeMath.AudioOutputDescriptor(
            name: "DELL U2723QE",
            isDisplayAudio: true,
            hasSystemVolume: false,
            matchedDisplayUUID: nil
        )
        XCTAssertEqual(VolumeMath.resolveTargetDisplayUUID(output: dpByName, candidates: candidates), "uuid-dell")

        let ambiguous = VolumeMath.AudioOutputDescriptor(
            name: "HDMI Output",
            isDisplayAudio: true,
            hasSystemVolume: false,
            matchedDisplayUUID: nil
        )
        XCTAssertNil(VolumeMath.resolveTargetDisplayUUID(output: ambiguous, candidates: candidates))

        XCTAssertEqual(
            VolumeMath.resolveTargetDisplayUUID(output: ambiguous, candidates: [candidates[0]]),
            "uuid-dell"
        )
    }

    func testInputSourceMappingAndCapabilities() {
        XCTAssertEqual(DDCInputSource.from(code: 0x0F), .displayPort1)
        XCTAssertEqual(DDCInputSource.from(code: 0x10), .displayPort2)
        XCTAssertEqual(DDCInputSource.from(code: 0x11), .hdmi1)
        XCTAssertEqual(DDCInputSource.from(code: 0x12), .hdmi2)
        XCTAssertEqual(DDCInputSource.from(code: 0x13), .hdmi3)
        XCTAssertEqual(DDCInputSource.from(code: 0x1B), .usbC)
        XCTAssertEqual(DDCInputSource.from(code: 0x19), .usbCAlt)

        XCTAssertEqual(DDCInputSource.currentCode(fromReply: 0x0F1B), 0x1B)

        let custom = DDCInputSource.from(code: 0x9A)
        XCTAssertEqual(custom.code, 0x9A)
        XCTAssertEqual(custom.category, .other)
        XCTAssertTrue(custom.name.contains("9A"))

        let caps = "(prot(monitor)type(lcd)vcp(10 60(0F 1112 1b) 62 8D))"
        let parsed = DDCInputSource.parseCapabilities(caps)
        XCTAssertEqual(parsed, [.displayPort1, .hdmi1, .hdmi2, .usbC])

        XCTAssertEqual(DDCInputSource.parse(text: "HDMI 2"), .hdmi2)
        XCTAssertEqual(DDCInputSource.parse(text: "dp1"), .displayPort1)
        XCTAssertEqual(DDCInputSource.parse(text: "usb-c"), .usbC)
        XCTAssertEqual(DDCInputSource.parse(text: "0x13"), .hdmi3)
    }

    func testBrightnessStepsAndSubZeroGammaMath() {
        var level = 0
        for _ in 0..<16 {
            level = BrightnessMath.nextStep(from: level, up: true, fine: false)
        }
        XCTAssertEqual(level, 100)

        for _ in 0..<16 {
            level = BrightnessMath.nextStep(from: level, up: false, fine: false)
        }
        XCTAssertEqual(level, 0)

        XCTAssertEqual(BrightnessMath.nextStep(from: 50, up: true, fine: true), 52)
        XCTAssertEqual(BrightnessMath.nextStep(from: 50, up: false, fine: true), 48)

        let noSubZero = BrightnessMath.stepCombined(
            brightness: 0,
            softwareDimmingFactor: 1.0,
            up: false,
            fine: false,
            allowSubZero: false
        )
        XCTAssertEqual(noSubZero.brightness, 0)
        XCTAssertEqual(noSubZero.softwareDimmingFactor, 1.0, accuracy: 0.0001)
        XCTAssertFalse(noSubZero.isSubZeroActive)

        let dim1 = BrightnessMath.stepCombined(
            brightness: 0,
            softwareDimmingFactor: 1.0,
            up: false,
            fine: false,
            allowSubZero: true
        )
        XCTAssertEqual(dim1.brightness, 0)
        XCTAssertEqual(dim1.softwareDimmingFactor, 0.85, accuracy: 0.0001)
        XCTAssertTrue(dim1.isSubZeroActive)

        let restore = BrightnessMath.stepCombined(
            brightness: 0,
            softwareDimmingFactor: 0.85,
            up: true,
            fine: false,
            allowSubZero: true
        )
        XCTAssertEqual(restore.brightness, 0)
        XCTAssertEqual(restore.softwareDimmingFactor, 1.0, accuracy: 0.0001)
        XCTAssertFalse(restore.isSubZeroActive)

        XCTAssertEqual(
            BrightnessMath.combinedLuminance(hardwarePercent: 50, softwareDimmingFactor: 0.5),
            0.25,
            accuracy: 0.0001
        )
    }

    func testGammaDimmingTableAndRoundTripMapping() {
        let identity = GammaService.buildDimmingTable(factor: 1.0, tableSize: 256)
        XCTAssertEqual(identity.count, 256)
        XCTAssertEqual(identity.first ?? -1, 0.0, accuracy: 0.0001)
        XCTAssertEqual(identity.last ?? -1, 1.0, accuracy: 0.0001)

        let half = GammaService.buildDimmingTable(factor: 0.5, tableSize: 256)
        XCTAssertEqual(half.first ?? -1, 0.0, accuracy: 0.0001)
        XCTAssertEqual(half.last ?? -1, 0.5, accuracy: 0.0001)

        let clampedFloor = GammaService.buildDimmingTable(factor: 0.0, tableSize: 256)
        XCTAssertEqual(clampedFloor.last ?? -1, Float(GammaService.minDimmingFactor), accuracy: 0.0001)

        for p in [0, 25, 50, 75, 100] {
            let factor = GammaService.dimmingFactor(forSoftwareBrightnessPercent: Double(p))
            XCTAssertEqual(GammaService.softwareBrightnessPercent(forDimmingFactor: factor), p)
        }
    }

    func testGammaServicePreservesAndRestoresBaselineICCLUT() {
        final class FakeGammaHardware: GammaHardware, @unchecked Sendable {
            private let lock = NSLock()
            var liveTables: [CGDirectDisplayID: GammaTable] = [:]
            var captureCount = 0
            var applyHistory: [(CGDirectDisplayID, GammaTable)] = []
            var failNextApply = false
            var restoreColorSyncCount = 0

            func captureTable(for displayID: CGDirectDisplayID) -> GammaTable? {
                lock.withLock {
                    captureCount += 1
                    return liveTables[displayID]
                }
            }

            func applyTable(_ table: GammaTable, to displayID: CGDirectDisplayID) -> Bool {
                lock.withLock {
                    if failNextApply {
                        failNextApply = false
                        return false
                    }
                    liveTables[displayID] = table
                    applyHistory.append((displayID, table))
                    return true
                }
            }

            func restoreColorSyncSettings() {
                lock.withLock {
                    restoreColorSyncCount += 1
                }
            }
        }

        let hw = FakeGammaHardware()
        let warmICC = GammaTable(
            red: [0.0, 0.50, 1.0],
            green: [0.0, 0.45, 0.90],
            blue: [0.0, 0.40, 0.80]
        )
        let displayID: CGDirectDisplayID = 77
        hw.liveTables[displayID] = warmICC

        let service = GammaService(hardware: hw, observeSystemNotifications: false)

        service.applyDimming(factor: 0.5, for: displayID)
        service.applyDimming(factor: 0.25, for: displayID)
        service.flushSync()

        XCTAssertEqual(hw.captureCount, 1, "Baseline ICC LUT must be captured once before dimming")
        let quartered = hw.liveTables[displayID]
        XCTAssertEqual(quartered?.red[2] ?? -1, 0.25, accuracy: 0.0001)
        XCTAssertEqual(quartered?.green[2] ?? -1, 0.225, accuracy: 0.0001)
        XCTAssertEqual(quartered?.blue[2] ?? -1, 0.20, accuracy: 0.0001)

        // Simulate macOS installing a new ICC profile, then reapplying dimming.
        let coolerICC = GammaTable(
            red: [0.0, 0.42, 0.84],
            green: [0.0, 0.48, 0.96],
            blue: [0.0, 0.50, 1.0]
        )
        hw.liveTables[displayID] = coolerICC
        service.reapplyAllActive()
        service.flushSync()

        let reapplied = hw.liveTables[displayID]
        XCTAssertEqual(reapplied?.red[2] ?? -1, 0.21, accuracy: 0.0001)
        XCTAssertEqual(reapplied?.blue[2] ?? -1, 0.25, accuracy: 0.0001)

        // Restoring to 1.0 writes back the updated ICC baseline instead of a flat identity ramp.
        service.applyDimming(factor: 1.0, for: displayID)
        service.flushSync()
        XCTAssertEqual(hw.liveTables[displayID], coolerICC)

        // Software blanking followed by restoreAllDisplaysSync falls back to ColorSync on failure.
        service.applySoftwareBlanking(for: displayID)
        service.flushSync()
        XCTAssertEqual(hw.liveTables[displayID]?.red, [0.0, 0.0, 0.0])

        hw.failNextApply = true
        service.restoreAllDisplaysSync()
        XCTAssertEqual(hw.restoreColorSyncCount, 1)
    }

    func testDDCOperationGenerationAndQueuePoolHold() {
        var gen = DDCOperationGeneration()
        let t1 = gen.nextRequest(for: 1)
        XCTAssertTrue(gen.isCurrentTopology(t1, for: 1))
        XCTAssertTrue(gen.isLatestRequest(t1, for: 1))

        let t2 = gen.nextRequest(for: 1)
        XCTAssertTrue(gen.isCurrentTopology(t1, for: 1))
        XCTAssertFalse(gen.isLatestRequest(t1, for: 1))
        XCTAssertTrue(gen.isLatestRequest(t2, for: 1))

        gen.invalidate(displayID: 1)
        XCTAssertFalse(gen.isCurrentTopology(t2, for: 1))
        XCTAssertFalse(gen.isLatestRequest(t2, for: 1))

        final class SyncFlags: @unchecked Sendable {
            private let lock = NSLock()
            private var firstDone = false
            private var secondRan = false
            func markFirstDone() { lock.withLock { firstDone = true } }
            func isFirstDone() -> Bool { lock.withLock { firstDone } }
            func markSecondRan() { lock.withLock { secondRan = true } }
            func isSecondRan() -> Bool { lock.withLock { secondRan } }
        }

        let pool = DDCOperationQueuePool()
        let flags = SyncFlags()

        let drainedExp = expectation(description: "pool drained")
        let nestedDrainedExp = expectation(description: "nested hold drained")
        let resumedExp = expectation(description: "work resumed after release")

        let q = pool.queue(for: 42)
        q.async {
            Thread.sleep(forTimeInterval: 0.03)
            flags.markFirstDone()
        }

        let release1 = pool.hold(timeout: 2.0) {
            XCTAssertTrue(flags.isFirstDone(), "First work item must complete before hold signals drained")
            drainedExp.fulfill()
        }
        wait(for: [drainedExp], timeout: 2.0)

        let release2 = pool.hold(timeout: 2.0) {
            nestedDrainedExp.fulfill()
        }
        wait(for: [nestedDrainedExp], timeout: 2.0)

        q.async {
            flags.markSecondRan()
            resumedExp.fulfill()
        }

        // Releasing only the nested hold must keep queues parked while hold 1 is still active.
        release2()
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertFalse(flags.isSecondRan(), "Queued work must stay blocked until all holds release")

        release1()
        wait(for: [resumedExp], timeout: 2.0)
        XCTAssertTrue(flags.isSecondRan())
    }

    func testMediaKeyParserDecoding() {
        let fineFlags: CGEventFlags = [.maskAlternate, .maskShift]

        let brightUpData = (MediaKeyParser.nxKeyBrightnessUp << 16) | (0x0A << 8)
        XCTAssertEqual(
            MediaKeyParser.parseSystemDefined(subtype: 8, data1: brightUpData, flags: []),
            .brightnessUp(fine: false)
        )
        XCTAssertEqual(
            MediaKeyParser.parseSystemDefined(subtype: 8, data1: brightUpData, flags: fineFlags),
            .brightnessUp(fine: true)
        )

        let volDownData = (MediaKeyParser.nxKeySoundDown << 16) | (0x0A << 8)
        XCTAssertEqual(
            MediaKeyParser.parseSystemDefined(subtype: 8, data1: volDownData, flags: []),
            .volumeDown(fine: false)
        )

        let muteData = (MediaKeyParser.nxKeyMute << 16) | (0x0A << 8)
        XCTAssertEqual(
            MediaKeyParser.parseSystemDefined(subtype: 8, data1: muteData, flags: []),
            .mute
        )

        let keyUpData = (MediaKeyParser.nxKeyBrightnessUp << 16) | (0x0B << 8)
        XCTAssertNil(MediaKeyParser.parseSystemDefined(subtype: 8, data1: keyUpData, flags: []))

        XCTAssertNil(MediaKeyParser.parseSystemDefined(subtype: 7, data1: brightUpData, flags: []))

        XCTAssertEqual(MediaKeyParser.parseRawKeyDown(keyCode: 144, flags: []), .brightnessUp(fine: false))
        XCTAssertEqual(MediaKeyParser.parseRawKeyDown(keyCode: 145, flags: fineFlags), .brightnessDown(fine: true))
        XCTAssertEqual(MediaKeyParser.parseRawKeyDown(keyCode: 113, flags: []), .brightnessUp(fine: false))
        XCTAssertEqual(MediaKeyParser.parseRawKeyDown(keyCode: 107, flags: []), .brightnessDown(fine: false))
        XCTAssertNil(MediaKeyParser.parseRawKeyDown(keyCode: 49, flags: []))

        let hidUp = MediaKeyParser.parseHIDConsumerBrightness(
            usagePage: MediaKeyParser.hidPageConsumer,
            usage: MediaKeyParser.hidUsageBrightnessUp,
            integerValue: 1,
            flags: []
        )
        XCTAssertEqual(hidUp, MediaKeyEvent(code: .brightnessUp, phase: .down))

        let hidRelease = MediaKeyParser.parseHIDConsumerBrightness(
            usagePage: MediaKeyParser.hidPageConsumer,
            usage: MediaKeyParser.hidUsageBrightnessDown,
            integerValue: 0,
            flags: []
        )
        XCTAssertEqual(hidRelease, MediaKeyEvent(code: .brightnessDown, phase: .up))
        XCTAssertNil(MediaKeyParser.parseHIDConsumerBrightness(usagePage: 0x01, usage: 0x006F, integerValue: 1, flags: []))
    }

    func testMediaKeyPolicyKeyUpPairingOptionPassthroughAndHIDDeduplication() {
        var policy = MediaKeyPolicy()

        // Normal keyDown + paired keyUp are both consumed.
        let down = MediaKeyEvent(code: .brightnessDown, phase: .down)
        let up = MediaKeyEvent(code: .brightnessDown, phase: .up)
        XCTAssertEqual(policy.decide(event: down, canCapture: true), .consume(action: .brightnessDown(fine: false), released: nil))
        XCTAssertEqual(policy.decide(event: up, canCapture: false), .consume(action: nil, released: .brightnessDown))
        XCTAssertEqual(policy.decide(event: up, canCapture: false), .passThrough)

        // Bare Option passes through stripping Option on both down and up.
        let optDown = MediaKeyEvent(code: .volumeUp, phase: .down, modifiers: .option)
        let optUp = MediaKeyEvent(code: .volumeUp, phase: .up, modifiers: .option)
        XCTAssertEqual(policy.decide(event: optDown, canCapture: true), .passThroughStrippingOption)
        XCTAssertEqual(policy.decide(event: optUp, canCapture: false), .passThroughStrippingOption)

        // Option+Shift stays captured as fine step.
        let fineDown = MediaKeyEvent(code: .volumeUp, phase: .down, modifiers: [.option, .shift])
        XCTAssertEqual(policy.decide(event: fineDown, canCapture: true), .consume(action: .volumeUp(fine: true), released: nil))

        // Command/Control combinations pass through.
        let cmdDown = MediaKeyEvent(code: .brightnessUp, phase: .down, modifiers: .command)
        XCTAssertEqual(policy.decide(event: cmdDown, canCapture: true), .passThrough)

        // Repeated mute down is consumed silently without toggling again.
        let muteRepeat = MediaKeyEvent(code: .mute, phase: .down, isRepeat: true)
        XCTAssertEqual(policy.decide(event: muteRepeat, canCapture: true), .consume(action: nil, released: nil))

        // Bidirectional 40ms deduplicator between CGEventTap and IOHIDManager.
        var dedup = BrightnessKeyDeduplicator(windowSeconds: 0.040)
        XCTAssertTrue(dedup.recordCGEventAndShouldDispatch(code: .brightnessUp, phase: .down, isRepeat: false, at: 1.000))
        XCTAssertFalse(dedup.shouldAcceptHIDEvent(code: .brightnessUp, phase: .down, at: 1.020))
        XCTAssertTrue(dedup.shouldAcceptHIDEvent(code: .brightnessUp, phase: .down, at: 1.100))
        XCTAssertFalse(dedup.recordCGEventAndShouldDispatch(code: .brightnessUp, phase: .down, isRepeat: false, at: 1.125))
    }
}
