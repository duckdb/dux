#!/usr/bin/env bash
# Puts the Windows files of one release on the GitHub release of its tag. What the workflow's
# `release` job runs (.github/workflows/windows.yml); by hand it does the same. The
# counterpart of release/publish-github.sh, which does this for the macOS files: the two
# may run at the same moment for the same tag, in either order.
#
#   release/publish-github-windows.sh <folder with the installers and dux-update-windows.json>
#
# In the environment:
#   RELEASE_TAG           the tag (v0.2.0). It must exist in the repository.
#   GH_REPO               owner/name of the repository the release is in
#   GH_TOKEN              a token that may write the repository's contents (gh reads it)
#   PUBLISH_MARK_LATEST   with-macos (default) | yes | no: see step 5
#
# What it does, in this order, and stops at the first thing that is not right:
#   1. reads dux-update-windows.json (scripts/build-windows.ps1 wrote it, after the installers
#      were signed): it must be of this tag and name an installer for x64 and one for ARM64,
#      each signed, each with the size and checksum recorded there, and each with its copy
#      under the name that does not change with the version
#   2. makes the release of the tag when there is none: published, with the notes of
#      release/notes/<version>.md, but NOT yet the latest release. The macOS workflow may
#      make the release of the same tag at the same moment: when making it fails, the one
#      that is there is used.
#   3. uploads the files that are not there yet. A file that is there with other content is
#      never replaced: what was released stays what it was. The feed goes last.
#   4. reads the release back and compares every file's checksum
#   5. marks the release as the latest, when the macOS feed (appcast-macos.xml) is on it
#      too: "latest" is one mark for both platforms, and a release that is the latest
#      without the Mac's feed answers every installed Mac copy that asks for updates with
#      "not found". When the Mac's files are not there yet, the release is left as it is and
#      release/publish-github.sh marks it when it has put them there.
#      PUBLISH_MARK_LATEST=yes marks it whatever is there, =no never.
#
# Only the Windows files are touched; whatever else the release holds is left alone.
#
# The feed's format is the one scripts/build-windows.ps1 writes (Step-Feed, "schema": 1).
# This script reads it and stops at another schema: when the format changes, change it
# here as well.
set -euo pipefail
fail() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

