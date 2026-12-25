import AppKit
import QuartzCore
import FoveaCore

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
    private var isBusy = false

    func setBusy(_ busy: Bool) {
        isBusy = busy
        protectionResetButton.isEnabled = !busy
        for view in modesStack.arrangedSubviews {
            if let row = view as? ColorModeOptionRowView {
                row.isEnabled = !busy
            }
        }
    }

    private let outerStack = NSStackView()
    private let headerControl = ColorModeDisclosureHeaderView()
    private let bodyClipView = FlippedStackContainerView()
    private var bodyHeightConstraint: NSLayoutConstraint!
    private let bodyContainer = ColorModeBodyContainerView()
    private let bodyStack = NSStackView()
    private let inlineDitheringContainer = ColorModeInlineSurfaceView()
    private let inlineDitheringSwitch = NSSwitch()

    private let modesStack = NSStackView()
    private let otherRefreshHeader = ColorModeOtherRefreshHeaderView()
    private let otherRefreshModesStack = NSStackView()
    private var isOtherRefreshExpanded = false

    private let protectionSeparator = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)
    private let protectionRow = NSStackView()
    private let protectionIconView = NSImageView()
    private let protectionResetButton = ColorModeMiniResetButton()
    private let protectionSwitch = NSSwitch()

    private let ditheringSeparator = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)
    private let ditheringRow = NSStackView()
    private let ditheringSwitch = NSSwitch()
    private let ditheringNoteContainer = NSView()
    private let ditheringNoteLabel = NSTextField(wrappingLabelWithString: FoveaL10n.tr("panel.color.dithering_note", default: "8-bit 下减少渐变断层，易眼疲劳可关闭"))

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
        bodyStack.spacing = FoveaGestalt.siblingGap
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(bodyStack)

        NSLayoutConstraint.activate([
            bodyContainer.leadingAnchor.constraint(equalTo: bodyClipView.leadingAnchor),
            bodyContainer.trailingAnchor.constraint(equalTo: bodyClipView.trailingAnchor),
            bodyContainer.topAnchor.constraint(equalTo: bodyClipView.topAnchor, constant: FoveaSpace.x1),

            bodyStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: FoveaSpace.x1),
            bodyStack.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -FoveaSpace.x1),
            bodyStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor, constant: FoveaGestalt.subSurfacePadding),
            bodyStack.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: -FoveaGestalt.subSurfacePadding)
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
        modesStack.spacing = FoveaGestalt.atomicGap
        modesStack.translatesAutoresizingMaskIntoConstraints = false

        bodyStack.addArrangedSubview(modesStack)
        modesStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        otherRefreshHeader.onToggle = { [weak self] in
            self?.toggleOtherRefreshExpanded()
        }
        otherRefreshHeader.isHidden = true

        bodyStack.addArrangedSubview(otherRefreshHeader)
        otherRefreshHeader.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        bodyStack.setCustomSpacing(FoveaGestalt.atomicGap, after: otherRefreshHeader)

        otherRefreshModesStack.orientation = .vertical
        otherRefreshModesStack.alignment = .leading
        otherRefreshModesStack.spacing = FoveaGestalt.atomicGap
        otherRefreshModesStack.translatesAutoresizingMaskIntoConstraints = false
        otherRefreshModesStack.isHidden = true

        bodyStack.addArrangedSubview(otherRefreshModesStack)
        otherRefreshModesStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    }

    private func buildProtectionBlock() {
        bodyStack.addArrangedSubview(protectionSeparator)
        protectionSeparator.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        protectionIconView.imageScaling = .scaleNone
        protectionIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            protectionIconView.widthAnchor.constraint(equalToConstant: 14),
            protectionIconView.heightAnchor.constraint(equalToConstant: 14)
        ])

        let titleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.color.auto_protect", default: "自动保护"))
        titleLabel.font = FoveaTypography.formLabel
        titleLabel.textColor = .labelColor
        titleLabel.toolTip = FoveaL10n.tr("panel.color.auto_protect_tooltip", default: "唤醒或重连后自动恢复已选色彩模式")

        protectionResetButton.titleText = FoveaL10n.tr("settings.displays.value_auto", default: "自动")
        protectionResetButton.toolTip = FoveaL10n.tr("panel.color.reset_auto_tooltip", default: "恢复系统默认色彩模式")
        protectionResetButton.onClick = { [weak self] in
            self?.onResetColorModeToAuto?()
        }

        protectionSwitch.controlSize = .small
        protectionSwitch.target = self
        protectionSwitch.action = #selector(handleProtectionSwitchChanged(_:))
        protectionSwitch.setAccessibilityLabel(FoveaL10n.tr("panel.color.auto_protect", default: "自动保护"))

        protectionRow.orientation = .horizontal
        protectionRow.alignment = .centerY
        protectionRow.spacing = FoveaGestalt.siblingGap
        protectionRow.edgeInsets = NSEdgeInsets(top: 0, left: FoveaSpace.x1, bottom: 0, right: FoveaSpace.x1)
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
        icon.image = foveaCenteredSymbolImage("waveform", pointSize: 11, weight: .medium, boxSize: 14)
        icon.imageScaling = .scaleNone
        icon.contentTintColor = FoveaColor.subtleIcon
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14)
        ])

        let titleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.color.gpu_dithering", default: "GPU 抖色"))
        titleLabel.font = FoveaTypography.formLabel
        titleLabel.textColor = .labelColor
        titleLabel.toolTip = nil

        ditheringSwitch.controlSize = .small
        ditheringSwitch.target = self
        ditheringSwitch.action = #selector(handleDitheringSwitchChanged(_:))
        ditheringSwitch.setAccessibilityLabel(FoveaL10n.tr("panel.color.gpu_dithering", default: "GPU 抖色"))

        ditheringRow.orientation = .horizontal
        ditheringRow.alignment = .centerY
        ditheringRow.spacing = FoveaGestalt.siblingGap
        ditheringRow.edgeInsets = NSEdgeInsets(top: 0, left: FoveaSpace.x1, bottom: 0, right: FoveaSpace.x1)
        ditheringRow.translatesAutoresizingMaskIntoConstraints = false
        ditheringRow.addArrangedSubview(icon)
        ditheringRow.addArrangedSubview(titleLabel)
        ditheringRow.addArrangedSubview(NSView())
        ditheringRow.addArrangedSubview(ditheringSwitch)

        bodyStack.addArrangedSubview(ditheringRow)
        ditheringRow.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        ditheringNoteContainer.translatesAutoresizingMaskIntoConstraints = false
        ditheringNoteContainer.isHidden = true

        ditheringNoteLabel.font = FoveaTypography.microCaption
        ditheringNoteLabel.textColor = .secondaryLabelColor
        ditheringNoteLabel.maximumNumberOfLines = 2
        ditheringNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        ditheringNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        ditheringNoteContainer.addSubview(ditheringNoteLabel)

        NSLayoutConstraint.activate([
            ditheringNoteLabel.leadingAnchor.constraint(equalTo: ditheringNoteContainer.leadingAnchor, constant: FoveaSpace.x1),
            ditheringNoteLabel.trailingAnchor.constraint(equalTo: ditheringNoteContainer.trailingAnchor, constant: -FoveaSpace.x1),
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
        icon.image = foveaCenteredSymbolImage("waveform", pointSize: 12, weight: .medium, boxSize: 15)
        icon.imageScaling = .scaleNone
        icon.contentTintColor = FoveaColor.subtleIcon
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15)
        ])

        let titleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.color.gpu_dithering", default: "GPU 抖色"))
        titleLabel.font = FoveaTypography.control
        titleLabel.textColor = .labelColor
        titleLabel.toolTip = nil

        inlineDitheringSwitch.controlSize = .small
        inlineDitheringSwitch.target = self
        inlineDitheringSwitch.action = #selector(handleDitheringSwitchChanged(_:))
        inlineDitheringSwitch.setAccessibilityLabel(FoveaL10n.tr("panel.color.gpu_dithering", default: "GPU 抖色"))

        let row = NSStackView(views: [icon, titleLabel, NSView(), inlineDitheringSwitch])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = FoveaGestalt.siblingGap
        row.translatesAutoresizingMaskIntoConstraints = false
        inlineDitheringContainer.addSubview(row)

        NSLayoutConstraint.activate([
            inlineDitheringContainer.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            row.leadingAnchor.constraint(equalTo: inlineDitheringContainer.leadingAnchor, constant: FoveaSpace.x2),
            row.trailingAnchor.constraint(equalTo: inlineDitheringContainer.trailingAnchor, constant: -FoveaSpace.x2),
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
                let canExpandOther = !snapshot.otherRefreshModes.isEmpty
                if !canExpandOther {
                    isOtherRefreshExpanded = false
                }
                let text = FoveaL10n.trFormat(
                    "panel.color.other_refresh_modes",
                    default: "其他刷新率另有 %d 种",
                    snapshot.otherRefreshModeCount
                )
                otherRefreshHeader.update(
                    title: text,
                    expandable: canExpandOther,
                    expanded: isOtherRefreshExpanded
                )
                otherRefreshHeader.isHidden = false
                otherRefreshModesStack.isHidden = !(canExpandOther && isOtherRefreshExpanded)
            } else {
                isOtherRefreshExpanded = false
                otherRefreshHeader.isHidden = true
                otherRefreshModesStack.isHidden = true
            }

            protectionSwitch.state = protectionEnabled ? .on : .off
            protectionResetButton.isHidden = !hasSavedOverride

            let lockName: String
            let lockTint: NSColor
            if isActivelyGuarding {
                lockName = "lock.fill"
                lockTint = .controlAccentColor
            } else if protectionEnabled {
                lockName = "lock"
                lockTint = .secondaryLabelColor
            } else {
                lockName = "lock.open"
                lockTint = .tertiaryLabelColor
            }
            protectionIconView.image = foveaCenteredSymbolImage(lockName, pointSize: 11.5, weight: .semibold, boxSize: 14)
            protectionIconView.contentTintColor = lockTint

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
        otherRefreshHeader.resetInteractionState()
        protectionResetButton.resetInteractionState()
        for case let row as ColorModeOptionRowView in modesStack.arrangedSubviews {
            row.resetInteractionState()
        }
    }

    func reconcileHoverStates() {
        headerControl.reconcileHoverWithPointer()
        otherRefreshHeader.reconcileHoverWithPointer()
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
            bodyContainer.alphaValue = shouldExpand ? 1.0 : 0.0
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
            // Lay out before animating to suppress AppKit's implicit CATransition fade.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bodyContainer.alphaValue = 0.0
            bodyContainer.isHidden = false
            bodyClipView.layoutSubtreeIfNeeded()
            CATransaction.commit()
        }

        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !shouldAnimate {
            expansionAnimationToken &+= 1
            isAnimatingExpansion = false
            isExpanded = expanded
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if expanded {
                bodyContainer.isHidden = false
                bodyContainer.alphaValue = 1.0
                bodyHeightConstraint.constant = measuredBodyHeight()
            } else {
                bodyHeightConstraint.constant = 0
                bodyContainer.alphaValue = 0.0
                bodyContainer.isHidden = true
            }
            headerControl.setExpanded(expanded, animated: false)
            CATransaction.commit()
            reconcileHoverStates()
            onLayoutHeightChanged?()
            return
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
            self.bodyContainer.animator().alphaValue = expanded ? 1.0 : 0.0
            self.headerControl.setExpanded(expanded, animated: true)
        }
        let finishAnimations: () -> Void = { [weak self] in
            guard let self, self.expansionAnimationToken == token else { return }
            self.isAnimatingExpansion = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if self.isExpanded {
                let settled = self.measuredBodyHeight()
                if abs(self.bodyHeightConstraint.constant - settled) > 1.0 {
                    self.bodyHeightConstraint.constant = settled
                }
                self.bodyContainer.alphaValue = 1.0
                self.bodyContainer.isHidden = false
            } else {
                self.bodyHeightConstraint.constant = 0
                self.bodyContainer.alphaValue = 0.0
                self.bodyContainer.isHidden = true
            }
            CATransaction.commit()
        }

        if let coordinator = onExpansionAnimationRequested {
            coordinator(delta, FoveaMotion.colorModeExpandDuration, applyAnimations, finishAnimations)
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = FoveaMotion.colorModeExpandDuration
                ctx.timingFunction = FoveaMotion.silkyDeceleration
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
        return ceil(bodyContainer.fittingSize.height) + FoveaSpace.x1
    }

    private func toggleOtherRefreshExpanded() {
        guard !otherRefreshModesStack.arrangedSubviews.isEmpty else { return }
        isOtherRefreshExpanded.toggle()
        otherRefreshHeader.setExpanded(isOtherRefreshExpanded)
        otherRefreshModesStack.isHidden = !isOtherRefreshExpanded
        if isExpanded && !isAnimatingExpansion {
            bodyHeightConstraint.constant = measuredBodyHeight()
        }
        onLayoutHeightChanged?()
    }

    private func rebuildModeRows(from snapshot: DisplayColorModeSnapshot) {
        modesStack.arrangedSubviews.forEach {
            modesStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        otherRefreshModesStack.arrangedSubviews.forEach {
            otherRefreshModesStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let modes = snapshot.compatibleModes.isEmpty ? [snapshot.current] : snapshot.compatibleModes
        let metrics = ColorModeColumnMetrics.measure(
            compatibleModes: modes,
            otherRefreshModes: snapshot.otherRefreshModes
        )

        for mode in modes {
            let isSelected = (mode.id == snapshot.current.id)
            let row = ColorModeOptionRowView(
                mode: mode,
                isSelected: isSelected,
                isSelectable: snapshot.canSet || !isSelected,
                metrics: metrics
            )
            row.isEnabled = !isBusy
            row.onClick = { [weak self] in
                guard let self, !self.isBusy, !isSelected else { return }
                self.onSelectColorMode?(mode)
            }
            modesStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: modesStack.widthAnchor).isActive = true
        }

        for entry in snapshot.otherRefreshModes {
            let row = ColorModeOptionRowView(
                mode: entry.mode,
                isSelected: false,
                isSelectable: false,
                metrics: metrics,
                otherRefreshEntry: entry
            )
            otherRefreshModesStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: otherRefreshModesStack.widthAnchor).isActive = true
        }
    }

    private func layoutSignature() -> Int {
        var sig = isExpanded ? 1 : 0
        sig = sig * 31 + (headerControl.isHidden ? 0 : 1)
        sig = sig * 31 + (bodyClipView.isHidden ? 0 : 1)
        sig = sig * 31 + (inlineDitheringContainer.isHidden ? 0 : 1)
        sig = sig * 31 + modesStack.arrangedSubviews.count
        sig = sig * 31 + (otherRefreshHeader.isHidden ? 0 : 1)
        sig = sig * 31 + (otherRefreshModesStack.isHidden ? 0 : otherRefreshModesStack.arrangedSubviews.count + 1)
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
    private let titleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.card.color_mode", default: "色彩模式"))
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
        layer?.cornerRadius = FoveaGestalt.inlineControlRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        setAccessibilityRole(.disclosureTriangle)
        setAccessibilityLabel(FoveaL10n.tr("panel.card.color_mode", default: "色彩模式"))

        let paletteImg = foveaCenteredSymbolImage("swatchpalette", pointSize: 12, weight: .medium, boxSize: 15)
            ?? foveaCenteredSymbolImage("paintpalette", pointSize: 12, weight: .medium, boxSize: 15)
        iconView.image = paletteImg
        iconView.imageScaling = .scaleNone
        iconView.contentTintColor = FoveaColor.subtleIcon
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15)
        ])

        titleLabel.font = FoveaTypography.control
        titleLabel.textColor = .labelColor

        protectedDot.image = foveaCenteredSymbolImage(
            "lock.fill",
            pointSize: 10,
            weight: .semibold,
            boxSize: 12,
            accessibilityDescription: FoveaL10n.tr("panel.color.protected", default: "色彩模式已锁定")
        )
        protectedDot.toolTip = FoveaL10n.tr("panel.color.protected", default: "色彩模式已锁定")
        protectedDot.imageScaling = .scaleNone
        protectedDot.contentTintColor = NSColor.controlAccentColor.withAlphaComponent(0.86)
        protectedDot.isHidden = true
        protectedDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            protectedDot.widthAnchor.constraint(equalToConstant: 12),
            protectedDot.heightAnchor.constraint(equalToConstant: 12)
        ])

        summaryLabel.font = FoveaTypography.inlineControlMono
        summaryLabel.alignment = .right
        summaryLabel.usesSingleLineMode = true
        summaryLabel.cell?.wraps = false
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.maximumNumberOfLines = 1
        summaryLabel.setContentHuggingPriority(.required, for: .horizontal)
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let chevronImg = foveaCenteredSymbolImage("chevron.right", pointSize: 9, weight: .semibold, boxSize: 10)

        chevronContainer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            chevronContainer.widthAnchor.constraint(equalToConstant: 10),
            chevronContainer.heightAnchor.constraint(equalToConstant: 10)
        ])

        chevronView.wantsLayer = true
        chevronView.translatesAutoresizingMaskIntoConstraints = true
        chevronView.frame = NSRect(x: 0, y: 0, width: 10, height: 10)
        chevronView.imageScaling = .scaleNone
        chevronView.image = chevronImg
        chevronView.contentTintColor = FoveaColor.subtleIcon
        chevronContainer.addSubview(chevronView)
        setExpanded(false, animated: false)

        let leadingGroup = NSStackView(views: [iconView, titleLabel])
        leadingGroup.orientation = .horizontal
        leadingGroup.alignment = .centerY
        leadingGroup.spacing = FoveaGestalt.siblingGap

        let trailingGroup = NSStackView(views: [protectedDot, summaryLabel, chevronContainer])
        trailingGroup.orientation = .horizontal
        trailingGroup.alignment = .centerY
        trailingGroup.spacing = 4
        trailingGroup.detachesHiddenViews = true

        let row = NSStackView(views: [leadingGroup, NSView(), trailingGroup])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = FoveaGestalt.siblingGap
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: FoveaSpace.x2),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -FoveaSpace.x2),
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
        titleLabel.stringValue = FoveaL10n.tr("panel.card.color_mode", default: "色彩模式")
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
        setAccessibilityExpanded(expanded)
        chevronView.setAccessibilityLabel(expanded
            ? FoveaL10n.tr("panel.card.collapse", default: "收起详情")
            : FoveaL10n.tr("panel.card.expand", default: "展开详情"))
        updateBackground()

        // Non-flipped coordinates: -pi/2 rotates clockwise around the 10x10 center.
        let targetRadians: CGFloat = expanded ? -(.pi * 0.5) : 0
        var targetTransform = CATransform3DIdentity
        targetTransform = CATransform3DTranslate(targetTransform, 5, 5, 0)
        targetTransform = CATransform3DRotate(targetTransform, targetRadians, 0, 0, 1)
        targetTransform = CATransform3DTranslate(targetTransform, -5, -5, 0)

        guard let layer = chevronView.layer else { return }
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fromTransform = layer.presentation()?.transform ?? layer.transform
            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = NSValue(caTransform3D: fromTransform)
            anim.toValue = NSValue(caTransform3D: targetTransform)
            anim.duration = FoveaMotion.colorModeExpandDuration
            anim.timingFunction = FoveaMotion.silkyDeceleration
            foveaWithoutImplicitLayerActions {
                layer.transform = targetTransform
            }
            layer.add(anim, forKey: "fovea.chevronRotation")
        } else {
            layer.removeAnimation(forKey: "fovea.chevronRotation")
            foveaWithoutImplicitLayerActions {
                layer.transform = targetTransform
            }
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
        let shouldHover = foveaIsPointerInsideVisibleRect
        if !shouldHover && (isHovered || isPressed) {
            isHovered = false
            isPressed = false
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
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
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
        guard foveaContainsEventLocation(event) else { return }
        isHovered = true
        updateBackground()
    }

    override func mouseMoved(with event: NSEvent) {
        let inside = foveaContainsEventLocation(event)
        if inside != isHovered {
            isHovered = inside
            updateBackground()
        }
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateBackground()
    }

    override var acceptsFirstResponder: Bool { true }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        let radius = layer?.cornerRadius ?? 6
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            onToggle?()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        onToggle?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateBackground()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateBackground()
        guard wasPressed else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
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
            let isDark = self.foveaIsDarkAppearance
            let base: NSColor = isDark ? .white : .black
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if self.isPressed {
                self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.11 : 0.075).cgColor
            } else if self.isHovered {
                self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.06 : 0.04).cgColor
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
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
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
                self.layer?.backgroundColor = base
                    .withAlphaComponent(isDark ? 0.035 : 0.022).cgColor
                self.layer?.borderColor = base
                    .withAlphaComponent(isDark ? 0.08 : 0.06).cgColor
            }
        }
    }
}

