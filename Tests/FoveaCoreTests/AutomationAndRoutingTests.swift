import XCTest
import CoreGraphics
import Carbon.HIToolbox
@testable import FoveaCore

final class AutomationAndRoutingTests: XCTestCase {
    func testMediaKeyBrightnessTargetRouting() {
        let candidates = [
            MediaKeyTargetRouting.BrightnessCandidate(displayID: 1, uuid: "BUILTIN", isVirtual: false),
            MediaKeyTargetRouting.BrightnessCandidate(displayID: 2, uuid: "EXT-A", isVirtual: false),
            MediaKeyTargetRouting.BrightnessCandidate(displayID: 3, uuid: "EXT-B", isVirtual: false),
            MediaKeyTargetRouting.BrightnessCandidate(displayID: 4, uuid: "VIRT", isVirtual: true)
        ]

        XCTAssertEqual(
            MediaKeyTargetRouting.resolveBrightnessTargets(target: .cursor, candidates: candidates, cursorDisplayID: 2),
            [2]
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveBrightnessTargets(target: .all, candidates: candidates, cursorDisplayID: 1),
            [1, 2, 3]
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveBrightnessTargets(
                target: .displays(uuids: ["EXT-A", "EXT-B"]),
                candidates: candidates,
                cursorDisplayID: 1
            ),
            [2, 3]
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveBrightnessTargets(
                target: .displays(uuids: ["MISSING"]),
                candidates: candidates,
                cursorDisplayID: 3
            ),
            [3]
        )
    }

    func testMediaKeyVolumeTargetRouting() {
        let candidates = [
            MediaKeyTargetRouting.VolumeCandidate(displayID: 1, uuid: "BUILTIN", isVolumeEligible: false),
            MediaKeyTargetRouting.VolumeCandidate(displayID: 2, uuid: "EXT-A", isVolumeEligible: true),
            MediaKeyTargetRouting.VolumeCandidate(displayID: 3, uuid: "EXT-B", isVolumeEligible: true)
        ]

        XCTAssertEqual(
            MediaKeyTargetRouting.resolveVolumeTargets(target: .activeOutput, candidates: candidates, activeOutputDisplayID: 2),
            [2]
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveVolumeTargets(target: .activeOutput, candidates: candidates, activeOutputDisplayID: 1),
            []
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveVolumeTargets(target: .allExternal, candidates: candidates, activeOutputDisplayID: nil),
            [2, 3]
        )
        XCTAssertEqual(
            MediaKeyTargetRouting.resolveVolumeTargets(
                target: .displays(uuids: ["EXT-B"]),
                candidates: candidates,
                activeOutputDisplayID: 2
            ),
            [3]
        )
    }

    @MainActor
    func testCrossNamespaceHotkeyDeduplicationAndPersistence() {
        let suiteName = "com.fovea.tests.globalHotkeys.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults, notificationCenter: NotificationCenter())
        let combo = HotkeyBinding.makeValid(
            keyCode: UInt32(kVK_ANSI_B),
            carbonModifiers: HotkeyBinding.controlMask | HotkeyBinding.optionMask
        )!
        let presetID = UUID()

        XCTAssertTrue(settings.setInputHotkeyBinding(combo, for: .dp1))
        XCTAssertEqual(settings.inputHotkeyBinding(for: .dp1), combo)

        XCTAssertTrue(settings.setGlobalActionHotkeyBinding(combo, for: .toggleBuiltinDisplay))
        XCTAssertNil(settings.inputHotkeyBinding(for: .dp1))
        XCTAssertEqual(settings.globalActionHotkeyBinding(for: .toggleBuiltinDisplay), combo)

        XCTAssertTrue(settings.setPresetHotkeyBinding(combo, for: presetID))
        XCTAssertNil(settings.globalActionHotkeyBinding(for: .toggleBuiltinDisplay))
        XCTAssertEqual(settings.presetHotkeyBinding(for: presetID), combo)

        settings.brightnessKeyTarget = .all
        settings.volumeKeyTarget = .allExternal
        XCTAssertEqual(settings.brightnessKeyTarget, .all)
        XCTAssertEqual(settings.volumeKeyTarget, .allExternal)
    }

    func testGlobalActionHotkeyMetadata() {
        let ids = Set(GlobalActionHotkey.allCases.map(\.carbonHotKeyID))
        XCTAssertEqual(ids.count, GlobalActionHotkey.allCases.count)
        XCTAssertTrue(GlobalActionHotkey.brightnessUp.supportsAutoRepeat)
        XCTAssertTrue(GlobalActionHotkey.volumeDown.supportsAutoRepeat)
        XCTAssertFalse(GlobalActionHotkey.muteToggle.supportsAutoRepeat)
        XCTAssertFalse(GlobalActionHotkey.toggleBuiltinDisplay.supportsAutoRepeat)
    }

