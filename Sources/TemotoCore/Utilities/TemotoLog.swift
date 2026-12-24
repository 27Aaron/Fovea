import Foundation

public enum TemotoLogPrivacy: Sendable {
    case `public`
    case `private`
    case auto
}

public struct TemotoLogMessage: ExpressibleByStringLiteral, ExpressibleByStringInterpolation, Sendable {
    public let text: String

    public init(stringLiteral value: String) {
        self.text = value
    }

    public init(stringInterpolation: StringInterpolation) {
        self.text = stringInterpolation.output
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        var output = ""

        public init(literalCapacity: Int, interpolationCount: Int) {
            output.reserveCapacity(literalCapacity + interpolationCount * 16)
        }

        public mutating func appendLiteral(_ literal: String) {
            output.append(literal)
        }

        public mutating func appendInterpolation<T>(_ value: T, privacy: TemotoLogPrivacy = .auto) {
            if privacy == .private {
                output.append("<private>")
            } else {
                output.append(String(describing: value))
            }
        }
    }
}

/// Category logger that forwards to both unified `os.log` and the rolling diagnostic file log.
public struct TemotoCategoryLogger: Sendable {
    public let category: TemotoLogCategory
    private let fileLogger: TemotoFileLogger

    public init(category: TemotoLogCategory, fileLogger: TemotoFileLogger = .shared) {
        self.category = category
        self.fileLogger = fileLogger
    }

    public func debug(_ message: @autoclosure () -> TemotoLogMessage) {
        fileLogger.log(.debug, category: category, message().text)
    }

    public func info(_ message: @autoclosure () -> TemotoLogMessage) {
        fileLogger.log(.info, category: category, message().text)
    }

    public func notice(_ message: @autoclosure () -> TemotoLogMessage) {
        fileLogger.log(.notice, category: category, message().text)
    }

    public func warning(_ message: @autoclosure () -> TemotoLogMessage) {
        fileLogger.log(.warning, category: category, message().text)
    }

    public func error(_ message: @autoclosure () -> TemotoLogMessage) {
        fileLogger.log(.error, category: category, message().text)
    }
}

public enum TemotoLog {
    public static let subsystem = "com.temoto.app"

    public static let general = TemotoCategoryLogger(category: .app)
    public static let display = TemotoCategoryLogger(category: .display)
    public static let ddc = TemotoCategoryLogger(category: .ddc)
    public static let brightness = TemotoCategoryLogger(category: .brightness)
    public static let volume = TemotoCategoryLogger(category: .volume)
    public static let input = TemotoCategoryLogger(category: .input)
    public static let hidpi = TemotoCategoryLogger(category: .hidpi)
    public static let virtualDisplay = TemotoCategoryLogger(category: .virtualDisplay)
    public static let mediaKey = TemotoCategoryLogger(category: .mediaKey)
    public static let ui = TemotoCategoryLogger(category: .ui)
}
