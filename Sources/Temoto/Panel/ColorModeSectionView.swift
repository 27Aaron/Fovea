import AppKit
import QuartzCore
import TemotoCore

@MainActor
final class ColorModeSectionView: NSView {
    var onSelectColorMode: ((DisplayColorMode) -> Void)?
    var onToggleProtection: ((Bool) -> Void)?
    var onResetColorModeToAuto: (() -> Void)?
    var onToggleGPUDithering: ((Bool) -> Void)?
    var onLayoutHeightChanged: (() -> Void)?
    var onExpansionAnimationRequested: ((CGFloat, CFTimeInterval, @escaping () -> Void, @escaping () -> Void) -> Void)?

    private let settings: AppSettings
    private(set) var isExpanded: Bool = false
    private var isAnimatingExpansion = false
    private var expansionAnimationToken: UInt64 = 0
    private var currentDisplayUUID: String = ""

    var currentExpandedBodyHeight: CGFloat {
        bodyClipView.isHidden ? 0 : bodyHeightConstraint.constant
    }
    private var lastRenderedSnapshot: DisplayColorModeSnapshot?
    private var isUpdatingControls = false

    private let outerStack = NSStackView()
    private let headerControl = ColorModeDisclosureHeaderView()
    private let bodyClipView = FlippedStackContainerView()
    private var bodyHeightConstraint: NSLayoutConstraint!
    private let bodyContainer = ColorModeBodyContainerView()
    private let bodyStack = NSStackView()
    private let inlineDitheringContainer = ColorModeInlineSurfaceView()
    private let inlineDitheringSwitch = NSSwitch()

    private let modesStack = NSStackView()
    private let otherRefreshRow = NSStackView()
    private let otherRefreshLabel = NSTextField(labelWithString: "")

    private let protectionSeparator = TemotoSeparatorView(thickness: 0.5, alpha: 0.08)
    private let protectionRow = NSStackView()
    private let protectionIconView = NSImageView()
    private let protectionResetButton = ColorModeMiniResetButton()
    private let protectionSwitch = NSSwitch()

    private let ditheringSeparator = TemotoSeparatorView(thickness: 0.5, alpha: 0.08)
    private let ditheringRow = NSStackView()
    private let ditheringSwitch = NSSwitch()
    private let ditheringNoteContainer = NSView()
    private let ditheringNoteLabel = NSTextField(wrappingLabelWithString: "8-bit 下抖色可减少渐变断层，易眼疲劳可关闭")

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
        outerStack.spacing = 0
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

        bodyClipView.translatesAutoresizingMaskIntoConstraints = false
        bodyClipView.wantsLayer = true
        bodyClipView.clipsToBounds = true
        bodyClipView.layer?.masksToBounds = true
        bodyHeightConstraint = bodyClipView.heightAnchor.constraint(equalToConstant: 0)
        bodyHeightConstraint.isActive = true

        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.isHidden = true
        bodyClipView.addSubview(bodyContainer)

        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = TemotoGestalt.siblingGap
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(bodyStack)

