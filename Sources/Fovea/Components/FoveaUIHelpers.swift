import AppKit
import QuartzCore
import FoveaCore

@MainActor
private var foveaRoundedMaskCache: [Int: NSImage] = [:]

/// Returns a 9-slice stretchable continuous-corner mask image for NSVisualEffectView.
@MainActor
func foveaContinuousRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
    let key = Int((cornerRadius * 10).rounded())
    if let cached = foveaRoundedMaskCache[key] {
        return cached
    }
    let r = max(2, cornerRadius)
    let edge = r * 2 + 2
    let size = NSSize(width: edge, height: edge)
    let image = NSImage(size: size, flipped: false) { rect in
        NSColor.black.setFill()
        let path = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        path.fill()
        return true
    }
    image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
    image.resizingMode = .stretch
    foveaRoundedMaskCache[key] = image
    return image
}

@MainActor
final class FoveaNativeActionButton: NSControl {
    var onClick: (() -> Void)?

    var title: String {
        didSet {
            titleLabel.stringValue = title
            setAccessibilityLabel(title)
            invalidateIntrinsicContentSize()
        }
    }

    var isBusy: Bool = false {
        didSet {
            spinner.isHidden = !isBusy
            iconView.isHidden = isBusy || iconView.image == nil
            if isBusy {
                spinner.startAnimation(nil)
            } else {
                spinner.stopAnimation(nil)
            }
            isEnabled = !isBusy
            updateAppearance()
        }
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.45
            if !isEnabled {
                isHovered = false
                isPressed = false
            } else {
                reconcileHoverWithPointer()
            }
            updateAppearance()
        }
    }

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let stackView = NSStackView()
    private let sizeStyle: NSControl.ControlSize
    private var isProminent: Bool
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    private var buttonHeight: CGFloat {
        sizeStyle == .small ? 24 : 26
    }

    init(
        title: String,
        symbolName: String? = nil,
        controlSize: NSControl.ControlSize = .regular,
        isProminent: Bool = false
    ) {
        self.title = title
        self.sizeStyle = controlSize
        self.isProminent = isProminent
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = FoveaGestalt.inlineControlRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5

        iconView.imageScaling = .scaleNone
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        spinner.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = sizeStyle == .small
            ? NSFont.systemFont(ofSize: 12, weight: .regular)
            : NSFont.systemFont(ofSize: 13, weight: .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 4
        stackView.detachesHiddenViews = true
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(spinner)
        stackView.addArrangedSubview(iconView)
        stackView.addArrangedSubview(titleLabel)

        let hInset: CGFloat = sizeStyle == .small ? 9 : 11
        addSubview(stackView)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: buttonHeight),
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            stackView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: hInset),
            stackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -hInset)
        ])

        setSymbol(symbolName)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let hPad: CGFloat = sizeStyle == .small ? 18 : 22
        let contentW = ceil(stackView.fittingSize.width)
        return NSSize(width: max(48, contentW + hPad), height: buttonHeight)
    }

    func setProminent(_ prominent: Bool) {
        guard isProminent != prominent else { return }
        isProminent = prominent
        updateAppearance()
    }

    func setSymbol(_ symbolName: String?) {
        guard let symbolName else {
            iconView.image = nil
            iconView.isHidden = true
            invalidateIntrinsicContentSize()
            return
        }
        let pointSize: CGFloat = sizeStyle == .small ? 11 : 12
        iconView.image = foveaCenteredSymbolImage(symbolName, pointSize: pointSize, weight: .medium, boxSize: 13)
        iconView.isHidden = isBusy
        invalidateIntrinsicContentSize()
        updateAppearance()
    }

    func resetInteractionState() {
        if isHovered || isPressed {
            isHovered = false
            isPressed = false
            updateAppearance()
        }
    }

    func reconcileHoverWithPointer() {
        let shouldHover = isEnabled && foveaIsPointerInsideVisibleRect
        if !shouldHover && (isHovered || isPressed) {
            isHovered = false
            isPressed = false
            updateAppearance()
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
        if isHovered && !foveaIsPointerInsideVisibleRect {
            resetInteractionState()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, foveaContainsEventLocation(event) else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override var acceptsFirstResponder: Bool {
        isEnabled && !isBusy
    }

    override var focusRingMaskBounds: NSRect {
        bounds
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: FoveaGestalt.inlineControlRadius, yRadius: FoveaGestalt.inlineControlRadius).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, !isBusy else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            onClick?()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !isBusy else { return false }
        onClick?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, !isBusy else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        guard isEnabled, !isBusy, wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            foveaWithoutImplicitLayerActions {
                if self.isProminent {
                    let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor
                    let fill: NSColor
                    if self.isPressed {
                        fill = accent.blended(withFraction: 0.16, of: .black) ?? accent
                    } else if self.isHovered {
                        fill = accent.blended(withFraction: 0.12, of: .white) ?? accent
                    } else {
                        fill = accent
                    }
                    self.layer?.backgroundColor = fill.cgColor
                    self.layer?.borderColor = NSColor.white.withAlphaComponent(isDark ? 0.18 : 0.12).cgColor
                    self.layer?.shadowOpacity = 0
                    self.titleLabel.textColor = .white
                    self.iconView.contentTintColor = .white
                } else if isDark {
                    let bgAlpha: CGFloat = self.isPressed ? 0.22 : (self.isHovered ? 0.155 : 0.09)
                    let borderAlpha: CGFloat = highContrast
                        ? 0.34
                        : (self.isPressed ? 0.28 : (self.isHovered ? 0.22 : 0.13))
                    self.layer?.backgroundColor = NSColor.white.withAlphaComponent(bgAlpha).cgColor
                    self.layer?.borderColor = NSColor.white.withAlphaComponent(borderAlpha).cgColor
                    self.layer?.shadowOpacity = 0
                    self.titleLabel.textColor = .labelColor
                    self.iconView.contentTintColor = self.isHovered ? .labelColor : FoveaColor.subtleIcon
                } else {
                    let bgColor = self.isPressed
                        ? NSColor(calibratedWhite: 0.90, alpha: 1.0)
                        : (self.isHovered ? NSColor(calibratedWhite: 0.97, alpha: 1.0) : NSColor.white)
                    self.layer?.backgroundColor = bgColor.cgColor
                    self.layer?.borderColor = NSColor.black.withAlphaComponent(
                        highContrast ? 0.32 : (self.isHovered || self.isPressed ? 0.18 : 0.12)
                    ).cgColor
                    self.layer?.shadowColor = NSColor.black.cgColor
                    self.layer?.shadowOffset = CGSize(width: 0, height: -0.5)
                    self.layer?.shadowRadius = 0.8
                    self.layer?.shadowOpacity = 0.07
                    self.titleLabel.textColor = .labelColor
                    self.iconView.contentTintColor = self.isHovered ? .labelColor : FoveaColor.subtleIcon
                }
            }
        }
    }
}

@MainActor
func foveaWithoutImplicitLayerActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    body()
}

private struct FoveaCenteredSymbolKey: Hashable {
    let name: String
    let pointSizeTenths: Int
    let weightRaw: CGFloat
    let boxSizeTenths: Int
}

@MainActor
private var foveaCenteredSymbolCache: [FoveaCenteredSymbolKey: NSImage] = [:]

