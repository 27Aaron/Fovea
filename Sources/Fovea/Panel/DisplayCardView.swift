import AppKit
import CoreGraphics
import FoveaCore

@MainActor
struct DisplayCardActions {
    var onBrightnessChanged: (DisplayInfo, Int, Double, Bool, Bool) -> Void
    var onVolumeChanged: (DisplayInfo, Int, Bool) -> Void
    var onToggleMute: (DisplayInfo) -> Void
    var onSelectInputSource: (DisplayInfo, DDCInputSource) -> Void
    var onSelectDisplayMode: (DisplayInfo, DisplayMode) -> Void
    var onToggleNativeHiDPI: (DisplayInfo, Bool) -> Void
    var onSoftReconnect: (DisplayInfo) -> Void
    var onEnableVirtualHiDPI: (DisplayInfo, Int, Int) -> Void
    var onDisableVirtualHiDPI: (DisplayInfo) -> Void
    var onSelectColorMode: (DisplayInfo, DisplayColorMode) -> Void
    var onToggleColorModeProtection: (DisplayInfo, Bool) -> Void
    var onResetColorModeToAuto: (DisplayInfo) -> Void
    var onToggleGPUDithering: (DisplayInfo, Bool) -> Void
    var onToggleHDR: (DisplayInfo, Bool) -> Void
    var onToggleExtraBrightness: (DisplayInfo, Bool) -> Void
    var onSelectRotation: (DisplayInfo, DisplayRotation) -> Void
    var onSetAsMainDisplay: (DisplayInfo) -> Void
    var onToggleHideNotch: (DisplayInfo, Bool) -> Void
    var onSelectColorProfile: (DisplayInfo, ICCProfile) -> Void
    var onSelectReferencePreset: (DisplayInfo, DisplayReferencePreset) -> Void
    var onDisableDisplay: (DisplayInfo) -> Void
    var onOpenDisplaySettings: (DisplayInfo) -> Void
}

@MainActor
final class DisplayCardView: NSView {
    private(set) var display: DisplayInfo
    private let actions: DisplayCardActions
    private let settings: AppSettings

    private let cardContainer = FoveaCardContainerView()
    private let mainStack = NSStackView()

    private let displayIconWell = FoveaNeutralIconWellView(dimension: 30)
    private let nameLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let spatialTagBadge = FoveaBadgeView(text: "", style: .neutral, compact: true)
    private let virtualBadge = FoveaBadgeView(text: FoveaL10n.tr("panel.card.virtual_mirror", default: "虚拟镜像"), style: .indigo, compact: true)
    private var spatialTagTrailingConstraint: NSLayoutConstraint?
    private var virtualBadgeTrailingConstraint: NSLayoutConstraint?
    private let cardMoreButton = FoveaIconButton(
        symbolName: "ellipsis",
        accessibilityLabel: FoveaL10n.tr("panel.header.more", default: "更多"),
        tooltip: nil,
        pointSize: 12,
        weight: .medium,
        dimension: FoveaGestalt.iconButtonSize
    )
    private let expandChevronButton = FoveaIconButton(
        symbolName: "chevron.right",
        accessibilityLabel: FoveaL10n.tr("panel.card.expand", default: "展开详情"),
        tooltip: nil,
        pointSize: 10.5,
        weight: .semibold,
        dimension: FoveaGestalt.iconButtonSize
    )
    private(set) var isExpanded: Bool = false
    private(set) var isHovered: Bool = false
    private(set) var isCurrentScreen: Bool = false
    private(set) var hasCollapsibleDetails: Bool = false
    private var isAnimatingDrawer: Bool = false
    private var drawerAnimationToken: UInt64 = 0
    private var cardTrackingArea: NSTrackingArea?

    private let slidersGroup = NSStackView()
    private let brightnessTitleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.card.brightness", default: "亮度"))
    private let brightnessSlider = FoveaPillSlider()
    private let brightnessValueLabel = NSTextField(labelWithString: "")
    private let brightnessModeBadge = FoveaBadgeView(text: FoveaL10n.tr("panel.card.badge_night", default: "夜间"), style: .indigo, isPill: true, fixedHeight: 16)

    private let volumeRowStack = NSStackView()
    private let volumeTitleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.card.volume", default: "音量"))
    private let volumeSlider = FoveaPillSlider()
    private let volumeValueLabel = NSTextField(labelWithString: "")

