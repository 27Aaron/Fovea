# Changelog

## [Unreleased]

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
- Hardened privileged HiDPI override scripts against shell/plist injection and temporary file tampering, and required signing secrets by default in the release workflow.

### 🐛 Fixed
- Fixed Intel DDC/CI framebuffer lookup, channel matching across monitors, wake-up recovery, and volume mute/input switching verification.
- Fixed brightness slider sync, Gamma soft-blanking release, serialized soft power transitions, and Fovea virtual display classification.
- Fixed HiDPI override plist merging, soft-reconnect restore races, virtual mirror teardown, and Apple Silicon dithering location matching.
- Fixed screen alignment multi-display geometry, hotplug handling, keyboard shortcuts, undo/redo, and drag cancellation.
- Fixed media key event tap recovery, panel dismissal on focus loss, keyboard focus/VoiceOver accessibility, and menu bar popup coordinates.
- Mirrored core diagnostics to the rolling file logger, guarded quit cleanup against duplicate execution, and reduced idle Accessibility polling wakeups.

[Unreleased]: https://github.com/27Aaron/Fovea/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/27Aaron/Fovea/releases/tag/v0.1.0