@MainActor
private struct ColorModeColumnMetrics {
    let bitDepthWidth: CGFloat
    let dynamicRangeWidth: CGFloat
    let trailingSlotWidth: CGFloat

    static func measure(
        compatibleModes: [DisplayColorMode],
        otherRefreshModes: [OtherRefreshColorMode]
    ) -> ColorModeColumnMetrics {
        let bitFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let captionFont = FoveaTypography.microCaption
        let monoCaptionFont = NSFont.monospacedDigitSystemFont(ofSize: captionFont.pointSize, weight: .regular)
        let limitedText = FoveaL10n.tr("panel.color.limited", default: "有限")

        var maxBitW: CGFloat = 0
        var maxDRW: CGFloat = 0
        var maxTrailingW: CGFloat = 0

        let allModes = compatibleModes + otherRefreshModes.map(\.mode)
        for mode in allModes {
            let bw = ceil(NSAttributedString(string: mode.bitDepthLabel, attributes: [.font: bitFont]).size().width)
            if bw > maxBitW { maxBitW = bw }

            let drW: CGFloat
            if mode.isHDR {
                drW = ceil(FoveaBadgeView(text: mode.dynamicRangeLabel, style: .teal, compact: true).fittingSize.width)
            } else {
                drW = ceil(NSAttributedString(string: mode.dynamicRangeLabel, attributes: [.font: captionFont]).size().width)
            }
            if drW > maxDRW { maxDRW = drW }
        }

        for mode in compatibleModes {
            if mode.isFullRange == false {
                let w = ceil(FoveaBadgeView(text: limitedText, style: .orange, compact: true).fittingSize.width)
                if w > maxTrailingW { maxTrailingW = w }
            } else if mode.isFullRange == true, let rangeLabel = mode.rangeLabel {
                let w = ceil(NSAttributedString(string: rangeLabel, attributes: [.font: captionFont]).size().width)
                if w > maxTrailingW { maxTrailingW = w }
            }
        }

        for entry in otherRefreshModes {
            let w = ceil(NSAttributedString(string: entry.compactRefreshLabel, attributes: [.font: monoCaptionFont]).size().width)
            if w > maxTrailingW { maxTrailingW = w }
        }

        return ColorModeColumnMetrics(
            bitDepthWidth: maxBitW,
            dynamicRangeWidth: maxDRW,
            trailingSlotWidth: maxTrailingW
        )
    }
}