    private let detailsClipView = FlippedStackContainerView()
    private var detailsHeightConstraint: NSLayoutConstraint!
    private let detailsContentView = NSStackView()
    private let settingsTopDivider = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)
    private let settingsGroupCard = NSView()
    private let settingsGroupStack = NSStackView()

    private let dividerBeforeMoreOptions = NSView()
    private let moreOptionsDisclosure = CardSecondaryDisclosureHeaderView()
    private let moreOptionsClipView = FlippedStackContainerView()
    private var moreOptionsHeightConstraint: NSLayoutConstraint!
    private let moreOptionsStack = NSStackView()
    private var isMoreOptionsExpanded: Bool = false
    private var isAnimatingMoreOptions: Bool = false
    private var moreOptionsAnimationToken: UInt64 = 0

    private let inputRowView = NSView()
    private let inputTitleLabel = NSTextField(labelWithString: "")
    private let inputPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false, style: .inline)
    private var displayedInputSources: [DDCInputSource] = []

    private let dividerAfterInput = NSView()
    private let resolutionRowView = NSView()
    private let resolutionTitleLabel = NSTextField(labelWithString: "")
    private let resolutionPopUp = FoveaPopUpButton(monospacedDigits: true, expandsToFill: false, style: .inline)
    private let refreshDivider = FoveaSeparatorView(thickness: 0.5, alpha: 0.14, horizontal: false, length: 12)
    private let refreshPopUp = FoveaPopUpButton(monospacedDigits: true, expandsToFill: false, style: .inline)
    private let scalingSliderRowView = NSView()
    private let scalingTitleLabel = NSTextField(labelWithString: "")
    private let scalingSlider = FoveaSteppedTrackSlider()
    private let scalingValueLabel = NSTextField(labelWithString: "")
    private var scalingStops: [ResolutionScalingMath.ScalingStop] = []
    private var scalingDefaultIndex: Int?
    private var isDraggingScalingSlider = false

    private struct ResolutionGroup {
        let width: Int
        let height: Int
        let isHiDPI: Bool
        let isNative: Bool
        let modes: [DisplayMode]
    }
    private var resolutionGroups: [ResolutionGroup] = []
    private var currentRefreshModes: [DisplayMode] = []

    private let dividerAfterResolution = NSView()
    private let orientationRowView = NSView()
    private let orientationTitleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.card.orientation", default: "方向"))
    private let rotationPopUp = FoveaPopUpButton(monospacedDigits: true, expandsToFill: false, style: .inline)
    private let dividerAfterOrientation = NSView()
    private let mainDisplayRowView = NSView()
    private let mainDisplayTitleLabel = NSTextField(labelWithString: "")
    private let setMainDisplayButton = FoveaActionPillButton(title: FoveaL10n.tr("panel.card.set_main", default: "设为主屏"), symbolName: nil, height: FoveaGestalt.inlineControlHeight, style: .bordered)
    private let dividerAfterMainDisplay = NSView()
    private let notchRowView = NSView()
    private let notchTitleLabel = NSTextField(labelWithString: "")
    private let notchSwitch = NSSwitch()
    private let dividerAfterNotch = NSView()
    private let hidpiRowView = NSView()
    private let hidpiTitleLabel = NSTextField(labelWithString: "")
    private let nativeHiDPIButton = FoveaActionPillButton(title: FoveaL10n.tr("panel.card.hidpi_inject", default: "自定义注入"), symbolName: nil, height: FoveaGestalt.inlineControlHeight, style: .bordered)
    private let virtualHiDPIButton = FoveaActionPillButton(title: FoveaL10n.tr("panel.card.virtual_mirror", default: "虚拟镜像"), symbolName: nil, height: FoveaGestalt.inlineControlHeight, style: .bordered)

    private let dividerAfterHiDPI = NSView()
    private let hdrRowView = NSView()
    private let hdrSwitch = NSSwitch()
    private let dividerAfterHDR = NSView()
    private let extraBrightnessRowView = NSView()
    private let extraBrightnessTitleLabel = NSTextField(labelWithString: "")
    private let extraBrightnessSwitch = NSSwitch()
    private let dividerAfterExtraBrightness = NSView()
    private let colorProfileRowView = NSView()
    private let colorProfileTitleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.card.color_profile", default: "颜色描述文件"))
    private let colorProfilePopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false, style: .inline)
    private var displayedColorProfiles: [ICCProfile] = []
    private var displayedReferencePresets: [DisplayReferencePreset] = []
    private let dividerAfterColorProfile = NSView()
    private lazy var colorModeSection = ColorModeSectionView(settings: settings)

    private let statusBannerContainer = NSView()
    private let statusBannerLabel = NSTextField(wrappingLabelWithString: "")
    nonisolated(unsafe) private var statusHideWorkItem: DispatchWorkItem?

    nonisolated(unsafe) private var observerToken: UUID?
    nonisolated(unsafe) private var observedDisplayRef: DisplayInfo?
    private var isUpdatingControls = false

    var isSliderInteracting: Bool {
        brightnessSlider.isActivelyDragging || volumeSlider.isActivelyDragging
    }

    var currentDetailsHeight: CGFloat {
        detailsClipView.isHidden ? 0 : detailsHeightConstraint.constant
    }

    var isColorModeExpanded: Bool {
        colorModeSection.isExpanded
    }

    var onLayoutHeightMayHaveChanged: (() -> Void)?
    var onHoverChanged: ((DisplayCardView, Bool) -> Void)?
    var onClickActivate: ((DisplayCardView) -> Void)?
    var onSliderDragStateChanged: ((DisplayCardView, Bool) -> Void)?
    var onNestedAnimationRequested: ((DisplayCardView, CGFloat, CFTimeInterval, @escaping () -> Void, @escaping () -> Void) -> Void)?

    init(
        display: DisplayInfo,
        actions: DisplayCardActions,
        settings: AppSettings? = nil
    ) {
        self.display = display
        self.actions = actions
        self.settings = settings ?? .shared
        super.init(frame: .zero)
        buildUI()
        bind(to: display)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        statusHideWorkItem?.cancel()
        if let token = observerToken, let observed = observedDisplayRef {
            Task { @MainActor in
                observed.removeObserver(token)
            }
        }
    }

    func tearDown() {
        statusHideWorkItem?.cancel()
        statusHideWorkItem = nil
        if let token = observerToken {
            display.removeObserver(token)
            observerToken = nil
            observedDisplayRef = nil
        }
    }

    func bind(to newDisplay: DisplayInfo) {
        if let token = observerToken {
            display.removeObserver(token)
            observerToken = nil
            observedDisplayRef = nil
        }
        display = newDisplay
        observedDisplayRef = newDisplay
        observerToken = display.addObserver { [weak self] updated in
            self?.syncUI(from: updated)
        }
        syncUI(from: display)
    }

    func setHiDPIBusy(_ busy: Bool) {
        nativeHiDPIButton.isBusy = busy
    }

    func setVirtualMirrorBusy(_ busy: Bool) {
        virtualHiDPIButton.isBusy = busy
    }

    func setColorModeBusy(_ busy: Bool) {
        colorModeSection.setBusy(busy)
    }

    func setColorModeExpanded(_ expanded: Bool, animated: Bool = false) {
        colorModeSection.setExpanded(expanded, animated: animated)
        if !animated && isExpanded && !isAnimatingDrawer {
            detailsHeightConstraint.constant = measuredDetailsHeight()
            onLayoutHeightMayHaveChanged?()
        }
    }

    func setHovered(_ hovered: Bool, animated: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        cardContainer.setHoveredHighlight(hovered, animated: animated)
    }

    func setCurrentScreen(_ current: Bool) {
        guard isCurrentScreen != current else { return }
        isCurrentScreen = current
        updateHeaderRoleHighlight(from: display)
    }

    private func updateHeaderRoleHighlight(from info: DisplayInfo) {
        let physicalCount = DisplayManager.shared.displays.filter { !$0.isVirtual }.count
        let isMultiDisplay = physicalCount > 1
        let isHighlightedCurrent = !info.isVirtual && isMultiDisplay && isCurrentScreen
        displayIconWell.isAccented = isHighlightedCurrent

        let showMainBadge = !info.isVirtual && info.isMain && isMultiDisplay
        let mainTag = FoveaL10n.tr("panel.card.main_badge", default: "主屏")
        let currentTag = FoveaL10n.tr("panel.card.current_badge", default: "当前")
        let badgeStyle: FoveaBadgeView.Style = isHighlightedCurrent ? .accent : .neutral

        if showMainBadge {
            let combinedTag: String
            if let tag = info.spatialTag, !tag.isEmpty {
                combinedTag = "\(mainTag) · \(tag)"
            } else {
                combinedTag = mainTag
            }
            spatialTagBadge.set(text: combinedTag, style: badgeStyle)
            spatialTagBadge.isHidden = false
            spatialTagTrailingConstraint?.isActive = true
        } else if isHighlightedCurrent {
            let combinedTag: String
            if let tag = info.spatialTag, !tag.isEmpty {
                combinedTag = "\(currentTag) · \(tag)"
            } else {
                combinedTag = currentTag
            }
            spatialTagBadge.set(text: combinedTag, style: .accent)
            spatialTagBadge.isHidden = false
            spatialTagTrailingConstraint?.isActive = true
        } else if let tag = info.spatialTag, !tag.isEmpty {
            spatialTagBadge.set(text: tag, style: .neutral)
            spatialTagBadge.isHidden = false
            spatialTagTrailingConstraint?.isActive = true
        } else {
            spatialTagTrailingConstraint?.isActive = false
            spatialTagBadge.isHidden = true
        }
    }

    func containsScreenPoint(_ screenPoint: NSPoint) -> Bool {
        guard let window, window.isVisible else { return false }
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let localPoint = convert(windowPoint, from: nil)
        return bounds.contains(localPoint)
    }

    func measuredDetailsHeight() -> CGFloat {
        guard hasCollapsibleDetails else { return 0 }
        detailsContentView.layoutSubtreeIfNeeded()
        return ceil(detailsContentView.fittingSize.height)
    }

    func measuredBaselineDetailsHeight() -> CGFloat {
        guard hasCollapsibleDetails else { return 0 }
        let full = measuredDetailsHeight()
        let nestedMore = moreOptionsClipView.isHidden ? 0 : moreOptionsHeightConstraint.constant
        let nestedColor = moreOptionsClipView.isHidden ? colorModeSection.currentExpandedBodyHeight : 0
        return max(0, ceil(full - nestedMore - nestedColor))
    }

    struct DrawerTransitionPlan {
        let delta: CGFloat
        let applyInContext: (Bool) -> Void
        let complete: () -> Void
    }

    func prepareDrawerTransition(
        expanded: Bool,
        collapseNestedColorMode: Bool = false
    ) -> DrawerTransitionPlan {
        let targetExpanded = hasCollapsibleDetails && expanded
        if (targetExpanded || detailsHeightConstraint.constant > 0.5) && detailsContentView.isHidden {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            detailsContentView.alphaValue = targetExpanded ? 0.0 : 1.0
            detailsContentView.isHidden = false
            detailsClipView.layoutSubtreeIfNeeded()
            CATransaction.commit()
        }
        let targetHeight: CGFloat = targetExpanded ? measuredDetailsHeight() : 0
        let delta = targetHeight - detailsHeightConstraint.constant
        drawerAnimationToken &+= 1
        let token = drawerAnimationToken

        let apply: (Bool) -> Void = { [weak self] animated in
            guard let self, self.drawerAnimationToken == token else { return }
            self.isExpanded = targetExpanded
            self.updateExpandChevronVisuals(animated: animated)
            self.isAnimatingDrawer = animated
            self.isHovered = false
            self.cardContainer.transitionState(
                hovered: false,
                activeExpanded: targetExpanded,
                animated: animated
            )

            if animated {
                self.detailsHeightConstraint.animator().constant = targetHeight
                self.detailsContentView.animator().alphaValue = targetExpanded ? 1.0 : 0.0
            } else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.detailsHeightConstraint.constant = targetHeight
                self.detailsContentView.alphaValue = targetExpanded ? 1.0 : 0.0
                self.detailsContentView.isHidden = !targetExpanded
                CATransaction.commit()
            }
        }

        let complete: () -> Void = { [weak self] in
            guard let self, self.drawerAnimationToken == token else { return }
            self.isAnimatingDrawer = false
            if collapseNestedColorMode && !self.isExpanded {
                self.colorModeSection.setExpanded(false, animated: false)
                self.setMoreOptionsExpanded(false, animated: false)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.detailsContentView.alphaValue = self.isExpanded ? 1.0 : 0.0
            self.detailsContentView.isHidden = !(self.isExpanded && self.hasCollapsibleDetails)
            self.reconcileSettledDrawerHeight(notifyParent: false)
            CATransaction.commit()
        }

        return DrawerTransitionPlan(delta: delta, applyInContext: apply, complete: complete)
    }

    func applySteadyExpandedState(_ expanded: Bool) {
        drawerAnimationToken &+= 1
        isAnimatingDrawer = false
        let targetExpanded = hasCollapsibleDetails && expanded
        isExpanded = targetExpanded
        updateExpandChevronVisuals()
        setHovered(false, animated: false)
        colorModeSection.setExpanded(false, animated: false)
        setMoreOptionsExpanded(false, animated: false)
        let targetHeight: CGFloat = targetExpanded ? measuredBaselineDetailsHeight() : 0
        detailsHeightConstraint.constant = targetHeight
        detailsContentView.alphaValue = targetExpanded ? 1.0 : 0.0
        detailsContentView.isHidden = !targetExpanded
        cardContainer.setActiveExpanded(targetExpanded, animated: false)
        resetInteractionStates()
    }

    func collapseNestedColorModeSilently() {
        var changed = false
        if colorModeSection.isExpanded {
            colorModeSection.setExpanded(false, animated: false)
            changed = true
        }
        if isMoreOptionsExpanded {
            setMoreOptionsExpanded(false, animated: false)
            changed = true
        }
        if changed {
            reconcileSettledDrawerHeight(notifyParent: false)
        }
    }

    func resetInteractionStates() {
        cardMoreButton.resetInteractionState()
        expandChevronButton.resetInteractionState()
        brightnessSlider.resetInteractionState()
        volumeSlider.resetInteractionState()
        inputPopUp.resetInteractionState()
        resolutionPopUp.resetInteractionState()
        refreshPopUp.resetInteractionState()
        moreOptionsDisclosure.resetInteractionState()
        rotationPopUp.resetInteractionState()
        setMainDisplayButton.resetInteractionState()
        nativeHiDPIButton.resetInteractionState()
        virtualHiDPIButton.resetInteractionState()
        colorProfilePopUp.resetInteractionState()
        colorModeSection.resetInteractionStates()
    }

    func reconcileHoverStates() {
        cardMoreButton.reconcileHoverWithPointer()
        expandChevronButton.reconcileHoverWithPointer()
        brightnessSlider.reconcileHoverWithPointer()
        volumeSlider.reconcileHoverWithPointer()
        inputPopUp.reconcileHoverWithPointer()
        resolutionPopUp.reconcileHoverWithPointer()
        refreshPopUp.reconcileHoverWithPointer()
        moreOptionsDisclosure.reconcileHoverWithPointer()
        rotationPopUp.reconcileHoverWithPointer()
        setMainDisplayButton.reconcileHoverWithPointer()
        nativeHiDPIButton.reconcileHoverWithPointer()
        virtualHiDPIButton.reconcileHoverWithPointer()
        colorProfilePopUp.reconcileHoverWithPointer()
        colorModeSection.reconcileHoverStates()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = cardTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        cardTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard foveaContainsEventLocation(event) else { return }
        onHoverChanged?(self, true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(self, false)
    }

    func showTransientMessage(_ message: String, isError: Bool = false) {
        statusHideWorkItem?.cancel()
        statusBannerLabel.stringValue = message
        statusBannerLabel.textColor = isError ? FoveaColor.statusWarning : .secondaryLabelColor
        let wasHidden = statusBannerContainer.isHidden
        statusBannerContainer.isHidden = false
        if wasHidden {
            onLayoutHeightMayHaveChanged?()
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.statusBannerContainer.isHidden = true
            self.onLayoutHeightMayHaveChanged?()
        }
        statusHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 5.0 : 3.8), execute: work)
    }

    private func buildUI() {
        translatesAutoresizingMaskIntoConstraints = false

        cardContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardContainer)

        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = FoveaGestalt.groupGap
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        cardContainer.addSubview(mainStack)

        NSLayoutConstraint.activate([
            cardContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardContainer.topAnchor.constraint(equalTo: topAnchor),
            cardContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            mainStack.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: FoveaGestalt.cardPadding),
            mainStack.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -FoveaGestalt.cardPadding),
            mainStack.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: FoveaGestalt.cardPadding),
            mainStack.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor, constant: -FoveaGestalt.cardPadding)
        ])

        buildHeaderRow()
        buildSlidersGroup()
        buildDetailsDrawer()
        buildStatusBanner()
    }

    private func buildHeaderRow() {
        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let headerTapArea = CardHeaderTapControl()
        headerTapArea.onActivate = { [weak self] in
            self?.handleHeaderToggleCollapse()
        }

        nameLabel.font = FoveaTypography.cardTitle
        nameLabel.textColor = .labelColor
        nameLabel.usesSingleLineMode = true
        nameLabel.cell?.wraps = false
        nameLabel.cell?.truncatesLastVisibleLine = true
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = FoveaTypography.cardSubtitle
        subtitleLabel.textColor = FoveaColor.subtleSubtitle
        subtitleLabel.usesSingleLineMode = true
        subtitleLabel.cell?.wraps = false
        subtitleLabel.cell?.truncatesLastVisibleLine = true
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        headerTapArea.addSubview(displayIconWell)
        headerTapArea.addSubview(nameLabel)
        headerTapArea.addSubview(spatialTagBadge)
        headerTapArea.addSubview(subtitleLabel)
        headerTapArea.addSubview(virtualBadge)

        let spatialTrailing = spatialTagBadge.trailingAnchor.constraint(lessThanOrEqualTo: headerTapArea.trailingAnchor)
        let virtualTrailing = virtualBadge.trailingAnchor.constraint(lessThanOrEqualTo: headerTapArea.trailingAnchor)
        spatialTagTrailingConstraint = spatialTrailing
        virtualBadgeTrailingConstraint = virtualTrailing

        NSLayoutConstraint.activate([
            displayIconWell.leadingAnchor.constraint(equalTo: headerTapArea.leadingAnchor),
            displayIconWell.centerYAnchor.constraint(equalTo: headerTapArea.centerYAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: displayIconWell.trailingAnchor, constant: FoveaSpace.x2),
            nameLabel.topAnchor.constraint(equalTo: headerTapArea.topAnchor, constant: 1),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerTapArea.trailingAnchor),

            spatialTagBadge.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: FoveaSpace.x1 + 2),
            spatialTagBadge.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),

            subtitleLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            subtitleLabel.bottomAnchor.constraint(equalTo: headerTapArea.bottomAnchor, constant: -1),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerTapArea.trailingAnchor),

            virtualBadge.leadingAnchor.constraint(equalTo: subtitleLabel.trailingAnchor, constant: FoveaSpace.x1 + 2),
            virtualBadge.centerYAnchor.constraint(equalTo: subtitleLabel.centerYAnchor)
        ])

        cardMoreButton.onClick = { [weak self] in
            self?.presentCardMoreMenu()
        }

        expandChevronButton.target = self
        expandChevronButton.action = #selector(handleHeaderToggleCollapse)

        let trailingActions = NSStackView(views: [cardMoreButton, expandChevronButton])
        trailingActions.orientation = .horizontal
        trailingActions.alignment = .centerY
        trailingActions.spacing = FoveaSpace.x1
        trailingActions.detachesHiddenViews = true
        trailingActions.translatesAutoresizingMaskIntoConstraints = false
        trailingActions.setHuggingPriority(.required, for: .horizontal)
        trailingActions.setContentHuggingPriority(.required, for: .horizontal)
        trailingActions.setContentCompressionResistancePriority(.required, for: .horizontal)

        headerRow.addSubview(headerTapArea)
        headerRow.addSubview(trailingActions)

        NSLayoutConstraint.activate([
            headerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),

            headerTapArea.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            headerTapArea.topAnchor.constraint(equalTo: headerRow.topAnchor),
            headerTapArea.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            headerTapArea.trailingAnchor.constraint(equalTo: trailingActions.leadingAnchor, constant: -FoveaGestalt.siblingGap),

            trailingActions.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            trailingActions.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor)
        ])

        mainStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func buildSlidersGroup() {
        slidersGroup.orientation = .vertical
        slidersGroup.alignment = .leading
        slidersGroup.spacing = FoveaSpace.x2
        slidersGroup.translatesAutoresizingMaskIntoConstraints = false

        let brightnessLabel = brightnessTitleLabel
        brightnessLabel.font = FoveaTypography.caption
        brightnessLabel.textColor = .secondaryLabelColor
        brightnessLabel.setContentHuggingPriority(.required, for: .horizontal)

        brightnessValueLabel.font = FoveaTypography.sliderValue
        brightnessValueLabel.textColor = .secondaryLabelColor
        brightnessValueLabel.alignment = .right
        brightnessValueLabel.usesSingleLineMode = true
        brightnessValueLabel.lineBreakMode = .byTruncatingTail
        brightnessValueLabel.maximumNumberOfLines = 1
        brightnessValueLabel.translatesAutoresizingMaskIntoConstraints = false
        brightnessValueLabel.setContentHuggingPriority(.required, for: .horizontal)
        brightnessValueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        brightnessModeBadge.isHidden = true

        let brightnessHeader = NSStackView(views: [brightnessLabel, NSView(), brightnessModeBadge, brightnessValueLabel])
        brightnessHeader.orientation = .horizontal
        brightnessHeader.alignment = .centerY
        brightnessHeader.spacing = FoveaGestalt.siblingGap
        brightnessHeader.detachesHiddenViews = true
        brightnessHeader.translatesAutoresizingMaskIntoConstraints = false

        brightnessSlider.symbolName = "sun.max.fill"
        brightnessSlider.prefersSmoothClick = true
        brightnessSlider.setAccessibilityLabel(FoveaL10n.tr("panel.card.brightness", default: "亮度"))
        brightnessSlider.toolTip = nil
        brightnessSlider.onValueChanged = { [weak self] sliderValue, isContinuous in
            guard let self, !self.isUpdatingControls else { return }
            self.handleBrightnessSliderInput(sliderValue, isContinuous: isContinuous, smooth: false)
        }
        brightnessSlider.onClickValueSelected = { [weak self] sliderValue in
            guard let self, !self.isUpdatingControls else { return }
            self.handleBrightnessSliderInput(sliderValue, isContinuous: false, smooth: true)
        }
        brightnessSlider.onDragStateChanged = { [weak self] dragging in
            guard let self else { return }
            self.brightnessValueLabel.textColor = dragging ? .labelColor : .secondaryLabelColor
            self.onSliderDragStateChanged?(self, dragging)
        }

        let brightnessBlock = NSStackView(views: [brightnessHeader, brightnessSlider])
        brightnessBlock.orientation = .vertical
        brightnessBlock.alignment = .leading
        brightnessBlock.spacing = FoveaSpace.x1
        brightnessBlock.translatesAutoresizingMaskIntoConstraints = false
        brightnessHeader.widthAnchor.constraint(equalTo: brightnessBlock.widthAnchor).isActive = true
        brightnessSlider.widthAnchor.constraint(equalTo: brightnessBlock.widthAnchor).isActive = true

        let volumeLabel = volumeTitleLabel
        volumeLabel.font = FoveaTypography.caption
        volumeLabel.textColor = .secondaryLabelColor
        volumeLabel.setContentHuggingPriority(.required, for: .horizontal)

        volumeValueLabel.font = FoveaTypography.sliderValue
        volumeValueLabel.textColor = .secondaryLabelColor
        volumeValueLabel.alignment = .right
        volumeValueLabel.usesSingleLineMode = true
        volumeValueLabel.lineBreakMode = .byTruncatingTail
        volumeValueLabel.maximumNumberOfLines = 1
        volumeValueLabel.translatesAutoresizingMaskIntoConstraints = false
        volumeValueLabel.setContentHuggingPriority(.required, for: .horizontal)
        volumeValueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let volumeHeader = NSStackView(views: [volumeLabel, NSView(), volumeValueLabel])
        volumeHeader.orientation = .horizontal
        volumeHeader.alignment = .centerY
        volumeHeader.spacing = FoveaGestalt.siblingGap
        volumeHeader.translatesAutoresizingMaskIntoConstraints = false

        volumeSlider.minimumValue = 0
        volumeSlider.maximumValue = 100
        volumeSlider.symbolName = "speaker.wave.2.fill"
        volumeSlider.setAccessibilityLabel(FoveaL10n.tr("panel.card.volume", default: "音量"))
        volumeSlider.toolTip = nil
        volumeSlider.onLeadingIconClick = { [weak self] in
            guard let self else { return }
            self.actions.onToggleMute(self.display)
        }
        volumeSlider.onValueChanged = { [weak self] sliderValue, isContinuous in
            guard let self, !self.isUpdatingControls else { return }
            let level = Int(sliderValue.rounded())
            self.updateVolumeSliderVisuals(volume: level, isMuted: level == 0)
            self.actions.onVolumeChanged(self.display, level, isContinuous)
        }
        volumeSlider.onDragStateChanged = { [weak self] dragging in
            guard let self else { return }
            self.volumeValueLabel.textColor = dragging ? .labelColor : .secondaryLabelColor
            self.onSliderDragStateChanged?(self, dragging)
        }

        volumeRowStack.orientation = .vertical
        volumeRowStack.alignment = .leading
        volumeRowStack.spacing = FoveaSpace.x1
        volumeRowStack.translatesAutoresizingMaskIntoConstraints = false
        volumeRowStack.addArrangedSubview(volumeHeader)
        volumeRowStack.addArrangedSubview(volumeSlider)
        volumeHeader.widthAnchor.constraint(equalTo: volumeRowStack.widthAnchor).isActive = true
        volumeSlider.widthAnchor.constraint(equalTo: volumeRowStack.widthAnchor).isActive = true

        slidersGroup.addArrangedSubview(brightnessBlock)
        slidersGroup.addArrangedSubview(volumeRowStack)
        brightnessBlock.widthAnchor.constraint(equalTo: slidersGroup.widthAnchor).isActive = true
        volumeRowStack.widthAnchor.constraint(equalTo: slidersGroup.widthAnchor).isActive = true

        mainStack.addArrangedSubview(slidersGroup)
        slidersGroup.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        mainStack.setCustomSpacing(0, after: slidersGroup)
    }

    private func buildDetailsDrawer() {
        detailsClipView.translatesAutoresizingMaskIntoConstraints = false
        detailsClipView.wantsLayer = true
        detailsClipView.clipsToBounds = true
        detailsClipView.layer?.masksToBounds = true
        detailsHeightConstraint = detailsClipView.heightAnchor.constraint(equalToConstant: 0)
        detailsHeightConstraint.isActive = true

        detailsContentView.orientation = .vertical
        detailsContentView.alignment = .leading
        detailsContentView.spacing = FoveaSpace.x2
        detailsContentView.edgeInsets = NSEdgeInsets(top: FoveaGestalt.groupGap, left: 0, bottom: 0, right: 0)
        detailsContentView.translatesAutoresizingMaskIntoConstraints = false
        detailsContentView.isHidden = true
        detailsClipView.addSubview(detailsContentView)

        NSLayoutConstraint.activate([
            detailsContentView.leadingAnchor.constraint(equalTo: detailsClipView.leadingAnchor),
            detailsContentView.trailingAnchor.constraint(equalTo: detailsClipView.trailingAnchor),
            detailsContentView.topAnchor.constraint(equalTo: detailsClipView.topAnchor)
        ])

        buildSettingsGroup(in: detailsContentView)

        mainStack.addArrangedSubview(detailsClipView)
        detailsClipView.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        mainStack.setCustomSpacing(0, after: detailsClipView)
    }

    private func configureInsetDivider(_ container: NSView) {
        container.translatesAutoresizingMaskIntoConstraints = false
        let line = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)
        container.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: FoveaSpace.x2),
            line.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -FoveaSpace.x2),
            line.topAnchor.constraint(equalTo: container.topAnchor),
            line.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    private func buildSettingsGroup(in container: NSStackView) {
        settingsGroupCard.translatesAutoresizingMaskIntoConstraints = false
        settingsGroupStack.orientation = .vertical
        settingsGroupStack.alignment = .leading
        settingsGroupStack.spacing = 0
        settingsGroupStack.detachesHiddenViews = true
        settingsGroupStack.translatesAutoresizingMaskIntoConstraints = false
        settingsGroupCard.addSubview(settingsTopDivider)
        settingsGroupCard.addSubview(settingsGroupStack)
        NSLayoutConstraint.activate([
            settingsTopDivider.leadingAnchor.constraint(equalTo: settingsGroupCard.leadingAnchor),
            settingsTopDivider.trailingAnchor.constraint(equalTo: settingsGroupCard.trailingAnchor),
            settingsTopDivider.topAnchor.constraint(equalTo: settingsGroupCard.topAnchor),

            settingsGroupStack.leadingAnchor.constraint(equalTo: settingsGroupCard.leadingAnchor),
            settingsGroupStack.trailingAnchor.constraint(equalTo: settingsGroupCard.trailingAnchor),
            settingsGroupStack.topAnchor.constraint(equalTo: settingsTopDivider.bottomAnchor, constant: FoveaSpace.x1),
            settingsGroupStack.bottomAnchor.constraint(equalTo: settingsGroupCard.bottomAnchor)
        ])

        let inputIcon = makeSettingRowIcon("cable.connector.horizontal", pointSize: 11.5)
        configureSettingRowTitleLabel(inputTitleLabel, text: FoveaL10n.tr("panel.card.input", default: "信号源"))
        let inputLabel = inputTitleLabel
        inputPopUp.onSelectTag = { [weak self] idx in
            self?.handleInputSourcePicked(tag: idx)
        }
        inputPopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        inputRowView.translatesAutoresizingMaskIntoConstraints = false
        inputRowView.addSubview(inputIcon)
        inputRowView.addSubview(inputLabel)
        inputRowView.addSubview(inputPopUp)
        NSLayoutConstraint.activate([
            inputRowView.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            inputIcon.leadingAnchor.constraint(equalTo: inputRowView.leadingAnchor, constant: FoveaSpace.x2),
            inputIcon.centerYAnchor.constraint(equalTo: inputRowView.centerYAnchor),
            inputLabel.leadingAnchor.constraint(equalTo: inputIcon.trailingAnchor, constant: FoveaGestalt.siblingGap),
            inputLabel.centerYAnchor.constraint(equalTo: inputRowView.centerYAnchor),
            inputPopUp.leadingAnchor.constraint(greaterThanOrEqualTo: inputLabel.trailingAnchor, constant: FoveaGestalt.siblingGap),
            inputPopUp.trailingAnchor.constraint(equalTo: inputRowView.trailingAnchor, constant: -FoveaSpace.x1),
            inputPopUp.centerYAnchor.constraint(equalTo: inputRowView.centerYAnchor)
        ])

        configureInsetDivider(dividerAfterInput)

        let resIcon = makeSettingRowIcon("aspectratio", pointSize: 12)
        configureSettingRowTitleLabel(resolutionTitleLabel, text: FoveaL10n.tr("panel.card.resolution", default: "分辨率"))
        let resLabel = resolutionTitleLabel
        resolutionPopUp.onSelectTag = { [weak self] idx in
            self?.handleResolutionPicked(tag: idx)
        }
        resolutionPopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        refreshPopUp.onSelectTag = { [weak self] idx in
            self?.handleRefreshRatePicked(tag: idx)
        }
        refreshPopUp.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let pickersStack = NSStackView(views: [resolutionPopUp, refreshDivider, refreshPopUp])
        pickersStack.orientation = .horizontal
        pickersStack.alignment = .centerY
        pickersStack.spacing = 2
        pickersStack.detachesHiddenViews = true
        pickersStack.translatesAutoresizingMaskIntoConstraints = false

        resolutionRowView.translatesAutoresizingMaskIntoConstraints = false
        resolutionRowView.addSubview(resIcon)
        resolutionRowView.addSubview(resLabel)
        resolutionRowView.addSubview(pickersStack)
        NSLayoutConstraint.activate([
            resolutionRowView.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            resIcon.leadingAnchor.constraint(equalTo: resolutionRowView.leadingAnchor, constant: FoveaSpace.x2),
            resIcon.centerYAnchor.constraint(equalTo: resolutionRowView.centerYAnchor),
            resLabel.leadingAnchor.constraint(equalTo: resIcon.trailingAnchor, constant: FoveaGestalt.siblingGap),
            resLabel.centerYAnchor.constraint(equalTo: resolutionRowView.centerYAnchor),
            pickersStack.leadingAnchor.constraint(greaterThanOrEqualTo: resLabel.trailingAnchor, constant: FoveaGestalt.siblingGap),
            pickersStack.trailingAnchor.constraint(equalTo: resolutionRowView.trailingAnchor, constant: -FoveaSpace.x1),
            pickersStack.centerYAnchor.constraint(equalTo: resolutionRowView.centerYAnchor)
        ])

        let scalingIcon = makeSettingRowIcon("arrow.up.left.and.arrow.down.right", pointSize: 10.5)
        configureSettingRowTitleLabel(scalingTitleLabel, text: FoveaL10n.tr("panel.card.scale", default: "缩放"))
        scalingSlider.setAccessibilityLabel(FoveaL10n.tr("panel.card.scale", default: "缩放"))
        scalingSlider.toolTip = nil
        scalingSlider.onDragStateChanged = { [weak self] dragging in
            guard let self else { return }
            self.isDraggingScalingSlider = dragging
            self.onSliderDragStateChanged?(self, dragging)
            self.updateScalingValueLabel(index: self.scalingSlider.selectedIndex, dragging: dragging)
        }
        scalingSlider.onIndexChanged = { [weak self] idx, isContinuous in
            guard let self else { return }
            self.updateScalingValueLabel(index: idx, dragging: isContinuous)
            if !isContinuous {
                self.commitScalingStop(at: idx)
            }
        }

        scalingValueLabel.font = FoveaTypography.inlineControlMono
        scalingValueLabel.textColor = .secondaryLabelColor
        scalingValueLabel.alignment = .right
        scalingValueLabel.usesSingleLineMode = true
        scalingValueLabel.lineBreakMode = .byTruncatingTail
        scalingValueLabel.maximumNumberOfLines = 1
        scalingValueLabel.translatesAutoresizingMaskIntoConstraints = false
        scalingValueLabel.setContentHuggingPriority(.required, for: .horizontal)
        scalingValueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        scalingSliderRowView.translatesAutoresizingMaskIntoConstraints = false
        scalingSliderRowView.isHidden = true
        scalingSliderRowView.addSubview(scalingIcon)
        scalingSliderRowView.addSubview(scalingTitleLabel)
        scalingSliderRowView.addSubview(scalingSlider)
        scalingSliderRowView.addSubview(scalingValueLabel)
        NSLayoutConstraint.activate([
            scalingSliderRowView.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            scalingIcon.leadingAnchor.constraint(equalTo: scalingSliderRowView.leadingAnchor, constant: FoveaSpace.x2),
            scalingIcon.centerYAnchor.constraint(equalTo: scalingSliderRowView.centerYAnchor),
            scalingTitleLabel.leadingAnchor.constraint(equalTo: scalingIcon.trailingAnchor, constant: FoveaGestalt.siblingGap),
            scalingTitleLabel.centerYAnchor.constraint(equalTo: scalingSliderRowView.centerYAnchor),
            scalingSlider.leadingAnchor.constraint(equalTo: scalingTitleLabel.trailingAnchor, constant: FoveaSpace.x3),
            scalingSlider.centerYAnchor.constraint(equalTo: scalingSliderRowView.centerYAnchor),
            scalingValueLabel.leadingAnchor.constraint(equalTo: scalingSlider.trailingAnchor, constant: FoveaSpace.x2),
            scalingValueLabel.trailingAnchor.constraint(equalTo: scalingSliderRowView.trailingAnchor, constant: -FoveaSpace.x2),
            scalingValueLabel.widthAnchor.constraint(equalToConstant: 36),
            scalingValueLabel.centerYAnchor.constraint(equalTo: scalingSliderRowView.centerYAnchor)
        ])

        configureInsetDivider(dividerAfterResolution)

        let orientIcon = makeSettingRowIcon("rotate.right", pointSize: 12)
        orientationTitleLabel.font = FoveaTypography.control
        orientationTitleLabel.textColor = .labelColor
        orientationTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        orientationTitleLabel.setContentHuggingPriority(.required, for: .horizontal)
        orientationTitleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        rotationPopUp.onSelectTag = { [weak self] degrees in
            guard let self, let rotation = DisplayRotation(rawValue: degrees) else { return }
            self.actions.onSelectRotation(self.display, rotation)
        }
        rotationPopUp.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        orientationRowView.translatesAutoresizingMaskIntoConstraints = false
        orientationRowView.isHidden = true
        orientationRowView.addSubview(orientIcon)
        orientationRowView.addSubview(orientationTitleLabel)
        orientationRowView.addSubview(rotationPopUp)
        NSLayoutConstraint.activate([
            orientationRowView.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            orientIcon.leadingAnchor.constraint(equalTo: orientationRowView.leadingAnchor, constant: FoveaSpace.x2),
            orientIcon.centerYAnchor.constraint(equalTo: orientationRowView.centerYAnchor),
            orientationTitleLabel.leadingAnchor.constraint(equalTo: orientIcon.trailingAnchor, constant: FoveaGestalt.siblingGap),
            orientationTitleLabel.centerYAnchor.constraint(equalTo: orientationRowView.centerYAnchor),
            rotationPopUp.leadingAnchor.constraint(greaterThanOrEqualTo: orientationTitleLabel.trailingAnchor, constant: FoveaGestalt.siblingGap),
            rotationPopUp.trailingAnchor.constraint(equalTo: orientationRowView.trailingAnchor, constant: -FoveaSpace.x1),
            rotationPopUp.centerYAnchor.constraint(equalTo: orientationRowView.centerYAnchor)
        ])

        configureInsetDivider(dividerAfterOrientation)

        let mainIcon = makeSettingRowIcon("star", pointSize: 12)
        configureSettingRowTitleLabel(mainDisplayTitleLabel, text: FoveaL10n.tr("panel.card.main_display", default: "主显示器"))
        let mainLabel = mainDisplayTitleLabel
        setMainDisplayButton.toolTip = nil
        setMainDisplayButton.onClick = { [weak self] in
            guard let self else { return }
            self.actions.onSetAsMainDisplay(self.display)
        }

        mainDisplayRowView.translatesAutoresizingMaskIntoConstraints = false
        mainDisplayRowView.isHidden = true
        mainDisplayRowView.addSubview(mainIcon)
        mainDisplayRowView.addSubview(mainLabel)
        mainDisplayRowView.addSubview(setMainDisplayButton)
        NSLayoutConstraint.activate([
            mainDisplayRowView.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            mainIcon.leadingAnchor.constraint(equalTo: mainDisplayRowView.leadingAnchor, constant: FoveaSpace.x2),
            mainIcon.centerYAnchor.constraint(equalTo: mainDisplayRowView.centerYAnchor),
            mainLabel.leadingAnchor.constraint(equalTo: mainIcon.trailingAnchor, constant: FoveaGestalt.siblingGap),
            mainLabel.centerYAnchor.constraint(equalTo: mainDisplayRowView.centerYAnchor),
            setMainDisplayButton.leadingAnchor.constraint(greaterThanOrEqualTo: mainLabel.trailingAnchor, constant: FoveaGestalt.siblingGap),
            setMainDisplayButton.trailingAnchor.constraint(equalTo: mainDisplayRowView.trailingAnchor, constant: -FoveaSpace.x1),
            setMainDisplayButton.centerYAnchor.constraint(equalTo: mainDisplayRowView.centerYAnchor)
        ])

        configureInsetDivider(dividerAfterMainDisplay)

        let notchIcon = makeSettingRowIcon("macbook.gen2", pointSize: 12)
        configureSettingRowTitleLabel(notchTitleLabel, text: FoveaL10n.tr("panel.card.hide_notch", default: "隐藏刘海"))
        let notchLabel = notchTitleLabel
        notchSwitch.controlSize = .small
        notchSwitch.target = self
        notchSwitch.action = #selector(handleHideNotchToggled(_:))
        notchSwitch.translatesAutoresizingMaskIntoConstraints = false
        notchSwitch.setAccessibilityLabel(FoveaL10n.tr("panel.card.hide_notch", default: "隐藏刘海"))

        notchRowView.translatesAutoresizingMaskIntoConstraints = false
        notchRowView.isHidden = true
        notchRowView.toolTip = nil
        notchRowView.addSubview(notchIcon)
        notchRowView.addSubview(notchLabel)
        notchRowView.addSubview(notchSwitch)
        NSLayoutConstraint.activate([
            notchRowView.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            notchIcon.leadingAnchor.constraint(equalTo: notchRowView.leadingAnchor, constant: FoveaSpace.x2),
            notchIcon.centerYAnchor.constraint(equalTo: notchRowView.centerYAnchor),
            notchLabel.leadingAnchor.constraint(equalTo: notchIcon.trailingAnchor, constant: FoveaGestalt.siblingGap),
            notchLabel.centerYAnchor.constraint(equalTo: notchRowView.centerYAnchor),
            notchSwitch.trailingAnchor.constraint(equalTo: notchRowView.trailingAnchor, constant: -FoveaSpace.x2),
            notchSwitch.centerYAnchor.constraint(equalTo: notchRowView.centerYAnchor)
        ])

        configureInsetDivider(dividerAfterNotch)

        let hidpiIcon = makeSettingRowIcon("sparkles", pointSize: 12)
        configureSettingRowTitleLabel(hidpiTitleLabel, text: FoveaL10n.tr("panel.card.hidpi", default: "HiDPI"))
        let hidpiLabel = hidpiTitleLabel

        nativeHiDPIButton.toolTip = FoveaL10n.tr("panel.card.hidpi_inject_tooltip", default: "写入系统 Display Override 配置 (需管理员授权)")
        nativeHiDPIButton.onClick = { [weak self] in
            self?.handleNativeHiDPIClicked()
        }

        virtualHiDPIButton.toolTip = FoveaL10n.tr("panel.card.virtual_mirror_tooltip", default: "创建虚拟 HiDPI 镜像，免重启生效")
        virtualHiDPIButton.onClick = { [weak self] in
            self?.handleVirtualHiDPIClicked()
        }

        let hidpiControlsStack = NSStackView(views: [nativeHiDPIButton, virtualHiDPIButton])
        hidpiControlsStack.orientation = .horizontal
        hidpiControlsStack.alignment = .centerY
        hidpiControlsStack.spacing = FoveaGestalt.siblingGap
        hidpiControlsStack.translatesAutoresizingMaskIntoConstraints = false

        hidpiRowView.translatesAutoresizingMaskIntoConstraints = false
        hidpiRowView.addSubview(hidpiIcon)
        hidpiRowView.addSubview(hidpiLabel)
        hidpiRowView.addSubview(hidpiControlsStack)
        NSLayoutConstraint.activate([
            hidpiRowView.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            hidpiIcon.leadingAnchor.constraint(equalTo: hidpiRowView.leadingAnchor, constant: FoveaSpace.x2),
            hidpiIcon.centerYAnchor.constraint(equalTo: hidpiRowView.centerYAnchor),
            hidpiLabel.leadingAnchor.constraint(equalTo: hidpiIcon.trailingAnchor, constant: FoveaGestalt.siblingGap),
            hidpiLabel.centerYAnchor.constraint(equalTo: hidpiRowView.centerYAnchor),
            hidpiControlsStack.leadingAnchor.constraint(greaterThanOrEqualTo: hidpiLabel.trailingAnchor, constant: FoveaGestalt.siblingGap),
            hidpiControlsStack.trailingAnchor.constraint(equalTo: hidpiRowView.trailingAnchor, constant: -FoveaSpace.x1),
            hidpiControlsStack.centerYAnchor.constraint(equalTo: hidpiRowView.centerYAnchor)
        ])

        configureInsetDivider(dividerAfterHiDPI)

        let hdrIcon = makeSettingRowIcon("sun.max.circle", pointSize: 12)
        let hdrLabel = makeSettingRowTitle("HDR")
        hdrSwitch.controlSize = .small
        hdrSwitch.target = self
        hdrSwitch.action = #selector(handleHDRSwitchToggled(_:))
        hdrSwitch.translatesAutoresizingMaskIntoConstraints = false
        hdrSwitch.setAccessibilityLabel("HDR")

        hdrRowView.translatesAutoresizingMaskIntoConstraints = false
        hdrRowView.isHidden = true
        hdrRowView.toolTip = nil
        hdrRowView.addSubview(hdrIcon)
        hdrRowView.addSubview(hdrLabel)
        hdrRowView.addSubview(hdrSwitch)
        NSLayoutConstraint.activate([
            hdrRowView.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            hdrIcon.leadingAnchor.constraint(equalTo: hdrRowView.leadingAnchor, constant: FoveaSpace.x2),
            hdrIcon.centerYAnchor.constraint(equalTo: hdrRowView.centerYAnchor),
            hdrLabel.leadingAnchor.constraint(equalTo: hdrIcon.trailingAnchor, constant: FoveaGestalt.siblingGap),
            hdrLabel.centerYAnchor.constraint(equalTo: hdrRowView.centerYAnchor),
            hdrSwitch.trailingAnchor.constraint(equalTo: hdrRowView.trailingAnchor, constant: -FoveaSpace.x2),
            hdrSwitch.centerYAnchor.constraint(equalTo: hdrRowView.centerYAnchor)
        ])

        configureInsetDivider(dividerAfterHDR)

        let boostIcon = makeSettingRowIcon("sun.max.fill", pointSize: 12)
        configureSettingRowTitleLabel(extraBrightnessTitleLabel, text: FoveaL10n.tr("panel.card.edr", default: "超亮模式 (EDR)"))
        let boostLabel = extraBrightnessTitleLabel
        extraBrightnessSwitch.controlSize = .small
        extraBrightnessSwitch.target = self
        extraBrightnessSwitch.action = #selector(handleExtraBrightnessToggled(_:))
        extraBrightnessSwitch.translatesAutoresizingMaskIntoConstraints = false
        extraBrightnessSwitch.setAccessibilityLabel(FoveaL10n.tr("panel.card.edr", default: "超亮模式 (EDR)"))

        extraBrightnessRowView.translatesAutoresizingMaskIntoConstraints = false
        extraBrightnessRowView.isHidden = true
        extraBrightnessRowView.toolTip = FoveaL10n.tr("panel.card.edr_tooltip", default: "突破 SDR 100% 亮度上限")
        extraBrightnessRowView.addSubview(boostIcon)
        extraBrightnessRowView.addSubview(boostLabel)
        extraBrightnessRowView.addSubview(extraBrightnessSwitch)
        NSLayoutConstraint.activate([
            extraBrightnessRowView.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            boostIcon.leadingAnchor.constraint(equalTo: extraBrightnessRowView.leadingAnchor, constant: FoveaSpace.x2),
            boostIcon.centerYAnchor.constraint(equalTo: extraBrightnessRowView.centerYAnchor),
            boostLabel.leadingAnchor.constraint(equalTo: boostIcon.trailingAnchor, constant: FoveaGestalt.siblingGap),
            boostLabel.centerYAnchor.constraint(equalTo: extraBrightnessRowView.centerYAnchor),
            extraBrightnessSwitch.trailingAnchor.constraint(equalTo: extraBrightnessRowView.trailingAnchor, constant: -FoveaSpace.x2),
            extraBrightnessSwitch.centerYAnchor.constraint(equalTo: extraBrightnessRowView.centerYAnchor)
        ])

        configureInsetDivider(dividerAfterExtraBrightness)

        let profileIcon = makeSettingRowIcon("paintpalette", pointSize: 12)
        colorProfileTitleLabel.font = FoveaTypography.control
        colorProfileTitleLabel.textColor = .labelColor
        colorProfileTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        colorProfileTitleLabel.setContentHuggingPriority(.required, for: .horizontal)
        colorProfileTitleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        colorProfilePopUp.onSelectTag = { [weak self] tag in
            self?.handleColorProfilePicked(tag: tag)
        }
        colorProfilePopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        colorProfileRowView.translatesAutoresizingMaskIntoConstraints = false
        colorProfileRowView.isHidden = true
        colorProfileRowView.addSubview(profileIcon)
        colorProfileRowView.addSubview(colorProfileTitleLabel)
        colorProfileRowView.addSubview(colorProfilePopUp)
        NSLayoutConstraint.activate([
            colorProfileRowView.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            profileIcon.leadingAnchor.constraint(equalTo: colorProfileRowView.leadingAnchor, constant: FoveaSpace.x2),
            profileIcon.centerYAnchor.constraint(equalTo: colorProfileRowView.centerYAnchor),
            colorProfileTitleLabel.leadingAnchor.constraint(equalTo: profileIcon.trailingAnchor, constant: FoveaGestalt.siblingGap),
            colorProfileTitleLabel.centerYAnchor.constraint(equalTo: colorProfileRowView.centerYAnchor),
            colorProfilePopUp.leadingAnchor.constraint(greaterThanOrEqualTo: colorProfileTitleLabel.trailingAnchor, constant: FoveaGestalt.siblingGap),
            colorProfilePopUp.trailingAnchor.constraint(equalTo: colorProfileRowView.trailingAnchor, constant: -FoveaSpace.x1),
            colorProfilePopUp.centerYAnchor.constraint(equalTo: colorProfileRowView.centerYAnchor)
        ])

        configureInsetDivider(dividerAfterColorProfile)
        configureColorModeSection()
        configureInsetDivider(dividerBeforeMoreOptions)

        moreOptionsDisclosure.onToggle = { [weak self] in
            guard let self else { return }
            self.setMoreOptionsExpanded(!self.isMoreOptionsExpanded, animated: true)
        }

        moreOptionsClipView.translatesAutoresizingMaskIntoConstraints = false
        moreOptionsClipView.wantsLayer = true
        moreOptionsClipView.clipsToBounds = true
        moreOptionsClipView.layer?.masksToBounds = true
        moreOptionsHeightConstraint = moreOptionsClipView.heightAnchor.constraint(equalToConstant: 0)
        moreOptionsHeightConstraint.isActive = true

        moreOptionsStack.orientation = .vertical
        moreOptionsStack.alignment = .leading
        moreOptionsStack.spacing = 0
        moreOptionsStack.detachesHiddenViews = true
        moreOptionsStack.translatesAutoresizingMaskIntoConstraints = false
        moreOptionsStack.isHidden = true
        moreOptionsClipView.addSubview(moreOptionsStack)
        NSLayoutConstraint.activate([
            moreOptionsStack.leadingAnchor.constraint(equalTo: moreOptionsClipView.leadingAnchor),
            moreOptionsStack.trailingAnchor.constraint(equalTo: moreOptionsClipView.trailingAnchor),
            moreOptionsStack.topAnchor.constraint(equalTo: moreOptionsClipView.topAnchor)
        ])

        let moreOptionsTopDivider = NSView()
        configureInsetDivider(moreOptionsTopDivider)

        for item in [
            moreOptionsTopDivider,
            orientationRowView,
            dividerAfterOrientation,
            mainDisplayRowView,
            dividerAfterMainDisplay,
            hidpiRowView,
            dividerAfterHiDPI,
            colorProfileRowView,
            dividerAfterColorProfile,
            colorModeSection
        ] {
            moreOptionsStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: moreOptionsStack.widthAnchor).isActive = true
        }

        for item in [
            inputRowView,
            dividerAfterInput,
            resolutionRowView,
            scalingSliderRowView,
            dividerAfterResolution,
            hdrRowView,
            dividerAfterHDR,
            extraBrightnessRowView,
            dividerAfterExtraBrightness,
            notchRowView,
            dividerBeforeMoreOptions,
            moreOptionsDisclosure,
            moreOptionsClipView
        ] {
            settingsGroupStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: settingsGroupStack.widthAnchor).isActive = true
        }

        container.addArrangedSubview(settingsGroupCard)
        settingsGroupCard.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
    }

    private func measuredMoreOptionsHeight() -> CGFloat {
        moreOptionsClipView.layoutSubtreeIfNeeded()
        moreOptionsStack.layoutSubtreeIfNeeded()
        return ceil(moreOptionsStack.fittingSize.height)
    }

    private func setMoreOptionsExpanded(_ expanded: Bool, animated: Bool) {
        if !animated {
            moreOptionsAnimationToken &+= 1
            isAnimatingMoreOptions = false
            let shouldExpand = expanded && !moreOptionsDisclosure.isHidden
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if shouldExpand && moreOptionsStack.isHidden {
                moreOptionsStack.isHidden = false
                moreOptionsClipView.layoutSubtreeIfNeeded()
            }
            isMoreOptionsExpanded = shouldExpand
            if !shouldExpand {
                colorModeSection.setExpanded(false, animated: false)
            }
            moreOptionsHeightConstraint.constant = shouldExpand ? measuredMoreOptionsHeight() : 0
            moreOptionsStack.alphaValue = shouldExpand ? 1.0 : 0.0
            moreOptionsStack.isHidden = !shouldExpand
            CATransaction.commit()
            moreOptionsDisclosure.setExpanded(shouldExpand, animated: false)
            return
        }

        guard isMoreOptionsExpanded != expanded, !moreOptionsDisclosure.isHidden else { return }

        if expanded && moreOptionsStack.isHidden {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            moreOptionsStack.alphaValue = 0.0
            moreOptionsStack.isHidden = false
            moreOptionsClipView.layoutSubtreeIfNeeded()
            CATransaction.commit()
        }

        let targetMoreH: CGFloat = expanded ? measuredMoreOptionsHeight() : 0
        let delta = targetMoreH - moreOptionsHeightConstraint.constant
        moreOptionsAnimationToken &+= 1
        let moreToken = moreOptionsAnimationToken

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            setMoreOptionsExpanded(expanded, animated: false)
            reconcileSettledDrawerHeight(notifyParent: true)
            return
        }

        let targetDetailsHeight = max(0, detailsHeightConstraint.constant + delta)
        drawerAnimationToken &+= 1
        let cardToken = drawerAnimationToken

        let applyCombined: () -> Void = { [weak self] in
            guard let self, self.moreOptionsAnimationToken == moreToken, self.drawerAnimationToken == cardToken else { return }
            self.isMoreOptionsExpanded = expanded
            self.isAnimatingMoreOptions = true
            self.isAnimatingDrawer = true
            self.moreOptionsHeightConstraint.animator().constant = targetMoreH
            self.moreOptionsStack.animator().alphaValue = expanded ? 1.0 : 0.0
            self.moreOptionsDisclosure.setExpanded(expanded, animated: true)
            self.detailsHeightConstraint.animator().constant = targetDetailsHeight
        }
        let finishCombined: () -> Void = { [weak self] in
            guard let self, self.moreOptionsAnimationToken == moreToken, self.drawerAnimationToken == cardToken else { return }
            self.isAnimatingMoreOptions = false
            self.isAnimatingDrawer = false
            if !self.isMoreOptionsExpanded {
                self.colorModeSection.setExpanded(false, animated: false)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if self.isMoreOptionsExpanded {
                self.moreOptionsHeightConstraint.constant = self.measuredMoreOptionsHeight()
                self.moreOptionsStack.alphaValue = 1.0
                self.moreOptionsStack.isHidden = false
            } else {
                self.moreOptionsHeightConstraint.constant = 0
                self.moreOptionsStack.alphaValue = 0.0
                self.moreOptionsStack.isHidden = true
            }
            self.reconcileSettledDrawerHeight(notifyParent: false)
            CATransaction.commit()
        }

        if let coordinator = onNestedAnimationRequested {
            coordinator(self, delta, FoveaMotion.cardExpandDuration, applyCombined, finishCombined)
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = FoveaMotion.cardExpandDuration
                ctx.timingFunction = FoveaMotion.silkyDeceleration
                ctx.allowsImplicitAnimation = false
                applyCombined()
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    finishCombined()
                    self?.onLayoutHeightMayHaveChanged?()
                }
            })
        }
    }

    private func configureColorModeSection() {
        colorModeSection.isHidden = true

        colorModeSection.onSelectColorMode = { [weak self] mode in
            guard let self else { return }
            self.actions.onSelectColorMode(self.display, mode)
        }
        colorModeSection.onToggleProtection = { [weak self] enabled in
            guard let self else { return }
            self.actions.onToggleColorModeProtection(self.display, enabled)
        }
        colorModeSection.onResetColorModeToAuto = { [weak self] in
            guard let self else { return }
            self.actions.onResetColorModeToAuto(self.display)
        }
        colorModeSection.onToggleGPUDithering = { [weak self] enabled in
            guard let self else { return }
            self.actions.onToggleGPUDithering(self.display, enabled)
        }
        colorModeSection.onLayoutHeightChanged = { [weak self] in
            self?.reconcileSettledDrawerHeight(notifyParent: true)
        }
        colorModeSection.onExpansionAnimationRequested = { [weak self] delta, duration, applyColorMode, finishColorMode in
            guard let self else { return }
            guard self.isExpanded else {
                applyColorMode()
                finishColorMode()
                return
            }
            let targetDetailsHeight = max(0, self.detailsHeightConstraint.constant + delta)
            let targetMoreHeight = max(0, self.moreOptionsHeightConstraint.constant + delta)
            let shouldUpdateMore = self.isMoreOptionsExpanded && !self.moreOptionsClipView.isHidden
            self.drawerAnimationToken &+= 1
            let cardToken = self.drawerAnimationToken
            let applyCombined: () -> Void = { [weak self] in
                guard let self, self.drawerAnimationToken == cardToken else { return }
                self.isAnimatingDrawer = true
                applyColorMode()
                if shouldUpdateMore {
                    self.moreOptionsHeightConstraint.animator().constant = targetMoreHeight
                }
                self.detailsHeightConstraint.animator().constant = targetDetailsHeight
            }
            let finishCombined: () -> Void = { [weak self] in
                guard let self, self.drawerAnimationToken == cardToken else { return }
                finishColorMode()
                self.isAnimatingDrawer = false
                if self.isMoreOptionsExpanded && !self.moreOptionsClipView.isHidden {
                    self.moreOptionsHeightConstraint.constant = self.measuredMoreOptionsHeight()
                }
                self.reconcileSettledDrawerHeight(notifyParent: false)
            }
            if let coordinator = self.onNestedAnimationRequested {
                coordinator(self, delta, duration, applyCombined, finishCombined)
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = duration
                    ctx.timingFunction = FoveaMotion.silkyDeceleration
                    ctx.allowsImplicitAnimation = false
                    applyCombined()
                }, completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        finishCombined()
                        self?.onLayoutHeightMayHaveChanged?()
                    }
                })
            }
        }
    }

    private func buildStatusBanner() {
        statusBannerContainer.translatesAutoresizingMaskIntoConstraints = false
        statusBannerContainer.isHidden = true

        statusBannerLabel.font = FoveaTypography.caption
        statusBannerLabel.textColor = .secondaryLabelColor
        statusBannerLabel.maximumNumberOfLines = 2
        statusBannerLabel.translatesAutoresizingMaskIntoConstraints = false

        statusBannerContainer.addSubview(statusBannerLabel)
        NSLayoutConstraint.activate([
            statusBannerLabel.leadingAnchor.constraint(equalTo: statusBannerContainer.leadingAnchor, constant: FoveaGestalt.atomicGap),
            statusBannerLabel.trailingAnchor.constraint(equalTo: statusBannerContainer.trailingAnchor, constant: -FoveaGestalt.atomicGap),
            statusBannerLabel.topAnchor.constraint(equalTo: statusBannerContainer.topAnchor, constant: FoveaGestalt.siblingGap),
            statusBannerLabel.bottomAnchor.constraint(equalTo: statusBannerContainer.bottomAnchor)
        ])

        mainStack.addArrangedSubview(statusBannerContainer)
        statusBannerContainer.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func makeSettingRowIcon(_ symbolName: String, pointSize: CGFloat) -> NSImageView {
        let icon = NSImageView()
        icon.image = foveaCenteredSymbolImage(symbolName, pointSize: pointSize, weight: .medium, boxSize: 15)
        icon.imageScaling = .scaleNone
        icon.contentTintColor = FoveaColor.subtleIcon
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15)
        ])
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        return icon
    }

    private func configureSettingRowTitleLabel(_ label: NSTextField, text: String) {
        label.stringValue = text
        label.font = FoveaTypography.control
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private func makeSettingRowTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        configureSettingRowTitleLabel(label, text: text)
        return label
    }

    private func syncLocalizedStaticLabels() {
        brightnessTitleLabel.stringValue = FoveaL10n.tr("panel.card.brightness", default: "亮度")
        volumeTitleLabel.stringValue = FoveaL10n.tr("panel.card.volume", default: "音量")
        inputTitleLabel.stringValue = FoveaL10n.tr("panel.card.input", default: "信号源")
        resolutionTitleLabel.stringValue = FoveaL10n.tr("panel.card.resolution", default: "分辨率")
        scalingTitleLabel.stringValue = FoveaL10n.tr("panel.card.scale", default: "缩放")
        orientationTitleLabel.stringValue = FoveaL10n.tr("panel.card.orientation", default: "方向")
        mainDisplayTitleLabel.stringValue = FoveaL10n.tr("panel.card.main_display", default: "主显示器")
        setMainDisplayButton.configure(title: FoveaL10n.tr("panel.card.set_main", default: "设为主屏"), symbolName: nil, active: false, accent: .controlAccentColor)
        notchTitleLabel.stringValue = FoveaL10n.tr("panel.card.hide_notch", default: "隐藏刘海")
        hidpiTitleLabel.stringValue = FoveaL10n.tr("panel.card.hidpi", default: "HiDPI")
        extraBrightnessTitleLabel.stringValue = FoveaL10n.tr("panel.card.edr", default: "超亮模式 (EDR)")
        extraBrightnessRowView.toolTip = FoveaL10n.tr("panel.card.edr_tooltip", default: "突破 SDR 100% 亮度上限")
        virtualBadge.set(text: FoveaL10n.tr("panel.card.virtual_mirror", default: "虚拟镜像"), style: .indigo)
        moreOptionsDisclosure.refreshLocalization()
    }

    func syncUI(from info: DisplayInfo) {
        isUpdatingControls = true
        defer { isUpdatingControls = false }

        let oldVisibilitySignature = visibilitySignature()
        syncLocalizedStaticLabels()

        let iconName: String
        if info.isBuiltin {
            iconName = "laptopcomputer"
        } else if info.isVirtualHiDPIMirrorActive {
            iconName = "display.2"
        } else {
            iconName = "display"
        }
        displayIconWell.setSymbol(iconName, accessibilityDescription: info.name)
        nameLabel.stringValue = info.name

        if let mode = info.currentMode {
            var parts = [mode.displayLabel]
            let compactRefresh = mode.refreshLabel.replacingOccurrences(of: " Hz", with: "Hz")
            if !compactRefresh.isEmpty {
                parts.append(compactRefresh)
            }
            if mode.isHiDPI && !info.isVirtualHiDPIMirrorActive {
                parts.append("HiDPI")
            }
            if let effective = settings.effectiveMaxNits(for: info) {
                parts.append("\(Int(effective.nits.rounded())) nit")
            }
            subtitleLabel.stringValue = parts.joined(separator: "\u{2009}·\u{2009}")
        } else if info.nativeWidth > 0 && info.nativeHeight > 0 {
            if let effective = settings.effectiveMaxNits(for: info) {
                subtitleLabel.stringValue = "\(info.nativeWidth)×\(info.nativeHeight)\u{2009}·\u{2009}\(Int(effective.nits.rounded())) nit"
            } else {
                subtitleLabel.stringValue = "\(info.nativeWidth)×\(info.nativeHeight)"
            }
        } else {
            subtitleLabel.stringValue = info.isBuiltin
                ? FoveaL10n.tr("panel.card.builtin_display", default: "内置显示器")
                : FoveaL10n.tr("panel.card.external_display", default: "外接显示器")
        }
        subtitleLabel.toolTip = subtitleLabel.stringValue

        let physicalCount = DisplayManager.shared.displays.filter { !$0.isVirtual }.count
        updateHeaderRoleHighlight(from: info)
        let showVirtualBadge = info.isVirtualHiDPIMirrorActive
        virtualBadge.isHidden = !showVirtualBadge
        virtualBadgeTrailingConstraint?.isActive = showVirtualBadge
        cardContainer.isHighlightedBorder = info.isVirtualHiDPIMirrorActive
        cardMoreButton.isHidden = info.isVirtual

        syncBrightnessControls(from: info)

        let shouldShowVolume = !info.volumeDisabled && (info.volumeSupported || info.volumeForced)
        volumeRowStack.isHidden = !shouldShowVolume
        if shouldShowVolume {
            volumeSlider.setExternalValue(Double(info.volume))
            if !volumeSlider.isUserInteracting {
                updateVolumeSliderVisuals(volume: info.volume, isMuted: info.isMuted)
            }
        }

        let shouldShowInputs = !info.isBuiltin
            && !info.isVirtual
            && !info.ddcDisabledByUser
            && (info.ddcSupported || info.currentInputSource != nil)
        inputRowView.isHidden = !shouldShowInputs
        if shouldShowInputs {
            syncInputSources(from: info)
        }

        let hasModes = !info.availableModes.isEmpty || (info.isVirtualHiDPIMirrorActive && info.currentMode != nil)
        resolutionRowView.isHidden = !hasModes
        if hasModes {
            syncResolutionPopUps(from: info)
        }

        let canRotate = ResolutionService.shared.canRotate(info)
        let canSetMain = !info.isVirtual && !info.isMain && physicalCount > 1
        let showOrientationRow = canRotate
        orientationRowView.isHidden = !showOrientationRow
        if showOrientationRow {
            orientationTitleLabel.stringValue = FoveaL10n.tr("panel.card.orientation", default: "方向")
            syncRotationPopUp(from: info)
        }
        let showMainDisplayRow = canSetMain
        mainDisplayRowView.isHidden = !showMainDisplayRow

        let showNotchRow = NotchModeService.hasNotch(info)
        notchRowView.isHidden = !showNotchRow
        if showNotchRow {
            notchSwitch.state = NotchModeService.isNotchHidden(info) ? .on : .off
        }

        let showHiDPIStrip = !info.isBuiltin && !info.isVirtual
        hidpiRowView.isHidden = !showHiDPIStrip
        if showHiDPIStrip {
            syncHiDPIActionButtons(from: info)
        }

        let showHDRRow = info.hdrSupported && !info.isBuiltin && !info.isVirtual
        hdrRowView.isHidden = !showHDRRow
        if showHDRRow {
            hdrSwitch.state = info.isHDREnabled ? .on : .off
        }

        let showBoostRow = info.extraBrightnessEligible && !info.isVirtual
        extraBrightnessRowView.isHidden = !showBoostRow
        if showBoostRow {
            extraBrightnessSwitch.state = info.isExtraBrightnessEnabled ? .on : .off
        }

        let showColorProfileRow = !info.isVirtual
            && (!info.availableReferencePresets.isEmpty || !info.availableColorProfiles.isEmpty)
        colorProfileRowView.isHidden = !showColorProfileRow
        if showColorProfileRow {
            syncColorProfilePopUp(from: info)
        }

        let hasColorSection = (info.colorModeSnapshot != nil || info.gpuDitheringEnabled != nil)
        colorModeSection.isHidden = !hasColorSection
        if hasColorSection {
            colorModeSection.update(from: info)
        }

        let hasPrimaryRows = shouldShowInputs || hasModes || showHDRRow || showBoostRow || showNotchRow
        let hasSecondaryRows = showOrientationRow || showMainDisplayRow || showHiDPIStrip || showColorProfileRow || hasColorSection

        let hasAfterInput = hasModes || showHDRRow || showBoostRow || showNotchRow
        let hasAfterResolution = showHDRRow || showBoostRow || showNotchRow
        let hasAfterHDR = showBoostRow || showNotchRow
        let hasAfterBoost = showNotchRow

        dividerAfterInput.isHidden = !(shouldShowInputs && hasAfterInput)
        dividerAfterResolution.isHidden = !(hasModes && hasAfterResolution)
        dividerAfterHDR.isHidden = !(showHDRRow && hasAfterHDR)
        dividerAfterExtraBrightness.isHidden = !(showBoostRow && hasAfterBoost)
        dividerAfterNotch.isHidden = true

        let hasAfterOrientation = showMainDisplayRow || showHiDPIStrip || showColorProfileRow || hasColorSection
        let hasAfterMainDisplay = showHiDPIStrip || showColorProfileRow || hasColorSection
        let hasAfterHiDPI = showColorProfileRow || hasColorSection

        dividerAfterOrientation.isHidden = !(showOrientationRow && hasAfterOrientation)
        dividerAfterMainDisplay.isHidden = !(showMainDisplayRow && hasAfterMainDisplay)
        dividerAfterHiDPI.isHidden = !(showHiDPIStrip && hasAfterHiDPI)
        dividerAfterColorProfile.isHidden = !(showColorProfileRow && hasColorSection)

        dividerBeforeMoreOptions.isHidden = !(hasPrimaryRows && hasSecondaryRows)
        moreOptionsDisclosure.isHidden = !hasSecondaryRows
        moreOptionsClipView.isHidden = !hasSecondaryRows
        if !hasSecondaryRows {
            isMoreOptionsExpanded = false
            moreOptionsHeightConstraint.constant = 0
            moreOptionsStack.isHidden = true
        } else if isMoreOptionsExpanded && !isAnimatingMoreOptions {
            moreOptionsHeightConstraint.constant = measuredMoreOptionsHeight()
            moreOptionsStack.isHidden = false
            moreOptionsStack.alphaValue = 1.0
        }

        hasCollapsibleDetails = hasPrimaryRows || hasSecondaryRows
        expandChevronButton.isHidden = !hasCollapsibleDetails
        updateExpandChevronVisuals()
        settingsGroupCard.isHidden = !hasCollapsibleDetails

        detailsContentView.edgeInsets = NSEdgeInsets(
            top: FoveaGestalt.groupGap,
            left: 0,
            bottom: 0,
            right: 0
        )
        detailsClipView.isHidden = !hasCollapsibleDetails

        if !hasCollapsibleDetails {
            drawerAnimationToken &+= 1
            isAnimatingDrawer = false
            isExpanded = false
            detailsHeightConstraint.constant = 0
            detailsContentView.isHidden = true
            cardContainer.setActiveExpanded(false, animated: false)
        }

        if !isAnimatingDrawer {
            let heightChanged = reconcileSettledDrawerHeight(notifyParent: false)
            if heightChanged || visibilitySignature() != oldVisibilitySignature {
                onLayoutHeightMayHaveChanged?()
            }
        }
    }

    @discardableResult
    private func reconcileSettledDrawerHeight(notifyParent: Bool) -> Bool {
        guard !isAnimatingDrawer else { return false }
        var moreChanged = false
        if !moreOptionsClipView.isHidden && !isAnimatingMoreOptions {
            let targetMore: CGFloat = isMoreOptionsExpanded ? measuredMoreOptionsHeight() : 0
            if abs(moreOptionsHeightConstraint.constant - targetMore) > 0.5 {
                moreOptionsHeightConstraint.constant = targetMore
                moreChanged = true
            }
        }
        let shouldShow = isExpanded && hasCollapsibleDetails
        let targetHeight: CGFloat = shouldShow ? measuredDetailsHeight() : 0
        let detailsChanged = abs(detailsHeightConstraint.constant - targetHeight) > 0.5
        if detailsChanged {
            detailsHeightConstraint.constant = targetHeight
        }
        let changed = moreChanged || detailsChanged
        if changed && notifyParent {
            onLayoutHeightMayHaveChanged?()
        }
        detailsContentView.alphaValue = shouldShow ? 1.0 : 0.0
        detailsContentView.isHidden = !shouldShow
        return changed
    }

    private func visibilitySignature() -> Int {
        var mask = 0
        if isExpanded { mask |= 1 << 0 }
        if !volumeRowStack.isHidden { mask |= 1 << 1 }
        if !settingsGroupCard.isHidden { mask |= 1 << 2 }
        if !inputRowView.isHidden { mask |= 1 << 3 }
        if !resolutionRowView.isHidden { mask |= 1 << 4 }
        if !refreshPopUp.isHidden { mask |= 1 << 5 }
        if !orientationRowView.isHidden { mask |= 1 << 12 }
        if !mainDisplayRowView.isHidden { mask |= 1 << 15 }
        if !notchRowView.isHidden { mask |= 1 << 13 }
        if !hidpiRowView.isHidden { mask |= 1 << 6 }
        if !hdrRowView.isHidden { mask |= 1 << 10 }
        if !extraBrightnessRowView.isHidden { mask |= 1 << 11 }
        if !colorProfileRowView.isHidden { mask |= 1 << 14 }
        if !colorModeSection.isHidden { mask |= 1 << 7 }
        if colorModeSection.isExpanded { mask |= 1 << 8 }
        if !statusBannerContainer.isHidden { mask |= 1 << 9 }
        if isMoreOptionsExpanded { mask |= 1 << 16 }
        return mask
    }

    private func syncBrightnessControls(from info: DisplayInfo) {
        let subZeroAllowed = settings.allowSubZeroDimming && info.brightnessControlMode != .software
        let targetMin: Double = subZeroAllowed ? -50.0 : 0.0
        if brightnessSlider.minimumValue != targetMin {
            brightnessSlider.minimumValue = targetMin
        }
        let targetMax = Double(max(100, info.maxBrightness))
        if brightnessSlider.maximumValue != targetMax {
            brightnessSlider.maximumValue = targetMax
        }

        let sliderValue: Double
        if subZeroAllowed && info.brightness == 0 && info.softwareDimmingFactor < 0.995 {
            sliderValue = -((1.0 - info.softwareDimmingFactor) / 0.9) * 50.0
        } else {
            sliderValue = Double(info.brightness)
        }

        brightnessSlider.setExternalValue(sliderValue)
        updateBrightnessVisuals(sliderValue: brightnessSlider.value, mode: info.brightnessControlMode)
    }

    private func updateBrightnessVisuals(sliderValue: Double, mode: DisplayInfo.BrightnessControlMode) {
        let effectiveNits = settings.effectiveMaxNits(for: display)
        let nightBadgeText = FoveaL10n.tr("panel.card.badge_night", default: "夜间")
        let boostBadgeText = FoveaL10n.tr("panel.card.badge_boost", default: "超亮")
        let formatBrightness: (Double) -> String = { val in
            if val < -0.5 {
                return "\(nightBadgeText) \(Int(val.rounded()))%"
            }
            let pct = Int(val.rounded())
            if let maxNits = effectiveNits?.nits {
                let est = Int(DisplayLuminanceService.estimatedCurrentNits(
                    brightnessPercent: val,
                    softwareDimmingFactor: 1.0,
                    effectiveMaxNits: maxNits
                ).rounded())
                return "\(pct)% · \(est) nit"
            }
            return "\(pct)%"
        }
        brightnessSlider.valueFormatter = formatBrightness
        brightnessValueLabel.stringValue = formatBrightness(sliderValue)

        if sliderValue < -0.5 {
            brightnessSlider.symbolName = "moon.stars.fill"
            brightnessSlider.customFillTint = .systemIndigo
            brightnessModeBadge.set(text: nightBadgeText, style: .indigo)
            brightnessModeBadge.isHidden = false
        } else if sliderValue > 100.5 {
            brightnessSlider.symbolName = "sun.max.fill"
            brightnessSlider.customFillTint = .systemOrange
            brightnessModeBadge.set(text: boostBadgeText, style: .orange)
            brightnessModeBadge.isHidden = false
        } else {
            brightnessSlider.symbolName = sliderValue <= 1 ? "sun.min" : "sun.max.fill"
            brightnessSlider.customFillTint = nil
            switch mode {
            case .native:
                if display.isHDREnabled && !display.isBuiltin {
                    brightnessModeBadge.set(text: "HDR", style: .indigo)
                    brightnessModeBadge.isHidden = false
                } else {
                    brightnessModeBadge.isHidden = true
                }
            case .ddc:
                brightnessModeBadge.isHidden = true
            case .software:
                if display.isHDREnabled && !display.isBuiltin {
                    brightnessModeBadge.set(text: FoveaL10n.tr("panel.card.badge_hdr_soft", default: "HDR 软"), style: .orange)
                } else {
                    brightnessModeBadge.set(text: FoveaL10n.tr("hud.identifier.mode_software", default: "软件"), style: .orange)
                }
                brightnessModeBadge.isHidden = false
            }
        }

        if let effective = effectiveNits {
            let maxNits = Int(effective.nits.rounded())
            let estNits = Int(DisplayLuminanceService.estimatedCurrentNits(
                brightnessPercent: max(0.0, sliderValue),
                softwareDimmingFactor: sliderValue < -0.5 ? display.softwareDimmingFactor : 1.0,
                effectiveMaxNits: effective.nits
            ).rounded())
            if effective.isManual {
                brightnessSlider.toolTip = FoveaL10n.trFormat(
                    "panel.card.nits_tooltip_manual",
                    default: "约 %d / %d nit (手动)",
                    estNits,
                    maxNits
                )
            } else if let avg = display.nominalMaxFrameAverageNits {
                brightnessSlider.toolTip = FoveaL10n.trFormat(
                    "panel.card.nits_tooltip_avg",
                    default: "约 %d nit (峰值 %d · 全屏 %d)",
                    estNits,
                    maxNits,
                    Int(avg.rounded())
                )
            } else {
                brightnessSlider.toolTip = FoveaL10n.trFormat(
                    "panel.card.nits_tooltip_peak",
                    default: "约 %d / %d nit",
                    estNits,
                    maxNits
                )
            }
        } else {
            brightnessSlider.toolTip = nil
        }
    }

    private func updateVolumeSliderVisuals(volume: Int, isMuted: Bool) {
        volumeSlider.isDimmedStyle = isMuted
        if isMuted {
            let mutedText = FoveaL10n.tr("panel.card.muted", default: "静音")
            volumeSlider.symbolName = "speaker.slash.fill"
            volumeSlider.valueFormatter = { _ in mutedText }
            volumeValueLabel.stringValue = mutedText
            volumeSlider.toolTip = nil
        } else {
            let sym: String
            if volume == 0 {
                sym = "speaker.fill"
            } else if volume < 35 {
                sym = "speaker.wave.1.fill"
            } else if volume < 70 {
                sym = "speaker.wave.2.fill"
            } else {
                sym = "speaker.wave.3.fill"
            }
            volumeSlider.symbolName = sym
            volumeSlider.valueFormatter = { val in "\(Int(val.rounded()))%" }
            volumeValueLabel.stringValue = "\(volume)%"
            volumeSlider.toolTip = nil
        }
    }

    private func syncColorProfilePopUp(from info: DisplayInfo) {
        let menu = NSMenu()
        if !info.availableReferencePresets.isEmpty {
            colorProfileTitleLabel.stringValue = FoveaL10n.tr("panel.card.ref_preset", default: "参考预设")
            displayedReferencePresets = info.availableReferencePresets
            displayedColorProfiles = []
            for (idx, preset) in info.availableReferencePresets.enumerated() {
                let item = NSMenuItem(title: preset.name, action: nil, keyEquivalent: "")
                item.tag = idx
                if preset.index == info.activeReferencePresetIndex {
                    item.state = .on
                }
                menu.addItem(item)
            }
            colorProfilePopUp.setMenu(menu)
            if let activeIdx = info.availableReferencePresets.firstIndex(where: { $0.index == info.activeReferencePresetIndex }) {
                colorProfilePopUp.selectItem(withTag: activeIdx)
            } else {
                colorProfilePopUp.selectItem(withTag: 0)
            }
        } else {
            colorProfileTitleLabel.stringValue = FoveaL10n.tr("panel.card.color_profile", default: "颜色描述文件")
            displayedReferencePresets = []
            displayedColorProfiles = info.availableColorProfiles
            let currentPath = info.currentColorProfileURL?.standardizedFileURL.path
            var selectedIdx: Int?
            for (idx, profile) in info.availableColorProfiles.enumerated() {
                let item = NSMenuItem(title: profile.name, action: nil, keyEquivalent: "")
                item.tag = idx
                if let currentPath, profile.path.standardizedFileURL.path == currentPath {
                    item.state = .on
                    selectedIdx = idx
                }
                menu.addItem(item)
            }
            colorProfilePopUp.setMenu(menu)
            if let selectedIdx {
                colorProfilePopUp.selectItem(withTag: selectedIdx)
            } else {
                colorProfilePopUp.setCurrentStatusTitle(
                    ColorProfileService.shared.currentColorSpaceName(for: info.displayID)
                )
            }
        }
    }

    private func handleColorProfilePicked(tag idx: Int) {
        if !displayedReferencePresets.isEmpty {
            guard idx >= 0, idx < displayedReferencePresets.count else { return }
            actions.onSelectReferencePreset(display, displayedReferencePresets[idx])
        } else {
            guard idx >= 0, idx < displayedColorProfiles.count else { return }
            actions.onSelectColorProfile(display, displayedColorProfiles[idx])
        }
    }

    private func syncRotationPopUp(from info: DisplayInfo) {
        let menu = NSMenu()
        var styledRows: [FoveaMenuRowStyle] = []
        for rotation in DisplayRotation.allCases {
            let title = rotation == .standard
                ? FoveaL10n.tr("panel.card.rotation_standard", default: "标准")
                : rotation.label
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.tag = rotation.rawValue
            if rotation == info.rotation {
                item.state = .on
            }
            menu.addItem(item)
            styledRows.append(FoveaMenuRowStyle(item: item, primary: title))
        }
        foveaApplyMenuTypography(to: styledRows, monospacedDigits: true)
        rotationPopUp.setMenu(menu)
        rotationPopUp.selectItem(withTag: info.rotation.rawValue)
    }

    private func syncInputSources(from info: DisplayInfo) {
        var sources = info.supportedInputSources.isEmpty ? DDCInputSource.standardSources : info.supportedInputSources
        if let current = info.currentInputSource,
           !current.isStatusOnly,
           !sources.contains(where: { $0.code == current.code }) {
            sources.insert(current, at: 0)
        }
        displayedInputSources = sources

        let menu = NSMenu()
        let current = info.currentInputSource
        let matchedIndex = current.flatMap { active in
            active.isStatusOnly ? nil : sources.firstIndex(where: { $0.code == active.code })
        }

        if current == nil {
            let placeholder = NSMenuItem(title: FoveaL10n.tr("panel.card.select_input", default: "选择信号源"), action: nil, keyEquivalent: "")
            placeholder.isEnabled = false
            placeholder.tag = -1
            menu.addItem(placeholder)
        } else if let current, matchedIndex == nil {
            let transportText = current.category.displayName ?? current.name
            let header = NSMenuItem(title: FoveaL10n.trFormat("panel.card.current_input", default: "当前：%@", transportText), action: nil, keyEquivalent: "")
            header.isEnabled = false
            header.tag = -1
            menu.addItem(header)
            menu.addItem(.separator())
        }

        for (index, source) in sources.enumerated() {
            let item = NSMenuItem(title: source.name, action: nil, keyEquivalent: "")
            item.tag = index
            if matchedIndex == index {
                item.state = .on
            }
            menu.addItem(item)
        }

        inputPopUp.setMenu(menu)
        if let matchedIndex {
            inputPopUp.selectItem(withTag: matchedIndex)
        } else if let current {
            inputPopUp.setCurrentStatusTitle(current.category.displayName ?? current.name)
        } else {
            inputPopUp.selectItem(withTag: -1)
        }
    }

    private func syncResolutionPopUps(from info: DisplayInfo) {
        struct GroupKey: Hashable {
            let width: Int
            let height: Int
            let isHiDPI: Bool
        }

        var bucketOrder: [GroupKey] = []
        var buckets: [GroupKey: [DisplayMode]] = [:]

        for mode in info.availableModes {
            let key = GroupKey(width: mode.width, height: mode.height, isHiDPI: mode.isHiDPI)
            if buckets[key] == nil {
                bucketOrder.append(key)
            }
            buckets[key, default: []].append(mode)
        }

        let groups: [ResolutionGroup] = bucketOrder.compactMap { key in
            guard let list = buckets[key], !list.isEmpty else { return nil }
            let sortedRates = list.sorted { lhs, rhs in
                if lhs.isVariableRefresh != rhs.isVariableRefresh {
                    return lhs.isVariableRefresh
                }
                return lhs.refreshRate > rhs.refreshRate
            }
            return ResolutionGroup(
                width: key.width,
                height: key.height,
                isHiDPI: key.isHiDPI,
                isNative: sortedRates.contains(where: \.isNative),
                modes: sortedRates
            )
        }

        let hidpiGroups = groups.filter(\.isHiDPI)
        let lodpiGroups = groups.filter { !$0.isHiDPI }
        resolutionGroups = hidpiGroups + lodpiGroups

        let menu = NSMenu()
        let isVirtualMirror = info.isVirtualHiDPIMirrorActive
        var selectedGroupIndex: Int?
        var selectedGroup: ResolutionGroup?
        var styledResRows: [FoveaMenuRowStyle] = []

        if isVirtualMirror, let current = info.currentMode {
            let virtualLabel = FoveaL10n.tr("panel.card.virtual_mirror", default: "虚拟镜像")
            let compactTitle = FoveaL10n.trFormat("panel.card.virtual_mirror_res", default: "%d×%d · 虚拟镜像", current.width, current.height)
            let virtualItem = NSMenuItem(title: compactTitle, action: nil, keyEquivalent: "")
            virtualItem.tag = -1
            virtualItem.state = .on
            virtualItem.foveaPopUpDisplayTitle = compactTitle
            menu.addItem(virtualItem)
            styledResRows.append(FoveaMenuRowStyle(
                item: virtualItem,
                primary: "\(current.width)\u{2009}×\u{2009}\(current.height)",
                badge: virtualLabel
            ))
            if !resolutionGroups.isEmpty {
                menu.addItem(.separator())
            }
        } else if let current = info.currentMode {
            selectedGroupIndex = resolutionGroups.firstIndex {
                $0.width == current.width && $0.height == current.height && $0.isHiDPI == current.isHiDPI
            } ?? resolutionGroups.firstIndex {
                $0.width == current.width && $0.height == current.height
            }
        }

        let nativeLabel = FoveaL10n.tr("hud.identifier.mode_native", default: "原生")
        let hidpiSectionTitle = FoveaL10n.tr("panel.card.hidpi", default: "HiDPI")
        let standardSectionTitle = FoveaL10n.tr("panel.card.resolution_standard", default: "标准")
        let hasBothSections = !hidpiGroups.isEmpty && !lodpiGroups.isEmpty

        if !hidpiGroups.isEmpty {
            menu.addItem(.sectionHeader(title: hidpiSectionTitle))
        }

        for (idx, group) in resolutionGroups.enumerated() {
            if idx == hidpiGroups.count && hasBothSections {
                menu.addItem(.separator())
                menu.addItem(.sectionHeader(title: standardSectionTitle))
            }

            let compactTitle: String
            if group.isHiDPI {
                compactTitle = "\(group.width)×\(group.height)\u{2009}·\u{2009}\(hidpiSectionTitle)"
            } else if group.isNative {
                compactTitle = "\(group.width)×\(group.height)\u{2009}·\u{2009}\(nativeLabel)"
            } else {
                compactTitle = "\(group.width)×\(group.height)"
            }

            let item = NSMenuItem(title: compactTitle, action: nil, keyEquivalent: "")
            item.tag = idx
            item.foveaPopUpDisplayTitle = compactTitle
            if !isVirtualMirror && idx == selectedGroupIndex {
                item.state = .on
                selectedGroup = group
            }
            menu.addItem(item)
            styledResRows.append(FoveaMenuRowStyle(
                item: item,
                primary: "\(group.width)\u{2009}×\u{2009}\(group.height)",
                badge: group.isNative ? nativeLabel : nil
            ))
        }
        foveaApplyMenuTypography(to: styledResRows, monospacedDigits: true)

        resolutionPopUp.setMenu(menu)
        if isVirtualMirror, info.currentMode != nil {
            resolutionPopUp.selectItem(withTag: -1)
        } else if let selectedGroupIndex {
            resolutionPopUp.selectItem(withTag: selectedGroupIndex)
        }

        syncScalingSlider(from: info, isVirtualMirror: isVirtualMirror)

        if !isVirtualMirror, let selectedGroup, selectedGroup.modes.count > 1 {
            currentRefreshModes = selectedGroup.modes
            let rateMenu = NSMenu()
            var selectedRateIdx = 0
            var styledRateRows: [FoveaMenuRowStyle] = []
            for (idx, mode) in currentRefreshModes.enumerated() {
                let title = compactRefreshLabel(for: mode)
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.tag = idx
                if let current = info.currentMode,
                   mode.id == current.id || (abs(mode.refreshRate - current.refreshRate) < 0.1 && mode.isVariableRefresh == current.isVariableRefresh) {
                    item.state = .on
                    selectedRateIdx = idx
                }
                rateMenu.addItem(item)
                styledRateRows.append(FoveaMenuRowStyle(item: item, primary: title))
            }
            foveaApplyMenuTypography(to: styledRateRows, monospacedDigits: true)
            refreshPopUp.setMenu(rateMenu)
            refreshPopUp.selectItem(withTag: selectedRateIdx)
            refreshPopUp.isHidden = false
            refreshDivider.isHidden = false
        } else {
            currentRefreshModes = []
            refreshPopUp.isHidden = true
            refreshDivider.isHidden = true
        }
    }

    private func compactRefreshLabel(for mode: DisplayMode) -> String {
        let label = mode.compactRefreshLabel.replacingOccurrences(of: " Hz", with: "Hz")
        return label.isEmpty ? FoveaL10n.tr("panel.card.default", default: "默认") : label
    }

    private func updateExpandChevronVisuals(animated: Bool = false) {
        expandChevronButton.setIconRotation(expanded: isExpanded, animated: animated)
        expandChevronButton.setAccessibilityLabel(isExpanded
            ? FoveaL10n.tr("panel.card.collapse", default: "收起详情")
            : FoveaL10n.tr("panel.card.expand", default: "展开详情"))
        expandChevronButton.toolTip = nil
    }

    private func syncHiDPIActionButtons(from info: DisplayInfo) {
        if info.isHiDPIOverrideEnabled {
            nativeHiDPIButton.configure(
                title: FoveaL10n.tr("panel.card.hidpi_injected", default: "已注入"),
                symbolName: "checkmark.circle.fill",
                active: true,
                accent: .controlAccentColor
            )
            nativeHiDPIButton.toolTip = FoveaL10n.tr("panel.card.hidpi_injected_tooltip", default: "已写入自定义 HiDPI 配置")
        } else {
            nativeHiDPIButton.configure(
                title: FoveaL10n.tr("panel.card.hidpi_inject", default: "自定义注入"),
                symbolName: nil,
                active: false,
                accent: .controlAccentColor
            )
            nativeHiDPIButton.toolTip = FoveaL10n.tr("panel.card.hidpi_inject_tooltip", default: "写入系统 Display Override 配置 (需管理员授权)")
        }

        if info.isVirtualHiDPIMirrorActive {
            virtualHiDPIButton.configure(
                title: FoveaL10n.tr("panel.card.virtual_mirror_on", default: "镜像已开"),
                symbolName: "checkmark.circle.fill",
                active: true,
                accent: .systemIndigo
            )
            if let mode = info.currentMode {
                virtualHiDPIButton.toolTip = FoveaL10n.trFormat("panel.card.virtual_mirror_active_res", default: "虚拟镜像中 (%d×%d)", mode.width, mode.height)
            } else {
                virtualHiDPIButton.toolTip = FoveaL10n.tr("panel.card.virtual_mirror_on", default: "镜像已开")
            }
        } else {
            virtualHiDPIButton.configure(
                title: FoveaL10n.tr("panel.card.virtual_mirror", default: "虚拟镜像"),
                symbolName: nil,
                active: false,
                accent: .systemIndigo
            )
            virtualHiDPIButton.toolTip = FoveaL10n.tr("panel.card.virtual_mirror_tooltip", default: "创建虚拟 HiDPI 镜像，免重启生效")
        }
    }

    private func handleBrightnessSliderInput(_ sliderValue: Double, isContinuous: Bool, smooth: Bool) {
        let subZeroAllowed = settings.allowSubZeroDimming && display.brightnessControlMode != .software
        let hardwareBrightness: Int
        let gammaFactor: Double

        if subZeroAllowed && sliderValue < 0 {
            hardwareBrightness = 0
            let normalized = max(0.0, min(1.0, (sliderValue + 50.0) / 50.0))
            gammaFactor = 0.1 + normalized * 0.9
        } else {
            hardwareBrightness = Int(max(0, min(Double(display.maxBrightness), sliderValue)).rounded())
            gammaFactor = 1.0
        }

        updateBrightnessVisuals(sliderValue: sliderValue, mode: display.brightnessControlMode)
        actions.onBrightnessChanged(display, hardwareBrightness, gammaFactor, isContinuous, smooth)
    }

    @objc private func handleHDRSwitchToggled(_ sender: NSSwitch) {
        guard !isUpdatingControls else { return }
        actions.onToggleHDR(display, sender.state == .on)
    }

    @objc private func handleExtraBrightnessToggled(_ sender: NSSwitch) {
        guard !isUpdatingControls else { return }
        actions.onToggleExtraBrightness(display, sender.state == .on)
    }

    @objc private func handleHideNotchToggled(_ sender: NSSwitch) {
        guard !isUpdatingControls else { return }
        actions.onToggleHideNotch(display, sender.state == .on)
    }

    private func presentCardMoreMenu() {
        let menu = NSMenu()

        let settingsItem = NSMenuItem(
            title: FoveaL10n.tr("panel.card.display_settings", default: "显示器设置"),
            action: #selector(handleOpenCardSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        settingsItem.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        menu.addItem(settingsItem)

        if !display.isVirtual {
            menu.addItem(.separator())
            let canDisable = DisplayPowerService.shared.canDisable(displayID: display.displayID)
            let powerTitle = canDisable
                ? FoveaL10n.tr("panel.card.disable_display", default: "关闭此屏幕")
                : FoveaL10n.tr("panel.card.disable_display_only_one", default: "关闭此屏幕 (仅剩一台)")
            let powerItem = NSMenuItem(
                title: powerTitle,
                action: canDisable ? #selector(handleDisableDisplayMenu) : nil,
                keyEquivalent: ""
            )
            powerItem.target = self
            powerItem.isEnabled = canDisable
            powerItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
            menu.addItem(powerItem)
        }

        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer {
            PanelDismissSuppressor.shared.endSuppressionImmediately(token)
            cardMoreButton.reconcileHoverWithPointer()
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -FoveaSpace.x1), in: cardMoreButton)
    }

    @objc private func handleDisableDisplayMenu() {
        actions.onDisableDisplay(display)
    }

    @objc private func handleOpenCardSettings() {
        actions.onOpenDisplaySettings(display)
    }

    @objc private func handleHeaderToggleCollapse() {
        toggleCollapsed()
    }

    private func toggleCollapsed() {
        guard hasCollapsibleDetails else { return }
        if let onClickActivate {
            onClickActivate(self)
        } else {
            let plan = prepareDrawerTransition(expanded: !isExpanded, collapseNestedColorMode: isExpanded)
            plan.applyInContext(false)
            plan.complete()
            onLayoutHeightMayHaveChanged?()
        }
    }

    private func handleInputSourcePicked(tag idx: Int) {
        guard idx >= 0, idx < displayedInputSources.count else { return }
        let source = displayedInputSources[idx]
        // Defer selection update until hardware readback confirms the switch.
        syncInputSources(from: display)
        actions.onSelectInputSource(display, source)
        showTransientMessage(FoveaL10n.trFormat("panel.card.input_switching", default: "正在切换至 %@", source.name))
    }

    private func syncScalingSlider(from info: DisplayInfo, isVirtualMirror: Bool) {
        guard !isVirtualMirror, !info.isVirtual else {
            scalingStops = []
            scalingDefaultIndex = nil
            scalingSliderRowView.isHidden = true
            return
        }
        let stops = ResolutionScalingMath.buildStops(
            from: info.availableModes,
            nativeWidth: info.nativeWidth,
            preferredRefreshRate: info.currentMode?.refreshRate
        )
        guard stops.count >= 3 else {
            scalingStops = []
            scalingDefaultIndex = nil
            scalingSliderRowView.isHidden = true
            return
        }
        scalingStops = stops
        scalingDefaultIndex = ResolutionScalingMath.defaultStopIndex(in: stops, nativeWidth: info.nativeWidth)
        scalingSliderRowView.isHidden = false
        scalingSlider.stopCount = stops.count
        scalingSlider.defaultStopIndex = scalingDefaultIndex

        guard !isDraggingScalingSlider else { return }
        if let current = info.currentMode {
            let bestIdx = stops.enumerated().min { lhs, rhs in
                abs(lhs.element.mode.width - current.width) < abs(rhs.element.mode.width - current.width)
            }?.offset ?? 0
            scalingSlider.selectedIndex = bestIdx
            updateScalingValueLabel(index: bestIdx, dragging: false)
        }
    }

    private func commitScalingStop(at idx: Int) {
        guard idx >= 0, idx < scalingStops.count else { return }
        let stop = scalingStops[idx]
        if display.currentMode?.id != stop.mode.id {
            actions.onSelectDisplayMode(display, stop.mode)
        } else {
            syncResolutionPopUps(from: display)
        }
    }

    private func updateScalingValueLabel(index idx: Int, dragging: Bool) {
        guard idx >= 0, idx < scalingStops.count else {
            scalingValueLabel.stringValue = ""
            return
        }
        let stop = scalingStops[idx]
        let isDef = (idx == scalingDefaultIndex)
        let defaultSuffix = FoveaL10n.tr("panel.card.default", default: "默认")
        scalingValueLabel.stringValue = "\(stop.scalePercent)%"
        scalingValueLabel.textColor = dragging ? .labelColor : .secondaryLabelColor
        scalingValueLabel.toolTip = isDef
            ? "\(stop.mode.width)×\(stop.mode.height) · \(stop.scalePercent)%（\(defaultSuffix)）"
            : "\(stop.mode.width)×\(stop.mode.height) · \(stop.scalePercent)%"
        if dragging {
            let previewLabel = stop.mode.isHiDPI
                ? "\(stop.mode.width)×\(stop.mode.height)\u{2009}·\u{2009}HiDPI"
                : "\(stop.mode.width)×\(stop.mode.height)"
            resolutionPopUp.setCurrentStatusTitle(previewLabel)
        }
    }

    private func handleResolutionPicked(tag idx: Int) {
        guard idx >= 0, idx < resolutionGroups.count else { return }
        let group = resolutionGroups[idx]
        let preferredRate = display.currentMode?.refreshRate ?? 60
        let chosen = group.modes.min { lhs, rhs in
            abs(lhs.refreshRate - preferredRate) < abs(rhs.refreshRate - preferredRate)
        } ?? group.modes[0]
        actions.onSelectDisplayMode(display, chosen)
    }

    private func handleRefreshRatePicked(tag idx: Int) {
        guard idx >= 0, idx < currentRefreshModes.count else { return }
        let mode = currentRefreshModes[idx]
        actions.onSelectDisplayMode(display, mode)
    }

    private func handleNativeHiDPIClicked() {
        if !display.isHiDPIOverrideEnabled {
            actions.onToggleNativeHiDPI(display, true)
            return
        }

        let menu = NSMenu()
        let reconnectItem = NSMenuItem(
            title: FoveaL10n.tr("panel.card.hidpi_soft_reconnect", default: "软重连显示器"),
            action: #selector(handleSoftReconnectMenu),
            keyEquivalent: ""
        )
        reconnectItem.target = self
        menu.addItem(reconnectItem)

        let reinstallItem = NSMenuItem(
            title: FoveaL10n.tr("panel.card.hidpi_reinstall", default: "重写原生 HiDPI 配置"),
            action: #selector(handleReinstallNativeHiDPIMenu),
            keyEquivalent: ""
        )
        reinstallItem.target = self
        menu.addItem(reinstallItem)

        menu.addItem(.separator())

        let removeItem = NSMenuItem(
            title: FoveaL10n.tr("panel.card.hidpi_remove", default: "移除原生 HiDPI 配置"),
            action: #selector(handleRemoveNativeHiDPIMenu),
            keyEquivalent: ""
        )
        removeItem.target = self
        menu.addItem(removeItem)

        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer {
            PanelDismissSuppressor.shared.endSuppressionImmediately(token)
            nativeHiDPIButton.reconcileHoverWithPointer()
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -FoveaSpace.x1), in: nativeHiDPIButton)
    }

    @objc private func handleSoftReconnectMenu() {
        actions.onSoftReconnect(display)
    }

    @objc private func handleReinstallNativeHiDPIMenu() {
        actions.onToggleNativeHiDPI(display, true)
    }

    @objc private func handleRemoveNativeHiDPIMenu() {
        actions.onToggleNativeHiDPI(display, false)
    }

    private func handleVirtualHiDPIClicked() {
        let menu = NSMenu()

        menu.addItem(.sectionHeader(title: FoveaL10n.tr("panel.card.virtual_select_header", default: "逻辑分辨率 (HiDPI)")))

        let presets = virtualHiDPIPresets(for: display)
        let activeW = display.isVirtualHiDPIMirrorActive ? display.currentMode?.width : nil
        let activeH = display.isVirtualHiDPIMirrorActive ? display.currentMode?.height : nil
        var styledVirtualRows: [FoveaMenuRowStyle] = []

        for preset in presets {
            let item = NSMenuItem(
                title: "\(preset.width)×\(preset.height) · \(preset.tag)",
                action: #selector(handleVirtualPresetPicked(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = NSValue(size: NSSize(width: preset.width, height: preset.height))
            if activeW == preset.width && activeH == preset.height {
                item.state = .on
            }
            menu.addItem(item)
            styledVirtualRows.append(FoveaMenuRowStyle(
                item: item,
                primary: "\(preset.width)\u{2009}×\u{2009}\(preset.height)",
                badge: preset.tag
            ))
        }
        foveaApplyMenuTypography(to: styledVirtualRows, monospacedDigits: true)

        menu.addItem(.separator())

        let customItem = NSMenuItem(
            title: FoveaL10n.tr("panel.card.virtual_custom_res", default: "自定义分辨率"),
            action: #selector(handleCustomVirtualPreset),
            keyEquivalent: ""
        )
        customItem.target = self
        menu.addItem(customItem)

        if display.isVirtualHiDPIMirrorActive {
            menu.addItem(.separator())
            let disableItem = NSMenuItem(
                title: FoveaL10n.tr("panel.card.virtual_disable", default: "关闭虚拟镜像"),
                action: #selector(handleDisableVirtualMirrorMenu),
                keyEquivalent: ""
            )
            disableItem.target = self
            menu.addItem(disableItem)
        }

        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer {
            PanelDismissSuppressor.shared.endSuppressionImmediately(token)
            virtualHiDPIButton.reconcileHoverWithPointer()
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -FoveaSpace.x1), in: virtualHiDPIButton)
    }

    @objc private func handleVirtualPresetPicked(_ sender: NSMenuItem) {
        guard let val = sender.representedObject as? NSValue else { return }
        let size = val.sizeValue
        actions.onEnableVirtualHiDPI(display, Int(size.width), Int(size.height))
    }

    @objc private func handleDisableVirtualMirrorMenu() {
        actions.onDisableVirtualHiDPI(display)
    }

    @objc private func handleCustomVirtualPreset() {
        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer { PanelDismissSuppressor.shared.endSuppression(token, lingerNanoseconds: 350_000_000) }

        let alert = NSAlert()
        alert.messageText = FoveaL10n.tr("panel.card.virtual_custom_title", default: "自定义逻辑分辨率")
        alert.informativeText = FoveaL10n.trFormat("panel.card.virtual_custom_body", default: "输入「%@」的逻辑宽高，将以 2× HiDPI 渲染镜像", display.name)
        alert.alertStyle = .informational
        alert.addButton(withTitle: FoveaL10n.tr("panel.virtual.enable", default: "启用"))
        alert.addButton(withTitle: FoveaL10n.tr("common.cancel", default: "取消"))

        let defaultW = display.currentMode?.width ?? 1920
        let defaultH = display.currentMode?.height ?? 1080

        let widthField = NSTextField(string: "\(defaultW)")
        let xLabel = NSTextField(labelWithString: "×")
        let heightField = NSTextField(string: "\(defaultH)")
        widthField.placeholderString = FoveaL10n.tr("common.width", default: "宽度")
        heightField.placeholderString = FoveaL10n.tr("common.height", default: "高度")
        widthField.translatesAutoresizingMaskIntoConstraints = false
        heightField.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthField.widthAnchor.constraint(equalToConstant: 88),
            heightField.widthAnchor.constraint(equalToConstant: 88)
        ])

        let accessory = NSStackView(views: [widthField, xLabel, heightField])
        accessory.orientation = .horizontal
        accessory.alignment = .centerY
        accessory.spacing = 8
        accessory.frame = NSRect(x: 0, y: 0, width: 210, height: 28)
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = widthField

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        guard let w = Int(widthField.stringValue.trimmingCharacters(in: .whitespaces)),
              let h = Int(heightField.stringValue.trimmingCharacters(in: .whitespaces)),
              w >= 640, w <= 5120, h >= 480, h <= 2880 else {
            showTransientMessage(FoveaL10n.tr("panel.card.virtual_invalid_res", default: "请输入有效分辨率 (640–5120 × 480–2880)"), isError: true)
            return
        }

        actions.onEnableVirtualHiDPI(display, w, h)
    }

    private struct VirtualPreset {
        let width: Int
        let height: Int
        let tag: String
    }

    private func virtualHiDPIPresets(for info: DisplayInfo) -> [VirtualPreset] {
        let natW = info.nativeWidth > 0 ? info.nativeWidth : (info.currentMode?.pixelWidth ?? 2560)
        let natH = info.nativeHeight > 0 ? info.nativeHeight : (info.currentMode?.pixelHeight ?? 1440)
        let recommended = MirroredModeService.defaultTargetStop(nativeWidth: natW, nativeHeight: natH)
        let engineStops = MirroredModeService.availableVirtualStops(for: info)

        if !engineStops.isEmpty {
            return engineStops.prefix(8).map { stop in
                let tag: String
                if stop.width == recommended.width && stop.height == recommended.height {
                    tag = FoveaL10n.tr("panel.card.tag_recommended", default: "推荐")
                } else if natW > 0, abs(stop.width * 2 - natW) <= 4 {
                    tag = FoveaL10n.tr("panel.card.tag_native_2x", default: "原生 2×")
                } else if natW > 0, stop.width == natW {
                    tag = FoveaL10n.tr("panel.card.tag_supersample_2x", default: "超采样 2×")
                } else if natW > 0 {
                    let pct = Int((Double(stop.width) / Double(natW) * 100.0).rounded())
                    tag = "\(pct)%"
                } else {
                    tag = "HiDPI"
                }
                return VirtualPreset(width: stop.width, height: stop.height, tag: tag)
            }
        }

        return [
            VirtualPreset(width: 1920, height: 1080, tag: "1080p"),
            VirtualPreset(width: 2304, height: 1296, tag: FoveaL10n.tr("panel.card.tag_balanced", default: "均衡")),
            VirtualPreset(width: 2560, height: 1440, tag: "2K")
        ]
    }
}

