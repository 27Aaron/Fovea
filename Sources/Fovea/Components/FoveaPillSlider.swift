import AppKit

@MainActor
final class FoveaPillSlider: NSControl {
    private static let leadingIconHitWidth: CGFloat = 32

    var minimumValue: Double = 0 {
        didSet {
            if maximumValue <= minimumValue { maximumValue = minimumValue + 1 }
            currentValue = clamp(currentValue)
            needsDisplay = true
        }
    }

    var maximumValue: Double = 100 {
        didSet {
            if maximumValue <= minimumValue { maximumValue = minimumValue + 1 }
            currentValue = clamp(currentValue)
            needsDisplay = true
        }
    }

    var value: Double {
        get { currentValue }
        set {
            let clamped = clamp(newValue)
            guard abs(clamped - currentValue) > 0.0001 else { return }
            currentValue = clamped
            setAccessibilityValue(formattedValueText())
            needsDisplay = true
        }
    }

    var symbolName: String = "sun.max.fill" {
        didSet {
            if oldValue != symbolName { needsDisplay = true }
        }
    }

    var valueFormatter: ((Double) -> String)? {
        didSet { needsDisplay = true }
    }

    var isDimmedStyle: Bool = false {
        didSet {
            if oldValue != isDimmedStyle { needsDisplay = true }
        }
    }

    var customFillTint: NSColor? {
        didSet { needsDisplay = true }
    }

