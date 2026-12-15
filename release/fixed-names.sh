#!/usr/bin/env bash
# The disk image of a release under the names that are the same in every release: copies of
# the finished image, byte for byte, made when it is final (signed, notarized, stapled).
#
#   fixed-names.sh <dux-X.Y.Z.dmg> <folder>
#
#   <folder>/dux.dmg               what .../releases/latest/download/dux.dmg serves (the
#                                  README's download button)
#   <folder>/former-name/DUX.dmg   the same under the former name, which the download had from
#                                  0.1.14 to 0.3.0: links to .../releases/latest/download/DUX.dmg
#                                  are out in the world and must keep serving the newest image
#
# The former name has a folder of its own because the two names differ only in capitals: on a
# Mac's volume, which usually does not tell capitals from small letters, they are one name and
# cannot be side by side. A release has both as files of their own (release/publish-github.sh).
# Prints the two paths, one a line.
set -euo pipefail
IMAGE="${1:?usage: fixed-names.sh <image> <folder>}"
FOLDER="${2:?usage: fixed-names.sh <image> <folder>}"
[ -f "$IMAGE" ] || { echo "error: $IMAGE not found" >&2; exit 1; }
FIXED="$FOLDER/dux.dmg"
FORMER_FOLDER="$FOLDER/former-name"
FORMER="$FORMER_FOLDER/DUX.dmg"   # the former name
rm -rf "$FORMER_FOLDER"
mkdir -p "$FORMER_FOLDER"
for copy in "$FIXED" "$FORMER"; do
  rm -f "$copy"
  cp -p "$IMAGE" "$copy"
  cmp -s "$IMAGE" "$copy" || { echo "error: $copy is not a copy of $IMAGE" >&2; exit 1; }
done
# Both are there under the names they were given, as their folders have them written.
[ "$(cd "$FOLDER" && ls | grep -ix 'dux\.dmg')" = "dux.dmg" ] || { echo "error: $FOLDER does not hold dux.dmg under that name" >&2; exit 1; }
[ "$(ls "$FORMER_FOLDER")" = "$(basename "$FORMER")" ] || { echo "error: $FORMER_FOLDER does not hold the image under the former name alone" >&2; exit 1; }
printf '%s\n%s\n' "$FIXED" "$FORMER"
