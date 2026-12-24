# Temoto

Pure Swift + AppKit macOS menu bar display manager (`arm64` + `x86_64`). UI strings are Simplified Chinese; code comments are plain English.

## Verify
- Static lint: `./scripts/lint.sh`
- Full check (lint + tests + dual-arch): `./scripts/lint.sh --full`
- Tests: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
- Intel cross-compile: `swift build --arch x86_64`
