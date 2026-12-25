import AppKit
import CoreGraphics
import QuartzCore
import FoveaCore

@MainActor
final class OSDHUDController {
    private static let sliderHUDSize = NSSize(width: 304, height: 68)
    private static let toastHUDSize = NSSize(width: 288, height: 56)

    private let panel: NSPanel
    private let hudView: OSDHUDContentView
    nonisolated(unsafe) private var dismissTimer: Timer?
    nonisolated(unsafe) private var notificationToken: NSObjectProtocol?
    private let settings: AppSettings
    private let notificationCenter: NotificationCenter
    private var visibilityGeneration: UInt64 = 0
    private var isFadingOut = false
    private var isHovering = false
    private var lastEvent: OSDEvent?

    init(settings: AppSettings? = nil, notificationCenter: NotificationCenter = .default) {
        self.settings = settings ?? .shared
        self.notificationCenter = notificationCenter

        let size = Self.sliderHUDSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary
        ]

        let hudView = OSDHUDContentView(settings: self.settings, frame: NSRect(origin: .zero, size: size))
        panel.contentView = hudView

        self.panel = panel
        self.hudView = hudView

        hudView.onHoverChanged = { [weak self] hovering in
            self?.handleHoverChanged(hovering)
        }
        hudView.onInteractiveDrag = { [weak self] ratio in
            self?.handleInteractiveDrag(ratio: ratio)
        }
        hudView.onScrollDelta = { [weak self] delta in
            self?.handleScrollDelta(delta)
        }

