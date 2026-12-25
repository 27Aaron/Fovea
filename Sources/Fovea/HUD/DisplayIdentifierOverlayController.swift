import AppKit
import CoreGraphics
import QuartzCore
import FoveaCore

private final class DisplayIdentifierPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DisplayIdentifierOverlayController {
    static let shared = DisplayIdentifierOverlayController()

    static let holdDuration: TimeInterval = 3.2
    private static let fadeDuration: TimeInterval = 0.28
    private static let fixedCardSize = NSSize(width: 492, height: 134)

    private var activePanels: [DisplayIdentifierPanel] = []
    private var dismissWorkItem: DispatchWorkItem?
    private var generation: UInt64 = 0

    private init() {}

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

            let targetFrame = panel.frame
            if reduceMotion {
                panel.alphaValue = 1.0
                panel.orderFrontRegardless()
            } else {
                panel.alphaValue = 0.0
                panel.setFrameOrigin(NSPoint(x: targetFrame.origin.x, y: targetFrame.origin.y - 10))
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.20
                    ctx.timingFunction = FoveaMotion.silkyDeceleration
                    panel.animator().alphaValue = 1.0
                    panel.animator().setFrame(targetFrame, display: true)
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
        let size = Self.fixedCardSize
        let cardView = DisplayIdentifierCardView(descriptor: descriptor)
        cardView.frame = NSRect(origin: .zero, size: size)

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
                let endFrame = NSRect(
                    x: panel.frame.origin.x,
                    y: panel.frame.origin.y - 6,
                    width: panel.frame.width,
                    height: panel.frame.height
                )
                panel.animator().alphaValue = 0.0
                panel.animator().setFrame(endFrame, display: true)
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
private final class MiniBrightnessBarView: NSView {
    private let fraction: CGFloat
    private let fillLayer = CAGradientLayer()

    init(percent: Int) {
        self.fraction = CGFloat(min(100, max(0, percent))) / 100.0
        super.init(frame: NSRect(x: 0, y: 0, width: 52, height: 6))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        fillLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        fillLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        fillLayer.cornerRadius = 3
        fillLayer.cornerCurve = .continuous
        layer?.addSublayer(fillLayer)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 52),
            heightAnchor.constraint(equalToConstant: 6)
        ])
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        foveaWithoutImplicitLayerActions {
            let fillW = fraction <= 0.005 ? 0 : max(6, round(bounds.width * fraction))
            fillLayer.frame = NSRect(x: 0, y: 0, width: min(bounds.width, fillW), height: bounds.height)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            foveaWithoutImplicitLayerActions {
                self.layer?.backgroundColor = (isDark ? NSColor.white : NSColor.black)
                    .withAlphaComponent(isDark ? 0.14 : 0.10).cgColor
                if isDark {
                    self.fillLayer.colors = [
                        NSColor(srgbRed: 1.0, green: 0.87, blue: 0.62, alpha: 0.96).cgColor,
                        NSColor(srgbRed: 1.0, green: 0.98, blue: 0.94, alpha: 0.98).cgColor
                    ]
                } else {
                    self.fillLayer.colors = [
                        NSColor(srgbRed: 0.96, green: 0.62, blue: 0.16, alpha: 0.94).cgColor,
                        NSColor(srgbRed: 0.99, green: 0.46, blue: 0.10, alpha: 0.96).cgColor
                    ]
                }
            }
        }
    }
}

@MainActor
private final class DisplayIdentifierCardView: NSView {
    private let effectView = NSVisualEffectView()
    private let ambientWashLayer = CAGradientLayer()
    private let topSpecularLayer = CAGradientLayer()
    private let badgeTile = NSView()
    private let badgeSheenLayer = CAGradientLayer()
    private var badgeNumberLabel: NSTextField?
    private var badgeIconView: NSImageView?
    private let descriptor: DisplayIdentifierDescriptor

    init(descriptor: DisplayIdentifierDescriptor) {
        self.descriptor = descriptor
        super.init(frame: .zero)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        foveaWithoutImplicitLayerActions {
            ambientWashLayer.frame = effectView.bounds
            topSpecularLayer.frame = CGRect(
                x: 16,
                y: effectView.bounds.height - 1.25,
                width: max(0, effectView.bounds.width - 32),
                height: 1.0
            )
            badgeSheenLayer.frame = badgeTile.bounds
        }
    }

    private func buildUI() {
        wantsLayer = true

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.clipsToBounds = true
        effectView.layer?.cornerRadius = 22
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.borderWidth = 0.75
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)

        ambientWashLayer.startPoint = CGPoint(x: 0.0, y: 0.65)
        ambientWashLayer.endPoint = CGPoint(x: 0.65, y: 0.35)
        effectView.layer?.addSublayer(ambientWashLayer)

        topSpecularLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        topSpecularLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        topSpecularLayer.locations = [0.0, 0.25, 0.5, 0.75, 1.0]
        effectView.layer?.addSublayer(topSpecularLayer)

