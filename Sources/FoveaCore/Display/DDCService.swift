import Foundation
import CoreGraphics
import IOKit
import IOKit.i2c
import IOKit.graphics
import os.log
import CFoveaBridge

public struct VCPValue: Equatable, Sendable {
    public let current: UInt16
    public let max: UInt16

    public init(current: UInt16, max: UInt16) {
        self.current = current
        self.max = max
    }
}

public enum DDCPacket {
    public static let i2cAddress7Bit: UInt32 = 0x37
    public static let writeAddress8Bit: UInt8 = 0x6E
    public static let readAddress8Bit: UInt8 = 0x6F
    public static let hostSourceAddress: UInt8 = 0x51
    public static let replyChecksumSeed: UInt8 = 0x50

    public static let capabilitiesReplyLength: Int = 38

    public static func checksum(seed: UInt8, bytes: [UInt8]) -> UInt8 {
        bytes.reduce(seed, ^)
    }

    /// Set VCP payload after the `0x51` sub-address (for `IOAVServiceWriteI2C`).
    public static func setVCPPayload(command: UInt8, value: UInt16) -> [UInt8] {
        let high = UInt8((value >> 8) & 0xFF)
        let low = UInt8(value & 0xFF)
        let body: [UInt8] = [0x84, 0x03, command, high, low]
        let cs = checksum(seed: writeAddress8Bit, bytes: [hostSourceAddress] + body)
        return body + [cs]
    }

    /// Set VCP frame starting with `0x51` (for Intel `IOI2CRequest`).
    public static func setVCPFrame(command: UInt8, value: UInt16) -> [UInt8] {
        [hostSourceAddress] + setVCPPayload(command: command, value: value)
    }

    /// Get VCP payload after the `0x51` sub-address (for `IOAVServiceWriteI2C`).
    public static func getVCPPayload(command: UInt8) -> [UInt8] {
        let body: [UInt8] = [0x82, 0x01, command]
        let cs = checksum(seed: writeAddress8Bit, bytes: [hostSourceAddress] + body)
        return body + [cs]
    }

    /// Get VCP frame starting with `0x51` (for Intel `IOI2CRequest`).
    public static func getVCPFrame(command: UInt8) -> [UInt8] {
        [hostSourceAddress] + getVCPPayload(command: command)
    }

    /// Decodes an 11-byte Get VCP reply: `[0x6E, 0x88, 0x02, result, vcp, type, maxHi, maxLo, curHi, curLo, checksum]`.
    public static func parseGetVCPReply(
        _ reply: [UInt8],
        expectedCommand: UInt8,
        allowZeroMax: Bool = false
    ) -> VCPValue? {
        guard reply.count >= 11 else { return nil }
        guard reply[0] == writeAddress8Bit,
              reply[2] == 0x02,
              reply[3] == 0x00,
              reply[4] == expectedCommand else {
            return nil
        }

        let expectedChecksum = checksum(seed: replyChecksumSeed, bytes: Array(reply[0...9]))
        guard expectedChecksum == reply[10] else {
            return nil
        }

        let maxVal = (UInt16(reply[6]) << 8) | UInt16(reply[7])
        let curVal = (UInt16(reply[8]) << 8) | UInt16(reply[9])

        if maxVal == 0 && !allowZeroMax
            && expectedCommand != DDCInputSource.vcpCode
            && expectedCommand != DDCService.muteVCP {
            return nil
        }
        return VCPValue(current: curVal, max: maxVal)
    }

    /// Capabilities Request (`0xF3`) payload after the `0x51` sub-address.
    public static func capabilitiesRequestPayload(offset: Int) -> [UInt8] {
        let body: [UInt8] = [
            0x83,
            0xF3,
            UInt8((offset >> 8) & 0xFF),
            UInt8(offset & 0xFF)
        ]
        let cs = checksum(seed: writeAddress8Bit, bytes: [hostSourceAddress] + body)
        return body + [cs]
    }

    /// Capabilities Request (`0xF3`) frame starting with `0x51`.
    public static func capabilitiesRequestFrame(offset: Int) -> [UInt8] {
        [hostSourceAddress] + capabilitiesRequestPayload(offset: offset)
    }

    /// Decodes one `0xE3` capabilities chunk; returns `[]` at end of string, or `nil` if malformed.
    public static func parseCapabilitiesReply(_ reply: [UInt8], expectedOffset: Int) -> [UInt8]? {
        guard reply.count >= 6,
              reply[0] == writeAddress8Bit,
              reply[2] == 0xE3 else {
            return nil
        }
        let length = Int(reply[1] & 0x7F)
        guard length >= 3, length <= 35, reply.count > length + 2 else {
            return nil
        }
        let echoedOffset = (Int(reply[3]) << 8) | Int(reply[4])
        guard echoedOffset == expectedOffset else { return nil }

        let expectedChecksum = checksum(seed: replyChecksumSeed, bytes: Array(reply[0..<(length + 2)]))
        guard expectedChecksum == reply[length + 2] else {
            return nil
        }
        return Array(reply[5..<(length + 2)])
    }
}

public final class DDCService: @unchecked Sendable {
    public static let shared = DDCService()

    public static let brightnessVCP: UInt8 = 0x10
    public static let volumeVCP: UInt8 = 0x62
    public static let muteVCP: UInt8 = 0x8D
    public static let muteVCPValueMuted: UInt16 = 0x0001
    public static let muteVCPValueUnmuted: UInt16 = 0x0002
    public static let inputSourceVCP: UInt8 = DDCInputSource.vcpCode

    private static let slowOpThresholdMs = 500.0
    private static let deafAttemptMs = 3000.0
    private static let cacheTTL: TimeInterval = 5.0
    private static let readQuarantineThreshold = 6
    private static let readQuarantineInterval: TimeInterval = 600.0
    private static let ddcDisabledDefaultsKey = "fovea.perDisplay.ddcDisabledUUIDs"

