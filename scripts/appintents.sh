#!/usr/bin/env bash
set -euo pipefail

# Extracts AppIntents metadata from SwiftPM build artifacts into Metadata.appintents
# so macOS Shortcuts discovers Fovea intents without an Xcode project file.

if [[ $# -lt 3 ]]; then
    echo "Usage: $(basename "$0") <scratch-dir> <app-bundle-path> <arch>" >&2
    exit 1
fi

SCRATCH_DIR="$1"
APP_BUNDLE="$2"
ARCH="$3"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHORTCUTS_SRC="${ROOT_DIR}/Sources/Fovea/Shortcuts/FoveaShortcuts.swift"

if [[ ! -f "${SHORTCUTS_SRC}" ]]; then
    exit 0
fi

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

PROCESSOR="$(xcrun --find appintentsmetadataprocessor 2>/dev/null || true)"
if [[ -z "${PROCESSOR}" ]]; then
    echo "note: appintentsmetadataprocessor unavailable; skipping Shortcuts metadata extraction."
    exit 0
fi

SDK_ROOT="$(xcrun --show-sdk-path 2>/dev/null || true)"
TOOLCHAIN_DIR="$(cd "$(dirname "${PROCESSOR}")/../.." && pwd)"
XCODE_VERSION="$(xcodebuild -version 2>/dev/null | awk '/Build version/ { print $3 }' || echo 16A242d)"
if [[ -z "${XCODE_VERSION}" ]]; then
    XCODE_VERSION="16A242d"
fi

TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/fovea-appintents.XXXXXX")"
trap 'rm -rf "${TMP_WORK}"' EXIT

SRC_LIST="${TMP_WORK}/sources.txt"
CONST_LIST="${TMP_WORK}/constvals.txt"
printf '%s\n' "${SHORTCUTS_SRC}" > "${SRC_LIST}"

# Collect any compiler-emitted swiftconstvalues files under the build scratch path.
find "${SCRATCH_DIR}" -type f -name '*FoveaShortcuts*.swiftconstvalues' 2>/dev/null > "${CONST_LIST}" || true
if [[ ! -s "${CONST_LIST}" ]]; then
    find "${SCRATCH_DIR}" -type f -name '*.swiftconstvalues' 2>/dev/null > "${CONST_LIST}" || true
fi

if [[ ! -s "${CONST_LIST}" ]]; then
    # Emit const values directly for FoveaShortcuts.swift when SwiftPM did not persist them.
    CONST_OUT="${TMP_WORK}/FoveaShortcuts.swiftconstvalues"
    BIN_DIR="$(find "${SCRATCH_DIR}" -type f -name 'FoveaCore.swiftmodule' -exec dirname {} \; 2>/dev/null | head -n 1 || true)"
    if [[ -n "${BIN_DIR}" && -n "${SDK_ROOT}" ]]; then
        swiftc \
            -sdk "${SDK_ROOT}" \
            -target "${ARCH}-apple-macos14.0" \
            -I "${BIN_DIR}" \
            -I "${ROOT_DIR}/Sources/CFoveaBridge/include" \
            -parse-as-library \
            -emit-const-values-path "${CONST_OUT}" \
            -typecheck \
            "${SHORTCUTS_SRC}" >/dev/null 2>&1 || true
        if [[ -s "${CONST_OUT}" ]]; then
            printf '%s\n' "${CONST_OUT}" > "${CONST_LIST}"
        fi
    fi
fi

if [[ ! -s "${CONST_LIST}" ]]; then
    echo "note: no .swiftconstvalues found; skipping Shortcuts metadata extraction."
    exit 0
fi

RESOURCES_DIR="${APP_BUNDLE}/Contents/Resources"
OUT_BUNDLE="${RESOURCES_DIR}/Metadata.appintents"
rm -rf "${OUT_BUNDLE}"

if "${PROCESSOR}" \
    --output "${RESOURCES_DIR}" \
    --toolchain-dir "${TOOLCHAIN_DIR}" \
    --module-name "Fovea" \
    --sdk-root "${SDK_ROOT}" \
    --xcode-version "${XCODE_VERSION}" \
    --platform-family "macOS" \
    --deployment-target "14.0" \
    --target-triple "${ARCH}-apple-macos14.0" \
    --source-file-list "${SRC_LIST}" \
    --swift-const-vals-list "${CONST_LIST}" \
    --no-app-shortcuts-localization \
    --quiet-warnings \
    --force >/dev/null 2>&1; then
    if [[ -f "${OUT_BUNDLE}/extract.actionsdata" ]]; then
        echo "==> Generated Shortcuts metadata: ${OUT_BUNDLE}"
    fi
else
    rm -rf "${OUT_BUNDLE}"
    echo "note: Shortcuts metadata extraction skipped (non-fatal)."
fi
