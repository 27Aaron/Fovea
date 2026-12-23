import AppKit
import TemotoCore

@MainActor
final class ColorModeSectionView: NSView {
    var onSelectColorMode: ((DisplayColorMode) -> Void)?
    var onToggleProtection: ((Bool) -> Void)?
    var onResetColorModeToAuto: (() -> Void)?
    var onToggleGPUDithering: ((Bool) -> Void)?
    var onLayoutHeightChanged: (() -> Void)?

    private let settings: AppSettings
    private(set) var isExpanded: Bool = false
    private var currentDisplayUUID: String = ""
    private var lastRenderedSnapshot: DisplayColorModeSnapshot?
    private var isUpdatingControls = false

    private let outerStack = NSStackView()
    private let headerControl = ColorModeDisclosureHeaderView()
    private let bodyContainer = ColorModeBodyContainerView()
    private let bodyStack = NSStackView()

    private let modesStack = NSStackView()
    private let otherRefreshRow = NSStackView()
    private let otherRefreshLabel = NSTextField(labelWithString: "")

    private let protectionSeparator = TemotoSeparatorView()
    private let protectionRow = NSStackView()
    private let protectionIconView = NSImageView()
    private let protectionResetButton = ColorModeMiniResetButton()
    private let protectionSwitch = NSSwitch()

    private let ditheringSeparator = TemotoSeparatorView()
    private let ditheringRow = NSStackView()
    private let ditheringSwitch = NSSwitch()
    private let ditheringNoteLabel = NSTextField(wrappingLabelWithString: "当前连接为 8-bit，抖色可减少渐变断层；易眼疲劳可关闭")

