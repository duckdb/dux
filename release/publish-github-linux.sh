#!/usr/bin/env bash
# Puts the Linux files of one release on the GitHub release of its tag. What the workflow's
# `release` job runs (.github/workflows/linux.yml); by hand it does the same. The
# counterpart of release/publish-github.sh and release/publish-github-windows.sh, which do
# this for the macOS and the Windows files: the three may run at the same moment for the
# same tag, in any order.
#
#   release/publish-github-linux.sh <folder with the archives and their signatures>
#
# In the environment:
#   RELEASE_TAG           the tag (v0.3.0). It must exist in the repository.
#   GH_REPO               owner/name of the repository the release is in
#   GH_TOKEN              a token that may write the repository's contents (gh reads it)
#
# What it does, in this order, and stops at the first thing that is not right:
#   1. looks at the files: dux-<version>-linux-x64.tar.gz and dux-<version>-linux-arm64.tar.gz
#      of the tag's version (scripts/build-linux.sh package made them), each an archive of a
#      folder `dux` with the program in it, and each with its signature beside it
#      (<archive>.asc, a detached PGP signature in text: the workflow's job `sign`)
#   2. makes the release of the tag when there is none: published, with the notes of
#      release/notes/<version>.md, but NOT the latest release. The macOS or the Windows
#      workflow may make the release of the same tag at the same moment: when making it
#      fails, the one that is there is used.
#   3. uploads the files that are not there yet, each archive before its signature. A file
#      that is there with other content is never replaced: what was released stays what it
#      was.
#   4. reads the release back and compares every file's checksum
#
# It never marks the release as the latest: "latest" is one mark for all platforms, the
# installed Mac and Windows copies ask the latest release for their updates, and
# release/publish-github.sh sets the mark when the Mac's files are there. `dux` on Linux
# does not update itself and asks nobody.
#
# Only the Linux files are touched; whatever else the release holds is left alone.
#
# The signatures are not checked here: this job has no key, and what a signature is worth
# is decided by who holds the key, not by this script. The job that signed checked them.
set -euo pipefail
fail() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

DIR="${1:?usage: publish-github-linux.sh <folder>}"
: "${RELEASE_TAG:?set RELEASE_TAG}"
: "${GH_REPO:?set GH_REPO (owner/name)}"
[[ "$RELEASE_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "RELEASE_TAG must be vX.Y.Z, got '$RELEASE_TAG'"
[[ "$GH_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "GH_REPO must be owner/name"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -d "$DIR" ] || fail "$DIR not found"
command -v gh >/dev/null || fail "gh not found"
PY="$(command -v python3)" || fail "python3 not found"
VERSION="${RELEASE_TAG#v}"
NOTES="$HERE/notes/$VERSION.md"
[ -s "$NOTES" ] || fail "release/notes/$VERSION.md not found"

# ---- 1. the files
step "checking the files of dux $VERSION for Linux"
# Prints one line "<sha256> <name>" per file to upload, each archive before its signature.
FILES="$("$PY" -I - "$DIR" "$VERSION" <<'PY'
import hashlib, os, re, sys, tarfile
folder, version = sys.argv[1:3]
def stop(why):
    print("error: " + why, file=sys.stderr); sys.exit(1)
def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()
wanted = ["dux-%s-linux-%s.tar.gz" % (version, arch) for arch in ("x64", "arm64")]
# Nothing of another version, and no third architecture, goes along unnoticed.
others = sorted(n for n in os.listdir(folder) if n.startswith("dux-") and "-linux-" in n and n not in wanted and n not in [w + ".asc" for w in wanted])
if others: stop("the folder has other Linux files than those of %s: %s" % (version, ", ".join(others)))
for name in wanted:
    path = os.path.join(folder, name)
    if not os.path.isfile(path): stop("%s is not there: a release has x64 and arm64" % path)
    # Only the names are read; nothing is unpacked.
    try:
        with tarfile.open(path, "r:gz") as archive:
            members = archive.getmembers()
    except (tarfile.TarError, OSError, EOFError) as problem:
        stop("%s is not an archive that can be read: %s" % (name, problem))
    for member in members:
        parts = member.name.split("/")
        if member.name.startswith("/") or ".." in parts or parts[0] != "dux":
            stop("%s holds %r: everything in the archive is in its folder dux" % (name, member.name))
        if not (member.isfile() or member.isdir()):
            stop("%s holds %r, which is neither a file nor a folder" % (name, member.name))
    program = [m for m in members if m.name == "dux/dux"]
    if len(program) != 1 or not program[0].isfile() or not program[0].mode & 0o100:
        stop("%s has no program dux/dux" % name)
    signature = path + ".asc"
    if not os.path.isfile(signature): stop("%s is not signed (%s.asc is not there)" % (name, name))
    with open(signature, "rb") as f:
        text = f.read(1 << 16)
    if not text.startswith(b"-----BEGIN PGP SIGNATURE-----") or b"-----END PGP SIGNATURE-----" not in text:
        stop("%s.asc is not a PGP signature in text" % name)
    print("%s %s" % (sha256(path), name))
    print("%s %s.asc" % (sha256(signature), name))
PY
)"
printf '%s\n' "$FILES"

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
# One by one, in the order of the list. (--clobber only ever removes what an upload that
# broke off left behind: a complete file of the same name was refused above.)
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
echo "https://github.com/$GH_REPO/releases/tag/$RELEASE_TAG"
