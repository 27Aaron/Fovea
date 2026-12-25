import AppKit
import FoveaCore

MainActor.assumeIsolated {
    guard SingleInstanceLock.shared.acquire() else {
        exit(0)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
    SingleInstanceLock.shared.release()
}
