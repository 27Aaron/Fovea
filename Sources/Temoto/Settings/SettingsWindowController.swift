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

    private let settings: AppSettings
    private let actions: SettingsActions
    private var activeTab: Tab = .general
    private var accessibilityPollTimer: Timer?
    private var displaysObserverToken: NSObjectProtocol?
    private var settingsObserverToken: NSObjectProtocol?

    private let contentContainer = NSView()

    private var launchAtLoginSwitch: NSSwitch?
    private var launchStatusLabel: NSTextField?
    private var showOSDSwitch: NSSwitch?
    private var subZeroDimmingSwitch: NSSwitch?

    private var brightnessKeySwitch: NSSwitch?
    private var volumeKeySwitch: NSSwitch?
    private var axStatusDot: NSView?
    private var axStatusTitleLabel: NSTextField?
    private var axStatusSubtitleLabel: NSTextField?

    private var displaysListStack: NSStackView?
    private var copyFeedbackLabel: NSTextField?
    private var highlightedDisplayUUID: String?

    init(settings: AppSettings? = nil, actions: SettingsActions) {
        self.settings = settings ?? .shared
        self.actions = actions

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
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

        selectTab(.general)
        installObservers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func tearDown() {
        stopAccessibilityPolling()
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
        selectTab(tab)
        window?.toolbar?.selectedItemIdentifier = tab.toolbarIdentifier
        window?.center()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        refreshDynamicStates()
        startAccessibilityPollingIfNeeded()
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
        selectTab(tab)
    }

    private func selectTab(_ tab: Tab) {
        activeTab = tab
        contentContainer.subviews.forEach { $0.removeFromSuperview() }

        let tabView: NSView
        let targetHeight: CGFloat
        switch tab {
        case .general:
            tabView = buildGeneralTabView()
            targetHeight = 328
        case .shortcuts:
            tabView = buildShortcutsTabView()
            targetHeight = 372
        case .displays:
            tabView = buildDisplaysTabView()
            targetHeight = 464
        }

        tabView.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(tabView)
        NSLayoutConstraint.activate([
            tabView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            tabView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            tabView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            tabView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
        ])

        window?.title = "Temoto · \(tab.title)"
        resizeWindow(toContentSize: NSSize(width: 520, height: targetHeight))
        refreshDynamicStates()
        startAccessibilityPollingIfNeeded()
    }

    private func resizeWindow(toContentSize size: NSSize) {
        guard let window else { return }
        let currentFrame = window.frame
        let newRect = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        let deltaH = newRect.height - currentFrame.height
        let updatedFrame = NSRect(
            x: currentFrame.origin.x,
            y: currentFrame.origin.y - deltaH,
            width: newRect.width,
            height: newRect.height
        )
        window.setFrame(updatedFrame, display: true, animate: window.isVisible)
    }

    private func buildGeneralTabView() -> NSView {
        let root = NSView()

        let card = TemotoCardContainerView()
        card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = TemotoGestalt.groupGap
        stack.translatesAutoresizingMaskIntoConstraints = false

        let (launchRow, launchSwitch) = makeSettingRow(
            title: "登录 macOS 时自动启动 Temoto",
            subtitle: "使用系统登录项后台运行，随时响应菜单栏与快捷键控制",
            isOn: actions.isLaunchAtLoginEnabled(),
            action: #selector(handleLaunchAtLoginToggled(_:))
        )
        launchAtLoginSwitch = launchSwitch

        let launchHint = NSTextField(labelWithString: "")
        launchHint.font = TemotoTypography.caption
        launchHint.textColor = .systemOrange
        launchHint.isHidden = true
        launchStatusLabel = launchHint

        let (osdRow, osdSwitch) = makeSettingRow(
            title: "显示屏幕 OSD 提示条",
            subtitle: "使用快捷键调节亮度、静音或音量时在目标显示器底部浮层提示",
            isOn: settings.showOSD,
            action: #selector(handleShowOSDToggled(_:))
        )
        showOSDSwitch = osdSwitch

        let (subZeroRow, subZeroSwitch) = makeSettingRow(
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
        footer.textColor = .tertiaryLabelColor
        footer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: TemotoGestalt.windowPadding),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -TemotoGestalt.windowPadding),
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: TemotoGestalt.windowPadding),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TemotoSpace.x4),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TemotoSpace.x4),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TemotoSpace.x4),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TemotoSpace.x4),

            footer.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -TemotoSpace.x4)
        ])

        return root
    }

    private func buildShortcutsTabView() -> NSView {
        let root = NSView()

        let keysCard = TemotoCardContainerView()
        keysCard.translatesAutoresizingMaskIntoConstraints = false

        let keysStack = NSStackView()
        keysStack.orientation = .vertical
        keysStack.alignment = .leading
        keysStack.spacing = TemotoGestalt.groupGap
        keysStack.translatesAutoresizingMaskIntoConstraints = false

        let (brightRow, brightSwitch) = makeSettingRow(
            title: "接管亮度按键（F1 / F2）",
            subtitle: "根据鼠标光标所在屏幕自动调节对应内置或外接显示器亮度",
            isOn: settings.interceptBrightnessKeys,
            action: #selector(handleInterceptBrightnessToggled(_:))
        )
        brightnessKeySwitch = brightSwitch

        let (volRow, volSwitch) = makeSettingRow(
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

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 5
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 10),
            dot.heightAnchor.constraint(equalToConstant: 10)
        ])
        axStatusDot = dot

        let statusTitle = NSTextField(labelWithString: "")
        statusTitle.font = TemotoTypography.panelTitle
        statusTitle.textColor = .labelColor
        axStatusTitleLabel = statusTitle

        let statusSub = NSTextField(wrappingLabelWithString: "")
        statusSub.font = TemotoTypography.caption
        statusSub.textColor = .secondaryLabelColor
        axStatusSubtitleLabel = statusSub

        let statusHeader = NSStackView(views: [dot, statusTitle])
        statusHeader.orientation = .horizontal
        statusHeader.alignment = .centerY
        statusHeader.spacing = TemotoGestalt.siblingGap

        let requestBtn = NSButton(title: "请求授权", target: self, action: #selector(handleRequestAccessibility))
        requestBtn.bezelStyle = .rounded

        let openSettingsBtn = NSButton(
            title: "打开系统设置 → 辅助功能",
            target: self,
            action: #selector(handleOpenAccessibilitySettings)
        )
        openSettingsBtn.bezelStyle = .rounded

        let btnRow = NSStackView(views: [requestBtn, openSettingsBtn])
        btnRow.orientation = .horizontal
        btnRow.spacing = TemotoGestalt.siblingGap

        let axStack = NSStackView(views: [statusHeader, statusSub, btnRow])
        axStack.orientation = .vertical
        axStack.alignment = .leading
        axStack.spacing = TemotoGestalt.groupGap
        axStack.translatesAutoresizingMaskIntoConstraints = false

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

            axStack.leadingAnchor.constraint(equalTo: axCard.leadingAnchor, constant: TemotoSpace.x4),
            axStack.trailingAnchor.constraint(equalTo: axCard.trailingAnchor, constant: -TemotoSpace.x4),
            axStack.topAnchor.constraint(equalTo: axCard.topAnchor, constant: TemotoSpace.x4),
            axStack.bottomAnchor.constraint(equalTo: axCard.bottomAnchor, constant: -TemotoSpace.x4)
        ])

        return root
    }

    private func buildDisplaysTabView() -> NSView {
        let root = NSView()

        let scroll = NSScrollView()
        let clip = FlippedClipView()
        clip.drawsBackground = false
        scroll.contentView = clip
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = FlippedStackContainerView()
        doc.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = TemotoGestalt.cardGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        displaysListStack = stack

        doc.addSubview(stack)
        scroll.documentView = doc
        root.addSubview(scroll)

        let bottomDivider = TemotoSeparatorView(thickness: 0.5, alpha: 0.08)
        root.addSubview(bottomDivider)

        let copyButton = NSButton(
            title: "复制诊断信息",
            target: self,
            action: #selector(handleCopyDiagnostics)
        )
        copyButton.bezelStyle = .rounded
        copyButton.translatesAutoresizingMaskIntoConstraints = false

        let feedback = NSTextField(labelWithString: "")
        feedback.font = TemotoTypography.formLabel
        feedback.textColor = .systemGreen
        feedback.translatesAutoresizingMaskIntoConstraints = false
        copyFeedbackLabel = feedback

        let tip = NSTextField(labelWithString: "包含显示器型号、DDC 状态、分辨率与权限信息，不含个人隐私")
        tip.font = TemotoTypography.caption
        tip.textColor = .tertiaryLabelColor
        tip.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(copyButton)
        root.addSubview(feedback)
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

            bottomDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -52),

            copyButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -TemotoGestalt.windowPadding),
            copyButton.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -26),

            feedback.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -TemotoSpace.x3),
            feedback.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),

            tip.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: TemotoGestalt.windowPadding),
            tip.trailingAnchor.constraint(lessThanOrEqualTo: feedback.leadingAnchor, constant: -TemotoGestalt.siblingGap),
            tip.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor)
        ])

        rebuildDisplaysAdvancedList()
        return root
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
            empty.font = .systemFont(ofSize: 12.5)
            empty.textColor = .secondaryLabelColor
            stack.addArrangedSubview(empty)
            return
        }

        for display in displays {
            let card = buildDisplayAdvancedCard(for: display)
            stack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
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

        let titleLabel = NSTextField(labelWithString: display.name)
        titleLabel.font = TemotoTypography.cardTitle
        titleLabel.textColor = .labelColor

        let kindBadge = TemotoBadgeView(
            text: display.isBuiltin ? "内置" : (display.ddcSupported ? "DDC 就绪" : "无 DDC"),
            style: display.isBuiltin ? .neutral : (display.ddcSupported ? .green : .orange)
        )

        let headRow = NSStackView(views: [titleLabel, kindBadge])
        headRow.orientation = .horizontal
        headRow.alignment = .centerY
        headRow.spacing = TemotoGestalt.siblingGap

        let metaText = String(
            format: "Vendor 0x%04X · Product 0x%04X · %d×%d · UUID %@",
            display.vendorID,
            display.productID,
            display.nativeWidth,
            display.nativeHeight,
            String(display.displayUUID.prefix(12))
        )
        let metaLabel = NSTextField(labelWithString: metaText)
        metaLabel.font = TemotoTypography.monoMeta
        metaLabel.textColor = .tertiaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail

        let headerGroup = NSStackView(views: [headRow, metaLabel])
        headerGroup.orientation = .vertical
        headerGroup.alignment = .leading
        headerGroup.spacing = TemotoGestalt.atomicGap

        inner.addArrangedSubview(headerGroup)

        if display.isBuiltin {
            let note = NSTextField(labelWithString: "内置显示器由 macOS 原生管理亮度与音频，无需 DDC 高级覆盖。")
            note.font = TemotoTypography.caption
            note.textColor = .secondaryLabelColor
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
            inner.addArrangedSubview(disableVolRow)
            inner.addArrangedSubview(disableDDCRow)
        }

        for arranged in inner.arrangedSubviews {
            arranged.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TemotoSpace.x4),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TemotoSpace.x4),
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: TemotoGestalt.cardPadding),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TemotoGestalt.cardPadding)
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
        toggle.state = isOn ? .on : .off
        toggle.tag = kind.rawValue
        toggle.identifier = NSUserInterfaceItemIdentifier(display.displayUUID)
        toggle.target = self
        toggle.action = #selector(handleDisplayAdvancedToggle(_:))
        return wrapSettingRow(title: title, subtitle: subtitle, control: toggle)
    }

    private func makeSettingRow(
        title: String,
        subtitle: String,
        isOn: Bool,
        action: Selector
    ) -> (NSView, NSSwitch) {
        let toggle = NSSwitch()
        toggle.state = isOn ? .on : .off
        toggle.target = self
        toggle.action = action
        return (wrapSettingRow(title: title, subtitle: subtitle, control: toggle), toggle)
    }

    private func wrapSettingRow(title: String, subtitle: String, control: NSView) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = TemotoTypography.settingTitle
        titleLabel.textColor = .labelColor

        let subtitleLabel = NSTextField(wrappingLabelWithString: subtitle)
        subtitleLabel.font = TemotoTypography.caption
        subtitleLabel.textColor = .secondaryLabelColor

        let textCol = NSStackView(views: [titleLabel, subtitleLabel])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = TemotoGestalt.atomicGap
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [textCol, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = TemotoGestalt.sectionGap
        row.translatesAutoresizingMaskIntoConstraints = false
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
        if needsApproval {
            launchStatusLabel?.stringValue = "需要在「系统设置 → 通用 → 登录项」中允许 Temoto 在后台运行。"
            launchStatusLabel?.isHidden = false
        } else if launchEnabled {
            launchStatusLabel?.isHidden = true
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
        axStatusDot?.layer?.backgroundColor = (trusted ? NSColor.systemGreen : NSColor.systemOrange).cgColor
        if trusted {
            axStatusTitleLabel?.stringValue = "辅助功能权限：已授权"
            axStatusSubtitleLabel?.stringValue = "Temoto 已获得辅助功能权限，键盘亮度与音量媒体键接管可正常工作。"
        } else {
            axStatusTitleLabel?.stringValue = "辅助功能权限：未授权"
            axStatusSubtitleLabel?.stringValue = "需要在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 Temoto，才能接管 F1/F2 亮度键与 F10/F11/F12 音量键。"
        }
    }

    private func startAccessibilityPollingIfNeeded() {
        stopAccessibilityPolling()
        guard window?.isVisible == true, activeTab == .shortcuts else { return }
        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasTrusted = self.axStatusTitleLabel?.stringValue.contains("已授权") == true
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

        copyFeedbackLabel?.stringValue = "已复制到剪贴板"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.copyFeedbackLabel?.stringValue = ""
        }
    }
}
