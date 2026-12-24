import AppKit
import CoreGraphics
import TemotoCore

struct AlignmentLaserState: Equatable {
    let isHorizontalLine: Bool
    let localCoordinate: CGFloat
    let seamEdge: AlignmentEdge
    let emphasized: Bool
    let readoutText: String?
    let snapBadge: String?
    let readoutAnchor: CGPoint?
    var isPendingCommit: Bool = false
    var crossingTrailCoord: CGFloat?
    var crossingTrailAlpha: CGFloat = 0
}

@MainActor
final class AlignmentLaserGuideView: NSView {
    private var state: AlignmentLaserState?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(state: AlignmentLaserState?) {
        guard self.state != state else { return }
        self.state = state
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let state else { return }

        let coord = state.localCoordinate
        let limit = state.isHorizontalLine ? bounds.height : bounds.width
        guard coord >= -2 && coord <= limit + 2 else { return }

        let snapped = round(coord) + 0.5

        let p0: CGPoint
        let p1: CGPoint
        if state.isHorizontalLine {
            p0 = CGPoint(x: 0, y: snapped)
            p1 = CGPoint(x: bounds.width, y: snapped)
        } else {
            p0 = CGPoint(x: snapped, y: 0)
            p1 = CGPoint(x: snapped, y: bounds.height)
        }

        // Restrained Apple-blue bloom + surgical white core so the crosshair reads on both light and dark content.
        ctx.saveGState()
        ctx.setLineCap(.butt)

        let bloomAlpha: CGFloat = state.emphasized ? 0.60 : 0.40
        ctx.setStrokeColor(NSColor(calibratedRed: 0.22, green: 0.74, blue: 0.97, alpha: bloomAlpha).cgColor)
        ctx.setLineWidth(4.0)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()

        drawBezelReticle(state: state, snapped: snapped, in: ctx)

        if let trailCoord = state.crossingTrailCoord, state.crossingTrailAlpha > 0.01 {
            drawCrossingTrail(
                at: trailCoord,
                alpha: state.crossingTrailAlpha,
                isHorizontal: state.isHorizontalLine,
                edge: state.seamEdge,
                in: ctx
            )
        }
        ctx.restoreGState()

        if let text = state.readoutText, !text.isEmpty {
            let effectiveBadge = state.snapBadge ?? (state.isPendingCommit ? "预览" : nil)
            drawReadoutPill(
                text: text,
                snapBadge: effectiveBadge,
                badgeIsAmber: state.snapBadge == nil && state.isPendingCommit,
                anchor: state.readoutAnchor ?? defaultReadoutAnchor(for: state, coord: snapped),
                in: ctx
            )
        }
    }

    private func drawCrossingTrail(
        at coord: CGFloat,
        alpha: CGFloat,
        isHorizontal: Bool,
        edge: AlignmentEdge,
        in ctx: CGContext
    ) {
        let limit = isHorizontal ? bounds.height : bounds.width
        guard coord >= -2 && coord <= limit + 2 else { return }
        let snapped = round(coord) + 0.5
        let beamLength = min(130.0, (isHorizontal ? bounds.width : bounds.height) * 0.25)

        let startPt: CGPoint
        let endPt: CGPoint
        switch edge {
        case .left:
            startPt = CGPoint(x: 0, y: snapped)
            endPt = CGPoint(x: beamLength, y: snapped)
        case .right:
            startPt = CGPoint(x: bounds.width, y: snapped)
            endPt = CGPoint(x: bounds.width - beamLength, y: snapped)
        case .top:
            startPt = CGPoint(x: snapped, y: 0)
            endPt = CGPoint(x: snapped, y: beamLength)
        case .bottom:
            startPt = CGPoint(x: snapped, y: bounds.height)
            endPt = CGPoint(x: snapped, y: bounds.height - beamLength)
        }

        ctx.saveGState()
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let glowColors = [
            NSColor(calibratedRed: 0.20, green: 0.90, blue: 0.72, alpha: 0.85 * alpha).cgColor,
            NSColor(calibratedRed: 0.20, green: 0.90, blue: 0.72, alpha: 0.0).cgColor
        ] as CFArray
        let coreColors = [
            NSColor.white.withAlphaComponent(0.95 * alpha).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ] as CFArray
        let locs: [CGFloat] = [0.0, 1.0]

        let glowRect: CGRect
        let coreRect: CGRect
        if isHorizontal {
            let minX = min(startPt.x, endPt.x)
            glowRect = CGRect(x: minX, y: snapped - 2.5, width: beamLength, height: 5.0)
            coreRect = CGRect(x: minX, y: snapped - 0.75, width: beamLength, height: 1.5)
        } else {
            let minY = min(startPt.y, endPt.y)
            glowRect = CGRect(x: snapped - 2.5, y: minY, width: 5.0, height: beamLength)
            coreRect = CGRect(x: snapped - 0.75, y: minY, width: 1.5, height: beamLength)
        }

        if let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: locs) {
            ctx.saveGState()
            ctx.clip(to: glowRect)
            ctx.drawLinearGradient(glowGrad, start: startPt, end: endPt, options: [])
            ctx.restoreGState()
        }
        if let coreGrad = CGGradient(colorsSpace: colorSpace, colors: coreColors, locations: locs) {
            ctx.saveGState()
            ctx.clip(to: coreRect)
            ctx.drawLinearGradient(coreGrad, start: startPt, end: endPt, options: [])
            ctx.restoreGState()
        }

