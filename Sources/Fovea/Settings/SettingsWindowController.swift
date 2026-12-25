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
            case .displays: return FoveaL10n.tr("settings.tab.displays", default: "显示器")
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
    private static let selectorPillHeight: CGFloat = FoveaGestalt.actionButtonHeight

    private enum Layout {
        static let horizontalMargin: CGFloat = FoveaGestalt.windowPadding
        static let topPadding: CGFloat = FoveaSpace.x4
        static let bottomPadding: CGFloat = FoveaGestalt.windowPadding
        static let sectionGap: CGFloat = FoveaSpace.x4
        static let cardHorizontalPadding: CGFloat = 14
        static let cardVerticalPadding: CGFloat = 11
        static let compactCardVerticalPadding: CGFloat = 9
        static let dividerGap: CGFloat = 10
        static let compactDividerGap: CGFloat = 8
        static let hotkeySlotMinWidth: CGFloat = 84
    }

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
    private var autoBrightnessRelativeRowView: NSView?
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
    private var brightnessTargetRowView: NSView?
    private var brightnessTargetOptions: [BrightnessKeyTarget] = []
    private var volumeTargetPopUp: FoveaPopUpButton?
    private var volumeTargetRowView: NSView?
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
    private var axStatusDot: FoveaStatusDotView?
    private var axStatusLabel: NSTextField?
    private var axStatusTitleLabel: NSTextField?
    private var axStatusSubtitleLabel: NSTextField?
    private var axOpenSettingsButton: FoveaNativeActionButton?
    private var axRequestButton: FoveaNativeActionButton?
    private var axWasTrusted = false

    private var selectedDisplayUUID: String?
    private var displaySelectorControl: NSSegmentedControl?
    private var displaySelectorUUIDs: [String] = []
    private var displayCardScrollView: FoveaOverlayScrollView?
    private var displayCardHost: NSView?
    private var inputPortNameLabels: [UInt16: NSTextField] = [:]
    private var inputPortsResetButton: FoveaActionPillButton?
    private var isUpdatingDisplayAdvancedSetting = false
    private var copyDiagnosticsButton: FoveaNativeActionButton?
    private var checkUpdateButton: FoveaNativeActionButton?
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
        window.title = FoveaL10n.tr("settings.window.title", default: "Fovea 设置")
        window.toolbarStyle = .preference
        window.titlebarSeparatorStyle = .line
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

            window?.title = tab.title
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
        autoBrightnessRelativeRowView = nil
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
        brightnessTargetRowView = nil
        brightnessTargetOptions = []
        volumeTargetPopUp = nil
        volumeTargetRowView = nil
        volumeTargetOptions = []
        hotkeyTargetPopUp = nil
        hotkeyTargetOptions = []
        hotkeyRecorderButtons = [:]
        hotkeyClearButtons = [:]
        globalHotkeyRecorderButtons = [:]
        globalHotkeyClearButtons = [:]
        presetHotkeyRecorderButtons = [:]
        presetHotkeyClearButtons = [:]
        axStatusDot = nil
        axStatusLabel = nil
        axStatusTitleLabel = nil
        axStatusSubtitleLabel = nil
        axOpenSettingsButton = nil
        axRequestButton = nil
        displaySelectorControl = nil
        displaySelectorUUIDs = []
        displayCardScrollView = nil
        displayCardHost = nil
        inputPortNameLabels = [:]
        inputPortsResetButton = nil
        copyDiagnosticsButton = nil
        checkUpdateButton = nil
        aboutSubtitleLabel = nil
    }

    private func buildGeneralTabView() -> NSView {
        let (launchRow, launchSwitch) = makeSettingRow(
            iconName: "power",
            iconTint: .systemBlue,
            title: FoveaL10n.tr("settings.general.launch_title", default: "登录时启动"),
            subtitle: nil,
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
            title: FoveaL10n.tr("settings.general.osd_title", default: "显示屏幕 OSD"),
            subtitle: nil,
            isOn: settings.showOSD,
            action: #selector(handleShowOSDToggled(_:))
        )
        showOSDSwitch = osdSwitch

        let (smoothRow, smoothSwitch) = makeSettingRow(
            iconName: "sun.max.fill",
            iconTint: .systemOrange,
            title: FoveaL10n.tr("settings.general.smooth_title", default: "平滑亮度过渡"),
            subtitle: nil,
            isOn: settings.smoothBrightnessChanges,
            action: #selector(handleSmoothBrightnessToggled(_:))
        )
        smoothBrightnessSwitch = smoothSwitch

        let (combinedRow, combinedSwitch) = makeSettingRow(
            iconName: "slider.horizontal.below.rectangle",
            iconTint: .systemYellow,
            title: FoveaL10n.tr("settings.general.combined_title", default: "合并亮度滑块"),
            subtitle: FoveaL10n.tr("settings.general.combined_subtitle", default: "多屏时在面板顶部同步调节"),
            isOn: settings.showCombinedBrightnessSlider,
            action: #selector(handleCombinedBrightnessToggled(_:))
        )
        combinedBrightnessSwitch = combinedSwitch

        let (nitsRow, nitsSwitch) = makeSettingRow(
            iconName: "light.max",
            iconTint: .systemIndigo,
            title: FoveaL10n.tr("settings.general.nits_title", default: "按尼特匹配亮度"),
            subtitle: FoveaL10n.tr("settings.general.nits_subtitle", default: "按物理亮度曲线对齐各屏观感"),
            isOn: settings.matchBrightnessByLuminance,
            action: #selector(handleMatchLuminanceToggled(_:))
        )
        matchLuminanceSwitch = nitsSwitch

        let (autoBrightRow, autoBrightSwitch) = makeSettingRow(
            iconName: "sun.and.horizon.fill",
            iconTint: .systemGreen,
            title: FoveaL10n.tr("settings.general.autobright_title", default: "跟随内置屏亮度"),
            subtitle: FoveaL10n.tr("settings.general.autobright_subtitle", default: "同步内置屏环境光自动亮度变化"),
            isOn: settings.autoBrightnessEnabled,
            action: #selector(handleAutoBrightnessToggled(_:))
        )
        autoBrightnessSwitch = autoBrightSwitch

        let (autoRelRow, autoRelSwitch) = makeSettingRow(
            iconName: "plusminus.circle",
            iconTint: .systemMint,
            title: FoveaL10n.tr("settings.general.autorel_title", default: "保持相对亮度偏移"),
            subtitle: FoveaL10n.tr("settings.general.autorel_subtitle", default: "保留各屏与内置屏的手动差值"),
            isOn: settings.autoBrightnessRelativeMode,
            action: #selector(handleAutoBrightnessRelativeToggled(_:))
        )
        autoBrightnessRelativeSwitch = autoRelSwitch
        let autoRelConditional = makeConditionalSectionRow(autoRelRow, visible: settings.autoBrightnessEnabled)
        autoBrightnessRelativeRowView = autoRelConditional

        let (subZeroRow, subZeroSwitch) = makeSettingRow(
            iconName: "moon.stars.fill",
            iconTint: .systemPurple,
            title: FoveaL10n.tr("settings.general.subzero_title", default: "夜间软件调光"),
            subtitle: FoveaL10n.tr("settings.general.subzero_subtitle", default: "硬件最低亮度以下继续软件压暗"),
            isOn: settings.allowSubZeroDimming,
            action: #selector(handleSubZeroDimmingToggled(_:))
        )
        subZeroDimmingSwitch = subZeroSwitch

        let (autoAlignRow, autoAlignSwitch) = makeSettingRow(
            iconName: "align.vertical.center",
            iconTint: .systemTeal,
            title: FoveaL10n.tr("settings.general.autoalign_title", default: "自动恢复屏幕排列"),
            subtitle: FoveaL10n.tr("settings.general.autoalign_subtitle", default: "唤醒或重连时恢复已校准坐标"),
            isOn: settings.autoRestoreAlignmentLayout,
            action: #selector(handleAutoRestoreAlignmentToggled(_:))
        )
        autoRestoreAlignmentSwitch = autoAlignSwitch

        let (edgeCrossRow, edgeCrossSwitch) = makeSettingRow(
            iconName: "cursorarrow.motionlines",
            iconTint: .systemCyan,
            title: FoveaL10n.tr("settings.general.edgecross_title", default: "异形屏边缘穿行"),
            subtitle: FoveaL10n.tr("settings.general.edgecross_subtitle", default: "跨不同尺寸屏幕边缘自动过渡"),
            isOn: settings.edgeCrossingEnabled,
            action: #selector(handleEdgeCrossingToggled(_:))
        )
        edgeCrossingSwitch = edgeCrossSwitch

        let (kvmRow, kvmSwitch) = makeSettingRow(
            iconName: "arrow.triangle.swap",
            iconTint: .systemPink,
            title: FoveaL10n.tr("settings.general.kvm_title", default: "KVM 切源自动断连"),
            subtitle: FoveaL10n.tr("settings.general.kvm_subtitle", default: "切至其他主机时释放桌面空间"),
            isOn: settings.disconnectOnInputSwitch,
            action: #selector(handleKVMDisconnectToggled(_:))
        )
        kvmDisconnectSwitch = kvmSwitch

        let (dockedRow, dockedSwitch) = makeSettingRow(
            iconName: "laptopcomputer.slash",
            iconTint: .systemRed,
            title: FoveaL10n.tr("settings.general.docked_title", default: "外接屏时关闭内置屏"),
            subtitle: FoveaL10n.tr("settings.general.docked_subtitle", default: "仅 Apple Silicon，断开外接屏自动恢复"),
            isOn: settings.autoDisableBuiltinWhenDocked,
            action: #selector(handleDockedBuiltinOffToggled(_:))
        )
        #if !arch(arm64)
        dockedSwitch.isEnabled = false
        #endif
        dockedBuiltinOffSwitch = dockedSwitch

        let languagePop = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false, style: .inline)
        let langMenu = NSMenu()
        let selectedLang = FoveaLanguage.from(overrideCode: settings.preferredLanguage)
        for (idx, lang) in FoveaLanguage.allCases.enumerated() {
            if idx == 1 {
                langMenu.addItem(.separator())
            }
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
            DisplayManager.shared.refreshSpatialTags()
            self.refreshToolbarLocalization()
            self.selectTab(self.activeTab, animated: false)
        }
        languagePopUp = languagePop
        let languageRow = wrapSettingRow(
            iconTile: nil,
            title: FoveaL10n.tr("settings.language.label", default: "界面语言"),
            subtitle: nil,
            control: languagePop
        )

        let generalSection = makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.section.general", default: "通用"),
            rows: [
                [makeRowWithInlineNote(launchRow, note: launchHint)],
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
                [autoBrightRow, autoRelConditional],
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

        let aboutSection = buildAboutSectionCard()
        return makeSettingsScrollContainer(sections: [
            generalSection,
            brightnessSection,
            multiDisplaySection,
            aboutSection
        ])
    }

    private func buildAboutSectionCard() -> NSView {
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
            let well = FoveaNeutralIconWellView(dimension: 36)
            well.isAccented = true
            well.setSymbol("display.2", accessibilityDescription: "Fovea")
            iconView = well
        }

        let nameLabel = NSTextField(labelWithString: "Fovea")
        nameLabel.font = FoveaTypography.cardTitle
        nameLabel.textColor = .labelColor

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.0"
        let versionLabel = NSTextField(labelWithString: "v\(version)")
        versionLabel.font = FoveaTypography.monoMeta
        versionLabel.textColor = .tertiaryLabelColor

        let titleRow = NSStackView(views: [nameLabel, versionLabel])
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = FoveaGestalt.siblingGap

        let subtitleLabel = NSTextField(labelWithString: FoveaL10n.tr("settings.about.subtitle", default: "macOS 显示器管理 · GPLv3"))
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

        let updateButton = FoveaNativeActionButton(
            title: FoveaL10n.tr("settings.about.check_update", default: "检查更新"),
            controlSize: .small
        )
        updateButton.onClick = { [weak self] in
            self?.handleCheckForUpdates()
        }
        checkUpdateButton = updateButton

        let systemDisplaysButton = FoveaNativeActionButton(
            title: FoveaL10n.tr("settings.about.system_displays", default: "系统显示"),
            controlSize: .small
        )
        systemDisplaysButton.onClick = { [weak self] in
            self?.handleOpenSystemDisplaysSettings()
        }

        let buttonStack = NSStackView(views: [updateButton, systemDisplaysButton])
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.spacing = FoveaGestalt.siblingGap
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.setContentHuggingPriority(.required, for: .horizontal)
        buttonStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(iconView)
        row.addSubview(textCol)
        row.addSubview(buttonStack)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualTo: iconView.heightAnchor),

            textCol.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: FoveaSpace.x3),
            textCol.trailingAnchor.constraint(lessThanOrEqualTo: buttonStack.leadingAnchor, constant: -FoveaSpace.x3),
            textCol.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            textCol.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
            textCol.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),

            buttonStack.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            buttonStack.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])

        return makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.section.about", default: "关于"),
            rows: [[row]]
        )
    }

    private func buildShortcutsTabView() -> NSView {
        let (brightRow, brightSwitch) = makeSettingRow(
            iconName: "sun.max.fill",
            iconTint: .systemOrange,
            title: FoveaL10n.tr("settings.shortcuts.brightness_title", default: "接管亮度键 (F1 / F2)"),
            subtitle: nil,
            isOn: settings.interceptBrightnessKeys,
            action: #selector(handleInterceptBrightnessToggled(_:))
        )
        brightnessKeySwitch = brightSwitch

        let (volRow, volSwitch) = makeSettingRow(
            iconName: "speaker.wave.2.fill",
            iconTint: .systemTeal,
            title: FoveaL10n.tr("settings.shortcuts.volume_title", default: "接管音量键 (F10 / F11 / F12)"),
            subtitle: FoveaL10n.tr("settings.shortcuts.volume_subtitle", default: "控制支持 DDC 的外接显示器硬件音量"),
            isOn: settings.interceptVolumeKeys,
            action: #selector(handleInterceptVolumeToggled(_:))
        )
        volumeKeySwitch = volSwitch

        let (holdBlankRow, holdSwitch) = makeSettingRow(
            iconName: "moon.zzz.fill",
            iconTint: .systemPurple,
            title: FoveaL10n.tr("settings.shortcuts.holdblank_title", default: "长按亮度减熄屏"),
            subtitle: FoveaL10n.tr("settings.shortcuts.holdblank_subtitle", default: "最低亮度长按 3 秒软熄屏，按亮度键唤醒"),
            isOn: settings.holdBrightnessDownToBlank,
            action: #selector(handleHoldBrightnessBlankToggled(_:))
        )
        holdBlankSwitch = holdSwitch

        let holdConflict = NSTextField(wrappingLabelWithString: FoveaL10n.tr("settings.shortcuts.holdblank_conflict", default: "与夜间软件调光冲突，请在常规中关闭"))
        holdConflict.font = FoveaTypography.caption
        holdConflict.textColor = .systemOrange
        holdConflict.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        holdConflict.isHidden = !settings.allowSubZeroDimming
        holdBlankConflictLabel = holdConflict

        let brightTargetPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false, style: .inline)
        brightTargetPopUp.onSelectTag = { [weak self] idx in
            guard let self, idx >= 0, idx < self.brightnessTargetOptions.count else { return }
            self.settings.brightnessKeyTarget = self.brightnessTargetOptions[idx]
        }
        brightnessTargetPopUp = brightTargetPopUp
        let brightTargetRow = makeCompactControlRow(
            title: FoveaL10n.tr("settings.shortcuts.brightness_target", default: "亮度键作用目标"),
            control: brightTargetPopUp,
            leadingIndent: FoveaSpace.x3
        )
        let brightTargetConditional = makeConditionalSectionRow(brightTargetRow, visible: settings.interceptBrightnessKeys)
        brightnessTargetRowView = brightTargetConditional

        let volTargetPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false, style: .inline)
        volTargetPopUp.onSelectTag = { [weak self] idx in
            guard let self, idx >= 0, idx < self.volumeTargetOptions.count else { return }
            self.settings.volumeKeyTarget = self.volumeTargetOptions[idx]
        }
        volumeTargetPopUp = volTargetPopUp
        let volTargetRow = makeCompactControlRow(
            title: FoveaL10n.tr("settings.shortcuts.volume_target", default: "音量键作用目标"),
            control: volTargetPopUp,
            leadingIndent: FoveaSpace.x3
        )
        let volTargetConditional = makeConditionalSectionRow(volTargetRow, visible: settings.interceptVolumeKeys)
        volumeTargetRowView = volTargetConditional

        let hasBuiltin = actions.currentDisplays().contains(where: \.isBuiltin)
        let shortcutsTip = hasBuiltin
            ? FoveaL10n.tr("settings.shortcuts.footer_builtin", default: "按住 ⌥ 调节内置屏，⌥+⇧ 精细微调")
            : FoveaL10n.tr("settings.shortcuts.footer_external", default: "按住 ⌥+⇧ 精细微调")

        let keysTipLabel = NSTextField(wrappingLabelWithString: shortcutsTip)
        keysTipLabel.font = FoveaTypography.microCaption
        keysTipLabel.textColor = .tertiaryLabelColor
        keysTipLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        shortcutsFooterLabel = keysTipLabel

        let keysSection = makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.section.media_keys", default: "媒体键接管"),
            rows: [
                [brightRow, brightTargetConditional],
                [volRow, volTargetConditional],
                [makeRowWithInlineNote(holdBlankRow, note: holdConflict)]
            ],
            footerView: keysTipLabel
        )

        let globalActionsCard = buildGlobalActionHotkeysCard()
        let inputHotkeysCard = buildInputHotkeysCard()

        let trusted = actions.isAccessibilityTrusted()
        axWasTrusted = trusted

        let (statusIndicator, statusDot, statusBadgeLabel) = makeStatusIndicator(
            text: trusted
                ? FoveaL10n.tr("settings.ax.authorized", default: "已授权")
                : FoveaL10n.tr("settings.ax.unauthorized", default: "未授权"),
            dotColor: trusted ? .systemGreen : .systemOrange
        )
        axStatusDot = statusDot
        axStatusLabel = statusBadgeLabel

        let statusTitle = NSTextField(labelWithString: trusted
            ? FoveaL10n.tr("settings.ax.status_ready", default: "媒体键接管已就绪")
            : FoveaL10n.tr("settings.ax.status_required", default: "需要辅助功能权限"))
        statusTitle.font = FoveaTypography.settingTitle
        statusTitle.textColor = .labelColor
        statusTitle.lineBreakMode = .byTruncatingTail
        statusTitle.maximumNumberOfLines = 1
        statusTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        axStatusTitleLabel = statusTitle

        let statusSub = NSTextField(wrappingLabelWithString: "")
        statusSub.font = FoveaTypography.caption
        statusSub.textColor = FoveaColor.subtleSubtitle
        statusSub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        axStatusSubtitleLabel = statusSub

        let openSettingsBtn = FoveaNativeActionButton(
            title: FoveaL10n.tr("settings.ax.open_settings", default: "打开系统设置"),
            controlSize: .small,
            isProminent: !trusted
        )
        openSettingsBtn.onClick = { [weak self] in
            self?.handleOpenAccessibilitySettings()
        }
        axOpenSettingsButton = openSettingsBtn

        let requestBtn = FoveaNativeActionButton(
            title: FoveaL10n.tr("settings.ax.request", default: "请求授权"),
            controlSize: .small
        )
        requestBtn.isHidden = trusted
        requestBtn.onClick = { [weak self] in
            self?.handleRequestAccessibility()
        }
        axRequestButton = requestBtn

        let btnRow = NSStackView(views: [openSettingsBtn, requestBtn])
        btnRow.orientation = .horizontal
        btnRow.alignment = .centerY
        btnRow.spacing = FoveaGestalt.siblingGap
        btnRow.detachesHiddenViews = true
        btnRow.setContentHuggingPriority(.required, for: .horizontal)
        btnRow.setContentCompressionResistancePriority(.required, for: .horizontal)

        let textCol = NSStackView(views: [statusTitle, statusSub])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = FoveaGestalt.atomicGap
        textCol.detachesHiddenViews = true
        textCol.translatesAutoresizingMaskIntoConstraints = false
        textCol.setContentHuggingPriority(.init(1), for: .horizontal)
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let axRow = NSView()
        axRow.translatesAutoresizingMaskIntoConstraints = false
        btnRow.translatesAutoresizingMaskIntoConstraints = false
        axRow.addSubview(textCol)
        axRow.addSubview(btnRow)
        let axTightH = axRow.heightAnchor.constraint(equalTo: textCol.heightAnchor)
        axTightH.priority = .defaultHigh
        NSLayoutConstraint.activate([
            textCol.leadingAnchor.constraint(equalTo: axRow.leadingAnchor),
            textCol.trailingAnchor.constraint(lessThanOrEqualTo: btnRow.leadingAnchor, constant: -FoveaGestalt.sectionGap),
            textCol.topAnchor.constraint(greaterThanOrEqualTo: axRow.topAnchor),
            textCol.bottomAnchor.constraint(lessThanOrEqualTo: axRow.bottomAnchor),
            textCol.centerYAnchor.constraint(equalTo: axRow.centerYAnchor),
            btnRow.trailingAnchor.constraint(equalTo: axRow.trailingAnchor),
            btnRow.centerYAnchor.constraint(equalTo: axRow.centerYAnchor),
            axRow.heightAnchor.constraint(greaterThanOrEqualTo: textCol.heightAnchor),
            axRow.heightAnchor.constraint(greaterThanOrEqualTo: btnRow.heightAnchor),
            axTightH
        ])

        let axSection = makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.ax.title", default: "辅助功能权限"),
            trailingView: statusIndicator,
            rows: [[axRow]]
        )

        var sections: [NSView] = []
        if !trusted {
            sections.append(axSection)
        }
        sections.append(keysSection)
        sections.append(globalActionsCard)
        sections.append(inputHotkeysCard)
        if trusted {
            sections.append(axSection)
        }
        return makeSettingsScrollContainer(sections: sections)
    }

    private func makeSettingsScrollContainer(sections: [NSView]) -> NSView {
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

        let bodyStack = NSStackView(views: sections)
        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = Layout.sectionGap
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        for arranged in bodyStack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        }

        docContainer.addSubview(bodyStack)
        scrollView.documentView = docContainer
        root.addSubview(scrollView)
        attachScrollOverflowFades(
            to: scrollView,
            documentView: docContainer,
            in: root,
            below: root.topAnchor,
            above: root.bottomAnchor
        )

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            docContainer.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            docContainer.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            docContainer.topAnchor.constraint(equalTo: clipView.topAnchor),
            docContainer.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            bodyStack.leadingAnchor.constraint(equalTo: docContainer.leadingAnchor, constant: Layout.horizontalMargin),
            bodyStack.trailingAnchor.constraint(equalTo: docContainer.trailingAnchor, constant: -Layout.horizontalMargin),
            bodyStack.topAnchor.constraint(equalTo: docContainer.topAnchor, constant: Layout.topPadding),
            bodyStack.bottomAnchor.constraint(equalTo: docContainer.bottomAnchor, constant: -Layout.bottomPadding)
        ])

        return root
    }

    private func makeStatusIndicator(
        text: String,
        dotColor: NSColor
    ) -> (NSStackView, FoveaStatusDotView, NSTextField) {
        let dot = FoveaStatusDotView(color: dotColor, diameter: 7)
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = FoveaColor.subtleSubtitle
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stack = NSStackView(views: [dot, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = FoveaGestalt.siblingGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.required, for: .horizontal)
        stack.setContentCompressionResistancePriority(.required, for: .horizontal)
        return (stack, dot, label)
    }

    private func makeHotkeyRecorderRow(
        title: String,
        clearAccessibilityLabel: String,
        slot: RecordingHotkeySlot
    ) -> (NSView, FoveaActionPillButton, FoveaIconButton) {
        let nameLabel = NSTextField(labelWithString: title)
        nameLabel.font = FoveaTypography.settingTitle
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let recorderBtn = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.shortcuts.record", default: "录制"),
            symbolName: nil,
            height: FoveaGestalt.compactButtonHeight,
            style: .bordered
        )
        recorderBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: Layout.hotkeySlotMinWidth).isActive = true
        recorderBtn.onClick = { [weak self] in
            self?.toggleHotkeyRecording(for: slot)
        }

        let clearBtn = FoveaIconButton(
            symbolName: "xmark",
            accessibilityLabel: clearAccessibilityLabel,
            tooltip: FoveaL10n.tr("settings.shortcuts.clear", default: "清除快捷键"),
            pointSize: 10,
            weight: .semibold,
            dimension: FoveaGestalt.compactButtonHeight
        )
        clearBtn.isHidden = true
        clearBtn.onClick = { [weak self] in
            self?.clearHotkeyBinding(for: slot)
        }

        let trailing = NSStackView(views: [clearBtn, recorderBtn])
        trailing.orientation = .horizontal
        trailing.alignment = .centerY
        trailing.spacing = FoveaSpace.x1
        trailing.detachesHiddenViews = true
        trailing.translatesAutoresizingMaskIntoConstraints = false
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(nameLabel)
        row.addSubview(trailing)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: FoveaGestalt.compactButtonHeight),
            nameLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            nameLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -FoveaSpace.x3),
            trailing.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            trailing.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            trailing.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
            trailing.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor)
        ])

        return (row, recorderBtn, clearBtn)
    }

    private func buildGlobalActionHotkeysCard() -> NSView {
        var rows: [[NSView]] = []

        globalHotkeyRecorderButtons.removeAll()
        globalHotkeyClearButtons.removeAll()
        for action in GlobalActionHotkey.allCases {
            let (row, recorderBtn, clearBtn) = makeHotkeyRecorderRow(
                title: action.displayName,
                clearAccessibilityLabel: FoveaL10n.trFormat("settings.shortcuts.clear_action", default: "清除 %@ 快捷键", action.displayName),
                slot: .globalAction(action)
            )
            globalHotkeyRecorderButtons[action] = recorderBtn
            globalHotkeyClearButtons[action] = clearBtn
            rows.append([row])
        }

        presetHotkeyRecorderButtons.removeAll()
        presetHotkeyClearButtons.removeAll()
        let savedPresets = PresetService.shared.presets
        for preset in savedPresets {
            let (row, recorderBtn, clearBtn) = makeHotkeyRecorderRow(
                title: FoveaL10n.trFormat("settings.shortcuts.preset_row", default: "预设：%@", preset.name),
                clearAccessibilityLabel: FoveaL10n.trFormat("settings.shortcuts.clear_action", default: "清除 %@ 快捷键", preset.name),
                slot: .preset(preset.id)
            )
            presetHotkeyRecorderButtons[preset.id] = recorderBtn
            presetHotkeyClearButtons[preset.id] = clearBtn
            rows.append([row])
        }

        return makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.shortcuts.global_title", default: "全局控制与预设快捷键"),
            trailingCaption: FoveaL10n.tr("settings.shortcuts.no_ax", default: "免辅助功能权限"),
            rows: rows,
            compactRows: true
        )
    }

    private func buildInputHotkeysCard() -> NSView {
        let targetPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false, style: .inline)
        targetPopUp.onSelectTag = { [weak self] idx in
            guard let self, idx >= 0, idx < self.hotkeyTargetOptions.count else { return }
            self.settings.inputHotkeyTarget = self.hotkeyTargetOptions[idx]
        }
        hotkeyTargetPopUp = targetPopUp

        let targetRow = makeCompactControlRow(
            title: FoveaL10n.tr("settings.shortcuts.target", default: "作用目标"),
            control: targetPopUp
        )

        hotkeyRecorderButtons.removeAll()
        hotkeyClearButtons.removeAll()
        var rows: [[NSView]] = [[targetRow]]
        for action in InputHotkeyAction.allCases {
            let (row, recorderBtn, clearBtn) = makeHotkeyRecorderRow(
                title: action.displayName,
                clearAccessibilityLabel: FoveaL10n.trFormat("settings.shortcuts.clear_action", default: "清除 %@ 快捷键", action.displayName),
                slot: .input(action)
            )
            hotkeyRecorderButtons[action] = recorderBtn
            hotkeyClearButtons[action] = clearBtn
            rows.append([row])
        }

        let section = makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.shortcuts.input_title", default: "全局信号源快捷键"),
            trailingCaption: FoveaL10n.tr("settings.shortcuts.no_ax", default: "免辅助功能权限"),
            rows: rows,
            compactRows: true
        )

        refreshAllHotkeysUI()
        return section
    }

    private func makeCompactControlRow(title: String, control: NSView, leadingIndent: CGFloat = 0) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = leadingIndent > 0 ? FoveaTypography.formLabel : FoveaTypography.settingTitle
        label.textColor = leadingIndent > 0 ? FoveaColor.formLabel : .labelColor
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false

        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)
        row.addSubview(control)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: FoveaGestalt.inlineControlHeight),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: leadingIndent),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -FoveaSpace.x3),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            control.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
            control.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor)
        ])
        return row
    }

    private func makeRowWithInlineNote(_ row: NSView, note: NSView) -> NSView {
        let stack = NSStackView(views: [row, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = FoveaGestalt.siblingGap
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        note.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func makeConditionalSectionRow(_ row: NSView, visible: Bool) -> NSView {
        let sep = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)
        let stack = NSStackView(views: [sep, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Layout.dividerGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        sep.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.isHidden = !visible
        return stack
    }

    private func buildDisplaysTabView() -> NSView {
        let root = NSView()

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

        let docContainer = FlippedStackContainerView()
        docContainer.translatesAutoresizingMaskIntoConstraints = false

        let topBar = NSView()
        topBar.translatesAutoresizingMaskIntoConstraints = false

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

        let segmented = NSSegmentedControl()
        segmented.segmentStyle = .rounded
        segmented.trackingMode = .selectOne
        segmented.controlSize = .regular
        segmented.target = self
        segmented.action = #selector(handleDisplaySegmentChanged(_:))
        segmented.translatesAutoresizingMaskIntoConstraints = false
        displaySelectorControl = segmented

        selectorDoc.addSubview(segmented)
        selectorScroll.documentView = selectorDoc
        topBar.addSubview(selectorScroll)

        let identifyButton = FoveaNativeActionButton(
            title: FoveaL10n.tr("settings.displays.identify", default: "识别屏幕"),
            controlSize: .regular
        )
        identifyButton.onClick = { [weak self] in
            self?.actions.onIdentifyScreensRequested()
        }
        topBar.addSubview(identifyButton)

        let sectionsHost = FlippedStackContainerView()
        sectionsHost.translatesAutoresizingMaskIntoConstraints = false
        displayCardHost = sectionsHost

        docContainer.addSubview(topBar)
        docContainer.addSubview(sectionsHost)
        cardScroll.documentView = docContainer
        root.addSubview(cardScroll)

        attachScrollOverflowFades(
            to: cardScroll,
            documentView: docContainer,
            in: root,
            below: root.topAnchor,
            above: root.bottomAnchor
        )

        NSLayoutConstraint.activate([
            cardScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            cardScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            cardScroll.topAnchor.constraint(equalTo: root.topAnchor),
            cardScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            docContainer.leadingAnchor.constraint(equalTo: cardClip.leadingAnchor),
            docContainer.trailingAnchor.constraint(equalTo: cardClip.trailingAnchor),
            docContainer.topAnchor.constraint(equalTo: cardClip.topAnchor),
            docContainer.widthAnchor.constraint(equalTo: cardScroll.widthAnchor),

            topBar.leadingAnchor.constraint(equalTo: docContainer.leadingAnchor, constant: Layout.horizontalMargin),
            topBar.trailingAnchor.constraint(equalTo: docContainer.trailingAnchor, constant: -Layout.horizontalMargin),
            topBar.topAnchor.constraint(equalTo: docContainer.topAnchor, constant: Layout.topPadding),
            topBar.heightAnchor.constraint(equalToConstant: Self.selectorPillHeight),

            selectorScroll.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            selectorScroll.trailingAnchor.constraint(equalTo: identifyButton.leadingAnchor, constant: -FoveaSpace.x2),
            selectorScroll.topAnchor.constraint(equalTo: topBar.topAnchor),
            selectorScroll.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),

            identifyButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            identifyButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            selectorDoc.leadingAnchor.constraint(equalTo: selectorScroll.contentView.leadingAnchor),
            selectorDoc.topAnchor.constraint(equalTo: selectorScroll.contentView.topAnchor),
            selectorDoc.bottomAnchor.constraint(equalTo: selectorScroll.contentView.bottomAnchor),
            selectorDoc.heightAnchor.constraint(equalTo: selectorScroll.heightAnchor),

            segmented.leadingAnchor.constraint(equalTo: selectorDoc.leadingAnchor, constant: 2),
            segmented.trailingAnchor.constraint(equalTo: selectorDoc.trailingAnchor, constant: -2),
            segmented.centerYAnchor.constraint(equalTo: selectorDoc.centerYAnchor),

            sectionsHost.leadingAnchor.constraint(equalTo: docContainer.leadingAnchor),
            sectionsHost.trailingAnchor.constraint(equalTo: docContainer.trailingAnchor),
            sectionsHost.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: FoveaSpace.x3),
            sectionsHost.bottomAnchor.constraint(equalTo: docContainer.bottomAnchor)
        ])

        rebuildDisplaysSelectionUI(preserveScrollPosition: false)
        return root
    }

    @objc private func handleDisplaySegmentChanged(_ sender: NSSegmentedControl) {
        let idx = sender.selectedSegment
        guard idx >= 0, idx < displaySelectorUUIDs.count else { return }
        let targetUUID = displaySelectorUUIDs[idx]
        guard selectedDisplayUUID != targetUUID else { return }
        selectedDisplayUUID = targetUUID
        rebuildDisplaysSelectionUI(preserveScrollPosition: false)
    }

    private func makeSettingsSectionCard(
        title: String,
        trailingCaption: String? = nil,
        trailingView: NSView? = nil,
        rows: [[NSView]],
        footerView: NSView? = nil,
        compactRows: Bool = false
    ) -> NSView {
        let wrapper = NSStackView()
        wrapper.orientation = .vertical
        wrapper.alignment = .leading
        wrapper.spacing = FoveaGestalt.siblingGap
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let headerLabel = NSTextField(labelWithString: title)
        headerLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        headerLabel.textColor = FoveaColor.subtleSubtitle
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        let headerWrap = NSView()
        headerWrap.translatesAutoresizingMaskIntoConstraints = false
        headerWrap.addSubview(headerLabel)
        var headerConstraints: [NSLayoutConstraint] = [
            headerLabel.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor, constant: FoveaSpace.x1),
            headerLabel.topAnchor.constraint(greaterThanOrEqualTo: headerWrap.topAnchor),
            headerLabel.bottomAnchor.constraint(lessThanOrEqualTo: headerWrap.bottomAnchor),
            headerLabel.centerYAnchor.constraint(equalTo: headerWrap.centerYAnchor)
        ]
        if let trailingView {
            trailingView.translatesAutoresizingMaskIntoConstraints = false
            headerWrap.addSubview(trailingView)
            headerConstraints.append(contentsOf: [
                headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingView.leadingAnchor, constant: -FoveaSpace.x2),
                trailingView.trailingAnchor.constraint(equalTo: headerWrap.trailingAnchor, constant: -FoveaSpace.x1),
                trailingView.topAnchor.constraint(greaterThanOrEqualTo: headerWrap.topAnchor),
                trailingView.bottomAnchor.constraint(lessThanOrEqualTo: headerWrap.bottomAnchor),
                trailingView.centerYAnchor.constraint(equalTo: headerWrap.centerYAnchor)
            ])
        } else if let trailingCaption {
            let capBadge = FoveaBadgeView(text: trailingCaption, style: .neutral, compact: true)
            capBadge.translatesAutoresizingMaskIntoConstraints = false
            headerWrap.addSubview(capBadge)
            headerConstraints.append(contentsOf: [
                headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: capBadge.leadingAnchor, constant: -FoveaSpace.x2),
                capBadge.trailingAnchor.constraint(equalTo: headerWrap.trailingAnchor, constant: -FoveaSpace.x1),
                capBadge.topAnchor.constraint(greaterThanOrEqualTo: headerWrap.topAnchor),
                capBadge.bottomAnchor.constraint(lessThanOrEqualTo: headerWrap.bottomAnchor),
                capBadge.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor)
            ])
        } else {
            headerConstraints.append(headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerWrap.trailingAnchor))
        }
        NSLayoutConstraint.activate(headerConstraints)

        let card = FoveaCardContainerView()
        card.surfaceStyle = .settings
        card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false

        let dividerGap = compactRows ? Layout.compactDividerGap : Layout.dividerGap
        for (groupIdx, group) in rows.enumerated() {
            if groupIdx > 0 {
                let sep = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)
                stack.addArrangedSubview(sep)
                stack.setCustomSpacing(dividerGap, after: sep)
            }
            for (rowIdx, row) in group.enumerated() {
                stack.addArrangedSubview(row)
                let isLastInGroup = (rowIdx == group.count - 1)
                let isLastGroup = (groupIdx == rows.count - 1)
                if !isLastInGroup || !isLastGroup {
                    stack.setCustomSpacing(dividerGap, after: row)
                }
            }
        }
        for arranged in stack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let vPad = compactRows ? Layout.compactCardVerticalPadding : Layout.cardVerticalPadding
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Layout.cardHorizontalPadding),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Layout.cardHorizontalPadding),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: vPad),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -vPad)
        ])

        wrapper.addArrangedSubview(headerWrap)
        wrapper.addArrangedSubview(card)
        headerWrap.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
        card.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true

        if let footerView {
            let footerWrap = NSView()
            footerWrap.translatesAutoresizingMaskIntoConstraints = false
            footerView.translatesAutoresizingMaskIntoConstraints = false
            footerWrap.addSubview(footerView)
            NSLayoutConstraint.activate([
                footerView.leadingAnchor.constraint(equalTo: footerWrap.leadingAnchor, constant: FoveaSpace.x1),
                footerView.trailingAnchor.constraint(equalTo: footerWrap.trailingAnchor, constant: -FoveaSpace.x1),
                footerView.topAnchor.constraint(equalTo: footerWrap.topAnchor),
                footerView.bottomAnchor.constraint(equalTo: footerWrap.bottomAnchor, constant: -FoveaSpace.x1)
            ])
            wrapper.setCustomSpacing(FoveaSpace.x1, after: card)
            wrapper.addArrangedSubview(footerWrap)
            footerWrap.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
        }

        return wrapper
    }

    private func attachScrollOverflowFades(
        to scrollView: FoveaOverlayScrollView,
        documentView: NSView,
        in container: NSView,
        below topAnchor: NSLayoutYAxisAnchor?,
        above bottomAnchor: NSLayoutYAxisAnchor
    ) {
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        documentView.postsFrameChangedNotifications = true

        let bottomFade = FoveaBottomOverflowFadeView(hairlineInset: 0, edge: .bottom)
        bottomFade.translatesAutoresizingMaskIntoConstraints = false
        bottomFade.isHidden = true
        container.addSubview(bottomFade)

        var constraints: [NSLayoutConstraint] = [
            bottomFade.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bottomFade.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bottomFade.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomFade.heightAnchor.constraint(equalToConstant: FoveaSpace.x5)
        ]

        var topFade: FoveaBottomOverflowFadeView?
        if let topAnchor {
            let tf = FoveaBottomOverflowFadeView(hairlineInset: 0, edge: .top)
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.isHidden = true
            container.addSubview(tf)
            constraints.append(contentsOf: [
                tf.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                tf.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                tf.topAnchor.constraint(equalTo: topAnchor),
                tf.heightAnchor.constraint(equalToConstant: FoveaSpace.x4)
            ])
            topFade = tf
        }

        NSLayoutConstraint.activate(constraints)

        let updateFades: @MainActor () -> Void = { [weak scrollView, weak documentView, weak bottomFade, weak topFade] in
            guard let scrollView, let documentView, let bottomFade else { return }
            let visibleHeight = scrollView.contentView.bounds.height
            guard visibleHeight > 0 else {
                bottomFade.isHidden = true
                topFade?.isHidden = true
                return
            }
            let scrollY = scrollView.contentView.bounds.origin.y
            let docHeight = documentView.bounds.height
            let visibleBottom = scrollY + visibleHeight
            bottomFade.isHidden = !((docHeight - visibleBottom) > 6)
            topFade?.isHidden = !(scrollY > 4)
        }

        scrollView.onDidTile = {
            MainActor.assumeIsolated {
                updateFades()
            }
        }

        let boundsToken = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated { updateFades() }
        }
        let clipFrameToken = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: scrollView.contentView,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated { updateFades() }
        }
        let docFrameToken = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: documentView,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated { updateFades() }
        }
        tabScrollObservers.append(contentsOf: [boundsToken, clipFrameToken, docFrameToken])
        DispatchQueue.main.async {
            updateFades()
        }
    }

    private func rebuildDisplaysSelectionUI(preserveScrollPosition: Bool) {
        guard let segmented = displaySelectorControl, let cardHost = displayCardHost else { return }

        let savedOrigin = preserveScrollPosition ? displayCardScrollView?.contentView.bounds.origin : nil
        let displays = actions.currentDisplays().filter { !$0.isVirtual }

        inputPortNameLabels = [:]
        inputPortsResetButton = nil
        copyDiagnosticsButton = nil

        foveaWithoutImplicitLayerActions {
            cardHost.subviews.forEach { $0.removeFromSuperview() }

            guard !displays.isEmpty else {
                selectedDisplayUUID = nil
                displaySelectorUUIDs = []
                segmented.segmentCount = 0
                segmented.isHidden = true

                let bodyStack = NSStackView(views: [buildEmptyDisplaysCard(), buildDiagnosticsSectionCard()])
                bodyStack.orientation = .vertical
                bodyStack.alignment = .leading
                bodyStack.spacing = Layout.sectionGap
                bodyStack.translatesAutoresizingMaskIntoConstraints = false
                for arranged in bodyStack.arrangedSubviews {
                    arranged.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
                }

                cardHost.addSubview(bodyStack)
                NSLayoutConstraint.activate([
                    bodyStack.leadingAnchor.constraint(equalTo: cardHost.leadingAnchor, constant: Layout.horizontalMargin),
                    bodyStack.trailingAnchor.constraint(equalTo: cardHost.trailingAnchor, constant: -Layout.horizontalMargin),
                    bodyStack.topAnchor.constraint(equalTo: cardHost.topAnchor),
                    bodyStack.bottomAnchor.constraint(equalTo: cardHost.bottomAnchor, constant: -Layout.bottomPadding)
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

            displaySelectorUUIDs = displays.map(\.displayUUID)
            segmented.isHidden = false
            segmented.segmentCount = displays.count
            for (idx, display) in displays.enumerated() {
                let pillTitle = display.spatialTag.map { "\(display.name)（\($0)）" } ?? display.name
                segmented.setLabel(pillTitle, forSegment: idx)
                segmented.setImage(nil, forSegment: idx)
            }
            if let selectedIdx = displaySelectorUUIDs.firstIndex(where: { $0 == selectedDisplayUUID }) {
                segmented.selectedSegment = selectedIdx
            } else {
                segmented.selectedSegment = 0
            }

            let selectedDisplay = displays.first(where: { $0.displayUUID == selectedDisplayUUID }) ?? displays[0]
            let sectionsStack = buildDisplaySectionsStack(for: selectedDisplay)
            cardHost.addSubview(sectionsStack)
            NSLayoutConstraint.activate([
                sectionsStack.leadingAnchor.constraint(equalTo: cardHost.leadingAnchor, constant: Layout.horizontalMargin),
                sectionsStack.trailingAnchor.constraint(equalTo: cardHost.trailingAnchor, constant: -Layout.horizontalMargin),
                sectionsStack.topAnchor.constraint(equalTo: cardHost.topAnchor),
                sectionsStack.bottomAnchor.constraint(equalTo: cardHost.bottomAnchor, constant: -Layout.bottomPadding)
            ])

            cardHost.superview?.layoutSubtreeIfNeeded()
            if let scrollView = displayCardScrollView, let docView = scrollView.documentView {
                let clipView = scrollView.contentView
                let maxY = max(0, docView.bounds.height - clipView.bounds.height)
                let targetY = savedOrigin.map { min(maxY, max(0, $0.y)) } ?? 0
                clipView.setBoundsOrigin(NSPoint(x: 0, y: targetY))
                scrollView.reflectScrolledClipView(clipView)
            }
        }
    }

    private func buildEmptyDisplaysCard() -> NSView {
        let card = FoveaCardContainerView()
        card.surfaceStyle = .settings
        card.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: FoveaL10n.tr("settings.displays.none_detected", default: "未检测到显示器"))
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

    private func buildDisplayIdentityBanner(for display: DisplayInfo) -> NSView {
        let card = FoveaCardContainerView()
        card.surfaceStyle = .settings
        card.translatesAutoresizingMaskIntoConstraints = false

        let isDDCReady = !display.isBuiltin && display.ddcSupported && !display.ddcDisabledByUser

        let iconWell = FoveaNeutralIconWellView(dimension: 36)
        iconWell.isAccented = display.isMain
        iconWell.setSymbol(
            display.isBuiltin ? "laptopcomputer" : "display",
            accessibilityDescription: display.name
        )

        let titleLabel = NSTextField(labelWithString: display.name)
        titleLabel.font = FoveaTypography.cardTitle
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let fullMetaText = FoveaL10n.trFormat(
            "settings.displays.meta_format",
            default: "原生 %d×%d · Vendor 0x%04X · Product 0x%04X",
            display.nativeWidth,
            display.nativeHeight,
            display.vendorID,
            display.productID
        )
        let compactMetaText = fullMetaText.components(separatedBy: " · ").first ?? fullMetaText
        let metaLabel = NSTextField(labelWithString: compactMetaText)
        metaLabel.toolTip = fullMetaText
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
        titleCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let statusText: String
        let statusDotColor: NSColor
        if display.isBuiltin {
            statusText = FoveaL10n.tr("settings.displays.badge_builtin", default: "内置原生")
            statusDotColor = .systemBlue
        } else if isDDCReady {
            statusText = FoveaL10n.tr("settings.displays.badge_ddc_ready", default: "DDC 就绪")
            statusDotColor = .systemGreen
        } else {
            statusText = FoveaL10n.tr("settings.displays.badge_software", default: "软件调光")
            statusDotColor = .tertiaryLabelColor
        }

        let (statusStack, _, _) = makeStatusIndicator(text: statusText, dotColor: statusDotColor)

        card.addSubview(iconWell)
        card.addSubview(titleCol)
        card.addSubview(statusStack)

        NSLayoutConstraint.activate([
            iconWell.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Layout.cardHorizontalPadding),
            iconWell.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            titleCol.leadingAnchor.constraint(equalTo: iconWell.trailingAnchor, constant: FoveaSpace.x3),
            titleCol.trailingAnchor.constraint(lessThanOrEqualTo: statusStack.leadingAnchor, constant: -FoveaSpace.x3),
            titleCol.topAnchor.constraint(equalTo: card.topAnchor, constant: Layout.cardVerticalPadding),
            titleCol.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Layout.cardVerticalPadding),

            statusStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Layout.cardHorizontalPadding),
            statusStack.centerYAnchor.constraint(equalTo: card.centerYAnchor)
        ])

        return card
    }

    private func buildDisplaySectionsStack(for display: DisplayInfo) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Layout.sectionGap
        stack.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(buildDisplayIdentityBanner(for: display))

        if display.isBuiltin {
            let note = NSTextField(wrappingLabelWithString: FoveaL10n.tr(
                "settings.displays.builtin_note",
                default: "内置显示器由 macOS 原生控制"
            ))
            note.font = FoveaTypography.caption
            note.textColor = FoveaColor.subtleSubtitle
            note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let calibrationSection = makeSettingsSectionCard(
                title: FoveaL10n.tr("settings.section.calibration", default: "校准"),
                rows: [[buildManualMaxNitsRow(for: display)]],
                footerView: note
            )
            stack.addArrangedSubview(calibrationSection)
        } else {
            let uuid = display.displayUUID
            let isDDCDisabled = settings.isDDCDisabled(for: uuid)
            let isSoftBrightness = settings.isBrightnessSoftwareForced(for: uuid)
            let currentDDCMode = isDDCDisabled ? 2 : (isSoftBrightness ? 1 : 0)

            let ddcPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false, style: .inline)
            let ddcMenu = NSMenu()
            let ddcTitles = [
                FoveaL10n.tr("settings.displays.ddc_auto", default: "自动 (硬件 DDC)"),
                FoveaL10n.tr("settings.displays.ddc_soft_brightness", default: "仅软件调光"),
                FoveaL10n.tr("settings.displays.ddc_disabled", default: "禁用 DDC")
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
                title: FoveaL10n.tr("settings.displays.ddc_mode_title", default: "调光方式"),
                subtitle: FoveaL10n.tr("settings.displays.ddc_mode_subtitle", default: "调光异常或闪烁时可切换软件调光"),
                control: ddcPopUp
            )

            let isVolDisabled = settings.isVolumeDisabled(for: uuid)
            let isVolForced = settings.isVolumeForced(for: uuid)
            let currentVolMode = isVolDisabled ? 2 : (isVolForced ? 1 : 0)

            let volPopUp = FoveaPopUpButton(monospacedDigits: false, expandsToFill: false, style: .inline)
            let volMenu = NSMenu()
            let volTitles = [
                FoveaL10n.tr("settings.displays.vol_auto", default: "自动探测"),
                FoveaL10n.tr("settings.displays.vol_force", default: "强制启用"),
                FoveaL10n.tr("settings.displays.vol_disable", default: "禁用并隐藏")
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
                ? FoveaL10n.tr("settings.displays.vol_ddc_disabled", default: "已禁用 DDC，硬件音量不可用")
                : FoveaL10n.tr("settings.displays.vol_mode_subtitle", default: "未识别扬声器时可强制启用")
            let volumeModeRow = wrapSettingRow(
                iconTile: nil,
                title: FoveaL10n.tr("settings.displays.vol_mode_title", default: "硬件音量"),
                subtitle: volSubtitle,
                control: volPopUp
            )
            volumeModeRow.alphaValue = isDDCDisabled ? 0.48 : 1.0

            let hardwareSection = makeSettingsSectionCard(
                title: FoveaL10n.tr("settings.section.hardware", default: "硬件控制"),
                rows: [
                    [ddcModeRow],
                    [volumeModeRow]
                ]
            )
            let calibrationSection = makeSettingsSectionCard(
                title: FoveaL10n.tr("settings.section.calibration", default: "校准"),
                rows: [
                    [buildManualMaxNitsRow(for: display)],
                    [buildManualDiagonalRow(for: display)]
                ]
            )
            let inputPortsSection = buildCustomInputPortsSection(for: display)

            stack.addArrangedSubview(hardwareSection)
            stack.addArrangedSubview(calibrationSection)
            stack.addArrangedSubview(inputPortsSection)
        }

        stack.addArrangedSubview(buildDiagnosticsSectionCard())

        for arranged in stack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func buildDiagnosticsSectionCard() -> NSView {
        let exportLogButton = FoveaNativeActionButton(
            title: FoveaL10n.tr("settings.displays.export_log", default: "导出日志"),
            controlSize: .small
        )
        exportLogButton.onClick = { [weak self] in
            self?.handleExportDiagnosticsLog()
        }

        let copyButton = FoveaNativeActionButton(
            title: FoveaL10n.tr("settings.displays.copy_diag", default: "复制诊断"),
            controlSize: .small
        )
        copyButton.onClick = { [weak self] in
            self?.handleCopyDiagnostics()
        }
        copyDiagnosticsButton = copyButton

        let actionsStack = NSStackView(views: [exportLogButton, copyButton])
        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = FoveaGestalt.siblingGap

        let diagRow = wrapSettingRow(
            iconTile: nil,
            title: FoveaL10n.tr("settings.displays.diag_title", default: "诊断日志"),
            subtitle: FoveaL10n.tr("settings.displays.privacy_note", default: "不含个人隐私"),
            control: actionsStack
        )

        return makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.section.diagnostics", default: "诊断"),
            rows: [[diagRow]]
        )
    }

    private func makeSettingRow(
        iconName: String,
        iconTint: NSColor,
        title: String,
        subtitle: String? = nil,
        isOn: Bool,
        action: Selector,
        leadingIndent: CGFloat = 0
    ) -> (NSView, NSSwitch) {
        _ = iconName
        _ = iconTint
        let toggle = NSSwitch()
        toggle.controlSize = .small
        toggle.state = isOn ? .on : .off
        toggle.target = self
        toggle.action = action
        return (wrapSettingRow(iconTile: nil, title: title, subtitle: subtitle, control: toggle, leadingIndent: leadingIndent), toggle)
    }

    private func wrapSettingRow(
        iconTile: FoveaIconTileView?,
        title: String,
        subtitle: String? = nil,
        control: NSView,
        leadingIndent: CGFloat = 0
    ) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = FoveaTypography.settingTitle
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var textViews: [NSView] = [titleLabel]
        if let subtitle, !subtitle.isEmpty {
            let subtitleLabel = NSTextField(wrappingLabelWithString: subtitle)
            subtitleLabel.font = FoveaTypography.caption
            subtitleLabel.textColor = FoveaColor.subtleSubtitle
            subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            textViews.append(subtitleLabel)
        }

        let textCol = NSStackView(views: textViews)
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

            textCol.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -FoveaGestalt.sectionGap),
            textCol.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
            textCol.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
            textCol.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualTo: textCol.heightAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualTo: control.heightAnchor),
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
            constraints.append(textCol.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: leadingIndent))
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
            launchStatusLabel?.stringValue = FoveaL10n.tr(
                "settings.general.launch_approval",
                default: "请在系统设置 → 通用 → 登录项中允许 Fovea 后台运行"
            )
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
        autoBrightnessRelativeRowView?.isHidden = !settings.autoBrightnessEnabled
        subZeroDimmingSwitch?.state = settings.allowSubZeroDimming ? .on : .off
        autoRestoreAlignmentSwitch?.state = settings.autoRestoreAlignmentLayout ? .on : .off
        edgeCrossingSwitch?.state = settings.edgeCrossingEnabled ? .on : .off
        kvmDisconnectSwitch?.state = settings.disconnectOnInputSwitch ? .on : .off
        dockedBuiltinOffSwitch?.state = settings.autoDisableBuiltinWhenDocked ? .on : .off
        brightnessKeySwitch?.state = settings.interceptBrightnessKeys ? .on : .off
        brightnessTargetRowView?.isHidden = !settings.interceptBrightnessKeys
        volumeKeySwitch?.state = settings.interceptVolumeKeys ? .on : .off
        volumeTargetRowView?.isHidden = !settings.interceptVolumeKeys
        holdBlankSwitch?.state = settings.holdBrightnessDownToBlank ? .on : .off
        holdBlankSwitch?.isEnabled = !settings.allowSubZeroDimming
        holdBlankConflictLabel?.isHidden = !settings.allowSubZeroDimming
        if let footerLabel = shortcutsFooterLabel {
            let hasBuiltin = actions.currentDisplays().contains(where: \.isBuiltin)
            footerLabel.stringValue = hasBuiltin
                ? FoveaL10n.tr("settings.shortcuts.footer_builtin", default: "按住 ⌥ 调节内置屏，⌥+⇧ 精细微调")
                : FoveaL10n.tr("settings.shortcuts.footer_external", default: "按住 ⌥+⇧ 精细微调")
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
        window?.title = activeTab.title
    }

    private func refreshAccessibilityUI() {
        let trusted = actions.isAccessibilityTrusted()
        axWasTrusted = trusted
        axStatusDot?.setColor(trusted ? .systemGreen : .systemOrange)
        axStatusLabel?.stringValue = trusted
            ? FoveaL10n.tr("settings.ax.authorized", default: "已授权")
            : FoveaL10n.tr("settings.ax.unauthorized", default: "未授权")
        axStatusTitleLabel?.stringValue = trusted
            ? FoveaL10n.tr("settings.ax.status_ready", default: "媒体键接管已就绪")
            : FoveaL10n.tr("settings.ax.status_required", default: "需要辅助功能权限")
        axOpenSettingsButton?.setProminent(!trusted)
        axRequestButton?.isHidden = trusted
        if trusted {
            axStatusSubtitleLabel?.stringValue = ""
            axStatusSubtitleLabel?.isHidden = true
        } else {
            axStatusSubtitleLabel?.stringValue = FoveaL10n.tr("settings.ax.subtitle_missing", default: "在系统设置 → 隐私与安全性 → 辅助功能中启用 Fovea")
            axStatusSubtitleLabel?.isHidden = false
        }
    }

    private func startAccessibilityPollingIfNeeded() {
        stopAccessibilityPolling()
        guard window?.isVisible == true, activeTab == .shortcuts else { return }
        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasTrusted = self.axWasTrusted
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
                launchStatusLabel?.stringValue = FoveaL10n.tr(
                    "settings.general.launch_approval",
                    default: "请在系统设置 → 通用 → 登录项中允许 Fovea 后台运行"
                )
                launchStatusLabel?.isHidden = false
                actions.openLoginItemsSettings()
            } else {
                launchStatusLabel?.isHidden = true
            }
        case .failure(let error):
            sender.state = actions.isLaunchAtLoginEnabled() ? .on : .off
            let message = FoveaL10n.trFormat(
                "settings.general.launch_failed",
                default: "登录项设置失败：%@",
                error.localizedDescription
            )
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
        autoBrightnessRelativeRowView?.isHidden = !settings.autoBrightnessEnabled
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
        brightnessTargetRowView?.isHidden = !settings.interceptBrightnessKeys
        actions.onMediaKeySettingsChanged()
    }

    @objc private func handleInterceptVolumeToggled(_ sender: NSSwitch) {
        settings.interceptVolumeKeys = (sender.state == .on)
        volumeTargetRowView?.isHidden = !settings.interceptVolumeKeys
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
                    default: "手动 %d nit（上报 %d / %d nit）",
                    manualInt,
                    Int(autoPeak.rounded()),
                    Int(autoAvg.rounded())
                )
            } else if let autoPeak {
                statusText = FoveaL10n.trFormat(
                    "settings.displays.nits_manual_with_auto",
                    default: "手动 %d nit（上报 %d nit）",
                    manualInt,
                    Int(autoPeak.rounded())
                )
            } else {
                statusText = FoveaL10n.tr(
                    "settings.displays.custom_tag",
                    default: "自定义"
                )
            }
        } else if let autoPeak, let autoAvg {
            statusText = FoveaL10n.trFormat(
                "settings.displays.nits_auto_with_avg",
                default: "自动 %d nit（全屏 %d nit）",
                Int(autoPeak.rounded()),
                Int(autoAvg.rounded())
            )
        } else if autoPeak != nil {
            statusText = FoveaL10n.tr(
                "settings.displays.diagonal_auto",
                default: "自动读取 EDID"
            )
        } else {
            statusText = FoveaL10n.tr(
                "settings.displays.nits_unreported",
                default: "EDID 未上报，可手动设置"
            )
        }

        let valueText: String
        let isUnsetValue: Bool
        if let manualNits {
            valueText = "\(Int(manualNits.rounded())) nit"
            isUnsetValue = false
        } else if let autoPeak {
            valueText = "\(Int(autoPeak.rounded())) nit"
            isUnsetValue = false
        } else {
            valueText = FoveaL10n.tr("settings.displays.value_unreported", default: "未上报")
            isUnsetValue = true
        }

        let buttonTitle = isUnsetValue
            ? FoveaL10n.tr("settings.displays.set_action", default: "设置")
            : FoveaL10n.tr("settings.displays.edit_action", default: "编辑")

        let valueLabel = NSTextField(labelWithString: valueText)
        valueLabel.font = FoveaTypography.controlMono
        valueLabel.textColor = isUnsetValue ? .tertiaryLabelColor : .secondaryLabelColor
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let editBtn = FoveaNativeActionButton(
            title: buttonTitle,
            controlSize: .small
        )
        editBtn.onClick = { [weak self] in
            self?.promptManualMaxNits(for: display)
        }

        let trailing = NSStackView(views: [valueLabel, editBtn])
        trailing.orientation = .horizontal
        trailing.alignment = .centerY
        trailing.spacing = FoveaSpace.x2

        return wrapSettingRow(
            iconTile: nil,
            title: FoveaL10n.tr("settings.displays.nits_title", default: "峰值亮度"),
            subtitle: statusText,
            control: trailing
        )
    }

    private func promptManualMaxNits(for display: DisplayInfo) {
        let uuid = display.displayUUID
        let alert = NSAlert()
        alert.messageText = FoveaL10n.tr("settings.displays.nits_alert_title", default: "峰值亮度 (nit)")
        alert.informativeText = FoveaL10n.trFormat(
            "settings.displays.nits_alert_body",
            default: "输入「%@」的峰值亮度（40–10000 nit），留空恢复自动",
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
        let edidMM = CGDisplayScreenSize(display.displayID)
        let edidInches: Double? = (edidMM.width > 0 && edidMM.height > 0)
            ? hypot(Double(edidMM.width), Double(edidMM.height)) / 25.4
            : nil
        let effectiveInches = currentInches ?? edidInches

        let statusText = currentInches != nil
            ? FoveaL10n.tr("settings.displays.custom_tag", default: "自定义")
            : FoveaL10n.tr("settings.displays.diagonal_auto", default: "自动读取 EDID")
        let valueText = effectiveInches.map { FoveaL10n.trFormat("settings.displays.diagonal_value", default: "%.1f 英寸", $0) }
            ?? FoveaL10n.tr("settings.displays.value_auto", default: "自动")
        let buttonTitle = effectiveInches != nil
            ? FoveaL10n.tr("settings.displays.edit_action", default: "编辑")
            : FoveaL10n.tr("settings.displays.set_action", default: "设置")

        let valueLabel = NSTextField(labelWithString: valueText)
        valueLabel.font = FoveaTypography.controlMono
        valueLabel.textColor = effectiveInches != nil ? .secondaryLabelColor : .tertiaryLabelColor
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let editBtn = FoveaNativeActionButton(
            title: buttonTitle,
            controlSize: .small
        )
        editBtn.onClick = { [weak self] in
            self?.promptManualDiagonalInches(for: display)
        }

        let trailing = NSStackView(views: [valueLabel, editBtn])
        trailing.orientation = .horizontal
        trailing.alignment = .centerY
        trailing.spacing = FoveaSpace.x2

        return wrapSettingRow(
            iconTile: nil,
            title: FoveaL10n.tr("settings.displays.diagonal_title", default: "物理尺寸"),
            subtitle: statusText,
            control: trailing
        )
    }

    private func promptManualDiagonalInches(for display: DisplayInfo) {
        let uuid = display.displayUUID
        let alert = NSAlert()
        alert.messageText = FoveaL10n.tr("settings.displays.diagonal_alert_title", default: "物理对角线尺寸")
        alert.informativeText = FoveaL10n.trFormat(
            "settings.displays.diagonal_alert_body",
            default: "输入「%@」的对角线英寸（5–120），留空恢复自动",
            display.name
        )
        alert.alertStyle = .informational
        alert.addButton(withTitle: FoveaL10n.tr("common.save", default: "保存"))
        alert.addButton(withTitle: FoveaL10n.tr("common.restore_auto", default: "恢复自动"))
        alert.addButton(withTitle: FoveaL10n.tr("common.cancel", default: "取消"))

        let field = NSTextField(string: settings.manualDiagonalInches(for: uuid).map { String(format: "%.1f", $0) } ?? "")
        field.placeholderString = "27.0"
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
                let suffix = display.spatialTag.map { " (\($0))" } ?? ""
                titles.append(FoveaL10n.trFormat("settings.shortcuts.target_only", default: "仅 %@", "\(display.name)\(suffix)"))
            }
            let current = settings.brightnessKeyTarget
            if !options.contains(current) {
                options.append(current)
                titles.append(FoveaL10n.tr("settings.shortcuts.target_custom_group", default: "指定显示器组合"))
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
                let suffix = ext.spatialTag.map { " (\($0))" } ?? ""
                titles.append(FoveaL10n.trFormat("settings.shortcuts.target_only", default: "仅 %@", "\(ext.name)\(suffix)"))
            }
            let current = settings.volumeKeyTarget
            if !options.contains(current) {
                options.append(current)
                titles.append(FoveaL10n.tr("settings.shortcuts.target_custom_group", default: "指定显示器组合"))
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
            let hasBinding = (globalBindings[action] != nil)
            globalHotkeyClearButtons[action]?.isEnabled = hasBinding
            globalHotkeyClearButtons[action]?.isHidden = !hasBinding
            guard let button = globalHotkeyRecorderButtons[action] else { continue }
            configureRecorderButton(
                button,
                isRecording: recordingHotkeySlot == .globalAction(action),
                binding: globalBindings[action]
            )
        }

        let presetBindings = settings.presetHotkeyBindings()
        for (presetID, button) in presetHotkeyRecorderButtons {
            let hasBinding = (presetBindings[presetID] != nil)
            presetHotkeyClearButtons[presetID]?.isEnabled = hasBinding
            presetHotkeyClearButtons[presetID]?.isHidden = !hasBinding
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
            button.isSubduedPlaceholder = false
            button.configure(
                title: FoveaL10n.tr("settings.shortcuts.recording", default: "按下快捷键"),
                symbolName: nil,
                active: true,
                accent: .systemOrange
            )
        } else if let binding {
            button.isSubduedPlaceholder = false
            button.configure(
                title: binding.displayString,
                symbolName: nil,
                active: true,
                accent: .controlAccentColor
            )
        } else {
            button.isSubduedPlaceholder = true
            button.configure(
                title: FoveaL10n.tr("settings.shortcuts.record", default: "录制"),
                symbolName: nil,
                active: false,
                accent: .controlAccentColor
            )
        }
    }

    private func refreshInputHotkeysUI() {
        let bindings = settings.inputHotkeyBindings()
        for action in InputHotkeyAction.allCases {
            let hasBinding = (bindings[action] != nil)
            hotkeyClearButtons[action]?.isEnabled = hasBinding
            hotkeyClearButtons[action]?.isHidden = !hasBinding
            guard let button = hotkeyRecorderButtons[action] else { continue }
            configureRecorderButton(
                button,
                isRecording: recordingHotkeySlot == .input(action),
                binding: bindings[action]
            )
        }

        guard let popUp = hotkeyTargetPopUp else { return }
        var options: [InputHotkeyTarget] = [.cursor, .allExternal]
        var titles: [String] = [
            FoveaL10n.tr("settings.shortcuts.target_cursor_external", default: "光标所在外接屏"),
            FoveaL10n.tr("settings.shortcuts.target_all_external", default: "全部外接显示器")
        ]
        let externals = actions.currentDisplays().filter { !$0.isBuiltin && !$0.isVirtual }
        for ext in externals {
            options.append(.display(uuid: ext.displayUUID))
            let suffix = ext.spatialTag.map { " (\($0))" } ?? ""
            titles.append("\(ext.name)\(suffix)")
        }
        let currentTarget = settings.inputHotkeyTarget
        if case .display(let savedUUID) = currentTarget,
           !options.contains(.display(uuid: savedUUID)) {
            options.append(.display(uuid: savedUUID))
            titles.append(FoveaL10n.tr("settings.shortcuts.target_disconnected", default: "指定显示器 (未连接)"))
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
        let uuid = display.displayUUID
        let customPorts = settings.customInputPorts(for: uuid)
        let customByCode = Dictionary(customPorts.map { ($0.code, $0) }, uniquingKeysWith: { _, latest in latest })
        let hiddenCodes = settings.hiddenInputSourceCodes(for: uuid)
        let baseCodes = settings.cachedInputSources(for: uuid) ?? DDCVendorPreset.presetCodes(for: display.vendorID)
        var allCodes: [UInt16] = []
        for code in baseCodes where !allCodes.contains(code) { allCodes.append(code) }
        for port in customPorts where !allCodes.contains(port.code) { allCodes.append(port.code) }

        let addBtn = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.displays.inputs_add", default: "添加端口"),
            symbolName: "plus",
            height: FoveaGestalt.inlineControlHeight,
            style: .inline
        )
        addBtn.onClick = { [weak self] in
            self?.promptAddCustomInputPort(for: display)
        }

        let resetBtn = FoveaActionPillButton(
            title: FoveaL10n.tr("settings.displays.inputs_reset", default: "重置默认"),
            symbolName: nil,
            height: FoveaGestalt.inlineControlHeight,
            style: .inline
        )
        resetBtn.isHidden = customPorts.isEmpty && hiddenCodes.isEmpty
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
        inputPortsResetButton = resetBtn

        let headerActions = NSStackView(views: [resetBtn, addBtn])
        headerActions.orientation = .horizontal
        headerActions.alignment = .centerY
        headerActions.spacing = FoveaSpace.x1
        headerActions.detachesHiddenViews = true

        var rows: [[NSView]] = []
        for code in allCodes {
            let isCustom = customByCode[code] != nil
            let isHidden = hiddenCodes.contains(code) && !isCustom
            let labelText = customByCode[code]?.label ?? DDCVendorPreset.defaultLabel(for: code, vendorID: display.vendorID)
            let codeText = String(format: "0x%02X", code)

            let nameField = NSTextField(labelWithString: labelText)
            nameField.font = FoveaTypography.settingTitle
            nameField.textColor = isHidden ? .tertiaryLabelColor : .labelColor
            nameField.lineBreakMode = .byTruncatingTail
            nameField.maximumNumberOfLines = 1
            inputPortNameLabels[code] = nameField

            let codeField = NSTextField(labelWithString: codeText)
            codeField.font = FoveaTypography.monoMeta
            codeField.textColor = .tertiaryLabelColor
            codeField.alphaValue = 0.65
            codeField.alignment = .right
            codeField.setContentHuggingPriority(.required, for: .horizontal)
            codeField.setContentCompressionResistancePriority(.required, for: .horizontal)

            var leadingViews: [NSView] = [nameField]
            if isCustom {
                let customLabel = NSTextField(labelWithString: FoveaL10n.tr("settings.displays.custom_tag", default: "自定义"))
                customLabel.font = FoveaTypography.microCaption
                customLabel.textColor = .secondaryLabelColor
                customLabel.setContentHuggingPriority(.required, for: .horizontal)
                leadingViews.append(customLabel)
            }

            let leadingGroup = NSStackView(views: leadingViews)
            leadingGroup.orientation = .horizontal
            leadingGroup.alignment = .centerY
            leadingGroup.spacing = FoveaSpace.x2
            leadingGroup.translatesAutoresizingMaskIntoConstraints = false

            let actionControl: NSView
            if isCustom {
                let deleteBtn = FoveaIconButton(
                    symbolName: "trash",
                    accessibilityLabel: FoveaL10n.trFormat("settings.displays.inputs_delete_a11y", default: "删除端口 %@", labelText),
                    tooltip: FoveaL10n.tr("settings.displays.inputs_delete", default: "删除端口"),
                    pointSize: 11,
                    weight: .medium,
                    dimension: FoveaGestalt.inlineControlHeight
                )
                deleteBtn.onClick = { [weak self] in
                    guard let self else { return }
                    self.isUpdatingDisplayAdvancedSetting = true
                    var nextCustom = self.settings.customInputPorts(for: uuid)
                    nextCustom.removeAll { $0.code == code }
                    self.settings.setCustomInputPorts(nextCustom, for: uuid)
                    if let live = self.actions.currentDisplays().first(where: { $0.displayUUID == uuid }) {
                        self.actions.onCustomInputPortsChanged(live)
                    }
                    self.isUpdatingDisplayAdvancedSetting = false
                    self.rebuildDisplaysSelectionUI(preserveScrollPosition: true)
                }
                actionControl = deleteBtn
            } else {
                let toggle = NSSwitch()
                toggle.controlSize = .small
                toggle.state = isHidden ? .off : .on
                toggle.tag = Int(code)
                toggle.target = self
                toggle.action = #selector(handleInputPortSwitchToggled(_:))
                toggle.setAccessibilityLabel(labelText)
                actionControl = toggle
            }
            actionControl.translatesAutoresizingMaskIntoConstraints = false

            let actionSlot = NSView()
            actionSlot.translatesAutoresizingMaskIntoConstraints = false
            actionSlot.addSubview(actionControl)
            NSLayoutConstraint.activate([
                actionSlot.widthAnchor.constraint(equalToConstant: 32),
                actionSlot.heightAnchor.constraint(greaterThanOrEqualTo: actionControl.heightAnchor),
                actionControl.trailingAnchor.constraint(equalTo: actionSlot.trailingAnchor),
                actionControl.centerYAnchor.constraint(equalTo: actionSlot.centerYAnchor)
            ])

            let trailingGroup = NSStackView(views: [codeField, actionSlot])
            trailingGroup.orientation = .horizontal
            trailingGroup.alignment = .centerY
            trailingGroup.spacing = FoveaSpace.x3
            trailingGroup.translatesAutoresizingMaskIntoConstraints = false
            trailingGroup.setContentHuggingPriority(.required, for: .horizontal)
            trailingGroup.setContentCompressionResistancePriority(.required, for: .horizontal)

            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(leadingGroup)
            row.addSubview(trailingGroup)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(greaterThanOrEqualToConstant: FoveaGestalt.inlineControlHeight),
                leadingGroup.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                leadingGroup.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                leadingGroup.trailingAnchor.constraint(lessThanOrEqualTo: trailingGroup.leadingAnchor, constant: -FoveaSpace.x2),
                trailingGroup.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                trailingGroup.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                trailingGroup.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
                trailingGroup.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor)
            ])
            rows.append([row])
        }

        let footnote = NSTextField(wrappingLabelWithString: FoveaL10n.tr(
            "settings.displays.inputs_subtitle",
            default: "开关可见端口，或添加自定义端口码"
        ))
        footnote.font = FoveaTypography.caption
        footnote.textColor = FoveaColor.subtleSubtitle
        footnote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        return makeSettingsSectionCard(
            title: FoveaL10n.tr("settings.displays.inputs_title", default: "信号源端口"),
            trailingView: headerActions,
            rows: rows,
            footerView: footnote,
            compactRows: true
        )
    }

    @objc private func handleInputPortSwitchToggled(_ sender: NSSwitch) {
        guard let uuid = selectedDisplayUUID else { return }
        let code = UInt16(sender.tag)
        let shouldShow = (sender.state == .on)

        isUpdatingDisplayAdvancedSetting = true
        var nextHidden = settings.hiddenInputSourceCodes(for: uuid)
        if shouldShow {
            nextHidden.remove(code)
        } else {
            nextHidden.insert(code)
        }
        settings.setHiddenInputSourceCodes(nextHidden, for: uuid)
        if let live = actions.currentDisplays().first(where: { $0.displayUUID == uuid }) {
            actions.onCustomInputPortsChanged(live)
        }
        isUpdatingDisplayAdvancedSetting = false

        inputPortNameLabels[code]?.textColor = shouldShow ? .labelColor : .tertiaryLabelColor
        let hasCustom = !settings.customInputPorts(for: uuid).isEmpty
        inputPortsResetButton?.isHidden = !hasCustom && nextHidden.isEmpty
    }

    private func promptAddCustomInputPort(for display: DisplayInfo) {
        let alert = NSAlert()
        alert.messageText = FoveaL10n.tr("settings.displays.inputs_alert_title", default: "自定义信号源端口")
        alert.informativeText = FoveaL10n.tr("settings.displays.inputs_alert_body", default: "输入端口名称与 VCP 0x60 端口码（十六进制或十进制）")
        alert.alertStyle = .informational
        alert.addButton(withTitle: FoveaL10n.tr("common.save", default: "保存"))
        alert.addButton(withTitle: FoveaL10n.tr("common.cancel", default: "取消"))

        let nameField = NSTextField(string: "")
        nameField.placeholderString = FoveaL10n.tr("settings.displays.inputs_name_placeholder", default: "名称 (如 USB-C)")
        nameField.frame = NSRect(x: 0, y: 32, width: 220, height: 24)

        let codeField = NSTextField(string: "")
        codeField.placeholderString = FoveaL10n.tr("settings.displays.inputs_code_placeholder", default: "端口码 (如 0x19 / 27)")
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
        setUpdateStatus(FoveaL10n.tr("settings.update.checking", default: "正在检查更新"), busy: true)

        updateCheckTask = Task { @MainActor [weak self] in
            let result = await UpdateChecker.checkForUpdates()
            guard let self, !Task.isCancelled else {
                self?.updateInProgress = false
                self?.checkUpdateButton?.isBusy = false
                return
            }

            switch result {
            case .success(.upToDate(let current)):
                self.setUpdateStatus(FoveaL10n.trFormat("settings.update.up_to_date", default: "已是最新版本 v%@", current), busy: false)
                FoveaFileLogger.shared.info("Update check: up to date (v\(current))", category: .updater)

            case .success(.available(let version, let downloadURL, let checksumURL, let assetName, let releasePageURL)):
                self.setUpdateStatus(FoveaL10n.trFormat("settings.update.available", default: "发现新版本 v%@", version), busy: false)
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
        alert.messageText = FoveaL10n.trFormat("settings.update.alert_title", default: "发现 Fovea v%@", version)
        if canAutoInstall {
            alert.informativeText = FoveaL10n.tr("settings.update.alert_auto_body", default: "下载并校验后将自动安装并重启。")
            alert.addButton(withTitle: FoveaL10n.tr("settings.update.install", default: "下载并安装"))
            alert.addButton(withTitle: FoveaL10n.tr("settings.update.open_page", default: "打开下载页"))
            alert.addButton(withTitle: FoveaL10n.tr("settings.update.later", default: "稍后"))
        } else {
            if case .ineligible(let reason) = eligibility {
                alert.informativeText = FoveaL10n.trFormat("settings.update.alert_manual_reason", default: "%@。是否前往下载页手动安装？", reason)
            } else {
                alert.informativeText = FoveaL10n.tr("settings.update.alert_manual_body", default: "此版本需通过浏览器下载安装。")
            }
            alert.addButton(withTitle: FoveaL10n.tr("settings.update.open_page", default: "打开下载页"))
            alert.addButton(withTitle: FoveaL10n.tr("settings.update.later", default: "稍后"))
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
        setUpdateStatus(FoveaL10n.trFormat("settings.update.downloading", default: "正在下载 v%@ (%d%%)", version, 0), busy: true)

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
                            self.setUpdateStatus(FoveaL10n.trFormat("settings.update.downloading", default: "正在下载 v%@ (%d%%)", version, pct), busy: true)
                        }
                    },
                    onPhaseVerify: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.updateDownloader === downloader else { return }
                            self.setUpdateStatus(FoveaL10n.tr("settings.update.verifying", default: "正在校验安装包"), busy: true)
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
                    confirm.messageText = FoveaL10n.tr("settings.update.signature_warning_title", default: "签名变更提示")
                    confirm.informativeText = reason
                    confirm.addButton(withTitle: FoveaL10n.tr("settings.update.continue_install", default: "继续安装并重启"))
                    confirm.addButton(withTitle: FoveaL10n.tr("common.cancel", default: "取消"))
                    guard confirm.runModal() == .alertFirstButtonReturn else {
                        try? FileManager.default.removeItem(at: prepared.workDirURL)
                        self.setUpdateStatus(FoveaL10n.tr("settings.update.cancelled", default: "已取消更新"), busy: false)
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
        panel.title = FoveaL10n.tr("settings.displays.export_log_title", default: "导出诊断日志")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "fovea-diagnostics-\(formatter.string(from: Date())).log"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let destURL = panel.url else { return }
        let reportHeader = actions.buildDiagnosticsReport() + "\n\n--- Rolling Log ---\n"
        do {
            try FoveaFileLogger.shared.exportCombinedLog(header: reportHeader, to: destURL)
            NSWorkspace.shared.activateFileViewerSelecting([destURL])
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = FoveaL10n.tr("settings.displays.export_log_failed", default: "导出日志失败")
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
        copyDiagnosticsButton?.title = FoveaL10n.tr("common.copied", default: "已复制")
        let resetWork = DispatchWorkItem { [weak self] in
            self?.copyDiagnosticsButton?.title = FoveaL10n.tr("settings.displays.copy_diag", default: "复制诊断")
        }
        copyResetWorkItem = resetWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: resetWork)
    }
}
