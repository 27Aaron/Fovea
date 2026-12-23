import Foundation
import CoreGraphics

public final class MirrorService: @unchecked Sendable {
    public static let shared = MirrorService()

    private init() {}

    public func mirrorSource(for displayID: CGDirectDisplayID) -> CGDirectDisplayID? {
        let source = CGDisplayMirrorsDisplay(displayID)
        guard source != kCGNullDirectDisplay else { return nil }
        return source
    }

    public func mirrorTargets(of sourceID: CGDirectDisplayID) -> [CGDirectDisplayID] {
        CGHelpers.onlineDisplays().filter {
            $0 != sourceID && CGDisplayMirrorsDisplay($0) == sourceID
        }
    }

    public func primaryMirrorTarget(of sourceID: CGDirectDisplayID) -> CGDirectDisplayID? {
        mirrorTargets(of: sourceID).first
    }

    /// Mirrors `target` onto `source` (`source` drives the logical mode and backing store).
    @discardableResult
    public func enableMirror(source: CGDirectDisplayID, target: CGDirectDisplayID) async -> Bool {
        guard source != kCGNullDirectDisplay,
              target != kCGNullDirectDisplay,
              source != target else {
            return false
        }

        return await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
                return false
            }
            let configureStatus = CGConfigureDisplayMirrorOfDisplay(cfg, target, source)
            guard configureStatus == .success else {
                CGCancelDisplayConfiguration(cfg)
                return false
            }
            // CGCompleteDisplayConfiguration invalidates `cfg` on return regardless of status.
            return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
        }
    }

    @discardableResult
    public func disableMirror(displayID: CGDirectDisplayID) async -> Bool {
        guard displayID != kCGNullDirectDisplay else { return false }

        return await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
                return false
            }
            let configureStatus = CGConfigureDisplayMirrorOfDisplay(cfg, displayID, kCGNullDirectDisplay)
            guard configureStatus == .success else {
                CGCancelDisplayConfiguration(cfg)
                return false
            }
            // CGCompleteDisplayConfiguration invalidates `cfg` on return regardless of status.
            return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
        }
    }

    /// Synchronous unmirror for `applicationWillTerminate` teardown.
    @discardableResult
    public func disableMirrorSync(displayID: CGDirectDisplayID) -> Bool {
        guard displayID != kCGNullDirectDisplay else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
            return false
        }
        let configureStatus = CGConfigureDisplayMirrorOfDisplay(cfg, displayID, kCGNullDirectDisplay)
        guard configureStatus == .success else {
            CGCancelDisplayConfiguration(cfg)
            return false
        }
        // CGCompleteDisplayConfiguration invalidates `cfg` on return regardless of status.
        return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
    }
}
