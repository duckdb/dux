#!/usr/bin/env bash
# Proves the updater against a feed served from this Mac, without touching the released files.
# Two checks. The first stays inside a folder and needs nobody; the second is the real thing on
# the screen.
#
#   release/test-update-local.sh files <old app>         the step from a copy that is installed under
#                                                        an earlier file name (DuckDB.app, the bundle's
#                                                        name up to 0.1.13, or the former name DUX.app,
#                                                        0.1.14 to 0.3.0) to build/dux.app, on files
#                                                        only: see below
#   release/test-update-local.sh prepare [--automatic]   make dist/update-test/ (old app, feed)
#   release/test-update-local.sh run                     serve the feed and open the old app: a
#                                                        window with DuckDB appears and the app
#                                                        looks for an update at once
#   release/test-update-local.sh run --from-shell        the same, but nobody opens the app: its
#                                                        `duckdb` (Contents/Helpers/bin) is run in a
#                                                        pseudo-terminal, as someone typing it, and
#                                                        asks the app to look for an update (no window)
#   release/test-update-local.sh clean                   remove dist/update-test/
#
# ---- files -------------------------------------------------------------------------------
# What happens to a copy installed under an earlier file name when the update holds dux.app (the
# lines below say DuckDB.app; a copy of the former name DUX.app goes the same way, and there the
# new name differs from the old one only in capitals, which a Mac's volume usually takes for one
# name: the check says which kind of volume it ran on), checked without opening
# an app on the screen and without anything outside one folder (UPDATE_TEST_WORK, default
# dist/update-test-files): the home directory of every program that is run ($HOME and
# CFFIXED_USER_HOME), the Applications folder the old app is installed in (<home>/Applications),
# the feed and the key are all in it. Nothing is signed with the release identity and nothing
# with the release's update key: both copies are signed ad hoc, and the archive with a key made
# for this run (release/make-test-key.swift), whose public half both copies are given.
#
#   1. <old app> (a build of the last version released under that name; the bundle must be
#      called as it was installed) is copied to <home>/Applications under that name.
#   2. It leaves the state of somebody who has used it for a while in that home: windows, tabs,
#      results, a conversation, models, settings (`--session-check upgrade-build`, UpgradeCheck.swift).
#   3. build/dux.app, which must have a higher build, is made into the update archive as a release
#      makes it, signed, and put in a feed (make-manifest.sh, make-appcast.py). The feed must offer
#      it to the old build (sparkle-compare.swift) and the signature must match the key the old
#      copy carries (verify-ed-signature.swift).
#   4. The archive is unpacked as Sparkle unpacks it (ditto) and installed by Sparkle's own
#      installer classes, compiled from the package checkout (release/sparkle-installer): where
#      they find the update and where they put it. Then: one bundle, its file name (DuckDB.app:
#      Sparkle installs at the old bundle's path), its version, its signature and the Quick Look
#      extension's.
#   5. The installed copy gives itself its name (`DuckDB --take-new-name`, what an ordinary launch
#      from an Applications folder does first; Startup.swift, FormerName). Then again: one
#      bundle, dux.app, the same code as build/dux.app, signatures valid.
#   6. dux.app reads what the old copy left and says every fact that differs (`upgrade-verify`).
#
# What this check cannot show, and `run` below can: the download, Sparkle's window, its
# installer as a launchd job, and the two relaunches (Sparkle's of DuckDB.app, the app's own of
# dux.app). Sparkle's installer does not get the app's environment: it works in the account's
# ~/Library/Caches, and an app on the screen keeps its preferences in the account's, whatever
# HOME says. That is why they are not part of a check that must stay in its folder.
#
# ---- prepare, run ------------------------------------------------------------------------
# An OLDER copy of the app (stamped as the last build of the old version scheme, 2.0.1.17) asks
# http://127.0.0.1:<port> for updates and is offered the real archive from dist/, with its real
# EdDSA signature.
#
# Needs a finished release (or dry run) in dist/ and the app it was made from in build/.
#
# The old app is a copy of build/dux.app (or of UPDATE_TEST_OLD_APP, a build of an earlier
# version) under the file name DuckDB.app, the bundle's name up to 0.1.13, so that the update
# is the step from that name to dux.app. Three things in it are changed, then it is signed again
# with the release identity (it is not notarized; it never leaves this Mac):
#   - CFBundleVersion 2.0.1.17 and CFBundleShortVersionString 2.0.1: what the last release
#     before the app had a version of its own said. Every build number since (18, 19, ...) is
#     newer than that for Sparkle, so this copy is older than any release, and the test is
#     also the test of the step from the old scheme to the new one. UPDATE_TEST_OLD_BUILD and
#     UPDATE_TEST_OLD_VERSION give it another build and version (a build number below the
#     release's, to see the step from one new build to the next).
#   - SUFeedURL        http://127.0.0.1:<port>/<feed name>
#   - NSAppTransportSecurity / NSAllowsLocalNetworking, without which neither Sparkle nor the
#     system lets an app fetch plain http. A released app never has this (release/preflight.sh).
# The feed is written from the same manifest as the real one, with the archive's address
# pointing at this Mac (make-appcast.py --allow-local). Everything else is the real thing.
#
# A released app never installs an update by itself: Sparkle shows its window and a person
# decides (Info.plist, SUAllowsAutomaticUpdates off). So without --automatic, `run` ends with
# Sparkle's window on the screen, waiting for someone to click "Install Update" and then
# "Install and Relaunch"; the new version then opens with a window of its own.
#
# With --automatic the old copy (and only it) allows and switches on automatic updates:
# Sparkle downloads and verifies without a window and installs when the app quits. That lets
# the whole path be checked without anybody clicking: `run` types .quit into the window after
# UPDATE_TEST_QUIT_AFTER seconds (default 25; the download and unpacking must be done by
# then), the window closes, the app quits, and Sparkle puts the new version in place.
#
# What the old app is told for the test, through its environment (docs/DEVELOPING.md, "Testing ..."):
# a home directory of its own (dist/update-test/home), to look for an update at once, and,
# with --automatic, the line to type. Its preferences are the real ones of org.duckdb.DuckDB
# (macOS does not redirect them): Sparkle's SULastCheckTime there changes, as with any check.
#
# Where the old copy is: dist/update-test/old/DuckDB.app. There Sparkle replaces it and it keeps
# its file name (the app renames itself only in an Applications folder). With
# UPDATE_TEST_IN_APPLICATIONS=1 it is put in dist/update-test/home/Applications instead, which
# the app takes for the person's Applications folder: after the update it is opened again by
# Sparkle as DuckDB.app, renames itself to dux.app and opens once more. `run` says at its end
# which bundles are there.
#
# Environment: UPDATE_TEST_PORT (default 8123), UPDATE_TEST_WAIT (seconds to wait for the app
# to quit, default 180), UPDATE_TEST_QUIT_AFTER, UPDATE_TEST_OLD_APP, UPDATE_TEST_IN_APPLICATIONS,
# UPDATE_TEST_OLD_NAME (the old copy's file name, default DuckDB.app; the name in capitals of
# 0.1.14 to 0.3.0 for the step that changes only how the name is written).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
PORT="${UPDATE_TEST_PORT:-8123}"
WORK="$ROOT/dist/update-test"
if [ "${UPDATE_TEST_IN_APPLICATIONS:-0}" = "1" ]; then INSTALLED="$WORK/home/Applications"; else INSTALLED="$WORK/old"; fi
# (UPDATE_TEST_OLD_NAME: the file name of the old copy of `prepare` and `run`, when it is not DuckDB.app.)
OLD="$INSTALLED/${UPDATE_TEST_OLD_NAME:-DuckDB.app}"
NEW_APP="$ROOT/build/dux.app"
SERVE="$WORK/serve"
fail() { echo "error: $*" >&2; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "$1" "$OLD/Contents/Info.plist"; }

