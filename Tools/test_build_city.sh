#!/usr/bin/env bash
# Tests for Tools/build_city.sh, Tools/build_chicago.sh and Tools/build_steps.sh: argument handling and the preflight.
# Nothing is downloaded or built. Every case uses --check-only with fake memory and disk values
# (GULLFIRE_FAKE_RAM_GB, GULLFIRE_FAKE_FREE_GB).
#
#   Tools/test_build_city.sh     exit 0 when every check passes, 1 otherwise
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/Tools/build_city.sh"
CHICAGO="$ROOT/Tools/build_chicago.sh"
RECIPES="$ROOT/Resources/Recipes/recipes.json"
PASS=0
FAIL=0

# run NAME WANT_EXIT RAM FREE PATTERN1 PATTERN2 ARGS...
# PATTERN1 and PATTERN2 are extended regular expressions the output must match; "" means none.
# TARGET selects the script (default: build_city.sh).
run() {
    local name="$1" want="$2" ram="$3" free="$4" pat1="$5" pat2="$6"
    shift 6
    local target="${TARGET:-$SCRIPT}"
    local out rc ok=1
    out="$(GULLFIRE_FAKE_RAM_GB="$ram" GULLFIRE_FAKE_FREE_GB="$free" bash "$target" "$@" 2>&1 < /dev/null)"
    rc=$?
    [ "$rc" -eq "$want" ] || ok=0
    if [ -n "$pat1" ] && ! printf '%s\n' "$out" | grep -Eq -- "$pat1"; then ok=0; fi
    if [ -n "$pat2" ] && ! printf '%s\n' "$out" | grep -Eq -- "$pat2"; then ok=0; fi
    if [ "$ok" -eq 1 ]; then
        PASS=$((PASS + 1))
        echo "ok    $name"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL  $name (exit $rc, wanted $want)"
        printf '%s\n' "$out" | sed 's/^/      | /'
    fi
}

# a) an unknown id exits 2 and lists the valid ids
run "unknown id exits 2 and lists the ids" 2 8 100 "valid ids:.*chicago" "" nosuchmap --check-only

# b) Chicago on an 8 GB Mac with 100 GB free passes
run "chicago, 8 GB and 100 GB free: passes" 0 8 100 "Check only" "" chicago --check-only

# c) Cook County on an 8 GB Mac is refused for memory, and nothing is downloaded
run "cookcounty, 8 GB: refused for memory" 3 8 100 "memory +[0-9.]+ GB : too low" "Nothing was downloaded" cookcounty --check-only

# d) Cook County with 48 GB of memory but 5 GB free is refused for disk
run "cookcounty, 48 GB and 5 GB free: refused for disk" 3 48 5 "free disk .*: too low" "Nothing was downloaded" cookcounty --check-only

# e) the same small Mac with --force passes the check, with a warning
run "cookcounty, 8 GB, --force --check-only: exits 0 with a warning" 0 8 100 "WARNING" "Check only" cookcounty --force --check-only

# f) every id in recipes.json is accepted by the id check
IDS="$(python3 -I -c 'import json, sys; print(" ".join(r["id"] for r in json.load(open(sys.argv[1]))["recipes"]))' "$RECIPES")"
if [ -z "$IDS" ]; then
    FAIL=$((FAIL + 1))
    echo "FAIL  recipes.json lists no ids"
fi
for id in $IDS; do
    run "recipe id '$id' is accepted" 0 48 100 "Check only" "" "$id" --check-only
done

# g) syntax of both scripts
for f in "$CHICAGO" "$SCRIPT"; do
    if bash -n "$f"; then
        PASS=$((PASS + 1)); echo "ok    bash -n $(basename "$f")"
    else
        FAIL=$((FAIL + 1)); echo "FAIL  bash -n $(basename "$f")"
    fi
done

# h) build_chicago.sh hands over to build_city.sh with the same options
TARGET="$CHICAGO" run "build_chicago.sh --check-only on 8 GB: passes" 0 8 100 "Check only" "" --check-only
TARGET="$CHICAGO" run "build_chicago.sh --check-only on 4 GB: refused" 3 4 100 "memory +[0-9.]+ GB : too low" "Nothing was downloaded" --check-only
TARGET="$CHICAGO" run "build_chicago.sh --dest with --check-only: passes" 0 8 100 "Check only" "" --dest /nonexistent/xyz --check-only

