import Foundation
import CoreGraphics
import CoreAudio
import AudioToolbox
import IOKit
import os.log

public enum VolumeMath {
    public static let standardStops: [Int] = BrightnessMath.standardStops
    public static let fineStepPercent: Int = 2
    public static let defaultRestoreVolume: Int = 25

    /// Uses the low byte per MCCS / ddcutil conventions (fixing firmware high-byte pollution like `0xFF32 -> 50`), falling back to `100` if 0.
    public static func normalizedMax(from rawMax: UInt16) -> UInt16 {
        let lowByte = rawMax & 0xFF
        return lowByte >= 1 ? lowByte : 100
    }

    public static func ddcRawValue(forPercent percent: Int, maxValue: UInt16) -> UInt16 {
        let clamped = min(100, max(0, percent))
        let effectiveMax = normalizedMax(from: maxValue)
        return UInt16((Double(clamped) / 100.0 * Double(effectiveMax)).rounded())
    }

    public static func percent(fromDDCRaw current: UInt16, maxValue: UInt16) -> Int {
        let effectiveMax = normalizedMax(from: maxValue)
        let ratio = min(1.0, max(0.0, Double(current) / Double(effectiveMax)))
        return Int((ratio * 100.0).rounded())
    }

    public static func nextStep(from current: Int, up: Bool, fine: Bool) -> Int {
        let clamped = min(100, max(0, current))
        if fine {
            return min(100, max(0, clamped + (up ? fineStepPercent : -fineStepPercent)))
        }
        if up {
            return standardStops.first(where: { $0 > clamped }) ?? 100
        } else {
            return standardStops.last(where: { $0 < clamped }) ?? 0
        }
    }

    public struct MuteTransition: Equatable, Sendable {
        public let volume: Int
        public let isMuted: Bool
        public let preMuteVolume: Int?

        public init(volume: Int, isMuted: Bool, preMuteVolume: Int?) {
            self.volume = volume
            self.isMuted = isMuted
            self.preMuteVolume = preMuteVolume
        }
    }

    public enum HardwareMuteCommand: Equatable, Sendable {
        case writeMuteVCP(UInt16, isMuted: Bool)
        case writeVolumePercent(Int, isMuted: Bool, preMuteVolume: Int?)
    }

    /// Interprets an MCCS VCP `0x8D` reply value (`1` = muted, `2` = unmuted).
    public static func parseMuteVCPReply(_ rawCurrent: UInt16) -> Bool? {
        switch rawCurrent & 0xFF {
        case DDCService.muteVCPValueMuted:
            return true
        case DDCService.muteVCPValueUnmuted:
            return false
        default:
            return nil
        }
    }

    public static func resolveMuteToggle(
        supportsMuteVCP: Bool,
        currentVolume: Int,
        isMuted: Bool,
        savedPreMuteVolume: Int?,
        defaultRestore: Int = defaultRestoreVolume
    ) -> HardwareMuteCommand {
        if supportsMuteVCP {
            let targetMuted = !isMuted
            let value = targetMuted ? DDCService.muteVCPValueMuted : DDCService.muteVCPValueUnmuted
            return .writeMuteVCP(value, isMuted: targetMuted)
        }
        let fallback = toggleMuteState(
            currentVolume: currentVolume,
            isMuted: isMuted,
            savedPreMuteVolume: savedPreMuteVolume,
            defaultRestore: defaultRestore
        )
        return .writeVolumePercent(
            fallback.volume,
            isMuted: fallback.isMuted,
            preMuteVolume: fallback.preMuteVolume
        )
    }

    public static func toggleMuteState(
        currentVolume: Int,
        isMuted: Bool,
        savedPreMuteVolume: Int?,
        defaultRestore: Int = defaultRestoreVolume
    ) -> MuteTransition {
        let clampedCurrent = min(100, max(0, currentVolume))
        if isMuted || clampedCurrent == 0 {
            let candidate = savedPreMuteVolume ?? defaultRestore
            let restored = min(100, max(1, candidate > 0 ? candidate : defaultRestore))
            return MuteTransition(volume: restored, isMuted: false, preMuteVolume: restored)
        } else {
            return MuteTransition(volume: 0, isMuted: true, preMuteVolume: clampedCurrent)
        }
    }

