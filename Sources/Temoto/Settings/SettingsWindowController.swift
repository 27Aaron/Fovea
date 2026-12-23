import AppKit
import TemotoCore

enum DisplayAdvancedSettingChange {
    case forceVolume(Bool)
    case disableVolume(Bool)
    case disableDDC(Bool)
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
    var onDisplayAdvancedSettingChanged: (DisplayInfo, DisplayAdvancedSettingChange) -> Void
    var buildDiagnosticsReport: () -> String
}

@MainActor
final class SettingsWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    enum Tab: String, CaseIterable {
        case general = "temoto.settings.general"
        case shortcuts = "temoto.settings.shortcuts"
        case displays = "temoto.settings.displays"

        var title: String {
            switch self {
            case .general: return "常规"
            case .shortcuts: return "快捷键"
            case .displays: return "显示器高级"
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

    static let windowWidth: CGFloat = 540
    private static let buttonHeight: CGFloat = 30
    private static let displaysFooterHeight: CGFloat = 56
    private static let maxDisplaysTabHeight: CGFloat = 540
    private static let minDisplaysTabHeight: CGFloat = 340

    private let settings: AppSettings
    private let actions: SettingsActions
    private var activeTab: Tab = .general
    nonisolated(unsafe) private var accessibilityPollTimer: Timer?
    private var copyResetWorkItem: DispatchWorkItem?
    private var displaysObserverToken: NSObjectProtocol?
    private var settingsObserverToken: NSObjectProtocol?
    private var displaysScrollObservers: [NSObjectProtocol] = []

    private let contentContainer = NSView()
    private var currentTabRootView: NSView?

    private var generalCardRef: NSView?
    private var generalFooterRef: NSView?
    private var launchAtLoginSwitch: NSSwitch?
    private var launchStatusLabel: NSTextField?
    private var showOSDSwitch: NSSwitch?
    private var subZeroDimmingSwitch: NSSwitch?

    private var shortcutsKeysCardRef: NSView?
    private var shortcutsAxCardRef: NSView?
    private var brightnessKeySwitch: NSSwitch?
    private var volumeKeySwitch: NSSwitch?
    private var axIconTile: TemotoIconTileView?
    private var axStatusBadge: TemotoBadgeView?
    private var axStatusSubtitleLabel: NSTextField?

    private var displaysScrollView: TemotoOverlayScrollView?
    private var displaysDocumentView: FlippedStackContainerView?
    private var displaysListStack: NSStackView?
    private var displaysBottomFadeView: TemotoBottomOverflowFadeView?
    private var copyDiagnosticsButton: TemotoActionPillButton?
    private var highlightedDisplayUUID: String?

    init(settings: AppSettings? = nil, actions: SettingsActions) {
        self.settings = settings ?? .shared
        self.actions = actions

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: 280),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Temoto 偏好设置"
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self

        let toolbar = NSToolbar(identifier: "TemotoSettingsToolbar")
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
    }

    func tearDown() {
        stopAccessibilityPolling()
        copyResetWorkItem?.cancel()
        copyResetWorkItem = nil
        cleanupDisplaysScrollObservers()
        if let token = displaysObserverToken {
            NotificationCenter.default.removeObserver(token)
            displaysObserverToken = nil
        }
        if let token = settingsObserverToken {
            NotificationCenter.default.removeObserver(token)
            settingsObserverToken = nil
        }
        window?.close()
    }

    func show(tab: Tab = .general, focusDisplayUUID: String? = nil) {
        highlightedDisplayUUID = focusDisplayUUID
        let wasVisible = (window?.isVisible == true)
        selectTab(tab, animated: wasVisible)
        window?.toolbar?.selectedItemIdentifier = tab.toolbarIdentifier
        if !wasVisible {
            window?.center()
        }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        refreshDynamicStates()
        startAccessibilityPollingIfNeeded()
    }

    func selectTab(_ tab: Tab, animated: Bool = true) {
        activeTab = tab
        copyResetWorkItem?.cancel()
        copyResetWorkItem = nil
        cleanupDisplaysScrollObservers()
        clearTabReferences()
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

        currentTabRootView = tabView
        tabView.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(tabView)
        NSLayoutConstraint.activate([
            tabView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            tabView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            tabView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            tabView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
        ])

        window?.title = "Temoto · \(tab.title)"
        refreshDynamicStates()
        let desiredHeight = preferredContentHeight(for: tab)
        resizeWindow(toContentSize: NSSize(width: Self.windowWidth, height: desiredHeight), animated: animated)
        updateDisplaysOverflowFade()
        startAccessibilityPollingIfNeeded()
    }

    func preferredContentHeight(for tab: Tab? = nil) -> CGFloat {
        let targetTab = tab ?? activeTab
        contentContainer.layoutSubtreeIfNeeded()
        let pad = TemotoGestalt.windowPadding

        switch targetTab {
        case .general:
            let cardH = ceil(generalCardRef?.fittingSize.height ?? 210)
            let footerH = ceil(generalFooterRef?.fittingSize.height ?? 16)
            return pad + cardH + TemotoSpace.x4 + footerH + TemotoSpace.x4

        case .shortcuts:
            let keysH = ceil(shortcutsKeysCardRef?.fittingSize.height ?? 140)
            let axH = ceil(shortcutsAxCardRef?.fittingSize.height ?? 140)
            return pad + keysH + TemotoGestalt.sectionGap + axH + pad

        case .displays:
            let listH = ceil(displaysListStack?.fittingSize.height ?? 240)
            let natural = listH + TemotoSpace.x4 * 2 + Self.displaysFooterHeight + 1
            let screenHeight = (window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
            let maxAllowed = min(Self.maxDisplaysTabHeight, max(Self.minDisplaysTabHeight, screenHeight - 140))
            return min(maxAllowed, max(Self.minDisplaysTabHeight, natural))
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshDynamicStates()
        startAccessibilityPollingIfNeeded()
    }

    func windowWillClose(_ notification: Notification) {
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
        currentTabRootView = nil
        generalCardRef = nil
        generalFooterRef = nil
        launchAtLoginSwitch = nil
        launchStatusLabel = nil
        showOSDSwitch = nil
        subZeroDimmingSwitch = nil
        shortcutsKeysCardRef = nil
        shortcutsAxCardRef = nil
        brightnessKeySwitch = nil
        volumeKeySwitch = nil
        axIconTile = nil
        axStatusBadge = nil
        axStatusSubtitleLabel = nil
        displaysScrollView = nil
        displaysDocumentView = nil
        displaysListStack = nil
        displaysBottomFadeView = nil
        copyDiagnosticsButton = nil
    }

    private func cleanupDisplaysScrollObservers() {
        for token in displaysScrollObservers {
            NotificationCenter.default.removeObserver(token)
        }
        displaysScrollObservers.removeAll()
    }

    private func resizeWindow(toContentSize size: NSSize, animated: Bool) {
        guard let window else { return }
        let currentFrame = window.frame
        let newRect = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        let topY = currentFrame.maxY
        let visibleMinY = (window.screen ?? NSScreen.main)?.visibleFrame.minY ?? 40
        let originY = max(visibleMinY + TemotoSpace.x4, round(topY - newRect.height))
        let updatedFrame = NSRect(
            x: currentFrame.origin.x,
            y: originY,
            width: newRect.width,
            height: newRect.height
        )
        guard abs(updatedFrame.height - currentFrame.height) > 0.5
            || abs(updatedFrame.width - currentFrame.width) > 0.5
            || abs(updatedFrame.origin.y - currentFrame.origin.y) > 0.5 else {
            return
        }
        window.setFrame(updatedFrame, display: true, animate: animated && window.isVisible)
    }

    private func buildGeneralTabView() -> NSView {
        let root = NSView()

        let card = TemotoCardContainerView()
        card.translatesAutoresizingMaskIntoConstraints = false
        generalCardRef = card

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = TemotoGestalt.groupGap
        stack.translatesAutoresizingMaskIntoConstraints = false

        let (launchRow, launchSwitch) = makeSettingRow(
            iconName: "power",
            iconTint: .systemBlue,
            title: "登录 macOS 时自动启动 Temoto",
            subtitle: "使用系统登录项后台运行，随时响应菜单栏与快捷键控制",
            isOn: actions.isLaunchAtLoginEnabled(),
            action: #selector(handleLaunchAtLoginToggled(_:))
        )
        launchAtLoginSwitch = launchSwitch

        let launchHint = NSTextField(wrappingLabelWithString: "")
        launchHint.font = TemotoTypography.caption
        launchHint.textColor = .systemOrange
        launchHint.isHidden = true
        launchStatusLabel = launchHint

        let (osdRow, osdSwitch) = makeSettingRow(
            iconName: "rectangle.bottomthird.inset.filled",
            iconTint: .systemIndigo,
            title: "显示屏幕 OSD 提示条",
            subtitle: "使用快捷键调节亮度、静音或音量时在目标显示器底部浮层提示",
            isOn: settings.showOSD,
            action: #selector(handleShowOSDToggled(_:))
        )
        showOSDSwitch = osdSwitch

        let (subZeroRow, subZeroSwitch) = makeSettingRow(
            iconName: "moon.stars.fill",
            iconTint: .systemPurple,
            title: "允许低于 0% 夜间软件调光",
            subtitle: "硬件亮度降至 0% 后继续平滑叠加伽马调光，适合暗光环境使用",
            isOn: settings.allowSubZeroDimming,
            action: #selector(handleSubZeroDimmingToggled(_:))
        )
        subZeroDimmingSwitch = subZeroSwitch

        stack.addArrangedSubview(launchRow)
        stack.addArrangedSubview(launchHint)
        stack.addArrangedSubview(TemotoSeparatorView(thickness: 0.5, alpha: 0.08))
        stack.addArrangedSubview(osdRow)
        stack.addArrangedSubview(TemotoSeparatorView(thickness: 0.5, alpha: 0.08))
        stack.addArrangedSubview(subZeroRow)

        for arranged in stack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        card.addSubview(stack)
        root.addSubview(card)

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let footer = NSTextField(labelWithString: "Temoto v\(version) · Pure Swift & AppKit · GPLv3")
        footer.font = TemotoTypography.caption
        footer.textColor = TemotoColor.subtleSubtitle
        footer.translatesAutoresizingMaskIntoConstraints = false
        generalFooterRef = footer
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: TemotoGestalt.windowPadding),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -TemotoGestalt.windowPadding),
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: TemotoGestalt.windowPadding),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TemotoSpace.x4),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TemotoSpace.x4),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TemotoSpace.x4),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TemotoSpace.x4),

            footer.topAnchor.constraint(equalTo: card.bottomAnchor, constant: TemotoSpace.x4),
            footer.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            footer.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -TemotoSpace.x4)
        ])

        return root
    }

    private func buildShortcutsTabView() -> NSView {
        let root = NSView()

        let keysCard = TemotoCardContainerView()
        keysCard.translatesAutoresizingMaskIntoConstraints = false
        shortcutsKeysCardRef = keysCard

        let keysStack = NSStackView()
        keysStack.orientation = .vertical
        keysStack.alignment = .leading
        keysStack.spacing = TemotoGestalt.groupGap
        keysStack.translatesAutoresizingMaskIntoConstraints = false

        let (brightRow, brightSwitch) = makeSettingRow(
            iconName: "sun.max.fill",
            iconTint: .systemOrange,
            title: "接管亮度按键（F1 / F2）",
            subtitle: "根据鼠标光标所在屏幕自动调节对应内置或外接显示器亮度",
            isOn: settings.interceptBrightnessKeys,
            action: #selector(handleInterceptBrightnessToggled(_:))
        )
        brightnessKeySwitch = brightSwitch

        let (volRow, volSwitch) = makeSettingRow(
            iconName: "speaker.wave.2.fill",
            iconTint: .systemTeal,
            title: "接管音量按键（F10 / F11 / F12）",
            subtitle: "当系统默认输出为支持 DDC 的外接显示器时直接调节显示器硬件音量与静音",
            isOn: settings.interceptVolumeKeys,
            action: #selector(handleInterceptVolumeToggled(_:))
        )
        volumeKeySwitch = volSwitch

        keysStack.addArrangedSubview(brightRow)
        keysStack.addArrangedSubview(TemotoSeparatorView(thickness: 0.5, alpha: 0.08))
        keysStack.addArrangedSubview(volRow)
        for arranged in keysStack.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: keysStack.widthAnchor).isActive = true
        }

        keysCard.addSubview(keysStack)
        root.addSubview(keysCard)

        let axCard = TemotoCardContainerView()
        axCard.translatesAutoresizingMaskIntoConstraints = false
        shortcutsAxCardRef = axCard

        let iconTile = TemotoIconTileView(symbolName: "hand.raised.fill", tint: .systemOrange)
        axIconTile = iconTile

        let statusTitle = NSTextField(labelWithString: "辅助功能权限")
        statusTitle.font = TemotoTypography.cardTitle
        statusTitle.textColor = .labelColor

        let statusBadge = TemotoBadgeView(text: "未授权", style: .orange)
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

            statusTitle.leadingAnchor.constraint(equalTo: iconTile.trailingAnchor, constant: TemotoSpace.x3),
            statusTitle.centerYAnchor.constraint(equalTo: iconTile.centerYAnchor),
            statusTitle.trailingAnchor.constraint(lessThanOrEqualTo: statusBadge.leadingAnchor, constant: -TemotoGestalt.siblingGap),

            statusBadge.trailingAnchor.constraint(equalTo: statusHeader.trailingAnchor),
            statusBadge.centerYAnchor.constraint(equalTo: iconTile.centerYAnchor)
        ])

        let statusSub = NSTextField(wrappingLabelWithString: "")
        statusSub.font = TemotoTypography.caption
        statusSub.textColor = TemotoColor.subtleSubtitle
        statusSub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        axStatusSubtitleLabel = statusSub

        let openSettingsBtn = TemotoActionPillButton(
            title: "打开系统设置",
            symbolName: "gearshape",
            height: Self.buttonHeight
        )
        openSettingsBtn.configure(
            title: "打开系统设置",
            symbolName: "gearshape",
            active: true,
            accent: .controlAccentColor
        )
        openSettingsBtn.onClick = { [weak self] in
            self?.handleOpenAccessibilitySettings()
        }

        let requestBtn = TemotoActionPillButton(
            title: "请求授权",
            symbolName: "lock.open",
            height: Self.buttonHeight
        )
        requestBtn.onClick = { [weak self] in
            self?.handleRequestAccessibility()
        }

        let btnRow = NSStackView(views: [openSettingsBtn, requestBtn])
        btnRow.orientation = .horizontal
        btnRow.alignment = .centerY
        btnRow.spacing = TemotoGestalt.siblingGap

        let axStack = NSStackView(views: [statusHeader, statusSub, btnRow])
        axStack.orientation = .vertical
        axStack.alignment = .leading
        axStack.spacing = TemotoGestalt.groupGap
        axStack.translatesAutoresizingMaskIntoConstraints = false

        statusHeader.widthAnchor.constraint(equalTo: axStack.widthAnchor).isActive = true
        statusSub.widthAnchor.constraint(equalTo: axStack.widthAnchor).isActive = true

        axCard.addSubview(axStack)
        root.addSubview(axCard)

        NSLayoutConstraint.activate([
            keysCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: TemotoGestalt.windowPadding),
            keysCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -TemotoGestalt.windowPadding),
            keysCard.topAnchor.constraint(equalTo: root.topAnchor, constant: TemotoGestalt.windowPadding),

            keysStack.leadingAnchor.constraint(equalTo: keysCard.leadingAnchor, constant: TemotoSpace.x4),
            keysStack.trailingAnchor.constraint(equalTo: keysCard.trailingAnchor, constant: -TemotoSpace.x4),
            keysStack.topAnchor.constraint(equalTo: keysCard.topAnchor, constant: TemotoSpace.x4),
            keysStack.bottomAnchor.constraint(equalTo: keysCard.bottomAnchor, constant: -TemotoSpace.x4),

            axCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: TemotoGestalt.windowPadding),
            axCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -TemotoGestalt.windowPadding),
            axCard.topAnchor.constraint(equalTo: keysCard.bottomAnchor, constant: TemotoGestalt.sectionGap),
            axCard.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -TemotoGestalt.windowPadding),

            axStack.leadingAnchor.constraint(equalTo: axCard.leadingAnchor, constant: TemotoSpace.x4),
            axStack.trailingAnchor.constraint(equalTo: axCard.trailingAnchor, constant: -TemotoSpace.x4),
            axStack.topAnchor.constraint(equalTo: axCard.topAnchor, constant: TemotoSpace.x4),
            axStack.bottomAnchor.constraint(equalTo: axCard.bottomAnchor, constant: -TemotoSpace.x4)
        ])

        return root
    }

    private func buildDisplaysTabView() -> NSView {
        let root = NSView()

        let scroll = TemotoOverlayScrollView()
        let clip = FlippedClipView()
        clip.drawsBackground = false
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        scroll.contentView = clip
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.scrollerInsets = NSEdgeInsets(top: TemotoSpace.x1, left: 0, bottom: TemotoSpace.x1, right: 2)
        scroll.onDidTile = { [weak self] in
            self?.updateDisplaysOverflowFade()
        }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        displaysScrollView = scroll

        let doc = FlippedStackContainerView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.postsFrameChangedNotifications = true
        displaysDocumentView = doc

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = TemotoGestalt.cardGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        displaysListStack = stack

        doc.addSubview(stack)
        scroll.documentView = doc
        root.addSubview(scroll)

        let bottomFade = TemotoBottomOverflowFadeView(hairlineInset: TemotoGestalt.windowPadding)
        bottomFade.translatesAutoresizingMaskIntoConstraints = false
        bottomFade.isHidden = true
        displaysBottomFadeView = bottomFade
        root.addSubview(bottomFade)

        let bottomDivider = TemotoSeparatorView(thickness: 0.5, alpha: 0.08)
        root.addSubview(bottomDivider)

        let copyButton = TemotoActionPillButton(
            title: "复制诊断信息",
            symbolName: "doc.on.doc",
            height: Self.buttonHeight
        )
        copyButton.onClick = { [weak self] in
            self?.handleCopyDiagnostics()
        }
        copyDiagnosticsButton = copyButton

        let tip = NSTextField(labelWithString: "包含显示器型号、DDC 状态、分辨率与权限信息，不含个人隐私")
        tip.font = TemotoTypography.caption
        tip.textColor = TemotoColor.subtleSubtitle
        tip.lineBreakMode = .byTruncatingTail
        tip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tip.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(copyButton)
        root.addSubview(tip)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor),

            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.widthAnchor),

            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: TemotoGestalt.windowPadding),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -TemotoGestalt.windowPadding),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: TemotoSpace.x4),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -TemotoSpace.x4),

            bottomFade.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomFade.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomFade.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor),
            bottomFade.heightAnchor.constraint(equalToConstant: TemotoSpace.x4),

            bottomDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.displaysFooterHeight),

            copyButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -TemotoGestalt.windowPadding),
            copyButton.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -(Self.displaysFooterHeight / 2)),

            tip.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: TemotoGestalt.windowPadding),
            tip.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -TemotoSpace.x3),
            tip.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor)
        ])

        let boundsToken = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clip,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDisplaysOverflowFade()
            }
        }
        let clipFrameToken = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: clip,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDisplaysOverflowFade()
            }
        }
        let docFrameToken = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: doc,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDisplaysOverflowFade()
            }
        }
        displaysScrollObservers = [boundsToken, clipFrameToken, docFrameToken]

        rebuildDisplaysAdvancedList()
        return root
    }

    private func updateDisplaysOverflowFade() {
        guard let scroll = displaysScrollView,
              let doc = displaysDocumentView,
              let fade = displaysBottomFadeView else {
            return
        }
        let visibleHeight = scroll.contentView.bounds.height
        guard visibleHeight > 0 else {
            fade.isHidden = true
            return
        }
        let visibleBottom = scroll.contentView.bounds.origin.y + visibleHeight
        let hasOverflowBelow = (doc.bounds.height - visibleBottom) > 6
        fade.isHidden = !hasOverflowBelow
    }

    private func rebuildDisplaysAdvancedList() {
        guard let stack = displaysListStack else { return }
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let displays = actions.currentDisplays().filter { !$0.isVirtual }
        if displays.isEmpty {
            let empty = NSTextField(labelWithString: "未检测到连接的显示器。")
            empty.font = TemotoTypography.settingTitle
            empty.textColor = .secondaryLabelColor
            stack.addArrangedSubview(empty)
            updateDisplaysOverflowFade()
            return
        }

        for display in displays {
            let card = buildDisplayAdvancedCard(for: display)
            stack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        updateDisplaysOverflowFade()
    }

    private func buildDisplayAdvancedCard(for display: DisplayInfo) -> NSView {
        let card = TemotoCardContainerView()
        card.isHighlightedBorder = (display.displayUUID == highlightedDisplayUUID)
        card.translatesAutoresizingMaskIntoConstraints = false

        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = TemotoGestalt.groupGap
        inner.translatesAutoresizingMaskIntoConstraints = false

        let isDDCReady = !display.isBuiltin && display.ddcSupported && !display.ddcDisabledByUser
        let iconTile = TemotoIconTileView(
            symbolName: display.isBuiltin ? "laptopcomputer" : "display",
            tint: display.isBuiltin ? .systemBlue : (isDDCReady ? .systemGreen : .systemGray)
        )

        let titleLabel = NSTextField(labelWithString: display.name)
        titleLabel.font = TemotoTypography.cardTitle
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let metaText = String(
            format: "%d×%d · Vendor 0x%04X · Product 0x%04X",
            display.nativeWidth,
            display.nativeHeight,
            display.vendorID,
            display.productID
        )
        let metaLabel = NSTextField(labelWithString: metaText)
        metaLabel.font = TemotoTypography.cardSubtitle
        metaLabel.textColor = TemotoColor.subtleSubtitle
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.maximumNumberOfLines = 1
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleCol = NSStackView(views: [titleLabel, metaLabel])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = TemotoGestalt.atomicGap
        titleCol.translatesAutoresizingMaskIntoConstraints = false

        let badgeText: String
        let badgeStyle: TemotoBadgeView.Style
        if display.isBuiltin {
            badgeText = "内置原生"
            badgeStyle = .neutral
        } else if isDDCReady {
            badgeText = "DDC 就绪"
            badgeStyle = .green
        } else {
            badgeText = "软件调光"
            badgeStyle = .neutral
        }
        let kindBadge = TemotoBadgeView(text: badgeText, style: badgeStyle)

        let headRow = NSView()
        headRow.translatesAutoresizingMaskIntoConstraints = false
        headRow.addSubview(iconTile)
        headRow.addSubview(titleCol)
        headRow.addSubview(kindBadge)

        NSLayoutConstraint.activate([
            iconTile.leadingAnchor.constraint(equalTo: headRow.leadingAnchor),
            iconTile.centerYAnchor.constraint(equalTo: headRow.centerYAnchor),

            titleCol.leadingAnchor.constraint(equalTo: iconTile.trailingAnchor, constant: TemotoSpace.x3),
            titleCol.trailingAnchor.constraint(lessThanOrEqualTo: kindBadge.leadingAnchor, constant: -TemotoSpace.x3),
            titleCol.topAnchor.constraint(equalTo: headRow.topAnchor),
            titleCol.bottomAnchor.constraint(equalTo: headRow.bottomAnchor),

            kindBadge.trailingAnchor.constraint(equalTo: headRow.trailingAnchor),
            kindBadge.centerYAnchor.constraint(equalTo: headRow.centerYAnchor)
        ])

        inner.addArrangedSubview(headRow)

        if display.isBuiltin {
            inner.addArrangedSubview(TemotoSeparatorView(thickness: 0.5, alpha: 0.08))
            let note = NSTextField(wrappingLabelWithString: "内置显示器由 macOS 原生管理亮度与音频，无需 DDC 高级覆盖。")
            note.font = TemotoTypography.caption
            note.textColor = TemotoColor.subtleSubtitle
            inner.addArrangedSubview(note)
        } else {
            inner.addArrangedSubview(TemotoSeparatorView(thickness: 0.5, alpha: 0.08))

            let forceVolRow = makeDisplayToggleRow(
                title: "强制启用 DDC 音量（只写模式）",
                subtitle: "当显示器未响应 VCP 0x62 探测但实际支持硬件音量时开启",
                isOn: settings.isVolumeForced(for: display.displayUUID),
                display: display,
                kind: .forceVolume
            )

            let disableVolRow = makeDisplayToggleRow(
                title: "禁用 DDC 音量控制",
                subtitle: "在控制面板中隐藏此显示器的音量条，并跳过音量键接管",
                isOn: settings.isVolumeDisabled(for: display.displayUUID),
                display: display,
                kind: .disableVolume
            )

            let disableDDCRow = makeDisplayToggleRow(
                title: "禁用硬件 DDC（强制软件调光）",
                subtitle: "若显示器 DDC/CI 固件不稳定或闪烁，可回退至纯伽马调光",
                isOn: settings.isDDCDisabled(for: display.displayUUID),
                display: display,
                kind: .disableDDC
            )

            inner.addArrangedSubview(forceVolRow)
            inner.addArrangedSubview(TemotoSeparatorView(thickness: 0.5, alpha: 0.08))
            inner.addArrangedSubview(disableVolRow)
            inner.addArrangedSubview(TemotoSeparatorView(thickness: 0.5, alpha: 0.08))
            inner.addArrangedSubview(disableDDCRow)
        }

        for arranged in inner.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TemotoSpace.x4),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TemotoSpace.x4),
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: TemotoSpace.x4),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TemotoSpace.x4)
        ])

        return card
    }

    private enum DisplayToggleKind: Int {
        case forceVolume = 1
        case disableVolume = 2
        case disableDDC = 3
    }

    private func makeDisplayToggleRow(
        title: String,
        subtitle: String,
        isOn: Bool,
        display: DisplayInfo,
        kind: DisplayToggleKind
    ) -> NSView {
        let toggle = NSSwitch()
        toggle.controlSize = .small
        toggle.state = isOn ? .on : .off
        toggle.tag = kind.rawValue
        toggle.identifier = NSUserInterfaceItemIdentifier(display.displayUUID)
        toggle.target = self
        toggle.action = #selector(handleDisplayAdvancedToggle(_:))
        return wrapSettingRow(iconTile: nil, title: title, subtitle: subtitle, control: toggle)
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
        let tile = TemotoIconTileView(symbolName: iconName, tint: iconTint)
        return (wrapSettingRow(iconTile: tile, title: title, subtitle: subtitle, control: toggle), toggle)
    }

    private func wrapSettingRow(
        iconTile: TemotoIconTileView?,
        title: String,
        subtitle: String,
        control: NSView
    ) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = TemotoTypography.settingTitle
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitleLabel = NSTextField(wrappingLabelWithString: subtitle)
        subtitleLabel.font = TemotoTypography.caption
        subtitleLabel.textColor = TemotoColor.subtleSubtitle
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textCol = NSStackView(views: [titleLabel, subtitleLabel])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = TemotoGestalt.atomicGap
        textCol.translatesAutoresizingMaskIntoConstraints = false
        textCol.setContentHuggingPriority(.init(1), for: .horizontal)
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addSubview(textCol)
        row.addSubview(control)

        var constraints: [NSLayoutConstraint] = [
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            textCol.trailingAnchor.constraint(equalTo: control.leadingAnchor, constant: -TemotoGestalt.sectionGap),
            textCol.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
            textCol.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
            textCol.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualTo: textCol.heightAnchor)
        ]

        if let iconTile {
            row.addSubview(iconTile)
            constraints.append(contentsOf: [
                iconTile.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                iconTile.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                row.heightAnchor.constraint(greaterThanOrEqualTo: iconTile.heightAnchor),
                textCol.leadingAnchor.constraint(equalTo: iconTile.trailingAnchor, constant: TemotoSpace.x3)
            ])
        } else {
            constraints.append(textCol.leadingAnchor.constraint(equalTo: row.leadingAnchor))
        }

        NSLayoutConstraint.activate(constraints)
        return row
    }

    private func installObservers() {
        displaysObserverToken = NotificationCenter.default.addObserver(
            forName: .temotoDisplaysDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.activeTab == .displays {
                    self?.rebuildDisplaysAdvancedList()
                    if let self {
                        let height = self.preferredContentHeight(for: .displays)
                        self.resizeWindow(toContentSize: NSSize(width: Self.windowWidth, height: height), animated: true)
                    }
                }
            }
        }

        settingsObserverToken = NotificationCenter.default.addObserver(
            forName: .temotoSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDynamicStates()
            }
        }
    }

    private func refreshDynamicStates() {
        let launchEnabled = actions.isLaunchAtLoginEnabled()
        let needsApproval = actions.launchAtLoginRequiresApproval()
        launchAtLoginSwitch?.state = (launchEnabled || needsApproval) ? .on : .off
        let wasHintHidden = launchStatusLabel?.isHidden ?? true
        if needsApproval {
            launchStatusLabel?.stringValue = "需要在「系统设置 → 通用 → 登录项」中允许 Temoto 在后台运行。"
            launchStatusLabel?.isHidden = false
        } else if launchEnabled {
            launchStatusLabel?.isHidden = true
        }
        if activeTab == .general && (launchStatusLabel?.isHidden ?? true) != wasHintHidden {
            let h = preferredContentHeight(for: .general)
            resizeWindow(toContentSize: NSSize(width: Self.windowWidth, height: h), animated: true)
        }

        showOSDSwitch?.state = settings.showOSD ? .on : .off
        subZeroDimmingSwitch?.state = settings.allowSubZeroDimming ? .on : .off
        brightnessKeySwitch?.state = settings.interceptBrightnessKeys ? .on : .off
        volumeKeySwitch?.state = settings.interceptVolumeKeys ? .on : .off
        refreshAccessibilityUI()
        if activeTab == .displays {
            rebuildDisplaysAdvancedList()
        }
    }

    private func refreshAccessibilityUI() {
        let trusted = actions.isAccessibilityTrusted()
        axIconTile?.setSymbol(
            trusted ? "checkmark.shield.fill" : "hand.raised.fill",
            tint: trusted ? .systemGreen : .systemOrange
        )
        axStatusBadge?.set(text: trusted ? "已授权" : "未授权", style: trusted ? .green : .orange)
        if trusted {
            axStatusSubtitleLabel?.stringValue = "Temoto 已获得辅助功能权限，键盘亮度与音量媒体键接管可正常工作。"
        } else {
            axStatusSubtitleLabel?.stringValue = "需要在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 Temoto，才能接管 F1/F2 亮度键与 F10/F11/F12 音量键。"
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
            if actions.launchAtLoginRequiresApproval() {
                launchStatusLabel?.stringValue = "已在系统登录项注册，请在「系统设置 → 登录项」中批准启用。"
                launchStatusLabel?.isHidden = false
                actions.openLoginItemsSettings()
            } else {
                launchStatusLabel?.isHidden = true
            }
        case .failure(let error):
            sender.state = actions.isLaunchAtLoginEnabled() ? .on : .off
            launchStatusLabel?.stringValue = "登录项设置失败：\(error.localizedDescription)（需从 Applications 中的 .app 运行）"
            launchStatusLabel?.isHidden = false
        }
        let h = preferredContentHeight(for: .general)
        resizeWindow(toContentSize: NSSize(width: Self.windowWidth, height: h), animated: true)
    }

    @objc private func handleShowOSDToggled(_ sender: NSSwitch) {
        settings.showOSD = (sender.state == .on)
    }

    @objc private func handleSubZeroDimmingToggled(_ sender: NSSwitch) {
        settings.allowSubZeroDimming = (sender.state == .on)
    }

    @objc private func handleInterceptBrightnessToggled(_ sender: NSSwitch) {
        settings.interceptBrightnessKeys = (sender.state == .on)
        actions.onMediaKeySettingsChanged()
    }

    @objc private func handleInterceptVolumeToggled(_ sender: NSSwitch) {
        settings.interceptVolumeKeys = (sender.state == .on)
        actions.onMediaKeySettingsChanged()
    }

    @objc private func handleRequestAccessibility() {
        actions.requestAccessibilityPermission()
        refreshAccessibilityUI()
    }

    @objc private func handleOpenAccessibilitySettings() {
        actions.openAccessibilitySettings()
    }

    @objc private func handleDisplayAdvancedToggle(_ sender: NSSwitch) {
        guard let uuid = sender.identifier?.rawValue,
              let kind = DisplayToggleKind(rawValue: sender.tag) else { return }
        let isOn = sender.state == .on

        let change: DisplayAdvancedSettingChange
        switch kind {
        case .forceVolume:
            change = .forceVolume(isOn)
        case .disableVolume:
            change = .disableVolume(isOn)
        case .disableDDC:
            change = .disableDDC(isOn)
        }

        if let display = actions.currentDisplays().first(where: { $0.displayUUID == uuid }) {
            actions.onDisplayAdvancedSettingChanged(display, change)
        } else {
            switch change {
            case .forceVolume(let forced):
                settings.setVolumeForced(forced, for: uuid)
                if forced { settings.setVolumeDisabled(false, for: uuid) }
            case .disableVolume(let disabled):
                settings.setVolumeDisabled(disabled, for: uuid)
                if disabled { settings.setVolumeForced(false, for: uuid) }
            case .disableDDC(let disabled):
                settings.setDDCDisabled(disabled, for: uuid)
            }
        }
        rebuildDisplaysAdvancedList()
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
                title: "复制诊断信息",
                symbolName: "doc.on.doc",
                active: false,
                accent: .controlAccentColor
            )
        }
        copyResetWorkItem = resetWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: resetWork)
    }
}