        badgeTile.wantsLayer = true
        badgeTile.layer?.cornerRadius = 15
        badgeTile.layer?.cornerCurve = .continuous
        badgeTile.layer?.borderWidth = 0.75
        badgeTile.layer?.masksToBounds = true
        badgeTile.translatesAutoresizingMaskIntoConstraints = false

        badgeSheenLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        badgeSheenLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        badgeTile.layer?.addSublayer(badgeSheenLayer)

        if let number = descriptor.indexNumber {
            let numLabel = NSTextField(labelWithString: "\(number)")
            numLabel.font = .monospacedDigitSystemFont(ofSize: 28, weight: .bold)
            numLabel.alignment = .center
            numLabel.translatesAutoresizingMaskIntoConstraints = false
            badgeTile.addSubview(numLabel)
            badgeNumberLabel = numLabel
            NSLayoutConstraint.activate([
                numLabel.centerXAnchor.constraint(equalTo: badgeTile.centerXAnchor),
                numLabel.centerYAnchor.constraint(equalTo: badgeTile.centerYAnchor)
            ])
        } else {
            let iconView = NSImageView()
            let symbolName = descriptor.isBuiltin ? "laptopcomputer" : "display"
            iconView.image = foveaCenteredSymbolImage(symbolName, pointSize: 23, weight: .semibold, boxSize: 30, accessibilityDescription: descriptor.title)
            iconView.imageScaling = .scaleNone
            iconView.translatesAutoresizingMaskIntoConstraints = false
            badgeTile.addSubview(iconView)
            badgeIconView = iconView
            NSLayoutConstraint.activate([
                iconView.centerXAnchor.constraint(equalTo: badgeTile.centerXAnchor),
                iconView.centerYAnchor.constraint(equalTo: badgeTile.centerYAnchor)
            ])
        }

        NSLayoutConstraint.activate([
            badgeTile.widthAnchor.constraint(equalToConstant: 54),
            badgeTile.heightAnchor.constraint(equalToConstant: 54)
        ])

        let titleLabel = NSTextField(labelWithString: descriptor.title)
        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleRow = NSStackView(views: [titleLabel])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = FoveaSpace.x2

        let mainLabel = FoveaL10n.tr("panel.card.main_badge", default: "主屏")
        if descriptor.isMain {
            let text = descriptor.spatialTag.map { "\(mainLabel) · \($0)" } ?? mainLabel
            titleRow.addArrangedSubview(FoveaBadgeView(text: text, style: .accent, isPill: true))
        } else if let spatialTag = descriptor.spatialTag, !spatialTag.isEmpty {
            titleRow.addArrangedSubview(FoveaBadgeView(text: spatialTag, style: .teal, isPill: true))
        }
        if descriptor.isPortrait {
            titleRow.addArrangedSubview(
                FoveaBadgeView(text: FoveaL10n.tr("hud.identifier.portrait", default: "竖屏"), style: .neutral, isPill: true)
            )
        }

        let specText = buildSpecLine()
        let subtitleLabel = NSTextField(labelWithString: specText)
        subtitleLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerTextCol = NSStackView(views: [titleRow, subtitleLabel])
        headerTextCol.orientation = .vertical
        headerTextCol.alignment = .leading
        headerTextCol.spacing = 4
        headerTextCol.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSStackView(views: [badgeTile, headerTextCol])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = FoveaSpace.x4
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let divider = FoveaSeparatorView(thickness: 0.5, alpha: 0.12)
        let bottomRow = buildTelemetryRow()

