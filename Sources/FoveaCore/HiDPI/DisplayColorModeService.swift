import Foundation
import CoreGraphics
import ObjectiveC.runtime
import QuartzCore

@MainActor
public final class DisplayColorModeService {
    public static let shared = DisplayColorModeService()

    private let settings: AppSettings
    private var applyingUUIDs: Set<String> = []
    private var pendingRestoreDeadlines: [UInt64] = []
    private var scheduledRestoreTask: Task<Void, Never>?
    private var isExecutingRestorePass = false
    private var scheduledDisplaysProvider: (@MainActor () -> [DisplayInfo])?

    public convenience init() {
        self.init(settings: .shared)
    }

    public init(settings: AppSettings) {
        self.settings = settings
    }

    private struct CADisplayEntry {
        let object: NSObject
        let isExternal: Bool
    }

    private struct ModeContext {
        let display: NSObject
        let snapshot: DisplayColorModeSnapshot
        let compatibleObjects: [(object: NSObject, mode: DisplayColorMode)]
        let preferredMode: DisplayColorMode?
    }

    public func isProtectionEnabled(for display: DisplayInfo) -> Bool {
        guard !display.isBuiltin, !display.isVirtual else { return false }
        return settings.isColorModeProtectionEnabled(for: display.displayUUID)
    }

    public func hasSavedColorMode(for display: DisplayInfo) -> Bool {
        guard !display.isBuiltin, !display.isVirtual else { return false }
        return settings.savedColorMode(for: display.displayUUID) != nil
    }

    public func snapshot(for display: DisplayInfo) -> DisplayColorModeSnapshot? {
        guard !display.isBuiltin, !display.isVirtual else { return nil }
        return modeContext(for: display.displayID)?.snapshot
    }

    public func refreshColorModes(for display: DisplayInfo) {
        let snap = snapshot(for: display)
        let protected = isProtectionEnabled(for: display)
        display.performBatchUpdate { info in
            info.colorModeSnapshot = snap
            info.isColorModeProtected = protected
        }
    }

    @discardableResult
    public func applyColorMode(_ mode: DisplayColorMode, to display: DisplayInfo) async -> Bool {
        guard !display.isBuiltin, !display.isVirtual,
              isCurrentDisplay(display),
              !applyingUUIDs.contains(display.displayUUID) else {
            return false
        }

        applyingUUIDs.insert(display.displayUUID)
        defer { applyingUUIDs.remove(display.displayUUID) }

        let timing = Self.currentTiming(for: display.displayID)
        guard let context = modeContext(for: display.displayID),
              let target = Self.findTargetObject(matching: mode, in: context.compatibleObjects) else {
            refreshColorModes(for: display)
            return false
        }

        guard let confirmed = await performApply(target, in: context, for: display.displayID) else {
            FoveaLog.hidpi.warning("display \(display.displayID, privacy: .public): color mode switch to \(mode.fullSummary, privacy: .public) did not settle")
            refreshColorModes(for: display)
            return false
        }

        let protectionOn = settings.isColorModeProtectionEnabled(for: display.displayUUID)
        if protectionOn {
            settings.setSavedColorMode(SavedColorMode(confirmed.current, timing: timing), for: display.displayUUID)
        }

        display.performBatchUpdate { info in
            info.colorModeSnapshot = confirmed
            info.isColorModeProtected = protectionOn
        }
        FoveaLog.hidpi.info("display \(display.displayID, privacy: .public): color mode set to \(confirmed.current.fullSummary, privacy: .public) (protected=\(protectionOn, privacy: .public))")
        return true
    }

    /// Enabling snapshots the current mode when none is saved.
    public func setColorModeProtection(_ enabled: Bool, for display: DisplayInfo) {
        guard !display.isBuiltin, !display.isVirtual else { return }
        settings.setColorModeProtectionEnabled(enabled, for: display.displayUUID)

        if enabled, settings.savedColorMode(for: display.displayUUID) == nil {
            if let current = snapshot(for: display)?.current ?? display.colorModeSnapshot?.current {
                let timing = Self.currentTiming(for: display.displayID)
                settings.setSavedColorMode(SavedColorMode(current, timing: timing), for: display.displayUUID)
            }
        }

        display.isColorModeProtected = enabled
        FoveaLog.hidpi.info("display \(display.displayID, privacy: .public): color mode protection \(enabled ? "enabled" : "disabled", privacy: .public)")
    }

