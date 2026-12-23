#!/usr/bin/env bash
# Fills the secrets of the GitHub environment `macos-signing`, which is what the workflow
# (.github/workflows/macos.yml) signs and notarizes with. Run ONCE, by the person who holds
# the keys, at a terminal of the Mac that has released so far; again only after a key changed.
# Nothing else runs it, and it contains no secret and no key's name: only the procedure.
#
#   release/ci/set-secrets.sh                        check the environment, say what will be
#                                                    read, ask, then set every secret
#   release/ci/set-secrets.sh --create-environment   first create the environment, admitting
#                                                    the branch main and tags matching v*
#   release/ci/set-secrets.sh --only NAME[,NAME...]  set only these groups: CODESIGN, NOTARY,
#                                                    SPARKLE
#   release/ci/set-secrets.sh --apple-id             notarization with an Apple ID instead of
#                                                    an App Store Connect API key (asked for)
#
# The repository is duckdb/dux (REPO=<owner>/<name> for another).
#
# No value is ever printed, passed as an argument, or left behind: each one goes from where it
# is kept straight into `gh secret set`, which encrypts it on this Mac for the repository
# before sending it. What has to be a file for a moment (the Sparkle key, the parts of the
# identity while it is checked) is written into a folder only this user can read, which is
# removed when the script ends, however it ends. (The one file the script does not make is
# the .p12 you export yourself, see below.)
#
# The secrets, and where each comes from:
#
#   OSX_CODESIGN_BUILD_CERTIFICATE_BASE64
#   OSX_CODESIGN_P12_PASSWORD      the Developer ID Application identity (certificate and
#                                  private key) named by CODESIGN_IDENTITY in
#                                  release/release.env. macOS exports a single identity only
#                                  by hand: Keychain Access > login > My Certificates > that
#                                  certificate > File > Export Items... > .p12, with a new
#                                  password (macOS asks for the login password to let the
#                                  key out). Name the file:
#                                  DEVELOPER_ID_P12=<file> release/ci/set-secrets.sh
#                                  The script asks for the .p12's password without showing
#                                  it, checks that the file holds this one identity and
#                                  nothing else, and sends both. Delete the file afterwards.
#   OSX_CODESIGN_KEYCHAIN_PASSWORD a random password, made here, for the keychain the signing
#                                  job creates and deletes
#   NOTARY_API_KEY_P8_BASE64       the App Store Connect API key and its two ids, from
#   NOTARY_KEY_ID                  .local/notary.env (RELEASE_NOTARY_ENV for another file),
#   NOTARY_ISSUER_ID               read the way release/release-local.sh reads it
#   (with --apple-id instead:      OSX_NOTARIZE_APPLE_ID, OSX_NOTARIZE_PASSWORD (an
#                                  app-specific password), OSX_NOTARIZE_TEAM_ID, each asked
#                                  for. The workflow uses these only when there is no API key.)
#   SPARKLE_ED_PRIVATE_KEY         the private key that signs updates, from the login Keychain
#                                  (account SPARKLE_KEYCHAIN_ACCOUNT of release/release.env),
#                                  as Sparkle's own generate_keys exports it. Its public half
#                                  must be SPARKLE_PUBLIC_ED_KEY of release/release.env.
#
# Needs: gh, signed in as somebody who administers the repository; a build of this checkout
# (swift build or scripts/build-app.sh), which is where generate_keys comes from.
set -euo pipefail
set +x

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
REPO="${REPO:-duckdb/dux}"
ENVIRONMENT=macos-signing
ALL="CODESIGN NOTARY SPARKLE"
fail() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }
usage() { echo "usage: set-secrets.sh [--create-environment] [--apple-id] [--only NAME[,NAME...]]   (names: CODESIGN, NOTARY, SPARKLE)" >&2; exit 2; }

CREATE=0
APPLE_ID=0
ONLY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --create-environment) CREATE=1 ;;
    --apple-id) APPLE_ID=1 ;;
    --only) shift; [ $# -gt 0 ] || usage; ONLY="$(printf '%s' "$1" | tr ',' ' ')" ;;
    *) usage ;;
  esac
  shift
