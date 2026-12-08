#!/usr/bin/env python3
"""Prepare a city package's raw inputs.

Usage:  uv run --with overturemaps --with numpy --with shapely Tools/fetch_city.py chicago [--out DIR] [--overture-release latest|ID] [--division-only]

The data comes from one Overture release, named once in Resources/Recipes/recipes.json (the release
the maps were tested on). --overture-release ID uses another; "latest" uses the newest, which has not
been tested with Gullfire. If the release is no longer published, it stops before downloading anything.

Downloads four Overture Maps layers and the division_area and division layers (neighbourhood and place
names, and the place points that say which are suburbs) for the city's bounding box (each skipped when already present), clips water to the box, derives the river centreline
chains and writes raw/source.json. The maps it knows are the Tools/city-configs/<id>.json configs whose source
adapter is "overture". The app never runs this; it is a preparation step.
Output lives in Cities/<city>/ which is git-ignored.

--division-only downloads just raw/division_area.geojsonl and raw/division.geojsonl into a map's existing raw/ (for
Tools/build_city.sh <id> --labels). It clips nothing and rewrites nothing else.
"""
import datetime
import json
import os
import subprocess
import sys

# The raw/ helpers are shared with the map converter (Tools/mapgen). The path is added by hand so this also runs
# under python -I, which leaves the script's folder off sys.path.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mapgen.cityconfig import ConfigError, by_adapter  # noqa: E402
from mapgen.rawdir import (attribution, clip_water, derive_river, local_frame,  # noqa: E402
                           scan_licences, write_source)

LAYERS = ["building", "building_part", "water", "segment"]
DIVISION = "division_area"  # neighbourhood and area names; raw/division_area.geojsonl, same release and box as LAYERS
DIVISION_POINTS = "division"  # place points (city, town, village); raw/division.geojsonl, the suburb names (1.4)
DIVISION_LAYERS = [DIVISION, DIVISION_POINTS]
DIVISION_POINTS_PAD = 0.1  # degrees added round the box for the place points only (about 8 to 11 km here)
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
RECIPES = os.path.join(ROOT, "Resources", "Recipes", "recipes.json")


def pinned_release():
    """The release the maps were tested on: the one name in recipes.json."""
    with open(RECIPES, encoding="utf-8") as fh:
        return json.load(fh)["overtureRelease"]


def available_releases():
    """The releases Overture still publishes. GULLFIRE_OVERTURE_RELEASES (comma separated) replaces the
    catalogue, so the tests need no network."""
    fake = os.environ.get("GULLFIRE_OVERTURE_RELEASES")
    if fake is not None:
        return [r for r in fake.split(",") if r], (fake.split(",")[-1] if fake else "")
    from overturemaps.core import get_available_releases
    return get_available_releases()


def resolve_release(requested):
    """Return the release id to download, or None (after printing why) when it is not published."""
    releases, newest = available_releases()
    if requested == "latest":
        return newest
    if requested in releases:
        return requested
    print(f"Overture release {requested} is no longer published (published now: {', '.join(releases)}).\n"
          "Nothing was downloaded.\n"
          "--overture-release latest builds from the newest release instead. It has not been tested with Gullfire:\n"
          "its data differs, so the map, its routes and its street counts may differ too.", file=sys.stderr)
    return None


def download(city, layer, raw_dir, release):
    out = os.path.join(raw_dir, f"{layer}.geojsonl")
    if os.path.exists(out):
        return out
    minx, miny, maxx, maxy = city["bbox"]
    if layer == DIVISION_POINTS:
        # A town's place point can lie outside the map's box while its area reaches inside (Evanston and Skokie are just
        # north of ChicagoCity's box, Orland Park just south; the farthest seen was 0.067 degrees out). Fetch the points
        # from a box DIVISION_POINTS_PAD degrees larger. The label step still keeps only places whose area is in the box.
        minx, miny, maxx, maxy = minx - DIVISION_POINTS_PAD, miny - DIVISION_POINTS_PAD, maxx + DIVISION_POINTS_PAD, maxy + DIVISION_POINTS_PAD
    # Written under a .partial name and renamed only when the download succeeds, so an interrupted download never
    # looks present (the existence checks above would otherwise skip it next time).
    partial = out + ".partial"
    cmd = [
        "overturemaps", "download",
        f"--bbox={minx},{miny},{maxx},{maxy}",
        "-f", "geojsonseq",
        f"--type={layer}",
        "-o", partial,
        "-r", release,
    ]
    print("downloading", layer, flush=True)
    try:
        subprocess.run(cmd, check=True)
        os.replace(partial, out)
        # overturemaps names its state file after the -o path (seen: "State saved to division.geojsonl.state"), and
        # release_from_state reads <layer>.geojsonl.state, so the state file follows the rename.
        if os.path.exists(partial + ".state"):
            os.replace(partial + ".state", out + ".state")
    except BaseException:
        for leftover in (partial, partial + ".state"):
            if os.path.exists(leftover):
                os.remove(leftover)
        raise
    return out


