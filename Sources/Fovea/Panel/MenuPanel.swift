import AppKit
import FoveaCore

@MainActor
final class MenuPanel: NSPanel {
    static let panelWidth: CGFloat = FoveaGestalt.panelWidth
    private static let screenPadding: CGFloat = FoveaSpace.x2
    private static let statusBarGap: CGFloat = FoveaSpace.x2

    nonisolated(unsafe) private var globalMouseMonitor: Any?
    nonisolated(unsafe) private var localMouseMonitor: Any?
    private var suppressDismissFromNotification = false
    nonisolated(unsafe) private var suppressNotificationToken: NSObjectProtocol?
    nonisolated(unsafe) private var resignKeyToken: NSObjectProtocol?
    nonisolated(unsafe) private var resignActiveToken: NSObjectProtocol?
    private weak var anchorStatusButton: NSStatusBarButton?
    private weak var previousFrontmostApp: NSRunningApplication?
    private var openedAtUptime: TimeInterval = 0
    private static let misclickGuardSeconds: TimeInterval = 0.25
    private var visibilityGeneration: UInt64 = 0
    private var anchoredTopY: CGFloat?
    private(set) var isDismissing = false
    nonisolated(unsafe) private var wakeObserverToken: NSObjectProtocol?

    var onDismiss: (() -> Void)?

    var isEffectivelyVisible: Bool {
        isVisible && !isDismissing
    }

    var isDismissSuppressed: Bool {
        suppressDismissFromNotification || PanelDismissSuppressor.shared.isSuppressed
    }

    init(contentViewController: NSViewController) {
        let initialRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 320)
        super.init(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.contentViewController = contentViewController
        minSize = NSSize(width: Self.panelWidth, height: 150)
        maxSize = NSSize(width: Self.panelWidth, height: 1200)
        isFloatingPanel = true
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .transient,
            .ignoresCycle
        ]

        suppressNotificationToken = NotificationCenter.default.addObserver(
            forName: .foveaPanelSuppressDismissChanged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let suppress = DisplayNotifications.suppressDismissValue(from: notification) else { return }
            MainActor.assumeIsolated {
                self?.suppressDismissFromNotification = suppress
            }
        }

