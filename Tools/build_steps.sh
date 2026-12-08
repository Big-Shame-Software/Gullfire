#!/usr/bin/env bash
# Build a city package from a city folder whose raw/ is already there: steps 2 to 8 of Tools/build_city.sh.
# Tools/build_city.sh runs this after its fetch step; Tools/convert_city.py --build runs it after converting.
#
#   Tools/build_steps.sh <city-dir> [--out-of-core] [--no-river-routes]
#
#   <city-dir>         the folder holding raw/ (with raw/source.json) and routes/river_chains.json
#   --out-of-core      pack out of core and cap the street-route generator at 8 GB (the wide maps)
#   --no-river-routes  skip the Scenic and River routes (steps 3 and 4). They are skipped anyway when the
#                      map has no river or canal lines. Without them the map still flies by hand and
#                      with endless flight.
#
# Steps:
#   2. pack the city package (gullfire-pack)
#   3. write the Scenic route (Tools/make_routes.py)
#   4. write the River route (gullfire-pack routes)
#   5. write the street routes for seeds 1 to 6 (Tools/make_street_routes.py; kept as data, the app does not fly them)
#   6. write the street graph (streets.json)
#   7. mark which of its streets can start a loop (gullfire-pack loops)
#   8. write the label data, map.bin and labels.json (gullfire-pack labels)
#
# Exit codes: 0 built, 1 a step failed, 2 usage.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_OF_CORE=0
RIVER_ROUTES=1
CITY_DIR=""
STEP="setup"

usage() {
    sed -n '2,/^# Exit codes/p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --out-of-core) OUT_OF_CORE=1; shift ;;
        --no-river-routes) RIVER_ROUTES=0; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)
            if [ -n "$CITY_DIR" ]; then echo "only one city folder can be given" >&2; usage >&2; exit 2; fi
            CITY_DIR="$1"; shift ;;
    esac
done
if [ -z "$CITY_DIR" ]; then usage >&2; exit 2; fi
if [ ! -d "$CITY_DIR" ]; then echo "$CITY_DIR is not a folder" >&2; exit 2; fi
CITY_DIR="$(cd "$CITY_DIR" && pwd)"
if [ ! -f "$CITY_DIR/raw/source.json" ]; then
    echo "$CITY_DIR/raw/source.json is missing, so there is nothing to build." >&2
    echo "Make raw/ first: Tools/build_city.sh <id> (Overture) or Tools/convert_city.py <config> (other sources)." >&2
    exit 1
fi
if [ ! -f "$CITY_DIR/routes/river_chains.json" ]; then
    echo "$CITY_DIR/routes/river_chains.json is missing; it is written with raw/ (by fetch_city.py or the converter)." >&2
    exit 1
fi
command -v uv >/dev/null || { echo "uv is needed (https://docs.astral.sh/uv/)" >&2; exit 1; }
command -v swift >/dev/null || { echo "swift is needed (Xcode 27)" >&2; exit 1; }
cd "$ROOT"

START=$SECONDS
fmt() { printf '%dm%02ds' $(( $1 / 60 )) $(( $1 % 60 )); }
trap 'echo "" >&2; echo "FAILED during: $STEP (after $(fmt $((SECONDS - START))))" >&2' ERR

run_step() {  # run_step "what it does" command...
    STEP="$1"; shift
    echo ""
    echo "==> $STEP"
    local t0=$SECONDS timing; timing="$(mktemp)"
    # /usr/bin/time -l reports the largest resident size of the step and everything it started.
    /usr/bin/time -l -o "$timing" "$@"
    local peak; peak="$(awk '/maximum resident set size/ { printf "%.1f", $1 / 1073741824 }' "$timing")"
    rm -f "$timing"
    echo "    done in $(fmt $((SECONDS - t0))), peak memory ${peak:-?} GB"
}

# The river chains decide steps 3 and 4: none means no river, so no Scenic or River route (both start from it).
HAS_CHAINS="$(python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); print(1 if d.get("path") or d.get("chains") else 0)' "$CITY_DIR/routes/river_chains.json")"

if [ "$OUT_OF_CORE" -eq 1 ]; then
    run_step "2/8 Pack the city package (out of core)" \
        env GULLFIRE_OUT_OF_CORE=1 swift run -c release gullfire-pack "$CITY_DIR"
else
    run_step "2/8 Pack the city package" \
        swift run -c release gullfire-pack "$CITY_DIR"
fi

if [ "$RIVER_ROUTES" -eq 1 ] && [ "$HAS_CHAINS" = "1" ]; then
    # Checked 2026-11-23 on the script's own output for all three wide maps: Scenic and River, flown for a whole
    # lap or more, pass the same gates as Chicago's (zero nudges, zero seconds outside, clearance above 50 m, bank 45 degrees at most).
    run_step "3/8 Write the Scenic route" \
        python3 Tools/make_routes.py "$CITY_DIR"
    run_step "4/8 Write the River route" \
        swift run -c release gullfire-pack routes "$CITY_DIR"
else
    if [ "$RIVER_ROUTES" -eq 0 ]; then why="--no-river-routes"; else why="the map has no river or canal lines"; fi
    echo ""
    echo "==> 3/8 and 4/8 skipped ($why): no Scenic or River route"
    # A route left from an earlier build of this folder would still show in the app, so it goes.
    rm -f "$CITY_DIR/routes/scenic.json" "$CITY_DIR/routes/river.json"
fi

# A seed that finds no loop writes nothing, so a street route from an earlier build of this folder would stay
# and still show in the app. They go first; every build then gives the same files as a build in a fresh folder.
rm -f "$CITY_DIR"/routes/street-*.json

if [ "$OUT_OF_CORE" -eq 1 ]; then
    # Seeds 1 to 6 finish under the guard on ChicagoCity and Cook County (peak 5.6 GB, 2026-11-23).
    run_step "5/8 Write the street routes, seeds 1 to 6 (memory guard 8 GB)" \
        uv run --with numpy --with shapely Tools/make_street_routes.py "$CITY_DIR" --seeds 1 2 3 4 5 6 --max-gb 8
else
    run_step "5/8 Write the street routes, seeds 1 to 6" \
        uv run --with numpy --with shapely Tools/make_street_routes.py "$CITY_DIR" --seeds 1 2 3 4 5 6
fi

# Steps 6 and 7 on the wide maps give the same street graph and loop marks the soaks used (2026-11-23).
run_step "6/8 Write the street graph" \
    uv run --with numpy --with shapely Tools/make_street_graph.py "$CITY_DIR"

run_step "7/8 Mark the streets that can start a loop" \
    swift run -c release gullfire-pack loops "$CITY_DIR"

run_step "8/8 Write the label data (map.bin and labels.json)" \
    swift run -c release gullfire-pack labels "$CITY_DIR"

echo ""
echo "Steps 2 to 8 done in $(fmt $((SECONDS - START)))."
