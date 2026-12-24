import AppKit
import QuartzCore
import TemotoCore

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
    var onPreferredHeightChanged: ((CGFloat) -> Void)?
    var onCoordinatePanelFrameAnimation: ((CGFloat) -> Void)?

    private let visualEffectView = NSVisualEffectView()

    private let headerView = NSView()
    private let countBadge = TemotoBadgeView(text: "0 台", style: .neutral, isPill: true)
    private let identifyButton = TemotoIconButton(
        symbolName: "number.square",
        accessibilityLabel: "识别所有屏幕",
        tooltip: "在每块屏幕中央短暂显示编号与参数",
        pointSize: 12,
        weight: .medium,
        dimension: 24
    )
    private let alignButton = TemotoIconButton(
        symbolName: "align.vertical.center",
        accessibilityLabel: "屏幕对齐校准",
        tooltip: "屏幕对齐校准",
        pointSize: 12,
        weight: .medium,
        dimension: 24
    )
    private let refreshButton = TemotoIconButton(
        symbolName: "arrow.clockwise",
        accessibilityLabel: "刷新显示器",
        tooltip: "重新扫描显示器与状态",
        pointSize: 12,
        weight: .medium,
        dimension: 24
    )
    private let settingsButton = TemotoIconButton(
        symbolName: "gearshape",
        accessibilityLabel: "偏好设置",
        tooltip: "偏好设置…",
        pointSize: 12,
        weight: .medium,
        dimension: 24
    )
    private let quitButton = TemotoIconButton(
        symbolName: "rectangle.portrait.and.arrow.right",
        accessibilityLabel: "退出 Temoto",
        tooltip: "退出 Temoto",
        pointSize: 11.5,
        weight: .medium,
        dimension: 24
    )

    private let scrollView = TemotoOverlayScrollView()
    private let documentContainer = FlippedStackContainerView()
    private let cardsStack = NSStackView()
    private let disabledDisplaysCard = TemotoCardContainerView()
    private let disabledDisplaysStack = NSStackView()
    private var lastDisabledDisplays: [SoftDisabledDisplaySummary] = []
    private let bottomFadeView = TemotoBottomOverflowFadeView()
    private let emptyStateView = NSView()
    private var scrollObservers: [NSObjectProtocol] = []

    // Keyed by display UUID to reuse card views across refreshes without interrupting slider drags.
    private var cardsByUUID: [String: DisplayCardView] = [:]
    private var orderedUUIDs: [String] = []

    private var activeExpandedUUID: String?
    nonisolated(unsafe) private var hoverDwellTimer: Timer?
    private var pendingHoverCardUUID: String?
    private var lastSwitchTimestamp: CFTimeInterval = 0
    private var isAnySliderDragging = false
    private var isPanelSuppressingDismiss = false
    private var isAccordionAnimating = false
    private var suppressObserverToken: NSObjectProtocol?

    private let headerHeight: CGFloat = TemotoGestalt.headerHeight
    private let verticalPadding: CGFloat = TemotoGestalt.panelPadding * 2

    private var isInteractionFrozen: Bool {
        isAnySliderDragging || isPanelSuppressingDismiss || PanelDismissSuppressor.shared.isSuppressed
    }

    private var isActiveCardColorModeExpanded: Bool {
        guard let activeUUID = activeExpandedUUID, let card = cardsByUUID[activeUUID] else {
            return false
        }
        return card.isColorModeExpanded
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
        hoverDwellTimer?.invalidate()
    }

    override func loadView() {
        let root = PanelAppearanceAwareRootView(frame: NSRect(x: 0, y: 0, width: MenuPanel.panelWidth, height: 320))
        root.onAppearanceChanged = { [weak self] in
            self?.updateGlassBorder()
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
        updateBottomOverflowFade()
    }

    func tearDown() {
        cancelHoverDwellTimer()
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
        cancelHoverDwellTimer()
        isAnySliderDragging = false
        lastSwitchTimestamp = 0
        resetInteractiveStates()
        view.layoutSubtreeIfNeeded()

        let initialUUID = chooseInitialActiveUUID()
        activeExpandedUUID = initialUUID
        for uuid in orderedUUIDs {
            if let card = cardsByUUID[uuid] {
                card.applySteadyExpandedState(uuid == initialUUID)
            }
        }
        view.layoutSubtreeIfNeeded()
        scrollView.contentView.setBoundsOrigin(.zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        updateBottomOverflowFade()
    }

    func handlePanelDidDismiss() {
        cancelHoverDwellTimer()
        isAnySliderDragging = false
        resetInteractiveStates()
        for card in cardsByUUID.values {
            card.setHovered(false, animated: false)
            card.collapseNestedColorModeSilently()
        }
    }

    func resetInteractiveStates() {
        identifyButton.resetInteractionState()
        alignButton.resetInteractionState()
        refreshButton.resetInteractionState()
        settingsButton.resetInteractionState()
        quitButton.resetInteractionState()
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
            countBadge.set(text: "无显示器", style: .neutral)
        } else if disabledDisplays.isEmpty {
            countBadge.set(text: "\(visibleDisplays.count) 台显示器", style: .neutral)
        } else {
            countBadge.set(text: "\(visibleDisplays.count) 亮 · \(disabledDisplays.count) 关", style: .orange)
        }

        let incomingUUIDs = visibleDisplays.map(\.displayUUID)
        let incomingSet = Set(incomingUUIDs)

        for existingUUID in orderedUUIDs where !incomingSet.contains(existingUUID) {
            if pendingHoverCardUUID == existingUUID {
                cancelHoverDwellTimer()
            }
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

            let currentIndex = cardsStack.arrangedSubviews.firstIndex(of: card)
            if currentIndex != index {
                let needsWidthConstraint = (card.superview !== cardsStack)
                if currentIndex != nil {
                    cardsStack.removeArrangedSubview(card)
                }
                let clampedIdx = min(index, cardsStack.arrangedSubviews.count)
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
        for card in cardsByUUID.values {
            card.syncUI(from: card.display)
        }
        ensureValidActiveCard()
        notifyPreferredHeightChanged()
    }

    func presetSteadyPanelHeight() -> CGFloat {
        view.layoutSubtreeIfNeeded()
        if orderedUUIDs.isEmpty && lastDisabledDisplays.isEmpty {
            return headerHeight + 132
        }
        let orderedCards = orderedUUIDs.compactMap { cardsByUUID[$0] }
        let disabledExtra: CGFloat
        if disabledDisplaysCard.superview === cardsStack {
            let h = ceil(disabledDisplaysCard.fittingSize.height)
            disabledExtra = orderedCards.isEmpty ? h : (TemotoGestalt.cardGap + h)
        } else {
            disabledExtra = 0
        }
        guard !orderedCards.isEmpty else {
            return headerHeight + disabledExtra + verticalPadding + 2
        }
        let gaps = CGFloat(max(0, orderedCards.count - 1)) * TemotoGestalt.cardGap
        let sumCollapsed = orderedCards.reduce(CGFloat(0)) { $0 + $1.measuredCollapsedCardHeight() }
        let maxBaselineDetails = orderedCards.map { $0.measuredBaselineDetailsHeight() }.max() ?? 0
        return headerHeight + sumCollapsed + gaps + maxBaselineDetails + disabledExtra + verticalPadding + 2
    }

    func preferredPanelHeight() -> CGFloat {
        view.layoutSubtreeIfNeeded()
        if orderedUUIDs.isEmpty && lastDisabledDisplays.isEmpty {
            return headerHeight + 132
        }
        let naturalHeight = headerHeight + ceil(cardsStack.fittingSize.height) + verticalPadding + 2
        let hasAnyExpanded = orderedUUIDs.compactMap { cardsByUUID[$0] }.contains(where: \.isExpanded)
        return hasAnyExpanded ? max(naturalHeight, presetSteadyPanelHeight()) : naturalHeight
    }

    private func buildGlassContainer(in root: NSView) {
        visualEffectView.material = .popover
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.clipsToBounds = true
        visualEffectView.layer?.cornerRadius = TemotoGestalt.panelRadius
        visualEffectView.layer?.cornerCurve = .continuous
        visualEffectView.layer?.borderWidth = TemotoGestalt.glassBorderWidth
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(visualEffectView)
        NSLayoutConstraint.activate([
            visualEffectView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            visualEffectView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            visualEffectView.topAnchor.constraint(equalTo: root.topAnchor),
            visualEffectView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    private func buildTopBar() {
        headerView.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.addSubview(headerView)

        let brandIcon = NSImageView()
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
        let img = NSImage(systemSymbolName: "display.2", accessibilityDescription: "Temoto")?
            .withSymbolConfiguration(iconConfig)
        img?.isTemplate = true
        brandIcon.image = img
        brandIcon.imageScaling = .scaleProportionallyDown
        brandIcon.contentTintColor = .controlAccentColor
        brandIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            brandIcon.widthAnchor.constraint(equalToConstant: TemotoSpace.x4),
            brandIcon.heightAnchor.constraint(equalToConstant: TemotoSpace.x4)
        ])

        let titleLabel = NSTextField(labelWithString: "Temoto")
        titleLabel.font = TemotoTypography.panelTitle
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        identifyButton.target = self
        identifyButton.action = #selector(handleIdentify)

        alignButton.target = self
        alignButton.action = #selector(handleAlign)

        refreshButton.target = self
        refreshButton.action = #selector(handleRefresh)

        settingsButton.target = self
        settingsButton.action = #selector(handleSettings)

        quitButton.target = self
        quitButton.action = #selector(handleQuit)

        let leftStack = NSStackView(views: [brandIcon, titleLabel, countBadge])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 5
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        let rightStack = NSStackView(views: [identifyButton, alignButton, refreshButton, settingsButton, quitButton])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.distribution = .gravityAreas
        rightStack.spacing = 2
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        let topDivider = TemotoSeparatorView(thickness: 0.5, alpha: 0.08)

        headerView.addSubview(leftStack)
        headerView.addSubview(rightStack)
        visualEffectView.addSubview(topDivider)

        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            headerView.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            headerView.heightAnchor.constraint(equalToConstant: headerHeight),

            leftStack.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: TemotoGestalt.panelPadding + 2),
            leftStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            rightStack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -TemotoGestalt.panelPadding),
            rightStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            rightStack.heightAnchor.constraint(equalToConstant: 24),

            topDivider.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor, constant: TemotoGestalt.panelPadding),
            topDivider.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor, constant: -TemotoGestalt.panelPadding),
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
        scrollView.scrollerInsets = NSEdgeInsets(top: TemotoSpace.x1, left: 0, bottom: TemotoSpace.x1, right: 2)
        scrollView.onDidTile = { [weak self] in
            self?.updateBottomOverflowFade()
        }
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        documentContainer.translatesAutoresizingMaskIntoConstraints = false
        documentContainer.postsFrameChangedNotifications = true

        cardsStack.orientation = .vertical
        cardsStack.alignment = .leading
        cardsStack.spacing = TemotoGestalt.cardGap
        cardsStack.translatesAutoresizingMaskIntoConstraints = false

        disabledDisplaysCard.translatesAutoresizingMaskIntoConstraints = false
        disabledDisplaysStack.orientation = .vertical
        disabledDisplaysStack.alignment = .leading
        disabledDisplaysStack.spacing = TemotoGestalt.siblingGap
        disabledDisplaysStack.translatesAutoresizingMaskIntoConstraints = false
        disabledDisplaysCard.addSubview(disabledDisplaysStack)
        NSLayoutConstraint.activate([
            disabledDisplaysStack.leadingAnchor.constraint(equalTo: disabledDisplaysCard.leadingAnchor, constant: TemotoGestalt.cardPadding),
            disabledDisplaysStack.trailingAnchor.constraint(equalTo: disabledDisplaysCard.trailingAnchor, constant: -TemotoGestalt.cardPadding),
            disabledDisplaysStack.topAnchor.constraint(equalTo: disabledDisplaysCard.topAnchor, constant: TemotoGestalt.siblingGap),
            disabledDisplaysStack.bottomAnchor.constraint(equalTo: disabledDisplaysCard.bottomAnchor, constant: -TemotoGestalt.siblingGap)
        ])

        documentContainer.addSubview(cardsStack)
        scrollView.documentView = documentContainer
        visualEffectView.addSubview(scrollView)

        bottomFadeView.translatesAutoresizingMaskIntoConstraints = false
        bottomFadeView.isHidden = true
        visualEffectView.addSubview(bottomFadeView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 1),
            scrollView.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),

            documentContainer.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            documentContainer.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            documentContainer.topAnchor.constraint(equalTo: clipView.topAnchor),
            documentContainer.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            cardsStack.leadingAnchor.constraint(equalTo: documentContainer.leadingAnchor, constant: TemotoGestalt.panelPadding),
            cardsStack.trailingAnchor.constraint(equalTo: documentContainer.trailingAnchor, constant: -TemotoGestalt.panelPadding),
            cardsStack.topAnchor.constraint(equalTo: documentContainer.topAnchor, constant: TemotoGestalt.panelPadding),
            cardsStack.bottomAnchor.constraint(equalTo: documentContainer.bottomAnchor, constant: -TemotoGestalt.panelPadding),

            bottomFadeView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            bottomFadeView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            bottomFadeView.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),
            bottomFadeView.heightAnchor.constraint(equalToConstant: TemotoSpace.x4)
        ])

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

        let label = NSTextField(labelWithString: "未检测到可用显示器")
        label.font = TemotoTypography.settingTitle
        label.textColor = .secondaryLabelColor

        let rescan = TemotoActionPillButton(title: "重新扫描", symbolName: "arrow.clockwise")
        rescan.onClick = { [weak self] in
            self?.onRefreshRequested?()
        }

        let stack = NSStackView(views: [icon, label, rescan])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = TemotoGestalt.groupGap
        stack.translatesAutoresizingMaskIntoConstraints = false

        emptyStateView.addSubview(stack)
        visualEffectView.addSubview(emptyStateView)

        NSLayoutConstraint.activate([
            emptyStateView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            emptyStateView.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 1),
            emptyStateView.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),

            stack.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor)
        ])
    }

    private func installSuppressionObserver() {
        suppressObserverToken = NotificationCenter.default.addObserver(
            forName: .temotoPanelSuppressDismissChanged,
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

    private func cancelHoverDwellTimer() {
        hoverDwellTimer?.invalidate()
        hoverDwellTimer = nil
        pendingHoverCardUUID = nil
    }

    private func handleCardHoverChanged(_ card: DisplayCardView, isHovered: Bool) {
        let uuid = card.display.displayUUID

        if uuid == activeExpandedUUID {
            card.setHovered(false, animated: true)
            if isHovered {
                cancelHoverDwellTimer()
            }
            return
        }

        card.setHovered(isHovered, animated: true)

        if isHovered {
            guard !isInteractionFrozen, !isActiveCardColorModeExpanded, card.hasCollapsibleDetails else { return }
            let elapsedSinceSwitch = CACurrentMediaTime() - lastSwitchTimestamp
            guard elapsedSinceSwitch >= TemotoMotion.postSwitchCooldown else { return }
            scheduleHoverDwell(for: uuid)
        } else if pendingHoverCardUUID == uuid {
            cancelHoverDwellTimer()
        }
    }

    private func scheduleHoverDwell(for uuid: String) {
        cancelHoverDwellTimer()
        pendingHoverCardUUID = uuid
        hoverDwellTimer = Timer.scheduledTimer(
            withTimeInterval: TemotoMotion.hoverSwitchDwell,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.fireHoverDwell(for: uuid)
            }
        }
    }

    private func fireHoverDwell(for uuid: String) {
        hoverDwellTimer = nil
        guard pendingHoverCardUUID == uuid else { return }
        pendingHoverCardUUID = nil

        guard !isInteractionFrozen,
              !isActiveCardColorModeExpanded,
              uuid != activeExpandedUUID,
              (CACurrentMediaTime() - lastSwitchTimestamp) >= TemotoMotion.postSwitchCooldown,
              let targetCard = cardsByUUID[uuid],
              targetCard.hasCollapsibleDetails,
              targetCard.containsScreenPoint(NSEvent.mouseLocation) else {
            return
        }

        switchActiveCard(to: uuid, animated: true)
    }

    private func handleCardClickActivate(_ card: DisplayCardView) {
        cancelHoverDwellTimer()
        guard card.hasCollapsibleDetails else { return }

        let uuid = card.display.displayUUID
        if uuid != activeExpandedUUID {
            switchActiveCard(to: uuid, animated: true)
            return
        }

        // Keep always-one-expanded rock-solid for multi-display setups; allow toggling a sole display.
        let collapsibleCount = orderedUUIDs.compactMap { cardsByUUID[$0] }.filter(\.hasCollapsibleDetails).count
        if collapsibleCount == 1 {
            let nextExpanded = !card.isExpanded
            animateCardPlans([(card, nextExpanded, card.isExpanded)], animated: true)
        }
    }

    private func handleCardSliderDragChanged(_ card: DisplayCardView, isDragging: Bool) {
        isAnySliderDragging = isDragging || cardsByUUID.values.contains { $0.isSliderInteracting }
        if isAnySliderDragging {
            cancelHoverDwellTimer()
        } else if !isInteractionFrozen {
            refreshHoverHighlightsFromMouse()
        }
    }

    private func handlePanelSuppressionChanged(isSuppressed: Bool) {
        isPanelSuppressingDismiss = isSuppressed
        if isSuppressed {
            cancelHoverDwellTimer()
        } else if !isInteractionFrozen {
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
        if animated {
            lastSwitchTimestamp = CACurrentMediaTime()
        }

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
        let steadyHeight = presetSteadyPanelHeight()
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

        let naturalTargetHeight = headerHeight + max(0, baseStackHeight + totalDelta) + verticalPadding + 2
        let willHaveAnyExpanded = orderedUUIDs.compactMap { cardsByUUID[$0] }.contains { card in
            if let planned = desiredStates.first(where: { $0.card === card }) {
                return planned.expanded && card.hasCollapsibleDetails
            }
            return card.isExpanded
        }
        let targetPanelHeight = willHaveAnyExpanded ? max(naturalTargetHeight, steadyHeight) : naturalTargetHeight

        guard animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            for plan in plans {
                plan.applyInContext(false)
                plan.complete()
            }
            notifyPreferredHeightChanged()
            return
        }

        isAccordionAnimating = true
        bottomFadeView.isHidden = true
        resetInteractiveStates()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = TemotoMotion.cardExpandDuration
            ctx.timingFunction = TemotoMotion.silkyDeceleration
            ctx.allowsImplicitAnimation = false

            for plan in plans {
                plan.applyInContext(true)
            }
            self.onCoordinatePanelFrameAnimation?(targetPanelHeight)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                for plan in plans {
                    plan.complete()
                }
                self?.isAccordionAnimating = false
                self?.reconcileAllHoverStates()
                self?.updateBottomOverflowFade()
            }
        })
    }

    private func reconcileAllHoverStates() {
        identifyButton.reconcileHoverWithPointer()
        alignButton.reconcileHoverWithPointer()
        refreshButton.reconcileHoverWithPointer()
        settingsButton.reconcileHoverWithPointer()
        quitButton.reconcileHoverWithPointer()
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
        let steadyHeight = presetSteadyPanelHeight()
        let baseStackHeight = ceil(cardsStack.fittingSize.height)
        let naturalTargetHeight = headerHeight + max(0, baseStackHeight + delta) + verticalPadding + 2
        let targetPanelHeight = max(naturalTargetHeight, steadyHeight)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            apply()
            finish()
            onPreferredHeightChanged?(targetPanelHeight)
            if delta > 0.5 {
                scrollCardIntoViewIfNeeded(card, animated: false)
            }
            updateBottomOverflowFade()
            return
        }

        isAccordionAnimating = true
        bottomFadeView.isHidden = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = TemotoMotion.silkyDeceleration
            ctx.allowsImplicitAnimation = false

            apply()
            self.onCoordinatePanelFrameAnimation?(targetPanelHeight)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                finish()
                self?.isAccordionAnimating = false
                if delta > 0.5 {
                    self?.scrollCardIntoViewIfNeeded(card, animated: true)
                }
                self?.reconcileAllHoverStates()
                self?.updateBottomOverflowFade()
            }
        })
    }

    private func scrollCardIntoViewIfNeeded(_ card: DisplayCardView, animated: Bool) {
        view.layoutSubtreeIfNeeded()
        let clipView = scrollView.contentView
        let visibleRect = clipView.bounds
        let docHeight = documentContainer.bounds.height
        let maxOffsetY = max(0, docHeight - visibleRect.height)
        guard maxOffsetY > 1 else { return }

        let cardRect = card.convert(card.bounds, to: documentContainer)
        let pad = TemotoGestalt.panelPadding
        var targetY = visibleRect.origin.y

        if cardRect.maxY + pad > visibleRect.maxY {
            targetY = min(cardRect.minY - pad, (cardRect.maxY + pad) - visibleRect.height)
            if cardRect.height + pad * 2 <= visibleRect.height {
                targetY = (cardRect.maxY + pad) - visibleRect.height
            }
        } else if cardRect.minY - pad < visibleRect.minY {
            targetY = cardRect.minY - pad
        }

        targetY = round(min(maxOffsetY, max(0, targetY)))
        guard abs(targetY - visibleRect.origin.y) > 1 else { return }

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = TemotoMotion.silkyDeceleration
                ctx.allowsImplicitAnimation = false
                clipView.animator().setBoundsOrigin(NSPoint(x: 0, y: targetY))
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
                    self.reconcileAllHoverStates()
                    self.updateBottomOverflowFade()
                }
            })
        } else {
            clipView.setBoundsOrigin(NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(clipView)
        }
    }

    private func updateGlassBorder() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.view.temotoIsDarkAppearance
            temotoWithoutImplicitLayerActions {
                self.visualEffectView.layer?.borderColor = TemotoColor.glassBorder(isDark: isDark)
            }
        }
    }

    private func notifyPreferredHeightChanged() {
        let height = preferredPanelHeight()
        onPreferredHeightChanged?(height)
        updateBottomOverflowFade()
    }

    private func updateBottomOverflowFade() {
        guard !scrollView.isHidden, !isAccordionAnimating else {
            bottomFadeView.isHidden = true
            return
        }
        let visibleHeight = scrollView.contentView.bounds.height
        guard visibleHeight > 0 else {
            bottomFadeView.isHidden = true
            return
        }
        let docHeight = documentContainer.bounds.height
        let visibleBottom = scrollView.contentView.bounds.origin.y + visibleHeight
        let hasOverflowBelow = (docHeight - visibleBottom) > 6
        bottomFadeView.isHidden = !hasOverflowBelow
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

        let titleLabel = NSTextField(labelWithString: "已软关闭的屏幕")
        titleLabel.font = TemotoTypography.caption
        titleLabel.textColor = .secondaryLabelColor

        let headerRow = NSStackView(views: [titleLabel, NSView()])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        if items.count > 1 {
            let restoreAll = TemotoActionPillButton(title: "全部开启", symbolName: "power")
            restoreAll.onClick = { [weak self] in
                self?.onRestoreAllDisabledDisplays?()
            }
            headerRow.addArrangedSubview(restoreAll)
        }
        disabledDisplaysStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: disabledDisplaysStack.widthAnchor).isActive = true

        for item in items {
            let icon = NSImageView()
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            let img = NSImage(
                systemSymbolName: item.isBuiltin ? "laptopcomputer" : "display",
                accessibilityDescription: item.name
            )?.withSymbolConfiguration(cfg)
            img?.isTemplate = true
            icon.image = img
            icon.contentTintColor = .tertiaryLabelColor
            icon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: TemotoSpace.x4),
                icon.heightAnchor.constraint(equalToConstant: TemotoSpace.x4)
            ])

            let nameLabel = NSTextField(labelWithString: item.name)
            nameLabel.font = TemotoTypography.settingTitle
            nameLabel.textColor = .secondaryLabelColor
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let badge = TemotoBadgeView(text: "已关闭", style: .orange, compact: true)
            let enableBtn = TemotoActionPillButton(title: "开启", symbolName: "power")
            enableBtn.onClick = { [weak self] in
                self?.onRestoreDisabledDisplay?(item.displayID)
            }

            let row = NSStackView(views: [icon, nameLabel, badge, NSView(), enableBtn])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = TemotoGestalt.siblingGap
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}
