import AppKit
import CoreGraphics
import Metal
import QuartzCore

/// Manages per-display fullscreen borderless EDR Metal overlays that multiply content into HDR headroom.
@MainActor
public final class EDROverlayManager {
    public static let shared = EDROverlayManager()

    private struct Overlay {
        let window: NSWindow
        let layer: CAMetalLayer
        var factor: Double
        var timer: Timer?
        var revealed: Bool = false
        var presentsPending: Int = 0
        var lastPresentActivity: Date = Date()
        var renderPending: Bool = false
    }

    private var overlays: [CGDirectDisplayID: Overlay] = [:]
    private let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    private lazy var commandQueue: MTLCommandQueue? = device?.makeCommandQueue()
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?

    private init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenParametersChanged()
            }
        }
    }

    deinit {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Keeps an existing overlay alive at factor `1.0` to avoid EDR mode-exit flashes while scrubbing across 100%.
    @discardableResult
    public func setFactor(_ factor: Double, for displayID: CGDirectDisplayID) -> Bool {
        let clamped = max(1.0, factor)
        if overlays[displayID] == nil {
            guard clamped > 1.001 else { return true }
            guard makeOverlay(for: displayID) else { return false }
        }
        guard var overlay = overlays[displayID] else { return false }
        guard abs(overlay.factor - clamped) > 0.005 else { return true }
        overlay.factor = clamped
        overlays[displayID] = overlay
        render(for: displayID)
        return true
    }

    public func removeOverlay(for displayID: CGDirectDisplayID) {
        overlays[displayID]?.timer?.invalidate()
        overlays[displayID]?.window.close()
        overlays.removeValue(forKey: displayID)
    }

    public func removeAll() {
        for id in Array(overlays.keys) {
            removeOverlay(for: id)
        }
    }

    public func rerenderAll() {
        for displayID in Array(overlays.keys) {
            render(for: displayID)
        }
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value == displayID
        }
    }

    private func makeOverlay(for displayID: CGDirectDisplayID) -> Bool {
        guard let targetScreen = screen(for: displayID),
              let device else {
            return false
        }

        let window = NSWindow(
            contentRect: targetScreen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: targetScreen
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.ignoresMouseEvents = true
        window.collectionBehavior = [
            .stationary,
            .canJoinAllSpaces,
            .ignoresCycle,
            .canJoinAllApplications,
            .fullScreenAuxiliary
        ]
        window.hasShadow = false
        window.alphaValue = 0

        let metalLayer = CAMetalLayer()
        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        metalLayer.wantsExtendedDynamicRangeContent = true
        metalLayer.isOpaque = false
        metalLayer.frame = CGRect(origin: .zero, size: targetScreen.frame.size)
        metalLayer.drawableSize = CGSize(width: 1, height: 1)
        metalLayer.compositingFilter = "multiply"

        let host = NSView(frame: CGRect(origin: .zero, size: targetScreen.frame.size))
        host.wantsLayer = true
        host.layer = metalLayer
        window.contentView = host
        window.orderFrontRegardless()

        overlays[displayID] = Overlay(
            window: window,
            layer: metalLayer,
            factor: 1.0,
            timer: nil,
            revealed: false
        )

        // 5 fps keep-alive prevents WindowServer direct-scanout promotion from dropping the multiply filter.
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.render(for: displayID)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        overlays[displayID]?.timer = timer

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.revealWindow(for: displayID)
        }
        return true
    }

    private func render(for displayID: CGDirectDisplayID) {
        guard var overlay = overlays[displayID] else { return }

        if let targetScreen = screen(for: displayID), overlay.window.frame != targetScreen.frame {
            overlay.window.setFrame(targetScreen.frame, display: true)
            overlay.layer.frame = CGRect(origin: .zero, size: targetScreen.frame.size)
        }

        if overlay.presentsPending >= 2 {
            if Date().timeIntervalSince(overlay.lastPresentActivity) < 1.0 {
                overlay.renderPending = true
                overlays[displayID] = overlay
                return
            }
            overlay.presentsPending = 0
            overlay.lastPresentActivity = Date()
        }

        guard let commandQueue,
              let drawable = overlay.layer.nextDrawable() else {
            return
        }

        overlay.presentsPending += 1
        overlay.renderPending = false
        overlays[displayID] = overlay

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let f = overlay.factor
        pass.colorAttachments[0].clearColor = MTLClearColor(red: f, green: f, blue: f, alpha: 1.0)

        guard let cmd = commandQueue.makeCommandBuffer(),
              let encoder = cmd.makeRenderCommandEncoder(descriptor: pass) else {
            return
        }
        encoder.endEncoding()

        drawable.addPresentedHandler { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, var done = self.overlays[displayID] else { return }
                    done.presentsPending = max(0, done.presentsPending - 1)
                    done.lastPresentActivity = Date()
                    self.overlays[displayID] = done
                    if done.renderPending {
                        self.render(for: displayID)
                    }
                }
            }
        }

        cmd.present(drawable)
        if !overlay.revealed {
            cmd.addCompletedHandler { [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.revealWindow(for: displayID)
                    }
                }
            }
        }
        cmd.commit()
    }

    private func revealWindow(for displayID: CGDirectDisplayID) {
        guard var overlay = overlays[displayID], !overlay.revealed else { return }
        overlay.revealed = true
        overlays[displayID] = overlay
        overlay.window.alphaValue = 1
    }

    private func handleScreenParametersChanged() {
        var toRemove: [CGDirectDisplayID] = []
        for (displayID, overlay) in overlays {
            guard let targetScreen = screen(for: displayID) else {
                overlay.timer?.invalidate()
                overlay.window.close()
                toRemove.append(displayID)
                continue
            }
            overlay.window.setFrame(targetScreen.frame, display: true)
            overlay.layer.frame = CGRect(origin: .zero, size: targetScreen.frame.size)
        }
        for id in toRemove {
            overlays.removeValue(forKey: id)
        }
    }
}