    public struct AudioOutputDescriptor: Equatable, Sendable {
        public let deviceID: AudioDeviceID
        public let uid: String?
        public let name: String?
        public let transportType: UInt32?
        public let isDisplayAudio: Bool
        public let hasSystemVolume: Bool
        public let matchedDisplayUUID: String?

        public init(
            deviceID: AudioDeviceID = 0,
            uid: String? = nil,
            name: String? = nil,
            transportType: UInt32? = nil,
            isDisplayAudio: Bool,
            hasSystemVolume: Bool,
            matchedDisplayUUID: String? = nil
        ) {
            self.deviceID = deviceID
            self.uid = uid
            self.name = name
            self.transportType = transportType
            self.isDisplayAudio = isDisplayAudio
            self.hasSystemVolume = hasSystemVolume
            self.matchedDisplayUUID = matchedDisplayUUID
        }
    }

    public struct VolumeRouteCandidate: Equatable, Sendable {
        public let displayUUID: String
        public let name: String

        public init(displayUUID: String, name: String) {
            self.displayUUID = displayUUID
            self.name = name
        }
    }

    /// Strips duplicate macOS display numbering suffixes such as ` (1)` or ` (2)`.
    public static func normalizedBaseModelName(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"\s*\(\d+\)\s*$"#) else {
            return trimmed
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return regex.stringByReplacingMatches(in: trimmed, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func resolveTargetDisplayUUIDs(
        output: AudioOutputDescriptor,
        candidates: [VolumeRouteCandidate]
    ) -> [String] {
        guard !candidates.isEmpty else { return [] }
        guard !output.hasSystemVolume, output.isDisplayAudio else { return [] }

        if let matchedUUID = output.matchedDisplayUUID,
           candidates.contains(where: { $0.displayUUID == matchedUUID }) {
            return [matchedUUID]
        }

        if let rawName = output.name?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            let lowerOutput = normalizedBaseModelName(rawName).lowercased()
            let exactMatches = candidates.filter { normalizedBaseModelName($0.name).lowercased() == lowerOutput }
            if !exactMatches.isEmpty {
                return exactMatches.map(\.displayUUID)
            }
            let partialMatches = candidates.filter {
                let candidateName = normalizedBaseModelName($0.name).lowercased()
                return !candidateName.isEmpty
                    && (lowerOutput.contains(candidateName) || candidateName.contains(lowerOutput))
            }
            if !partialMatches.isEmpty {
                return partialMatches.map(\.displayUUID)
            }
        }

        if candidates.count == 1 {
            return [candidates[0].displayUUID]
        }
        return []
    }

    public static func resolveTargetDisplayUUID(
        output: AudioOutputDescriptor,
        candidates: [VolumeRouteCandidate]
    ) -> String? {
        resolveTargetDisplayUUIDs(output: output, candidates: candidates).first
    }

    public static func displayController(inRegistryPath path: String) -> String? {
        for segment in path.split(separator: "/") {
            let base = segment.split(separator: "@").first.map(String.init) ?? String(segment)
            let token = base.split(separator: ":").first.map(String.init) ?? base
            if token.hasPrefix("dispext") || token.hasPrefix("disp") {
                if token.dropFirst(token.hasPrefix("dispext") ? 7 : 4).allSatisfy(\.isNumber),
                   token.count > (token.hasPrefix("dispext") ? 7 : 4) {
                    return token
                }
            }
        }
        return nil
    }
}

@MainActor
public final class VolumeService {
    public static let shared = VolumeService()

    private var ddcMaxByDisplay: [CGDirectDisplayID: UInt16] = [:]
    private var muteVCPSupportedByDisplay: [CGDirectDisplayID: Bool] = [:]
    private var pendingPercent: [CGDirectDisplayID: Int] = [:]
    private var pumpActive: Set<CGDirectDisplayID> = []
    private var unansweredProbes: Set<CGDirectDisplayID> = []
    private var audioOutputTieCache: [String: String?] = [:]

    private init() {}

    public func supportsHardwareMuteVCP(for displayID: CGDirectDisplayID) -> Bool {
        muteVCPSupportedByDisplay[displayID] == true
    }