/// Centers an SF Symbol's alpha bounds in a cached square template image.
@MainActor
func foveaCenteredSymbolImage(
    _ name: String,
    pointSize: CGFloat,
    weight: NSFont.Weight = .medium,
    boxSize: CGFloat? = nil,
    accessibilityDescription: String? = nil
) -> NSImage? {
    let targetBox = boxSize ?? ceil(pointSize * 1.35)
    let key = FoveaCenteredSymbolKey(
        name: name,
        pointSizeTenths: Int((pointSize * 10).rounded()),
        weightRaw: weight.rawValue,
        boxSizeTenths: Int((targetBox * 10).rounded())
    )
    if let cached = foveaCenteredSymbolCache[key] {
        if let accessibilityDescription {
            let copy = (cached.copy() as? NSImage) ?? cached
            copy.accessibilityDescription = accessibilityDescription
            return copy
        }
        return cached
    }

    let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
    guard let src = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
        .withSymbolConfiguration(cfg) else {
        return nil
    }
    let srcSize = src.size
    guard srcSize.width > 0, srcSize.height > 0 else {
        src.isTemplate = true
        return src
    }

    let scale = 2
    let pw = max(1, Int(ceil(srcSize.width)) * scale)
    let ph = max(1, Int(ceil(srcSize.height)) * scale)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pw,
        pixelsHigh: ph,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        src.isTemplate = true
        return src
    }
    rep.size = NSSize(width: CGFloat(pw) / CGFloat(scale), height: CGFloat(ph) / CGFloat(scale))
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        src.isTemplate = true
        return src
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    src.draw(in: NSRect(origin: .zero, size: srcSize), from: .zero, operation: .sourceOver, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()

    var minX = pw
    var maxX = -1
    var minY = ph
    var maxY = -1
    for y in 0..<ph {
        for x in 0..<pw {
            if (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.08 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
    }
    guard maxX >= minX, maxY >= minY else {
        src.isTemplate = true
        return src
    }

    let glyphMinX = CGFloat(minX) / CGFloat(scale)
    let glyphMaxX = CGFloat(maxX + 1) / CGFloat(scale)
    let repH = CGFloat(ph) / CGFloat(scale)
    let glyphMinY = repH - CGFloat(maxY + 1) / CGFloat(scale)
    let glyphMaxY = repH - CGFloat(minY) / CGFloat(scale)
    let glyphW = max(1, glyphMaxX - glyphMinX)
    let glyphH = max(1, glyphMaxY - glyphMinY)

    let fitScale = min(1.0, min(targetBox / glyphW, targetBox / glyphH))
    let drawW = srcSize.width * fitScale
    let drawH = srcSize.height * fitScale
    let glyphCenterX = ((glyphMinX + glyphMaxX) * 0.5) * fitScale
    let glyphCenterY = ((glyphMinY + glyphMaxY) * 0.5) * fitScale
    let drawOriginX = round((targetBox * 0.5 - glyphCenterX) * 2.0) / 2.0
    let drawOriginY = round((targetBox * 0.5 - glyphCenterY) * 2.0) / 2.0

    let centered = NSImage(size: NSSize(width: targetBox, height: targetBox), flipped: false) { _ in
        src.draw(
            in: NSRect(x: drawOriginX, y: drawOriginY, width: drawW, height: drawH),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        return true
    }
    centered.isTemplate = true
    foveaCenteredSymbolCache[key] = centered
    if let accessibilityDescription {
        let copy = (centered.copy() as? NSImage) ?? centered
        copy.accessibilityDescription = accessibilityDescription
        return copy
    }
    return centered
}

extension NSView {
    var foveaIsDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    func foveaContainsEventLocation(_ event: NSEvent) -> Bool {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else { return false }
        let mouseScreen = NSEvent.mouseLocation
        let topWindow = NSWindow.windowNumber(at: mouseScreen, belowWindowWithWindowNumber: 0)
        guard topWindow == window.windowNumber else { return false }
        let localPoint = convert(event.locationInWindow, from: nil)
        return visibleRect.contains(localPoint)
    }

    var foveaIsPointerInsideVisibleRect: Bool {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else { return false }
        let mouseScreen = NSEvent.mouseLocation
        let topWindow = NSWindow.windowNumber(at: mouseScreen, belowWindowWithWindowNumber: 0)
        guard topWindow == window.windowNumber else { return false }
        let windowPoint = window.convertPoint(fromScreen: mouseScreen)
        let localPoint = convert(windowPoint, from: nil)
        return visibleRect.contains(localPoint)
    }
}

@MainActor
final class FlippedClipView: NSClipView {
    /// Temporarily expands scroll bounds during coordinated drawer animations so scroll and height animate in lockstep.
    var animatedMinDocumentHeight: CGFloat?

    override var isFlipped: Bool { true }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        guard let minDocH = animatedMinDocumentHeight,
              let docView = documentView,
              minDocH > docView.frame.height else {
            return super.constrainBoundsRect(proposedBounds)
        }
        var rect = proposedBounds
        let maxX = max(0, docView.frame.width - rect.width)
        let maxY = max(0, minDocH - rect.height)
        rect.origin.x = min(maxX, max(0, rect.origin.x))
        rect.origin.y = min(maxY, max(0, rect.origin.y))
        return rect
    }
}

@MainActor
final class FlippedStackContainerView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class FoveaOverlayScrollView: NSScrollView {
    var onDidTile: (() -> Void)?
    private var isEnforcingOverlay = false

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        super.scrollerStyle = .overlay
        autohidesScrollers = true
        verticalScroller?.controlSize = .mini
    }

    override func tile() {
        guard !isEnforcingOverlay else {
            super.tile()
            return
        }
        isEnforcingOverlay = true
        if super.scrollerStyle != .overlay {
            super.scrollerStyle = .overlay
        }
        super.tile()
        verticalScroller?.controlSize = .mini
        isEnforcingOverlay = false
        onDidTile?()
    }
}

@MainActor
final class FoveaBottomOverflowFadeView: NSView {
    enum Edge {
        case top
        case bottom
    }

    private let hairlineInset: CGFloat
    private let edge: Edge

    init(hairlineInset: CGFloat = FoveaGestalt.panelPadding, edge: Edge = .bottom) {
        self.hairlineInset = hairlineInset
        self.edge = edge
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = foveaIsDarkAppearance
        let edgeColor = isDark
            ? NSColor.black.withAlphaComponent(0.42)
            : NSColor.black.withAlphaComponent(0.11)
        let gradient = NSGradient(starting: edgeColor, ending: .clear)
        gradient?.draw(in: bounds, angle: edge == .bottom ? 90 : 270)

        if edge == .bottom {
            let hairline = (isDark ? NSColor.white : NSColor.black)
                .withAlphaComponent(isDark ? 0.07 : 0.05)
            hairline.setFill()
            NSRect(
                x: hairlineInset,
                y: 0,
                width: max(0, bounds.width - hairlineInset * 2),
                height: 0.5
            ).fill()
        }
    }
}

@MainActor
final class FoveaIconTileView: NSView {
    private let iconView = NSImageView()
    private let dimension: CGFloat
    private var tintColor: NSColor

    init(
        symbolName: String,
        tint: NSColor = .controlAccentColor,
        pointSize: CGFloat = 13,
        weight: NSFont.Weight = .semibold,
        dimension: CGFloat = FoveaGestalt.iconButtonSize
    ) {
        self.dimension = dimension
        self.tintColor = tint
        super.init(frame: NSRect(x: 0, y: 0, width: dimension, height: dimension))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = FoveaGestalt.controlRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75

        iconView.imageScaling = .scaleNone
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        setSymbol(symbolName, tint: tint, pointSize: pointSize, weight: weight)

        let box = min(dimension - 8, 18)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: dimension),
            heightAnchor.constraint(equalToConstant: dimension),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: box),
            iconView.heightAnchor.constraint(equalToConstant: box)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: dimension, height: dimension)
    }

    func setSymbol(
        _ symbolName: String,
        tint: NSColor? = nil,
        pointSize: CGFloat = 13,
        weight: NSFont.Weight = .semibold
    ) {
        if let tint {
            tintColor = tint
        }
        let box = min(dimension - 8, 18)
        iconView.image = foveaCenteredSymbolImage(symbolName, pointSize: pointSize, weight: weight, boxSize: box)
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            foveaWithoutImplicitLayerActions {
                self.layer?.backgroundColor = self.tintColor
                    .withAlphaComponent(isDark ? 0.22 : 0.14).cgColor
                self.layer?.borderColor = self.tintColor
                    .withAlphaComponent(isDark ? 0.32 : 0.22).cgColor
            }
            self.iconView.contentTintColor = isDark
                ? (self.tintColor.blended(withFraction: 0.28, of: .white) ?? self.tintColor)
                : self.tintColor
        }
    }
}

