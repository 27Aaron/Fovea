import Foundation
import CoreGraphics

public struct DisplayFrame: Equatable, Hashable, Sendable {
    public let id: CGDirectDisplayID
    public let originX: Int32
    public let originY: Int32
    public let width: Int32
    public let height: Int32

    public init(id: CGDirectDisplayID, originX: Int32, originY: Int32, width: Int32, height: Int32) {
        self.id = id
        self.originX = originX
        self.originY = originY
        self.width = width
        self.height = height
    }

    public var minX: Int32 { originX }
    public var maxX: Int32 { originX &+ width }
    public var minY: Int32 { originY }
    public var maxY: Int32 { originY &+ height }
    public var midX: Double { Double(originX) + Double(width) / 2.0 }
    public var midY: Double { Double(originY) + Double(height) / 2.0 }
    public var isMain: Bool { originX == 0 && originY == 0 }
}

public enum DisplayArrangementMath {
    private static let edgeTolerance: Int32 = 2

    public static func captureActiveFrames(excluding excludedIDs: Set<CGDirectDisplayID> = []) -> [DisplayFrame] {
        CGHelpers.activeDisplays().compactMap { id in
            guard !excludedIDs.contains(id),
                  CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else {
                return nil
            }
            let bounds = CGDisplayBounds(id)
            let w = Int32(bounds.size.width.rounded())
            let h = Int32(bounds.size.height.rounded())
            guard w > 0, h > 0 else { return nil }
            return DisplayFrame(
                id: id,
                originX: Int32(bounds.origin.x.rounded()),
                originY: Int32(bounds.origin.y.rounded()),
                width: w,
                height: h
            )
        }
    }