        startObserving()
    }

    deinit {
        dismissTimer?.invalidate()
        if let token = notificationToken {
            notificationCenter.removeObserver(token)
        }
    }

    func tearDown() {
        visibilityGeneration &+= 1
        isFadingOut = false
        dismissTimer?.invalidate()
        dismissTimer = nil
        if let token = notificationToken {
            notificationCenter.removeObserver(token)
            notificationToken = nil
        }
        panel.orderOut(nil)
        panel.alphaValue = 1.0
    }

    private func startObserving() {
        notificationToken = notificationCenter.addObserver(
            forName: .foveaOSDShouldShow,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let event = DisplayNotifications.osdEvent(from: notification) else { return }
            MainActor.assumeIsolated {
                guard let self, self.settings.showOSD else { return }
                self.show(event: event)
            }
        }
    }

    func show(event: OSDEvent) {
        lastEvent = event
        visibilityGeneration &+= 1
        let expectedGeneration = visibilityGeneration

        let wasVisible = panel.isVisible && !isFadingOut && panel.alphaValue >= 0.95
        let isSliderMode = hudView.update(with: event, animatedBar: wasVisible)
        let targetSize = isSliderMode ? Self.sliderHUDSize : Self.toastHUDSize
        if abs(panel.frame.width - targetSize.width) > 0.5 || abs(panel.frame.height - targetSize.height) > 0.5 {
            panel.setContentSize(targetSize)
            hudView.frame = NSRect(origin: .zero, size: targetSize)
        }
        let targetOrigin = computedOrigin(for: event.displayID, size: targetSize)

        dismissTimer?.invalidate()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !panel.isVisible || panel.alphaValue < 0.99 || isFadingOut {
            let needsFreshEntrance = !panel.isVisible
            isFadingOut = false
            if reduceMotion {
                panel.setFrameOrigin(targetOrigin)
                panel.alphaValue = 1.0
                panel.orderFrontRegardless()
            } else {
                if needsFreshEntrance {
                    panel.alphaValue = 0.0
                    panel.setFrameOrigin(NSPoint(x: targetOrigin.x, y: targetOrigin.y - 8))
                    panel.orderFrontRegardless()
                }
                let targetFrame = NSRect(origin: targetOrigin, size: targetSize)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = needsFreshEntrance ? 0.16 : 0.10
                    ctx.timingFunction = FoveaMotion.silkyDeceleration
                    panel.animator().alphaValue = 1.0
                    panel.animator().setFrame(targetFrame, display: true)
                }
            }
        } else {
            panel.setFrameOrigin(targetOrigin)
        }

        if !isHovering {
            scheduleDismiss(expectedGeneration: expectedGeneration, delay: isSliderMode ? 1.55 : 1.75)
        }
    }

    private func scheduleDismiss(expectedGeneration: UInt64, delay: TimeInterval) {
        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.fadeOut(expectedGeneration: expectedGeneration)
            }
        }
    }

    private func handleHoverChanged(_ hovering: Bool) {
        isHovering = hovering
        if hovering {
            dismissTimer?.invalidate()
            if isFadingOut {
                isFadingOut = false
                panel.alphaValue = 1.0
            }
        } else if panel.isVisible {
            let gen = visibilityGeneration
            scheduleDismiss(expectedGeneration: gen, delay: 0.9)
        }
    }

    private func handleScrollDelta(_ deltaSteps: Double) {
        guard let event = lastEvent else { return }
        let nextRatio = min(1.0, max(0.0, event.value + deltaSteps * 0.04))
        handleInteractiveDrag(ratio: nextRatio)
    }

    private func handleInteractiveDrag(ratio: Double) {
        guard let event = lastEvent else { return }
        let clamped = min(1.0, max(0.0, ratio))
        let display = DisplayManager.shared.display(for: event.displayID)

        switch event.kind {
        case .brightness:
            let allDisplaysPrefix = FoveaL10n.tr("panel.brightness.all_displays", default: "全部显示器")
            if event.displayName.hasPrefix(allDisplaysPrefix) || event.displayName.hasPrefix("全部显示器") {
                let targets = DisplayManager.shared.displays
                guard !targets.isEmpty else { return }
                let targetDouble = clamped * 100.0
                if settings.matchBrightnessByLuminance {
                    CombinedBrightnessService.shared.applyCombinedBrightness(targetDouble, to: targets, smooth: false)
                } else {
                    let targetInt = Int(targetDouble.rounded())
                    for item in targets {
                        BrightnessService.shared.setBrightness(targetInt, for: item)
                    }
                }
                let updated = OSDEvent(
                    kind: .brightness,
                    displayID: event.displayID,
                    displayName: event.displayName,
                    value: clamped,
                    isMuted: false,
                    subtitle: nil
                )
                lastEvent = updated
                _ = hudView.update(with: updated, animatedBar: false)
                return
            }
            guard let display else { return }
            let target = Int((clamped * Double(max(100, display.maxBrightness))).rounded())
            BrightnessService.shared.setBrightness(target, for: display)
            let updated = OSDEvent(
                kind: .brightness,
                displayID: display.displayID,
                displayName: display.name,
                value: Double(target) / Double(max(100, display.maxBrightness)),
                isMuted: false,
                subtitle: target > 100 ? "\(FoveaL10n.tr("panel.card.badge_boost", default: "超亮")) \(target)%" : nil
            )
            lastEvent = updated
            _ = hudView.update(with: updated, animatedBar: false)
        case .volume, .mute:
            guard let display else { return }
            let target = Int((clamped * 100.0).rounded())
            VolumeService.shared.setVolume(target, for: display)
            let updated = OSDEvent(
                kind: target == 0 ? .mute : .volume,
                displayID: display.displayID,
                displayName: display.name,
                value: Double(target) / 100.0,
                isMuted: target == 0
            )
            lastEvent = updated
            _ = hudView.update(with: updated, animatedBar: false)
        case .softwareDimming, .inputSource, .status:
            break
        }
    }

    private func fadeOut(expectedGeneration: UInt64) {
        guard visibilityGeneration == expectedGeneration else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isFadingOut = false
            panel.orderOut(nil)
            panel.alphaValue = 1.0
            return
        }
        isFadingOut = true
        let endFrame = NSRect(
            x: panel.frame.origin.x,
            y: panel.frame.origin.y - 5,
            width: panel.frame.width,
            height: panel.frame.height
        )
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(endFrame, display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.visibilityGeneration == expectedGeneration else { return }
                self.isFadingOut = false
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1.0
            }
        })
    }

    private func computedOrigin(for displayID: CGDirectDisplayID, size: NSSize) -> NSPoint {
        let targetScreen = NSScreen.screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        } ?? NSScreen.main ?? NSScreen.screens.first

        guard let screen = targetScreen else { return .zero }
        let fullFrame = screen.frame
        let visibleFrame = screen.visibleFrame
        let isFullScreenSpace = abs(visibleFrame.height - fullFrame.height) < 4
        return NSPoint(
            x: round(visibleFrame.midX - size.width * 0.5),
            y: isFullScreenSpace
                ? round(fullFrame.minY + max(96, fullFrame.height * 0.14))
                : round(visibleFrame.minY + max(86, visibleFrame.height * 0.115))
        )
    }
}

