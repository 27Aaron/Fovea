import AppKit
import CoreGraphics
import TemotoCore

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

    private let seamIconView = NSImageView()
    private let seamTitleLabel = NSTextField(labelWithString: "")
    private let seamPopUp = TemotoPopUpButton(monospacedDigits: false, expandsToFill: false)
    private let sizeButton = TemotoActionPillButton(title: "", symbolName: "ruler", style: .inline)
    private let hintLabel = NSTextField(labelWithString: "拖蓝边/方向键微调 · Tab 切缝 · 1/2/3 对齐 · 空格隐藏 · ⌘Z 撤销")

    private let leadingButton = TemotoActionPillButton(title: "顶对齐", symbolName: "align.vertical.top")
    private let centerButton = TemotoActionPillButton(title: "居中", symbolName: "align.vertical.center")
    private let trailingButton = TemotoActionPillButton(title: "底对齐", symbolName: "align.vertical.bottom")
    private let swapButton = TemotoActionPillButton(title: "互换位置", symbolName: "arrow.left.arrow.right")
    private let undoButton = TemotoIconButton(
        symbolName: "arrow.uturn.backward",
        accessibilityLabel: "撤销上一步",
        tooltip: "撤销上一步 (⌘Z)",
        pointSize: 11.5,
        weight: .medium,
        dimension: TemotoGestalt.actionButtonHeight
    )
    private let redoButton = TemotoIconButton(
        symbolName: "arrow.uturn.forward",
        accessibilityLabel: "重做",
        tooltip: "重做 (⇧⌘Z)",
        pointSize: 11.5,
        weight: .medium,
        dimension: TemotoGestalt.actionButtonHeight
    )
    private let restoreSavedButton = TemotoActionPillButton(title: "恢复已存", symbolName: "bookmark.fill")
    private let resetButton = TemotoActionPillButton(title: "还原", symbolName: "gobackward")
    private let doneButton = TemotoActionPillButton(title: "完成", symbolName: "checkmark")

    private var seamIDs: [String] = []
    private var rootStack = NSStackView()
    private var moveObserverToken: NSObjectProtocol?
    private var isProgrammaticallyMoving = false
    private(set) var hasUserMovedPanel = false

    init(actions: AlignmentControlPillActions) {
        self.actions = actions
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 84),
            styleMask: [.borderless, .nonactivatingPanel],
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
                guard let self, !self.isProgrammaticallyMoving else { return }
                self.hasUserMovedPanel = true
            }
        }
    }

    func tearDown() {
        if let token = moveObserverToken {
            NotificationCenter.default.removeObserver(token)
            moveObserverToken = nil
        }
        orderOut(nil)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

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
            let nameA = dispA?.displayTitleWithTag ?? "显示器 \(activeSeam.displayA)"
            let nameB = dispB?.displayTitleWithTag ?? "显示器 \(activeSeam.displayB)"
            let arrow = activeSeam.isVerticalSeam ? "↔" : "↕"
            seamTitleLabel.stringValue = "\(nameA) \(arrow) \(nameB)"

            if let dispA, let dispB {
                let sizeTitle = String(format: "%.1f\" %@ %.1f\"", dispA.diagonalInches, arrow, dispB.diagonalInches)
                sizeButton.configure(title: sizeTitle, symbolName: "ruler", active: false)
                sizeButton.toolTip = "点击微调这两块屏幕的物理对角线尺寸（英寸），立即校正毫米标尺"
                sizeButton.isHidden = false
            } else {
                sizeButton.isHidden = true
            }

            let iconName = activeSeam.isVerticalSeam ? "align.vertical.center" : "align.horizontal.center"
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            let img = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg)
            img?.isTemplate = true
            seamIconView.image = img

            if activeSeam.isVerticalSeam {
                leadingButton.configure(title: "顶对齐", symbolName: "align.vertical.top", active: false)
                centerButton.configure(title: "居中", symbolName: "align.vertical.center", active: false)
                trailingButton.configure(title: "底对齐", symbolName: "align.vertical.bottom", active: false)
                swapButton.configure(title: "互换位置", symbolName: "arrow.left.arrow.right", active: false)
            } else {
                leadingButton.configure(title: "左对齐", symbolName: "align.horizontal.left", active: false)
                centerButton.configure(title: "居中", symbolName: "align.horizontal.center", active: false)
                trailingButton.configure(title: "右对齐", symbolName: "align.horizontal.right", active: false)
                swapButton.configure(title: "互换位置", symbolName: "arrow.up.arrow.down", active: false)
            }

            leadingButton.isEnabled = true
            centerButton.isEnabled = true
            trailingButton.isEnabled = true
            swapButton.isEnabled = true
        } else {
            seamTitleLabel.stringValue = "屏幕对齐校准"
            sizeButton.isHidden = true
            leadingButton.isEnabled = false
            centerButton.isEnabled = false
            trailingButton.isEnabled = false
            swapButton.isEnabled = false
        }

        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
        restoreSavedButton.isHidden = !canRestoreSaved
        restoreSavedButton.isEnabled = canRestoreSaved
        resetButton.isEnabled = canReset
        hintLabel.stringValue = overlaysHidden
            ? "辅助层已暂时隐藏 · 再按空格键恢复显示"
            : "拖蓝边/方向键微调 · Tab 切缝 · 1/2/3 对齐 · 空格隐藏 · ⌘Z 撤销"

        seamIDs = seams.map(\.id)
        if seams.count > 1 {
            let menu = NSMenu()
            for (idx, seam) in seams.enumerated() {
                let nA = displayByID[seam.displayA]?.displayTitleWithTag ?? "#\(seam.displayA)"
                let nB = displayByID[seam.displayB]?.displayTitleWithTag ?? "#\(seam.displayB)"
                let arrow = seam.isVerticalSeam ? "↔" : "↕"
                let item = NSMenuItem(title: "接缝 \(idx + 1): \(nA) \(arrow) \(nB)", action: nil, keyEquivalent: "")
                item.tag = idx
                if seam.id == activeSeam?.id {
                    item.state = .on
                }
                menu.addItem(item)
            }
            seamPopUp.setMenu(menu)
            if let activeID = activeSeam?.id, let idx = seamIDs.firstIndex(of: activeID) {
                seamPopUp.selectItem(withTag: idx)
            }
            seamPopUp.isHidden = false
        } else {
            seamPopUp.isHidden = true
        }

        resizeToFitContent()
    }

    func positionAtBottomCenter(of screenRect: NSRect, bottomEdgeHasSeam: Bool) {
        resizeToFitContent()
        if hasUserMovedPanel {
            let isOnAnyScreen = NSScreen.screens.contains { $0.frame.intersects(frame.insetBy(dx: 16, dy: 16)) }
            if isOnAnyScreen {
                return
            }
            hasUserMovedPanel = false
        }
        let size = frame.size
        let bottomInset: CGFloat = bottomEdgeHasSeam ? 54 : 38
        let origin = NSPoint(
            x: round(screenRect.midX - size.width * 0.5),
            y: round(screenRect.minY + bottomInset)
        )
        isProgrammaticallyMoving = true
        setFrameOrigin(origin)
        isProgrammaticallyMoving = false
    }

    private func buildUI() {
        let root = PillAppearanceRootView(frame: NSRect(x: 0, y: 0, width: 520, height: 84))
        root.onAppearanceChanged = { [weak self] in
            self?.updateGlassBorder()
        }
        contentView = root

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.clipsToBounds = true
        effectView.layer?.cornerRadius = TemotoGestalt.panelRadius
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.borderWidth = TemotoGestalt.glassBorderWidth
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(effectView)

        seamIconView.contentTintColor = .controlAccentColor
        seamIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            seamIconView.widthAnchor.constraint(equalToConstant: TemotoSpace.x4),
            seamIconView.heightAnchor.constraint(equalToConstant: TemotoSpace.x4)
        ])

        seamTitleLabel.font = TemotoTypography.panelTitle
        seamTitleLabel.textColor = .labelColor
        seamTitleLabel.lineBreakMode = .byTruncatingTail
        seamTitleLabel.maximumNumberOfLines = 1

        seamPopUp.onSelectTag = { [weak self] idx in
            self?.handleSeamSelected(index: idx)
        }
        seamPopUp.isHidden = true

        sizeButton.onClick = { [weak self] in
            self?.actions.onCalibrateSizes()
        }
        sizeButton.isHidden = true

        hintLabel.font = TemotoTypography.caption
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: TemotoGestalt.groupGap).isActive = true

        let topRow = NSStackView(views: [seamIconView, seamTitleLabel, seamPopUp, sizeButton, spacer, hintLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = TemotoGestalt.siblingGap
        topRow.detachesHiddenViews = true

        leadingButton.onClick = { [weak self] in self?.actions.onQuickAlign(.leading) }
        centerButton.onClick = { [weak self] in self?.actions.onQuickAlign(.center) }
        trailingButton.onClick = { [weak self] in self?.actions.onQuickAlign(.trailing) }
        swapButton.onClick = { [weak self] in self?.actions.onSwapSides() }
        undoButton.target = self
        undoButton.action = #selector(handleUndo)
        redoButton.target = self
        redoButton.action = #selector(handleRedo)
        restoreSavedButton.toolTip = "一键恢复该多屏组合上次保存的校准排列"
        restoreSavedButton.onClick = { [weak self] in self?.actions.onRestoreSaved() }
        restoreSavedButton.isHidden = true
        resetButton.toolTip = "还原到本次校准前的初始排列"
        resetButton.onClick = { [weak self] in self?.actions.onReset() }

        doneButton.configure(title: "完成", symbolName: "checkmark", active: true, accent: .controlAccentColor)
        doneButton.onClick = { [weak self] in self?.actions.onFinish() }

        let vDivider = TemotoSeparatorView(
            thickness: 0.5,
            alpha: 0.14,
            horizontal: false,
            length: TemotoSpace.x5
        )
        let historyDivider = TemotoSeparatorView(
            thickness: 0.5,
            alpha: 0.14,
            horizontal: false,
            length: TemotoSpace.x5
        )

        let buttonRow = NSStackView(views: [
            leadingButton,
            centerButton,
            trailingButton,
            vDivider,
            swapButton,
            historyDivider,
            undoButton,
            redoButton,
            restoreSavedButton,
            resetButton,
            doneButton
        ])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = TemotoGestalt.siblingGap
        buttonRow.detachesHiddenViews = true

        rootStack = NSStackView(views: [topRow, buttonRow])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = TemotoGestalt.siblingGap
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            effectView.topAnchor.constraint(equalTo: root.topAnchor),
            effectView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: TemotoSpace.x4),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -TemotoSpace.x4),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: TemotoSpace.x3),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -TemotoSpace.x3),

            topRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        ])

        updateGlassBorder()
    }

    private func resizeToFitContent() {
        contentView?.layoutSubtreeIfNeeded()
        let fitting = rootStack.fittingSize
        let targetSize = NSSize(
            width: max(480, ceil(fitting.width) + 32),
            height: max(76, ceil(fitting.height) + 24)
        )
        guard abs(targetSize.width - frame.width) > 1 || abs(targetSize.height - frame.height) > 1 else {
            return
        }
        let midX = frame.midX
        let minY = frame.minY
        isProgrammaticallyMoving = true
        setFrame(
            NSRect(x: round(midX - targetSize.width * 0.5), y: minY, width: targetSize.width, height: targetSize.height),
            display: true
        )
        isProgrammaticallyMoving = false
    }

    @objc private func handleUndo() {
        actions.onUndo()
    }

    @objc private func handleRedo() {
        actions.onRedo()
    }

    private func updateGlassBorder() {
        guard let root = contentView else { return }
        root.effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = root.temotoIsDarkAppearance
            temotoWithoutImplicitLayerActions {
                self.effectView.layer?.borderColor = TemotoColor.glassBorder(isDark: isDark)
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}
