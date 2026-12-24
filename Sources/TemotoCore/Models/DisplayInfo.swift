import Foundation
import CoreGraphics

/// Property mutations notify registered observers and post `.temotoDisplayStateDidChange`.
@MainActor
public final class DisplayInfo: Identifiable {
    public enum BrightnessControlMode: String, Codable, Equatable, Sendable {
        case native
        case ddc
        case software
    }

    public let displayID: CGDirectDisplayID
    public nonisolated var id: CGDirectDisplayID { displayID }
    public let displayUUID: String
    public let vendorID: UInt32
    public let productID: UInt32
    public let serialNumber: UInt32
    public let isBuiltin: Bool
    public let isVirtual: Bool

    public var name: String {
        didSet { if oldValue != name { emitChange() } }
    }

    public var isMirrored: Bool {
        didSet { if oldValue != isMirrored { emitChange() } }
    }

    public var isAppleNativeDisplay: Bool {
        didSet { if oldValue != isAppleNativeDisplay { emitChange() } }
    }

    public var nativeWidth: Int {
        didSet { if oldValue != nativeWidth { emitChange() } }
    }

    public var nativeHeight: Int {
        didSet { if oldValue != nativeHeight { emitChange() } }
    }

    public var currentMode: DisplayMode? {
        didSet { if oldValue != currentMode { emitChange() } }
    }

    public var availableModes: [DisplayMode] {
        didSet { if oldValue != availableModes { emitChange() } }
    }

    /// Clamped to `0...100`.
    public var brightness: Int {
        didSet {
            let clamped = min(100, max(0, brightness))
            if brightness != clamped {
                brightness = clamped
                return
            }
            if oldValue != brightness { emitChange() }
        }
    }

    /// Clamped to `0.1...1.0`; `1.0` disables software dimming.
    public var softwareDimmingFactor: Double {
        didSet {
            let clamped = min(1.0, max(0.1, softwareDimmingFactor))
            if abs(softwareDimmingFactor - clamped) > 0.0001 {
                softwareDimmingFactor = clamped
                return
            }
            if abs(oldValue - softwareDimmingFactor) > 0.0001 { emitChange() }
        }
    }

    public var brightnessControlMode: BrightnessControlMode {
        didSet { if oldValue != brightnessControlMode { emitChange() } }
    }

    /// Clamped to `0...100`.
    public var volume: Int {
        didSet {
            let clamped = min(100, max(0, volume))
            if volume != clamped {
                volume = clamped
                return
            }
            if oldValue != volume { emitChange() }
        }
    }

    public var isMuted: Bool {
        didSet { if oldValue != isMuted { emitChange() } }
    }

    public var volumeSupported: Bool {
        didSet { if oldValue != volumeSupported { emitChange() } }
    }

    public var volumeForced: Bool {
        didSet { if oldValue != volumeForced { emitChange() } }
    }

    public var volumeDisabled: Bool {
        didSet { if oldValue != volumeDisabled { emitChange() } }
    }

    public var ddcSupported: Bool {
        didSet { if oldValue != ddcSupported { emitChange() } }
    }

    public var ddcDisabledByUser: Bool {
        didSet { if oldValue != ddcDisabledByUser { emitChange() } }
    }

    public var currentInputSource: DDCInputSource? {
        didSet { if oldValue != currentInputSource { emitChange() } }
    }

    public var supportedInputSources: [DDCInputSource] {
        didSet { if oldValue != supportedInputSources { emitChange() } }
    }

    public var isHiDPIOverrideEnabled: Bool {
        didSet { if oldValue != isHiDPIOverrideEnabled { emitChange() } }
    }

    public var isVirtualHiDPIMirrorActive: Bool {
        didSet { if oldValue != isVirtualHiDPIMirrorActive { emitChange() } }
    }

    public var colorModeSnapshot: DisplayColorModeSnapshot? {
        didSet { if oldValue != colorModeSnapshot { emitChange() } }
    }

    public var isColorModeProtected: Bool {
        didSet { if oldValue != isColorModeProtected { emitChange() } }
    }

    /// `nil` when the display exposes no dithering control.
    public var gpuDitheringEnabled: Bool? {
        didSet { if oldValue != gpuDitheringEnabled { emitChange() } }
    }