@MainActor
private final class OSDHUDContentView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onInteractiveDrag: ((Double) -> Void)?
    var onScrollDelta: ((Double) -> Void)?

    private let settings: AppSettings
    private let effectView = NSVisualEffectView()
    private let innerBorderLayer = CAShapeLayer()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let spatialBadge = FoveaBadgeView(text: "", style: .neutral, compact: true, isPill: true)
    private let valueLabel = NSTextField(labelWithString: "")
    private let nitsLabel = NSTextField(labelWithString: "")
    private let statusBadge = FoveaBadgeView(text: "", style: .accent, isPill: true)
    private let progressBar = OSDProgressPillBarView()
    private let rightColumn = NSStackView()
    private var hoverTrackingArea: NSTrackingArea?
    private var isDragging = false
    private var isBarInteractive = true
    private var currentIconTint: NSColor = .labelColor
    private var isIconNeutral = true
    private var currentCornerRadius: CGFloat = 20

    init(settings: AppSettings, frame frameRect: NSRect) {
        self.settings = settings
        super.init(frame: frameRect)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        updateInnerBorderPath()
    }

    private func updateInnerBorderPath() {
        let bounds = effectView.bounds
        guard bounds.width > 2, bounds.height > 2 else { return }
        let insetRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        foveaWithoutImplicitLayerActions {
            innerBorderLayer.frame = bounds
            innerBorderLayer.path = CGPath(
                roundedRect: insetRect,
                cornerWidth: currentCornerRadius - 0.5,
                cornerHeight: currentCornerRadius - 0.5,
                transform: nil
            )
            innerBorderLayer.zPosition = 999
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        progressBar.isHovered = isBarInteractive
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        if !isDragging {
            progressBar.isHovered = false
            onHoverChanged?(false)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isBarInteractive else { return }
        isDragging = true
        progressBar.isHovered = true
        onHoverChanged?(true)
        emitDragRatio(for: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, isBarInteractive else { return }
        emitDragRatio(for: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if !inside {
            progressBar.isHovered = false
            onHoverChanged?(false)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard isBarInteractive else { return }
        let dy = event.scrollingDeltaY
        guard abs(dy) > 0.1 else { return }
        let normalized = event.hasPreciseScrollingDeltas ? (dy / 16.0) : (dy > 0 ? 1.0 : -1.0)
        onScrollDelta?(normalized)
    }

    private func emitDragRatio(for event: NSEvent) {
        let localInBar = progressBar.convert(event.locationInWindow, from: nil)
        guard progressBar.bounds.width > 4 else { return }
        let ratio = Double(localInBar.x / progressBar.bounds.width)
        onInteractiveDrag?(min(1.0, max(0.0, ratio)))
    }

    private func configure() {
        wantsLayer = true

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.maskImage = foveaContinuousRoundedMaskImage(cornerRadius: currentCornerRadius)
        effectView.wantsLayer = true
        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)

        innerBorderLayer.fillColor = nil
        innerBorderLayer.lineWidth = 0.5
        effectView.layer?.addSublayer(innerBorderLayer)

        iconView.wantsLayer = true
        iconView.imageScaling = .scaleNone
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 26),
            iconView.heightAnchor.constraint(equalToConstant: 26)
        ])

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        spatialBadge.isHidden = true

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        valueLabel.textColor = .labelColor
        valueLabel.alignment = .right
        valueLabel.maximumNumberOfLines = 1
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        nitsLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        nitsLabel.textColor = .secondaryLabelColor
        nitsLabel.alignment = .right
        nitsLabel.maximumNumberOfLines = 1
        nitsLabel.isHidden = true
        nitsLabel.setContentHuggingPriority(.required, for: .horizontal)
        nitsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        statusBadge.isHidden = true

        let leadingInfo = NSStackView(views: [titleLabel, spatialBadge])
        leadingInfo.orientation = .horizontal
        leadingInfo.alignment = .centerY
        leadingInfo.spacing = 5
        leadingInfo.detachesHiddenViews = true

        let trailingInfo = NSStackView(views: [valueLabel, nitsLabel, statusBadge])
        trailingInfo.orientation = .horizontal
        trailingInfo.alignment = .firstBaseline
        trailingInfo.spacing = 4
        trailingInfo.detachesHiddenViews = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)

        let topRow = NSStackView(views: [leadingInfo, spacer, trailingInfo])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = FoveaSpace.x2
        topRow.translatesAutoresizingMaskIntoConstraints = false

        progressBar.translatesAutoresizingMaskIntoConstraints = false

        rightColumn.orientation = .vertical
        rightColumn.alignment = .leading
        rightColumn.spacing = 8
        rightColumn.detachesHiddenViews = true
        rightColumn.translatesAutoresizingMaskIntoConstraints = false
        rightColumn.addArrangedSubview(topRow)
        rightColumn.addArrangedSubview(progressBar)
        topRow.widthAnchor.constraint(equalTo: rightColumn.widthAnchor).isActive = true
        progressBar.widthAnchor.constraint(equalTo: rightColumn.widthAnchor).isActive = true

        let rootRow = NSStackView(views: [iconView, rightColumn])
        rootRow.orientation = .horizontal
        rootRow.alignment = .centerY
        rootRow.spacing = 12
        rootRow.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(rootRow)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            progressBar.heightAnchor.constraint(equalToConstant: 6),

            rootRow.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 16),
            rootRow.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -18),
            rootRow.centerYAnchor.constraint(equalTo: effectView.centerYAnchor)
        ])

        updateSurfaceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurfaceColors()
    }

    private func updateSurfaceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            foveaWithoutImplicitLayerActions {
                self.effectView.maskImage = foveaContinuousRoundedMaskImage(cornerRadius: self.currentCornerRadius)
                self.innerBorderLayer.strokeColor = (isDark ? NSColor.white : NSColor.black)
                    .withAlphaComponent(highContrast ? (isDark ? 0.30 : 0.22) : (isDark ? 0.16 : 0.08)).cgColor
                self.effectView.layer?.backgroundColor = reduceTransparency
                    ? NSColor.windowBackgroundColor.cgColor
                    : nil

                if self.isIconNeutral {
                    self.iconView.contentTintColor = .labelColor
                } else {
                    self.iconView.contentTintColor = isDark
                        ? (self.currentIconTint.blended(withFraction: 0.24, of: .white) ?? self.currentIconTint)
                        : self.currentIconTint
                }
            }
            self.updateInnerBorderPath()
        }
    }

    private func applySunRotation(level: Double?, animated: Bool) {
        guard let iconLayer = iconView.layer else { return }
        let angle: CGFloat = level.map { CGFloat($0) * (.pi * 0.5) } ?? 0
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let bounds = iconView.bounds
        let cx = bounds.midX
        let cy = bounds.midY
        var transform = CATransform3DIdentity
        transform = CATransform3DTranslate(transform, cx, cy, 0)
        transform = CATransform3DRotate(transform, -angle, 0, 0, 1)
        transform = CATransform3DTranslate(transform, -cx, -cy, 0)

        CATransaction.begin()
        CATransaction.setDisableActions(!animated || reduceMotion)
        if animated && !reduceMotion {
            CATransaction.setAnimationDuration(0.14)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        }
        iconLayer.transform = transform
        CATransaction.commit()
    }

    private func resolveAccent(_ accent: OSDEvent.Accent?) -> (color: NSColor, badge: FoveaBadgeView.Style, neutral: Bool) {
        switch accent {
        case .orange:
            return (.systemOrange, .orange, false)
        case .indigo:
            return (.systemIndigo, .indigo, false)
        case .teal:
            return (.systemTeal, .teal, false)
        case .green:
            return (.systemGreen, .green, false)
        case .neutral:
            return (.secondaryLabelColor, .neutral, true)
        case .accent, .none:
            return (.controlAccentColor, .accent, false)
        }
    }

    /// Returns `true` when the HUD should use fixed slider size, `false` for fixed toast size.
    @discardableResult
    func update(with event: OSDEvent, animatedBar: Bool) -> Bool {
        let matchedDisplay = DisplayManager.shared.display(for: event.displayID)
        let isSingleDisplayEvent = (matchedDisplay != nil && event.displayName == matchedDisplay?.name)

        if isSingleDisplayEvent, let tag = matchedDisplay?.spatialTag, !tag.isEmpty {
            spatialBadge.set(text: tag, style: .neutral)
            spatialBadge.isHidden = false
        } else {
            spatialBadge.isHidden = true
        }

        let symbolName: String
        var primaryValue = ""
        var nitsText: String? = nil
        var showStatusPill = false
        var showProgressBar = true
        var sunRotationLevel: Double? = nil

        switch event.kind {
        case .brightness:
            let boostPrefix = FoveaL10n.tr("panel.card.badge_boost", default: "超亮")
            let isBoost = (event.subtitle?.hasPrefix(boostPrefix) == true) || (event.subtitle?.hasPrefix("超亮") == true)
            let isInfoToast = (event.subtitle == "")
            if isInfoToast {
                symbolName = event.symbolName ?? "info.circle.fill"
                currentIconTint = .controlAccentColor
                isIconNeutral = false
            } else {
                symbolName = event.value <= 0.01 ? "sun.min" : "sun.max.fill"
                currentIconTint = isBoost ? .systemOrange : .labelColor
                isIconNeutral = !isBoost
                sunRotationLevel = event.value
            }
            isBarInteractive = !isInfoToast
            showProgressBar = !isInfoToast

            let pct = Int((event.value * 100.0).rounded())
            if isInfoToast {
                primaryValue = ""
            } else if let subtitle = event.subtitle, subtitle.contains("%") {
                primaryValue = subtitle
            } else {
                primaryValue = "\(pct)%"
            }

            if !isInfoToast {
                let effectiveNits: Double?
                if isSingleDisplayEvent, let display = matchedDisplay {
                    effectiveNits = settings.effectiveMaxNits(for: display)?.nits
                } else if event.displayName.hasPrefix(FoveaL10n.tr("panel.brightness.all_displays", default: "全部显示器")) || event.displayName.hasPrefix("全部显示器") {
                    effectiveNits = CombinedBrightnessService.shared.referenceMaxNits(for: DisplayManager.shared.displays)
                } else {
                    effectiveNits = nil
                }

                if let maxNits = effectiveNits {
                    let effectivePct: Double
                    if isBoost, let display = matchedDisplay {
                        effectivePct = event.value * Double(max(100, display.maxBrightness))
                    } else {
                        effectivePct = event.value * 100.0
                    }
                    let est = Int(DisplayLuminanceService.estimatedCurrentNits(
                        brightnessPercent: effectivePct,
                        softwareDimmingFactor: 1.0,
                        effectiveMaxNits: maxNits
                    ).rounded())
                    nitsText = "\(est) nit"
                } else if let subtitle = event.subtitle, !subtitle.isEmpty, !subtitle.contains("%") {
                    nitsText = subtitle
                }
            }

            progressBar.barTheme = isBoost ? .boost : .brightness
            progressBar.isDimmed = false
            progressBar.setLevel(event.value, animated: animatedBar)

        case .softwareDimming:
            symbolName = event.symbolName ?? "moon.stars.fill"
            currentIconTint = .systemIndigo
            isIconNeutral = false
            isBarInteractive = false
            primaryValue = event.subtitle ?? "\(Int((event.value * 100).rounded()))%"
            progressBar.barTheme = .nightDimming
            progressBar.isDimmed = false
            progressBar.setLevel(event.value, animated: animatedBar)

        case .volume, .mute:
            isBarInteractive = true
            if event.isMuted {
                symbolName = "speaker.slash.fill"
                currentIconTint = .secondaryLabelColor
                isIconNeutral = true
                primaryValue = event.subtitle ?? FoveaL10n.tr("hud.osd.muted", default: "已静音")
                progressBar.barTheme = .volume
                progressBar.isDimmed = true
                progressBar.setLevel(0, animated: animatedBar)
            } else {
                if event.value <= 0.01 {
                    symbolName = "speaker.fill"
                } else if event.value < 0.34 {
                    symbolName = "speaker.wave.1.fill"
                } else if event.value < 0.67 {
                    symbolName = "speaker.wave.2.fill"
                } else {
                    symbolName = "speaker.wave.3.fill"
                }
                currentIconTint = .labelColor
                isIconNeutral = true
                primaryValue = event.subtitle ?? "\(Int((event.value * 100).rounded()))%"
                progressBar.barTheme = .volume
                progressBar.isDimmed = false
                progressBar.setLevel(event.value, animated: animatedBar)
            }

        case .inputSource:
            symbolName = event.symbolName ?? (event.isMuted ? "exclamationmark.triangle.fill" : "cable.connector")
            currentIconTint = event.isMuted ? .systemOrange : .controlAccentColor
            isIconNeutral = false
            isBarInteractive = false
            showProgressBar = false
            showStatusPill = true
            let badgeText = event.subtitle ?? FoveaL10n.tr("hud.osd.switch_input", default: "切换信号源")
            statusBadge.set(text: badgeText, style: event.isMuted ? .orange : .accent)

        case .status:
            let resolved = resolveAccent(event.accent)
            symbolName = event.symbolName ?? "sparkles"
            currentIconTint = resolved.color
            isIconNeutral = resolved.neutral
            isBarInteractive = false
            showProgressBar = false
            if let badgeText = event.subtitle, !badgeText.isEmpty {
                showStatusPill = true
                statusBadge.set(text: badgeText, style: resolved.badge)
            }
        }

        currentCornerRadius = showProgressBar ? 20 : 18
        iconView.image = foveaCenteredSymbolImage(symbolName, pointSize: 21, weight: .medium, boxSize: 26)
        titleLabel.stringValue = event.displayName

        valueLabel.stringValue = primaryValue
        valueLabel.isHidden = primaryValue.isEmpty || showStatusPill

        if let nitsText, !showStatusPill {
            nitsLabel.stringValue = "· \(nitsText)"
            nitsLabel.isHidden = false
        } else {
            nitsLabel.isHidden = true
        }

        statusBadge.isHidden = !showStatusPill
        progressBar.isHidden = !showProgressBar
        updateSurfaceColors()
        applySunRotation(level: sunRotationLevel, animated: animatedBar)
        return showProgressBar
    }
}

