<div align="center">

<h3>Fovea</h3>

<p><img src="https://raw.githubusercontent.com/27Aaron/27Aaron/main/assets/dividers/laser.svg" width="520" alt="" /></p>

<p>
  <strong>English</strong> &nbsp;·&nbsp; <a href="README.zh-CN.md">简体中文</a>
</p>

<p>
  <strong>Native macOS menu bar display manager built with pure Swift and AppKit, with zero third-party dependencies.</strong>
</p>

<p>
  <a href="https://github.com/27Aaron/Fovea/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/github/v/release/27Aaron/Fovea?style=for-the-badge&label=release&color=84CCCA&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/github/v/release/27Aaron/Fovea?style=for-the-badge&label=release&color=2E8088&labelColor=F7F2EE" /><img alt="Latest Release" src="https://img.shields.io/github/v/release/27Aaron/Fovea?style=for-the-badge&label=release&color=2E8088&labelColor=F7F2EE" /></picture></a>
  <a href="#download--install"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/macOS-14.0%2B-F29A94?style=for-the-badge&logo=apple&logoColor=F2F2F4&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/macOS-14.0%2B-CE514F?style=for-the-badge&logo=apple&logoColor=2B2A2C&labelColor=F7F2EE" /><img alt="macOS 14.0+" src="https://img.shields.io/badge/macOS-14.0%2B-CE514F?style=for-the-badge&logo=apple&logoColor=2B2A2C&labelColor=F7F2EE" /></picture></a>
  <a href="#build--package"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-8BC799?style=for-the-badge&logo=macos&logoColor=F2F2F4&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-3D8051?style=for-the-badge&logo=macos&logoColor=2B2A2C&labelColor=F7F2EE" /><img alt="arch arm64 | x86_64" src="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-3D8051?style=for-the-badge&logo=macos&logoColor=2B2A2C&labelColor=F7F2EE" /></picture></a>
  <a href="https://www.swift.org"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/lang-Swift-F2C478?style=for-the-badge&logo=swift&logoColor=F2F2F4&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/lang-Swift-B8781C?style=for-the-badge&logo=swift&logoColor=2B2A2C&labelColor=F7F2EE" /><img alt="Swift" src="https://img.shields.io/badge/lang-Swift-B8781C?style=for-the-badge&logo=swift&logoColor=2B2A2C&labelColor=F7F2EE" /></picture></a>
  <a href="LICENSE"><picture><source media="(prefers-color-scheme: dark)" srcset="https://img.shields.io/badge/license-GPL--3.0-84CCCA?style=for-the-badge&logo=opensourceinitiative&logoColor=F2F2F4&labelColor=1B1B1D" /><source media="(prefers-color-scheme: light)" srcset="https://img.shields.io/badge/license-GPL--3.0-2E8088?style=for-the-badge&logo=opensourceinitiative&logoColor=2B2A2C&labelColor=F7F2EE" /><img alt="GPL-3.0 License" src="https://img.shields.io/badge/license-GPL--3.0-2E8088?style=for-the-badge&logo=opensourceinitiative&logoColor=2B2A2C&labelColor=F7F2EE" /></picture></a>
</p>