    public func refreshVolume(for display: DisplayInfo) {
        let settings = AppSettings.shared
        let uuid = display.displayUUID

        if display.isBuiltin {
            if let sys = getSystemVolume() {
                display.performBatchUpdate { d in
                    d.volumeSupported = true
                    d.volume = sys.volume
                    d.isMuted = sys.isMuted
                }
            } else {
                display.volumeSupported = false
            }
            return
        }

        guard !display.isVirtual else {
            display.volumeSupported = false
            return
        }

        let isDisabled = settings.isVolumeDisabled(for: uuid) || display.ddcDisabledByUser
        let isForced = settings.isVolumeForced(for: uuid)
        let isCapable = settings.isVolumeCapable(for: uuid)

        display.performBatchUpdate { d in
            d.volumeDisabled = settings.isVolumeDisabled(for: uuid)
            d.volumeForced = isForced
            if isDisabled {
                d.volumeSupported = false
            } else if isCapable || isForced {
                d.volumeSupported = true
            }
        }

        guard !isDisabled else { return }

        let displayID = display.displayID
        if ddcMaxByDisplay[displayID] == nil, let savedMax = settings.volumeMaxValue(for: uuid) {
            ddcMaxByDisplay[displayID] = VolumeMath.normalizedMax(from: savedMax)
        }

        DDCService.shared.readAsync(displayID: displayID, command: DDCService.volumeVCP) { [weak self] reply in
            Task { @MainActor [weak self] in
                guard let self,
                      !display.isVirtual,
                      !display.ddcDisabledByUser,
                      !display.volumeDisabled else {
                    return
                }
                guard let reply else {
                    if isCapable {
                        self.unansweredProbes.insert(displayID)
                    }
                    if !display.volumeSupported {
                        FoveaLog.volume.notice(
                            "\(display.name, privacy: .public): VCP 0x62 probe got no reply; enable forced write-only in Settings if monitor supports write-only volume"
                        )
                    }
                    return
                }

                let normalizedMax = VolumeMath.normalizedMax(from: reply.max)
                let percent = VolumeMath.percent(fromDDCRaw: reply.current, maxValue: normalizedMax)
                self.ddcMaxByDisplay[displayID] = normalizedMax
                self.unansweredProbes.remove(displayID)
                AppSettings.shared.setVolumeMaxValue(normalizedMax, for: uuid)
                AppSettings.shared.setVolumeCapable(true, for: uuid)
                AppSettings.shared.setSavedLastVolume(percent, for: uuid)

                display.performBatchUpdate { d in
                    d.ddcSupported = true
                    d.volumeSupported = true
                    if self.pendingPercent[displayID] == nil && !self.pumpActive.contains(displayID) {
                        d.volume = percent
                        if self.muteVCPSupportedByDisplay[displayID] != true {
                            d.isMuted = (percent == 0)
                        }
                    }
                }
                self.probeHardwareMuteVCP(for: display)
            }
        }
    }

    private func probeHardwareMuteVCP(for display: DisplayInfo) {
        let displayID = display.displayID
        DDCService.shared.readAsync(displayID: displayID, command: DDCService.muteVCP) { [weak self] reply in
            Task { @MainActor [weak self] in
                guard let self,
                      !display.isVirtual,
                      !display.ddcDisabledByUser,
                      !display.volumeDisabled,
                      let reply,
                      let muted = VolumeMath.parseMuteVCPReply(reply.current) else {
                    return
                }
                self.muteVCPSupportedByDisplay[displayID] = true
                if self.pendingPercent[displayID] == nil && !self.pumpActive.contains(displayID) {
                    display.isMuted = muted
                }
            }
        }
    }

