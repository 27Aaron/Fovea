import AppKit
import CoreGraphics
import FoveaCore

@MainActor
final class OSDHUDController {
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

        let size = NSSize(width: 248, height: 72)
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

        let hudView = OSDHUDContentView(frame: NSRect(origin: .zero, size: size))
        panel.contentView = hudView

        self.panel = panel
        self.hudView = hudView

        hudView.onHoverChanged = { [weak self] hovering in
            self?.handleHoverChanged(hovering)
        }
        hudView.onInteractiveDrag = { [weak self] ratio in
            self?.handleInteractiveDrag(ratio: ratio)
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
        let desiredWidth = hudView.update(with: event)
        if abs(panel.frame.width - desiredWidth) > 1 {
            let newSize = NSSize(width: desiredWidth, height: panel.frame.height)
            panel.setContentSize(newSize)
            hudView.frame = NSRect(origin: .zero, size: newSize)
        }
        positionPanel(for: event.displayID)

        dismissTimer?.invalidate()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !panel.isVisible || panel.alphaValue < 0.99 || isFadingOut {
            isFadingOut = false
            if reduceMotion {
                panel.alphaValue = 1.0
                panel.orderFrontRegardless()
            } else {
                if !panel.isVisible {
                    panel.alphaValue = 0
                    panel.orderFrontRegardless()
                }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1.0
                }
            }
        }

        if !isHovering {
            scheduleDismiss(expectedGeneration: expectedGeneration, delay: 1.35)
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

    private func handleInteractiveDrag(ratio: Double) {
        guard let event = lastEvent else { return }
        let clamped = min(1.0, max(0.0, ratio))
        let display = DisplayManager.shared.display(for: event.displayID)

        switch event.kind {
        case .brightness:
            guard let display else { return }
            let target = Int((clamped * Double(max(100, display.maxBrightness))).rounded())
            BrightnessService.shared.setBrightness(target, for: display)
            let updated = OSDEvent(
                kind: .brightness,
                displayID: display.displayID,
                displayName: display.name,
                value: Double(target) / Double(max(100, display.maxBrightness)),
                isMuted: false,
                subtitle: target > 100 ? "超亮 \(target)%" : nil
            )
            lastEvent = updated
            _ = hudView.update(with: updated)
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
            _ = hudView.update(with: updated)
        case .softwareDimming, .inputSource:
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
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.30
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.visibilityGeneration == expectedGeneration else { return }
                self.isFadingOut = false
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1.0
            }
        })
    }

    private func positionPanel(for displayID: CGDirectDisplayID) {
        let targetScreen = NSScreen.screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        } ?? NSScreen.main ?? NSScreen.screens.first

        guard let screen = targetScreen else { return }
        let fullFrame = screen.frame
        let visibleFrame = screen.visibleFrame
        let isFullScreenSpace = abs(visibleFrame.height - fullFrame.height) < 4
        let size = panel.frame.size
        let origin = NSPoint(
            x: round(visibleFrame.midX - size.width * 0.5),
            y: isFullScreenSpace
                ? round(fullFrame.minY + max(96, fullFrame.height * 0.14))
                : round(visibleFrame.minY + max(84, visibleFrame.height * 0.11))
        )
        panel.setFrameOrigin(origin)
    }
}

