#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Temoto"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"

UNIVERSAL=1
SCRATCH_PATH=""

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Builds ${APP_NAME}.app and packages versioned .zip, .dmg, and SHA256SUMS.txt
artifacts in dist/ matching GitHub Releases and in-app updater expectations.

Options:
  --universal            Build universal binary arm64 + x86_64 (default)
  --native               Build native host architecture only
  --scratch-path <path>  Custom SwiftPM scratch path
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --universal)
            UNIVERSAL=1
            shift
            ;;
        --native)
            UNIVERSAL=0
            shift
            ;;
        --scratch-path)
            SCRATCH_PATH="$2"
            shift 2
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

BUILD_ARGS=()
if [[ "${UNIVERSAL}" -eq 1 ]]; then
    BUILD_ARGS+=(--universal)
fi
if [[ -n "${SCRATCH_PATH}" ]]; then
    BUILD_ARGS+=(--scratch-path "${SCRATCH_PATH}")
fi

"${ROOT_DIR}/scripts/build-app.sh" "${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_BUNDLE}/Contents/Info.plist")"
if [[ -z "${VERSION}" ]]; then
    echo "error: failed to read CFBundleShortVersionString from ${APP_BUNDLE}/Contents/Info.plist" >&2
    exit 1
fi

ZIP_NAME="${APP_NAME}-${VERSION}-macOS.zip"
DMG_NAME="${APP_NAME}-${VERSION}-macOS.dmg"
ZIP_PATH="${DIST_DIR}/${ZIP_NAME}"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"
SUMS_PATH="${DIST_DIR}/SHA256SUMS.txt"

echo "==> Creating ${ZIP_PATH}..."
rm -f "${ZIP_PATH}"
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"

# Package DMG from the already-built dist/Temoto.app without triggering a second compile.
"${ROOT_DIR}/scripts/build-dmg.sh"
mv -f "${DIST_DIR}/${APP_NAME}.dmg" "${DMG_PATH}"

echo "==> Generating ${SUMS_PATH}..."
(
    cd "${DIST_DIR}"
    shasum -a 256 "${ZIP_NAME}" "${DMG_NAME}" > "$(basename "${SUMS_PATH}")"
)

echo "==> Release artifacts ready:"
ls -lh "${ZIP_PATH}" "${DMG_PATH}" "${SUMS_PATH}"
cat "${SUMS_PATH}"
