#!/usr/bin/env bash
# Fills build/ of a clean checkout with everything scripts/build-app.sh puts into the app and
# the tests read, from public sources only, each one pinned, and checks what was downloaded
# against scripts/build-inputs.lock. What the workflow runs before it builds, and what makes a
# developer Mac's build the same as that one.
#
#   scripts/prepare-build.sh
#
# In this order; every step keeps what is there already and is right (so a second run takes
# seconds, and a folder that a cache restored is used when it is what is pinned):
#
#   1. DuckDB of the pinned version: the command line client and the engine's libraries
#      (downloads), httpfs with OpenSSL and full-text search (built from source), linked into
#      the one library the app loads                              scripts/fetch-duckdb.sh
#   2. llama-server, for both architectures, built from source    scripts/build-llama.sh
#   3. the documentation pack: the documentation's sources at the pinned commit (only the
#      folder that is read is fetched), cut into passages and indexed
#                                                                 scripts/build-docs-pack.sh
#   4. the sample data of the start page                          scripts/build-demo-data.sh
#   5. the reference of the chart tests (never in the app)        scripts/fetch-vega-reference.sh
#   6. the world map of the geometry panel, made from Natural Earth's archives with this
#      repository's own tool (which is built for it), and held against the sum pinned for
#      the file itself                                            scripts/build-map-data.sh
#   7. the check: every download the scripts recorded is in scripts/build-inputs.lock with
#      the checksum it had
#
# Needs the Command Line Tools (or Xcode), cmake, ninja and git; the network. Nothing is
# written outside build/, except what SwiftPM and the compilers keep in the user's caches.
# Steps 1 and 2 compile for some minutes each the first time.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
fail() { echo "prepare-build: $*" >&2; exit 1; }
step() { echo "prepare-build: $*" >&2; }
LOCK="scripts/build-inputs.lock"
[ -f "$LOCK" ] || fail "$LOCK not found"
for tool in cmake ninja git lipo; do
  command -v "$tool" >/dev/null || fail "$tool not found (cmake and ninja: brew install cmake ninja)"
done

VER="$(sed -n 's/^duckdb \([0-9][0-9.]*\)$/\1/p' "$LOCK")"
[[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "$LOCK has no line 'duckdb X.Y.Z'"
if [ -n "${DUCKDB_VERSION:-}" ] && [ "${DUCKDB_VERSION#v}" != "$VER" ]; then
  fail "DUCKDB_VERSION is $DUCKDB_VERSION, $LOCK pins $VER: this script builds what is pinned"
fi
export DUCKDB_VERSION="$VER"

step "1/7 DuckDB $VER (client, engine, httpfs, fts)"
DUCKDB_DIR="$(scripts/fetch-duckdb.sh | tail -1)"
CLI="$DUCKDB_DIR/duckdb"
[ -x "$CLI" ] || fail "scripts/fetch-duckdb.sh left no client"

step "2/7 llama-server"
LLAMA="build/llama/out/universal"
LLAMA_TAG="$(sed -n 's/^TAG=//p' scripts/build-llama.sh)"
llama_ready() {
  [ -x "$LLAMA/llama-server" ] && [ -s "$LLAMA/source.json" ] || return 1
  [ "$(/usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("tag",""))' "$LLAMA/source.json" 2>/dev/null)" = "$LLAMA_TAG" ] || return 1
  case " $(lipo -archs "$LLAMA/llama-server" 2>/dev/null) " in *" arm64 "*) ;; *) return 1 ;; esac
  case " $(lipo -archs "$LLAMA/llama-server" 2>/dev/null) " in *" x86_64 "*) ;; *) return 1 ;; esac
}
if llama_ready; then
  step "    llama.cpp $LLAMA_TAG is there, for both architectures"
else
  scripts/build-llama.sh both >/dev/null
  llama_ready || fail "scripts/build-llama.sh left no universal llama-server of llama.cpp $LLAMA_TAG"
fi

step "3/7 the documentation pack"
DOCS_COMMIT="$(sed -n 's/^PINNED=//p' scripts/build-docs-pack.sh)"
[[ "$DOCS_COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail "scripts/build-docs-pack.sh pins no commit"
PACK="build/knowledge/docs.duckdb"
# The client runs with a home of its own inside build/: no ~/.duckdbrc is read, and the fts
# extension it installs to write the index goes there.
PACK_HOME="$ROOT/build/knowledge/home"
mkdir -p "$PACK_HOME"
pack_says() { HOME="$PACK_HOME" "$CLI" -readonly -noheader -list -init /dev/null "$PACK" -c "SELECT value FROM pack_info WHERE key = '$1'" 2>/dev/null || true; }
if [ -s "$PACK" ] && [ "$(pack_says duckdb_version)" = "$VER" ] && case "$(pack_says source)" in *"$DOCS_COMMIT"*) true ;; *) false ;; esac; then
  step "    the pack of ${DOCS_COMMIT:0:12}, written by DuckDB $VER, is there"
