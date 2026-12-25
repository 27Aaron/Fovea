import AppKit
import CoreGraphics
import FoveaCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var panelViewController: MenuPanelViewController?
    private var menuPanel: MenuPanel?
    private var osdController: OSDHUDController?
    private var settingsWindowController: SettingsWindowController?

    private var notificationTokens: [NSObjectProtocol] = []
    private var workspaceWakeTokens: [NSObjectProtocol] = []
    private var statusScrollMonitor: Any?
    private var statusScrollAccumulator: CGFloat = 0
    private var capabilitiesProbeInFlight: Set<String> = []
    private var colorModeInFlightUUIDs: Set<String> = []
    private var lastAutoRestoredTopologyKey: String?
    private var alignmentAutoRestoreTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        FoveaLog.ui.notice("Fovea starting up (Pure AppKit)")
        FoveaFileLogger.shared.info(FoveaBuildInfo.startupFingerprintHeader(), category: .app)

        setupMainMenu()

        LaunchService.shared.syncSettings()
        HiDPIService.wireDefaultDisplayManager()
        DisplayManager.shared.start()

        osdController = OSDHUDController(settings: .shared)
        setupMenuPanel()
        setupStatusItem()
        setupNotifications()
        setupInputSwitchVerificationFeedback()
        MediaKeyService.shared.onBrightnessKeyEvent = { event in
            BrightnessScreenOffController.shared.handleBrightnessKeyEvent(event)
        }
        MediaKeyService.shared.syncWithSettings()
        AutoBrightnessService.shared.syncWithSettings()
        EdgeCrossingService.shared.syncWithSettings()
        StandaloneVirtualDisplayManager.shared.autoCreateAtLaunch()
        FoveaControlServer.shared.start()
        setupGlobalHotkeys()
        panelViewController?.updateDisplays(DisplayManager.shared.displays)
        scheduleAlignmentProfileAutoRestoreIfNeeded()
        UpdateChecker.checkInBackgroundIfDue { [weak self] version in
            self?.statusItem?.button?.toolTip = FoveaL10n.trFormat("app.status.update_tooltip", default: "Fovea (新版本 v%@)", version)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        FoveaLog.ui.notice("Fovea terminating — restoring gamma & tearing down virtual displays")
        FoveaFileLogger.shared.info("Fovea terminating", category: .app)

        ScreenAlignmentController.shared.cancelIfActive()
        alignmentAutoRestoreTask?.cancel()
        alignmentAutoRestoreTask = nil
        DisplayIdentifierOverlayController.shared.tearDown()
        MediaKeyService.shared.stop()
        AutoBrightnessService.shared.stop()
        EdgeCrossingService.shared.stop()
        GlobalHotkeyService.shared.stop()
        FoveaControlServer.shared.stop()
        DisplayManager.shared.prepareForTermination()

        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
        for token in workspaceWakeTokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        workspaceWakeTokens.removeAll()
        if let monitor = statusScrollMonitor {
            NSEvent.removeMonitor(monitor)
            statusScrollMonitor = nil
        }

        osdController?.tearDown()
        menuPanel?.tearDown()
        panelViewController?.tearDown()
        settingsWindowController?.tearDown()
        FoveaFileLogger.shared.flush()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // Accessory apps lack a default main menu; install one for standard Cmd shortcuts.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: FoveaL10n.tr("app.menu.settings", default: "设置"), action: #selector(handleOpenSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: FoveaL10n.tr("app.menu.quit", default: "退出 Fovea"), action: #selector(handleQuit), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: FoveaL10n.tr("app.menu.edit", default: "编辑"))
        editMenu.addItem(withTitle: FoveaL10n.tr("app.menu.undo", default: "撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: FoveaL10n.tr("app.menu.redo", default: "重做"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: FoveaL10n.tr("app.menu.cut", default: "剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: FoveaL10n.tr("app.menu.copy", default: "拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: FoveaL10n.tr("app.menu.paste", default: "粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: FoveaL10n.tr("app.menu.select_all", default: "全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: FoveaL10n.tr("app.menu.window", default: "窗口"))
        windowMenu.addItem(withTitle: FoveaL10n.tr("app.menu.close_window", default: "关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let image = NSImage(
                systemSymbolName: "display",
                accessibilityDescription: "Fovea"
            )?.withSymbolConfiguration(symbolConfig)
            image?.isTemplate = true
            button.image = image
            button.toolTip = FoveaL10n.tr("app.status.tooltip", default: "Fovea")
            button.target = self
            button.action = #selector(handleStatusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        installStatusBarScrollMonitor()
    }

    private func installStatusBarScrollMonitor() {
        if let existing = statusScrollMonitor {
            NSEvent.removeMonitor(existing)
            statusScrollMonitor = nil
        }
        statusScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  let button = self.statusItem?.button,
                  let statusWindow = button.window,
                  event.window === statusWindow else {
                return event
            }
            self.handleStatusBarScroll(event)
            return nil
        }
    }

    private func handleStatusBarScroll(_ event: NSEvent) {
        if event.phase == .ended || event.phase == .cancelled {
            statusScrollAccumulator = 0
            return
        }
        // Ignore inertial momentum tail so trackpad flicks settle cleanly.
        guard event.momentumPhase.isEmpty else { return }

        let dy = event.scrollingDeltaY
        guard abs(dy) > 0.05 else { return }
        let fine = event.modifierFlags.contains(.option)

        if event.hasPreciseScrollingDeltas {
            statusScrollAccumulator += dy
            let threshold: CGFloat = fine ? 10.0 : 14.0
            while abs(statusScrollAccumulator) >= threshold {
                let up = statusScrollAccumulator > 0
                statusScrollAccumulator += up ? -threshold : threshold
                _ = MediaKeyService.shared.triggerBrightnessStep(up: up, fine: fine)
            }
        } else {
            statusScrollAccumulator = 0
            _ = MediaKeyService.shared.triggerBrightnessStep(up: dy > 0, fine: fine)
        }
    }

    @objc private func handleStatusItemClicked(_ sender: NSStatusBarButton) {
        let eventType = NSApp.currentEvent?.type
        if eventType == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            showStatusContextMenu(from: sender)
            return
        }
        toggleMenuPanel()
    }

    private func showStatusContextMenu(from button: NSStatusBarButton) {
        menuPanel?.dismiss(animated: false)

        let menu = NSMenu()
        let toggleItem = NSMenuItem(
            title: FoveaL10n.tr("app.status.open_panel", default: "打开控制面板"),
            action: #selector(handleOpenPanelFromMenu),
            keyEquivalent: ""
        )
        toggleItem.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        toggleItem.target = self
        menu.addItem(toggleItem)

        if DisplayPowerService.shared.hasTrackedDisabledDisplays {
            let restorePowerItem = NSMenuItem(
                title: FoveaL10n.tr("app.status.restore_disabled", default: "恢复所有已关闭屏幕"),
                action: #selector(handleRestoreAllDisabledDisplays),
                keyEquivalent: ""
            )
            restorePowerItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
            restorePowerItem.target = self
            menu.addItem(restorePowerItem)
        }

        menu.addItem(.separator())

        let darkItem = NSMenuItem(
            title: FoveaL10n.tr("hud.toast.dark_mode", default: "深色模式"),
            action: #selector(handleToggleDarkModeFromMenu),
            keyEquivalent: ""
        )
        darkItem.image = NSImage(systemSymbolName: "moon.fill", accessibilityDescription: nil)
        darkItem.state = CoreBrightnessService.shared.darkModeEnabled ? .on : .off
        darkItem.target = self
        menu.addItem(darkItem)

        if CoreBrightnessService.shared.nightShiftAvailable {
            let nightItem = NSMenuItem(
                title: FoveaL10n.tr("hud.toast.night_shift", default: "夜览"),
                action: #selector(handleToggleNightShiftFromMenu),
                keyEquivalent: ""
            )
            nightItem.image = NSImage(systemSymbolName: "sun.horizon.fill", accessibilityDescription: nil)
            nightItem.state = CoreBrightnessService.shared.nightShiftEnabled ? .on : .off
            nightItem.target = self
            menu.addItem(nightItem)
        }

        let awakeItem = NSMenuItem(
            title: FoveaL10n.tr("hud.toast.keep_awake", default: "防休眠"),
            action: #selector(handleToggleKeepAwakeFromMenu),
            keyEquivalent: ""
        )
        awakeItem.image = NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: nil)
        awakeItem.state = KeepAwakeService.shared.isActive ? .on : .off
        awakeItem.target = self
        menu.addItem(awakeItem)

        let presets = PresetService.shared.presets
        if !presets.isEmpty {
            let presetParent = NSMenuItem(
                title: FoveaL10n.tr("app.status.presets", default: "显示预设"),
                action: nil,
                keyEquivalent: ""
            )
            presetParent.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
            let presetSubmenu = NSMenu()
            var presetRows: [FoveaMenuRowStyle] = []
            for preset in presets {
                let item = NSMenuItem(
                    title: preset.name,
                    action: #selector(handleApplyPresetFromMenu(_:)),
                    keyEquivalent: ""
                )
                item.representedObject = preset.id
                item.target = self
                presetSubmenu.addItem(item)
                presetRows.append(FoveaMenuRowStyle(
                    item: item,
                    primary: preset.name,
                    badge: FoveaL10n.trFormat("panel.display_count_full", default: "%d 台显示器", preset.entries.count)
                ))
            }
            foveaApplyMenuTypography(to: presetRows, monospacedDigits: true)
            presetParent.submenu = presetSubmenu
            menu.addItem(presetParent)
        }

        menu.addItem(.separator())

        let identifyItem = NSMenuItem(
            title: FoveaL10n.tr("app.status.identify", default: "识别所有屏幕"),
            action: #selector(handleIdentifyScreens),
            keyEquivalent: ""
        )
        identifyItem.image = NSImage(systemSymbolName: "number.square", accessibilityDescription: nil)
        identifyItem.target = self
        menu.addItem(identifyItem)

        let alignItem = NSMenuItem(
            title: FoveaL10n.tr("app.status.align", default: "屏幕对齐"),
            action: #selector(handleStartScreenAlignment),
            keyEquivalent: ""
        )
        alignItem.image = NSImage(systemSymbolName: "align.vertical.center", accessibilityDescription: nil)
        alignItem.target = self
        menu.addItem(alignItem)

        let refreshItem = NSMenuItem(
            title: FoveaL10n.tr("app.status.refresh", default: "刷新显示器"),
            action: #selector(handleRefreshDisplays),
            keyEquivalent: "r"
        )
        refreshItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        refreshItem.target = self
        menu.addItem(refreshItem)

        let settingsItem = NSMenuItem(
            title: FoveaL10n.tr("app.menu.settings", default: "设置"),
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: FoveaL10n.tr("app.menu.quit", default: "退出 Fovea"),
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.image = NSImage(systemSymbolName: "rectangle.portrait.and.arrow.right", accessibilityDescription: nil)
        quitItem.target = self
        menu.addItem(quitItem)

        // Open at global cursor coordinates so secondary menu bars show on the clicked screen.
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? button.window?.screen
            ?? NSScreen.main

        let anchorX: CGFloat
        if let buttonWindow = button.window,
           let targetScreen,
           targetScreen.frame.contains(
               NSPoint(
                   x: buttonWindow.convertToScreen(button.convert(button.bounds, to: nil)).midX,
                   y: buttonWindow.convertToScreen(button.convert(button.bounds, to: nil)).midY
               )
           ) {
            anchorX = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil)).minX
        } else {
            anchorX = round(mouseLocation.x - 10)
        }
        let anchorY = (targetScreen?.visibleFrame.maxY ?? mouseLocation.y) - 2

        button.highlight(true)
        menu.popUp(positioning: nil, at: NSPoint(x: anchorX, y: anchorY), in: nil)
        button.highlight(menuPanel?.isEffectivelyVisible == true)
    }

    private func setupMenuPanel() {
        let cardActions = DisplayCardActions(
            onBrightnessChanged: { [weak self] display, hardwareBrightness, gammaFactor, _, smooth in
                self?.handleBrightnessChange(
                    display: display,
                    hardwareBrightness: hardwareBrightness,
                    gammaFactor: gammaFactor,
                    smooth: smooth
                )
            },
            onVolumeChanged: { display, level, _ in
                VolumeService.shared.setVolume(level, for: display)
            },
            onToggleMute: { display in
                VolumeService.shared.toggleMute(for: display)
            },
            onSelectInputSource: { [weak self] display, source in
                self?.handleSelectInputSource(display: display, source: source)
            },
            onSelectDisplayMode: { [weak self] display, mode in
                self?.handleSelectDisplayMode(display: display, mode: mode)
            },
            onToggleNativeHiDPI: { [weak self] display, enable in
                self?.handleToggleNativeHiDPI(display: display, enable: enable)
            },
            onSoftReconnect: { [weak self] display in
                self?.handleSoftReconnect(display: display)
            },
            onEnableVirtualHiDPI: { [weak self] display, width, height in
                self?.handleEnableVirtualHiDPI(display: display, width: width, height: height)
            },
            onDisableVirtualHiDPI: { [weak self] display in
                self?.handleDisableVirtualHiDPI(display: display)
            },
            onSelectColorMode: { [weak self] display, mode in
                self?.handleSelectColorMode(display: display, mode: mode)
            },
            onToggleColorModeProtection: { [weak self] display, enabled in
                DisplayColorModeService.shared.setColorModeProtection(enabled, for: display)
                self?.panelViewController?.cardView(forDisplayUUID: display.displayUUID)?.syncUI(from: display)
            },
            onResetColorModeToAuto: { [weak self] display in
                self?.handleResetColorModeToAuto(display: display)
            },
            onToggleGPUDithering: { display, enabled in
                DitherService.shared.setDithering(
                    enabled,
                    for: display,
                    among: DisplayManager.shared.displays
                )
            },
            onToggleHDR: { [weak self] display, enabled in
                self?.handleToggleHDR(display: display, enabled: enabled)
            },
            onToggleExtraBrightness: { [weak self] display, enabled in
                self?.handleToggleExtraBrightness(display: display, enabled: enabled)
            },
            onSelectRotation: { [weak self] display, rotation in
                self?.handleSelectRotation(display: display, rotation: rotation)
            },
            onSetAsMainDisplay: { [weak self] display in
                self?.handleSetAsMainDisplay(display)
            },
            onToggleHideNotch: { [weak self] display, hide in
                self?.handleToggleHideNotch(display: display, hide: hide)
            },
            onSelectColorProfile: { [weak self] display, profile in
                self?.handleSelectColorProfile(display: display, profile: profile)
            },
            onSelectReferencePreset: { [weak self] display, preset in
                self?.handleSelectReferencePreset(display: display, preset: preset)
            },
            onDisableDisplay: { [weak self] display in
                self?.handleDisableDisplay(display)
            },
            onOpenDisplaySettings: { [weak self] display in
                self?.menuPanel?.dismiss(animated: false)
                self?.openSettings(tab: .displays, focusDisplayUUID: display.displayUUID)
            }
        )

        let vc = MenuPanelViewController(cardActions: cardActions, settings: .shared)
        vc.onIdentifyRequested = { [weak self] in
            self?.handleIdentifyScreens()
        }
        vc.onAlignRequested = { [weak self] in
            self?.menuPanel?.dismiss(animated: true)
            self?.handleStartScreenAlignment()
        }
        vc.onRefreshRequested = { [weak self] in
            self?.handleRefreshDisplays()
        }
        vc.onSettingsRequested = { [weak self] in
            self?.menuPanel?.dismiss(animated: false)
            self?.openSettings(tab: .general)
        }
        vc.onQuitRequested = { [weak self] in
            self?.handleQuit()
        }
        vc.onRestoreDisabledDisplay = { [weak self] displayID in
            self?.handleEnableDisabledDisplay(displayID)
        }
        vc.onRestoreAllDisabledDisplays = { [weak self] in
            self?.handleRestoreAllDisabledDisplays()
        }
        vc.onCombinedBrightnessChanged = { value, smooth in
            CombinedBrightnessService.shared.applyCombinedBrightness(
                value,
                to: DisplayManager.shared.displays,
                smooth: smooth
            )
        }
        vc.onPreferredHeightChanged = { [weak self] desiredHeight in
            self?.menuPanel?.updateContentHeight(desiredHeight, animated: true)
        }
        vc.onCoordinatePanelFrameAnimation = { [weak self] desiredHeight in
            self?.menuPanel?.animateFrameWithinCurrentContext(forDesiredHeight: desiredHeight)
        }
        vc.onResolveClampedPanelHeight = { [weak self] desiredHeight in
            self?.menuPanel?.predictedClampedHeight(forDesiredHeight: desiredHeight) ?? desiredHeight
        }

        let panel = MenuPanel(contentViewController: vc)
        panel.onDismiss = { [weak self] in
            self?.statusItem?.button?.highlight(false)
            self?.panelViewController?.handlePanelDidDismiss()
        }

        panelViewController = vc
        menuPanel = panel
    }

    private func toggleMenuPanel() {
        guard let panel = menuPanel, let vc = panelViewController, let button = statusItem?.button else {
            return
        }
        if panel.isEffectivelyVisible {
            panel.dismiss(animated: true)
        } else {
            openMenuPanel(panel: panel, vc: vc, button: button)
        }
    }

    private func openMenuPanel(panel: MenuPanel, vc: MenuPanelViewController, button: NSStatusBarButton) {
        let displays = DisplayManager.shared.displays
        CoreBrightnessService.shared.refresh()
        for display in displays {
            DisplayColorModeService.shared.refreshColorModes(for: display)
            DitherService.shared.refreshDithering(for: display, among: displays)
            refreshColorProfilesAndPresets(for: display)
        }
        vc.updateDisplays(displays)
        DisplayManager.shared.refreshAllControls()
        probeCapabilitiesForExternalDisplaysIfNeeded()

        vc.prepareForPanelOpen()
        let height = vc.preferredPanelHeight()
        button.highlight(true)
        panel.showAnchored(to: button, contentHeight: height)
    }

    private func probeCapabilitiesForExternalDisplaysIfNeeded() {
        for display in DisplayManager.shared.displays {
            let uuid = display.displayUUID
            guard !display.isBuiltin,
                  !display.isVirtual,
                  InputSourceService.shared.isAvailable(for: display),
                  AppSettings.shared.cachedInputSources(for: uuid) == nil,
                  !capabilitiesProbeInFlight.contains(uuid) else {
                continue
            }
            capabilitiesProbeInFlight.insert(uuid)
            Task { @MainActor [weak self] in
                await InputSourceService.shared.refreshSupportedInputsFromCapabilities(for: display)
                self?.capabilitiesProbeInFlight.remove(uuid)
            }
        }
    }

    private func setupNotifications() {
        let displaysToken = NotificationCenter.default.addObserver(
            forName: .foveaDisplaysDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.panelViewController?.updateDisplays(DisplayManager.shared.displays)
                self?.scheduleAlignmentProfileAutoRestoreIfNeeded()
            }
        }

        let screensWakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lastAutoRestoredTopologyKey = nil
            }
        }

        let systemWakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lastAutoRestoredTopologyKey = nil
            }
        }
        workspaceWakeTokens = [screensWakeToken, systemWakeToken]

        let settingsToken = NotificationCenter.default.addObserver(
            forName: .foveaSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if !AppSettings.shared.allowSubZeroDimming {
                    for display in DisplayManager.shared.displays
                    where display.brightnessControlMode != .software && display.softwareDimmingFactor < 0.999 {
                        BrightnessService.shared.setSoftwareDimming(1.0, for: display)
                    }
                }
                if AppSettings.shared.autoRestoreAlignmentLayout {
                    self?.scheduleAlignmentProfileAutoRestoreIfNeeded()
                }
                AutoBrightnessService.shared.syncWithSettings()
                EdgeCrossingService.shared.syncWithSettings()
                GlobalHotkeyService.shared.syncWithSettings()
                DisplayPowerService.shared.reconcileDockedBuiltin(displays: DisplayManager.shared.displays)
                DisplayManager.shared.refreshSpatialTags()
                self?.setupMainMenu()
                self?.statusItem?.button?.toolTip = FoveaL10n.tr("app.status.tooltip", default: "Fovea")
                self?.panelViewController?.refreshAllCards()
            }
        }

        let displayStateToken = NotificationCenter.default.addObserver(
            forName: .foveaDisplayStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.panelViewController?.syncCombinedBrightnessSlider(from: DisplayManager.shared.displays)
            }
        }

        let toolsToken = NotificationCenter.default.addObserver(
            forName: .foveaSystemToolsStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.panelViewController?.syncSystemToolsUI()
            }
        }

        notificationTokens = [displaysToken, displayStateToken, toolsToken, settingsToken]
    }

    private func scheduleAlignmentProfileAutoRestoreIfNeeded() {
        guard !ScreenAlignmentController.shared.isActive,
              !DisplayManager.shared.isWakeTopologyFrozen else {
            return
        }
        guard AppSettings.shared.autoRestoreAlignmentLayout else {
            return
        }
        let physicalUUIDs = DisplayManager.shared.displays.filter { !$0.isVirtual }.map(\.displayUUID)
        guard let currentKey = DisplayAlignmentMath.topologyKey(forUUIDs: physicalUUIDs) else {
            lastAutoRestoredTopologyKey = nil
            alignmentAutoRestoreTask?.cancel()
            alignmentAutoRestoreTask = nil
            return
        }
        guard currentKey != lastAutoRestoredTopologyKey else { return }
        guard AppSettings.shared.savedAlignmentProfile(forTopologyKey: currentKey) != nil else {
            lastAutoRestoredTopologyKey = currentKey
            return
        }

        alignmentAutoRestoreTask?.cancel()
        alignmentAutoRestoreTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard let self,
                  !Task.isCancelled,
                  !ScreenAlignmentController.shared.isActive,
                  !DisplayManager.shared.isWakeTopologyFrozen else {
                return
            }
            self.lastAutoRestoredTopologyKey = currentKey
            if await DisplayAlignmentEngine.restoreSavedProfileIfNeeded() {
                DisplayManager.shared.refreshDisplays()
            }
        }
    }

    private func handleBrightnessChange(
        display: DisplayInfo,
        hardwareBrightness: Int,
        gammaFactor: Double,
        smooth: Bool
    ) {
        if gammaFactor < 0.995 && display.brightnessControlMode != .software {
            if display.brightness != 0 {
                BrightnessService.shared.setBrightness(0, for: display)
            }
            BrightnessService.shared.setSoftwareDimming(gammaFactor, for: display)
        } else {
            if display.brightnessControlMode != .software && display.softwareDimmingFactor < 0.999 {
                BrightnessService.shared.setSoftwareDimming(1.0, for: display)
            }
            if smooth {
                BrightnessService.shared.setBrightnessSmooth(Double(hardwareBrightness), for: display, duration: 0.20)
            } else {
                BrightnessService.shared.setBrightness(hardwareBrightness, for: display)
            }
        }
    }

    private func setupGlobalHotkeys() {
        GlobalHotkeyService.shared.onTrigger = { action in
            Task { @MainActor in
                let cursorDisplayID = MediaKeyService.shared.displayUnderMouseCursor()?.displayID
                await InputSourceService.shared.triggerInputHotkey(
                    action,
                    displays: DisplayManager.shared.displays,
                    cursorDisplayID: cursorDisplayID
                )
            }
        }
        GlobalHotkeyService.shared.onGlobalActionTrigger = { [weak self] action in
            self?.handleGlobalActionHotkey(action)
        }
        GlobalHotkeyService.shared.onPresetTrigger = { [weak self] presetID in
            self?.handlePresetHotkey(presetID)
        }
        GlobalHotkeyService.shared.syncWithSettings()
    }

    private func handleGlobalActionHotkey(_ action: GlobalActionHotkey) {
        switch action {
        case .brightnessUp:
            _ = MediaKeyService.shared.triggerBrightnessStep(up: true, fine: false)
        case .brightnessDown:
            _ = MediaKeyService.shared.triggerBrightnessStep(up: false, fine: false)
        case .volumeUp:
            _ = MediaKeyService.shared.triggerVolumeStep(up: true, fine: false)
        case .volumeDown:
            _ = MediaKeyService.shared.triggerVolumeStep(up: false, fine: false)
        case .muteToggle:
            _ = MediaKeyService.shared.triggerMuteToggle()
        case .toggleBuiltinDisplay:
            Task { @MainActor [weak self] in
                let displays = DisplayManager.shared.displays
                if let builtin = displays.first(where: { $0.isBuiltin && !$0.isVirtual }) {
                    let ok = await DisplayPowerService.shared.setDisplayEnabled(builtin.displayID, enabled: false)
                    if ok {
                        self?.postStatusToast(
                            title: FoveaL10n.tr("hud.toast.builtin_display", default: "内建屏幕"),
                            badge: FoveaL10n.tr("hud.toast.state_off", default: "已关闭"),
                            symbolName: "laptopcomputer.slash",
                            accent: .neutral
                        )
                    }
                } else if let disabledBuiltin = DisplayPowerService.shared.trackedDisabledDisplays.first(where: { $0.isBuiltin }) {
                    let ok = await DisplayPowerService.shared.setDisplayEnabled(disabledBuiltin.displayID, enabled: true)
                    if ok {
                        self?.postStatusToast(
                            title: FoveaL10n.tr("hud.toast.builtin_display", default: "内建屏幕"),
                            badge: FoveaL10n.tr("hud.toast.state_on", default: "已开启"),
                            symbolName: "laptopcomputer",
                            accent: .accent
                        )
                    }
                }
                self?.panelViewController?.updateDisplays(DisplayManager.shared.displays)
            }
        case .toggleCursorHiDPI:
            guard let cursorDisplay = MediaKeyService.shared.displayUnderMouseCursor(),
                  !cursorDisplay.isBuiltin,
                  !cursorDisplay.isVirtual else { return }
            let enable = !cursorDisplay.isHiDPIOverrideEnabled
            handleToggleNativeHiDPI(display: cursorDisplay, enable: enable)
            postStatusToast(
                title: "\(cursorDisplay.name) · HiDPI",
                badge: enable
                    ? FoveaL10n.tr("hud.toast.state_on", default: "已开启")
                    : FoveaL10n.tr("hud.toast.state_off", default: "已关闭"),
                symbolName: "sparkles",
                accent: enable ? .accent : .neutral,
                displayID: cursorDisplay.displayID
            )
        case .toggleDarkMode:
            let next = !CoreBrightnessService.shared.darkModeEnabled
            CoreBrightnessService.shared.setDarkMode(next)
            postStatusToast(
                title: FoveaL10n.tr("hud.toast.dark_mode", default: "深色模式"),
                badge: next
                    ? FoveaL10n.tr("hud.toast.state_on", default: "已开启")
                    : FoveaL10n.tr("hud.toast.state_off", default: "已关闭"),
                symbolName: next ? "moon.fill" : "sun.max.fill",
                accent: next ? .indigo : .orange
            )
        case .toggleNightShift:
            let next = !CoreBrightnessService.shared.nightShiftEnabled
            CoreBrightnessService.shared.setNightShift(next)
            postStatusToast(
                title: FoveaL10n.tr("hud.toast.night_shift", default: "夜览"),
                badge: next
                    ? FoveaL10n.tr("hud.toast.state_on", default: "已开启")
                    : FoveaL10n.tr("hud.toast.state_off", default: "已关闭"),
                symbolName: "sun.horizon.fill",
                accent: next ? .orange : .neutral
            )
        case .toggleKeepAwake:
            KeepAwakeService.shared.toggle()
            let active = KeepAwakeService.shared.isActive
            postStatusToast(
                title: FoveaL10n.tr("hud.toast.keep_awake", default: "防休眠"),
                badge: active
                    ? FoveaL10n.tr("hud.toast.state_on", default: "已开启")
                    : FoveaL10n.tr("hud.toast.state_off", default: "已关闭"),
                symbolName: "cup.and.saucer.fill",
                accent: active ? .teal : .neutral
            )
        }
    }

    private func handlePresetHotkey(_ presetID: UUID) {
        guard let preset = PresetService.shared.presets.first(where: { $0.id == presetID }) else { return }
        Task { @MainActor [weak self] in
            _ = await PresetService.shared.applyPreset(preset, to: DisplayManager.shared.displays)
            self?.panelViewController?.refreshAllCards()
            self?.postStatusToast(
                title: preset.name,
                badge: FoveaL10n.tr("hud.toast.preset_applied", default: "预设已应用"),
                symbolName: "square.stack.3d.up.fill",
                accent: .accent
            )
        }
    }

    private func postStatusToast(
        title: String,
        badge: String,
        symbolName: String,
        accent: OSDEvent.Accent,
        displayID: CGDirectDisplayID? = nil
    ) {
        let targetID = displayID
            ?? MediaKeyService.shared.displayUnderMouseCursor()?.displayID
            ?? DisplayManager.shared.displays.first?.displayID
            ?? CGMainDisplayID()
        DisplayNotifications.postOSD(
            OSDEvent(
                kind: .status,
                displayID: targetID,
                displayName: title,
                value: 1.0,
                subtitle: badge,
                symbolName: symbolName,
                accent: accent
            )
        )
    }

    private func setupInputSwitchVerificationFeedback() {
        InputSourceService.shared.onSwitchVerificationFinished = { [weak self] display, requested, outcome in
            guard let self,
                  let card = self.panelViewController?.cardView(forDisplayUUID: display.displayUUID) else {
                return
            }
            card.syncUI(from: display)
            switch outcome {
            case .confirmed(let actual):
                card.showTransientMessage(FoveaL10n.trFormat("toast.input_switched", default: "已切换至 %@", actual.name))
            case .reverted(let actual, let reason):
                switch reason {
                case .noSignalOrFallback:
                    card.showTransientMessage(FoveaL10n.trFormat("toast.input_no_signal", default: "%@ 无信号，已回退至 %@", requested.name, actual.name))
                case .unchanged:
                    card.showTransientMessage(FoveaL10n.trFormat("toast.input_unchanged", default: "未切换，仍为 %@", actual.name))
                }
            case .pending:
                break
            }
        }
    }

    private func handleSelectInputSource(display: DisplayInfo, source: DDCInputSource) {
        let uuid = display.displayUUID
        Task { @MainActor [weak self] in
            let ok = await InputSourceService.shared.setInputSource(source, for: display)
            if !ok {
                self?.panelViewController?.cardView(forDisplayUUID: uuid)?
                    .showTransientMessage(FoveaL10n.tr("toast.input_failed", default: "切换信号源失败"), isError: true)
            }
        }
    }

    private func handleSelectDisplayMode(display: DisplayInfo, mode: DisplayMode) {
        let uuid = display.displayUUID
        Task { @MainActor [weak self] in
            let ok = await ResolutionService.shared.applyMode(mode, to: display)
            if !ok {
                self?.panelViewController?.cardView(forDisplayUUID: uuid)?
                    .showTransientMessage(FoveaL10n.trFormat("toast.mode_failed", default: "切换 %@ 失败", mode.displayLabel), isError: true)
            }
        }
    }

    private func handleToggleNativeHiDPI(display: DisplayInfo, enable: Bool) {
        let uuid = display.displayUUID
        let card = panelViewController?.cardView(forDisplayUUID: uuid)
        card?.setHiDPIBusy(true)

        Task { @MainActor [weak self] in
            let errorMessage: String?
            if enable {
                errorMessage = await HiDPIService.shared.enableSmoothScaling(
                    for: display,
                    softReconnect: false
                )
            } else {
                errorMessage = await HiDPIService.shared.disableHiDPI(
                    for: display,
                    softReconnect: false
                )
            }

            let latestCard = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            latestCard?.setHiDPIBusy(false)

            if let errorMessage {
                latestCard?.showTransientMessage(errorMessage, isError: true)
            } else if enable {
                latestCard?.showTransientMessage(FoveaL10n.tr("toast.hidpi_written", default: "已写入原生 HiDPI 配置，软重连或重插生效"))
            } else {
                latestCard?.showTransientMessage(FoveaL10n.tr("toast.hidpi_removed", default: "已移除原生 HiDPI 配置，重连或注销后生效"))
            }
        }
    }

    private func handleSoftReconnect(display: DisplayInfo) {
        let uuid = display.displayUUID
        let card = panelViewController?.cardView(forDisplayUUID: uuid)
        card?.setHiDPIBusy(true)

        Task { @MainActor [weak self] in
            let ok = await HiDPIService.shared.softReconnect(display: display)
            let latestCard = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            latestCard?.setHiDPIBusy(false)

            if ok {
                latestCard?.showTransientMessage(FoveaL10n.tr("toast.soft_reconnect_ok", default: "软重连完成"))
            } else {
                latestCard?.showTransientMessage(FoveaL10n.tr("toast.soft_reconnect_failed", default: "软重连未生效，请重插线缆或注销"), isError: true)
            }
        }
    }

    private func handleEnableVirtualHiDPI(display: DisplayInfo, width: Int, height: Int) {
        let uuid = display.displayUUID
        let card = panelViewController?.cardView(forDisplayUUID: uuid)
        card?.setVirtualMirrorBusy(true)

        Task { @MainActor [weak self] in
            let ok = await MirroredModeService.shared.apply(
                display: display,
                width: width,
                height: height
            )
            let latestCard = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            latestCard?.setVirtualMirrorBusy(false)

            if ok {
                latestCard?.showTransientMessage(FoveaL10n.trFormat("toast.virtual_enabled", default: "虚拟镜像已开启：%d×%d", width, height))
            } else {
                latestCard?.showTransientMessage(FoveaL10n.tr("toast.virtual_enable_failed", default: "启用虚拟镜像失败"), isError: true)
            }
        }
    }

    private func handleDisableVirtualHiDPI(display: DisplayInfo) {
        let uuid = display.displayUUID
        let card = panelViewController?.cardView(forDisplayUUID: uuid)
        card?.setVirtualMirrorBusy(true)

        Task { @MainActor [weak self] in
            let ok = await MirroredModeService.shared.restore(display: display, forgetSaved: true)
            let latestCard = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            latestCard?.setVirtualMirrorBusy(false)

            if ok {
                latestCard?.showTransientMessage(FoveaL10n.tr("toast.virtual_disabled", default: "已关闭虚拟镜像"))
            } else {
                latestCard?.showTransientMessage(FoveaL10n.tr("toast.virtual_disable_failed", default: "关闭虚拟镜像失败"), isError: true)
            }
        }
    }

    private func handleSelectColorMode(display: DisplayInfo, mode: DisplayColorMode) {
        let uuid = display.displayUUID
        guard !colorModeInFlightUUIDs.contains(uuid) else { return }
        colorModeInFlightUUIDs.insert(uuid)
        panelViewController?.cardView(forDisplayUUID: uuid)?.setColorModeBusy(true)
        Task { @MainActor [weak self] in
            defer {
                self?.colorModeInFlightUUIDs.remove(uuid)
                self?.panelViewController?.cardView(forDisplayUUID: uuid)?.setColorModeBusy(false)
            }
            let ok = await DisplayColorModeService.shared.applyColorMode(mode, to: display)
            let card = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            card?.syncUI(from: display)
            if ok {
                card?.showTransientMessage(FoveaL10n.trFormat("toast.color_mode_switched", default: "色彩模式：%@", mode.fullSummary))
            } else {
                card?.showTransientMessage(FoveaL10n.trFormat("toast.color_mode_failed", default: "切换 %@ 失败", mode.compactSummary), isError: true)
            }
        }
    }

    private func handleResetColorModeToAuto(display: DisplayInfo) {
        let uuid = display.displayUUID
        guard !colorModeInFlightUUIDs.contains(uuid) else { return }
        colorModeInFlightUUIDs.insert(uuid)
        panelViewController?.cardView(forDisplayUUID: uuid)?.setColorModeBusy(true)
        Task { @MainActor [weak self] in
            defer {
                self?.colorModeInFlightUUIDs.remove(uuid)
                self?.panelViewController?.cardView(forDisplayUUID: uuid)?.setColorModeBusy(false)
            }
            let ok = await DisplayColorModeService.shared.clearSavedColorMode(for: display)
            let card = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            card?.syncUI(from: display)
            if ok {
                card?.showTransientMessage(FoveaL10n.tr("toast.color_mode_auto", default: "已恢复默认色彩模式"))
            } else {
                card?.showTransientMessage(FoveaL10n.tr("toast.color_mode_unlocked", default: "已清除色彩模式锁定"))
            }
        }
    }

    private func openSettings(
        tab: SettingsWindowController.Tab = .general,
        focusDisplayUUID: String? = nil
    ) {
        if settingsWindowController == nil {
            let settingsActions = SettingsActions(
                currentDisplays: {
                    DisplayManager.shared.displays
                },
                isLaunchAtLoginEnabled: {
                    LaunchService.shared.isEnabled
                },
                launchAtLoginRequiresApproval: {
                    LaunchService.shared.requiresApproval
                },
                openLoginItemsSettings: {
                    LaunchService.shared.openLoginItemsSettings()
                },
                setLaunchAtLogin: { enabled in
                    Result { try LaunchService.shared.setEnabled(enabled) }
                },
                isAccessibilityTrusted: {
                    MediaKeyService.shared.isAccessibilityTrusted
                },
                requestAccessibilityPermission: {
                    MediaKeyService.shared.requestAccessibilityPermission(openSettings: false)
                },
                openAccessibilitySettings: {
                    MediaKeyService.shared.openAccessibilitySettings()
                },
                onMediaKeySettingsChanged: {
                    MediaKeyService.shared.syncWithSettings()
                },
                onInputHotkeysChanged: {
                    GlobalHotkeyService.shared.syncWithSettings()
                },
                onCustomInputPortsChanged: { display in
                    InputSourceService.shared.rebuildSelectableInputs(for: display)
                },
                onIdentifyScreensRequested: { [weak self] in
                    self?.handleIdentifyScreens()
                },
                onDisplayAdvancedSettingChanged: { display, change in
                    switch change {
                    case .forceVolume(let forced):
                        VolumeService.shared.setVolumeForced(forced, for: display)
                    case .disableVolume(let disabled):
                        VolumeService.shared.setVolumeDisabled(disabled, for: display)
                    case .disableDDC(let disabled):
                        BrightnessService.shared.setDDCDisabled(disabled, for: display)
                        VolumeService.shared.refreshVolume(for: display)
                    case .forceSoftwareBrightness(let forced):
                        BrightnessService.shared.setBrightnessSoftwareForced(forced, for: display)
                    }
                },
                buildDiagnosticsReport: { [weak self] in
                    self?.buildDiagnosticsReport() ?? ""
                }
            )
            settingsWindowController = SettingsWindowController(
                settings: .shared,
                actions: settingsActions
            )
        }
        settingsWindowController?.show(tab: tab, focusDisplayUUID: focusDisplayUUID)
    }

    private func buildDiagnosticsReport() -> String {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "arm64 (Apple Silicon)"
        #elseif arch(x86_64)
        let arch = "x86_64 (Intel)"
        #else
        let arch = "unknown"
        #endif
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.0"
        let settings = AppSettings.shared

        let colorLines = DisplayManager.shared.displays.map { display -> String in
            let colorSummary = display.colorModeSnapshot?.current.fullSummary ?? "不支持"
            let saved = DisplayColorModeService.shared.hasSavedColorMode(for: display) ? "已锁定" : "自动"
            let protect = display.isColorModeProtected ? "开" : "关"
            let dither: String
            switch display.gpuDitheringEnabled {
            case .some(true): dither = "开启"
            case .some(false): dither = "关闭"
            case .none: dither = "不支持"
            }
            return "  - \(display.name): 色彩=\(colorSummary) | 自动保护=\(protect)(\(saved)) | GPU抖色=\(dither)"
        }

        let logSize = FoveaFileLogger.formattedByteSize(FoveaFileLogger.shared.totalLogSizeBytes())
        let lines: [String] = [
            "=== Fovea 诊断信息 ===",
            FoveaBuildInfo.startupFingerprintHeader(),
            "版本: \(appVersion)",
            "机型: \(FoveaBuildInfo.hardwareModel())",
            "芯片: \(FoveaBuildInfo.cpuBrand())",
            "系统: macOS \(osVersion)",
            "架构: \(arch)",
            "日志文件: \(FoveaFileLogger.shared.activeLogFileURL.path) (\(logSize))",
            "原生平滑缩放支持: \(HiDPIService.smoothScalingSupported ? "是" : "否")",
            "辅助功能权限: \(MediaKeyService.shared.isAccessibilityTrusted ? "已授权" : "未授权")",
            "媒体键拦截运行中: \(MediaKeyService.shared.isRunning ? "是" : "否")",
            "开机自启状态: \(LaunchService.shared.status)",
            "设置: 亮度键=\(settings.interceptBrightnessKeys), 音量键=\(settings.interceptVolumeKeys), OSD=\(settings.showOSD), 夜间调光=\(settings.allowSubZeroDimming)",
            "",
            "--- 色彩模式与 GPU 抖色 ---",
            colorLines.joined(separator: "\n"),
            "",
            DisplayManager.shared.diagnosticsSummary()
        ]
        return FoveaBuildInfo.anonymizeUUIDs(lines.joined(separator: "\n"))
    }

    private func handleToggleHDR(display: DisplayInfo, enabled: Bool) {
        let uuid = display.displayUUID
        Task { @MainActor [weak self] in
            let ok = await DisplayHDRService.shared.setHDREnabled(enabled, for: display)
            let card = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            card?.syncUI(from: display)
            if !ok {
                card?.showTransientMessage(FoveaL10n.tr("toast.hdr_failed", default: "切换 HDR 失败"), isError: true)
            }
        }
    }

    private func handleToggleExtraBrightness(display: DisplayInfo, enabled: Bool) {
        let uuid = display.displayUUID
        Task { @MainActor [weak self] in
            let ok = await BrightnessBoostService.shared.setEnabled(enabled, for: display)
            let card = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            card?.syncUI(from: display)
            if !ok {
                card?.showTransientMessage(FoveaL10n.tr("toast.edr_unavailable", default: "无可用 EDR 超亮余量"), isError: true)
            }
        }
    }

    private func handleSelectRotation(display: DisplayInfo, rotation: DisplayRotation) {
        let uuid = display.displayUUID
        Task { @MainActor [weak self] in
            let ok = await ResolutionService.shared.setRotation(rotation, for: display)
            let card = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            card?.syncUI(from: display)
            if ok {
                let label = rotation == .standard ? FoveaL10n.tr("panel.card.rotation_standard", default: "标准") : rotation.label
                card?.showTransientMessage(FoveaL10n.trFormat("toast.rotation_ok", default: "方向：%@", label))
            } else {
                card?.showTransientMessage(FoveaL10n.tr("toast.rotation_failed", default: "旋转方向失败"), isError: true)
            }
        }
    }

    private func handleSetAsMainDisplay(_ display: DisplayInfo) {
        let uuid = display.displayUUID
        Task { @MainActor [weak self] in
            let ok = await ArrangementService.shared.setAsMainDisplay(
                display.displayID,
                among: DisplayManager.shared.displays
            )
            let card = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            if ok {
                card?.showTransientMessage(FoveaL10n.trFormat("toast.main_display_ok", default: "已将 %@ 设为主屏", display.name))
            } else {
                card?.showTransientMessage(FoveaL10n.tr("toast.main_display_failed", default: "切换主屏失败"), isError: true)
            }
        }
    }

    private func refreshColorProfilesAndPresets(for display: DisplayInfo) {
        guard !display.isVirtual else { return }
        let presets = MonitorPanelBridge.referencePresets(for: display.displayID)
        if !presets.isEmpty {
            let activeIndex = MonitorPanelBridge.activeReferencePresetIndex(for: display.displayID)
            display.performBatchUpdate { d in
                d.availableReferencePresets = presets
                d.activeReferencePresetIndex = activeIndex
            }
            return
        }

        let displayID = display.displayID
        let uuid = display.displayUUID
        Task { @MainActor [weak display] in
            let profiles = await ColorProfileService.shared.enumerateProfiles(for: uuid)
            let currentURL = ColorProfileService.shared.currentProfileURL(for: displayID)
            guard let display else { return }
            display.performBatchUpdate { d in
                d.availableReferencePresets = []
                d.activeReferencePresetIndex = nil
                d.availableColorProfiles = profiles
                d.currentColorProfileURL = currentURL
            }
        }
    }

    private func handleSelectColorProfile(display: DisplayInfo, profile: ICCProfile) {
        let uuid = display.displayUUID
        let ok = ColorProfileService.shared.setProfile(profile, for: display.displayID)
        let card = panelViewController?.cardView(forDisplayUUID: uuid)
        if ok {
            display.currentColorProfileURL = profile.path
            card?.showTransientMessage(FoveaL10n.trFormat("toast.profile_switched", default: "色彩描述：%@", profile.name))
        } else {
            card?.syncUI(from: display)
            card?.showTransientMessage(FoveaL10n.tr("toast.profile_failed", default: "切换颜色描述文件失败"), isError: true)
        }
    }

    private func handleSelectReferencePreset(display: DisplayInfo, preset: DisplayReferencePreset) {
        let uuid = display.displayUUID
        let ok = MonitorPanelBridge.setActiveReferencePreset(index: preset.index, for: display.displayID)
        let card = panelViewController?.cardView(forDisplayUUID: uuid)
        if ok {
            display.activeReferencePresetIndex = preset.index
            card?.showTransientMessage(FoveaL10n.trFormat("toast.ref_preset_switched", default: "参考预设：%@", preset.name))
        } else {
            card?.syncUI(from: display)
            card?.showTransientMessage(FoveaL10n.tr("toast.ref_preset_failed", default: "切换参考预设失败"), isError: true)
        }
    }

    private func handleToggleHideNotch(display: DisplayInfo, hide: Bool) {
        let uuid = display.displayUUID
        Task { @MainActor [weak self] in
            let ok = await NotchModeService.setNotchHidden(hide, for: display)
            let card = self?.panelViewController?.cardView(forDisplayUUID: uuid)
            card?.syncUI(from: display)
            if !ok {
                card?.showTransientMessage(FoveaL10n.tr("toast.notch_not_found", default: "未找到 16:10 隐藏刘海分辨率"), isError: true)
            }
        }
    }

    private func handleDisableDisplay(_ display: DisplayInfo) {
        let uuid = display.displayUUID
        Task { @MainActor [weak self] in
            let ok = await DisplayPowerService.shared.setDisplayEnabled(display.displayID, enabled: false)
            if !ok {
                self?.panelViewController?.cardView(forDisplayUUID: uuid)?
                    .showTransientMessage(FoveaL10n.tr("toast.disable_last_display", default: "至少需保留一台活跃物理显示器"), isError: true)
            } else {
                self?.panelViewController?.updateDisplays(DisplayManager.shared.displays)
            }
        }
    }

    private func handleEnableDisabledDisplay(_ displayID: CGDirectDisplayID) {
        Task { @MainActor [weak self] in
            _ = await DisplayPowerService.shared.setDisplayEnabled(displayID, enabled: true)
            self?.panelViewController?.updateDisplays(DisplayManager.shared.displays)
        }
    }

    @objc private func handleRestoreAllDisabledDisplays() {
        Task { @MainActor [weak self] in
            _ = await DisplayPowerService.shared.restoreAllTrackedDisabled()
            self?.panelViewController?.updateDisplays(DisplayManager.shared.displays)
        }
    }

    @objc private func handleToggleDarkModeFromMenu() {
        handleGlobalActionHotkey(.toggleDarkMode)
    }

    @objc private func handleToggleNightShiftFromMenu() {
        handleGlobalActionHotkey(.toggleNightShift)
    }

    @objc private func handleToggleKeepAwakeFromMenu() {
        handleGlobalActionHotkey(.toggleKeepAwake)
    }

    @objc private func handleApplyPresetFromMenu(_ sender: NSMenuItem) {
        guard let presetID = sender.representedObject as? UUID else { return }
        handlePresetHotkey(presetID)
    }

    @objc private func handleOpenPanelFromMenu() {
        guard let panel = menuPanel, let vc = panelViewController, let button = statusItem?.button else {
            return
        }
        openMenuPanel(panel: panel, vc: vc, button: button)
    }

    @objc private func handleIdentifyScreens() {
        DisplayIdentifierOverlayController.shared.showAllScreens(displays: DisplayManager.shared.displays)
    }

    @objc private func handleStartScreenAlignment() {
        ScreenAlignmentController.shared.start()
    }

    @objc private func handleRefreshDisplays() {
        DisplayManager.shared.refreshDisplays()
        panelViewController?.updateDisplays(DisplayManager.shared.displays)
    }

    @objc private func handleOpenSettings() {
        openSettings(tab: .general)
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