    @discardableResult
    public func clearSavedColorMode(for display: DisplayInfo) async -> Bool {
        guard !display.isBuiltin, !display.isVirtual else { return false }
        settings.setSavedColorMode(nil, for: display.displayUUID)

        guard isCurrentDisplay(display),
              !applyingUUIDs.contains(display.displayUUID),
              let context = modeContext(for: display.displayID) else {
            refreshColorModes(for: display)
            return true
        }

        if let preferred = context.preferredMode,
           let autoMode = DisplayColorMode.automatic(
               in: context.snapshot.compatibleModes,
               preferred: preferred
           ),
           let target = context.compatibleObjects.first(where: { $0.mode.id == autoMode.id }) {
            applyingUUIDs.insert(display.displayUUID)
            defer { applyingUUIDs.remove(display.displayUUID) }
            if let confirmed = await performApply(target, in: context, for: display.displayID) {
                display.performBatchUpdate { info in
                    info.colorModeSnapshot = confirmed
                    info.isColorModeProtected = isProtectionEnabled(for: display)
                }
                FoveaLog.hidpi.info("display \(display.displayID, privacy: .public): reset color mode to automatic (\(confirmed.current.fullSummary, privacy: .public))")
                return true
            }
        }

        refreshColorModes(for: display)
        return true
    }

    public func reapplyProtectedModes(for displays: [DisplayInfo], afterDelay delay: TimeInterval = 0) {
        let eligible = displays.filter {
            isProtectionEnabled(for: $0) && hasSavedColorMode(for: $0)
        }
        guard !eligible.isEmpty else { return }
        scheduleProtectedRestore(
            using: {
                let live = DisplayManager.shared.displays
                return live.isEmpty ? displays : live
            },
            delays: [delay]
        )
    }

    /// Merges deadlines so shorter schedules preserve later passes.
    public func scheduleProtectedRestore(
        using displaysProvider: @escaping @MainActor () -> [DisplayInfo],
        delays: [TimeInterval]
    ) {
        guard !delays.isEmpty else { return }

        let now = DispatchTime.now().uptimeNanoseconds
        let incoming = delays.map { now &+ UInt64(max(0, $0) * 1_000_000_000) }
        pendingRestoreDeadlines = Self.mergeDeadlines(
            existing: pendingRestoreDeadlines,
            incoming: incoming,
            now: now
        )
        scheduledDisplaysProvider = displaysProvider

        // Never cancel an active restore pass; the loop picks up newly merged deadlines after settling.
        if isExecutingRestorePass && scheduledRestoreTask != nil {
            return
        }

        scheduledRestoreTask?.cancel()
        scheduledRestoreTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                guard let nextDeadline = self.pendingRestoreDeadlines.first else { break }
                let currentNow = DispatchTime.now().uptimeNanoseconds
                if nextDeadline > currentNow {
                    do {
                        try await Task.sleep(nanoseconds: nextDeadline - currentNow)
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                self.pendingRestoreDeadlines.removeAll { $0 <= nextDeadline }

                self.isExecutingRestorePass = true
                let liveDisplays = self.scheduledDisplaysProvider?() ?? []
                for display in liveDisplays where !Task.isCancelled {
                    guard self.isProtectionEnabled(for: display),
                          self.hasSavedColorMode(for: display) else {
                        continue
                    }
                    _ = await self.restoreProtectedModeIfNeeded(for: display)
                }
                self.isExecutingRestorePass = false
            }
            if let self, !Task.isCancelled, self.pendingRestoreDeadlines.isEmpty {
                self.scheduledDisplaysProvider = nil
                self.scheduledRestoreTask = nil
            }
        }
    }