@MainActor
final class FoveaNeutralIconWellView: NSView {
    private let iconView = NSImageView()
    private let dimension: CGFloat

    var isAccented: Bool = false {
        didSet {
            if oldValue != isAccented {
                updateAppearance()
            }
        }
    }

    init(dimension: CGFloat = 32) {
        self.dimension = dimension
        super.init(frame: NSRect(x: 0, y: 0, width: dimension, height: dimension))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = FoveaGestalt.controlRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5

        iconView.imageScaling = .scaleNone
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: dimension),
            heightAnchor.constraint(equalToConstant: dimension),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: dimension, height: dimension)
    }

    func setSymbol(_ symbolName: String, accessibilityDescription: String? = nil) {
        iconView.image = foveaCenteredSymbolImage(
            symbolName,
            pointSize: 14,
            weight: .medium,
            boxSize: 20,
            accessibilityDescription: accessibilityDescription
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            if self.isAccented {
                foveaWithoutImplicitLayerActions {
                    self.layer?.backgroundColor = NSColor.controlAccentColor
                        .withAlphaComponent(isDark ? 0.20 : 0.12).cgColor
                    self.layer?.borderColor = NSColor.controlAccentColor
                        .withAlphaComponent(isDark ? 0.42 : 0.28).cgColor
                }
                self.iconView.contentTintColor = isDark
                    ? (NSColor.controlAccentColor.blended(withFraction: 0.40, of: .white) ?? .controlAccentColor)
                    : .controlAccentColor
            } else {
                let base: NSColor = isDark ? .white : .black
                foveaWithoutImplicitLayerActions {
                    self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.075 : 0.045).cgColor
                    self.layer?.borderColor = base.withAlphaComponent(isDark ? 0.09 : 0.06).cgColor
                }
                self.iconView.contentTintColor = base.withAlphaComponent(isDark ? 0.78 : 0.64)
            }
        }
    }
}

@MainActor
final class FoveaCardContainerView: NSView {
    enum SurfaceStyle {
        case panel
        case settings
    }

    var surfaceStyle: SurfaceStyle = .panel {
        didSet {
            if oldValue != surfaceStyle {
                cornerRadius = surfaceStyle == .settings ? 10 : FoveaGestalt.cardRadius
                updateAppearanceColors(animated: false)
            }
        }
    }

    var cornerRadius: CGFloat = FoveaGestalt.cardRadius {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    var isHighlightedBorder: Bool = false {
        didSet {
            if oldValue != isHighlightedBorder {
                updateAppearanceColors(animated: false)
            }
        }
    }

    private var isSuppressingAppearanceUpdates = false

    var isHoveredHighlight: Bool = false {
        didSet {
            if !isSuppressingAppearanceUpdates && oldValue != isHoveredHighlight {
                updateAppearanceColors(animated: true)
            }
        }
    }

    var isActiveExpanded: Bool = false {
        didSet {
            if !isSuppressingAppearanceUpdates && oldValue != isActiveExpanded {
                updateAppearanceColors(animated: true)
            }
        }
    }

    func setHoveredHighlight(_ hovered: Bool, animated: Bool) {
        guard isHoveredHighlight != hovered else { return }
        isSuppressingAppearanceUpdates = true
        isHoveredHighlight = hovered
        isSuppressingAppearanceUpdates = false
        updateAppearanceColors(animated: animated)
    }

    func setActiveExpanded(_ active: Bool, animated: Bool) {
        guard isActiveExpanded != active else { return }
        isSuppressingAppearanceUpdates = true
        isActiveExpanded = active
        isSuppressingAppearanceUpdates = false
        updateAppearanceColors(animated: animated)
    }

    // Single transition prevents a 1-frame blink between hover and expanded states.
    func transitionState(hovered: Bool, activeExpanded: Bool, animated: Bool) {
        guard isHoveredHighlight != hovered || isActiveExpanded != activeExpanded else { return }
        isSuppressingAppearanceUpdates = true
        isHoveredHighlight = hovered
        isActiveExpanded = activeExpanded
        isSuppressingAppearanceUpdates = false
        updateAppearanceColors(animated: animated)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configure() {
        wantsLayer = true
        clipsToBounds = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        layer?.masksToBounds = true
        updateAppearanceColors(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors(animated: false)
    }

    private func updateAppearanceColors(animated: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let targetBg: CGColor
            let targetBorder: CGColor

            if self.surfaceStyle == .settings {
                if isDark {
                    targetBg = NSColor.white.withAlphaComponent(0.045).cgColor
                    targetBorder = NSColor.white.withAlphaComponent(highContrast ? 0.22 : 0.085).cgColor
                } else {
                    targetBg = NSColor.controlBackgroundColor.withAlphaComponent(0.75).cgColor
                    targetBorder = NSColor.black.withAlphaComponent(highContrast ? 0.22 : 0.075).cgColor
                }
            } else if isDark {
                let bgAlpha: CGFloat
                let borderAlpha: CGFloat
                if self.isActiveExpanded {
                    bgAlpha = 0.075
                    borderAlpha = highContrast ? 0.24 : 0.12
                } else if self.isHoveredHighlight {
                    bgAlpha = 0.068
                    borderAlpha = highContrast ? 0.20 : 0.10
                } else {
                    bgAlpha = 0.048
                    borderAlpha = highContrast ? 0.16 : 0.065
                }
                targetBg = NSColor.white.withAlphaComponent(bgAlpha).cgColor
                if self.isHighlightedBorder {
                    targetBorder = NSColor.controlAccentColor
                        .withAlphaComponent(self.isActiveExpanded || self.isHoveredHighlight ? 0.52 : 0.38).cgColor
                } else {
                    targetBorder = NSColor.white.withAlphaComponent(borderAlpha).cgColor
                }
            } else {
                let bgAlpha: CGFloat
                let borderAlpha: CGFloat
                if self.isActiveExpanded {
                    bgAlpha = 0.84
                    borderAlpha = highContrast ? 0.22 : 0.095
                } else if self.isHoveredHighlight {
                    bgAlpha = 0.76
                    borderAlpha = highContrast ? 0.18 : 0.08
                } else {
                    bgAlpha = 0.62
                    borderAlpha = highContrast ? 0.15 : 0.055
                }
                targetBg = NSColor.white.withAlphaComponent(bgAlpha).cgColor
                if self.isHighlightedBorder {
                    targetBorder = NSColor.controlAccentColor
                        .withAlphaComponent(self.isActiveExpanded || self.isHoveredHighlight ? 0.48 : 0.36).cgColor
                } else {
                    targetBorder = NSColor.black.withAlphaComponent(borderAlpha).cgColor
                }
            }

            CATransaction.begin()
            if animated {
                CATransaction.setAnimationDuration(FoveaMotion.hoverHighlightDuration)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            } else {
                CATransaction.setDisableActions(true)
            }
            self.layer?.backgroundColor = targetBg
            self.layer?.borderColor = targetBorder
            CATransaction.commit()
        }
    }
}

@MainActor
final class FoveaInsetGroupView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        clipsToBounds = true
        layer?.cornerRadius = FoveaGestalt.controlRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        layer?.masksToBounds = true
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            let base: NSColor = isDark ? .white : .black
            foveaWithoutImplicitLayerActions {
                self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.05 : 0.032).cgColor
                self.layer?.borderColor = base.withAlphaComponent(isDark ? 0.09 : 0.07).cgColor
            }
        }
    }
}

