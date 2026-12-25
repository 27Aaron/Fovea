import AppKit
import QuartzCore
import FoveaCore

@MainActor
final class MenuPanelViewController: NSViewController {
    private let cardActions: DisplayCardActions
    private let settings: AppSettings

    var onIdentifyRequested: (() -> Void)?
    var onAlignRequested: (() -> Void)?
    var onRefreshRequested: (() -> Void)?
    var onSettingsRequested: (() -> Void)?
    var onQuitRequested: (() -> Void)?
    var onRestoreDisabledDisplay: ((CGDirectDisplayID) -> Void)?
    var onRestoreAllDisabledDisplays: (() -> Void)?
    var onCombinedBrightnessChanged: ((Double, Bool) -> Void)?
    var onPreferredHeightChanged: ((CGFloat) -> Void)?
    var onCoordinatePanelFrameAnimation: ((CGFloat) -> Void)?
    var onResolveClampedPanelHeight: ((CGFloat) -> CGFloat)?

    private let visualEffectView = NSVisualEffectView()
    private let glassBorderLayer = CAShapeLayer()

    private let headerView = NSView()
    private let countBadge = FoveaBadgeView(text: "", style: .neutral, isPill: true)
    private let alignButton = FoveaIconButton(
        symbolName: "align.vertical.center",
        accessibilityLabel: FoveaL10n.tr("app.status.align", default: "屏幕对齐"),
        tooltip: FoveaL10n.tr("app.status.align", default: "屏幕对齐"),
        pointSize: 12.5,
        weight: .medium,
        dimension: 26
    )
    private let presetsButton = FoveaIconButton(
        symbolName: "square.stack.3d.up",
        accessibilityLabel: FoveaL10n.tr("app.status.presets", default: "显示预设"),
        tooltip: FoveaL10n.tr("app.status.presets", default: "显示预设"),
        pointSize: 12.5,
        weight: .medium,
        dimension: 26
    )
    private let settingsButton = FoveaIconButton(
        symbolName: "gearshape",
        accessibilityLabel: FoveaL10n.tr("app.menu.settings", default: "设置"),
        tooltip: FoveaL10n.tr("app.menu.settings", default: "设置"),
        pointSize: 12.5,
        weight: .medium,
        dimension: 26
    )
    private let moreButton = FoveaIconButton(
        symbolName: "ellipsis.circle",
        accessibilityLabel: FoveaL10n.tr("panel.header.more", default: "更多"),
        tooltip: FoveaL10n.tr("panel.header.more", default: "更多"),
        pointSize: 12.5,
        weight: .medium,
        dimension: 26
    )

