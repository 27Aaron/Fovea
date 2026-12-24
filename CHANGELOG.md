# Changelog

## [Unreleased]

### ✨ Added
- Menu bar control panel built with pure Swift and AppKit (zero third-party dependencies, `arm64` + `x86_64`).
- Hardware brightness control via DisplayServices (built-in / Apple displays) and DDC/CI (`IOAVService` on Apple Silicon, I2C on Intel) with Gamma fallback, sub-zero night dimming, and 3-second hold-to-soft-blank for external displays.
- External display DDC/CI hardware volume, one-click mute with CoreAudio output routing, VCP `0x60` input source switching, custom port configuration, and zero-Accessibility global input hotkeys.
- Resolution & refresh-rate management (including VRR), atomic native HiDPI override installation with soft-reconnect, and reboot-free virtual HiDPI mirroring that preserves multi-display layout.
- External display color mode switching (bit depth, RGB/YCbCr, full/limited range, SDR/HDR10) with multi-pass protected restore and Apple Silicon GPU dithering toggle.
- Zero-Accessibility optical screen-edge alignment overlay with centimeter rulers, dual-bright seam laser guide, drag/arrow nudging, undo/redo, inline physical diagonal calibration, and saved multi-screen layout auto-restore.
- Per-display soft power toggle with anti-blackout guard, headless auto-recovery, and screen identifier overlay.
- Rolling sanitized diagnostic file logger (`~/Library/Logs/Temoto/`), one-click log export, and in-app GitHub Releases updater with SHA-256 and code-signing identity checks.
- GitHub Actions CI, tag-driven universal Release workflow, and structured issue templates.

### 🐛 Fixed
- Fixed privileged in-place updater script shell syntax and enforced fail-closed SHA-256 verification when a checksum manifest is published.
- Mirrored all core `TemotoLog` diagnostics to the rolling file logger so exported logs include full DDC, display, HiDPI, and color-mode traces.
- Guarded `DisplayManager.prepareForTermination()` against duplicate execution on exit and relaxed Accessibility trust polling to reduce idle wakeups.

[Unreleased]: https://github.com/27Aaron/Temoto/commits/main