    /// Relative spatial position tag when multiple external displays have distinct bounds (e.g. left/right/top/bottom).
    public var spatialTag: String? {
        didSet { if oldValue != spatialTag { emitChange() } }
    }

    private let notificationCenter: NotificationCenter
    private var observers: [UUID: @MainActor (DisplayInfo) -> Void] = [:]
    private var batchDepth = 0
    private var hasPendingChange = false

    public init(
        displayID: CGDirectDisplayID,
        displayUUID: String,
        name: String,
        vendorID: UInt32,
        productID: UInt32,
        serialNumber: UInt32 = 0,
        isBuiltin: Bool,
        isVirtual: Bool = false,
        isMirrored: Bool = false,
        isAppleNativeDisplay: Bool = false,
        nativeWidth: Int = 0,
        nativeHeight: Int = 0,
        currentMode: DisplayMode? = nil,
        availableModes: [DisplayMode] = [],
        brightness: Int = 50,
        softwareDimmingFactor: Double = 1.0,
        brightnessControlMode: BrightnessControlMode = .software,
        volume: Int = 50,
        isMuted: Bool = false,
        volumeSupported: Bool = false,
        volumeForced: Bool = false,
        volumeDisabled: Bool = false,
        ddcSupported: Bool = false,
        ddcDisabledByUser: Bool = false,
        currentInputSource: DDCInputSource? = nil,
        supportedInputSources: [DDCInputSource] = DDCInputSource.standardSources,
        isHiDPIOverrideEnabled: Bool = false,
        isVirtualHiDPIMirrorActive: Bool = false,
        colorModeSnapshot: DisplayColorModeSnapshot? = nil,
        isColorModeProtected: Bool = false,
        gpuDitheringEnabled: Bool? = nil,
        spatialTag: String? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        self.displayID = displayID
        self.displayUUID = displayUUID
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.isBuiltin = isBuiltin
        self.isVirtual = isVirtual
        self.isMirrored = isMirrored
        self.isAppleNativeDisplay = isAppleNativeDisplay
        self.nativeWidth = nativeWidth
        self.nativeHeight = nativeHeight
        self.currentMode = currentMode
        self.availableModes = availableModes
        self.brightness = min(100, max(0, brightness))
        self.softwareDimmingFactor = min(1.0, max(0.1, softwareDimmingFactor))
        self.brightnessControlMode = brightnessControlMode
        self.volume = min(100, max(0, volume))
        self.isMuted = isMuted
        self.volumeSupported = volumeSupported
        self.volumeForced = volumeForced
        self.volumeDisabled = volumeDisabled
        self.ddcSupported = ddcSupported
        self.ddcDisabledByUser = ddcDisabledByUser
        self.currentInputSource = currentInputSource
        self.supportedInputSources = supportedInputSources
        self.isHiDPIOverrideEnabled = isHiDPIOverrideEnabled
        self.isVirtualHiDPIMirrorActive = isVirtualHiDPIMirrorActive
        self.colorModeSnapshot = colorModeSnapshot
        self.isColorModeProtected = isColorModeProtected
        self.gpuDitheringEnabled = gpuDitheringEnabled
        self.spatialTag = spatialTag
        self.notificationCenter = notificationCenter
    }

    @discardableResult
    public func addObserver(_ handler: @escaping @MainActor (DisplayInfo) -> Void) -> UUID {
        let token = UUID()
        observers[token] = handler
        return token
    }

    public func removeObserver(_ token: UUID) {
        observers.removeValue(forKey: token)
    }

    /// Coalesces multiple mutations into a single change notification.
    public func performBatchUpdate(_ updates: (DisplayInfo) -> Void) {
        batchDepth += 1
        updates(self)
        batchDepth -= 1
        if batchDepth == 0 && hasPendingChange {
            hasPendingChange = false
            broadcastChange()
        }
    }

    public func notifyStateChanged() {
        emitChange()
    }

    private func emitChange() {
        if batchDepth > 0 {
            hasPendingChange = true
            return
        }
        broadcastChange()
    }

    private func broadcastChange() {
        for handler in observers.values {
            handler(self)
        }
        DisplayNotifications.postDisplayStateDidChange(
            displayID: displayID,
            displayUUID: displayUUID,
            object: self,
            center: notificationCenter
        )
    }
}
