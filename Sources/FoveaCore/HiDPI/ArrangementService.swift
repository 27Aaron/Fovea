import Foundation
import CoreGraphics
import os.log

public enum ArrangementMath {
    public struct DisplayOriginEntry: Equatable, Sendable {
        public let displayID: CGDirectDisplayID
        public let isMain: Bool
        public let originX: Int
        public let originY: Int

        public init(displayID: CGDirectDisplayID, isMain: Bool, originX: Int, originY: Int) {
            self.displayID = displayID
            self.isMain = isMain
            self.originX = originX
            self.originY = originY
        }
    }

    public struct TargetOrigin: Equatable, Sendable {
        public let displayID: CGDirectDisplayID
        public let x: Int
        public let y: Int

        public init(displayID: CGDirectDisplayID, x: Int, y: Int) {
            self.displayID = displayID
            self.x = x
            self.y = y
        }
    }

    /// Translates all display origins by `-target.origin` so the target sits at `(0, 0)` without overlapping peers.
    public static func originsForMainDisplay(
        targetID: CGDirectDisplayID,
        displays: [DisplayOriginEntry]
    ) -> [TargetOrigin]? {
        guard let target = displays.first(where: { $0.displayID == targetID }),
              !target.isMain else {
            return nil
        }
        let dx = target.originX
        let dy = target.originY
        return displays.map { entry in
            TargetOrigin(
                displayID: entry.displayID,
                x: entry.originX - dx,
                y: entry.originY - dy
            )
        }
    }
}

/// Manages global display coordinate origins and main-display switching.
@MainActor
public final class ArrangementService {
    public static let shared = ArrangementService()

    private init() {}

    @discardableResult
    public func setAsMainDisplay(
        _ targetID: CGDirectDisplayID,
        among displays: [DisplayInfo]
    ) async -> Bool {
        let entries = displays.filter { !$0.isVirtual }.map { display -> ArrangementMath.DisplayOriginEntry in
            let bounds = CGDisplayBounds(display.displayID)
            return ArrangementMath.DisplayOriginEntry(
                displayID: display.displayID,
                isMain: CGHelpers.isMain(display.displayID),
                originX: Int(bounds.origin.x.rounded()),
                originY: Int(bounds.origin.y.rounded())
            )
        }
        guard let origins = ArrangementMath.originsForMainDisplay(
            targetID: targetID,
            displays: entries
        ) else {
            return false
        }
        let ok = await applyOrigins(origins)
        if ok {
            FoveaLog.display.notice("display \(targetID, privacy: .public): promoted to main display")
            DisplayManager.shared.refreshDisplays()
        }
        return ok
    }

    @discardableResult
    public func applyOrigins(_ origins: [ArrangementMath.TargetOrigin]) async -> Bool {
        guard !origins.isEmpty else { return false }
        return await CGHelpers.runWithTimeout(seconds: 10.0, fallback: false) {
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success,
                  let cfg = config else {
                return false
            }
            for target in origins {
                guard let x = Int32(exactly: target.x),
                      let y = Int32(exactly: target.y) else {
                    CGCancelDisplayConfiguration(cfg)
                    return false
                }
                CGConfigureDisplayOrigin(cfg, target.displayID, x, y)
            }
            return CGCompleteDisplayConfiguration(cfg, .permanently) == .success
        }
    }
}
