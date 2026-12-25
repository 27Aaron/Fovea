import AppKit
import CoreGraphics
import FoveaCore

@MainActor
struct AlignmentControlPillActions {
    var onSelectSeam: (String) -> Void
    var onQuickAlign: (QuickAlignMode) -> Void
    var onSwapSides: () -> Void
    var onUndo: () -> Void
    var onRedo: () -> Void
    var onCalibrateSizes: () -> Void
    var onRestoreSaved: () -> Void
    var onReset: () -> Void
    var onFinish: () -> Void
}

@MainActor
final class AlignmentControlPillPanel: NSPanel {
    private let actions: AlignmentControlPillActions
    private let effectView = NSVisualEffectView()
    private let ambientWashLayer = CAGradientLayer()
    private let topSpecularLayer = CAGradientLayer()

    private let seamIconTile = NSView()
    private let seamIconView = NSImageView()
    private let seamTitleLabel = NSTextField(labelWithString: "")
    private let seamSwitchButton = FoveaActionPillButton(
        title: "",
        symbolName: "chevron.up.chevron.down",
        height: FoveaGestalt.compactButtonHeight,
        style: .bordered
    )
    private let sizeButton = FoveaActionPillButton(
        title: "",
        symbolName: "ruler",
        height: FoveaGestalt.compactButtonHeight,
        style: .bordered
    )
    private let hintLabel = NSTextField(labelWithString: "")

    private let quickAlignGroup = FoveaInsetGroupView()
    private let leadingButton = FoveaActionPillButton(title: FoveaL10n.tr("align.top", default: "顶对齐"), symbolName: "align.vertical.top", height: 26, style: .inline)
    private let centerButton = FoveaActionPillButton(title: FoveaL10n.tr("align.center", default: "居中"), symbolName: "align.vertical.center", height: 26, style: .inline)
    private let trailingButton = FoveaActionPillButton(title: FoveaL10n.tr("align.bottom", default: "底对齐"), symbolName: "align.vertical.bottom", height: 26, style: .inline)
    private let swapButton = FoveaActionPillButton(title: FoveaL10n.tr("align.swap", default: "互换"), symbolName: "arrow.left.arrow.right")
    private let historyGroup = FoveaInsetGroupView()
    private let undoButton = FoveaIconButton(
        symbolName: "arrow.uturn.backward",
        accessibilityLabel: FoveaL10n.tr("app.menu.undo", default: "撤销"),
        tooltip: FoveaL10n.tr("align.undo_tooltip", default: "撤销 (⌘Z)"),
        pointSize: 11.5,
        weight: .medium,
        dimension: 26
    )
    private let redoButton = FoveaIconButton(
        symbolName: "arrow.uturn.forward",
        accessibilityLabel: FoveaL10n.tr("app.menu.redo", default: "重做"),
        tooltip: FoveaL10n.tr("align.redo_tooltip", default: "重做 (⇧⌘Z)"),
        pointSize: 11.5,
        weight: .medium,
        dimension: 26
    )
    private let revertButton = FoveaActionPillButton(title: FoveaL10n.tr("align.reset", default: "还原"), symbolName: "gobackward")
    private let doneButton = FoveaActionPillButton(title: FoveaL10n.tr("common.done", default: "完成"), symbolName: "checkmark", style: .primary)

    private var canRestoreSavedState = false
    private var canResetState = false

    private var seamIDs: [String] = []
    private var seamMenuItems: [(id: String, title: String, isActive: Bool)] = []
    private var rootStack = NSStackView()
    nonisolated(unsafe) private var moveObserverToken: NSObjectProtocol?
    private var programmaticMoveDepth = 0
    private var currentAnchorDisplayID: CGDirectDisplayID?
    private var userDraggedDisplayID: CGDirectDisplayID?
    private var transitionGeneration: UInt64 = 0

