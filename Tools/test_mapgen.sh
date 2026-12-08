#!/usr/bin/env bash
# Unit tests for the map converter (Tools/mapgen). Downloads nothing and needs no map data.
# Runs with the standard library's unittest; numpy and shapely come from uv, nothing is installed.
#
#   Tools/test_mapgen.sh            all tests
#   Tools/test_mapgen.sh -k config  only tests whose name matches "config" (unittest -k)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
command -v uv >/dev/null || { echo "uv is needed (https://docs.astral.sh/uv/)" >&2; exit 1; }
cd "$ROOT/Tools"
exec uv run --quiet --with numpy --with shapely python -I -m unittest discover -s mapgen/tests -t . "$@"