done
for name in $ONLY; do
  case " $ALL " in *" $name "*) ;; *) usage ;; esac
done
wanted() { [ -z "$ONLY" ] || case " $ONLY " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

[ -t 0 ] && [ -t 2 ] || fail "run this at a terminal: it asks before it reads anything"
command -v gh >/dev/null || fail "gh is needed"
[[ "$REPO" =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$ ]] || fail "REPO must be <owner>/<name>"
gh auth status >/dev/null 2>&1 || fail "gh is not signed in (gh auth login)"

# One secret: the value on stdin, nothing on stdout but the name.
put() {
  gh secret set "$1" --env "$ENVIRONMENT" --repo "$REPO" >/dev/null || fail "could not set $1"
  echo "set $1"
}
# One value typed at the terminal, not shown, straight into a secret.
ask_and_put() {  # secret name, what to ask for
  local value
  printf '%s (not shown): ' "$2" >&2
  IFS= read -rs value; echo >&2
  [ -n "$value" ] || fail "nothing was entered for $1"
  printf '%s' "$value" | put "$1"
  unset value
}

# A folder of this user's only, gone when the script ends.
umask 077
WORK="$(mktemp -d "${TMPDIR:-/tmp}/set-secrets.XXXXXX")"
chmod 700 "$WORK"
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# ---- settings, read as data
SETTINGS="$("$ROOT/release/load-env.sh")"
setting() { printf '%s\n' "$SETTINGS" | sed -n "s/^$1=//p"; }
CODESIGN_IDENTITY="$(setting CODESIGN_IDENTITY)"
SPARKLE_PUBLIC_ED_KEY="$(setting SPARKLE_PUBLIC_ED_KEY)"
SPARKLE_ACCOUNT="$(setting SPARKLE_KEYCHAIN_ACCOUNT)"
[ -n "$CODESIGN_IDENTITY" ] || fail "CODESIGN_IDENTITY is empty in release/release.env"
[ -n "$SPARKLE_PUBLIC_ED_KEY" ] || fail "SPARKLE_PUBLIC_ED_KEY is empty in release/release.env"
[ -n "$SPARKLE_ACCOUNT" ] || fail "SPARKLE_KEYCHAIN_ACCOUNT is empty in release/release.env"
NOTARY_FILE="${RELEASE_NOTARY_ENV:-$ROOT/.local/notary.env}"

# ---- the environment: there, and for main and tags v* only
step "the environment '$ENVIRONMENT' of $REPO"
WANT="branch main, tag v*"
policies() {
  gh api "repos/$REPO/environments/$ENVIRONMENT/deployment-branch-policies" --jq '[.branch_policies[] | .type + " " + .name] | sort | join(", ")' 2>/dev/null
}
if [ "$CREATE" = "1" ]; then
  gh api -X PUT "repos/$REPO/environments/$ENVIRONMENT" \
    -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true' >/dev/null ||
    fail "the environment could not be created (the signed-in account must administer $REPO)"
  HAVE="$(policies)" || HAVE=""
  case ", $HAVE," in *", branch main,"*) ;; *)
    gh api -X POST "repos/$REPO/environments/$ENVIRONMENT/deployment-branch-policies" -f name=main -f type=branch >/dev/null ||
      fail "the rule 'branch main' could not be added to the environment" ;;
  esac
  case ", $HAVE," in *", tag v*,"*) ;; *)
    gh api -X POST "repos/$REPO/environments/$ENVIRONMENT/deployment-branch-policies" -f 'name=v*' -f type=tag >/dev/null ||
      fail "the rule 'tags matching v*' could not be added to the environment" ;;
  esac
