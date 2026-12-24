import Foundation

public enum FoveaLogPrivacy: Sendable {
    case `public`
    case `private`
    case auto
}

public struct FoveaLogMessage: ExpressibleByStringLiteral, ExpressibleByStringInterpolation, Sendable {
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

        public mutating func appendInterpolation<T>(_ value: T, privacy: FoveaLogPrivacy = .auto) {
            if privacy == .private {
                output.append("<private>")
            } else {
                output.append(String(describing: value))
            }
        }
    }
}

/// Category logger that forwards to both unified `os.log` and the rolling diagnostic file log.
public struct FoveaCategoryLogger: Sendable {
    public let category: FoveaLogCategory
    private let fileLogger: FoveaFileLogger

    public init(category: FoveaLogCategory, fileLogger: FoveaFileLogger = .shared) {
        self.category = category
        self.fileLogger = fileLogger
    }

    public func debug(_ message: @autoclosure () -> FoveaLogMessage) {
        fileLogger.log(.debug, category: category, message().text)
    }

    public func info(_ message: @autoclosure () -> FoveaLogMessage) {
        fileLogger.log(.info, category: category, message().text)
    }

    public func notice(_ message: @autoclosure () -> FoveaLogMessage) {
        fileLogger.log(.notice, category: category, message().text)
    }

    public func warning(_ message: @autoclosure () -> FoveaLogMessage) {
        fileLogger.log(.warning, category: category, message().text)
    }

    public func error(_ message: @autoclosure () -> FoveaLogMessage) {
        fileLogger.log(.error, category: category, message().text)
    }
}

public enum FoveaLog {
    public static let subsystem = "com.fovea.app"

    public static let general = FoveaCategoryLogger(category: .app)
    public static let display = FoveaCategoryLogger(category: .display)
    public static let ddc = FoveaCategoryLogger(category: .ddc)
    public static let brightness = FoveaCategoryLogger(category: .brightness)
    public static let volume = FoveaCategoryLogger(category: .volume)
    public static let input = FoveaCategoryLogger(category: .input)
    public static let hidpi = FoveaCategoryLogger(category: .hidpi)
    public static let virtualDisplay = FoveaCategoryLogger(category: .virtualDisplay)
    public static let mediaKey = FoveaCategoryLogger(category: .mediaKey)
    public static let ui = FoveaCategoryLogger(category: .ui)
}
