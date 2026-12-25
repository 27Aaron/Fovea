import Foundation
import CoreGraphics
@preconcurrency import ColorSync

public struct ICCProfile: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path.path }
    public let name: String
    public let path: URL
    public let colorSpaceType: String
    public let deviceClass: String

    /// Restricts assignment to RGB monitor (`mntr`) and working-space (`spac`) profiles to prevent WindowServer crashes.
    public var isDisplayProfile: Bool {
        colorSpaceType == "RGB" && (deviceClass == "mntr" || deviceClass == "spac")
    }

    public init(name: String, path: URL, colorSpaceType: String, deviceClass: String) {
        self.name = name
        self.path = path
        self.colorSpaceType = colorSpaceType
        self.deviceClass = deviceClass
    }
}

/// Enumerates and assigns display-safe ColorSync ICC profiles.
public final class ColorProfileService: @unchecked Sendable {
    public static let shared = ColorProfileService()

    private init() {}

    public func enumerateProfiles(for displayUUID: String) async -> [ICCProfile] {
        await Task.detached(priority: .utility) {
            var profiles: [ICCProfile] = []
            let searchURLs: [URL] = [
                URL(fileURLWithPath: "/Library/ColorSync/Profiles"),
                URL(fileURLWithPath: "/System/Library/ColorSync/Profiles"),
                URL(fileURLWithPath: NSHomeDirectory())
                    .appendingPathComponent("Library/ColorSync/Profiles")
            ]

            var seenPaths = Set<URL>()
            let fm = FileManager.default

            for dir in searchURLs {
                guard let enumerator = fm.enumerator(
                    at: dir,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                while let url = enumerator.nextObject() as? URL {
                    guard !seenPaths.contains(url) else { continue }
                    let ext = url.pathExtension.lowercased()
                    guard ext == "icc" || ext == "icm" else { continue }
                    seenPaths.insert(url)
                    if let profile = Self.makeProfile(from: url) {
                        profiles.append(profile)
                    }
                }
            }

            return profiles
                .filter { $0.isDisplayProfile }
                .filter { profile in
                    let path = profile.path.path
                    guard path.contains("/ColorSync/Profiles/Displays/") else { return true }
                    return path.range(of: displayUUID, options: .caseInsensitive) != nil
                }
                .sorted {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
        }.value
    }

    public static func makeProfile(from url: URL) -> ICCProfile? {
        guard let rawProfile = ColorSyncProfileCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let profile = rawProfile.takeRetainedValue()
        let name: String
        if let rawDesc = ColorSyncProfileCopyDescriptionString(profile) {
            name = rawDesc.takeRetainedValue() as String
        } else {
            name = url.deletingPathExtension().lastPathComponent
        }
        let headerData = ColorSyncProfileCopyHeader(profile)?.takeRetainedValue() as Data?
        let sigs: (deviceClass: String, colorSpace: String) = headerData.map {
            parseHeaderSignatures(from: $0)
        } ?? (deviceClass: "", colorSpace: "")
        return ICCProfile(
            name: name,
            path: url,
            colorSpaceType: friendlyColorSpace(sigs.colorSpace),
            deviceClass: sigs.deviceClass
        )
    }

    /// Parses host-endian 4CC device-class (bytes 12..15) and data-color-space (bytes 16..19) from an ICC header.
    public static func parseHeaderSignatures(from data: Data) -> (deviceClass: String, colorSpace: String) {
        guard data.count >= 20 else { return ("", "") }

        func readFourCC(_ range: Range<Int>) -> String {
            let bytes = Array([UInt8](data[range]).reversed())
            guard bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }),
                  let text = String(bytes: bytes, encoding: .ascii) else {
                return ""
            }
            return text.trimmingCharacters(in: .whitespaces)
        }

        return (readFourCC(12..<16), readFourCC(16..<20))
    }

    public static func friendlyColorSpace(_ signature: String) -> String {
        switch signature {
        case "RGB": return "RGB"
        case "CMYK": return "CMYK"
        case "GRAY": return "Gray"
        case "Lab": return "Lab"
        case "XYZ": return "XYZ"
        default: return signature.isEmpty ? "Unknown" : signature
        }
    }

    public func currentColorSpaceName(for displayID: CGDirectDisplayID) -> String {
        if let raw = ColorSyncProfileCreateWithDisplayID(displayID) {
            let profile = raw.takeRetainedValue()
            if let rawDesc = ColorSyncProfileCopyDescriptionString(profile) {
                let desc = rawDesc.takeRetainedValue() as String
                if !desc.isEmpty { return desc }
            }
        }
        let colorSpace = CGDisplayCopyColorSpace(displayID)
        return (colorSpace.name as String?) ?? "Unknown"
    }

    public func currentProfileURL(for displayID: CGDirectDisplayID) -> URL? {
        guard let rawUUID = CGDisplayCreateUUIDFromDisplayID(displayID) else { return nil }
        let uuid = rawUUID.takeRetainedValue()

        guard let deviceClass = kColorSyncDisplayDeviceClass?.takeUnretainedValue(),
              let profileIDKey = kColorSyncDeviceDefaultProfileID?.takeUnretainedValue() else {
            return nil
        }

        guard let rawInfo = ColorSyncDeviceCopyDeviceInfo(deviceClass, uuid) else { return nil }
        let info = rawInfo.takeRetainedValue() as NSDictionary

        let factoryProfiles = info["FactoryProfiles"] as? NSDictionary
        guard let activeMode = factoryProfiles?[profileIDKey] else { return nil }

        if let customProfiles = info["CustomProfiles"] as? NSDictionary,
           let value = customProfiles[activeMode] {
            if let url = value as? NSURL { return url as URL }
            if let str = value as? String { return URL(string: str) }
        }

        if let modeDict = factoryProfiles?[activeMode] as? NSDictionary,
           let value = modeDict["DeviceProfileURL"] {
            if let url = value as? NSURL { return url as URL }
            if let str = value as? String { return URL(string: str) }
        }

        return nil
    }

    @discardableResult
    public func setProfile(_ profile: ICCProfile, for displayID: CGDirectDisplayID) -> Bool {
        guard profile.isDisplayProfile else { return false }
        guard let rawUUID = CGDisplayCreateUUIDFromDisplayID(displayID) else { return false }
        let uuid = rawUUID.takeRetainedValue()

        guard let deviceClass = kColorSyncDisplayDeviceClass?.takeUnretainedValue(),
              let profileIDKey = kColorSyncDeviceDefaultProfileID?.takeUnretainedValue() else {
            return false
        }

        let profileInfo: NSDictionary = [profileIDKey: profile.path as NSURL]
        return ColorSyncDeviceSetCustomProfiles(deviceClass, uuid, profileInfo as CFDictionary)
    }
}
