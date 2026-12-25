import Foundation
import os.log

public enum FoveaLogLevel: Int, Comparable, CaseIterable, Sendable {
    case debug = 0
    case info = 1
    case notice = 2
    case warning = 3
    case error = 4

    public static func < (lhs: FoveaLogLevel, rhs: FoveaLogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var tag: String {
        switch self {
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .notice: return "NOTICE"
        case .warning: return "WARN"
        case .error: return "ERROR"
        }
    }

    public var osLogType: OSLogType {
        switch self {
        case .debug: return .debug
        case .info: return .info
        case .notice: return .default
        case .warning: return .default
        case .error: return .error
        }
    }
}

public enum FoveaLogCategory: String, CaseIterable, Sendable {
    case app = "App"
    case display = "Display"
    case power = "DisplayPower"
    case ddc = "DDC"
    case brightness = "Brightness"
    case volume = "Volume"
    case input = "Input"
    case hidpi = "HiDPI"
    case virtualDisplay = "VirtualDisplay"
    case mediaKey = "MediaKey"
    case updater = "Updater"
    case ui = "UI"
}

public enum FoveaBuildInfo {
    public static let gitCommitInfoPlistKey = "FoveaGitCommit"

    public static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    public static func appVersion(bundle: Bundle = .main) -> String {
        if let raw = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "0.1.0"
    }

    public static func gitCommit(bundle: Bundle = .main) -> String {
        if let raw = bundle.object(forInfoDictionaryKey: gitCommitInfoPlistKey) as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "dev"
    }

    public static func osDescription() -> String {
        "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    public static func hardwareModel() -> String {
        sysctlString("hw.model") ?? "Unknown Mac"
    }

    public static func cpuBrand() -> String {
        sysctlString("machdep.cpu.brand_string") ?? architecture
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(bytes: buffer.prefix { $0 != 0 }, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    private static let uuidRegex = try? NSRegularExpression(
        pattern: #"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b"#
    )

    /// Deterministically replaces raw display/system UUIDs with `uuid-1`, `uuid-2`, ... for privacy-safe bug reports.
    public static func anonymizeUUIDs(_ text: String) -> String {
        guard let regex = uuidRegex, !text.isEmpty else { return text }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else { return text }

        var mapping: [String: String] = [:]
        var nextIndex = 1
        var output = ""
        output.reserveCapacity(text.count)
        var cursor = text.startIndex

        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            output.append(contentsOf: text[cursor..<range.lowerBound])
            let raw = String(text[range]).uppercased()
            let token: String
            if let existing = mapping[raw] {
                token = existing
            } else {
                token = "uuid-\(nextIndex)"
                mapping[raw] = token
                nextIndex += 1
            }
            output.append(contentsOf: token)
            cursor = range.upperBound
        }
        output.append(contentsOf: text[cursor..<text.endIndex])
        return output
    }

    public static func startupFingerprintHeader(
        bundle: Bundle = .main,
        versionOverride: String? = nil,
        gitCommitOverride: String? = nil,
        archOverride: String? = nil,
        osOverride: String? = nil
    ) -> String {
        let version = versionOverride ?? appVersion(bundle: bundle)
        let git = gitCommitOverride ?? gitCommit(bundle: bundle)
        let arch = archOverride ?? architecture
        let os = osOverride ?? osDescription()
        return "[BUILD] Fovea v\(version) (git=\(git), arch=\(arch), model=\(hardwareModel()), os=\(os))"
    }
}

public final class FoveaFileLogger: @unchecked Sendable {
    public static let shared = FoveaFileLogger()
    public static let defaultMaxFileSizeBytes: UInt64 = 2 * 1024 * 1024
    public static let defaultMaxBackupCount: Int = 4

    public let logDirectoryURL: URL
    public let activeLogFileURL: URL

    private let fileName: String
    private let maxFileSizeBytes: UInt64
    private let maxBackupCount: Int
    private let mirrorToOSLog: Bool
    private let stateLock = NSLock()
    private var _isDebugEnabled: Bool

    private let queue: DispatchQueue
    private let dateFormatter: DateFormatter
    private let osLoggers: [FoveaLogCategory: Logger]

    private static let tokenRegex: NSRegularExpression? = {
        let pattern = #"(?i)([a-z0-9_]*token["']?\s*[:=]\s*)(?:"([^"\r\n]+)"|'([^'\r\n]+)'|([^\s,;}\]\)&"']+))"#
        return try? NSRegularExpression(pattern: pattern, options: [])
    }()

    public init(
        logDirectory: URL? = nil,
        fileName: String = "fovea.log",
        maxFileSizeBytes: UInt64 = FoveaFileLogger.defaultMaxFileSizeBytes,
        maxBackupCount: Int = FoveaFileLogger.defaultMaxBackupCount,
        debugEnabled: Bool = false,
        mirrorToOSLog: Bool = true
    ) {
        let resolvedDir: URL
        if let logDirectory {
            resolvedDir = logDirectory
        } else if let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
            resolvedDir = libraryURL.appendingPathComponent("Logs/Fovea", isDirectory: true)
        } else {
            resolvedDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("FoveaLogs", isDirectory: true)
        }

