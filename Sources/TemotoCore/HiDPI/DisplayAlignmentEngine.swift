import Foundation
import CoreGraphics

public enum AlignmentEdge: String, CaseIterable, Sendable {
    case left
    case right
    case top
    case bottom

    public var opposite: AlignmentEdge {
        switch self {
        case .left: return .right
        case .right: return .left
        case .top: return .bottom
        case .bottom: return .top
        }
    }

    public var isVertical: Bool {
        self == .left || self == .right
    }

    public var isHorizontal: Bool {
        self == .top || self == .bottom
    }
}

public enum QuickAlignMode: Sendable {
    case leading
    case center
    case trailing
}

public struct AlignedDisplaySnapshot: Identifiable, Equatable, Sendable {
    public var id: CGDirectDisplayID { displayID }
    public let displayID: CGDirectDisplayID
    public let name: String
    public var frame: DisplayFrame
    public let physicalSizeMM: CGSize

    public var isMain: Bool {
        frame.originX == 0 && frame.originY == 0
    }

    public init(
        displayID: CGDirectDisplayID,
        name: String,
        frame: DisplayFrame,
        physicalSizeMM: CGSize,
        rotationDegrees: Int = 0,
        manualDiagonalInches: Double? = nil
    ) {
        self.displayID = displayID
        self.name = name
        self.frame = frame
        self.physicalSizeMM = Self.orientedPhysicalSizeMM(
            rawSizeMM: physicalSizeMM,
            frame: frame,
            rotationDegrees: rotationDegrees,
            manualDiagonalInches: manualDiagonalInches
        )
    }

    /// Computes physical width and height in millimeters from a user-provided diagonal size and desktop aspect ratio.
    public static func physicalSizeMM(forDiagonalInches inches: Double, frame: DisplayFrame) -> CGSize? {
        guard inches.isFinite, inches >= 5.0, inches <= 120.0,
              frame.width > 0, frame.height > 0 else {
            return nil
        }
        let diagMM = inches * 25.4
        let w = Double(frame.width)
        let h = Double(frame.height)
        let aspectHypot = hypot(w, h)
        guard aspectHypot > 0 else { return nil }
        return CGSize(
            width: diagMM * (w / aspectHypot),
            height: diagMM * (h / aspectHypot)
        )
    }

    /// Includes real physical displays and extended Sidecar/AirPlay screens (`>= 320x240`), excluding virtual placeholders and DFR.
    public static func isWorkspaceCalibratable(
        isBuiltin: Bool,
        isVirtual: Bool,
        isAirPlay: Bool,
        frame: DisplayFrame
    ) -> Bool {
        if isBuiltin { return true }
        if !isVirtual && !isAirPlay { return true }
        return isAirPlay && !isVirtual && frame.width >= 320 && frame.height >= 240
    }

    /// Normalizes reported physical dimensions to match desktop orientation (swapping landscape EDID size for portrait displays).
    public static func orientedPhysicalSizeMM(
        rawSizeMM: CGSize,
        frame: DisplayFrame,
        rotationDegrees: Int = 0,
        manualDiagonalInches: Double? = nil
    ) -> CGSize {
        if let manualDiagonalInches,
           let overrideSize = physicalSizeMM(forDiagonalInches: manualDiagonalInches, frame: frame) {
            return overrideSize
        }
        let fallbackW = max(1.0, Double(frame.width) / 4.3)
        let fallbackH = max(1.0, Double(frame.height) / 4.3)
        let hasValidW = rawSizeMM.width > 1.0 && rawSizeMM.width.isFinite
        let hasValidH = rawSizeMM.height > 1.0 && rawSizeMM.height.isFinite
        var widthMM = hasValidW ? Double(rawSizeMM.width) : fallbackW
        var heightMM = hasValidH ? Double(rawSizeMM.height) : fallbackH

        let isPortrait: Bool
        if frame.width > 0 && frame.height > 0 && frame.width != frame.height {
            isPortrait = frame.width < frame.height
        } else {
            let norm = CGHelpers.normalizeRotation(Double(rotationDegrees))
            isPortrait = (norm == 90 || norm == 270)
        }

        if (isPortrait && widthMM > heightMM) || (!isPortrait && widthMM < heightMM) {
            swap(&widthMM, &heightMM)
        }
        return CGSize(width: widthMM, height: heightMM)
    }