    init(settings: AppSettings? = nil) {
        self.settings = settings ?? .shared
        super.init(frame: .zero)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI() {
        translatesAutoresizingMaskIntoConstraints = false

        outerStack.orientation = .vertical
        outerStack.alignment = .leading
        outerStack.spacing = 6
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outerStack)

        NSLayoutConstraint.activate([
            outerStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            outerStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            outerStack.topAnchor.constraint(equalTo: topAnchor),
            outerStack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        headerControl.onToggle = { [weak self] in
            self?.toggleExpanded()
        }
        outerStack.addArrangedSubview(headerControl)
        headerControl.widthAnchor.constraint(equalTo: outerStack.widthAnchor).isActive = true

        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.isHidden = true

        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = 6
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(bodyStack)

        NSLayoutConstraint.activate([
            bodyStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: 8),
            bodyStack.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -8),
            bodyStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor, constant: 7),
            bodyStack.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: -8)
        ])

        buildModesBlock()
        buildProtectionBlock()
        buildDitheringBlock()

        outerStack.addArrangedSubview(bodyContainer)
        bodyContainer.widthAnchor.constraint(equalTo: outerStack.widthAnchor).isActive = true
    }

    private func buildModesBlock() {
        modesStack.orientation = .vertical
        modesStack.alignment = .leading
        modesStack.spacing = 3
        modesStack.translatesAutoresizingMaskIntoConstraints = false

        bodyStack.addArrangedSubview(modesStack)
        modesStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        let infoIcon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
        let img = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        img?.isTemplate = true
        infoIcon.image = img
        infoIcon.contentTintColor = .secondaryLabelColor
        infoIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            infoIcon.widthAnchor.constraint(equalToConstant: 13),
            infoIcon.heightAnchor.constraint(equalToConstant: 13)
        ])

        otherRefreshLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        otherRefreshLabel.textColor = .secondaryLabelColor
        otherRefreshLabel.lineBreakMode = .byTruncatingTail
        otherRefreshLabel.maximumNumberOfLines = 1

        otherRefreshRow.orientation = .horizontal
        otherRefreshRow.alignment = .centerY
        otherRefreshRow.spacing = 5
        otherRefreshRow.edgeInsets = NSEdgeInsets(top: 2, left: 4, bottom: 0, right: 4)
        otherRefreshRow.translatesAutoresizingMaskIntoConstraints = false
        otherRefreshRow.addArrangedSubview(infoIcon)
        otherRefreshRow.addArrangedSubview(otherRefreshLabel)
        otherRefreshRow.isHidden = true

        bodyStack.addArrangedSubview(otherRefreshRow)
        otherRefreshRow.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    }

    private func buildProtectionBlock() {
        bodyStack.addArrangedSubview(protectionSeparator)
        protectionSeparator.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        protectionIconView.imageScaling = .scaleProportionallyDown
        protectionIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            protectionIconView.widthAnchor.constraint(equalToConstant: 14),
            protectionIconView.heightAnchor.constraint(equalToConstant: 14)
        ])

        let titleLabel = NSTextField(labelWithString: "自动设定保护")
        titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.toolTip = "睡眠唤醒、热插拔或切换刷新率后自动恢复已选色彩模式"

        protectionResetButton.titleText = "自动"
        protectionResetButton.toolTip = "清除锁定并恢复系统推荐色彩模式"
        protectionResetButton.onClick = { [weak self] in
            self?.onResetColorModeToAuto?()
        }

        protectionSwitch.controlSize = .mini
        protectionSwitch.target = self
        protectionSwitch.action = #selector(handleProtectionSwitchChanged(_:))
        protectionSwitch.setAccessibilityLabel("自动设定保护")

        protectionRow.orientation = .horizontal
        protectionRow.alignment = .centerY
        protectionRow.spacing = 6
        protectionRow.edgeInsets = NSEdgeInsets(top: 1, left: 2, bottom: 1, right: 2)
        protectionRow.translatesAutoresizingMaskIntoConstraints = false
        protectionRow.addArrangedSubview(protectionIconView)
        protectionRow.addArrangedSubview(titleLabel)
        protectionRow.addArrangedSubview(NSView())
        protectionRow.addArrangedSubview(protectionResetButton)
        protectionRow.addArrangedSubview(protectionSwitch)

        bodyStack.addArrangedSubview(protectionRow)
        protectionRow.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    }

    private func buildDitheringBlock() {
        bodyStack.addArrangedSubview(ditheringSeparator)
        ditheringSeparator.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        let img = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        img?.isTemplate = true
        icon.image = img
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14)
        ])

        let titleLabel = NSTextField(labelWithString: "GPU 抖色")
        titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.toolTip = "控制 Apple Silicon 显示控制器的帧缓冲色彩抖动（Dithering）"

        ditheringSwitch.controlSize = .mini
        ditheringSwitch.target = self
        ditheringSwitch.action = #selector(handleDitheringSwitchChanged(_:))
        ditheringSwitch.setAccessibilityLabel("GPU 抖色")

        ditheringRow.orientation = .horizontal
        ditheringRow.alignment = .centerY
        ditheringRow.spacing = 6
        ditheringRow.edgeInsets = NSEdgeInsets(top: 1, left: 2, bottom: 1, right: 2)
        ditheringRow.translatesAutoresizingMaskIntoConstraints = false
        ditheringRow.addArrangedSubview(icon)
        ditheringRow.addArrangedSubview(titleLabel)
        ditheringRow.addArrangedSubview(NSView())
        ditheringRow.addArrangedSubview(ditheringSwitch)

        bodyStack.addArrangedSubview(ditheringRow)
        ditheringRow.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        ditheringNoteLabel.font = .systemFont(ofSize: 10, weight: .regular)
        ditheringNoteLabel.textColor = .secondaryLabelColor
        ditheringNoteLabel.maximumNumberOfLines = 2
        ditheringNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        ditheringNoteLabel.isHidden = true

        bodyStack.addArrangedSubview(ditheringNoteLabel)
        ditheringNoteLabel.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    }

    func update(from info: DisplayInfo) {
        isUpdatingControls = true
        defer { isUpdatingControls = false }

        currentDisplayUUID = info.displayUUID
        let snapshot = info.colorModeSnapshot
        let dithering = info.gpuDitheringEnabled

        let oldSignature = layoutSignature()

        let summaryText: String
        let summaryStyle: TemotoBadgeView.Style
        if let snapshot {
            summaryText = snapshot.current.compactSummary
            summaryStyle = snapshot.current.isHDR ? .teal : .neutral
        } else if let dithering {
            summaryText = dithering ? "抖色开启" : "抖色关闭"
            summaryStyle = .neutral
        } else {
            summaryText = ""
            summaryStyle = .neutral
        }
        let protectionEnabled = info.isColorModeProtected
        let hasSavedOverride = (settings.savedColorMode(for: info.displayUUID) != nil)
        let isActivelyGuarding = protectionEnabled && hasSavedOverride

        headerControl.update(
            summary: summaryText,
            summaryStyle: summaryStyle,
            isProtected: isActivelyGuarding,
            isExpanded: isExpanded
        )

        let hasSnapshot = (snapshot != nil)
        modesStack.isHidden = !hasSnapshot
        protectionSeparator.isHidden = !hasSnapshot
        protectionRow.isHidden = !hasSnapshot

        if let snapshot {
            if lastRenderedSnapshot != snapshot {
                rebuildModeRows(from: snapshot)
                lastRenderedSnapshot = snapshot
            }

            if snapshot.otherRefreshModeCount > 0 {
                otherRefreshLabel.stringValue = "另有 \(snapshot.otherRefreshModeCount) 种不同刷新率的色彩模式可用"
                otherRefreshRow.isHidden = false
            } else {
                otherRefreshRow.isHidden = true
            }

            protectionSwitch.state = protectionEnabled ? .on : .off
            protectionResetButton.isHidden = !hasSavedOverride

            let shieldName: String
            let shieldTint: NSColor
            if isActivelyGuarding {
                shieldName = "checkmark.shield.fill"
                shieldTint = .controlAccentColor
            } else if protectionEnabled {
                shieldName = "checkmark.shield"
                shieldTint = .secondaryLabelColor
            } else {
                shieldName = "shield"
                shieldTint = .tertiaryLabelColor
            }
            let shieldCfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
            let shieldImg = NSImage(systemSymbolName: shieldName, accessibilityDescription: nil)?
                .withSymbolConfiguration(shieldCfg)
            shieldImg?.isTemplate = true
            protectionIconView.image = shieldImg
            protectionIconView.contentTintColor = shieldTint
        } else {
            lastRenderedSnapshot = nil
            otherRefreshRow.isHidden = true
        }

        let hasDithering = (dithering != nil)
        ditheringSeparator.isHidden = !(hasSnapshot && hasDithering)
        ditheringRow.isHidden = !hasDithering
        if let dithering {
            ditheringSwitch.state = dithering ? .on : .off
            let is8Bit = (snapshot?.current.bitDepth == 8)
            ditheringNoteLabel.isHidden = !is8Bit
        } else {
            ditheringNoteLabel.isHidden = true
        }

        if isExpanded && layoutSignature() != oldSignature {
            onLayoutHeightChanged?()
        }
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        bodyContainer.isHidden = !expanded
        headerControl.setExpanded(expanded)
        onLayoutHeightChanged?()
    }

    private func toggleExpanded() {
        setExpanded(!isExpanded)
    }

    private func rebuildModeRows(from snapshot: DisplayColorModeSnapshot) {
        modesStack.arrangedSubviews.forEach {
            modesStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let modes = snapshot.compatibleModes.isEmpty ? [snapshot.current] : snapshot.compatibleModes
        for mode in modes {
            let isSelected = (mode.id == snapshot.current.id)
            let row = ColorModeOptionRowView(
                mode: mode,
                isSelected: isSelected,
                isSelectable: snapshot.canSet || !isSelected
            )
            row.onClick = { [weak self] in
                guard !isSelected else { return }
                self?.onSelectColorMode?(mode)
            }
            modesStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: modesStack.widthAnchor).isActive = true
        }
    }

    private func layoutSignature() -> Int {
        var sig = isExpanded ? 1 : 0
        sig = sig * 31 + modesStack.arrangedSubviews.count
        sig = sig * 31 + (otherRefreshRow.isHidden ? 0 : 1)
        sig = sig * 31 + (protectionRow.isHidden ? 0 : 1)
        sig = sig * 31 + (ditheringRow.isHidden ? 0 : 1)
        sig = sig * 31 + (ditheringNoteLabel.isHidden ? 0 : 1)
        return sig
    }

    @objc private func handleProtectionSwitchChanged(_ sender: NSSwitch) {
        guard !isUpdatingControls else { return }
        onToggleProtection?(sender.state == .on)
    }

    @objc private func handleDitheringSwitchChanged(_ sender: NSSwitch) {
        guard !isUpdatingControls else { return }
        onToggleGPUDithering?(sender.state == .on)
    }
}