    init(actions: AlignmentControlPillActions) {
        self.actions = actions
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 84),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 3)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]

        buildUI()
        moveObserverToken = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: self,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.programmaticMoveDepth == 0 else { return }
                self.userDraggedDisplayID = self.currentAnchorDisplayID
            }
        }
    }

    deinit {
        if let token = moveObserverToken {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func tearDown() {
        transitionGeneration &+= 1
        if let token = moveObserverToken {
            NotificationCenter.default.removeObserver(token)
            moveObserverToken = nil
        }
        orderOut(nil)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func makeKey() {
        super.makeKey()
        if let root = contentView, firstResponder !== root {
            makeFirstResponder(root)
        }
    }

    func update(
        seams: [DisplaySeam],
        activeSeam: DisplaySeam?,
        displays: [AlignedDisplaySnapshot],
        canUndo: Bool,
        canRedo: Bool,
        canRestoreSaved: Bool,
        canReset: Bool,
        overlaysHidden: Bool = false
    ) {
        let displayByID = Dictionary(uniqueKeysWithValues: displays.map { ($0.displayID, $0) })

        if let activeSeam {
            let dispA = displayByID[activeSeam.displayA]
            let dispB = displayByID[activeSeam.displayB]
            let nameA = dispA?.displayTitleWithTag ?? FoveaL10n.trFormat("align.display_id", default: "显示器 %u", activeSeam.displayA)
            let nameB = dispB?.displayTitleWithTag ?? FoveaL10n.trFormat("align.display_id", default: "显示器 %u", activeSeam.displayB)
            let arrow = activeSeam.isVerticalSeam ? "↔" : "↕"
            seamTitleLabel.stringValue = "\(nameA) \(arrow) \(nameB)"

            if let dispA, let dispB {
                let sizeTitle = String(format: "%.1f\" %@ %.1f\"", dispA.diagonalInches, arrow, dispB.diagonalInches)
                sizeButton.configure(title: sizeTitle, symbolName: "ruler", active: false)
                sizeButton.toolTip = FoveaL10n.tr("align.size_tooltip", default: "校准两屏对角线尺寸")
                sizeButton.isHidden = false
            } else {
                sizeButton.isHidden = true
            }

            let iconName = activeSeam.isVerticalSeam ? "align.vertical.center" : "align.horizontal.center"
            seamIconView.image = foveaCenteredSymbolImage(iconName, pointSize: 13.5, weight: .semibold, boxSize: FoveaSpace.x4)
            seamIconView.imageScaling = .scaleNone

            if activeSeam.isVerticalSeam {
                leadingButton.configure(title: FoveaL10n.tr("align.top", default: "顶对齐"), symbolName: "align.vertical.top", active: false)
                centerButton.configure(title: FoveaL10n.tr("align.center", default: "居中"), symbolName: "align.vertical.center", active: false)
                trailingButton.configure(title: FoveaL10n.tr("align.bottom", default: "底对齐"), symbolName: "align.vertical.bottom", active: false)
                swapButton.configure(title: FoveaL10n.tr("align.swap", default: "互换"), symbolName: "arrow.left.arrow.right", active: false)
            } else {
                leadingButton.configure(title: FoveaL10n.tr("align.left", default: "左对齐"), symbolName: "align.horizontal.left", active: false)
                centerButton.configure(title: FoveaL10n.tr("align.center", default: "居中"), symbolName: "align.horizontal.center", active: false)
                trailingButton.configure(title: FoveaL10n.tr("align.right", default: "右对齐"), symbolName: "align.horizontal.right", active: false)
                swapButton.configure(title: FoveaL10n.tr("align.swap", default: "互换"), symbolName: "arrow.up.arrow.down", active: false)
            }

            leadingButton.isEnabled = true
            centerButton.isEnabled = true
            trailingButton.isEnabled = true
            swapButton.isEnabled = true
        } else {
            seamTitleLabel.stringValue = FoveaL10n.tr("app.status.align", default: "屏幕对齐")
            sizeButton.isHidden = true
            leadingButton.isEnabled = false
            centerButton.isEnabled = false
            trailingButton.isEnabled = false
            swapButton.isEnabled = false
        }

        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
        canRestoreSavedState = canRestoreSaved
        canResetState = canReset
        updateRevertButton()

        if overlaysHidden {
            hintLabel.stringValue = FoveaL10n.tr("align.hint_hidden", default: "辅助层已隐藏 · 按空格恢复")
            hintLabel.textColor = NSColor.systemOrange
        } else {
            let fullHint = FoveaL10n.tr("align.hint_default", default: "拖动或方向键微调 · ⌥ 精细 · Tab 切换接缝 · 1/2/3 对齐 · 空格隐藏辅助线 · ⌘Z 撤销")
            if seams.count > 1 {
                hintLabel.stringValue = fullHint
            } else {
                let parts = fullHint
                    .components(separatedBy: " · ")
                    .filter { !$0.hasPrefix("Tab ") }
                hintLabel.stringValue = parts.joined(separator: " · ")
            }
            hintLabel.textColor = FoveaColor.subtleSubtitle
        }

        seamIDs = seams.map(\.id)
        if seams.count > 1 {
            seamMenuItems = seams.enumerated().map { idx, seam in
                let nA = displayByID[seam.displayA]?.displayTitleWithTag ?? "#\(seam.displayA)"
                let nB = displayByID[seam.displayB]?.displayTitleWithTag ?? "#\(seam.displayB)"
                let arrow = seam.isVerticalSeam ? "↔" : "↕"
                return (seam.id, FoveaL10n.trFormat("align.seam_item", default: "接缝 %d：%@ %@ %@", idx + 1, nA, arrow, nB), seam.id == activeSeam?.id)
            }
            let activeIndex = activeSeam.flatMap { active in seamIDs.firstIndex(of: active.id) } ?? 0
            seamSwitchButton.configure(
                title: FoveaL10n.trFormat("align.seam_counter", default: "接缝 %d/%d", activeIndex + 1, seams.count),
                symbolName: "chevron.up.chevron.down",
                active: false
            )
            seamSwitchButton.toolTip = FoveaL10n.tr("align.seam_switch_tooltip", default: "切换接缝 (Tab)")
            seamSwitchButton.isHidden = false
        } else {
            seamMenuItems = []
            seamSwitchButton.isHidden = true
        }

        resizeToFitContent()
    }

    func positionAtBottomCenter(
        of screenRect: NSRect,
        displayID: CGDirectDisplayID,
        bottomEdgeHasSeam: Bool,
        animated: Bool = false
    ) {
        resizeToFitContent()
        let switchedScreen = (currentAnchorDisplayID != nil && currentAnchorDisplayID != displayID)

        if !switchedScreen, userDraggedDisplayID == displayID {
            let isOnAnyScreen = NSScreen.screens.contains { $0.frame.intersects(frame.insetBy(dx: 16, dy: 16)) }
            if isOnAnyScreen {
                return
            }
            userDraggedDisplayID = nil
        }

        if switchedScreen {
            userDraggedDisplayID = nil
        }
        currentAnchorDisplayID = displayID

        let size = frame.size
        let bottomInset: CGFloat = bottomEdgeHasSeam ? 54 : 36
        let targetOrigin = NSPoint(
            x: round(screenRect.midX - size.width * 0.5),
            y: round(screenRect.minY + bottomInset)
        )
        let targetFrame = NSRect(origin: targetOrigin, size: size)

        if switchedScreen && animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            transitionGeneration &+= 1
            let gen = transitionGeneration
            let startFrame = NSRect(
                x: targetOrigin.x,
                y: targetOrigin.y - 6,
                width: size.width,
                height: size.height
            )
            programmaticMoveDepth += 1
            alphaValue = 0.0
            setFrame(startFrame, display: true)

            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = FoveaMotion.silkyDeceleration
                animator().setFrame(targetFrame, display: true)
                animator().alphaValue = 1.0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.programmaticMoveDepth = max(0, self.programmaticMoveDepth - 1)
                    if self.transitionGeneration == gen {
                        self.alphaValue = 1.0
                    }
                }
            })
        } else {
            transitionGeneration &+= 1
            programmaticMoveDepth += 1
            setFrameOrigin(targetOrigin)
            alphaValue = 1.0
            programmaticMoveDepth = max(0, programmaticMoveDepth - 1)
        }
    }

    private func buildUI() {
        let root = PillAppearanceRootView(frame: NSRect(x: 0, y: 0, width: 520, height: 84))
        root.onAppearanceChanged = { [weak self] in
            self?.updateGlassBorder()
        }
        root.onLayout = { [weak self] in
            self?.layoutGlassLayers()
        }
        contentView = root
        initialFirstResponder = root

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.clipsToBounds = true
        effectView.layer?.cornerRadius = 20
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.borderWidth = 0.75
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(effectView)

        ambientWashLayer.startPoint = CGPoint(x: 0.0, y: 1.0)
        ambientWashLayer.endPoint = CGPoint(x: 0.55, y: 0.0)
        effectView.layer?.addSublayer(ambientWashLayer)

        topSpecularLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        topSpecularLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        topSpecularLayer.locations = [0.0, 0.25, 0.5, 0.75, 1.0]
        effectView.layer?.addSublayer(topSpecularLayer)

        seamIconTile.wantsLayer = true
        seamIconTile.layer?.cornerRadius = 8
        seamIconTile.layer?.cornerCurve = .continuous
        seamIconTile.layer?.borderWidth = 0.75
        seamIconTile.translatesAutoresizingMaskIntoConstraints = false

        seamIconView.contentTintColor = .controlAccentColor
        seamIconView.translatesAutoresizingMaskIntoConstraints = false
        seamIconTile.addSubview(seamIconView)
        NSLayoutConstraint.activate([
            seamIconTile.widthAnchor.constraint(equalToConstant: 26),
            seamIconTile.heightAnchor.constraint(equalToConstant: 26),
            seamIconView.centerXAnchor.constraint(equalTo: seamIconTile.centerXAnchor),
            seamIconView.centerYAnchor.constraint(equalTo: seamIconTile.centerYAnchor),
            seamIconView.widthAnchor.constraint(equalToConstant: FoveaSpace.x4),
            seamIconView.heightAnchor.constraint(equalToConstant: FoveaSpace.x4)
        ])

        seamTitleLabel.font = FoveaTypography.panelTitle
        seamTitleLabel.textColor = .labelColor
        seamTitleLabel.lineBreakMode = .byTruncatingTail
        seamTitleLabel.maximumNumberOfLines = 1
        seamTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        seamSwitchButton.onClick = { [weak self] in
            self?.presentSeamMenu()
        }
        seamSwitchButton.isHidden = true

        sizeButton.onClick = { [weak self] in
            self?.actions.onCalibrateSizes()
        }
        sizeButton.isHidden = true

        let headerSpacer = NSView()
        headerSpacer.translatesAutoresizingMaskIntoConstraints = false
        headerSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: FoveaSpace.x3).isActive = true

        let topRow = NSStackView(views: [seamIconTile, seamTitleLabel, headerSpacer, seamSwitchButton, sizeButton])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = FoveaSpace.x2
        topRow.detachesHiddenViews = true

        let headerDivider = FoveaSeparatorView(thickness: 0.5, alpha: 0.08)

        leadingButton.onClick = { [weak self] in self?.actions.onQuickAlign(.leading) }
        centerButton.onClick = { [weak self] in self?.actions.onQuickAlign(.center) }
        trailingButton.onClick = { [weak self] in self?.actions.onQuickAlign(.trailing) }

        let alignDiv1 = FoveaSeparatorView(thickness: 0.5, alpha: 0.14, horizontal: false, length: 14)
        let alignDiv2 = FoveaSeparatorView(thickness: 0.5, alpha: 0.14, horizontal: false, length: 14)
        let quickAlignStack = NSStackView(views: [leadingButton, alignDiv1, centerButton, alignDiv2, trailingButton])
        quickAlignStack.orientation = .horizontal
        quickAlignStack.alignment = .centerY
        quickAlignStack.spacing = 2
        quickAlignStack.translatesAutoresizingMaskIntoConstraints = false
        quickAlignGroup.translatesAutoresizingMaskIntoConstraints = false
        quickAlignGroup.addSubview(quickAlignStack)
        NSLayoutConstraint.activate([
            quickAlignGroup.heightAnchor.constraint(equalToConstant: FoveaGestalt.actionButtonHeight),
            quickAlignStack.leadingAnchor.constraint(equalTo: quickAlignGroup.leadingAnchor, constant: 2),
            quickAlignStack.trailingAnchor.constraint(equalTo: quickAlignGroup.trailingAnchor, constant: -2),
            quickAlignStack.centerYAnchor.constraint(equalTo: quickAlignGroup.centerYAnchor)
        ])

        swapButton.toolTip = FoveaL10n.tr("align.swap_tooltip", default: "互换两侧屏幕位置")
        swapButton.onClick = { [weak self] in self?.actions.onSwapSides() }
        undoButton.target = self
        undoButton.action = #selector(handleUndo)
        redoButton.target = self
        redoButton.action = #selector(handleRedo)
        revertButton.onClick = { [weak self] in self?.handleRevertClick() }

        doneButton.configure(title: FoveaL10n.tr("common.done", default: "完成"), symbolName: "checkmark", active: true, accent: .controlAccentColor)
        doneButton.onClick = { [weak self] in self?.actions.onFinish() }

        let historyDiv = FoveaSeparatorView(thickness: 0.5, alpha: 0.14, horizontal: false, length: 14)
        let historyStack = NSStackView(views: [undoButton, historyDiv, redoButton])
        historyStack.orientation = .horizontal
        historyStack.alignment = .centerY
        historyStack.spacing = 2
        historyStack.translatesAutoresizingMaskIntoConstraints = false
        historyGroup.translatesAutoresizingMaskIntoConstraints = false
        historyGroup.addSubview(historyStack)
        NSLayoutConstraint.activate([
            historyGroup.heightAnchor.constraint(equalToConstant: FoveaGestalt.actionButtonHeight),
            historyStack.leadingAnchor.constraint(equalTo: historyGroup.leadingAnchor, constant: 2),
            historyStack.trailingAnchor.constraint(equalTo: historyGroup.trailingAnchor, constant: -2),
            historyStack.centerYAnchor.constraint(equalTo: historyGroup.centerYAnchor)
        ])

        let actionSpacer = NSView()
        actionSpacer.translatesAutoresizingMaskIntoConstraints = false
        actionSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: FoveaSpace.x4).isActive = true

        let buttonRow = NSStackView(views: [
            quickAlignGroup,
            swapButton,
            actionSpacer,
            historyGroup,
            revertButton,
            doneButton
        ])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = FoveaSpace.x2
        buttonRow.detachesHiddenViews = true

        hintLabel.font = FoveaTypography.caption
        hintLabel.textColor = FoveaColor.subtleSubtitle
        hintLabel.alignment = .center
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1

        rootStack = NSStackView(views: [topRow, headerDivider, buttonRow, hintLabel])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = FoveaSpace.x2 + 2
        rootStack.setCustomSpacing(FoveaSpace.x2, after: buttonRow)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            effectView.topAnchor.constraint(equalTo: root.topAnchor),
            effectView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: FoveaSpace.x4),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -FoveaSpace.x4),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: FoveaSpace.x3),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -FoveaSpace.x3),

            topRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            headerDivider.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            buttonRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            hintLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        ])

        updateGlassBorder()
    }

    private func presentSeamMenu() {
        guard !seamMenuItems.isEmpty else { return }
        let menu = NSMenu()
        var styledRows: [FoveaMenuRowStyle] = []
        for (idx, entry) in seamMenuItems.enumerated() {
            let item = NSMenuItem(title: entry.title, action: #selector(handleSeamMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.state = entry.isActive ? .on : .off
            menu.addItem(item)
            if let colonRange = entry.title.range(of: "：") ?? entry.title.range(of: ": ") {
                let primary = String(entry.title[..<colonRange.lowerBound])
                let secondary = String(entry.title[colonRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                styledRows.append(FoveaMenuRowStyle(item: item, primary: primary, badge: secondary))
            } else {
                styledRows.append(FoveaMenuRowStyle(item: item, primary: entry.title))
            }
        }
        foveaApplyMenuTypography(to: styledRows, monospacedDigits: true)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: seamSwitchButton.bounds.height + 4), in: seamSwitchButton)
    }

    @objc private func handleSeamMenuItem(_ sender: NSMenuItem) {
        handleSeamSelected(index: sender.tag)
    }

    private func resizeToFitContent() {
        contentView?.layoutSubtreeIfNeeded()
        let fitting = rootStack.fittingSize
        let screenRect = screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let maxAllowedWidth = max(540, (screenRect?.width ?? 1200) - 32)
        let targetSize = NSSize(
            width: min(maxAllowedWidth, max(540, ceil(fitting.width) + FoveaSpace.x4 * 2)),
            height: max(100, ceil(fitting.height) + FoveaSpace.x3 * 2)
        )
        guard abs(targetSize.width - frame.width) > 1 || abs(targetSize.height - frame.height) > 1 else {
            return
        }
        let midX = frame.midX
        let minY = frame.minY
        var targetX = round(midX - targetSize.width * 0.5)
        if let screenRect {
            let minX = screenRect.minX + 16
            let maxX = max(minX, screenRect.maxX - targetSize.width - 16)
            targetX = min(maxX, max(minX, targetX))
        }
        programmaticMoveDepth += 1
        setFrame(
            NSRect(x: targetX, y: minY, width: targetSize.width, height: targetSize.height),
            display: true
        )
        programmaticMoveDepth = max(0, programmaticMoveDepth - 1)
    }

    @objc private func handleUndo() {
        actions.onUndo()
    }

    @objc private func handleRedo() {
        actions.onRedo()
    }

    private func updateRevertButton() {
        let canRevert = canResetState || canRestoreSavedState
        revertButton.isEnabled = canRevert
        if canResetState && canRestoreSavedState {
            revertButton.configure(
                title: FoveaL10n.tr("align.reset", default: "还原") + " ▾",
                symbolName: "gobackward",
                active: true,
                accent: .systemOrange
            )
            revertButton.toolTip = FoveaL10n.tr("align.reset_tooltip", default: "还原本次修改")
        } else if canResetState {
            revertButton.configure(
                title: FoveaL10n.tr("align.reset", default: "还原"),
                symbolName: "gobackward",
                active: true,
                accent: .systemOrange
            )
            revertButton.toolTip = FoveaL10n.tr("align.reset_tooltip", default: "还原本次修改")
        } else if canRestoreSavedState {
            revertButton.configure(
                title: FoveaL10n.tr("align.restore_saved", default: "恢复已存"),
                symbolName: "bookmark.fill",
                active: false
            )
            revertButton.toolTip = FoveaL10n.tr("align.restore_saved_tooltip", default: "恢复上次保存的排列")
        } else {
            revertButton.configure(
                title: FoveaL10n.tr("align.reset", default: "还原"),
                symbolName: "gobackward",
                active: false
            )
            revertButton.toolTip = nil
        }
    }

    private func handleRevertClick() {
        if canResetState && canRestoreSavedState {
            let menu = NSMenu()
            let resetItem = NSMenuItem(
                title: FoveaL10n.tr("align.reset_tooltip", default: "还原本次修改"),
                action: #selector(handleResetMenuItem),
                keyEquivalent: ""
            )
            resetItem.target = self
            menu.addItem(resetItem)

            let restoreItem = NSMenuItem(
                title: FoveaL10n.tr("align.restore_saved_tooltip", default: "恢复上次保存的排列"),
                action: #selector(handleRestoreSavedMenuItem),
                keyEquivalent: ""
            )
            restoreItem.target = self
            menu.addItem(restoreItem)

            foveaApplyMenuTypography(to: [
                FoveaMenuRowStyle(item: resetItem, primary: resetItem.title),
                FoveaMenuRowStyle(item: restoreItem, primary: restoreItem.title)
            ])
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: revertButton.bounds.height + 4), in: revertButton)
        } else if canResetState {
            actions.onReset()
        } else if canRestoreSavedState {
            actions.onRestoreSaved()
        }
    }

    @objc private func handleResetMenuItem() {
        actions.onReset()
    }

    @objc private func handleRestoreSavedMenuItem() {
        actions.onRestoreSaved()
    }

    private func layoutGlassLayers() {
        foveaWithoutImplicitLayerActions {
            ambientWashLayer.frame = effectView.bounds
            topSpecularLayer.frame = CGRect(
                x: 16,
                y: effectView.bounds.height - 1.25,
                width: max(0, effectView.bounds.width - 32),
                height: 1.0
            )
        }
    }

    private func updateGlassBorder() {
        guard let root = contentView else { return }
        root.effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = root.foveaIsDarkAppearance
            foveaWithoutImplicitLayerActions {
                self.effectView.layer?.borderColor = (isDark ? NSColor.white : NSColor.black)
                    .withAlphaComponent(isDark ? 0.20 : 0.11).cgColor

                let specularPeak = NSColor.white.withAlphaComponent(isDark ? 0.28 : 0.62).cgColor
                let specularEdge = NSColor.clear.cgColor
                self.topSpecularLayer.colors = [
                    specularEdge,
                    specularPeak,
                    specularPeak,
                    specularPeak,
                    specularEdge
                ]
                self.ambientWashLayer.colors = [
                    NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.11 : 0.06).cgColor,
                    NSColor.clear.cgColor
                ]
                self.seamIconTile.layer?.backgroundColor = NSColor.controlAccentColor
                    .withAlphaComponent(isDark ? 0.22 : 0.14).cgColor
                self.seamIconTile.layer?.borderColor = NSColor.controlAccentColor
                    .withAlphaComponent(isDark ? 0.44 : 0.28).cgColor
                self.seamIconView.contentTintColor = isDark
                    ? (NSColor.controlAccentColor.blended(withFraction: 0.35, of: .white) ?? .controlAccentColor)
                    : .controlAccentColor
            }
        }
    }

    private func handleSeamSelected(index idx: Int) {
        guard idx >= 0, idx < seamIDs.count else { return }
        actions.onSelectSeam(seamIDs[idx])
    }
}

@MainActor
private final class PillAppearanceRootView: NSView {
    var onAppearanceChanged: (() -> Void)?
    var onLayout: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override var focusRingType: NSFocusRingType {
        get { .none }
        set {}
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}