    public var pointsPerMMX: Double {
        guard physicalSizeMM.width > 0 else { return 4.3 }
        return Double(frame.width) / Double(physicalSizeMM.width)
    }

    public var pointsPerMMY: Double {
        guard physicalSizeMM.height > 0 else { return 4.3 }
        return Double(frame.height) / Double(physicalSizeMM.height)
    }

    public func pointsPerMM(along edge: AlignmentEdge) -> Double {
        edge.isVertical ? pointsPerMMY : pointsPerMMX
    }
}

public struct DisplaySeam: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayA: CGDirectDisplayID
    public let edgeA: AlignmentEdge
    public let displayB: CGDirectDisplayID
    public let edgeB: AlignmentEdge
    public let isVerticalSeam: Bool
    public let seamCoordinate: Double
    public let passableRange: ClosedRange<Double>

    public init(
        displayA: CGDirectDisplayID,
        edgeA: AlignmentEdge,
        displayB: CGDirectDisplayID,
        edgeB: AlignmentEdge,
        isVerticalSeam: Bool,
        seamCoordinate: Double,
        passableRange: ClosedRange<Double>
    ) {
        let lo = min(displayA, displayB)
        let hi = max(displayA, displayB)
        self.id = "\(lo)-\(hi)-\(isVerticalSeam ? "v" : "h")"
        self.displayA = displayA
        self.edgeA = edgeA
        self.displayB = displayB
        self.edgeB = edgeB
        self.isVerticalSeam = isVerticalSeam
        self.seamCoordinate = seamCoordinate
        self.passableRange = passableRange
    }

    public func edge(for displayID: CGDirectDisplayID) -> AlignmentEdge? {
        if displayID == displayA { return edgeA }
        if displayID == displayB { return edgeB }
        return nil
    }

    public func partner(of displayID: CGDirectDisplayID) -> CGDirectDisplayID? {
        if displayID == displayA { return displayB }
        if displayID == displayB { return displayA }
        return nil
    }

    public func contains(_ displayID: CGDirectDisplayID) -> Bool {
        displayID == displayA || displayID == displayB
    }
}

public struct AlignmentPreviewResult: Equatable, Sendable {
    public let displays: [AlignedDisplaySnapshot]
    public let appliedDeltaPoints: Double
    public let appliedDeltaMM: Double
    public let snapLabel: String?

    public init(
        displays: [AlignedDisplaySnapshot],
        appliedDeltaPoints: Double,
        appliedDeltaMM: Double,
        snapLabel: String?
    ) {
        self.displays = displays
        self.appliedDeltaPoints = appliedDeltaPoints
        self.appliedDeltaMM = appliedDeltaMM
        self.snapLabel = snapLabel
    }
}