    private let scrollView = FoveaOverlayScrollView()
    private let documentContainer = FlippedStackContainerView()
    private let cardsStack = NSStackView()
    private let combinedBrightnessCard = FoveaCardContainerView()
    private let combinedBrightnessTitleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.brightness.all_displays", default: "全部显示器"))
    private let combinedBrightnessValueLabel = NSTextField(labelWithString: "")
    private let combinedBrightnessSlider = FoveaPillSlider()
    private let combinedBrightnessModeButton = FoveaActionPillButton(title: FoveaL10n.tr("panel.brightness.sync", default: "同步"), symbolName: "arrow.left.arrow.right", height: 20, style: .compactPill)
    private let emptyStateLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.empty.title", default: "未检测到显示器"))
    private let emptyStateRescanButton = FoveaActionPillButton(title: FoveaL10n.tr("panel.empty.rescan", default: "重新扫描"), symbolName: "arrow.clockwise")
    private let footerContainer = NSView()
    private let footerDivider = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)
    private let systemToolsRow = NSStackView()
    private var scrollBottomToFooterConstraint: NSLayoutConstraint?
    private var scrollBottomToRootConstraint: NSLayoutConstraint?
    private let darkModeToolButton = FoveaActionPillButton(title: FoveaL10n.tr("panel.tools.dark_mode", default: "深色模式"), symbolName: "moon.fill", height: FoveaGestalt.actionButtonHeight)
    private let nightShiftToolButton = FoveaActionPillButton(title: FoveaL10n.tr("panel.tools.night_shift", default: "夜览"), symbolName: "sun.horizon.fill", height: FoveaGestalt.actionButtonHeight)
    private let trueToneToolButton = FoveaActionPillButton(title: FoveaL10n.tr("panel.tools.true_tone", default: "原彩"), symbolName: "circle.lefthalf.filled", height: FoveaGestalt.actionButtonHeight)
    private let keepAwakeToolButton = FoveaActionPillButton(title: FoveaL10n.tr("panel.tools.keep_awake", default: "防休眠"), symbolName: "cup.and.saucer.fill", height: FoveaGestalt.actionButtonHeight)
    private let disabledDisplaysCard = FoveaCardContainerView()
    private let disabledDisplaysStack = NSStackView()
    private var lastDisabledDisplays: [SoftDisabledDisplaySummary] = []
    private let topFadeView = FoveaBottomOverflowFadeView(hairlineInset: 0, edge: .top)
    private let bottomFadeView = FoveaBottomOverflowFadeView(edge: .bottom)
    private let emptyStateView = NSView()
    nonisolated(unsafe) private var scrollObservers: [NSObjectProtocol] = []

    // Keyed by UUID so refreshes reuse views without interrupting slider drags.
    private var cardsByUUID: [String: DisplayCardView] = [:]
    private var orderedUUIDs: [String] = []

    private var activeExpandedUUID: String?
    private var userCollapsedAllCards = false
    private var isAnySliderDragging = false
    private var isPanelSuppressingDismiss = false
    private var isAccordionAnimating = false
    private var accordionAnimationGeneration: UInt64 = 0
    nonisolated(unsafe) private var suppressObserverToken: NSObjectProtocol?

    private let headerHeight: CGFloat = FoveaGestalt.headerHeight
    private let verticalPadding: CGFloat = FoveaGestalt.panelPadding * 2

    private var isInteractionFrozen: Bool {
        isAnySliderDragging || isPanelSuppressingDismiss || PanelDismissSuppressor.shared.isSuppressed
    }

    init(cardActions: DisplayCardActions, settings: AppSettings? = nil) {
        self.cardActions = cardActions
        self.settings = settings ?? .shared
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let token = suppressObserverToken {
            NotificationCenter.default.removeObserver(token)
        }
        for token in scrollObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    override func loadView() {
        let root = PanelAppearanceAwareRootView(frame: NSRect(x: 0, y: 0, width: MenuPanel.panelWidth, height: 320))
        root.onAppearanceChanged = { [weak self] in
            self?.updateGlassBorder()
        }
        root.onPointerExited = { [weak self] in
            self?.handlePointerExitedPanel()
        }
        view = root

        buildGlassContainer(in: root)
        buildTopBar()
        buildScrollableBody()
        buildEmptyState()
        installSuppressionObserver()
        updateGlassBorder()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateGlassBorderPath()
        updateBottomOverflowFade()
    }

    func tearDown() {
        if let token = suppressObserverToken {
            NotificationCenter.default.removeObserver(token)
            suppressObserverToken = nil
        }
        for token in scrollObservers {
            NotificationCenter.default.removeObserver(token)
        }
        scrollObservers.removeAll()
        for card in cardsByUUID.values {
            card.tearDown()
        }
        cardsByUUID.removeAll()
        orderedUUIDs.removeAll()
        activeExpandedUUID = nil
    }

    func prepareForPanelOpen() {
        isAnySliderDragging = false
        resetInteractiveStates()
        let currentDisplays = orderedUUIDs.compactMap { cardsByUUID[$0]?.display }
        syncCombinedBrightnessSlider(from: currentDisplays)
        syncSystemToolsUI()
        for card in cardsByUUID.values {
            card.syncUI(from: card.display)
        }
        view.layoutSubtreeIfNeeded()

        let currentDisplayID = activeDisplayIDUnderMouse()
        let initialUUID = userCollapsedAllCards ? nil : chooseInitialActiveUUID()
        activeExpandedUUID = initialUUID
        for uuid in orderedUUIDs {
            if let card = cardsByUUID[uuid] {
                card.setCurrentScreen(currentDisplayID != nil && card.display.displayID == currentDisplayID)
                card.applySteadyExpandedState(uuid == initialUUID)
            }
        }
        view.layoutSubtreeIfNeeded()
        scrollView.contentView.setBoundsOrigin(.zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        updateBottomOverflowFade()
    }

    func handlePanelDidDismiss() {
        isAnySliderDragging = false
        resetInteractiveStates()
        for card in cardsByUUID.values {
            card.setHovered(false, animated: false)
            card.collapseNestedColorModeSilently()
        }
    }

    func resetInteractiveStates() {
        alignButton.resetInteractionState()
        presetsButton.resetInteractionState()
        settingsButton.resetInteractionState()
        moreButton.resetInteractionState()
        combinedBrightnessSlider.resetInteractionState()
        combinedBrightnessModeButton.resetInteractionState()
        darkModeToolButton.resetInteractionState()
        nightShiftToolButton.resetInteractionState()
        trueToneToolButton.resetInteractionState()
        keepAwakeToolButton.resetInteractionState()
        for card in cardsByUUID.values {
            card.resetInteractionStates()
        }
    }

    func setActiveCardForPreview(uuid: String, hoveredUUID: String? = nil) {
        guard cardsByUUID[uuid] != nil else { return }
        activeExpandedUUID = uuid
        for id in orderedUUIDs {
            if let card = cardsByUUID[id] {
                card.applySteadyExpandedState(id == uuid)
                if let hoveredUUID, id == hoveredUUID && id != uuid {
                    card.setHovered(true, animated: false)
                }
            }
        }
        view.layoutSubtreeIfNeeded()
        updateBottomOverflowFade()
    }

    func updateDisplays(_ displays: [DisplayInfo]) {
        let visibleDisplays = displays.filter { !$0.isVirtual }
        let disabledDisplays = DisplayPowerService.shared.trackedDisabledDisplays
        if visibleDisplays.isEmpty && disabledDisplays.isEmpty {
            countBadge.set(text: FoveaL10n.tr("panel.no_displays", default: "无显示器"), style: .neutral)
        } else if disabledDisplays.isEmpty {
            countBadge.set(text: FoveaL10n.trFormat("panel.display_count_full", default: "%d 台显示器", visibleDisplays.count), style: .neutral)
        } else {
            countBadge.set(text: FoveaL10n.trFormat("panel.display_count_mixed", default: "%d 亮 · %d 关", visibleDisplays.count, disabledDisplays.count), style: .orange)
        }

        let incomingUUIDs = visibleDisplays.map(\.displayUUID)
        let incomingSet = Set(incomingUUIDs)

        for existingUUID in orderedUUIDs where !incomingSet.contains(existingUUID) {
            if activeExpandedUUID == existingUUID {
                activeExpandedUUID = nil
            }
            if let card = cardsByUUID.removeValue(forKey: existingUUID) {
                card.tearDown()
                cardsStack.removeArrangedSubview(card)
                card.removeFromSuperview()
            }
        }

        if disabledDisplaysCard.superview === cardsStack {
            cardsStack.removeArrangedSubview(disabledDisplaysCard)
            disabledDisplaysCard.removeFromSuperview()
        }

        let shouldShowCombined = settings.showCombinedBrightnessSlider && visibleDisplays.count >= 2
        if shouldShowCombined {
            if combinedBrightnessCard.superview !== cardsStack {
                cardsStack.insertArrangedSubview(combinedBrightnessCard, at: 0)
                combinedBrightnessCard.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
            } else if cardsStack.arrangedSubviews.first !== combinedBrightnessCard {
                cardsStack.removeArrangedSubview(combinedBrightnessCard)
                cardsStack.insertArrangedSubview(combinedBrightnessCard, at: 0)
            }
            syncCombinedBrightnessSlider(from: visibleDisplays)
        } else if combinedBrightnessCard.superview === cardsStack {
            cardsStack.removeArrangedSubview(combinedBrightnessCard)
            combinedBrightnessCard.removeFromSuperview()
        }

        let cardIndexOffset = shouldShowCombined ? 1 : 0
        for (index, info) in visibleDisplays.enumerated() {
            let card: DisplayCardView
            if let existing = cardsByUUID[info.displayUUID] {
                card = existing
                card.bind(to: info)
            } else {
                card = DisplayCardView(display: info, actions: cardActions, settings: settings)
                card.onLayoutHeightMayHaveChanged = { [weak self] in
                    self?.notifyPreferredHeightChanged()
                }
                card.onHoverChanged = { [weak self] hoveredCard, isHovered in
                    self?.handleCardHoverChanged(hoveredCard, isHovered: isHovered)
                }
                card.onClickActivate = { [weak self] clickedCard in
                    self?.handleCardClickActivate(clickedCard)
                }
                card.onSliderDragStateChanged = { [weak self] draggedCard, isDragging in
                    self?.handleCardSliderDragChanged(draggedCard, isDragging: isDragging)
                }
                card.onNestedAnimationRequested = { [weak self] animatedCard, delta, duration, apply, finish in
                    self?.coordinateNestedCardAnimation(
                        card: animatedCard,
                        delta: delta,
                        duration: duration,
                        apply: apply,
                        finish: finish
                    )
                }
                cardsByUUID[info.displayUUID] = card
            }

            let targetIndex = index + cardIndexOffset
            let currentIndex = cardsStack.arrangedSubviews.firstIndex(of: card)
            if currentIndex != targetIndex {
                let needsWidthConstraint = (card.superview !== cardsStack)
                if currentIndex != nil {
                    cardsStack.removeArrangedSubview(card)
                }
                let clampedIdx = min(targetIndex, cardsStack.arrangedSubviews.count)
                cardsStack.insertArrangedSubview(card, at: clampedIdx)
                if needsWidthConstraint {
                    card.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
                }
            }
        }

        rebuildDisabledDisplaysSection(disabledDisplays)
        if !disabledDisplays.isEmpty {
            cardsStack.addArrangedSubview(disabledDisplaysCard)
            disabledDisplaysCard.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
        }

        updatePinnedFooterVisibility()

        orderedUUIDs = incomingUUIDs
        let hasAnyContent = !visibleDisplays.isEmpty || !disabledDisplays.isEmpty
        emptyStateView.isHidden = hasAnyContent
        scrollView.isHidden = !hasAnyContent

        ensureValidActiveCard()
        notifyPreferredHeightChanged()
    }

    func cardView(forDisplayUUID uuid: String) -> DisplayCardView? {
        cardsByUUID[uuid]
    }

    func refreshAllCards() {
        syncLocalizedChrome()
        for card in cardsByUUID.values {
            card.syncUI(from: card.display)
        }
        let currentDisplays = orderedUUIDs.compactMap { cardsByUUID[$0]?.display }
        let disabledDisplays = DisplayPowerService.shared.trackedDisabledDisplays
        if currentDisplays.isEmpty && disabledDisplays.isEmpty {
            countBadge.set(text: FoveaL10n.tr("panel.no_displays", default: "无显示器"), style: .neutral)
        } else if disabledDisplays.isEmpty {
            countBadge.set(text: FoveaL10n.trFormat("panel.display_count_full", default: "%d 台显示器", currentDisplays.count), style: .neutral)
        } else {
            countBadge.set(text: FoveaL10n.trFormat("panel.display_count_mixed", default: "%d 亮 · %d 关", currentDisplays.count, disabledDisplays.count), style: .orange)
        }
        if !disabledDisplays.isEmpty {
            lastDisabledDisplays = []
            rebuildDisabledDisplaysSection(disabledDisplays)
        }
        let shouldShowCombined = settings.showCombinedBrightnessSlider && currentDisplays.count >= 2
        if shouldShowCombined {
            if combinedBrightnessCard.superview !== cardsStack {
                cardsStack.insertArrangedSubview(combinedBrightnessCard, at: 0)
                combinedBrightnessCard.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
            }
            syncCombinedBrightnessSlider(from: currentDisplays)
        } else if combinedBrightnessCard.superview === cardsStack {
            cardsStack.removeArrangedSubview(combinedBrightnessCard)
            combinedBrightnessCard.removeFromSuperview()
        }
        updatePinnedFooterVisibility()
        ensureValidActiveCard()
        notifyPreferredHeightChanged()
    }

    private func syncLocalizedChrome() {
        let alignTitle = FoveaL10n.tr("app.status.align", default: "屏幕对齐")
        alignButton.setAccessibilityLabel(alignTitle)
        alignButton.toolTip = alignTitle
        let presetsTitle = FoveaL10n.tr("app.status.presets", default: "显示预设")
        presetsButton.setAccessibilityLabel(presetsTitle)
        presetsButton.toolTip = presetsTitle
        let settingsTitle = FoveaL10n.tr("app.menu.settings", default: "设置")
        settingsButton.setAccessibilityLabel(settingsTitle)
        settingsButton.toolTip = settingsTitle
        let moreTitle = FoveaL10n.tr("panel.header.more", default: "更多")
        moreButton.setAccessibilityLabel(moreTitle)
        moreButton.toolTip = moreTitle
        combinedBrightnessTitleLabel.stringValue = FoveaL10n.tr("panel.brightness.all_displays", default: "全部显示器")
        combinedBrightnessSlider.setAccessibilityLabel(FoveaL10n.tr("panel.brightness.all_displays", default: "全部显示器"))
        emptyStateLabel.stringValue = FoveaL10n.tr("panel.empty.title", default: "未检测到显示器")
        emptyStateRescanButton.configure(title: FoveaL10n.tr("panel.empty.rescan", default: "重新扫描"), symbolName: "arrow.clockwise", active: false)
    }

    func syncCombinedBrightnessSlider(from displays: [DisplayInfo]) {
        let physical = displays.filter { !$0.isVirtual }
        guard physical.count >= 2 else { return }
        let controlVal = CombinedBrightnessService.shared.groupControlValue(for: physical)
        combinedBrightnessSlider.setExternalValue(controlVal)
        combinedBrightnessSlider.symbolName = controlVal <= 1 ? "sun.min" : "sun.max.fill"
        let refNits = CombinedBrightnessService.shared.referenceMaxNits(for: physical)
        let luminanceActive = (refNits != nil)
        let formatCombined: (Double) -> String = { val in
            let pct = Int(val.rounded())
            if let refNits {
                let est = Int(DisplayLuminanceService.estimatedCurrentNits(
                    brightnessPercent: val,
                    softwareDimmingFactor: 1.0,
                    effectiveMaxNits: refNits
                ).rounded())
                return "\(pct)% · \(est) nit"
            }
            return "\(pct)%"
        }
        combinedBrightnessSlider.valueFormatter = formatCombined
        combinedBrightnessValueLabel.stringValue = formatCombined(combinedBrightnessSlider.value)
        combinedBrightnessModeButton.configure(
            title: luminanceActive
                ? FoveaL10n.tr("panel.brightness.nits", default: "尼特")
                : FoveaL10n.tr("panel.brightness.sync", default: "同步"),
            symbolName: "arrow.left.arrow.right",
            active: luminanceActive,
            accent: .controlAccentColor
        )
        let baseModeTooltip = luminanceActive
            ? FoveaL10n.tr("panel.brightness.nits_tooltip", default: "按尼特匹配，点击切换比例同步")
            : FoveaL10n.tr("panel.brightness.sync_tooltip", default: "按比例同步，点击切换尼特匹配")
        let nitsLines: [String] = physical.map { display in
            if let effective = settings.effectiveMaxNits(for: display) {
                let nitsVal = Int(effective.nits.rounded())
                if effective.isManual {
                    return FoveaL10n.trFormat("panel.brightness.display_nits_manual", default: "%@：%d nit (手动)", display.name, nitsVal)
                }
                return FoveaL10n.trFormat("panel.brightness.display_nits_auto", default: "%@：%d nit", display.name, nitsVal)
            }
            return FoveaL10n.trFormat("panel.brightness.display_nits_unset", default: "%@：未上报", display.name)
        }
        combinedBrightnessModeButton.toolTip = ([baseModeTooltip] + nitsLines).joined(separator: "\n")
        combinedBrightnessSlider.toolTip = luminanceActive
            ? FoveaL10n.tr("panel.brightness.slider_nits_tooltip", default: "按尼特同步亮度")
            : FoveaL10n.tr("panel.brightness.slider_sync_tooltip", default: "按比例同步亮度")
    }

    private var pinnedFooterHeight: CGFloat {
        guard !footerContainer.isHidden else { return 0 }
        footerContainer.layoutSubtreeIfNeeded()
        return ceil(footerContainer.fittingSize.height)
    }

    private func updatePinnedFooterVisibility() {
        let visible = shouldShowSystemToolsCard()
        if visible {
            syncSystemToolsUI()
        }
        footerContainer.isHidden = !visible
        scrollBottomToRootConstraint?.isActive = !visible
        scrollBottomToFooterConstraint?.isActive = visible
    }

    func preferredPanelHeight() -> CGFloat {
        view.layoutSubtreeIfNeeded()
        let footerH = pinnedFooterHeight
        if orderedUUIDs.isEmpty && lastDisabledDisplays.isEmpty {
            return headerHeight + 132 + footerH
        }
        return headerHeight + 1 + ceil(cardsStack.fittingSize.height) + verticalPadding + footerH
    }

    private func buildGlassContainer(in root: NSView) {
        visualEffectView.material = .popover
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.maskImage = foveaContinuousRoundedMaskImage(cornerRadius: FoveaGestalt.panelRadius)
        visualEffectView.wantsLayer = true
        visualEffectView.translatesAutoresizingMaskIntoConstraints = false

        glassBorderLayer.fillColor = nil
        glassBorderLayer.lineWidth = FoveaGestalt.glassBorderWidth
        visualEffectView.layer?.addSublayer(glassBorderLayer)

        root.addSubview(visualEffectView)
        NSLayoutConstraint.activate([
            visualEffectView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            visualEffectView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            visualEffectView.topAnchor.constraint(equalTo: root.topAnchor),
            visualEffectView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            visualEffectView.widthAnchor.constraint(equalToConstant: MenuPanel.panelWidth)
        ])
    }

    private func updateGlassBorderPath() {
        let bounds = visualEffectView.bounds
        guard bounds.width > 2, bounds.height > 2 else { return }
        let insetRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        foveaWithoutImplicitLayerActions {
            glassBorderLayer.frame = bounds
            glassBorderLayer.path = CGPath(
                roundedRect: insetRect,
                cornerWidth: FoveaGestalt.panelRadius - 0.5,
                cornerHeight: FoveaGestalt.panelRadius - 0.5,
                transform: nil
            )
            glassBorderLayer.zPosition = 999
        }
    }

    private func buildTopBar() {
        headerView.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.addSubview(headerView)

        let brandIcon = NSImageView()
        brandIcon.image = foveaCenteredSymbolImage(
            "display.2",
            pointSize: 13.5,
            weight: .semibold,
            boxSize: FoveaSpace.x4,
            accessibilityDescription: "Fovea"
        )
        brandIcon.imageScaling = .scaleNone
        brandIcon.contentTintColor = .controlAccentColor
        brandIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            brandIcon.widthAnchor.constraint(equalToConstant: FoveaSpace.x4),
            brandIcon.heightAnchor.constraint(equalToConstant: FoveaSpace.x4)
        ])

        let titleLabel = NSTextField(labelWithString: "Fovea")
        titleLabel.font = FoveaTypography.panelTitle
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        alignButton.target = self
        alignButton.action = #selector(handleAlign)

        presetsButton.target = self
        presetsButton.action = #selector(handlePresetsMenu)

        settingsButton.target = self
        settingsButton.action = #selector(handleSettings)

        moreButton.target = self
        moreButton.action = #selector(handleMoreMenu)

        let leftStack = NSStackView(views: [brandIcon, titleLabel, countBadge])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 5
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        let rightStack = NSStackView(views: [presetsButton, alignButton, settingsButton, moreButton])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.distribution = .gravityAreas
        rightStack.spacing = 6
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        let topDivider = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)

        headerView.addSubview(leftStack)
        headerView.addSubview(rightStack)
        visualEffectView.addSubview(topDivider)

        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            headerView.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            headerView.heightAnchor.constraint(equalToConstant: headerHeight),

            leftStack.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: FoveaGestalt.panelPadding + 2),
            leftStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            rightStack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -FoveaGestalt.panelPadding),
            rightStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            rightStack.heightAnchor.constraint(equalToConstant: 26),

            topDivider.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor, constant: FoveaGestalt.panelPadding),
            topDivider.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor, constant: -FoveaGestalt.panelPadding),
            topDivider.topAnchor.constraint(equalTo: headerView.bottomAnchor)
        ])
    }

    private func buildScrollableBody() {
        let clipView = FlippedClipView()
        clipView.drawsBackground = false
        clipView.postsBoundsChangedNotifications = true
        clipView.postsFrameChangedNotifications = true

        scrollView.contentView = clipView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.scrollerInsets = NSEdgeInsets(top: FoveaSpace.x1, left: 0, bottom: FoveaSpace.x1, right: 2)
        scrollView.onDidTile = { [weak self] in
            self?.updateBottomOverflowFade()
        }
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        documentContainer.translatesAutoresizingMaskIntoConstraints = false
        documentContainer.postsFrameChangedNotifications = true

        cardsStack.orientation = .vertical
        cardsStack.alignment = .leading
        cardsStack.spacing = FoveaGestalt.cardGap
        cardsStack.translatesAutoresizingMaskIntoConstraints = false

        buildCombinedBrightnessCard()
        buildSystemToolsCard()

        disabledDisplaysCard.translatesAutoresizingMaskIntoConstraints = false
        disabledDisplaysStack.orientation = .vertical
        disabledDisplaysStack.alignment = .leading
        disabledDisplaysStack.spacing = FoveaGestalt.siblingGap
        disabledDisplaysStack.translatesAutoresizingMaskIntoConstraints = false
        disabledDisplaysCard.addSubview(disabledDisplaysStack)
        NSLayoutConstraint.activate([
            disabledDisplaysStack.leadingAnchor.constraint(equalTo: disabledDisplaysCard.leadingAnchor, constant: FoveaGestalt.cardPadding),
            disabledDisplaysStack.trailingAnchor.constraint(equalTo: disabledDisplaysCard.trailingAnchor, constant: -FoveaGestalt.cardPadding),
            disabledDisplaysStack.topAnchor.constraint(equalTo: disabledDisplaysCard.topAnchor, constant: FoveaGestalt.siblingGap),
            disabledDisplaysStack.bottomAnchor.constraint(equalTo: disabledDisplaysCard.bottomAnchor, constant: -FoveaGestalt.siblingGap)
        ])

        documentContainer.addSubview(cardsStack)
        scrollView.documentView = documentContainer
        visualEffectView.addSubview(scrollView)

        footerContainer.translatesAutoresizingMaskIntoConstraints = false
        footerContainer.addSubview(footerDivider)
        footerContainer.addSubview(systemToolsRow)
        visualEffectView.addSubview(footerContainer)

        topFadeView.translatesAutoresizingMaskIntoConstraints = false
        topFadeView.isHidden = true
        visualEffectView.addSubview(topFadeView)

        bottomFadeView.translatesAutoresizingMaskIntoConstraints = false
        bottomFadeView.isHidden = true
        visualEffectView.addSubview(bottomFadeView)

        let bottomToFooter = scrollView.bottomAnchor.constraint(equalTo: footerContainer.topAnchor)
        let bottomToRoot = scrollView.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor)
        scrollBottomToFooterConstraint = bottomToFooter
        scrollBottomToRootConstraint = bottomToRoot

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 1),

            footerContainer.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            footerContainer.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            footerContainer.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: FoveaGestalt.panelPadding),
            footerDivider.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor, constant: -FoveaGestalt.panelPadding),
            footerDivider.topAnchor.constraint(equalTo: footerContainer.topAnchor),

            systemToolsRow.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: FoveaGestalt.panelPadding),
            systemToolsRow.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor, constant: -FoveaGestalt.panelPadding),
            systemToolsRow.topAnchor.constraint(equalTo: footerDivider.bottomAnchor, constant: FoveaSpace.x2),
            systemToolsRow.bottomAnchor.constraint(equalTo: footerContainer.bottomAnchor, constant: -FoveaGestalt.panelPadding),

            documentContainer.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            documentContainer.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            documentContainer.topAnchor.constraint(equalTo: clipView.topAnchor),
            documentContainer.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            cardsStack.leadingAnchor.constraint(equalTo: documentContainer.leadingAnchor, constant: FoveaGestalt.panelPadding),
            cardsStack.trailingAnchor.constraint(equalTo: documentContainer.trailingAnchor, constant: -FoveaGestalt.panelPadding),
            cardsStack.topAnchor.constraint(equalTo: documentContainer.topAnchor, constant: FoveaGestalt.panelPadding),
            cardsStack.bottomAnchor.constraint(equalTo: documentContainer.bottomAnchor, constant: -FoveaGestalt.panelPadding),

            topFadeView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            topFadeView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            topFadeView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            topFadeView.heightAnchor.constraint(equalToConstant: FoveaSpace.x5),

            bottomFadeView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            bottomFadeView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            bottomFadeView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            bottomFadeView.heightAnchor.constraint(equalToConstant: FoveaSpace.x5)
        ])

        updatePinnedFooterVisibility()

        let boundsToken = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateBottomOverflowFade()
            }
        }
        let clipFrameToken = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: clipView,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateBottomOverflowFade()
            }
        }
        let docFrameToken = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: documentContainer,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateBottomOverflowFade()
            }
        }
        scrollObservers = [boundsToken, clipFrameToken, docFrameToken]
    }

    private func buildCombinedBrightnessCard() {
        combinedBrightnessCard.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = combinedBrightnessTitleLabel
        titleLabel.font = FoveaTypography.caption
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)

        combinedBrightnessValueLabel.font = FoveaTypography.sliderValue
        combinedBrightnessValueLabel.textColor = .secondaryLabelColor
        combinedBrightnessValueLabel.alignment = .right
        combinedBrightnessValueLabel.setContentHuggingPriority(.required, for: .horizontal)
        combinedBrightnessValueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        combinedBrightnessSlider.minimumValue = 0
        combinedBrightnessSlider.maximumValue = 100
        combinedBrightnessSlider.symbolName = "sun.max.fill"
        combinedBrightnessSlider.prefersSmoothClick = true
        combinedBrightnessSlider.setAccessibilityLabel(FoveaL10n.tr("panel.brightness.all_displays", default: "全部显示器"))
        combinedBrightnessSlider.valueFormatter = { val in "\(Int(val.rounded()))%" }
        combinedBrightnessSlider.onValueChanged = { [weak self] value, _ in
            guard let self else { return }
            self.combinedBrightnessSlider.symbolName = value <= 1 ? "sun.min" : "sun.max.fill"
            self.combinedBrightnessValueLabel.stringValue = self.combinedBrightnessSlider.valueFormatter?(value) ?? "\(Int(value.rounded()))%"
            self.onCombinedBrightnessChanged?(value, false)
        }
        combinedBrightnessSlider.onClickValueSelected = { [weak self] value in
            guard let self else { return }
            self.combinedBrightnessSlider.symbolName = value <= 1 ? "sun.min" : "sun.max.fill"
            self.combinedBrightnessValueLabel.stringValue = self.combinedBrightnessSlider.valueFormatter?(value) ?? "\(Int(value.rounded()))%"
            self.onCombinedBrightnessChanged?(value, true)
        }
        combinedBrightnessSlider.onDragStateChanged = { [weak self] dragging in
            guard let self else { return }
            self.isAnySliderDragging = dragging || self.cardsByUUID.values.contains(where: \.isSliderInteracting)
            self.combinedBrightnessValueLabel.textColor = dragging ? .labelColor : .secondaryLabelColor
            if dragging {
                for item in self.cardsByUUID.values {
                    item.setHovered(false, animated: false)
                }
            }
        }

        combinedBrightnessModeButton.setContentHuggingPriority(.required, for: .horizontal)
        combinedBrightnessModeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        combinedBrightnessModeButton.onClick = { [weak self] in
            guard let self else { return }
            self.settings.matchBrightnessByLuminance.toggle()
            let currentDisplays = self.orderedUUIDs.compactMap { self.cardsByUUID[$0]?.display }
            self.syncCombinedBrightnessSlider(from: currentDisplays)
        }

        let headerRow = NSStackView(views: [titleLabel, NSView(), combinedBrightnessValueLabel, combinedBrightnessModeButton])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = FoveaGestalt.siblingGap
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let cardStack = NSStackView(views: [headerRow, combinedBrightnessSlider])
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = FoveaGestalt.siblingGap
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        combinedBrightnessCard.addSubview(cardStack)
        NSLayoutConstraint.activate([
            headerRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
            combinedBrightnessSlider.widthAnchor.constraint(equalTo: cardStack.widthAnchor),

            cardStack.leadingAnchor.constraint(equalTo: combinedBrightnessCard.leadingAnchor, constant: FoveaGestalt.cardPadding),
            cardStack.trailingAnchor.constraint(equalTo: combinedBrightnessCard.trailingAnchor, constant: -FoveaGestalt.cardPadding),
            cardStack.topAnchor.constraint(equalTo: combinedBrightnessCard.topAnchor, constant: FoveaSpace.x2),
            cardStack.bottomAnchor.constraint(equalTo: combinedBrightnessCard.bottomAnchor, constant: -FoveaGestalt.cardPadding)
        ])
    }

    private func buildSystemToolsCard() {
        darkModeToolButton.onClick = { [weak self] in
            let next = !CoreBrightnessService.shared.darkModeEnabled
            CoreBrightnessService.shared.setDarkMode(next)
            self?.syncSystemToolsUI()
        }
        nightShiftToolButton.onClick = { [weak self] in
            let next = !CoreBrightnessService.shared.nightShiftEnabled
            CoreBrightnessService.shared.setNightShift(next)
            self?.syncSystemToolsUI()
        }
        trueToneToolButton.onClick = { [weak self] in
            let next = !CoreBrightnessService.shared.trueToneEnabled
            CoreBrightnessService.shared.setTrueTone(next)
            self?.syncSystemToolsUI()
        }
        keepAwakeToolButton.onClick = { [weak self] in
            self?.handleKeepAwakeToolClicked()
        }

        systemToolsRow.orientation = .horizontal
        systemToolsRow.alignment = .centerY
        systemToolsRow.distribution = .fillEqually
        systemToolsRow.spacing = FoveaGestalt.siblingGap
        systemToolsRow.detachesHiddenViews = true
        systemToolsRow.translatesAutoresizingMaskIntoConstraints = false
        for button in [darkModeToolButton, nightShiftToolButton, trueToneToolButton, keepAwakeToolButton] {
            systemToolsRow.addArrangedSubview(button)
        }
    }

    private func shouldShowSystemToolsCard() -> Bool {
        guard settings.showSystemToolsBar else { return false }
        let cb = CoreBrightnessService.shared
        let hasAny = cb.darkModeAvailable
            || cb.nightShiftAvailable
            || cb.trueToneAvailable
            || !KeepAwakeService.shared.isDisabledByPolicy
        return hasAny
    }

    func syncSystemToolsUI() {
        let cb = CoreBrightnessService.shared
        let awake = KeepAwakeService.shared

        darkModeToolButton.isHidden = !cb.darkModeAvailable
        darkModeToolButton.configure(
            title: FoveaL10n.tr("panel.tools.dark_mode", default: "深色模式"),
            symbolName: cb.darkModeEnabled ? "moon.fill" : "moon",
            active: cb.darkModeEnabled,
            accent: .controlAccentColor
        )
        darkModeToolButton.toolTip = nil

        nightShiftToolButton.isHidden = !cb.nightShiftAvailable
        nightShiftToolButton.configure(
            title: FoveaL10n.tr("panel.tools.night_shift", default: "夜览"),
            symbolName: cb.nightShiftEnabled ? "sun.horizon.fill" : "sun.horizon",
            active: cb.nightShiftEnabled,
            accent: .systemOrange
        )
        nightShiftToolButton.toolTip = nil

        trueToneToolButton.isHidden = !cb.trueToneAvailable
        trueToneToolButton.configure(
            title: FoveaL10n.tr("panel.tools.true_tone", default: "原彩"),
            symbolName: "circle.lefthalf.filled",
            active: cb.trueToneEnabled,
            accent: .systemBlue
        )
        trueToneToolButton.toolTip = nil

        keepAwakeToolButton.isHidden = awake.isDisabledByPolicy
        let awakeTitle = awake.isActive ? awake.duration.shortTag : FoveaL10n.tr("panel.tools.keep_awake", default: "防休眠")
        keepAwakeToolButton.configure(
            title: awakeTitle,
            symbolName: awake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer",
            active: awake.isActive,
            accent: .systemTeal
        )
        if awake.isActive, let until = awake.expiresAt {
            let fmt = DateFormatter()
            fmt.timeStyle = .short
            keepAwakeToolButton.toolTip = FoveaL10n.trFormat("panel.tools.awake_until", default: "防休眠至 %@", fmt.string(from: until))
        } else if awake.isActive {
            keepAwakeToolButton.toolTip = FoveaL10n.tr("panel.tools.awake_active", default: "防休眠已开启")
        } else {
            keepAwakeToolButton.toolTip = nil
        }
    }

    private func handleKeepAwakeToolClicked() {
        let awake = KeepAwakeService.shared
        let menu = NSMenu()

        if awake.isActive {
            let stopItem = NSMenuItem(title: FoveaL10n.tr("panel.tools.awake_stop", default: "停止防休眠"), action: #selector(handleStopKeepAwakeMenu), keyEquivalent: "")
            stopItem.target = self
            menu.addItem(stopItem)
            menu.addItem(.separator())
        }

        for duration in KeepAwakeDuration.allCases {
            let item = NSMenuItem(
                title: duration.label,
                action: #selector(handleStartKeepAwakeMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = duration.rawValue
            if awake.isActive && awake.duration == duration {
                item.state = .on
            }
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let displaysOnItem = NSMenuItem(
            title: FoveaL10n.tr("panel.tools.awake_displays_on", default: "保持屏幕常亮"),
            action: #selector(handleToggleKeepAwakeDisplaysOnMenu),
            keyEquivalent: ""
        )
        displaysOnItem.target = self
        displaysOnItem.state = settings.keepAwakeDisplaysOn ? .on : .off
        menu.addItem(displaysOnItem)

        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer {
            PanelDismissSuppressor.shared.endSuppressionImmediately(token)
            keepAwakeToolButton.reconcileHoverWithPointer()
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -FoveaSpace.x1), in: keepAwakeToolButton)
    }

    @objc private func handleStopKeepAwakeMenu() {
        KeepAwakeService.shared.setActive(false)
        syncSystemToolsUI()
    }

    @objc private func handleStartKeepAwakeMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let duration = KeepAwakeDuration(rawValue: raw) else {
            return
        }
        KeepAwakeService.shared.start(duration: duration)
        syncSystemToolsUI()
    }

    @objc private func handleToggleKeepAwakeDisplaysOnMenu() {
        settings.keepAwakeDisplaysOn.toggle()
        KeepAwakeService.shared.syncAssertionType()
        syncSystemToolsUI()
    }

    @objc private func handleMoreMenu() {
        let menu = NSMenu()

        let identifyItem = NSMenuItem(
            title: FoveaL10n.tr("app.status.identify", default: "识别所有屏幕"),
            action: #selector(handleIdentify),
            keyEquivalent: ""
        )
        identifyItem.target = self
        identifyItem.image = NSImage(systemSymbolName: "number.square", accessibilityDescription: nil)
        menu.addItem(identifyItem)

        let virtualItem = NSMenuItem(
            title: FoveaL10n.tr("panel.more.virtual", default: "虚拟显示器"),
            action: nil,
            keyEquivalent: ""
        )
        virtualItem.image = NSImage(systemSymbolName: "plus.rectangle.on.rectangle", accessibilityDescription: nil)
        virtualItem.submenu = buildVirtualDisplaySubmenu()
        menu.addItem(virtualItem)

        let refreshItem = NSMenuItem(
            title: FoveaL10n.tr("app.status.refresh", default: "刷新显示器"),
            action: #selector(handleRefresh),
            keyEquivalent: ""
        )
        refreshItem.target = self
        refreshItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: FoveaL10n.tr("app.menu.quit", default: "退出 Fovea"),
            action: #selector(handleQuit),
            keyEquivalent: ""
        )
        quitItem.target = self
        quitItem.image = NSImage(systemSymbolName: "rectangle.portrait.and.arrow.right", accessibilityDescription: nil)
        menu.addItem(quitItem)

        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer {
            PanelDismissSuppressor.shared.endSuppressionImmediately(token)
            moreButton.reconcileHoverWithPointer()
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -FoveaSpace.x1), in: moreButton)
    }

    private func buildVirtualDisplaySubmenu() -> NSMenu {
        let manager = StandaloneVirtualDisplayManager.shared
        let menu = NSMenu()

        if !manager.configs.isEmpty {
            menu.addItem(.sectionHeader(title: FoveaL10n.tr("panel.virtual.saved_header", default: "已保存")))

            var savedRows: [FoveaMenuRowStyle] = []
            for config in manager.configs {
                let active = manager.isActive(id: config.id)
                let item = NSMenuItem(
                    title: "\(config.name) (\(config.summaryLabel))",
                    action: #selector(handleToggleStandaloneVirtualMenu(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = config.id.uuidString
                item.state = active ? .on : .off

                let submenu = NSMenu()
                let toggleSub = NSMenuItem(
                    title: active
                        ? FoveaL10n.tr("panel.virtual.disable", default: "关闭")
                        : FoveaL10n.tr("panel.virtual.enable", default: "启用"),
                    action: #selector(handleToggleStandaloneVirtualMenu(_:)),
                    keyEquivalent: ""
                )
                toggleSub.target = self
                toggleSub.representedObject = config.id.uuidString
                submenu.addItem(toggleSub)

                let autoSub = NSMenuItem(
                    title: FoveaL10n.tr("panel.virtual.auto_create", default: "启动时自动创建"),
                    action: #selector(handleToggleStandaloneAutoCreateMenu(_:)),
                    keyEquivalent: ""
                )
                autoSub.target = self
                autoSub.representedObject = config.id.uuidString
                autoSub.state = config.autoCreate ? .on : .off
                submenu.addItem(autoSub)

                submenu.addItem(.separator())
                let deleteSub = NSMenuItem(
                    title: FoveaL10n.tr("common.delete", default: "删除"),
                    action: #selector(handleDeleteStandaloneVirtualMenu(_:)),
                    keyEquivalent: ""
                )
                deleteSub.target = self
                deleteSub.representedObject = config.id.uuidString
                submenu.addItem(deleteSub)

                item.submenu = submenu
                menu.addItem(item)
                savedRows.append(FoveaMenuRowStyle(item: item, primary: config.name, subtitle: config.summaryLabel))
            }
            foveaApplyMenuTypography(to: savedRows, monospacedDigits: true)
            menu.addItem(.separator())
        }

        menu.addItem(.sectionHeader(title: FoveaL10n.tr("panel.virtual.quick_create", default: "快速新建 (60Hz HiDPI)")))

        let commonPresets = VirtualDisplayConfig.commonPresets
        var presetRows: [FoveaMenuRowStyle] = []
        for preset in commonPresets {
            let item = NSMenuItem(
                title: preset.label,
                action: #selector(handleQuickCreateVirtualDisplay(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = NSValue(size: NSSize(width: preset.width, height: preset.height))
            menu.addItem(item)
            let dims = "\(preset.width)×\(preset.height)"
            let primary = preset.label.replacingOccurrences(of: " (\(dims))", with: "")
            presetRows.append(FoveaMenuRowStyle(item: item, primary: primary, badge: dims))
        }
        foveaApplyMenuTypography(to: presetRows, monospacedDigits: true)

        menu.addItem(.separator())
        let customItem = NSMenuItem(
            title: FoveaL10n.tr("panel.virtual.custom", default: "自定义虚拟屏"),
            action: #selector(handleCustomCreateVirtualDisplay),
            keyEquivalent: ""
        )
        customItem.target = self
        menu.addItem(customItem)

        return menu
    }

    @objc private func handleToggleStandaloneVirtualMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        let manager = StandaloneVirtualDisplayManager.shared
        let next = !manager.isActive(id: id)
        Task { @MainActor in
            _ = await manager.setActive(next, for: id)
        }
    }

    @objc private func handleToggleStandaloneAutoCreateMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let id = UUID(uuidString: raw),
              var config = StandaloneVirtualDisplayManager.shared.configs.first(where: { $0.id == id }) else {
            return
        }
        config.autoCreate.toggle()
        Task { @MainActor in
            _ = await StandaloneVirtualDisplayManager.shared.update(config)
        }
    }

    @objc private func handleDeleteStandaloneVirtualMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        Task { @MainActor in
            await StandaloneVirtualDisplayManager.shared.remove(id: id)
        }
    }

    @objc private func handleQuickCreateVirtualDisplay(_ sender: NSMenuItem) {
        guard let size = (sender.representedObject as? NSValue)?.sizeValue else { return }
        let w = Int(size.width)
        let h = Int(size.height)
        let config = VirtualDisplayConfig(
            name: FoveaL10n.trFormat("panel.virtual.default_name_res", default: "虚拟屏 %d×%d", w, h),
            width: w,
            height: h,
            refreshRate: 60,
            hiDPI: true,
            autoCreate: false
        )
        Task { @MainActor in
            _ = await StandaloneVirtualDisplayManager.shared.add(config, activate: true)
        }
    }

    @objc private func handleCustomCreateVirtualDisplay() {
        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer { PanelDismissSuppressor.shared.endSuppression(token, lingerNanoseconds: 350_000_000) }

        let alert = NSAlert()
        alert.messageText = FoveaL10n.tr("panel.virtual.create_title", default: "新建虚拟屏")
        alert.informativeText = FoveaL10n.tr("panel.virtual.create_body", default: "输入名称、逻辑分辨率与刷新率 (默认 2× HiDPI)")
        alert.alertStyle = .informational
        alert.addButton(withTitle: FoveaL10n.tr("panel.virtual.create_action", default: "创建"))
        alert.addButton(withTitle: FoveaL10n.tr("common.cancel", default: "取消"))

        let nameField = NSTextField(string: FoveaL10n.tr("panel.virtual.default_name", default: "Fovea 虚拟屏"))
        nameField.placeholderString = FoveaL10n.tr("common.name", default: "名称")
        let widthField = NSTextField(string: "2560")
        widthField.placeholderString = FoveaL10n.tr("common.width", default: "宽度")
        let heightField = NSTextField(string: "1440")
        heightField.placeholderString = FoveaL10n.tr("common.height", default: "高度")
        let hzField = NSTextField(string: "60")
        hzField.placeholderString = "Hz"

        nameField.frame = NSRect(x: 0, y: 36, width: 240, height: 24)
        widthField.frame = NSRect(x: 0, y: 4, width: 76, height: 24)
        let xLabel = NSTextField(labelWithString: "×")
        xLabel.frame = NSRect(x: 80, y: 6, width: 14, height: 20)
        heightField.frame = NSRect(x: 96, y: 4, width: 76, height: 24)
        hzField.frame = NSRect(x: 180, y: 4, width: 60, height: 24)

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 64))
        accessory.addSubview(nameField)
        accessory.addSubview(widthField)
        accessory.addSubview(xLabel)
        accessory.addSubview(heightField)
        accessory.addSubview(hzField)
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = nameField

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let w = Int(widthField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 2560
        let h = Int(heightField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 1440
        let hz = Double(hzField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 60
        let config = VirtualDisplayConfig(
            name: nameField.stringValue,
            width: w,
            height: h,
            refreshRate: hz,
            hiDPI: true,
            autoCreate: false
        )
        Task { @MainActor in
            _ = await StandaloneVirtualDisplayManager.shared.add(config, activate: true)
        }
    }

    @objc private func handlePresetsMenu() {
        let service = PresetService.shared
        let menu = NSMenu()

        if !service.presets.isEmpty {
            menu.addItem(.sectionHeader(title: FoveaL10n.tr("app.status.presets", default: "显示预设")))

            var presetMenuRows: [FoveaMenuRowStyle] = []
            for preset in service.presets {
                let item = NSMenuItem(
                    title: FoveaL10n.trFormat("panel.presets.item_title", default: "%@ (%d 屏)", preset.name, preset.entries.count),
                    action: #selector(handleApplyPresetMenu(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = preset.id.uuidString
                if service.activePresetID == preset.id {
                    item.state = .on
                }

                let submenu = NSMenu()
                let applySub = NSMenuItem(
                    title: FoveaL10n.tr("common.apply", default: "应用"),
                    action: #selector(handleApplyPresetMenu(_:)),
                    keyEquivalent: ""
                )
                applySub.target = self
                applySub.representedObject = preset.id.uuidString
                submenu.addItem(applySub)

                let updateSub = NSMenuItem(
                    title: FoveaL10n.tr("panel.presets.update", default: "更新为当前状态"),
                    action: #selector(handleUpdatePresetMenu(_:)),
                    keyEquivalent: ""
                )
                updateSub.target = self
                updateSub.representedObject = preset.id.uuidString
                submenu.addItem(updateSub)

                submenu.addItem(.separator())
                let deleteSub = NSMenuItem(
                    title: FoveaL10n.tr("common.delete", default: "删除"),
                    action: #selector(handleDeletePresetMenu(_:)),
                    keyEquivalent: ""
                )
                deleteSub.target = self
                deleteSub.representedObject = preset.id.uuidString
                submenu.addItem(deleteSub)

                item.submenu = submenu
                menu.addItem(item)
                presetMenuRows.append(FoveaMenuRowStyle(
                    item: item,
                    primary: preset.name,
                    badge: FoveaL10n.trFormat("panel.display_count_full", default: "%d 台显示器", preset.entries.count)
                ))
            }
            foveaApplyMenuTypography(to: presetMenuRows, monospacedDigits: true)
            menu.addItem(.separator())
        }

        let saveItem = NSMenuItem(
            title: FoveaL10n.tr("panel.presets.save_current", default: "保存当前预设"),
            action: #selector(handleSaveNewPresetMenu),
            keyEquivalent: ""
        )
        saveItem.target = self
        menu.addItem(saveItem)

        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer {
            PanelDismissSuppressor.shared.endSuppressionImmediately(token)
            presetsButton.reconcileHoverWithPointer()
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -FoveaSpace.x1), in: presetsButton)
    }

    @objc private func handleApplyPresetMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let id = UUID(uuidString: raw),
              let preset = PresetService.shared.presets.first(where: { $0.id == id }) else {
            return
        }
        Task { @MainActor in
            _ = await PresetService.shared.applyPreset(preset, to: DisplayManager.shared.displays)
        }
    }

    @objc private func handleUpdatePresetMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        _ = PresetService.shared.updatePresetToCurrent(id: id, from: DisplayManager.shared.displays)
    }

    @objc private func handleDeletePresetMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        PresetService.shared.deletePreset(id: id)
    }

    @objc private func handleSaveNewPresetMenu() {
        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer { PanelDismissSuppressor.shared.endSuppression(token, lingerNanoseconds: 350_000_000) }

        let alert = NSAlert()
        alert.messageText = FoveaL10n.tr("panel.presets.save_title", default: "保存显示预设")
        alert.informativeText = FoveaL10n.tr("panel.presets.save_body", default: "记录当前分辨率、亮度、排布、HDR、色彩与夜览状态")
        alert.alertStyle = .informational
        alert.addButton(withTitle: FoveaL10n.tr("common.save", default: "保存"))
        alert.addButton(withTitle: FoveaL10n.tr("common.cancel", default: "取消"))

        let nameField = NSTextField(string: FoveaL10n.tr("panel.presets.default_name", default: "工作模式"))
        nameField.placeholderString = FoveaL10n.tr("panel.presets.name_placeholder", default: "预设名称")
        nameField.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = nameField
        alert.window.initialFirstResponder = nameField

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        _ = PresetService.shared.saveNewPreset(
            name: nameField.stringValue,
            from: DisplayManager.shared.displays
        )
    }

    private func buildEmptyState() {
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true

        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 26, weight: .light)
        let img = NSImage(systemSymbolName: "display.trianglebadge.exclamationmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        img?.isTemplate = true
        icon.image = img
        icon.contentTintColor = .tertiaryLabelColor

        let label = emptyStateLabel
        label.font = FoveaTypography.settingTitle
        label.textColor = .secondaryLabelColor

        let rescan = emptyStateRescanButton
        rescan.onClick = { [weak self] in
            self?.onRefreshRequested?()
        }

        let stack = NSStackView(views: [icon, label, rescan])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = FoveaGestalt.groupGap
        stack.translatesAutoresizingMaskIntoConstraints = false

        emptyStateView.addSubview(stack)
        visualEffectView.addSubview(emptyStateView)

        NSLayoutConstraint.activate([
            emptyStateView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            emptyStateView.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 1),
            emptyStateView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),

            stack.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor)
        ])
    }

    private func installSuppressionObserver() {
        suppressObserverToken = NotificationCenter.default.addObserver(
            forName: .foveaPanelSuppressDismissChanged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let suppress = DisplayNotifications.suppressDismissValue(from: notification) else { return }
            MainActor.assumeIsolated {
                self?.handlePanelSuppressionChanged(isSuppressed: suppress)
            }
        }
    }

    private func chooseInitialActiveUUID() -> String? {
        let orderedCards = orderedUUIDs.compactMap { cardsByUUID[$0] }
        let collapsibleCards = orderedCards.filter(\.hasCollapsibleDetails)
        guard !collapsibleCards.isEmpty else {
            return orderedUUIDs.first
        }

        if let mouseDisplayID = activeDisplayIDUnderMouse(),
           let underMouse = collapsibleCards.first(where: { $0.display.displayID == mouseDisplayID }) {
            return underMouse.display.displayUUID
        }
        return collapsibleCards.first?.display.displayUUID
    }

    private func activeDisplayIDUnderMouse() -> CGDirectDisplayID? {
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }),
           let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return CGDirectDisplayID(num.uint32Value)
        }
        let cgID = CGHelpers.displayUnderMouse()
        return cgID != 0 ? cgID : nil
    }

    private func ensureValidActiveCard() {
        guard !orderedUUIDs.isEmpty else {
            activeExpandedUUID = nil
            userCollapsedAllCards = false
            return
        }
        let currentDisplayID = activeDisplayIDUnderMouse()
        for uuid in orderedUUIDs {
            if let card = cardsByUUID[uuid] {
                card.setCurrentScreen(currentDisplayID != nil && card.display.displayID == currentDisplayID)
            }
        }
        if userCollapsedAllCards {
            activeExpandedUUID = nil
            for uuid in orderedUUIDs {
                if let card = cardsByUUID[uuid], card.isExpanded {
                    card.applySteadyExpandedState(false)
                }
            }
            return
        }
        if let current = activeExpandedUUID,
           let card = cardsByUUID[current],
           card.hasCollapsibleDetails {
            if !card.isExpanded {
                card.applySteadyExpandedState(true)
            }
            return
        }
        let chosen = chooseInitialActiveUUID()
        activeExpandedUUID = chosen
        for uuid in orderedUUIDs {
            if let card = cardsByUUID[uuid] {
                card.applySteadyExpandedState(uuid == chosen)
            }
        }
    }

    private func handleCardHoverChanged(_ card: DisplayCardView, isHovered: Bool) {
        let uuid = card.display.displayUUID
        if uuid == activeExpandedUUID {
            card.setHovered(false, animated: true)
            return
        }
        card.setHovered(isHovered && !isInteractionFrozen, animated: true)
    }

    private func handleCardClickActivate(_ card: DisplayCardView) {
        guard card.hasCollapsibleDetails else { return }

        let uuid = card.display.displayUUID
        if uuid != activeExpandedUUID {
            userCollapsedAllCards = false
            switchActiveCard(to: uuid, animated: true)
            return
        }

        let nextExpanded = !card.isExpanded
        userCollapsedAllCards = !nextExpanded
        activeExpandedUUID = nextExpanded ? uuid : nil
        animateCardPlans([(card, nextExpanded, card.isExpanded)], animated: true)
    }

    private func handleCardSliderDragChanged(_ card: DisplayCardView, isDragging: Bool) {
        isAnySliderDragging = isDragging || cardsByUUID.values.contains { $0.isSliderInteracting }
        if isAnySliderDragging {
            for item in cardsByUUID.values {
                item.setHovered(false, animated: false)
            }
        } else if !isInteractionFrozen {
            refreshHoverHighlightsFromMouse()
        }
    }

    private func handlePanelSuppressionChanged(isSuppressed: Bool) {
        isPanelSuppressingDismiss = isSuppressed
        if !isSuppressed && !isInteractionFrozen {
            refreshHoverHighlightsFromMouse()
        }
    }

    private func refreshHoverHighlightsFromMouse() {
        let mouseLocation = NSEvent.mouseLocation
        for (uuid, card) in cardsByUUID {
            let shouldHighlight = (uuid != activeExpandedUUID) && card.containsScreenPoint(mouseLocation)
            card.setHovered(shouldHighlight, animated: true)
        }
    }

    private func switchActiveCard(to newUUID: String, animated: Bool) {
        guard let newCard = cardsByUUID[newUUID], newCard.hasCollapsibleDetails else { return }
        let previousUUID = activeExpandedUUID
        activeExpandedUUID = newUUID

        var transitions: [(card: DisplayCardView, expanded: Bool, collapseNested: Bool)] = []
        if let previousUUID,
           previousUUID != newUUID,
           let oldCard = cardsByUUID[previousUUID],
           oldCard.isExpanded {
            transitions.append((oldCard, false, true))
        }
        if !newCard.isExpanded {
            transitions.append((newCard, true, false))
        }

        guard !transitions.isEmpty else { return }
        animateCardPlans(transitions, animated: animated)
    }

    private func animateCardPlans(
        _ desiredStates: [(card: DisplayCardView, expanded: Bool, collapseNested: Bool)],
        animated: Bool
    ) {
        view.layoutSubtreeIfNeeded()
        let baseStackHeight = ceil(cardsStack.fittingSize.height)
        var totalDelta: CGFloat = 0
        var plans: [DisplayCardView.DrawerTransitionPlan] = []
        plans.reserveCapacity(desiredStates.count)

        for item in desiredStates {
            let plan = item.card.prepareDrawerTransition(
                expanded: item.expanded,
                collapseNestedColorMode: item.collapseNested
            )
            totalDelta += plan.delta
            plans.append(plan)
        }

        let targetPanelHeight = headerHeight + 1 + max(0, baseStackHeight + totalDelta) + verticalPadding + pinnedFooterHeight
        let newlyExpandedCard = desiredStates.first(where: { $0.expanded })?.card
        let focusDelta: CGFloat
        let deltaAboveFocus: CGFloat
        if let newlyExpandedCard {
            let focusMinY = newlyExpandedCard.convert(newlyExpandedCard.bounds, to: documentContainer).minY
            var above: CGFloat = 0
            var own: CGFloat = 0
            for (idx, item) in desiredStates.enumerated() {
                if item.card === newlyExpandedCard {
                    own = plans[idx].delta
                } else if item.card.convert(item.card.bounds, to: documentContainer).minY < focusMinY {
                    above += plans[idx].delta
                }
            }
            focusDelta = own
            deltaAboveFocus = above
        } else {
            focusDelta = 0
            deltaAboveFocus = 0
        }
        let predictedScrollY = predictedScrollOffsetY(
            focusCard: newlyExpandedCard,
            focusCardDelta: focusDelta,
            deltaAboveFocus: deltaAboveFocus,
            totalDelta: totalDelta,
            baseStackHeight: baseStackHeight,
            targetPanelHeight: targetPanelHeight
        )
        let finalDocHeight = max(0, baseStackHeight + totalDelta) + verticalPadding

        guard animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            for plan in plans {
                plan.applyInContext(false)
                plan.complete()
            }
            notifyPreferredHeightChanged()
            if let predictedScrollY {
                scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: predictedScrollY))
            }
            scrollView.reflectScrolledClipView(scrollView.contentView)
            updateBottomOverflowFade()
            return
        }

        accordionAnimationGeneration &+= 1
        let gen = accordionAnimationGeneration
        isAccordionAnimating = true
        resetInteractiveStates()
        let flippedClip = scrollView.contentView as? FlippedClipView
        if predictedScrollY != nil && totalDelta > 0.5 {
            flippedClip?.animatedMinDocumentHeight = finalDocHeight
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = FoveaMotion.cardExpandDuration
            ctx.timingFunction = FoveaMotion.silkyDeceleration
            ctx.allowsImplicitAnimation = false

            for plan in plans {
                plan.applyInContext(true)
            }
            self.onCoordinatePanelFrameAnimation?(targetPanelHeight)
            if let predictedScrollY {
                self.scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: predictedScrollY))
            }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.accordionAnimationGeneration == gen else { return }
                flippedClip?.animatedMinDocumentHeight = nil
                for plan in plans {
                    plan.complete()
                }
                self.isAccordionAnimating = false
                self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
                self.reconcileAllHoverStates()
                self.updateBottomOverflowFade()
            }
        })
    }

    private func handlePointerExitedPanel() {
        resetInteractiveStates()
        for card in cardsByUUID.values {
            card.setHovered(false, animated: true)
        }
    }

    private func reconcileAllHoverStates() {
        presetsButton.reconcileHoverWithPointer()
        alignButton.reconcileHoverWithPointer()
        settingsButton.reconcileHoverWithPointer()
        moreButton.reconcileHoverWithPointer()
        combinedBrightnessModeButton.reconcileHoverWithPointer()
        darkModeToolButton.reconcileHoverWithPointer()
        nightShiftToolButton.reconcileHoverWithPointer()
        trueToneToolButton.reconcileHoverWithPointer()
        keepAwakeToolButton.reconcileHoverWithPointer()
        for card in cardsByUUID.values {
            card.reconcileHoverStates()
        }
    }

    private func coordinateNestedCardAnimation(
        card: DisplayCardView,
        delta: CGFloat,
        duration: CFTimeInterval,
        apply: @escaping () -> Void,
        finish: @escaping () -> Void
    ) {
        view.layoutSubtreeIfNeeded()
        let baseStackHeight = ceil(cardsStack.fittingSize.height)
        let targetPanelHeight = headerHeight + 1 + max(0, baseStackHeight + delta) + verticalPadding + pinnedFooterHeight
        let predictedScrollY = predictedScrollOffsetY(
            focusCard: delta > 0.5 ? card : nil,
            focusCardDelta: delta,
            deltaAboveFocus: 0,
            totalDelta: delta,
            baseStackHeight: baseStackHeight,
            targetPanelHeight: targetPanelHeight,
            preferRevealBottom: true
        )
        let finalDocHeight = max(0, baseStackHeight + delta) + verticalPadding

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            accordionAnimationGeneration &+= 1
            apply()
            finish()
            onPreferredHeightChanged?(targetPanelHeight)
            if let predictedScrollY {
                scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: predictedScrollY))
            }
            scrollView.reflectScrolledClipView(scrollView.contentView)
            updateBottomOverflowFade()
            return
        }

        accordionAnimationGeneration &+= 1
        let gen = accordionAnimationGeneration
        isAccordionAnimating = true
        resetInteractiveStates()
        let flippedClip = scrollView.contentView as? FlippedClipView
        if predictedScrollY != nil && delta > 0.5 {
            flippedClip?.animatedMinDocumentHeight = finalDocHeight
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = FoveaMotion.silkyDeceleration
            ctx.allowsImplicitAnimation = false

            apply()
            self.onCoordinatePanelFrameAnimation?(targetPanelHeight)
            if let predictedScrollY {
                self.scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: predictedScrollY))
            }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.accordionAnimationGeneration == gen else { return }
                finish()
                self.view.layoutSubtreeIfNeeded()
                flippedClip?.animatedMinDocumentHeight = nil
                if let predictedScrollY {
                    let clipView = self.scrollView.contentView
                    let maxOffsetY = max(0, self.documentContainer.bounds.height - clipView.bounds.height)
                    clipView.setBoundsOrigin(NSPoint(x: 0, y: min(maxOffsetY, max(0, predictedScrollY))))
                }
                self.isAccordionAnimating = false
                self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
                self.reconcileAllHoverStates()
                self.updateBottomOverflowFade()
            }
        })
    }

    private func predictedScrollOffsetY(
        focusCard: DisplayCardView?,
        focusCardDelta: CGFloat,
        deltaAboveFocus: CGFloat,
        totalDelta: CGFloat,
        baseStackHeight: CGFloat,
        targetPanelHeight: CGFloat,
        preferRevealBottom: Bool = false
    ) -> CGFloat? {
        let clipView = scrollView.contentView
        let currentY = clipView.bounds.origin.y
        let clampedPanelHeight = onResolveClampedPanelHeight?(targetPanelHeight) ?? targetPanelHeight
        let finalVisibleHeight = max(0, clampedPanelHeight - headerHeight - 1 - pinnedFooterHeight)
        let finalDocHeight = max(0, baseStackHeight + totalDelta) + verticalPadding
        let finalMaxOffsetY = max(0, finalDocHeight - finalVisibleHeight)

        var targetY = min(finalMaxOffsetY, max(0, currentY))

        if let focusCard, focusCardDelta > 0.5, finalMaxOffsetY > 1 {
            let cardRect = focusCard.convert(focusCard.bounds, to: documentContainer)
            let pad = FoveaGestalt.panelPadding
            let finalCardMinY = cardRect.minY + deltaAboveFocus
            let finalCardMaxY = cardRect.maxY + deltaAboveFocus + focusCardDelta

            if finalCardMaxY + pad > targetY + finalVisibleHeight {
                let bottomAlignedY = (finalCardMaxY + pad) - finalVisibleHeight
                let topAlignedY = finalCardMinY - pad
                if preferRevealBottom || (finalCardMaxY - finalCardMinY) + pad * 2 <= finalVisibleHeight {
                    targetY = bottomAlignedY
                } else {
                    targetY = min(topAlignedY, bottomAlignedY)
                }
            } else if finalCardMinY - pad < targetY {
                targetY = finalCardMinY - pad
            }
            targetY = min(finalMaxOffsetY, max(0, targetY))
        }

        let rounded = round(targetY)
        return abs(rounded - currentY) > 0.5 ? rounded : nil
    }

    private func updateGlassBorder() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.view.foveaIsDarkAppearance
            let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            foveaWithoutImplicitLayerActions {
                self.glassBorderLayer.strokeColor = FoveaColor.glassBorder(isDark: isDark)
                self.visualEffectView.layer?.backgroundColor = reduceTransparency
                    ? NSColor.windowBackgroundColor.cgColor
                    : nil
            }
        }
    }

    private func notifyPreferredHeightChanged() {
        let height = preferredPanelHeight()
        onPreferredHeightChanged?(height)
        view.layoutSubtreeIfNeeded()
        let clipView = scrollView.contentView
        let clampedOrigin = clipView.constrainBoundsRect(clipView.bounds).origin
        if abs(clampedOrigin.y - clipView.bounds.origin.y) > 0.5 {
            clipView.scroll(to: clampedOrigin)
            scrollView.reflectScrolledClipView(clipView)
        }
        updateBottomOverflowFade()
    }

    private func updateBottomOverflowFade() {
        guard !scrollView.isHidden else {
            topFadeView.isHidden = true
            topFadeView.alphaValue = 0
            bottomFadeView.isHidden = true
            bottomFadeView.alphaValue = 0
            return
        }
        let visibleHeight = scrollView.contentView.bounds.height
        guard visibleHeight > 0 else {
            topFadeView.isHidden = true
            topFadeView.alphaValue = 0
            bottomFadeView.isHidden = true
            bottomFadeView.alphaValue = 0
            return
        }
        let scrollY = scrollView.contentView.bounds.origin.y
        let docHeight = documentContainer.bounds.height
        let visibleBottom = scrollY + visibleHeight
        let hasOverflowAbove = !isAccordionAnimating && scrollY > 4
        let hasOverflowBelow = !isAccordionAnimating && (docHeight - visibleBottom) > 6
        applyOverflowFadeVisibility(topFadeView, visible: hasOverflowAbove)
        applyOverflowFadeVisibility(bottomFadeView, visible: hasOverflowBelow)
    }

    private func applyOverflowFadeVisibility(_ fadeView: NSView, visible: Bool) {
        if visible {
            if fadeView.isHidden {
                fadeView.alphaValue = 0
                fadeView.isHidden = false
            }
            if fadeView.alphaValue < 0.99 {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.14
                    fadeView.animator().alphaValue = 1.0
                }
            }
        } else if !fadeView.isHidden {
            if fadeView.alphaValue > 0.01 {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.10
                    fadeView.animator().alphaValue = 0.0
                }, completionHandler: { [weak fadeView] in
                    MainActor.assumeIsolated {
                        guard let fadeView, fadeView.alphaValue < 0.05 else { return }
                        fadeView.isHidden = true
                    }
                })
            } else {
                fadeView.isHidden = true
            }
        }
    }

    private func rebuildDisabledDisplaysSection(_ items: [SoftDisabledDisplaySummary]) {
        guard items != lastDisabledDisplays || disabledDisplaysStack.arrangedSubviews.isEmpty != items.isEmpty else {
            return
        }
        lastDisabledDisplays = items
        for sub in disabledDisplaysStack.arrangedSubviews {
            disabledDisplaysStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        guard !items.isEmpty else { return }

        let titleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.disabled.section_title", default: "已关闭屏幕"))
        titleLabel.font = FoveaTypography.caption
        titleLabel.textColor = .secondaryLabelColor

        let headerRow = NSStackView(views: [titleLabel, NSView()])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        if items.count > 1 {
            let restoreAll = FoveaActionPillButton(title: FoveaL10n.tr("panel.disabled.enable_all", default: "全部开启"), symbolName: "power")
            restoreAll.onClick = { [weak self] in
                self?.onRestoreAllDisabledDisplays?()
            }
            headerRow.addArrangedSubview(restoreAll)
        }
        disabledDisplaysStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: disabledDisplaysStack.widthAnchor).isActive = true

        for item in items {
            let icon = NSImageView()
            icon.image = foveaCenteredSymbolImage(
                item.isBuiltin ? "laptopcomputer" : "display",
                pointSize: 13,
                weight: .medium,
                boxSize: FoveaSpace.x4,
                accessibilityDescription: item.name
            )
            icon.imageScaling = .scaleNone
            icon.contentTintColor = .tertiaryLabelColor
            icon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: FoveaSpace.x4),
                icon.heightAnchor.constraint(equalToConstant: FoveaSpace.x4)
            ])

            let nameLabel = NSTextField(labelWithString: item.name)
            nameLabel.font = FoveaTypography.settingTitle
            nameLabel.textColor = .secondaryLabelColor
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let badge = FoveaBadgeView(text: FoveaL10n.tr("hud.toast.state_off", default: "已关闭"), style: .orange, compact: true)
            let enableBtn = FoveaActionPillButton(title: FoveaL10n.tr("panel.disabled.enable", default: "开启"), symbolName: "power")
            enableBtn.onClick = { [weak self] in
                self?.onRestoreDisabledDisplay?(item.displayID)
            }

            let row = NSStackView(views: [icon, nameLabel, badge, NSView(), enableBtn])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = FoveaGestalt.siblingGap
            disabledDisplaysStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: disabledDisplaysStack.widthAnchor).isActive = true
        }
    }

    @objc private func handleIdentify() {
        onIdentifyRequested?()
    }

    @objc private func handleAlign() {
        onAlignRequested?()
    }

    @objc private func handleRefresh() {
        onRefreshRequested?()
    }

    @objc private func handleSettings() {
        onSettingsRequested?()
    }

    @objc private func handleQuit() {
        onQuitRequested?()
    }
}

@MainActor
private final class PanelAppearanceAwareRootView: NSView {
    var onAppearanceChanged: (() -> Void)?
    var onPointerExited: (() -> Void)?
    private var trackingAreaRef: NSTrackingArea?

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

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerExited?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}