        NSLayoutConstraint.activate([
            bodyContainer.leadingAnchor.constraint(equalTo: bodyClipView.leadingAnchor),
            bodyContainer.trailingAnchor.constraint(equalTo: bodyClipView.trailingAnchor),
            bodyContainer.topAnchor.constraint(equalTo: bodyClipView.topAnchor),

            bodyStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: TemotoSpace.x1),
            bodyStack.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -TemotoSpace.x1),
            bodyStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor, constant: TemotoGestalt.subSurfacePadding),
            bodyStack.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: -TemotoGestalt.subSurfacePadding)
        ])

        buildModesBlock()
        buildProtectionBlock()
        buildDitheringBlock()
        buildInlineDitheringRow()

        outerStack.addArrangedSubview(bodyClipView)
        bodyClipView.widthAnchor.constraint(equalTo: outerStack.widthAnchor).isActive = true

        outerStack.addArrangedSubview(inlineDitheringContainer)
        inlineDitheringContainer.widthAnchor.constraint(equalTo: outerStack.widthAnchor).isActive = true
    }

    private func buildModesBlock() {
        modesStack.orientation = .vertical
        modesStack.alignment = .leading
        modesStack.spacing = TemotoGestalt.atomicGap
        modesStack.translatesAutoresizingMaskIntoConstraints = false

        bodyStack.addArrangedSubview(modesStack)
        modesStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        let infoIcon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
        let img = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        img?.isTemplate = true
        infoIcon.image = img
        infoIcon.contentTintColor = TemotoColor.subtleIcon
        infoIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            infoIcon.widthAnchor.constraint(equalToConstant: 13),
            infoIcon.heightAnchor.constraint(equalToConstant: 13)
        ])

        otherRefreshLabel.font = TemotoTypography.microCaption
        otherRefreshLabel.textColor = .secondaryLabelColor
        otherRefreshLabel.lineBreakMode = .byTruncatingTail
        otherRefreshLabel.maximumNumberOfLines = 1
        otherRefreshLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        otherRefreshRow.orientation = .horizontal
        otherRefreshRow.alignment = .centerY
        otherRefreshRow.spacing = TemotoGestalt.atomicGap
        otherRefreshRow.edgeInsets = NSEdgeInsets(top: 0, left: TemotoSpace.x1, bottom: 0, right: TemotoSpace.x1)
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
        titleLabel.font = TemotoTypography.formLabel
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
        protectionRow.spacing = TemotoGestalt.siblingGap
        protectionRow.edgeInsets = NSEdgeInsets(top: 0, left: TemotoSpace.x1, bottom: 0, right: TemotoSpace.x1)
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
        icon.contentTintColor = TemotoColor.subtleIcon
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14)
        ])

        let titleLabel = NSTextField(labelWithString: "GPU 抖色")
        titleLabel.font = TemotoTypography.formLabel
        titleLabel.textColor = .labelColor
        titleLabel.toolTip = "控制 Apple Silicon 显示控制器的帧缓冲色彩抖动（Dithering）"

        ditheringSwitch.controlSize = .mini
        ditheringSwitch.target = self
        ditheringSwitch.action = #selector(handleDitheringSwitchChanged(_:))
        ditheringSwitch.setAccessibilityLabel("GPU 抖色")

        ditheringRow.orientation = .horizontal
        ditheringRow.alignment = .centerY
        ditheringRow.spacing = TemotoGestalt.siblingGap
        ditheringRow.edgeInsets = NSEdgeInsets(top: 0, left: TemotoSpace.x1, bottom: 0, right: TemotoSpace.x1)
        ditheringRow.translatesAutoresizingMaskIntoConstraints = false
        ditheringRow.addArrangedSubview(icon)
        ditheringRow.addArrangedSubview(titleLabel)
        ditheringRow.addArrangedSubview(NSView())
        ditheringRow.addArrangedSubview(ditheringSwitch)

        bodyStack.addArrangedSubview(ditheringRow)
        ditheringRow.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        ditheringNoteContainer.translatesAutoresizingMaskIntoConstraints = false
        ditheringNoteContainer.isHidden = true

        ditheringNoteLabel.font = TemotoTypography.microCaption
        ditheringNoteLabel.textColor = .secondaryLabelColor
        ditheringNoteLabel.maximumNumberOfLines = 2
        ditheringNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        ditheringNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        ditheringNoteContainer.addSubview(ditheringNoteLabel)

        NSLayoutConstraint.activate([
            ditheringNoteLabel.leadingAnchor.constraint(equalTo: ditheringNoteContainer.leadingAnchor, constant: TemotoSpace.x1),
            ditheringNoteLabel.trailingAnchor.constraint(equalTo: ditheringNoteContainer.trailingAnchor, constant: -TemotoSpace.x1),
            ditheringNoteLabel.topAnchor.constraint(equalTo: ditheringNoteContainer.topAnchor),
            ditheringNoteLabel.bottomAnchor.constraint(equalTo: ditheringNoteContainer.bottomAnchor)
        ])

        bodyStack.addArrangedSubview(ditheringNoteContainer)
        ditheringNoteContainer.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    }

    private func buildInlineDitheringRow() {
        inlineDitheringContainer.translatesAutoresizingMaskIntoConstraints = false
        inlineDitheringContainer.isHidden = true

        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        let img = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        img?.isTemplate = true
        icon.image = img
        icon.contentTintColor = TemotoColor.subtleIcon
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15)
        ])

        let titleLabel = NSTextField(labelWithString: "GPU 抖色")
        titleLabel.font = TemotoTypography.control
        titleLabel.textColor = .labelColor
        titleLabel.toolTip = "控制 Apple Silicon 显示控制器的帧缓冲色彩抖动（Dithering）"

        inlineDitheringSwitch.controlSize = .mini
        inlineDitheringSwitch.target = self
        inlineDitheringSwitch.action = #selector(handleDitheringSwitchChanged(_:))
        inlineDitheringSwitch.setAccessibilityLabel("GPU 抖色")

        let row = NSStackView(views: [icon, titleLabel, NSView(), inlineDitheringSwitch])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = TemotoGestalt.siblingGap
        row.translatesAutoresizingMaskIntoConstraints = false
        inlineDitheringContainer.addSubview(row)

        NSLayoutConstraint.activate([
            inlineDitheringContainer.heightAnchor.constraint(equalToConstant: TemotoGestalt.controlHeight),
            row.leadingAnchor.constraint(equalTo: inlineDitheringContainer.leadingAnchor, constant: TemotoSpace.x2),
            row.trailingAnchor.constraint(equalTo: inlineDitheringContainer.trailingAnchor, constant: -TemotoSpace.x2),
            row.centerYAnchor.constraint(equalTo: inlineDitheringContainer.centerYAnchor)
        ])
    }

    func update(from info: DisplayInfo) {
        isUpdatingControls = true
        defer { isUpdatingControls = false }

        currentDisplayUUID = info.displayUUID
        let snapshot = info.colorModeSnapshot
        let dithering = info.gpuDitheringEnabled

        let oldSignature = layoutSignature()
        let hasSnapshot = (snapshot != nil)
        let hasDithering = (dithering != nil)
        let isInlineDitheringOnly = !hasSnapshot && hasDithering

        if isInlineDitheringOnly {
            expansionAnimationToken &+= 1
            isAnimatingExpansion = false
            headerControl.isHidden = true
            bodyClipView.isHidden = true
            bodyHeightConstraint.constant = 0
            bodyContainer.isHidden = true
            isExpanded = false
            inlineDitheringContainer.isHidden = false
            inlineDitheringSwitch.state = (dithering == true) ? .on : .off
            lastRenderedSnapshot = nil
        } else if hasSnapshot, let snapshot {
            inlineDitheringContainer.isHidden = true
            headerControl.isHidden = false
            bodyClipView.isHidden = false

            let summaryText = snapshot.current.compactSummary
            let isHDR = snapshot.current.isHDR
            let protectionEnabled = info.isColorModeProtected
            let hasSavedOverride = (settings.savedColorMode(for: info.displayUUID) != nil)
            let isActivelyGuarding = protectionEnabled && hasSavedOverride

            headerControl.update(
                summary: summaryText,
                isHDR: isHDR,
                isProtected: isActivelyGuarding,
                isExpanded: isExpanded,
                updateRotation: !isAnimatingExpansion
            )

            modesStack.isHidden = false
            protectionSeparator.isHidden = false
            protectionRow.isHidden = false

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

            ditheringSeparator.isHidden = !hasDithering
            ditheringRow.isHidden = !hasDithering
            if let dithering {
                ditheringSwitch.state = dithering ? .on : .off
                let is8Bit = (snapshot.current.bitDepth == 8)
                ditheringNoteContainer.isHidden = !is8Bit
            } else {
                ditheringNoteContainer.isHidden = true
            }

            if !isAnimatingExpansion {
                if isExpanded {
                    bodyHeightConstraint.constant = measuredBodyHeight()
                    bodyContainer.isHidden = false
                } else {
                    bodyHeightConstraint.constant = 0
                    bodyContainer.isHidden = true
                }
            }
        } else {
            expansionAnimationToken &+= 1
            isAnimatingExpansion = false
            headerControl.isHidden = true
            bodyClipView.isHidden = true
            bodyHeightConstraint.constant = 0
            bodyContainer.isHidden = true
            isExpanded = false
            inlineDitheringContainer.isHidden = true
            lastRenderedSnapshot = nil
        }

        if !isAnimatingExpansion && layoutSignature() != oldSignature {
            onLayoutHeightChanged?()
        }
    }

    func resetInteractionStates() {
        headerControl.resetInteractionState()
        protectionResetButton.resetInteractionState()
        for case let row as ColorModeOptionRowView in modesStack.arrangedSubviews {
            row.resetInteractionState()
        }
    }

    func reconcileHoverStates() {
        headerControl.reconcileHoverWithPointer()
        protectionResetButton.reconcileHoverWithPointer()
        for case let row as ColorModeOptionRowView in modesStack.arrangedSubviews {
            row.reconcileHoverWithPointer()
        }
    }

    func setExpanded(_ expanded: Bool, animated: Bool = false) {
        if !animated {
            expansionAnimationToken &+= 1
            isAnimatingExpansion = false
            let shouldExpand = expanded && !headerControl.isHidden
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if shouldExpand && bodyContainer.isHidden {
                bodyContainer.isHidden = false
                bodyClipView.layoutSubtreeIfNeeded()
            }
            let targetHeight: CGFloat = shouldExpand ? measuredBodyHeight() : 0
            let stateChanged = (isExpanded != shouldExpand) || abs(bodyHeightConstraint.constant - targetHeight) > 0.5
            isExpanded = shouldExpand
            bodyHeightConstraint.constant = targetHeight
            bodyContainer.isHidden = !shouldExpand
            CATransaction.commit()
            headerControl.setExpanded(shouldExpand, animated: false)
            if stateChanged {
                onLayoutHeightChanged?()
            }
            return
        }

        guard isExpanded != expanded else { return }
        guard !headerControl.isHidden else {
            expansionAnimationToken &+= 1
            isAnimatingExpansion = false
            isExpanded = false
            bodyHeightConstraint.constant = 0
            bodyContainer.isHidden = true
            return
        }

        if expanded && bodyContainer.isHidden {
            // Reveal and lay out before the animation group so AppKit does not attach an implicit CATransition fade.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bodyContainer.isHidden = false
            bodyClipView.layoutSubtreeIfNeeded()
            CATransaction.commit()
        }

        let targetHeight: CGFloat = expanded ? measuredBodyHeight() : 0
        let delta = targetHeight - bodyHeightConstraint.constant
        expansionAnimationToken &+= 1
        let token = expansionAnimationToken

        let applyAnimations: () -> Void = { [weak self] in
            guard let self, self.expansionAnimationToken == token else { return }
            self.isExpanded = expanded
            self.isAnimatingExpansion = true
            self.bodyHeightConstraint.animator().constant = targetHeight
            self.headerControl.setExpanded(expanded, animated: true)
        }
        let finishAnimations: () -> Void = { [weak self] in
            guard let self, self.expansionAnimationToken == token else { return }
            self.isAnimatingExpansion = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if self.isExpanded {
                self.bodyHeightConstraint.constant = self.measuredBodyHeight()
                self.bodyContainer.isHidden = false
            } else {
                self.bodyHeightConstraint.constant = 0
                self.bodyContainer.isHidden = true
            }
            CATransaction.commit()
            self.reconcileHoverStates()
        }

        if let coordinator = onExpansionAnimationRequested {
            coordinator(delta, TemotoMotion.colorModeExpandDuration, applyAnimations, finishAnimations)
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = TemotoMotion.colorModeExpandDuration
                ctx.timingFunction = TemotoMotion.silkyDeceleration
                ctx.allowsImplicitAnimation = false
                applyAnimations()
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    finishAnimations()
                    self?.onLayoutHeightChanged?()
                }
            })
        }
    }

    private func toggleExpanded() {
        setExpanded(!isExpanded, animated: true)
    }

    private func measuredBodyHeight() -> CGFloat {
        bodyClipView.layoutSubtreeIfNeeded()
        bodyContainer.layoutSubtreeIfNeeded()
        return ceil(bodyContainer.fittingSize.height)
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
        sig = sig * 31 + (headerControl.isHidden ? 0 : 1)
        sig = sig * 31 + (bodyClipView.isHidden ? 0 : 1)
        sig = sig * 31 + (inlineDitheringContainer.isHidden ? 0 : 1)
        sig = sig * 31 + modesStack.arrangedSubviews.count
        sig = sig * 31 + (otherRefreshRow.isHidden ? 0 : 1)
        sig = sig * 31 + (protectionRow.isHidden ? 0 : 1)
        sig = sig * 31 + (ditheringRow.isHidden ? 0 : 1)
        sig = sig * 31 + (ditheringNoteContainer.isHidden ? 0 : 1)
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
    private let summaryLabel = NSTextField(labelWithString: "")
    private let chevronContainer = NSView()
    private let chevronView = NSImageView()

    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false
    private var expandedState = false
    private var isHDRSummary = false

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
        setAccessibilityRole(.disclosureTriangle)
        setAccessibilityLabel("色彩模式")

        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        let paletteImg = (NSImage(systemSymbolName: "swatchpalette", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil))?
            .withSymbolConfiguration(cfg)
        paletteImg?.isTemplate = true
        iconView.image = paletteImg
        iconView.contentTintColor = TemotoColor.subtleIcon
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15)
        ])

        titleLabel.font = TemotoTypography.control
        titleLabel.textColor = .labelColor

        let shieldCfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        let shieldImg = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: "自动设定保护已生效")?
            .withSymbolConfiguration(shieldCfg)
        shieldImg?.isTemplate = true
        protectedDot.image = shieldImg
        protectedDot.contentTintColor = NSColor.controlAccentColor.withAlphaComponent(0.86)
        protectedDot.isHidden = true
        protectedDot.toolTip = "自动设定保护已生效"
        protectedDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            protectedDot.widthAnchor.constraint(equalToConstant: 12),
            protectedDot.heightAnchor.constraint(equalToConstant: 12)
        ])

        summaryLabel.font = TemotoTypography.inlineControlMono
        summaryLabel.alignment = .right
        summaryLabel.usesSingleLineMode = true
        summaryLabel.cell?.wraps = false
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.maximumNumberOfLines = 1
        summaryLabel.setContentHuggingPriority(.required, for: .horizontal)
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let chevronCfg = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        let chevronImg = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(chevronCfg)
        chevronImg?.isTemplate = true

        chevronContainer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            chevronContainer.widthAnchor.constraint(equalToConstant: 10),
            chevronContainer.heightAnchor.constraint(equalToConstant: 10)
        ])

        chevronView.translatesAutoresizingMaskIntoConstraints = true
        chevronView.frame = NSRect(x: 0, y: 0, width: 10, height: 10)
        chevronView.imageScaling = .scaleProportionallyDown
        chevronView.image = chevronImg
        chevronView.contentTintColor = TemotoColor.subtleIcon
        chevronContainer.addSubview(chevronView)
        setExpanded(false, animated: false)

        let leadingGroup = NSStackView(views: [iconView, titleLabel])
        leadingGroup.orientation = .horizontal
        leadingGroup.alignment = .centerY
        leadingGroup.spacing = TemotoGestalt.siblingGap

        let trailingGroup = NSStackView(views: [protectedDot, summaryLabel, chevronContainer])
        trailingGroup.orientation = .horizontal
        trailingGroup.alignment = .centerY
        trailingGroup.spacing = 4
        trailingGroup.detachesHiddenViews = true

        let row = NSStackView(views: [leadingGroup, NSView(), trailingGroup])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = TemotoGestalt.siblingGap
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TemotoGestalt.controlHeight),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TemotoSpace.x2),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TemotoSpace.x2),
            row.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateBackground()
    }

    func update(
        summary: String,
        isHDR: Bool,
        isProtected: Bool,
        isExpanded: Bool,
        updateRotation: Bool = true
    ) {
        isHDRSummary = isHDR
        summaryLabel.isHidden = summary.isEmpty
        summaryLabel.stringValue = summary
        protectedDot.isHidden = !isProtected
        if updateRotation {
            setExpanded(isExpanded, animated: false)
        } else {
            expandedState = isExpanded
            updateBackground()
        }
    }

    func setExpanded(_ expanded: Bool, animated: Bool = false) {
        expandedState = expanded
        chevronView.setAccessibilityLabel(expanded ? "收起色彩模式" : "展开色彩模式")
        updateBackground()

        // Non-flipped AppKit coordinates: -90 deg rotates chevron.right clockwise to point downward.
        let targetDegrees: CGFloat = expanded ? -90 : 0
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = TemotoMotion.colorModeExpandDuration
                ctx.timingFunction = TemotoMotion.silkyDeceleration
                ctx.allowsImplicitAnimation = true
                chevronView.animator().frameCenterRotation = targetDegrees
            }
        } else {
            chevronView.frameCenterRotation = targetDegrees
        }
    }

    func resetInteractionState() {
        if isHovered || isPressed {
            isHovered = false
            isPressed = false
            updateBackground()
        }
    }

    func reconcileHoverWithPointer() {
        let shouldHover = temotoIsPointerInsideVisibleRect
        if isHovered != shouldHover || (!shouldHover && isPressed) {
            isHovered = shouldHover
            if !shouldHover {
                isPressed = false
            }
            updateBackground()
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
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
        if isHovered && !temotoIsPointerInsideVisibleRect {
            resetInteractionState()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard temotoContainsEventLocation(event) else { return }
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
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if self.isPressed {
                self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.11 : 0.075).cgColor
            } else if self.isHovered {
                self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.06 : 0.04).cgColor
            } else if self.expandedState {
                self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.03 : 0.02).cgColor
            } else {
                self.layer?.backgroundColor = NSColor.clear.cgColor
            }
            CATransaction.commit()

            if self.isHDRSummary {
                self.summaryLabel.textColor = isDark
                    ? (NSColor.systemTeal.blended(withFraction: 0.25, of: .white) ?? .systemTeal)
                    : (NSColor.systemTeal.blended(withFraction: 0.25, of: .black) ?? .systemTeal)
            } else if self.isHovered || self.isPressed {
                self.summaryLabel.textColor = .labelColor
            } else {
                self.summaryLabel.textColor = base.withAlphaComponent(isDark ? 0.86 : 0.78)
            }

            let chevronAlpha: CGFloat = (self.isHovered || self.isPressed)
                ? (isDark ? 0.84 : 0.72)
                : (isDark ? 0.44 : 0.36)
            self.chevronView.contentTintColor = base.withAlphaComponent(chevronAlpha)
        }
    }
}