public enum DisplayAlignmentMath {
    public static func detectSeams(
        in displays: [AlignedDisplaySnapshot],
        tolerance: Double = 4.0
    ) -> [DisplaySeam] {
        guard displays.count >= 2 else { return [] }
        let mainID = displays.first(where: \.isMain)?.displayID
        var seams: [DisplaySeam] = []

        for i in 0..<(displays.count - 1) {
            let a = displays[i]
            for j in (i + 1)..<displays.count {
                let b = displays[j]

                let vLow = max(Double(a.frame.minY), Double(b.frame.minY))
                let vHigh = min(Double(a.frame.maxY), Double(b.frame.maxY))
                if vHigh > vLow {
                    if abs(Double(a.frame.maxX) - Double(b.frame.minX)) <= tolerance {
                        let coord = (Double(a.frame.maxX) + Double(b.frame.minX)) / 2.0
                        seams.append(DisplaySeam(
                            displayA: a.displayID,
                            edgeA: .right,
                            displayB: b.displayID,
                            edgeB: .left,
                            isVerticalSeam: true,
                            seamCoordinate: coord,
                            passableRange: vLow...vHigh
                        ))
                        continue
                    }
                    if abs(Double(b.frame.maxX) - Double(a.frame.minX)) <= tolerance {
                        let coord = (Double(b.frame.maxX) + Double(a.frame.minX)) / 2.0
                        seams.append(DisplaySeam(
                            displayA: b.displayID,
                            edgeA: .right,
                            displayB: a.displayID,
                            edgeB: .left,
                            isVerticalSeam: true,
                            seamCoordinate: coord,
                            passableRange: vLow...vHigh
                        ))
                        continue
                    }
                }

                let hLow = max(Double(a.frame.minX), Double(b.frame.minX))
                let hHigh = min(Double(a.frame.maxX), Double(b.frame.maxX))
                if hHigh > hLow {
                    if abs(Double(a.frame.maxY) - Double(b.frame.minY)) <= tolerance {
                        let coord = (Double(a.frame.maxY) + Double(b.frame.minY)) / 2.0
                        seams.append(DisplaySeam(
                            displayA: a.displayID,
                            edgeA: .bottom,
                            displayB: b.displayID,
                            edgeB: .top,
                            isVerticalSeam: false,
                            seamCoordinate: coord,
                            passableRange: hLow...hHigh
                        ))
                        continue
                    }
                    if abs(Double(b.frame.maxY) - Double(a.frame.minY)) <= tolerance {
                        let coord = (Double(b.frame.maxY) + Double(a.frame.minY)) / 2.0
                        seams.append(DisplaySeam(
                            displayA: b.displayID,
                            edgeA: .bottom,
                            displayB: a.displayID,
                            edgeB: .top,
                            isVerticalSeam: false,
                            seamCoordinate: coord,
                            passableRange: hLow...hHigh
                        ))
                    }
                }
            }
        }

        return seams.sorted { lhs, rhs in
            let lhsHasMain = mainID.map { lhs.contains($0) } ?? false
            let rhsHasMain = mainID.map { rhs.contains($0) } ?? false
            if lhsHasMain != rhsHasMain { return lhsHasMain }
            return lhs.id < rhs.id
        }
    }