@MainActor
private final class OSDProgressPillBarView: NSView {
    enum BarTheme {
        case brightness
        case boost
        case nightDimming
        case volume
    }

    private let fillLayer = CALayer()
    private var currentLevel: Double = 0.5

    var isDimmed: Bool = false {
        didSet { updateColors(); needsDisplay = true }
    }

    var barTheme: BarTheme = .brightness {
        didSet { updateColors() }
    }

    var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered {
                updateColors()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        fillLayer.cornerRadius = 3
        fillLayer.cornerCurve = .continuous
        fillLayer.masksToBounds = true
        layer?.addSublayer(fillLayer)

        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setLevel(_ level: Double, animated: Bool) {
        let clamped = min(1.0, max(0.0, level))
        currentLevel = clamped
        layoutFillLayer(animated: animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    override func layout() {
        super.layout()
        let radius = bounds.height * 0.5
        layer?.cornerRadius = radius
        fillLayer.cornerRadius = radius
        layoutFillLayer(animated: false)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = foveaIsDarkAppearance
        let tickColor = (isDark ? NSColor.white : NSColor.black)
            .withAlphaComponent(isDark ? 0.11 : 0.08)
        tickColor.setFill()
        for frac in [0.25, 0.5, 0.75] {
            let x = round(bounds.width * CGFloat(frac))
            NSRect(x: x - 0.5, y: 1, width: 1, height: max(1, bounds.height - 2)).fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
        needsDisplay = true
    }

    private func layoutFillLayer(animated: Bool) {
        let fillW: CGFloat
        if isDimmed || currentLevel <= 0.004 {
            fillW = 0
        } else {
            fillW = max(bounds.height, bounds.width * CGFloat(currentLevel))
        }
        let clampedW = min(bounds.width, fillW)
        let targetFrame = NSRect(x: 0, y: 0, width: clampedW, height: bounds.height)

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(0.09)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        }
        fillLayer.frame = targetFrame
        CATransaction.commit()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            foveaWithoutImplicitLayerActions {
                self.layer?.backgroundColor = (isDark ? NSColor.white : NSColor.black)
                    .withAlphaComponent(isDark ? (self.isHovered ? 0.20 : 0.14) : (self.isHovered ? 0.14 : 0.10)).cgColor

                if self.isDimmed {
                    self.fillLayer.backgroundColor = NSColor.clear.cgColor
                    return
                }

                let fillColor: NSColor
                switch self.barTheme {
                case .brightness, .volume:
                    fillColor = isDark
                        ? NSColor.white.withAlphaComponent(self.isHovered ? 0.98 : 0.92)
                        : NSColor.black.withAlphaComponent(self.isHovered ? 0.85 : 0.76)
                case .boost:
                    fillColor = NSColor.systemOrange.withAlphaComponent(isDark ? 0.94 : 0.90)
                case .nightDimming:
                    fillColor = NSColor.systemIndigo.withAlphaComponent(isDark ? 0.92 : 0.88)
                }
                self.fillLayer.backgroundColor = fillColor.cgColor
            }
        }
    }
}
