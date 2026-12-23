import Foundation
import os.log

public enum TemotoLog {
    public static let subsystem = "com.temoto.app"

    public static let general = Logger(subsystem: subsystem, category: "general")
    public static let display = Logger(subsystem: subsystem, category: "display")
    public static let ddc = Logger(subsystem: subsystem, category: "ddc")
    public static let brightness = Logger(subsystem: subsystem, category: "brightness")
    public static let volume = Logger(subsystem: subsystem, category: "volume")
    public static let input = Logger(subsystem: subsystem, category: "input")
    public static let hidpi = Logger(subsystem: subsystem, category: "hidpi")
    public static let virtualDisplay = Logger(subsystem: subsystem, category: "virtual-display")
    public static let mediaKey = Logger(subsystem: subsystem, category: "media-key")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
}
