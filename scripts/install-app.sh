#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Fovea"
SRC="${ROOT_DIR}/dist/${APP_NAME}.app"
DEST="/Applications/${APP_NAME}.app"

BUILD_ARGS=()

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Builds ${APP_NAME}.app and atomically replaces ${DEST} with rollback on failure.

Options:
  --universal            Build universal binary (arm64 + x86_64)
  --debug                Build debug binary instead of release
  --scratch-path <path>  Custom SwiftPM scratch path
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --universal|--debug)
            BUILD_ARGS+=("$1")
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

"${ROOT_DIR}/scripts/build-app.sh" "${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}"

# Gracefully stop running instances so applicationWillTerminate restores gamma and displays.
pkill -TERM -x "${APP_NAME}" 2>/dev/null || true
for _ in $(seq 1 25); do
    if ! pgrep -x "${APP_NAME}" >/dev/null 2>&1; then
        break
    fi
    sleep 0.2
done

if pgrep -x "${APP_NAME}" >/dev/null 2>&1; then
    pkill -KILL -x "${APP_NAME}" 2>/dev/null || true
    sleep 0.2
fi

STAGING="/Applications/.${APP_NAME}.app.staging.$$"
BACKUP="/Applications/.${APP_NAME}.app.backup.$$"
cleanup() {
    rm -rf "${STAGING}"
    if [[ ! -e "${DEST}" && -e "${BACKUP}" ]]; then
        mv "${BACKUP}" "${DEST}" || true
    fi
}
trap cleanup EXIT

rm -rf "${STAGING}" "${BACKUP}"
ditto "${SRC}" "${STAGING}"
xattr -dr com.apple.quarantine "${STAGING}" 2>/dev/null || true

if [[ -e "${DEST}" ]]; then
    mv "${DEST}" "${BACKUP}"
fi

if mv "${STAGING}" "${DEST}"; then
    rm -rf "${BACKUP}"
else
    echo "error: atomic install failed; rolling back previous version..." >&2
    if [[ -e "${BACKUP}" ]]; then
        mv "${BACKUP}" "${DEST}"
    fi
    exit 1
fi

# Stop any instance launched by SMAppService from the moved backup inode during swap.
if pgrep -x "${APP_NAME}" >/dev/null 2>&1; then
    pkill -TERM -x "${APP_NAME}" 2>/dev/null || true
    for _ in $(seq 1 15); do
        pgrep -x "${APP_NAME}" >/dev/null 2>&1 || break
        sleep 0.1
    done
fi

open "${DEST}"

if DR_OUT="$(codesign -dr - "${DEST}" 2>&1)"; then
    if printf '%s' "${DR_OUT}" | grep -Fq 'cdhash'; then
        echo "==> Installed and launched ${DEST} (ad-hoc signature; run ./scripts/setup-signing.sh local-cert to preserve TCC)"
    else
        echo "==> Installed and launched ${DEST} (stable signature; TCC permissions preserved)"
    fi
else
    echo "==> Installed and launched ${DEST} (unsigned or invalid signature)"
fi