fi
HAVE="$(policies)" || HAVE="(none: the environment is not there)"
if [ "$HAVE" != "$WANT" ]; then
  echo "The environment must exist and admit the branch main and tags matching v*, and nothing else; it has: ${HAVE:-(no rule: every branch and tag is admitted)}" >&2
  echo "Without that rule a workflow on any branch could ask for these secrets. Run this script with" >&2
  echo "--create-environment, or set it in the browser: Settings > Environments > $ENVIRONMENT >" >&2
  echo "Deployment branches and tags > Selected branches and tags." >&2
  exit 1
fi
echo "admits: $HAVE"
REVIEWERS="$(gh api "repos/$REPO/environments/$ENVIRONMENT" --jq '[.protection_rules[] | select(.type == "required_reviewers") | .reviewers[]] | length' 2>/dev/null || echo 0)"
if [ "${REVIEWERS:-0}" = "0" ]; then
  echo "note: the environment has no required reviewers. With them, somebody approves each signing run before" >&2
  echo "      a secret is handed out: Settings > Environments > $ENVIRONMENT > Required reviewers." >&2
else
  echo "required reviewers: $REVIEWERS"
fi

if wanted CODESIGN; then
  [ -n "${DEVELOPER_ID_P12:-}" ] ||
    fail "export '$CODESIGN_IDENTITY' from Keychain Access (login > My Certificates > Export Items..., as .p12, with a new password) and run again with DEVELOPER_ID_P12=<that file>; or leave it out with --only"
  [ -f "$DEVELOPER_ID_P12" ] || fail "DEVELOPER_ID_P12 names no file"
fi

# ---- what is about to be read, before anything is
step "what this will read on this Mac, and send (encrypted by gh) to the environment '$ENVIRONMENT' of $REPO"
if wanted CODESIGN; then
  echo "  - the .p12 file named by DEVELOPER_ID_P12, and its password, which you type"
  echo "      -> OSX_CODESIGN_BUILD_CERTIFICATE_BASE64, OSX_CODESIGN_P12_PASSWORD, and a new random OSX_CODESIGN_KEYCHAIN_PASSWORD"
fi
if wanted NOTARY; then
  if [ "$APPLE_ID" = "1" ]; then
    echo "  - an Apple ID, its app-specific password and the team id, which you type"
    echo "      -> OSX_NOTARIZE_APPLE_ID, OSX_NOTARIZE_PASSWORD, OSX_NOTARIZE_TEAM_ID"
  else
    echo "  - the notarization settings (environment, then .local/notary.env or RELEASE_NOTARY_ENV) and the .p8 key file they name"
    echo "      -> NOTARY_API_KEY_P8_BASE64, NOTARY_KEY_ID, NOTARY_ISSUER_ID"
  fi
fi
if wanted SPARKLE; then
  echo "  - the Sparkle private key in the login keychain (account $SPARKLE_ACCOUNT); macOS will ask whether generate_keys may use it"
  echo "      -> SPARKLE_ED_PRIVATE_KEY"
fi
echo "No value is shown. Temporary files are in a private folder that is removed when this ends."
printf 'Go on? [y/N] ' >&2
IFS= read -r ANSWER
case "$ANSWER" in y|Y|yes) ;; *) echo "nothing was read, nothing was set"; exit 0 ;; esac