@MainActor
private final class ColorModeOtherRefreshHeaderView: NSControl {
    var onToggle: (() -> Void)?

    private let infoIcon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false
    private var isExpandable = false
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
        layer?.cornerRadius = FoveaGestalt.controlRadius
        layer?.cornerCurve = .continuous
        setAccessibilityRole(.disclosureTriangle)

        infoIcon.image = foveaCenteredSymbolImage("info.circle", pointSize: 10.5, weight: .medium, boxSize: 13)
        infoIcon.imageScaling = .scaleNone
        infoIcon.contentTintColor = FoveaColor.subtleIcon
        infoIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            infoIcon.widthAnchor.constraint(equalToConstant: 13),
            infoIcon.heightAnchor.constraint(equalToConstant: 13)
        ])

        titleLabel.font = FoveaTypography.microCaption
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        chevronView.image = foveaCenteredSymbolImage("chevron.right", pointSize: 8.5, weight: .semibold, boxSize: 10)
        chevronView.imageScaling = .scaleNone
        chevronView.contentTintColor = FoveaColor.subtleIcon
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            chevronView.widthAnchor.constraint(equalToConstant: 10),
            chevronView.heightAnchor.constraint(equalToConstant: 10)
        ])

        let row = NSStackView(views: [infoIcon, titleLabel, NSView(), chevronView])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: FoveaSpace.x1),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -FoveaSpace.x1),
            row.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    func update(title: String, expandable: Bool, expanded: Bool) {
        titleLabel.stringValue = title
        isExpandable = expandable
        chevronView.isHidden = !expandable
        setAccessibilityLabel(title)
        setExpanded(expanded)
    }

    func setExpanded(_ expanded: Bool) {
        expandedState = expanded
        setAccessibilityExpanded(expanded)
        let symbol = expanded ? "chevron.down" : "chevron.right"
        chevronView.image = foveaCenteredSymbolImage(symbol, pointSize: 8.5, weight: .semibold, boxSize: 10)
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
        let shouldHover = isExpandable && foveaIsPointerInsideVisibleRect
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
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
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
        guard isExpandable, foveaContainsEventLocation(event) else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override var acceptsFirstResponder: Bool { isExpandable }

    override func keyDown(with event: NSEvent) {
        guard isExpandable else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            onToggle?()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isExpandable else { return false }
        onToggle?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard isExpandable else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        guard isExpandable, wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onToggle?()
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
                if self.isPressed {
                    self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.11 : 0.08).cgColor
                } else if self.isHovered {
                    self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.06 : 0.045).cgColor
                } else {
                    self.layer?.backgroundColor = NSColor.clear.cgColor
                }
            }
            self.titleLabel.textColor = (self.isHovered || self.expandedState) ? .labelColor : .secondaryLabelColor
            self.chevronView.contentTintColor = (self.isHovered || self.expandedState)
                ? base.withAlphaComponent(isDark ? 0.78 : 0.68)
                : FoveaColor.subtleIcon
        }
    }
}