@MainActor
private final class ColorModeDisclosureHeaderView: NSControl {
    var onToggle: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "色彩模式")
    private let protectedDot = NSImageView()
    private let summaryBadge = TemotoBadgeView(text: "", style: .neutral, compact: true)
    private let chevronView = NSImageView()

    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false
    private var expandedState = false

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
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        setAccessibilityRole(.disclosureTriangle)
        setAccessibilityLabel("色彩模式")

        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        let paletteImg = (NSImage(systemSymbolName: "swatchpalette", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil))?
            .withSymbolConfiguration(cfg)
        paletteImg?.isTemplate = true
        iconView.image = paletteImg
        iconView.contentTintColor = .secondaryLabelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15)
        ])

        titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = .labelColor

        let shieldCfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        let shieldImg = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: "自动设定保护已生效")?
            .withSymbolConfiguration(shieldCfg)
        shieldImg?.isTemplate = true
        protectedDot.image = shieldImg
        protectedDot.contentTintColor = .controlAccentColor
        protectedDot.isHidden = true
        protectedDot.toolTip = "自动设定保护已生效"
        protectedDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            protectedDot.widthAnchor.constraint(equalToConstant: 12),
            protectedDot.heightAnchor.constraint(equalToConstant: 12)
        ])

        chevronView.contentTintColor = .secondaryLabelColor
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            chevronView.widthAnchor.constraint(equalToConstant: 11),
            chevronView.heightAnchor.constraint(equalToConstant: 11)
        ])
        setExpanded(false)

        let row = NSStackView(views: [iconView, titleLabel, NSView(), protectedDot, summaryBadge, chevronView])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            row.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateBackground()
    }

    func update(summary: String, summaryStyle: TemotoBadgeView.Style, isProtected: Bool, isExpanded: Bool) {
        summaryBadge.isHidden = summary.isEmpty
        if !summary.isEmpty {
            summaryBadge.set(text: summary, style: summaryStyle)
        }
        protectedDot.isHidden = !isProtected
        setExpanded(isExpanded)
    }

    func setExpanded(_ expanded: Bool) {
        expandedState = expanded
        let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        let img = NSImage(
            systemSymbolName: expanded ? "chevron.down" : "chevron.right",
            accessibilityDescription: expanded ? "收起色彩模式" : "展开色彩模式"
        )?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        chevronView.image = img
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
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
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateBackground()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateBackground()
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        updateBackground()
        if inside {
            onToggle?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.temotoIsDarkAppearance
            let base: NSColor = isDark ? .white : .black
            if self.isPressed {
                self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.13 : 0.09).cgColor
            } else if self.isHovered {
                self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.08 : 0.05).cgColor
            } else {
                self.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }
}

