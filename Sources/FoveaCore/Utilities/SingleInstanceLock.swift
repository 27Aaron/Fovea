import Foundation
import Darwin

/// Process-lifetime advisory `flock` guard preventing duplicate app instances.
public final class SingleInstanceLock: @unchecked Sendable {
    public static let shared = SingleInstanceLock()

    private let lock = NSLock()
    private var fileDescriptor: Int32 = -1
    private let lockFilePath: String

    public init(lockFilePath: String = SingleInstanceLock.defaultLockPath) {
        self.lockFilePath = lockFilePath
    }

    deinit {
        release()
    }

    public static var defaultLockPath: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("Fovea", isDirectory: true)
            .appendingPathComponent("fovea.lock")
            .path
    }

    /// Returns `true` if this process acquired exclusive ownership, `false` if another live instance holds it.
    @discardableResult
    public func acquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard fileDescriptor < 0 else { return true }

        let dirURL = URL(fileURLWithPath: lockFilePath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let fd = open(lockFilePath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return true }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }

        _ = ftruncate(fd, 0)
        let pidString = "\(getpid())\n"
        _ = pidString.withCString { ptr in
            write(fd, ptr, strlen(ptr))
        }
        fileDescriptor = fd
        return true
    }

    public func release() {
        lock.lock()
        let fd = fileDescriptor
        fileDescriptor = -1
        lock.unlock()
        if fd >= 0 {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }
    }
}
