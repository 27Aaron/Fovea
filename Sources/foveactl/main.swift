import Foundation
import FoveaCore

struct ParsedCLI {
    var jsonOutput = false
    var socketPath = FoveaControlSocketPath.defaultPath
    var display: String?
    var positionals: [String] = []
}

private func parseArguments(_ args: [String]) -> ParsedCLI {
    var parsed = ParsedCLI()
    var i = 0
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "--json":
            parsed.jsonOutput = true
        case "--socket":
            if i + 1 < args.count {
                i += 1
                parsed.socketPath = args[i]
            }
        case "-d", "--display":
            if i + 1 < args.count {
                i += 1
                parsed.display = args[i]
            }
        default:
            parsed.positionals.append(arg)
        }
        i += 1
    }
    return parsed
}

private func parseBoolToken(_ token: String?) -> Bool? {
    guard let lower = token?.lowercased() else { return nil }
    switch lower {
    case "on", "true", "1", "enable", "enabled", "hide": return true
    case "off", "false", "0", "disable", "disabled", "show": return false
    default: return nil
    }
}

private func clean(_ text: String) -> String {
    FoveaControlSanitizer.stripTerminalEscapes(text)
}

private func formatHelpRows(_ rows: [(String, String)], indent: Int = 2, gap: Int = 3) -> String {
    let width = rows.map { $0.0.count }.max() ?? 0
    let prefix = String(repeating: " ", count: indent)
    return rows.map { left, right in
        let pad = String(repeating: " ", count: max(gap, width - left.count + gap))
        return "\(prefix)\(left)\(pad)\(right)"
    }.joined(separator: "\n")
}

private func printUsage() {
    let options = formatHelpRows([
        ("--json", "Output machine-readable JSON"),
        ("-d, --display <target>", "Display name, UUID, ID, builtin, external, main, cursor, or all"),
        ("--socket <path>", "Override Unix socket path")
    ])

    let commands = formatHelpRows([
        ("status", "Show displays, presets, and system tools"),
        ("displays", "List connected displays"),
        ("brightness [get|set <0-200>|up|down]", "Get or adjust brightness"),
        ("volume [get|set <0-100>|up|down|mute]", "Get, adjust, or mute volume (mute [on|off])"),
        ("input [list|set <name|hex>]", "List or switch DDC input source"),
        ("hdr <on|off>", "Toggle display HDR mode"),
        ("boost <on|off>", "Toggle Extra Brightness (EDR boost)"),
        ("rotation <0|90|180|270>", "Rotate display"),
        ("main <display>", "Set main display"),
        ("notch <hide|show>", "Toggle built-in notch hiding"),
        ("power <on|off|restore>", "Disable/enable display or restore all"),
        ("preset <list|apply|save|delete> [name]", "Manage multi-display presets"),
        ("virtual <list|create|delete> [args...]", "Manage virtual displays (create <name> <w> <h> [hz])"),
        ("dark-mode [on|off|toggle]", "Control macOS Dark Mode"),
        ("night-shift [on|off|toggle]", "Control Night Shift"),
        ("true-tone [on|off|toggle]", "Control True Tone"),
        ("keep-awake [on|off|toggle] [duration]", "Prevent sleep (15m|30m|1h|2h|4h|8h)"),
        ("refresh", "Refresh displays and DDC state"),
        ("skill install <claude|codex>", "Install foveactl agent skill")
    ])

    let text = """
    foveactl - Control Fovea from scripts, launchers, and AI agents

    Usage:
      foveactl [options] <command> [args...]

    Options:
    \(options)

    Commands:
    \(commands)
    """
    print(text)
}

private func foveaSkillMarkdown() -> String {
    """
    ---
    name: fovea
    description: Control macOS displays via foveactl (brightness, volume, DDC inputs, HDR, rotation, presets, virtual displays, Dark Mode, Night Shift, True Tone, Keep Awake).
    ---

    # Fovea Display Control (`foveactl`)

    Use `foveactl --json` whenever querying display state or applying display changes while Fovea.app is running.

    ## Common Commands
    - Inspect all displays and tools: `foveactl --json status`
    - Set brightness: `foveactl brightness set 75 --display all` (or `--display "Dell"`)
    - Switch DDC input: `foveactl input list --display external` then `foveactl input set HDMI1 --display external`
    - Apply or save presets: `foveactl preset list`, `foveactl preset apply "Work"`, `foveactl preset save "Evening"`
    - Toggle HDR / Extra Brightness: `foveactl hdr on --display external`, `foveactl boost on --display builtin`
    - System tools: `foveactl dark-mode toggle`, `foveactl night-shift on`, `foveactl keep-awake on 2h`
    - Virtual displays: `foveactl virtual create "Stream" 1920 1080 60`, `foveactl virtual delete "Stream"`

    ## Binary Path
    If `foveactl` is not on `PATH`, invoke `/Applications/Fovea.app/Contents/MacOS/foveactl`.
    """
}

