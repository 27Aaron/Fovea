import Foundation
import AppKit
import CoreGraphics
import IOKit
import IOKit.graphics
import CFoveaBridge

@MainActor
public final class HiDPIService {
    public static let shared = HiDPIService()

    private let overridesRoot: String
    private let owner: String?

    private static let scriptQueue = DispatchQueue(label: "com.fovea.app.privileged-command")
    private static var screenParametersObserver: NSObjectProtocol?
    private static let softReconnectDeadmanKey = "fovea.hidpi.softReconnectPendingID"
    private var isSoftReconnectInFlight = false

    public init(
        overridesRoot: String = HiDPIOverrideCommand.defaultOverridesRoot,
        owner: String? = HiDPIOverrideCommand.defaultOwner
    ) {
        self.overridesRoot = overridesRoot
        self.owner = owner
    }

    public static func wire(displayManager: DisplayManager) {
        MirroredModeService.shared.recoverStrandedMirrors()
        recoverDeadmanSoftReconnectIfNeeded()

        displayManager.shouldExcludeDisplay = { displayID in
            MirroredModeService.isMirrorVirtual(displayID)
        }
        displayManager.isVirtualDisplay = { displayID in
            VirtualDisplayService.isFoveaVirtualDisplay(displayID)
        }
        displayManager.onPopulateHiDPIState = { [weak displayManager] display in
            Task { @MainActor in
                await ResolutionService.shared.refreshModes(for: display)
                await MirroredModeService.shared.reapplySaved(for: display)
                DisplayColorModeService.shared.refreshColorModes(for: display)
                DitherService.shared.refreshDithering(for: display, among: displayManager?.displays)
                _ = await DisplayColorModeService.shared.restoreProtectedModeIfNeeded(for: display)
            }
        }
        let liveDisplaysProvider: @MainActor () -> [DisplayInfo] = { [weak displayManager] in
            displayManager?.displays ?? []
        }

        if let existingObserver = screenParametersObserver {
            NotificationCenter.default.removeObserver(existingObserver)
            screenParametersObserver = nil
        }
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                DisplayColorModeService.shared.scheduleProtectedRestore(
                    using: liveDisplaysProvider,
                    delays: [0.4, 1.5]
                )
                DitherService.shared.scheduleReapply(
                    using: liveDisplaysProvider,
                    delays: [0.4, 1.5]
                )
            }
        }

        displayManager.onTopologyChanged = { [weak displayManager] online in
            if displayManager?.isWakeTopologyFrozen != true {
                MirroredModeService.shared.reconcile(online: online)
            }
            DisplayColorModeService.shared.scheduleProtectedRestore(
                using: liveDisplaysProvider,
                delays: [0.5, 1.5, 3.0, 5.0]
            )
            DitherService.shared.scheduleReapply(
                using: liveDisplaysProvider,
                delays: [1.0, 3.0]
            )
        }
        displayManager.onDisplaysWillSleep = { displays in
            ResolutionService.shared.snapshotModes(for: displays)
        }
        displayManager.onDisplaysDidWake = { displays in
            Task { @MainActor in
                await ResolutionService.shared.restoreModesAfterWake(for: displays)
                ResolutionService.shared.scheduleMultiPassWakeRestore(using: liveDisplaysProvider)
                DitherService.shared.scheduleReapply(
                    using: liveDisplaysProvider,
                    delays: [0.5, 2.5]
                )
            }
        }
        displayManager.onWillTerminate = {
            if let obs = screenParametersObserver {
                NotificationCenter.default.removeObserver(obs)
                screenParametersObserver = nil
            }
            MirroredModeService.shared.teardownAll()
        }
    }

    public static func wireDefaultDisplayManager() {
        wire(displayManager: .shared)
    }

    /// `false` on Apple A-series chips that cap HiDPI backing stores at panel resolution.
    public nonisolated static let smoothScalingSupported: Bool = {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else {
            return true
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else {
            return true
        }
        let brand = String(bytes: buffer.prefix { $0 != 0 }, encoding: .utf8) ?? ""
        return !brand.hasPrefix("Apple A")
    }()

    public func isHiDPIEnabled(vendor: UInt32, product: UInt32) -> Bool {
        guard vendor != 0, product != 0 else { return false }
        let url = HiDPIOverrideCommand.overrideFileURL(vendor: vendor, product: product, root: overridesRoot)
        guard let data = try? Data(contentsOf: url),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let modes = dict["scale-resolutions"] as? [Data] else {
            return false
        }
        return !modes.isEmpty
    }

    /// Order-independent.
    public func overridePlistMatches(vendor: UInt32, product: UInt32, scaledModes: [Data]) -> Bool {
        guard vendor != 0, product != 0 else { return false }
        let url = HiDPIOverrideCommand.overrideFileURL(vendor: vendor, product: product, root: overridesRoot)
        guard let data = try? Data(contentsOf: url),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let existing = dict["scale-resolutions"] as? [Data] else {
            return false
        }
        return Set(existing) == Set(scaledModes)
    }

    public func smoothScalingWouldPrompt(
        vendor: UInt32,
        product: UInt32,
        nativeWidth: Int,
        nativeHeight: Int
    ) -> Bool {
        let target = Self.generateSmoothScaledModes(nativeWidth: nativeWidth, nativeHeight: nativeHeight)
        guard !target.isEmpty else { return false }
        return !overridePlistMatches(vendor: vendor, product: product, scaledModes: target)
    }

    public nonisolated static func panelNativeResolution(
        nativeWidth: Int,
        nativeHeight: Int,
        rotation: DisplayRotation
    ) -> (width: Int, height: Int) {
        guard nativeWidth > 0, nativeHeight > 0 else { return (nativeWidth, nativeHeight) }
        if rotation == .degrees90 || rotation == .degrees270 {
            return (width: nativeHeight, height: nativeWidth)
        }
        return (width: nativeWidth, height: nativeHeight)
    }

    /// Returns `nil` on success or an error message.
    public func enableSmoothScaling(for display: DisplayInfo, softReconnect shouldReconnect: Bool = false) async -> String? {
        guard !display.isBuiltin else {
            return FoveaL10n.tr("hidpi.error.builtin", default: "内置显示器无需安装 HiDPI 配置")
        }
        let rawW = display.nativeWidth > 0 ? display.nativeWidth : (display.currentMode?.pixelWidth ?? 0)
        let rawH = display.nativeHeight > 0 ? display.nativeHeight : (display.currentMode?.pixelHeight ?? 0)
        let panel = Self.panelNativeResolution(nativeWidth: rawW, nativeHeight: rawH, rotation: display.rotation)
        guard panel.width > 0, panel.height > 0 else {
            return FoveaL10n.tr("hidpi.error.no_native_res", default: "无法读取原生分辨率")
        }

        let err = await enableSmoothScaling(
            vendor: display.vendorID,
            product: display.productID,
            nativeWidth: panel.width,
            nativeHeight: panel.height
        )
        if let err {
            return err
        }

        display.isHiDPIOverrideEnabled = isHiDPIEnabled(vendor: display.vendorID, product: display.productID)
        if shouldReconnect {
            _ = await softReconnect(display: display)
        } else {
            ResolutionService.shared.scheduleRefreshModes(for: display)
        }
        return nil
    }

    /// Skips admin auth when the on-disk plist already matches; returns `nil` on success or an error message.
    public func enableSmoothScaling(
        vendor: UInt32,
        product: UInt32,
        nativeWidth: Int,
        nativeHeight: Int
    ) async -> String? {
        let target = Self.generateSmoothScaledModes(nativeWidth: nativeWidth, nativeHeight: nativeHeight)
        guard !target.isEmpty else {
            return FoveaL10n.tr("hidpi.error.no_modes", default: "无法生成有效的 HiDPI 档位")
        }

        if overridePlistMatches(vendor: vendor, product: product, scaledModes: target) {
            triggerDisplayReenumeration(vendor: vendor, product: product)
            return nil
        }

        let script: String
        do {
            script = try HiDPIOverrideCommand.install(
                vendor: vendor,
                product: product,
                scaledModes: target,
                root: overridesRoot,
                owner: owner
            )
        } catch {
            return FoveaL10n.trFormat("hidpi.error.install_script", default: "生成配置脚本失败：%@", error.localizedDescription)
        }

        if let err = await executePrivilegedCommand(script) {
            return err
        }

        triggerDisplayReenumeration(vendor: vendor, product: product)
        return nil
    }

    /// Removes `scale-resolutions` for `display`, preserving unrelated keys; returns `nil` on success or an error message.
    public func disableHiDPI(for display: DisplayInfo, softReconnect shouldReconnect: Bool = false) async -> String? {
        let err = await disableHiDPI(vendor: display.vendorID, product: display.productID)
        if let err {
            return err
        }
        display.isHiDPIOverrideEnabled = isHiDPIEnabled(vendor: display.vendorID, product: display.productID)
        if shouldReconnect && !display.isBuiltin {
            _ = await softReconnect(display: display)
        } else {
            ResolutionService.shared.scheduleRefreshModes(for: display)
        }
        return nil
    }

    public func disableHiDPI(vendor: UInt32, product: UInt32) async -> String? {
        guard isHiDPIEnabled(vendor: vendor, product: product) else { return nil }
        let script: String
        do {
            script = try HiDPIOverrideCommand.remove(
                vendor: vendor,
                product: product,
                root: overridesRoot,
                owner: owner
            )
        } catch {
            return FoveaL10n.trFormat("hidpi.error.remove_script", default: "生成移除脚本失败：%@", error.localizedDescription)
        }

        if let err = await executePrivilegedCommand(script) {
            return err
        }

        triggerDisplayReenumeration(vendor: vendor, product: product)
        return nil
    }

    private func executePrivilegedCommand(_ shellCommand: String) async -> String? {
        let escaped = HiDPIOverrideCommand.appleScriptLiteral(shellCommand)
        let suppressToken = PanelDismissSuppressor.shared.beginSuppression()
        defer {
            PanelDismissSuppressor.shared.endSuppression(suppressToken, lingerNanoseconds: 500_000_000)
        }

        return await withCheckedContinuation { continuation in
            Self.scriptQueue.async {
                let source = "do shell script \"\(escaped)\" with administrator privileges"
                guard let appleScript = NSAppleScript(source: source) else {
                    continuation.resume(returning: FoveaL10n.tr("hidpi.error.auth_script", default: "无法创建管理员授权脚本"))
                    return
                }
                var errorDict: NSDictionary?
                _ = appleScript.executeAndReturnError(&errorDict)
                guard let errorDict else {
                    continuation.resume(returning: nil)
                    return
                }
                let errorNumber = (errorDict[NSAppleScript.errorNumber] as? NSNumber)?.intValue
                let message = (errorDict[NSAppleScript.errorMessage] as? String) ?? FoveaL10n.tr("hidpi.error.unknown", default: "未知错误")
                if errorNumber == -128 || message.localizedCaseInsensitiveContains("cancel") {
                    continuation.resume(returning: FoveaL10n.tr("hidpi.error.auth_cancelled", default: "已取消管理员授权"))
                } else {
                    continuation.resume(returning: FoveaL10n.trFormat("hidpi.error.auth_failed", default: "管理员授权失败：%@", message))
                }
            }
        }
    }

    public func triggerDisplayReenumeration(vendor: UInt32, product: UInt32) {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IODisplayConnect"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }

            guard let info = IODisplayCreateInfoDictionary(
                service,
                IOOptionBits(kIODisplayOnlyPreferredName)
            )?.takeRetainedValue() as NSDictionary? else {
                continue
            }

            guard let serviceVendor = Self.readUInt32(from: info, key: "DisplayVendorID"),
                  let serviceProduct = Self.readUInt32(from: info, key: "DisplayProductID"),
                  serviceVendor == vendor,
                  serviceProduct == product else {
                continue
            }

            let probeStatus = IOServiceRequestProbe(service, 0)
            FoveaLog.hidpi.info("IOServiceRequestProbe(vendor=\(vendor, privacy: .public), product=\(product, privacy: .public)) -> \(probeStatus, privacy: .public)")
        }
    }

    private static func recoverDeadmanSoftReconnectIfNeeded() {
        let pending = UserDefaults.standard.integer(forKey: softReconnectDeadmanKey)
        guard pending > 0 else { return }
        UserDefaults.standard.removeObject(forKey: softReconnectDeadmanKey)
        let displayID = CGDirectDisplayID(pending)
        guard !CGHelpers.isActive(displayID) else { return }
        FoveaLog.hidpi.notice("Dead-man marker detected for display \(displayID, privacy: .public); re-enabling")
        Task { @MainActor in
            _ = await configureDisplayEnabled(displayID, enabled: true)
            DisplayManager.shared.refreshDisplays()
        }
    }

    @discardableResult
    public func softReconnect(display: DisplayInfo) async -> Bool {
        guard !display.isBuiltin, !display.isVirtual else { return false }
        let savedMode = display.currentMode
        let ok = await softReconnect(displayID: display.displayID)
        if ok {
            await ResolutionService.shared.refreshModes(for: display)
            if let savedMode {
                let sameSize = display.availableModes.filter {
                    !$0.isVirtualMirrorStop
                        && $0.width == savedMode.width
                        && $0.height == savedMode.height
                }
                let sameScale = sameSize.filter { $0.isHiDPI == savedMode.isHiDPI }
                let pool = sameScale.isEmpty ? sameSize : sameScale
                if let match = pool.min(by: { abs($0.refreshRate - savedMode.refreshRate) < abs($1.refreshRate - savedMode.refreshRate) }),
                   display.currentMode?.id != match.id {
                    _ = await ResolutionService.shared.applyMode(match, to: display)
                }
            }
        }
        return ok
    }

    @discardableResult
    public func softReconnect(displayID: CGDirectDisplayID) async -> Bool {
        guard !isSoftReconnectInFlight else {
            FoveaLog.hidpi.notice("Skipping concurrent soft-reconnect for display \(displayID, privacy: .public)")
            return false
        }
        guard displayID != kCGNullDirectDisplay,
              !CGHelpers.isBuiltin(displayID) else {
            return false
        }

        isSoftReconnectInFlight = true
        defer { isSoftReconnectInFlight = false }

        let suppressToken = PanelDismissSuppressor.shared.beginSuppression()
        defer {
            PanelDismissSuppressor.shared.endSuppression(suppressToken, lingerNanoseconds: 1_000_000_000)
        }

        DisplayPowerService.shared.setTopologyBusy(true)
        defer { DisplayPowerService.shared.setTopologyBusy(false) }

        // Keep a temporary virtual display alive so disabling the sole active display does not trigger clamshell sleep.
        var tempShield: CGVirtualDisplay?
        let active = CGHelpers.activeDisplays()
        if active.count <= 1 {
            let shieldSpec = VirtualDisplaySpec(
                name: "Fovea Reconnect Shield",
                maxPixelsWide: 1280,
                maxPixelsHigh: 720,
                sizeInMillimeters: CGSize(width: 300, height: 170),
                productID: 0x5644_FFFE,
                serialNumber: VirtualDisplayService.standaloneSerialMarker,
                hiDPI: false,
                modes: [VirtualDisplaySpec.ModeSpec(width: 1280, height: 720, refreshRate: 60)]
            )
            tempShield = await VirtualDisplayService.shared.createVirtualDisplay(spec: shieldSpec)
            guard tempShield != nil else {
                FoveaLog.hidpi.notice("Skipping single-display soft-reconnect for display \(displayID, privacy: .public): virtual shield unavailable")
                return false
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        defer {
            _ = tempShield
            tempShield = nil
        }

        // Hold DDC queues across disable/re-enable to avoid WindowServer deadlocking behind an Apple Silicon I2C call.
        let releaseDDC = await DDCService.shared.hold()
        defer { releaseDDC() }

        UserDefaults.standard.set(Int(displayID), forKey: Self.softReconnectDeadmanKey)
        defer { UserDefaults.standard.removeObject(forKey: Self.softReconnectDeadmanKey) }

        let disabled = await Self.configureDisplayEnabled(displayID, enabled: false)
        guard disabled else {
            FoveaLog.hidpi.info("Soft-reconnect disable step unavailable or failed for display \(displayID, privacy: .public)")
            return false
        }

        try? await Task.sleep(nanoseconds: 450_000_000)

        // Pre-arm the reconfiguration waiter before enabling so the CoreGraphics notification is not missed.
        let reconfigWaitTask = Task {
            await DisplayReconfigWaiter.shared.next(
                for: displayID,
                matching: [.enabledFlag, .addFlag, .setModeFlag],
                timeout: 2.0
            )
        }

        var reenabled = await Self.configureDisplayEnabled(displayID, enabled: true)
        if !reenabled {
            try? await Task.sleep(nanoseconds: 500_000_000)
            reenabled = await Self.configureDisplayEnabled(displayID, enabled: true)
        }

        if reenabled {
            _ = await reconfigWaitTask.value
            FoveaLog.hidpi.info("Soft-reconnect completed for display \(displayID, privacy: .public)")
        } else {
            reconfigWaitTask.cancel()
            FoveaLog.hidpi.error("Soft-reconnect re-enable failed for display \(displayID, privacy: .public)")
        }
        return reenabled
    }

    /// Encodes `(backingWidth, backingHeight)` as an 8-byte big-endian `scale-resolutions` entry.
    public nonisolated static func encodeScaledMode(backingWidth: Int, backingHeight: Int) -> Data {
        let w = UInt32(max(0, backingWidth))
        let h = UInt32(max(0, backingHeight))
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = UInt8((w >> 24) & 0xFF)
        bytes[1] = UInt8((w >> 16) & 0xFF)
        bytes[2] = UInt8((w >> 8) & 0xFF)
        bytes[3] = UInt8(w & 0xFF)
        bytes[4] = UInt8((h >> 24) & 0xFF)
        bytes[5] = UInt8((h >> 16) & 0xFF)
        bytes[6] = UInt8((h >> 8) & 0xFF)
        bytes[7] = UInt8(h & 0xFF)
        return Data(bytes)
    }

    public nonisolated static func decodeScaledMode(_ data: Data) -> (backingWidth: Int, backingHeight: Int)? {
        guard data.count == 8 else { return nil }
        let start = data.startIndex
        let w = (UInt32(data[start]) << 24)
            | (UInt32(data[start + 1]) << 16)
            | (UInt32(data[start + 2]) << 8)
            | UInt32(data[start + 3])
        let h = (UInt32(data[start + 4]) << 24)
            | (UInt32(data[start + 5]) << 16)
            | (UInt32(data[start + 6]) << 8)
            | UInt32(data[start + 7])
        return (Int(w), Int(h))
    }

    public nonisolated static func generateSmoothScaledModes(
        nativeWidth: Int,
        nativeHeight: Int,
        minScale: Double = 0.5
    ) -> [Data] {
        smoothScaledLogicalSizes(
            nativeWidth: nativeWidth,
            nativeHeight: nativeHeight,
            minScale: minScale
        ).map { size in
            encodeScaledMode(backingWidth: size.width * 2, backingHeight: size.height * 2)
        }
    }

    public nonisolated static func smoothScaledLogicalSizes(
        nativeWidth: Int,
        nativeHeight: Int,
        minScale: Double = 0.5
    ) -> [LogicalResolution] {
        guard nativeWidth > 0, nativeHeight > 0 else { return [] }
        let clampedMinScale = min(1.0, max(0.25, minScale))
        let aspect = Double(nativeWidth) / Double(nativeHeight)
        let minWidth = max(800, Int((Double(nativeWidth) * clampedMinScale).rounded()))
        // Cap logical width at 8192 so 2x backing stays within the 16384px limit.
        let maxLogicalWidth = min(nativeWidth, 8_192)

        var byWidth: [Int: Int] = [:]

        if maxLogicalWidth >= 800, nativeHeight >= 600, nativeHeight <= 8_192 {
            byWidth[maxLogicalWidth] = Int((Double(maxLogicalWidth) / aspect).rounded())
        }

        var w = maxLogicalWidth - (maxLogicalWidth % 16 == 0 ? 16 : (maxLogicalWidth % 16))
        if w == maxLogicalWidth { w -= 16 }
        while w >= minWidth {
            let h = Int((Double(w) / aspect).rounded())
            if w >= 800, h >= 600, h <= 8_192 {
                byWidth[w] = h
            }
            w -= 16
        }

        for candidate in canonicalErgonomicStops {
            guard candidate.width <= maxLogicalWidth,
                  candidate.width >= minWidth,
                  candidate.width >= 800,
                  candidate.height >= 600,
                  candidate.height <= 8_192 else {
                continue
            }
            let candidateAspect = Double(candidate.width) / Double(candidate.height)
            guard abs(candidateAspect - aspect) / aspect < 0.015 else { continue }
            if byWidth[candidate.width] == nil {
                byWidth[candidate.width] = Int((Double(candidate.width) / aspect).rounded())
            }
        }

        return byWidth.keys
            .sorted(by: >)
            .compactMap { width in
                guard let height = byWidth[width] else { return nil }
                return LogicalResolution(width: width, height: height)
            }
    }

    private nonisolated static let canonicalErgonomicStops: [LogicalResolution] = [
        LogicalResolution(width: 3840, height: 2160),
        LogicalResolution(width: 3360, height: 1890),
        LogicalResolution(width: 3200, height: 1800),
        LogicalResolution(width: 3008, height: 1692),
        LogicalResolution(width: 2560, height: 1440),
        LogicalResolution(width: 2304, height: 1296),
        LogicalResolution(width: 2048, height: 1152),
        LogicalResolution(width: 1920, height: 1080),
        LogicalResolution(width: 1600, height: 900),
        LogicalResolution(width: 1440, height: 810),
        LogicalResolution(width: 1280, height: 720),
        LogicalResolution(width: 2560, height: 1600),
        LogicalResolution(width: 2304, height: 1440),
        LogicalResolution(width: 1920, height: 1200),
        LogicalResolution(width: 1680, height: 1050),
        LogicalResolution(width: 1440, height: 900),
        LogicalResolution(width: 1280, height: 800),
        LogicalResolution(width: 5120, height: 2160),
        LogicalResolution(width: 3840, height: 1620),
        LogicalResolution(width: 3440, height: 1440),
        LogicalResolution(width: 3008, height: 1260),
        LogicalResolution(width: 2560, height: 1080),
        LogicalResolution(width: 2560, height: 1072),
        LogicalResolution(width: 2288, height: 958),
        LogicalResolution(width: 2048, height: 858),
        LogicalResolution(width: 1920, height: 804),
        LogicalResolution(width: 1720, height: 720),
        LogicalResolution(width: 5120, height: 1440),
        LogicalResolution(width: 3840, height: 1080),
        LogicalResolution(width: 3200, height: 900),
        LogicalResolution(width: 2560, height: 720)
    ]

    private static func readUInt32(from dict: NSDictionary, key: String) -> UInt32? {
        if let value = dict[key] as? UInt32 {
            return value
        }
        if let value = dict[key] as? NSNumber {
            return value.uint32Value
        }
        if let value = dict[key] as? Int {
            return UInt32(bitPattern: Int32(truncatingIfNeeded: value))
        }
        return nil
    }

    private static func configureDisplayEnabled(_ displayID: CGDirectDisplayID, enabled: Bool) async -> Bool {
        await CGHelpers.runWithTimeout(seconds: 6, fallback: false) {
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
                return false
            }
            let status = FoveaSLSConfigureDisplayEnabled(cfg, displayID, enabled)
            guard status == .success else {
                CGCancelDisplayConfiguration(cfg)
                return false
            }
            return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
        }
    }
}
