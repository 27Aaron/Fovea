import Foundation
import Darwin

private let _slsGetAppearanceTheme = privateSymbol(
    PrivateFramework.skyLight,
    "SLSGetAppearanceThemeLegacy",
    as: (@convention(c) () -> Bool).self
)

private let _slsSetAppearanceTheme = privateSymbol(
    PrivateFramework.skyLight,
    "SLSSetAppearanceThemeLegacy",
    as: (@convention(c) (Bool) -> Void).self
)

private let _slsSetAppearanceThemeNotifying = privateSymbol(
    PrivateFramework.skyLight,
    "SLSSetAppearanceThemeNotifying",
    as: (@convention(c) (Bool, Bool) -> Void).self
)

private struct SendableClientBox: @unchecked Sendable {
    let value: NSObject?
}

/// Manages system Dark Mode, Night Shift, and True Tone via runtime-loaded private frameworks.
@MainActor
public final class CoreBrightnessService {
    public static let shared = CoreBrightnessService()

    public private(set) var darkModeEnabled: Bool = false
    public private(set) var nightShiftEnabled: Bool = false
    public private(set) var trueToneEnabled: Bool = false
    public private(set) var nightShiftAvailable: Bool = false
    public private(set) var trueToneAvailable: Bool = false

    public var darkModeAvailable: Bool {
        _slsGetAppearanceTheme != nil && _slsSetAppearanceTheme != nil
    }

    private var blueLightClient: NSObject?
    private var trueToneClient: NSObject?
    private var lastDarkModeSetAt: Date = .distantPast
    nonisolated(unsafe) private var themeObserver: NSObjectProtocol?

    private init() {
        if dlopen(PrivateFramework.coreBrightness, RTLD_LAZY) != nil {
            if let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type {
                blueLightClient = cls.init()
                nightShiftAvailable = true
            }
            if let cls = NSClassFromString("CBTrueToneClient") as? NSObject.Type {
                let client = cls.init()
                trueToneClient = client
                trueToneAvailable = Self.isTrueToneAvailable(client)
            }
        }
        refresh()
        observeSystemChanges()
    }

