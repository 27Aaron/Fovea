import AppKit
import TemotoCore

@MainActor
final class MenuPanelViewController: NSViewController {
    private let cardActions: DisplayCardActions
    private let settings: AppSettings

    var onAlignRequested: (() -> Void)?
    var onRefreshRequested: (() -> Void)?
    var onSettingsRequested: (() -> Void)?
    var onQuitRequested: (() -> Void)?
    var onPreferredHeightChanged: ((CGFloat) -> Void)?
    var onCoordinatePanelFrameAnimation: ((CGFloat) -> Void)?

    private let visualEffectView = NSVisualEffectView()

    private let headerView = NSView()
    private let countBadge = TemotoBadgeView(text: "0 台", style: .neutral)
    private let alignButton = TemotoIconButton(
        symbolName: "align.vertical.center",
        accessibilityLabel: "屏幕对齐校准",
        tooltip: "屏幕对齐校准",
        pointSize: 12.5,
        weight: .medium,
        dimension: TemotoGestalt.iconButtonSize
    )
    private let refreshButton = TemotoIconButton(
        symbolName: "arrow.clockwise",
        accessibilityLabel: "刷新显示器",
        tooltip: "重新扫描显示器与状态",
        pointSize: 12.5,
        weight: .medium,
        dimension: TemotoGestalt.iconButtonSize
    )
    private let settingsButton = TemotoIconButton(
        symbolName: "gearshape",
        accessibilityLabel: "偏好设置",
        tooltip: "偏好设置…",
        pointSize: 12.5,
        weight: .medium,
        dimension: TemotoGestalt.iconButtonSize
    )
    private let quitButton = TemotoIconButton(
        symbolName: "power",
        accessibilityLabel: "退出 Temoto",
        tooltip: "退出 Temoto",
        pointSize: 12.5,
        weight: .medium,
        dimension: TemotoGestalt.iconButtonSize
    )

    private let scrollView = TemotoOverlayScrollView()
    private let documentContainer = FlippedStackContainerView()
    private let cardsStack = NSStackView()
    private let bottomFadeView = TemotoBottomOverflowFadeView()
    private let emptyStateView = NSView()
    private var scrollObservers: [NSObjectProtocol] = []

    // Keyed by display UUID to reuse card views across refreshes without interrupting slider drags.
    private var cardsByUUID: [String: DisplayCardView] = [:]
    private var orderedUUIDs: [String] = []

    nonisolated(unsafe) private var hoverIntentTimer: Timer?
    nonisolated(unsafe) private var exitGraceTimer: Timer?
    private var pendingHoverCardUUID: String?
    private var currentlyHoveredCardUUID: String?
    private var isAnySliderDragging = false
    private var isPanelSuppressingDismiss = false
    private var suppressObserverToken: NSObjectProtocol?