    @discardableResult
    public func restoreProtectedModeIfNeeded(for display: DisplayInfo) async -> Bool {
        guard !display.isBuiltin, !display.isVirtual,
              settings.isColorModeProtectionEnabled(for: display.displayUUID),
              let saved = settings.savedColorMode(for: display.displayUUID),
              !applyingUUIDs.contains(display.displayUUID),
              isCurrentDisplay(display) else {
            return false
        }

        let currentTiming = Self.currentTiming(for: display.displayID)
        guard let context = modeContext(for: display.displayID) else {
            FoveaLog.hidpi.info("display \(display.displayID, privacy: .public): CADisplay color modes unavailable during protected restore")
            return false
        }

        if Self.matchesExactFormat(context.snapshot.current, saved: saved) {
            return false
        }

        guard let candidate = Self.selectRestoreCandidate(
            saved: saved,
            currentTiming: currentTiming,
            snapshot: context.snapshot
        ) else {
            let hasAnyMatch = context.snapshot.compatibleModes.contains {
                Self.matchesColorAndHDR($0, saved: saved)
            }
            if !hasAnyMatch {
                FoveaLog.hidpi.notice("display \(display.displayID, privacy: .public): protected color mode \(saved.bitDepth, privacy: .public)-bit \(saved.colorMode, privacy: .public) \(saved.hdrMode, privacy: .public) unavailable at current timing")
            }
            return false
        }

        guard let target = context.compatibleObjects.first(where: { $0.mode.id == candidate.id }) else {
            return false
        }

        applyingUUIDs.insert(display.displayUUID)
        defer { applyingUUIDs.remove(display.displayUUID) }

        guard let confirmed = await performApply(target, in: context, for: display.displayID) else {
            FoveaLog.hidpi.warning("display \(display.displayID, privacy: .public): protected color mode restore to \(candidate.fullSummary, privacy: .public) did not settle")
            return false
        }

        display.performBatchUpdate { info in
            info.colorModeSnapshot = confirmed
            info.isColorModeProtected = true
        }
        FoveaLog.hidpi.notice("display \(display.displayID, privacy: .public): restored protected color mode \(confirmed.current.fullSummary, privacy: .public)")
        return true
    }

    public nonisolated static func buildSnapshot(
        current: DisplayColorMode,
        availableModes: [DisplayColorMode],
        preferredMode: DisplayColorMode?
    ) -> DisplayColorModeSnapshot {
        let isPreferredMatch: (DisplayColorMode) -> Bool = { candidate in
            guard let preferred = preferredMode else { return false }
            if candidate.id == preferred.id { return true }
            return candidate.bitDepth == preferred.bitDepth
                && candidate.colorMode.caseInsensitiveCompare(preferred.colorMode) == .orderedSame
                && candidate.hdrMode.caseInsensitiveCompare(preferred.hdrMode) == .orderedSame
        }

        let annotatedCurrent = current.withPreferred(isPreferredMatch(current))

        var seenIDs = Set<UInt64>()
        var compatible: [DisplayColorMode] = []
        for raw in availableModes where current.sameTiming(as: raw, includeHDRDifference: true) {
            guard seenIDs.insert(raw.id).inserted else { continue }
            compatible.append(raw.withPreferred(isPreferredMatch(raw)))
        }
        if seenIDs.insert(annotatedCurrent.id).inserted {
            compatible.append(annotatedCurrent)
        }
        compatible.sort(by: DisplayColorMode.menuOrder)

        let currentFormatKeys = Set(compatible.map(\.formatKey))
        var otherRefreshBuckets: [String: [DisplayColorMode]] = [:]
        for raw in availableModes {
            guard raw.width == current.width,
                  raw.height == current.height,
                  abs(raw.refreshRate - current.refreshRate) >= 0.02 else {
                continue
            }
            let key = raw.formatKey
            if !currentFormatKeys.contains(key) {
                otherRefreshBuckets[key, default: []].append(raw)
            }
        }

        let otherRefreshModes: [OtherRefreshColorMode] = otherRefreshBuckets.values.compactMap { modesForFormat in
            let sortedByRate = modesForFormat.sorted { lhs, rhs in
                if abs(lhs.refreshRate - rhs.refreshRate) >= 0.02 {
                    return lhs.refreshRate > rhs.refreshRate
                }
                if lhs.isVRR != rhs.isVRR {
                    return !lhs.isVRR
                }
                return DisplayColorMode.menuOrder(lhs, rhs)
            }
            guard let representative = sortedByRate.first else { return nil }
            var distinctRates: [Double] = []
            for mode in sortedByRate {
                if !distinctRates.contains(where: { abs($0 - mode.refreshRate) < 0.1 }) {
                    distinctRates.append(mode.refreshRate)
                }
            }
            return OtherRefreshColorMode(
                mode: representative.withPreferred(isPreferredMatch(representative)),
                refreshRates: distinctRates
            )
        }.sorted { DisplayColorMode.menuOrder($0.mode, $1.mode) }

        return DisplayColorModeSnapshot(
            current: annotatedCurrent,
            compatibleModes: compatible,
            otherRefreshModes: otherRefreshModes
        )
    }