    deinit {
        if let observer = themeObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    public func refresh() {
        let blueBox = SendableClientBox(value: blueLightClient)
        let ttBox = SendableClientBox(value: trueToneClient)
        DispatchQueue.global(qos: .userInitiated).async {
            var nightShift: Bool?
            if let client = blueBox.value {
                var buffer = [UInt8](repeating: 0, count: 64)
                let selector = NSSelectorFromString("getBlueLightStatus:")
                if client.responds(to: selector) {
                    typealias StatusFn = @convention(c) (NSObject, Selector, UnsafeMutableRawPointer) -> Bool
                    let ok = buffer.withUnsafeMutableBytes { ptr in
                        unsafeBitCast(client.method(for: selector), to: StatusFn.self)(
                            client,
                            selector,
                            ptr.baseAddress!
                        )
                    }
                    if ok {
                        nightShift = buffer[1] != 0
                    }
                }
            }

            var trueTone: Bool?
            var ttAvailable = false
            if let client = ttBox.value {
                ttAvailable = Self.isTrueToneAvailable(client)
                if ttAvailable {
                    trueTone = Self.boolCall(client, "enabled")
                }
            }

            let dark = _slsGetAppearanceTheme?()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let selfRef = CoreBrightnessService.shared
                    var changed = false
                    if let nightShift, selfRef.nightShiftEnabled != nightShift {
                        selfRef.nightShiftEnabled = nightShift
                        changed = true
                    }
                    if selfRef.trueToneAvailable != ttAvailable {
                        selfRef.trueToneAvailable = ttAvailable
                        changed = true
                    }
                    if let trueTone, selfRef.trueToneEnabled != trueTone {
                        selfRef.trueToneEnabled = trueTone
                        changed = true
                    }
                    if let dark,
                       Date().timeIntervalSince(selfRef.lastDarkModeSetAt) > 3.0,
                       selfRef.darkModeEnabled != dark {
                        selfRef.darkModeEnabled = dark
                        changed = true
                    }
                    if changed {
                        selfRef.postStateChanged()
                    }
                }
            }
        }
    }

    public func setDarkMode(_ enabled: Bool) {
        guard darkModeAvailable else { return }
        darkModeEnabled = enabled
        lastDarkModeSetAt = Date()
        postStateChanged()

        Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let transition = (NSClassFromString("NSGlobalPreferenceTransition") as? NSObject.Type)?
                .perform(NSSelectorFromString("transition"))?
                .takeUnretainedValue() as? NSObject
            if let setNotifying = _slsSetAppearanceThemeNotifying {
                setNotifying(enabled, transition == nil)
            } else {
                _slsSetAppearanceTheme?(enabled)
            }
            if let transition {
                let selector = NSSelectorFromString("postChangeNotification:completionHandler:")
                if transition.responds(to: selector) {
                    typealias PostFn = @convention(c) (
                        NSObject,
                        Selector,
                        Int,
                        @escaping @convention(block) () -> Void
                    ) -> Void
                    unsafeBitCast(transition.method(for: selector), to: PostFn.self)(
                        transition,
                        selector,
                        0,
                        { _ = transition }
                    )
                }
            }
        }
    }

    public func setNightShift(_ enabled: Bool) {
        guard let client = blueLightClient else { return }
        Self.setBoolCall(client, "setEnabled:", enabled)
        nightShiftEnabled = enabled
        postStateChanged()
    }

    public func setTrueTone(_ enabled: Bool) {
        guard let client = trueToneClient, trueToneAvailable else { return }
        Self.setBoolCall(client, "setEnabled:", enabled)
        trueToneEnabled = enabled
        postStateChanged()
    }

    /// Pulses True Tone after wake to clear stale white-point tint on returning external monitors.
    @discardableResult
    public func reassertTrueTone() -> Bool {
        guard let client = trueToneClient,
              Self.isTrueToneAvailable(client),
              Self.boolCall(client, "enabled") else {
            return false
        }
        Self.setBoolCall(client, "setEnabled:", false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let activeClient = self.trueToneClient else { return }
                Self.setBoolCall(activeClient, "setEnabled:", true)
                self.trueToneEnabled = true
                self.postStateChanged()
            }
        }
        return true
    }

    private func observeSystemChanges() {
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }

        let onChange: @convention(block) () -> Void = { [weak self] in
            Task { @MainActor in
                self?.refresh()
            }
        }
        let selector = NSSelectorFromString("setStatusNotificationBlock:")
        for client in [blueLightClient, trueToneClient].compactMap({ $0 }) where client.responds(to: selector) {
            typealias RegisterBlockFn = @convention(c) (
                NSObject,
                Selector,
                @convention(block) () -> Void
            ) -> Void
            unsafeBitCast(client.method(for: selector), to: RegisterBlockFn.self)(client, selector, onChange)
        }
    }

    private func postStateChanged() {
        NotificationCenter.default.post(name: .foveaSystemToolsStateDidChange, object: self)
    }

    private nonisolated static func isTrueToneAvailable(_ client: NSObject) -> Bool {
        boolCall(client, "supported") && boolCall(client, "available")
    }

    private nonisolated static func boolCall(_ obj: NSObject, _ selectorName: String) -> Bool {
        let selector = NSSelectorFromString(selectorName)
        guard obj.responds(to: selector) else { return false }
        typealias GetterFn = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(obj.method(for: selector), to: GetterFn.self)(obj, selector)
    }

    private nonisolated static func setBoolCall(_ obj: NSObject, _ selectorName: String, _ value: Bool) {
        let selector = NSSelectorFromString(selectorName)
        guard obj.responds(to: selector) else { return }
        typealias SetterFn = @convention(c) (NSObject, Selector, Bool) -> Void
        unsafeBitCast(obj.method(for: selector), to: SetterFn.self)(obj, selector, value)
    }
}