[Features](#features) &nbsp;·&nbsp; [Download & Install](#download--install) &nbsp;·&nbsp; [CLI & Shortcuts](#cli--shortcuts) &nbsp;·&nbsp; [Usage](#usage) &nbsp;·&nbsp; [Permissions](#permissions--compatibility) &nbsp;·&nbsp; [Build](#build--package)

</div>

## Features

- **Brightness, HDR & Luminance Matching**: Native DisplayServices control for built-in and Apple displays; DDC/CI (`IOAVService` on Apple Silicon, I2C on Intel) with Gamma fallback for external monitors. Includes smooth transitions, per-display HDR toggle, EDR extra brightness boost, auto-brightness sync, combined multi-display nits matching, live nit readouts with manual peak calibration, sub-zero night dimming, and 3-second hold-to-soft-blank.
- **Hardware Volume & Input Switching**: DDC/CI hardware volume and mute with CoreAudio output routing; VCP `0x60` HDMI / DisplayPort / USB-C input switching, custom port codes, and KVM input-switch disconnect handling.
- **Resolution, Scaling & HiDPI**: Stepped scaling slider, hidden resolution and refresh-rate listing (including VRR), rotation, set-as-main-display, built-in notch hiding, atomic native HiDPI override with soft-reconnect, and reboot-free virtual HiDPI mirroring that preserves multi-display geometry.
- **Color Mode, ICC & GPU Dithering**: Switch external display bit depth, RGB / YCbCr encoding, full / limited range, and SDR / HDR10 with protected restore across wake and reconnect. Includes ICC color profiles, Apple reference presets, and Apple Silicon GPU dithering toggle.
- **Optical Screen-Edge Alignment**: Zero-Accessibility alignment overlay with centimeter rulers, dual-bright seam laser guide, drag or arrow-key nudging, undo/redo, EDID or manual physical diagonal calibration, smooth cursor edge crossing, and automatic layout restore per display topology.
- **Multi-Display Presets & Virtual Displays**: Save, apply, and update multi-display presets; create standalone virtual displays; toggle external display soft power with anti-blackout guard and docked built-in shutoff.
- **System Tools, HUD & 11 Locales**: Pinned Dark Mode, Night Shift, True Tone, and Keep-Awake bar; menu bar scroll-to-dim; interactive glass brightness OSD, hotkey toasts, and telemetry-rich screen identifier cards; localized in 11 languages (`de`, `en`, `es`, `fr`, `it`, `ja`, `ko`, `pt-BR`, `ru`, `zh-Hans`, `zh-Hant`).
- **Automation, Logging & Updates**: Local Unix-socket IPC server, `foveactl` CLI with AI agent skill installer, Apple Shortcuts (`AppIntents`), sanitized rolling diagnostic logs, and in-app GitHub Releases updater with SHA-256 and signature checks.

## Download & Install

Requires **macOS 14.0 or later**. Universal binaries ship for Apple Silicon (`arm64`) and Intel (`x86_64`).

1. Download `Fovea-<version>-macOS.dmg` (or `.zip`) from [GitHub Releases](https://github.com/27Aaron/Fovea/releases/latest).
2. Drag `Fovea.app` into `/Applications` and launch it.
3. Update in place anytime via **Settings → General → Check for Updates**.

> [!NOTE]
> Release builds are ad-hoc signed (not notarized by Apple). If Gatekeeper warns that the app is damaged or from an unverified developer on first launch, clear the quarantine attribute and reopen:
>
> ```bash
> xattr -cr /Applications/Fovea.app
> ```

## CLI & Shortcuts

Fovea bundles a local CLI (`foveactl`) that talks to the running app over a private Unix socket, plus native **Apple Shortcuts** actions (`AppIntents`).

```bash
# Link foveactl onto PATH (optional)
ln -sf /Applications/Fovea.app/Contents/MacOS/foveactl /usr/local/bin/foveactl

# Inspect displays, presets, and system tools as JSON
foveactl --json status

# Adjust brightness, switch DDC input, apply a preset, or keep awake
foveactl brightness set 75 --display external
foveactl input set HDMI2 --display external
foveactl preset apply "Work"
foveactl keep-awake on 2h

# Install the bundled Fovea skill for Claude Code or Codex
foveactl skill install claude
foveactl skill install codex
```

Run `foveactl --help` to view all commands (`brightness`, `volume`, `input`, `hdr`, `boost`, `rotation`, `main`, `notch`, `power`, `preset`, `virtual`, `dark-mode`, `night-shift`, `true-tone`, `keep-awake`, `refresh`).

## Usage

### Menu Bar & Shortcuts

| Action | Trigger | Behavior |
| --- | --- | --- |
| Open panel | Left-click menu bar icon | Expands the active display card; click a card header to expand or collapse details |
| Quick brightness | Scroll on menu bar icon | Adjusts display brightness directly without opening the panel |
| Context menu | Right-click or <kbd>Control</kbd> + click icon | Identify Displays, Align Displays, Refresh Displays (<kbd>⌘R</kbd>), Settings (<kbd>⌘,</kbd>), Quit (<kbd>⌘Q</kbd>) |
| Mute toggle | Click speaker icon on volume slider | Remembers previous volume and restores on second click |
| Brightness keys | <kbd>F1</kbd> / <kbd>F2</kbd> (external <kbd>F14</kbd> / <kbd>F15</kbd>) | Adjusts target display with interactive glass OSD; hold <kbd>⌥</kbd> for built-in display |
| External soft-blank | Lower brightness to `1%`, release, hold <kbd>F1</kbd> `3s` | Active when sub-zero night dimming is off; press a brightness key to wake |
| Volume & mute keys | <kbd>F10</kbd> / <kbd>F11</kbd> / <kbd>F12</kbd> | Controls DDC hardware volume when output routes to a supported external display |
| Fine step | <kbd>⌥</kbd> + <kbd>⇧</kbd> + brightness / volume key | Adjusts brightness or volume in finer increments |
| Global hotkeys | **Settings → Shortcuts** | Zero-Accessibility shortcuts for brightness, volume, mute, presets, and DDC inputs |

### Screen-Edge Alignment

| Action | Trigger | Behavior |
| --- | --- | --- |
| Drag seam | Drag blue seam edge | Moves secondary display along the seam; hold <kbd>⌥</kbd> to disable snap |
| Arrow nudge | <kbd>↑</kbd> / <kbd>↓</kbd> or <kbd>←</kbd> / <kbd>→</kbd> | Steps `2 pt` by default; <kbd>⌥</kbd> for `1 pt`, <kbd>⇧</kbd> for `16 pt` |
| Quick align & view | <kbd>1</kbd> / <kbd>2</kbd> / <kbd>3</kbd>, <kbd>Tab</kbd>, <kbd>Space</kbd> | Align top/center/bottom (or left/center/right); <kbd>Tab</kbd> cycles seams (3+ displays); hold <kbd>Space</kbd> to hide guides |
| Undo & redo | <kbd>⌘Z</kbd> / <kbd>⇧⌘Z</kbd> | Multi-step history; HUD also supports swap, revert/restore saved layout, and diagonal calibration |
| Commit or cancel | <kbd>Return</kbd> / <kbd>Esc</kbd> | <kbd>Return</kbd> saves and remembers layout per display set; <kbd>Esc</kbd> discards changes |

> [!TIP]
> Under **Settings → Displays**, configure per-display DDC dimming and hardware volume modes, calibrate peak nits and physical diagonal size, manage VCP `0x60` input ports, or copy/export sanitized diagnostics.

## Permissions & Compatibility

- **Accessibility**: Required only for intercepting system brightness and volume media keys. Menu bar controls, global hotkeys, `foveactl`, Shortcuts, and screen alignment work without it.
- **Administrator Password**: Required only when installing or removing native HiDPI Override files under `/Library/Displays/Contents/Resources/Overrides/`.
- **System Compatibility**: Verified on macOS 14+. Some hardware features rely on private macOS display frameworks; if behavior changes after an OS update, attach exported logs in an [Issue](https://github.com/27Aaron/Fovea/issues).

<details>
<summary>Troubleshooting & FAQ</summary>

- **External brightness or volume does not respond**: Confirm DDC/CI is enabled in your monitor's OSD menu. Some USB-C hubs, DisplayLink docks, and M1/M2 HDMI adapters block DDC/CI; switch the display's dimming mode to software dimming under **Settings → Displays** if needed.
- **Accessibility permission resets after local rebuilds**: Run `./scripts/setup-signing.sh local-cert` once to sign local builds with a persistent self-signed certificate so macOS preserves Accessibility grants.
- **Verify release integrity**: Compare downloaded files against the `SHA256SUMS.txt` asset attached to every GitHub Release (`shasum -a 256 -c SHA256SUMS.txt`).

</details>

## Build & Package

Building and running tests from source requires full Xcode (macOS 14.0+ SDK).

```bash
./scripts/build-app.sh              # Build Release .app for host architecture (dist/Fovea.app)
./scripts/build-app.sh --universal  # Build universal arm64 + x86_64 .app
./scripts/install-app.sh            # Build and atomically replace /Applications/Fovea.app
./scripts/build-dmg.sh --universal  # Build and package universal .dmg
./scripts/package-release.sh        # Package universal .zip + .dmg + SHA256SUMS.txt
```

<details>
<summary>Lint, test, signing, and development commands</summary>

If `xcode-select` points to Command Line Tools, set `DEVELOPER_DIR` first:

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/lint.sh                      # Static, architecture, and localization catalog checks
./scripts/lint.sh --full               # Full checks + unit tests + arm64 & x86_64 builds
swift build                            # Debug build
swift test                             # Run all unit tests
swift build --arch x86_64              # Cross-compile for Intel
./scripts/setup-signing.sh local-cert  # Create local signing cert to preserve TCC grants
```

</details>

## Repository Layout

| Path | Description |
| --- | --- |
| [`Sources/CFoveaBridge/`](Sources/CFoveaBridge/) | C/ObjC bridge declarations for CoreGraphics, SkyLight, and ARM64 `IOAVService` |
| [`Sources/FoveaCore/`](Sources/FoveaCore/) | Shared models, DDC/CI, audio, HDR/EDR, HiDPI, virtual displays, presets, alignment engine, IPC server, and updater |
| [`Sources/Fovea/`](Sources/Fovea/) | Menu bar panel, capsule sliders, glass OSD & identifiers, alignment HUD, AppIntents, and Settings window |
| [`Sources/foveactl/`](Sources/foveactl/) | Command-line client and AI agent skill installer |
| [`Tests/FoveaCoreTests/`](Tests/FoveaCoreTests/) | Unit and architecture-guard tests |
| [`Resources/`](Resources/) | `Info.plist`, `AppIcon.icns`, and 11-locale `Localizable.xcstrings` |
| [`scripts/`](scripts/) | Lint (`lint.sh`), localization check, AppIntents metadata, icon generation, signing, and release packaging |

## License

Licensed under the [GNU General Public License v3.0](LICENSE).
