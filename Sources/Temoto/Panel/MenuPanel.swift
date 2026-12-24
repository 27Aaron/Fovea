import AppKit
import TemotoCore

@MainActor
final class MenuPanel: NSPanel {
    static let panelWidth: CGFloat = TemotoGestalt.panelWidth
    private static let screenPadding: CGFloat = TemotoSpace.x2
    private static let statusBarGap: CGFloat = TemotoSpace.x2

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var suppressDismissFromNotification = false
    private var suppressNotificationToken: NSObjectProtocol?
    private weak var anchorStatusButton: NSStatusBarButton?
    private var visibilityGeneration: UInt64 = 0

    var onDismiss: (() -> Void)?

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
            forName: .temotoPanelSuppressDismissChanged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let suppress = DisplayNotifications.suppressDismissValue(from: notification) else { return }
            MainActor.assumeIsolated {
                self?.suppressDismissFromNotification = suppress
            }
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func tearDown() {
        visibilityGeneration &+= 1
        removeEventMonitors()
        if let token = suppressNotificationToken {
            NotificationCenter.default.removeObserver(token)
            suppressNotificationToken = nil
        }
        orderOut(nil)
    }

    func showAnchored(to button: NSStatusBarButton, contentHeight: CGFloat) {
        visibilityGeneration &+= 1
        anchorStatusButton = button
        let targetFrame = anchoredFrame(for: button, height: contentHeight)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if reduceMotion {
            setFrame(targetFrame, display: true)
            contentViewController?.view.layoutSubtreeIfNeeded()
            alphaValue = 1.0
            makeKeyAndOrderFront(nil)
            makeFirstResponder(nil)
            NSApp.activate(ignoringOtherApps: false)
        } else {
            var startFrame = targetFrame
            startFrame.origin.y += 5
            setFrame(startFrame, display: true)
            contentViewController?.view.layoutSubtreeIfNeeded()
            alphaValue = 0

            makeKeyAndOrderFront(nil)
            makeFirstResponder(nil)
            NSApp.activate(ignoringOtherApps: false)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(targetFrame, display: true)
                animator().alphaValue = 1.0
            }
        }

        installEventMonitors()
    }

    func updateContentHeight(_ desiredHeight: CGFloat, animated: Bool = true) {
        guard isVisible else { return }

        let targetFrame = targetFrameKeepingTopAnchor(forDesiredHeight: desiredHeight)
        guard abs(targetFrame.height - frame.height) > 0.5 || abs(targetFrame.origin.y - frame.origin.y) > 0.5 else {
            return
        }

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = TemotoMotion.cardExpandDuration
                ctx.timingFunction = TemotoMotion.silkyDeceleration
                animator().setFrame(targetFrame, display: true)
            }
        } else {
            setFrame(targetFrame, display: true)
        }
    }

    func animateFrameWithinCurrentContext(forDesiredHeight desiredHeight: CGFloat) {
        guard isVisible else { return }
        let targetFrame = targetFrameKeepingTopAnchor(forDesiredHeight: desiredHeight)
        guard abs(targetFrame.height - frame.height) > 0.5 || abs(targetFrame.origin.y - frame.origin.y) > 0.5 else {
            return
        }
        animator().setFrame(targetFrame, display: true)
    }

    private func targetFrameKeepingTopAnchor(forDesiredHeight desiredHeight: CGFloat) -> NSRect {
        let targetScreen = screen ?? screenForAnchor(anchorStatusButton) ?? NSScreen.main
        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let clampedHeight = clampHeight(desiredHeight, in: visibleFrame)
        let topY = min(visibleFrame.maxY - Self.statusBarGap, frame.maxY)
        let newY = max(visibleFrame.minY + Self.screenPadding, round(topY - clampedHeight))
        return NSRect(x: frame.origin.x, y: newY, width: Self.panelWidth, height: clampedHeight)
    }

    func dismiss(animated: Bool = true) {
        guard isVisible else { return }
        visibilityGeneration &+= 1
        let expectedGeneration = visibilityGeneration
        removeEventMonitors()

        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            orderOut(nil)
            alphaValue = 1.0
            onDismiss?()
            return
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.10
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.visibilityGeneration == expectedGeneration else { return }
                self.orderOut(nil)
                self.alphaValue = 1.0
                self.onDismiss?()
            }
        })
    }

    func maximumAllowedHeight(for button: NSStatusBarButton?) -> CGFloat {
        let targetScreen = screenForAnchor(button ?? anchorStatusButton) ?? screen ?? NSScreen.main
        let visibleHeight = targetScreen?.visibleFrame.height ?? 720
        return max(260, min(680, visibleHeight - 36))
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
            if let button, let buttonWindow = button.window {
                let screenRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
                let anchorMid = NSPoint(x: screenRect.midX, y: screenRect.midY)
                if mouseScreen.frame.contains(anchorMid) {
                    return mouseScreen
                }
            }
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
                guard let self, self.isVisible, !self.isDismissSuppressed else { return }
                if self.attachedSheet != nil { return }
                self.dismiss()
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isVisible, !self.isDismissSuppressed else { return event }
            guard let eventWindow = event.window else { return event }

            if eventWindow === self { return event }
            // Leave status-item clicks to its button action so mouseDown does not dismiss and mouseUp re-open.
            if let anchorWindow = self.anchorStatusButton?.window, eventWindow === anchorWindow {
                return event
            }
            // Ignore AppKit popup and menu tracking windows.
            let className = NSStringFromClass(type(of: eventWindow))
            if className.contains("Menu") || className.contains("Popup") || eventWindow.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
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