    private let operationQueues = DDCOperationQueuePool()

    private struct CacheEntry {
        let value: VCPValue
        let timestamp: Date

        var isExpired: Bool {
            Date().timeIntervalSince(timestamp) > DDCService.cacheTTL
        }
    }

    private let cacheLock = NSLock()
    private var vcpCache: [CGDirectDisplayID: [UInt8: CacheEntry]] = [:]
    private var edidCache: [CGDirectDisplayID: Data] = [:]

    private let readStateLock = NSLock()
    private var readFailStreak: [CGDirectDisplayID: [UInt8: Int]] = [:]
    private var perVCPQuarantineUntil: [CGDirectDisplayID: [UInt8: Date]] = [:]
    private var deafChannelUntil: [CGDirectDisplayID: Date] = [:]
    private var deafWrites: Set<CGDirectDisplayID> = []

    private let disabledLock = NSLock()
    private var disabledUUIDs: Set<String>

    #if arch(arm64)
    private let avServiceLock = NSLock()
    private let avServiceBuildLock = NSLock()
    private var avServiceCache: [CGDirectDisplayID: IOAVService] = [:]
    private var noChannelSince: [CGDirectDisplayID: Date] = [:]
    private let noChannelRetryInterval: TimeInterval = 20.0
    private var avServiceTopology: UInt64 = 0
    private var lastPairingSummary = ""
    #endif

    private init() {
        let stored = UserDefaults.standard.stringArray(forKey: Self.ddcDisabledDefaultsKey) ?? []
        self.disabledUUIDs = Set(stored)
    }

    public func setDDCDisabled(_ disabled: Bool, forUUID uuid: String) {
        disabledLock.withLock {
            if disabled {
                disabledUUIDs.insert(uuid)
            } else {
                disabledUUIDs.remove(uuid)
            }
        }
    }

    public func syncDisabledUUIDs(_ uuids: Set<String>) {
        disabledLock.withLock {
            disabledUUIDs = uuids
        }
    }

    public func isDDCDisabled(for displayID: CGDirectDisplayID) -> Bool {
        let uuid = CGHelpers.stableUUID(for: displayID)
        return disabledLock.withLock { disabledUUIDs.contains(uuid) }
    }

    public func channelLocation(for displayID: CGDirectDisplayID) -> String? {
        CGHelpers.ioDisplayLocation(for: displayID)
    }

    /// Lock-only cache check; never probes IORegistry.
    public func hasKnownChannel(for displayID: CGDirectDisplayID) -> Bool {
        #if arch(arm64)
        return avServiceLock.withLock { avServiceCache[displayID] != nil }
        #else
        return false
        #endif
    }