        self.logDirectoryURL = resolvedDir
        self.fileName = fileName
        self.activeLogFileURL = resolvedDir.appendingPathComponent(fileName, isDirectory: false)
        self.maxFileSizeBytes = max(1, maxFileSizeBytes)
        self.maxBackupCount = max(0, maxBackupCount)
        self._isDebugEnabled = debugEnabled
        self.mirrorToOSLog = mirrorToOSLog
        self.queue = DispatchQueue(label: "com.fovea.app.file-logger.\(UUID().uuidString)", qos: .utility)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        self.dateFormatter = formatter

        var loggers: [FoveaLogCategory: Logger] = [:]
        for category in FoveaLogCategory.allCases {
            loggers[category] = Logger(subsystem: FoveaLog.subsystem, category: category.rawValue)
        }
        self.osLoggers = loggers
    }

    public var isDebugEnabled: Bool {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _isDebugEnabled
        }
        set {
            stateLock.lock()
            _isDebugEnabled = newValue
            stateLock.unlock()
        }
    }

    public func flush() {
        queue.sync {}
    }

    public func log(_ level: FoveaLogLevel, category: FoveaLogCategory, _ message: @autoclosure () -> String) {
        if level == .debug && !isDebugEnabled {
            return
        }

        let timestamp = Date()
        let sanitized = Self.sanitize(message())

        if mirrorToOSLog, let osLogger = osLoggers[category] {
            osLogger.log(level: level.osLogType, "\(sanitized, privacy: .public)")
        }

        queue.async { [self] in
            let line = formatLine(timestamp: timestamp, level: level, category: category, sanitizedMessage: sanitized)
            guard let data = line.data(using: .utf8) else { return }
            appendDataLocked(data)
        }
    }

    public func debug(_ message: @autoclosure () -> String, category: FoveaLogCategory = .app) {
        log(.debug, category: category, message())
    }

    public func info(_ message: @autoclosure () -> String, category: FoveaLogCategory = .app) {
        log(.info, category: category, message())
    }

    public func notice(_ message: @autoclosure () -> String, category: FoveaLogCategory = .app) {
        log(.notice, category: category, message())
    }

    public func warning(_ message: @autoclosure () -> String, category: FoveaLogCategory = .app) {
        log(.warning, category: category, message())
    }

    public func error(_ message: @autoclosure () -> String, category: FoveaLogCategory = .app) {
        log(.error, category: category, message())
    }

    public static func sanitize(_ message: String) -> String {
        guard let regex = tokenRegex, !message.isEmpty else { return message }
        let nsMessage = message as NSString
        let matches = regex.matches(in: message, options: [], range: NSRange(location: 0, length: nsMessage.length))
        guard !matches.isEmpty else { return message }

        let mutable = NSMutableString(string: message)
        for match in matches.reversed() {
            let prefixRange = match.range(at: 1)
            guard prefixRange.location != NSNotFound else { continue }
            let prefix = nsMessage.substring(with: prefixRange)

            let dqRange = match.range(at: 2)
            let sqRange = match.range(at: 3)
            let bareRange = match.range(at: 4)
            let replacement: String
            if dqRange.location != NSNotFound {
                replacement = "\(prefix)\"\(maskSecret(nsMessage.substring(with: dqRange)))\""
            } else if sqRange.location != NSNotFound {
                replacement = "\(prefix)'\(maskSecret(nsMessage.substring(with: sqRange)))'"
            } else if bareRange.location != NSNotFound {
                replacement = "\(prefix)\(maskSecret(nsMessage.substring(with: bareRange)))"
            } else {
                continue
            }
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }

    private static func maskSecret(_ value: String) -> String {
        value.count > 2 ? "\(value.prefix(2))****" : "****"
    }

    public func logFileURLsOldestFirst() -> [URL] {
        queue.sync { logFileURLsOldestFirstLocked() }
    }

    public func totalLogSizeBytes() -> UInt64 {
        queue.sync { totalLogSizeBytesLocked() }
    }

    public static func formattedByteSize(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 KB" }
        let oneMB: UInt64 = 1024 * 1024
        if bytes < oneMB {
            let kb = max(1, Int((Double(bytes) / 1024.0).rounded()))
            return "\(kb) KB"
        }
        let mb = Double(bytes) / Double(oneMB)
        return String(format: "%.1f MB", locale: Locale(identifier: "en_US_POSIX"), mb)
    }

    public func readRecentLines(maxLines: Int = 200) -> [String] {
        guard maxLines > 0 else { return [] }
        return queue.sync {
            let urls = logFileURLsOldestFirstLocked()
            var collected: [String] = []
            for fileURL in urls.reversed() {
                guard let rawData = try? Data(contentsOf: fileURL) else { continue }
                let content = String(decoding: rawData, as: UTF8.self)
                var fileLines = content.components(separatedBy: "\n")
                if fileLines.last == "" { fileLines.removeLast() }
                if fileLines.isEmpty { continue }
                collected.insert(contentsOf: fileLines, at: 0)
                if collected.count >= maxLines {
                    return Array(collected.suffix(maxLines))
                }
            }
            return collected
        }
    }

    public func exportCombinedLog(header: String? = nil, to destinationURL: URL) throws {
        flush()
        try queue.sync {
            let fm = FileManager.default
            let parentDir = destinationURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: parentDir.path) {
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            }

            var combined = Data()
            let resolvedHeader: String?
            if let header {
                if header.isEmpty {
                    resolvedHeader = nil
                } else if header.contains("[BUILD]") {
                    resolvedHeader = header
                } else {
                    let trimmed = header.hasSuffix("\n") ? String(header.dropLast()) : header
                    resolvedHeader = "\(trimmed)\n\(FoveaBuildInfo.startupFingerprintHeader())"
                }
            } else {
                resolvedHeader = FoveaBuildInfo.startupFingerprintHeader()
            }
            if let resolvedHeader, !resolvedHeader.isEmpty {
                var normalized = resolvedHeader
                if !normalized.hasSuffix("\n") { normalized.append("\n") }
                if let headerData = normalized.data(using: .utf8) {
                    combined.append(headerData)
                }
            }

            for fileURL in logFileURLsOldestFirstLocked() {
                if let chunk = try? Data(contentsOf: fileURL) {
                    combined.append(chunk)
                }
            }

            let rawText = String(decoding: combined, as: UTF8.self)
            let anonymized = FoveaBuildInfo.anonymizeUUIDs(rawText)
            try Data(anonymized.utf8).write(to: destinationURL, options: .atomic)
        }
    }