@MainActor
private final class ColorModeBodyContainerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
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
            let isDark = self.temotoIsDarkAppearance
            if isDark {
                self.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
                self.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
            } else {
                self.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.035).cgColor
                self.layer?.borderColor = NSColor.black.withAlphaComponent(0.07).cgColor
            }
        }
    }
}

@MainActor
private final class ColorModeOptionRowView: NSControl {
    var onClick: (() -> Void)?

    private let isSelectedMode: Bool
    private let isSelectableMode: Bool
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    init(mode: DisplayColorMode, isSelected: Bool, isSelectable: Bool) {
        self.isSelectedMode = isSelected
        self.isSelectableMode = isSelectable
        super.init(frame: .zero)
        buildUI(mode: mode)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI(mode: DisplayColorMode) {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6.5
        layer?.cornerCurve = .continuous
        setAccessibilityRole(.button)
        setAccessibilityLabel(mode.fullSummary)

        let indicator = NSImageView()
        let indCfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        let indImg = NSImage(
            systemSymbolName: isSelectedMode ? "checkmark.circle.fill" : "circle",
            accessibilityDescription: isSelectedMode ? "当前色彩模式" : nil
        )?.withSymbolConfiguration(indCfg)
        indImg?.isTemplate = true
        indicator.image = indImg
        indicator.contentTintColor = isSelectedMode ? .controlAccentColor : .secondaryLabelColor
        indicator.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            indicator.widthAnchor.constraint(equalToConstant: 13),
            indicator.heightAnchor.constraint(equalToConstant: 13)
        ])