    /// Previews dragging a display along `seam`, shifting the partner oppositely when the main `(0, 0)` display is dragged.
    public static func previewDrag(
        draggingDisplayID: CGDirectDisplayID,
        along seam: DisplaySeam,
        deltaPoints: Double,
        snapEnabled: Bool,
        snapThreshold: Double = 8.0,
        minOverlap: Double = 48.0,
        in displays: [AlignedDisplaySnapshot]
    ) -> AlignmentPreviewResult {
        guard let partnerID = seam.partner(of: draggingDisplayID),
              let draggedIndex = displays.firstIndex(where: { $0.displayID == draggingDisplayID }),
              let partnerIndex = displays.firstIndex(where: { $0.displayID == partnerID }) else {
            return AlignmentPreviewResult(
                displays: displays,
                appliedDeltaPoints: 0,
                appliedDeltaMM: 0,
                snapLabel: nil
            )
        }

        let dragged = displays[draggedIndex]
        let partner = displays[partnerIndex]
        let movingIndex = dragged.isMain ? partnerIndex : draggedIndex
        let anchor = dragged.isMain ? dragged : partner
        let moving = displays[movingIndex]
        let rawShift = dragged.isMain ? -deltaPoints : deltaPoints

        let anchorStart = seam.isVerticalSeam ? anchor.frame.minY : anchor.frame.minX
        let anchorSize = seam.isVerticalSeam ? anchor.frame.height : anchor.frame.width
        let movingStart = seam.isVerticalSeam ? moving.frame.minY : moving.frame.minX
        let movingSize = seam.isVerticalSeam ? moving.frame.height : moving.frame.width

        let effectiveOverlap = max(1.0, min(minOverlap, Double(min(anchorSize, movingSize))))
        let minStart = Double(anchorStart) - Double(movingSize) + effectiveOverlap
        let maxStart = Double(anchorStart + anchorSize) - effectiveOverlap
        let proposed = Double(movingStart) + rawShift
        let clamped = max(minStart, min(maxStart, proposed))

        var finalStart = Int32(clamped.rounded())
        var snapLabel: String?

        if snapEnabled, snapThreshold > 0 {
            let candidates: [(target: Double, label: String)] = [
                (Double(anchorStart), seam.isVerticalSeam ? "顶对齐" : "左对齐"),
                (Double(anchorStart) + (Double(anchorSize) - Double(movingSize)) / 2.0, "居中对齐"),
                (Double(anchorStart + anchorSize - movingSize), seam.isVerticalSeam ? "底对齐" : "右对齐")
            ]

            var best: (target: Double, label: String, distance: Double)?
            for item in candidates {
                guard item.target >= minStart - 0.5 && item.target <= maxStart + 0.5 else { continue }
                let dist = abs(clamped - item.target)
                if dist <= snapThreshold {
                    if best == nil || dist < best!.distance {
                        best = (item.target, item.label, dist)
                    }
                }
            }
            if let best {
                finalStart = Int32(best.target.rounded())
                snapLabel = best.label
            }
        }

        let actualMovingShift = Double(finalStart - movingStart)
        let appliedDeltaPoints = dragged.isMain ? -actualMovingShift : actualMovingShift
        let draggedEdge = seam.edge(for: draggingDisplayID) ?? (seam.isVerticalSeam ? .right : .bottom)
        let ppm = dragged.pointsPerMM(along: draggedEdge)
        let appliedDeltaMM = ppm > 0 ? appliedDeltaPoints / ppm : 0

        var updated = displays
        let oldFrame = updated[movingIndex].frame
        updated[movingIndex].frame = DisplayFrame(
            id: oldFrame.id,
            originX: seam.isVerticalSeam ? oldFrame.originX : finalStart,
            originY: seam.isVerticalSeam ? finalStart : oldFrame.originY,
            width: oldFrame.width,
            height: oldFrame.height
        )

        return AlignmentPreviewResult(
            displays: updated,
            appliedDeltaPoints: appliedDeltaPoints,
            appliedDeltaMM: appliedDeltaMM,
            snapLabel: snapLabel
        )
    }

    public static func quickAlign(
        seam: DisplaySeam,
        mode: QuickAlignMode,
        in displays: [AlignedDisplaySnapshot]
    ) -> [AlignedDisplaySnapshot] {
        guard let indexA = displays.firstIndex(where: { $0.displayID == seam.displayA }),
              let indexB = displays.firstIndex(where: { $0.displayID == seam.displayB }) else {
            return displays
        }

        let anchorIndex: Int
        let movingIndex: Int
        if displays[indexB].isMain && !displays[indexA].isMain {
            anchorIndex = indexB
            movingIndex = indexA
        } else {
            anchorIndex = indexA
            movingIndex = indexB
        }

        let anchor = displays[anchorIndex].frame
        let moving = displays[movingIndex].frame
        let anchorStart = seam.isVerticalSeam ? anchor.minY : anchor.minX
        let anchorSize = seam.isVerticalSeam ? anchor.height : anchor.width
        let movingSize = seam.isVerticalSeam ? moving.height : moving.width

        let newStart: Int32
        switch mode {
        case .leading:
            newStart = anchorStart
        case .center:
            newStart = Int32((Double(anchorStart) + (Double(anchorSize) - Double(movingSize)) / 2.0).rounded())
        case .trailing:
            newStart = anchorStart + anchorSize - movingSize
        }

        var updated = displays
        updated[movingIndex].frame = DisplayFrame(
            id: moving.id,
            originX: seam.isVerticalSeam ? moving.originX : newStart,
            originY: seam.isVerticalSeam ? newStart : moving.originY,
            width: moving.width,
            height: moving.height
        )
        return updated
    }