    public func setVolume(_ percent: Int, for display: DisplayInfo) {
        let clamped = min(100, max(0, percent))

        if display.isBuiltin {
            display.performBatchUpdate { d in
                d.volume = clamped
                d.isMuted = (clamped == 0)
            }
            setSystemVolume(clamped)
            return
        }

        guard !display.isVirtual, !display.ddcDisabledByUser, !display.volumeDisabled else { return }

        let wasMuted = display.isMuted
        let usesMuteVCP = muteVCPSupportedByDisplay[display.displayID] == true

        display.performBatchUpdate { d in
            d.volume = clamped
            d.isMuted = (clamped == 0)
        }
        AppSettings.shared.setSavedLastVolume(clamped, for: display.displayUUID)
        if clamped > 0 {
            AppSettings.shared.setPreMuteVolume(clamped, for: display.displayUUID)
            if wasMuted && usesMuteVCP {
                DDCService.shared.writeAsync(
                    displayID: display.displayID,
                    command: DDCService.muteVCP,
                    value: DDCService.muteVCPValueUnmuted
                )
            }
        }
        pendingPercent[display.displayID] = clamped
        pumpDDCVolume(for: display.displayID)
    }

    public func toggleMute(for display: DisplayInfo) {
        if display.isBuiltin {
            if let updated = toggleSystemMute() {
                display.performBatchUpdate { d in
                    d.volume = updated.volume
                    d.isMuted = updated.isMuted
                }
            }
            return
        }

        guard !display.isVirtual, !display.ddcDisabledByUser, !display.volumeDisabled else { return }

        let displayID = display.displayID
        let uuid = display.displayUUID
        let supportsMuteVCP = muteVCPSupportedByDisplay[displayID] == true
        let command = VolumeMath.resolveMuteToggle(
            supportsMuteVCP: supportsMuteVCP,
            currentVolume: display.volume,
            isMuted: display.isMuted,
            savedPreMuteVolume: AppSettings.shared.preMuteVolume(for: uuid)
        )

        switch command {
        case .writeMuteVCP(let rawValue, let targetMuted):
            display.isMuted = targetMuted
            DDCService.shared.writeAsync(
                displayID: displayID,
                command: DDCService.muteVCP,
                value: rawValue
            ) { [weak self] ok in
                guard !ok else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.muteVCPSupportedByDisplay[displayID] = false
                    self.applyVolumeFallbackMute(targetMuted: targetMuted, for: display)
                }
            }

        case .writeVolumePercent(let volume, let isMuted, let saved):
            if let saved {
                AppSettings.shared.setPreMuteVolume(saved, for: uuid)
            }
            display.performBatchUpdate { d in
                d.volume = volume
                d.isMuted = isMuted
            }
            pendingPercent[displayID] = volume
            pumpDDCVolume(for: displayID)
        }
    }

    private func applyVolumeFallbackMute(targetMuted: Bool, for display: DisplayInfo) {
        guard !display.isVirtual, !display.ddcDisabledByUser, !display.volumeDisabled else { return }
        let uuid = display.displayUUID
        let targetVolume: Int
        if targetMuted {
            let current = min(100, max(0, display.volume))
            if current > 0 {
                AppSettings.shared.setPreMuteVolume(current, for: uuid)
            }
            targetVolume = 0
        } else {
            let saved = AppSettings.shared.preMuteVolume(for: uuid)
            let restored = (saved ?? 0) > 0 ? saved! : 25
            targetVolume = min(100, max(1, restored))
        }
        display.performBatchUpdate { d in
            d.volume = targetVolume
            d.isMuted = targetMuted
        }
        pendingPercent[display.displayID] = targetVolume
        pumpDDCVolume(for: display.displayID)
    }

    @discardableResult
    public func stepVolume(for display: DisplayInfo, up: Bool, fine: Bool = false) -> OSDEvent {
        let usesMuteVCP = muteVCPSupportedByDisplay[display.displayID] == true
        let base = (display.isMuted && !(usesMuteVCP && display.volume > 0)) ? 0 : display.volume
        let next = VolumeMath.nextStep(from: base, up: up, fine: fine)
        setVolume(next, for: display)
        return OSDEvent(
            kind: next == 0 ? .mute : .volume,
            displayID: display.displayID,
            displayName: display.name,
            value: Double(next) / 100.0,
            isMuted: next == 0
        )
    }

    @discardableResult
    public func toggleMuteWithOSD(for display: DisplayInfo) -> OSDEvent {
        toggleMute(for: display)
        return OSDEvent(
            kind: display.isMuted ? .mute : .volume,
            displayID: display.displayID,
            displayName: display.name,
            value: display.isMuted ? 0.0 : Double(display.volume) / 100.0,
            isMuted: display.isMuted
        )
    }

