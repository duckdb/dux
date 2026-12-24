#!/usr/bin/env bash
# Builds `duckdb-ask`, the command-line version of the Ask agent (Sources/DuckDBAsk), and `dux`,
# the app's windows in a terminal (Sources/DuxTerminal), on
# Linux: x86_64 or aarch64, Ubuntu 22.04, 24.04 or 26.04, or Red Hat's 9 and what is made of
# it (AlmaLinux 9, which the release is built on: .github/workflows/linux.yml). Everything it
# needs is fetched or built here, pinned and checked like the Mac inputs, and kept under
# build/ of this checkout (nothing is installed into the system, nothing needs sudo; see
# "What must be on the host" below).
#
#   scripts/build-linux.sh [all|toolchain|engine|llama|cli|docs|build|dux|package|test]...  (default: all)
#
#   toolchain   the Swift toolchain: swift.org's official tarball for the system of the host
#               (Ubuntu 22.04, 24.04 or 26.04; "ubi9" on Red Hat's 9), the version
#               pinned below, its PGP signature checked against swift.org's release key (the
#               fingerprint pinned below), unpacked into build/linux/toolchain
#   engine      the DuckDB engine, as on the Mac (scripts/fetch-duckdb.sh): DuckDB's official
#               static libraries (duckdb-static-libs-linux-amd64.tar.gz from install.duckdb.org).
#               For Linux that archive has httpfs and fts in it (the Mac's has not), so they
#               are taken from it; OpenSSL, which httpfs needs, is built as on the Mac (static,
#               the version pinned in scripts/build-httpfs.sh), and libcurl is the system's
#               (or, with CURL_STATIC=1, built here and linked in: see below).
#               Should a DuckDB version's archive come without httpfs or fts (or with one that
#               cannot be registered statically), they are built as on the Mac: from the
#               commits the DuckDB sources of that version name for them, with the patches
#               they carry. Into build/duckdb/<version>/engine;
#               build/engine points at it (what Package.swift reads)
#   llama       llama.cpp's `llama-server` at the tag pinned in scripts/build-llama.sh, with the
#               same switches off (no web UI, no HTTPS, no download of its own), with CUDA when
#               the CUDA toolkit is there. Into build/llama/out/linux-x86_64
#   cli         the official DuckDB command line client of the engine's version, for the
#               terminal mode of `dux` (the Mac app has it from scripts/fetch-duckdb.sh):
#               duckdb-cli-linux-<amd64|arm64>.tar.gz from install.duckdb.org, of which only
#               the member `duckdb` is taken; it must report the version. Into
#               build/duckdb/<version>/duckdb, with cli-source.json beside it
#   docs        the documentation pack Ask looks things up in, build/knowledge/docs.duckdb,
#               made the way the Mac build makes it (scripts/prepare-build.sh): the DuckDB
#               documentation at the commit scripts/build-docs-pack.sh pins, written by the
#               client of `cli` (which fetches DuckDB's fts extension for it, into
#               build/knowledge/home). Not part of `all`: without the pack the programs
#               still answer, without looking things up
#   build       `swift build -c release --product duckdb-ask`, then puts the program together
#               in build/linux/duckdb-ask: duckdb-ask, llama-server and Assistant/ (the
#               documentation pack and the cheat-sheet), which is where the program looks first
#   dux         `swift build -c release --product dux --static-swift-stdlib`, the app's windows in a terminal
#               (Sources/DuxTerminal; docs/DEVELOPING.md, "dux in a terminal"), put together
#               in build/linux/dux: dux, llama-server, duckdb (the client, for the terminal
#               mode), Assistant/, Help/ (the pages of the built-in help) and Demo/penguins
#               (the sample of Ask's start page, made by scripts/build-demo-data.sh with the
#               client when it is not there yet). The folder can be copied elsewhere as it is;
#               `build/linux/dux/dux` starts it
#   package     the folder of `dux` as one archive, the file of a release:
#               build/linux/dist/dux-<version>-linux-<x64|arm64>.tar.gz, which unpacks to a
#               folder `dux`. Only of a folder that has all its parts (llama-server, the
#               client, the documentation pack, the sample), with a llama-server that was
#               built with LLAMA_PORTABLE=1 and without CUDA
#   test        the tests that run on Linux (swift test; set TEST_FILTER to run fewer)
#   all         toolchain, engine, llama, cli, build, dux
#
# Environment (all optional):
#   DUCKDB_VERSION  the DuckDB version of the engine. Default: the one pinned below, which is
#                   the version the Mac app's engine is at (build/engine/source.json there);
#                   bump both together.
#   JOBS            parallel compile jobs. Default 4.
#   LLAMA_CUDA      on | off | auto (default): auto builds with CUDA when nvcc is found
#                   ($CUDA_HOME, /usr/local/cuda, PATH).
#   LLAMA_PORTABLE  1: llama-server is built for every processor of the machine's kind, not
#                   for the one that builds it (see `llama` below). What a release is built with.
#   CURL_STATIC     1: libcurl is not the system's but built here, from the sources pinned
#                   below, with the OpenSSL of the engine, and linked into the programs. What
#                   a release is built with: DuckDB's httpfs needs libcurl 7.80 or newer, and
#                   Red Hat's 9, which the release is built on and has to run on, has 7.76.
#   TEST_FILTER     passed to `swift test --filter`.
#   SWIFT_SHA256    when set, the Swift tarball must have this SHA-256 as well.
#
# What must be on the host (Ubuntu 22.04 has all of it after
#   sudo apt-get install build-essential cmake git curl gnupg python3 perl pkg-config unzip tzdata libcurl4
# and the GPU images have it already): gcc/g++ 11, make, cmake 3.22, curl, gpg, python3, perl,
# tar, patch, the system's libcurl. For CUDA: the CUDA toolkit (nvcc), 12.x.
# libcurl is the system's (libcurl.so.4), as on the Mac, unless CURL_STATIC=1. Only when httpfs has to be built from
# source are its headers needed: then they come from Ubuntu's own package
# libcurl4-openssl-dev; when that is not installed it is downloaded with `apt-get download`
# (which checks it as apt does) and unpacked into build/linux/curl-dev, without sudo.
# (Archives the agent is asked about are unpacked with /usr/bin/bsdtar, as on the Mac; on
# Ubuntu that is the package libarchive-tools. Without it an archive is said to be one that
# cannot be unpacked; nothing else depends on it.)
#
# On Red Hat's 9 (AlmaLinux 9 in the manylinux_2_34 image, where the release is built):
# dnf install perl, the rest is in the image; and CURL_STATIC=1, since the system's libcurl
# is too old for httpfs there.
#
# The documentation pack is made by the step `docs`, or build/knowledge/docs.duckdb is copied
# from a Mac checkout as it is. Without it the program still answers, without looking things up.
set -euo pipefail

# ---- pinned
SWIFT_VERSION=6.4.3
# The machine: x86_64 or aarch64. What is named after it differs between the sources: swift.org
# says "-aarch64" (and nothing for x86_64), DuckDB "amd64" and "arm64", OpenSSL "linux-<machine>".
MACHINE="$(uname -m)"
case "$MACHINE" in
  x86_64) SWIFT_ARCH=""; DUCKDB_ARCH=amd64 ;;
  aarch64) SWIFT_ARCH="-aarch64"; DUCKDB_ARCH=arm64 ;;
  *) SWIFT_ARCH=""; DUCKDB_ARCH="" ;;