@MainActor
final class FoveaSeparatorView: NSView {
    private let hairlineAlpha: CGFloat

    init(thickness: CGFloat = 1.0, alpha: CGFloat = 0.08, horizontal: Bool = true, length: CGFloat? = nil) {
        self.hairlineAlpha = alpha
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        if horizontal {
            heightAnchor.constraint(equalToConstant: thickness).isActive = true
            if let length {
                widthAnchor.constraint(equalToConstant: length).isActive = true
            }
        } else {
            widthAnchor.constraint(equalToConstant: thickness).isActive = true
            if let length {
                heightAnchor.constraint(equalToConstant: length).isActive = true
            }
        }
        updateColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor = self.foveaIsDarkAppearance ? .white : .black
            foveaWithoutImplicitLayerActions {
                self.layer?.backgroundColor = color.withAlphaComponent(self.hairlineAlpha).cgColor
            }
        }
    }
}

@MainActor
final class FoveaStatusDotView: NSView {
    private var dotColor: NSColor
    private let diameter: CGFloat

    init(color: NSColor, diameter: CGFloat = 7) {
        self.dotColor = color
        self.diameter = diameter
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = diameter * 0.5
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)
        updateColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: diameter, height: diameter)
    }

    func setColor(_ color: NSColor) {
        dotColor = color
        updateColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            foveaWithoutImplicitLayerActions {
                self.layer?.backgroundColor = self.dotColor.cgColor
            }
        }
    }
}

@MainActor
final class FoveaBadgeView: NSView {
    enum Style {
        case neutral
        case accent
        case indigo
        case green
        case teal
        case orange
        case red
    }

    private let label = NSTextField(labelWithString: "")
    private var style: Style = .neutral
    private let isCompact: Bool
    private let isPill: Bool
    private let fixedHeight: CGFloat?

    var text: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            invalidateIntrinsicContentSize()
        }
    }

    init(
        text: String = "",
        style: Style = .neutral,
        compact: Bool = false,
        isPill: Bool = false,
        fixedHeight: CGFloat? = nil
    ) {
        self.style = style
        self.isCompact = compact
        self.isPill = isPill
        self.fixedHeight = fixedHeight
        super.init(frame: .zero)
        configure(text: text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func set(text: String, style: Style) {
        self.style = style
        self.label.stringValue = text
        updateAppearanceColors()
        invalidateIntrinsicContentSize()
    }

    private func configure(text: String) {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = isCompact ? FoveaGestalt.badgeRadius : 6
        layer?.cornerCurve = .continuous

        label.stringValue = text
        label.font = isCompact ? FoveaTypography.badgeCompact : FoveaTypography.badge
        label.alignment = .center
        label.usesSingleLineMode = true
        label.cell?.wraps = false
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        let hPad: CGFloat = fixedHeight != nil ? 4 : (isPill ? 7 : (isCompact ? 4 : 5))
        let vPad: CGFloat = isCompact ? 2 : 3
        addSubview(label)
        var constraints: [NSLayoutConstraint] = [
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: hPad),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -hPad),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ]
        if let fixedHeight {
            constraints.append(heightAnchor.constraint(equalToConstant: fixedHeight))
        } else {
            constraints.append(label.topAnchor.constraint(equalTo: topAnchor, constant: vPad))
            constraints.append(label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vPad))
        }
        NSLayoutConstraint.activate(constraints)

        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        updateAppearanceColors()
    }

    override func layout() {
        super.layout()
        if isPill {
            layer?.cornerRadius = bounds.height * 0.5
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    private func updateAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            foveaWithoutImplicitLayerActions {
                switch self.style {
                case .neutral:
                    let bgAlpha: CGFloat = self.fixedHeight != nil
                        ? (isDark ? 0.035 : 0.028)
                        : (isDark ? 0.085 : 0.055)
                    let fgAlpha: CGFloat = self.fixedHeight != nil
                        ? (isDark ? 0.48 : 0.44)
                        : (isDark ? 0.68 : 0.56)
                    self.layer?.backgroundColor = (isDark ? NSColor.white : NSColor.black)
                        .withAlphaComponent(bgAlpha).cgColor
                    self.label.textColor = (isDark ? NSColor.white : NSColor.black)
                        .withAlphaComponent(fgAlpha)
                case .accent:
                    self.layer?.backgroundColor = NSColor.controlAccentColor
                        .withAlphaComponent(isDark ? 0.24 : 0.14).cgColor
                    self.label.textColor = isDark
                        ? NSColor.controlAccentColor.blended(withFraction: 0.25, of: .white) ?? .controlAccentColor
                        : .controlAccentColor
                case .indigo:
                    self.layer?.backgroundColor = NSColor.systemIndigo
                        .withAlphaComponent(isDark ? 0.28 : 0.15).cgColor
                    self.label.textColor = isDark
                        ? NSColor.systemIndigo.blended(withFraction: 0.35, of: .white) ?? .systemIndigo
                        : .systemIndigo
                case .green:
                    self.layer?.backgroundColor = NSColor.systemGreen
                        .withAlphaComponent(isDark ? 0.24 : 0.15).cgColor
                    self.label.textColor = isDark
                        ? NSColor.systemGreen.blended(withFraction: 0.25, of: .white) ?? .systemGreen
                        : NSColor.systemGreen.blended(withFraction: 0.25, of: .black) ?? .systemGreen
                case .teal:
                    self.layer?.backgroundColor = NSColor.systemTeal
                        .withAlphaComponent(isDark ? 0.26 : 0.16).cgColor
                    self.label.textColor = isDark
                        ? NSColor.systemTeal.blended(withFraction: 0.25, of: .white) ?? .systemTeal
                        : NSColor.systemTeal.blended(withFraction: 0.30, of: .black) ?? .systemTeal
                case .orange:
                    self.layer?.backgroundColor = NSColor.systemOrange
                        .withAlphaComponent(isDark ? 0.25 : 0.16).cgColor
                    self.label.textColor = isDark
                        ? NSColor.systemOrange.blended(withFraction: 0.22, of: .white) ?? .systemOrange
                        : NSColor.systemOrange.blended(withFraction: 0.25, of: .black) ?? .systemOrange
                case .red:
                    self.layer?.backgroundColor = NSColor.systemRed
                        .withAlphaComponent(isDark ? 0.26 : 0.15).cgColor
                    self.label.textColor = isDark
                        ? NSColor.systemRed.blended(withFraction: 0.28, of: .white) ?? .systemRed
                        : NSColor.systemRed.blended(withFraction: 0.18, of: .black) ?? .systemRed
                }
            }
        }
    }
}