    /// Selects the exact saved format (regardless of resolution/refresh), falling back to highest bit depth matching `(colorMode, hdrMode)`.
    public nonisolated static func selectRestoreCandidate(
        saved: SavedColorMode,
        currentTiming: DisplayTiming? = nil,
        snapshot: DisplayColorModeSnapshot
    ) -> DisplayColorMode? {
        _ = currentTiming
        if matchesExactFormat(snapshot.current, saved: saved) {
            return nil
        }

        let candidate: DisplayColorMode?
        if let exact = snapshot.compatibleModes.first(where: { matchesExactFormat($0, saved: saved) }) {
            candidate = exact
        } else {
            candidate = snapshot.compatibleModes
                .filter { matchesColorAndHDR($0, saved: saved) }
                .sorted { lhs, rhs in
                    if lhs.bitDepth != rhs.bitDepth { return lhs.bitDepth > rhs.bitDepth }
                    return DisplayColorMode.menuOrder(lhs, rhs)
                }
                .first
        }

        guard let candidate else { return nil }
        if candidate.id == snapshot.current.id || matchesExactFormat(snapshot.current, target: candidate) {
            return nil
        }
        return candidate
    }

    internal nonisolated static func mergeDeadlines(
        existing: [UInt64],
        incoming: [UInt64],
        now: UInt64,
        coalesceWindowNanoseconds: UInt64 = 200_000_000
    ) -> [UInt64] {
        let combined = (existing.filter { $0 > now } + incoming).sorted()
        guard !combined.isEmpty else { return [] }
        var merged: [UInt64] = []
        for deadline in combined {
            if let last = merged.last, deadline &- last < coalesceWindowNanoseconds {
                merged[merged.count - 1] = deadline
            } else {
                merged.append(deadline)
            }
        }
        return merged
    }

    private nonisolated static func matchesColorAndHDR(_ mode: DisplayColorMode, saved: SavedColorMode) -> Bool {
        mode.colorMode.caseInsensitiveCompare(saved.colorMode) == .orderedSame
            && mode.hdrMode.caseInsensitiveCompare(saved.hdrMode) == .orderedSame
    }

    private nonisolated static func matchesExactFormat(_ mode: DisplayColorMode, saved: SavedColorMode) -> Bool {
        mode.bitDepth == saved.bitDepth && matchesColorAndHDR(mode, saved: saved)
    }

    private nonisolated static func matchesExactFormat(_ mode: DisplayColorMode, target: DisplayColorMode) -> Bool {
        mode.bitDepth == target.bitDepth
            && mode.colorMode.caseInsensitiveCompare(target.colorMode) == .orderedSame
            && mode.hdrMode.caseInsensitiveCompare(target.hdrMode) == .orderedSame
    }

    private static func findTargetObject(
        matching mode: DisplayColorMode,
        in compatibleObjects: [(object: NSObject, mode: DisplayColorMode)]
    ) -> (object: NSObject, mode: DisplayColorMode)? {
        if let byID = compatibleObjects.first(where: { $0.mode.id == mode.id }) {
            return byID
        }
        return compatibleObjects.first {
            $0.mode.bitDepth == mode.bitDepth
                && $0.mode.colorMode.caseInsensitiveCompare(mode.colorMode) == .orderedSame
                && $0.mode.hdrMode.caseInsensitiveCompare(mode.hdrMode) == .orderedSame
        }
    }

    private func isCurrentDisplay(_ display: DisplayInfo) -> Bool {
        guard CGHelpers.isOnline(display.displayID) else {
            return false
        }
        return CGHelpers.stableUUID(for: display.displayID) == display.displayUUID
    }

    private static func currentTiming(for displayID: CGDirectDisplayID) -> DisplayTiming? {
        guard let mode = CGDisplayCopyDisplayMode(displayID) else { return nil }
        return DisplayTiming(
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate
        )
    }

    private func performApply(
        _ target: (object: NSObject, mode: DisplayColorMode),
        in context: ModeContext,
        for displayID: CGDirectDisplayID
    ) async -> DisplayColorModeSnapshot? {
        if target.mode.id == context.snapshot.current.id
            || Self.matchesExactFormat(context.snapshot.current, target: target.mode) {
            return context.snapshot
        }

        let selector = NSSelectorFromString("setCurrentMode:")
        guard let klass = object_getClass(context.display),
              let method = class_getInstanceMethod(klass, selector) else {
            return nil
        }

        // CADisplay.setCurrentMode: is void and applies asynchronously.
        typealias SetCurrentModeIMP = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: SetCurrentModeIMP.self)
        imp(context.display, selector, target.object)

