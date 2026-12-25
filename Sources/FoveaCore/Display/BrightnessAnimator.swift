import Foundation

/// Drives smooth ease-out brightness transitions for a single display on the main run loop.
@MainActor
public final class BrightnessAnimator {
    private var timer: Timer?
    private var currentStep: Int = 0
    private var totalSteps: Int = 0
    private var startValue: Double = 0
    private var targetValue: Double = 0
    private var reportedTargetValue: Double = 0
    private var generation: UInt64 = 0
    private var stepHandler: ((Double, Bool) -> Void)?

    public init() {}

    deinit {
        timer?.invalidate()
    }

    public func cancel() {
        generation &+= 1
        timer?.invalidate()
        timer = nil
        stepHandler = nil
    }

    public var isRunning: Bool {
        timer != nil
    }

    public var currentGeneration: UInt64 {
        generation
    }

    /// Target of an active transition, or `nil` when idle.
    public var pendingTarget: Double? {
        timer == nil ? nil : reportedTargetValue
    }

    public func updatePendingTarget(_ value: Double, generation expected: UInt64) {
        guard timer != nil, generation == expected else { return }
        reportedTargetValue = value
    }

    public static func easeOutProgress(_ progress: Double) -> Double {
        let clamped = min(1.0, max(0.0, progress))
        return 1.0 - pow(1.0 - clamped, 2.0)
    }

    /// Runs `handler(value, isLast)` per frame on the main actor.
    public func animate(
        from: Double,
        to: Double,
        reportedTarget: Double? = nil,
        steps: Int,
        duration: TimeInterval,
        handler: @escaping @MainActor (Double, Bool) -> Void
    ) {
        cancel()

        guard abs(to - from) > 0.001, steps > 1, duration > 0 else {
            handler(to, true)
            return
        }

        let clampedSteps = max(2, steps)
        currentStep = 0
        totalSteps = clampedSteps
        startValue = from
        targetValue = to
        reportedTargetValue = reportedTarget ?? to
        stepHandler = handler
        let interval = max(0.004, duration / Double(clampedSteps))

        // Common run-loop mode keeps transitions smooth during menu tracking and scrolling.
        let scheduled = Timer(timeInterval: interval, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else {
                    t.invalidate()
                    return
                }
                self.tick(timer: t)
            }
        }
        timer = scheduled
        RunLoop.main.add(scheduled, forMode: .common)
    }

    private func tick(timer activeTimer: Timer) {
        currentStep += 1
        let progress = Double(currentStep) / Double(totalSteps)
        let eased = Self.easeOutProgress(progress)
        let value = startValue + (targetValue - startValue) * eased
        let isLast = currentStep >= totalSteps
        if isLast {
            activeTimer.invalidate()
            timer = nil
        }
        let handler = stepHandler
        if isLast {
            stepHandler = nil
        }
        handler?(isLast ? targetValue : value, isLast)
    }
}