@MainActor
private final class FoveaSteppedTrackSlider: NSControl {
    var stopCount: Int = 5 {
        didSet {
            stopCount = max(2, stopCount)
            selectedIndex = min(stopCount - 1, max(0, selectedIndex))
            needsDisplay = true
        }
    }

    var selectedIndex: Int = 0 {
        didSet {
            let clamped = min(max(0, stopCount - 1), max(0, selectedIndex))
            if clamped != selectedIndex {
                selectedIndex = clamped
                return
            }
            if oldValue != selectedIndex {
                setAccessibilityValue("\(selectedIndex + 1)/\(stopCount)")
                needsDisplay = true
            }
        }
    }

    var defaultStopIndex: Int? {
        didSet { needsDisplay = true }
    }

    var onIndexChanged: ((Int, Bool) -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?

    private var isDragging = false
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        setAccessibilityRole(.slider)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 22)
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
        guard isEnabled, foveaContainsEventLocation(event) else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        isDragging = true
        onDragStateChanged?(true)
        updateIndex(forWindowPoint: event.locationInWindow, continuous: true)

        while window.isVisible {
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else {
                break
            }
            if next.type == .leftMouseDragged {
                updateIndex(forWindowPoint: next.locationInWindow, continuous: true)
            } else {
                updateIndex(forWindowPoint: next.locationInWindow, continuous: false)
                break
            }
        }

