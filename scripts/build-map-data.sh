#!/usr/bin/env bash
# Builds the world map of the geometry panel: one file, build/map/world.duxmap (about 8 MB).
#
#   scripts/build-map-data.sh          prints the folder it filled, on stdout (last line)
#
# From where: seven themes of the Natural Earth 1:10m vector data, from the project's own
# download host; each archive is checked against the SHA-256 pinned below before anything
# reads it (31 MB in all). Natural Earth is in the public domain
# (ThirdParty/natural-earth/NOTICE.md has the terms, the versions and what is taken).
#
# With what: `dux-map-build` of this repository (Sources/MapBuild; $DUX_MAP_BUILD to use one
# that is built already), which reads the shapefiles itself. Each archive is unpacked into a
# folder of its own; nothing in it is run.
#
# Into: build/map/ (world.duxmap, NOTICE.md and source.json: the URLs, the sums of what they
# served and of what was made). scripts/build-app.sh copies the file to
# Contents/Resources/Map when it is there; without it the panel shows geometries on a
# graticule alone.
#
# The same archives give the same file, byte for byte, on a Mac and on Windows, where
# scripts/build-windows.ps1 (step `map`) makes it with the same program and reads its pins
# from here: the archives' sums, and MAP_SUM, the sum of the file itself. A map that is not
# that file is not taken. When the archives or the builder change, the file does: build it,
# look at it, and move MAP_SUM (and the archives' sums in scripts/build-inputs.lock).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE_URL="https://naciscdn.org/naturalearth/10m"
# theme folder, archive name, pinned sum
SOURCES="
cultural ne_10m_admin_0_countries ce1ac7036499a0edd641fbc093cd209a98f96a49d2eca8480aaacad35138a7f6
cultural ne_10m_admin_1_states_provinces efc59726337323058f9446210adc96673179cd344e053666ee3d28cb58ba2b05
cultural ne_10m_admin_1_states_provinces_lines 86acd56ce6c0e47f5fa79725591533b5766f26d6ed1437b086f2b8d4028fe456
cultural ne_10m_admin_2_counties ecd4881eb618ab623d522f25ab16efe7c984b35890586b5f5646df020d2ab2be
cultural ne_10m_populated_places_simple 2963ee08f7743f13f37d5243acd77a2f7a510e26a36c7e04b920f1b381f2b251
physical ne_10m_lakes 0803a06f9c3cb4671d89b68c48b142aad9366ba40f665245e12a913fbc61722a
physical ne_10m_rivers_lake_centerlines ded71b01870855ccfe19b51f2ec14c9bb48fae23c0e9f3c11974d426433b5c38
"
MAP_SUM=2026ad9772d5d9c85c9c64cd153b0412c1a6cd843bf0fe6362e7c7f29aef2177
INFO="Made from Natural Earth 1:10m vector data (public domain, naturalearthdata.com): countries, state and province lines, United States counties, lakes, rivers and populated places."
fail() { echo "build-map-data: $*" >&2; exit 1; }

OUT="$ROOT/build/map"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/duckdb-map-data.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/download" "$WORK/unpacked" "$WORK/home" "$WORK/out"

TOOL="${DUX_MAP_BUILD:-}"
if [ -z "$TOOL" ]; then
  (cd "$ROOT" && swift build -c release --product dux-map-build >&2)
  TOOL="$(cd "$ROOT" && swift build -c release --show-bin-path)/dux-map-build"
fi
[ -x "$TOOL" ] || fail "no dux-map-build at $TOOL"

sum() { shasum -a 256 "$1" | cut -d' ' -f1; }
SOURCES_JSON=""
while read -r theme name pinned; do
  [ -n "$theme" ] || continue
  url="$BASE_URL/$theme/$name.zip"
  curl --fail --silent --show-error --location --max-time 300 -o "$WORK/download/$name.zip" "$url"
  got="$(sum "$WORK/download/$name.zip")"
  [ "$got" = "$pinned" ] || fail "$name.zip is not the file that was pinned (SHA-256 $got, expected $pinned)"
  mkdir "$WORK/unpacked/$name"
  unzip -q "$WORK/download/$name.zip" -d "$WORK/unpacked/$name"
  SOURCES_JSON="$SOURCES_JSON${SOURCES_JSON:+,
    }{\"url\": \"$url\", \"sha256\": \"$pinned\", \"version\": \"$(tr -d '[:space:]' < "$WORK/unpacked/$name/$name.VERSION.txt" 2>/dev/null || true)\"}"
done <<< "$SOURCES"

HOME="$WORK/home" CFFIXED_USER_HOME="$WORK/home" "$TOOL" "$WORK/unpacked" "$WORK/out/world.duxmap" --info "$INFO" >&2
got="$(sum "$WORK/out/world.duxmap")"
[ "$got" = "$MAP_SUM" ] || fail "world.duxmap is not the file that was pinned (SHA-256 $got, expected $MAP_SUM): the builder or its input changed"
cp "$ROOT/ThirdParty/natural-earth/NOTICE.md" "$WORK/out/NOTICE.md"
cat > "$WORK/out/source.json" <<JSON
{
  "name": "natural-earth",
  "scale": "1:10m",
  "licence": "public domain",
  "sources": [
    $SOURCES_JSON
  ],
  "files": [
    {"name": "world.duxmap", "bytes": $(stat -f%z "$WORK/out/world.duxmap"), "sha256": "$(sum "$WORK/out/world.duxmap")"}
  ]
}
JSON

rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
mv "$WORK/out" "$OUT"
echo "$OUT"