@MainActor
private final class ColorModeOptionRowView: NSControl {
    var onClick: (() -> Void)?

    private let isSelectedMode: Bool
    private let isSelectableMode: Bool
    private let isOtherRefreshMode: Bool
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    init(
        mode: DisplayColorMode,
        isSelected: Bool,
        isSelectable: Bool,
        metrics: ColorModeColumnMetrics,
        otherRefreshEntry: OtherRefreshColorMode? = nil
    ) {
        self.isSelectedMode = isSelected
        self.isSelectableMode = isSelectable
        self.isOtherRefreshMode = (otherRefreshEntry != nil)
        super.init(frame: .zero)
        buildUI(mode: mode, metrics: metrics, otherRefreshEntry: otherRefreshEntry)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI(
        mode: DisplayColorMode,
        metrics: ColorModeColumnMetrics,
        otherRefreshEntry: OtherRefreshColorMode?
    ) {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = FoveaGestalt.controlRadius
        layer?.cornerCurve = .continuous
        setAccessibilityRole(isOtherRefreshMode ? .staticText : .button)
        if let otherRefreshEntry {
            let summary = "\(mode.fullSummary) · \(otherRefreshEntry.allRefreshRatesSummary)"
            setAccessibilityLabel(summary)
            toolTip = summary
            alphaValue = 0.74
        } else {
            setAccessibilityLabel(mode.fullSummary)
        }

        let leadingSlot = NSView()
        leadingSlot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingSlot.widthAnchor.constraint(equalToConstant: 13),
            leadingSlot.heightAnchor.constraint(equalToConstant: 13)
        ])