    func testControlTerminalSanitizerStripsANSIAndControlBytes() {
        let dirty = "Dell \u{1B}[31mU2723QE\u{1B}[0m \u{1B}]0;pwn\u{07}OK\u{08}\u{7F}"
        XCTAssertEqual(FoveaControlSanitizer.stripTerminalEscapes(dirty), "Dell U2723QE OK")
    }

    func testControlDisplaySelectorMatching() {
        let items = [
            FoveaControlDisplaySelector.Item(displayID: 1, uuid: "UUID-BUILTIN", name: "Built-in Retina", isBuiltin: true, isMain: true),
            FoveaControlDisplaySelector.Item(displayID: 2, uuid: "UUID-DELL", name: "Dell U2723QE", isBuiltin: false, isMain: false),
            FoveaControlDisplaySelector.Item(displayID: 3, uuid: "UUID-LG", name: "LG UltraFine", isBuiltin: false, isMain: false)
        ]

        XCTAssertEqual(FoveaControlDisplaySelector.resolve(query: "all", items: items).count, 3)
        XCTAssertEqual(FoveaControlDisplaySelector.resolve(query: "external", items: items).map(\.displayID), [2, 3])
        XCTAssertEqual(FoveaControlDisplaySelector.resolve(query: "builtin", items: items).map(\.displayID), [1])
        XCTAssertEqual(FoveaControlDisplaySelector.resolve(query: "UUID-DELL", items: items).map(\.displayID), [2])
        XCTAssertEqual(FoveaControlDisplaySelector.resolve(query: "ultrafine", items: items).map(\.displayID), [3])
        XCTAssertEqual(FoveaControlDisplaySelector.resolve(query: "2", items: items).map(\.displayID), [2])
        XCTAssertEqual(FoveaControlDisplaySelector.resolve(query: nil, items: items, cursorDisplayID: 3).map(\.displayID), [3])
    }

    func testUnixSocketControlServerRoundTripAndPermissions() throws {
        let sockPath = "/tmp/fovea-test-\(UUID().uuidString.prefix(8)).sock"
        let server = FoveaControlServer(socketPath: sockPath)
        server.customHandler = { req in
            FoveaControlResponse(ok: true, message: "echo:\(req.command):\(req.intValue ?? -1)")
        }
        XCTAssertTrue(server.start())
        defer { server.stop() }

        let attrs = try FileManager.default.attributesOfItem(atPath: sockPath)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        let resp = try FoveaControlClient.send(
            FoveaControlRequest(command: "brightness.set", display: "all", intValue: 75),
            socketPath: sockPath
        )
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.message, "echo:brightness.set:75")
    }

    func testLocalizationLanguageResolutionAndBundleLookup() throws {
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: "en", systemLanguages: ["zh-Hans-CN"]),
            "en"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["zh-TW", "en-US"]),
            "zh-Hant"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["en-US"]),
            "en"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["zh-Hans-CN"]),
            "zh-Hans"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["ja-JP"]),
            "ja"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["ko-KR"]),
            "ko"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["de-AT"]),
            "de"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["fr-CA"]),
            "fr"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["es-MX"]),
            "es"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["pt-PT"]),
            "pt-BR"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["ru-RU"]),
            "ru"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["it-IT"]),
            "it"
        )
        XCTAssertEqual(
            FoveaL10n.resolveLanguageCode(preferredOverride: nil, systemLanguages: ["nl-NL"]),
            "en"
        )

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fovea-l10n-\(UUID().uuidString).bundle", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let enDir = tmpRoot.appendingPathComponent("en.lproj", isDirectory: true)
        let zhDir = tmpRoot.appendingPathComponent("zh-Hans.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: enDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: zhDir, withIntermediateDirectories: true)

        try "\"panel.display_count\" = \"%d Displays\";\n".write(
            to: enDir.appendingPathComponent("Localizable.strings"),
            atomically: true,
            encoding: .utf8
        )
        try "\"panel.display_count\" = \"%d 台\";\n".write(
            to: zhDir.appendingPathComponent("Localizable.strings"),
            atomically: true,
            encoding: .utf8
        )

        let testBundle = try XCTUnwrap(Bundle(url: tmpRoot))
        XCTAssertEqual(
            FoveaL10n.trFormat("panel.display_count", default: "%d 台", bundle: testBundle, languageOverride: "en", 3),
            "3 Displays"
        )
        XCTAssertEqual(
            FoveaL10n.trFormat("panel.display_count", default: "%d 台", bundle: testBundle, languageOverride: "zh-Hans", 3),
            "3 台"
        )
    }
}
