import AppIntents
import Foundation
import FoveaCore

enum FoveaShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .failed(let message):
            return LocalizedStringResource(stringLiteral: message)
        }
    }
}

private func runControlRequest(_ request: FoveaControlRequest) async throws -> String {
    let response = await FoveaControlServer.shared.handle(request)
    if response.ok {
        return response.message ?? "已完成"
    }
    throw FoveaShortcutError.failed(response.error ?? "操作失败")
}

struct FoveaPresetEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "显示器预设")
    static var defaultQuery = FoveaPresetEntityQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name))
    }
}

struct FoveaPresetEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [FoveaPresetEntity] {
        let wanted = Set(identifiers.map { $0.lowercased() })
        return await MainActor.run {
            PresetService.shared.presets
                .filter { wanted.contains($0.id.uuidString.lowercased()) || wanted.contains($0.name.lowercased()) }
                .map { FoveaPresetEntity(id: $0.id.uuidString, name: $0.name) }
        }
    }

    func suggestedEntities() async throws -> [FoveaPresetEntity] {
        await MainActor.run {
            PresetService.shared.presets.map {
                FoveaPresetEntity(id: $0.id.uuidString, name: $0.name)
            }
        }
    }
}

enum FoveaRotationOption: String, AppEnum {
    case deg0 = "0"
    case deg90 = "90"
    case deg180 = "180"
    case deg270 = "270"

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "旋转角度")
    static var caseDisplayRepresentations: [FoveaRotationOption: DisplayRepresentation] = [
        .deg0: "0°（标准）",
        .deg90: "90°",
        .deg180: "180°",
        .deg270: "270°"
    ]
}

enum FoveaKeepAwakeDurationOption: String, AppEnum {
    case indefinite
    case minutes15 = "15m"
    case minutes30 = "30m"
    case hour1 = "1h"
    case hours2 = "2h"
    case hours4 = "4h"
    case hours8 = "8h"

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "保持唤醒时长")
    static var caseDisplayRepresentations: [FoveaKeepAwakeDurationOption: DisplayRepresentation] = [
        .indefinite: "持续保持唤醒",
        .minutes15: "15 分钟",
        .minutes30: "30 分钟",
        .hour1: "1 小时",
        .hours2: "2 小时",
        .hours4: "4 小时",
        .hours8: "8 小时"
    ]
}

struct SetBrightnessIntent: AppIntent {
    static var title: LocalizedStringResource = "设置显示器亮度"
    static var description = IntentDescription("设置指定显示器或全部显示器的亮度百分比（0–200）。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "亮度（%）", default: 70, inclusiveRange: (0, 200))
    var level: Int

    @Parameter(title: "目标显示器（名称、all、builtin、external 或留空）")
    var display: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "brightness.set", display: display, intValue: level)
        )
        return .result(value: msg)
    }
}

struct AdjustBrightnessIntent: AppIntent {
    static var title: LocalizedStringResource = "增减显示器亮度"
    static var description = IntentDescription("按步进提高或降低目标显示器亮度。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "提高亮度", default: true)
    var increase: Bool

    @Parameter(title: "目标显示器")
    var display: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "brightness.step", display: display, flag: increase)
        )
        return .result(value: msg)
    }
}

struct SetVolumeIntent: AppIntent {
    static var title: LocalizedStringResource = "设置显示器音量"
    static var description = IntentDescription("通过 DDC/CI 设置外接显示器音量（0–100）。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "音量（%）", default: 50, inclusiveRange: (0, 100))
    var level: Int

    @Parameter(title: "目标显示器")
    var display: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "volume.set", display: display, intValue: level)
        )
        return .result(value: msg)
    }
}

struct ToggleMuteIntent: AppIntent {
    static var title: LocalizedStringResource = "切换显示器静音"
    static var description = IntentDescription("切换或设置外接显示器硬件静音状态。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "目标显示器")
    var display: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "volume.mute", display: display)
        )
        return .result(value: msg)
    }
}

