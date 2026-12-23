#!/usr/bin/env bash
# The disk image of a release under the name that is the same in every release: a copy of
# the finished image, byte for byte, made when it is final (signed, notarized, stapled).
#
#   fixed-names.sh <dux-X.Y.Z.dmg> <folder>
#
#   <folder>/dux.dmg   what .../releases/latest/download/dux.dmg serves (the README's
#                      download button)
#
# There is no second copy under the former name of that file, DUX.dmg (0.1.14 to 0.3.0): on
# GitHub two names that differ only in capitals are one name, so a release cannot hold both
# (the second upload is refused), and it need not: an address is matched without regard to
# capitals as well, so the links to .../releases/latest/download/DUX.dmg that are out in the
# world are served by dux.dmg.
# Prints the path.
set -euo pipefail
IMAGE="${1:?usage: fixed-names.sh <image> <folder>}"
FOLDER="${2:?usage: fixed-names.sh <image> <folder>}"
[ -f "$IMAGE" ] || { echo "error: $IMAGE not found" >&2; exit 1; }
FIXED="$FOLDER/dux.dmg"
rm -f "$FIXED"
cp -p "$IMAGE" "$FIXED"
cmp -s "$IMAGE" "$FIXED" || { echo "error: $FIXED is not a copy of $IMAGE" >&2; exit 1; }
# It is there under the name it was given, as the folder has it written.
[ "$(cd "$FOLDER" && ls | grep -ix 'dux\.dmg')" = "dux.dmg" ] || { echo "error: $FOLDER does not hold dux.dmg under that name" >&2; exit 1; }
printf '%s\n' "$FIXED"