# i) --build-dir: the preflight names the folder it will build in; a missing value exits 2
BD="$(mktemp -d)"
run "--build-dir names the build folder" 0 8 100 "folder $BD" "Check only" chicago --build-dir "$BD" --check-only
run "--build-dir without a value exits 2" 2 8 100 "needs a folder" "" chicago --build-dir
rm -rf "$BD"

# j) --overture-release: a missing value exits 2; a release that is no longer published stops fetch_city.py
#    before it downloads anything, and says what --overture-release latest means (a fake catalogue, no network)
run "--overture-release without a value exits 2" 2 8 100 "needs latest or a release id" "" chicago --overture-release
FD="$(mktemp -d)"
OUT="$(GULLFIRE_OVERTURE_RELEASES="2026-09-23.0,2026-12-16.0" uv run --quiet --with numpy --with shapely Tools/fetch_city.py chicago --out "$FD" 2>&1)"; CODE=$?
if [ "$CODE" -eq 1 ] && echo "$OUT" | grep -q "2026-11-18.0 is no longer published" && echo "$OUT" | grep -q "Nothing was downloaded" \
   && echo "$OUT" | grep -q "latest builds from the newest release" && [ -z "$(find "$FD" -name '*.geojsonl' 2>/dev/null)" ]; then
    echo "ok   a release that is gone stops before downloading"; PASS=$((PASS+1))
else
    echo "FAIL a release that is gone stops before downloading (exit $CODE)"; echo "$OUT" | sed 's/^/     /'; FAIL=$((FAIL+1))
fi
OUT="$(GULLFIRE_OVERTURE_RELEASES="2026-09-23.0" uv run --quiet --with numpy --with shapely Tools/fetch_city.py chicago --out "$FD" --overture-release 2025-01-01.0 2>&1)"; CODE=$?
if [ "$CODE" -eq 1 ] && echo "$OUT" | grep -q "2025-01-01.0 is no longer published"; then
    echo "ok   a named release that is gone stops too"; PASS=$((PASS+1))
else
    echo "FAIL a named release that is gone stops too (exit $CODE)"; FAIL=$((FAIL+1))
fi
rm -rf "$FD"

# k) --labels: accepted with a valid id; --check-only downloads and builds nothing, with or without --yes
LB="$(mktemp -d)"
run "--labels --check-only with a valid id: passes" 0 8 100 "Labels only: Chicago" "Check only" chicago --labels --check-only --build-dir "$LB"
run "--labels --yes --check-only: passes" 0 8 100 "Check only" "" chicago --labels --yes --check-only --build-dir "$LB"

# l) --labels with an unknown id exits 2 and lists the valid ids
run "--labels with an unknown id exits 2" 2 8 100 "valid ids:.*chicago" "" nosuchmap --labels --check-only

# m) --labels with no kept raw data stops before any download, with or without --yes
run "--labels, no kept raw data, --yes: stops, nothing downloaded" 1 8 100 "no kept raw data" "Nothing was downloaded" chicago --labels --yes --build-dir "$LB"
run "--labels, no kept raw data, no --yes: stops, nothing downloaded" 1 8 100 "no kept raw data" "Nothing was downloaded" chicago --labels --build-dir "$LB"

# n) --labels with kept raw data but no division_area: the download is asked for, and without --yes
#    and without a terminal it is refused before anything is fetched
mkdir -p "$LB/Chicago/raw"
: > "$LB/Chicago/raw/segment.geojsonl"
: > "$LB/Chicago/raw/building.geojsonl.state"
run "--labels, division_area missing, no --yes, no terminal: refused" 1 8 100 "division_area" "Nothing was downloaded" chicago --labels --build-dir "$LB"
run "--labels --check-only reports the missing division_area" 0 8 100 "division_area +missing" "Check only" chicago --labels --check-only --build-dir "$LB"