@MainActor
private final class OSDHUDContentView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onInteractiveDrag: ((Double) -> Void)?

    private let effectView = NSVisualEffectView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let segmentBar = OSDSegmentBarView()
    private var hoverTrackingArea: NSTrackingArea?
    private var isDragging = false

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
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        if !isDragging {
            onHoverChanged?(false)
        }
    }

    override func mouseDown(with event: NSEvent) {
        isDragging = true
        onHoverChanged?(true)
        emitDragRatio(for: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        emitDragRatio(for: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if !inside {
            onHoverChanged?(false)
        }
    }

    private func emitDragRatio(for event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let barFrame = segmentBar.frame
        guard barFrame.width > 4 else { return }
        let ratio = Double((local.x - barFrame.minX) / barFrame.width)
        onInteractiveDrag?(min(1.0, max(0.0, ratio)))
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configure() {
        wantsLayer = true

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.clipsToBounds = true
        effectView.layer?.cornerRadius = FoveaGestalt.panelRadius
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.borderWidth = FoveaGestalt.glassBorderWidth
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        valueLabel.font = FoveaTypography.controlMono
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right
        valueLabel.maximumNumberOfLines = 1
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topRow = NSStackView(views: [iconView, titleLabel, valueLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = FoveaGestalt.siblingGap
        topRow.translatesAutoresizingMaskIntoConstraints = false

        segmentBar.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(topRow)
        effectView.addSubview(segmentBar)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconView.widthAnchor.constraint(equalToConstant: FoveaSpace.x5),
            iconView.heightAnchor.constraint(equalToConstant: FoveaSpace.x5),

            topRow.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: FoveaSpace.x4),
            topRow.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -FoveaSpace.x4),
            topRow.topAnchor.constraint(equalTo: effectView.topAnchor, constant: FoveaSpace.x4),

            segmentBar.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: FoveaSpace.x4),
            segmentBar.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -FoveaSpace.x4),
            segmentBar.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -FoveaSpace.x4),
            segmentBar.heightAnchor.constraint(equalToConstant: FoveaSpace.x2)
        ])

        updateBorderColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorderColor()
    }

    private func updateBorderColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            foveaWithoutImplicitLayerActions {
                self.effectView.layer?.borderColor = FoveaColor.glassBorder(isDark: isDark)
                self.effectView.layer?.backgroundColor = reduceTransparency
                    ? NSColor.windowBackgroundColor.cgColor
                    : nil
            }
        }
    }

    @discardableResult
    func update(with event: OSDEvent) -> CGFloat {
        let symbolName: String
        let tint: NSColor
        let detailText: String

        switch event.kind {
        case .brightness:
            symbolName = event.value <= 0.01 ? "sun.min" : "sun.max.fill"
            tint = .labelColor
            detailText = event.subtitle ?? "\(Int((event.value * 100).rounded()))%"
            segmentBar.accentTint = nil
            segmentBar.isDimmed = false
            segmentBar.level = event.value

        case .softwareDimming:
            symbolName = "moon.stars.fill"
            tint = .systemIndigo
            detailText = event.subtitle ?? "夜间 \(Int((event.value * 100).rounded()))%"
            segmentBar.accentTint = .systemIndigo
            segmentBar.isDimmed = false
            segmentBar.level = event.value

        case .volume, .mute:
            if event.isMuted {
                symbolName = "speaker.slash.fill"
                tint = .secondaryLabelColor
                detailText = event.subtitle ?? "已静音"
                segmentBar.accentTint = nil
                segmentBar.isDimmed = true
                segmentBar.level = 0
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
                tint = .labelColor
                detailText = event.subtitle ?? "\(Int((event.value * 100).rounded()))%"
                segmentBar.accentTint = nil
                segmentBar.isDimmed = false
                segmentBar.level = event.value
            }

        case .inputSource:
            symbolName = event.isMuted ? "exclamationmark.triangle.fill" : "cable.connector"
            tint = event.isMuted ? .systemOrange : .controlAccentColor
            detailText = event.subtitle ?? "切换信号源"
            segmentBar.accentTint = event.isMuted ? .systemOrange : .controlAccentColor
            segmentBar.isDimmed = event.isMuted
            segmentBar.level = event.value
        }

        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        img?.isTemplate = true
        iconView.image = img
        iconView.contentTintColor = tint

        titleLabel.stringValue = event.displayName
        valueLabel.stringValue = detailText

        let titleWidth = titleLabel.fittingSize.width
        let valueWidth = detailText.isEmpty ? 0 : valueLabel.fittingSize.width + FoveaGestalt.siblingGap
        let needed = ceil(FoveaSpace.x4 + FoveaSpace.x5 + FoveaGestalt.siblingGap + titleWidth + valueWidth + FoveaSpace.x4)
        return max(248, min(360, needed))
    }
}

@MainActor
private final class OSDSegmentBarView: NSView {
    private let segmentCount = 16

    var level: Double = 0.5 {
        didSet { needsDisplay = true }
    }

    var isDimmed: Bool = false {
        didSet { needsDisplay = true }
    }

    var accentTint: NSColor? {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let gap: CGFloat = 3
        let count = CGFloat(segmentCount)
        let totalGap = gap * (count - 1)
        let segWidth = max(2, (bounds.width - totalGap) / count)
        let segHeight = bounds.height
        let radius = min(2.5, segHeight / 2)

        let isDark = foveaIsDarkAppearance
        let emptyColor = (isDark ? NSColor.white : NSColor.black)
            .withAlphaComponent(isDark ? 0.16 : 0.13)
        let filledColor: NSColor
        if isDimmed {
            filledColor = emptyColor
        } else if let accentTint {
            filledColor = accentTint.withAlphaComponent(0.92)
        } else {
            filledColor = isDark
                ? NSColor.white.withAlphaComponent(0.92)
                : NSColor.black.withAlphaComponent(0.78)
        }

        let scaled = min(Double(segmentCount), max(0.0, level * Double(segmentCount)))

        for i in 0..<segmentCount {
            let x = CGFloat(i) * (segWidth + gap)
            let segRect = NSRect(x: x, y: 0, width: segWidth, height: segHeight)
            let segPath = NSBezierPath(roundedRect: segRect, xRadius: radius, yRadius: radius)

            emptyColor.setFill()
            segPath.fill()

            let fillFraction = min(1.0, max(0.0, scaled - Double(i)))
            if fillFraction > 0.02 && !isDimmed {
                NSGraphicsContext.saveGraphicsState()
                segPath.addClip()
                let partialRect = NSRect(
                    x: segRect.minX,
                    y: segRect.minY,
                    width: segRect.width * CGFloat(fillFraction),
                    height: segRect.height
                )
                filledColor.setFill()
                partialRect.fill()
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }
}
