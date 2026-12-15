#!/usr/bin/env bash
# Builds what a release consists of as far as that goes without a key, the way a developer
# does on their own Mac: the universal app in the release configuration with its Quick Look
# extension (scripts/build-app.sh, signed ad-hoc), the bundle checks a release makes before
# it signs, the update archive, and the disk image with its window layout read back.
# Nothing here is notarized, signed for distribution, or published: the files in dist/ are
# for this Mac only. What the workflow's test job runs, so that a mistake in the release
# configuration, in the Intel slice or in the disk image is found when it is made and not
# when a release is.
#
#   release/build-unsigned.sh
#
# Needs build/ filled (scripts/prepare-build.sh) and the disk image's Python environment in
# .venv-release (release/dmg/requirements.txt; made here when it is not there).
# APP_VERSION and APP_BUILD: release/release.env, or the environment.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
step() { printf '\n==> %s\n' "$*"; }

SETTINGS="$(release/load-env.sh)"
setting() { printf '%s\n' "$SETTINGS" | sed -n "s/^$1=//p"; }
VERSION="${APP_VERSION:-$(setting APP_VERSION)}"
BUILD="${APP_BUILD:-$(setting APP_BUILD)}"
APP="$ROOT/build/dux.app"
# The DuckDB that scripts/prepare-build.sh put into build/: the pinned one, not the latest.
DUCKDB_VERSION="${DUCKDB_VERSION:-$(sed -n 's/^duckdb \([0-9][0-9.]*\)$/\1/p' scripts/build-inputs.lock)}"
export DUCKDB_VERSION

VENV="$ROOT/.venv-release"
if ! "$VENV/bin/python" -c 'import ds_store, mac_alias' 2>/dev/null; then
  step "installing the disk image layout tools into .venv-release (pinned by hash)"
  /usr/bin/python3 -m venv "$VENV"
  "$VENV/bin/python" -m pip install -q --disable-pip-version-check --require-hashes --only-binary :all: --no-deps --no-compile \
    -r release/dmg/requirements.txt
fi

step "building the app"
CODESIGN_IDENTITY=- DUCKDB_APP_OUT="$APP" APP_VERSION="$VERSION" APP_BUILD="$BUILD" scripts/build-app.sh
DUCKDB_INSIDE="$(/usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["duckdbVersion"])' "$APP/Contents/Resources/duckdb-source.json")"

step "checking the bundle"
# (Whether the build is above what is published is a release's question.)
PREFLIGHT_PUBLISHED=no release/preflight.sh "$APP" "$VERSION" "$BUILD" "$DUCKDB_INSIDE"
release/check-bundle-parts.sh "$APP"

DIST="$ROOT/dist"
ZIP="$DIST/dux-$VERSION-macos.zip"
DMG="$DIST/dux-$VERSION.dmg"
mkdir -p "$DIST"
rm -f "$ZIP" "$DMG"
step "the update archive (ad-hoc signature, not notarized)"
CODESIGN_IDENTITY=- SKIP_NOTARIZE=1 release/sign-and-notarize.sh "$APP" "$ZIP"
step "the disk image (ad-hoc signature, not notarized)"
DMG_PYTHON="$VENV/bin/python" release/make-dmg.sh "$APP" "$DMG"
CODESIGN_IDENTITY=- SKIP_NOTARIZE=1 release/sign-and-notarize-dmg.sh "$DMG"

step "dux.app $VERSION (build $BUILD, DuckDB $DUCKDB_INSIDE inside), unsigned: for this Mac only. Do NOT distribute these files."
ls -l "$ZIP" "$DMG"
