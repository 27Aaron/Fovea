import Foundation
import CoreGraphics
import Darwin
import os.log

/// Local Unix-domain socket IPC server (`0600` + `getpeereid` UID check) and in-process command dispatcher.
public final class FoveaControlServer: @unchecked Sendable {
    public static let shared = FoveaControlServer()

    public let socketPath: String
    private static let maxRequestBytes = 64 * 1024

    private let ioQueue = DispatchQueue(label: "com.fovea.app.control-server", qos: .userInitiated)
    private let stateLock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var running = false

    public var customHandler: (@Sendable (FoveaControlRequest) async -> FoveaControlResponse)?

    public init(socketPath: String = FoveaControlSocketPath.defaultPath) {
        self.socketPath = socketPath
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    @discardableResult
    public func start() -> Bool {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return true
        }
        stateLock.unlock()

        guard socketPath.utf8.count <= FoveaControlSocketPath.maxSunPathBytes else {
            FoveaLog.display.error("Control socket path exceeds sun_path limit: \(self.socketPath, privacy: .public)")
            return false
        }

        let dirURL = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: dirURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dirURL.path)
        } catch {
            FoveaLog.display.error("Failed to create control socket directory: \(error.localizedDescription, privacy: .public)")
            return false
        }

        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            FoveaLog.display.error("socket(AF_UNIX) failed with errno \(errno, privacy: .public)")
            return false
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, byte) in pathBytes.enumerated() where i < rawBuf.count - 1 {
                rawBuf[i] = byte
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            close(fd)
            FoveaLog.display.error("bind(\(self.socketPath, privacy: .public)) failed: errno \(err, privacy: .public)")
            return false
        }

        chmod(socketPath, 0o600)

        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            unlink(socketPath)
            FoveaLog.display.error("listen() failed: errno \(err, privacy: .public)")
            return false
        }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler {
            close(fd)
        }

        stateLock.lock()
        listenFD = fd
        acceptSource = source
        running = true
        stateLock.unlock()

        source.resume()
        FoveaLog.display.notice("Control IPC server listening at \(self.socketPath, privacy: .public)")
        return true
    }

    public func stop() {
        stateLock.lock()
        let source = acceptSource
        acceptSource = nil
        listenFD = -1
        let wasRunning = running
        running = false
        stateLock.unlock()

        source?.cancel()
        if wasRunning {
            unlink(socketPath)
        }
    }

    private func acceptPendingConnections() {
        stateLock.lock()
        let fd = listenFD
        stateLock.unlock()
        guard fd >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(fd, sockPtr, &addrLen)
                }
            }
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    break
                }
                break
            }

            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            let clientFlags = fcntl(clientFD, F_GETFL, 0)
            if clientFlags >= 0 && (clientFlags & O_NONBLOCK) != 0 {
                _ = fcntl(clientFD, F_SETFL, clientFlags & ~O_NONBLOCK)
            }

            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
                close(clientFD)
                continue
            }

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.serveClient(fd: clientFD)
            }
        }
    }

    private func serveClient(fd: Int32) {
        defer { close(fd) }

        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < Self.maxRequestBytes {
            let count = read(fd, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(contentsOf: chunk[0..<count])
            if let nlIndex = buffer.firstIndex(of: 0x0A) {
                buffer = buffer.subdata(in: 0..<nlIndex)
                break
            }
        }

        let response: FoveaControlResponse
        if buffer.isEmpty {
            response = .failure("Empty request")
        } else if buffer.count >= Self.maxRequestBytes {
            response = .failure("Request exceeds maximum size")
        } else {
            do {
                let request = try JSONDecoder().decode(FoveaControlRequest.self, from: buffer)
                let sem = DispatchSemaphore(value: 0)
                let box = ResponseBox()
                Task { [weak self] in
                    if let self {
                        box.value = await self.handle(request)
                    } else {
                        box.value = .failure("Control server unavailable")
                    }
                    sem.signal()
                }
                if sem.wait(timeout: .now() + 15.0) == .timedOut {
                    response = .failure("Command timed out")
                } else {
                    response = box.value ?? .failure("No response")
                }
            } catch {
                response = .failure("Invalid JSON request: \(error.localizedDescription)")
            }
        }

        if let encoded = try? JSONEncoder().encode(response) {
            var payload = encoded
            payload.append(0x0A)
            payload.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var written = 0
                while written < payload.count {
                    let n = write(fd, base.advanced(by: written), payload.count - written)
                    if n <= 0 { break }
                    written += n
                }
            }
        }
    }

    private final class ResponseBox: @unchecked Sendable {
        var value: FoveaControlResponse?
    }

    public func handle(_ request: FoveaControlRequest) async -> FoveaControlResponse {
        if let customHandler {
            return await customHandler(request)
        }
        return await dispatchOnMain(request)
    }

    @MainActor
    public func dispatchOnMain(_ request: FoveaControlRequest) async -> FoveaControlResponse {
        let cmd = request.command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let displays = DisplayManager.shared.displays

        switch cmd {
        case "ping", "status":
            CoreBrightnessService.shared.refresh()
            return FoveaControlResponse(
                ok: true,
                message: "Fovea running",
                displays: displays.map(Self.snapshot(for:)),
                presets: Self.presetSnapshots(),
                virtualDisplays: Self.virtualDisplaySnapshots(),
                tools: Self.toolsSnapshot()
            )

        case "displays.list":
            return FoveaControlResponse(ok: true, displays: displays.map(Self.snapshot(for:)))

        case "refresh":
            DisplayManager.shared.refreshDisplays()
            DisplayManager.shared.refreshAllControls()
            return FoveaControlResponse(
                ok: true,
                message: "Refreshed displays",
                displays: DisplayManager.shared.displays.map(Self.snapshot(for:))
            )

        case "brightness.get":
            let targets = resolveDisplays(request.display, in: displays)
            guard !targets.isEmpty else { return .failure("No matching display found") }
            return FoveaControlResponse(ok: true, displays: targets.map(Self.snapshot(for:)))

        case "brightness.set":
            guard let level = request.intValue ?? request.value.flatMap(Int.init) else {
                return .failure("Missing brightness level (0-200)")
            }
            let clamped = min(200, max(0, level))
            if request.display?.lowercased() == "all" {
                CombinedBrightnessService.shared.applyCombinedBrightness(
                    Double(min(100, clamped)),
                    to: displays,
                    smooth: AppSettings.shared.smoothBrightnessChanges
                )
                return FoveaControlResponse(
                    ok: true,
                    message: "Set combined brightness to \(min(100, clamped))%",
                    displays: displays.map(Self.snapshot(for:))
                )
            }
            let targets = resolveDisplays(request.display, in: displays)
            guard !targets.isEmpty else { return .failure("No matching display found") }
            for display in targets {
                let targetLevel = min(display.maxBrightness, clamped)
                if AppSettings.shared.smoothBrightnessChanges {
                    BrightnessService.shared.setBrightnessSmooth(Double(targetLevel), for: display, duration: 0.20)
                } else {
                    BrightnessService.shared.setBrightness(targetLevel, for: display)
                }
            }
            return FoveaControlResponse(
                ok: true,
                message: "Set brightness to \(clamped)%",
                displays: targets.map(Self.snapshot(for:))
            )

        case "brightness.step":
            let up = request.flag ?? (request.value?.lowercased() != "down")
            let targets = resolveDisplays(request.display, in: displays)
            guard !targets.isEmpty else { return .failure("No matching display found") }
            for display in targets {
                _ = BrightnessService.shared.stepBrightness(for: display, up: up, fine: false)
            }
            return FoveaControlResponse(
                ok: true,
                message: up ? "Increased brightness" : "Decreased brightness",
                displays: targets.map(Self.snapshot(for:))
            )

        case "volume.get":
            let targets = resolveDisplays(request.display, in: displays)
            guard !targets.isEmpty else { return .failure("No matching display found") }
            return FoveaControlResponse(ok: true, displays: targets.map(Self.snapshot(for:)))

        case "volume.set":
            guard let level = request.intValue ?? request.value.flatMap(Int.init) else {
                return .failure("Missing volume level (0-100)")
            }
            let clamped = min(100, max(0, level))
            let targets = resolveDisplays(request.display, in: displays)
            guard !targets.isEmpty else { return .failure("No matching display found") }
            for display in targets {
                VolumeService.shared.setVolume(clamped, for: display)
            }
            return FoveaControlResponse(
                ok: true,
                message: "Set volume to \(clamped)%",
                displays: targets.map(Self.snapshot(for:))
            )

        case "volume.step":
            let up = request.flag ?? (request.value?.lowercased() != "down")
            let targets = resolveDisplays(request.display, in: displays)
            guard !targets.isEmpty else { return .failure("No matching display found") }
            for display in targets {
                _ = VolumeService.shared.stepVolume(for: display, up: up, fine: false)
            }
            return FoveaControlResponse(
                ok: true,
                message: up ? "Increased volume" : "Decreased volume",
                displays: targets.map(Self.snapshot(for:))
            )

        case "volume.mute":
            let targets = resolveDisplays(request.display, in: displays)
            guard !targets.isEmpty else { return .failure("No matching display found") }
            for display in targets {
                if let explicit = request.flag {
                    if display.isMuted != explicit {
                        VolumeService.shared.toggleMute(for: display)
                    }
                } else {
                    VolumeService.shared.toggleMute(for: display)
                }
            }
            return FoveaControlResponse(
                ok: true,
                message: "Updated mute state",
                displays: targets.map(Self.snapshot(for:))
            )

        case "input.list":
            let targets = resolveDisplays(request.display ?? "external", in: displays)
            guard let display = targets.first else { return .failure("No external display found") }
            let inputs = display.supportedInputSources.map { src in
                FoveaInputSnapshot(
                    code: src.code,
                    hexCode: String(format: "0x%02X", src.code),
                    name: src.name,
                    isCurrent: display.currentInputSource?.code == src.code
                )
            }
            return FoveaControlResponse(ok: true, displays: [Self.snapshot(for: display)], inputs: inputs)

        case "input.set":
            guard let raw = request.value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return .failure("Missing input source name or hex code")
            }
            let targets = resolveDisplays(request.display ?? "external", in: displays).filter { !$0.isBuiltin && !$0.isVirtual }
            guard let display = targets.first else { return .failure("No external display found") }
            let resolvedSource: DDCInputSource?
            if let code = CustomInputPort.parseCode(raw) {
                resolvedSource = display.supportedInputSources.first(where: { $0.code == code })
                    ?? DDCInputSource.from(code: code, vendorID: display.vendorID)
            } else {
                resolvedSource = display.supportedInputSources.first(where: {
                    $0.name.localizedCaseInsensitiveContains(raw)
                })
            }
            guard let source = resolvedSource else {
                return .failure("Unknown input source '\(raw)'")
            }
            let ok = await InputSourceService.shared.setInputSource(source, for: display)
            return ok
                ? .success("Switched \(display.name) input to \(source.name)")
                : .failure("Failed to switch input source on \(display.name)")

        case "hdr.set":
            guard let enabled = request.flag else { return .failure("Missing HDR boolean flag") }
            let targets = resolveDisplays(request.display, in: displays)
            guard !targets.isEmpty else { return .failure("No matching display found") }
            var changed = 0
            for display in targets where DisplayHDRService.shared.isEligibleForHDRToggle(display) {
                if await DisplayHDRService.shared.setHDREnabled(enabled, for: display) {
                    changed += 1
                }
            }
            return changed > 0
                ? FoveaControlResponse(ok: true, message: "HDR \(enabled ? "enabled" : "disabled")", displays: targets.map(Self.snapshot(for:)))
                : .failure("HDR toggle unsupported or failed on target display")

        case "boost.set":
            guard let enabled = request.flag else { return .failure("Missing boost boolean flag") }
            let targets = resolveDisplays(request.display, in: displays)
            guard !targets.isEmpty else { return .failure("No matching display found") }
            var changed = 0
            for display in targets {
                if await BrightnessBoostService.shared.setEnabled(enabled, for: display) {
                    changed += 1
                }
            }
            return changed > 0
                ? FoveaControlResponse(ok: true, message: "Extra Brightness \(enabled ? "enabled" : "disabled")", displays: targets.map(Self.snapshot(for:)))
                : .failure("Extra Brightness unavailable on target display")

        case "rotation.set":
            guard let degrees = request.intValue ?? request.value.flatMap(Int.init),
                  let rotation = DisplayRotation(rawValue: degrees) else {
                return .failure("Invalid rotation angle (use 0, 90, 180, or 270)")
            }
            let targets = resolveDisplays(request.display, in: displays)
            guard let display = targets.first else { return .failure("No matching display found") }
            let ok = await ResolutionService.shared.setRotation(rotation, for: display)
            return ok
                ? FoveaControlResponse(ok: true, message: "Rotated \(display.name) to \(degrees)°", displays: [Self.snapshot(for: display)])
                : .failure("Failed to rotate \(display.name)")

        case "main.set":
            let targets = resolveDisplays(request.display, in: displays)
            guard let display = targets.first else { return .failure("No matching display found") }
            let ok = await ArrangementService.shared.setAsMainDisplay(display.displayID, among: displays)
            return ok
                ? .success("Set \(display.name) as main display")
                : .failure("Failed to set main display")

        case "notch.set":
            guard let hide = request.flag else { return .failure("Missing hide boolean flag") }
            let targets = resolveDisplays(request.display ?? "builtin", in: displays)
            guard let display = targets.first else { return .failure("No built-in display found") }
            let ok = await NotchModeService.setNotchHidden(hide, for: display)
            return ok
                ? .success(hide ? "Hid notch on \(display.name)" : "Restored full screen on \(display.name)")
                : .failure("Notch mode unavailable on \(display.name)")

        case "power.set":
            if request.value?.lowercased() == "restore" {
                let ok = await DisplayPowerService.shared.restoreAllTrackedDisabled()
                return ok ? .success("Restored disabled displays") : .failure("No disabled displays restored")
            }
            guard let enable = request.flag else { return .failure("Missing power boolean flag") }
            if enable {
                if let match = DisplayPowerService.shared.trackedDisabledDisplays.first(where: { item in
                    guard let q = request.display?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else {
                        return true
                    }
                    return q.lowercased() == "builtin" ? item.isBuiltin : item.name.localizedCaseInsensitiveContains(q)
                }) {
                    let ok = await DisplayPowerService.shared.setDisplayEnabled(match.displayID, enabled: true)
                    return ok ? .success("Enabled \(match.name)") : .failure("Failed to enable \(match.name)")
                }
                return .failure("No matching disabled display found")
            } else {
                let targets = resolveDisplays(request.display, in: displays)
                guard let display = targets.first else { return .failure("No matching display found") }
                let ok = await DisplayPowerService.shared.setDisplayEnabled(display.displayID, enabled: false)
                return ok ? .success("Disabled \(display.name)") : .failure("Cannot disable \(display.name)")
            }

        case "preset.list":
            return FoveaControlResponse(ok: true, presets: Self.presetSnapshots())

        case "preset.save":
            let name = request.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return .failure("Missing preset name") }
            let saved = PresetService.shared.saveNewPreset(name: name, from: displays)
            return FoveaControlResponse(
                ok: true,
                message: "Saved preset '\(saved.name)'",
                presets: Self.presetSnapshots()
            )

        case "preset.apply":
            let query = request.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !query.isEmpty else { return .failure("Missing preset name or ID") }
            guard let preset = findPreset(query: query) else {
                return .failure("Preset '\(query)' not found")
            }
            let result = await PresetService.shared.applyPreset(preset, to: displays)
            let warningSuffix = result.warnings.isEmpty ? "" : " (warnings: \(result.warnings.joined(separator: "; ")))"
            return FoveaControlResponse(
                ok: true,
                message: "Applied preset '\(preset.name)' to \(result.appliedDisplayCount) display(s)\(warningSuffix)",
                presets: Self.presetSnapshots()
            )

        case "preset.delete":
            let query = request.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let preset = findPreset(query: query) else {
                return .failure("Preset '\(query)' not found")
            }
            PresetService.shared.deletePreset(id: preset.id)
            return FoveaControlResponse(ok: true, message: "Deleted preset '\(preset.name)'", presets: Self.presetSnapshots())

        case "virtual.list":
            return FoveaControlResponse(ok: true, virtualDisplays: Self.virtualDisplaySnapshots())

        case "virtual.create":
            let name = request.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Fovea Virtual"
            let w = request.width ?? 1920
            let h = request.height ?? 1080
            let hz = request.refreshRate ?? 60
            let cfg = VirtualDisplayConfig(name: name, width: w, height: h, refreshRate: hz, hiDPI: true, autoCreate: false)
            let ok = await StandaloneVirtualDisplayManager.shared.add(cfg, activate: true)
            return ok
                ? FoveaControlResponse(ok: true, message: "Created virtual display '\(cfg.name)' (\(w)x\(h))", virtualDisplays: Self.virtualDisplaySnapshots())
                : .failure("Failed to create virtual display")

        case "virtual.delete":
            let query = request.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let cfg = StandaloneVirtualDisplayManager.shared.configs.first(where: {
                $0.id.uuidString.caseInsensitiveCompare(query) == .orderedSame
                    || $0.name.caseInsensitiveCompare(query) == .orderedSame
                    || $0.name.localizedCaseInsensitiveContains(query)
            }) else {
                return .failure("Virtual display '\(query)' not found")
            }
            await StandaloneVirtualDisplayManager.shared.remove(id: cfg.id)
            return FoveaControlResponse(ok: true, message: "Deleted virtual display '\(cfg.name)'", virtualDisplays: Self.virtualDisplaySnapshots())

        case "tools.get":
            CoreBrightnessService.shared.refresh()
            return FoveaControlResponse(ok: true, tools: Self.toolsSnapshot())

        case "tools.darkmode":
            let target = request.flag ?? !CoreBrightnessService.shared.darkModeEnabled
            CoreBrightnessService.shared.setDarkMode(target)
            return FoveaControlResponse(ok: true, message: "Dark Mode \(target ? "on" : "off")", tools: Self.toolsSnapshot())

        case "tools.nightshift":
            guard CoreBrightnessService.shared.nightShiftAvailable else {
                return .failure("Night Shift unavailable on this Mac")
            }
            let target = request.flag ?? !CoreBrightnessService.shared.nightShiftEnabled
            CoreBrightnessService.shared.setNightShift(target)
            return FoveaControlResponse(ok: true, message: "Night Shift \(target ? "on" : "off")", tools: Self.toolsSnapshot())

        case "tools.truetone":
            guard CoreBrightnessService.shared.trueToneAvailable else {
                return .failure("True Tone unavailable on this Mac")
            }
            let target = request.flag ?? !CoreBrightnessService.shared.trueToneEnabled
            CoreBrightnessService.shared.setTrueTone(target)
            return FoveaControlResponse(ok: true, message: "True Tone \(target ? "on" : "off")", tools: Self.toolsSnapshot())

        case "tools.keepawake":
            let target = request.flag ?? !KeepAwakeService.shared.isActive
            if target {
                let duration = Self.parseKeepAwakeDuration(request.value)
                KeepAwakeService.shared.start(duration: duration)
            } else {
                KeepAwakeService.shared.setActive(false)
            }
            return FoveaControlResponse(ok: true, message: "Keep Awake \(KeepAwakeService.shared.isActive ? "on" : "off")", tools: Self.toolsSnapshot())

        default:
            return .failure("Unknown command '\(cmd)'")
        }
    }

    @MainActor
    private func resolveDisplays(_ query: String?, in displays: [DisplayInfo]) -> [DisplayInfo] {
        let items = displays.map {
            FoveaControlDisplaySelector.Item(
                displayID: $0.displayID,
                uuid: $0.displayUUID,
                name: $0.name,
                isBuiltin: $0.isBuiltin,
                isMain: $0.isMain
            )
        }
        let cursorID = MediaKeyService.shared.displayUnderMouseCursor()?.displayID
        let matched = FoveaControlDisplaySelector.resolve(query: query, items: items, cursorDisplayID: cursorID)
        let byID = Dictionary(uniqueKeysWithValues: displays.map { ($0.displayID, $0) })
        return matched.compactMap { byID[$0.displayID] }
    }

    @MainActor
    private func findPreset(query: String) -> DisplayPreset? {
        let presets = PresetService.shared.presets
        if let exactUUID = presets.first(where: { $0.id.uuidString.caseInsensitiveCompare(query) == .orderedSame }) {
            return exactUUID
        }
        if let exactName = presets.first(where: { $0.name.caseInsensitiveCompare(query) == .orderedSame }) {
            return exactName
        }
        return presets.first(where: { $0.name.localizedCaseInsensitiveContains(query) })
    }

    private static func parseKeepAwakeDuration(_ raw: String?) -> KeepAwakeDuration {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "15m", "15": return .minutes15
        case "30m", "30": return .minutes30
        case "1h", "60m": return .hour1
        case "2h": return .hours2
        case "4h": return .hours4
        case "8h": return .hours8
        default: return .untilTurnedOff
        }
    }

    @MainActor
    private static func snapshot(for display: DisplayInfo) -> FoveaDisplaySnapshot {
        FoveaDisplaySnapshot(
            displayID: display.displayID,
            uuid: display.displayUUID,
            name: display.name,
            isBuiltin: display.isBuiltin,
            isMain: display.isMain,
            isVirtual: display.isVirtual,
            brightness: display.brightness,
            maxBrightness: display.maxBrightness,
            brightnessMode: display.brightnessControlMode.rawValue,
            volume: display.volume,
            isMuted: display.isMuted,
            volumeSupported: display.volumeSupported,
            hdrSupported: display.hdrSupported,
            hdrEnabled: display.isHDREnabled,
            extraBrightnessEnabled: display.isExtraBrightnessEnabled,
            rotation: display.rotation.rawValue,
            width: display.currentMode?.width ?? display.nativeWidth,
            height: display.currentMode?.height ?? display.nativeHeight,
            refreshRate: display.currentMode?.refreshRate ?? 60.0,
            isHiDPI: display.currentMode?.isHiDPI ?? false,
            inputCode: display.currentInputSource?.code,
            inputName: display.currentInputSource?.name
        )
    }

    @MainActor
    private static func presetSnapshots() -> [FoveaPresetSnapshot] {
        let activeID = PresetService.shared.activePresetID
        return PresetService.shared.presets.map { preset in
            FoveaPresetSnapshot(
                id: preset.id.uuidString,
                name: preset.name,
                displayCount: preset.entries.count,
                isActive: preset.id == activeID
            )
        }
    }

    @MainActor
    private static func virtualDisplaySnapshots() -> [FoveaVirtualDisplaySnapshot] {
        StandaloneVirtualDisplayManager.shared.configs.map { cfg in
            FoveaVirtualDisplaySnapshot(
                id: cfg.id.uuidString,
                name: cfg.name,
                width: cfg.width,
                height: cfg.height,
                refreshRate: cfg.refreshRate,
                isRunning: StandaloneVirtualDisplayManager.shared.isActive(id: cfg.id)
            )
        }
    }

    @MainActor
    private static func toolsSnapshot() -> FoveaSystemToolsSnapshot {
        FoveaSystemToolsSnapshot(
            darkMode: CoreBrightnessService.shared.darkModeEnabled,
            nightShift: CoreBrightnessService.shared.nightShiftEnabled,
            nightShiftAvailable: CoreBrightnessService.shared.nightShiftAvailable,
            trueTone: CoreBrightnessService.shared.trueToneEnabled,
            trueToneAvailable: CoreBrightnessService.shared.trueToneAvailable,
            keepAwake: KeepAwakeService.shared.isActive,
            keepAwakeDuration: KeepAwakeService.shared.duration.rawValue
        )
    }
}

