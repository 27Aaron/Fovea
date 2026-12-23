import AppKit

extension NSView {
    var temotoIsDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

@MainActor
final class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
}

@MainActor
final class FlippedStackContainerView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class TemotoCardContainerView: NSView {
    var cornerRadius: CGFloat = 12 {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    var isHighlightedBorder: Bool = false {
        didSet { updateAppearanceColors() }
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
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        updateAppearanceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    private func updateAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.temotoIsDarkAppearance
            if isDark {
                self.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.065).cgColor
                self.layer?.borderColor = self.isHighlightedBorder
                    ? NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
                    : NSColor.white.withAlphaComponent(0.11).cgColor
            } else {
                self.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.68).cgColor
                self.layer?.borderColor = self.isHighlightedBorder
                    ? NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
                    : NSColor.black.withAlphaComponent(0.08).cgColor
            }
        }
    }
}

@MainActor
final class TemotoSeparatorView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 1).isActive = true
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
            let alpha: CGFloat = self.temotoIsDarkAppearance ? 0.10 : 0.08
            let color: NSColor = self.temotoIsDarkAppearance ? .white : .black
            self.layer?.backgroundColor = color.withAlphaComponent(alpha).cgColor
        }
    }
}

@MainActor
final class TemotoBadgeView: NSView {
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

    var text: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            invalidateIntrinsicContentSize()
        }
    }

    init(text: String = "", style: Style = .neutral, compact: Bool = false) {
        self.style = style
        self.isCompact = compact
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
        layer?.cornerRadius = isCompact ? 4.5 : 5
        layer?.cornerCurve = .continuous

        label.stringValue = text
        label.font = .systemFont(ofSize: isCompact ? 9.5 : 10, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)

        let hPad: CGFloat = isCompact ? 4.5 : 6
        let vPad: CGFloat = isCompact ? 1.5 : 2
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: hPad),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -hPad),
            label.topAnchor.constraint(equalTo: topAnchor, constant: vPad),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vPad)
        ])

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        updateAppearanceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    private func updateAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.temotoIsDarkAppearance
            switch self.style {
            case .neutral:
                self.layer?.backgroundColor = (isDark ? NSColor.white : NSColor.black)
                    .withAlphaComponent(isDark ? 0.11 : 0.07).cgColor
                self.label.textColor = .secondaryLabelColor
            case .accent:
                self.layer?.backgroundColor = NSColor.controlAccentColor
                    .withAlphaComponent(isDark ? 0.24 : 0.15).cgColor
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

@MainActor
final class TemotoIconButton: NSButton {
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private let dimension: CGFloat

    var isActiveState: Bool = false {
        didSet { updateAppearance() }
    }

    init(
        symbolName: String,
        accessibilityLabel: String,
        tooltip: String? = nil,
        pointSize: CGFloat = 12.5,
        weight: NSFont.Weight = .medium,
        dimension: CGFloat = 26
    ) {
        self.dimension = dimension
        super.init(frame: NSRect(x: 0, y: 0, width: dimension, height: dimension))
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = dimension / 2
        layer?.cornerCurve = .continuous

        setSymbol(symbolName, pointSize: pointSize, weight: weight)
        setAccessibilityLabel(accessibilityLabel)
        self.toolTip = tooltip ?? accessibilityLabel

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: dimension),
            heightAnchor.constraint(equalToConstant: dimension)
        ])
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSymbol(_ name: String, pointSize: CGFloat = 12.5, weight: NSFont.Weight = .medium) {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        image?.isTemplate = true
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
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override var isHighlighted: Bool {
        didSet { updateAppearance() }
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.45
            updateAppearance()
        }
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.temotoIsDarkAppearance
            if self.isActiveState {
                self.contentTintColor = .white
                self.layer?.backgroundColor = NSColor.controlAccentColor
                    .withAlphaComponent(self.isHighlighted ? 0.85 : (self.isHovered ? 0.95 : 0.88))
                    .cgColor
            } else {
                self.contentTintColor = self.isHovered ? .labelColor : .secondaryLabelColor
                let baseColor: NSColor = isDark ? .white : .black
                if self.isHighlighted {
                    self.layer?.backgroundColor = baseColor.withAlphaComponent(isDark ? 0.20 : 0.14).cgColor
                } else if self.isHovered {
                    self.layer?.backgroundColor = baseColor.withAlphaComponent(isDark ? 0.13 : 0.08).cgColor
                } else {
                    self.layer?.backgroundColor = NSColor.clear.cgColor
                }
            }
        }
    }
}

@MainActor
final class TemotoActionPillButton: NSControl {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let stackView = NSStackView()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    var onClick: (() -> Void)?

    var isActive: Bool = false {
        didSet { updateAppearance() }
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
            alphaValue = isEnabled ? 1.0 : 0.5
            updateAppearance()
        }
    }

    init(title: String = "", symbolName: String? = nil) {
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
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg)
            img?.isTemplate = true
            iconView.image = img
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
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        spinner.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 5
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(spinner)
        stackView.addArrangedSubview(iconView)
        stackView.addArrangedSubview(titleLabel)

        addSubview(stackView)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            stackView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 9),
            stackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -9)
        ])

        setAccessibilityRole(.button)
        configure(title: title, symbolName: symbolName, active: false)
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
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, !isBusy else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, !isBusy else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        updateAppearance()
        if inside {
            onClick?()
            if let action {
                sendAction(action, to: target)
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.temotoIsDarkAppearance
            if self.isActive {
                let bgAlpha: CGFloat = self.isPressed ? 0.34 : (self.isHovered ? 0.28 : (isDark ? 0.24 : 0.16))
                self.layer?.backgroundColor = self.accentColor.withAlphaComponent(bgAlpha).cgColor
                self.layer?.borderColor = self.accentColor.withAlphaComponent(isDark ? 0.55 : 0.42).cgColor
                let fg: NSColor = isDark
                    ? (self.accentColor.blended(withFraction: 0.30, of: .white) ?? self.accentColor)
                    : self.accentColor
                self.titleLabel.textColor = fg
                self.iconView.contentTintColor = fg
            } else {
                let base: NSColor = isDark ? .white : .black
                let bgAlpha: CGFloat
                if self.isPressed {
                    bgAlpha = isDark ? 0.16 : 0.11
                } else if self.isHovered {
                    bgAlpha = isDark ? 0.12 : 0.075
                } else {
                    bgAlpha = isDark ? 0.07 : 0.045
                }
                self.layer?.backgroundColor = base.withAlphaComponent(bgAlpha).cgColor
                self.layer?.borderColor = base.withAlphaComponent(isDark ? 0.12 : 0.09).cgColor
                self.titleLabel.textColor = .labelColor
                self.iconView.contentTintColor = .secondaryLabelColor
            }
        }
    }
}