    /// Forces write-only VCP `0x62` volume for monitors that never answer reads.
    public func setVolumeForced(_ forced: Bool, for display: DisplayInfo) {
        let uuid = display.displayUUID
        let settings = AppSettings.shared
        settings.setVolumeForced(forced, for: uuid)
        if forced {
            settings.setVolumeDisabled(false, for: uuid)
        }
        let supported = !display.ddcDisabledByUser
            && !settings.isVolumeDisabled(for: uuid)
            && (forced || settings.isVolumeCapable(for: uuid))
        display.performBatchUpdate { d in
            d.volumeForced = forced
            if forced { d.volumeDisabled = false }
            d.volumeSupported = supported
        }
        if forced {
            refreshVolume(for: display)
        }
    }

    public func setVolumeDisabled(_ disabled: Bool, for display: DisplayInfo) {
        let uuid = display.displayUUID
        let settings = AppSettings.shared
        settings.setVolumeDisabled(disabled, for: uuid)
        if disabled {
            settings.setVolumeForced(false, for: uuid)
            pendingPercent.removeValue(forKey: display.displayID)
            display.performBatchUpdate { d in
                d.volumeDisabled = true
                d.volumeForced = false
                d.volumeSupported = false
            }
        } else {
            display.volumeDisabled = false
            refreshVolume(for: display)
        }
    }