private func installAgentSkill(target: String) -> Int32 {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let dir: URL
    switch target.lowercased() {
    case "claude":
        dir = home.appendingPathComponent(".claude/skills/fovea", isDirectory: true)
    case "codex":
        dir = home.appendingPathComponent(".codex/skills/fovea", isDirectory: true)
    default:
        fputs("error: unsupported skill target '\(target)' (expected 'claude' or 'codex')\n", stderr)
        return 2
    }

    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("SKILL.md")
        try foveaSkillMarkdown().write(to: dest, atomically: true, encoding: .utf8)
        print("Installed Fovea skill to \(dest.path)")
        return 0
    } catch {
        fputs("error: failed to install skill: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

private func buildRequest(from parsed: ParsedCLI) -> FoveaControlRequest? {
    guard let cmd = parsed.positionals.first?.lowercased() else { return nil }
    let rest = Array(parsed.positionals.dropFirst())

    switch cmd {
    case "status", "ping":
        return FoveaControlRequest(command: "status")
    case "displays":
        return FoveaControlRequest(command: "displays.list")
    case "refresh":
        return FoveaControlRequest(command: "refresh")

    case "brightness":
        let sub = rest.first?.lowercased() ?? "get"
        if sub == "get" {
            return FoveaControlRequest(command: "brightness.get", display: parsed.display)
        } else if sub == "up" {
            return FoveaControlRequest(command: "brightness.step", display: parsed.display, flag: true)
        } else if sub == "down" {
            return FoveaControlRequest(command: "brightness.step", display: parsed.display, flag: false)
        } else if sub == "set", let val = rest.dropFirst().first, let num = Int(val) {
            return FoveaControlRequest(command: "brightness.set", display: parsed.display, intValue: num)
        } else if let num = Int(sub) {
            return FoveaControlRequest(command: "brightness.set", display: parsed.display, intValue: num)
        }
        return nil

    case "volume":
        let sub = rest.first?.lowercased() ?? "get"
        if sub == "get" {
            return FoveaControlRequest(command: "volume.get", display: parsed.display)
        } else if sub == "up" {
            return FoveaControlRequest(command: "volume.step", display: parsed.display, flag: true)
        } else if sub == "down" {
            return FoveaControlRequest(command: "volume.step", display: parsed.display, flag: false)
        } else if sub == "mute" {
            return FoveaControlRequest(command: "volume.mute", display: parsed.display, flag: parseBoolToken(rest.dropFirst().first))
        } else if sub == "set", let val = rest.dropFirst().first, let num = Int(val) {
            return FoveaControlRequest(command: "volume.set", display: parsed.display, intValue: num)
        } else if let num = Int(sub) {
            return FoveaControlRequest(command: "volume.set", display: parsed.display, intValue: num)
        }
        return nil

    case "input":
        let sub = rest.first?.lowercased() ?? "list"
        if sub == "list" {
            return FoveaControlRequest(command: "input.list", display: parsed.display)
        } else if sub == "set", let val = rest.dropFirst().first {
            return FoveaControlRequest(command: "input.set", display: parsed.display, value: val)
        }
        return FoveaControlRequest(command: "input.set", display: parsed.display, value: rest.first)

    case "hdr":
        guard let flag = parseBoolToken(rest.first) else { return nil }
        return FoveaControlRequest(command: "hdr.set", display: parsed.display, flag: flag)

    case "boost":
        guard let flag = parseBoolToken(rest.first) else { return nil }
        return FoveaControlRequest(command: "boost.set", display: parsed.display, flag: flag)

    case "rotation":
        guard let deg = rest.first.flatMap(Int.init) else { return nil }
        return FoveaControlRequest(command: "rotation.set", display: parsed.display, intValue: deg)

    case "main":
        return FoveaControlRequest(command: "main.set", display: rest.first ?? parsed.display)

    case "notch":
        guard let flag = parseBoolToken(rest.first) else { return nil }
        return FoveaControlRequest(command: "notch.set", display: parsed.display, flag: flag)

    case "power":
        if rest.first?.lowercased() == "restore" {
            return FoveaControlRequest(command: "power.set", value: "restore")
        }
        guard let flag = parseBoolToken(rest.first) else { return nil }
        return FoveaControlRequest(command: "power.set", display: parsed.display, flag: flag)

    case "preset":
        let sub = rest.first?.lowercased() ?? "list"
        switch sub {
        case "list":
            return FoveaControlRequest(command: "preset.list")
        case "apply":
            let name = rest.dropFirst().joined(separator: " ")
            return name.isEmpty ? nil : FoveaControlRequest(command: "preset.apply", value: name)
        case "save":
            let name = rest.dropFirst().joined(separator: " ")
            return name.isEmpty ? nil : FoveaControlRequest(command: "preset.save", value: name)
        case "delete", "rm":
            let name = rest.dropFirst().joined(separator: " ")
            return name.isEmpty ? nil : FoveaControlRequest(command: "preset.delete", value: name)
        default:
            return nil
        }

    case "virtual":
        let sub = rest.first?.lowercased() ?? "list"
        switch sub {
        case "list":
            return FoveaControlRequest(command: "virtual.list")
        case "create":
            guard rest.count >= 4, let w = Int(rest[2]), let h = Int(rest[3]) else { return nil }
            let hz = rest.count >= 5 ? Double(rest[4]) : 60.0
            return FoveaControlRequest(command: "virtual.create", value: rest[1], width: w, height: h, refreshRate: hz)
        case "delete", "rm":
            let name = rest.dropFirst().joined(separator: " ")
            return name.isEmpty ? nil : FoveaControlRequest(command: "virtual.delete", value: name)
        default:
            return nil
        }

    case "dark-mode":
        return FoveaControlRequest(command: "tools.darkmode", flag: parseBoolToken(rest.first))
    case "night-shift":
        return FoveaControlRequest(command: "tools.nightshift", flag: parseBoolToken(rest.first))
    case "true-tone":
        return FoveaControlRequest(command: "tools.truetone", flag: parseBoolToken(rest.first))
    case "keep-awake":
        let flag = parseBoolToken(rest.first)
        let dur = flag != nil ? rest.dropFirst().first : rest.first
        return FoveaControlRequest(command: "tools.keepawake", value: dur, flag: flag)

    default:
        return nil
    }
}

private func printHumanResponse(_ response: FoveaControlResponse) {
    if let message = response.message {
        print(clean(message))
    }
    if let displays = response.displays, !displays.isEmpty {
        for d in displays {
            let role = d.isMain ? " [main]" : (d.isBuiltin ? " [builtin]" : (d.isVirtual ? " [virtual]" : ""))
            let hdr = d.hdrEnabled ? " HDR" : ""
            let input = d.inputName.map { " input=\(clean($0))" } ?? ""
            print(
                "  [\(d.displayID)] \(clean(d.name))\(role): \(d.width)x\(d.height)@\(Int(d.refreshRate.rounded()))Hz "
                    + "brightness=\(d.brightness)% (\(d.brightnessMode)) vol=\(d.volume)%\(d.isMuted ? "(muted)" : "")\(hdr)\(input)"
            )
        }
    }
    if let inputs = response.inputs, !inputs.isEmpty {
        for src in inputs {
            let mark = src.isCurrent ? "*" : " "
            print("  \(mark) \(src.hexCode) \(clean(src.name))")
        }
    }
    if let presets = response.presets, !presets.isEmpty {
        for preset in presets {
            let mark = preset.isActive ? "*" : " "
            print("  \(mark) \(clean(preset.name)) (\(preset.displayCount) displays) [\(preset.id)]")
        }
    }
    if let vds = response.virtualDisplays, !vds.isEmpty {
        for vd in vds {
            let state = vd.isRunning ? "active" : "stopped"
            print("  - \(clean(vd.name)): \(vd.width)x\(vd.height)@\(Int(vd.refreshRate.rounded()))Hz [\(state)]")
        }
    }
    if let tools = response.tools {
        print(
            "  Tools: darkMode=\(tools.darkMode ? "on" : "off") "
                + "nightShift=\(tools.nightShiftAvailable ? (tools.nightShift ? "on" : "off") : "n/a") "
                + "trueTone=\(tools.trueToneAvailable ? (tools.trueTone ? "on" : "off") : "n/a") "
                + "keepAwake=\(tools.keepAwake ? "on(\(tools.keepAwakeDuration))" : "off")"
        )
    }
}

let rawArgs = Array(CommandLine.arguments.dropFirst())
if rawArgs.isEmpty || rawArgs.contains("-h") || rawArgs.contains("--help") {
    printUsage()
    exit(0)
}

let parsed = parseArguments(rawArgs)
if parsed.positionals.count >= 3
    && parsed.positionals[0].lowercased() == "skill"
    && parsed.positionals[1].lowercased() == "install" {
    exit(installAgentSkill(target: parsed.positionals[2]))
}

guard let request = buildRequest(from: parsed) else {
    fputs("error: invalid command or arguments. Run 'foveactl --help'.\n", stderr)
    exit(2)
}

do {
    let response = try FoveaControlClient.send(request, socketPath: parsed.socketPath)
    if parsed.jsonOutput {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(response), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    } else if response.ok {
        printHumanResponse(response)
    } else {
        fputs("error: \(clean(response.error ?? "Command failed"))\n", stderr)
    }
    exit(response.ok ? 0 : 1)
} catch {
    fputs("error: \(clean(error.localizedDescription))\n", stderr)
    exit(1)
}
