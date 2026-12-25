import XCTest
@testable import FoveaCore

@MainActor
final class BrightnessEnhancementTests: XCTestCase {
    private func makeIsolatedSettings() -> AppSettings {
        let suiteName = "com.fovea.tests.brightness.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return AppSettings(defaults: defaults, notificationCenter: NotificationCenter())
    }

    func testBrightnessAnimatorEaseOutCurve() {
        XCTAssertEqual(BrightnessAnimator.easeOutProgress(0.0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(BrightnessAnimator.easeOutProgress(0.5), 0.75, accuracy: 0.0001)
        XCTAssertEqual(BrightnessAnimator.easeOutProgress(1.0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(BrightnessAnimator.easeOutProgress(-0.5), 0.0, accuracy: 0.0001)
        XCTAssertEqual(BrightnessAnimator.easeOutProgress(2.0), 1.0, accuracy: 0.0001)
    }

    func testBrightnessAnimatorImmediateCompletionForSingleStepOrTinyDelta() {
        let animator = BrightnessAnimator()
        var received: [(Double, Bool)] = []

        animator.animate(from: 50.0, to: 50.0002, steps: 10, duration: 0.1) { value, isLast in
            received.append((value, isLast))
        }
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].0, 50.0002, accuracy: 0.0001)
        XCTAssertTrue(received[0].1)
        XCTAssertNil(animator.pendingTarget)

        received.removeAll()
        animator.animate(from: 10.0, to: 80.0, steps: 1, duration: 0.1) { value, isLast in
            received.append((value, isLast))
        }
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].0, 80.0, accuracy: 0.0001)
        XCTAssertTrue(received[0].1)
    }

    func testBrightnessAnimatorProgressesAndCompletesAtExactTarget() {
        let animator = BrightnessAnimator()
        let exp = expectation(description: "animation completes")
        var values: [Double] = []

        animator.animate(from: 20.0, to: 80.0, reportedTarget: 80.0, steps: 4, duration: 0.04) { value, isLast in
            values.append(value)
            if isLast {
                exp.fulfill()
            }
        }

        XCTAssertEqual(animator.pendingTarget, 80.0)
        let gen = animator.currentGeneration
        animator.updatePendingTarget(82.0, generation: gen)
        XCTAssertEqual(animator.pendingTarget, 82.0)
        animator.updatePendingTarget(90.0, generation: gen &+ 1)
        XCTAssertEqual(animator.pendingTarget, 82.0)

        wait(for: [exp], timeout: 1.0)
        XCTAssertEqual(values.count, 4)
        XCTAssertEqual(values.last ?? -1, 80.0, accuracy: 0.0001)
        XCTAssertNil(animator.pendingTarget)
        XCTAssertFalse(animator.isRunning)
    }