        if !isOtherRefreshMode {
            let indicator = NSImageView()
            indicator.image = foveaCenteredSymbolImage(
                isSelectedMode ? "checkmark.circle.fill" : "circle",
                pointSize: 11.5,
                weight: .semibold,
                boxSize: 13,
                accessibilityDescription: isSelectedMode ? FoveaL10n.tr("panel.card.current_badge", default: "当前") : nil
            )
            indicator.imageScaling = .scaleNone
            indicator.contentTintColor = isSelectedMode ? .controlAccentColor : .secondaryLabelColor
            indicator.translatesAutoresizingMaskIntoConstraints = false
            leadingSlot.addSubview(indicator)
            NSLayoutConstraint.activate([
                indicator.centerXAnchor.constraint(equalTo: leadingSlot.centerXAnchor),
                indicator.centerYAnchor.constraint(equalTo: leadingSlot.centerYAnchor)
            ])
        }

        let primaryFont = NSFont.monospacedDigitSystemFont(
            ofSize: 11.5,
            weight: isSelectedMode ? .semibold : .regular
        )
        let primaryColor: NSColor = isSelectedMode ? .labelColor : .secondaryLabelColor

        let bitDepthLabel = NSTextField(labelWithString: mode.bitDepthLabel)
        bitDepthLabel.font = primaryFont
        bitDepthLabel.textColor = primaryColor
        bitDepthLabel.alignment = .left
        bitDepthLabel.translatesAutoresizingMaskIntoConstraints = false
        bitDepthLabel.widthAnchor.constraint(equalToConstant: metrics.bitDepthWidth).isActive = true

