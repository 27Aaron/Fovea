import AppKit
import CoreGraphics

/// Computes pointer warp destinations when pushing against dead segments of unaligned display seams.
public enum EdgeCrossingMath {
    public static func target(
        from point: CGPoint,
        delta: CGVector,
        displays: [CGRect]
    ) -> CGPoint? {
        guard let current = displays.first(where: { $0.contains(point) }) else {
            return nil
        }
        let slack: CGFloat = 1.0
        var best: (point: CGPoint, slide: CGFloat)?

        func consider(_ candidate: CGPoint, slide: CGFloat) {
            if best == nil || slide < best!.slide {
                best = (candidate, slide)
            }
        }

        for neighbor in displays where neighbor != current {
            let clampedY = min(max(point.y, neighbor.minY), neighbor.maxY - 1.0)
            let clampedX = min(max(point.x, neighbor.minX), neighbor.maxX - 1.0)

            if delta.dx < 0,
               point.x < current.minX + slack,
               abs(neighbor.maxX - current.minX) < slack {
                consider(CGPoint(x: neighbor.maxX - 1.0, y: clampedY), slide: abs(clampedY - point.y))
            }
            if delta.dx > 0,
               point.x >= current.maxX - slack,
               abs(neighbor.minX - current.maxX) < slack {
                consider(CGPoint(x: neighbor.minX, y: clampedY), slide: abs(clampedY - point.y))
            }
            if delta.dy < 0,
               point.y < current.minY + slack,
               abs(neighbor.maxY - current.minY) < slack {
                consider(CGPoint(x: clampedX, y: neighbor.maxY - 1.0), slide: abs(clampedX - point.x))
            }
            if delta.dy > 0,
               point.y >= current.maxY - slack,
               abs(neighbor.minY - current.maxY) < slack {
                consider(CGPoint(x: clampedX, y: neighbor.minY), slide: abs(clampedX - point.x))
            }
        }

        guard let best, best.slide >= slack else {
            return nil
        }
        return best.point
    }
}

/// Tracks a recent edge warp so moving back across the seam within `reach` restores the pre-jump coordinate.
public struct EdgeReturnTracker: Equatable, Sendable {
    public static let reach: CGFloat = 150.0

    public enum Step: Equatable, Sendable {
        case wait
        case back(CGPoint)
        case expire
    }

    public let origin: CGPoint
    public let fromRect: CGRect
    public let landing: CGPoint

    public init(origin: CGPoint, fromRect: CGRect, landing: CGPoint) {
        self.origin = origin
        self.fromRect = fromRect
        self.landing = landing
    }

    public func step(at point: CGPoint, delta: CGVector) -> Step {
        guard hypot(point.x - landing.x, point.y - landing.y) <= Self.reach else {
            return .expire
        }

        let gap: CGFloat
        let back: CGFloat
        let along: CGFloat
        if landing.x >= fromRect.maxX {
            gap = point.x - fromRect.maxX + 1.0
            back = -delta.dx
            along = delta.dy
        } else if landing.x < fromRect.minX {
            gap = fromRect.minX - point.x
            back = delta.dx
            along = delta.dy
        } else if landing.y >= fromRect.maxY {
            gap = point.y - fromRect.maxY + 1.0
            back = -delta.dy
            along = delta.dx
        } else {
            gap = fromRect.minY - point.y
            back = delta.dy
            along = delta.dx
        }

        return gap <= 1.0 && back > abs(along) ? .back(origin) : .wait
    }
}

/// Bridges dead segments between mismatched display edges using standard NSEvent mouse monitors (no AX grant needed).
@MainActor
public final class EdgeCrossingService {
    public static let shared = EdgeCrossingService()

    nonisolated(unsafe) private var monitors: [Any] = []
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?
    private var displayBounds: [CGRect] = []
    private var lastJump: EdgeReturnTracker?

    private init() {}

    deinit {
        monitors.forEach(NSEvent.removeMonitor)
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public var isRunning: Bool {
        !monitors.isEmpty
    }

    public func syncWithSettings() {
        setEnabled(AppSettings.shared.edgeCrossingEnabled)
    }

    public func setEnabled(_ enabled: Bool) {
        if enabled {
            start()
        } else {
            stop()
        }
    }

    public func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        lastJump = nil
    }

    private func start() {
        guard monitors.isEmpty else { return }
        refreshBounds()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshBounds()
            }
        }

        if let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.handle(event)
            }
        }) {
            monitors.append(global)
        }

        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.handle(event)
            }
            return event
        }) {
            monitors.append(local)
        }
    }

    private func refreshBounds() {
        displayBounds = CGHelpers.activeDisplays().map(CGDisplayBounds)
        lastJump = nil
    }

    private func handle(_ event: NSEvent) {
        guard displayBounds.count > 1, let cgEvent = event.cgEvent else { return }
        let delta = CGVector(
            dx: cgEvent.getDoubleValueField(.mouseEventDeltaX),
            dy: cgEvent.getDoubleValueField(.mouseEventDeltaY)
        )
        let point = cgEvent.location

        if let jump = lastJump {
            switch jump.step(at: point, delta: delta) {
            case .back(let origin):
                lastJump = nil
                warp(to: origin)
                return
            case .expire:
                lastJump = nil
            case .wait:
                break
            }
        }

        guard let target = EdgeCrossingMath.target(from: point, delta: delta, displays: displayBounds),
              let originRect = displayBounds.first(where: { $0.contains(point) }) else {
            return
        }
        lastJump = EdgeReturnTracker(origin: point, fromRect: originRect, landing: target)
        warp(to: target)
    }

    private func warp(to point: CGPoint) {
        // Zero suppression prevents macOS's default 250ms post-warp pointer freeze.
        CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0
        CGWarpMouseCursorPosition(point)
    }
}
