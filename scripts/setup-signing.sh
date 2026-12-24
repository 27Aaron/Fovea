#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="${CERT_NAME:-Temoto Dev}"
LOGIN_KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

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

    local tmpdir
    tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/temoto-cert.XXXXXX")"
    trap 'rm -rf "${tmpdir}"' EXIT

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
O  = Temoto Local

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
    echo "==> Selected certificate: ${name} (${sha1})"

    local out_dir
    out_dir="$(mktemp -d "${TMPDIR:-/tmp}/temoto-ci-export.XXXXXX")"
    local p12_path="${out_dir}/macos-sign.p12"
    local b64_path="${out_dir}/macos-sign.p12.b64"
    local p12_pass
    p12_pass="$(openssl rand -base64 24 | tr -d '\r\n')"

    if ! security export -k "${LOGIN_KEYCHAIN}" -t identities -f pkcs12 -P "${p12_pass}" -o "${p12_path}" 2>/dev/null; then
        echo "error: non-interactive export blocked by keychain ACL." >&2
        echo "       Export the certificate as .p12 from Keychain Access and run:" >&2
        echo "         base64 -i <cert.p12> | gh secret set MACOS_SIGN_P12_BASE64" >&2
        echo "         printf '%s' '<password>' | gh secret set MACOS_SIGN_P12_PASSWORD" >&2
        echo "         printf '%s' '${name}' | gh secret set MACOS_SIGN_IDENTITY" >&2
        rm -rf "${out_dir}"
        exit 1
    fi

    base64 -i "${p12_path}" | tr -d '\r\n' > "${b64_path}"

    cat <<EOF

Exported encrypted .p12 to ${out_dir}. Configure GitHub Secrets with:

  gh secret set MACOS_SIGN_P12_BASE64 < "${b64_path}"
  printf '%s' '${p12_pass}' | gh secret set MACOS_SIGN_P12_PASSWORD
  printf '%s' '${name}' | gh secret set MACOS_SIGN_IDENTITY

Remove temporary files immediately afterward:
  rm -rf "${out_dir}"
EOF
}

case "${1:-}" in
    local-cert) cmd_local_cert ;;
    export-ci)  cmd_export_ci ;;
    -h|--help)  usage; exit 0 ;;
    *)          usage >&2; exit 1 ;;
esac