        // Sharp bezel-edge crossing pip so users can compare alignment across both sides at a glance.
        let pipCenter: CGPoint
        switch edge {
        case .left: pipCenter = CGPoint(x: 6, y: snapped)
        case .right: pipCenter = CGPoint(x: bounds.width - 6, y: snapped)
        case .top: pipCenter = CGPoint(x: snapped, y: 6)
        case .bottom: pipCenter = CGPoint(x: snapped, y: bounds.height - 6)
        }
        let pipRect = CGRect(x: pipCenter.x - 3.5, y: pipCenter.y - 3.5, width: 7, height: 7)
        ctx.setFillColor(NSColor(calibratedRed: 0.20, green: 0.90, blue: 0.72, alpha: 0.95 * alpha).cgColor)
        ctx.fillEllipse(in: pipRect)
        ctx.restoreGState()
    }

    private func drawBezelReticle(state: AlignmentLaserState, snapped: CGFloat, in ctx: CGContext) {
        let center: CGPoint
        switch state.seamEdge {
        case .left:
            center = CGPoint(x: 16, y: snapped)
        case .right:
            center = CGPoint(x: bounds.width - 16, y: snapped)
        case .top:
            center = CGPoint(x: snapped, y: 16)
        case .bottom:
            center = CGPoint(x: snapped, y: bounds.height - 16)
        }

        let ringRect = CGRect(x: center.x - 5.0, y: center.y - 5.0, width: 10, height: 10)
        ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.11, alpha: 0.72).cgColor)
        ctx.fillEllipse(in: ringRect)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: ringRect)
    }

    private func defaultReadoutAnchor(for state: AlignmentLaserState, coord: CGFloat) -> CGPoint {
        switch state.seamEdge {
        case .left:
            return CGPoint(x: 116, y: coord - 26)
        case .right:
            return CGPoint(x: bounds.width - 116, y: coord - 26)
        case .top:
            return CGPoint(x: coord, y: 58)
        case .bottom:
            return CGPoint(x: coord, y: bounds.height - 58)
        }
    }

    private func drawReadoutPill(
        text: String,
        snapBadge: String?,
        badgeIsAmber: Bool = false,
        anchor: CGPoint,
        in ctx: CGContext
    ) {
        let mainFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let mainAttrs: [NSAttributedString.Key: Any] = [
            .font: mainFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.96)
        ]
        let mainStr = text as NSString
        let mainSize = mainStr.size(withAttributes: mainAttrs)

        let badgeFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let badgeColor = badgeIsAmber
            ? NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.34, alpha: 1.0)
            : NSColor(calibratedRed: 0.45, green: 0.82, blue: 1.0, alpha: 1.0)
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: badgeColor
        ]
        let badgeSize = (snapBadge as NSString?)?.size(withAttributes: badgeAttrs) ?? .zero

        let hPad: CGFloat = 12
        let vPad: CGFloat = 6
        let badgeGap: CGFloat = snapBadge != nil ? 8 : 0
        let badgePadX: CGFloat = snapBadge != nil ? 6 : 0
        let pillWidth = hPad * 2 + ceil(mainSize.width) + badgeGap + (snapBadge != nil ? ceil(badgeSize.width) + badgePadX * 2 : 0)
        let pillHeight = max(28, ceil(mainSize.height) + vPad * 2)

        let margin: CGFloat = 18
        let rawX = anchor.x - pillWidth * 0.5
        let rawY = anchor.y - pillHeight * 0.5
        let clampedX = max(margin, min(bounds.width - pillWidth - margin, rawX))
        let clampedY = max(margin, min(bounds.height - pillHeight - margin, rawY))
        let pillRect = NSRect(x: round(clampedX), y: round(clampedY), width: pillWidth, height: pillHeight)
        let radius = pillHeight * 0.5

        ctx.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.setShadow(
            offset: CGSize(width: 0, height: 3),
            blur: 10,
            color: NSColor.black.withAlphaComponent(0.35).cgColor
        )
        ctx.addPath(path)
        ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.12, alpha: 0.88).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        let textOrigin = NSPoint(
            x: pillRect.minX + hPad,
            y: pillRect.midY - mainSize.height * 0.5 - 0.5
        )
        mainStr.draw(at: textOrigin, withAttributes: mainAttrs)

        if let snapBadge {
            let bWidth = ceil(badgeSize.width) + badgePadX * 2
            let bHeight = ceil(badgeSize.height) + 4
            let bRect = NSRect(
                x: textOrigin.x + ceil(mainSize.width) + badgeGap,
                y: pillRect.midY - bHeight * 0.5,
                width: bWidth,
                height: bHeight
            )
            let bPath = CGPath(roundedRect: bRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.addPath(bPath)
            let badgeFill = badgeIsAmber
                ? NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.12, alpha: 0.24)
                : NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 0.26)
            ctx.setFillColor(badgeFill.cgColor)
            ctx.fillPath()

            (snapBadge as NSString).draw(
                at: NSPoint(x: bRect.minX + badgePadX, y: bRect.midY - badgeSize.height * 0.5 - 0.5),
                withAttributes: badgeAttrs
            )
        }
        ctx.restoreGState()
    }
}