    private let headerHeight: CGFloat = TemotoGestalt.headerHeight
    private let verticalPadding: CGFloat = TemotoGestalt.panelPadding * 2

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
        hoverIntentTimer?.invalidate()
        exitGraceTimer?.invalidate()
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
        cancelHoverTimers()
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
    }

    func prepareForPanelOpen() {
        resetAccordionStateToCompact()
    }

    func handlePanelDidDismiss() {
        resetAccordionStateToCompact()
    }

    func resetInteractiveStates() {
        alignButton.resetInteractionState()
        refreshButton.resetInteractionState()
        settingsButton.resetInteractionState()
        quitButton.resetInteractionState()
        for card in cardsByUUID.values {
            card.resetInteractionStates()
        }
    }

    func setCardStateForPreview(uuid: String, expanded: Bool, pinned: Bool = false, hovered: Bool = false) {
        guard let card = cardsByUUID[uuid] else { return }
        view.layoutSubtreeIfNeeded()
        let plan = card.prepareDrawerTransition(expanded: expanded, pinned: pinned)
        plan.applyInContext(false)
        plan.complete()
        card.setHovered(hovered, animated: false)
        view.layoutSubtreeIfNeeded()
        updateBottomOverflowFade()
    }

    func updateDisplays(_ displays: [DisplayInfo]) {
        let visibleDisplays = displays.filter { !$0.isVirtual }
        countBadge.set(
            text: visibleDisplays.isEmpty ? "无显示器" : "\(visibleDisplays.count) 台显示器",
            style: .neutral
        )

        let incomingUUIDs = visibleDisplays.map(\.displayUUID)
        let incomingSet = Set(incomingUUIDs)

        for existingUUID in orderedUUIDs where !incomingSet.contains(existingUUID) {
            if pendingHoverCardUUID == existingUUID {
                cancelHoverIntentTimer()
            }
            if currentlyHoveredCardUUID == existingUUID {
                currentlyHoveredCardUUID = nil
            }
            if let card = cardsByUUID.removeValue(forKey: existingUUID) {
                card.tearDown()
                cardsStack.removeArrangedSubview(card)
                card.removeFromSuperview()
            }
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
                card.onClickTogglePin = { [weak self] clickedCard in
                    self?.handleCardClickTogglePin(clickedCard)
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

        orderedUUIDs = incomingUUIDs
        emptyStateView.isHidden = !visibleDisplays.isEmpty
        scrollView.isHidden = visibleDisplays.isEmpty

        notifyPreferredHeightChanged()
    }

    func cardView(forDisplayUUID uuid: String) -> DisplayCardView? {
        cardsByUUID[uuid]
    }

    func refreshAllCards() {
        for card in cardsByUUID.values {
            card.syncUI(from: card.display)
        }
        notifyPreferredHeightChanged()
    }

    func preferredPanelHeight() -> CGFloat {
        view.layoutSubtreeIfNeeded()
        if orderedUUIDs.isEmpty {
            return headerHeight + 132
        }
        let stackSize = cardsStack.fittingSize
        return headerHeight + stackSize.height + verticalPadding + 2
    }

    private func buildGlassContainer(in root: NSView) {
        visualEffectView.material = .popover
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = TemotoGestalt.panelRadius
        visualEffectView.layer?.cornerCurve = .continuous
        visualEffectView.layer?.borderWidth = 1.0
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
        leftStack.spacing = TemotoGestalt.siblingGap
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        let rightStack = NSStackView(views: [alignButton, refreshButton, settingsButton, quitButton])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.distribution = .gravityAreas
        rightStack.spacing = TemotoGestalt.atomicGap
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

            leftStack.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: TemotoSpace.x4),
            leftStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            rightStack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -TemotoGestalt.panelPadding),
            rightStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            rightStack.heightAnchor.constraint(equalToConstant: TemotoGestalt.iconButtonSize),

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

    private func resetAccordionStateToCompact() {
        cancelHoverTimers()
        currentlyHoveredCardUUID = nil
        isAnySliderDragging = false
        resetInteractiveStates()
        for card in cardsByUUID.values {
            card.resetToCollapsedUnpinned()
        }
        view.layoutSubtreeIfNeeded()
        updateBottomOverflowFade()
    }

    private func cancelHoverTimers() {
        cancelHoverIntentTimer()
        cancelExitGraceTimer()
    }

    private func cancelHoverIntentTimer() {
        hoverIntentTimer?.invalidate()
        hoverIntentTimer = nil
        pendingHoverCardUUID = nil
    }

    private func cancelExitGraceTimer() {
        exitGraceTimer?.invalidate()
        exitGraceTimer = nil
    }

    private func handleCardHoverChanged(_ card: DisplayCardView, isHovered: Bool) {
        let uuid = card.display.displayUUID
        card.setHovered(isHovered, animated: true)

        if isHovered {
            currentlyHoveredCardUUID = uuid
            cancelExitGraceTimer()
            guard !isInteractionFrozen else { return }

            let needsExpand = card.hasCollapsibleDetails && !card.isExpanded
            let hasOtherUnpinnedExpanded = cardsByUUID.values.contains {
                $0 !== card && $0.isExpanded && !$0.isPinned
            }
            if needsExpand || hasOtherUnpinnedExpanded {
                scheduleHoverIntent(for: uuid)
            }
        } else {
            if pendingHoverCardUUID == uuid {
                cancelHoverIntentTimer()
            }
            if currentlyHoveredCardUUID == uuid {
                currentlyHoveredCardUUID = nil
            }
            guard !isInteractionFrozen else { return }
            scheduleExitGraceCollapse()
        }
    }

    private func scheduleHoverIntent(for uuid: String) {
        cancelHoverIntentTimer()
        pendingHoverCardUUID = uuid
        hoverIntentTimer = Timer.scheduledTimer(
            withTimeInterval: TemotoMotion.hoverIntentDelay,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.fireHoverIntent(for: uuid)
            }
        }
    }

    private func fireHoverIntent(for uuid: String) {
        hoverIntentTimer = nil
        guard pendingHoverCardUUID == uuid else { return }
        pendingHoverCardUUID = nil
        guard !isInteractionFrozen,
              currentlyHoveredCardUUID == uuid,
              let targetCard = cardsByUUID[uuid],
              targetCard.containsScreenPoint(NSEvent.mouseLocation) else {
            return
        }

        var transitions: [(card: DisplayCardView, expanded: Bool, pinned: Bool)] = []
        if targetCard.hasCollapsibleDetails && !targetCard.isExpanded {
            transitions.append((targetCard, true, targetCard.isPinned))
        }
        for other in cardsByUUID.values where other !== targetCard && other.isExpanded && !other.isPinned {
            transitions.append((other, false, false))
        }
        if !transitions.isEmpty {
            animateAccordionTransitions(transitions)
        }
    }

    private func scheduleExitGraceCollapse() {
        cancelExitGraceTimer()
        guard cardsByUUID.values.contains(where: { $0.isExpanded && !$0.isPinned }) else {
            return
        }
        exitGraceTimer = Timer.scheduledTimer(
            withTimeInterval: TemotoMotion.exitGraceDelay,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.fireExitGraceCollapse()
            }
        }
    }

    private func fireExitGraceCollapse() {
        exitGraceTimer = nil
        guard !isInteractionFrozen, currentlyHoveredCardUUID == nil else { return }

        let mouseLocation = NSEvent.mouseLocation
        if let hitCard = cardsByUUID.values.first(where: { $0.containsScreenPoint(mouseLocation) }) {
            handleCardHoverChanged(hitCard, isHovered: true)
            return
        }

        let toCollapse = cardsByUUID.values.filter { $0.isExpanded && !$0.isPinned }
        guard !toCollapse.isEmpty else { return }
        animateAccordionTransitions(toCollapse.map { ($0, false, false) })
    }

    private func handleCardClickTogglePin(_ card: DisplayCardView) {
        cancelHoverTimers()
        guard card.hasCollapsibleDetails else { return }

        if card.isExpanded && card.isPinned {
            animateAccordionTransitions([(card, false, false)])
        } else if card.isExpanded && !card.isPinned {
            animateAccordionTransitions([(card, true, true)], animated: false)
        } else {
            var transitions: [(card: DisplayCardView, expanded: Bool, pinned: Bool)] = [(card, true, true)]
            for other in cardsByUUID.values where other !== card && other.isExpanded && !other.isPinned {
                transitions.append((other, false, false))
            }
            animateAccordionTransitions(transitions)
        }
    }

    private func handleCardSliderDragChanged(_ card: DisplayCardView, isDragging: Bool) {
        isAnySliderDragging = isDragging || cardsByUUID.values.contains { $0.isSliderInteracting }
        if isAnySliderDragging {
            cancelHoverTimers()
        } else if !isInteractionFrozen {
            reconcileHoverAfterInteractionEnded()
        }
    }

    private func handlePanelSuppressionChanged(isSuppressed: Bool) {
        isPanelSuppressingDismiss = isSuppressed
        if isSuppressed {
            cancelHoverTimers()
        } else if !isInteractionFrozen {
            reconcileHoverAfterInteractionEnded()
        }
    }

    private func reconcileHoverAfterInteractionEnded() {
        guard !isInteractionFrozen else { return }
        let mouseLocation = NSEvent.mouseLocation
        var hitCard: DisplayCardView?
        for card in cardsByUUID.values {
            let inside = card.containsScreenPoint(mouseLocation)
            card.setHovered(inside, animated: true)
            if inside {
                hitCard = card
            }
        }

        if let hitCard {
            currentlyHoveredCardUUID = hitCard.display.displayUUID
            cancelExitGraceTimer()
            if !hitCard.isExpanded && hitCard.hasCollapsibleDetails {
                scheduleHoverIntent(for: hitCard.display.displayUUID)
            }
        } else {
            currentlyHoveredCardUUID = nil
            cancelHoverIntentTimer()
            scheduleExitGraceCollapse()
        }
    }

    private func animateAccordionTransitions(
        _ desiredStates: [(card: DisplayCardView, expanded: Bool, pinned: Bool)],
        animated: Bool = true
    ) {
        view.layoutSubtreeIfNeeded()
        let baseStackHeight = cardsStack.fittingSize.height
        var totalDelta: CGFloat = 0
        var plans: [DisplayCardView.DrawerTransitionPlan] = []
        plans.reserveCapacity(desiredStates.count)

        for item in desiredStates {
            let plan = item.card.prepareDrawerTransition(expanded: item.expanded, pinned: item.pinned)
            totalDelta += plan.delta
            plans.append(plan)
        }

        let targetPanelHeight = headerHeight + max(0, baseStackHeight + totalDelta) + verticalPadding + 2

        guard animated else {
            for plan in plans {
                plan.applyInContext(false)
                plan.complete()
            }
            notifyPreferredHeightChanged()
            return
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = TemotoMotion.cardExpandDuration
            ctx.timingFunction = TemotoMotion.silkyDeceleration
            ctx.allowsImplicitAnimation = true

            for plan in plans {
                plan.applyInContext(true)
            }
            self.onCoordinatePanelFrameAnimation?(targetPanelHeight)
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                for plan in plans {
                    plan.complete()
                }
                self?.updateBottomOverflowFade()
            }
        })
    }

    private func coordinateNestedCardAnimation(
        card: DisplayCardView,
        delta: CGFloat,
        duration: CFTimeInterval,
        apply: @escaping () -> Void,
        finish: @escaping () -> Void
    ) {
        view.layoutSubtreeIfNeeded()
        let baseStackHeight = cardsStack.fittingSize.height
        let targetPanelHeight = headerHeight + max(0, baseStackHeight + delta) + verticalPadding + 2

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = TemotoMotion.silkyDeceleration
            ctx.allowsImplicitAnimation = true

            apply()
            self.onCoordinatePanelFrameAnimation?(targetPanelHeight)
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                finish()
                self?.updateBottomOverflowFade()
            }
        })
    }

    private func updateGlassBorder() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.view.temotoIsDarkAppearance
            self.visualEffectView.layer?.borderColor = (isDark ? NSColor.white : NSColor.black)
                .withAlphaComponent(isDark ? 0.16 : 0.10).cgColor
        }
    }

    private func notifyPreferredHeightChanged() {
        let height = preferredPanelHeight()
        onPreferredHeightChanged?(height)
        updateBottomOverflowFade()
    }

    private func updateBottomOverflowFade() {
        guard !scrollView.isHidden else {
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

@MainActor
private final class TemotoBottomOverflowFadeView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = temotoIsDarkAppearance
        let edgeColor = isDark
            ? NSColor.black.withAlphaComponent(0.32)
            : NSColor.black.withAlphaComponent(0.09)
        let gradient = NSGradient(starting: edgeColor, ending: .clear)
        gradient?.draw(in: bounds, angle: 90)

        let hairline = (isDark ? NSColor.white : NSColor.black)
            .withAlphaComponent(isDark ? 0.08 : 0.06)
        hairline.setFill()
        NSRect(
            x: TemotoGestalt.panelPadding,
            y: 0,
            width: max(0, bounds.width - TemotoGestalt.panelPadding * 2),
            height: 0.5
        ).fill()
    }
}
