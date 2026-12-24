import AppKit
import CoreGraphics
import QuartzCore
import TemotoCore

private final class DisplayIdentifierPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DisplayIdentifierOverlayController {
    static let shared = DisplayIdentifierOverlayController()

    static let holdDuration: TimeInterval = 2.6
    private static let fadeDuration: TimeInterval = 0.28
    private static let cardSize = NSSize(width: 400, height: 132)

    private var activePanels: [DisplayIdentifierPanel] = []
    private var dismissWorkItem: DispatchWorkItem?
    private var generation: UInt64 = 0

    private init() {}

    /// Shows non-activating, click-through glass identifier cards simultaneously centered on every active screen.
    func showAllScreens(displays: [DisplayInfo]) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        generation &+= 1
        let currentGeneration = generation
        dismissWorkItem?.cancel()
        dismissAllImmediately()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        for screen in screens {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                continue
            }
            let displayID = CGDirectDisplayID(num.uint32Value)
            let geometry = DisplayScreenGeometry(
                displayID: displayID,
                localizedName: screen.localizedName,
                pointSize: screen.frame.size,
                backingScaleFactor: screen.backingScaleFactor,
                rotationDegrees: CGHelpers.rotationDegrees(for: displayID),
                isMain: CGHelpers.isMain(displayID)
            )
            let descriptor = DisplayIdentifierFormatter.makeDescriptor(for: geometry, among: displays)
            let panel = makePanel(for: screen, descriptor: descriptor)

            if reduceMotion {
                panel.alphaValue = 1.0
                panel.orderFrontRegardless()
            } else {
                panel.alphaValue = 0.0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.16
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1.0
                }
            }
            activePanels.append(panel)
        }

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.fadeOutAll(expectedGeneration: currentGeneration)
            }
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDuration, execute: work)
    }

    func tearDown() {
        generation &+= 1
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        dismissAllImmediately()
    }

    private func makePanel(for screen: NSScreen, descriptor: DisplayIdentifierDescriptor) -> DisplayIdentifierPanel {
        let size = Self.cardSize
        let panel = DisplayIdentifierPanel(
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
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary
        ]

        let cardView = DisplayIdentifierCardView(descriptor: descriptor, frame: NSRect(origin: .zero, size: size))
        panel.contentView = cardView

        let frame = screen.frame
        panel.setFrameOrigin(
            NSPoint(
                x: round(frame.midX - size.width * 0.5),
                y: round(frame.midY - size.height * 0.5)
            )
        )
        return panel
    }

    private func fadeOutAll(expectedGeneration: UInt64) {
        guard generation == expectedGeneration else { return }
        let panelsToClose = activePanels
        guard !panelsToClose.isEmpty else { return }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            dismissAllImmediately()
            return
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.fadeDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            for panel in panelsToClose {
                panel.animator().alphaValue = 0.0
            }
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == expectedGeneration else {
                    for panel in panelsToClose {
                        panel.orderOut(nil)
                    }
                    return
                }
                self.dismissAllImmediately()
            }
        })
    }

    private func dismissAllImmediately() {
        for panel in activePanels {
            panel.orderOut(nil)
        }
        activePanels.removeAll()
    }
}

@MainActor
private final class DisplayIdentifierCardView: NSView {
    private let effectView = NSVisualEffectView()
    private let badgeTile = NSView()
    private let descriptor: DisplayIdentifierDescriptor

    init(descriptor: DisplayIdentifierDescriptor, frame frameRect: NSRect) {
        self.descriptor = descriptor
        super.init(frame: frameRect)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI() {
        wantsLayer = true

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.clipsToBounds = true
        effectView.layer?.cornerRadius = 20
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.borderWidth = 1.0
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)

        badgeTile.wantsLayer = true
        badgeTile.layer?.cornerRadius = 14
        badgeTile.layer?.cornerCurve = .continuous
        badgeTile.translatesAutoresizingMaskIntoConstraints = false

        if let number = descriptor.indexNumber {
            let numLabel = NSTextField(labelWithString: "\(number)")
            numLabel.font = .monospacedDigitSystemFont(ofSize: 32, weight: .bold)
            numLabel.textColor = .labelColor
            numLabel.alignment = .center
            numLabel.translatesAutoresizingMaskIntoConstraints = false
            badgeTile.addSubview(numLabel)
            NSLayoutConstraint.activate([
                numLabel.centerXAnchor.constraint(equalTo: badgeTile.centerXAnchor),
                numLabel.centerYAnchor.constraint(equalTo: badgeTile.centerYAnchor)
            ])
        } else {
            let iconView = NSImageView()
            let cfg = NSImage.SymbolConfiguration(pointSize: 26, weight: .semibold)
            let symbolName = descriptor.isBuiltin ? "laptopcomputer" : "display"
            let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: descriptor.title)?
                .withSymbolConfiguration(cfg)
            img?.isTemplate = true
            iconView.image = img
            iconView.contentTintColor = .labelColor
            iconView.translatesAutoresizingMaskIntoConstraints = false
            badgeTile.addSubview(iconView)
            NSLayoutConstraint.activate([
                iconView.centerXAnchor.constraint(equalTo: badgeTile.centerXAnchor),
                iconView.centerYAnchor.constraint(equalTo: badgeTile.centerYAnchor)
            ])
        }

        let titleLabel = NSTextField(labelWithString: descriptor.title)
        titleLabel.font = .systemFont(ofSize: 19, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleRow = NSStackView(views: [titleLabel])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = TemotoSpace.x2
        if let spatialTag = descriptor.spatialTag, !spatialTag.isEmpty {
            let tagBadge = TemotoBadgeView(text: spatialTag, style: .teal)
            titleRow.addArrangedSubview(tagBadge)
        }

        let subtitleLabel = NSTextField(labelWithString: descriptor.subtitle)
        subtitleLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1

        let modeBadgeStyle: TemotoBadgeView.Style
        switch descriptor.controlMode {
        case .native: modeBadgeStyle = .accent
        case .ddcHardware: modeBadgeStyle = .green
        case .software: modeBadgeStyle = .neutral
        }
        let modeBadge = TemotoBadgeView(text: descriptor.controlMode.label, style: modeBadgeStyle)

        let textColumn = NSStackView(views: [titleRow, subtitleLabel, modeBadge])
        textColumn.orientation = .vertical
        textColumn.alignment = .leading
        textColumn.spacing = 6
        textColumn.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(badgeTile)
        effectView.addSubview(textColumn)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            badgeTile.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: TemotoSpace.x5),
            badgeTile.centerYAnchor.constraint(equalTo: effectView.centerYAnchor),
            badgeTile.widthAnchor.constraint(equalToConstant: 64),
            badgeTile.heightAnchor.constraint(equalToConstant: 64),

            textColumn.leadingAnchor.constraint(equalTo: badgeTile.trailingAnchor, constant: TemotoSpace.x4),
            textColumn.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -TemotoSpace.x5),
            textColumn.centerYAnchor.constraint(equalTo: effectView.centerYAnchor)
        ])

        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.temotoIsDarkAppearance
            temotoWithoutImplicitLayerActions {
                self.effectView.layer?.borderColor = (isDark ? NSColor.white : NSColor.black)
                    .withAlphaComponent(isDark ? 0.18 : 0.12).cgColor
                self.badgeTile.layer?.backgroundColor = (isDark ? NSColor.white : NSColor.black)
                    .withAlphaComponent(isDark ? 0.12 : 0.07).cgColor
            }
        }
    }
}