def release_from_state(raw_dir):
    """Read the Overture release name from the .state file written by the download."""
    state = os.path.join(raw_dir, "building.geojsonl.state")
    with open(state) as fh:
        return json.load(fh)["last_release"]


def release_mismatch(raw_dir, release, wanted):
    print(f"{raw_dir} holds Overture release {release}, not {wanted}. Delete that folder to fetch {wanted}, "
          f"or pass --overture-release {release}.", file=sys.stderr)
    return 1


def fetch_division_only(city, raw_dir, requested):
    """--division-only: download division_area and division into a map's kept raw/, with no clipping and no source.json."""
    if not (os.path.exists(os.path.join(raw_dir, "building.geojsonl"))
            and os.path.exists(os.path.join(raw_dir, "building.geojsonl.state"))):
        print(f"{raw_dir} has no kept raw data, so there is nothing to add the division layer to.\n"
              "Nothing was downloaded. Build the map first: Tools/build_city.sh " + city["name"].lower(), file=sys.stderr)
        return 1
    missing = [l for l in DIVISION_LAYERS if not os.path.exists(os.path.join(raw_dir, f"{l}.geojsonl"))]
    if not missing:
        print(f"{' and '.join(l + '.geojsonl' for l in DIVISION_LAYERS)} are already in {raw_dir}. Nothing was downloaded.")
        return 0
    wanted = resolve_release(requested)
    if wanted is None:
        return 1
    release = release_from_state(raw_dir)
    if release != wanted:
        return release_mismatch(raw_dir, release, wanted)
    for layer in missing:
        download(city, layer, raw_dir, wanted)
        print("wrote", os.path.join(raw_dir, f"{layer}.geojsonl"), flush=True)
    return 0


def main(argv):
    # fetch_city.py <id> [--out DIR]: DIR holds the city folders; the default is Cities/ in this project.
    out_root = os.path.join(ROOT, "Cities")
    requested = pinned_release()
    args = list(argv[1:])
    rest = []
    division_only = False
    while args:
        a = args.pop(0)
        if a == "--division-only":
            division_only = True
        elif a in ("--out", "--overture-release") and args:
            v = args.pop(0)
            if a == "--out":
                out_root = os.path.abspath(v)
            else:
                requested = v
        else:
            rest.append(a)
    try:
        cities = by_adapter("overture")
    except ConfigError as e:
        print(f"bad city config: {e}", file=sys.stderr)
        return 2
    if len(rest) != 1 or rest[0] not in cities:
        print("usage: fetch_city.py <" + "|".join(cities) + "> [--out DIR] [--overture-release latest|ID] [--division-only]", file=sys.stderr)
        return 2
    argv = [argv[0], rest[0]]
    city = cities[argv[1]]
    city_dir = os.path.join(out_root, city["name"])
    raw_dir = os.path.join(city_dir, "raw")
    if division_only:
        return fetch_division_only(city, raw_dir, requested)
    os.makedirs(raw_dir, exist_ok=True)
    to_local = local_frame(city["origin"])

    missing = [l for l in LAYERS + DIVISION_LAYERS if not os.path.exists(os.path.join(raw_dir, f"{l}.geojsonl"))]
    if missing:
        wanted = resolve_release(requested)
        if wanted is None:
            return 1
        # Check the kept release before any download, so a division file is never fetched at a release the rest of raw/ does not match.
        if os.path.exists(os.path.join(raw_dir, "building.geojsonl.state")):
            kept = release_from_state(raw_dir)
            if kept != wanted:
                return release_mismatch(raw_dir, kept, wanted)
        for layer in missing:
            download(city, layer, raw_dir, wanted)
    else:
        wanted = None
    release = release_from_state(raw_dir)
    if wanted is None:
        wanted = release if requested == "latest" else requested
    if release != wanted:
        return release_mismatch(raw_dir, release, wanted)
    clip_water(city, raw_dir, to_local)
    chains = derive_river(city, raw_dir, to_local, city_dir)

    minx, miny, maxx, maxy = city["bbox"]
    licences = scan_licences(raw_dir)
    source = {
        "city": city["name"],
        "bbox": {"minLon": minx, "minLat": miny, "maxLon": maxx, "maxLat": maxy},
        "origin": {"lon": city["origin"][0], "lat": city["origin"][1]},
        "overtureRelease": release,
        "overtureRequested": requested,
        "generatedUtc": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
        "layers": LAYERS,
        "attribution": attribution(licences),
        "licences": licences,
        "riverChains": chains,
    }
    if "landmarkMinHeight" in city:          # D-0055: the map's own landmark height, read by gullfire-pack
        source["landmarkMinHeight"] = city["landmarkMinHeight"]
    write_source(raw_dir, source)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
