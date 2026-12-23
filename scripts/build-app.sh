#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Temoto"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
INFO_PLIST="${ROOT_DIR}/Resources/Info.plist"
ICON_FILE="${ROOT_DIR}/Resources/AppIcon.icns"

UNIVERSAL=0
CONFIG="release"
SCRATCH_PATH=""
REGEN_ICON=0

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --universal            Build universal binary (arm64 + x86_64)
  --debug                Build debug configuration instead of release
  --scratch-path <path>  Custom SwiftPM scratch path
  --regen-icon           Force regenerate Resources/AppIcon.icns
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --universal)
            UNIVERSAL=1
            shift
            ;;
        --debug)
            CONFIG="debug"
            shift
            ;;
        --scratch-path)
            SCRATCH_PATH="$2"
            shift 2
            ;;
        --regen-icon)
            REGEN_ICON=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if [[ ! -f "${INFO_PLIST}" ]]; then
    echo "error: missing ${INFO_PLIST}" >&2
    exit 1
fi

if [[ "${REGEN_ICON}" -eq 1 || ! -f "${ICON_FILE}" ]]; then
    echo "==> Generating AppIcon.icns..."
    swift "${ROOT_DIR}/scripts/generate-icon.swift" "${ICON_FILE}"
fi

BUILD_BASE="${SCRATCH_PATH:-/tmp/temoto-build-dist}"
cd "${ROOT_DIR}"

if [[ "${UNIVERSAL}" -eq 1 ]]; then
    echo "==> Building ${APP_NAME} (${CONFIG}, universal arm64 + x86_64)..."
    swift build -c "${CONFIG}" --arch arm64 --scratch-path "${BUILD_BASE}-arm64" --product "${APP_NAME}"
    swift build -c "${CONFIG}" --arch x86_64 --scratch-path "${BUILD_BASE}-x86_64" --product "${APP_NAME}"

    ARM64_BIN="$(swift build -c "${CONFIG}" --arch arm64 --scratch-path "${BUILD_BASE}-arm64" --show-bin-path)/${APP_NAME}"
    X86_BIN="$(swift build -c "${CONFIG}" --arch x86_64 --scratch-path "${BUILD_BASE}-x86_64" --show-bin-path)/${APP_NAME}"

    mkdir -p "${DIST_DIR}"
    BUILT_BIN="${DIST_DIR}/${APP_NAME}.universal.tmp"
    lipo -create "${ARM64_BIN}" "${X86_BIN}" -output "${BUILT_BIN}"
else
    echo "==> Building ${APP_NAME} (${CONFIG}, native $(uname -m))..."
    swift build -c "${CONFIG}" --scratch-path "${BUILD_BASE}" --product "${APP_NAME}"
    BUILT_BIN="$(swift build -c "${CONFIG}" --scratch-path "${BUILD_BASE}" --show-bin-path)/${APP_NAME}"
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BUILT_BIN}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
if [[ "${UNIVERSAL}" -eq 1 ]]; then
    rm -f "${BUILT_BIN}"
fi

cp "${INFO_PLIST}" "${APP_BUNDLE}/Contents/Info.plist"
cp "${ICON_FILE}" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

echo "==> Ad-hoc signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "==> Done: ${APP_BUNDLE}"
file "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
lipo -info "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