case "${1:-}" in
  files)
    GIVEN="${2:-}"
    [ -n "$GIVEN" ] && [ -d "$GIVEN" ] || fail "usage: test-update-local.sh files <old app: DuckDB.app, or DUX.app of 0.1.14 to 0.3.0>"
    # The name it was installed under, as its folder has it written (a path may write it otherwise).
    OLD_NAME="$(ls "$(dirname "$GIVEN")" | grep -ix "$(basename "$GIVEN" | sed 's/\./\\./g')" | head -1)"
    case "$OLD_NAME" in
      DuckDB.app) ;;
      DUX.app) ;;          # the former name, 0.1.14 to 0.3.0
      *) fail "the old app must be a bundle called DuckDB.app or, in capitals, as from 0.1.14 to 0.3.0: the name it was installed under (it is $OLD_NAME)" ;;
    esac
    [ -d "$NEW_APP" ] || fail "build/dux.app not found: run scripts/build-app.sh first"
    SETTINGS="$("$HERE/load-env.sh")"          # a refusal of release.env ends the script here
    while IFS= read -r line; do if [ -n "$line" ]; then export "$line"; fi; done <<< "$SETTINGS"
    FEED_NAME="${PUBLIC_FEED_URL##*/}"
    W="${UPDATE_TEST_WORK:-$ROOT/dist/update-test-files}"
    rm -rf "$W"
    mkdir -p "$W/home/Applications" "$W/serve" "$W/update" "$W/bin" "$W/new"
    W="$(cd "$W" && pwd -P)"
    # Every program from here on has this folder for its home.
    export HOME="$W/home" CFFIXED_USER_HOME="$W/home"
    APPS="$W/home/Applications"
    info() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true; }
    bundles() { (cd "$APPS" && ls -d ./*.app 2>/dev/null | sed 's|^\./||' | tr '\n' ' ' | sed 's/ $//'); }
    cdhash() { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
    signed() {          # the bundle and the Quick Look extension in it: sealed, nothing changed, nothing missing
      codesign --verify --deep --strict "$1" || fail "$1: the signature is not valid"
      codesign --verify --strict "$1/Contents/PlugIns/QuickLook.appex" || fail "$1: the signature of the Quick Look extension is not valid"
      [ "$(info "$1/Contents/PlugIns/QuickLook.appex" CFBundleIdentifier)" = "org.duckdb.DuckDB.QuickLook" ] || fail "$1: the Quick Look extension's identifier changed"
    }
    step() { printf '\n==> %s\n' "$*"; }
    # Whether this volume takes a name in capitals and the same name in small letters for one name.
    : > "$W/Probe"
    if [ -e "$W/probe" ]; then VOLUME="capitals and small letters are one name here"; else VOLUME="capitals and small letters are two names here"; fi
    rm -f "$W/Probe"

    step "1. the old app, installed as $OLD_NAME ($VOLUME)"
    OLD="$APPS/$OLD_NAME"
    ditto "$GIVEN" "$OLD"
    swift "$HERE/make-test-key.swift" > "$W/key"
    PRIVATE="$(sed -n 1p "$W/key")"; PUBLIC="$(sed -n 2p "$W/key")"
    rm -f "$W/key"
    [ -n "$PRIVATE" ] && [ -n "$PUBLIC" ] || fail "no key for this run"
    # The old copy as it is, but for the key updates are checked against: this run's, not the release's.
    /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $PUBLIC" "$OLD/Contents/Info.plist"
    CODESIGN_IDENTITY=- "$HERE/sign-app.sh" "$OLD" >/dev/null 2>&1 || fail "could not sign the old app"
    OLD_VERSION="$(info "$OLD" CFBundleShortVersionString)"; OLD_BUILD="$(info "$OLD" CFBundleVersion)"
    [ "$(info "$OLD" CFBundleIdentifier)" = "org.duckdb.DuckDB" ] || fail "the old app's identifier is not org.duckdb.DuckDB"
    signed "$OLD"
    echo "$(bundles): $(info "$OLD" CFBundleName) $OLD_VERSION (build $OLD_BUILD), $(info "$OLD" CFBundleIdentifier)"

    step "2. what the old app leaves behind"
    "$OLD/Contents/MacOS/DuckDB" --render-shots "$W/shots-old" --home "$W/state" --session-check upgrade-build > "$W/upgrade-build.log" 2>&1 ||
      { tail -20 "$W/upgrade-build.log" >&2; fail "the old app could not make its state (upgrade-build)"; }
    [ -s "$W/state/upgrade.json" ] || fail "the old app left no list of facts"
    tail -1 "$W/upgrade-build.log"
    echo "left in $W/state: $(ls "$W/state" | tr '\n' ' ')"

    step "3. the update: archive, signature, feed"
    NEW="$W/new/dux.app"
    ditto "$NEW_APP" "$NEW"
    /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $PUBLIC" "$NEW/Contents/Info.plist"
    CODESIGN_IDENTITY=- "$HERE/sign-app.sh" "$NEW" >/dev/null 2>&1 || fail "could not sign the new app"
    NEW_VERSION="$(info "$NEW" CFBundleShortVersionString)"; NEW_BUILD="$(info "$NEW" CFBundleVersion)"
    [ "$(info "$NEW" CFBundleIdentifier)" = "$(info "$OLD" CFBundleIdentifier)" ] || fail "the new app has another bundle identifier than the old one"
    [ "$(info "$NEW" CFBundleExecutable)" = "$(info "$OLD" CFBundleExecutable)" ] || fail "the new app's executable has another name than the old one's"
    for key in SUFeedURL; do
      [ "$(info "$NEW" "$key")" = "$(info "$OLD" "$key")" ] || fail "$key of the new app differs from the old one's"
    done
    ZIP="$W/serve/dux-$NEW_VERSION-macos.zip"
    ditto -c -k --keepParent "$NEW" "$ZIP"          # as release/sign-and-notarize.sh makes the archive
    SPARKLE_ED_PRIVATE_KEY="$PRIVATE" EXPECTED_PUBLIC_ED_KEY="$PUBLIC" "$HERE/make-manifest.sh" "$NEW" "$ZIP" "$W/manifest-macos.json"
    /usr/bin/python3 -I "$HERE/make-appcast.py" --allow-local --download-url-template "http://127.0.0.1:$PORT/{file}" \
      --out "$W/serve/$FEED_NAME" "$W/manifest-macos.json"
    SIGNATURE="$(/usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["edSignature"])' "$W/manifest-macos.json")"
    # The check Sparkle makes in the old app: the archive against the key that old copy carries.
    swift "$HERE/verify-ed-signature.swift" "$ZIP" "$SIGNATURE" "$(info "$OLD" SUPublicEDKey)"
    FRAMEWORKS="$(ls -d "$ROOT"/.build/*/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64 2>/dev/null | head -1)"
    [ -n "$FRAMEWORKS" ] || fail "no Sparkle.xcframework under .build"
    swiftc -F "$FRAMEWORKS" -Xlinker -rpath -Xlinker "$FRAMEWORKS" "$HERE/sparkle-compare.swift" -o "$W/bin/sparkle-compare" 2>/dev/null
    OFFERED="$("$W/bin/sparkle-compare" "$OLD_BUILD" "$NEW_BUILD")"
    echo "$OFFERED"
    case "$OFFERED" in *"an update is offered") ;; *) fail "the old build is not offered the new one" ;; esac
    echo "feed: $(/usr/bin/python3 -I -c 'import sys,xml.etree.ElementTree as E; c=E.parse(sys.argv[1]).find("channel"); i=c.find("item"); print("channel \"%s\", item \"%s\", %s" % (c.find("title").text, i.find("title").text, i.find("enclosure").get("url")))' "$W/serve/$FEED_NAME")"

    step "4. Sparkle's installer"
    "$HERE/sparkle-installer/build.sh" "$W/bin/sparkle-installer"
    ditto -x -k "$ZIP" "$W/update"          # as Sparkle unpacks a zip (Autoupdate/SUPipedUnarchiver.m)
    echo "in the archive: $(ls "$W/update" | tr '\n' ' ')"
    "$W/bin/sparkle-installer" "$OLD" "$W/update"
    [ "$(bundles)" = "$OLD_NAME" ] || fail "after the installation the Applications folder holds: $(bundles)"
    [ "$(info "$OLD" CFBundleVersion)" = "$NEW_BUILD" ] && [ "$(info "$OLD" CFBundleName)" = "dux" ] || fail "what is installed is not the new app"
    [ -n "$(cdhash "$OLD")" ] && [ "$(cdhash "$OLD")" = "$(cdhash "$NEW")" ] || fail "what is installed is not the code of the update"
    signed "$OLD"
    INSTALLED_HASH="$(cdhash "$OLD")"
    echo "one bundle: $(bundles), which is $(info "$OLD" CFBundleName) $(info "$OLD" CFBundleShortVersionString) (build $(info "$OLD" CFBundleVersion)); signatures valid, Quick Look extension intact"

    step "5. the app gives itself its name"
    SAID="$("$OLD/Contents/MacOS/DuckDB" --take-new-name)"
    echo "$SAID"
    [ "$(bundles)" = "dux.app" ] || fail "after the rename the Applications folder holds: $(bundles)"
    DUX="$APPS/dux.app"
    signed "$DUX"
    [ "$(cdhash "$DUX")" = "$INSTALLED_HASH" ] || fail "the renamed bundle is not the code that was installed"
    [ "$(info "$DUX" CFBundleVersion)" = "$NEW_BUILD" ] || fail "the renamed bundle is not the new build"
    AGAIN="$("$DUX/Contents/MacOS/DuckDB" --take-new-name)"
    case "$AGAIN" in kept*) ;; *) fail "a second rename did something: $AGAIN" ;; esac
    ENGINE="$("$DUX/Contents/MacOS/DuckDB" --engine-check 2>&1 | sed -n 's/^engine: //p')"
    [ -n "$ENGINE" ] || fail "the renamed app does not start its engine"
    echo "one bundle: $(bundles), $(info "$DUX" CFBundleName) $(info "$DUX" CFBundleShortVersionString) (build $(info "$DUX" CFBundleVersion)), the code that was installed; signatures valid, Quick Look extension intact; engine: $ENGINE"

    step "6. the new app on what the old one left"
    "$DUX/Contents/MacOS/DuckDB" --render-shots "$W/shots-new" --home "$W/state" --session-check upgrade-verify > "$W/upgrade-verify.log" 2>&1 ||
      { grep -E 'DIFFERENT|shots:|upgrade:' "$W/upgrade-verify.log" | tail -30 >&2; fail "the new app did not find what the old one left (upgrade-verify)"; }
    grep -E '^upgrade: [0-9]+ facts compared' "$W/upgrade-verify.log" || fail "the new app compared nothing"
    if grep -q 'DIFFERENT' "$W/upgrade-verify.log"; then grep 'DIFFERENT' "$W/upgrade-verify.log" >&2; fail "the new app reads the old state differently"; fi
    # Where the app keeps things under the real home did not move with the name: both executables say the same folders.
    for words in "Library/Application Support/DuckDB" "org.duckdb.DuckDB"; do
      for app in "$GIVEN" "$DUX"; do
        strings -a "$app/Contents/MacOS/DuckDB" | grep -F "$words" >/dev/null || fail "$app does not name \"$words\""
      done
    done
    echo
    echo "update-test files: ok. $OLD_NAME $OLD_VERSION (build $OLD_BUILD) -> dux.app $NEW_VERSION (build $NEW_BUILD): one bundle, renamed, state read ($VOLUME). Not checked here: the download, Sparkle's window and launchd installer, the relaunches (see the head of this script)."
    ;;
  prepare)
    AUTOMATIC=0
    [ "${2:-}" = "--automatic" ] && AUTOMATIC=1
    MANIFEST="$ROOT/dist/manifest-macos.json"
    [ -s "$MANIFEST" ] || fail "dist/manifest-macos.json not found: run release/release-local.sh first"
    SOURCE="${UPDATE_TEST_OLD_APP:-$NEW_APP}"
    [ -d "$SOURCE" ] || fail "$SOURCE not found"
    SETTINGS="$("$HERE/load-env.sh")"          # a refusal of release.env ends the script here
    while IFS= read -r line; do if [ -n "$line" ]; then export "$line"; fi; done <<< "$SETTINGS"
    FEED_NAME="${PUBLIC_FEED_URL##*/}"
    ZIP_NAME="$(/usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["file"])' "$MANIFEST")"
    OLD_BUILD="${UPDATE_TEST_OLD_BUILD:-2.0.1.17}"
    OLD_VERSION="${UPDATE_TEST_OLD_VERSION:-2.0.1}"
    [[ "$OLD_BUILD" =~ ^[0-9]{1,6}(\.[0-9]{1,6}){0,3}$ ]] || fail "UPDATE_TEST_OLD_BUILD must be a build, got '$OLD_BUILD'"
    [[ "$OLD_VERSION" =~ ^[0-9]{1,6}(\.[0-9]{1,6}){2}$ ]] || fail "UPDATE_TEST_OLD_VERSION must be X.Y.Z, got '$OLD_VERSION'"
    [ -s "$ROOT/dist/$ZIP_NAME" ] || fail "dist/$ZIP_NAME not found"
    rm -rf "$WORK"
    mkdir -p "$INSTALLED" "$SERVE"
    cp "$ROOT/dist/$ZIP_NAME" "$SERVE/$ZIP_NAME"
    /usr/bin/python3 -I "$HERE/make-appcast.py" --allow-local --download-url-template "http://127.0.0.1:$PORT/{file}" \
      --out "$SERVE/$FEED_NAME" "$MANIFEST"
    ditto "$SOURCE" "$OLD"
    rm -f "$OLD/Contents/CodeResources"          # the stapled ticket of the release build, if any
    plist "Set :CFBundleVersion $OLD_BUILD"
    plist "Set :CFBundleShortVersionString $OLD_VERSION"
    plist "Set :SUFeedURL http://127.0.0.1:$PORT/$FEED_NAME"
    plist "Add :NSAppTransportSecurity dict"
    plist "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true"
    if [ "$AUTOMATIC" = "1" ]; then
      plist "Set :SUAllowsAutomaticUpdates true"
      plist "Add :SUAutomaticallyUpdate bool true"
    fi
    printf '%s\n' "$AUTOMATIC" > "$WORK/automatic"
    "$HERE/sign-app.sh" "$OLD" >/dev/null 2>&1 || fail "could not sign the old app"
    printf '%s\n' "$FEED_NAME" > "$WORK/feed-name"
    echo "prepared $OLD: version $(plist 'Print :CFBundleShortVersionString'), build $(plist 'Print :CFBundleVersion'), feed $(plist 'Print :SUFeedURL')$([ "$AUTOMATIC" = "1" ] && echo ", automatic updates on")"
    echo "serving directory: $SERVE"; ls -l "$SERVE"
    ;;
  run)
    [ -d "$OLD" ] || fail "run 'test-update-local.sh prepare' first"
    BEFORE="$(plist 'Print :CFBundleVersion')"
    # A run started before the bundle was renamed must not find the path gone under its feet.
    [ "${UPDATE_TEST_IN_APPLICATIONS:-0}" != "1" ] || [ ! -e "$INSTALLED/dux.app" ] || fail "$INSTALLED/dux.app is there already: prepare again"
    # Only this Mac can reach the server (127.0.0.1), and it serves only the two public files.
    /usr/bin/python3 -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$SERVE" > "$WORK/server.log" 2>&1 &
    SERVER=$!
    trap 'kill "$SERVER" 2>/dev/null || true' EXIT
    sleep 1
    kill -0 "$SERVER" 2>/dev/null || fail "the local server did not start (port $PORT in use?)"
    : > "$WORK/app.log"
    AUTOMATIC="$(cat "$WORK/automatic" 2>/dev/null || echo 0)"
    # A home of its own: DuckDB's history, the login shell's startup files and "when was the
    # last check" start empty and stay out of the real home directory.
    mkdir -p "$WORK/home/Library/Application Support"
    # (The bundle may be dux.app by the end; the executable in it is called DuckDB either way.)
    running() { pgrep -f "$INSTALLED/[A-Za-z]*\.app/Contents/MacOS/DuckDB" >/dev/null; }
    if [ "${2:-}" = "--from-shell" ]; then
      echo "running $OLD/Contents/Helpers/bin/duckdb --version in a pseudo-terminal (build $BEFORE) ..."
      HOME="$WORK/home" /usr/bin/script -q /dev/null "$OLD/Contents/Helpers/bin/duckdb" --version </dev/null | tr -d '\004\r' | sed 's/^\^D//'
      echo "stamp written by the program: $(ls "$WORK/home/Library/Application Support/DuckDB/" 2>/dev/null)"
      for _ in $(seq 1 20); do
        running && break
        sleep 0.5
      done
      pgrep -fl "$OLD/Contents/MacOS/DuckDB" || echo "the app was not started"
    else
      OPEN=(open --stdout "$WORK/app.log" --stderr "$WORK/app.log"
            --env "CFFIXED_USER_HOME=$WORK/home" --env "HOME=$WORK/home" --env DUCKDB_APP_TEST_CHECK_NOW=1)
      if [ "$AUTOMATIC" = "1" ]; then
        QUIT_AFTER="${UPDATE_TEST_QUIT_AFTER:-25}"
        OPEN+=(--env DUCKDB_APP_TEST_INPUT=.quit --env "DUCKDB_APP_TEST_INPUT_DELAY=$QUIT_AFTER")
        echo "opening $OLD (build $BEFORE): a window appears; .quit is typed into it after $QUIT_AFTER s ..."
      else
        echo "opening $OLD (build $BEFORE): a window appears, then Sparkle's; waiting until the app quits (at most ${UPDATE_TEST_WAIT:-180} s) ..."
      fi
      "${OPEN[@]}" "$OLD"
      for _ in $(seq 1 20); do
        running && break
        sleep 0.5
      done
      APP_PID="$(pgrep -f "$OLD/Contents/MacOS/DuckDB" | head -1 || true)"
      if [ -n "$APP_PID" ]; then
        sleep 3
        echo "---- the app (pid $APP_PID) and what it runs"
        ps -o pid=,ppid=,tty=,command= -p "$APP_PID" | cut -c1-160
        for child in $(pgrep -P "$APP_PID" || true); do ps -o pid=,ppid=,tty=,command= -p "$child" | cut -c1-160; done
      else
        echo "the app did not start"
      fi
    fi
    for _ in $(seq 1 "${UPDATE_TEST_WAIT:-180}"); do
      sleep 1
      running || break
    done
    if running; then
      echo "the app is still running: Sparkle is showing its update window and waits for a person (or the window is still open)."
    else
      # An update staged for installation is put in place by Sparkle's Autoupdate after the app quits.
      for _ in $(seq 1 60); do
        pgrep -f "Autoupdate" >/dev/null || break
        sleep 1
      done
    fi
    echo "---- the app's log"; cat "$WORK/app.log"
    echo "---- requests the local server saw"; cat "$WORK/server.log"
    # The update leaves the bundle under its file name; in an Applications folder the app then renames itself.
    for app in "$INSTALLED"/*.app; do
      [ -d "$app" ] || continue
      echo "---- $app: version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist"), build $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist") (was build $BEFORE)"
    done
    ;;
  clean)
    rm -rf "$WORK"
    ;;
  *)
    echo "usage: test-update-local.sh files <old DuckDB.app> | prepare [--automatic] | run [--from-shell] | clean" >&2
    exit 2
    ;;
esac