        resignKeyToken = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: self,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                (self.contentViewController as? MenuPanelViewController)?.resetInteractiveStates()
                guard self.isEffectivelyVisible,
                      !self.isWithinMisclickGuard,
                      !self.isDismissSuppressed,
                      self.attachedSheet == nil else {
                    return
                }
                self.dismiss()
            }
        }

        resignActiveToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                (self.contentViewController as? MenuPanelViewController)?.resetInteractiveStates()
                guard self.isEffectivelyVisible,
                      !self.isWithinMisclickGuard,
                      !self.isDismissSuppressed,
                      self.attachedSheet == nil else {
                    return
                }
                self.dismiss()
            }
        }

        wakeObserverToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.renewPanelSurfaceAfterWake()
            }
        }
    }

    private var isWithinMisclickGuard: Bool {
        ProcessInfo.processInfo.systemUptime - openedAtUptime < Self.misclickGuardSeconds
    }

    private func renewPanelSurfaceAfterWake() {
        guard !isVisible else {
            invalidateShadow()
            return
        }
        // Reset backing store alpha/shadow after wake so hidden panels do not reappear transparent.
        alphaValue = 1.0
        hasShadow = true
        invalidateShadow()
    }

    deinit {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let token = suppressNotificationToken {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = resignKeyToken {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = resignActiveToken {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = wakeObserverToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func tearDown() {
        visibilityGeneration &+= 1
        isDismissing = false
        anchoredTopY = nil
        removeEventMonitors()
        if let token = suppressNotificationToken {
            NotificationCenter.default.removeObserver(token)
            suppressNotificationToken = nil
        }
        if let token = resignKeyToken {
            NotificationCenter.default.removeObserver(token)
            resignKeyToken = nil
        }
        if let token = resignActiveToken {
            NotificationCenter.default.removeObserver(token)
            resignActiveToken = nil
        }
        if let token = wakeObserverToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            wakeObserverToken = nil
        }
        orderOut(nil)
    }

    func showAnchored(to button: NSStatusBarButton, contentHeight: CGFloat) {
        visibilityGeneration &+= 1
        isDismissing = false
        openedAtUptime = ProcessInfo.processInfo.systemUptime
        let frontApp = NSWorkspace.shared.frontmostApplication
        if frontApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousFrontmostApp = frontApp
        }
        anchorStatusButton = button
        let targetFrame = anchoredFrame(for: button, height: contentHeight)
        anchoredTopY = targetFrame.maxY
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if reduceMotion {
            hasShadow = true
            setFrame(targetFrame, display: true)
            contentViewController?.view.layoutSubtreeIfNeeded()
            alphaValue = 1.0
            makeKeyAndOrderFront(nil)
            makeFirstResponder(nil)
            NSApp.activate(ignoringOtherApps: false)
        } else {
            var startFrame = targetFrame
            startFrame.origin.y += 5
            // Avoid WindowServer per-frame alpha shadow recomputation during slide animation.
            hasShadow = false
            setFrame(startFrame, display: true)
            contentViewController?.view.layoutSubtreeIfNeeded()
            alphaValue = 0

            makeKeyAndOrderFront(nil)
            makeFirstResponder(nil)
            NSApp.activate(ignoringOtherApps: false)

            let expectedGen = visibilityGeneration
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(targetFrame, display: true)
                animator().alphaValue = 1.0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.visibilityGeneration == expectedGen else { return }
                    self.hasShadow = true
                    self.invalidateShadow()
                }
            })
        }

        installEventMonitors()
    }

    func updateContentHeight(_ desiredHeight: CGFloat, animated: Bool = true) {
        guard isEffectivelyVisible else { return }

        let targetFrame = targetFrameKeepingTopAnchor(forDesiredHeight: desiredHeight)
        guard abs(targetFrame.height - frame.height) > 0.5
            || abs(targetFrame.origin.y - frame.origin.y) > 0.5
            || abs(targetFrame.origin.x - frame.origin.x) > 0.5 else {
            return
        }

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let expectedGen = visibilityGeneration
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = FoveaMotion.cardExpandDuration
                ctx.timingFunction = FoveaMotion.silkyDeceleration
                animator().setFrame(targetFrame, display: true)
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.visibilityGeneration == expectedGen else { return }
                    self.invalidateShadow()
                }
            })
        } else {
            setFrame(targetFrame, display: true)
        }
    }

    func predictedClampedHeight(forDesiredHeight desiredHeight: CGFloat) -> CGFloat {
        let targetScreen = screen ?? screenForAnchor(anchorStatusButton) ?? NSScreen.main
        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return clampHeight(desiredHeight, in: visibleFrame)
    }

    func animateFrameWithinCurrentContext(forDesiredHeight desiredHeight: CGFloat) {
        guard isEffectivelyVisible else { return }
        let targetFrame = targetFrameKeepingTopAnchor(forDesiredHeight: desiredHeight)
        guard abs(targetFrame.height - frame.height) > 0.5
            || abs(targetFrame.origin.y - frame.origin.y) > 0.5
            || abs(targetFrame.origin.x - frame.origin.x) > 0.5 else {
            return
        }
        animator().setFrame(targetFrame, display: true)
    }

    private func targetFrameKeepingTopAnchor(forDesiredHeight desiredHeight: CGFloat) -> NSRect {
        let targetScreen = screen ?? screenForAnchor(anchorStatusButton) ?? NSScreen.main
        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let clampedHeight = clampHeight(desiredHeight, in: visibleFrame)
        let topY = min(visibleFrame.maxY - Self.statusBarGap, anchoredTopY ?? frame.maxY)
        let newY = max(visibleFrame.minY + Self.screenPadding, round(topY - clampedHeight))
        let minX = visibleFrame.minX + Self.screenPadding
        let maxX = visibleFrame.maxX - Self.panelWidth - Self.screenPadding
        let clampedX = min(maxX, max(minX, frame.origin.x))
        return NSRect(x: clampedX, y: newY, width: Self.panelWidth, height: clampedHeight)
    }

    func dismiss(animated: Bool = true) {
        guard isVisible else { return }
        if animated && isDismissing { return }
        visibilityGeneration &+= 1
        let expectedGeneration = visibilityGeneration
        removeEventMonitors()

        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isDismissing = false
            orderOut(nil)
            alphaValue = 1.0
            hasShadow = true
            handBackFocusIfAppropriate()
            onDismiss?()
            return
        }

        isDismissing = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.10
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.visibilityGeneration == expectedGeneration else { return }
                self.isDismissing = false
                self.orderOut(nil)
                self.alphaValue = 1.0
                self.hasShadow = true
                self.handBackFocusIfAppropriate()
                self.onDismiss?()
            }
        })
    }

    private func handBackFocusIfAppropriate() {
        let hasOtherVisibleWindow = NSApp.windows.contains { win in
            win !== self && win.isVisible && win.canBecomeKey
        }
        guard !hasOtherVisibleWindow, NSApp.isActive else {
            previousFrontmostApp = nil
            return
        }
        if let app = previousFrontmostApp, !app.isTerminated {
            _ = app.activate(options: [])
        }
        previousFrontmostApp = nil
    }

    override func cancelOperation(_ sender: Any?) {
        guard !isDismissSuppressed else { return }
        dismiss()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, !isDismissSuppressed {
            dismiss()
            return
        }
        super.keyDown(with: event)
    }

    private func screenForAnchor(_ button: NSStatusBarButton?) -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        if let mouseScreen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return mouseScreen
        }
        guard let button, let buttonWindow = button.window else { return NSScreen.main }
        let screenRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let anchorMid = NSPoint(x: screenRect.midX, y: screenRect.midY)
        if let exact = NSScreen.screens.first(where: { $0.frame.contains(anchorMid) }) {
            return exact
        }
        return buttonWindow.screen ?? NSScreen.main
    }

    private func clampHeight(_ desiredHeight: CGFloat, in visibleFrame: NSRect) -> CGFloat {
        let maxHeight = max(240, min(680, visibleFrame.height - Self.screenPadding * 2 - Self.statusBarGap))
        return min(maxHeight, max(150, ceil(desiredHeight)))
    }

    private func anchoredFrame(for button: NSStatusBarButton, height desiredHeight: CGFloat) -> NSRect {
        let targetScreen = screenForAnchor(button) ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let panelHeight = clampHeight(desiredHeight, in: visibleFrame)

        let buttonScreenRect: NSRect
        if let buttonWindow = button.window {
            let converted = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let anchorMid = NSPoint(x: converted.midX, y: converted.midY)
            if let targetScreen, targetScreen.frame.contains(anchorMid) {
                buttonScreenRect = converted
            } else {
                let mouseLocation = NSEvent.mouseLocation
                buttonScreenRect = NSRect(x: mouseLocation.x - 14, y: visibleFrame.maxY, width: 28, height: 24)
            }
        } else {
            buttonScreenRect = NSRect(x: visibleFrame.maxX - 40, y: visibleFrame.maxY, width: 28, height: 24)
        }

        let idealX = round(buttonScreenRect.midX - Self.panelWidth * 0.5)
        let minX = visibleFrame.minX + Self.screenPadding
        let maxX = visibleFrame.maxX - Self.panelWidth - Self.screenPadding
        let clampedX = min(maxX, max(minX, idealX))

        let topAnchorY = min(visibleFrame.maxY, buttonScreenRect.minY) - Self.statusBarGap
        let originY = max(visibleFrame.minY + Self.screenPadding, round(topAnchorY - panelHeight))

        return NSRect(x: clampedX, y: originY, width: Self.panelWidth, height: panelHeight)
    }

    private func installEventMonitors() {
        removeEventMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, !self.isWithinMisclickGuard, !self.isDismissSuppressed else { return }
                if self.attachedSheet != nil { return }
                self.dismiss()
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isVisible, !self.isWithinMisclickGuard, !self.isDismissSuppressed else { return event }
            guard let eventWindow = event.window else { return event }

            if eventWindow === self { return event }
            // Defer status-item clicks to its button action so mouseUp doesn't immediately reopen.
            if let anchorWindow = self.anchorStatusButton?.window, eventWindow === anchorWindow {
                return event
            }
            let className = NSStringFromClass(type(of: eventWindow))
            if className.contains("Menu")
                || className.contains("Popup")
                || className.contains("StatusBar")
                || eventWindow.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
                return event
            }

            self.dismiss()
            return event
        }
    }

    private func removeEventMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
    }
}