    public static func swapSides(
        seam: DisplaySeam,
        in displays: [AlignedDisplaySnapshot]
    ) -> [AlignedDisplaySnapshot] {
        guard let indexA = displays.firstIndex(where: { $0.displayID == seam.displayA }),
              let indexB = displays.firstIndex(where: { $0.displayID == seam.displayB }) else {
            return displays
        }

        var updated = displays
        let a = updated[indexA]
        let b = updated[indexB]

        if a.isMain || b.isMain {
            let anchorIndex = a.isMain ? indexA : indexB
            let movingIndex = a.isMain ? indexB : indexA
            let anchor = updated[anchorIndex].frame
            let moving = updated[movingIndex].frame

            if seam.isVerticalSeam {
                let wasLeft = moving.midX < anchor.midX
                let newX = wasLeft ? anchor.maxX : (anchor.minX - moving.width)
                updated[movingIndex].frame = DisplayFrame(
                    id: moving.id,
                    originX: newX,
                    originY: moving.originY,
                    width: moving.width,
                    height: moving.height
                )
            } else {
                let wasAbove = moving.midY < anchor.midY
                let newY = wasAbove ? anchor.maxY : (anchor.minY - moving.height)
                updated[movingIndex].frame = DisplayFrame(
                    id: moving.id,
                    originX: moving.originX,
                    originY: newY,
                    width: moving.width,
                    height: moving.height
                )
            }
            return updated
        }

        if seam.isVerticalSeam {
            let leftIndex = a.frame.midX <= b.frame.midX ? indexA : indexB
            let rightIndex = leftIndex == indexA ? indexB : indexA
            let leftFrame = updated[leftIndex].frame
            let rightFrame = updated[rightIndex].frame

            updated[rightIndex].frame = DisplayFrame(
                id: rightFrame.id,
                originX: leftFrame.originX,
                originY: rightFrame.originY,
                width: rightFrame.width,
                height: rightFrame.height
            )
            updated[leftIndex].frame = DisplayFrame(
                id: leftFrame.id,
                originX: leftFrame.originX + rightFrame.width,
                originY: leftFrame.originY,
                width: leftFrame.width,
                height: leftFrame.height
            )
        } else {
            let topIndex = a.frame.midY <= b.frame.midY ? indexA : indexB
            let bottomIndex = topIndex == indexA ? indexB : indexA
            let topFrame = updated[topIndex].frame
            let bottomFrame = updated[bottomIndex].frame

            updated[bottomIndex].frame = DisplayFrame(
                id: bottomFrame.id,
                originX: bottomFrame.originX,
                originY: topFrame.originY,
                width: bottomFrame.width,
                height: bottomFrame.height
            )
            updated[topIndex].frame = DisplayFrame(
                id: topFrame.id,
                originX: topFrame.originX,
                originY: topFrame.originY + bottomFrame.height,
                width: topFrame.width,
                height: topFrame.height
            )
        }
        return updated
    }