    public func clearLogs() {
        queue.sync {
            let fm = FileManager.default
            if fm.fileExists(atPath: activeLogFileURL.path) {
                try? fm.removeItem(at: activeLogFileURL)
            }
            if maxBackupCount > 0 {
                for index in 1...maxBackupCount {
                    let backup = backupFileURL(index: index)
                    if fm.fileExists(atPath: backup.path) {
                        try? fm.removeItem(at: backup)
                    }
                }
            }
        }
    }

    private func formatLine(
        timestamp: Date,
        level: FoveaLogLevel,
        category: FoveaLogCategory,
        sanitizedMessage: String
    ) -> String {
        let flattened = sanitizedMessage
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let ts = dateFormatter.string(from: timestamp)
        return "\(ts) [\(level.tag)] [\(category.rawValue)] \(flattened)\n"
    }

    private func backupFileURL(index: Int) -> URL {
        logDirectoryURL.appendingPathComponent("\(fileName).\(index)", isDirectory: false)
    }

    private func logFileURLsOldestFirstLocked() -> [URL] {
        let fm = FileManager.default
        var urls: [URL] = []
        if maxBackupCount > 0 {
            for index in stride(from: maxBackupCount, through: 1, by: -1) {
                let candidate = backupFileURL(index: index)
                if fm.fileExists(atPath: candidate.path) {
                    urls.append(candidate)
                }
            }
        }
        if fm.fileExists(atPath: activeLogFileURL.path) {
            urls.append(activeLogFileURL)
        }
        return urls
    }

    private func fileSizeBytesLocked(at url: URL) -> UInt64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.uint64Value
    }

    private func totalLogSizeBytesLocked() -> UInt64 {
        logFileURLsOldestFirstLocked().reduce(0) { $0 + fileSizeBytesLocked(at: $1) }
    }

    private func appendDataLocked(_ data: Data) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: logDirectoryURL.path) {
            try? fm.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
        }

        let currentSize = fileSizeBytesLocked(at: activeLogFileURL)
        if currentSize > 0 && currentSize + UInt64(data.count) > maxFileSizeBytes {
            rotateFilesLocked()
        }

        if !fm.fileExists(atPath: activeLogFileURL.path) {
            fm.createFile(
                atPath: activeLogFileURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
        }

        do {
            let handle = try FileHandle(forWritingTo: activeLogFileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Silently degrade on disk write errors to keep UI responsive.
        }
    }

    private func rotateFilesLocked() {
        let fm = FileManager.default
        if maxBackupCount == 0 {
            if fm.fileExists(atPath: activeLogFileURL.path) {
                try? fm.removeItem(at: activeLogFileURL)
            }
            return
        }

        let oldestBackup = backupFileURL(index: maxBackupCount)
        if fm.fileExists(atPath: oldestBackup.path) {
            try? fm.removeItem(at: oldestBackup)
        }

        if maxBackupCount >= 2 {
            for index in stride(from: maxBackupCount - 1, through: 1, by: -1) {
                let src = backupFileURL(index: index)
                let dst = backupFileURL(index: index + 1)
                if fm.fileExists(atPath: src.path) {
                    if fm.fileExists(atPath: dst.path) {
                        try? fm.removeItem(at: dst)
                    }
                    try? fm.moveItem(at: src, to: dst)
                }
            }
        }

        let firstBackup = backupFileURL(index: 1)
        if fm.fileExists(atPath: activeLogFileURL.path) {
            if fm.fileExists(atPath: firstBackup.path) {
                try? fm.removeItem(at: firstBackup)
            }
            try? fm.moveItem(at: activeLogFileURL, to: firstBackup)
        }
    }
}
