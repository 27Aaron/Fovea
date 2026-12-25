import AppKit
import QuartzCore
import FoveaCore

enum DisplayAdvancedSettingChange {
    case forceVolume(Bool)
    case disableVolume(Bool)
    case disableDDC(Bool)
    case forceSoftwareBrightness(Bool)
}

@MainActor
struct SettingsActions {
    var currentDisplays: () -> [DisplayInfo]
    var isLaunchAtLoginEnabled: () -> Bool
    var launchAtLoginRequiresApproval: () -> Bool
    var openLoginItemsSettings: () -> Void
    var setLaunchAtLogin: (Bool) -> Result<Void, Error>
    var isAccessibilityTrusted: () -> Bool
    var requestAccessibilityPermission: () -> Void
    var openAccessibilitySettings: () -> Void
    var onMediaKeySettingsChanged: () -> Void
    var onInputHotkeysChanged: () -> Void
    var onCustomInputPortsChanged: (DisplayInfo) -> Void
    var onIdentifyScreensRequested: () -> Void
    var onDisplayAdvancedSettingChanged: (DisplayInfo, DisplayAdvancedSettingChange) -> Void
    var buildDiagnosticsReport: () -> String
}

@MainActor
final class SettingsWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    enum Tab: String, CaseIterable {
        case general = "fovea.settings.general"
        case shortcuts = "fovea.settings.shortcuts"
        case displays = "fovea.settings.displays"

        var title: String {
            switch self {
            case .general: return FoveaL10n.tr("settings.tab.general", default: "常规")
            case .shortcuts: return FoveaL10n.tr("settings.tab.shortcuts", default: "快捷键")
            case .displays: return FoveaL10n.tr("settings.tab.displays", default: "显示器高级")
            }
        }

        var symbolName: String {
            switch self {
            case .general: return "gearshape"
            case .shortcuts: return "keyboard"
            case .displays: return "display"
            }
        }