    /// Generates physical millimeter ruler ticks anchored to global coordinate 0 so ticks align across bezels.
    public static func rulerTicks(
        for display: AlignedDisplaySnapshot,
        along edge: AlignmentEdge,
        minorStepMM: Double = 2.0,
        majorEvery: Int = 5
    ) -> [(localOffsetPt: CGFloat, isMajor: Bool, isMedium: Bool, worldMM: Int)] {
        guard minorStepMM > 0 else { return [] }
        let ppm = display.pointsPerMM(along: edge)
        guard ppm > 0, ppm.isFinite else { return [] }

        let worldStartPt = edge.isVertical ? Double(display.frame.minY) : Double(display.frame.minX)
        let edgeLengthPt = edge.isVertical ? Double(display.frame.height) : Double(display.frame.width)
        guard edgeLengthPt > 0 else { return [] }

        let worldStartMM = worldStartPt / ppm
        let worldEndMM = (worldStartPt + edgeLengthPt) / ppm
        let firstIndex = Int(ceil((worldStartMM / minorStepMM) - 1e-9))
        let lastIndex = Int(floor((worldEndMM / minorStepMM) + 1e-9))
        guard firstIndex <= lastIndex else { return [] }

        var ticks: [(localOffsetPt: CGFloat, isMajor: Bool, isMedium: Bool, worldMM: Int)] = []
        ticks.reserveCapacity(lastIndex - firstIndex + 1)

        for idx in firstIndex...lastIndex {
            let tickMM = Double(idx) * minorStepMM
            let localPt = (tickMM * ppm) - worldStartPt
            guard localPt >= -0.01 && localPt <= edgeLengthPt + 0.01 else { continue }
            let clampedLocal = CGFloat(max(0.0, min(edgeLengthPt, localPt)))
            let absIdx = abs(idx)
            let isMajor = majorEvery > 0 && (absIdx % majorEvery == 0)
            let isMedium = !isMajor && majorEvery >= 2 && (majorEvery % 2 == 0) && (absIdx % (majorEvery / 2) == 0)
            ticks.append((
                localOffsetPt: clampedLocal,
                isMajor: isMajor,
                isMedium: isMedium,
                worldMM: Int(tickMM.rounded())
            ))
        }
        return ticks
    }
}

/// Protects saved display topology and virtual mirrors during brief post-wake partial enumeration windows.
public struct WakeTopologyFreezeGate: Equatable, Sendable {
    public static let defaultFreezeDuration: TimeInterval = 8.0

    public let freezeDuration: TimeInterval
    private var isSleeping = false
    private var expectedDisplayCount = 0
    private var freezeUntilUptime: TimeInterval?

    public init(freezeDuration: TimeInterval = Self.defaultFreezeDuration) {
        self.freezeDuration = max(0.5, freezeDuration)
    }

    public mutating func beginSleep(expectedDisplayCount: Int) {
        isSleeping = true
        self.expectedDisplayCount = max(0, expectedDisplayCount)
        freezeUntilUptime = nil
    }

    public mutating func beginWake(at uptime: TimeInterval) {
        isSleeping = false
        if expectedDisplayCount > 1 {
            freezeUntilUptime = uptime + freezeDuration
        } else {
            freezeUntilUptime = nil
        }
    }

    public mutating func shouldSuppressTransientMutation(
        currentDisplayCount: Int,
        at uptime: TimeInterval
    ) -> Bool {
        if isSleeping { return true }
        guard let deadline = freezeUntilUptime else { return false }
        if currentDisplayCount >= expectedDisplayCount || uptime >= deadline {
            freezeUntilUptime = nil
            return false
        }
        return true
    }

    public func isFrozen(at uptime: TimeInterval) -> Bool {
        if isSleeping { return true }
        guard let deadline = freezeUntilUptime else { return false }
        return uptime < deadline
    }

    public mutating func reset() {
        isSleeping = false
        expectedDisplayCount = 0
        freezeUntilUptime = nil
    }
}