    /// Reads a VCP value (5s cache, up to 3 attempts on the display's serial queue).
    public func readAsync(
        displayID: CGDirectDisplayID,
        command: UInt8,
        bypassCache: Bool = false,
        completion: @escaping @Sendable (VCPValue?) -> Void
    ) {
        if isDDCDisabled(for: displayID) {
            completion(nil)
            return
        }

        if !bypassCache {
            let cached: VCPValue? = cacheLock.withLock {
                guard let entry = vcpCache[displayID]?[command], !entry.isExpired else { return nil }
                return entry.value
            }
            if let cached {
                completion(cached)
                return
            }
        } else {
            cacheLock.withLock {
                vcpCache[displayID]?[command] = nil
            }
        }

        operationQueues.queue(for: displayID).async { [self] in
            guard self.hasChannel(for: displayID) else {
                completion(nil)
                return
            }
            for attempt in 0..<3 {
                if let value = self.readSynchronous(displayID: displayID, command: command) {
                    self.cacheLock.withLock {
                        self.vcpCache[displayID, default: [:]][command] = CacheEntry(
                            value: value,
                            timestamp: Date()
                        )
                    }
                    self.noteReadOutcome(displayID: displayID, command: command, succeeded: true)
                    completion(value)
                    return
                }
                if self.isReadQuarantined(displayID: displayID, command: command) {
                    break
                }
                if attempt < 2 {
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
            self.noteReadOutcome(displayID: displayID, command: command, succeeded: false)
            FoveaLog.ddc.notice(
                "read \(Self.hex(command), privacy: .public) display \(displayID, privacy: .public): no valid reply"
            )
            completion(nil)
        }
    }

    /// Writes a VCP value (up to 3 attempts on the display's serial queue); clears cached reads on success.
    public func writeAsync(
        displayID: CGDirectDisplayID,
        command: UInt8,
        value: UInt16,
        completion: (@Sendable (Bool) -> Void)? = nil
    ) {
        if isDDCDisabled(for: displayID) {
            operationQueues.queue(for: displayID).async {
                completion?(false)
            }
            return
        }

        operationQueues.queue(for: displayID).async { [self] in
            if self.readStateLock.withLock({ self.deafWrites.contains(displayID) }) {
                completion?(false)
                return
            }

            for attempt in 0..<3 {
                let start = DispatchTime.now()
                if self.writeSynchronous(displayID: displayID, command: command, value: value) {
                    self.cacheLock.withLock {
                        self.vcpCache[displayID]?[command] = nil
                    }
                    FoveaLog.ddc.debug(
                        "write \(Self.hex(command), privacy: .public)=\(value, privacy: .public) display \(displayID, privacy: .public): ok (attempt \(attempt + 1, privacy: .public))"
                    )
                    completion?(true)
                    return
                }
                if Self.millisSince(start) >= Self.deafAttemptMs {
                    self.markChannelDeafAfterWrite(displayID)
                    completion?(false)
                    return
                }
                if attempt < 2 {
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }

            FoveaLog.ddc.error(
                "write \(Self.hex(command), privacy: .public)=\(value, privacy: .public) display \(displayID, privacy: .public): failed after 3 attempts"
            )
            completion?(false)
        }
    }

    public func read(
        displayID: CGDirectDisplayID,
        command: UInt8,
        bypassCache: Bool = false
    ) async -> VCPValue? {
        await withCheckedContinuation { continuation in
            readAsync(displayID: displayID, command: command, bypassCache: bypassCache) { value in
                continuation.resume(returning: value)
            }
        }
    }

    public func write(
        displayID: CGDirectDisplayID,
        command: UInt8,
        value: UInt16
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            writeAsync(displayID: displayID, command: command, value: value) { success in
                continuation.resume(returning: success)
            }
        }
    }

    /// Reads the DDC/CI capabilities string in chunks, yielding between chunks on the display queue. Returns `nil` on Intel or failure.
    public func readCapabilities(displayID: CGDirectDisplayID) async -> String? {
        guard !isDDCDisabled(for: displayID) else { return nil }
        #if arch(arm64)
        var bytes: [UInt8] = []
        var badReplies = 0
        // High-loss monitors can drop ~90% of chunk replies; use a total bad-reply budget without a short streak fuse.
        let maxBadReplies = 400

        while bytes.count < 4096 {
            guard !Task.isCancelled else { return nil }
            guard !isChannelDeaf(displayID) else {
                FoveaLog.ddc.notice("capabilities display \(displayID, privacy: .public): channel deaf, aborting")
                return nil
            }
            let offset = bytes.count
            let chunk: CapabilitiesChunk = await withCheckedContinuation { continuation in
                operationQueues.queue(for: displayID).async { [self] in
                    let start = DispatchTime.now()
                    let reply = self.arm64ReadCapabilitiesChunk(displayID: displayID, offset: offset)
                    if case .bad = reply, Self.millisSince(start) >= Self.deafAttemptMs {
                        self.readStateLock.withLock {
                            self.deafChannelUntil[displayID] = Date().addingTimeInterval(Self.readQuarantineInterval)
                        }
                        FoveaLog.ddc.notice("capabilities display \(displayID, privacy: .public): timed out, quarantining channel")
                    }
                    continuation.resume(returning: reply)
                }
            }
            guard !Task.isCancelled else { return nil }
            switch chunk {
            case .noChannel:
                return nil
            case .bad:
                badReplies += 1
                guard badReplies < maxBadReplies else {
                    FoveaLog.ddc.notice("capabilities display \(displayID, privacy: .public): gave up after \(badReplies, privacy: .public) bad chunks")
                    return nil
                }
            case .data(let chunkBytes):
                if chunkBytes.isEmpty {
                    return String(bytes: bytes.filter { $0 != 0 }, encoding: .isoLatin1)
                }
                bytes.append(contentsOf: chunkBytes)
            }
        }
        return String(bytes: bytes.filter { $0 != 0 }, encoding: .isoLatin1)
        #else
        return nil
        #endif
    }

    /// Returns previously cached EDID bytes without touching IOKit.
    public func cachedEDID(for displayID: CGDirectDisplayID) -> Data? {
        cacheLock.withLock { edidCache[displayID] }
    }

    /// Reads the monitor's raw EDID bytes.
    public func readEDID(displayID: CGDirectDisplayID) async -> Data? {
        if let cached = cacheLock.withLock({ edidCache[displayID] }) {
            return cached
        }
        #if arch(arm64)
        let data: Data? = await withCheckedContinuation { continuation in
            operationQueues.queue(for: displayID).async { [self] in
                guard let avService = self.findAVService(for: displayID) else {
                    continuation.resume(returning: nil)
                    return
                }
                var cfData: Unmanaged<CFData>?
                let status = IOAVServiceCopyEDID(avService, &cfData)
                guard status == kIOReturnSuccess, let retained = cfData?.takeRetainedValue() else {
                    continuation.resume(returning: nil)
                    return
                }
                let bytes = retained as Data
                continuation.resume(returning: bytes.isEmpty ? nil : bytes)
            }
        }
        #else
        let data = CGHelpers.displayInfoDictionary(for: displayID)?["IODisplayEDID"] as? Data
        #endif
        if let data, !data.isEmpty {
            cacheLock.withLock {
                edidCache[displayID] = data
            }
        }
        return data
    }

    public func clearCache(for displayID: CGDirectDisplayID) {
        cacheLock.withLock {
            vcpCache.removeValue(forKey: displayID)
            edidCache.removeValue(forKey: displayID)
        }
        readStateLock.withLock {
            readFailStreak.removeValue(forKey: displayID)
            perVCPQuarantineUntil.removeValue(forKey: displayID)
            deafChannelUntil.removeValue(forKey: displayID)
            deafWrites.remove(displayID)
        }
        #if arch(arm64)
        invalidateAVServiceCache(for: displayID)
        #endif
        // Keep per-display serial queues alive for process lifetime to prevent overlapping slow I2C transactions.
    }

    public func invalidateChannels(for displayIDs: Set<CGDirectDisplayID>) {
        guard !displayIDs.isEmpty else { return }
        for id in displayIDs {
            clearCache(for: id)
        }
    }

    /// Clears write-timeout suppression and read quarantines for `displayID`.
    public func clearDeafWrites(for displayID: CGDirectDisplayID) {
        readStateLock.withLock {
            deafWrites.remove(displayID)
            deafChannelUntil.removeValue(forKey: displayID)
            perVCPQuarantineUntil.removeValue(forKey: displayID)
            readFailStreak.removeValue(forKey: displayID)
        }
    }

    public func invalidateAllChannelMappings() {
        FoveaLog.ddc.notice("display reconfiguration: flushing DDC channel pairings and failure state")
        cacheLock.withLock {
            vcpCache.removeAll()
            edidCache.removeAll()
        }
        readStateLock.withLock {
            readFailStreak.removeAll()
            perVCPQuarantineUntil.removeAll()
            deafChannelUntil.removeAll()
            deafWrites.removeAll()
        }
        #if arch(arm64)
        avServiceLock.withLock {
            avServiceTopology &+= 1
            avServiceCache.removeAll()
            noChannelSince.removeAll()
            lastPairingSummary = ""
        }
        #endif
    }

    public func resetFailureStateAfterWake() {
        FoveaLog.ddc.notice("display wake: clearing DDC failure streaks, caches, and quarantines")
        cacheLock.withLock {
            vcpCache.removeAll()
            edidCache.removeAll()
        }
        readStateLock.withLock {
            readFailStreak.removeAll()
            perVCPQuarantineUntil.removeAll()
            deafChannelUntil.removeAll()
            deafWrites.removeAll()
        }
        #if arch(arm64)
        avServiceLock.withLock {
            avServiceTopology &+= 1
            avServiceCache.removeAll()
            noChannelSince.removeAll()
            lastPairingSummary = ""
        }
        #endif
    }

    /// Drains and pauses all DDC queues until the returned closure runs (15s cap). Required around WindowServer display enable/disable.
    public func hold() async -> @Sendable () -> Void {
        let idle = DispatchSemaphore(value: 0)
        let release = operationQueues.hold(timeout: 15.0) {
            idle.signal()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                idle.wait()
                continuation.resume()
            }
        }
        return release
    }

    private func isChannelDeaf(_ displayID: CGDirectDisplayID) -> Bool {
        readStateLock.withLock {
            guard let until = deafChannelUntil[displayID] else { return false }
            if Date() >= until {
                deafChannelUntil.removeValue(forKey: displayID)
                return false
            }
            return true
        }
    }

    private func isReadQuarantined(displayID: CGDirectDisplayID, command: UInt8) -> Bool {
        readStateLock.withLock {
            let now = Date()
            if let deafUntil = deafChannelUntil[displayID] {
                if now < deafUntil {
                    return true
                }
                deafChannelUntil.removeValue(forKey: displayID)
            }
            if let vcpUntil = perVCPQuarantineUntil[displayID]?[command] {
                if now < vcpUntil {
                    return true
                }
                perVCPQuarantineUntil[displayID]?[command] = nil
                readFailStreak[displayID]?[command] = nil
            }
            return false
        }
    }

    private func noteReadOutcome(displayID: CGDirectDisplayID, command: UInt8, succeeded: Bool) {
        let newlyQuarantinedStreak: Int? = readStateLock.withLock {
            if succeeded {
                readFailStreak[displayID]?[command] = nil
                perVCPQuarantineUntil[displayID]?[command] = nil
                deafChannelUntil.removeValue(forKey: displayID)
                return nil
            }
            if let deafUntil = deafChannelUntil[displayID], Date() < deafUntil {
                return nil
            }
            if let vcpUntil = perVCPQuarantineUntil[displayID]?[command], Date() < vcpUntil {
                return nil
            }
            let streak = readFailStreak[displayID, default: [:]][command, default: 0] + 1
            readFailStreak[displayID, default: [:]][command] = streak
            guard streak >= Self.readQuarantineThreshold else { return nil }
            perVCPQuarantineUntil[displayID, default: [:]][command] =
                Date().addingTimeInterval(Self.readQuarantineInterval)
            return streak
        }
        if let streak = newlyQuarantinedStreak {
            FoveaLog.ddc.notice(
                "display \(displayID, privacy: .public): \(streak, privacy: .public) consecutive failed reads of \(Self.hex(command), privacy: .public); quarantining VCP reads for \(Int(Self.readQuarantineInterval), privacy: .public)s"
            )
        }
    }

    private func markChannelDeafAfterWrite(_ displayID: CGDirectDisplayID) {
        readStateLock.withLock {
            deafWrites.insert(displayID)
            deafChannelUntil[displayID] = Date().addingTimeInterval(Self.readQuarantineInterval)
        }
        FoveaLog.ddc.notice(
            "display \(displayID, privacy: .public): write timed out; pausing DDC until reconnect or manual retry"
        )
    }

    private func hasChannel(for displayID: CGDirectDisplayID) -> Bool {
        #if arch(arm64)
        return findAVService(for: displayID) != nil
        #else
        return true
        #endif
    }

    private func writeSynchronous(displayID: CGDirectDisplayID, command: UInt8, value: UInt16) -> Bool {
        if isDDCDisabled(for: displayID) { return false }
        let start = DispatchTime.now()
        defer {
            let elapsed = Self.millisSince(start)
            if elapsed > Self.slowOpThresholdMs {
                FoveaLog.ddc.notice(
                    "slow write \(Self.hex(command), privacy: .public) display \(displayID, privacy: .public): \(Int(elapsed), privacy: .public)ms"
                )
            }
        }
        #if arch(arm64)
        return arm64Write(displayID: displayID, command: command, value: value)
        #elseif arch(x86_64)
        return intelWriteSynchronous(displayID: displayID, command: command, value: value)
        #else
        return false
        #endif
    }

    private func readSynchronous(displayID: CGDirectDisplayID, command: UInt8) -> VCPValue? {
        if isDDCDisabled(for: displayID) { return nil }
        guard !isReadQuarantined(displayID: displayID, command: command) else { return nil }

        let start = DispatchTime.now()
        #if arch(arm64)
        let result = arm64Read(displayID: displayID, command: command)
        #elseif arch(x86_64)
        let result = intelReadSynchronous(displayID: displayID, command: command)
        #else
        let result: VCPValue? = nil
        #endif

        let elapsed = Self.millisSince(start)
        if elapsed > Self.slowOpThresholdMs {
            FoveaLog.ddc.notice(
                "slow read \(Self.hex(command), privacy: .public) display \(displayID, privacy: .public): \(Int(elapsed), privacy: .public)ms"
            )
        }
        if result == nil, elapsed >= Self.deafAttemptMs {
            readStateLock.withLock {
                deafChannelUntil[displayID] = Date().addingTimeInterval(Self.readQuarantineInterval)
            }
            FoveaLog.ddc.notice(
                "display \(displayID, privacy: .public): read timed out (\(Int(elapsed), privacy: .public)ms); quarantining channel"
            )
        }
        return result
    }

    #if arch(arm64)
    private enum CapabilitiesChunk {
        case data([UInt8])
        case bad
        case noChannel
    }

    private static func isPhysicalExternalForDDC(_ displayID: CGDirectDisplayID) -> Bool {
        guard !CGHelpers.isBuiltin(displayID),
              !VirtualDisplayService.isFoveaVirtualDisplay(displayID) else {
            return false
        }
        let infoDict = CGHelpers.displayInfoDictionary(for: displayID)
        let boolFlag: (String) -> Bool = { key in
            guard let raw = infoDict?[key] else { return false }
            if let b = raw as? Bool { return b }
            if let n = raw as? NSNumber { return n.boolValue }
            return false
        }
        let hasLocation = (infoDict?[kIODisplayLocationKey] as? String)?.isEmpty == false
        let flags = DisplayPowerPolicy.classifyDisplayFlags(
            isBuiltin: false,
            isVirtualDeviceFlag: boolFlag("kCGDisplayIsVirtualDevice"),
            isAirPlayFlag: boolFlag("kCGDisplayIsAirPlay"),
            isDfrFlag: boolFlag("kCGDisplayIsDFR"),
            hasIODisplayLocation: hasLocation,
            vendorID: CGHelpers.vendorID(for: displayID),
            productID: CGHelpers.productID(for: displayID),
            isKnownVirtualDisplay: false
        )
        return !flags.isVirtual && !flags.isAirPlay
    }

    private func buildAVServiceMapByProximity() -> (map: [CGDirectDisplayID: IOAVService], ordered: [IOAVService]) {
        let externalIDs = CGHelpers.onlineDisplays().filter { Self.isPhysicalExternalForDDC($0) }
        guard !externalIDs.isEmpty else { return ([:], []) }

        var ordered: [IOAVService] = []
        var identities: [DDCServiceMatcher.Identity?] = []

        // Single DFS walk of kIOServicePlane pairs each DCPAVServiceProxy with sibling DisplayAttributes
        // under the same Apple Silicon dispextN/dcpextN subtree (which live in sibling branches, not parent chains).
        var rootIterator: io_iterator_t = 0
        if IORegistryCreateIterator(
            kIOMainPortDefault,
            kIOServicePlane,
            IOOptionBits(kIORegistryIterateRecursively),
            &rootIterator
        ) == KERN_SUCCESS {
            defer { IOObjectRelease(rootIterator) }

            var productAttrsByUnit: [String: [String: Any]] = [:]
            var lastProductAttrs: [String: Any]?
            var pendingProxies: [(service: IOAVService, path: String?, unit: String?, fallbackAttrs: [String: Any]?)] = []

            var nameBuf = [CChar](repeating: 0, count: 128)
            while case let entry = IOIteratorNext(rootIterator), entry != IO_OBJECT_NULL {
                defer { IOObjectRelease(entry) }

                if let displayAttrs = IORegistryEntryCreateCFProperty(
                    entry,
                    "DisplayAttributes" as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue() as? [String: Any],
                   let productAttrs = displayAttrs["ProductAttributes"] as? [String: Any] {
                    lastProductAttrs = productAttrs
                    if let path = ioRegistryPath(for: entry),
                       let unit = DDCServiceMatcher.displayUnitToken(from: path) {
                        productAttrsByUnit[unit] = productAttrs
                    }
                }

                guard IOObjectGetClass(entry, &nameBuf) == KERN_SUCCESS else { continue }
                let className = String(cString: nameBuf)
                guard className == "DCPAVServiceProxy" else { continue }

                let location = IORegistryEntryCreateCFProperty(
                    entry,
                    "Location" as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue() as? String
                let normalizedLoc = location?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if normalizedLoc == "embedded" {
                    continue
                }

                guard let avService = IOAVServiceCreateWithService(kCFAllocatorDefault, entry)?.takeRetainedValue() else {
                    continue
                }

                let proxyPath = ioRegistryPath(for: entry)
                let unit = proxyPath.flatMap(DDCServiceMatcher.displayUnitToken(from:))
                let directAttrs = lookupParentProductAttributes(for: entry)
                pendingProxies.append((
                    service: avService,
                    path: proxyPath,
                    unit: unit,
                    fallbackAttrs: directAttrs ?? lastProductAttrs
                ))
            }

            for item in pendingProxies {
                let resolvedAttrs = item.unit.flatMap { productAttrsByUnit[$0] } ?? item.fallbackAttrs
                let identity: DDCServiceMatcher.Identity?
                if let resolvedAttrs,
                   let parsed = DDCServiceMatcher.extractIdentity(from: resolvedAttrs, location: item.path) {
                    identity = parsed
                } else if let proxyPath = item.path, !proxyPath.isEmpty {
                    identity = DDCServiceMatcher.Identity(vendor: 0, product: 0, serial: 0, location: proxyPath)
                } else {
                    identity = nil
                }
                ordered.append(item.service)
                identities.append(identity)
            }
        }

        let displays: [(id: CGDirectDisplayID, identity: DDCServiceMatcher.Identity)] = externalIDs.map { id in
            (
                id: id,
                identity: DDCServiceMatcher.Identity(
                    vendor: CGHelpers.vendorID(for: id),
                    product: CGHelpers.productID(for: id),
                    serial: CGHelpers.serialNumber(for: id),
                    location: channelLocation(for: id)
                )
            )
        }

        let matchResult = DDCServiceMatcher.match(services: identities, displays: displays)
        logPairingOutcome(displays: displays, identities: identities, orderedCount: ordered.count, matchResult: matchResult)

        let serviceMap = matchResult.byDisplayID.mapValues { ordered[$0] }
        return (serviceMap, ordered)
    }

    private func lookupParentProductAttributes(for entry: io_service_t) -> [String: Any]? {
        let searchOptions = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        if let displayAttrs = IORegistryEntrySearchCFProperty(
            entry,
            kIOServicePlane,
            "DisplayAttributes" as CFString,
            kCFAllocatorDefault,
            searchOptions
        ) as? [String: Any],
           let productAttrs = displayAttrs["ProductAttributes"] as? [String: Any] {
            return productAttrs
        }
        return IORegistryEntrySearchCFProperty(
            entry,
            kIOServicePlane,
            "ProductAttributes" as CFString,
            kCFAllocatorDefault,
            searchOptions
        ) as? [String: Any]
    }

    private func logPairingOutcome(
        displays: [(id: CGDirectDisplayID, identity: DDCServiceMatcher.Identity)],
        identities: [DDCServiceMatcher.Identity?],
        orderedCount: Int,
        matchResult: DDCServiceMatcher.MatchResult
    ) {
        var lines: [(isError: Bool, text: String)] = []
        for display in displays {
            let vp = String(format: "0x%04X:0x%04X", display.identity.vendor, display.identity.product)
            if let index = matchResult.byDisplayID[display.id] {
                let svc = identities[index]
                let byUnit: Bool = {
                    guard let sLoc = svc?.location, let dLoc = display.identity.location else { return false }
                    if let su = DDCServiceMatcher.displayUnitToken(from: sLoc),
                       let du = DDCServiceMatcher.displayUnitToken(from: dLoc) {
                        return su == du
                    }
                    return sLoc == dLoc
                }()
                let byIdentity = svc.map {
                    $0.vendor != 0 && $0.vendor == display.identity.vendor && $0.product == display.identity.product
                } ?? false
                let reason = byUnit ? "unit/path" : (byIdentity ? "identity" : "order")
                lines.append((false, "pairing display \(display.id) (\(vp)) -> channel \(index)/\(orderedCount) via \(reason)"))
            } else {
                lines.append((true, "pairing display \(display.id) (\(vp)) -> no DDC channel (\(orderedCount) proxies found)"))
            }
        }
        let summary = lines.map(\.text).joined(separator: "\n")
        let shouldLog: Bool = avServiceLock.withLock {
            guard summary != lastPairingSummary else { return false }
            lastPairingSummary = summary
            return true
        }
        if shouldLog {
            for line in lines {
                if line.isError {
                    FoveaLog.ddc.error("\(line.text, privacy: .public)")
                } else {
                    FoveaLog.ddc.notice("\(line.text, privacy: .public)")
                }
            }
        }
    }

    private func ioRegistryPath(for entry: io_service_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 1024)
        guard IORegistryEntryGetPath(entry, kIOServicePlane, &buffer) == KERN_SUCCESS else {
            return nil
        }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8)
    }

    private func findAVService(for displayID: CGDirectDisplayID) -> IOAVService? {
        if isDDCDisabled(for: displayID) { return nil }

        avServiceLock.lock()
        if let cached = avServiceCache[displayID] {
            avServiceLock.unlock()
            return cached
        }
        if let since = noChannelSince[displayID], Date().timeIntervalSince(since) < noChannelRetryInterval {
            avServiceLock.unlock()
            return nil
        }
        avServiceLock.unlock()

        avServiceBuildLock.lock()
        defer { avServiceBuildLock.unlock() }

        let topology: UInt64 = avServiceLock.withLock {
            if avServiceCache[displayID] != nil {
                return UInt64.max
            }
            return avServiceTopology
        }
        if topology == UInt64.max {
            return avServiceLock.withLock { avServiceCache[displayID] }
        }

        let (serviceMap, ordered) = buildAVServiceMapByProximity()
        guard !ordered.isEmpty else {
            avServiceLock.withLock {
                guard topology == avServiceTopology else { return }
                noChannelSince[displayID] = Date()
            }
            return nil
        }

        return avServiceLock.withLock {
            guard topology == avServiceTopology else { return nil }
            for (extID, avService) in serviceMap {
                avServiceCache[extID] = avService
            }
            let matched = avServiceCache[displayID]
            noChannelSince[displayID] = matched == nil ? Date() : nil
            return matched
        }
    }

    private func invalidateAVServiceCache(for displayID: CGDirectDisplayID) {
        avServiceLock.withLock {
            avServiceTopology &+= 1
            avServiceCache.removeValue(forKey: displayID)
            noChannelSince.removeValue(forKey: displayID)
        }
    }

    // Send twice with 10ms delay: many monitors drop the first Apple Silicon I2C frame after idle.
    private func arm64Send(_ service: IOAVService, buffer: inout [UInt8]) -> IOReturn {
        var result = kIOReturnSuccess
        for _ in 0..<2 {
            Thread.sleep(forTimeInterval: 0.01)
            result = IOAVServiceWriteI2C(
                service,
                DDCPacket.i2cAddress7Bit,
                UInt32(DDCPacket.hostSourceAddress),
                &buffer,
                UInt32(buffer.count)
            )
            if result != kIOReturnSuccess {
                break
            }
        }
        return result
    }

    private func arm64Write(displayID: CGDirectDisplayID, command: UInt8, value: UInt16) -> Bool {
        guard let avService = findAVService(for: displayID) else {
            FoveaLog.ddc.debug("write \(Self.hex(command), privacy: .public) display \(displayID, privacy: .public): no channel")
            return false
        }
        var payload = DDCPacket.setVCPPayload(command: command, value: value)
        let status = arm64Send(avService, buffer: &payload)
        if status != kIOReturnSuccess {
            FoveaLog.ddc.debug(
                "write \(Self.hex(command), privacy: .public)=\(value, privacy: .public) display \(displayID, privacy: .public): I2C error \(String(format: "0x%08X", status), privacy: .public)"
            )
        }
        return status == kIOReturnSuccess
    }

    private func arm64Read(displayID: CGDirectDisplayID, command: UInt8) -> VCPValue? {
        guard let avService = findAVService(for: displayID) else {
            FoveaLog.ddc.debug("read \(Self.hex(command), privacy: .public) display \(displayID, privacy: .public): no channel")
            return nil
        }

        var requestPayload = DDCPacket.getVCPPayload(command: command)
        let writeStatus = arm64Send(avService, buffer: &requestPayload)
        guard writeStatus == kIOReturnSuccess else {
            FoveaLog.ddc.notice(
                "read \(Self.hex(command), privacy: .public) display \(displayID, privacy: .public): request write error \(String(format: "0x%08X", writeStatus), privacy: .public)"
            )
            return nil
        }

        Thread.sleep(forTimeInterval: 0.05)

        var reply = [UInt8](repeating: 0, count: 11)
        let readStatus = IOAVServiceReadI2C(
            avService,
            DDCPacket.i2cAddress7Bit,
            UInt32(DDCPacket.hostSourceAddress),
            &reply,
            UInt32(reply.count)
        )
        guard readStatus == kIOReturnSuccess else {
            FoveaLog.ddc.notice(
                "read \(Self.hex(command), privacy: .public) display \(displayID, privacy: .public): reply read error \(String(format: "0x%08X", readStatus), privacy: .public)"
            )
            return nil
        }

        guard let parsed = DDCPacket.parseGetVCPReply(reply, expectedCommand: command) else {
            let head = reply.prefix(6).map { String(format: "%02X", $0) }.joined(separator: " ")
            FoveaLog.ddc.notice(
                "read \(Self.hex(command), privacy: .public) display \(displayID, privacy: .public): invalid reply [\(head, privacy: .public)]"
            )
            return nil
        }

        FoveaLog.ddc.debug(
            "read \(Self.hex(command), privacy: .public) display \(displayID, privacy: .public): ok \(parsed.current, privacy: .public)/\(parsed.max, privacy: .public)"
        )
        return parsed
    }

    private func arm64ReadCapabilitiesChunk(displayID: CGDirectDisplayID, offset: Int) -> CapabilitiesChunk {
        guard let avService = findAVService(for: displayID) else { return .noChannel }
        var request = DDCPacket.capabilitiesRequestPayload(offset: offset)
        // Single write only: doubled capabilities chunk requests stall some monitors.
        let writeRet = IOAVServiceWriteI2C(
            avService,
            DDCPacket.i2cAddress7Bit,
            UInt32(DDCPacket.hostSourceAddress),
            &request,
            UInt32(request.count)
        )
        guard writeRet == kIOReturnSuccess else { return .bad }

        Thread.sleep(forTimeInterval: 0.05)

        var reply = [UInt8](repeating: 0, count: DDCPacket.capabilitiesReplyLength)
        let readRet = IOAVServiceReadI2C(
            avService,
            DDCPacket.i2cAddress7Bit,
            UInt32(DDCPacket.hostSourceAddress),
            &reply,
            UInt32(reply.count)
        )
        guard readRet == kIOReturnSuccess,
              let data = DDCPacket.parseCapabilitiesReply(reply, expectedOffset: offset) else {
            return .bad
        }
        return .data(data)
    }
    #endif

    #if arch(x86_64)
    // Caller owns the returned retained `io_service_t` and must call `IOObjectRelease`.
    private func framebufferService(for displayID: CGDirectDisplayID) -> io_service_t? {
        if isDDCDisabled(for: displayID) { return nil }

        let servicePort = FoveaCGDisplayIOServicePort(displayID)
        if servicePort != MACH_PORT_NULL && servicePort != 0 {
            if IOObjectConformsTo(servicePort, "IOFramebuffer") != 0 {
                IOObjectRetain(servicePort)
                return servicePort
            }
            if IOObjectConformsTo(servicePort, "IODisplayConnect") != 0 {
                var parent: io_service_t = 0
                if IORegistryEntryGetParentEntry(servicePort, kIOServicePlane, &parent) == KERN_SUCCESS,
                   parent != 0 {
                    if IOObjectConformsTo(parent, "IOFramebuffer") != 0 {
                        return parent
                    }
                    IOObjectRelease(parent)
                }
            }
        }

        let targetVendor = CGHelpers.vendorID(for: displayID)
        let targetProduct = CGHelpers.productID(for: displayID)
        let targetSerial = CGHelpers.serialNumber(for: displayID)
        let targetLocation = CGHelpers.ioDisplayLocation(for: displayID)

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IODisplayConnect"),
            &iterator
        ) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var serialMatch: io_service_t?
        var vendorProductMatch: io_service_t?

        func releaseUnusedMatches() {
            if let m = serialMatch { IOObjectRelease(m); serialMatch = nil }
            if let m = vendorProductMatch { IOObjectRelease(m); vendorProductMatch = nil }
        }

        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            guard let info = IODisplayCreateInfoDictionary(
                service,
                IOOptionBits(kIODisplayOnlyPreferredName)
            )?.takeRetainedValue() as? NSDictionary else {
                continue
            }

            let svcVendor: UInt32
            if let v = info["DisplayVendorID"] as? UInt32 {
                svcVendor = v
            } else if let v = info["DisplayVendorID"] as? Int {
                svcVendor = UInt32(bitPattern: Int32(truncatingIfNeeded: v))
            } else {
                continue
            }

            let svcProduct: UInt32
            if let p = info["DisplayProductID"] as? UInt32 {
                svcProduct = p
            } else if let p = info["DisplayProductID"] as? Int {
                svcProduct = UInt32(bitPattern: Int32(truncatingIfNeeded: p))
            } else {
                continue
            }

            guard svcVendor == targetVendor && svcProduct == targetProduct else { continue }

            var parent: io_service_t = 0
            guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS,
                  parent != 0 else {
                continue
            }
            guard IOObjectConformsTo(parent, "IOFramebuffer") != 0 else {
                IOObjectRelease(parent)
                continue
            }

            if let targetLocation,
               let svcLocation = info[kIODisplayLocationKey] as? String,
               svcLocation == targetLocation {
                releaseUnusedMatches()
                return parent
            }

            let svcSerial: UInt32? = {
                if let s = info["DisplaySerialNumber"] as? UInt32 { return s }
                if let s = info["DisplaySerialNumber"] as? Int {
                    return UInt32(bitPattern: Int32(truncatingIfNeeded: s))
                }
                return nil
            }()
            if targetSerial != 0, svcSerial == targetSerial, serialMatch == nil {
                serialMatch = parent
                continue
            }

            if vendorProductMatch == nil {
                vendorProductMatch = parent
            } else {
                IOObjectRelease(parent)
            }
        }

