import AppKit
import CoreGraphics
import TemotoCore

@MainActor
struct DisplayCardActions {
    var onBrightnessChanged: (DisplayInfo, Int, Double, Bool) -> Void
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
    var onOpenDisplaySettings: (DisplayInfo) -> Void
}

@MainActor
final class DisplayCardView: NSView {
    private(set) var display: DisplayInfo
    private let actions: DisplayCardActions
    private let settings: AppSettings

    private let cardContainer = TemotoCardContainerView()
    private let mainStack = NSStackView()

    private let displayIconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let hidpiBadge = TemotoBadgeView(text: "HiDPI", style: .accent)
    private let virtualBadge = TemotoBadgeView(text: "虚拟镜像", style: .indigo)
    private let cardSettingsButton = TemotoIconButton(
        symbolName: "slider.horizontal.3",
        accessibilityLabel: "显示器设置",
        tooltip: "此显示器高级设置",
        pointSize: 11,
        weight: .medium,
        dimension: 22
    )

    private let brightnessSlider = TemotoPillSlider()
    private let brightnessModeBadge = TemotoBadgeView(text: "原生", style: .neutral)

    private let volumeRowStack = NSStackView()
    private let muteButton = TemotoIconButton(
        symbolName: "speaker.slash",
        accessibilityLabel: "静音切换",
        tooltip: "静音 / 取消静音",
        pointSize: 11,
        weight: .semibold,
        dimension: 24
    )
    private let volumeSlider = TemotoPillSlider()
    private let volumeBadge = TemotoBadgeView(text: "DDC", style: .neutral)

    private let inputRowStack = NSStackView()
    private let inputPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private var displayedInputSources: [DDCInputSource] = []

    private let resolutionDivider = TemotoSeparatorView()
    private let resolutionRowStack = NSStackView()
    private let resolutionPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let refreshPopUp = NSPopUpButton(frame: .zero, pullsDown: false)

    private struct ResolutionGroup {
        let width: Int
        let height: Int
        let isHiDPI: Bool
        let isNative: Bool
        let modes: [DisplayMode]
    }
    private var resolutionGroups: [ResolutionGroup] = []
    private var currentRefreshModes: [DisplayMode] = []

    private let hidpiActionRow = NSStackView()
    private let nativeHiDPIButton = TemotoActionPillButton(title: "开启原生 HiDPI", symbolName: "sparkles")
    private let virtualHiDPIButton = TemotoActionPillButton(title: "虚拟 HiDPI 镜像", symbolName: "rectangle.on.rectangle")

    private let colorModeDivider = TemotoSeparatorView()
    private lazy var colorModeSection = ColorModeSectionView(settings: settings)

    private let statusBannerContainer = NSView()
    private let statusBannerLabel = NSTextField(wrappingLabelWithString: "")
    private var statusHideWorkItem: DispatchWorkItem?

    private var observerToken: UUID?
    private var isUpdatingControls = false

    var onLayoutHeightMayHaveChanged: (() -> Void)?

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

    func tearDown() {
        statusHideWorkItem?.cancel()
        statusHideWorkItem = nil
        if let token = observerToken {
            display.removeObserver(token)
            observerToken = nil
        }
    }

