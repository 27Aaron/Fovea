#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Temoto"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
DMG_PATH="${DIST_DIR}/${APP_NAME}.dmg"

BUILD_ARGS=()
REBUILD=0

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --rebuild              Force rebuild dist/Temoto.app before packaging DMG
  --universal            Build universal binary (passed through to build-app.sh)
  --debug                Build debug binary (passed through to build-app.sh)
  --scratch-path <path>  Custom SwiftPM scratch path (passed through to build-app.sh)
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rebuild)
            REBUILD=1
            shift
            ;;
        --universal|--debug)
            BUILD_ARGS+=("$1")
            REBUILD=1
            shift
            ;;
        --scratch-path)
            BUILD_ARGS+=("$1" "$2")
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

if [[ "${REBUILD}" -eq 1 || ! -d "${APP_BUNDLE}" ]]; then
    "${ROOT_DIR}/scripts/build-app.sh" "${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}"
fi

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/temoto-dmg-stage.XXXXXX")"
cleanup() {
    rm -rf "${STAGE_DIR}"
}
trap cleanup EXIT

echo "==> Staging DMG contents..."
cp -R "${APP_BUNDLE}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"

mkdir -p "${DIST_DIR}"
rm -f "${DMG_PATH}"

echo "==> Creating ${DMG_PATH}..."
hdiutil create \
    -volname "${APP_NAME}" \
    -srcfolder "${STAGE_DIR}" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "${DMG_PATH}"

echo "==> Verifying ${DMG_PATH}..."
hdiutil verify "${DMG_PATH}"

echo "==> Done: ${DMG_PATH}"
ls -lh "${DMG_PATH}"
