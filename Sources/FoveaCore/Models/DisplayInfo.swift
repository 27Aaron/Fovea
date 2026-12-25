import Foundation
import CoreGraphics

/// Property mutations notify registered observers and post `.foveaDisplayStateDidChange`.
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

    public var isMain: Bool {
        didSet { if oldValue != isMain { emitChange() } }
    }

    public var rotation: DisplayRotation {
        didSet { if oldValue != rotation { emitChange() } }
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

    private var _maxBrightness: Int
    /// Clamped to `100...200`; exceeds `100` only while Extra Brightness (EDR boost) is active.
    public var maxBrightness: Int {
        get { _maxBrightness }
        set {
            let clamped = min(200, max(100, newValue))
            guard clamped != _maxBrightness else { return }
            _maxBrightness = clamped
            if _brightness > clamped {
                _brightness = clamped
            }
            emitChange()
        }
    }

    private var _brightness: Int
    /// Clamped to `0...maxBrightness`.
    public var brightness: Int {
        get { _brightness }
        set {
            let clamped = min(_maxBrightness, max(0, newValue))
            guard clamped != _brightness else { return }
            _brightness = clamped
            emitChange()
        }
    }

    private var _softwareDimmingFactor: Double
    /// Clamped to `0.1...1.0`; `1.0` disables software dimming.
    public var softwareDimmingFactor: Double {
        get { _softwareDimmingFactor }
        set {
            guard newValue.isFinite else { return }
            let clamped = min(1.0, max(0.1, newValue))
            guard abs(clamped - _softwareDimmingFactor) > 0.0001 else { return }
            _softwareDimmingFactor = clamped
            emitChange()
        }
    }

    public var brightnessControlMode: BrightnessControlMode {
        didSet { if oldValue != brightnessControlMode { emitChange() } }
    }

    private var _volume: Int
    /// Clamped to `0...100`.
    public var volume: Int {
        get { _volume }
        set {
            let clamped = min(100, max(0, newValue))
            guard clamped != _volume else { return }
            _volume = clamped
            emitChange()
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

    public var brightnessSoftwareForcedByUser: Bool {
        didSet { if oldValue != brightnessSoftwareForcedByUser { emitChange() } }
    }

    public var hdrSupported: Bool {
        didSet { if oldValue != hdrSupported { emitChange() } }
    }

    public var isHDREnabled: Bool {
        didSet { if oldValue != isHDREnabled { emitChange() } }
    }

    public var extraBrightnessEligible: Bool {
        didSet { if oldValue != extraBrightnessEligible { emitChange() } }
    }

    public var isExtraBrightnessEnabled: Bool {
        didSet { if oldValue != isExtraBrightnessEnabled { emitChange() } }
    }

    public var nominalMaxNits: Double? {
        didSet { if oldValue != nominalMaxNits { emitChange() } }
    }

    public var nominalMaxFrameAverageNits: Double? {
        didSet { if oldValue != nominalMaxFrameAverageNits { emitChange() } }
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

    public var availableColorProfiles: [ICCProfile] {
        didSet { if oldValue != availableColorProfiles { emitChange() } }
    }

    public var currentColorProfileURL: URL? {
        didSet { if oldValue != currentColorProfileURL { emitChange() } }
    }

    public var availableReferencePresets: [DisplayReferencePreset] {
        didSet { if oldValue != availableReferencePresets { emitChange() } }
    }

    public var activeReferencePresetIndex: Int? {
        didSet { if oldValue != activeReferencePresetIndex { emitChange() } }
    }

    /// `nil` when the display exposes no dithering control.
    public var gpuDitheringEnabled: Bool? {
        didSet { if oldValue != gpuDitheringEnabled { emitChange() } }
    }

    /// Position tag across non-virtual displays with distinct bounds.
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
        isMain: Bool = false,
        rotation: DisplayRotation = .standard,
        isAppleNativeDisplay: Bool = false,
        nativeWidth: Int = 0,
        nativeHeight: Int = 0,
        currentMode: DisplayMode? = nil,
        availableModes: [DisplayMode] = [],
        brightness: Int = 50,
        maxBrightness: Int = 100,
        softwareDimmingFactor: Double = 1.0,
        brightnessControlMode: BrightnessControlMode = .software,
        volume: Int = 50,
        isMuted: Bool = false,
        volumeSupported: Bool = false,
        volumeForced: Bool = false,
        volumeDisabled: Bool = false,
        ddcSupported: Bool = false,
        ddcDisabledByUser: Bool = false,
        brightnessSoftwareForcedByUser: Bool = false,
        hdrSupported: Bool = false,
        isHDREnabled: Bool = false,
        extraBrightnessEligible: Bool = false,
        isExtraBrightnessEnabled: Bool = false,
        nominalMaxNits: Double? = nil,
        nominalMaxFrameAverageNits: Double? = nil,
        currentInputSource: DDCInputSource? = nil,
        supportedInputSources: [DDCInputSource] = DDCInputSource.standardSources,
        isHiDPIOverrideEnabled: Bool = false,
        isVirtualHiDPIMirrorActive: Bool = false,
        colorModeSnapshot: DisplayColorModeSnapshot? = nil,
        isColorModeProtected: Bool = false,
        availableColorProfiles: [ICCProfile] = [],
        currentColorProfileURL: URL? = nil,
        availableReferencePresets: [DisplayReferencePreset] = [],
        activeReferencePresetIndex: Int? = nil,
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
        self.isMain = isMain
        self.rotation = rotation
        self.isAppleNativeDisplay = isAppleNativeDisplay
        self.nativeWidth = nativeWidth
        self.nativeHeight = nativeHeight
        self.currentMode = currentMode
        self.availableModes = availableModes
        let clampedMax = min(200, max(100, maxBrightness))
        self._maxBrightness = clampedMax
        self._brightness = min(clampedMax, max(0, brightness))
        self._softwareDimmingFactor = softwareDimmingFactor.isFinite
            ? min(1.0, max(0.1, softwareDimmingFactor))
            : 1.0
        self.brightnessControlMode = brightnessControlMode
        self._volume = min(100, max(0, volume))
        self.isMuted = isMuted
        self.volumeSupported = volumeSupported
        self.volumeForced = volumeForced
        self.volumeDisabled = volumeDisabled
        self.ddcSupported = ddcSupported
        self.ddcDisabledByUser = ddcDisabledByUser
        self.brightnessSoftwareForcedByUser = brightnessSoftwareForcedByUser
        self.hdrSupported = hdrSupported
        self.isHDREnabled = isHDREnabled
        self.extraBrightnessEligible = extraBrightnessEligible
        self.isExtraBrightnessEnabled = isExtraBrightnessEnabled
        self.nominalMaxNits = nominalMaxNits
        self.nominalMaxFrameAverageNits = nominalMaxFrameAverageNits
        self.currentInputSource = currentInputSource
        self.supportedInputSources = supportedInputSources
        self.isHiDPIOverrideEnabled = isHiDPIOverrideEnabled
        self.isVirtualHiDPIMirrorActive = isVirtualHiDPIMirrorActive
        self.colorModeSnapshot = colorModeSnapshot
        self.isColorModeProtected = isColorModeProtected
        self.availableColorProfiles = availableColorProfiles
        self.currentColorProfileURL = currentColorProfileURL
        self.availableReferencePresets = availableReferencePresets
        self.activeReferencePresetIndex = activeReferencePresetIndex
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