# p) --labels with division_area present but the place points (division) missing: asked for, refused without a
#    terminal, nothing downloaded; the check reports the missing points
: > "$LB/Chicago/raw/division_area.geojsonl"
run "--labels, division points missing, no --yes, no terminal: refused" 1 8 100 "division +missing|Standard input is not a terminal" "Nothing was downloaded" chicago --labels --build-dir "$LB"
run "--labels --check-only reports the missing division points" 0 8 100 "division +missing" "Check only" chicago --labels --check-only --build-dir "$LB"
rm -rf "$LB"

# o) build_city.sh --help lists --labels
if bash "$SCRIPT" --help 2>&1 | grep -q -- "--labels"; then
    PASS=$((PASS + 1)); echo "ok    --help lists --labels"
else
    FAIL=$((FAIL + 1)); echo "FAIL  --help lists --labels"
fi

# p) --division-only fetches the division points beside division_area, and only what is missing. A fake overturemaps
#    on PATH writes an empty file and logs its arguments, so nothing is downloaded.
FK="$(mktemp -d)"; FB="$(mktemp -d)"
mkdir -p "$FK/Chicago/raw"
: > "$FK/Chicago/raw/building.geojsonl"
printf '{"last_release": "2026-11-18.0"}\n' > "$FK/Chicago/raw/building.geojsonl.state"
: > "$FK/Chicago/raw/division_area.geojsonl"
printf '#!/usr/bin/env bash\necho "$@" >> "$FB_LOG"\nout=""; prev=""\nfor a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done\n: > "$out"\n' > "$FB/overturemaps"
chmod +x "$FB/overturemaps"
OUT="$(PATH="$FB:$PATH" FB_LOG="$FB/log" GULLFIRE_OVERTURE_RELEASES="2026-11-18.0" uv run --quiet --with numpy --with shapely "$ROOT/Tools/fetch_city.py" chicago --out "$FK" --division-only 2>&1)"; CODE=$?
if [ "$CODE" -eq 0 ] && [ -f "$FK/Chicago/raw/division.geojsonl" ] && grep -q -- "--type=division -o" "$FB/log" \
   && [ "$(grep -c -- "--type=" "$FB/log")" -eq 1 ]; then
    echo "ok   --division-only fetches division beside a present division_area"; PASS=$((PASS+1))
else
    echo "FAIL --division-only fetches division beside a present division_area (exit $CODE)"; echo "$OUT" | sed 's/^/     /'
    [ -f "$FB/log" ] && sed 's/^/     log: /' "$FB/log"; FAIL=$((FAIL+1))
fi
# q) an interrupted download leaves no file under the final name: a fake overturemaps that writes its output and
#    then fails (no network); the layer must not look present, and no .partial file may remain
FK2="$(mktemp -d)"; FB2="$(mktemp -d)"
mkdir -p "$FK2/Chicago/raw"
: > "$FK2/Chicago/raw/building.geojsonl"
printf '{"last_release": "2026-11-18.0"}\n' > "$FK2/Chicago/raw/building.geojsonl.state"
printf '#!/usr/bin/env bash\nout=""; prev=""\nfor a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done\n: > "$out"\nexit 3\n' > "$FB2/overturemaps"
chmod +x "$FB2/overturemaps"
OUT="$(PATH="$FB2:$PATH" GULLFIRE_OVERTURE_RELEASES="2026-11-18.0" uv run --quiet --with numpy --with shapely "$ROOT/Tools/fetch_city.py" chicago --out "$FK2" --division-only 2>&1)"; CODE=$?
if [ "$CODE" -ne 0 ] && [ ! -e "$FK2/Chicago/raw/division.geojsonl" ] && [ ! -e "$FK2/Chicago/raw/division.geojsonl.partial" ]; then
    echo "ok   an interrupted download leaves neither the final file nor a partial"; PASS=$((PASS+1))
else
    echo "FAIL an interrupted download leaves neither the final file nor a partial (exit $CODE)"; echo "$OUT" | sed 's/^/     /'; FAIL=$((FAIL+1))
fi
rm -rf "$FK2" "$FB2"
rm -rf "$FK" "$FB"