@MainActor
final class FoveaIconButton: NSControl {
    var onClick: (() -> Void)?

    private let iconContainer = NSView()
    private let iconView = NSImageView()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false
    private var isIconRotatedDown = false
    private let dimension: CGFloat
    private let iconBoxSize: CGFloat

    var isActiveState: Bool = false {
        didSet { updateAppearance() }
    }

    var customIconTint: NSColor? {
        didSet { updateAppearance() }
    }

    init(
        symbolName: String,
        accessibilityLabel: String,
        tooltip: String? = nil,
        pointSize: CGFloat = 12.5,
        weight: NSFont.Weight = .medium,
        dimension: CGFloat = FoveaGestalt.iconButtonSize
    ) {
        self.dimension = dimension
        self.iconBoxSize = min(dimension - 8, 16)
        super.init(frame: NSRect(x: 0, y: 0, width: dimension, height: dimension))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = FoveaGestalt.controlRadius
        layer?.cornerCurve = .continuous

        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconContainer)

        // Manual frame avoids Auto Layout conflicting with frameCenterRotation.
        iconView.translatesAutoresizingMaskIntoConstraints = true
        iconView.frame = NSRect(x: 0, y: 0, width: iconBoxSize, height: iconBoxSize)
        iconView.imageScaling = .scaleNone
        iconContainer.addSubview(iconView)

