#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="${CERT_NAME:-Fovea Dev}"
LOGIN_KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
SETUP_TMPDIR=""

cleanup_tmpdir() {
    if [[ -n "${SETUP_TMPDIR}" && -d "${SETUP_TMPDIR}" ]]; then
        rm -rf "${SETUP_TMPDIR}"
    fi
}
trap cleanup_tmpdir EXIT

usage() {
    cat <<EOF
Usage: $(basename "$0") <command>

Commands:
  local-cert    Create a 10-year self-signed code-signing certificate (${CERT_NAME})
                in the login keychain so Accessibility TCC grants survive rebuilds.
  export-ci     Export an existing Apple Development or Developer ID certificate
                to an encrypted .p12 archive with GitHub Secrets setup instructions.
EOF
}

cmd_local_cert() {
    if security find-identity -v -p codesigning "${LOGIN_KEYCHAIN}" 2>/dev/null | grep -Fq "\"${CERT_NAME}\""; then
        echo "Certificate '${CERT_NAME}' already exists in ${LOGIN_KEYCHAIN}:"
        security find-identity -v -p codesigning "${LOGIN_KEYCHAIN}" | grep -F "\"${CERT_NAME}\"" || true
        exit 0
    fi

    umask 077
    SETUP_TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/fovea-cert.XXXXXX")"
    local tmpdir="${SETUP_TMPDIR}"

    local conf="${tmpdir}/cert.cnf"
    local key="${tmpdir}/key.pem"
    local crt="${tmpdir}/crt.pem"
    local p12="${tmpdir}/cert.p12"
    local p12_pass
    p12_pass="$(openssl rand -hex 16)"

    cat > "${conf}" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = dn
x509_extensions    = codesign_ext
prompt             = no

[ dn ]
CN = ${CERT_NAME}
O  = Fovea Local

[ codesign_ext ]
basicConstraints = critical, CA:false
keyUsage         = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

    echo "==> Generating 10-year self-signed code-signing certificate '${CERT_NAME}'..."
    openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
        -config "${conf}" -keyout "${key}" -out "${crt}" >/dev/null 2>&1

    # macOS security import requires legacy PKCS#12 ciphers when OpenSSL 3 is active.
    if openssl pkcs12 -help 2>&1 | grep -q -- '-legacy'; then
        openssl pkcs12 -export -legacy -out "${p12}" -inkey "${key}" -in "${crt}" -passout "pass:${p12_pass}"
    else
        openssl pkcs12 -export -out "${p12}" -inkey "${key}" -in "${crt}" -passout "pass:${p12_pass}"
    fi

    echo "==> Importing certificate into login keychain..."
    security import "${p12}" -k "${LOGIN_KEYCHAIN}" -P "${p12_pass}" -T /usr/bin/codesign -T /usr/bin/security >/dev/null

    echo "==> Trusting certificate for code signing (password prompt may appear)..."
    security add-trusted-cert -r trustRoot -p codeSign -k "${LOGIN_KEYCHAIN}" "${crt}"

    echo "==> Ready:"
    security find-identity -v -p codesigning "${LOGIN_KEYCHAIN}" | grep -F "\"${CERT_NAME}\"" || true
    echo "Next: run ./scripts/install-app.sh and grant Accessibility once; future builds keep TCC."
}

cmd_export_ci() {
    local picked=""
    picked="$(security find-identity -v -p codesigning 2>/dev/null | python3 -c '
import re, sys
candidates = []
for line in sys.stdin:
    if "CSSMERR_" in line:
        continue
    m = re.match(r"^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+\"([^\"]+)\"", line)
    if not m:
        continue
    sha1, name = m.group(1).upper(), m.group(2)
    if name.startswith("Developer ID Application:"):
        candidates.append((0, sha1, name))
    elif name.startswith("Apple Development:"):
        candidates.append((1, sha1, name))
candidates.sort()
if candidates:
    _, sha1, name = candidates[0]
    print(f"{sha1}|{name}")
')"

    if [[ -z "${picked}" ]]; then
        echo "error: no valid Developer ID Application or Apple Development certificate found." >&2
        echo "       For local-only stable signing, run: ./scripts/setup-signing.sh local-cert" >&2
        exit 1
    fi

    local sha1="${picked%%|*}"
    local name="${picked#*|}"
    local quoted_name
    quoted_name="$(printf '%q' "${name}")"
    echo "==> Selected certificate: ${name} (${sha1})"

    cat <<EOF

For safety, this script does not run 'security export -t identities', because
that command exports EVERY identity and private key in login.keychain-db.

Instead, export ONLY this certificate from Keychain Access:
  1. Open Keychain Access -> login -> My Certificates
  2. Select "${name}" (SHA-1: ${sha1})
  3. Right-click -> Export... -> Personal Information Exchange (.p12)
  4. Protect the .p12 with a strong random password, then run:

  base64 -i <exported.p12> | tr -d '\\r\\n' | gh secret set MACOS_SIGN_P12_BASE64
  gh secret set MACOS_SIGN_P12_PASSWORD
  printf '%s' ${quoted_name} | gh secret set MACOS_SIGN_IDENTITY

Remove the exported .p12 file immediately after uploading the secrets.
EOF
}

case "${1:-}" in
    local-cert) cmd_local_cert ;;
    export-ci)  cmd_export_ci ;;
    -h|--help)  usage; exit 0 ;;
    *)          usage >&2; exit 1 ;;
esac
