import AppKit
import CoreGraphics
import FoveaCore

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
    let anchorWorldPt: Double
}

@MainActor
final class AlignmentEdgeOverlayView: NSView {
    static let interactiveStripThickness: CGFloat = 26
    static let wallStripThickness: CGFloat = 6

    let displayID: CGDirectDisplayID
    let edge: AlignmentEdge

    var onSeamHoverMoved: ((CGDirectDisplayID, String, NSPoint) -> Void)?
    var onSeamDragBegan: ((CGDirectDisplayID, String, NSPoint) -> Void)?
    var onSeamDragChanged: ((CGDirectDisplayID, String, NSPoint, Bool) -> Void)?
    var onSeamDragEnded: ((CGDirectDisplayID, String) -> Void)?
    var onSeamDragCancelled: ((CGDirectDisplayID, String) -> Void)?

    private var displaySnapshot: AlignedDisplaySnapshot
    private var passableSegments: [AlignmentEdgeSegment] = []
    private var isFocusedDisplay = true
    private var isOnActiveSeam = true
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

    func update(
        display: AlignedDisplaySnapshot,
        passableSegments: [AlignmentEdgeSegment],
        isFocusedDisplay: Bool = true,
        isOnActiveSeam: Bool = true
    ) {
        self.displaySnapshot = display
        self.passableSegments = passableSegments
        self.isFocusedDisplay = isFocusedDisplay
        self.isOnActiveSeam = isOnActiveSeam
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
        let hovered = seam(at: local)
        let newHover = hovered?.seamID
        if newHover != hoveredSeamID {
            hoveredSeamID = newHover
            needsDisplay = true
        }
        if let hovered {
            onSeamHoverMoved?(displayID, hovered.seamID, NSEvent.mouseLocation)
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

        var cancelled = false
        while window.isVisible {
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .flagsChanged, .keyDown]) else {
                break
            }
            if next.type == .leftMouseUp {
                break
            }
            if next.type == .keyDown {
                if next.keyCode == 53 {
                    cancelled = true
                    break
                }
                continue
            }
            let optionHeld = next.modifierFlags.contains(.option)
            onSeamDragChanged?(displayID, targetSeam.seamID, NSEvent.mouseLocation, optionHeld)
        }

        let finishedSeamID = targetSeam.seamID
        draggingSeamID = nil
        needsDisplay = true
        if cancelled {
            onSeamDragCancelled?(displayID, finishedSeamID)
        } else {
            onSeamDragEnded?(displayID, finishedSeamID)
        }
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
        guard let ctx = NSGraphicsContext.current?.cgContext, !passableSegments.isEmpty else { return }

        let totalLength = edge.isVertical ? bounds.height : bounds.width
        guard totalLength > 1 else { return }

        let blockedSpans = computeWallSpans(totalLength: totalLength)
        for span in blockedSpans {
            drawBlockedSegment(span, in: ctx)
        }