DIR="${1:?usage: publish-github-windows.sh <folder>}"
: "${RELEASE_TAG:?set RELEASE_TAG}"
: "${GH_REPO:?set GH_REPO (owner/name)}"
[[ "$RELEASE_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "RELEASE_TAG must be vX.Y.Z, got '$RELEASE_TAG'"
[[ "$GH_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "GH_REPO must be owner/name"
MARK="${PUBLISH_MARK_LATEST:-with-macos}"
case "$MARK" in with-macos|yes|no) ;; *) fail "PUBLISH_MARK_LATEST is with-macos, yes or no" ;; esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FEED_NAME=dux-update-windows.json
MAC_FEED_NAME=appcast-macos.xml
FEED="$DIR/$FEED_NAME"
[ -f "$FEED" ] || fail "$FEED not found"
command -v gh >/dev/null || fail "gh not found"
PY="$(command -v python3)" || fail "python3 not found"

# ---- 1. the files
step "checking the files against $FEED_NAME"
# Prints: the version, then one line "<sha256> <name>" per file to upload, the feed last.
LIST="$("$PY" -I - "$FEED" "$DIR" "$RELEASE_TAG" <<'PY'
import hashlib, json, os, re, sys
feed_path, folder, tag = sys.argv[1:4]
def stop(why):
    print("error: " + why, file=sys.stderr); sys.exit(1)
def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()
# (utf-8-sig: with or without a byte order mark.)
with open(feed_path, encoding="utf-8-sig") as f:
    s = json.load(f)
if s.get("schema") != 1: stop("the feed has schema %r: this script reads schema 1" % s.get("schema"))
if s.get("app") != "DUX": stop("the feed is not of dux")
if s.get("tag") != tag: stop("the files are of %s, the tag is %s" % (s.get("tag"), tag))
version = s.get("app_version", "")
if tag != "v" + version: stop("version %s does not belong to tag %s" % (version, tag))
installers = s.get("installers") or {}
if sorted(installers) != ["arm64", "x64"]:
    stop("the feed names installers for %s: a release has x64 and arm64" % (", ".join(sorted(installers)) or "nothing"))
lines = []
for arch in ("x64", "arm64"):
    i = installers[arch]
    name = i.get("file", "")
    if name != "dux-%s-windows-%s.msi" % (version, arch): stop("the installer for %s is named %r" % (arch, name))
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", name): stop("%r is not a file name for a release" % name)
    if not i.get("signer"): stop("%s is not signed (the feed records no signer)" % name)
    path = os.path.join(folder, name)
    if not os.path.isfile(path): stop("%s is not there" % path)
    if sha256(path) != i.get("sha256") or os.path.getsize(path) != i.get("size"):
        stop("%s is not the file the feed describes" % name)
    fixed = "dux-windows-%s.msi" % arch
    fixed_path = os.path.join(folder, fixed)
    if not os.path.isfile(fixed_path): stop("%s is not there" % fixed_path)
    if sha256(fixed_path) != i["sha256"]: stop("%s is not a copy of %s" % (fixed, name))
    lines += ["%s %s" % (i["sha256"], name), "%s %s" % (i["sha256"], fixed)]
print(version)
for line in lines: print(line)
print("%s %s" % (sha256(feed_path), os.path.basename(feed_path)))
PY
)"
VERSION="$(printf '%s\n' "$LIST" | sed -n 1p)"
FILES="$(printf '%s\n' "$LIST" | sed 1d)"
printf '%s\n' "$FILES"
NOTES="$HERE/notes/$VERSION.md"
[ -s "$NOTES" ] || fail "release/notes/$VERSION.md not found"

# What the release of the tag holds: "<state> <name> <digest>" per asset, after a first line
# "release <draft: true|false>". Nothing when there is no such release.
release_state() {
  # (Without a release the answer is an error, and gh prints the error's text where the answer
  # would be: only an answer that came is passed on.)
  local answer
  answer="$(gh api "repos/$GH_REPO/releases/tags/$RELEASE_TAG" \
    --jq '"release \(.draft)", (.assets[] | "\(.state) \(.name) \(.digest // "none")")' 2>/dev/null)" || return 0
  printf '%s\n' "$answer"
}

# ---- 2. the release
step "the release of $RELEASE_TAG in $GH_REPO"
STATE="$(release_state)"
if [ -z "$STATE" ]; then
  # --verify-tag: never make the tag here; a release belongs to a tag that was pushed.
  if gh release create "$RELEASE_TAG" --repo "$GH_REPO" --verify-tag --latest=false \
       --title "dux $VERSION" --notes-file "$NOTES"; then
    echo "made the release"
  else
    echo "making the release failed; looking whether it is there now (made by another job)"
    sleep 5
  fi
  STATE="$(release_state)"
  [ -n "$STATE" ] || fail "there is no release of $RELEASE_TAG and it could not be made"
else
  echo "the release is there"
fi
[ "$(printf '%s\n' "$STATE" | sed -n 1p)" = "release false" ] ||
  fail "the release of $RELEASE_TAG is a draft: publish or delete it, then run this again"

# ---- 3. upload
step "uploading"
UPLOAD=()
while read -r sha name; do
  there="$(printf '%s\n' "$STATE" | awk -v n="$name" '$1 == "uploaded" && $2 == n {print $3}')"
  if [ "$there" = "sha256:$sha" ]; then
    echo "$name is there already, the same file"
  elif [ -n "$there" ]; then
    fail "$name is on the release with other content ($there): a released file is never replaced. Release a new version instead."
  else
    UPLOAD+=("$DIR/$name")
  fi
done <<< "$FILES"
# One by one, in the order of the list: the feed names the installers, so it goes last.
# (--clobber only ever removes what an upload that broke off left behind: a complete file
# of the same name was refused above.)
for path in ${UPLOAD[@]+"${UPLOAD[@]}"}; do
  basename "$path"
  gh release upload "$RELEASE_TAG" "$path" --repo "$GH_REPO" --clobber
done

# ---- 4. read back
step "reading the release back"
STATE="$(release_state)"
while read -r sha name; do
  there="$(printf '%s\n' "$STATE" | awk -v n="$name" '$1 == "uploaded" && $2 == n {print $3}')"
  [ "$there" = "sha256:$sha" ] || fail "$name on the release is ${there:-missing}, expected sha256:$sha"
  echo "$name  sha256:$sha"
done <<< "$FILES"

# ---- 5. the latest release
MAC_FEED="$(printf '%s\n' "$STATE" | awk -v n="$MAC_FEED_NAME" '$1 == "uploaded" && $2 == n {print $2}')"
if [ "$MARK" = "no" ]; then
  step "PUBLISH_MARK_LATEST=no: the release is not marked as the latest; updates are not offered yet"
elif [ "$MARK" = "with-macos" ] && [ -z "$MAC_FEED" ]; then
  step "the release is NOT marked as the latest yet: $MAC_FEED_NAME is not on it"
  echo "The macOS workflow marks it when it has put the Mac's files there. Should there be no"
  echo "Mac release of this tag, mark it by hand:"
  echo "  gh release edit $RELEASE_TAG --repo $GH_REPO --latest"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "The Windows files are on the release of $RELEASE_TAG. It is not marked as the latest release yet: the macOS workflow does that when the Mac's files are there (or: \`gh release edit $RELEASE_TAG --repo $GH_REPO --latest\`)." >> "$GITHUB_STEP_SUMMARY"
  fi
else
  step "marking $RELEASE_TAG as the latest release"
  gh release edit "$RELEASE_TAG" --repo "$GH_REPO" --latest
fi
echo "https://github.com/$GH_REPO/releases/tag/$RELEASE_TAG"