# ---- the Developer ID identity
if wanted CODESIGN; then
  step "the Developer ID identity (OSX_CODESIGN_BUILD_CERTIFICATE_BASE64, OSX_CODESIGN_P12_PASSWORD, OSX_CODESIGN_KEYCHAIN_PASSWORD)"
  # The identity is exported by hand, the one way macOS offers for a single identity:
  #   Keychain Access > login > My Certificates > the certificate named below > File > Export Items...
  #   > format "Personal Information Exchange (.p12)", with a new password.
  printf 'Password of %s (not shown): ' "$DEVELOPER_ID_P12" >&2
  IFS= read -rs GIVEN; echo >&2
  # The password travels in a file of the private folder, never as an argument.
  printf '%s' "$GIVEN" > "$WORK/in.pw"; unset GIVEN
  cp "$DEVELOPER_ID_P12" "$WORK/all.p12"
  # Checked before it is sent: the password opens the file, and what is in it is this
  # identity and no other (certificate, not expired, and the private key that belongs to it).
  /usr/bin/openssl pkcs12 -in "$WORK/all.p12" -passin "file:$WORK/in.pw" -nokeys -clcerts 2>/dev/null |
    LC_ALL=C awk -v dir="$WORK" '/-----BEGIN CERTIFICATE-----/ {n++; on=1} on {print > (dir "/cert-" n ".pem")} /-----END CERTIFICATE-----/ {on=0}'
  /usr/bin/openssl pkcs12 -in "$WORK/all.p12" -passin "file:$WORK/in.pw" -nocerts -nodes 2>/dev/null |
    LC_ALL=C awk -v dir="$WORK" '/-----BEGIN [A-Z ]*PRIVATE KEY-----/ {n++; on=1} on {print > (dir "/key-" n ".pem")} /-----END [A-Z ]*PRIVATE KEY-----/ {on=0}'
  ls "$WORK"/cert-*.pem >/dev/null 2>&1 || fail "the .p12 could not be read (wrong password?) or holds no certificate"
  [ "$(ls "$WORK"/cert-*.pem | wc -l | tr -d ' ')" = "1" ] && [ "$(ls "$WORK"/key-*.pem 2>/dev/null | wc -l | tr -d ' ')" = "1" ] ||
    fail "the .p12 must hold exactly one identity (one certificate and its private key): export only '$CODESIGN_IDENTITY'"
  CERT="$WORK/cert-1.pem"
  CN="$(/usr/bin/openssl x509 -in "$CERT" -noout -subject -nameopt multiline 2>/dev/null | sed -n 's/^ *commonName *= *//p')"
  [ "$CN" = "$CODESIGN_IDENTITY" ] || fail "the certificate in the .p12 is '$CN', not '$CODESIGN_IDENTITY'"
  /usr/bin/openssl x509 -in "$CERT" -noout -checkend 0 >/dev/null || fail "the certificate '$CODESIGN_IDENTITY' has expired"
  /usr/bin/openssl x509 -in "$CERT" -noout -pubkey > "$WORK/cert.pub"
  /usr/bin/openssl pkey -in "$WORK/key-1.pem" -pubout 2>/dev/null | cmp -s - "$WORK/cert.pub" ||
    fail "the private key in the .p12 does not belong to its certificate"
  echo "identity: $CODESIGN_IDENTITY, certificate valid until $(/usr/bin/openssl x509 -in "$CERT" -noout -enddate | sed 's/^notAfter=//')"
  base64 -i "$WORK/all.p12" | put OSX_CODESIGN_BUILD_CERTIFICATE_BASE64
  put OSX_CODESIGN_P12_PASSWORD < "$WORK/in.pw"
  rm -f "$WORK"/all.p12 "$WORK"/key-*.pem "$WORK"/cert-*.pem "$WORK"/*.pw "$WORK/cert.pub"
  # The password of the keychain the signing job makes for itself: made up here, used by
  # nobody else.
  /usr/bin/openssl rand -hex 24 | tr -d '\n' | put OSX_CODESIGN_KEYCHAIN_PASSWORD
  echo "now delete $DEVELOPER_ID_P12, unless it is your backup"
fi


# ---- notarization
if wanted NOTARY; then
  if [ "$APPLE_ID" = "1" ]; then
    step "notarization with an Apple ID (OSX_NOTARIZE_APPLE_ID, OSX_NOTARIZE_PASSWORD, OSX_NOTARIZE_TEAM_ID)"
    echo "The password is an app-specific one (account.apple.com > Sign-In and Security > App-Specific Passwords), not the account's."
    ask_and_put OSX_NOTARIZE_APPLE_ID "Apple ID (the e-mail address)"
    ask_and_put OSX_NOTARIZE_PASSWORD "App-specific password"
    ask_and_put OSX_NOTARIZE_TEAM_ID "Team id (ten characters)"
    echo "note: the workflow uses these only when NOTARY_API_KEY_P8_BASE64 is not set in the environment."
  else
    step "notarization (NOTARY_API_KEY_P8_BASE64, NOTARY_KEY_ID, NOTARY_ISSUER_ID)"
    # shellcheck source=release/notary-env.sh
    . "$ROOT/release/notary-env.sh"
    read_notary_file "$NOTARY_FILE" 0
    : "${NOTARY_KEY_PATH:?NOTARY_KEY_PATH is not set (in the environment or in .local/notary.env)}"
    : "${NOTARY_KEY_ID:?NOTARY_KEY_ID is not set}"
    : "${NOTARY_ISSUER_ID:?NOTARY_ISSUER_ID is not set}"
    [ -f "$NOTARY_KEY_PATH" ] || fail "the notarization key file named by NOTARY_KEY_PATH was not found"
    grep -q -e '-----BEGIN PRIVATE KEY-----' "$NOTARY_KEY_PATH" || fail "the file named by NOTARY_KEY_PATH is not a .p8 key"
    base64 -i "$NOTARY_KEY_PATH" | put NOTARY_API_KEY_P8_BASE64
    printf '%s' "$NOTARY_KEY_ID" | put NOTARY_KEY_ID
    printf '%s' "$NOTARY_ISSUER_ID" | put NOTARY_ISSUER_ID
  fi
fi

# ---- the Sparkle key
if wanted SPARKLE; then
  step "the key that signs updates (SPARKLE_ED_PRIVATE_KEY)"
  GENERATE_KEYS=""
  for dir in "${SPARKLE_BIN:-}" "$ROOT/.build/arm64/artifacts/sparkle/Sparkle/bin" "$ROOT/.build/artifacts/sparkle/Sparkle/bin"; do
    if [ -n "$dir" ] && [ -x "$dir/generate_keys" ]; then GENERATE_KEYS="$dir/generate_keys"; break; fi
  done
  [ -n "$GENERATE_KEYS" ] || fail "Sparkle's generate_keys was not found: build first (scripts/build-app.sh), or set SPARKLE_BIN"
  echo "macOS may ask whether generate_keys may use the key in the login keychain: Allow."
  PUBLIC="$("$GENERATE_KEYS" --account "$SPARKLE_ACCOUNT" -p)" || fail "the login keychain has no Sparkle key for the account $SPARKLE_ACCOUNT"
  [ "$PUBLIC" = "$SPARKLE_PUBLIC_ED_KEY" ] ||
    fail "the Sparkle key of the account $SPARKLE_ACCOUNT is not the one whose public half is SPARKLE_PUBLIC_ED_KEY in release/release.env"
  "$GENERATE_KEYS" --account "$SPARKLE_ACCOUNT" -x "$WORK/sparkle.key" >/dev/null || fail "the Sparkle key could not be exported"
  [ -s "$WORK/sparkle.key" ] || fail "the Sparkle key could not be exported"
  put SPARKLE_ED_PRIVATE_KEY < "$WORK/sparkle.key"
  rm -f "$WORK/sparkle.key"
fi

step "the secrets of the environment '$ENVIRONMENT' now (names only)"
gh secret list --env "$ENVIRONMENT" --repo "$REPO"
if [ "$(gh variable get MACOS_SIGNING_READY --repo "$REPO" 2>/dev/null || true)" != "true" ]; then
  echo "When all of them are there, switch signing on:  gh variable set MACOS_SIGNING_READY --body true --repo $REPO"
fi
LOOSE="$(gh secret list --repo "$REPO" 2>/dev/null | awk '{print $1}' | grep -E '^(OSX_CODESIGN_|OSX_NOTARIZE_|NOTARY_|SPARKLE_)' || true)"
if [ -n "$LOOSE" ]; then
  echo "warning: the repository itself (not the environment) also has: $(echo $LOOSE). A repository secret is handed to every workflow on every branch: delete these (gh secret delete NAME --repo $REPO)." >&2
fi
