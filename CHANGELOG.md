# Changelog

## [Unreleased]

## [0.2.0] - 2026-12-25

### ✨ Added
- Smooth brightness transitions, per-display HDR toggling, EDR extra brightness boost, auto-brightness sync, and combined multi-display nits matching.
- Live current, peak, and full-screen average luminance (nit) readouts on sliders and display cards with manual peak-nits calibration in Settings.
- Display rotation, set-as-main-display toggle, built-in notch hiding, ICC color profile and reference preset switching, and a stepped resolution scaling slider.
- Multi-display presets (save, apply, update) and standalone virtual displays.
- Pinned system tools bar (Dark Mode, Night Shift, True Tone, Keep-Awake) plus menu bar scroll-to-adjust brightness and quick context menu.
- Smooth cursor edge crossing across displays, KVM input-switch disconnect handling, and docked built-in display shutoff.
- Zero-Accessibility global action and preset hotkeys with multi-target brightness and volume key routing.
- Local Unix-socket IPC server, `foveactl` CLI tool, and Apple Shortcuts (`AppIntents`) support.
- Full localization across 11 languages (`de`, `en`, `es`, `fr`, `it`, `ja`, `ko`, `pt-BR`, `ru`, `zh-Hans`, `zh-Hant`) with compile-time string catalog checks.
- Interactive glass brightness OSD, global-hotkey glass toasts, and fixed-width glass display identifier cards with rich hardware telemetry.

### 🔄 Changed
- Redesigned Settings (`General`, `Shortcuts`, `Displays`) into unified macOS-native grouped cards with clearer hierarchy, EDID diagonal display, and streamlined calibration labels.
- Refined menu bar panel affordances, capsule scaling slider, disclosure chevron consistency, scroll edge fades, and color mode row alignment and contrast.
- Streamlined the screen-alignment floating HUD with unified action grouping, merged revert actions, and context-aware shortcut hints.

### 🐛 Fixed
- Fixed nested drawer collapse leaving blank space below the color mode section and clamped scroll bounds when cards shrink.
- Hardened DDC/CI channel pairing, operation queues, hardware volume clamping, and low-end software dimming blend with live DDC preview.
- Hardened media-key event tap latch/watchdog, display soft-power recovery, portrait HiDPI geometry, VRR wake topology, and single-instance locking with anonymized log UUIDs.
- Fixed stale hover highlights, unsolicited initial focus rings on the alignment HUD, slider value alignment, and scaling changes firing before slider release.

## [0.1.0] - 2026-12-24

### ✨ Added
- Menu bar display control panel built with pure Swift and AppKit (zero third-party dependencies, `arm64` + `x86_64`).
- Hardware brightness control via DisplayServices and DDC/CI (`IOAVService` on Apple Silicon, I2C on Intel) with Gamma fallback, sub-zero night dimming, and 3-second hold-to-soft-blank.
- External display DDC/CI hardware volume, one-click mute with CoreAudio output routing, VCP `0x60` input source switching, custom port configuration, and zero-Accessibility global input hotkeys.
- Resolution and refresh-rate management (including VRR), atomic native HiDPI override installation with soft-reconnect, and reboot-free virtual HiDPI mirroring that preserves multi-display layouts.
- External display color mode switching (bit depth, RGB/YCbCr, full/limited range, SDR/HDR10) with multi-pass protected restore and Apple Silicon GPU dithering toggle.
- Zero-Accessibility optical screen-edge alignment overlay with centimeter rulers, dual-bright seam laser guide, drag/arrow nudging, undo/redo, physical diagonal calibration, and multi-screen layout auto-restore.
- Per-display soft power toggle with anti-blackout guard, headless auto-recovery, and screen identifier overlay.
- Rolling sanitized diagnostic file logger (`~/Library/Logs/Fovea/`), one-click log export, and in-app GitHub Releases updater with SHA-256 and code-signing checks.
- GitHub Actions CI, tag-driven universal Release workflow, and structured issue templates.

### 🛡️ Security
- Enforced fail-closed SHA-256 manifest, HTTPS redirect, code-signing identity, and atomic bundle verification in the in-app updater.
- Hardened privileged HiDPI override scripts against shell/plist injection and temporary file tampering.

### 🐛 Fixed
- Fixed Intel DDC/CI framebuffer lookup, channel matching across monitors, wake-up recovery, and volume mute/input switching verification.
- Fixed brightness slider sync, Gamma soft-blanking release, serialized soft power transitions, and Fovea virtual display classification.
- Fixed HiDPI override plist merging, soft-reconnect restore races, virtual mirror teardown, and Apple Silicon dithering location matching.
- Fixed screen alignment multi-display geometry, hotplug handling, keyboard shortcuts, undo/redo, and drag cancellation.
- Fixed media key event tap recovery, panel dismissal on focus loss, keyboard focus/VoiceOver accessibility, and menu bar popup coordinates.
- Mirrored core diagnostics to the rolling file logger, guarded quit cleanup against duplicate execution, and reduced idle Accessibility polling wakeups.

[Unreleased]: https://github.com/27Aaron/Fovea/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/27Aaron/Fovea/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/27Aaron/Fovea/releases/tag/v0.1.0