    /// Computes display origins that preserve relative alignment and main-display status when `targetID` is replaced by `newID`.
    public static func computeOriginsForReplacement(
        replacing targetID: CGDirectDisplayID,
        with newID: CGDirectDisplayID,
        newSize: (width: Int32, height: Int32),
        currentFrames: [DisplayFrame]
    ) -> [(id: CGDirectDisplayID, x: Int32, y: Int32)] {
        guard newSize.width > 0, newSize.height > 0,
              let target = currentFrames.first(where: { $0.id == targetID }) else {
            return []
        }

        let others = currentFrames.filter { $0.id != targetID && $0.id != newID }
        var result: [(id: CGDirectDisplayID, x: Int32, y: Int32)] = []

        if target.isMain {
            result.append((id: newID, x: 0, y: 0))
            let newMain = DisplayFrame(id: newID, originX: 0, originY: 0, width: newSize.width, height: newSize.height)

            var placedByID: [CGDirectDisplayID: (x: Int32, y: Int32)] = [:]
            var unplaced: [DisplayFrame] = []
            var frontier: [(old: DisplayFrame, dx: Int32, dy: Int32)] = []

            for other in others {
                let vOverlap = spanOverlap(other.minY, other.maxY, target.minY, target.maxY)
                let hOverlap = spanOverlap(other.minX, other.maxX, target.minX, target.maxX)

                if abs(other.minX - target.maxX) <= edgeTolerance && vOverlap > 0 {
                    let newX = newSize.width
                    let newY = alignAgainstResizedAnchor(
                        otherStart: other.minY,
                        otherSize: other.height,
                        oldAnchorStart: target.minY,
                        oldAnchorSize: target.height,
                        newAnchorStart: 0,
                        newAnchorSize: newSize.height
                    )
                    placedByID[other.id] = (newX, newY)
                    frontier.append((other, newX - other.originX, newY - other.originY))
                } else if abs(other.maxX - target.minX) <= edgeTolerance && vOverlap > 0 {
                    let newX = -other.width
                    let newY = alignAgainstResizedAnchor(
                        otherStart: other.minY,
                        otherSize: other.height,
                        oldAnchorStart: target.minY,
                        oldAnchorSize: target.height,
                        newAnchorStart: 0,
                        newAnchorSize: newSize.height
                    )
                    placedByID[other.id] = (newX, newY)
                    frontier.append((other, newX - other.originX, newY - other.originY))
                } else if abs(other.minY - target.maxY) <= edgeTolerance && hOverlap > 0 {
                    let newY = newSize.height
                    let newX = alignAgainstResizedAnchor(
                        otherStart: other.minX,
                        otherSize: other.width,
                        oldAnchorStart: target.minX,
                        oldAnchorSize: target.width,
                        newAnchorStart: 0,
                        newAnchorSize: newSize.width
                    )
                    placedByID[other.id] = (newX, newY)
                    frontier.append((other, newX - other.originX, newY - other.originY))
                } else if abs(other.maxY - target.minY) <= edgeTolerance && hOverlap > 0 {
                    let newY = -other.height
                    let newX = alignAgainstResizedAnchor(
                        otherStart: other.minX,
                        otherSize: other.width,
                        oldAnchorStart: target.minX,
                        oldAnchorSize: target.width,
                        newAnchorStart: 0,
                        newAnchorSize: newSize.width
                    )
                    placedByID[other.id] = (newX, newY)
                    frontier.append((other, newX - other.originX, newY - other.originY))
                } else {
                    unplaced.append(other)
                }
            }

            // Propagate shifts transitively across chained external displays (e.g. Main | B | C).
            while !frontier.isEmpty && !unplaced.isEmpty {
                let current = frontier.removeFirst()
                var remaining: [DisplayFrame] = []
                for candidate in unplaced {
                    let vOverlap = spanOverlap(candidate.minY, candidate.maxY, current.old.minY, current.old.maxY)
                    let hOverlap = spanOverlap(candidate.minX, candidate.maxX, current.old.minX, current.old.maxX)
                    let touchesH = (abs(candidate.minX - current.old.maxX) <= edgeTolerance
                        || abs(candidate.maxX - current.old.minX) <= edgeTolerance) && vOverlap > 0
                    let touchesV = (abs(candidate.minY - current.old.maxY) <= edgeTolerance
                        || abs(candidate.maxY - current.old.minY) <= edgeTolerance) && hOverlap > 0
                    if touchesH || touchesV {
                        let newX = candidate.originX + current.dx
                        let newY = candidate.originY + current.dy
                        placedByID[candidate.id] = (newX, newY)
                        frontier.append((candidate, current.dx, current.dy))
                    } else {
                        remaining.append(candidate)
                    }
                }
                unplaced = remaining
            }

            for other in unplaced {
                if rectsOverlap(other, newMain) {
                    let dx = other.midX - target.midX
                    let dy = other.midY - target.midY
                    if abs(dx) >= abs(dy) {
                        placedByID[other.id] = (other.originX + (dx >= 0 ? (newSize.width - target.width) : 0), other.originY)
                    } else {
                        placedByID[other.id] = (other.originX, other.originY + (dy >= 0 ? (newSize.height - target.height) : 0))
                    }
                } else {
                    placedByID[other.id] = (other.originX, other.originY)
                }
            }

            for other in others {
                if let pos = placedByID[other.id] {
                    result.append((id: other.id, x: pos.x, y: pos.y))
                }
            }
            return result
        }

        enum Adjacency {
            case leftOf
            case rightOf
            case above
            case below
        }

        struct NeighborMatch {
            let frame: DisplayFrame
            let adjacency: Adjacency
            let overlap: Int32
        }

        var matches: [NeighborMatch] = []
        for other in others {
            let vOverlap = spanOverlap(target.minY, target.maxY, other.minY, other.maxY)
            let hOverlap = spanOverlap(target.minX, target.maxX, other.minX, other.maxX)

            if abs(target.maxX - other.minX) <= edgeTolerance && vOverlap > 0 {
                matches.append(NeighborMatch(frame: other, adjacency: .leftOf, overlap: vOverlap))
            } else if abs(target.minX - other.maxX) <= edgeTolerance && vOverlap > 0 {
                matches.append(NeighborMatch(frame: other, adjacency: .rightOf, overlap: vOverlap))
            } else if abs(target.maxY - other.minY) <= edgeTolerance && hOverlap > 0 {
                matches.append(NeighborMatch(frame: other, adjacency: .above, overlap: hOverlap))
            } else if abs(target.minY - other.maxY) <= edgeTolerance && hOverlap > 0 {
                matches.append(NeighborMatch(frame: other, adjacency: .below, overlap: hOverlap))
            }
        }

        let primaryNeighbor = matches.max { lhs, rhs in
            if lhs.frame.isMain != rhs.frame.isMain { return !lhs.frame.isMain }
            return lhs.overlap < rhs.overlap
        }

        let newX: Int32
        let newY: Int32
        if let neighbor = primaryNeighbor {
            switch neighbor.adjacency {
            case .leftOf:
                newX = neighbor.frame.minX - newSize.width
                newY = alignResizedSecondary(
                    oldStart: target.minY,
                    oldSize: target.height,
                    newSize: newSize.height,
                    neighborStart: neighbor.frame.minY,
                    neighborSize: neighbor.frame.height
                )
            case .rightOf:
                newX = neighbor.frame.maxX
                newY = alignResizedSecondary(
                    oldStart: target.minY,
                    oldSize: target.height,
                    newSize: newSize.height,
                    neighborStart: neighbor.frame.minY,
                    neighborSize: neighbor.frame.height
                )
            case .above:
                newY = neighbor.frame.minY - newSize.height
                newX = alignResizedSecondary(
                    oldStart: target.minX,
                    oldSize: target.width,
                    newSize: newSize.width,
                    neighborStart: neighbor.frame.minX,
                    neighborSize: neighbor.frame.width
                )
            case .below:
                newY = neighbor.frame.maxY
                newX = alignResizedSecondary(
                    oldStart: target.minX,
                    oldSize: target.width,
                    newSize: newSize.width,
                    neighborStart: neighbor.frame.minX,
                    neighborSize: neighbor.frame.width
                )
            }
        } else {
            newX = Int32((target.midX - Double(newSize.width) / 2.0).rounded())
            newY = Int32((target.midY - Double(newSize.height) / 2.0).rounded())
        }

        // Emit the (0, 0) main display first so CoreGraphics anchors global coordinates on it.
        for other in others where other.isMain {
            result.append((id: other.id, x: other.originX, y: other.originY))
        }
        result.append((id: newID, x: newX, y: newY))
        for other in others where !other.isMain {
            result.append((id: other.id, x: other.originX, y: other.originY))
        }
        return result
    }