        var toolbarIdentifier: NSToolbarItem.Identifier {
            NSToolbarItem.Identifier(rawValue)
        }
    }

    static let contentSize = NSSize(width: 560, height: 540)
    static let windowWidth: CGFloat = contentSize.width
    static let windowHeight: CGFloat = contentSize.height
    private static let buttonHeight: CGFloat = FoveaGestalt.actionButtonHeight
    private static let selectorPillHeight: CGFloat = FoveaGestalt.actionButtonHeight
    private static let footerHeight: CGFloat = 48

    private let settings: AppSettings
    private let actions: SettingsActions
    private var activeTab: Tab = .general
    nonisolated(unsafe) private var accessibilityPollTimer: Timer?
    nonisolated(unsafe) private var copyResetWorkItem: DispatchWorkItem?
    nonisolated(unsafe) private var displaysObserverToken: NSObjectProtocol?
    nonisolated(unsafe) private var settingsObserverToken: NSObjectProtocol?
    nonisolated(unsafe) private var tabScrollObservers: [NSObjectProtocol] = []

    private let contentContainer = NSView()

    private var launchAtLoginSwitch: NSSwitch?
    private var launchStatusLabel: NSTextField?
    private var launchTransientError: String?
    private var showOSDSwitch: NSSwitch?
    private var smoothBrightnessSwitch: NSSwitch?
    private var combinedBrightnessSwitch: NSSwitch?
    private var matchLuminanceSwitch: NSSwitch?
    private var autoBrightnessSwitch: NSSwitch?
    private var autoBrightnessRelativeSwitch: NSSwitch?
    private var subZeroDimmingSwitch: NSSwitch?
    private var autoRestoreAlignmentSwitch: NSSwitch?
    private var edgeCrossingSwitch: NSSwitch?
    private var kvmDisconnectSwitch: NSSwitch?
    private var dockedBuiltinOffSwitch: NSSwitch?
    private var languagePopUp: FoveaPopUpButton?

    private enum RecordingHotkeySlot: Equatable {
        case input(InputHotkeyAction)
        case globalAction(GlobalActionHotkey)
        case preset(UUID)
    }

    private var brightnessKeySwitch: NSSwitch?
    private var volumeKeySwitch: NSSwitch?
    private var holdBlankSwitch: NSSwitch?
    private var holdBlankConflictLabel: NSTextField?
    private var shortcutsFooterLabel: NSTextField?
    private var brightnessTargetPopUp: FoveaPopUpButton?
    private var brightnessTargetOptions: [BrightnessKeyTarget] = []
    private var volumeTargetPopUp: FoveaPopUpButton?
    private var volumeTargetOptions: [VolumeKeyTarget] = []
    private var hotkeyTargetPopUp: FoveaPopUpButton?
    private var hotkeyTargetOptions: [InputHotkeyTarget] = []
    private var hotkeyRecorderButtons: [InputHotkeyAction: FoveaActionPillButton] = [:]
    private var hotkeyClearButtons: [InputHotkeyAction: FoveaIconButton] = [:]
    private var globalHotkeyRecorderButtons: [GlobalActionHotkey: FoveaActionPillButton] = [:]
    private var globalHotkeyClearButtons: [GlobalActionHotkey: FoveaIconButton] = [:]
    private var presetHotkeyRecorderButtons: [UUID: FoveaActionPillButton] = [:]
    private var presetHotkeyClearButtons: [UUID: FoveaIconButton] = [:]
    private var recordingHotkeySlot: RecordingHotkeySlot?
    nonisolated(unsafe) private var hotkeyKeyMonitor: Any?
    private var axIconTile: FoveaIconTileView?
    private var axStatusBadge: FoveaBadgeView?
    private var axStatusSubtitleLabel: NSTextField?

    private var selectedDisplayUUID: String?
    private var displaySelectorStack: NSStackView?
    private var displayCardScrollView: FoveaOverlayScrollView?
    private var displayCardHost: NSView?
    private var isUpdatingDisplayAdvancedSetting = false
    private var copyDiagnosticsButton: FoveaActionPillButton?
    private var checkUpdateButton: FoveaActionPillButton?
    private var aboutSubtitleLabel: NSTextField?
    nonisolated(unsafe) private var updateCheckTask: Task<Void, Never>?
    nonisolated(unsafe) private var updateInstallTask: Task<Void, Never>?
    nonisolated(unsafe) private var updateDownloader: AppUpdateDownloader?
    private var updateInProgress = false
    private var lastUpdateStatusText: String?

    init(settings: AppSettings? = nil, actions: SettingsActions) {
        self.settings = settings ?? .shared
        self.actions = actions

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = FoveaL10n.tr("settings.window.title", default: "Fovea 偏好设置")
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.setContentSize(Self.contentSize)
        window.center()

        super.init(window: window)
        window.delegate = self

        let toolbar = NSToolbar(identifier: "FoveaSettingsToolbar")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconAndLabel
        toolbar.selectedItemIdentifier = Tab.general.toolbarIdentifier
        window.toolbar = toolbar

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = contentContainer

        selectTab(.general, animated: false)
        installObservers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        accessibilityPollTimer?.invalidate()
        copyResetWorkItem?.cancel()
        updateCheckTask?.cancel()
        updateInstallTask?.cancel()
        updateDownloader?.cancel()
        if let monitor = hotkeyKeyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let token = displaysObserverToken {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = settingsObserverToken {
            NotificationCenter.default.removeObserver(token)
        }
        for token in tabScrollObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func tearDown() {
        updateCheckTask?.cancel()
        updateCheckTask = nil
        updateInstallTask?.cancel()
        updateInstallTask = nil
        updateDownloader?.cancel()
        updateDownloader = nil
        updateInProgress = false
        stopRecordingHotkey()
        stopAccessibilityPolling()
        copyResetWorkItem?.cancel()
        copyResetWorkItem = nil
        if let token = displaysObserverToken {
            NotificationCenter.default.removeObserver(token)
            displaysObserverToken = nil
        }
        if let token = settingsObserverToken {
            NotificationCenter.default.removeObserver(token)
            settingsObserverToken = nil
        }
        for token in tabScrollObservers {
            NotificationCenter.default.removeObserver(token)
        }
        tabScrollObservers.removeAll()
        window?.close()
    }

    func show(tab: Tab = .general, focusDisplayUUID: String? = nil) {
        if let focusDisplayUUID {
            selectedDisplayUUID = focusDisplayUUID
        }
        let wasVisible = (window?.isVisible == true)
        selectTab(tab, animated: wasVisible)
        window?.toolbar?.selectedItemIdentifier = tab.toolbarIdentifier
        if !wasVisible {
            window?.setContentSize(Self.contentSize)
            window?.center()
        }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        refreshDynamicStates()
        startAccessibilityPollingIfNeeded()
    }

    func selectTab(_ tab: Tab, animated: Bool = true) {
        _ = animated
        stopRecordingHotkey()
        activeTab = tab
        copyResetWorkItem?.cancel()
        copyResetWorkItem = nil
        clearTabReferences()

        foveaWithoutImplicitLayerActions {
            contentContainer.subviews.forEach { $0.removeFromSuperview() }

            let tabView: NSView
            switch tab {
            case .general:
                tabView = buildGeneralTabView()
            case .shortcuts:
                tabView = buildShortcutsTabView()
            case .displays:
                tabView = buildDisplaysTabView()
            }

            tabView.translatesAutoresizingMaskIntoConstraints = false
            contentContainer.addSubview(tabView)
            NSLayoutConstraint.activate([
                tabView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                tabView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                tabView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                tabView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
            ])

            window?.title = "Fovea · \(tab.title)"
            refreshDynamicStates()
            contentContainer.layoutSubtreeIfNeeded()
        }

        startAccessibilityPollingIfNeeded()
    }

    func selectDisplayForPreview(uuid: String) {
        selectedDisplayUUID = uuid
        if activeTab == .displays {
            rebuildDisplaysSelectionUI(preserveScrollPosition: false)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshDynamicStates()
        startAccessibilityPollingIfNeeded()
    }

    func windowDidResignKey(_ notification: Notification) {
        if recordingHotkeySlot != nil {
            stopRecordingHotkey()
            refreshAllHotkeysUI()
        }
    }

    func windowWillMiniaturize(_ notification: Notification) {
        if recordingHotkeySlot != nil {
            stopRecordingHotkey()
            refreshAllHotkeysUI()
        }
    }

    func windowWillClose(_ notification: Notification) {
        updateCheckTask?.cancel()
        updateCheckTask = nil
        stopRecordingHotkey()
        stopAccessibilityPolling()
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Tab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Tab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Tab.allCases.map(\.toolbarIdentifier)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = Tab(rawValue: itemIdentifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(handleToolbarTabSelected(_:))
        return item
    }

    @objc private func handleToolbarTabSelected(_ sender: NSToolbarItem) {
        guard let tab = Tab(rawValue: sender.itemIdentifier.rawValue) else { return }
        selectTab(tab, animated: true)
    }

    private func clearTabReferences() {
        stopRecordingHotkey()
        for token in tabScrollObservers {
            NotificationCenter.default.removeObserver(token)
        }
        tabScrollObservers.removeAll()
        launchAtLoginSwitch = nil
        launchStatusLabel = nil
        showOSDSwitch = nil
        smoothBrightnessSwitch = nil
        combinedBrightnessSwitch = nil
        matchLuminanceSwitch = nil
        autoBrightnessSwitch = nil
        autoBrightnessRelativeSwitch = nil
        subZeroDimmingSwitch = nil
        autoRestoreAlignmentSwitch = nil
        edgeCrossingSwitch = nil
        kvmDisconnectSwitch = nil
        dockedBuiltinOffSwitch = nil
        languagePopUp = nil
        brightnessKeySwitch = nil
        volumeKeySwitch = nil
        holdBlankSwitch = nil
        holdBlankConflictLabel = nil
        shortcutsFooterLabel = nil
        brightnessTargetPopUp = nil
        brightnessTargetOptions = []
        volumeTargetPopUp = nil
        volumeTargetOptions = []
        hotkeyTargetPopUp = nil
        hotkeyTargetOptions = []
        hotkeyRecorderButtons = [:]
        hotkeyClearButtons = [:]
        globalHotkeyRecorderButtons = [:]
        globalHotkeyClearButtons = [:]
        presetHotkeyRecorderButtons = [:]
        presetHotkeyClearButtons = [:]
        axIconTile = nil
        axStatusBadge = nil
        axStatusSubtitleLabel = nil
        displaySelectorStack = nil
        displayCardScrollView = nil
        displayCardHost = nil
        copyDiagnosticsButton = nil
        checkUpdateButton = nil
        aboutSubtitleLabel = nil
    }

    private func buildGeneralTabView() -> NSView {
        let root = NSView()

        let scrollView = FoveaOverlayScrollView()
        let clipView = FlippedClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let docContainer = FlippedStackContainerView()
        docContainer.translatesAutoresizingMaskIntoConstraints = false

        let bodyStack = NSStackView()
        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = FoveaGestalt.settingsCardGap
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        let (launchRow, launchSwitch) = makeSettingRow(
            iconName: "power",
            iconTint: .systemBlue,
            title: FoveaL10n.tr("settings.general.launch_title", default: "登录 macOS 时自动启动 Fovea"),
            subtitle: FoveaL10n.tr("settings.general.launch_subtitle", default: "使用系统登录项后台运行，随时响应菜单栏与快捷键控制"),
            isOn: actions.isLaunchAtLoginEnabled(),
            action: #selector(handleLaunchAtLoginToggled(_:))
        )
        launchAtLoginSwitch = launchSwitch

        let launchHint = NSTextField(wrappingLabelWithString: "")
        launchHint.font = FoveaTypography.caption
        launchHint.textColor = .systemOrange
        launchHint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        launchHint.isHidden = true
        launchStatusLabel = launchHint

        let (osdRow, osdSwitch) = makeSettingRow(
            iconName: "rectangle.bottomthird.inset.filled",
            iconTint: .systemIndigo,
            title: FoveaL10n.tr("settings.general.osd_title", default: "显示屏幕 OSD 提示条"),
            subtitle: FoveaL10n.tr("settings.general.osd_subtitle", default: "使用快捷键调节亮度、静音或音量时在目标显示器底部浮层提示"),
            isOn: settings.showOSD,
            action: #selector(handleShowOSDToggled(_:))
        )
        showOSDSwitch = osdSwitch

        let (smoothRow, smoothSwitch) = makeSettingRow(
            iconName: "sun.max.fill",
            iconTint: .systemOrange,
            title: FoveaL10n.tr("settings.general.smooth_title", default: "平滑亮度过渡动画"),
            subtitle: FoveaL10n.tr("settings.general.smooth_subtitle", default: "点击滑轨或使用快捷键调节亮度时以缓动曲线平滑过渡"),
            isOn: settings.smoothBrightnessChanges,
            action: #selector(handleSmoothBrightnessToggled(_:))
        )
        smoothBrightnessSwitch = smoothSwitch

        let (combinedRow, combinedSwitch) = makeSettingRow(
            iconName: "slider.horizontal.below.rectangle",
            iconTint: .systemYellow,
            title: FoveaL10n.tr("settings.general.combined_title", default: "多屏合并亮度滑块"),
            subtitle: FoveaL10n.tr("settings.general.combined_subtitle", default: "连接两台及以上显示器时在面板顶部显示全局同步亮度条"),
            isOn: settings.showCombinedBrightnessSlider,
            action: #selector(handleCombinedBrightnessToggled(_:))
        )
        combinedBrightnessSwitch = combinedSwitch

        let (nitsRow, nitsSwitch) = makeSettingRow(
            iconName: "light.max",
            iconTint: .systemIndigo,
            title: FoveaL10n.tr("settings.general.nits_title", default: "按真实亮度（尼特）匹配多屏"),
            subtitle: FoveaL10n.tr("settings.general.nits_subtitle", default: "读取各屏峰值尼特与线性亮度曲线，使内置屏与外接屏观感更一致"),
            isOn: settings.matchBrightnessByLuminance,
            action: #selector(handleMatchLuminanceToggled(_:))
        )
        matchLuminanceSwitch = nitsSwitch

        let (autoBrightRow, autoBrightSwitch) = makeSettingRow(
            iconName: "sun.and.horizon.fill",
            iconTint: .systemGreen,
            title: FoveaL10n.tr("settings.general.autobright_title", default: "外接屏自动跟随内置屏亮度"),
            subtitle: FoveaL10n.tr("settings.general.autobright_subtitle", default: "监听内置屏环境光自动亮度变化，平滑同步所有外接显示器"),
            isOn: settings.autoBrightnessEnabled,
            action: #selector(handleAutoBrightnessToggled(_:))
        )
        autoBrightnessSwitch = autoBrightSwitch

        let (autoRelRow, autoRelSwitch) = makeSettingRow(
            iconName: "plusminus.circle",
            iconTint: .systemMint,
            title: FoveaL10n.tr("settings.general.autorel_title", default: "保持外接屏相对亮度偏移"),
            subtitle: FoveaL10n.tr("settings.general.autorel_subtitle", default: "开启时保留各外接屏与内置屏的手动差值；关闭时按绝对亮度镜像同步"),
            isOn: settings.autoBrightnessRelativeMode,
            action: #selector(handleAutoBrightnessRelativeToggled(_:))
        )
        autoRelSwitch.isEnabled = settings.autoBrightnessEnabled
        autoBrightnessRelativeSwitch = autoRelSwitch

        let (subZeroRow, subZeroSwitch) = makeSettingRow(
            iconName: "moon.stars.fill",
            iconTint: .systemPurple,
            title: FoveaL10n.tr("settings.general.subzero_title", default: "允许低于 0% 夜间软件调光"),
            subtitle: FoveaL10n.tr("settings.general.subzero_subtitle", default: "硬件亮度降至 0% 后继续平滑叠加伽马调光，适合暗光环境使用"),
            isOn: settings.allowSubZeroDimming,
            action: #selector(handleSubZeroDimmingToggled(_:))
        )
        subZeroDimmingSwitch = subZeroSwitch

        let (autoAlignRow, autoAlignSwitch) = makeSettingRow(
            iconName: "align.vertical.center",
            iconTint: .systemTeal,
            title: FoveaL10n.tr("settings.general.autoalign_title", default: "自动恢复已校准的屏幕排列"),
            subtitle: FoveaL10n.tr("settings.general.autoalign_subtitle", default: "休眠唤醒或重连同一套多屏组合时，自动恢复上次校准的精确坐标"),
            isOn: settings.autoRestoreAlignmentLayout,
            action: #selector(handleAutoRestoreAlignmentToggled(_:))
        )
        autoRestoreAlignmentSwitch = autoAlignSwitch

        let (edgeCrossRow, edgeCrossSwitch) = makeSettingRow(
            iconName: "cursorarrow.motionlines",
            iconTint: .systemCyan,
            title: FoveaL10n.tr("settings.general.edgecross_title", default: "异形屏边缘平滑穿行"),
            subtitle: FoveaL10n.tr("settings.general.edgecross_subtitle", default: "大小屏错位边缘撞墙时自动跃迁至邻屏最近边缘，无需辅助功能权限"),
            isOn: settings.edgeCrossingEnabled,
            action: #selector(handleEdgeCrossingToggled(_:))
        )
        edgeCrossingSwitch = edgeCrossSwitch

        let (kvmRow, kvmSwitch) = makeSettingRow(
            iconName: "arrow.triangle.swap",
            iconTint: .systemPink,
            title: FoveaL10n.tr("settings.general.kvm_title", default: "切信号源自动逻辑断连（KVM 模式）"),
            subtitle: FoveaL10n.tr("settings.general.kvm_subtitle", default: "切换至其他主机后释放该屏桌面空间，点击恢复时自动切回 Mac 信号源"),
            isOn: settings.disconnectOnInputSwitch,
            action: #selector(handleKVMDisconnectToggled(_:))
        )
        kvmDisconnectSwitch = kvmSwitch

        let (dockedRow, dockedSwitch) = makeSettingRow(
            iconName: "laptopcomputer.slash",
            iconTint: .systemRed,
            title: FoveaL10n.tr("settings.general.docked_title", default: "接入外接屏时自动关闭内置屏"),
            subtitle: FoveaL10n.tr("settings.general.docked_subtitle", default: "仅 Apple Silicon 生效；外接显示器连接时自动软关闭内置屏，拔线自动恢复"),
            isOn: settings.autoDisableBuiltinWhenDocked,
            action: #selector(handleDockedBuiltinOffToggled(_:))
        )
        #if !arch(arm64)
        dockedSwitch.isEnabled = false
        #endif
        dockedBuiltinOffSwitch = dockedSwitch

        let languagePop = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false)
        let langMenu = NSMenu()
        let selectedLang = FoveaLanguage.from(overrideCode: settings.preferredLanguage)
        for (idx, lang) in FoveaLanguage.allCases.enumerated() {
            let item = NSMenuItem(title: lang.displayName, action: nil, keyEquivalent: "")
            item.tag = idx
            if lang == selectedLang {
                item.state = .on
            }
            langMenu.addItem(item)
        }
        languagePop.setMenu(langMenu)
        if let selectedIndex = FoveaLanguage.allCases.firstIndex(of: selectedLang) {
            languagePop.selectItem(withTag: selectedIndex)
        }
        languagePop.onSelectTag = { [weak self] idx in
            guard let self, idx >= 0, idx < FoveaLanguage.allCases.count else { return }
            self.settings.preferredLanguage = FoveaLanguage.allCases[idx].localeCode
            self.refreshToolbarLocalization()
            self.selectTab(self.activeTab, animated: false)
        }
        languagePopUp = languagePop
        let languageRow = wrapSettingRow(
            iconTile: FoveaIconTileView(symbolName: "globe", tint: .systemBlue),
            title: FoveaL10n.tr("settings.language.label", default: "界面语言"),
            subtitle: FoveaL10n.tr("settings.language.subtitle", default: "默认跟随 macOS 系统语言，也可手动指定中/英文（切换后立即生效）"),
            control: languagePop
        )

        let generalSection = makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.section.general", default: "通用与外观"),
            rows: [
                [launchRow, launchHint],
                [languageRow],
                [osdRow]
            ]
        )
        let brightnessSection = makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.section.brightness", default: "亮度与调光"),
            rows: [
                [smoothRow],
                [combinedRow],
                [nitsRow],
                [autoBrightRow],
                [autoRelRow],
                [subZeroRow]
            ]
        )
        let multiDisplaySection = makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.section.multidisplay", default: "多屏协作"),
            rows: [
                [autoAlignRow],
                [edgeCrossRow],
                [kvmRow],
                [dockedRow]
            ]
        )

        let aboutCard = buildAboutQuickLinkCard()
        bodyStack.addArrangedSubview(generalSection)
        bodyStack.addArrangedSubview(brightnessSection)
        bodyStack.addArrangedSubview(multiDisplaySection)
        bodyStack.addArrangedSubview(aboutCard)
        for arranged in bodyStack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        }

        docContainer.addSubview(bodyStack)
        scrollView.documentView = docContainer
        root.addSubview(scrollView)

        let footer = makeUnifiedFooterBar(
            leadingIcon: "checkmark.circle",
            leadingText: FoveaL10n.tr("settings.footer.saved", default: "所有偏好设置会即时生效并自动保存"),
            trailingControl: nil
        )
        root.addSubview(footer)
        attachBottomOverflowFade(to: scrollView, documentView: docContainer, in: root, above: footer.topAnchor)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor),

            docContainer.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            docContainer.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            docContainer.topAnchor.constraint(equalTo: clipView.topAnchor),
            docContainer.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            bodyStack.leadingAnchor.constraint(equalTo: docContainer.leadingAnchor, constant: FoveaGestalt.windowPadding),
            bodyStack.trailingAnchor.constraint(equalTo: docContainer.trailingAnchor, constant: -FoveaGestalt.windowPadding),
            bodyStack.topAnchor.constraint(equalTo: docContainer.topAnchor, constant: FoveaGestalt.windowPadding),
            bodyStack.bottomAnchor.constraint(equalTo: docContainer.bottomAnchor, constant: -FoveaGestalt.windowPadding),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: Self.footerHeight)
        ])

        return root
    }

    private func buildAboutQuickLinkCard() -> NSView {
        let card = FoveaCardContainerView()
        card.translatesAutoresizingMaskIntoConstraints = false

        let iconView: NSView
        if Bundle.main.bundleURL.pathExtension == "app",
           let appIcon = NSApp.applicationIconImage {
            let imgView = NSImageView()
            imgView.image = appIcon
            imgView.imageScaling = .scaleProportionallyUpOrDown
            imgView.wantsLayer = true
            imgView.layer?.cornerRadius = FoveaGestalt.controlRadius
            imgView.layer?.cornerCurve = .continuous
            imgView.layer?.masksToBounds = true
            imgView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                imgView.widthAnchor.constraint(equalToConstant: 36),
                imgView.heightAnchor.constraint(equalToConstant: 36)
            ])
            iconView = imgView
        } else {
            iconView = FoveaIconTileView(
                symbolName: "display.2",
                tint: .controlAccentColor,
                pointSize: 17,
                weight: .semibold,
                dimension: 36
            )
        }

        let nameLabel = NSTextField(labelWithString: "Fovea")
        nameLabel.font = FoveaTypography.cardTitle
        nameLabel.textColor = .labelColor

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let versionBadge = FoveaBadgeView(text: "v\(version)", style: .neutral, compact: true)

        let titleRow = NSStackView(views: [nameLabel, versionBadge])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = FoveaGestalt.siblingGap

        let subtitleLabel = NSTextField(labelWithString: FoveaL10n.tr("settings.about.subtitle", default: "纯 Swift + AppKit 原生显示器控制 · GPLv3"))
        subtitleLabel.font = FoveaTypography.caption
        subtitleLabel.textColor = FoveaColor.subtleSubtitle
        subtitleLabel.lineBreakMode = .byTruncatingTail
        aboutSubtitleLabel = subtitleLabel

        let textCol = NSStackView(views: [titleRow, subtitleLabel])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = FoveaGestalt.atomicGap
        textCol.translatesAutoresizingMaskIntoConstraints = false
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let updateButton = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.about.check_update", default: "检查更新"),
            symbolName: "arrow.down.circle",
            height: Self.buttonHeight
        )
        updateButton.onClick = { [weak self] in
            self?.handleCheckForUpdates()
        }
        checkUpdateButton = updateButton

        let systemDisplaysButton = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.about.system_displays", default: "系统显示"),
            symbolName: "display",
            height: Self.buttonHeight
        )
        systemDisplaysButton.onClick = { [weak self] in
            self?.handleOpenSystemDisplaysSettings()
        }

        let buttonStack = NSStackView(views: [updateButton, systemDisplaysButton])
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.spacing = FoveaGestalt.siblingGap
        buttonStack.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(iconView)
        card.addSubview(textCol)
        card.addSubview(buttonStack)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: FoveaSpace.x4),
            iconView.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            iconView.topAnchor.constraint(greaterThanOrEqualTo: card.topAnchor, constant: FoveaSpace.x4),
            iconView.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -FoveaSpace.x4),

            textCol.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: FoveaSpace.x3),
            textCol.trailingAnchor.constraint(lessThanOrEqualTo: buttonStack.leadingAnchor, constant: -FoveaSpace.x3),
            textCol.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            textCol.topAnchor.constraint(greaterThanOrEqualTo: card.topAnchor, constant: FoveaSpace.x4),
            textCol.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -FoveaSpace.x4),

            buttonStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -FoveaSpace.x4),
            buttonStack.centerYAnchor.constraint(equalTo: card.centerYAnchor)
        ])

        return card
    }

    private func buildShortcutsTabView() -> NSView {
        let root = NSView()

        let scrollView = FoveaOverlayScrollView()
        let clipView = FlippedClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let docContainer = FlippedStackContainerView()
        docContainer.translatesAutoresizingMaskIntoConstraints = false

        let bodyStack = NSStackView()
        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = FoveaGestalt.settingsCardGap
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        let keysCard = FoveaCardContainerView()
        keysCard.translatesAutoresizingMaskIntoConstraints = false

        let keysStack = NSStackView()
        keysStack.orientation = .vertical
        keysStack.alignment = .leading
        keysStack.spacing = FoveaGestalt.groupGap
        keysStack.translatesAutoresizingMaskIntoConstraints = false

        let (brightRow, brightSwitch) = makeSettingRow(
            iconName: "sun.max.fill",
            iconTint: .systemOrange,
            title: FoveaL10n.tr("settings.shortcuts.brightness_title", default: "接管亮度按键（F1 / F2）"),
            subtitle: FoveaL10n.tr("settings.shortcuts.brightness_subtitle", default: "使用键盘亮度键控制内置与外接显示器，作用范围由下方目标决定"),
            isOn: settings.interceptBrightnessKeys,
            action: #selector(handleInterceptBrightnessToggled(_:))
        )
        brightnessKeySwitch = brightSwitch

        let (volRow, volSwitch) = makeSettingRow(
            iconName: "speaker.wave.2.fill",
            iconTint: .systemTeal,
            title: FoveaL10n.tr("settings.shortcuts.volume_title", default: "接管音量按键（F10 / F11 / F12）"),
            subtitle: FoveaL10n.tr("settings.shortcuts.volume_subtitle", default: "使用键盘音量键直接控制支持 DDC 的外接显示器硬件音量与静音"),
            isOn: settings.interceptVolumeKeys,
            action: #selector(handleInterceptVolumeToggled(_:))
        )
        volumeKeySwitch = volSwitch

        let (holdBlankRow, holdSwitch) = makeSettingRow(
            iconName: "moon.zzz.fill",
            iconTint: .systemPurple,
            title: FoveaL10n.tr("settings.shortcuts.holdblank_title", default: "长按亮度减 3 秒软熄屏（外接屏）"),
            subtitle: FoveaL10n.tr("settings.shortcuts.holdblank_subtitle", default: "亮度降至最低后，再长按亮度减 3 秒可软熄屏，轻按亮度键即唤醒"),
            isOn: settings.holdBrightnessDownToBlank,
            action: #selector(handleHoldBrightnessBlankToggled(_:))
        )
        holdBlankSwitch = holdSwitch

        let holdConflict = NSTextField(wrappingLabelWithString: FoveaL10n.tr("settings.shortcuts.holdblank_conflict", default: "已开启「低于 0% 夜间软件调光」，长按软熄屏暂不生效（可在「常规」中关闭）"))
        holdConflict.font = FoveaTypography.caption
        holdConflict.textColor = .systemOrange
        holdConflict.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        holdConflict.isHidden = !settings.allowSubZeroDimming
        holdBlankConflictLabel = holdConflict

        let brightnessTargetLabel = NSTextField(labelWithString: FoveaL10n.tr("settings.shortcuts.brightness_target", default: "亮度键作用目标"))
        brightnessTargetLabel.font = FoveaTypography.formLabel
        brightnessTargetLabel.textColor = FoveaColor.formLabel
        let brightTargetPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: true)
        brightTargetPopUp.onSelectTag = { [weak self] idx in
            guard let self, idx >= 0, idx < self.brightnessTargetOptions.count else { return }
            self.settings.brightnessKeyTarget = self.brightnessTargetOptions[idx]
        }
        brightnessTargetPopUp = brightTargetPopUp
        let brightTargetRow = NSStackView(views: [brightnessTargetLabel, brightTargetPopUp])
        brightTargetRow.orientation = .horizontal
        brightTargetRow.alignment = .centerY
        brightTargetRow.spacing = FoveaSpace.x3

        let volumeTargetLabel = NSTextField(labelWithString: FoveaL10n.tr("settings.shortcuts.volume_target", default: "音量键作用目标"))
        volumeTargetLabel.font = FoveaTypography.formLabel
        volumeTargetLabel.textColor = FoveaColor.formLabel
        let volTargetPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: true)
        volTargetPopUp.onSelectTag = { [weak self] idx in
            guard let self, idx >= 0, idx < self.volumeTargetOptions.count else { return }
            self.settings.volumeKeyTarget = self.volumeTargetOptions[idx]
        }
        volumeTargetPopUp = volTargetPopUp
        let volTargetRow = NSStackView(views: [volumeTargetLabel, volTargetPopUp])
        volTargetRow.orientation = .horizontal
        volTargetRow.alignment = .centerY
        volTargetRow.spacing = FoveaSpace.x3

        keysStack.detachesHiddenViews = true
        keysStack.addArrangedSubview(brightRow)
        keysStack.addArrangedSubview(brightTargetRow)
        keysStack.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
        keysStack.addArrangedSubview(volRow)
        keysStack.addArrangedSubview(volTargetRow)
        keysStack.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
        keysStack.addArrangedSubview(holdBlankRow)
        keysStack.addArrangedSubview(holdConflict)
        for arranged in keysStack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: keysStack.widthAnchor).isActive = true
        }

        keysCard.addSubview(keysStack)
        NSLayoutConstraint.activate([
            keysStack.leadingAnchor.constraint(equalTo: keysCard.leadingAnchor, constant: FoveaSpace.x4),
            keysStack.trailingAnchor.constraint(equalTo: keysCard.trailingAnchor, constant: -FoveaSpace.x4),
            keysStack.topAnchor.constraint(equalTo: keysCard.topAnchor, constant: FoveaSpace.x4),
            keysStack.bottomAnchor.constraint(equalTo: keysCard.bottomAnchor, constant: -FoveaSpace.x4)
        ])

        let globalActionsCard = buildGlobalActionHotkeysCard()
        let inputHotkeysCard = buildInputHotkeysCard()

        let axCard = FoveaCardContainerView()
        axCard.translatesAutoresizingMaskIntoConstraints = false

        let iconTile = FoveaIconTileView(symbolName: "hand.raised.fill", tint: .systemOrange)
        axIconTile = iconTile

        let statusTitle = NSTextField(labelWithString: FoveaL10n.tr("settings.ax.title", default: "辅助功能权限"))
        statusTitle.font = FoveaTypography.cardTitle
        statusTitle.textColor = .labelColor

        let statusBadge = FoveaBadgeView(text: FoveaL10n.tr("settings.ax.unauthorized", default: "未授权"), style: .orange)
        axStatusBadge = statusBadge

        let statusHeader = NSView()
        statusHeader.translatesAutoresizingMaskIntoConstraints = false
        statusTitle.translatesAutoresizingMaskIntoConstraints = false
        statusHeader.addSubview(iconTile)
        statusHeader.addSubview(statusTitle)
        statusHeader.addSubview(statusBadge)
        NSLayoutConstraint.activate([
            iconTile.leadingAnchor.constraint(equalTo: statusHeader.leadingAnchor),
            iconTile.topAnchor.constraint(equalTo: statusHeader.topAnchor),
            iconTile.bottomAnchor.constraint(equalTo: statusHeader.bottomAnchor),

            statusTitle.leadingAnchor.constraint(equalTo: iconTile.trailingAnchor, constant: FoveaSpace.x3),
            statusTitle.centerYAnchor.constraint(equalTo: iconTile.centerYAnchor),
            statusTitle.trailingAnchor.constraint(lessThanOrEqualTo: statusBadge.leadingAnchor, constant: -FoveaGestalt.siblingGap),

            statusBadge.trailingAnchor.constraint(equalTo: statusHeader.trailingAnchor),
            statusBadge.centerYAnchor.constraint(equalTo: iconTile.centerYAnchor)
        ])

        let statusSub = NSTextField(wrappingLabelWithString: "")
        statusSub.font = FoveaTypography.caption
        statusSub.textColor = FoveaColor.subtleSubtitle
        statusSub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        axStatusSubtitleLabel = statusSub

        let openSettingsBtn = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.ax.open_settings", default: "打开系统设置"),
            symbolName: "gearshape",
            height: Self.buttonHeight
        )
        openSettingsBtn.configure(
            title: FoveaL10n.tr("settings.ax.open_settings", default: "打开系统设置"),
            symbolName: "gearshape",
            active: true,
            accent: .controlAccentColor
        )
        openSettingsBtn.onClick = { [weak self] in
            self?.handleOpenAccessibilitySettings()
        }

        let requestBtn = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.ax.request", default: "请求授权"),
            symbolName: "lock.open",
            height: Self.buttonHeight
        )
        requestBtn.onClick = { [weak self] in
            self?.handleRequestAccessibility()
        }

        let btnRow = NSStackView(views: [openSettingsBtn, requestBtn])
        btnRow.orientation = .horizontal
        btnRow.alignment = .centerY
        btnRow.spacing = FoveaGestalt.siblingGap

        let axStack = NSStackView(views: [statusHeader, statusSub, btnRow])
        axStack.orientation = .vertical
        axStack.alignment = .leading
        axStack.spacing = FoveaGestalt.groupGap
        axStack.translatesAutoresizingMaskIntoConstraints = false

        statusHeader.widthAnchor.constraint(equalTo: axStack.widthAnchor).isActive = true
        statusSub.widthAnchor.constraint(equalTo: axStack.widthAnchor).isActive = true

        axCard.addSubview(axStack)
        NSLayoutConstraint.activate([
            axStack.leadingAnchor.constraint(equalTo: axCard.leadingAnchor, constant: FoveaSpace.x4),
            axStack.trailingAnchor.constraint(equalTo: axCard.trailingAnchor, constant: -FoveaSpace.x4),
            axStack.topAnchor.constraint(equalTo: axCard.topAnchor, constant: FoveaSpace.x4),
            axStack.bottomAnchor.constraint(equalTo: axCard.bottomAnchor, constant: -FoveaSpace.x4)
        ])

        if !actions.isAccessibilityTrusted() {
            bodyStack.addArrangedSubview(axCard)
        }
        bodyStack.addArrangedSubview(keysCard)
        bodyStack.addArrangedSubview(globalActionsCard)
        bodyStack.addArrangedSubview(inputHotkeysCard)
        if actions.isAccessibilityTrusted() {
            bodyStack.addArrangedSubview(axCard)
        }
        for arranged in bodyStack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        }

        docContainer.addSubview(bodyStack)
        scrollView.documentView = docContainer
        root.addSubview(scrollView)

        let hasBuiltin = actions.currentDisplays().contains(where: \.isBuiltin)
        let shortcutsTip = hasBuiltin
            ? FoveaL10n.tr("settings.shortcuts.footer_builtin", default: "提示：按住 ⌥ 临时调节内置屏，按住 ⌥+⇧ 精细微调")
            : FoveaL10n.tr("settings.shortcuts.footer_external", default: "提示：按住 ⌥+⇧ 可进行精细微调")
        let (footer, footerLabel) = makeUnifiedFooterBarWithLabel(
            leadingIcon: "info.circle",
            leadingText: shortcutsTip,
            trailingControl: nil
        )
        shortcutsFooterLabel = footerLabel
        root.addSubview(footer)
        attachBottomOverflowFade(to: scrollView, documentView: docContainer, in: root, above: footer.topAnchor)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor),

            docContainer.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            docContainer.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            docContainer.topAnchor.constraint(equalTo: clipView.topAnchor),
            docContainer.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            bodyStack.leadingAnchor.constraint(equalTo: docContainer.leadingAnchor, constant: FoveaGestalt.windowPadding),
            bodyStack.trailingAnchor.constraint(equalTo: docContainer.trailingAnchor, constant: -FoveaGestalt.windowPadding),
            bodyStack.topAnchor.constraint(equalTo: docContainer.topAnchor, constant: FoveaGestalt.windowPadding),
            bodyStack.bottomAnchor.constraint(equalTo: docContainer.bottomAnchor, constant: -FoveaGestalt.windowPadding),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: Self.footerHeight)
        ])

        return root
    }

    private func buildGlobalActionHotkeysCard() -> NSView {
        let card = FoveaCardContainerView()
        card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = FoveaGestalt.siblingGap
        stack.translatesAutoresizingMaskIntoConstraints = false

        let iconTile = FoveaIconTileView(symbolName: "command.square.fill", tint: .systemBlue)
        let titleLabel = NSTextField(labelWithString: FoveaL10n.tr("settings.shortcuts.global_title", default: "全局控制与预设快捷键"))
        titleLabel.font = FoveaTypography.cardTitle
        titleLabel.textColor = .labelColor
        let zeroAXBadge = FoveaBadgeView(text: FoveaL10n.tr("settings.shortcuts.no_ax", default: "免辅助功能权限"), style: .green, compact: true)

        let headRow = NSStackView(views: [iconTile, titleLabel, NSView(), zeroAXBadge])
        headRow.orientation = .horizontal
        headRow.alignment = .centerY
        headRow.spacing = FoveaSpace.x3

        stack.addArrangedSubview(headRow)
        stack.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))

        globalHotkeyRecorderButtons.removeAll()
        globalHotkeyClearButtons.removeAll()
        for action in GlobalActionHotkey.allCases {
            let nameLabel = NSTextField(labelWithString: action.displayName)
            nameLabel.font = FoveaTypography.settingTitle
            nameLabel.textColor = .labelColor

            let recorderBtn = FoveaActionPillButton(
                title: "点击录制",
                symbolName: nil,
                height: FoveaGestalt.compactButtonHeight
            )
            recorderBtn.onClick = { [weak self] in
                self?.toggleHotkeyRecording(for: .globalAction(action))
            }
            globalHotkeyRecorderButtons[action] = recorderBtn

            let clearBtn = FoveaIconButton(
                symbolName: "xmark",
                accessibilityLabel: "清除 \(action.displayName) 快捷键",
                tooltip: "清除快捷键",
                pointSize: 10,
                weight: .semibold,
                dimension: FoveaGestalt.compactButtonHeight
            )
            clearBtn.onClick = { [weak self] in
                self?.clearHotkeyBinding(for: .globalAction(action))
            }
            globalHotkeyClearButtons[action] = clearBtn

            let row = NSStackView(views: [nameLabel, NSView(), recorderBtn, clearBtn])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = FoveaGestalt.siblingGap
            stack.addArrangedSubview(row)
        }

        presetHotkeyRecorderButtons.removeAll()
        presetHotkeyClearButtons.removeAll()
        let savedPresets = PresetService.shared.presets
        if !savedPresets.isEmpty {
            stack.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
            for preset in savedPresets {
                let nameLabel = NSTextField(labelWithString: "预设：\(preset.name)")
                nameLabel.font = FoveaTypography.settingTitle
                nameLabel.textColor = .labelColor
                nameLabel.lineBreakMode = .byTruncatingTail

                let recorderBtn = FoveaActionPillButton(
                    title: "点击录制",
                    symbolName: nil,
                    height: FoveaGestalt.compactButtonHeight
                )
                recorderBtn.onClick = { [weak self] in
                    self?.toggleHotkeyRecording(for: .preset(preset.id))
                }
                presetHotkeyRecorderButtons[preset.id] = recorderBtn

                let clearBtn = FoveaIconButton(
                    symbolName: "xmark",
                    accessibilityLabel: "清除预设 \(preset.name) 快捷键",
                    tooltip: "清除快捷键",
                    pointSize: 10,
                    weight: .semibold,
                    dimension: FoveaGestalt.compactButtonHeight
                )
                clearBtn.onClick = { [weak self] in
                    self?.clearHotkeyBinding(for: .preset(preset.id))
                }
                presetHotkeyClearButtons[preset.id] = clearBtn

                let row = NSStackView(views: [nameLabel, NSView(), recorderBtn, clearBtn])
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = FoveaGestalt.siblingGap
                stack.addArrangedSubview(row)
            }
        }

        for arranged in stack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: FoveaSpace.x4),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -FoveaSpace.x4),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: FoveaSpace.x4),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -FoveaSpace.x4)
        ])

        return card
    }

    private func buildInputHotkeysCard() -> NSView {
        let card = FoveaCardContainerView()
        card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = FoveaGestalt.siblingGap
        stack.translatesAutoresizingMaskIntoConstraints = false

        let iconTile = FoveaIconTileView(symbolName: "cable.connector", tint: .systemIndigo)
        let titleLabel = NSTextField(labelWithString: FoveaL10n.tr("settings.shortcuts.input_title", default: "全局信号源快捷键"))
        titleLabel.font = FoveaTypography.cardTitle
        titleLabel.textColor = .labelColor
        let zeroAXBadge = FoveaBadgeView(text: FoveaL10n.tr("settings.shortcuts.no_ax", default: "免辅助功能权限"), style: .green, compact: true)

        let headRow = NSStackView(views: [iconTile, titleLabel, NSView(), zeroAXBadge])
        headRow.orientation = .horizontal
        headRow.alignment = .centerY
        headRow.spacing = FoveaSpace.x3

        let targetLabel = NSTextField(labelWithString: FoveaL10n.tr("settings.shortcuts.target", default: "作用目标"))
        targetLabel.font = FoveaTypography.formLabel
        targetLabel.textColor = FoveaColor.formLabel

        let targetPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: true)
        targetPopUp.onSelectTag = { [weak self] idx in
            guard let self, idx >= 0, idx < self.hotkeyTargetOptions.count else { return }
            self.settings.inputHotkeyTarget = self.hotkeyTargetOptions[idx]
        }
        hotkeyTargetPopUp = targetPopUp

        let targetRow = NSStackView(views: [targetLabel, targetPopUp])
        targetRow.orientation = .horizontal
        targetRow.alignment = .centerY
        targetRow.spacing = FoveaSpace.x3

        stack.addArrangedSubview(headRow)
        stack.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
        stack.addArrangedSubview(targetRow)
        stack.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))

        hotkeyRecorderButtons.removeAll()
        hotkeyClearButtons.removeAll()
        for action in InputHotkeyAction.allCases {
            let nameLabel = NSTextField(labelWithString: action.displayName)
            nameLabel.font = FoveaTypography.settingTitle
            nameLabel.textColor = .labelColor

            let recorderBtn = FoveaActionPillButton(
                title: "点击录制",
                symbolName: nil,
                height: FoveaGestalt.compactButtonHeight
            )
            recorderBtn.onClick = { [weak self] in
                self?.toggleHotkeyRecording(for: .input(action))
            }
            hotkeyRecorderButtons[action] = recorderBtn

            let clearBtn = FoveaIconButton(
                symbolName: "xmark",
                accessibilityLabel: "清除 \(action.displayName) 快捷键",
                tooltip: "清除快捷键",
                pointSize: 10,
                weight: .semibold,
                dimension: FoveaGestalt.compactButtonHeight
            )
            clearBtn.onClick = { [weak self] in
                self?.clearHotkeyBinding(for: .input(action))
            }
            hotkeyClearButtons[action] = clearBtn

            let row = NSStackView(views: [nameLabel, NSView(), recorderBtn, clearBtn])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = FoveaGestalt.siblingGap
            stack.addArrangedSubview(row)
        }

        for arranged in stack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: FoveaSpace.x4),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -FoveaSpace.x4),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: FoveaSpace.x4),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -FoveaSpace.x4)
        ])

        refreshAllHotkeysUI()
        return card
    }

    private func buildDisplaysTabView() -> NSView {
        let root = NSView()

        let selectorScroll = FoveaOverlayScrollView()
        selectorScroll.drawsBackground = false
        selectorScroll.borderType = .noBorder
        selectorScroll.hasHorizontalScroller = true
        selectorScroll.hasVerticalScroller = false
        selectorScroll.autohidesScrollers = true
        selectorScroll.horizontalScroller?.controlSize = .mini
        selectorScroll.translatesAutoresizingMaskIntoConstraints = false

        let selectorDoc = NSView()
        selectorDoc.translatesAutoresizingMaskIntoConstraints = false

        let selectorStack = NSStackView()
        selectorStack.orientation = .horizontal
        selectorStack.alignment = .centerY
        selectorStack.spacing = FoveaGestalt.siblingGap
        selectorStack.translatesAutoresizingMaskIntoConstraints = false
        displaySelectorStack = selectorStack

        selectorDoc.addSubview(selectorStack)
        selectorScroll.documentView = selectorDoc
        root.addSubview(selectorScroll)

        let cardScroll = FoveaOverlayScrollView()
        let cardClip = FlippedClipView()
        cardClip.drawsBackground = false
        cardScroll.contentView = cardClip
        cardScroll.drawsBackground = false
        cardScroll.borderType = .noBorder
        cardScroll.hasVerticalScroller = true
        cardScroll.hasHorizontalScroller = false
        cardScroll.autohidesScrollers = true
        cardScroll.translatesAutoresizingMaskIntoConstraints = false
        displayCardScrollView = cardScroll

        let cardHost = FlippedStackContainerView()
        cardHost.translatesAutoresizingMaskIntoConstraints = false
        displayCardHost = cardHost
        cardScroll.documentView = cardHost
        root.addSubview(cardScroll)

        let identifyButton = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.displays.identify", default: "识别屏幕"),
            symbolName: "number.square",
            height: Self.selectorPillHeight
        )
        identifyButton.onClick = { [weak self] in
            self?.actions.onIdentifyScreensRequested()
        }
        identifyButton.translatesAutoresizingMaskIntoConstraints = false
        identifyButton.setContentHuggingPriority(.required, for: .horizontal)
        identifyButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        root.addSubview(identifyButton)

        let exportLogButton = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.displays.export_log", default: "导出日志"),
            symbolName: "square.and.arrow.up",
            height: Self.buttonHeight
        )
        exportLogButton.onClick = { [weak self] in
            self?.handleExportDiagnosticsLog()
        }

        let copyButton = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.displays.copy_diag", default: "复制诊断"),
            symbolName: "doc.on.doc",
            height: Self.buttonHeight
        )
        copyButton.onClick = { [weak self] in
            self?.handleCopyDiagnostics()
        }
        copyDiagnosticsButton = copyButton

        let footerActions = NSStackView(views: [exportLogButton, copyButton])
        footerActions.orientation = .horizontal
        footerActions.alignment = .centerY
        footerActions.spacing = FoveaGestalt.siblingGap

        let footer = makeUnifiedFooterBar(
            leadingIcon: nil,
            leadingText: FoveaL10n.tr("settings.displays.privacy_note", default: "诊断日志不含个人隐私"),
            trailingControl: footerActions
        )
        root.addSubview(footer)
        attachBottomOverflowFade(to: cardScroll, documentView: cardHost, in: root, above: footer.topAnchor)

        NSLayoutConstraint.activate([
            selectorScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: FoveaGestalt.windowPadding),
            selectorScroll.trailingAnchor.constraint(equalTo: identifyButton.leadingAnchor, constant: -FoveaGestalt.siblingGap),
            selectorScroll.topAnchor.constraint(equalTo: root.topAnchor, constant: FoveaGestalt.windowPadding),
            selectorScroll.heightAnchor.constraint(equalToConstant: Self.selectorPillHeight),

            identifyButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -FoveaGestalt.windowPadding),
            identifyButton.centerYAnchor.constraint(equalTo: selectorScroll.centerYAnchor),

            selectorDoc.leadingAnchor.constraint(equalTo: selectorScroll.contentView.leadingAnchor),
            selectorDoc.topAnchor.constraint(equalTo: selectorScroll.contentView.topAnchor),
            selectorDoc.bottomAnchor.constraint(equalTo: selectorScroll.contentView.bottomAnchor),
            selectorDoc.heightAnchor.constraint(equalTo: selectorScroll.heightAnchor),

            selectorStack.leadingAnchor.constraint(equalTo: selectorDoc.leadingAnchor),
            selectorStack.trailingAnchor.constraint(equalTo: selectorDoc.trailingAnchor),
            selectorStack.centerYAnchor.constraint(equalTo: selectorDoc.centerYAnchor),

            cardScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            cardScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            cardScroll.topAnchor.constraint(equalTo: selectorScroll.bottomAnchor, constant: FoveaGestalt.settingsCardGap),
            cardScroll.bottomAnchor.constraint(equalTo: footer.topAnchor),

            cardHost.leadingAnchor.constraint(equalTo: cardClip.leadingAnchor),
            cardHost.trailingAnchor.constraint(equalTo: cardClip.trailingAnchor),
            cardHost.topAnchor.constraint(equalTo: cardClip.topAnchor),
            cardHost.widthAnchor.constraint(equalTo: cardScroll.widthAnchor),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: Self.footerHeight)
        ])

        rebuildDisplaysSelectionUI(preserveScrollPosition: false)
        return root
    }

    private func makeSettingsSectionCard(title: String, rows: [[NSView]]) -> NSView {
        let wrapper = NSStackView()
        wrapper.orientation = .vertical
        wrapper.alignment = .leading
        wrapper.spacing = FoveaGestalt.siblingGap
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let headerLabel = NSTextField(labelWithString: title)
        headerLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        headerLabel.textColor = FoveaColor.subtleSubtitle
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        let headerWrap = NSView()
        headerWrap.translatesAutoresizingMaskIntoConstraints = false
        headerWrap.addSubview(headerLabel)
        NSLayoutConstraint.activate([
            headerLabel.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor, constant: FoveaSpace.x1),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerWrap.trailingAnchor),
            headerLabel.topAnchor.constraint(equalTo: headerWrap.topAnchor),
            headerLabel.bottomAnchor.constraint(equalTo: headerWrap.bottomAnchor)
        ])

        let card = FoveaCardContainerView()
        card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = FoveaGestalt.groupGap
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false

        for (groupIdx, group) in rows.enumerated() {
            if groupIdx > 0 {
                stack.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
            }
            for row in group {
                stack.addArrangedSubview(row)
            }
        }
        for arranged in stack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: FoveaSpace.x4),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -FoveaSpace.x4),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: FoveaSpace.x4),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -FoveaSpace.x4)
        ])

        wrapper.addArrangedSubview(headerWrap)
        wrapper.addArrangedSubview(card)
        headerWrap.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
        card.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
        return wrapper
    }

    private func attachBottomOverflowFade(
        to scrollView: FoveaOverlayScrollView,
        documentView: NSView,
        in container: NSView,
        above bottomAnchor: NSLayoutYAxisAnchor
    ) {
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        documentView.postsFrameChangedNotifications = true

        let fadeView = FoveaBottomOverflowFadeView(hairlineInset: 0)
        fadeView.translatesAutoresizingMaskIntoConstraints = false
        fadeView.isHidden = true
        container.addSubview(fadeView)

        NSLayoutConstraint.activate([
            fadeView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            fadeView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            fadeView.bottomAnchor.constraint(equalTo: bottomAnchor),
            fadeView.heightAnchor.constraint(equalToConstant: FoveaSpace.x5)
        ])

        let updateFade: @MainActor () -> Void = { [weak scrollView, weak documentView, weak fadeView] in
            guard let scrollView, let documentView, let fadeView else { return }
            let visibleHeight = scrollView.contentView.bounds.height
            guard visibleHeight > 0 else {
                fadeView.isHidden = true
                return
            }
            let docHeight = documentView.bounds.height
            let visibleBottom = scrollView.contentView.bounds.origin.y + visibleHeight
            fadeView.isHidden = !((docHeight - visibleBottom) > 6)
        }

        scrollView.onDidTile = {
            MainActor.assumeIsolated {
                updateFade()
            }
        }

        let boundsToken = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated { updateFade() }
        }
        let clipFrameToken = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: scrollView.contentView,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated { updateFade() }
        }
        let docFrameToken = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: documentView,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated { updateFade() }
        }
        tabScrollObservers.append(contentsOf: [boundsToken, clipFrameToken, docFrameToken])
        DispatchQueue.main.async {
            updateFade()
        }
    }

    private func makeUnifiedFooterBar(
        leadingIcon: String?,
        leadingText: String,
        trailingControl: NSView?
    ) -> NSView {
        makeUnifiedFooterBarWithLabel(
            leadingIcon: leadingIcon,
            leadingText: leadingText,
            trailingControl: trailingControl
        ).0
    }

    private func makeUnifiedFooterBarWithLabel(
        leadingIcon: String?,
        leadingText: String,
        trailingControl: NSView?
    ) -> (NSView, NSTextField) {
        let bar = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false

        let topHairline = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)
        bar.addSubview(topHairline)

        let textLabel = NSTextField(labelWithString: leadingText)
        textLabel.font = FoveaTypography.caption
        textLabel.textColor = FoveaColor.subtleSubtitle
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        var leadingViews: [NSView] = []
        if let leadingIcon {
            let icon = NSImageView()
            icon.image = foveaCenteredSymbolImage(leadingIcon, pointSize: 12, weight: .medium, boxSize: 14)
            icon.imageScaling = .scaleNone
            icon.contentTintColor = FoveaColor.subtleSubtitle
            icon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 14),
                icon.heightAnchor.constraint(equalToConstant: 14)
            ])
            leadingViews.append(icon)
        }
        leadingViews.append(textLabel)

        let leadingStack = NSStackView(views: leadingViews)
        leadingStack.orientation = .horizontal
        leadingStack.alignment = .centerY
        leadingStack.spacing = FoveaGestalt.atomicGap + 2
        leadingStack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(leadingStack)

        var constraints: [NSLayoutConstraint] = [
            topHairline.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            topHairline.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            topHairline.topAnchor.constraint(equalTo: bar.topAnchor),

            leadingStack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: FoveaGestalt.windowPadding),
            leadingStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ]

        if let trailingControl {
            trailingControl.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(trailingControl)
            constraints.append(contentsOf: [
                trailingControl.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -FoveaGestalt.windowPadding),
                trailingControl.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
                leadingStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingControl.leadingAnchor, constant: -FoveaSpace.x3)
            ])
        } else {
            constraints.append(
                leadingStack.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor, constant: -FoveaGestalt.windowPadding)
            )
        }

        NSLayoutConstraint.activate(constraints)
        return (bar, textLabel)
    }

    private func rebuildDisplaysSelectionUI(preserveScrollPosition: Bool) {
        guard let selectorStack = displaySelectorStack, let cardHost = displayCardHost else { return }

        let savedOrigin = preserveScrollPosition ? displayCardScrollView?.contentView.bounds.origin : nil
        let displays = actions.currentDisplays().filter { !$0.isVirtual }

        foveaWithoutImplicitLayerActions {
            selectorStack.arrangedSubviews.forEach {
                selectorStack.removeArrangedSubview($0)
                $0.removeFromSuperview()
            }
            cardHost.subviews.forEach { $0.removeFromSuperview() }

            guard !displays.isEmpty else {
                selectedDisplayUUID = nil
                let emptyCard = buildEmptyDisplaysCard()
                cardHost.addSubview(emptyCard)
                NSLayoutConstraint.activate([
                    emptyCard.leadingAnchor.constraint(equalTo: cardHost.leadingAnchor, constant: FoveaGestalt.windowPadding),
                    emptyCard.trailingAnchor.constraint(equalTo: cardHost.trailingAnchor, constant: -FoveaGestalt.windowPadding),
                    emptyCard.topAnchor.constraint(equalTo: cardHost.topAnchor),
                    emptyCard.bottomAnchor.constraint(equalTo: cardHost.bottomAnchor, constant: -FoveaGestalt.windowPadding)
                ])
                cardHost.layoutSubtreeIfNeeded()
                return
            }

            if let existing = selectedDisplayUUID,
               displays.contains(where: { $0.displayUUID == existing }) {
                selectedDisplayUUID = existing
            } else {
                selectedDisplayUUID = displays.first(where: { !$0.isBuiltin })?.displayUUID ?? displays[0].displayUUID
            }

            for display in displays {
                let isSelected = (display.displayUUID == selectedDisplayUUID)
                let symbol = display.isBuiltin ? "laptopcomputer" : "display"
                let pillTitle = display.spatialTag.map { "\(display.name)（\($0)）" } ?? display.name
                let pill = FoveaActionPillButton(
                    title: pillTitle,
                    symbolName: symbol,
                    height: Self.selectorPillHeight
                )
                pill.configure(
                    title: pillTitle,
                    symbolName: symbol,
                    active: isSelected,
                    accent: .controlAccentColor
                )
                let targetUUID = display.displayUUID
                pill.onClick = { [weak self] in
                    guard let self, self.selectedDisplayUUID != targetUUID else { return }
                    self.selectedDisplayUUID = targetUUID
                    self.rebuildDisplaysSelectionUI(preserveScrollPosition: false)
                }
                selectorStack.addArrangedSubview(pill)
            }

            let selectedDisplay = displays.first(where: { $0.displayUUID == selectedDisplayUUID }) ?? displays[0]
            let card = buildDisplayAdvancedCard(for: selectedDisplay)
            cardHost.addSubview(card)
            NSLayoutConstraint.activate([
                card.leadingAnchor.constraint(equalTo: cardHost.leadingAnchor, constant: FoveaGestalt.windowPadding),
                card.trailingAnchor.constraint(equalTo: cardHost.trailingAnchor, constant: -FoveaGestalt.windowPadding),
                card.topAnchor.constraint(equalTo: cardHost.topAnchor),
                card.bottomAnchor.constraint(equalTo: cardHost.bottomAnchor, constant: -FoveaGestalt.windowPadding)
            ])

            cardHost.layoutSubtreeIfNeeded()
            if let scrollView = displayCardScrollView {
                let clipView = scrollView.contentView
                let maxY = max(0, cardHost.bounds.height - clipView.bounds.height)
                let targetY = savedOrigin.map { min(maxY, max(0, $0.y)) } ?? 0
                clipView.setBoundsOrigin(NSPoint(x: 0, y: targetY))
                scrollView.reflectScrolledClipView(clipView)
            }
        }
    }

    private func buildEmptyDisplaysCard() -> NSView {
        let card = FoveaCardContainerView()
        card.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "未检测到连接的显示器。")
        label.font = FoveaTypography.settingTitle
        label.textColor = FoveaColor.subtleSubtitle
        label.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(label)

        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            label.topAnchor.constraint(equalTo: card.topAnchor, constant: FoveaSpace.x6),
            label.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -FoveaSpace.x6)
        ])
        return card
    }

    private func buildDisplayAdvancedCard(for display: DisplayInfo) -> NSView {
        let card = FoveaCardContainerView()
        card.translatesAutoresizingMaskIntoConstraints = false

        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = FoveaGestalt.groupGap
        inner.translatesAutoresizingMaskIntoConstraints = false

        let isDDCReady = !display.isBuiltin && display.ddcSupported && !display.ddcDisabledByUser
        let iconTile = FoveaIconTileView(
            symbolName: display.isBuiltin ? "laptopcomputer" : "display",
            tint: display.isBuiltin ? .systemBlue : (isDDCReady ? .systemGreen : .systemGray)
        )

        let titleLabel = NSTextField(labelWithString: display.name)
        titleLabel.font = FoveaTypography.cardTitle
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let metaText = FoveaL10n.trFormat(
            "settings.displays.meta_format",
            default: "原生 %d×%d · Vendor 0x%04X · Product 0x%04X",
            display.nativeWidth,
            display.nativeHeight,
            display.vendorID,
            display.productID
        )
        let metaLabel = NSTextField(labelWithString: metaText)
        metaLabel.font = FoveaTypography.cardSubtitle
        metaLabel.textColor = FoveaColor.subtleSubtitle
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.maximumNumberOfLines = 1
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleCol = NSStackView(views: [titleLabel, metaLabel])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = FoveaGestalt.atomicGap
        titleCol.translatesAutoresizingMaskIntoConstraints = false

        let badgeText: String
        let badgeStyle: FoveaBadgeView.Style
        if display.isBuiltin {
            badgeText = FoveaL10n.tr("settings.displays.badge_builtin", default: "内置原生")
            badgeStyle = .neutral
        } else if isDDCReady {
            badgeText = FoveaL10n.tr("settings.displays.badge_ddc_ready", default: "DDC 就绪")
            badgeStyle = .green
        } else {
            badgeText = FoveaL10n.tr("settings.displays.badge_software", default: "软件调光")
            badgeStyle = .neutral
        }
        let kindBadge = FoveaBadgeView(text: badgeText, style: badgeStyle)

        let headRow = NSView()
        headRow.translatesAutoresizingMaskIntoConstraints = false
        headRow.addSubview(iconTile)
        headRow.addSubview(titleCol)
        headRow.addSubview(kindBadge)

        NSLayoutConstraint.activate([
            iconTile.leadingAnchor.constraint(equalTo: headRow.leadingAnchor),
            iconTile.centerYAnchor.constraint(equalTo: headRow.centerYAnchor),

            titleCol.leadingAnchor.constraint(equalTo: iconTile.trailingAnchor, constant: FoveaSpace.x3),
            titleCol.trailingAnchor.constraint(lessThanOrEqualTo: kindBadge.leadingAnchor, constant: -FoveaSpace.x3),
            titleCol.topAnchor.constraint(equalTo: headRow.topAnchor),
            titleCol.bottomAnchor.constraint(equalTo: headRow.bottomAnchor),

            kindBadge.trailingAnchor.constraint(equalTo: headRow.trailingAnchor),
            kindBadge.centerYAnchor.constraint(equalTo: headRow.centerYAnchor)
        ])

        inner.addArrangedSubview(headRow)

        if display.isBuiltin {
            inner.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
            let note = NSTextField(wrappingLabelWithString: FoveaL10n.tr("settings.displays.builtin_note", default: "内置显示器由 macOS 原生管理亮度与音频，无需 DDC/CI 高级覆盖配置。"))
            note.font = FoveaTypography.caption
            note.textColor = FoveaColor.subtleSubtitle
            inner.addArrangedSubview(note)
            inner.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
            inner.addArrangedSubview(buildManualMaxNitsRow(for: display))
        } else {
            inner.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))

            let uuid = display.displayUUID
            let isDDCDisabled = settings.isDDCDisabled(for: uuid)
            let isSoftBrightness = settings.isBrightnessSoftwareForced(for: uuid)
            let currentDDCMode = isDDCDisabled ? 2 : (isSoftBrightness ? 1 : 0)

            let ddcPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false)
            let ddcMenu = NSMenu()
            let ddcTitles = [
                FoveaL10n.tr("settings.displays.ddc_auto", default: "自动（硬件 DDC）"),
                FoveaL10n.tr("settings.displays.ddc_soft_brightness", default: "仅亮度软件调光"),
                FoveaL10n.tr("settings.displays.ddc_disabled", default: "禁用硬件 DDC")
            ]
            for (idx, title) in ddcTitles.enumerated() {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.tag = idx
                if idx == currentDDCMode { item.state = .on }
                ddcMenu.addItem(item)
            }
            ddcPopUp.setMenu(ddcMenu)
            ddcPopUp.selectItem(withTag: currentDDCMode)
            ddcPopUp.onSelectTag = { [weak self] tag in
                self?.applyDDCControlMode(tag, for: uuid)
            }
            let ddcModeRow = wrapSettingRow(
                iconTile: nil,
                title: FoveaL10n.tr("settings.displays.ddc_mode_title", default: "硬件控制与调光方式"),
                subtitle: FoveaL10n.tr("settings.displays.ddc_mode_subtitle", default: "调节亮度无反应、闪烁或卡顿时，可切换仅亮度软件调光或完全禁用 DDC"),
                control: ddcPopUp
            )

            let isVolDisabled = settings.isVolumeDisabled(for: uuid)
            let isVolForced = settings.isVolumeForced(for: uuid)
            let currentVolMode = isVolDisabled ? 2 : (isVolForced ? 1 : 0)

            let volPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false)
            let volMenu = NSMenu()
            let volTitles = [
                FoveaL10n.tr("settings.displays.vol_auto", default: "自动探测"),
                FoveaL10n.tr("settings.displays.vol_force", default: "强制启用（兼容）"),
                FoveaL10n.tr("settings.displays.vol_disable", default: "隐藏并禁用")
            ]
            for (idx, title) in volTitles.enumerated() {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.tag = idx
                if idx == currentVolMode { item.state = .on }
                volMenu.addItem(item)
            }
            volPopUp.setMenu(volMenu)
            volPopUp.selectItem(withTag: currentVolMode)
            volPopUp.isEnabled = !isDDCDisabled
            volPopUp.onSelectTag = { [weak self] tag in
                self?.applyVolumeControlMode(tag, for: uuid)
            }
            let volSubtitle = isDDCDisabled
                ? FoveaL10n.tr("settings.displays.vol_ddc_disabled", default: "已禁用硬件 DDC，显示器硬件音量控制暂不可用")
                : FoveaL10n.tr("settings.displays.vol_mode_subtitle", default: "显示器带扬声器但未显示音量条时可选强制启用，无需硬件音量则隐藏")
            let volumeModeRow = wrapSettingRow(
                iconTile: nil,
                title: FoveaL10n.tr("settings.displays.vol_mode_title", default: "显示器音量控制"),
                subtitle: volSubtitle,
                control: volPopUp
            )

            inner.addArrangedSubview(ddcModeRow)
            inner.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
            inner.addArrangedSubview(volumeModeRow)
            inner.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
            inner.addArrangedSubview(buildManualMaxNitsRow(for: display))
            inner.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
            inner.addArrangedSubview(buildManualDiagonalRow(for: display))
            inner.addArrangedSubview(FoveaSeparatorView(thickness: 0.5, alpha: 0.08))
            inner.addArrangedSubview(buildCustomInputPortsSection(for: display))
        }

        for arranged in inner.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: FoveaSpace.x4),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -FoveaSpace.x4),
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: FoveaSpace.x4),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -FoveaSpace.x4)
        ])

        return card
    }

    private func makeSettingRow(
        iconName: String,
        iconTint: NSColor,
        title: String,
        subtitle: String,
        isOn: Bool,
        action: Selector
    ) -> (NSView, NSSwitch) {
        let toggle = NSSwitch()
        toggle.controlSize = .small
        toggle.state = isOn ? .on : .off
        toggle.target = self
        toggle.action = action
        let tile = FoveaIconTileView(symbolName: iconName, tint: iconTint)
        return (wrapSettingRow(iconTile: tile, title: title, subtitle: subtitle, control: toggle), toggle)
    }

    private func wrapSettingRow(
        iconTile: FoveaIconTileView?,
        title: String,
        subtitle: String,
        control: NSView
    ) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = FoveaTypography.settingTitle
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitleLabel = NSTextField(wrappingLabelWithString: subtitle)
        subtitleLabel.font = FoveaTypography.caption
        subtitleLabel.textColor = FoveaColor.subtleSubtitle
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textCol = NSStackView(views: [titleLabel, subtitleLabel])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = FoveaGestalt.atomicGap
        textCol.translatesAutoresizingMaskIntoConstraints = false
        textCol.setContentHuggingPriority(.init(1), for: .horizontal)
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addSubview(textCol)
        row.addSubview(control)

        let tightHeight = row.heightAnchor.constraint(equalTo: textCol.heightAnchor)
        tightHeight.priority = .defaultHigh

        var constraints: [NSLayoutConstraint] = [
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            textCol.trailingAnchor.constraint(equalTo: control.leadingAnchor, constant: -FoveaGestalt.sectionGap),
            textCol.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
            textCol.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
            textCol.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualTo: textCol.heightAnchor),
            tightHeight
        ]

        row.setContentHuggingPriority(.required, for: .vertical)

        if let iconTile {
            row.addSubview(iconTile)
            constraints.append(contentsOf: [
                iconTile.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                iconTile.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                row.heightAnchor.constraint(greaterThanOrEqualTo: iconTile.heightAnchor),
                textCol.leadingAnchor.constraint(equalTo: iconTile.trailingAnchor, constant: FoveaSpace.x3)
            ])
        } else {
            constraints.append(textCol.leadingAnchor.constraint(equalTo: row.leadingAnchor))
        }

        NSLayoutConstraint.activate(constraints)
        return row
    }

    private func installObservers() {
        displaysObserverToken = NotificationCenter.default.addObserver(
            forName: .foveaDisplaysDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.isVisible == true else { return }
                if self.activeTab == .displays {
                    self.rebuildDisplaysSelectionUI(preserveScrollPosition: true)
                } else if self.activeTab == .shortcuts {
                    self.refreshInputHotkeysUI()
                }
            }
        }

        settingsObserverToken = NotificationCenter.default.addObserver(
            forName: .foveaSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.isVisible == true else { return }
                self.refreshDynamicStates()
            }
        }
    }

    private func refreshDynamicStates() {
        let launchEnabled = actions.isLaunchAtLoginEnabled()
        let needsApproval = actions.launchAtLoginRequiresApproval()
        launchAtLoginSwitch?.state = (launchEnabled || needsApproval) ? .on : .off
        if needsApproval {
            launchTransientError = nil
            launchStatusLabel?.stringValue = "需要在「系统设置 → 通用 → 登录项」中允许 Fovea 在后台运行。"
            launchStatusLabel?.isHidden = false
        } else if let err = launchTransientError {
            launchStatusLabel?.stringValue = err
            launchStatusLabel?.isHidden = false
        } else {
            launchStatusLabel?.isHidden = true
        }

        if let checkBtn = checkUpdateButton {
            checkBtn.isBusy = updateInProgress
        }
        if let status = lastUpdateStatusText {
            aboutSubtitleLabel?.stringValue = status
        }

        showOSDSwitch?.state = settings.showOSD ? .on : .off
        smoothBrightnessSwitch?.state = settings.smoothBrightnessChanges ? .on : .off
        combinedBrightnessSwitch?.state = settings.showCombinedBrightnessSlider ? .on : .off
        matchLuminanceSwitch?.state = settings.matchBrightnessByLuminance ? .on : .off
        autoBrightnessSwitch?.state = settings.autoBrightnessEnabled ? .on : .off
        autoBrightnessRelativeSwitch?.state = settings.autoBrightnessRelativeMode ? .on : .off
        autoBrightnessRelativeSwitch?.isEnabled = settings.autoBrightnessEnabled
        subZeroDimmingSwitch?.state = settings.allowSubZeroDimming ? .on : .off
        autoRestoreAlignmentSwitch?.state = settings.autoRestoreAlignmentLayout ? .on : .off
        edgeCrossingSwitch?.state = settings.edgeCrossingEnabled ? .on : .off
        kvmDisconnectSwitch?.state = settings.disconnectOnInputSwitch ? .on : .off
        dockedBuiltinOffSwitch?.state = settings.autoDisableBuiltinWhenDocked ? .on : .off
        brightnessKeySwitch?.state = settings.interceptBrightnessKeys ? .on : .off
        volumeKeySwitch?.state = settings.interceptVolumeKeys ? .on : .off
        holdBlankSwitch?.state = settings.holdBrightnessDownToBlank ? .on : .off
        holdBlankSwitch?.isEnabled = !settings.allowSubZeroDimming
        holdBlankConflictLabel?.isHidden = !settings.allowSubZeroDimming
        if let footerLabel = shortcutsFooterLabel {
            let hasBuiltin = actions.currentDisplays().contains(where: \.isBuiltin)
            footerLabel.stringValue = hasBuiltin
                ? FoveaL10n.tr("settings.shortcuts.footer_builtin", default: "提示：按住 ⌥ 临时调节内置屏，按住 ⌥+⇧ 精细微调")
                : FoveaL10n.tr("settings.shortcuts.footer_external", default: "提示：按住 ⌥+⇧ 可进行精细微调")
        }
        refreshAllHotkeysUI()
        refreshAccessibilityUI()
        if activeTab == .displays && !isUpdatingDisplayAdvancedSetting {
            rebuildDisplaysSelectionUI(preserveScrollPosition: true)
        }
    }

    private func refreshToolbarLocalization() {
        guard let items = window?.toolbar?.items else { return }
        for item in items {
            if let tab = Tab(rawValue: item.itemIdentifier.rawValue) {
                item.label = tab.title
                item.paletteLabel = tab.title
                item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
            }
        }
        window?.title = "Fovea · \(activeTab.title)"
    }

    private func refreshAccessibilityUI() {
        let trusted = actions.isAccessibilityTrusted()
        axIconTile?.setSymbol(
            trusted ? "checkmark.shield.fill" : "hand.raised.fill",
            tint: trusted ? .systemGreen : .systemOrange
        )
        axStatusBadge?.set(
            text: trusted
                ? FoveaL10n.tr("settings.ax.authorized", default: "已授权")
                : FoveaL10n.tr("settings.ax.unauthorized", default: "未授权"),
            style: trusted ? .green : .orange
        )
        if trusted {
            axStatusSubtitleLabel?.stringValue = FoveaL10n.tr("settings.ax.subtitle_ok", default: "Fovea 已获得辅助功能权限，键盘亮度与音量媒体键接管可正常工作。")
        } else {
            axStatusSubtitleLabel?.stringValue = FoveaL10n.tr("settings.ax.subtitle_missing", default: "需要在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 Fovea，才能接管 F1/F2 亮度键与 F10/F11/F12 音量键。")
        }
    }

    private func startAccessibilityPollingIfNeeded() {
        stopAccessibilityPolling()
        guard window?.isVisible == true, activeTab == .shortcuts else { return }
        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasTrusted = (self.axStatusBadge?.text == "已授权")
                self.refreshAccessibilityUI()
                if !wasTrusted && self.actions.isAccessibilityTrusted() {
                    self.actions.onMediaKeySettingsChanged()
                }
            }
        }
    }

    private func stopAccessibilityPolling() {
        accessibilityPollTimer?.invalidate()
        accessibilityPollTimer = nil
    }

    @objc private func handleLaunchAtLoginToggled(_ sender: NSSwitch) {
        let enabled = sender.state == .on
        switch actions.setLaunchAtLogin(enabled) {
        case .success:
            settings.launchAtLogin = enabled
            launchTransientError = nil
            if actions.launchAtLoginRequiresApproval() {
                launchStatusLabel?.stringValue = "已在系统登录项注册，请在「系统设置 → 登录项」中批准启用。"
                launchStatusLabel?.isHidden = false
                actions.openLoginItemsSettings()
            } else {
                launchStatusLabel?.isHidden = true
            }
        case .failure(let error):
            sender.state = actions.isLaunchAtLoginEnabled() ? .on : .off
            let message = "登录项设置失败：\(error.localizedDescription)（需从 Applications 中的 .app 运行）"
            launchTransientError = message
            launchStatusLabel?.stringValue = message
            launchStatusLabel?.isHidden = false
        }
    }

    @objc private func handleShowOSDToggled(_ sender: NSSwitch) {
        settings.showOSD = (sender.state == .on)
    }

    @objc private func handleSmoothBrightnessToggled(_ sender: NSSwitch) {
        settings.smoothBrightnessChanges = (sender.state == .on)
    }

    @objc private func handleCombinedBrightnessToggled(_ sender: NSSwitch) {
        settings.showCombinedBrightnessSlider = (sender.state == .on)
    }

    @objc private func handleMatchLuminanceToggled(_ sender: NSSwitch) {
        settings.matchBrightnessByLuminance = (sender.state == .on)
    }

    @objc private func handleAutoBrightnessToggled(_ sender: NSSwitch) {
        settings.autoBrightnessEnabled = (sender.state == .on)
        autoBrightnessRelativeSwitch?.isEnabled = settings.autoBrightnessEnabled
    }

    @objc private func handleAutoBrightnessRelativeToggled(_ sender: NSSwitch) {
        settings.autoBrightnessRelativeMode = (sender.state == .on)
    }

    @objc private func handleSubZeroDimmingToggled(_ sender: NSSwitch) {
        settings.allowSubZeroDimming = (sender.state == .on)
    }

    @objc private func handleAutoRestoreAlignmentToggled(_ sender: NSSwitch) {
        settings.autoRestoreAlignmentLayout = (sender.state == .on)
    }

    @objc private func handleEdgeCrossingToggled(_ sender: NSSwitch) {
        settings.edgeCrossingEnabled = (sender.state == .on)
    }

    @objc private func handleKVMDisconnectToggled(_ sender: NSSwitch) {
        settings.disconnectOnInputSwitch = (sender.state == .on)
    }

    @objc private func handleDockedBuiltinOffToggled(_ sender: NSSwitch) {
        settings.autoDisableBuiltinWhenDocked = (sender.state == .on)
    }

    @objc private func handleOpenSystemDisplaysSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func handleInterceptBrightnessToggled(_ sender: NSSwitch) {
        settings.interceptBrightnessKeys = (sender.state == .on)
        actions.onMediaKeySettingsChanged()
    }

    @objc private func handleInterceptVolumeToggled(_ sender: NSSwitch) {
        settings.interceptVolumeKeys = (sender.state == .on)
        actions.onMediaKeySettingsChanged()
    }

    @objc private func handleHoldBrightnessBlankToggled(_ sender: NSSwitch) {
        settings.holdBrightnessDownToBlank = (sender.state == .on)
    }

    private func buildManualMaxNitsRow(for display: DisplayInfo) -> NSView {
        let uuid = display.displayUUID
        let manualNits = settings.manualMaxNits(for: uuid)
        let autoPeak = display.nominalMaxNits
        let autoAvg = display.nominalMaxFrameAverageNits

        let statusText: String
        if let manualNits {
            let manualInt = Int(manualNits.rounded())
            if let autoPeak, let autoAvg {
                statusText = FoveaL10n.trFormat(
                    "settings.displays.nits_manual_with_avg",
                    default: "当前手动校准：%d nit（系统上报：峰值 %d nit · 全屏 %d nit）",
                    manualInt,
                    Int(autoPeak.rounded()),
                    Int(autoAvg.rounded())
                )
            } else if let autoPeak {
                statusText = FoveaL10n.trFormat(
                    "settings.displays.nits_manual_with_auto",
                    default: "当前手动校准：%d nit（系统上报：峰值 %d nit）",
                    manualInt,
                    Int(autoPeak.rounded())
                )
            } else {
                statusText = FoveaL10n.trFormat(
                    "settings.displays.nits_manual_only",
                    default: "当前手动校准：%d nit（用于多屏真实亮度匹配）",
                    manualInt
                )
            }
        } else if let autoPeak, let autoAvg {
            statusText = FoveaL10n.trFormat(
                "settings.displays.nits_auto_with_avg",
                default: "自动读取：峰值 %d nit · 全屏平均 %d nit（可手动校准为实际 SDR 最高亮度）",
                Int(autoPeak.rounded()),
                Int(autoAvg.rounded())
            )
        } else if let autoPeak {
            statusText = FoveaL10n.trFormat(
                "settings.displays.nits_auto_peak",
                default: "自动读取：峰值 %d nit（用于多屏真实亮度匹配，可手动覆盖）",
                Int(autoPeak.rounded())
            )
        } else {
            statusText = FoveaL10n.tr(
                "settings.displays.nits_unreported",
                default: "EDID 未上报峰值亮度；手动填写最高尼特可启用更精准的多屏尼特匹配"
            )
        }

        let buttonTitle: String
        if let manualNits {
            buttonTitle = "\(Int(manualNits.rounded())) nit"
        } else if let autoPeak {
            buttonTitle = "\(Int(autoPeak.rounded())) nit"
        } else {
            buttonTitle = FoveaL10n.tr("settings.displays.nits_set", default: "设置尼特")
        }

        let editBtn = FoveaActionPillButton(
            title: buttonTitle,
            symbolName: "sun.max",
            height: FoveaGestalt.compactButtonHeight
        )
        if manualNits != nil {
            editBtn.configure(title: buttonTitle, symbolName: "sun.max", active: true, accent: .systemIndigo)
        }
        editBtn.onClick = { [weak self] in
            self?.promptManualMaxNits(for: display)
        }
        return wrapSettingRow(
            iconTile: nil,
            title: FoveaL10n.tr("settings.displays.nits_title", default: "峰值亮度校准（尼特）"),
            subtitle: statusText,
            control: editBtn
        )
    }

    private func promptManualMaxNits(for display: DisplayInfo) {
        let uuid = display.displayUUID
        let alert = NSAlert()
        alert.messageText = FoveaL10n.tr("settings.displays.nits_alert_title", default: "设置显示器峰值亮度（尼特）")
        alert.informativeText = FoveaL10n.trFormat(
            "settings.displays.nits_alert_body",
            default: "输入「%@」的实际最高亮度尼特数（40–10000，例如 SDR 屏填 300 或 400）；留空则恢复自动读取：",
            display.name
        )
        alert.alertStyle = .informational
        alert.addButton(withTitle: FoveaL10n.tr("common.save", default: "保存"))
        alert.addButton(withTitle: FoveaL10n.tr("common.restore_auto", default: "恢复自动"))
        alert.addButton(withTitle: FoveaL10n.tr("common.cancel", default: "取消"))

        let currentValue = settings.manualMaxNits(for: uuid) ?? display.nominalMaxNits
        let field = NSTextField(string: currentValue.map { "\(Int($0.rounded()))" } ?? "")
        field.placeholderString = "350"
        field.frame = NSRect(x: 0, y: 0, width: 180, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            isUpdatingDisplayAdvancedSetting = true
            settings.setManualMaxNits(nil, for: uuid)
            isUpdatingDisplayAdvancedSetting = false
            rebuildDisplaysSelectionUI(preserveScrollPosition: true)
            return
        }
        guard response == .alertFirstButtonReturn else { return }

        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        isUpdatingDisplayAdvancedSetting = true
        if trimmed.isEmpty {
            settings.setManualMaxNits(nil, for: uuid)
        } else if let value = Double(trimmed), value >= 40.0, value <= 10_000.0 {
            settings.setManualMaxNits(value, for: uuid)
        } else {
            isUpdatingDisplayAdvancedSetting = false
            NSSound.beep()
            return
        }
        isUpdatingDisplayAdvancedSetting = false
        rebuildDisplaysSelectionUI(preserveScrollPosition: true)
    }

    private func buildManualDiagonalRow(for display: DisplayInfo) -> NSView {
        let uuid = display.displayUUID
        let currentInches = settings.manualDiagonalInches(for: uuid)
        let statusText = currentInches.map { FoveaL10n.trFormat("settings.displays.diagonal_current", default: "当前覆盖：%.1f 英寸（用于多屏对齐物理刻度）", $0) }
            ?? FoveaL10n.tr("settings.displays.diagonal_auto", default: "自动读取屏幕物理尺寸；若多屏对齐比例不准，可手动指定对角线英寸")
        let buttonTitle = currentInches.map { FoveaL10n.trFormat("settings.displays.diagonal_value", default: "%.1f 英寸", $0) }
            ?? FoveaL10n.tr("settings.displays.diagonal_set", default: "设置尺寸")
        let editBtn = FoveaActionPillButton(
            title: buttonTitle,
            symbolName: "ruler",
            height: FoveaGestalt.compactButtonHeight
        )
        editBtn.onClick = { [weak self] in
            self?.promptManualDiagonalInches(for: display)
        }
        return wrapSettingRow(
            iconTile: nil,
            title: FoveaL10n.tr("settings.displays.diagonal_title", default: "物理尺寸校准（用于多屏对齐）"),
            subtitle: statusText,
            control: editBtn
        )
    }

    private func promptManualDiagonalInches(for display: DisplayInfo) {
        let uuid = display.displayUUID
        let alert = NSAlert()
        alert.messageText = "设置屏幕物理对角线尺寸"
        alert.informativeText = "输入「\(display.name)」的实际对角线英寸数（5–120，如 27 或 31.5）；留空则恢复自动读取 EDID："
        alert.alertStyle = .informational
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "恢复自动")
        alert.addButton(withTitle: "取消")

        let field = NSTextField(string: settings.manualDiagonalInches(for: uuid).map { String(format: "%.1f", $0) } ?? "")
        field.placeholderString = "例如 27.0"
        field.frame = NSRect(x: 0, y: 0, width: 180, height: 24)
        alert.accessoryView = field

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            isUpdatingDisplayAdvancedSetting = true
            settings.setManualDiagonalInches(nil, for: uuid)
            isUpdatingDisplayAdvancedSetting = false
            rebuildDisplaysSelectionUI(preserveScrollPosition: true)
            return
        }
        guard response == .alertFirstButtonReturn else { return }

        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        isUpdatingDisplayAdvancedSetting = true
        if trimmed.isEmpty {
            settings.setManualDiagonalInches(nil, for: uuid)
        } else if let value = Double(trimmed), value >= 5.0, value <= 120.0 {
            settings.setManualDiagonalInches(value, for: uuid)
        } else {
            isUpdatingDisplayAdvancedSetting = false
            NSSound.beep()
            return
        }
        isUpdatingDisplayAdvancedSetting = false
        rebuildDisplaysSelectionUI(preserveScrollPosition: true)
    }

    private func refreshAllHotkeysUI() {
        refreshMediaKeyTargetsUI()
        refreshGlobalActionHotkeysUI()
        refreshInputHotkeysUI()
    }

    private func refreshMediaKeyTargetsUI() {
        let displays = actions.currentDisplays().filter { !$0.isVirtual }

        if let brightPopUp = brightnessTargetPopUp {
            var options: [BrightnessKeyTarget] = [.cursor, .all]
            var titles: [String] = [
                FoveaL10n.tr("settings.shortcuts.target_cursor", default: "光标所在屏幕"),
                FoveaL10n.tr("settings.shortcuts.target_all", default: "全部显示器同步")
            ]
            for display in displays {
                options.append(.displays(uuids: [display.displayUUID]))
                let suffix = display.spatialTag.map { "（\($0)）" } ?? ""
                titles.append("仅 \(display.name)\(suffix)")
            }
            let current = settings.brightnessKeyTarget
            if !options.contains(current) {
                options.append(current)
                titles.append("指定显示器组合")
            }
            brightnessTargetOptions = options

            let menu = NSMenu()
            var selectedIdx = 0
            for (idx, title) in titles.enumerated() {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.tag = idx
                if options[idx] == current {
                    item.state = .on
                    selectedIdx = idx
                }
                menu.addItem(item)
            }
            brightPopUp.setMenu(menu)
            brightPopUp.selectItem(withTag: selectedIdx)
        }

        if let volPopUp = volumeTargetPopUp {
            var options: [VolumeKeyTarget] = [.activeOutput, .allExternal]
            var titles: [String] = [
                FoveaL10n.tr("settings.shortcuts.target_audio", default: "当前系统音频输出屏"),
                FoveaL10n.tr("settings.shortcuts.target_all_ext_vol", default: "全部可调音量外接屏")
            ]
            let externals = displays.filter { !$0.isBuiltin }
            for ext in externals {
                options.append(.displays(uuids: [ext.displayUUID]))
                let suffix = ext.spatialTag.map { "（\($0)）" } ?? ""
                titles.append("仅 \(ext.name)\(suffix)")
            }
            let current = settings.volumeKeyTarget
            if !options.contains(current) {
                options.append(current)
                titles.append("指定显示器组合")
            }
            volumeTargetOptions = options

            let menu = NSMenu()
            var selectedIdx = 0
            for (idx, title) in titles.enumerated() {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.tag = idx
                if options[idx] == current {
                    item.state = .on
                    selectedIdx = idx
                }
                menu.addItem(item)
            }
            volPopUp.setMenu(menu)
            volPopUp.selectItem(withTag: selectedIdx)
        }
    }

    private func refreshGlobalActionHotkeysUI() {
        let globalBindings = settings.globalActionHotkeyBindings()
        for action in GlobalActionHotkey.allCases {
            globalHotkeyClearButtons[action]?.isEnabled = (globalBindings[action] != nil)
            guard let button = globalHotkeyRecorderButtons[action] else { continue }
            configureRecorderButton(
                button,
                isRecording: recordingHotkeySlot == .globalAction(action),
                binding: globalBindings[action]
            )
        }

        let presetBindings = settings.presetHotkeyBindings()
        for (presetID, button) in presetHotkeyRecorderButtons {
            presetHotkeyClearButtons[presetID]?.isEnabled = (presetBindings[presetID] != nil)
            configureRecorderButton(
                button,
                isRecording: recordingHotkeySlot == .preset(presetID),
                binding: presetBindings[presetID]
            )
        }
    }

    private func configureRecorderButton(
        _ button: FoveaActionPillButton,
        isRecording: Bool,
        binding: HotkeyBinding?
    ) {
        if isRecording {
            button.configure(
                title: FoveaL10n.tr("settings.shortcuts.recording", default: "请按下组合键…"),
                symbolName: nil,
                active: true,
                accent: .systemOrange
            )
        } else if let binding {
            button.configure(
                title: binding.displayString,
                symbolName: nil,
                active: true,
                accent: .controlAccentColor
            )
        } else {
            button.configure(
                title: FoveaL10n.tr("settings.shortcuts.record", default: "点击录制"),
                symbolName: nil,
                active: false,
                accent: .controlAccentColor
            )
        }
    }

    private func refreshInputHotkeysUI() {
        let bindings = settings.inputHotkeyBindings()
        for action in InputHotkeyAction.allCases {
            hotkeyClearButtons[action]?.isEnabled = (bindings[action] != nil)
            guard let button = hotkeyRecorderButtons[action] else { continue }
            configureRecorderButton(
                button,
                isRecording: recordingHotkeySlot == .input(action),
                binding: bindings[action]
            )
        }

        guard let popUp = hotkeyTargetPopUp else { return }
        var options: [InputHotkeyTarget] = [.cursor, .allExternal]
        var titles: [String] = ["光标所在外接屏", "所有外接显示器"]
        let externals = actions.currentDisplays().filter { !$0.isBuiltin && !$0.isVirtual }
        for ext in externals {
            options.append(.display(uuid: ext.displayUUID))
            let suffix = ext.spatialTag.map { "（\($0)）" } ?? ""
            titles.append("\(ext.name)\(suffix)")
        }
        let currentTarget = settings.inputHotkeyTarget
        if case .display(let savedUUID) = currentTarget,
           !options.contains(.display(uuid: savedUUID)) {
            options.append(.display(uuid: savedUUID))
            titles.append("指定显示器（未连接）")
        }
        hotkeyTargetOptions = options

        let menu = NSMenu()
        var selectedIdx = 0
        for (idx, title) in titles.enumerated() {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.tag = idx
            if options[idx] == currentTarget {
                item.state = .on
                selectedIdx = idx
            }
            menu.addItem(item)
        }
        popUp.setMenu(menu)
        popUp.selectItem(withTag: selectedIdx)
    }

    private static let reservedSingleCommandKeyCodes: Set<UInt16> = [
        4,  // Cmd+H
        12, // Cmd+Q
        13, // Cmd+W
        43, // Cmd+,
        46  // Cmd+M
    ]

    private func toggleHotkeyRecording(for slot: RecordingHotkeySlot) {
        if recordingHotkeySlot == slot {
            stopRecordingHotkey()
            refreshAllHotkeysUI()
            return
        }
        stopRecordingHotkey()
        recordingHotkeySlot = slot
        GlobalHotkeyService.shared.suspend()
        refreshAllHotkeysUI()

        hotkeyKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let activeSlot = self.recordingHotkeySlot,
                  event.window === self.window else {
                return event
            }
            let relevantMods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == HotkeyBinding.escapeKeyCode && relevantMods.isEmpty {
                self.stopRecordingHotkey()
                self.refreshAllHotkeysUI()
                return nil
            }
            if relevantMods == .command && Self.reservedSingleCommandKeyCodes.contains(event.keyCode) {
                self.stopRecordingHotkey()
                self.refreshAllHotkeysUI()
                return event
            }
            if (event.keyCode == 51 || event.keyCode == 117) && relevantMods.isEmpty {
                self.clearHotkeyBinding(for: activeSlot)
                return nil
            }
            let carbonMods = HotkeyBinding.carbonModifiers(from: event.modifierFlags)
            if let binding = HotkeyBinding.makeValid(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods) {
                self.stopRecordingHotkey(resumeService: false)
                self.applyHotkeyBinding(binding, to: activeSlot)
                self.actions.onInputHotkeysChanged()
                self.refreshAllHotkeysUI()
                return nil
            }
            NSSound.beep()
            return nil
        }
    }

    private func applyHotkeyBinding(_ binding: HotkeyBinding?, to slot: RecordingHotkeySlot) {
        switch slot {
        case .input(let action):
            settings.setInputHotkeyBinding(binding, for: action)
        case .globalAction(let action):
            settings.setGlobalActionHotkeyBinding(binding, for: action)
        case .preset(let presetID):
            settings.setPresetHotkeyBinding(binding, for: presetID)
        }
    }

    private func stopRecordingHotkey(resumeService: Bool = true) {
        if let monitor = hotkeyKeyMonitor {
            NSEvent.removeMonitor(monitor)
            hotkeyKeyMonitor = nil
        }
        if recordingHotkeySlot != nil {
            recordingHotkeySlot = nil
            if resumeService {
                GlobalHotkeyService.shared.resume()
            }
        }
    }

    private func clearHotkeyBinding(for slot: RecordingHotkeySlot) {
        stopRecordingHotkey(resumeService: false)
        applyHotkeyBinding(nil, to: slot)
        actions.onInputHotkeysChanged()
        refreshAllHotkeysUI()
    }

    private func buildCustomInputPortsSection(for display: DisplayInfo) -> NSView {
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = FoveaGestalt.groupGap
        container.translatesAutoresizingMaskIntoConstraints = false

        let uuid = display.displayUUID
        let customPorts = settings.customInputPorts(for: uuid)
        let customByCode = Dictionary(customPorts.map { ($0.code, $0) }, uniquingKeysWith: { _, latest in latest })
        let hiddenCodes = settings.hiddenInputSourceCodes(for: uuid)
        let baseCodes = settings.cachedInputSources(for: uuid) ?? DDCVendorPreset.presetCodes(for: display.vendorID)
        var allCodes: [UInt16] = []
        for code in baseCodes where !allCodes.contains(code) { allCodes.append(code) }
        for port in customPorts where !allCodes.contains(port.code) { allCodes.append(port.code) }

        let titleLabel = NSTextField(labelWithString: FoveaL10n.tr("settings.displays.inputs_title", default: "信号源端口列表"))
        titleLabel.font = FoveaTypography.settingTitle
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitleLabel = NSTextField(wrappingLabelWithString: FoveaL10n.tr("settings.displays.inputs_subtitle", default: "隐藏多余信号源预设，或手动添加自定义端口码"))
        subtitleLabel.font = FoveaTypography.caption
        subtitleLabel.textColor = FoveaColor.subtleSubtitle
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textCol = NSStackView(views: [titleLabel, subtitleLabel])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = FoveaGestalt.atomicGap
        textCol.translatesAutoresizingMaskIntoConstraints = false
        textCol.setContentHuggingPriority(.init(1), for: .horizontal)
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let addBtn = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.displays.inputs_add", default: "添加端口"),
            symbolName: "plus",
            height: FoveaGestalt.compactButtonHeight
        )
        addBtn.onClick = { [weak self] in
            self?.promptAddCustomInputPort(for: display)
        }

        let resetBtn = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.displays.inputs_reset", default: "重置默认"),
            symbolName: "arrow.counterclockwise",
            height: FoveaGestalt.compactButtonHeight
        )
        resetBtn.isEnabled = !customPorts.isEmpty || !hiddenCodes.isEmpty
        resetBtn.onClick = { [weak self] in
            guard let self else { return }
            self.isUpdatingDisplayAdvancedSetting = true
            self.settings.setCustomInputPorts([], for: uuid)
            self.settings.setHiddenInputSourceCodes([], for: uuid)
            if let live = self.actions.currentDisplays().first(where: { $0.displayUUID == uuid }) {
                self.actions.onCustomInputPortsChanged(live)
            }
            self.isUpdatingDisplayAdvancedSetting = false
            self.rebuildDisplaysSelectionUI(preserveScrollPosition: true)
        }

        let actionsStack = NSStackView(views: [addBtn, resetBtn])
        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = FoveaGestalt.siblingGap
        actionsStack.translatesAutoresizingMaskIntoConstraints = false
        actionsStack.setContentHuggingPriority(.required, for: .horizontal)
        actionsStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headRow = NSView()
        headRow.translatesAutoresizingMaskIntoConstraints = false
        headRow.addSubview(textCol)
        headRow.addSubview(actionsStack)
        NSLayoutConstraint.activate([
            textCol.leadingAnchor.constraint(equalTo: headRow.leadingAnchor),
            textCol.topAnchor.constraint(equalTo: headRow.topAnchor),
            textCol.bottomAnchor.constraint(equalTo: headRow.bottomAnchor),
            textCol.trailingAnchor.constraint(lessThanOrEqualTo: actionsStack.leadingAnchor, constant: -FoveaSpace.x3),

            actionsStack.trailingAnchor.constraint(equalTo: headRow.trailingAnchor),
            actionsStack.centerYAnchor.constraint(equalTo: headRow.centerYAnchor)
        ])
        container.addArrangedSubview(headRow)
        headRow.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

        let listGroup = FoveaInsetGroupView()
        let listStack = NSStackView()
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 0
        listStack.translatesAutoresizingMaskIntoConstraints = false
        listGroup.addSubview(listStack)
        NSLayoutConstraint.activate([
            listStack.leadingAnchor.constraint(equalTo: listGroup.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: listGroup.trailingAnchor),
            listStack.topAnchor.constraint(equalTo: listGroup.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: listGroup.bottomAnchor)
        ])

        for (index, code) in allCodes.enumerated() {
            if index > 0 {
                let dividerWrap = NSView()
                dividerWrap.translatesAutoresizingMaskIntoConstraints = false
                let sep = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)
                dividerWrap.addSubview(sep)
                NSLayoutConstraint.activate([
                    sep.leadingAnchor.constraint(equalTo: dividerWrap.leadingAnchor, constant: FoveaSpace.x2),
                    sep.trailingAnchor.constraint(equalTo: dividerWrap.trailingAnchor, constant: -FoveaSpace.x2),
                    sep.topAnchor.constraint(equalTo: dividerWrap.topAnchor),
                    sep.bottomAnchor.constraint(equalTo: dividerWrap.bottomAnchor)
                ])
                listStack.addArrangedSubview(dividerWrap)
                dividerWrap.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            }

            let isCustom = customByCode[code] != nil
            let isHidden = hiddenCodes.contains(code) && !isCustom
            let labelText = customByCode[code]?.label ?? DDCVendorPreset.defaultLabel(for: code, vendorID: display.vendorID)
            let codeText = String(format: "0x%02X", code)

            let nameField = NSTextField(labelWithString: labelText)
            nameField.font = FoveaTypography.control
            nameField.textColor = isHidden ? .tertiaryLabelColor : .labelColor
            nameField.lineBreakMode = .byTruncatingTail
            nameField.maximumNumberOfLines = 1

            let codeBadge = FoveaBadgeView(text: codeText, style: isCustom ? .indigo : .neutral, compact: true)

            let actionTitle: String
            if isCustom {
                actionTitle = "删除"
            } else {
                actionTitle = isHidden ? "显示" : "隐藏"
            }
            let toggleBtn = FoveaActionPillButton(title: actionTitle, symbolName: nil, style: .inline)
            toggleBtn.onClick = { [weak self] in
                guard let self else { return }
                self.isUpdatingDisplayAdvancedSetting = true
                if isCustom {
                    var nextCustom = self.settings.customInputPorts(for: uuid)
                    nextCustom.removeAll { $0.code == code }
                    self.settings.setCustomInputPorts(nextCustom, for: uuid)
                } else {
                    var nextHidden = self.settings.hiddenInputSourceCodes(for: uuid)
                    if isHidden {
                        nextHidden.remove(code)
                    } else {
                        nextHidden.insert(code)
                    }
                    self.settings.setHiddenInputSourceCodes(nextHidden, for: uuid)
                }
                if let live = self.actions.currentDisplays().first(where: { $0.displayUUID == uuid }) {
                    self.actions.onCustomInputPortsChanged(live)
                }
                self.isUpdatingDisplayAdvancedSetting = false
                self.rebuildDisplaysSelectionUI(preserveScrollPosition: true)
            }

            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let leadingGroup = NSStackView(views: [nameField, codeBadge])
            leadingGroup.orientation = .horizontal
            leadingGroup.alignment = .centerY
            leadingGroup.spacing = FoveaGestalt.siblingGap
            leadingGroup.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(leadingGroup)
            row.addSubview(toggleBtn)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: FoveaGestalt.controlHeight),
                leadingGroup.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: FoveaSpace.x2),
                leadingGroup.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                leadingGroup.trailingAnchor.constraint(lessThanOrEqualTo: toggleBtn.leadingAnchor, constant: -FoveaSpace.x2),
                toggleBtn.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -FoveaSpace.x1),
                toggleBtn.centerYAnchor.constraint(equalTo: row.centerYAnchor)
            ])
            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }

        container.addArrangedSubview(listGroup)
        listGroup.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

        return container
    }

    private func promptAddCustomInputPort(for display: DisplayInfo) {
        let alert = NSAlert()
        alert.messageText = "添加或重命名信号源端口"
        alert.informativeText = "输入端口名称与 VCP 0x60 十六进制或十进制端口码（如 USB-C / 0x19 或 0xD0）："
        alert.alertStyle = .informational
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let nameField = NSTextField(string: "")
        nameField.placeholderString = "名称（如 USB-C / PS5）"
        nameField.frame = NSRect(x: 0, y: 32, width: 220, height: 24)

        let codeField = NSTextField(string: "")
        codeField.placeholderString = "端口码（如 0x19 / 0xD0 / 27）"
        codeField.frame = NSRect(x: 0, y: 0, width: 220, height: 24)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 60))
        container.addSubview(nameField)
        container.addSubview(codeField)
        let uuid = display.displayUUID
        alert.accessoryView = container
        alert.window.initialFirstResponder = nameField

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        let label = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let code = CustomInputPort.parseCode(codeField.stringValue), !label.isEmpty else {
            NSSound.beep()
            return
        }

        isUpdatingDisplayAdvancedSetting = true
        var ports = settings.customInputPorts(for: uuid)
        ports.removeAll { $0.code == code }
        ports.append(CustomInputPort(code: code, label: label))
        settings.setCustomInputPorts(ports, for: uuid)

        var hidden = settings.hiddenInputSourceCodes(for: uuid)
        if hidden.remove(code) != nil {
            settings.setHiddenInputSourceCodes(hidden, for: uuid)
        }

        if let live = actions.currentDisplays().first(where: { $0.displayUUID == uuid }) {
            actions.onCustomInputPortsChanged(live)
        }
        isUpdatingDisplayAdvancedSetting = false
        rebuildDisplaysSelectionUI(preserveScrollPosition: true)
    }

    @objc private func handleRequestAccessibility() {
        actions.requestAccessibilityPermission()
        refreshAccessibilityUI()
    }

    @objc private func handleOpenAccessibilitySettings() {
        actions.openAccessibilitySettings()
    }

    private func applyDisplayAdvancedChanges(_ changes: [DisplayAdvancedSettingChange], for uuid: String) {
        isUpdatingDisplayAdvancedSetting = true
        if let display = actions.currentDisplays().first(where: { $0.displayUUID == uuid }) {
            for change in changes {
                actions.onDisplayAdvancedSettingChanged(display, change)
            }
        } else {
            for change in changes {
                switch change {
                case .forceVolume(let forced):
                    settings.setVolumeForced(forced, for: uuid)
                    if forced { settings.setVolumeDisabled(false, for: uuid) }
                case .disableVolume(let disabled):
                    settings.setVolumeDisabled(disabled, for: uuid)
                    if disabled { settings.setVolumeForced(false, for: uuid) }
                case .disableDDC(let disabled):
                    settings.setDDCDisabled(disabled, for: uuid)
                case .forceSoftwareBrightness(let forced):
                    settings.setBrightnessSoftwareForced(forced, for: uuid)
                }
            }
        }
        isUpdatingDisplayAdvancedSetting = false
        rebuildDisplaysSelectionUI(preserveScrollPosition: true)
    }

    private func applyDDCControlMode(_ mode: Int, for uuid: String) {
        switch mode {
        case 1:
            applyDisplayAdvancedChanges([.disableDDC(false), .forceSoftwareBrightness(true)], for: uuid)
        case 2:
            applyDisplayAdvancedChanges([.forceSoftwareBrightness(false), .disableDDC(true)], for: uuid)
        default:
            applyDisplayAdvancedChanges([.disableDDC(false), .forceSoftwareBrightness(false)], for: uuid)
        }
    }

    private func applyVolumeControlMode(_ mode: Int, for uuid: String) {
        switch mode {
        case 1:
            applyDisplayAdvancedChanges([.disableVolume(false), .forceVolume(true)], for: uuid)
        case 2:
            applyDisplayAdvancedChanges([.forceVolume(false), .disableVolume(true)], for: uuid)
        default:
            applyDisplayAdvancedChanges([.forceVolume(false), .disableVolume(false)], for: uuid)
        }
    }

    private func setUpdateStatus(_ text: String, busy: Bool) {
        updateInProgress = busy
        lastUpdateStatusText = text
        checkUpdateButton?.isBusy = busy
        aboutSubtitleLabel?.stringValue = text
    }

    private func handleCheckForUpdates() {
        guard !updateInProgress else { return }
        updateCheckTask?.cancel()
        setUpdateStatus("正在检查 GitHub Releases 更新…", busy: true)

        updateCheckTask = Task { @MainActor [weak self] in
            let result = await UpdateChecker.checkForUpdates()
            guard let self, !Task.isCancelled else {
                self?.updateInProgress = false
                self?.checkUpdateButton?.isBusy = false
                return
            }

            switch result {
            case .success(.upToDate(let current)):
                self.setUpdateStatus("当前已是最新版本 v\(current)", busy: false)
                FoveaFileLogger.shared.info("Update check: up to date (v\(current))", category: .updater)

            case .success(.available(let version, let downloadURL, let checksumURL, let assetName, let releasePageURL)):
                self.setUpdateStatus("发现新版本 v\(version)", busy: false)
                FoveaFileLogger.shared.info("Update check: found v\(version)", category: .updater)
                guard self.window?.isVisible == true else { return }
                self.presentUpdateAvailableAlert(
                    version: version,
                    downloadURL: downloadURL,
                    checksumURL: checksumURL,
                    assetName: assetName,
                    releasePageURL: releasePageURL
                )

            case .failure(let error):
                self.setUpdateStatus(error.localizedDescription, busy: false)
                FoveaFileLogger.shared.warning("Update check failed: \(error.localizedDescription)", category: .updater)
            }
        }
    }

    private func presentUpdateAvailableAlert(
        version: String,
        downloadURL: URL,
        checksumURL: URL?,
        assetName: String?,
        releasePageURL: URL
    ) {
        let eligibility = AppUpdater.evaluateInstallEligibility()
        let canAutoInstall: Bool
        if case .eligible = eligibility,
           checksumURL != nil,
           (assetName ?? downloadURL.lastPathComponent).lowercased().hasSuffix(".zip") {
            canAutoInstall = true
        } else {
            canAutoInstall = false
        }

        let alert = NSAlert()
        alert.messageText = "发现 Fovea 新版本 v\(version)"
        if canAutoInstall {
            alert.informativeText = "可自动下载、校验 SHA-256 与代码签名后原地覆盖安装并重启。"
            alert.addButton(withTitle: "下载并安装")
            alert.addButton(withTitle: "打开下载页")
            alert.addButton(withTitle: "稍后")
        } else {
            if case .ineligible(let reason) = eligibility {
                alert.informativeText = "\(reason)。是否打开 GitHub Releases 页面手动下载？"
            } else {
                alert.informativeText = "当前版本安装包需通过浏览器下载安装，是否打开 GitHub Releases 页面？"
            }
            alert.addButton(withTitle: "打开下载页")
            alert.addButton(withTitle: "稍后")
        }

        let response = alert.runModal()
        if canAutoInstall {
            if response == .alertFirstButtonReturn {
                startInPlaceUpdate(
                    version: version,
                    downloadURL: downloadURL,
                    checksumURL: checksumURL,
                    assetName: assetName
                )
            } else if response == .alertSecondButtonReturn {
                NSWorkspace.shared.open(releasePageURL)
            }
        } else if response == .alertFirstButtonReturn {
            NSWorkspace.shared.open(releasePageURL)
        }
    }

    private func startInPlaceUpdate(
        version: String,
        downloadURL: URL,
        checksumURL: URL?,
        assetName: String?
    ) {
        updateInstallTask?.cancel()
        updateDownloader?.cancel()
        let downloader = AppUpdateDownloader()
        updateDownloader = downloader
        setUpdateStatus("正在下载 v\(version) (0%)…", busy: true)

        updateInstallTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.updateDownloader === downloader {
                    self.updateDownloader = nil
                    self.updateInstallTask = nil
                    self.updateInProgress = false
                    self.checkUpdateButton?.isBusy = false
                }
            }
            do {
                let prepared = try await downloader.downloadAndPrepare(
                    version: version,
                    downloadURL: downloadURL,
                    checksumURL: checksumURL,
                    assetName: assetName,
                    onProgress: { [weak self] ratio in
                        Task { @MainActor [weak self] in
                            guard let self, self.updateDownloader === downloader else { return }
                            let pct = Int((ratio * 100).rounded())
                            self.setUpdateStatus("正在下载 v\(version) (\(pct)%)…", busy: true)
                        }
                    },
                    onPhaseVerify: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.updateDownloader === downloader else { return }
                            self.setUpdateStatus("正在校验 SHA-256 与代码签名…", busy: true)
                        }
                    }
                )
                guard let self, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: prepared.workDirURL)
                    return
                }
                self.checkUpdateButton?.isBusy = false

                switch prepared.signatureAssessment {
                case .preserved:
                    break
                case .rejected(let reason):
                    try? FileManager.default.removeItem(at: prepared.workDirURL)
                    self.setUpdateStatus(reason, busy: false)
                    FoveaFileLogger.shared.error("In-place update rejected: \(reason)", category: .updater)
                    return
                case .warning(let reason):
                    let confirm = NSAlert()
                    confirm.alertStyle = .warning
                    confirm.messageText = "签名身份变更提示"
                    confirm.informativeText = reason
                    confirm.addButton(withTitle: "继续安装并重启")
                    confirm.addButton(withTitle: "取消")
                    guard confirm.runModal() == .alertFirstButtonReturn else {
                        try? FileManager.default.removeItem(at: prepared.workDirURL)
                        self.setUpdateStatus("已取消更新安装", busy: false)
                        return
                    }
                }

                try AppUpdater.launchInstallerHelper(for: prepared)
                NSApp.terminate(nil)
            } catch {
                guard let self, self.updateDownloader === downloader else { return }
                self.setUpdateStatus(error.localizedDescription, busy: false)
                FoveaFileLogger.shared.error("In-place update failed: \(error.localizedDescription)", category: .updater)
            }
        }
    }

    private func handleExportDiagnosticsLog() {
        let panel = NSSavePanel()
        panel.title = "导出 Fovea 诊断日志"
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "fovea-diagnostics-\(formatter.string(from: Date())).log"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let destURL = panel.url else { return }
        let reportHeader = actions.buildDiagnosticsReport() + "\n\n--- 滚动运行日志 ---\n"
        do {
            try FoveaFileLogger.shared.exportCombinedLog(header: reportHeader, to: destURL)
            NSWorkspace.shared.activateFileViewerSelecting([destURL])
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "导出诊断日志失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func handleCopyDiagnostics() {
        let report = actions.buildDiagnosticsReport()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(report, forType: .string)

        copyResetWorkItem?.cancel()
        copyDiagnosticsButton?.configure(
            title: "已复制",
            symbolName: "checkmark",
            active: true,
            accent: .systemGreen
        )
        let resetWork = DispatchWorkItem { [weak self] in
            self?.copyDiagnosticsButton?.configure(
                title: "复制诊断",
                symbolName: "doc.on.doc",
                active: false,
                accent: .controlAccentColor
            )
        }
        copyResetWorkItem = resetWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: resetWork)
    }
}