public enum DisplayAlignmentEngine {
    @MainActor
    public static func captureActiveDisplays() -> [AlignedDisplaySnapshot] {
        let frames = DisplayArrangementMath.captureActiveFrames()
        let snapshots: [AlignedDisplaySnapshot] = frames.compactMap { frame in
            let isBuiltin = CGHelpers.isBuiltin(frame.id)
            let infoDict = CGHelpers.displayInfoDictionary(for: frame.id)
            let boolFlag: (String) -> Bool = { key in
                guard let raw = infoDict?[key] else { return false }
                if let b = raw as? Bool { return b }
                if let n = raw as? NSNumber { return n.intValue != 0 }
                return false
            }
            let hasLocation = ((infoDict?[kIODisplayLocationKey] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            let flags = DisplayPowerPolicy.classifyDisplayFlags(
                isBuiltin: isBuiltin,
                isVirtualDeviceFlag: boolFlag("kCGDisplayIsVirtualDevice")
                    || VirtualDisplayService.isTemotoVirtualDisplay(frame.id),
                isAirPlayFlag: boolFlag("kCGDisplayIsAirPlay"),
                isDfrFlag: boolFlag("kCGDisplayIsDFR"),
                hasIODisplayLocation: hasLocation,
                vendorID: CGHelpers.vendorID(for: frame.id),
                productID: CGHelpers.productID(for: frame.id)
            )
            guard AlignedDisplaySnapshot.isWorkspaceCalibratable(
                isBuiltin: isBuiltin,
                isVirtual: flags.isVirtual,
                isAirPlay: flags.isAirPlay,
                frame: frame
            ) else {
                return nil
            }
            let uuid = CGHelpers.stableUUID(for: frame.id)
            let manualInches = AppSettings.shared.manualDiagonalInches(for: uuid)
            return AlignedDisplaySnapshot(
                displayID: frame.id,
                name: CGHelpers.displayName(for: frame.id),
                frame: frame,
                physicalSizeMM: CGDisplayScreenSize(frame.id),
                rotationDegrees: CGHelpers.rotationDegrees(for: frame.id),
                manualDiagonalInches: manualInches
            )
        }
        return snapshots.sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            if lhs.frame.originX != rhs.frame.originX { return lhs.frame.originX < rhs.frame.originX }
            if lhs.frame.originY != rhs.frame.originY { return lhs.frame.originY < rhs.frame.originY }
            return lhs.displayID < rhs.displayID
        }
    }

    @discardableResult
    public static func applyArrangement(
        _ displays: [AlignedDisplaySnapshot],
        persistence: CGConfigureOption = .permanently
    ) async -> Bool {
        guard !displays.isEmpty else { return true }
        let origins = orderedOrigins(for: displays)
        if persistence == .forSession && originsMatchLiveBounds(origins) {
            return true
        }
        return await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            commitOrigins(origins, persistence: persistence)
        }
    }

    @discardableResult
    public static func applyArrangementSync(
        _ displays: [AlignedDisplaySnapshot],
        persistence: CGConfigureOption = .forSession
    ) -> Bool {
        guard !displays.isEmpty else { return true }
        let origins = orderedOrigins(for: displays)
        if persistence == .forSession && originsMatchLiveBounds(origins) {
            return true
        }
        return commitOrigins(origins, persistence: persistence)
    }

    private static func orderedOrigins(
        for displays: [AlignedDisplaySnapshot]
    ) -> [(id: CGDirectDisplayID, x: Int32, y: Int32)] {
        // Emit the (0, 0) main display first so CoreGraphics anchors global coordinates on it.
        let ordered = displays.sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            return lhs.displayID < rhs.displayID
        }
        return ordered.map { (id: $0.displayID, x: $0.frame.originX, y: $0.frame.originY) }
    }

    private static func originsMatchLiveBounds(
        _ origins: [(id: CGDirectDisplayID, x: Int32, y: Int32)],
        tolerance: Double = 0.5
    ) -> Bool {
        origins.allSatisfy { entry in
            let bounds = CGDisplayBounds(entry.id)
            guard bounds.size.width > 0, bounds.size.height > 0 else { return false }
            return abs(bounds.origin.x - Double(entry.x)) <= tolerance
                && abs(bounds.origin.y - Double(entry.y)) <= tolerance
        }
    }

    private static func commitOrigins(
        _ origins: [(id: CGDirectDisplayID, x: Int32, y: Int32)],
        persistence: CGConfigureOption
    ) -> Bool {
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