    func testBrightnessAnimatorCancelStopsPendingTicks() {
        let animator = BrightnessAnimator()
        var fireCount = 0
        let genBefore = animator.currentGeneration

        animator.animate(from: 0.0, to: 100.0, steps: 20, duration: 0.4) { _, _ in
            fireCount += 1
        }
        XCTAssertTrue(animator.isRunning)
        XCTAssertGreaterThan(animator.currentGeneration, genBefore)

        animator.cancel()
        XCTAssertFalse(animator.isRunning)
        XCTAssertNil(animator.pendingTarget)

        let waitExp = expectation(description: "no ticks after cancel")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            waitExp.fulfill()
        }
        wait(for: [waitExp], timeout: 1.0)
        XCTAssertEqual(fireCount, 0)
    }

    func testSmoothBrightnessSettingDefaultsTrueAndPersists() {
        let settings = makeIsolatedSettings()
        XCTAssertTrue(settings.smoothBrightnessChanges)
        settings.smoothBrightnessChanges = false
        XCTAssertFalse(settings.smoothBrightnessChanges)
        settings.smoothBrightnessChanges = true
        XCTAssertTrue(settings.smoothBrightnessChanges)
    }

    func testBrightnessRoutePolicyPrioritizesNativeAndHDRRouting() {
        XCTAssertEqual(
            BrightnessRoutePolicy.resolve(
                isBuiltin: true,
                isAppleNativeDisplay: false,
                isVirtual: false,
                ddcDisabledByUser: true,
                brightnessSoftwareForced: true,
                isHDRActive: true,
                canUseNativeBrightness: false,
                ddcAvailable: false
            ),
            .native
        )

        XCTAssertEqual(
            BrightnessRoutePolicy.resolve(
                isBuiltin: false,
                isAppleNativeDisplay: false,
                isVirtual: false,
                ddcDisabledByUser: false,
                brightnessSoftwareForced: false,
                isHDRActive: true,
                canUseNativeBrightness: true,
                ddcAvailable: true
            ),
            .hdrNative
        )

        XCTAssertEqual(
            BrightnessRoutePolicy.resolve(
                isBuiltin: false,
                isAppleNativeDisplay: false,
                isVirtual: false,
                ddcDisabledByUser: false,
                brightnessSoftwareForced: false,
                isHDRActive: true,
                canUseNativeBrightness: false,
                ddcAvailable: true
            ),
            .hdrSoftware
        )

        XCTAssertEqual(
            BrightnessRoutePolicy.resolve(
                isBuiltin: false,
                isAppleNativeDisplay: false,
                isVirtual: false,
                ddcDisabledByUser: false,
                brightnessSoftwareForced: true,
                isHDRActive: false,
                canUseNativeBrightness: false,
                ddcAvailable: true
            ),
            .software
        )

        XCTAssertEqual(
            BrightnessRoutePolicy.resolve(
                isBuiltin: false,
                isAppleNativeDisplay: false,
                isVirtual: false,
                ddcDisabledByUser: false,
                brightnessSoftwareForced: false,
                isHDRActive: false,
                canUseNativeBrightness: false,
                ddcAvailable: nil
            ),
            .ddc
        )
    }

    func testBrightnessSoftwareForcedSettingPersistsPerUUID() {
        let settings = makeIsolatedSettings()
        XCTAssertFalse(settings.isBrightnessSoftwareForced(for: "uuid-a"))
        settings.setBrightnessSoftwareForced(true, for: "uuid-a")
        XCTAssertTrue(settings.isBrightnessSoftwareForced(for: "uuid-a"))
        XCTAssertFalse(settings.isBrightnessSoftwareForced(for: "uuid-b"))
        settings.setBrightnessSoftwareForced(false, for: "uuid-a")
        XCTAssertFalse(settings.isBrightnessSoftwareForced(for: "uuid-a"))
    }

    func testBrightnessBoostMathMappingAndClamping() {
        XCTAssertEqual(BrightnessBoostMath.sliderMax(potentialHeadroom: 1.0), 100)
        XCTAssertEqual(BrightnessBoostMath.sliderMax(potentialHeadroom: 1.05), 100)
        XCTAssertEqual(BrightnessBoostMath.sliderMax(potentialHeadroom: 1.6), 160)
        XCTAssertEqual(BrightnessBoostMath.sliderMax(potentialHeadroom: 3.5), 200)

        XCTAssertEqual(
            BrightnessBoostMath.overlayFactor(brightness: 100, sliderMax: 160, currentEDR: 1.6, potentialHeadroom: 1.6),
            1.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            BrightnessBoostMath.overlayFactor(brightness: 130, sliderMax: 160, currentEDR: 1.0, potentialHeadroom: 1.6),
            BrightnessBoostMath.pendingHDRBrightnessFactor,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            BrightnessBoostMath.overlayFactor(brightness: 160, sliderMax: 160, currentEDR: 1.6, potentialHeadroom: 1.6),
            1.6,
            accuracy: 0.0001
        )

        XCTAssertEqual(BrightnessBoostMath.externalBoostFactor(brightness: 100, sliderMax: 160), 1.0, accuracy: 0.0001)
        let maxExt = BrightnessBoostMath.externalBoostFactor(brightness: 160, sliderMax: 160)
        XCTAssertEqual(maxExt, pow(4.0, 1.0 / 2.2), accuracy: 0.0001)
    }

    func testGammaTableBoostScalingPreservesHeadroomAboveOne() {
        let identity = GammaTable.identity(size: 5)
        let boosted = identity.scaledForBoost(by: 1.5)
        XCTAssertEqual(boosted.red[0], 0.0, accuracy: 0.0001)
        XCTAssertEqual(boosted.red[4], 1.5, accuracy: 0.0001)
        XCTAssertEqual(boosted.green[2], 0.75, accuracy: 0.0001)
    }

    func testBrightnessMathStepsIntoBoostRegion() {
        XCTAssertEqual(BrightnessMath.nextStep(from: 100, up: true, fine: false, maxBrightness: 160), 106)
        XCTAssertEqual(BrightnessMath.nextStep(from: 158, up: true, fine: false, maxBrightness: 160), 160)
        XCTAssertEqual(BrightnessMath.nextStep(from: 106, up: false, fine: false, maxBrightness: 160), 100)
        XCTAssertEqual(BrightnessMath.nextStep(from: 100, up: false, fine: false, maxBrightness: 160), 94)

        let info = DisplayInfo(
            displayID: 99,
            displayUUID: "boost-uuid",
            name: "XDR",
            vendorID: 0x0610,
            productID: 0xA050,
            isBuiltin: true,
            brightness: 140,
            maxBrightness: 160
        )
        XCTAssertEqual(info.brightness, 140)
        info.maxBrightness = 100
        XCTAssertEqual(info.brightness, 100)
    }
}