        for segment in passableSegments {
            let ticks = DisplayAlignmentMath.rulerTicks(
                for: displaySnapshot,
                along: edge,
                anchorWorldPt: segment.anchorWorldPt,
                minorStepMM: 2.0,
                majorEvery: 5
            )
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

    private func drawBlockedSegment(_ span: ClosedRange<CGFloat>, in ctx: CGContext) {
        let segRect = rect(for: span)
        guard segRect.width > 0.5, segRect.height > 0.5 else { return }

        let lo = span.lowerBound + 2
        let hi = span.upperBound - 2
        guard hi > lo else { return }

        let p0: CGPoint
        let p1: CGPoint
        switch edge {
        case .left:
            p0 = CGPoint(x: 1.5, y: lo)
            p1 = CGPoint(x: 1.5, y: hi)
        case .right:
            p0 = CGPoint(x: bounds.width - 1.5, y: lo)
            p1 = CGPoint(x: bounds.width - 1.5, y: hi)
        case .top:
            p0 = CGPoint(x: lo, y: 1.5)
            p1 = CGPoint(x: hi, y: 1.5)
        case .bottom:
            p0 = CGPoint(x: lo, y: bounds.height - 1.5)
            p1 = CGPoint(x: hi, y: bounds.height - 1.5)
        }

        ctx.saveGState()
        let alpha: CGFloat = isFocusedDisplay ? 0.30 : 0.16
        ctx.setStrokeColor(NSColor(calibratedRed: 0.94, green: 0.92, blue: 0.88, alpha: alpha).cgColor)
        ctx.setLineWidth(2.0)
        ctx.setLineDash(phase: 0, lengths: [4.5, 4.5])
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()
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
        let isHighlightedSide = isFocusedDisplay || (isOnActiveSeam && segment.isActive)
        let activeBase: CGFloat = isDragging ? 1.0 : (isHovered ? 0.94 : (segment.isActive ? 0.88 : 0.48))
        let intensity: CGFloat = isFocusedDisplay
            ? activeBase
            : (isHighlightedSide ? 0.78 : (segment.isActive ? 0.50 : 0.30))

        ctx.saveGState()
        ctx.clip(to: segRect)

        let washDepth = min(14, edge.isVertical ? bounds.width : bounds.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors: CFArray
        if isHighlightedSide {
            colors = [
                NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 0.28 * intensity).cgColor,
                NSColor(calibratedRed: 0.35, green: 0.78, blue: 0.98, alpha: 0.09 * intensity).cgColor,
                NSColor(calibratedRed: 0.35, green: 0.78, blue: 0.98, alpha: 0.0).cgColor
            ] as CFArray
        } else {
            colors = [
                NSColor(calibratedRed: 0.35, green: 0.78, blue: 0.98, alpha: 0.14 * intensity).cgColor,
                NSColor(calibratedRed: 0.35, green: 0.78, blue: 0.98, alpha: 0.0).cgColor
            ] as CFArray
        }
        let locs: [CGFloat] = isHighlightedSide ? [0.0, 0.45, 1.0] : [0.0, 1.0]
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locs) {
            let (startPt, endPt) = inwardGradientPoints(in: segRect, depth: washDepth)
            ctx.drawLinearGradient(gradient, start: startPt, end: endPt, options: [])
        }

        // Apple-blue edge filament + razor white inner core
        let filament = bezelStripRect(in: segRect, thickness: isDragging ? 2.2 : 1.5)
        let filamentColor = isHighlightedSide
            ? NSColor(calibratedRed: 0.35, green: 0.78, blue: 0.98, alpha: 0.94 * intensity)
            : NSColor(calibratedRed: 0.76, green: 0.86, blue: 0.96, alpha: 0.46 * intensity)
        ctx.setFillColor(filamentColor.cgColor)
        ctx.fill(filament)

        if isHighlightedSide {
            let whiteCore = bezelStripRect(in: segRect, thickness: 0.75)
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.70 * intensity).cgColor)
            ctx.fill(whiteCore)
        }

        let lo = segment.localRange.lowerBound
        let hi = segment.localRange.upperBound
        let showCentimeterLabels = isHighlightedSide && (hi - lo) >= 90
        for tick in ticks {
            let offset = tick.localOffsetPt
            guard offset >= lo + 2 && offset <= hi - 2 else { continue }
            let isFiveCM = tick.isMajor && (tick.worldMM % 50 == 0)
            let isZero = (tick.worldMM == 0)
            let tickLen: CGFloat
            let tickAlpha: CGFloat
            let lineWidth: CGFloat
            if isZero {
                tickLen = 11.5
                tickAlpha = isHighlightedSide ? 0.95 : 0.55
                lineWidth = 1.4
            } else if isFiveCM {
                tickLen = 10.5
                tickAlpha = isHighlightedSide ? (0.86 * intensity) : 0.45
                lineWidth = 1.15
            } else if tick.isMajor {
                tickLen = 7.5
                tickAlpha = isHighlightedSide ? (0.64 * intensity) : 0.32
                lineWidth = 0.95
            } else {
                tickLen = 4.0
                tickAlpha = isHighlightedSide ? (0.38 * intensity) : 0.20
                lineWidth = 0.70
            }
            drawInwardTick(
                at: offset,
                length: tickLen,
                lineWidth: lineWidth,
                alpha: tickAlpha,
                tinted: isZero,
                in: ctx
            )
            if showCentimeterLabels && isFiveCM && offset >= lo + 18 && offset <= hi - 18 {
                let cm = abs(tick.worldMM) / 10
                drawCentimeterLabel(text: "\(cm)", at: offset, isZero: isZero, intensity: intensity)
            }
        }

        if (hi - lo) >= 44 {
            drawCenterDragGrip(at: (lo + hi) * 0.5, intensity: intensity, isHovered: isHovered || isDragging, in: ctx)
        }

        drawEndBracket(at: lo + 1.0, intensity: intensity, in: ctx)
        drawEndBracket(at: hi - 1.0, intensity: intensity, in: ctx)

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

    private func drawInwardTick(
        at offset: CGFloat,
        length: CGFloat,
        lineWidth: CGFloat,
        alpha: CGFloat,
        tinted: Bool = false,
        in ctx: CGContext
    ) {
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
        let color = tinted
            ? NSColor(calibratedRed: 0.45, green: 0.86, blue: 1.0, alpha: alpha)
            : NSColor.white.withAlphaComponent(alpha)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()
    }

    private func drawCentimeterLabel(text: String, at offset: CGFloat, isZero: Bool, intensity: CGFloat) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: isZero ? .bold : .medium)
        let color = isZero
            ? NSColor(calibratedRed: 0.58, green: 0.90, blue: 1.0, alpha: 0.95)
            : NSColor.white.withAlphaComponent(0.72 * intensity)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.65)
        shadow.shadowOffset = .zero
        shadow.shadowBlurRadius = 2.0
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .shadow: shadow
        ]
        let nsStr = text as NSString
        let size = nsStr.size(withAttributes: attrs)

        let point: NSPoint
        switch edge {
        case .left:
            point = NSPoint(x: 13.5, y: round(offset - size.height * 0.5))
        case .right:
            point = NSPoint(x: bounds.width - 13.5 - size.width, y: round(offset - size.height * 0.5))
        case .top:
            point = NSPoint(x: round(offset - size.width * 0.5), y: 12.5)
        case .bottom:
            point = NSPoint(x: round(offset - size.width * 0.5), y: bounds.height - 12.5 - size.height)
        }
        nsStr.draw(at: point, withAttributes: attrs)
    }

    private func drawCenterDragGrip(at midpoint: CGFloat, intensity: CGFloat, isHovered: Bool, in ctx: CGContext) {
        let dotRadius: CGFloat = isHovered ? 1.5 : 1.2
        let spacing: CGFloat = 5.0
        let alpha: CGFloat = isHovered ? 0.95 : (0.65 * intensity)
        ctx.setFillColor(NSColor.white.withAlphaComponent(alpha).cgColor)
        for idx in -1...1 {
            let pos = midpoint + CGFloat(idx) * spacing
            let cx: CGFloat
            let cy: CGFloat
            switch edge {
            case .left:
                cx = 5.0
                cy = pos
            case .right:
                cx = bounds.width - 5.0
                cy = pos
            case .top:
                cx = pos
                cy = 5.0
            case .bottom:
                cx = pos
                cy = bounds.height - 5.0
            }
            ctx.fillEllipse(in: CGRect(x: cx - dotRadius, y: cy - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
        }
    }

    private func drawEndBracket(at offset: CGFloat, intensity: CGFloat, in ctx: CGContext) {
        let len: CGFloat = 14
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
        let bracketAlpha: CGFloat = isFocusedDisplay ? (0.90 * intensity) : 0.48
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(bracketAlpha).cgColor)
        ctx.setLineWidth(1.25)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()
    }
}