/// Synchronous Unix-domain socket client used by `foveactl` and tests.
public enum FoveaControlClient {
    public enum ClientError: LocalizedError {
        case pathTooLong
        case connectFailed(String)
        case ioFailed(String)
        case invalidResponse

        public var errorDescription: String? {
            switch self {
            case .pathTooLong:
                return "Control socket path exceeds macOS sun_path limit."
            case .connectFailed(let detail):
                return "Cannot connect to Fovea (\(detail)). Make sure Fovea.app is running."
            case .ioFailed(let detail):
                return "IPC I/O error: \(detail)"
            case .invalidResponse:
                return "Received malformed JSON response from Fovea."
            }
        }
    }

    public static func send(
        _ request: FoveaControlRequest,
        socketPath: String = FoveaControlSocketPath.defaultPath
    ) throws -> FoveaControlResponse {
        guard socketPath.utf8.count <= FoveaControlSocketPath.maxSunPathBytes else {
            throw ClientError.pathTooLong
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ClientError.connectFailed("socket errno \(errno)")
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in bytes.enumerated() where i < rawBuf.count - 1 {
                rawBuf[i] = b
            }
        }

        let connectStatus = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectStatus == 0 else {
            let errStr = String(cString: strerror(errno))
            throw ClientError.connectFailed(errStr)
        }

        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        let writeOK = payload.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            var written = 0
            while written < payload.count {
                let n = write(fd, base.advanced(by: written), payload.count - written)
                if n <= 0 { return false }
                written += n
            }
            return true
        }
        guard writeOK else {
            throw ClientError.ioFailed("write failed")
        }

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while responseData.count < 512 * 1024 {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            responseData.append(contentsOf: chunk[0..<n])
            if let nl = responseData.firstIndex(of: 0x0A) {
                responseData = responseData.subdata(in: 0..<nl)
                break
            }
        }

        guard !responseData.isEmpty,
              let decoded = try? JSONDecoder().decode(FoveaControlResponse.self, from: responseData) else {
            throw ClientError.invalidResponse
        }
        return decoded
    }
}