        let bitDepthLabel = NSTextField(labelWithString: mode.bitDepthLabel)
        bitDepthLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: isSelectedMode ? .semibold : .regular)
        bitDepthLabel.textColor = isSelectedMode ? .labelColor : .secondaryLabelColor
        bitDepthLabel.setContentHuggingPriority(.required, for: .horizontal)
        bitDepthLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        var leftViews: [NSView] = [indicator, bitDepthLabel]
        if mode.isPreferred {
            let star = NSTextField(labelWithString: "★")
            star.font = .systemFont(ofSize: 10, weight: .semibold)
            star.textColor = .systemOrange
            star.toolTip = "系统推荐默认色彩模式"
            star.setContentHuggingPriority(.required, for: .horizontal)
            leftViews.append(star)
        }

        let leftStack = NSStackView(views: leftViews)
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 4

        var badgeViews: [NSView] = []
        badgeViews.append(
            TemotoBadgeView(
                text: mode.dynamicRangeLabel,
                style: mode.isHDR ? .teal : .green,
                compact: true
            )
        )

        let isRGB = (mode.baseEncoding == "RGB")
        badgeViews.append(
            TemotoBadgeView(
                text: mode.baseEncoding,
                style: isRGB ? .green : .orange,
                compact: true
            )
        )

        if let chroma = mode.chromaSubsampling {
            badgeViews.append(
                TemotoBadgeView(
                    text: chroma,
                    style: .green,
                    compact: true
                )
            )
        }

        if let rangeLabel = mode.rangeLabel {
            badgeViews.append(
                TemotoBadgeView(
                    text: rangeLabel,
                    style: (mode.isFullRange == true) ? .green : .red,
                    compact: true
                )
            )
        }

        let badgesStack = NSStackView(views: badgeViews)
        badgesStack.orientation = .horizontal
        badgesStack.alignment = .centerY
        badgesStack.spacing = 3.5

        let row = NSStackView(views: [leftStack, NSView(), badgesStack])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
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
        guard isSelectableMode && !isSelectedMode else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard isSelectableMode && !isSelectedMode else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        guard isSelectableMode && !isSelectedMode else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        updateAppearance()
        if inside {
            onClick?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.temotoIsDarkAppearance
            if self.isSelectedMode {
                self.layer?.backgroundColor = NSColor.controlAccentColor
                    .withAlphaComponent(isDark ? 0.18 : 0.11).cgColor
            } else {
                let base: NSColor = isDark ? .white : .black
                if self.isPressed {
                    self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.14 : 0.10).cgColor
                } else if self.isHovered {
                    self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.08 : 0.055).cgColor
                } else {
                    self.layer?.backgroundColor = NSColor.clear.cgColor
                }
            }
        }
    }
}

@MainActor
private final class ColorModeMiniResetButton: NSControl {
    var onClick: (() -> Void)?

    private let label = NSTextField(labelWithString: "自动")
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    var titleText: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        setAccessibilityRole(.button)
        setAccessibilityLabel("恢复自动色彩模式")

        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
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
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        updateAppearance()
        if inside {
            onClick?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.temotoIsDarkAppearance
            let base: NSColor = isDark ? .white : .black
            let alpha: CGFloat = self.isPressed ? (isDark ? 0.18 : 0.13) : (self.isHovered ? (isDark ? 0.12 : 0.08) : (isDark ? 0.06 : 0.04))
            self.layer?.backgroundColor = base.withAlphaComponent(alpha).cgColor
            self.layer?.borderColor = base.withAlphaComponent(isDark ? 0.14 : 0.10).cgColor
            self.label.textColor = self.isHovered ? .labelColor : .secondaryLabelColor
        }
    }
}