        setSymbol(symbolName, pointSize: pointSize, weight: weight)
        setAccessibilityRole(.button)
        setAccessibilityLabel(accessibilityLabel)
        self.toolTip = tooltip ?? accessibilityLabel

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: dimension),
            heightAnchor.constraint(equalToConstant: dimension),
            iconContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconContainer.widthAnchor.constraint(equalToConstant: iconBoxSize),
            iconContainer.heightAnchor.constraint(equalToConstant: iconBoxSize)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: dimension, height: dimension)
    }

    func setSymbol(_ name: String, pointSize: CGFloat = 12.5, weight: NSFont.Weight = .medium) {
        iconView.image = foveaCenteredSymbolImage(name, pointSize: pointSize, weight: weight, boxSize: iconBoxSize)
    }

    func setIconRotation(
        expanded: Bool,
        animated: Bool,
        duration: CFTimeInterval = FoveaMotion.cardExpandDuration,
        timingFunction: CAMediaTimingFunction = FoveaMotion.silkyDeceleration
    ) {
        isIconRotatedDown = expanded
        // Non-flipped coordinates: -90 deg rotates clockwise.
        let targetDegrees: CGFloat = expanded ? -90 : 0
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = timingFunction
                ctx.allowsImplicitAnimation = true
                iconView.animator().frameCenterRotation = targetDegrees
            }
        } else {
            iconView.frameCenterRotation = targetDegrees
        }
    }

    func resetInteractionState() {
        if isHovered || isPressed {
            isHovered = false
            isPressed = false
            updateAppearance()
        }
    }

    func reconcileHoverWithPointer() {
        let shouldHover = isEnabled && foveaIsPointerInsideVisibleRect
        if !shouldHover && (isHovered || isPressed) {
            isHovered = false
            isPressed = false
            updateAppearance()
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
        if isHovered && !foveaIsPointerInsideVisibleRect {
            resetInteractionState()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, foveaContainsEventLocation(event) else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override var acceptsFirstResponder: Bool {
        isEnabled
    }

    override var focusRingMaskBounds: NSRect {
        bounds
    }

    override func drawFocusRingMask() {
        let radius = layer?.cornerRadius ?? (bounds.height * 0.5)
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            triggerClick()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        triggerClick()
        return true
    }

    private func triggerClick() {
        onClick?()
        if let action {
            sendAction(action, to: target)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        guard isEnabled, wasPressed else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if inside {
            triggerClick()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.42
            if !isEnabled {
                isHovered = false
                isPressed = false
            } else {
                reconcileHoverWithPointer()
            }
            updateAppearance()
        }
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            foveaWithoutImplicitLayerActions {
                if self.isActiveState {
                    self.iconView.contentTintColor = .white
                    self.layer?.backgroundColor = NSColor.controlAccentColor
                        .withAlphaComponent(self.isPressed ? 0.85 : (self.isHovered ? 0.98 : 0.88))
                        .cgColor
                } else {
                    if let customIconTint {
                        self.iconView.contentTintColor = customIconTint
                    } else if isDark {
                        self.iconView.contentTintColor = NSColor.white.withAlphaComponent(self.isHovered ? 0.98 : 0.72)
                    } else {
                        self.iconView.contentTintColor = self.isHovered ? .labelColor : .secondaryLabelColor
                    }
                    let baseColor: NSColor = isDark ? .white : .black
                    if self.isPressed {
                        self.layer?.backgroundColor = baseColor.withAlphaComponent(isDark ? 0.24 : 0.16).cgColor
                    } else if self.isHovered {
                        self.layer?.backgroundColor = baseColor.withAlphaComponent(isDark ? 0.16 : 0.095).cgColor
                    } else {
                        self.layer?.backgroundColor = NSColor.clear.cgColor
                    }
                }
            }
        }
    }
}

@MainActor
final class FoveaActionPillButton: NSControl {
    enum Style {
        case bordered
        case compactPill
        case inline
        case primary
    }

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let stackView = NSStackView()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false
    private let buttonHeight: CGFloat
    private let style: Style

    var onClick: (() -> Void)?

    var isActive: Bool = false {
        didSet { updateAppearance() }
    }

    var isSubduedPlaceholder: Bool = false {
        didSet {
            if oldValue != isSubduedPlaceholder {
                updateAppearance()
            }
        }
    }

    var accentColor: NSColor = .controlAccentColor {
        didSet { updateAppearance() }
    }

    var isBusy: Bool = false {
        didSet {
            spinner.isHidden = !isBusy
            iconView.isHidden = isBusy || iconView.image == nil
            if isBusy {
                spinner.startAnimation(nil)
            } else {
                spinner.stopAnimation(nil)
            }
            updateAppearance()
        }
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.42
            if !isEnabled {
                isHovered = false
                isPressed = false
            } else {
                reconcileHoverWithPointer()
            }
            updateAppearance()
        }
    }

    init(
        title: String = "",
        symbolName: String? = nil,
        height: CGFloat? = nil,
        style: Style = .bordered
    ) {
        self.style = style
        self.buttonHeight = height ?? (style == .inline ? FoveaGestalt.inlineControlHeight : FoveaGestalt.actionButtonHeight)
        super.init(frame: .zero)
        configure(title: title, symbolName: symbolName)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, symbolName: String? = nil, active: Bool = false, accent: NSColor = .controlAccentColor) {
        titleLabel.stringValue = title
        setAccessibilityLabel(title)
        if let symbolName {
            let isCompact = style == .inline || style == .compactPill || buttonHeight <= FoveaGestalt.inlineControlHeight
            let pointSize: CGFloat = style == .compactPill ? 9.5 : (isCompact ? 10 : 11.5)
            let box: CGFloat = style == .compactPill ? 11 : (isCompact ? 12 : 14)
            iconView.image = foveaCenteredSymbolImage(symbolName, pointSize: pointSize, weight: .semibold, boxSize: box)
            iconView.isHidden = isBusy
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
        accentColor = accent
        isActive = active
        invalidateIntrinsicContentSize()
    }

    private func configure(title: String, symbolName: String?) {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = style == .compactPill
            ? buttonHeight * 0.5
            : FoveaGestalt.inlineControlRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = style == .inline ? 0 : 0.5

        iconView.imageScaling = .scaleNone
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        spinner.translatesAutoresizingMaskIntoConstraints = false

        let isCompactBordered = style == .bordered && buttonHeight <= FoveaGestalt.inlineControlHeight
        titleLabel.font = switch style {
        case .compactPill: FoveaTypography.badge
        case .inline: FoveaTypography.inlineControlCompact
        case .bordered: isCompactBordered ? FoveaTypography.inlineControlCompact : FoveaTypography.actionButton
        case .primary: FoveaTypography.actionButton
        }
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = (style == .inline || style == .compactPill || isCompactBordered) ? 3.5 : 5
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(spinner)
        stackView.addArrangedSubview(iconView)
        stackView.addArrangedSubview(titleLabel)

        let hInset: CGFloat = switch style {
        case .compactPill: 7
        case .inline: 5
        case .bordered: isCompactBordered ? 7 : FoveaSpace.x2
        case .primary: FoveaSpace.x2
        }
        addSubview(stackView)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: buttonHeight),
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            stackView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: hInset),
            stackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -hInset)
        ])

        setContentHuggingPriority(style == .inline ? .required : .defaultHigh, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityRole(.button)
        configure(title: title, symbolName: symbolName, active: false)
    }

    override var intrinsicContentSize: NSSize {
        let isCompactBordered = style == .bordered && buttonHeight <= FoveaGestalt.inlineControlHeight
        let contentW = ceil(stackView.fittingSize.width)
        let pad: CGFloat = switch style {
        case .compactPill: 14
        case .inline: 10
        case .bordered: isCompactBordered ? 14 : FoveaSpace.x2 * 2
        case .primary: FoveaSpace.x2 * 2
        }
        let minW: CGFloat = switch style {
        case .compactPill: FoveaGestalt.trailingBadgeWidth
        case .inline: 44
        case .bordered: isCompactBordered ? 48 : 52
        case .primary: 52
        }
        return NSSize(width: max(minW, contentW + pad), height: buttonHeight)
    }

    func resetInteractionState() {
        if isHovered || isPressed {
            isHovered = false
            isPressed = false
            updateAppearance()
        }
    }

    func reconcileHoverWithPointer() {
        let shouldHover = isEnabled && foveaIsPointerInsideVisibleRect
        if !shouldHover && (isHovered || isPressed) {
            isHovered = false
            isPressed = false
            updateAppearance()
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
        if isHovered && !foveaIsPointerInsideVisibleRect {
            resetInteractionState()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, foveaContainsEventLocation(event) else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override var acceptsFirstResponder: Bool {
        isEnabled && !isBusy
    }

    override var focusRingMaskBounds: NSRect {
        bounds
    }

    override func drawFocusRingMask() {
        let radius = layer?.cornerRadius ?? (bounds.height * 0.5)
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, !isBusy else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            triggerClick()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !isBusy else { return false }
        triggerClick()
        return true
    }

    private func triggerClick() {
        onClick?()
        if let action {
            sendAction(action, to: target)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, !isBusy else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        guard isEnabled, !isBusy, wasPressed else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if inside {
            triggerClick()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            let base: NSColor = isDark ? .white : .black
            foveaWithoutImplicitLayerActions {
                switch self.style {
                case .primary:
                    let resolvedAccent = self.accentColor.usingColorSpace(.sRGB) ?? self.accentColor
                    let fillColor: NSColor
                    if self.isPressed {
                        fillColor = resolvedAccent.blended(withFraction: 0.18, of: .black) ?? resolvedAccent
                    } else if self.isHovered {
                        fillColor = resolvedAccent.blended(withFraction: 0.18, of: .white) ?? resolvedAccent
                    } else {
                        fillColor = resolvedAccent
                    }
                    self.layer?.backgroundColor = fillColor.withAlphaComponent(isDark ? 0.94 : 0.96).cgColor
                    self.layer?.borderColor = NSColor.white.withAlphaComponent(
                        self.isPressed ? 0.18 : (self.isHovered ? 0.48 : 0.24)
                    ).cgColor
                    self.layer?.shadowColor = resolvedAccent.withAlphaComponent(0.60).cgColor
                    self.layer?.shadowOffset = CGSize(width: 0, height: -1)
                    self.layer?.shadowRadius = self.isHovered ? 8 : 4
                    self.layer?.shadowOpacity = self.isPressed ? 0.15 : (self.isHovered ? 0.50 : 0.22)
                    self.titleLabel.textColor = .white
                    self.iconView.contentTintColor = .white
                case .bordered, .compactPill:
                    if self.isActive {
                        let bgAlpha: CGFloat = self.isPressed
                            ? (isDark ? 0.38 : 0.26)
                            : (self.isHovered ? (isDark ? 0.30 : 0.21) : (isDark ? 0.20 : 0.14))
                        self.layer?.backgroundColor = self.accentColor.withAlphaComponent(bgAlpha).cgColor
                        self.layer?.borderColor = self.accentColor.withAlphaComponent(
                            self.isHovered || self.isPressed ? (isDark ? 0.68 : 0.55) : (isDark ? 0.42 : 0.34)
                        ).cgColor
                        let fg: NSColor = isDark
                            ? (self.accentColor.blended(withFraction: self.isHovered ? 0.45 : 0.30, of: .white) ?? self.accentColor)
                            : self.accentColor
                        self.titleLabel.textColor = fg
                        self.iconView.contentTintColor = fg
                    } else if self.isSubduedPlaceholder {
                        let bgAlpha: CGFloat
                        if self.isPressed {
                            bgAlpha = isDark ? 0.16 : 0.10
                        } else if self.isHovered {
                            bgAlpha = isDark ? 0.11 : 0.065
                        } else {
                            bgAlpha = isDark ? 0.045 : 0.032
                        }
                        self.layer?.backgroundColor = base.withAlphaComponent(bgAlpha).cgColor
                        self.layer?.borderColor = base.withAlphaComponent(
                            self.isHovered || self.isPressed ? (isDark ? 0.22 : 0.15) : (isDark ? 0.10 : 0.085)
                        ).cgColor
                        self.titleLabel.textColor = (self.isHovered || self.isPressed)
                            ? .labelColor
                            : base.withAlphaComponent(isDark ? 0.56 : 0.50)
                        self.iconView.contentTintColor = (self.isHovered || self.isPressed)
                            ? .labelColor
                            : FoveaColor.subtleIcon
                    } else {
                        let bgAlpha: CGFloat
                        if self.isPressed {
                            bgAlpha = isDark ? 0.24 : 0.15
                        } else if self.isHovered {
                            bgAlpha = isDark ? 0.18 : 0.10
                        } else {
                            bgAlpha = isDark ? 0.08 : 0.045
                        }
                        self.layer?.backgroundColor = base.withAlphaComponent(bgAlpha).cgColor
                        self.layer?.borderColor = base.withAlphaComponent(
                            self.isPressed
                                ? (isDark ? 0.36 : 0.24)
                                : (self.isHovered ? (isDark ? 0.28 : 0.18) : (isDark ? 0.11 : 0.08))
                        ).cgColor
                        self.titleLabel.textColor = .labelColor
                        self.iconView.contentTintColor = (self.isHovered || self.isPressed)
                            ? .labelColor
                            : FoveaColor.subtleIcon
                    }
                case .inline:
                    self.layer?.borderColor = nil
                    if self.isActive {
                        let bgAlpha: CGFloat
                        if self.isPressed {
                            bgAlpha = isDark ? 0.34 : 0.23
                        } else if self.isHovered {
                            bgAlpha = isDark ? 0.26 : 0.18
                        } else {
                            bgAlpha = isDark ? 0.16 : 0.11
                        }
                        self.layer?.backgroundColor = self.accentColor.withAlphaComponent(bgAlpha).cgColor
                        let fg: NSColor = isDark
                            ? (self.accentColor.blended(withFraction: self.isHovered ? 0.45 : 0.34, of: .white) ?? self.accentColor)
                            : self.accentColor
                        self.titleLabel.textColor = fg
                        self.iconView.contentTintColor = fg
                    } else {
                        if self.isPressed {
                            self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.21 : 0.13).cgColor
                        } else if self.isHovered {
                            self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.14 : 0.08).cgColor
                        } else {
                            self.layer?.backgroundColor = NSColor.clear.cgColor
                        }
                        self.titleLabel.textColor = (self.isHovered || self.isPressed)
                            ? .labelColor
                            : (self.isSubduedPlaceholder ? .tertiaryLabelColor : base.withAlphaComponent(isDark ? 0.88 : 0.78))
                        self.iconView.contentTintColor = (self.isHovered || self.isPressed)
                            ? .labelColor
                            : FoveaColor.subtleIcon
                    }
                }
            }
        }
    }
}

@MainActor
final class FoveaPopUpButton: NSControl {
    enum Style {
        case bordered
        case inline
    }

    var onSelectTag: ((Int) -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var popUpMenu = NSMenu()
    private var currentSelectedTag: Int = -1
    private var isPlaceholderSelection = false
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false
    private let expandsToFill: Bool
    private let style: Style

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.42
            if !isEnabled {
                isHovered = false
                isPressed = false
            } else {
                reconcileHoverWithPointer()
            }
            updateAppearance()
        }
    }

    init(monospacedDigits: Bool = false, expandsToFill: Bool = true, style: Style = .bordered) {
        self.expandsToFill = expandsToFill
        self.style = style
        super.init(frame: .zero)
        configure(monospacedDigits: monospacedDigits)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func selectedTagValue() -> Int {
        currentSelectedTag
    }

    func setMenu(_ menu: NSMenu) {
        popUpMenu = menu
        for item in menu.items where !item.isSeparatorItem && !item.isSectionHeader && item.isEnabled {
            item.target = self
            item.action = #selector(handleMenuItemSelected(_:))
        }
        if let checked = menu.items.first(where: { $0.state == .on && !$0.isSectionHeader }) {
            currentSelectedTag = checked.tag
            isPlaceholderSelection = !checked.isEnabled
            titleLabel.stringValue = Self.compactDisplayTitle(for: checked)
        } else if let first = menu.items.first(where: { !$0.isSeparatorItem && !$0.isSectionHeader }) {
            currentSelectedTag = first.tag
            isPlaceholderSelection = !first.isEnabled
            titleLabel.stringValue = Self.compactDisplayTitle(for: first)
        } else {
            currentSelectedTag = -1
            isPlaceholderSelection = false
            titleLabel.stringValue = ""
        }
        setAccessibilityValue(titleLabel.stringValue)
        updateAppearance()
        invalidateIntrinsicContentSize()
    }

    func selectItem(withTag tag: Int) {
        currentSelectedTag = tag
        var matchedTitle: String?
        var matchedEnabled = true
        for item in popUpMenu.items where !item.isSeparatorItem && !item.isSectionHeader {
            let match = (item.tag == tag)
            item.state = (match && item.isEnabled) ? .on : .off
            if match {
                matchedTitle = Self.compactDisplayTitle(for: item)
                matchedEnabled = item.isEnabled
            }
        }
        if let matchedTitle {
            isPlaceholderSelection = !matchedEnabled
            titleLabel.stringValue = matchedTitle
            setAccessibilityValue(matchedTitle)
            updateAppearance()
            invalidateIntrinsicContentSize()
        }
    }

    private static func compactDisplayTitle(for item: NSMenuItem) -> String {
        if let custom = item.foveaPopUpDisplayTitle, !custom.isEmpty {
            return custom
        }
        return item.title
    }

    func setCurrentStatusTitle(_ title: String) {
        currentSelectedTag = -1
        for item in popUpMenu.items where !item.isSeparatorItem && !item.isSectionHeader {
            item.state = .off
        }
        isPlaceholderSelection = false
        titleLabel.stringValue = title
        setAccessibilityValue(title)
        updateAppearance()
        invalidateIntrinsicContentSize()
    }

    override var acceptsFirstResponder: Bool { true }

    override var intrinsicContentSize: NSSize {
        let textW = ceil(titleLabel.intrinsicContentSize.width)
        switch style {
        case .bordered:
            let width = max(56, textW + 10 + 6 + 16 + 4)
            return NSSize(width: width, height: 24)
        case .inline:
            let width = max(38, textW + 5 + 3 + 9 + 4)
            return NSSize(width: width, height: FoveaGestalt.inlineControlHeight)
        }
    }

    private func configure(monospacedDigits: Bool) {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = style == .inline ? FoveaGestalt.inlineControlRadius : 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = style == .inline ? 0 : 0.5
        setAccessibilityRole(.popUpButton)

        switch style {
        case .bordered:
            titleLabel.font = monospacedDigits
                ? NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
                : NSFont.systemFont(ofSize: 12.5, weight: .regular)
            titleLabel.alignment = .left
        case .inline:
            titleLabel.font = monospacedDigits
                ? FoveaTypography.inlineControlMono
                : FoveaTypography.inlineControl
            titleLabel.alignment = .right
        }
        titleLabel.textColor = .labelColor
        titleLabel.usesSingleLineMode = true
        titleLabel.cell?.wraps = false
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(expandsToFill ? .defaultLow : .defaultHigh, for: .horizontal)
        titleLabel.setContentHuggingPriority(expandsToFill ? .init(1) : .required, for: .horizontal)

        let chevronPointSize: CGFloat = style == .inline ? 8.5 : 8.5
        let chevronBox: CGFloat = style == .inline ? 10 : 12
        chevronView.image = foveaCenteredSymbolImage("chevron.up.chevron.down", pointSize: chevronPointSize, weight: .semibold, boxSize: chevronBox)
        chevronView.imageScaling = .scaleNone
        chevronView.contentTintColor = FoveaColor.subtleIcon
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.setContentHuggingPriority(.required, for: .horizontal)
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(titleLabel)
        addSubview(chevronView)

        if style == .inline {
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: FoveaGestalt.inlineControlHeight),
                titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
                titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                titleLabel.trailingAnchor.constraint(equalTo: chevronView.leadingAnchor, constant: -3),

                chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
                chevronView.widthAnchor.constraint(equalToConstant: 9),
                chevronView.heightAnchor.constraint(equalToConstant: 10)
            ])
        } else {
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 24),
                titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: chevronView.leadingAnchor, constant: -6),

                chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
                chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
                chevronView.widthAnchor.constraint(equalToConstant: 14),
                chevronView.heightAnchor.constraint(equalToConstant: 14)
            ])
        }

        setContentHuggingPriority(expandsToFill ? .init(1) : .required, for: .horizontal)
        setContentCompressionResistancePriority(expandsToFill ? .defaultLow : .defaultHigh, for: .horizontal)
        updateAppearance()
    }

    override func setContentCompressionResistancePriority(
        _ priority: NSLayoutConstraint.Priority,
        for orientation: NSLayoutConstraint.Orientation
    ) {
        super.setContentCompressionResistancePriority(priority, for: orientation)
        if orientation == .horizontal {
            titleLabel.setContentCompressionResistancePriority(priority, for: orientation)
        }
    }

    func resetInteractionState() {
        if isHovered || isPressed {
            isHovered = false
            isPressed = false
            updateAppearance()
        }
    }

    func reconcileHoverWithPointer() {
        let shouldHover = isEnabled && foveaIsPointerInsideVisibleRect
        if !shouldHover && (isHovered || isPressed) {
            isHovered = false
            isPressed = false
            updateAppearance()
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
        if isHovered && !foveaIsPointerInsideVisibleRect {
            resetInteractionState()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, foveaContainsEventLocation(event) else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, !popUpMenu.items.isEmpty else { return }
        presentMenu()
    }

    override var focusRingMaskBounds: NSRect {
        bounds
    }

    override func drawFocusRingMask() {
        let radius = layer?.cornerRadius ?? 6
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !popUpMenu.items.isEmpty else { return false }
        presentMenu()
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, !popUpMenu.items.isEmpty else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 49 || event.keyCode == 125 || event.keyCode == 126 {
            presentMenu()
            return
        }
        super.keyDown(with: event)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func presentMenu() {
        isPressed = true
        updateAppearance()

        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer {
            PanelDismissSuppressor.shared.endSuppressionImmediately(token)
            isPressed = false
            reconcileHoverWithPointer()
            updateAppearance()
        }
        popUpMenu.minimumWidth = max(bounds.width, 110)
        popUpMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: -FoveaSpace.x1), in: self)
    }

    @objc private func handleMenuItemSelected(_ sender: NSMenuItem) {
        selectItem(withTag: sender.tag)
        onSelectTag?(sender.tag)
        if let action {
            sendAction(action, to: target)
        }
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let base: NSColor = isDark ? .white : .black
            foveaWithoutImplicitLayerActions {
                switch self.style {
                case .bordered:
                    if isDark {
                        let bgAlpha: CGFloat = self.isPressed ? 0.22 : (self.isHovered ? 0.165 : 0.125)
                        self.layer?.backgroundColor = NSColor.white.withAlphaComponent(bgAlpha).cgColor
                        self.layer?.borderColor = NSColor.white.withAlphaComponent(
                            highContrast ? 0.34 : (self.isHovered || self.isPressed ? 0.22 : 0.14)
                        ).cgColor
                        self.layer?.shadowOpacity = 0
                    } else {
                        let bgColor = self.isPressed
                            ? NSColor(calibratedWhite: 0.92, alpha: 1.0)
                            : (self.isHovered ? NSColor(calibratedWhite: 0.98, alpha: 1.0) : NSColor.white)
                        self.layer?.backgroundColor = bgColor.cgColor
                        self.layer?.borderColor = NSColor.black.withAlphaComponent(
                            highContrast ? 0.32 : (self.isHovered || self.isPressed ? 0.18 : 0.13)
                        ).cgColor
                        self.layer?.shadowColor = NSColor.black.cgColor
                        self.layer?.shadowOffset = CGSize(width: 0, height: -0.5)
                        self.layer?.shadowRadius = 1.0
                        self.layer?.shadowOpacity = 0.08
                    }
                    self.titleLabel.textColor = self.isPlaceholderSelection ? .secondaryLabelColor : .labelColor
                    self.chevronView.contentTintColor = self.isHovered ? .labelColor : .secondaryLabelColor
                case .inline:
                    if self.isPressed {
                        self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.15 : 0.105).cgColor
                    } else if self.isHovered {
                        self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.095 : 0.065).cgColor
                    } else {
                        self.layer?.backgroundColor = NSColor.clear.cgColor
                    }
                    self.layer?.borderColor = nil
                    self.layer?.shadowOpacity = 0
                    if self.isPlaceholderSelection {
                        self.titleLabel.textColor = .tertiaryLabelColor
                    } else if self.isHovered || self.isPressed {
                        self.titleLabel.textColor = .labelColor
                    } else {
                        self.titleLabel.textColor = base.withAlphaComponent(isDark ? 0.86 : 0.78)
                    }
                    let chevronAlpha: CGFloat = (self.isHovered || self.isPressed)
                        ? (isDark ? 0.84 : 0.72)
                        : (isDark ? 0.44 : 0.36)
                    self.chevronView.contentTintColor = base.withAlphaComponent(chevronAlpha)
                }
            }
        }
    }
}

