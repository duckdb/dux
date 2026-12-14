#!/usr/bin/env bash
# The notarization settings, for the scripts that notarize (release/release-local.sh,
# release/sign-and-notarize.sh, release/sign-and-notarize-dmg.sh). Sourced, not run.
#
# Two functions: read_notary_file, which reads the settings of this Mac from a file, and
# notary_auth (at the end), which turns the settings into notarytool's arguments.
#
#   read_notary_file <file> 0
#
# Reads NOTARY_KEY_PATH, NOTARY_KEY_ID and NOTARY_ISSUER_ID from a file of KEY=value lines
# (.local/notary.env) and exports each one that the environment does not have already. The
# file is parsed as data, not executed; only the three known keys are taken. One level of
# ". /other/file" (or "source /other/file") is followed, so that the settings can live in one
# place for several projects. A file that is not there is no error. Nothing is printed.
read_notary_file() {  # file, depth
  local file="$1" depth="$2" line key value
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line#export }"
    case "$line" in
      ''|'#'*) continue ;;
      ". "*|"source "*)
        if [ "$depth" = "0" ]; then
          value="${line#* }"
          case "$value" in "~/"*) value="$HOME/${value#\~/}" ;; esac
          read_notary_file "$value" 1
        fi
        continue ;;
    esac
    key="${line%%=*}"; value="${line#*=}"
    value="${value#\"}"; value="${value%\"}"; value="${value#\'}"; value="${value%\'}"
    case "$value" in "~/"*) value="$HOME/${value#\~/}" ;; esac
    case "$key" in
      NOTARY_KEY_PATH|NOTARY_KEY_ID|NOTARY_ISSUER_ID)
        if [ -z "${!key:-}" ]; then export "$key=$value"; fi ;;
    esac
  done < "$file"
}

# notary_auth: fills the array NOTARY_AUTH with what notarytool takes to sign in, from the
# environment, and returns 1 with the reason when the settings are not complete. Two forms:
#
#   an App Store Connect API key (preferred: a key of its own, which can be revoked alone)
#     NOTARY_KEY_PATH (the .p8 file), NOTARY_KEY_ID, NOTARY_ISSUER_ID
#   an Apple ID with an app-specific password (only when none of the three above is set)
#     NOTARY_APPLE_ID, NOTARY_APPLE_PASSWORD, NOTARY_APPLE_TEAM_ID
#     (the password is then an argument of notarytool, visible to other processes of this
#     machine while it runs: for a machine that does one job and is thrown away)
#
# Nothing is printed but the reason for a refusal, which names settings and never values.
notary_auth() {
  NOTARY_AUTH=()
  if [ -n "${NOTARY_KEY_PATH:-}${NOTARY_KEY_ID:-}${NOTARY_ISSUER_ID:-}" ]; then
    [ -n "${NOTARY_KEY_PATH:-}" ] || { echo "error: set NOTARY_KEY_PATH to the App Store Connect API key (.p8)" >&2; return 1; }
    [ -n "${NOTARY_KEY_ID:-}" ] || { echo "error: set NOTARY_KEY_ID" >&2; return 1; }
    [ -n "${NOTARY_ISSUER_ID:-}" ] || { echo "error: set NOTARY_ISSUER_ID" >&2; return 1; }
    [ -f "$NOTARY_KEY_PATH" ] || { echo "error: the notarization key file named by NOTARY_KEY_PATH was not found" >&2; return 1; }
    NOTARY_AUTH=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
  elif [ -n "${NOTARY_APPLE_ID:-}${NOTARY_APPLE_PASSWORD:-}${NOTARY_APPLE_TEAM_ID:-}" ]; then
    [ -n "${NOTARY_APPLE_ID:-}" ] || { echo "error: set NOTARY_APPLE_ID" >&2; return 1; }
    [ -n "${NOTARY_APPLE_PASSWORD:-}" ] || { echo "error: set NOTARY_APPLE_PASSWORD (an app-specific password)" >&2; return 1; }
    [ -n "${NOTARY_APPLE_TEAM_ID:-}" ] || { echo "error: set NOTARY_APPLE_TEAM_ID" >&2; return 1; }
    NOTARY_AUTH=(--apple-id "$NOTARY_APPLE_ID" --password "$NOTARY_APPLE_PASSWORD" --team-id "$NOTARY_APPLE_TEAM_ID")
  else
    echo "error: no notarization settings: NOTARY_KEY_PATH, NOTARY_KEY_ID and NOTARY_ISSUER_ID (an App Store Connect API key), or NOTARY_APPLE_ID, NOTARY_APPLE_PASSWORD and NOTARY_APPLE_TEAM_ID" >&2
    return 1
  fi
}