        let rootStack = NSStackView(views: [topRow, divider, bottomRow])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 12
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        topRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        divider.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        bottomRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        effectView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: FoveaSpace.x5),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -FoveaSpace.x5),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 18),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -18)
        ])

        updateAppearance()
    }

    private func buildSpecLine() -> String {
        var line = descriptor.subtitle
        // Role badge already conveys main display status on the title row.
        let mainPrefix = FoveaL10n.tr("panel.card.main_badge", default: "主屏") + " · "
        if descriptor.isMain, line.hasPrefix(mainPrefix) {
            line = String(line.dropFirst(mainPrefix.count))
        }
        if let native = descriptor.nativeResolutionLabel {
            let nativePart = FoveaL10n.trFormat("hud.identifier.native_res", default: "原生 %@", native)
            line += " · \(nativePart)"
        }
        return line
    }

    private func buildTelemetryRow() -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = FoveaSpace.x3
        row.translatesAutoresizingMaskIntoConstraints = false

        if let pct = descriptor.brightnessPercent {
            let sunIcon = NSImageView()
            let symbol = pct <= 1 ? "sun.min" : "sun.max.fill"
            sunIcon.image = foveaCenteredSymbolImage(symbol, pointSize: 12.5, weight: .semibold, boxSize: 15)
            sunIcon.imageScaling = .scaleNone
            sunIcon.contentTintColor = .systemOrange
            sunIcon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                sunIcon.widthAnchor.constraint(equalToConstant: 15),
                sunIcon.heightAnchor.constraint(equalToConstant: 15)
            ])

            let bar = MiniBrightnessBarView(percent: pct)

            let pctLabel = NSTextField(labelWithString: "\(pct)%")
            pctLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
            pctLabel.textColor = .labelColor

            let brightnessGroup = NSStackView(views: [sunIcon, bar, pctLabel])
            brightnessGroup.orientation = .horizontal
            brightnessGroup.alignment = .centerY
            brightnessGroup.spacing = 6

            if let curNits = descriptor.currentNits, let peakNits = descriptor.peakNits {
                let nitsLabel = NSTextField(labelWithString: "· \(curNits) / \(peakNits) nit")
                nitsLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
                nitsLabel.textColor = .secondaryLabelColor
                brightnessGroup.addArrangedSubview(nitsLabel)
            }
            row.addArrangedSubview(brightnessGroup)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        row.addArrangedSubview(spacer)

        let chipsStack = NSStackView()
        chipsStack.orientation = .horizontal
        chipsStack.alignment = .centerY
        chipsStack.spacing = 5

        if let input = descriptor.inputSourceLabel, !input.isEmpty {
            chipsStack.addArrangedSubview(FoveaBadgeView(text: input, style: .neutral, compact: true))
        }
        if let color = descriptor.colorModeLabel, !color.isEmpty {
            chipsStack.addArrangedSubview(
                FoveaBadgeView(text: color, style: descriptor.isHDREnabled ? .indigo : .neutral, compact: true)
            )
        }
        if descriptor.isHDREnabled {
            chipsStack.addArrangedSubview(FoveaBadgeView(text: "HDR", style: .orange, compact: true))
        }

        let modeText: String
        let modeStyle: FoveaBadgeView.Style
        switch descriptor.controlMode {
        case .native:
            modeText = FoveaL10n.tr("hud.identifier.mode_native", default: "原生")
            modeStyle = .accent
        case .ddcHardware:
            modeText = "DDC"
            modeStyle = .green
        case .software:
            modeText = FoveaL10n.tr("hud.identifier.mode_software", default: "软件")
            modeStyle = .neutral
        }
        chipsStack.addArrangedSubview(FoveaBadgeView(text: modeText, style: modeStyle, compact: true))
        row.addArrangedSubview(chipsStack)

        return row
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = self.foveaIsDarkAppearance
            foveaWithoutImplicitLayerActions {
                self.effectView.layer?.borderColor = (isDark ? NSColor.white : NSColor.black)
                    .withAlphaComponent(isDark ? 0.20 : 0.11).cgColor

                let specularPeak = NSColor.white.withAlphaComponent(isDark ? 0.30 : 0.65).cgColor
                let specularEdge = NSColor.clear.cgColor
                self.topSpecularLayer.colors = [
                    specularEdge,
                    specularPeak,
                    specularPeak,
                    specularPeak,
                    specularEdge
                ]

                if self.descriptor.isMain {
                    self.ambientWashLayer.colors = [
                        NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.14 : 0.08).cgColor,
                        NSColor.clear.cgColor
                    ]
                    self.badgeTile.layer?.backgroundColor = NSColor.controlAccentColor
                        .withAlphaComponent(isDark ? 0.26 : 0.16).cgColor
                    self.badgeTile.layer?.borderColor = NSColor.controlAccentColor
                        .withAlphaComponent(isDark ? 0.50 : 0.36).cgColor
                    self.badgeSheenLayer.colors = [
                        NSColor.white.withAlphaComponent(isDark ? 0.18 : 0.34).cgColor,
                        NSColor.clear.cgColor
                    ]
                    let fg = isDark
                        ? (NSColor.controlAccentColor.blended(withFraction: 0.45, of: .white) ?? .white)
                        : NSColor.controlAccentColor
                    self.badgeNumberLabel?.textColor = fg
                    self.badgeIconView?.contentTintColor = fg
                } else {
                    self.ambientWashLayer.colors = [
                        (isDark ? NSColor.white : NSColor.black).withAlphaComponent(isDark ? 0.05 : 0.025).cgColor,
                        NSColor.clear.cgColor
                    ]
                    self.badgeTile.layer?.backgroundColor = (isDark ? NSColor.white : NSColor.black)
                        .withAlphaComponent(isDark ? 0.11 : 0.07).cgColor
                    self.badgeTile.layer?.borderColor = (isDark ? NSColor.white : NSColor.black)
                        .withAlphaComponent(isDark ? 0.17 : 0.11).cgColor
                    self.badgeSheenLayer.colors = [
                        NSColor.white.withAlphaComponent(isDark ? 0.12 : 0.28).cgColor,
                        NSColor.clear.cgColor
                    ]
                    self.badgeNumberLabel?.textColor = .labelColor
                    self.badgeIconView?.contentTintColor = .labelColor
                }
            }
        }
    }
}