        let encodingLabel = NSTextField(labelWithString: mode.colorEncoding)
        encodingLabel.font = primaryFont
        encodingLabel.textColor = primaryColor
        encodingLabel.setContentHuggingPriority(.required, for: .horizontal)
        encodingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        var leftViews: [NSView] = [leadingSlot, bitDepthLabel, encodingLabel]
        if !isOtherRefreshMode && mode.isPreferred {
            let starIcon = NSImageView()
            starIcon.image = foveaCenteredSymbolImage(
                "star.fill",
                pointSize: 9,
                weight: .semibold,
                boxSize: 11,
                accessibilityDescription: FoveaL10n.tr("panel.color.recommended", default: "系统默认")
            )
            starIcon.imageScaling = .scaleNone
            starIcon.contentTintColor = NSColor.systemOrange.withAlphaComponent(0.85)
            starIcon.toolTip = FoveaL10n.tr("panel.color.recommended", default: "系统默认")
            starIcon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                starIcon.widthAnchor.constraint(equalToConstant: 11),
                starIcon.heightAnchor.constraint(equalToConstant: 11)
            ])
            leftViews.append(starIcon)
        }

        let leftStack = NSStackView(views: leftViews)
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 6
        if !isOtherRefreshMode && mode.isPreferred {
            leftStack.setCustomSpacing(4, after: encodingLabel)
        }
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        let drView: NSView
        if mode.isHDR {
            drView = FoveaBadgeView(
                text: mode.dynamicRangeLabel,
                style: .teal,
                compact: true
            )
        } else {
            let sdrLabel = NSTextField(labelWithString: mode.dynamicRangeLabel)
            sdrLabel.font = FoveaTypography.microCaption
            sdrLabel.textColor = .tertiaryLabelColor
            sdrLabel.setContentHuggingPriority(.required, for: .horizontal)
            drView = sdrLabel
        }
        drView.translatesAutoresizingMaskIntoConstraints = false

        let drSlot = NSView()
        drSlot.translatesAutoresizingMaskIntoConstraints = false
        drSlot.addSubview(drView)
        NSLayoutConstraint.activate([
            drSlot.widthAnchor.constraint(equalToConstant: metrics.dynamicRangeWidth),
            drView.trailingAnchor.constraint(equalTo: drSlot.trailingAnchor),
            drView.centerYAnchor.constraint(equalTo: drSlot.centerYAnchor),
            drSlot.heightAnchor.constraint(greaterThanOrEqualTo: drView.heightAnchor)
        ])

        var trailingViews: [NSView] = [drSlot]
        if metrics.trailingSlotWidth > 0 {
            let trailingSlot = NSView()
            trailingSlot.translatesAutoresizingMaskIntoConstraints = false
            trailingSlot.widthAnchor.constraint(equalToConstant: metrics.trailingSlotWidth).isActive = true

            let trailingContent: NSView?
            if let otherRefreshEntry {
                let hzLabel = NSTextField(labelWithString: otherRefreshEntry.compactRefreshLabel)
                hzLabel.font = NSFont.monospacedDigitSystemFont(ofSize: FoveaTypography.microCaption.pointSize, weight: .regular)
                hzLabel.textColor = .secondaryLabelColor
                hzLabel.setContentHuggingPriority(.required, for: .horizontal)
                trailingContent = hzLabel
            } else if mode.isFullRange == false {
                let rangeBadge = FoveaBadgeView(
                    text: FoveaL10n.tr("panel.color.limited", default: "有限"),
                    style: .orange,
                    compact: true
                )
                rangeBadge.toolTip = mode.rangeLabel
                trailingContent = rangeBadge
            } else if mode.isFullRange == true, let rangeLabel = mode.rangeLabel {
                let label = NSTextField(labelWithString: rangeLabel)
                label.font = FoveaTypography.microCaption
                label.textColor = .tertiaryLabelColor
                label.setContentHuggingPriority(.required, for: .horizontal)
                trailingContent = label
            } else {
                trailingContent = nil
            }

            if let trailingContent {
                trailingContent.translatesAutoresizingMaskIntoConstraints = false
                trailingSlot.addSubview(trailingContent)
                NSLayoutConstraint.activate([
                    trailingContent.trailingAnchor.constraint(equalTo: trailingSlot.trailingAnchor),
                    trailingContent.centerYAnchor.constraint(equalTo: trailingSlot.centerYAnchor),
                    trailingSlot.heightAnchor.constraint(greaterThanOrEqualTo: trailingContent.heightAnchor)
                ])
            }
            trailingViews.append(trailingSlot)
        }

        let badgesStack = NSStackView(views: trailingViews)
        badgesStack.orientation = .horizontal
        badgesStack.alignment = .centerY
        badgesStack.spacing = 6
        badgesStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(leftStack)
        addSubview(badgesStack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: isOtherRefreshMode ? 24 : FoveaGestalt.controlHeight),
            leftStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: FoveaSpace.x1),
            leftStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgesStack.leadingAnchor.constraint(greaterThanOrEqualTo: leftStack.trailingAnchor, constant: FoveaSpace.x1),
            badgesStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -FoveaSpace.x1),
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
        let shouldHover = isSelectableMode && !isSelectedMode && foveaIsPointerInsideVisibleRect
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
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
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
        guard isSelectableMode && !isSelectedMode && foveaContainsEventLocation(event) else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override var acceptsFirstResponder: Bool {
        isEnabled && isSelectableMode && !isSelectedMode
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        let radius = layer?.cornerRadius ?? 6
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, isSelectableMode, !isSelectedMode else {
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
        guard isEnabled, isSelectableMode, !isSelectedMode else { return false }
        onClick?()
        return true
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.55
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
            updateAppearance()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, isSelectableMode && !isSelectedMode else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        guard isEnabled, wasPressed, isSelectableMode && !isSelectedMode else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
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
            let isDark = self.foveaIsDarkAppearance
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

    private let label = NSTextField(labelWithString: FoveaL10n.tr("settings.displays.value_auto", default: "自动"))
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
        layer?.cornerRadius = FoveaGestalt.badgeRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        setAccessibilityRole(.button)
        setAccessibilityLabel(FoveaL10n.tr("panel.color.reset_auto_tooltip", default: "恢复系统默认色彩模式"))

        label.font = FoveaTypography.badge
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: FoveaSpace.x2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -FoveaSpace.x2),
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
        let shouldHover = foveaIsPointerInsideVisibleRect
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
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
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
        guard foveaContainsEventLocation(event) else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        let radius = layer?.cornerRadius ?? FoveaGestalt.badgeRadius
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else {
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
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.45
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
            updateAppearance()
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
