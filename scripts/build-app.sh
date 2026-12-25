#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Fovea"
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

BUILD_BASE="${SCRATCH_PATH:-${ROOT_DIR}/.build/dist}"
cd "${ROOT_DIR}"

if [[ "${UNIVERSAL}" -eq 1 ]]; then
    echo "==> Building ${APP_NAME} and foveactl (${CONFIG}, universal arm64 + x86_64)..."
    swift build -c "${CONFIG}" --arch arm64 --scratch-path "${BUILD_BASE}-arm64" --product "${APP_NAME}"
    swift build -c "${CONFIG}" --arch x86_64 --scratch-path "${BUILD_BASE}-x86_64" --product "${APP_NAME}"
    swift build -c "${CONFIG}" --arch arm64 --scratch-path "${BUILD_BASE}-arm64" --product "foveactl"
    swift build -c "${CONFIG}" --arch x86_64 --scratch-path "${BUILD_BASE}-x86_64" --product "foveactl"

    ARM64_DIR="$(swift build -c "${CONFIG}" --arch arm64 --scratch-path "${BUILD_BASE}-arm64" --show-bin-path)"
    X86_DIR="$(swift build -c "${CONFIG}" --arch x86_64 --scratch-path "${BUILD_BASE}-x86_64" --show-bin-path)"

    mkdir -p "${DIST_DIR}"
    BUILT_BIN="${DIST_DIR}/${APP_NAME}.universal.tmp"
    BUILT_CLI="${DIST_DIR}/foveactl.universal.tmp"
    lipo -create "${ARM64_DIR}/${APP_NAME}" "${X86_DIR}/${APP_NAME}" -output "${BUILT_BIN}"
    lipo -create "${ARM64_DIR}/foveactl" "${X86_DIR}/foveactl" -output "${BUILT_CLI}"
else
    echo "==> Building ${APP_NAME} and foveactl (${CONFIG}, native $(uname -m))..."
    swift build -c "${CONFIG}" --scratch-path "${BUILD_BASE}" --product "${APP_NAME}"
    swift build -c "${CONFIG}" --scratch-path "${BUILD_BASE}" --product "foveactl"
    BIN_DIR="$(swift build -c "${CONFIG}" --scratch-path "${BUILD_BASE}" --show-bin-path)"
    BUILT_BIN="${BIN_DIR}/${APP_NAME}"
    BUILT_CLI="${BIN_DIR}/foveactl"
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BUILT_BIN}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "${BUILT_CLI}" "${APP_BUNDLE}/Contents/MacOS/foveactl"
chmod +x "${APP_BUNDLE}/Contents/MacOS/foveactl"
if [[ "${UNIVERSAL}" -eq 1 ]]; then
    rm -f "${BUILT_BIN}" "${BUILT_CLI}"
fi

cp "${INFO_PLIST}" "${APP_BUNDLE}/Contents/Info.plist"
GIT_SHA="$(git -C "${ROOT_DIR}" rev-parse --short=7 HEAD 2>/dev/null || echo dev)"
/usr/libexec/PlistBuddy -c "Delete :FoveaGitCommit" "${APP_BUNDLE}/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :FoveaGitCommit string ${GIT_SHA}" "${APP_BUNDLE}/Contents/Info.plist"

cp "${ICON_FILE}" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

if [[ -f "${ROOT_DIR}/Resources/Localizable.xcstrings" && -f "${ROOT_DIR}/scripts/xcstrings-compile.py" ]]; then
    python3 "${ROOT_DIR}/scripts/xcstrings-compile.py" \
        "${ROOT_DIR}/Resources/Localizable.xcstrings" \
        "${APP_BUNDLE}/Contents/Resources"
fi

if [[ -x "${ROOT_DIR}/scripts/appintents.sh" ]]; then
    INTENTS_SCRATCH="${BUILD_BASE}"
    INTENTS_ARCH="$(uname -m)"
    if [[ "${UNIVERSAL}" -eq 1 ]]; then
        INTENTS_SCRATCH="${BUILD_BASE}-arm64"
        INTENTS_ARCH="arm64"
    fi
    "${ROOT_DIR}/scripts/appintents.sh" "${INTENTS_SCRATCH}" "${APP_BUNDLE}" "${INTENTS_ARCH}"
fi

KEYCHAIN_ARGS=()
if [[ -n "${CODESIGN_KEYCHAIN:-}" ]]; then
    KEYCHAIN_ARGS=(--keychain "${CODESIGN_KEYCHAIN}")
fi

pick_valid_identity() {
    local pattern="$1"
    local identities_output=""
    if [[ -n "${CODESIGN_KEYCHAIN:-}" ]]; then
        identities_output="$(security find-identity -v -p codesigning "${CODESIGN_KEYCHAIN}" 2>/dev/null || true)"
    else
        identities_output="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    fi
    printf '%s\n' "${identities_output}" | python3 -c '
import re, sys
pat = re.compile(sys.argv[1])
for line in sys.stdin:
    if "CSSMERR_" in line:
        continue
    m = re.match(r"^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+\"([^\"]+)\"", line)
    if m and pat.search(m.group(2)):
        print(f"{m.group(1).upper()}|{m.group(2)}")
        sys.exit(0)
' "${pattern}"
}

