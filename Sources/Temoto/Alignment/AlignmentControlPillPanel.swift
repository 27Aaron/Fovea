import AppKit
import CoreGraphics
import TemotoCore

@MainActor
struct AlignmentControlPillActions {
    var onSelectSeam: (String) -> Void
    var onQuickAlign: (QuickAlignMode) -> Void
    var onSwapSides: () -> Void
    var onReset: () -> Void
    var onFinish: () -> Void
}

@MainActor
final class AlignmentControlPillPanel: NSPanel {
    private let actions: AlignmentControlPillActions
    private let effectView = NSVisualEffectView()

    private let seamIconView = NSImageView()
    private let seamTitleLabel = NSTextField(labelWithString: "")
    private let seamPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let hintLabel = NSTextField(labelWithString: "拖动蓝边或按方向键微调 · ⌥ 精细/禁用吸附")

    private let leadingButton = TemotoActionPillButton(title: "顶对齐", symbolName: "align.vertical.top")
    private let centerButton = TemotoActionPillButton(title: "居中", symbolName: "align.vertical.center")
    private let trailingButton = TemotoActionPillButton(title: "底对齐", symbolName: "align.vertical.bottom")
    private let swapButton = TemotoActionPillButton(title: "互换位置", symbolName: "arrow.left.arrow.right")
    private let resetButton = TemotoActionPillButton(title: "还原", symbolName: "arrow.uturn.backward")
    private let doneButton = TemotoActionPillButton(title: "完成", symbolName: "checkmark")

    private var seamIDs: [String] = []
    private var rootStack = NSStackView()

    init(actions: AlignmentControlPillActions) {
        self.actions = actions
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 84),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 2)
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
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func update(
        seams: [DisplaySeam],
        activeSeam: DisplaySeam?,
        displays: [AlignedDisplaySnapshot],
        canReset: Bool
    ) {
        let nameByID = Dictionary(uniqueKeysWithValues: displays.map { ($0.displayID, $0.name) })

        if let activeSeam {
            let nameA = nameByID[activeSeam.displayA] ?? "显示器 \(activeSeam.displayA)"
            let nameB = nameByID[activeSeam.displayB] ?? "显示器 \(activeSeam.displayB)"
            let arrow = activeSeam.isVerticalSeam ? "↔" : "↕"
            seamTitleLabel.stringValue = "\(nameA) \(arrow) \(nameB)"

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
            leadingButton.isEnabled = false
            centerButton.isEnabled = false
            trailingButton.isEnabled = false
            swapButton.isEnabled = false
        }

        resetButton.isEnabled = canReset

        seamIDs = seams.map(\.id)
        if seams.count > 1 {
            let menu = NSMenu()
            for (idx, seam) in seams.enumerated() {
                let nA = nameByID[seam.displayA] ?? "#\(seam.displayA)"
                let nB = nameByID[seam.displayB] ?? "#\(seam.displayB)"
                let arrow = seam.isVerticalSeam ? "↔" : "↕"
                let item = NSMenuItem(title: "接缝 \(idx + 1): \(nA) \(arrow) \(nB)", action: nil, keyEquivalent: "")
                item.tag = idx
                if seam.id == activeSeam?.id {
                    item.state = .on
                }
                menu.addItem(item)
            }
            seamPopUp.menu = menu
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
        let size = frame.size
        let bottomInset: CGFloat = bottomEdgeHasSeam ? 54 : 38
        let origin = NSPoint(
            x: round(screenRect.midX - size.width * 0.5),
            y: round(screenRect.minY + bottomInset)
        )
        setFrameOrigin(origin)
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
        effectView.layer?.cornerRadius = 18
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.borderWidth = 1.0
        effectView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(effectView)

        seamIconView.contentTintColor = .controlAccentColor
        seamIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            seamIconView.widthAnchor.constraint(equalToConstant: 16),
            seamIconView.heightAnchor.constraint(equalToConstant: 16)
        ])

        seamTitleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        seamTitleLabel.textColor = .labelColor
        seamTitleLabel.lineBreakMode = .byTruncatingTail
        seamTitleLabel.maximumNumberOfLines = 1

        seamPopUp.controlSize = .small
        seamPopUp.font = .systemFont(ofSize: 11, weight: .medium)
        seamPopUp.target = self
        seamPopUp.action = #selector(handleSeamSelected)
        seamPopUp.isHidden = true

        hintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 12).isActive = true

        let topRow = NSStackView(views: [seamIconView, seamTitleLabel, seamPopUp, spacer, hintLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 8

        leadingButton.onClick = { [weak self] in self?.actions.onQuickAlign(.leading) }
        centerButton.onClick = { [weak self] in self?.actions.onQuickAlign(.center) }
        trailingButton.onClick = { [weak self] in self?.actions.onQuickAlign(.trailing) }
        swapButton.onClick = { [weak self] in self?.actions.onSwapSides() }
        resetButton.onClick = { [weak self] in self?.actions.onReset() }

        doneButton.configure(title: "完成", symbolName: "checkmark", active: true, accent: .controlAccentColor)
        doneButton.onClick = { [weak self] in self?.actions.onFinish() }

        let vDivider = NSView()
        vDivider.wantsLayer = true
        vDivider.layer?.backgroundColor = NSColor.separatorColor.cgColor
        vDivider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            vDivider.widthAnchor.constraint(equalToConstant: 1),
            vDivider.heightAnchor.constraint(equalToConstant: 18)
        ])

        let buttonRow = NSStackView(views: [
            leadingButton,
            centerButton,
            trailingButton,
            vDivider,
            swapButton,
            resetButton,
            doneButton
        ])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 7

        rootStack = NSStackView(views: [topRow, buttonRow])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 9
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            effectView.topAnchor.constraint(equalTo: root.topAnchor),
            effectView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 16),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -16),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 12),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -12),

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
        setFrame(
            NSRect(x: round(midX - targetSize.width * 0.5), y: minY, width: targetSize.width, height: targetSize.height),
            display: true
        )
    }

    private func updateGlassBorder() {
        guard let root = contentView else { return }
        root.effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = root.temotoIsDarkAppearance
            self.effectView.layer?.borderColor = (isDark ? NSColor.white : NSColor.black)
                .withAlphaComponent(isDark ? 0.18 : 0.12).cgColor
        }
    }

    @objc private func handleSeamSelected() {
        let idx = seamPopUp.selectedTag()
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
