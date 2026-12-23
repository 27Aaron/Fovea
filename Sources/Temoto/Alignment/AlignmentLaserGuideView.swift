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

        let alphaScale: CGFloat = state.emphasized ? 1.0 : 0.72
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

        // Layered bloom + core so the laser reads clearly over both light and dark desktop windows.
        ctx.saveGState()
        ctx.setLineCap(.butt)

        ctx.setStrokeColor(NSColor(calibratedRed: 0.12, green: 0.76, blue: 1.0, alpha: 0.16 * alphaScale).cgColor)
        ctx.setLineWidth(12)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()

        ctx.setStrokeColor(NSColor(calibratedRed: 0.24, green: 0.86, blue: 1.0, alpha: 0.45 * alphaScale).cgColor)
        ctx.setLineWidth(4.0)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()

        ctx.setStrokeColor(NSColor(calibratedRed: 0.92, green: 0.99, blue: 1.0, alpha: 0.96 * alphaScale).cgColor)
        ctx.setLineWidth(1.25)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()

        drawBezelReticle(state: state, snapped: snapped, alphaScale: alphaScale, in: ctx)
        ctx.restoreGState()

        if let text = state.readoutText, !text.isEmpty {
            drawReadoutPill(
                text: text,
                snapBadge: state.snapBadge,
                anchor: state.readoutAnchor ?? defaultReadoutAnchor(for: state, coord: snapped),
                in: ctx
            )
        }
    }

    private func drawBezelReticle(state: AlignmentLaserState, snapped: CGFloat, alphaScale: CGFloat, in ctx: CGContext) {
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

        let ringRect = CGRect(x: center.x - 5.5, y: center.y - 5.5, width: 11, height: 11)
        ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.14, blue: 0.20, alpha: 0.82 * alphaScale).cgColor)
        ctx.fillEllipse(in: ringRect)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.72, green: 0.96, blue: 1.0, alpha: 0.96 * alphaScale).cgColor)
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

    private func drawReadoutPill(text: String, snapBadge: String?, anchor: CGPoint, in ctx: CGContext) {
        let mainFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let mainAttrs: [NSAttributedString.Key: Any] = [
            .font: mainFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.96)
        ]
        let mainStr = text as NSString
        let mainSize = mainStr.size(withAttributes: mainAttrs)

        let badgeFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: NSColor(calibratedRed: 0.62, green: 0.95, blue: 1.0, alpha: 1.0)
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
        ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.15, alpha: 0.90).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.42, green: 0.90, blue: 1.0, alpha: 0.55).cgColor)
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
            ctx.setFillColor(NSColor(calibratedRed: 0.12, green: 0.74, blue: 0.98, alpha: 0.28).cgColor)
            ctx.fillPath()

            (snapBadge as NSString).draw(
                at: NSPoint(x: bRect.minX + badgePadX, y: bRect.midY - badgeSize.height * 0.5 - 0.5),
                withAttributes: badgeAttrs
            )
        }
        ctx.restoreGState()
    }
}