extract_cert_ou() {
    local identity="$1"
    local cert_query_args=()
    if [[ -n "${CODESIGN_KEYCHAIN:-}" ]]; then
        cert_query_args=("${CODESIGN_KEYCHAIN}")
    fi
    python3 - "${identity}" "${cert_query_args[@]+"${cert_query_args[@]}"}" <<'PY'
import re, subprocess, sys
identity = sys.argv[1].strip()
keychains = sys.argv[2:]
is_sha1 = bool(re.fullmatch(r"[0-9A-Fa-f]{40}", identity))

cmd = ["security", "find-certificate", "-a", "-Z", "-p"]
if not is_sha1:
    cmd += ["-c", identity]
cmd += keychains
out = subprocess.check_output(cmd, stderr=subprocess.DEVNULL).decode("utf-8", "ignore")

blocks = re.split(r"(?=SHA-256 hash:)", out)
target_pem = None
for blk in blocks:
    pem_m = re.search(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", blk, re.S)
    if not pem_m:
        continue
    if is_sha1:
        sha1_m = re.search(r"SHA-1 hash:\s*([0-9A-Fa-f]{40})", blk)
        if sha1_m and sha1_m.group(1).upper() == identity.upper():
            target_pem = pem_m.group(0)
            break
    else:
        target_pem = pem_m.group(0)
        break

if not target_pem:
    sys.exit(0)

subj = subprocess.check_output(
    ["openssl", "x509", "-noout", "-subject", "-nameopt", "RFC2253"],
    input=target_pem.encode(),
    stderr=subprocess.DEVNULL,
).decode("utf-8", "ignore")
m = re.search(r"(?:^|,)OU=([^,\n]+)", subj)
if m:
    print(m.group(1).strip())
PY
}

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
SIGN_LABEL=""

if [[ -n "${SIGN_IDENTITY}" ]]; then
    if [[ "${SIGN_IDENTITY}" == "-" ]]; then
        SIGN_LABEL="ad-hoc (-)"
    elif [[ ! "${SIGN_IDENTITY}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        ESCAPED_NAME="$(printf '%s' "${SIGN_IDENTITY}" | sed 's/[][\.^$*+?(){}|/\\]/\\&/g')"
        RESOLVED="$(pick_valid_identity "^${ESCAPED_NAME}$")"
        if [[ -n "${RESOLVED}" ]]; then
            SIGN_IDENTITY="${RESOLVED%%|*}"
            SIGN_LABEL="${RESOLVED#*|}"
        else
            SIGN_LABEL="${SIGN_IDENTITY}"
        fi
    else
        SIGN_LABEL="${SIGN_IDENTITY}"
        LABEL_LOOKUP="$(
            if [[ -n "${CODESIGN_KEYCHAIN:-}" ]]; then
                security find-identity -v -p codesigning "${CODESIGN_KEYCHAIN}" 2>/dev/null || true
            else
                security find-identity -v -p codesigning 2>/dev/null || true
            fi | awk -v sha="$(printf '%s' "${SIGN_IDENTITY}" | tr '[:lower:]' '[:upper:]')" \
                'toupper($2)==sha { sub(/^[^"]*"/,""); sub(/"[^"]*$/,""); print; exit }'
        )"
        if [[ -n "${LABEL_LOOKUP}" ]]; then
            SIGN_LABEL="${LABEL_LOOKUP}"
        fi
    fi
else
    for pattern in \
        '^Developer ID Application:' \
        '^Fovea Dev$' \
        '^Apple Development:'; do
        PICKED="$(pick_valid_identity "${pattern}")"
        if [[ -n "${PICKED}" ]]; then
            SIGN_IDENTITY="${PICKED%%|*}"
            SIGN_LABEL="${PICKED#*|}"
            break
        fi
    done
    if [[ -z "${SIGN_IDENTITY}" ]]; then
        SIGN_IDENTITY="-"
        SIGN_LABEL="ad-hoc (-)"
    fi
fi

# Anchor Apple Development designated requirements to subject.OU so TCC survives rebuilds.
APP_SIGN_ARGS=(--force --deep "${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"}" --sign "${SIGN_IDENTITY}")
if [[ "${SIGN_IDENTITY}" != "-" && "${SIGN_LABEL}" == Apple\ Development:* ]]; then
    CERT_OU="$(extract_cert_ou "${SIGN_IDENTITY}")"
    if [[ -n "${CERT_OU}" ]]; then
        APP_SIGN_ARGS+=(
            -r="designated => identifier \"com.fovea.app\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.1] /* exists */ and certificate leaf[subject.OU] = \"${CERT_OU}\""
        )
    fi
elif [[ "${SIGN_IDENTITY}" != "-" && "${SIGN_LABEL}" == Developer\ ID\ Application:* ]]; then
    APP_SIGN_ARGS+=(--options runtime --timestamp)
fi

echo "==> Signing ${APP_BUNDLE} (${SIGN_LABEL})..."
codesign "${APP_SIGN_ARGS[@]}" "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "note: ad-hoc signing used; macOS Accessibility permission resets across rebuilds."
    echo "      Run ./scripts/setup-signing.sh local-cert to create a stable local certificate."
else
    DR_LINE="$(codesign -dr - "${APP_BUNDLE}" 2>&1 | grep -E '^(# )?designated =>' | head -n 1 || true)"
    echo "==> Code signature: ${SIGN_LABEL} (${SIGN_IDENTITY})"
    if [[ -n "${DR_LINE}" ]]; then
        echo "    ${DR_LINE#\# }"
    fi
fi

echo "==> Done: ${APP_BUNDLE} (git ${GIT_SHA})"
file "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
lipo -info "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