        if let match = serialMatch {
            if let fallback = vendorProductMatch { IOObjectRelease(fallback) }
            return match
        }
        return vendorProductMatch
    }

    private func intelWriteSynchronous(displayID: CGDirectDisplayID, command: UInt8, value: UInt16) -> Bool {
        guard let framebuffer = framebufferService(for: displayID) else { return false }
        defer { IOObjectRelease(framebuffer) }

        var frame = DDCPacket.setVCPFrame(command: command, value: value)
        let frameCount = frame.count

        for busIndex: UInt32 in 0..<8 {
            var iface: io_service_t = 0
            guard IOFBCopyI2CInterfaceForBus(framebuffer, busIndex, &iface) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iface) }

            var connect: IOI2CConnectRef?
            guard IOI2CInterfaceOpen(iface, IOOptionBits(0), &connect) == KERN_SUCCESS,
                  let connect else {
                continue
            }
            defer { IOI2CInterfaceClose(connect, IOOptionBits(0)) }

            let sent = frame.withUnsafeMutableBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return false }
                var req = IOI2CRequest()
                req.commFlags = 0
                req.sendAddress = UInt32(DDCPacket.writeAddress8Bit)
                req.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
                req.sendSubAddress = 0
                req.sendBuffer = UInt(bitPattern: base)
                req.sendBytes = UInt32(frameCount)
                req.replyTransactionType = IOOptionBits(kIOI2CNoTransactionType)
                req.replyBytes = 0
                req.minReplyDelay = 10_000_000
                let kr = IOI2CSendRequest(connect, IOOptionBits(0), &req)
                return kr == KERN_SUCCESS && req.result == KERN_SUCCESS
            }
            if sent {
                return true
            }
        }
        return false
    }

    private func intelReadSynchronous(displayID: CGDirectDisplayID, command: UInt8) -> VCPValue? {
        guard let framebuffer = framebufferService(for: displayID) else { return nil }
        defer { IOObjectRelease(framebuffer) }

        var sendFrame = DDCPacket.getVCPFrame(command: command)
        let sendCount = sendFrame.count

        for busIndex: UInt32 in 0..<8 {
            var iface: io_service_t = 0
            guard IOFBCopyI2CInterfaceForBus(framebuffer, busIndex, &iface) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iface) }

            var connect: IOI2CConnectRef?
            guard IOI2CInterfaceOpen(iface, IOOptionBits(0), &connect) == KERN_SUCCESS,
                  let connect else {
                continue
            }
            defer { IOI2CInterfaceClose(connect, IOOptionBits(0)) }

            var replyBuf = [UInt8](repeating: 0, count: 12)
            let replyCount = replyBuf.count
            var parsed: VCPValue?

            sendFrame.withUnsafeMutableBytes { sendRaw in
                replyBuf.withUnsafeMutableBytes { replyRaw in
                    guard let sendPtr = sendRaw.baseAddress,
                          let replyPtr = replyRaw.baseAddress else { return }

                    var req = IOI2CRequest()
                    req.commFlags = 0
                    req.sendAddress = UInt32(DDCPacket.writeAddress8Bit)
                    req.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
                    req.sendSubAddress = 0
                    req.sendBuffer = UInt(bitPattern: sendPtr)
                    req.sendBytes = UInt32(sendCount)
                    req.replyAddress = UInt32(DDCPacket.readAddress8Bit)
                    req.replyTransactionType = IOOptionBits(kIOI2CDDCciReplyTransactionType)
                    req.replySubAddress = 0
                    req.replyBuffer = UInt(bitPattern: replyPtr)
                    req.replyBytes = UInt32(replyCount)
                    req.minReplyDelay = 50_000_000

                    guard IOI2CSendRequest(connect, IOOptionBits(0), &req) == KERN_SUCCESS,
                          req.result == KERN_SUCCESS else { return }

                    let bytes = Array(replyRaw.bindMemory(to: UInt8.self))
                    parsed = DDCPacket.parseGetVCPReply(bytes, expectedCommand: command)
                }
            }
            if let parsed {
                return parsed
            }
        }
        return nil
    }
    #endif

    private static func millisSince(_ start: DispatchTime) -> Double {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= start.uptimeNanoseconds else { return 0 }
        return Double(now - start.uptimeNanoseconds) / 1_000_000.0
    }

    private static func hex(_ code: UInt8) -> String {
        String(format: "0x%02X", code)
    }
}