    func bind(to newDisplay: DisplayInfo) {
        if let token = observerToken {
            display.removeObserver(token)
            observerToken = nil
        }
        display = newDisplay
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

    func setColorModeExpanded(_ expanded: Bool) {
        colorModeSection.setExpanded(expanded)
    }

    func showTransientMessage(_ message: String, isError: Bool = false) {
        statusHideWorkItem?.cancel()
        statusBannerLabel.stringValue = message
        statusBannerLabel.textColor = isError ? .systemRed : .secondaryLabelColor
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
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 6.0 : 4.2), execute: work)
    }

    private func buildUI() {
        translatesAutoresizingMaskIntoConstraints = false

        cardContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardContainer)

        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 9
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        cardContainer.addSubview(mainStack)

        NSLayoutConstraint.activate([
            cardContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardContainer.topAnchor.constraint(equalTo: topAnchor),
            cardContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            mainStack.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            mainStack.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),
            mainStack.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: 11),
            mainStack.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor, constant: -11)
        ])

        buildHeaderRow()
        buildBrightnessRow()
        buildVolumeRow()
        buildInputSourceRow()
        buildResolutionSection()
        buildHiDPIActionRow()
        buildColorModeSection()
        buildStatusBanner()
    }

    private func buildHeaderRow() {
        displayIconView.imageScaling = .scaleProportionallyDown
        displayIconView.contentTintColor = .secondaryLabelColor
        displayIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            displayIconView.widthAnchor.constraint(equalToConstant: 20),
            displayIconView.heightAnchor.constraint(equalToConstant: 20)
        ])

        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitleRow = NSStackView(views: [subtitleLabel, hidpiBadge, virtualBadge])
        subtitleRow.orientation = .horizontal
        subtitleRow.alignment = .centerY
        subtitleRow.spacing = 5

        let titleColumn = NSStackView(views: [nameLabel, subtitleRow])
        titleColumn.orientation = .vertical
        titleColumn.alignment = .leading
        titleColumn.spacing = 2
        titleColumn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cardSettingsButton.target = self
        cardSettingsButton.action = #selector(handleOpenCardSettings)

        let headerRow = NSStackView(views: [displayIconView, titleColumn, NSView(), cardSettingsButton])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        mainStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func buildBrightnessRow() {
        brightnessSlider.symbolName = "sun.max.fill"
        brightnessSlider.setAccessibilityLabel("显示器亮度")
        brightnessSlider.onValueChanged = { [weak self] sliderValue, isContinuous in
            guard let self, !self.isUpdatingControls else { return }
            self.handleBrightnessSliderInput(sliderValue, isContinuous: isContinuous)
        }

        brightnessModeBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true

        let row = NSStackView(views: [brightnessSlider, brightnessModeBadge])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false

        mainStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func buildVolumeRow() {
        muteButton.target = self
        muteButton.action = #selector(handleToggleMute)

        volumeSlider.minimumValue = 0
        volumeSlider.maximumValue = 100
        volumeSlider.symbolName = "speaker.wave.2.fill"
        volumeSlider.setAccessibilityLabel("音量")
        volumeSlider.onValueChanged = { [weak self] sliderValue, isContinuous in
            guard let self, !self.isUpdatingControls else { return }
            let level = Int(sliderValue.rounded())
            self.updateVolumeSliderVisuals(volume: level, isMuted: level == 0)
            self.actions.onVolumeChanged(self.display, level, isContinuous)
        }

        volumeBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true

        volumeRowStack.orientation = .horizontal
        volumeRowStack.alignment = .centerY
        volumeRowStack.spacing = 6
        volumeRowStack.translatesAutoresizingMaskIntoConstraints = false
        volumeRowStack.addArrangedSubview(volumeSlider)
        volumeRowStack.addArrangedSubview(muteButton)
        volumeRowStack.addArrangedSubview(volumeBadge)

        mainStack.addArrangedSubview(volumeRowStack)
        volumeRowStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func buildInputSourceRow() {
        let label = makeRowCaption("信号源")

        inputPopUp.controlSize = .small
        inputPopUp.font = .systemFont(ofSize: 11.5, weight: .medium)
        (inputPopUp.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        inputPopUp.target = self
        inputPopUp.action = #selector(handleInputSourcePicked)
        inputPopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        inputPopUp.setContentHuggingPriority(.init(1), for: .horizontal)

        inputRowStack.orientation = .horizontal
        inputRowStack.alignment = .centerY
        inputRowStack.spacing = 8
        inputRowStack.translatesAutoresizingMaskIntoConstraints = false
        inputRowStack.addArrangedSubview(label)
        inputRowStack.addArrangedSubview(inputPopUp)

        mainStack.addArrangedSubview(inputRowStack)
        inputRowStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func buildResolutionSection() {
        mainStack.addArrangedSubview(resolutionDivider)
        resolutionDivider.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        let label = makeRowCaption("分辨率")

        resolutionPopUp.controlSize = .small
        resolutionPopUp.font = .systemFont(ofSize: 11.5, weight: .medium)
        (resolutionPopUp.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        resolutionPopUp.target = self
        resolutionPopUp.action = #selector(handleResolutionPicked)
        resolutionPopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        resolutionPopUp.setContentHuggingPriority(.init(1), for: .horizontal)

        refreshPopUp.controlSize = .small
        refreshPopUp.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        refreshPopUp.target = self
        refreshPopUp.action = #selector(handleRefreshRatePicked)
        refreshPopUp.setContentHuggingPriority(.required, for: .horizontal)
        refreshPopUp.setContentCompressionResistancePriority(.required, for: .horizontal)
        refreshPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true

        resolutionRowStack.orientation = .horizontal
        resolutionRowStack.alignment = .centerY
        resolutionRowStack.spacing = 6
        resolutionRowStack.translatesAutoresizingMaskIntoConstraints = false
        resolutionRowStack.addArrangedSubview(label)
        resolutionRowStack.addArrangedSubview(resolutionPopUp)
        resolutionRowStack.addArrangedSubview(refreshPopUp)

        mainStack.addArrangedSubview(resolutionRowStack)
        resolutionRowStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func buildHiDPIActionRow() {
        nativeHiDPIButton.toolTip = "写入系统 Display Override 配置启用原生 HiDPI 平滑缩放（需要管理员密码）"
        nativeHiDPIButton.onClick = { [weak self] in
            self?.handleNativeHiDPIClicked()
        }

        virtualHiDPIButton.toolTip = "创建虚拟 HiDPI 屏并镜像至此外接显示器，免重启即刻生效"
        virtualHiDPIButton.onClick = { [weak self] in
            self?.handleVirtualHiDPIClicked()
        }

        hidpiActionRow.orientation = .horizontal
        hidpiActionRow.alignment = .centerY
        hidpiActionRow.distribution = .fillEqually
        hidpiActionRow.spacing = 7
        hidpiActionRow.translatesAutoresizingMaskIntoConstraints = false
        hidpiActionRow.addArrangedSubview(nativeHiDPIButton)
        hidpiActionRow.addArrangedSubview(virtualHiDPIButton)

        mainStack.addArrangedSubview(hidpiActionRow)
        hidpiActionRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func buildColorModeSection() {
        colorModeDivider.isHidden = true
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
            self?.onLayoutHeightMayHaveChanged?()
        }

        mainStack.addArrangedSubview(colorModeDivider)
        colorModeDivider.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        mainStack.addArrangedSubview(colorModeSection)
        colorModeSection.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func buildStatusBanner() {
        statusBannerContainer.translatesAutoresizingMaskIntoConstraints = false
        statusBannerContainer.isHidden = true

        statusBannerLabel.font = .systemFont(ofSize: 11, weight: .regular)
        statusBannerLabel.textColor = .secondaryLabelColor
        statusBannerLabel.maximumNumberOfLines = 2
        statusBannerLabel.translatesAutoresizingMaskIntoConstraints = false

        statusBannerContainer.addSubview(statusBannerLabel)
        NSLayoutConstraint.activate([
            statusBannerLabel.leadingAnchor.constraint(equalTo: statusBannerContainer.leadingAnchor, constant: 2),
            statusBannerLabel.trailingAnchor.constraint(equalTo: statusBannerContainer.trailingAnchor, constant: -2),
            statusBannerLabel.topAnchor.constraint(equalTo: statusBannerContainer.topAnchor),
            statusBannerLabel.bottomAnchor.constraint(equalTo: statusBannerContainer.bottomAnchor)
        ])

        mainStack.addArrangedSubview(statusBannerContainer)
        statusBannerContainer.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func makeRowCaption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: 44).isActive = true
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }

    func syncUI(from info: DisplayInfo) {
        isUpdatingControls = true
        defer { isUpdatingControls = false }

        let oldVisibilitySignature = visibilitySignature()

        let iconName: String
        if info.isBuiltin {
            iconName = "laptopcomputer"
        } else if info.isVirtualHiDPIMirrorActive {
            iconName = "display.2"
        } else {
            iconName = "display"
        }
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let img = NSImage(systemSymbolName: iconName, accessibilityDescription: info.name)?
            .withSymbolConfiguration(iconConfig)
        img?.isTemplate = true
        displayIconView.image = img
        nameLabel.stringValue = info.name

        if let mode = info.currentMode {
            let refresh = mode.refreshLabel
            subtitleLabel.stringValue = refresh.isEmpty ? mode.displayLabel : "\(mode.displayLabel) · \(refresh)"
            hidpiBadge.isHidden = !mode.isHiDPI
        } else if info.nativeWidth > 0 && info.nativeHeight > 0 {
            subtitleLabel.stringValue = "\(info.nativeWidth)×\(info.nativeHeight)"
            hidpiBadge.isHidden = true
        } else {
            subtitleLabel.stringValue = info.isBuiltin ? "内置显示器" : "外接显示器"
            hidpiBadge.isHidden = true
        }

        virtualBadge.isHidden = !info.isVirtualHiDPIMirrorActive
        cardContainer.isHighlightedBorder = info.isVirtualHiDPIMirrorActive
        cardSettingsButton.isHidden = info.isBuiltin

        syncBrightnessControls(from: info)

        let shouldShowVolume = !info.volumeDisabled && (info.volumeSupported || info.volumeForced)
        volumeRowStack.isHidden = !shouldShowVolume
        if shouldShowVolume {
            volumeBadge.set(
                text: info.isBuiltin ? "系统" : (info.volumeForced && !info.volumeSupported ? "写" : "DDC"),
                style: .neutral
            )
            volumeSlider.setExternalValue(Double(info.volume))
            updateVolumeSliderVisuals(volume: info.volume, isMuted: info.isMuted)
        }

        let shouldShowInputs = !info.isBuiltin
            && !info.isVirtual
            && !info.ddcDisabledByUser
            && (info.ddcSupported || info.currentInputSource != nil)
        inputRowStack.isHidden = !shouldShowInputs
        if shouldShowInputs {
            syncInputSources(from: info)
        }

        let hasModes = !info.availableModes.isEmpty || (info.isVirtualHiDPIMirrorActive && info.currentMode != nil)
        resolutionDivider.isHidden = !hasModes && (info.isBuiltin || info.isVirtual)
        resolutionRowStack.isHidden = !hasModes
        if hasModes {
            syncResolutionPopUps(from: info)
        }

        let showHiDPIStrip = !info.isBuiltin && !info.isVirtual
        hidpiActionRow.isHidden = !showHiDPIStrip
        if showHiDPIStrip {
            syncHiDPIActionButtons(from: info)
        }

        let showColorMode = (info.colorModeSnapshot != nil || info.gpuDitheringEnabled != nil)
        colorModeDivider.isHidden = !showColorMode
        colorModeSection.isHidden = !showColorMode
        if showColorMode {
            colorModeSection.update(from: info)
        }

        if visibilitySignature() != oldVisibilitySignature {
            onLayoutHeightMayHaveChanged?()
        }
    }

    private func visibilitySignature() -> Int {
        var mask = 0
        if !volumeRowStack.isHidden { mask |= 1 << 0 }
        if !inputRowStack.isHidden { mask |= 1 << 1 }
        if !resolutionRowStack.isHidden { mask |= 1 << 2 }
        if !refreshPopUp.isHidden { mask |= 1 << 3 }
        if !hidpiActionRow.isHidden { mask |= 1 << 4 }
        if !colorModeSection.isHidden { mask |= 1 << 5 }
        if colorModeSection.isExpanded { mask |= 1 << 6 }
        if !statusBannerContainer.isHidden { mask |= 1 << 7 }
        return mask
    }

    private func syncBrightnessControls(from info: DisplayInfo) {
        let subZeroAllowed = settings.allowSubZeroDimming && info.brightnessControlMode != .software
        let targetMin: Double = subZeroAllowed ? -50.0 : 0.0
        if brightnessSlider.minimumValue != targetMin {
            brightnessSlider.minimumValue = targetMin
        }
        brightnessSlider.maximumValue = 100.0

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
        if sliderValue < -0.5 {
            brightnessSlider.symbolName = "moon.stars.fill"
            brightnessSlider.customFillTint = .systemIndigo
            brightnessSlider.valueFormatter = { val in
                if val < -0.5 {
                    return "夜间 \(Int(val.rounded()))%"
                }
                return "\(Int(val.rounded()))%"
            }
            brightnessModeBadge.set(text: "夜间", style: .indigo)
        } else {
            brightnessSlider.symbolName = sliderValue <= 1 ? "sun.min" : "sun.max.fill"
            brightnessSlider.customFillTint = nil
            brightnessSlider.valueFormatter = { val in
                if val < -0.5 {
                    return "夜间 \(Int(val.rounded()))%"
                }
                return "\(Int(val.rounded()))%"
            }
            switch mode {
            case .native:
                brightnessModeBadge.set(text: "原生", style: .neutral)
            case .ddc:
                brightnessModeBadge.set(text: "DDC", style: .neutral)
            case .software:
                brightnessModeBadge.set(text: "软件", style: .orange)
            }
        }
    }

    private func updateVolumeSliderVisuals(volume: Int, isMuted: Bool) {
        volumeSlider.isDimmedStyle = isMuted
        if isMuted {
            muteButton.setSymbol("speaker.slash.fill", pointSize: 11, weight: .semibold)
            muteButton.isActiveState = true
            muteButton.toolTip = "取消静音"
            volumeSlider.symbolName = "speaker.slash.fill"
            volumeSlider.valueFormatter = { _ in "静音" }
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
            muteButton.setSymbol("speaker.slash", pointSize: 11, weight: .medium)
            muteButton.isActiveState = false
            muteButton.toolTip = "静音"
            volumeSlider.symbolName = sym
            volumeSlider.valueFormatter = { val in "\(Int(val.rounded()))%" }
        }
    }

    private func syncInputSources(from info: DisplayInfo) {
        var sources = info.supportedInputSources.isEmpty ? DDCInputSource.standardSources : info.supportedInputSources
        if let current = info.currentInputSource, !sources.contains(where: { $0.code == current.code }) {
            sources.insert(current, at: 0)
        }
        displayedInputSources = sources

        inputPopUp.removeAllItems()
        let menu = NSMenu()

        if info.currentInputSource == nil {
            let placeholder = NSMenuItem(title: "选择信号源…", action: nil, keyEquivalent: "")
            placeholder.isEnabled = false
            placeholder.tag = -1
            menu.addItem(placeholder)
        }

        for (index, source) in sources.enumerated() {
            let item = NSMenuItem(title: source.name, action: nil, keyEquivalent: "")
            item.tag = index
            if info.currentInputSource?.code == source.code {
                item.state = .on
            }
            menu.addItem(item)
        }

        inputPopUp.menu = menu
        if let current = info.currentInputSource,
           let selectedIndex = sources.firstIndex(where: { $0.code == current.code }) {
            inputPopUp.selectItem(withTag: selectedIndex)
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

        if isVirtualMirror, let current = info.currentMode {
            let virtualItem = NSMenuItem(
                title: "\(current.width)×\(current.height) · 虚拟 HiDPI 镜像",
                action: nil,
                keyEquivalent: ""
            )
            virtualItem.tag = -1
            virtualItem.state = .on
            menu.addItem(virtualItem)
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

        for (idx, group) in resolutionGroups.enumerated() {
            if idx == hidpiGroups.count && !hidpiGroups.isEmpty && !lodpiGroups.isEmpty {
                menu.addItem(.separator())
            }
            let label: String
            if group.isHiDPI {
                label = "\(group.width)×\(group.height) · HiDPI"
            } else if group.isNative {
                label = "\(group.width)×\(group.height) · 原生"
            } else {
                label = "\(group.width)×\(group.height)"
            }

            let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            item.tag = idx
            if !isVirtualMirror && idx == selectedGroupIndex {
                item.state = .on
                selectedGroup = group
            }
            menu.addItem(item)
        }

        resolutionPopUp.menu = menu
        if isVirtualMirror, info.currentMode != nil {
            resolutionPopUp.selectItem(withTag: -1)
        } else if let selectedGroupIndex {
            resolutionPopUp.selectItem(withTag: selectedGroupIndex)
        }

        if !isVirtualMirror, let selectedGroup, selectedGroup.modes.count > 1 {
            currentRefreshModes = selectedGroup.modes
            let rateMenu = NSMenu()
            var selectedRateIdx = 0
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
            }
            refreshPopUp.menu = rateMenu
            refreshPopUp.selectItem(withTag: selectedRateIdx)
            refreshPopUp.isHidden = false
        } else {
            currentRefreshModes = []
            refreshPopUp.isHidden = true
        }
    }

    private func compactRefreshLabel(for mode: DisplayMode) -> String {
        guard mode.refreshRate > 0 else { return "默认" }
        let rounded = mode.refreshRate.rounded()
        let numberText = abs(mode.refreshRate - rounded) < 0.05
            ? "\(Int(rounded))"
            : String(format: "%.2f", mode.refreshRate)
        if mode.isVariableRefresh {
            return "可变 \(numberText)Hz"
        }
        return "\(numberText) Hz"
    }

    private func syncHiDPIActionButtons(from info: DisplayInfo) {
        if info.isHiDPIOverrideEnabled {
            nativeHiDPIButton.configure(
                title: "原生 HiDPI 已开",
                symbolName: "checkmark.seal.fill",
                active: true,
                accent: .controlAccentColor
            )
        } else {
            nativeHiDPIButton.configure(
                title: "开启原生 HiDPI",
                symbolName: "sparkles",
                active: false,
                accent: .controlAccentColor
            )
        }

        if info.isVirtualHiDPIMirrorActive {
            let activeLabel: String
            if let mode = info.currentMode {
                activeLabel = "虚拟镜像 \(mode.width)×\(mode.height)"
            } else {
                activeLabel = "虚拟镜像已开启"
            }
            virtualHiDPIButton.configure(
                title: activeLabel,
                symbolName: "sparkles.rectangle.stack.fill",
                active: true,
                accent: .systemIndigo
            )
        } else {
            virtualHiDPIButton.configure(
                title: "虚拟 HiDPI 镜像",
                symbolName: "rectangle.on.rectangle",
                active: false,
                accent: .systemIndigo
            )
        }
    }

    private func handleBrightnessSliderInput(_ sliderValue: Double, isContinuous: Bool) {
        let subZeroAllowed = settings.allowSubZeroDimming && display.brightnessControlMode != .software
        let hardwareBrightness: Int
        let gammaFactor: Double

        if subZeroAllowed && sliderValue < 0 {
            hardwareBrightness = 0
            let normalized = max(0.0, min(1.0, (sliderValue + 50.0) / 50.0))
            gammaFactor = 0.1 + normalized * 0.9
        } else {
            hardwareBrightness = Int(max(0, min(100, sliderValue)).rounded())
            gammaFactor = 1.0
        }

        updateBrightnessVisuals(sliderValue: sliderValue, mode: display.brightnessControlMode)
        actions.onBrightnessChanged(display, hardwareBrightness, gammaFactor, isContinuous)
    }

    @objc private func handleToggleMute() {
        actions.onToggleMute(display)
    }

    @objc private func handleOpenCardSettings() {
        actions.onOpenDisplaySettings(display)
    }

    @objc private func handleInputSourcePicked() {
        let idx = inputPopUp.selectedTag()
        guard idx >= 0, idx < displayedInputSources.count else { return }
        let source = displayedInputSources[idx]
        actions.onSelectInputSource(display, source)
        showTransientMessage("已发送切换信号源指令：\(source.name)")
    }

    @objc private func handleResolutionPicked() {
        let idx = resolutionPopUp.selectedTag()
        guard idx >= 0, idx < resolutionGroups.count else { return }
        let group = resolutionGroups[idx]
        let preferredRate = display.currentMode?.refreshRate ?? 60
        let chosen = group.modes.min { lhs, rhs in
            abs(lhs.refreshRate - preferredRate) < abs(rhs.refreshRate - preferredRate)
        } ?? group.modes[0]
        actions.onSelectDisplayMode(display, chosen)
    }

    @objc private func handleRefreshRatePicked() {
        let idx = refreshPopUp.selectedTag()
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
            title: "软重连显示器（立即生效）",
            action: #selector(handleSoftReconnectMenu),
            keyEquivalent: ""
        )
        reconnectItem.target = self
        menu.addItem(reconnectItem)

        let reinstallItem = NSMenuItem(
            title: "重新写入原生 HiDPI 配置…",
            action: #selector(handleReinstallNativeHiDPIMenu),
            keyEquivalent: ""
        )
        reinstallItem.target = self
        menu.addItem(reinstallItem)

        menu.addItem(.separator())

        let removeItem = NSMenuItem(
            title: "移除原生 HiDPI 配置…",
            action: #selector(handleRemoveNativeHiDPIMenu),
            keyEquivalent: ""
        )
        removeItem.target = self
        menu.addItem(removeItem)

        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer { PanelDismissSuppressor.shared.endSuppressionImmediately(token) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: nativeHiDPIButton.bounds.height + 4), in: nativeHiDPIButton)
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

        let headerItem = NSMenuItem(title: "选择虚拟 HiDPI 逻辑分辨率（免重启）", action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        let presets = virtualHiDPIPresets(for: display)
        let activeW = display.isVirtualHiDPIMirrorActive ? display.currentMode?.width : nil
        let activeH = display.isVirtualHiDPIMirrorActive ? display.currentMode?.height : nil

        for preset in presets {
            let item = NSMenuItem(
                title: "\(preset.width)×\(preset.height)  HiDPI  (\(preset.tag))",
                action: #selector(handleVirtualPresetPicked(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = NSValue(size: NSSize(width: preset.width, height: preset.height))
            if activeW == preset.width && activeH == preset.height {
                item.state = .on
            }
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let customItem = NSMenuItem(
            title: "自定义逻辑分辨率…",
            action: #selector(handleCustomVirtualPreset),
            keyEquivalent: ""
        )
        customItem.target = self
        menu.addItem(customItem)

        if display.isVirtualHiDPIMirrorActive {
            menu.addItem(.separator())
            let disableItem = NSMenuItem(
                title: "关闭虚拟 HiDPI 镜像",
                action: #selector(handleDisableVirtualMirrorMenu),
                keyEquivalent: ""
            )
            disableItem.target = self
            menu.addItem(disableItem)
        }

        let token = PanelDismissSuppressor.shared.beginSuppression()
        defer { PanelDismissSuppressor.shared.endSuppressionImmediately(token) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: virtualHiDPIButton.bounds.height + 4), in: virtualHiDPIButton)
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
        alert.messageText = "自定义虚拟 HiDPI 逻辑分辨率"
        alert.informativeText = "输入期望的逻辑宽高（物理像素将以 2× HiDPI 渲染并镜像至「\(display.name)」）："
        alert.alertStyle = .informational
        alert.addButton(withTitle: "启用")
        alert.addButton(withTitle: "取消")

        let defaultW = display.currentMode?.width ?? 1920
        let defaultH = display.currentMode?.height ?? 1080

        let widthField = NSTextField(string: "\(defaultW)")
        let xLabel = NSTextField(labelWithString: "×")
        let heightField = NSTextField(string: "\(defaultH)")
        widthField.placeholderString = "宽度"
        heightField.placeholderString = "高度"
        widthField.frame = NSRect(x: 0, y: 0, width: 88, height: 24)
        heightField.frame = NSRect(x: 0, y: 0, width: 88, height: 24)

        let accessory = NSStackView(views: [widthField, xLabel, heightField])
        accessory.orientation = .horizontal
        accessory.alignment = .centerY
        accessory.spacing = 8
        accessory.frame = NSRect(x: 0, y: 0, width: 210, height: 28)
        alert.accessoryView = accessory

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        guard let w = Int(widthField.stringValue.trimmingCharacters(in: .whitespaces)),
              let h = Int(heightField.stringValue.trimmingCharacters(in: .whitespaces)),
              w >= 640, w <= 5120, h >= 480, h <= 2880 else {
            showTransientMessage("请输入有效的逻辑分辨率（宽 640–5120，高 480–2880）", isError: true)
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
                    tag = "推荐"
                } else if natW > 0, abs(stop.width * 2 - natW) <= 4 {
                    tag = "原生 2×"
                } else if natW > 0, stop.width == natW {
                    tag = "超采样 2×"
                } else if natW > 0 {
                    let pct = Int((Double(stop.width) / Double(natW) * 100.0).rounded())
                    tag = "\(pct)% 比例"
                } else {
                    tag = "HiDPI"
                }
                return VirtualPreset(width: stop.width, height: stop.height, tag: tag)
            }
        }

        return [
            VirtualPreset(width: 1920, height: 1080, tag: "标准 1080p"),
            VirtualPreset(width: 2304, height: 1296, tag: "均衡"),
            VirtualPreset(width: 2560, height: 1440, tag: "标准 2K")
        ]
    }
}