@MainActor
private final class ColorModeInlineSurfaceView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
private final class ColorModeBodyContainerView: NSView {
    private let topDivider = TemotoSeparatorView(thickness: 0.5, alpha: 0.08)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(topDivider)
        NSLayoutConstraint.activate([
            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TemotoSpace.x2),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TemotoSpace.x2),
            topDivider.topAnchor.constraint(equalTo: topAnchor)
        ])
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
            temotoWithoutImplicitLayerActions {
                self.layer?.backgroundColor = NSColor.black
                    .withAlphaComponent(isDark ? 0.14 : 0.025).cgColor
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
        layer?.cornerRadius = TemotoGestalt.controlRadius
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
        bitDepthLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: isSelectedMode ? .semibold : .regular)
        bitDepthLabel.textColor = isSelectedMode ? .labelColor : .secondaryLabelColor
        bitDepthLabel.setContentHuggingPriority(.required, for: .horizontal)
        bitDepthLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        var leftViews: [NSView] = [indicator, bitDepthLabel]
        if mode.isPreferred {
            let star = NSTextField(labelWithString: "★")
            star.font = TemotoTypography.badge
            star.textColor = .systemOrange
            star.toolTip = "系统推荐默认色彩模式"
            star.setContentHuggingPriority(.required, for: .horizontal)
            leftViews.append(star)
        }

        let leftStack = NSStackView(views: leftViews)
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 3
        leftStack.translatesAutoresizingMaskIntoConstraints = false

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
            let chromaStyle: TemotoBadgeView.Style
            if chroma == "4:4:4" {
                chromaStyle = .green
            } else if chroma == "4:2:2" {
                chromaStyle = .orange
            } else if chroma == "4:2:0" {
                chromaStyle = .red
            } else {
                chromaStyle = .neutral
            }
            badgeViews.append(
                TemotoBadgeView(
                    text: chroma,
                    style: chromaStyle,
                    compact: true
                )
            )
        }

        if let rangeLabel = mode.rangeLabel {
            let compactRangeText = (mode.isFullRange == false) ? "有限" : rangeLabel
            let rangeBadge = TemotoBadgeView(
                text: compactRangeText,
                style: (mode.isFullRange == true) ? .green : .red,
                compact: true
            )
            rangeBadge.toolTip = rangeLabel
            badgeViews.append(rangeBadge)
        }

        let badgesStack = NSStackView(views: badgeViews)
        badgesStack.orientation = .horizontal
        badgesStack.alignment = .centerY
        badgesStack.spacing = 3
        badgesStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(leftStack)
        addSubview(badgesStack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TemotoGestalt.controlHeight),
            leftStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TemotoSpace.x1),
            leftStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgesStack.leadingAnchor.constraint(greaterThanOrEqualTo: leftStack.trailingAnchor, constant: TemotoSpace.x1),
            badgesStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TemotoSpace.x1),
            badgesStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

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
        let shouldHover = isSelectableMode && !isSelectedMode && temotoIsPointerInsideVisibleRect
        if isHovered != shouldHover || (!shouldHover && isPressed) {
            isHovered = shouldHover
            if !shouldHover {
                isPressed = false
            }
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
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
        if isHovered && !temotoIsPointerInsideVisibleRect {
            resetInteractionState()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isSelectableMode && !isSelectedMode && temotoContainsEventLocation(event) else { return }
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
            CATransaction.begin()
            CATransaction.setDisableActions(true)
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
            CATransaction.commit()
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
        layer?.cornerRadius = TemotoGestalt.badgeRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        setAccessibilityRole(.button)
        setAccessibilityLabel("恢复自动色彩模式")

        label.font = TemotoTypography.badge
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TemotoSpace.x2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TemotoSpace.x2),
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

    func resetInteractionState() {
        if isHovered || isPressed {
            isHovered = false
            isPressed = false
            updateAppearance()
        }
    }

    func reconcileHoverWithPointer() {
        let shouldHover = temotoIsPointerInsideVisibleRect
        if isHovered != shouldHover || (!shouldHover && isPressed) {
            isHovered = shouldHover
            if !shouldHover {
                isPressed = false
            }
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
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
        if isHovered && !temotoIsPointerInsideVisibleRect {
            resetInteractionState()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard temotoContainsEventLocation(event) else { return }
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
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.layer?.backgroundColor = base.withAlphaComponent(alpha).cgColor
            self.layer?.borderColor = base.withAlphaComponent(isDark ? 0.14 : 0.10).cgColor
            CATransaction.commit()
            self.label.textColor = self.isHovered ? .labelColor : .secondaryLabelColor
        }
    }
}
