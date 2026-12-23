#!/usr/bin/env bash
# Puts the macOS files of one release on the GitHub release of its tag. What the workflow's
# `release` job runs (.github/workflows/macos.yml); by hand it does the same.
#
#   release/publish-github.sh <folder with the files and release-macos.json>
#
# In the environment:
#   RELEASE_TAG      the tag (v0.2.0). It must exist in the repository.
#   GH_REPO          owner/name of the repository the release is in
#   GH_TOKEN         a token that may write the repository's contents (gh reads it)
#   RELEASE_COMMIT   optional: the commit the files must have been built from
#   PUBLISH_MARK_LATEST   yes (default) | with-windows | no: see step 5
#
# What it does, in this order, and stops at the first thing that is not right:
#   1. reads release-macos.json (release/release-local.sh wrote it): it must be of this tag,
#      distributable (notarized) and not a snapshot, and every file must have the checksum
#      recorded there
#   2. makes the release of the tag when there is none: published, with the notes of
#      release/notes/<version>.md, but NOT yet the latest release, so that nobody is offered
#      it while files are missing. Another platform's workflow may make the release of the
#      same tag at the same moment: when making it fails, the one that is there is used.
#   3. uploads the files that are not there yet. A file that is there with other content is
#      never replaced: what was released stays what it was. The feed goes last.
#   4. reads the release back and compares every file's checksum
#   5. marks the release as the latest: from here on the feed address
#      (.../releases/latest/download/appcast-macos.xml) serves this release's feed and
#      installed copies are offered the update. PUBLISH_MARK_LATEST=no leaves that out.
#      PUBLISH_MARK_LATEST=with-windows marks it only when the Windows feed
#      (dux-update-windows.json) is on the release too: "latest" is one mark for both
#      platforms, and a release that is the latest without the Windows files answers every
#      installed Windows copy that asks for updates, and the README's links to the Windows
#      installers, with "not found". When they are not there yet the release is left as it
#      is, and release/publish-github-windows.sh marks it when it has put them there.
#
# Only the files named in release-macos.json are touched; whatever else the release holds
# (another platform's files) is left alone.
set -euo pipefail
fail() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

DIR="${1:?usage: publish-github.sh <folder>}"
: "${RELEASE_TAG:?set RELEASE_TAG}"
: "${GH_REPO:?set GH_REPO (owner/name)}"
[[ "$RELEASE_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "RELEASE_TAG must be vX.Y.Z, got '$RELEASE_TAG'"
[[ "$GH_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "GH_REPO must be owner/name"
MARK="${PUBLISH_MARK_LATEST:-yes}"
case "$MARK" in yes|with-windows|no) ;; *) fail "PUBLISH_MARK_LATEST is yes, with-windows or no" ;; esac
WINDOWS_FEED_NAME=dux-update-windows.json
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUMMARY="$DIR/release-macos.json"
[ -f "$SUMMARY" ] || fail "$SUMMARY not found"
command -v gh >/dev/null || fail "gh not found"
PY="$(command -v python3)" || fail "python3 not found"

# ---- 1. the files
step "checking the files against release-macos.json"
# Prints: the version, then one line "<sha256> <name>" per file to upload, the feed last.
LIST="$("$PY" -I - "$SUMMARY" "$DIR" "$RELEASE_TAG" "${RELEASE_COMMIT:-}" <<'PY'
import hashlib, json, os, re, sys
summary_path, folder, tag, commit = sys.argv[1:5]
def stop(why):
    print("error: " + why, file=sys.stderr); sys.exit(1)
with open(summary_path, encoding="utf-8") as f:
    s = json.load(f)
if s.get("platform") != "macos": stop("release-macos.json is not of macOS")
if s.get("tag") != tag: stop("the files are of %s, the tag is %s" % (s.get("tag"), tag))
if s.get("distributable") is not True: stop("the files are of a dry run: not notarized")
if s.get("snapshot") is not False: stop("the files are a snapshot, not a release")
if commit and s.get("commit") != commit: stop("the files were built from %s, the tag is %s" % (s.get("commit"), commit))
version = s.get("version", "")
if tag != "v" + version: stop("version %s does not belong to tag %s" % (version, tag))
feed = s.get("feedUrl", "").rsplit("/", 1)[-1]
# The disk image under its fixed name once, as dux.dmg. Not under the former name of that file,
# DUX.dmg, as well: on GitHub names that differ only in capitals are one name, the second upload
# is refused, and the links to the former name are served by dux.dmg (release/fixed-names.sh).
wanted = ["dux-%s-macos.zip" % version, "dux-%s.dmg" % version, "dux.dmg", feed]
if len(set(name.lower() for name in wanted)) != len(wanted):
    stop("two files to upload have one name when capitals are ignored: %s" % ", ".join(wanted))
have = {f["name"]: f for f in s.get("files", [])}
for kind in ("app", "dmg"):
    if (s.get("notarization", {}).get(kind) or {}).get("status") != "Accepted":
        stop("release-macos.json records no accepted notarization of the %s" % kind)
print(version)
for name in wanted:
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", name) or name not in have:
        stop("release-macos.json does not list %s" % name)
    path = os.path.join(folder, name)
    if not os.path.isfile(path): stop("%s is not there" % path)
    if name not in os.listdir(folder): stop("%s is not written that way in its folder" % path)
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    if h.hexdigest() != have[name]["sha256"] or os.path.getsize(path) != have[name]["bytes"]:
        stop("%s is not the file release-macos.json describes" % name)
    print("%s %s" % (have[name]["sha256"], name))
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
# One by one, in the order of the list: the feed names the archive, so it goes last.
# (--clobber only ever removes what an upload that broke off left behind: a complete file
# of the same name was refused above.)
for path in ${UPLOAD[@]+"${UPLOAD[@]}"}; do
  echo "$(basename "$path")"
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
WINDOWS_FEED="$(printf '%s\n' "$STATE" | awk -v n="$WINDOWS_FEED_NAME" '$1 == "uploaded" && $2 == n {print $2}')"
if [ "$MARK" = "no" ]; then
  step "PUBLISH_MARK_LATEST=no: the release is not marked as the latest; updates are not offered yet"
elif [ "$MARK" = "with-windows" ] && [ -z "$WINDOWS_FEED" ]; then
  step "the release is NOT marked as the latest yet: $WINDOWS_FEED_NAME is not on it"
  echo "The Windows workflow marks it when it has put the Windows files there. Should there be"
  echo "no Windows release of this tag, mark it by hand:"
  echo "  gh release edit $RELEASE_TAG --repo $GH_REPO --latest"
else
  step "marking $RELEASE_TAG as the latest release"
  gh release edit "$RELEASE_TAG" --repo "$GH_REPO" --latest
fi
echo "https://github.com/$GH_REPO/releases/tag/$RELEASE_TAG"