    public func activeDDCVolumeDisplays(in displays: [DisplayInfo]) -> [DisplayInfo] {
        let candidates = displays.filter {
            !$0.isBuiltin && !$0.isVirtual && !$0.ddcDisabledByUser && !$0.volumeDisabled && $0.volumeSupported
        }
        guard !candidates.isEmpty else { return [] }
        guard let output = defaultOutputDevice(matchingCandidates: candidates) else { return [] }

        let routeCandidates = candidates.map {
            VolumeMath.VolumeRouteCandidate(displayUUID: $0.displayUUID, name: $0.name)
        }
        let targetUUIDs = VolumeMath.resolveTargetDisplayUUIDs(output: output, candidates: routeCandidates)
        let byUUID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.displayUUID, $0) })
        return targetUUIDs.compactMap { byUUID[$0] }
    }

    public func activeDDCVolumeDisplay(in displays: [DisplayInfo]) -> DisplayInfo? {
        activeDDCVolumeDisplays(in: displays).first
    }

    public func defaultOutputDevice(matchingCandidates candidates: [DisplayInfo] = []) -> VolumeMath.AudioOutputDescriptor? {
        guard let deviceID = defaultOutputDeviceID() else { return nil }
        let uid = audioStringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID)
        let name = audioStringProperty(deviceID, selector: kAudioObjectPropertyName)
        let transport = audioTransportType(deviceID)
        let isDisplayAudio = transport == kAudioDeviceTransportTypeHDMI
            || transport == kAudioDeviceTransportTypeDisplayPort
        let hasSysVol = deviceHasSystemVolume(deviceID)
        let matchedUUID: String?
        if isDisplayAudio, let uid, !candidates.isEmpty {
            matchedUUID = cachedDisplayUUID(owningAudioDeviceUID: uid, among: candidates)
        } else {
            matchedUUID = nil
        }

        return VolumeMath.AudioOutputDescriptor(
            deviceID: deviceID,
            uid: uid,
            name: name,
            transportType: transport,
            isDisplayAudio: isDisplayAudio,
            hasSystemVolume: hasSysVol,
            matchedDisplayUUID: matchedUUID
        )
    }

    public func defaultOutputHasSystemVolume() -> Bool {
        guard let deviceID = defaultOutputDeviceID() else { return false }
        return deviceHasSystemVolume(deviceID)
    }

    public func getSystemVolume() -> (volume: Int, isMuted: Bool)? {
        guard let deviceID = defaultOutputDeviceID(), deviceHasSystemVolume(deviceID) else {
            return nil
        }
        var volumeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var scalar: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &volumeAddress, 0, nil, &size, &scalar) == noErr else {
            return nil
        }

        var muted = false
        var muteAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddress) {
            var muteVal: UInt32 = 0
            var muteSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &muteAddress, 0, nil, &muteSize, &muteVal) == noErr {
                muted = (muteVal != 0)
            }
        }

        let percent = min(100, max(0, Int((Double(scalar) * 100.0).rounded())))
        return (volume: percent, isMuted: muted || percent == 0)
    }

    public func setSystemVolume(_ percent: Int) {
        guard let deviceID = defaultOutputDeviceID(), deviceHasSystemVolume(deviceID) else { return }
        let clamped = min(100, max(0, percent))
        var scalar = Float32(clamped) / 100.0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let size = UInt32(MemoryLayout<Float32>.size)
        _ = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &scalar)
        if clamped > 0 {
            setSystemMuted(false)
        }
    }

    public func setSystemMuted(_ muted: Bool) {
        guard let deviceID = defaultOutputDeviceID() else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr,
              settable.boolValue else { return }
        var muteVal: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &muteVal)
    }

    @discardableResult
    public func toggleSystemMute() -> (volume: Int, isMuted: Bool)? {
        guard let current = getSystemVolume() else { return nil }
        let targetMute = !current.isMuted
        setSystemMuted(targetMute)
        return (volume: targetMute ? 0 : current.volume, isMuted: targetMute)
    }

    public func invalidate(for displayID: CGDirectDisplayID) {
        ddcMaxByDisplay.removeValue(forKey: displayID)
        muteVCPSupportedByDisplay.removeValue(forKey: displayID)
        pendingPercent.removeValue(forKey: displayID)
        unansweredProbes.remove(displayID)
    }

    public func forgetAudioOutputTies() {
        audioOutputTieCache.removeAll()
    }

    private func pumpDDCVolume(for displayID: CGDirectDisplayID) {
        guard !pumpActive.contains(displayID),
              let percent = pendingPercent.removeValue(forKey: displayID) else {
            return
        }
        pumpActive.insert(displayID)
        let maxValue = ddcMaxByDisplay[displayID] ?? 100
        let raw = VolumeMath.ddcRawValue(forPercent: percent, maxValue: maxValue)

        DDCService.shared.writeAsync(displayID: displayID, command: DDCService.volumeVCP, value: raw) { [weak self] _ in
            Task { @MainActor [weak self] in
                // MCCS requires >= 50ms between DDC writes.
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard let self else { return }
                self.pumpActive.remove(displayID)
                self.pumpDDCVolume(for: displayID)
            }
        }
    }

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    private func deviceHasSystemVolume(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable.boolValue
    }

    private func audioTransportType(_ deviceID: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return nil
        }
        return transport
    }

    private func audioStringProperty(
        _ deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfValue: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfValue) == noErr,
              let retained = cfValue?.takeRetainedValue() else {
            return nil
        }
        return retained as String
    }

    private func cachedDisplayUUID(
        owningAudioDeviceUID uid: String,
        among candidates: [DisplayInfo]
    ) -> String? {
        let key = ([uid] + candidates.map(\.displayUUID)).joined(separator: "|")
        if let cached = audioOutputTieCache[key] {
            return cached
        }
        let resolved = lookupDisplayUUID(owningAudioDeviceUID: uid, among: candidates)
        audioOutputTieCache.updateValue(resolved, forKey: key)
        return resolved
    }

    private func lookupDisplayUUID(
        owningAudioDeviceUID uid: String,
        among candidates: [DisplayInfo]
    ) -> String? {
        #if arch(arm64)
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("DCPAVAudioDriver"),
            &iterator
        ) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var controller: String?
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }
            let deviceUID = IORegistryEntryCreateCFProperty(
                entry,
                "device UID" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String

            if deviceUID == uid, controller == nil {
                var pathBuf = [CChar](repeating: 0, count: 512)
                if IORegistryEntryGetPath(entry, kIOServicePlane, &pathBuf) == KERN_SUCCESS {
                    let bytes = pathBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                    controller = String(bytes: bytes, encoding: .utf8)
                        .flatMap(VolumeMath.displayController(inRegistryPath:))
                }
            }
        }

        guard let controller else { return nil }
        return candidates.first { display in
            DDCService.shared.channelLocation(for: display.displayID)
                .flatMap(VolumeMath.displayController(inRegistryPath:)) == controller
        }?.displayUUID
        #else
        return nil
        #endif
    }
}