        isDragging = false
        onDragStateChanged?(false)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 123 {
            let next = max(0, selectedIndex - 1)
            if next != selectedIndex {
                selectedIndex = next
                onIndexChanged?(selectedIndex, false)
            }
        } else if event.keyCode == 124 {
            let next = min(stopCount - 1, selectedIndex + 1)
            if next != selectedIndex {
                selectedIndex = next
                onIndexChanged?(selectedIndex, false)
            }
        } else {
            super.keyDown(with: event)
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 4), xRadius: 7, yRadius: 7).fill()
    }

    private func updateIndex(forWindowPoint point: NSPoint, continuous: Bool) {
        let local = convert(point, from: nil)
        let capInset: CGFloat = 7
        let travel = max(1, bounds.width - capInset * 2)
        let ratio = min(1.0, max(0.0, Double((local.x - capInset) / travel)))
        let idx = min(stopCount - 1, max(0, Int((ratio * Double(max(1, stopCount - 1))).rounded())))
        let changed = (idx != selectedIndex)
        selectedIndex = idx
        if changed || !continuous {
            onIndexChanged?(idx, continuous)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = foveaIsDarkAppearance
        let trackHeight: CGFloat = isDragging ? 14 : 12
        let trackRadius = trackHeight * 0.5
        let trackY = round((bounds.height - trackHeight) * 0.5)
        let trackRect = NSRect(x: 0.5, y: trackY, width: max(trackHeight, bounds.width - 1), height: trackHeight)
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: trackRadius, yRadius: trackRadius)

        let trackColor = (isDark ? NSColor.white : NSColor.black)
            .withAlphaComponent(isDark ? (isHovered || isDragging ? 0.16 : 0.12) : (isHovered || isDragging ? 0.12 : 0.085))
        trackColor.setFill()
        trackPath.fill()

        let borderColor = (isDark ? NSColor.white : NSColor.black)
            .withAlphaComponent(isDark ? 0.12 : 0.08)
        borderColor.setStroke()
        trackPath.lineWidth = 0.5
        trackPath.stroke()

        let fraction = stopCount > 1 ? CGFloat(selectedIndex) / CGFloat(stopCount - 1) : 0
        let minFillW = trackHeight
        let fillWidth = minFillW + fraction * max(0, trackRect.width - minFillW)
        let fillRect = NSRect(x: trackRect.minX, y: trackY, width: fillWidth, height: trackHeight)

        ctx.saveGState()
        trackPath.addClip()
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: trackRadius, yRadius: trackRadius)
        let fillColor = isDark
            ? NSColor.white.withAlphaComponent(isDragging ? 0.96 : 0.88)
            : NSColor.white.withAlphaComponent(isDragging ? 1.0 : 0.96)
        fillColor.setFill()
        fillPath.fill()

        if !isDark {
            NSColor.black.withAlphaComponent(0.10).setStroke()
            fillPath.lineWidth = 0.5
            fillPath.stroke()
        }

        if let defaultStopIndex, defaultStopIndex >= 0, defaultStopIndex < stopCount {
            let defFrac = stopCount > 1 ? CGFloat(defaultStopIndex) / CGFloat(stopCount - 1) : 0
            let defX = trackRect.minX + trackRadius + defFrac * max(0, trackRect.width - trackHeight)
            let isInsideFill = defX <= fillRect.maxX - 2
            let dotRect = NSRect(x: defX - 1.5, y: bounds.midY - 1.5, width: 3, height: 3)
            let dotColor: NSColor
            if isInsideFill {
                dotColor = NSColor.black.withAlphaComponent(0.28)
            } else {
                dotColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.36)
            }
            dotColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
        ctx.restoreGState()
    }
}

