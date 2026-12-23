import Foundation
import ServiceManagement

@MainActor
public final class LaunchService {
    public static let shared = LaunchService()

    private let settings: AppSettings

    public convenience init() {
        self.init(settings: .shared)
    }

    public init(settings: AppSettings) {
        self.settings = settings
    }

    public var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    public var isEnabled: Bool {
        status == .enabled
    }

    public var requiresApproval: Bool {
        status == .requiresApproval
    }

    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if status == .enabled || status == .requiresApproval {
                try SMAppService.mainApp.unregister()
            }
        }
        settings.launchAtLogin = isEnabled
        TemotoLog.general.info("Launch at login set to \(self.isEnabled, privacy: .public) (status=\(String(describing: self.status), privacy: .public))")
    }

    @discardableResult
    public func toggle() throws -> Bool {
        try setEnabled(!isEnabled)
        return isEnabled
    }

    public func syncSettings() {
        settings.launchAtLogin = isEnabled
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