private enum FoveaMenuItemAssocKeys {
    nonisolated(unsafe) static var popUpDisplayTitle: UInt8 = 0
}

extension NSMenuItem {
    /// Optional compact title displayed on the closed `FoveaPopUpButton` when the open menu item
    /// uses section headers or badges instead of repeating metadata inline.
    var foveaPopUpDisplayTitle: String? {
        get {
            objc_getAssociatedObject(self, &FoveaMenuItemAssocKeys.popUpDisplayTitle) as? String
        }
        set {
            objc_setAssociatedObject(
                self,
                &FoveaMenuItemAssocKeys.popUpDisplayTitle,
                newValue,
                .OBJC_ASSOCIATION_COPY_NONATOMIC
            )
        }
    }
}

struct FoveaMenuRowStyle {
    let item: NSMenuItem
    let primary: String
    let badge: String?
    let subtitle: String?

    init(item: NSMenuItem, primary: String, badge: String? = nil, subtitle: String? = nil) {
        self.item = item
        self.primary = primary
        self.badge = badge
        self.subtitle = subtitle
    }
}

/// Applies monospaced-digit menu typography and native macOS 14+ `NSMenuItemBadge` / `subtitle`
/// metadata so primary labels stay flush-left and secondary tags remain visually subordinate.
@MainActor
func foveaApplyMenuTypography(
    to rows: [FoveaMenuRowStyle],
    monospacedDigits: Bool = true
) {
    guard !rows.isEmpty else { return }
    let baseSize = NSFont.menuFont(ofSize: 0).pointSize
    let primaryFont = monospacedDigits
        ? NSFont.monospacedDigitSystemFont(ofSize: baseSize, weight: .regular)
        : NSFont.systemFont(ofSize: baseSize, weight: .regular)
    let primaryAttrs: [NSAttributedString.Key: Any] = [.font: primaryFont]

    for row in rows {
        row.item.attributedTitle = NSAttributedString(string: row.primary, attributes: primaryAttrs)
        if let badge = row.badge, !badge.isEmpty {
            row.item.badge = NSMenuItemBadge(string: badge)
        } else {
            row.item.badge = nil
        }
        if let subtitle = row.subtitle, !subtitle.isEmpty {
            if #available(macOS 14.4, *) {
                row.item.subtitle = subtitle
            } else if row.badge == nil {
                row.item.badge = NSMenuItemBadge(string: subtitle)
            }
        }
    }
}