    private static func spanOverlap(_ aMin: Int32, _ aMax: Int32, _ bMin: Int32, _ bMax: Int32) -> Int32 {
        max(0, min(aMax, bMax) - max(aMin, bMin))
    }

    private static func rectsOverlap(_ a: DisplayFrame, _ b: DisplayFrame) -> Bool {
        spanOverlap(a.minX, a.maxX, b.minX, b.maxX) > 0
            && spanOverlap(a.minY, a.maxY, b.minY, b.maxY) > 0
    }

    private static func alignResizedSecondary(
        oldStart: Int32,
        oldSize: Int32,
        newSize: Int32,
        neighborStart: Int32,
        neighborSize: Int32
    ) -> Int32 {
        if abs(oldStart - neighborStart) <= edgeTolerance {
            return neighborStart
        }
        if abs((oldStart + oldSize) - (neighborStart + neighborSize)) <= edgeTolerance {
            return neighborStart + neighborSize - newSize
        }
        let oldMid = Double(oldStart) + Double(oldSize) / 2.0
        let centered = Int32((oldMid - Double(newSize) / 2.0).rounded())
        return clampToOverlap(centered, size: newSize, anchorStart: neighborStart, anchorSize: neighborSize)
    }

    private static func alignAgainstResizedAnchor(
        otherStart: Int32,
        otherSize: Int32,
        oldAnchorStart: Int32,
        oldAnchorSize: Int32,
        newAnchorStart: Int32,
        newAnchorSize: Int32
    ) -> Int32 {
        if abs(otherStart - oldAnchorStart) <= edgeTolerance {
            return newAnchorStart
        }
        if abs((otherStart + otherSize) - (oldAnchorStart + oldAnchorSize)) <= edgeTolerance {
            return newAnchorStart + newAnchorSize - otherSize
        }
        let oldOffset = (Double(otherStart) + Double(otherSize) / 2.0)
            - (Double(oldAnchorStart) + Double(oldAnchorSize) / 2.0)
        let newAnchorMid = Double(newAnchorStart) + Double(newAnchorSize) / 2.0
        let shifted = Int32((newAnchorMid + oldOffset - Double(otherSize) / 2.0).rounded())
        return clampToOverlap(shifted, size: otherSize, anchorStart: newAnchorStart, anchorSize: newAnchorSize)
    }

    private static func clampToOverlap(
        _ pos: Int32,
        size: Int32,
        anchorStart: Int32,
        anchorSize: Int32
    ) -> Int32 {
        let minOverlap = min(Int32(16), min(size, anchorSize))
        let minPos = anchorStart - size + minOverlap
        let maxPos = anchorStart + anchorSize - minOverlap
        guard minPos <= maxPos else { return pos }
        return max(minPos, min(maxPos, pos))
    }
}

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

    /// Mirrors `target` onto `source` (`source` drives the logical mode and backing store), applying `origins` in the same transaction.
    @discardableResult
    public func enableMirror(
        source: CGDirectDisplayID,
        target: CGDirectDisplayID,
        origins: [(id: CGDirectDisplayID, x: Int32, y: Int32)] = []
    ) async -> Bool {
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
            for entry in origins {
                guard CGConfigureDisplayOrigin(cfg, entry.id, entry.x, entry.y) == .success else {
                    CGCancelDisplayConfiguration(cfg)
                    return false
                }
            }
            // CGCompleteDisplayConfiguration invalidates `cfg` on return regardless of status.
            return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
        }
    }

    @discardableResult
    public func disableMirror(
        displayID: CGDirectDisplayID,
        origins: [(id: CGDirectDisplayID, x: Int32, y: Int32)] = []
    ) async -> Bool {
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
            for entry in origins {
                guard CGConfigureDisplayOrigin(cfg, entry.id, entry.x, entry.y) == .success else {
                    CGCancelDisplayConfiguration(cfg)
                    return false
                }
            }
            // CGCompleteDisplayConfiguration invalidates `cfg` on return regardless of status.
            return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
        }
    }

    @discardableResult
    public func applyOrigins(
        _ origins: [(id: CGDirectDisplayID, x: Int32, y: Int32)],
        persistence: CGConfigureOption = .forSession
    ) async -> Bool {
        guard !origins.isEmpty else { return true }

        return await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
                return false
            }
            for entry in origins {
                guard CGConfigureDisplayOrigin(cfg, entry.id, entry.x, entry.y) == .success else {
                    CGCancelDisplayConfiguration(cfg)
                    return false
                }
            }
            // CGCompleteDisplayConfiguration invalidates `cfg` on return regardless of status.
            return CGCompleteDisplayConfiguration(cfg, persistence) == .success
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
