import AppKit
import QuartzCore

enum AlignmentDisplayFocusRole: Equatable {
    case focused
    case seamPartner
    case inactive
}

@MainActor
final class AlignmentDisplayStateView: NSView {
    private static let breathingAnimationKey = "temoto.viewfinder.breathing"

    private let frozenVeilLayer = CALayer()
    private let perimeterLayer = CAShapeLayer()
    private let bracketsContainer = CALayer()
    private let bracketsLayer = CAShapeLayer()

    private let statusPill = NSView()
    private let activeDot = NSView()
    private let lockIconView = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")

    private var displayName: String
    private var focusRole: AlignmentDisplayFocusRole = .inactive
    private var isDraggingState = false
    private var isBreathing = false

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect, displayName: String) {
        self.displayName = displayName
        super.init(frame: frameRect)
        configureLayers()
        configureStatusPill()
        applyVisualState(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateDisplayName(_ name: String) {
        guard name != displayName else { return }
        displayName = name
        updateStatusPillContent()
    }

    func setDisplayState(role: AlignmentDisplayFocusRole, isDragging: Bool, animated: Bool = true) {
        let changed = (role != focusRole) || (isDragging != isDraggingState)
        focusRole = role
        isDraggingState = isDragging
        guard changed || !animated else { return }
        applyVisualState(animated: animated)
    }

    func stopAnimations() {
        bracketsLayer.removeAnimation(forKey: Self.breathingAnimationKey)
        isBreathing = false
    }

    override func layout() {
        super.layout()
        updateGeometry()
    }

    private func configureLayers() {
        wantsLayer = true
        guard let root = layer else { return }
        root.masksToBounds = true

        frozenVeilLayer.backgroundColor = CGColor(red: 0.04, green: 0.06, blue: 0.10, alpha: 0.15)
        frozenVeilLayer.opacity = 1.0

        perimeterLayer.fillColor = nil
        perimeterLayer.lineWidth = 1.0
        perimeterLayer.strokeColor = NSColor.white.withAlphaComponent(0.14).cgColor

        bracketsLayer.fillColor = nil
        bracketsLayer.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        bracketsLayer.lineWidth = 2.0
        bracketsLayer.lineCap = .square
        bracketsLayer.lineJoin = .miter
        bracketsLayer.shadowColor = NSColor.black.withAlphaComponent(0.45).cgColor
        bracketsLayer.shadowOffset = .zero
        bracketsLayer.shadowRadius = 4.0
        bracketsLayer.shadowOpacity = 1.0

        bracketsContainer.opacity = 0.0
        bracketsContainer.addSublayer(bracketsLayer)

        root.addSublayer(frozenVeilLayer)
        root.addSublayer(perimeterLayer)
        root.addSublayer(bracketsContainer)
    }

    private func configureStatusPill() {
        statusPill.wantsLayer = true
        statusPill.layer?.cornerRadius = 20
        statusPill.layer?.cornerCurve = .continuous
        statusPill.layer?.borderWidth = 1.0
        statusPill.layer?.shadowColor = NSColor.black.withAlphaComponent(0.32).cgColor
        statusPill.layer?.shadowOffset = CGSize(width: 0, height: -3)
        statusPill.layer?.shadowRadius = 12
        statusPill.layer?.shadowOpacity = 1.0
        statusPill.translatesAutoresizingMaskIntoConstraints = false

        activeDot.wantsLayer = true
        activeDot.layer?.cornerRadius = 5
        activeDot.layer?.backgroundColor = NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0).cgColor
        activeDot.layer?.shadowColor = NSColor(calibratedRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.85).cgColor
        activeDot.layer?.shadowOffset = .zero
        activeDot.layer?.shadowRadius = 5.0
        activeDot.layer?.shadowOpacity = 1.0
        activeDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            activeDot.widthAnchor.constraint(equalToConstant: 10),
            activeDot.heightAnchor.constraint(equalToConstant: 10)
        ])

        let lockCfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let lockImg = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(lockCfg)
        lockImg?.isTemplate = true
        lockIconView.image = lockImg
        lockIconView.contentTintColor = NSColor.white.withAlphaComponent(0.60)
        lockIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            lockIconView.widthAnchor.constraint(equalToConstant: 15),
            lockIconView.heightAnchor.constraint(equalToConstant: 15)
        ])

        statusLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [activeDot, lockIconView, statusLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 9
        row.detachesHiddenViews = true
        row.translatesAutoresizingMaskIntoConstraints = false

        statusPill.addSubview(row)
        addSubview(statusPill)

        NSLayoutConstraint.activate([
            statusPill.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusPill.topAnchor.constraint(equalTo: topAnchor, constant: 44),
            statusPill.heightAnchor.constraint(equalToConstant: 40),
            statusPill.widthAnchor.constraint(lessThanOrEqualToConstant: 480),

            row.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor, constant: -18),
            row.centerYAnchor.constraint(equalTo: statusPill.centerYAnchor)
        ])
    }

    private func applyVisualState(animated: Bool) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let shouldAnimate = animated && !reduceMotion
        updateStatusPillContent()

        if focusRole == .focused && !isDraggingState && !reduceMotion {
            startBreathingIfNeeded()
        } else if focusRole == .focused {
            stopAnimations()
            bracketsLayer.opacity = 1.0
        } else if !shouldAnimate {
            stopAnimations()
        }

        CATransaction.begin()
        CATransaction.setDisableActions(!shouldAnimate)
        if shouldAnimate {
            CATransaction.setAnimationDuration(0.20)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        }
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.focusRole != .focused else { return }
                self.stopAnimations()
            }
        }

        switch focusRole {
        case .focused:
            frozenVeilLayer.opacity = 0.0
            perimeterLayer.lineWidth = 1.5
            perimeterLayer.strokeColor = NSColor.white.withAlphaComponent(isDraggingState ? 0.62 : 0.42).cgColor
            bracketsContainer.opacity = 1.0
            bracketsLayer.strokeColor = isDraggingState
                ? NSColor(calibratedRed: 0.78, green: 0.92, blue: 1.0, alpha: 0.98).cgColor
                : NSColor.white.withAlphaComponent(0.90).cgColor
        case .seamPartner:
            frozenVeilLayer.opacity = 0.0
            perimeterLayer.lineWidth = 1.25
            perimeterLayer.strokeColor = NSColor(calibratedRed: 0.50, green: 0.82, blue: 1.0, alpha: 0.34).cgColor
            bracketsContainer.opacity = 0.0
        case .inactive:
            frozenVeilLayer.opacity = 1.0
            perimeterLayer.lineWidth = 1.0
            perimeterLayer.strokeColor = NSColor.white.withAlphaComponent(0.14).cgColor
            bracketsContainer.opacity = 0.0
        }

        CATransaction.commit()
    }

    private func updateStatusPillContent() {
        temotoWithoutImplicitLayerActions {
            switch focusRole {
            case .focused:
                activeDot.isHidden = false
                activeDot.layer?.backgroundColor = NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0).cgColor
                activeDot.layer?.shadowColor = NSColor(calibratedRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.85).cgColor
                lockIconView.isHidden = true
                statusLabel.stringValue = "当前活动 · \(displayName)"
                statusLabel.textColor = NSColor.white.withAlphaComponent(0.94)
                statusPill.layer?.backgroundColor = NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.11, alpha: 0.78).cgColor
                statusPill.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
            case .seamPartner:
                activeDot.isHidden = false
                activeDot.layer?.backgroundColor = NSColor(calibratedRed: 0.32, green: 0.80, blue: 0.96, alpha: 0.90).cgColor
                activeDot.layer?.shadowColor = NSColor(calibratedRed: 0.32, green: 0.80, blue: 0.96, alpha: 0.55).cgColor
                lockIconView.isHidden = true
                statusLabel.stringValue = "接缝配对 · \(displayName)"
                statusLabel.textColor = NSColor.white.withAlphaComponent(0.84)
                statusPill.layer?.backgroundColor = NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.11, alpha: 0.72).cgColor
                statusPill.layer?.borderColor = NSColor(calibratedRed: 0.45, green: 0.82, blue: 1.0, alpha: 0.22).cgColor
            case .inactive:
                activeDot.isHidden = true
                lockIconView.isHidden = false
                statusLabel.stringValue = "未激活 · \(displayName)"
                statusLabel.textColor = NSColor.white.withAlphaComponent(0.62)
                statusPill.layer?.backgroundColor = NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.10, alpha: 0.68).cgColor
                statusPill.layer?.borderColor = NSColor.white.withAlphaComponent(0.09).cgColor
            }
        }
    }

    private func startBreathingIfNeeded() {
        guard !isBreathing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        isBreathing = true

        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1.0
        anim.toValue = 0.72
        anim.duration = 2.6
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        anim.isRemovedOnCompletion = false
        bracketsLayer.add(anim, forKey: Self.breathingAnimationKey)
    }

    private func updateGeometry() {
        let rect = bounds
        guard rect.width > 40, rect.height > 40 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        frozenVeilLayer.frame = rect
        perimeterLayer.frame = rect
        perimeterLayer.path = CGPath(rect: rect.insetBy(dx: 0.75, dy: 0.75), transform: nil)

        bracketsContainer.frame = rect
        bracketsLayer.frame = rect
        bracketsLayer.path = makeCornerBracketsPath(in: rect, inset: 10, armLength: 22)

        CATransaction.commit()
    }

    private func makeCornerBracketsPath(in rect: CGRect, inset: CGFloat, armLength: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let x0 = rect.minX + inset
        let x1 = rect.maxX - inset
        let y0 = rect.minY + inset
        let y1 = rect.maxY - inset

        // Top-left
        path.move(to: CGPoint(x: x0, y: y0 + armLength))
        path.addLine(to: CGPoint(x: x0, y: y0))
        path.addLine(to: CGPoint(x: x0 + armLength, y: y0))

        // Top-right
        path.move(to: CGPoint(x: x1 - armLength, y: y0))
        path.addLine(to: CGPoint(x: x1, y: y0))
        path.addLine(to: CGPoint(x: x1, y: y0 + armLength))

        // Bottom-left
        path.move(to: CGPoint(x: x0, y: y1 - armLength))
        path.addLine(to: CGPoint(x: x0, y: y1))
        path.addLine(to: CGPoint(x: x0 + armLength, y: y1))

        // Bottom-right
        path.move(to: CGPoint(x: x1 - armLength, y: y1))
        path.addLine(to: CGPoint(x: x1, y: y1))
        path.addLine(to: CGPoint(x: x1, y: y1 - armLength))

        return path
    }
}
