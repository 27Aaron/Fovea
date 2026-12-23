import AppKit
import CoreGraphics
import TemotoCore

@MainActor
final class AlignmentOverlayPanel: NSPanel {
    private let allowsKeyFocus: Bool

    init(contentRect: NSRect, interactive: Bool, allowsKeyFocus: Bool = false, levelOffset: Int = 0) {
        self.allowsKeyFocus = allowsKeyFocus
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + levelOffset)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = !interactive
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]
    }

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }
}

struct AlignmentEdgeSegment: Equatable {
    let seamID: String
    let localRange: ClosedRange<CGFloat>
    let isActive: Bool
}

@MainActor
final class AlignmentEdgeOverlayView: NSView {
    static let interactiveStripThickness: CGFloat = 28
    static let wallStripThickness: CGFloat = 6

    let displayID: CGDirectDisplayID
    let edge: AlignmentEdge

    var onSeamDragBegan: ((CGDirectDisplayID, String, NSPoint) -> Void)?
    var onSeamDragChanged: ((CGDirectDisplayID, String, NSPoint, Bool) -> Void)?
    var onSeamDragEnded: ((CGDirectDisplayID, String) -> Void)?

    private var displaySnapshot: AlignedDisplaySnapshot
    private var passableSegments: [AlignmentEdgeSegment] = []
    private var hoveredSeamID: String?
    private var draggingSeamID: String?
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect, display: AlignedDisplaySnapshot, edge: AlignmentEdge) {
        self.displayID = display.displayID
        self.edge = edge
        self.displaySnapshot = display
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(display: AlignedDisplaySnapshot, passableSegments: [AlignmentEdgeSegment]) {
        self.displaySnapshot = display
        self.passableSegments = passableSegments
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard let event else { return !passableSegments.isEmpty }
        let local = convert(event.locationInWindow, from: nil)
        return seam(at: local) != nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local), seam(at: local) != nil else { return nil }
        return self
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let cursor: NSCursor = edge.isVertical ? .resizeUpDown : .resizeLeftRight
        for seg in passableSegments {
            addCursorRect(rect(for: seg.localRange), cursor: cursor)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let newHover = seam(at: local)?.seamID
        if newHover != hoveredSeamID {
            hoveredSeamID = newHover
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredSeamID != nil {
            hoveredSeamID = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard let targetSeam = seam(at: local), let window else { return }

        draggingSeamID = targetSeam.seamID
        needsDisplay = true
        let cursor: NSCursor = edge.isVertical ? .resizeUpDown : .resizeLeftRight
        cursor.push()
        defer { NSCursor.pop() }

        onSeamDragBegan?(displayID, targetSeam.seamID, NSEvent.mouseLocation)

        while true {
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .flagsChanged]) else {
                break
            }
            if next.type == .leftMouseUp {
                break
            }
            let optionHeld = next.modifierFlags.contains(.option)
            onSeamDragChanged?(displayID, targetSeam.seamID, NSEvent.mouseLocation, optionHeld)
        }

        let finishedSeamID = targetSeam.seamID
        draggingSeamID = nil
        needsDisplay = true
        onSeamDragEnded?(displayID, finishedSeamID)
    }

    private func seam(at localPoint: NSPoint) -> AlignmentEdgeSegment? {
        let axis = edge.isVertical ? localPoint.y : localPoint.x
        return passableSegments.first { axis >= ($0.localRange.lowerBound - 4) && axis <= ($0.localRange.upperBound + 4) }
    }

    private func rect(for range: ClosedRange<CGFloat>) -> NSRect {
        let lo = max(0, range.lowerBound)
        let hi = min(edge.isVertical ? bounds.height : bounds.width, range.upperBound)
        let len = max(0, hi - lo)
        if edge.isVertical {
            return NSRect(x: 0, y: lo, width: bounds.width, height: len)
        } else {
            return NSRect(x: lo, y: 0, width: len, height: bounds.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let totalLength = edge.isVertical ? bounds.height : bounds.width
        guard totalLength > 1 else { return }

        let wallSpans = computeWallSpans(totalLength: totalLength)
        for span in wallSpans {
            drawWallSegment(span, in: ctx)
        }

        let ticks = DisplayAlignmentMath.rulerTicks(
            for: displaySnapshot,
            along: edge,
            minorStepMM: 2.0,
            majorEvery: 10
        )

        for segment in passableSegments {
            drawPassableSegment(segment, ticks: ticks, in: ctx)
        }
    }

    private func computeWallSpans(totalLength: CGFloat) -> [ClosedRange<CGFloat>] {
        guard !passableSegments.isEmpty else { return [0...totalLength] }
        let sorted = passableSegments.map(\.localRange).sorted { $0.lowerBound < $1.lowerBound }
        var walls: [ClosedRange<CGFloat>] = []
        var cursor: CGFloat = 0
        for range in sorted {
            let start = max(0, min(totalLength, range.lowerBound))
            let end = max(0, min(totalLength, range.upperBound))
            if start > cursor + 0.5 {
                walls.append(cursor...start)
            }
            cursor = max(cursor, end)
        }
        if cursor < totalLength - 0.5 {
            walls.append(cursor...totalLength)
        }
        return walls
    }

    private func drawWallSegment(_ span: ClosedRange<CGFloat>, in ctx: CGContext) {
        let segRect = rect(for: span)
        guard segRect.width > 0.5, segRect.height > 0.5 else { return }

        ctx.saveGState()
        ctx.clip(to: segRect)

        let glowDepth: CGFloat = min(6, edge.isVertical ? bounds.width : bounds.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors = [
            NSColor(calibratedRed: 1.0, green: 0.28, blue: 0.32, alpha: 0.48).cgColor,
            NSColor(calibratedRed: 1.0, green: 0.28, blue: 0.32, alpha: 0.0).cgColor
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
            let (startPt, endPt) = inwardGradientPoints(in: segRect, depth: glowDepth)
            ctx.drawLinearGradient(gradient, start: startPt, end: endPt, options: [])
        }

        let keylineRect = bezelStripRect(in: segRect, thickness: 3.0)
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.31, blue: 0.35, alpha: 0.88).cgColor)
        ctx.fill(keylineRect)
        ctx.restoreGState()
    }

    private func drawPassableSegment(
        _ segment: AlignmentEdgeSegment,
        ticks: [(localOffsetPt: CGFloat, isMajor: Bool, isMedium: Bool, worldMM: Int)],
        in ctx: CGContext
    ) {
        let segRect = rect(for: segment.localRange)
        guard segRect.width > 1, segRect.height > 1 else { return }

        let isDragging = (draggingSeamID == segment.seamID)
        let isHovered = (hoveredSeamID == segment.seamID)
        let intensity: CGFloat = isDragging ? 1.0 : (isHovered ? 0.92 : (segment.isActive ? 0.80 : 0.45))

        ctx.saveGState()
        ctx.clip(to: segRect)

        let glowDepth = edge.isVertical ? bounds.width : bounds.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors = [
            NSColor(calibratedRed: 0.14, green: 0.78, blue: 1.0, alpha: 0.36 * intensity).cgColor,
            NSColor(calibratedRed: 0.10, green: 0.62, blue: 1.0, alpha: 0.12 * intensity).cgColor,
            NSColor(calibratedRed: 0.10, green: 0.62, blue: 1.0, alpha: 0.0).cgColor
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.45, 1.0]) {
            let (startPt, endPt) = inwardGradientPoints(in: segRect, depth: glowDepth)
            ctx.drawLinearGradient(gradient, start: startPt, end: endPt, options: [])
        }

        let keyline = bezelStripRect(in: segRect, thickness: isDragging ? 3.0 : 2.2)
        ctx.setFillColor(NSColor(calibratedRed: 0.42, green: 0.90, blue: 1.0, alpha: 0.96 * intensity).cgColor)
        ctx.fill(keyline)

        let lo = segment.localRange.lowerBound
        let hi = segment.localRange.upperBound
        for tick in ticks {
            let offset = tick.localOffsetPt
            guard offset >= lo + 2 && offset <= hi - 2 else { continue }
            let tickLen: CGFloat
            let tickAlpha: CGFloat
            let lineWidth: CGFloat
            if tick.isMajor {
                tickLen = 13.5
                tickAlpha = 0.92 * intensity
                lineWidth = 1.25
            } else if tick.isMedium {
                tickLen = 9.5
                tickAlpha = 0.68 * intensity
                lineWidth = 1.0
            } else {
                tickLen = 5.0
                tickAlpha = 0.40 * intensity
                lineWidth = 0.75
            }
            drawInwardTick(at: offset, length: tickLen, lineWidth: lineWidth, alpha: tickAlpha, in: ctx)
        }

        drawEndBracket(at: lo + 1.0, intensity: intensity, in: ctx)
        drawEndBracket(at: hi - 1.0, intensity: intensity, in: ctx)

        let spanLength = hi - lo
        if spanLength >= 48 {
            let handleLength: CGFloat = min(44, max(24, spanLength * 0.16))
            let handleThickness: CGFloat = isDragging ? 5.5 : (isHovered ? 5.0 : 4.0)
            let mid = (lo + hi) * 0.5
            let handleRect: NSRect
            switch edge {
            case .left:
                handleRect = NSRect(x: 15, y: mid - handleLength * 0.5, width: handleThickness, height: handleLength)
            case .right:
                handleRect = NSRect(x: bounds.width - 15 - handleThickness, y: mid - handleLength * 0.5, width: handleThickness, height: handleLength)
            case .top:
                handleRect = NSRect(x: mid - handleLength * 0.5, y: 15, width: handleLength, height: handleThickness)
            case .bottom:
                handleRect = NSRect(x: mid - handleLength * 0.5, y: bounds.height - 15 - handleThickness, width: handleLength, height: handleThickness)
            }
            let handlePath = CGPath(
                roundedRect: handleRect,
                cornerWidth: handleThickness * 0.5,
                cornerHeight: handleThickness * 0.5,
                transform: nil
            )
            ctx.addPath(handlePath)
            ctx.setFillColor(
                NSColor(
                    calibratedRed: isDragging ? 0.92 : 0.78,
                    green: 0.97,
                    blue: 1.0,
                    alpha: isDragging ? 0.98 : (isHovered ? 0.90 : 0.72 * intensity)
                ).cgColor
            )
            ctx.fillPath()
        }

        ctx.restoreGState()
    }

    private func inwardGradientPoints(in rect: NSRect, depth: CGFloat) -> (CGPoint, CGPoint) {
        switch edge {
        case .left:
            return (CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.minX + depth, y: rect.midY))
        case .right:
            return (CGPoint(x: rect.maxX, y: rect.midY), CGPoint(x: rect.maxX - depth, y: rect.midY))
        case .top:
            return (CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY + depth))
        case .bottom:
            return (CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY - depth))
        }
    }

    private func bezelStripRect(in rect: NSRect, thickness: CGFloat) -> NSRect {
        switch edge {
        case .left:
            return NSRect(x: rect.minX, y: rect.minY, width: thickness, height: rect.height)
        case .right:
            return NSRect(x: rect.maxX - thickness, y: rect.minY, width: thickness, height: rect.height)
        case .top:
            return NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: thickness)
        case .bottom:
            return NSRect(x: rect.minX, y: rect.maxY - thickness, width: rect.width, height: thickness)
        }
    }

    private func drawInwardTick(at offset: CGFloat, length: CGFloat, lineWidth: CGFloat, alpha: CGFloat, in ctx: CGContext) {
        let p0: CGPoint
        let p1: CGPoint
        let snapped = round(offset) + 0.5
        switch edge {
        case .left:
            p0 = CGPoint(x: 2, y: snapped)
            p1 = CGPoint(x: 2 + length, y: snapped)
        case .right:
            p0 = CGPoint(x: bounds.width - 2, y: snapped)
            p1 = CGPoint(x: bounds.width - 2 - length, y: snapped)
        case .top:
            p0 = CGPoint(x: snapped, y: 2)
            p1 = CGPoint(x: snapped, y: 2 + length)
        case .bottom:
            p0 = CGPoint(x: snapped, y: bounds.height - 2)
            p1 = CGPoint(x: snapped, y: bounds.height - 2 - length)
        }
        ctx.setStrokeColor(NSColor(calibratedRed: 0.84, green: 0.97, blue: 1.0, alpha: alpha).cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()
    }

    private func drawEndBracket(at offset: CGFloat, intensity: CGFloat, in ctx: CGContext) {
        let len: CGFloat = 15
        let snapped = round(offset) + 0.5
        let p0: CGPoint
        let p1: CGPoint
        switch edge {
        case .left:
            p0 = CGPoint(x: 1, y: snapped)
            p1 = CGPoint(x: 1 + len, y: snapped)
        case .right:
            p0 = CGPoint(x: bounds.width - 1, y: snapped)
            p1 = CGPoint(x: bounds.width - 1 - len, y: snapped)
        case .top:
            p0 = CGPoint(x: snapped, y: 1)
            p1 = CGPoint(x: snapped, y: 1 + len)
        case .bottom:
            p0 = CGPoint(x: snapped, y: bounds.height - 1)
            p1 = CGPoint(x: snapped, y: bounds.height - 1 - len)
        }
        ctx.setStrokeColor(NSColor(calibratedRed: 0.88, green: 0.98, blue: 1.0, alpha: 0.95 * intensity).cgColor)
        ctx.setLineWidth(2.0)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()
    }
}