@MainActor
private final class CardSecondaryDisclosureHeaderView: NSControl {
    var onToggle: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: FoveaL10n.tr("panel.card.more_options", default: "更多选项"))
    private let chevronContainer = NSView()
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
        layer?.cornerRadius = FoveaGestalt.inlineControlRadius
        layer?.cornerCurve = .continuous
        setAccessibilityRole(.disclosureTriangle)
        setAccessibilityLabel(FoveaL10n.tr("panel.card.more_options", default: "更多选项"))

        iconView.image = foveaCenteredSymbolImage("slider.horizontal.3", pointSize: 11.5, weight: .medium, boxSize: 15)
        iconView.imageScaling = .scaleNone
        iconView.contentTintColor = FoveaColor.subtleIcon
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = FoveaTypography.control
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        chevronContainer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15),
            chevronContainer.widthAnchor.constraint(equalToConstant: 10),
            chevronContainer.heightAnchor.constraint(equalToConstant: 10)
        ])

        chevronView.wantsLayer = true
        chevronView.translatesAutoresizingMaskIntoConstraints = true
        chevronView.frame = NSRect(x: 0, y: 0, width: 10, height: 10)
        chevronView.imageScaling = .scaleNone
        chevronView.image = foveaCenteredSymbolImage("chevron.right", pointSize: 8.5, weight: .semibold, boxSize: 10)
        chevronView.contentTintColor = .tertiaryLabelColor
        chevronContainer.addSubview(chevronView)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(chevronContainer)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: FoveaSpace.x2),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: FoveaGestalt.siblingGap),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -FoveaSpace.x2),
            chevronContainer.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setExpanded(false, animated: false)
    }

    func refreshLocalization() {
        let title = FoveaL10n.tr("panel.card.more_options", default: "更多选项")
        titleLabel.stringValue = title
        setAccessibilityLabel(title)
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        expandedState = expanded
        setAccessibilityExpanded(expanded)
        updateBackground()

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
            anim.duration = FoveaMotion.cardExpandDuration
            anim.timingFunction = FoveaMotion.silkyDeceleration
            foveaWithoutImplicitLayerActions {
                layer.transform = targetTransform
            }
            layer.add(anim, forKey: "fovea.moreChevronRotation")
        } else {
            layer.removeAnimation(forKey: "fovea.moreChevronRotation")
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
        if !foveaIsPointerInsideVisibleRect && (isHovered || isPressed) {
            isHovered = false
            isPressed = false
            updateBackground()
        }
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
        let wasPressed = isPressed
        isPressed = false
        updateBackground()
        guard wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onToggle?()
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: FoveaGestalt.inlineControlRadius, yRadius: FoveaGestalt.inlineControlRadius).fill()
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            let base: NSColor = isDark ? .white : .black
            foveaWithoutImplicitLayerActions {
                if self.isPressed {
                    self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.10 : 0.07).cgColor
                } else if self.isHovered {
                    self.layer?.backgroundColor = base.withAlphaComponent(isDark ? 0.055 : 0.038).cgColor
                } else {
                    self.layer?.backgroundColor = NSColor.clear.cgColor
                }
            }
            self.titleLabel.textColor = (self.isHovered || self.isPressed) ? .labelColor : .secondaryLabelColor
            self.chevronView.contentTintColor = (self.isHovered || self.isPressed) ? .secondaryLabelColor : .tertiaryLabelColor
        }
    }
}

@MainActor
private final class CardHeaderTapControl: NSControl {
    var onActivate: (() -> Void)?
    private var isPressed = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)
        setAccessibilityLabel(FoveaL10n.tr("panel.card.expand", default: "展开详情"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        alphaValue = 0.72
    }

    override func mouseDragged(with event: NSEvent) {
        guard isPressed else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        alphaValue = inside ? 0.72 : 1.0
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        alphaValue = 1.0
        guard wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onActivate?()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            onActivate?()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        onActivate?()
        return true
    }
}
