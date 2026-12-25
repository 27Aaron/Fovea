import Foundation
import Darwin

public enum PrivateFramework {
    public static let displayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    public static let coreDisplay = "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay"
    public static let skyLight = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    public static let ioKit = "/System/Library/Frameworks/IOKit.framework/IOKit"
    public static let coreGraphics = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
    public static let monitorPanel = "/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel"
    public static let coreBrightness = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
}

private final class PrivateFrameworkHandleCache: @unchecked Sendable {
    static let shared = PrivateFrameworkHandleCache()

    private let lock = NSLock()
    private var handles: [String: UnsafeMutableRawPointer?] = [:]

    func handle(for path: String) -> UnsafeMutableRawPointer? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = handles[path] {
            return cached
        }
        let opened = dlopen(path, RTLD_LAZY)
        handles.updateValue(opened, forKey: path)
        return opened
    }
}

public func privateSymbol<T>(_ framework: String, _ name: String, as _: T.Type) -> T? {
    guard let handle = PrivateFrameworkHandleCache.shared.handle(for: framework),
          let symbol = dlsym(handle, name) else {
        return nil
    }
    return unsafeBitCast(symbol, to: T.self)
}
