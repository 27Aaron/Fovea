import Foundation
import CoreGraphics
import os.log

@MainActor
public final class InputSourceService {
    public static let shared = InputSourceService()

    private var refreshTasks: [String: Task<Void, Never>] = [:]
    private var capabilitiesTasks: [String: Task<Void, Never>] = [:]
    private var capabilitiesUnansweredAt: [CGDirectDisplayID: Date] = [:]
    private let capabilitiesRetryCooldown: TimeInterval = 600.0

    private init() {}

    public func isAvailable(for display: DisplayInfo) -> Bool {
        !display.isBuiltin
            && !display.isVirtual
            && !display.isAppleNativeDisplay
            && !display.ddcDisabledByUser
    }

    /// Returns cached capabilities inputs or `DDCInputSource.standardSources`, always including the current input.
    public func selectableInputs(for display: DisplayInfo) -> [DDCInputSource] {
        var sources: [DDCInputSource]
        if let cachedCodes = AppSettings.shared.cachedInputSources(for: display.displayUUID),
           !cachedCodes.isEmpty {
            sources = cachedCodes.map { DDCInputSource.from(code: $0) }
        } else if !display.supportedInputSources.isEmpty {
            sources = display.supportedInputSources
        } else {
            sources = DDCInputSource.standardSources
        }

        if let current = display.currentInputSource, !sources.contains(current) {
            sources.append(current)
        }
        return sources
    }

    /// Reads VCP `0x60` directly (bypasses read cache because hardware OSD switches happen out-of-band).
    public func refreshInputSource(for display: DisplayInfo) async {
        guard isAvailable(for: display) else { return }

        let uuid = display.displayUUID
        let displayID = display.displayID

        if let cachedCodes = AppSettings.shared.cachedInputSources(for: uuid), !cachedCodes.isEmpty {
            display.supportedInputSources = cachedCodes.map { DDCInputSource.from(code: $0) }
        } else if display.supportedInputSources.isEmpty {
            display.supportedInputSources = DDCInputSource.standardSources
        }

        if let existingTask = refreshTasks[uuid] {
            await existingTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            defer { self?.refreshTasks[uuid] = nil }
            if let reply = await DDCService.shared.read(
                displayID: displayID,
                command: DDCService.inputSourceVCP,
                bypassCache: true
            ) {
                let code = DDCInputSource.currentCode(fromReply: reply.current)
                let source = DDCInputSource.from(code: code)
                AppSettings.shared.setSavedDDCInputSource(code, for: uuid)

                display.performBatchUpdate { d in
                    d.ddcSupported = true
                    d.currentInputSource = source
                    if !d.supportedInputSources.contains(source) {
                        d.supportedInputSources.append(source)
                    }
                }
                TemotoLog.input.debug(
                    "\(display.name, privacy: .public): current input source \(source.name, privacy: .public) (0x\(String(format: "%02X", code), privacy: .public))"
                )
            } else if display.currentInputSource == nil,
                      let savedCode = AppSettings.shared.savedDDCInputSource(for: uuid) {
                let fallback = DDCInputSource.from(code: savedCode)
                display.currentInputSource = fallback
            }
        }
        refreshTasks[uuid] = task
        await task.value
    }

    /// Probes the DDC/CI capabilities string once per UUID to discover monitor-specific VCP `0x60` codes.
    public func refreshSupportedInputsFromCapabilities(for display: DisplayInfo) async {
        guard isAvailable(for: display) else { return }
        let uuid = display.displayUUID
        let displayID = display.displayID

        if let cached = AppSettings.shared.cachedInputSources(for: uuid), !cached.isEmpty {
            display.supportedInputSources = cached.map { DDCInputSource.from(code: $0) }
            return
        }
        if let lastMiss = capabilitiesUnansweredAt[displayID],
           Date().timeIntervalSince(lastMiss) < capabilitiesRetryCooldown {
            return
        }
        if let existingTask = capabilitiesTasks[uuid] {
            await existingTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            defer { self?.capabilitiesTasks[uuid] = nil }
            guard let caps = await DDCService.shared.readCapabilities(displayID: displayID) else {
                self?.capabilitiesUnansweredAt[displayID] = Date()
                return
            }
            guard let parsed = DDCInputSource.parseCapabilities(caps), !parsed.isEmpty else {
                self?.capabilitiesUnansweredAt[displayID] = Date()
                return
            }

            let codes = parsed.map(\.code)
            AppSettings.shared.setCachedInputSources(codes, for: uuid)
            var merged = parsed
            if let current = display.currentInputSource, !merged.contains(current) {
                merged.append(current)
            }
            display.supportedInputSources = merged
            TemotoLog.input.notice(
                "\(display.name, privacy: .public): discovered \(merged.count, privacy: .public) inputs from capabilities"
            )
        }
        capabilitiesTasks[uuid] = task
        await task.value
    }

    @discardableResult
    public func setInputSource(_ source: DDCInputSource, for display: DisplayInfo) async -> Bool {
        guard isAvailable(for: display) else { return false }
        let displayID = display.displayID
        let uuid = display.displayUUID

        let ok = await DDCService.shared.write(
            displayID: displayID,
            command: DDCService.inputSourceVCP,
            value: source.code
        )
        if ok {
            AppSettings.shared.setSavedDDCInputSource(source.code, for: uuid)
            display.performBatchUpdate { d in
                d.currentInputSource = source
                if !d.supportedInputSources.contains(source) {
                    d.supportedInputSources.append(source)
                }
            }
            TemotoLog.input.notice(
                "\(display.name, privacy: .public): switched input to \(source.name, privacy: .public) (0x\(String(format: "%02X", source.code), privacy: .public))"
            )
        } else {
            TemotoLog.input.error(
                "\(display.name, privacy: .public): failed to switch input to \(source.name, privacy: .public)"
            )
        }
        return ok
    }

    @discardableResult
    public func setInputSource(code: UInt16, for display: DisplayInfo) async -> Bool {
        await setInputSource(DDCInputSource.from(code: code), for: display)
    }

    public func invalidate(for displayID: CGDirectDisplayID) {
        capabilitiesUnansweredAt.removeValue(forKey: displayID)
    }
}
