#!/usr/bin/env bash
# Checks that a built DuckDB.app has the parts that scripts/build-app.sh leaves out without
# failing when they are not in build/ (it only prints a note): the helper that runs the local
# model, the documentation pack the model looks things up in, and the sample data of the
# start page. A development build may go without them; a release must not, and on a machine
# that starts from an empty build/ (the CI runner) nothing else would notice.
#
#   check-bundle-parts.sh <DuckDB.app>
set -euo pipefail
APP="${1:?usage: check-bundle-parts.sh <DuckDB.app>}"
fail() { echo "error: $*" >&2; exit 1; }
R="$APP/Contents/Resources"
[ -x "$APP/Contents/Helpers/llama-server" ] || fail "the app has no llama-server (scripts/build-llama.sh): no local model, no Ask"
[ -s "$R/llama-source.json" ] || fail "the app does not say where its llama-server is from (llama-source.json)"
[ -s "$R/Assistant/duckdb-cheatsheet.md" ] || fail "the app has no cheat sheet for the model"
[ -s "$R/Assistant/docs.duckdb" ] || fail "the app has no documentation pack (scripts/build-docs-pack.sh)"
for file in penguins.parquet penguins_raw.parquet source.json; do
  [ -s "$R/Demo/penguins/$file" ] || fail "the app has no sample data (scripts/build-demo-data.sh): Demo/penguins/$file is missing"
done
for notice in llama.cpp-LICENSE.txt duckdb-docs-NOTICE.md palmerpenguins-NOTICE.md; do
  [ -s "$R/Licenses/$notice" ] || fail "Contents/Resources/Licenses/$notice is missing"
done
echo "bundle parts ok: llama-server ($(lipo -archs "$APP/Contents/Helpers/llama-server")), the documentation pack, the sample data"
