#!/usr/bin/env bash
# Temporary keychain for the Developer ID Application certificate in a workflow's signing job
# (.github/workflows/macos.yml). It lives in the job's temp folder for the length of one job.
#
#   keychain.sh create    imports the certificate; prints the keychain's path on stdout
#   keychain.sh delete    removes the keychain, also from the search list (safe to repeat)
#
# create reads:
#   MACOS_CERT_P12_BASE64   base64 of the .p12 (certificate and private key)
#   MACOS_CERT_PASSWORD     password of the .p12
#   KEYCHAIN_PASSWORD       optional: the password of the keychain itself (default: a random one)
# both use:
#   RELEASE_KEYCHAIN        keychain path (default: $RUNNER_TEMP/dux-release.keychain-db)
#
# Not for a developer Mac: create puts the keychain on the user's search list.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Apple's "Developer ID Certification Authority" (G2) intermediate, the issuer of Developer ID
# Application certificates. Public; from https://www.apple.com/certificateauthority/ . A .p12
# of one identity holds only the leaf, and without the intermediate codesign fails with
# "unable to build chain to self-signed root" (errSecInternalComponent).
INTERMEDIATE="$HERE/DeveloperIDG2CA.cer"
INTERMEDIATE_SHA256="f16cd3c54c7f83cea4bf1a3e6a0819c8aaa8e4a1528fd144715f350643d2df3a"

TEMP="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
KEYCHAIN="${RELEASE_KEYCHAIN:-${TEMP%/}/dux-release.keychain-db}"

case "${1:-}" in
  create)
    : "${MACOS_CERT_P12_BASE64:?set MACOS_CERT_P12_BASE64}"
    : "${MACOS_CERT_PASSWORD:?set MACOS_CERT_PASSWORD}"
    [ "$(shasum -a 256 "$INTERMEDIATE" | awk '{print $1}')" = "$INTERMEDIATE_SHA256" ] ||
      { echo "error: $INTERMEDIATE is not the expected Apple intermediate" >&2; exit 1; }
    P12="$(umask 077; mktemp "${TEMP%/}/cert.XXXXXX")"
    trap 'rm -f "$P12"' EXIT
    printf '%s' "$MACOS_CERT_P12_BASE64" | base64 --decode > "$P12"
    # The keychain's own password: given (KEYCHAIN_PASSWORD), or made up here. It is needed
    # for the length of this call only; the keychain is deleted with the job.
    KEYCHAIN_PASSWORD="${KEYCHAIN_PASSWORD:-$(openssl rand -hex 24)}"
    security delete-keychain "$KEYCHAIN" >/dev/null 2>&1 || true
    security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >&2
    # No auto-lock while the job runs (six hours is far beyond the job's timeout).
    security set-keychain-settings -lut 21600 "$KEYCHAIN" >&2
    security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >&2
    security import "$P12" -k "$KEYCHAIN" -f pkcs12 -P "$MACOS_CERT_PASSWORD" \
      -T /usr/bin/codesign -T /usr/bin/security >&2
    # A .p12 that was exported with its chain has brought the intermediate along already: importing
    # it once more fails with "The specified item already exists in the keychain", which is fine.
    if ! SAID="$(security import "$INTERMEDIATE" -k "$KEYCHAIN" 2>&1)"; then
      case "$SAID" in
        *"already exists"*) ;;
        *) printf '%s\n' "$SAID" >&2; exit 1 ;;
      esac
    fi
    # Lets codesign use the key without a prompt (there is nobody to answer one).
    security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
    # On the search list, before what is there, so that codesign finds the identity and its chain.
    EXISTING=()
    while IFS= read -r line; do
      line="${line#"${line%%[![:space:]]*}"}"; line="${line#\"}"; line="${line%\"}"
      if [ -n "$line" ] && [ "$line" != "$KEYCHAIN" ]; then EXISTING+=("$line"); fi
    done < <(security list-keychains -d user)
    security list-keychains -d user -s "$KEYCHAIN" ${EXISTING[@]+"${EXISTING[@]}"} >&2
    if ! security find-identity -v -p codesigning "$KEYCHAIN" | grep 'Developer ID Application' >/dev/null; then
      echo "error: the .p12 holds no valid Developer ID Application identity" >&2
      exit 1
    fi
    # Exactly one: the secret is meant to hold the one identity that signs this app.
    COUNT="$(security find-identity -v -p codesigning "$KEYCHAIN" | grep -c '^ *[0-9][0-9]*) ' || true)"
    [ "$COUNT" = "1" ] || echo "warning: the .p12 holds $COUNT signing identities; one is expected" >&2
    printf '%s\n' "$KEYCHAIN"
    ;;
  delete)
    if [ -f "$KEYCHAIN" ]; then
      security delete-keychain "$KEYCHAIN" || true   # also takes it off the search list
    fi
    rm -f "$KEYCHAIN"
    ;;
  *)
    echo "usage: keychain.sh create|delete" >&2
    exit 2
    ;;
esac