else
  SRC="$ROOT/build/knowledge/duckdb-web"
  if [ "$(git -c core.hooksPath=/dev/null -C "$SRC" rev-parse HEAD 2>/dev/null || true)" != "$DOCS_COMMIT" ]; then
    rm -rf "$SRC"
    mkdir -p "$SRC"
    # One commit, and of it only the folder that is read (the repository is large; this is a few megabytes).
    git -c core.hooksPath=/dev/null -C "$SRC" init -q
    git -C "$SRC" remote add origin https://github.com/duckdb/duckdb-web.git
    git -C "$SRC" sparse-checkout set --cone docs/2.0
    git -c core.hooksPath=/dev/null -C "$SRC" fetch -q --depth 1 --filter=blob:none origin "$DOCS_COMMIT" ||
      fail "the documentation's sources could not be fetched at $DOCS_COMMIT"
    git -c core.hooksPath=/dev/null -c advice.detachedHead=false -C "$SRC" checkout -q FETCH_HEAD
  fi
  HOME="$PACK_HOME" DUCKDB_CLI="$CLI" scripts/build-docs-pack.sh "$SRC" >/dev/null
  [ -s "$PACK" ] || fail "scripts/build-docs-pack.sh left no pack"
fi

step "4/7 the sample data"
DEMO="build/demo/penguins"
if [ -s "$DEMO/penguins.parquet" ] && [ -s "$DEMO/penguins_raw.parquet" ] && [ -s "$DEMO/source.json" ]; then
  step "    is there"
else
  DUCKDB="$CLI" scripts/build-demo-data.sh >/dev/null
fi

step "5/7 the reference of the chart tests"
scripts/fetch-vega-reference.sh

step "6/7 the world map"
MAP="build/map"
# (The map that is there is the one of the pinned archives when its record names the sums that scripts/build-map-data.sh pins
# and the file has the sum pinned there for it, MAP_SUM.)
map_ready() {
  [ -s "$MAP/world.duxmap" ] && [ -s "$MAP/source.json" ] || return 1
  [ "$(shasum -a 256 "$MAP/world.duxmap" | cut -d' ' -f1)" = "$(sed -n 's/^MAP_SUM=//p' scripts/build-map-data.sh)" ] || return 1
  /usr/bin/python3 -I - "$MAP/source.json" scripts/build-map-data.sh <<'PY'
import json, re, sys
recorded = sorted(d["sha256"] for d in json.load(open(sys.argv[1], encoding="utf-8"))["sources"])
pinned = sorted(re.findall(r"^(?:cultural|physical) \S+ ([0-9a-f]{64})$", open(sys.argv[2], encoding="utf-8").read(), re.M))
sys.exit(0 if recorded and recorded == pinned else 1)
PY
}
if map_ready; then
  step "    is there, made from the pinned archives"
else
  scripts/build-map-data.sh >/dev/null
  map_ready || fail "scripts/build-map-data.sh left no map of the pinned archives"
fi

step "7/7 what was downloaded, against $LOCK"
/usr/bin/python3 -I - "$LOCK" "$DUCKDB_DIR" "$LLAMA/source.json" "$DEMO/source.json" "$MAP/source.json" <<'PY'
import json, os, re, sys
lock_path, duckdb_dir, llama, demo, world_map = sys.argv[1:6]
lock = {}
# What only the build for Windows fetches (scripts/build-windows.ps1) is pinned in the lock too and is not
# downloaded here: an entry whose comment above it names that script.
windows_only = set()
with open(lock_path, encoding="utf-8") as f:
    comment = ""
    for line in f:
        line = line.rstrip("\n")
        if line.startswith("#"):
            comment += line + "\n"
            continue
        m = re.match(r"^([0-9a-f]{64})  (https://\S+)$", line)
        if m:
            lock[m.group(2)] = m.group(1)
            if "scripts/build-windows.ps1" in comment:
                windows_only.add(m.group(2))
        else:
            comment = ""
def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)
seen = []   # (recorded in, url, sha256)
for name in ("source.json", "engine/source.json", "httpfs/httpfs-source.json", "fts/fts-source.json"):
    path = os.path.join(duckdb_dir, name)
    for d in load(path)["downloads"]:
        seen.append((name, d["url"], d["sha256"]))
l = load(llama)
seen.append(("llama-server's source.json", l["archive"], l["archiveSHA256"]))
for d in load(demo)["sources"]:
    seen.append(("the sample data's source.json", d["url"], d["sha256"]))
for d in load(world_map)["sources"]:
    seen.append(("the world map's source.json", d["url"], d["sha256"]))
bad = 0
for where, url, sha in seen:
    if url not in lock:
        print("prepare-build: NOT IN THE LOCK: %s (recorded in %s, sha256 %s)" % (url, where, sha), file=sys.stderr); bad += 1
    elif lock[url] != sha:
        print("prepare-build: CHECKSUM: %s is %s, the lock says %s (recorded in %s)" % (url, sha, lock[url], where), file=sys.stderr); bad += 1
unused = sorted(set(lock) - {url for _, url, _ in seen} - windows_only)
for url in unused:
    print("prepare-build: in the lock and not downloaded: %s" % url, file=sys.stderr); bad += 1
if bad:
    sys.exit(1)
print("prepare-build: %d downloads, each with the checksum of the lock" % len({u for _, u, _ in seen}), file=sys.stderr)
PY
step "build/ is ready: DuckDB $VER, llama.cpp $LLAMA_TAG, the documentation of ${DOCS_COMMIT:0:12}, the sample data, the world map"