# m) Tools/build_steps.sh (steps 2 to 8, shared with the map converter): argument handling and the raw/ checks.
#    These stop before any step runs, so nothing is built.
STEPS="$ROOT/Tools/build_steps.sh"
TARGET="$STEPS" run "build_steps: no folder exits 2 with the usage" 2 8 100 "build_steps.sh <city-dir>" ""
TARGET="$STEPS" run "build_steps: an unknown option exits 2" 2 8 100 "unknown option: --nope" "" --nope
TARGET="$STEPS" run "build_steps: two folders exit 2" 2 8 100 "only one city folder" "" a b
TARGET="$STEPS" run "build_steps: a missing folder exits 2" 2 8 100 "is not a folder" "" /nonexistent-gullfire
BS="$(mktemp -d)"
mkdir -p "$BS/raw"
TARGET="$STEPS" run "build_steps: no raw/source.json exits 1 and says how to make raw/" 1 8 100 "raw/source.json is missing" "convert_city.py" "$BS"
echo '{}' > "$BS/raw/source.json"
TARGET="$STEPS" run "build_steps: no river_chains.json exits 1" 1 8 100 "river_chains.json is missing" "" "$BS"
rm -rf "$BS"
# build_city.sh hands steps 2 to 8 to build_steps.sh, out of core for the wide maps.
if grep -q '"$ROOT/Tools/build_steps.sh" "$CITY_DIR" $(\[ "$OUT_OF_CORE" -eq 1 \] && echo --out-of-core)' "$SCRIPT"; then
    echo "ok    build_city.sh runs steps 2 to 8 through build_steps.sh"; PASS=$((PASS+1))
else
    echo "FAIL  build_city.sh runs steps 2 to 8 through build_steps.sh"; FAIL=$((FAIL+1))
fi

# r) nyc1976 is built by its own recipe (recipes.json "builder"): --labels does not apply; a build hands over to
#    Tools/build_nyc1976.py and does not run fetch_city.py. A fake uv on PATH logs its arguments and makes the package
#    folder, so nothing is downloaded or built.
run "nyc1976 --labels exits 2: the recipe writes its labels" 2 8 100 "does not apply" "" nyc1976 --labels --check-only
NB="$(mktemp -d)"; NF="$(mktemp -d)"
printf '#!/usr/bin/env bash\necho "$@" >> "$NF_LOG"\nout=""; prev=""\nfor a in "$@"; do [ "$prev" = "--out" ] && out="$a"; prev="$a"; done\nmkdir -p "$out/New York 1976/raw"; : > "$out/New York 1976/manifest.json"\n' > "$NF/uv"
chmod +x "$NF/uv"
OUT="$(PATH="$NF:$PATH" NF_LOG="$NF/log" GULLFIRE_FAKE_RAM_GB=48 GULLFIRE_FAKE_FREE_GB=100 bash "$SCRIPT" nyc1976 --yes --no-install --build-dir "$NB" 2>&1 < /dev/null)"; CODE=$?
if [ "$CODE" -eq 0 ] && grep -q -- "Tools/build_nyc1976.py --yes --out $NB" "$NF/log" && ! grep -q "fetch_city.py" "$NF/log" \
   && echo "$OUT" | grep -q "with its recipe"; then
    echo "ok   nyc1976 hands the build to its recipe, not fetch_city.py"; PASS=$((PASS+1))
else
    echo "FAIL nyc1976 hands the build to its recipe, not fetch_city.py (exit $CODE)"; echo "$OUT" | sed 's/^/     /'
    [ -f "$NF/log" ] && sed 's/^/     log: /' "$NF/log"; FAIL=$((FAIL+1))
fi
rm -rf "$NB" "$NF"
# s) the recipe's own --check-only reads the bundled recipe and fetches nothing (standard library only)
OUT="$(python3 -I "$ROOT/Tools/build_nyc1976.py" --check-only 2>&1)"; CODE=$?
if [ "$CODE" -eq 0 ] && echo "$OUT" | grep -q "20165 roster rows" && echo "$OUT" | grep -q "data.cityofnewyork.us"; then
    echo "ok   build_nyc1976.py --check-only reads the recipe"; PASS=$((PASS+1))
else
    echo "FAIL build_nyc1976.py --check-only reads the recipe (exit $CODE)"; echo "$OUT" | sed 's/^/     /'; FAIL=$((FAIL+1))
fi

echo ""
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