        for attempt in 0...20 {
            if let fresh = modeContext(for: displayID)?.snapshot,
               Self.matchesExactFormat(fresh.current, target: target.mode) {
                return fresh
            }
            guard attempt < 20, !Task.isCancelled else { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    private func modeContext(for displayID: CGDirectDisplayID) -> ModeContext? {
        guard let entry = caDisplayEntry(for: displayID), entry.isExternal else {
            return nil
        }

        let updateSelector = NSSelectorFromString("update")
        let setModeSelector = NSSelectorFromString("setCurrentMode:")
        guard entry.object.responds(to: updateSelector),
              entry.object.responds(to: setModeSelector) else {
            return nil
        }
        _ = entry.object.perform(updateSelector)

        guard let currentObj = readValue(entry.object, "currentMode") as? NSObject,
              let currentMode = parseMode(currentObj),
              let rawModeObjects = readValue(entry.object, "availableModes") as? [NSObject],
              !rawModeObjects.isEmpty else {
            return nil
        }

        let preferredMode: DisplayColorMode? = (readValue(entry.object, "preferredMode") as? NSObject)
            .flatMap(parseMode)

        var parsedModes: [DisplayColorMode] = []
        parsedModes.reserveCapacity(rawModeObjects.count)
        var objectByID: [UInt64: NSObject] = [:]
        objectByID.reserveCapacity(rawModeObjects.count)

        for obj in rawModeObjects {
            guard let mode = parseMode(obj) else { continue }
            parsedModes.append(mode)
            if objectByID[mode.id] == nil {
                objectByID[mode.id] = obj
            }
        }
        if objectByID[currentMode.id] == nil {
            objectByID[currentMode.id] = currentObj
        }

        let snapshot = Self.buildSnapshot(
            current: currentMode,
            availableModes: parsedModes,
            preferredMode: preferredMode
        )

        let compatibleObjects: [(object: NSObject, mode: DisplayColorMode)] = snapshot.compatibleModes.compactMap { mode in
            guard let obj = objectByID[mode.id] else { return nil }
            return (obj, mode)
        }

        return ModeContext(
            display: entry.object,
            snapshot: snapshot,
            compatibleObjects: compatibleObjects,
            preferredMode: preferredMode
        )
    }

    private func caDisplayEntry(for displayID: CGDirectDisplayID) -> CADisplayEntry? {
        guard let displayClass = NSClassFromString("CADisplay") as AnyObject as? NSObject else {
            return nil
        }
        let selector = NSSelectorFromString("displays")
        guard displayClass.responds(to: selector),
              let displays = displayClass.perform(selector)?.takeUnretainedValue() as? [NSObject] else {
            return nil
        }
        guard let matched = displays.first(where: {
            readNumber($0, "displayId")?.uint32Value == displayID
        }) else {
            return nil
        }
        return CADisplayEntry(
            object: matched,
            isExternal: readBoolean(matched, "external") ?? false
        )
    }

    private func parseMode(_ object: NSObject) -> DisplayColorMode? {
        guard let id = readNumber(object, "internalRepresentation")?.uint64Value,
              let width = readNumber(object, "width")?.intValue,
              let height = readNumber(object, "height")?.intValue,
              width > 0,
              height > 0,
              let refreshRate = readNumber(object, "refreshRate")?.doubleValue,
              let bitDepth = readNumber(object, "bitDepth")?.intValue,
              bitDepth > 0,
              let colorMode = readString(object, "colorMode"),
              let hdrMode = readString(object, "hdrMode") else {
            return nil
        }
        return DisplayColorMode(
            id: id,
            width: width,
            height: height,
            refreshRate: refreshRate,
            bitDepth: bitDepth,
            colorMode: colorMode,
            hdrMode: hdrMode,
            isVRR: readBoolean(object, "isVRR") ?? false,
            isPreferred: false
        )
    }

    private func readValue(_ object: NSObject, _ key: String) -> Any? {
        let direct = NSSelectorFromString(key)
        let boolGetter = NSSelectorFromString("is\(key.prefix(1).uppercased())\(key.dropFirst())")
        guard object.responds(to: direct) || object.responds(to: boolGetter) else {
            return nil
        }
        return object.value(forKey: key)
    }

    private func readNumber(_ object: NSObject, _ key: String) -> NSNumber? {
        readValue(object, key) as? NSNumber
    }

    private func readBoolean(_ object: NSObject, _ key: String) -> Bool? {
        guard let value = readValue(object, key) else { return nil }
        if let boolVal = value as? Bool { return boolVal }
        if let numVal = value as? NSNumber { return numVal.boolValue }
        return nil
    }

    private func readString(_ object: NSObject, _ key: String) -> String? {
        guard let value = readValue(object, key) else { return nil }
        if let strVal = value as? String { return strVal }
        if let numVal = value as? NSNumber { return numVal.stringValue }
        return nil
    }
}
