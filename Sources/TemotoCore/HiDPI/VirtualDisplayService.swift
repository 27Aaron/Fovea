import Foundation
import CoreGraphics
import CTemotoBridge

public struct VirtualDisplaySpec: Sendable {
    public struct ModeSpec: Equatable, Hashable, Sendable {
        public let width: UInt32
        public let height: UInt32
        public let refreshRate: Double

        public init(width: UInt32, height: UInt32, refreshRate: Double) {
            self.width = width
            self.height = height
            self.refreshRate = refreshRate
        }
    }

    public let name: String
    public let maxPixelsWide: UInt32
    public let maxPixelsHigh: UInt32
    public let sizeInMillimeters: CGSize
    public let productID: UInt32
    public let serialNumber: UInt32
    public let hiDPI: Bool
    public let modes: [ModeSpec]

    public init(
        name: String,
        maxPixelsWide: UInt32,
        maxPixelsHigh: UInt32,
        sizeInMillimeters: CGSize,
        productID: UInt32,
        serialNumber: UInt32,
        hiDPI: Bool = true,
        modes: [ModeSpec]
    ) {
        self.name = name
        self.maxPixelsWide = maxPixelsWide
        self.maxPixelsHigh = maxPixelsHigh
        self.sizeInMillimeters = sizeInMillimeters
        self.productID = productID
        self.serialNumber = serialNumber
        self.hiDPI = hiDPI
        self.modes = modes
    }
}

public final class VirtualDisplayService: @unchecked Sendable {
    public static let shared = VirtualDisplayService()

    /// Non-zero vendor ID (`"TM"`) required by `CGVirtualDisplay` and used to identify Temoto virtual displays.
    public static let temotoVirtualVendorID: UInt32 = 0x544D

    /// `"TMMR"` serial marker for mirror virtual displays.
    public static let mirrorSerialMarker: UInt32 = 0x544D_4D52

    /// `"TMVD"` serial marker for standalone virtual displays.
    public static let standaloneSerialMarker: UInt32 = 0x544D_5644

    public static let defaultMirrorProductID: UInt32 = 0x544D

    private init() {}

    public static func isTemotoVirtualDisplay(_ displayID: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(displayID) == temotoVirtualVendorID
    }

    public static func isTemotoMirrorVirtualDisplay(_ displayID: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(displayID) == temotoVirtualVendorID
            && CGDisplaySerialNumber(displayID) == mirrorSerialMarker
    }

    public static func derivedProductID(vendorID: UInt32, productID: UInt32, serialNumber: UInt32) -> UInt32 {
        let mixed = (vendorID ^ (productID &* 31) ^ (serialNumber &* 131)) & 0xFFFF_FFFF
        return mixed != 0 ? mixed : defaultMirrorProductID
    }

    @MainActor
    public func createVirtualDisplay(
        spec: VirtualDisplaySpec,
        onTerminate: (@Sendable () -> Void)? = nil
    ) async -> CGVirtualDisplay? {
        guard !spec.modes.isEmpty,
              spec.maxPixelsWide > 0,
              spec.maxPixelsHigh > 0 else {
            TemotoLog.virtualDisplay.error("Refusing virtual display creation with empty modes or zero pixel bounds")
            return nil
        }

        let suppressToken = PanelDismissSuppressor.shared.beginSuppression()
        defer {
            PanelDismissSuppressor.shared.endSuppression(suppressToken, lingerNanoseconds: 1_500_000_000)
        }

        let productID = spec.productID != 0 ? spec.productID : Self.defaultMirrorProductID
        let serial = spec.serialNumber != 0 ? spec.serialNumber : Self.mirrorSerialMarker

        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = DispatchQueue(label: "com.temoto.virtual-display.\(productID)")
        descriptor.name = spec.name
        descriptor.maxPixelsWide = spec.maxPixelsWide
        descriptor.maxPixelsHigh = spec.maxPixelsHigh
        descriptor.sizeInMillimeters = spec.sizeInMillimeters
        descriptor.vendorID = Self.temotoVirtualVendorID
        descriptor.productID = productID
        descriptor.serialNum = serial
        descriptor.serialNumber = serial
        // Assign sRGB primaries so ColorSync builds a valid display color space.
        descriptor.redPrimary = CGPoint(x: 0.64, y: 0.33)
        descriptor.greenPrimary = CGPoint(x: 0.30, y: 0.60)
        descriptor.bluePrimary = CGPoint(x: 0.15, y: 0.06)
        descriptor.whitePoint = CGPoint(x: 0.3127, y: 0.3290)
        if let onTerminate {
            descriptor.terminationHandler = { _, _ in
                onTerminate()
            }
        }

        let settings = buildSettings(hiDPI: spec.hiDPI, modes: spec.modes)

        guard let virtualDisplay = CGVirtualDisplay(descriptor: descriptor) else {
            TemotoLog.virtualDisplay.error("CGVirtualDisplay(descriptor:) returned nil for \(spec.name, privacy: .public)")
            return nil
        }

        let vdBox = UncheckedSendableBox(virtualDisplay)
        let settingsBox = UncheckedSendableBox(settings)

        let applied = await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            vdBox.value.apply(settingsBox.value)
        }

        guard applied, virtualDisplay.displayID != kCGNullDirectDisplay else {
            TemotoLog.virtualDisplay.error(
                "CGVirtualDisplay applySettings failed (applied=\(applied, privacy: .public), id=\(virtualDisplay.displayID, privacy: .public), modes=\(spec.modes.count, privacy: .public))"
            )
            return nil
        }

        TemotoLog.virtualDisplay.info(
            "Virtual display \(virtualDisplay.displayID, privacy: .public) online (\(spec.name, privacy: .public), \(spec.modes.count, privacy: .public) modes, hiDPI=\(spec.hiDPI, privacy: .public))"
        )
        return virtualDisplay
    }

    public func applySettings(
        to virtualDisplay: CGVirtualDisplay,
        hiDPI: Bool = true,
        modes: [VirtualDisplaySpec.ModeSpec]
    ) async -> Bool {
        guard !modes.isEmpty else { return false }
        let settings = buildSettings(hiDPI: hiDPI, modes: modes)
        let vdBox = UncheckedSendableBox(virtualDisplay)
        let settingsBox = UncheckedSendableBox(settings)
        return await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            vdBox.value.apply(settingsBox.value)
        }
    }

    private func buildSettings(
        hiDPI: Bool,
        modes: [VirtualDisplaySpec.ModeSpec]
    ) -> CGVirtualDisplaySettings {
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = hiDPI ? 1 : 0
        settings.rotation = 0
        settings.modes = modes.map {
            CGVirtualDisplayMode(width: $0.width, height: $0.height, refreshRate: $0.refreshRate)
        }
        return settings
    }
}