    var onLeadingIconClick: (() -> Void)? {
        didSet {
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }

    var isActivelyDragging: Bool {
        isDragging
    }

    var isUserInteracting: Bool {
        if isDragging { return true }
        // Prevents delayed DDC readbacks after mouseUp from snapping the slider back.
        if let end = lastDragEndTime, Date().timeIntervalSince(end) < 0.35 {
            return true
        }
        return false
    }

    var onValueChanged: ((Double, Bool) -> Void)?
    var onClickValueSelected: ((Double) -> Void)?
    var prefersSmoothClick: Bool = false
    var onDragStateChanged: ((Bool) -> Void)?

    private var currentValue: Double = 50
    private var isDragging = false
    private var lastDragEndTime: Date?
    private var isHovered = false
    private var isLeadingIconHovered = false
    private var isLeadingIconPressed = false
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configure() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        setAccessibilityRole(.slider)
        setAccessibilityValue(formattedValueText())
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: FoveaGestalt.sliderHeight)
        ])
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: FoveaGestalt.sliderHeight)
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setExternalValue(_ newValue: Double) {
        guard !isUserInteracting else { return }
        value = newValue
    }

    func resetInteractionState() {
        if isHovered || isLeadingIconHovered || isLeadingIconPressed {
            isHovered = false
            isLeadingIconHovered = false
            isLeadingIconPressed = false
            needsDisplay = true
        }
    }

    func reconcileHoverWithPointer() {
        let shouldHover = isEnabled && foveaIsPointerInsideVisibleRect
        if !shouldHover {
            resetInteractionState()
            return
        }
        let shouldIconHover: Bool
        if onLeadingIconClick != nil, let window {
            let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let local = convert(windowPoint, from: nil)
            shouldIconHover = bounds.contains(local) && local.x <= Self.leadingIconHitWidth
        } else {
            shouldIconHover = false
        }
        if !shouldIconHover && (isLeadingIconHovered || isLeadingIconPressed) {
            isLeadingIconHovered = false
            isLeadingIconPressed = false
            needsDisplay = true
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        resetInteractionState()
    }

    override func viewDidHide() {
        super.viewDidHide()
        resetInteractionState()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard onLeadingIconClick != nil else { return }
        let iconRect = NSRect(x: 0, y: 0, width: min(bounds.width, Self.leadingIconHitWidth), height: bounds.height)
        addCursorRect(iconRect, cursor: .pointingHand)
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
        if (isHovered || isLeadingIconHovered) && !foveaIsPointerInsideVisibleRect {
            resetInteractionState()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, foveaContainsEventLocation(event) else { return }
        isHovered = true
        updateLeadingIconHover(for: event)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        guard isEnabled else { return }
        let prev = isLeadingIconHovered
        updateLeadingIconHover(for: event)
        if prev != isLeadingIconHovered {
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        resetInteractionState()
    }

    private func updateLeadingIconHover(for event: NSEvent) {
        guard onLeadingIconClick != nil else {
            isLeadingIconHovered = false
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        isLeadingIconHovered = bounds.contains(local) && local.x <= Self.leadingIconHitWidth
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        let local = convert(event.locationInWindow, from: nil)

        if let iconClick = onLeadingIconClick, local.x <= Self.leadingIconHitWidth {
            isLeadingIconPressed = true
            needsDisplay = true

            var releasedInside = true
            while window.isVisible {
                guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else {
                    break
                }
                let pt = convert(next.locationInWindow, from: nil)
                let inside = bounds.contains(pt) && pt.x <= Self.leadingIconHitWidth + 4
                if next.type == .leftMouseDragged {
                    if isLeadingIconPressed != inside {
                        isLeadingIconPressed = inside
                        needsDisplay = true
                    }
                } else {
                    releasedInside = inside
                    break
                }
            }

            isLeadingIconPressed = false
            needsDisplay = true
            if releasedInside {
                iconClick()
            }
            return
        }

        isDragging = true
        onDragStateChanged?(true)

        let downPoint = event.locationInWindow
        let deferUntilDrag = prefersSmoothClick && onClickValueSelected != nil
        var dragConfirmed = !deferUntilDrag

        if dragConfirmed {
            updateValue(forWindowPoint: downPoint, continuous: true)
        }

        while window.isVisible {
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else {
                break
            }
            if next.type == .leftMouseDragged {
                if !dragConfirmed {
                    let dx = next.locationInWindow.x - downPoint.x
                    let dy = next.locationInWindow.y - downPoint.y
                    if hypot(dx, dy) > 3.0 {
                        dragConfirmed = true
                    }
                }
                if dragConfirmed {
                    updateValue(forWindowPoint: next.locationInWindow, continuous: true)
                }
            } else {
                if dragConfirmed {
                    updateValue(forWindowPoint: next.locationInWindow, continuous: false)
                } else {
                    let target = valueForWindowPoint(next.locationInWindow)
                    currentValue = clamp(target)
                    setAccessibilityValue(formattedValueText())
                    needsDisplay = true
                    onClickValueSelected?(currentValue)
                    if let action {
                        sendAction(action, to: target)
                    }
                }
                break
            }
        }

        isDragging = false
        lastDragEndTime = Date()
        onDragStateChanged?(false)
        needsDisplay = true
    }

    override var focusRingMaskBounds: NSRect {
        bounds
    }

    override func drawFocusRingMask() {
        let radius = bounds.height * 0.5
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func accessibilityPerformIncrement() -> Bool {
        guard isEnabled else { return false }
        let step = max(1.0, (maximumValue - minimumValue) / 20.0)
        lastDragEndTime = Date()
        setUserValue(currentValue + step, continuous: false)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard isEnabled else { return false }
        let step = max(1.0, (maximumValue - minimumValue) / 20.0)
        lastDragEndTime = Date()
        setUserValue(currentValue - step, continuous: false)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else {
            super.keyDown(with: event)
            return
        }
        let step = max(1.0, (maximumValue - minimumValue) / 20.0)
        switch event.keyCode {
        case 123: // Left arrow
            lastDragEndTime = Date()
            setUserValue(currentValue - step, continuous: false)
        case 124: // Right arrow
            lastDragEndTime = Date()
            setUserValue(currentValue + step, continuous: false)
        case 46 where event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty: // M for mute toggle
            if let iconClick = onLeadingIconClick {
                iconClick()
            } else {
                super.keyDown(with: event)
            }
        default:
            super.keyDown(with: event)
        }
    }

    private func valueForWindowPoint(_ point: NSPoint) -> Double {
        let local = convert(point, from: nil)
        let knobDiameter = bounds.height
        let travelWidth = max(1, bounds.width - knobDiameter)
        let normalized = min(1.0, max(0.0, Double((local.x - knobDiameter * 0.5) / travelWidth)))
        return minimumValue + normalized * (maximumValue - minimumValue)
    }

    private func updateValue(forWindowPoint point: NSPoint, continuous: Bool) {
        setUserValue(valueForWindowPoint(point), continuous: continuous)
    }

    private func setUserValue(_ raw: Double, continuous: Bool) {
        let clamped = clamp(raw)
        let changed = abs(clamped - currentValue) > 0.0001
        currentValue = clamped
        if changed || !continuous {
            setAccessibilityValue(formattedValueText())
            needsDisplay = true
            onValueChanged?(currentValue, continuous)
            if let action {
                sendAction(action, to: target)
            }
        }
    }

    private func clamp(_ v: Double) -> Double {
        min(maximumValue, max(minimumValue, v))
    }

    private var normalizedFraction: Double {
        let span = maximumValue - minimumValue
        guard span > 0 else { return 0 }
        return min(1.0, max(0.0, (currentValue - minimumValue) / span))
    }

    private func formattedValueText() -> String {
        if let valueFormatter {
            return valueFormatter(currentValue)
        }
        return "\(Int(currentValue.rounded()))%"
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        guard rect.width > 8, rect.height > 4 else { return }

        let radius = rect.height / 2
        let isDark = foveaIsDarkAppearance
        let fraction = normalizedFraction

        let trackPath = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let trackFillColor: NSColor
        let trackBorderColor: NSColor
        if isDark {
            trackFillColor = NSColor.white.withAlphaComponent(isHovered || isDragging ? 0.145 : 0.115)
            trackBorderColor = NSColor.white.withAlphaComponent(isHovered || isDragging ? 0.16 : 0.10)
        } else {
            trackFillColor = NSColor.black.withAlphaComponent(isHovered || isDragging ? 0.105 : 0.08)
            trackBorderColor = NSColor.black.withAlphaComponent(isHovered || isDragging ? 0.13 : 0.09)
        }

        trackFillColor.setFill()
        trackPath.fill()

        if minimumValue < 0 && maximumValue > 0 {
            let zeroFrac = (0 - minimumValue) / (maximumValue - minimumValue)
            let zeroX = rect.minX + radius + CGFloat(zeroFrac) * (rect.width - rect.height)
            let tickRect = NSRect(x: zeroX - 0.75, y: rect.minY + 5, width: 1.5, height: rect.height - 10)
            let tickColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.24)
            tickColor.setFill()
            NSBezierPath(roundedRect: tickRect, xRadius: 0.75, yRadius: 0.75).fill()
        }

        if minimumValue < 100 && maximumValue > 100 {
            let sdrTopFrac = (100 - minimumValue) / (maximumValue - minimumValue)
            let sdrTopX = rect.minX + radius + CGFloat(sdrTopFrac) * (rect.width - rect.height)
            let tickRect = NSRect(x: sdrTopX - 0.75, y: rect.minY + 5, width: 1.5, height: rect.height - 10)
            let tickColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.26)
            tickColor.setFill()
            NSBezierPath(roundedRect: tickRect, xRadius: 0.75, yRadius: 0.75).fill()
        }

        // Keep fill at least one pill-diameter wide so the leading icon stays inside it.
        let fillWidth = max(rect.height, rect.height + CGFloat(fraction) * (rect.width - rect.height))
        let fillRect = NSRect(x: rect.minX, y: rect.minY, width: min(rect.width, fillWidth), height: rect.height)
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)

        ctx.saveGState()
        trackPath.addClip()

        let activeFillColor: NSColor
        if !isEnabled || isDimmedStyle {
            activeFillColor = isDark
                ? NSColor.white.withAlphaComponent(0.26)
                : NSColor.white.withAlphaComponent(0.68)
        } else if let customFillTint {
            activeFillColor = activeFillTintColor(customFillTint, isDark: isDark)
        } else {
            activeFillColor = isDark
                ? NSColor.white.withAlphaComponent(isDragging ? 0.97 : 0.92)
                : NSColor.white.withAlphaComponent(0.98)
        }

        if !isDark && isEnabled && !isDimmedStyle {
            ctx.saveGState()
            let knobRect = NSRect(
                x: fillRect.maxX - rect.height,
                y: fillRect.minY,
                width: rect.height,
                height: rect.height
            )
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.14)
            shadow.shadowOffset = NSSize(width: -0.5, height: 0)
            shadow.shadowBlurRadius = 3
            shadow.set()
            activeFillColor.setFill()
            NSBezierPath(ovalIn: knobRect.insetBy(dx: 0.5, dy: 0.5)).fill()
            ctx.restoreGState()
        }

        activeFillColor.setFill()
        fillPath.fill()

        if !isDark {
            NSColor.black.withAlphaComponent(0.08).setStroke()
            fillPath.lineWidth = 0.75
            fillPath.stroke()
        }

        if onLeadingIconClick != nil && (isLeadingIconHovered || isLeadingIconPressed) {
            let haloInset: CGFloat = 3
            let haloDiameter = rect.height - haloInset * 2
            let haloRect = NSRect(x: rect.minX + haloInset, y: rect.minY + haloInset, width: haloDiameter, height: haloDiameter)
            let haloColor: NSColor
            if isDimmedStyle && isDark {
                haloColor = NSColor.white.withAlphaComponent(isLeadingIconPressed ? 0.24 : 0.14)
            } else {
                haloColor = NSColor.black.withAlphaComponent(isLeadingIconPressed ? 0.15 : 0.085)
            }
            haloColor.setFill()
            NSBezierPath(ovalIn: haloRect).fill()
        }

        ctx.restoreGState()

        trackBorderColor.setStroke()
        trackPath.lineWidth = 0.5
        trackPath.stroke()

        let overTrackColor: NSColor
        let overFillColor: NSColor
        if isDark {
            overTrackColor = NSColor.white.withAlphaComponent(isEnabled ? 0.78 : 0.40)
            overFillColor = (customFillTint != nil || isDimmedStyle)
                ? NSColor.white.withAlphaComponent(isDimmedStyle ? 0.85 : 0.95)
                : NSColor(calibratedWhite: 0.12, alpha: isEnabled ? 0.90 : 0.55)
        } else {
            overTrackColor = NSColor.black.withAlphaComponent(isEnabled ? 0.58 : 0.30)
            overFillColor = (customFillTint != nil)
                ? NSColor.white.withAlphaComponent(0.96)
                : NSColor.black.withAlphaComponent(isEnabled ? (isDimmedStyle ? 0.58 : 0.76) : 0.45)
        }

        ctx.saveGState()
        trackPath.addClip()
        drawLeadingIcon(in: rect, color: overFillColor)
        let samePolarityOverlay = isDark && (customFillTint != nil || isDimmedStyle)
        drawValueText(
            in: rect,
            fillMaxX: fillRect.maxX,
            overTrackColor: overTrackColor,
            overFillColor: overFillColor,
            samePolarityOverlay: samePolarityOverlay
        )
        ctx.restoreGState()
    }

    private func activeFillTintColor(_ tint: NSColor, isDark: Bool) -> NSColor {
        tint.withAlphaComponent(isDark ? 0.88 : 0.86)
    }

    private func drawLeadingIcon(in rect: NSRect, color: NSColor) {
        let iconBox = min(16, max(12, rect.height - 8))
        let symbolPointSize: CGFloat = rect.height < 24 ? 10.5 : 12
        if let symbolImage = foveaCenteredSymbolImage(symbolName, pointSize: symbolPointSize, weight: .semibold, boxSize: iconBox) {
            let tinted = tintedTemplateImage(symbolImage, color: color)
            let imgSize = tinted.size
            let imgOrigin = NSPoint(
                x: round((rect.minX + (rect.height - imgSize.width) * 0.5) * 2.0) / 2.0,
                y: round((rect.midY - imgSize.height * 0.5) * 2.0) / 2.0
            )
            tinted.draw(
                in: NSRect(origin: imgOrigin, size: imgSize),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
        }
    }

    private func drawValueText(
        in rect: NSRect,
        fillMaxX: CGFloat,
        overTrackColor: NSColor,
        overFillColor: NSColor,
        samePolarityOverlay: Bool
    ) {
        let text = formattedValueText() as NSString
        guard text.length > 0 else { return }

        let baseAttrs: [NSAttributedString.Key: Any] = [.font: FoveaTypography.sliderValue]
        let textSize = text.size(withAttributes: baseAttrs)
        let defaultRightX = rect.maxX - textSize.width - 13
        let minInsideFillX = rect.minX + rect.height + 6
        let capClearance: CGFloat = 10

        let textX: CGFloat
        let textColor: NSColor

        if samePolarityOverlay {
            // Both track and fill use light ink in dark mode; keep the trailing label steady.
            textX = defaultRightX
            textColor = (fillMaxX >= defaultRightX) ? overFillColor : overTrackColor
        } else if fillMaxX >= defaultRightX + textSize.width + 6 {
            // Fill fully covers the default trailing label area.
            textX = defaultRightX
            textColor = overFillColor
        } else if fillMaxX <= defaultRightX - 4 {
            // Fill stays cleanly to the left of the trailing label.
            textX = defaultRightX
            textColor = overTrackColor
        } else if fillMaxX - textSize.width - capClearance >= minInsideFillX {
            // Keep the label completely inside the fill cap so glyphs are never split across the edge.
            textX = min(defaultRightX, fillMaxX - textSize.width - capClearance)
            textColor = overFillColor
        } else {
            textX = defaultRightX
            textColor = (fillMaxX >= defaultRightX + textSize.width * 0.5) ? overFillColor : overTrackColor
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: FoveaTypography.sliderValue,
            .foregroundColor: textColor
        ]
        let textRect = NSRect(
            x: textX,
            y: rect.midY - textSize.height * 0.5 - 0.5,
            width: ceil(textSize.width),
            height: ceil(textSize.height)
        )
        text.draw(in: textRect, withAttributes: attrs)
    }

    private func tintedTemplateImage(_ image: NSImage, color: NSColor) -> NSImage {
        let size = image.size
        return NSImage(size: size, flipped: false) { drawRect in
            image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            color.set()
            drawRect.fill(using: .sourceAtop)
            return true
        }
    }
}