esac
# swift.org's tarball for the system of the host: its Ubuntu release, when swift.org has one
# for it (22.04, 24.04, 26.04), or Red Hat's 9 and what is made of it (AlmaLinux 9, which is
# what the release is built on: "ubi9"); SWIFT_PLATFORM names another.
OS_ID="$(sed -n 's/^ID="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' /etc/os-release 2>/dev/null | head -1)"
OS_LIKE="$(sed -n 's/^ID_LIKE="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' /etc/os-release 2>/dev/null | head -1)"
OS_RELEASE="$(sed -n 's/^VERSION_ID="\{0,1\}\([0-9.]*\)"\{0,1\}$/\1/p' /etc/os-release 2>/dev/null | head -1)"
case " $OS_ID $OS_LIKE " in
  *" rhel "*) SWIFT_SYSTEM="ubi9" ;;
  *) case "$OS_RELEASE" in 22.04|24.04|26.04) ;; *) OS_RELEASE=22.04 ;; esac; SWIFT_SYSTEM="ubuntu$OS_RELEASE" ;;
esac
SWIFT_PLATFORM="${SWIFT_PLATFORM:-$SWIFT_SYSTEM$SWIFT_ARCH}"
# "Swift 6.x Release Signing Key <swift-infrastructure@forums.swift.org>", from https://www.swift.org/keys/all-keys.asc:
# what swift.org signs its release tarballs with (swift.org publishes signatures, not checksums).
SWIFT_KEY_FINGERPRINT=52BB7E3DE28A71BE22EC05FFEF80A866B47A981F
# Optional, and checked when set. What was unpacked is always written into build/linux/toolchain/source.json.
SWIFT_SHA256="${SWIFT_SHA256:-}"
DUCKDB_VERSION_PINNED=2.0.1
# SHA-256 of what install.duckdb.org and github.com serve for the pinned version (another
# version is fetched unpinned, as on the Mac, and what it was is written into source.json).
DUCKDB_STATIC_SHA256_amd64=2d5655fd5948dfb0cd16df5fc8f7cdf0b37948374cf0629af995cf4a5e3a4c82
DUCKDB_STATIC_SHA256_arm64=3d581ff935f1836363cc459e640737cdc1892ab3ed69e74853e93f01d9d071f0
# The command line client (duckdb-cli-linux-<arch>.tar.gz), pinned the same way.
DUCKDB_CLI_SHA256_amd64=b676268be4d39e4e41a904442c9796c9914e645cc085c7505f048f2c992b5eca
DUCKDB_CLI_SHA256_arm64=84e37891fcc45c887e30220f51a4914995cd8174139e87f8efd311ac83c956a7
DUCKDB_SOURCE_SHA256=1deae9d4917bd069c46c25c6ddbe51a2ef06cc7c12e6a10132af4fa0fb834a14
# libcurl, for CURL_STATIC=1 only: curl-<version>.tar.gz as curl.se and github.com/curl/curl serve it.
CURL_VERSION=8.24.0
CURL_SHA256=879678355aba249bff88332d297dae28c606dbd435720faa52d166c2abf15ef4
CURL_STATIC="${CURL_STATIC:-}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$ROOT/build/linux"
JOBS="${JOBS:-4}"
VER="${DUCKDB_VERSION:-$DUCKDB_VERSION_PINNED}"; VER="${VER#v}"
fail() { echo "build-linux: $*" >&2; exit 1; }
say() { echo "$*" >&2; }
sha256() { sha256sum "$1" | awk '{print $1}'; }
# Compiling is polite: the host may be busy with something else.
polite() { nice -n 10 "$@"; }
[ "$(uname -s)" = "Linux" ] || fail "this is the Linux build (on a Mac: scripts/fetch-duckdb.sh, scripts/build-llama.sh, swift build)"
[ -n "$DUCKDB_ARCH" ] || fail "only x86_64 and aarch64 are set up here (found $MACHINE)"
DUCKDB_STATIC_SHA256_NAME="DUCKDB_STATIC_SHA256_$DUCKDB_ARCH"; DUCKDB_STATIC_SHA256="${!DUCKDB_STATIC_SHA256_NAME}"
DUCKDB_CLI_SHA256_NAME="DUCKDB_CLI_SHA256_$DUCKDB_ARCH"; DUCKDB_CLI_SHA256="${!DUCKDB_CLI_SHA256_NAME}"
[[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "'$VER' is not a release version (X.Y.Z)"
for tool in cc c++ make cmake curl gpg python3 perl tar patch sha256sum nm; do
  command -v "$tool" >/dev/null || fail "$tool not found (see the head of this script for what the host needs)"
done
mkdir -p "$W/dl"

# pinned <script> <NAME>: the value of NAME=... in one of the Mac scripts, so that a pin lives in one place.
pinned() { sed -n "s/^$2=\\([^ ]*\\).*/\\1/p" "$ROOT/scripts/$1" | head -1; }
# fetch <url> <file> [--compressed]: downloads once. With --compressed, for a file that is
# text: curl takes a compressed answer and writes what was compressed. (Archives are fetched
# without it: they are written as they are sent.)
fetch() {
  if [ ! -s "$2" ]; then
    say "build-linux: $1"
    curl --fail --silent --show-error --location --retry 3 --max-time 3600 -A curl/8 ${3:+"$3"} -o "$2.part" "$1" || fail "download failed: $1"
    mv "$2.part" "$2"
  fi
}
# check <file> <sha256> <what>
check() { [ "$(sha256 "$1")" = "$2" ] || fail "$3 does not have the pinned SHA-256 (have $(sha256 "$1"), want $2)"; }

# ---- the Swift toolchain
TOOLCHAIN="$W/toolchain"
toolchain() {
  if [ -x "$TOOLCHAIN/usr/bin/swift" ] && [ "$(cat "$TOOLCHAIN/.version" 2>/dev/null)" = "$SWIFT_VERSION" ]; then
    say "build-linux: Swift $SWIFT_VERSION is already in $TOOLCHAIN"
    return
  fi
  local name="swift-$SWIFT_VERSION-RELEASE-$SWIFT_PLATFORM" base tarball
  base="https://download.swift.org/swift-$SWIFT_VERSION-release/${SWIFT_PLATFORM//./}/swift-$SWIFT_VERSION-RELEASE"
  tarball="$W/dl/$name.tar.gz"
  fetch "$base/$name.tar.gz" "$tarball"
  fetch "$base/$name.tar.gz.sig" "$tarball.sig"
  [ -z "$SWIFT_SHA256" ] || check "$tarball" "$SWIFT_SHA256" "$name.tar.gz"
  # The signature, in a keyring of its own (the account's is not touched): it must be good and
  # made by the pinned key.
  local keys="$W/gnupg" status
  rm -rf "$keys"; mkdir -p "$keys"; chmod 700 "$keys"
  # Some of swift.org's servers send this file compressed (Content-Encoding: gzip) to a
  # client that did not ask for it; saved as it was sent, it is not a key file.
  fetch "https://www.swift.org/keys/all-keys.asc" "$W/dl/swift-all-keys.asc" --compressed
  # (A file that cannot be imported is not kept: the next run fetches it again.)
  gpg --homedir "$keys" --batch --quiet --import "$W/dl/swift-all-keys.asc" 2>"$W/gpg-import.log" ||
    { cat "$W/gpg-import.log" >&2; rm -f "$W/dl/swift-all-keys.asc"; fail "swift.org's keys could not be imported"; }
  status="$(gpg --homedir "$keys" --batch --status-fd 1 --verify "$tarball.sig" "$tarball" 2>/dev/null || true)"
  # (VALIDSIG ends with the fingerprint of the primary key that made the signature.)
  printf '%s\n' "$status" | grep -q "^\[GNUPG:\] VALIDSIG .* $SWIFT_KEY_FINGERPRINT\$" ||
    fail "the signature of $name.tar.gz is not a good signature of swift.org's key $SWIFT_KEY_FINGERPRINT"
  gpgconf --homedir "$keys" --kill all 2>/dev/null || true
  rm -rf "$keys"
  say "build-linux: unpacking Swift $SWIFT_VERSION (signature checked: swift.org's key $SWIFT_KEY_FINGERPRINT)"
  rm -rf "$TOOLCHAIN.new"; mkdir -p "$TOOLCHAIN.new"
  tar -xzf "$tarball" -C "$TOOLCHAIN.new" --strip-components 1 --no-same-owner
  "$TOOLCHAIN.new/usr/bin/swift" --version 2>/dev/null | grep -q "Swift version $SWIFT_VERSION " || fail "the unpacked toolchain does not report Swift $SWIFT_VERSION"
  echo "$SWIFT_VERSION" > "$TOOLCHAIN.new/.version"
  printf '{"name": "Swift", "version": "%s", "platform": "%s", "archive": "%s",\n "archiveSHA256": "%s", "signedBy": "%s"}\n' \
    "$SWIFT_VERSION" "$SWIFT_PLATFORM" "$base/$name.tar.gz" "$(sha256 "$tarball")" "$SWIFT_KEY_FINGERPRINT" > "$TOOLCHAIN.new/source.json"
  rm -rf "$TOOLCHAIN"; mv "$TOOLCHAIN.new" "$TOOLCHAIN"
  say "  -> $TOOLCHAIN/usr/bin/swift"
}

# ---- the engine
DEST="$ROOT/build/duckdb/$VER"
ENGINE="$DEST/engine"
ENGINE_LIBS="duckdb_static core_functions_extension autocomplete_extension icu_extension json_extension parquet_extension duckdb_loadable_extensions duckdb_httplib"
ENGINE_HEADERS="duckdb.h duckdb_v2.h duckdb_static_extension.h"
# The system's libcurl: where Debian and Ubuntu have it, or where Red Hat's family has it.
SYSTEM_CURL=""
for candidate in "/usr/lib/$MACHINE-linux-gnu/libcurl.so.4" /usr/lib64/libcurl.so.4; do
  if [ -e "$candidate" ]; then SYSTEM_CURL="$candidate"; break; fi
done
DUCK_URL=""

# The DuckDB sources of the version (headers, build system, which httpfs and fts belong to it).
# Only when an extension has to be built. Sets DUCK and DUCK_URL.
duckdb_sources() {
  DUCK_URL="https://github.com/duckdb/duckdb/archive/refs/tags/v$VER.tar.gz"
  fetch "$DUCK_URL" "$W/dl/duckdb-$VER.tar.gz"
  [ "$VER" != "$DUCKDB_VERSION_PINNED" ] || check "$W/dl/duckdb-$VER.tar.gz" "$DUCKDB_SOURCE_SHA256" "duckdb-$VER.tar.gz"
  DUCK="$W/src/duckdb-$VER"
  mkdir -p "$W/src"
  [ -d "$DUCK" ] || tar -xzf "$W/dl/duckdb-$VER.tar.gz" -C "$W/src" --no-same-owner --no-same-permissions
  [ -d "$DUCK" ] || fail "duckdb-$VER.tar.gz did not unpack to duckdb-$VER"
}
# paired <extension>: the commit of duckdb-<extension> that this DuckDB version names.
paired() {
  local pairing="$DUCK/.github/config/extensions/$1.cmake" commit
  [ -f "$pairing" ] || fail "the DuckDB $VER sources do not say which $1 belongs to them"
  grep -q "github.com/duckdb/duckdb-$1" "$pairing" || fail "$pairing does not name github.com/duckdb/duckdb-$1"
  commit="$(sed -n 's/^[[:space:]]*GIT_TAG[[:space:]]*\([0-9a-f]\{40\}\)[[:space:]]*$/\1/p' "$pairing" | head -1)"
  [ -n "$commit" ] || fail "no $1 commit in $pairing"
  echo "$commit"
}
# extension_sources <extension> <commit>: unpacked anew, with the patches DuckDB applies. Sets EXT, EXT_URL, EXT_PATCHES.
extension_sources() {
  local name="$1" commit="$2" file
  EXT_URL="https://github.com/duckdb/duckdb-$name/archive/$commit.tar.gz"
  fetch "$EXT_URL" "$W/dl/duckdb-$name-$commit.tar.gz"
  EXT="$W/src/duckdb-$name-$commit"
  rm -rf "$EXT"
  tar -xzf "$W/dl/duckdb-$name-$commit.tar.gz" -C "$W/src" --no-same-owner --no-same-permissions
  [ -d "$EXT" ] || fail "duckdb-$name-$commit.tar.gz did not unpack to $(basename "$EXT")"
  EXT_PATCHES=""
  if grep -q 'APPLY_PATCHES' "$DUCK/.github/config/extensions/$name.cmake"; then
    for file in "$DUCK"/.github/patches/extensions/"$name"/*.patch; do
      [ -f "$file" ] || continue
      ( cd "$EXT" && patch -p1 --forward --silent < "$file" ) > "$W/patch.log" 2>&1 || { cat "$W/patch.log" >&2; fail "$(basename "$file") does not apply to duckdb-$name ${commit:0:10}"; }
      EXT_PATCHES="$EXT_PATCHES$(basename "$file")=$(sha256 "$file") "
    done
    [ -n "$EXT_PATCHES" ] || fail "DuckDB $VER asks for patches to $name and has none"
  fi
}
# build_extension <extension> <commit> [cmake arguments]: the static library only; nothing else of DuckDB is compiled.
build_extension() {
  local name="$1" commit="$2" build="$W/build-$1" upper
  shift 2
  upper="$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')"
  printf 'duckdb_extension_load(%s SOURCE_DIR %s INCLUDE_DIR %s/src/include)\n' "$name" "$EXT" "$EXT" > "$W/${name}_static.cmake"
  say "build-linux: $name ${commit:0:10}, from source"
  rm -rf "$build"
  polite cmake -S "$DUCK" -B "$build" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHELL=OFF -DBUILD_UNITTESTS=OFF -DEXTENSION_STATIC_BUILD=1 \
    -DDUCKDB_EXTENSION_CONFIGS="$W/${name}_static.cmake" -DOVERRIDE_GIT_DESCRIBE="v$VER-0-g0000000000" "-DEXT_VERSION_$upper=${commit:0:10}" "$@" \
    > "$W/$name-configure.log" 2>&1 || { tail -30 "$W/$name-configure.log" >&2; fail "configuring $name failed"; }
  polite cmake --build "$build" --target "${name}_extension" -j "$JOBS" > "$W/$name-build.log" 2>&1 ||
    { tail -30 "$W/$name-build.log" >&2; fail "building $name failed"; }
}
# The headers of the system's libcurl: the system's when the -dev package is installed, else
# the package unpacked into build/linux/curl-dev. Prints the include directory.
curl_headers() {
  if [ -f /usr/include/$MACHINE-linux-gnu/curl/curl.h ]; then echo /usr/include/$MACHINE-linux-gnu; return; fi
  # (Red Hat's family: libcurl-devel puts them here.)
  if [ -f /usr/include/curl/curl.h ]; then echo /usr/include; return; fi
  local dir="$W/curl-dev"
  if [ ! -f "$dir/usr/include/$MACHINE-linux-gnu/curl/curl.h" ]; then
    command -v apt-get >/dev/null && command -v dpkg-deb >/dev/null || fail "libcurl's headers are missing: sudo apt-get install libcurl4-openssl-dev (dnf install libcurl-devel)"
    say "build-linux: libcurl4-openssl-dev (headers only, unpacked into $dir; nothing is installed)"
    rm -rf "$dir" "$W/dl/curl-dev"; mkdir -p "$dir" "$W/dl/curl-dev"
    ( cd "$W/dl/curl-dev" && apt-get download libcurl4-openssl-dev >/dev/null 2>&1 ) || fail "apt-get download libcurl4-openssl-dev failed: sudo apt-get install libcurl4-openssl-dev"
    dpkg-deb -x "$W"/dl/curl-dev/libcurl4-openssl-dev_*.deb "$dir"
    [ -f "$dir/usr/include/$MACHINE-linux-gnu/curl/curl.h" ] || fail "the libcurl4-openssl-dev package has no curl.h"
  fi
  echo "$dir/usr/include/$MACHINE-linux-gnu"
}
# The static OpenSSL that httpfs is linked with, as on the Mac. Sets SSL_VERSION, SSL_URL, SSL_SHA, SSL_PREFIX.
openssl_libraries() {
  local source
  SSL_VERSION="$(pinned build-httpfs.sh OPENSSL_VERSION)"; SSL_SHA="$(pinned build-httpfs.sh OPENSSL_SHA256)"
  [ -n "$SSL_VERSION" ] && [ -n "$SSL_SHA" ] || fail "scripts/build-httpfs.sh does not pin OpenSSL"
  SSL_URL="https://github.com/openssl/openssl/releases/download/openssl-$SSL_VERSION/openssl-$SSL_VERSION.tar.gz"
  SSL_PREFIX="$W/openssl"
  if [ -f "$SSL_PREFIX/lib/libcrypto.a" ] && [ -f "$SSL_PREFIX/lib/libssl.a" ] && [ -f "$SSL_PREFIX/LICENSE.txt" ] && [ "$(cat "$SSL_PREFIX/.version" 2>/dev/null)" = "$SSL_VERSION $SSL_SHA" ]; then
    return
  fi
  fetch "$SSL_URL" "$W/dl/openssl-$SSL_VERSION.tar.gz"
  check "$W/dl/openssl-$SSL_VERSION.tar.gz" "$SSL_SHA" "openssl-$SSL_VERSION.tar.gz"
  say "build-linux: OpenSSL $SSL_VERSION (a few minutes, once)"
  source="$W/openssl-src"
  rm -rf "$source" "$SSL_PREFIX"; mkdir -p "$source"
  tar -xzf "$W/dl/openssl-$SSL_VERSION.tar.gz" -C "$source" --strip-components=1 --no-same-owner --no-same-permissions
  # No directory of certificates or configuration on disk is ever consulted (TLS is the system's libcurl).
  ( cd "$source" && polite ./Configure "linux-$MACHINE" no-shared no-tests no-apps no-docs no-engine no-dso no-module no-legacy \
        --prefix="$SSL_PREFIX" --libdir=lib --openssldir="/var/empty/duckdb-ask-no-openssl-dir" > "$W/openssl-configure.log" 2>&1 \
      && polite make -j"$JOBS" build_libs > "$W/openssl-build.log" 2>&1 \
      && make install_dev > "$W/openssl-install.log" 2>&1 ) || { tail -30 "$W"/openssl-*.log >&2; fail "OpenSSL did not build"; }
  cp "$source/LICENSE.txt" "$SSL_PREFIX/LICENSE.txt"
  echo "$SSL_VERSION $SSL_SHA" > "$SSL_PREFIX/.version"
  rm -rf "$source"
}
# The static libcurl of CURL_STATIC=1, what DuckDB's own builds of httpfs link (curl with
# TLS and nothing else that is optional): for http and https only, with the OpenSSL above,
# without a file or folder of certificates of its own (httpfs reads the system's and hands
# them over). Sets CURL_URL, CURL_PREFIX.
curl_library() {
  local source="$W/curl-src" tree="$W/curl-tree" stamp
  CURL_URL="https://github.com/curl/curl/releases/download/curl-${CURL_VERSION//./_}/curl-$CURL_VERSION.tar.gz"
  CURL_PREFIX="$W/curl"
  stamp="$CURL_VERSION $CURL_SHA256 openssl $SSL_VERSION $SSL_SHA"
  if [ -f "$CURL_PREFIX/lib/libcurl.a" ] && [ -f "$CURL_PREFIX/include/curl/curl.h" ] && [ -f "$CURL_PREFIX/LICENSE.txt" ] && [ "$(cat "$CURL_PREFIX/.version" 2>/dev/null)" = "$stamp" ]; then
    return
  fi
  fetch "$CURL_URL" "$W/dl/curl-$CURL_VERSION.tar.gz"
  check "$W/dl/curl-$CURL_VERSION.tar.gz" "$CURL_SHA256" "curl-$CURL_VERSION.tar.gz"
  say "build-linux: libcurl $CURL_VERSION (static; a minute, once)"
  rm -rf "$source" "$tree" "$CURL_PREFIX"; mkdir -p "$source"
  tar -xzf "$W/dl/curl-$CURL_VERSION.tar.gz" -C "$source" --strip-components=1 --no-same-owner --no-same-permissions
  ( polite cmake -S "$source" -B "$tree" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$CURL_PREFIX" -DCMAKE_INSTALL_LIBDIR=lib \
        -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF -DBUILD_EXAMPLES=OFF -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF -DENABLE_CURL_MANUAL=OFF \
        -DHTTP_ONLY=ON -DCURL_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$SSL_PREFIX" -DOPENSSL_USE_STATIC_LIBS=TRUE \
        -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none -DCURL_CA_FALLBACK=OFF \
        -DCURL_ZLIB=OFF -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DUSE_NGHTTP2=OFF -DUSE_LIBIDN2=OFF -DCURL_USE_LIBPSL=OFF \
        -DCURL_USE_LIBSSH2=OFF -DCURL_USE_GSSAPI=OFF -DCURL_DISABLE_LDAP=ON -DCURL_DISABLE_LDAPS=ON > "$W/curl-configure.log" 2>&1 \
      && polite cmake --build "$tree" -j "$JOBS" > "$W/curl-build.log" 2>&1 \
      && cmake --install "$tree" > "$W/curl-install.log" 2>&1 ) ||
    { tail -30 "$W/curl-configure.log" "$W/curl-build.log" "$W/curl-install.log" >&2 2>/dev/null; fail "libcurl did not build"; }
  [ -f "$CURL_PREFIX/lib/libcurl.a" ] && [ -f "$CURL_PREFIX/include/curl/curl.h" ] || fail "the libcurl that was built has no libcurl.a or no curl.h"
  cp "$source/COPYING" "$CURL_PREFIX/LICENSE.txt"
  echo "$stamp" > "$CURL_PREFIX/.version"
  rm -rf "$source" "$tree"
}
# Whether the engine that is there has the libcurl this run asks for.
curl_as_asked() {
  if [ "$CURL_STATIC" = 1 ]; then [ -f "$ENGINE/lib/libcurl.a" ]; else [ -e "$ENGINE/lib/libcurl.so" ] && [ ! -e "$ENGINE/lib/libcurl.a" ]; fi
}
engine_version() {
  local dir="$1" probe="$W/probe"
  mkdir -p "$probe"
  printf '#include <stdio.h>\n#include "duckdb.h"\nint main(void) { puts(duckdb_library_version()); return 0; }\n' > "$probe/probe.c"
  cc -w -I "$dir/include" "$probe/probe.c" "$dir/lib/libduckdb_static.a" -lstdc++ -lm -ldl -lpthread -o "$probe/probe" 2>"$probe/log" || { cat "$probe/log" >&2; return 1; }
  "$probe/probe"
}
# has_symbol <library> <symbol>. (Counted, not `grep -q`: that ends at the first match, nm is
# then told its reader is gone, and with pipefail the answer would be "no".)
has_symbol() { [ "$(nm -g "$1" 2>/dev/null | grep -c "$2")" != "0" ]; }

engine() {
  if [ -s "$ENGINE/source.json" ] && [ -f "$ENGINE/lib/libfts_extension.a" ] && [ -f "$ENGINE/lib/libhttpfs_extension.a" ] &&
     [ -f "$ENGINE/lib/libssl.a" ] && curl_as_asked && [ "$(engine_version "$ENGINE" 2>/dev/null)" = "v$VER" ]; then
    say "build-linux: the engine of DuckDB $VER is already in $ENGINE"
  else
    # 1. DuckDB's static libraries
    local name="duckdb-static-libs-linux-$DUCKDB_ARCH.tar.gz" lib member got
    local url="https://install.duckdb.org/v$VER/$name" stage="$W/engine" archive="$W/dl/duckdb-$VER-duckdb-static-libs-linux-$DUCKDB_ARCH.tar.gz"
    fetch "$url" "$archive"
    [ "$VER" != "$DUCKDB_VERSION_PINNED" ] || check "$archive" "$DUCKDB_STATIC_SHA256" "$name"
    rm -rf "$stage" "$W/static"; mkdir -p "$stage/lib" "$stage/include" "$stage/licenses" "$W/static"
    # take <member>: one member of the archive, when it has exactly one of that name and it is
    # a plain file; whatever else the archive may hold stays in it.
    take() {
      local found
      found="$(tar -tzf "$archive" | grep -x -e "$1" -e "./$1" || true)"
      [ "$(printf '%s\n' "$found" | grep -c .)" = "1" ] || return 1
      tar -xzf "$archive" -C "$W/static" --no-same-owner --no-same-permissions "$found"
      [ -f "$W/static/$1" ] && [ ! -L "$W/static/$1" ] || fail "$name: $1 is not a plain file"
      case "$1" in *.a) mv "$W/static/$1" "$stage/lib/$1" ;; *) mv "$W/static/$1" "$stage/include/$1" ;; esac
    }
    for lib in $ENGINE_LIBS; do take "lib$lib.a" || fail "$name does not contain exactly one lib$lib.a"; done
    for member in $ENGINE_HEADERS; do take "$member" || fail "$name does not contain exactly one $member"; done
    got="$(engine_version "$stage")" || fail "a program linked against the engine does not build"
    [ "$got" = "v$VER" ] || fail "the engine reports version '${got:-?}', expected v$VER"

    # 2. httpfs: the archive's; else built, as on the Mac. With OpenSSL (static) and the
    # system's libcurl, or the one built here (CURL_STATIC=1).
    local httpfs_from="the archive of static libraries" httpfs_commit="" httpfs_url="" httpfs_sha=""
    local fts_from="the archive of static libraries" fts_commit="" fts_url="" fts_sha="" fts_patches="" snowball
    local curl_is curl_url="" curl_sha="" curl_arguments
    openssl_libraries
    if [ "$CURL_STATIC" = 1 ]; then
      curl_library
      curl_is="$CURL_VERSION, linked in: built from source with the OpenSSL above, for http and https only"
      curl_url="$CURL_URL"; curl_sha="$CURL_SHA256"
    else
      [ -n "$SYSTEM_CURL" ] || fail "the system has no libcurl.so.4 (sudo apt-get install libcurl4; dnf install libcurl)"
      curl_is="not included: the system's $SYSTEM_CURL"
    fi
    if ! take libhttpfs_extension.a; then
      duckdb_sources
      httpfs_commit="$(paired httpfs)"
      extension_sources httpfs "$httpfs_commit"; httpfs_url="$EXT_URL"; httpfs_sha="$(sha256 "$W/dl/duckdb-httpfs-$httpfs_commit.tar.gz")"
      if [ "$CURL_STATIC" = 1 ]; then
        curl_arguments=(-DCURL_INCLUDE_DIR="$CURL_PREFIX/include" -DCURL_LIBRARY="$CURL_PREFIX/lib/libcurl.a")
      else
        curl_arguments=(-DCURL_INCLUDE_DIR="$(curl_headers)" -DCURL_LIBRARY="$SYSTEM_CURL")
      fi
      build_extension httpfs "$httpfs_commit" -DOPENSSL_ROOT_DIR="$SSL_PREFIX" -DOPENSSL_USE_STATIC_LIBS=TRUE "${curl_arguments[@]}"
      cp "$W/build-httpfs/extension/httpfs/libhttpfs_extension.a" "$stage/lib/"
      cp "$EXT/LICENSE" "$stage/licenses/duckdb-httpfs-LICENSE.txt"
      httpfs_from="built from source"
    fi
    has_symbol "$stage/lib/libhttpfs_extension.a" duckdb_extension_httpfs_describe || fail "libhttpfs_extension.a has no duckdb_extension_httpfs_describe"
    cp "$SSL_PREFIX/lib/libssl.a" "$SSL_PREFIX/lib/libcrypto.a" "$stage/lib/"
    cp "$SSL_PREFIX/LICENSE.txt" "$stage/licenses/openssl-LICENSE.txt"
    if [ "$CURL_STATIC" = 1 ]; then
      # `-lcurl` finds this one: the folder is the first the linker looks in, and has no libcurl.so.
      cp "$CURL_PREFIX/lib/libcurl.a" "$stage/lib/"
      cp "$CURL_PREFIX/LICENSE.txt" "$stage/licenses/curl-LICENSE.txt"
    else
      # `-lcurl` needs the name without a version, which only the -dev package has: the system's library under that name.
      ln -sf "$SYSTEM_CURL" "$stage/lib/libcurl.so"
    fi

    # 3. fts: the archive's, when it can be registered statically; else built, as on the Mac.
    if ! take libfts_extension.a || ! has_symbol "$stage/lib/libfts_extension.a" duckdb_extension_fts_describe; then
      [ -n "$DUCK_URL" ] || duckdb_sources
      fts_commit="$(paired fts)"
      extension_sources fts "$fts_commit"; fts_url="$EXT_URL"; fts_patches="$EXT_PATCHES"; fts_sha="$(sha256 "$W/dl/duckdb-fts-$fts_commit.tar.gz")"
      build_extension fts "$fts_commit"
      cp "$W/build-fts/extension/fts/libfts_extension.a" "$stage/lib/"
      cp "$EXT/LICENSE" "$stage/licenses/duckdb-fts-LICENSE.txt"
      snowball="$(find "$EXT/third_party/snowball" -maxdepth 2 \( -iname 'COPYING*' -o -iname 'LICENSE*' \) -type f | head -1)"
      [ -z "$snowball" ] || cp "$snowball" "$stage/licenses/snowball-LICENSE.txt"
      fts_from="built from source"
    fi
    has_symbol "$stage/lib/libfts_extension.a" duckdb_extension_fts_describe || fail "libfts_extension.a has no duckdb_extension_fts_describe"

    python3 -I - "$stage/source.json" "$VER" "$url" "$(sha256 "$archive")" "$DUCK_URL" "$([ -z "$DUCK_URL" ] || sha256 "$W/dl/duckdb-$VER.tar.gz")" \
      "$httpfs_from" "$httpfs_commit" "$httpfs_url" "$httpfs_sha" "$SSL_VERSION" "$SSL_URL" "$SSL_SHA" \
      "$fts_from" "$fts_commit" "$fts_url" "$fts_sha" "$fts_patches" \
      "$(cmake --version | head -1)" "$(cc --version | head -1)" "$curl_is" "$MACHINE" "$curl_url" "$curl_sha" <<'PYTHON'
import json, sys, time
(out, version, static_url, static_sha, duck_url, duck_sha, httpfs_from, httpfs, httpfs_url, httpfs_sha, ssl, ssl_url, ssl_sha,
 fts_from, fts, fts_url, fts_sha, patches, cmake, cc, curl, machine, curl_url, curl_sha) = sys.argv[1:25]
downloads = [
    {"what": "DuckDB's static libraries and C headers", "url": static_url, "sha256": static_sha},
    {"what": "OpenSSL sources (version and checksum pinned in scripts/build-httpfs.sh)", "url": ssl_url, "sha256": ssl_sha},
]
if curl_url:
    downloads.append({"what": "curl sources (version and checksum pinned in scripts/build-linux.sh)", "url": curl_url, "sha256": curl_sha})
if duck_url:
    downloads.append({"what": "DuckDB sources (headers, build system, which httpfs and fts belong to the version, the patches for them)",
                      "url": duck_url, "sha256": duck_sha})
if httpfs_url:
    downloads.append({"what": "duckdb-httpfs sources", "url": httpfs_url, "sha256": httpfs_sha})
if fts_url:
    downloads.append({"what": "duckdb-fts sources (with the Snowball stemmers)", "url": fts_url, "sha256": fts_sha})
doc = {
    "duckdbVersion": version,
    "platform": "linux-" + machine,
    "libraryVersion": "v" + version,
    "downloads": downloads,
    "httpfs": httpfs_from,
    "httpfsCommit": httpfs or None,
    "opensslVersion": ssl,
    "opensslConfigure": "linux-" + machine + " no-shared no-tests no-apps no-docs no-engine no-dso no-module no-legacy",
    "libcurl": curl,
    "fts": fts_from,
    "ftsCommit": fts or None,
    "ftsPatches": [{"file": name, "sha256": sha} for name, sha in (item.split("=") for item in patches.split())],
    "tools": [cmake, cc],
    "builtAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
}
with open(out, "w", encoding="utf-8") as handle:
    json.dump(doc, handle, indent=2)
    handle.write("\n")
PYTHON
    mkdir -p "$DEST"
    rm -rf "$ENGINE"; mv "$stage" "$ENGINE"
    # The sources and build trees are not kept: the libraries are the result. (The downloads and OpenSSL's libraries are.)
    rm -rf "$W/src" "$W/build-httpfs" "$W/build-fts" "$W/static" "$W/probe"
    say "build-linux: the engine of DuckDB $VER (httpfs: $httpfs_from; fts: $fts_from; libcurl: $curl_is) -> $ENGINE"
  fi
  # Red Hat's newer compilers on an older system (the gcc toolset of the manylinux image, on
  # which the release is built): what their C++ library has and the system's has not is in
  # an archive of the compiler's, which the compiler adds when it links. The programs here
  # are linked by Swift's clang, against the system's C++ library by its file's name: so
  # the archive goes with the engine's, and Package.swift links it when it is there. (httpfs
  # and fts, where they are built from source with that compiler, ask for it.)
  local nonshared
  nonshared="$(c++ -print-file-name=libstdc++_nonshared.a 2>/dev/null || true)"
  rm -f "$ENGINE/lib/libstdc++_nonshared.a"
  if [ "${nonshared#/}" != "$nonshared" ] && [ -f "$nonshared" ]; then
    cp "$nonshared" "$ENGINE/lib/libstdc++_nonshared.a"
  fi
  # As scripts/fetch-duckdb.sh: the header whose name is the instruction, and build/engine.
  printf '// Written by scripts/build-linux.sh: the DuckDB engine is here.\n#define DUCKDB_APP_ENGINE_VERSION "%s"\n' "$VER" > "$ENGINE/include/run-scripts-fetch-duckdb-first.h"
  rm -f "$ROOT/build/engine"; ln -s "duckdb/$VER/engine" "$ROOT/build/engine"
}

# ---- the command line client (the terminal mode of dux)
CLI="$DEST/duckdb"
cli() {
  local name="duckdb-cli-linux-$DUCKDB_ARCH.tar.gz" got member
  local url="https://install.duckdb.org/v$VER/$name" archive="$W/dl/duckdb-$VER-duckdb-cli-linux-$DUCKDB_ARCH.tar.gz"
  if [ -x "$CLI" ] && [ -s "$DEST/cli-source.json" ] && [ "$("$CLI" --version 2>/dev/null | awk '{print $1}')" = "v$VER" ]; then
    say "build-linux: the command line client of DuckDB $VER is already in $CLI"
    return
  fi
  fetch "$url" "$archive"
  [ "$VER" != "$DUCKDB_VERSION_PINNED" ] || check "$archive" "$DUCKDB_CLI_SHA256" "$name"
  # Only the member "duckdb", when the archive has exactly one of that name and it is a
  # plain file; whatever else the archive may hold stays in it.
  member="$(tar -tzf "$archive" | grep -x -e 'duckdb' -e './duckdb' || true)"
  [ "$(printf '%s\n' "$member" | grep -c .)" = "1" ] || fail "$name does not contain exactly one duckdb"
  rm -rf "$W/cli"; mkdir -p "$W/cli" "$DEST"
  tar -xzf "$archive" -C "$W/cli" --no-same-owner --no-same-permissions "$member"
  [ -f "$W/cli/duckdb" ] && [ ! -L "$W/cli/duckdb" ] || fail "$name: duckdb is not a plain file"
  chmod 755 "$W/cli/duckdb"
  # Asked with a home of its own: no ~/.duckdbrc is read, nothing is written outside build/.
  got="$(HOME="$W/cli" "$W/cli/duckdb" --version 2>/dev/null | awk '{print $1}')" || fail "the command line client does not run on this machine"
  [ "$got" = "v$VER" ] || fail "the command line client reports version '${got:-?}', expected v$VER"
  mv -f "$W/cli/duckdb" "$CLI"
  printf '{"name": "DuckDB command line client", "duckdbVersion": "%s", "platform": "linux-%s",\n "archive": "%s", "archiveSHA256": "%s", "sha256": "%s"}\n' \
    "$VER" "$MACHINE" "$url" "$(sha256 "$archive")" "$(sha256 "$CLI")" > "$DEST/cli-source.json"
  rm -rf "$W/cli"
  say "  -> $CLI"
}

# ---- the helper that runs the model
LLAMA_OUT="$ROOT/build/llama/out/linux-$MACHINE"
llama() {
  local tag sha dir L="$W/llama" cuda="${LLAMA_CUDA:-auto}" nvcc=""
  tag="$(pinned build-llama.sh TAG)"; sha="$(pinned build-llama.sh TARBALL_SHA256)"
  [ -n "$tag" ] && [ -n "$sha" ] || fail "scripts/build-llama.sh does not pin llama.cpp"
  for dir in "${CUDA_HOME:-}" /usr/local/cuda; do
    if [ -n "$dir" ] && [ -x "$dir/bin/nvcc" ]; then nvcc="$dir/bin/nvcc"; break; fi
  done
  [ -n "$nvcc" ] || nvcc="$(command -v nvcc || true)"
  case "$cuda" in
    auto) if [ -n "$nvcc" ]; then cuda=on; else cuda=off; fi ;;
    on) [ -n "$nvcc" ] || fail "LLAMA_CUDA=on, and no nvcc (the CUDA toolkit) was found" ;;
    off) ;;
    *) fail "LLAMA_CUDA is on, off or auto" ;;
  esac
  # The Mac's switches (scripts/build-llama.sh) without Metal. Two differences, both because this
  # helper is built on the machine it runs on and for nothing else: the processor's own
  # instructions are used (GGML_NATIVE), and CUDA when it is there, for the GPU that is there.
  local flags=(-DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=ON -DGGML_OPENMP=OFF
    -DLLAMA_BUILD_COMMON=ON -DLLAMA_BUILD_TOOLS=ON -DLLAMA_BUILD_SERVER=ON
    -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_APP=OFF
    -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF -DLLAMA_CONNECT=OFF -DLLAMA_OPENSSL=OFF
    -DLLAMA_BUILD_IS_DEV=OFF)
  # LLAMA_PORTABLE=1: not for this machine's processor, as on Windows (scripts/build-windows.ps1).
  # With GGML_NATIVE the compiler is told to use every instruction of the processor that
  # builds (AVX-512; on arm64 dotprod, i8mm, SVE): run on a processor that lacks one of
  # them, the helper stops with an illegal instruction. Without it llama.cpp builds for
  # SSE 4.2, AVX, AVX2, FMA, F16C and BMI2 on x86_64 (processors since 2013 or so; without
  # AVX2 the helper does not run), and for what every arm64 processor has, NEON.
  if [ "${LLAMA_PORTABLE:-}" = 1 ]; then
    flags=("${flags[@]/-DGGML_NATIVE=ON/-DGGML_NATIVE=OFF}")
  fi
  if [ "$cuda" = on ]; then
    flags+=(-DGGML_CUDA=ON "-DCMAKE_CUDA_COMPILER=$nvcc")
    # CUDA's kernels for this machine's GPU only, when it says what it is ("8.6" is architecture 86):
    # for every GPU generation they take over two hours to compile.
    local capability
    capability="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -1 | tr -d '. \n' || true)"
    [[ "$capability" =~ ^[0-9]{2,3}$ ]] && flags+=("-DCMAKE_CUDA_ARCHITECTURES=$capability")
  else
    flags+=(-DGGML_CUDA=OFF)
  fi
  local stamp="$tag $sha ${flags[*]}"
  if [ -x "$LLAMA_OUT/llama-server" ] && [ "$(cat "$LLAMA_OUT/.stamp" 2>/dev/null)" = "$stamp" ]; then
    say "build-linux: llama-server $tag (CUDA $cuda) is already in $LLAMA_OUT"
    return
  fi
  fetch "https://github.com/ggml-org/llama.cpp/archive/refs/tags/$tag.tar.gz" "$W/dl/llama-$tag.tar.gz"
  check "$W/dl/llama-$tag.tar.gz" "$sha" "the llama.cpp archive"
  rm -rf "$L"; mkdir -p "$L/src"
  tar -xzf "$W/dl/llama-$tag.tar.gz" -C "$L/src" --strip-components 1 --no-same-owner
  say "build-linux: llama-server $tag (CUDA $cuda$([ "$cuda" = on ] && echo "; its kernels take a while"))"
  polite cmake -S "$L/src" -B "$L/build" "${flags[@]}" > "$L/configure.log" 2>&1 || { tail -30 "$L/configure.log" >&2; fail "configuring llama.cpp failed"; }
  polite cmake --build "$L/build" --target llama-server -j "$JOBS" > "$L/build.log" 2>&1 || { tail -40 "$L/build.log" >&2; fail "building llama-server failed"; }
  rm -rf "$LLAMA_OUT"; mkdir -p "$LLAMA_OUT"
  cp "$L/build/bin/llama-server" "$LLAMA_OUT/llama-server"
  chmod 755 "$LLAMA_OUT/llama-server"
  cp "$L/src/LICENSE" "$LLAMA_OUT/LICENSE"
  cat > "$LLAMA_OUT/source.json" <<EOF
{"name": "llama.cpp", "tag": "$tag", "archive": "https://github.com/ggml-org/llama.cpp/archive/refs/tags/$tag.tar.gz",
 "archiveSHA256": "$sha", "architectures": "$MACHINE", "platform": "linux", "cuda": "$cuda",
 "compilers": "$(cc --version | head -1)$([ "$cuda" = on ] && echo "; nvcc $("$nvcc" --version | sed -n 's/.*release \([0-9.]*\).*/\1/p' | head -1)")",
 "flags": "${flags[*]}"}
EOF
  echo "$stamp" > "$LLAMA_OUT/.stamp"
  # The build tree is not kept: the helper is the result.
  rm -rf "$L"
  say "  -> $LLAMA_OUT/llama-server"
}

# ---- the program
PROGRAM="$W/duckdb-ask"
swift_tool() {
  [ -x "$TOOLCHAIN/usr/bin/swift" ] || fail "no Swift toolchain in $TOOLCHAIN (scripts/build-linux.sh toolchain)"
  [ -e "$ROOT/build/engine/lib/libduckdb_static.a" ] || fail "no engine in build/engine (scripts/build-linux.sh engine)"
  ( cd "$ROOT" && PATH="$TOOLCHAIN/usr/bin:$PATH" polite swift "$@" )
}
build() {
  say "build-linux: swift build -c release --product duckdb-ask"
  swift_tool build -c release --product duckdb-ask -j "$JOBS"
  local bin; bin="$(swift_tool build -c release --show-bin-path)"
  [ -x "$bin/duckdb-ask" ] || fail "swift build produced no duckdb-ask"
  rm -rf "$PROGRAM"; mkdir -p "$PROGRAM/Assistant"
  cp "$bin/duckdb-ask" "$PROGRAM/duckdb-ask"
  cp "$ROOT/Resources/Assistant/duckdb-cheatsheet.md" "$PROGRAM/Assistant/"
  if [ -s "$ROOT/build/knowledge/docs.duckdb" ]; then
    cp "$ROOT/build/knowledge/docs.duckdb" "$PROGRAM/Assistant/"
  else
    say "note: no documentation pack (build/knowledge/docs.duckdb; scripts/build-linux.sh docs makes it): answers are made without looking things up"
  fi
  if [ -x "$LLAMA_OUT/llama-server" ]; then
    cp "$LLAMA_OUT/llama-server" "$PROGRAM/llama-server"
    cp "$LLAMA_OUT/source.json" "$PROGRAM/llama-source.json"
  else
    say "note: no llama-server in $LLAMA_OUT (scripts/build-linux.sh llama): pass --llama-server"
  fi
  cp "$ROOT/build/engine/source.json" "$PROGRAM/engine-source.json"
  say "  -> $PROGRAM/duckdb-ask"
}
# ---- the interface in a terminal
DUX="$W/dux"
dux() {
  # Swift's own libraries are linked into the program (--static-swift-stdlib): the folder
  # runs where there is no Swift toolchain. What the program still asks the system for is
  # the C library, GNU's C++ library and libcurl (not libcurl with CURL_STATIC=1).
  say "build-linux: swift build -c release --product dux --static-swift-stdlib"
  swift_tool build -c release --product dux --static-swift-stdlib -j "$JOBS"
  local bin client demo; bin="$(swift_tool build -c release --show-bin-path)"
  [ -x "$bin/dux" ] || fail "swift build produced no dux"
  rm -rf "$DUX"; mkdir -p "$DUX/Assistant" "$DUX/Help" "$DUX/Licenses"
  cp "$bin/dux" "$DUX/dux"
  cp "$ROOT"/Resources/Help/*.md "$DUX/Help/"
  cp "$ROOT/Resources/Assistant/duckdb-cheatsheet.md" "$DUX/Assistant/"
  if [ -s "$ROOT/build/knowledge/docs.duckdb" ]; then
    cp "$ROOT/build/knowledge/docs.duckdb" "$DUX/Assistant/"
    cp "$ROOT/ThirdParty/duckdb-docs/NOTICE.md" "$DUX/Licenses/duckdb-docs-NOTICE.md"
  else
    say "note: no documentation pack (build/knowledge/docs.duckdb; scripts/build-linux.sh docs makes it): answers are made without looking things up"
  fi
  if [ -x "$LLAMA_OUT/llama-server" ]; then
    cp "$LLAMA_OUT/llama-server" "$DUX/llama-server"
    cp "$LLAMA_OUT/LICENSE" "$DUX/Licenses/llama.cpp-LICENSE.txt"
  else
    say "note: no llama-server in $LLAMA_OUT (scripts/build-linux.sh llama): the program has no Ask"
  fi
  client="$ROOT/build/duckdb/$VER/duckdb"
  if [ -x "$client" ]; then
    cp "$client" "$DUX/duckdb"
    # The sample of Ask's start page: made once, with the client.
    demo="$ROOT/build/demo/penguins"
    if [ ! -f "$demo/penguins.parquet" ] || [ ! -f "$demo/penguins_raw.parquet" ]; then
      DUCKDB="$client" "$ROOT/scripts/build-demo-data.sh" > "$W/demo.log" 2>&1 || say "note: the sample (scripts/build-demo-data.sh) could not be made: $(tail -1 "$W/demo.log")"
    fi
    if [ -f "$demo/penguins.parquet" ] && [ -f "$demo/penguins_raw.parquet" ]; then
      mkdir -p "$DUX/Demo/penguins"
      cp "$demo/penguins.parquet" "$demo/penguins_raw.parquet" "$DUX/Demo/penguins/"
      cp "$ROOT/ThirdParty/palmerpenguins/NOTICE.md" "$DUX/Licenses/palmerpenguins-NOTICE.md"
    fi
  else
    say "note: no command line client in build/duckdb/$VER (scripts/build-linux.sh cli): the program has no terminal mode and no sample"
  fi
  cp "$ROOT/LICENSE" "$DUX/Licenses/LICENSE.txt"
  cp "$ROOT/ThirdParty/duckdb/LICENSE.txt" "$DUX/Licenses/duckdb-LICENSE.txt"
  # What is linked in with the engine: OpenSSL, and httpfs, fts and libcurl when they were built here.
  cp "$ENGINE"/licenses/*.txt "$DUX/Licenses/"
  cp "$ROOT/ThirdParty/swiftterm/LICENSE" "$DUX/Licenses/swiftterm-LICENSE.txt"
  cp "$ROOT/ThirdParty/vega/vega-LICENSE.txt" "$ROOT/ThirdParty/vega/vega-lite-LICENSE.txt" "$ROOT/ThirdParty/vega/d3-LICENSES.txt" "$DUX/Licenses/"
  cp "$ROOT/build/engine/source.json" "$DUX/engine-source.json"
  say "  -> $DUX/dux"
}
# The documentation pack, as scripts/prepare-build.sh makes it on the Mac: of the pinned
# commit, written by the client of the engine's version (the pack is opened by that engine).
docs() {
  local commit pack="$ROOT/build/knowledge/docs.duckdb" home="$ROOT/build/knowledge/home" src="$ROOT/build/knowledge/duckdb-web"
  commit="$(pinned build-docs-pack.sh PINNED)"
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || fail "scripts/build-docs-pack.sh pins no commit"
  [ -x "$CLI" ] || fail "the documentation pack is written by the command line client: scripts/build-linux.sh cli"
  command -v git >/dev/null || fail "git not found: the documentation's sources are fetched with it"
  # The client runs with a home of its own inside build/: no ~/.duckdbrc is read, and the fts
  # extension it installs to write the index goes there.
  mkdir -p "$home"
  pack_says() { HOME="$home" "$CLI" -readonly -noheader -list -init /dev/null "$pack" -c "SELECT value FROM pack_info WHERE key = '$1'" 2>/dev/null || true; }
  if [ -s "$pack" ] && [ "$(pack_says duckdb_version)" = "$VER" ] && case "$(pack_says source)" in *"$commit"*) true ;; *) false ;; esac; then
    say "build-linux: the documentation pack of ${commit:0:12}, written by DuckDB $VER, is already in $pack"
    return
  fi
  if [ "$(git -c core.hooksPath=/dev/null -C "$src" rev-parse HEAD 2>/dev/null || true)" != "$commit" ]; then
    rm -rf "$src"; mkdir -p "$src"
    # One commit, and of it only the folder that is read (the repository is large; this is a few megabytes).
    git -c core.hooksPath=/dev/null -C "$src" init -q
    git -C "$src" remote add origin https://github.com/duckdb/duckdb-web.git
    git -C "$src" sparse-checkout set --cone docs/2.0
    git -c core.hooksPath=/dev/null -C "$src" fetch -q --depth 1 --filter=blob:none origin "$commit" ||
      fail "the documentation's sources could not be fetched at $commit"
    git -c core.hooksPath=/dev/null -c advice.detachedHead=false -C "$src" checkout -q FETCH_HEAD
  fi
  say "build-linux: the documentation pack of ${commit:0:12}"
  HOME="$home" DUCKDB_CLI="$CLI" DOCS_COMMIT="$commit" "$ROOT/scripts/build-docs-pack.sh" "$src" > "$W/docs.log" 2>&1 ||
    { tail -20 "$W/docs.log" >&2; fail "scripts/build-docs-pack.sh failed"; }
  [ -s "$pack" ] || fail "scripts/build-docs-pack.sh left no pack"
  say "  -> $pack"
}
# The folder of `dux` as one archive: what a release publishes. A release has every part,
# and a helper that runs on other machines than the one that built it.
package() {
  local version name part arch
  [ -x "$DUX/dux" ] || fail "there is no $DUX (scripts/build-linux.sh dux)"
  for part in duckdb llama-server engine-source.json Assistant/docs.duckdb Assistant/duckdb-cheatsheet.md Help/shortcuts.md \
              Demo/penguins/penguins.parquet Licenses/LICENSE.txt Licenses/llama.cpp-LICENSE.txt Licenses/duckdb-docs-NOTICE.md; do
    [ -s "$DUX/$part" ] || fail "$DUX has no $part: a release is made of toolchain, engine, llama, cli, docs and dux"
  done
  ! grep -q '"libcurl": "not included' "$DUX/engine-source.json" ||
    fail "the engine uses the system's libcurl: for a release, CURL_STATIC=1 scripts/build-linux.sh engine dux"
  grep -q -- '-DGGML_NATIVE=OFF' "$LLAMA_OUT/source.json" 2>/dev/null ||
    fail "llama-server was built for this machine's processor: for a release, LLAMA_PORTABLE=1 scripts/build-linux.sh llama dux"
  grep -q '"cuda": "off"' "$LLAMA_OUT/source.json" ||
    fail "llama-server was built with CUDA, which the release does not carry: LLAMA_CUDA=off LLAMA_PORTABLE=1 scripts/build-linux.sh llama dux"
  cmp -s "$LLAMA_OUT/llama-server" "$DUX/llama-server" || fail "$DUX/llama-server is not the one in $LLAMA_OUT (scripts/build-linux.sh dux)"
  version="$(HOME="$W" "$DUX/dux" --version | sed -n 's/^dux \([0-9][0-9.]*\)$/\1/p')"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "$DUX/dux --version does not say its version"
  case "$MACHINE" in x86_64) arch=x64 ;; *) arch=arm64 ;; esac
  name="dux-$version-linux-$arch.tar.gz"
  rm -rf "$W/dist"; mkdir -p "$W/dist"
  # Whoever builds it, the files belong to nobody in particular, and are in one order.
  tar -C "$W" --sort=name --owner=0 --group=0 --numeric-owner -czf "$W/dist/$name" dux
  say "  -> $W/dist/$name ($(sha256 "$W/dist/$name"))"
}
tests() {
  if [ -n "${TEST_FILTER:-}" ]; then swift_tool test -j "$JOBS" --filter "$TEST_FILTER"; else swift_tool test -j "$JOBS"; fi
}

[ $# -gt 0 ] || set -- all
for step in "$@"; do
  case "$step" in
    toolchain) toolchain ;;
    engine) engine ;;
    llama) llama ;;
    cli) cli ;;
    docs) docs ;;
    build) build ;;
    dux) dux ;;
    package) package ;;
    test) tests ;;
    all) toolchain; engine; llama; cli; build; dux ;;
    *) echo "usage: build-linux.sh [all|toolchain|engine|llama|cli|docs|build|dux|package|test]..." >&2; exit 2 ;;
  esac
done