struct SwitchInputSourceIntent: AppIntent {
    static var title: LocalizedStringResource = "切换显示器信号源"
    static var description = IntentDescription("通过 DDC/CI 切换外接显示器输入信号源（如 HDMI 1、USB-C 或 0x11）。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "信号源名称或端口码")
    var source: String

    @Parameter(title: "目标显示器")
    var display: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "input.set", display: display, value: source)
        )
        return .result(value: msg)
    }
}

struct ApplyPresetIntent: AppIntent {
    static var title: LocalizedStringResource = "应用多屏预设"
    static var description = IntentDescription("一键应用已保存的 Fovea 多屏配置预设。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "预设")
    var preset: FoveaPresetEntity

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "preset.apply", value: preset.id)
        )
        return .result(value: msg)
    }
}

struct SetHDRIntent: AppIntent {
    static var title: LocalizedStringResource = "开关显示器 HDR"
    static var description = IntentDescription("为支持 HDR 的显示器开启或关闭高动态范围模式。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "开启 HDR", default: true)
    var enabled: Bool

    @Parameter(title: "目标显示器")
    var display: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "hdr.set", display: display, flag: enabled)
        )
        return .result(value: msg)
    }
}

struct SetExtraBrightnessIntent: AppIntent {
    static var title: LocalizedStringResource = "开关 EDR 超亮增幅"
    static var description = IntentDescription("开启或关闭突破 100% 限制的 EDR 超亮增幅。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "开启超亮增幅", default: true)
    var enabled: Bool

    @Parameter(title: "目标显示器")
    var display: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "boost.set", display: display, flag: enabled)
        )
        return .result(value: msg)
    }
}

struct SetRotationIntent: AppIntent {
    static var title: LocalizedStringResource = "设置屏幕旋转角度"
    static var description = IntentDescription("将目标显示器旋转至 0°、90°、180° 或 270°。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "角度", default: .deg0)
    var angle: FoveaRotationOption

    @Parameter(title: "目标显示器")
    var display: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "rotation.set", display: display, intValue: Int(angle.rawValue))
        )
        return .result(value: msg)
    }
}

struct SetDarkModeIntent: AppIntent {
    static var title: LocalizedStringResource = "开关系统深色模式"
    static var description = IntentDescription("开启或关闭 macOS 深色外观。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "开启深色模式", default: true)
    var enabled: Bool

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "tools.darkmode", flag: enabled)
        )
        return .result(value: msg)
    }
}

struct SetNightShiftIntent: AppIntent {
    static var title: LocalizedStringResource = "开关夜览模式"
    static var description = IntentDescription("开启或关闭 macOS 夜览护眼色温。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "开启夜览", default: true)
    var enabled: Bool

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "tools.nightshift", flag: enabled)
        )
        return .result(value: msg)
    }
}

struct SetKeepAwakeIntent: AppIntent {
    static var title: LocalizedStringResource = "开关保持唤醒"
    static var description = IntentDescription("阻止显示器熄屏或系统休眠，可指定自动到期时长。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "保持唤醒", default: true)
    var enabled: Bool

    @Parameter(title: "时长", default: .indefinite)
    var duration: FoveaKeepAwakeDurationOption

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let msg = try await runControlRequest(
            FoveaControlRequest(command: "tools.keepawake", value: duration.rawValue, flag: enabled)
        )
        return .result(value: msg)
    }
}

struct FoveaAppShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ApplyPresetIntent(),
            phrases: [
                "用 \(.applicationName) 应用显示器预设",
                "Apply display preset with \(.applicationName)"
            ],
            shortTitle: "应用多屏预设",
            systemImageName: "rectangle.3.group"
        )
        AppShortcut(
            intent: SetBrightnessIntent(),
            phrases: [
                "用 \(.applicationName) 调节显示器亮度",
                "Set display brightness with \(.applicationName)"
            ],
            shortTitle: "设置显示器亮度",
            systemImageName: "sun.max.fill"
        )
        AppShortcut(
            intent: SetKeepAwakeIntent(),
            phrases: [
                "用 \(.applicationName) 保持唤醒",
                "Toggle Keep Awake with \(.applicationName)"
            ],
            shortTitle: "保持唤醒",
            systemImageName: "bolt.shield"
        )
    }
}
