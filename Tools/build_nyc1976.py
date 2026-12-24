#!/usr/bin/env python3
"""Build the NYC 1976 map on your own Mac: lower and midtown Manhattan as it stood in late 1976, approximately.

    uv run --with overturemaps --with numpy --with shapely python -I Tools/build_nyc1976.py [--yes]
    uv run --with numpy --with shapely python -I Tools/build_nyc1976.py --from <folder>
    Tools/build_city.sh nyc1976            (the same, through the usual map command)

No map data comes with Gullfire. The recipe fetches today's data from its publishers (NYC Open Data's building
footprints, the City's historical footprints, Overture's roads and water) and rebuilds the map from the reviewed
choices in Tools/recipes/nyc1976/: which buildings stood in 1976 (roster.tsv), the corrections to them
(corrections.json), a handful of hand-made outlines (geometry/handmade.geojson), the reviewed building parts
(geometry/parts.geojson, optional) and the land the map is cut to (land_mask.geojson). See Tools/recipes/nyc1976/README.md.

  --from DIR      build from inputs already on disk instead of fetching: DIR/buildings.geojson,
                  DIR/historical/historical_footprints.geojson, DIR/segment.geojsonl, DIR/water.geojsonl
  --out DIR       where the map is built (default Cities/NewYork1976/build in this project)
  --yes           fetch without asking first
  --check-only    read the recipe and say what a run would fetch; fetch and build nothing
  --keep-inputs   keep the fetched inputs after a good build (in <out>/<folder>.run-<time>/inputs), for --from;
                  without it, a good build removes its run folder; a failed one always keeps it

Steps: inputs (fetch or --from) -> resolve the roster -> apply the corrections -> drop far-bank water ->
convert (with the land mask) -> trim the Hudson line -> build steps 2 to 8 -> validate -> acceptance ->
drift report and receipt. The package is moved to <out>/<folder> only when it passes; an earlier good build is kept
as <folder>.previous. Nothing is installed: the last lines say how to copy it for the app.

Exit codes: 0 built and accepted (or --check-only), 1 a step failed or the result was not accepted,
2 usage, 4 a roster or correction target can't be found in either City layer (nothing was built).
"""
import copy
import datetime
import hashlib
import json
import math
import os
import shutil
import subprocess
import sys
import time
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RECIPE_DIR = os.path.join(ROOT, "Tools", "recipes", "nyc1976")
FT = 0.3048
CURRENT_DATASET = "NYC OTI Building Footprints"
HISTORIC_DATASET = "NYC OTI Historic Building Footprints"
INPUTS = {"current": "buildings.geojson", "historical": os.path.join("historical", "historical_footprints.geojson"),
          "segment": "segment.geojsonl", "water": "water.geojsonl"}
WATER_POLY = ("lake", "river", "water", "canal")


class Unresolved(Exception):
    """Roster or correction targets that can't be found in either City layer."""


def load_json(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for block in iter(lambda: fh.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def blank(name):
    return name.strip() if isinstance(name, str) and name.strip() else None


def number(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


# --- the roster: one place for its format, so the fingerprint can change cheaply ----------------------------------
# roster.tsv: one building per line, tab separated: layer, key, output id ("=" for the key), fingerprint ("-" for none).
# layer "current": key is the City's doitt_id. layer "historical": key is the historical layer's OBJECTID.

# The fingerprint: the footprint's centroid and area, "lon,lat,area" (6 decimals, square metres to
# 0.1). A row matches when its id is the same and its centroid is within FP_DISTANCE_M and its area within FP_AREA_SHARE,
# so a City vertex edit doesn't stop the build but a different building under the same id does. "-" means unchecked.
FP_DISTANCE_M = 2.0
FP_AREA_SHARE = 0.02


def _centroid_area(geometry):
    from shapely.geometry import shape
    g = shape(geometry)
    c = g.centroid
    kx, ky = math.cos(math.radians(c.y)) * 111320.0, 110574.0
    return c.x, c.y, g.area * kx * ky


def fingerprint(geometry):
    """The identity check written into the roster for a footprint."""
    lon, lat, area = _centroid_area(geometry)
    return f"{lon:.6f},{lat:.6f},{area:.1f}"


def fingerprint_matches(expected, geometry):
    if expected == "-":
        return True
    lon0, lat0, area0 = (float(v) for v in expected.split(","))
    lon, lat, area = _centroid_area(geometry)
    dist = math.hypot((lon - lon0) * math.cos(math.radians(lat0)) * 111320.0, (lat - lat0) * 110574.0)
    return dist <= FP_DISTANCE_M and abs(area - area0) <= FP_AREA_SHARE * area0 + 0.05


def read_roster(path):
    rows = []
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            line = line.rstrip("\r\n")
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) != 4 or parts[0] not in ("current", "historical") or not _fingerprint_text(parts[3]):
                raise SystemExit(f"{path}:{n}: expected layer, key, output id, fingerprint")
            layer, key, out, fp = parts
            rows.append((layer, key, key if out == "=" else out, fp))
    return rows


def _fingerprint_text(fp):
    if fp == "-":
        return True
    try:
        return len([float(v) for v in fp.split(",")]) == 3
    except ValueError:
        return False


def write_roster(rows, path):
    """rows: (layer, key, output id, geometry). Writes roster.tsv with this recipe's fingerprint."""
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("# NYC 1976 roster: layer\tkey\toutput id\tfingerprint (Tools/build_nyc1976.py, read_roster)\n")
        for layer, key, out, geometry in rows:
            fh.write(f"{layer}\t{key}\t{'=' if out == key else out}\t{fingerprint(geometry)}\n")


# --- inputs --------------------------------------------------------------------------------------------------------

def read_inputs(folder):
    """The four input files of a run, read into memory (about 60 MB for the City layers; the Overture layers are
    streamed later by the converter)."""
    paths = {k: os.path.join(folder, v) for k, v in INPUTS.items()}
    missing = [p for p in paths.values() if not os.path.isfile(p)]
    if missing:
        raise SystemExit("missing input files:\n  " + "\n  ".join(missing))
    current = load_json(paths["current"])["features"]
    historical = load_json(paths["historical"])["features"]
    return paths, current, historical


def count_lines(path):
    with open(path, encoding="utf-8") as fh:
        return sum(1 for line in fh if line.strip())


def describe_inputs(paths, current, historical, dates):
    """What this run was built from, in the lock's shape."""
    out = {}
    for key, path in paths.items():
        rows = len(current) if key == "current" else len(historical) if key == "historical" else count_lines(path)
        entry = {"file": INPUTS[key], "rows": rows, "sha256": sha256(path)}
        if dates.get(key):
            entry["date" if key in ("current", "historical") else "release"] = dates[key]
        out[key] = entry
    return out


# --- resolve and correct -------------------------------------------------------------------------------------------

def index_layers(current, historical):
    cur = {}
    for f in current:
        cur.setdefault(str(f["properties"].get("doitt_id")), []).append(f)
    by_object, by_doitt = {}, {}
    for f in historical:
        p = f["properties"]
        by_object.setdefault(str(p.get("OBJECTID")), []).append(f)
        if p.get("DOITT_ID") not in (None, 0, "0", ""):
            by_doitt.setdefault(str(p["DOITT_ID"]), []).append(f)
    return cur, by_object, by_doitt


def from_current(f, out_id):
    p = f["properties"]
    h = number(p.get("height_roof"))
    props = {"doitt_id": out_id, "name": blank(p.get("name")), "height": h * FT if h is not None else None,
             "construction_year": p.get("construction_year"), "bin": p.get("bin")}
    return {"type": "Feature", "properties": props, "geometry": f["geometry"]}


def from_historical(f, out_id):
    p = f["properties"]
    h = number(p.get("HEIGHT_ROOF"))
    props = {"doitt_id": out_id, "name": blank(p.get("NAME")), "height": h * FT if h is not None else None,
             "construction_year": p.get("CONSTRUCTION_YEAR") or None, "demolition_year": p.get("DEMOLITION_YEAR"),
             "archive_objectid": p.get("OBJECTID"), "archive_doitt_id": p.get("DOITT_ID"),
             "sources": [{"dataset": HISTORIC_DATASET}]}
    return {"type": "Feature", "properties": props, "geometry": f["geometry"]}


def resolve(roster, current, historical):
    """The roster's buildings from this run's City layers. Returns (features by output id, moves). A row is looked up in
    its own layer first and then, by the same DOITT id, in the other one; its fingerprint must match. Raises Unresolved
    with every row that fails."""
    cur, by_object, by_doitt = index_layers(current, historical)
    found, moves, bad = {}, [], []
    for layer, key, out_id, fp in roster:
        tried = []
        if layer == "current":
            tried.append(("current", cur.get(key, []), from_current))
            tried.append(("historical", by_doitt.get(key, []), from_historical))
        else:
            tried.append(("historical", by_object.get(key, []), from_historical))
            if out_id.isdigit() and out_id != key:      # the output id is the row's DOITT id (an OBJECTID can change)
                tried.append(("historical", by_doitt.get(out_id, []), from_historical))
                tried.append(("current", cur.get(out_id, []), from_current))
        result, why = None, []
        for where, hits, make in tried:
            if len(hits) > 1:
                why.append(f"{where}: {len(hits)} rows")
                continue
            if not hits:
                why.append(f"{where}: absent")
                continue
            if not fingerprint_matches(fp, hits[0]["geometry"]):
                why.append(f"{where}: different footprint")
                continue
            result = make(hits[0], out_id)
            if where != layer:
                moves.append({"id": out_id, "from": layer, "to": where})
            break
        if result is None:
            bad.append({"layer": layer, "key": key, "id": out_id, "why": "; ".join(why)})
        elif out_id in found:
            bad.append({"layer": layer, "key": key, "id": out_id, "why": "a second roster row with this output id"})
        else:
            found[out_id] = result
    if bad:
        raise Unresolved(bad)
    return found, moves


def apply_corrections(buildings, corrections, handmade):
    """Apply corrections.json to the resolved buildings in place. Returns the counts by operation."""
    assets = {f["id"]: f for f in handmade["features"]}
    counts = {"update": 0, "add": 0, "remove": 0}
    bad = []
    for cid, e in corrections["entries"].items():
        op = e["operation"]
        if op == "remove":
            if cid in buildings:
                bad.append({"id": cid, "why": "a removal that the roster still includes"})
            counts["remove"] += 1
            continue
        if op == "add":
            asset = assets.get(e["geometry"]["id"])
            if asset is None or cid in buildings:
                bad.append({"id": cid, "why": "add: no such asset, or the id is already used"})
                continue
            props = dict(asset["properties"])
            props.pop("id", None)
            buildings[cid] = {"type": "Feature", "properties": props, "geometry": asset["geometry"]}
        elif op == "update":
            if cid not in buildings:
                bad.append({"id": cid, "why": "update: not in the resolved roster"})
                continue
            if "geometry" in e:
                asset = assets.get(e["geometry"]["id"])
                if asset is None:
                    bad.append({"id": cid, "why": "update: no such asset"})
                    continue
                buildings[cid]["geometry"] = asset["geometry"]
        else:
            bad.append({"id": cid, "why": f"unknown operation {op!r}"})
            continue
        values = e.get("values", {})
        unknown = sorted(set(values) - {"height_m", "name"})
        if unknown:
            bad.append({"id": cid, "why": f"unknown values {', '.join(unknown)}"})
            continue
        target = e.get("target") or {}
        props = buildings[cid]["properties"]
        if target.get("layer") == "historical" and "objectid" in target and props.get("archive_objectid") is not None \
                and str(props["archive_objectid"]) != str(target["objectid"]):
            bad.append({"id": cid, "why": f"update: resolved to OBJECTID {props['archive_objectid']}, "
                                          f"the correction was made for {target['objectid']}"})
            continue
        if "height_m" in values:
            props["height"] = values["height_m"]
        if "name" in values:
            props["name"] = values["name"]
        counts[op] += 1
    if bad:
        raise Unresolved(bad)
    return counts


PARTS_ASSET = "geometry/parts.geojson"
PART_GEOMETRIES = ("Polygon", "MultiPolygon")
EMPTY_PARTS = {"type": "FeatureCollection", "features": []}


def _real(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def _part_problems(pid, key, f):
    """Why one asset part can't be used under the correction `key`; an empty list when it is fine."""
    why = []
    p = f.get("properties") if isinstance(f.get("properties"), dict) else {}
    if not pid.startswith(f"{key}:part:") or not pid[len(key) + 6:].strip():
        why.append(f"the id must look like {key}:part:<name>")
    if p.get("parent") != key:
        why.append(f"parent is {p.get('parent')!r}, not {key!r}")
    lo, hi = p.get("min_height"), p.get("height")
    if not (_real(lo) and _real(hi) and 0 <= lo < hi <= 1000):
        why.append(f"min_height {lo!r} and height {hi!r} must be numbers with 0 <= min_height < height <= 1000")
    sources = p.get("sources")
    if not (isinstance(sources, list) and sources and all(
            isinstance(s, dict) and all(isinstance(s.get(k), str) and s[k] for k in ("dataset", "license"))
            for s in sources)):
        why.append("sources must be a non-empty list of items with a dataset and a license")
    geometry = f.get("geometry")
    if not (isinstance(geometry, dict) and geometry.get("type") in PART_GEOMETRIES):
        why.append("the geometry must be a Polygon or MultiPolygon")
    return why


def apply_parts(buildings, corrections, parts_asset):
    """Turn the reviewed parts of the `update` entries into building_part features. Returns them (entries in key
    order, parts in the listed order) and sets has_parts on their parents, but only when nothing is wrong: every
    problem is collected and raised as Unresolved before anything changes."""
    bad, assets, listed = [], {}, {}
    features = parts_asset.get("features") if isinstance(parts_asset, dict) else None
    if not isinstance(features, list):
        bad.append({"id": PARTS_ASSET, "why": "parts asset: not a FeatureCollection with a features list"})
        features = []
    for f in features:
        if not isinstance(f, dict):
            bad.append({"id": repr(f)[:40], "why": "parts asset: an entry that is not a feature"})
            continue
        fid = f.get("id")
        if not isinstance(fid, str):
            bad.append({"id": str(fid), "why": "parts asset: a part without a string id"})
            continue
        if fid in assets:
            bad.append({"id": fid, "why": "parts asset: the id is used twice"})
        assets[fid] = f
    plan = []                                   # (key, [part ids])
    for key in sorted(corrections["entries"]):
        e = corrections["entries"][key]
        if "parts" not in e:
            continue
        spec = e["parts"]
        if isinstance(spec, dict) and isinstance(spec.get("ids"), list):
            for pid in spec["ids"]:
                if isinstance(pid, str):
                    listed.setdefault(pid, key)     # refused below, but not an orphan as well
        if e["operation"] != "update":
            bad.append({"id": key, "why": f"parts: only an update may have parts, not {e['operation']!r}"})
            continue
        ids = spec.get("ids") if isinstance(spec, dict) else None
        if not (isinstance(spec, dict) and spec.get("asset") == PARTS_ASSET and isinstance(ids, list) and ids
                and all(isinstance(i, str) for i in ids)):
            bad.append({"id": key, "why": f"parts: needs asset {PARTS_ASSET!r} and a non-empty list of id strings"})
            continue
        if len(set(ids)) != len(ids):
            bad.append({"id": key, "why": "parts: an id is listed twice"})
        for pid in ids:
            if pid in listed and listed[pid] != key:
                bad.append({"id": pid, "why": f"parts: listed by both {listed[pid]} and {key}"})
            listed.setdefault(pid, key)
        if key not in buildings:                # apply_corrections reports that
            continue
        for pid in dict.fromkeys(ids):
            if pid not in assets:
                bad.append({"id": pid, "why": "parts: not in the parts asset"})
                continue
            bad += [{"id": pid, "why": f"parts: {w}"} for w in _part_problems(pid, key, assets[pid])]
        plan.append((key, ids))
    bad += [{"id": pid, "why": "parts asset: a part no correction lists"} for pid in assets if pid not in listed]
    if bad:
        raise Unresolved(bad)
    out = []
    for key, ids in plan:
        parent = buildings[key]["properties"]["doitt_id"]
        for pid in ids:
            f = assets[pid]
            props = copy.deepcopy(f["properties"])
            props.pop("parent", None)
            props["building_id"] = parent
            out.append({"type": "Feature", "id": pid, "properties": props, "geometry": copy.deepcopy(f["geometry"])})
        buildings[key]["properties"]["has_parts"] = True
    return out


def water_filter(src, dst, mask_path):
    """Copy the water layer, leaving out polygons wholly outside the mask's land and water (the far-bank docks)."""
    from shapely.geometry import shape
    from shapely.ops import unary_union
    area = unary_union([shape(f["geometry"]) for f in load_json(mask_path)["features"]]).buffer(-1e-6)
    kept = dropped = 0
    with open(src, encoding="utf-8") as fin, open(dst, "w", encoding="utf-8", newline="") as fout:
        for line in fin:
            if not line.strip():
                continue
            f = json.loads(line)
            g = shape(f["geometry"])
            if (g.geom_type in ("Polygon", "MultiPolygon") and (f.get("properties") or {}).get("subtype") in WATER_POLY
                    and not g.intersects(area)):
                dropped += 1
                continue
            fout.write(line if line.endswith("\n") else line + "\n")
            kept += 1
    return {"kept": kept, "dropped": dropped}


# --- the Hudson line -----------------------------------------------------------------------------------------------

def local_box(recipe):
    lon0, lat0 = recipe["origin"]
    kx, ky = math.cos(math.radians(lat0)) * 111320.0, 110574.0
    minx, miny, maxx, maxy = recipe["bbox"]
    return (minx - lon0) * kx, (miny - lat0) * ky, (maxx - lon0) * kx, (maxy - lat0) * ky


def hudson_trim(chains_path, recipe):
    """Keep the longest unbroken run of the river centreline whose low leg and shifted return leg both stay
    hudsonTrim.clearanceM inside the box (it reproduces the reference build's line). Returns (before, after)."""
    doc = load_json(chains_path)
    path, (sx, sy) = doc["path"], doc["returnShift"]
    x0, y0, x1, y1 = local_box(recipe)
    m = recipe["hudsonTrim"]["clearanceM"]

    def inside(x, y):
        return x0 + m <= x <= x1 - m and y0 + m <= y <= y1 - m

    ok = [inside(x, y) and inside(x + sx, y + sy) for x, y in path]
    best, i = (0, 0), 0
    while i < len(ok):
        if not ok[i]:
            i += 1
            continue
        j = i
        while j < len(ok) and ok[j]:
            j += 1
        if j - i > best[1] - best[0]:
            best = (i, j)
        i = j
    doc["path"] = path[best[0]:best[1]]
    with open(chains_path, "w", encoding="utf-8") as fh:
        json.dump(doc, fh)
    return len(path), len(doc["path"])


# --- acceptance ----------------------------------------------------------------------------------------------------

def catmull_rom(p0, p1, p2, p3, t):
    """Route.swift's centripetal Catmull-Rom, horizontally."""
    def d(a, b):
        return math.hypot(a[0] - b[0], a[1] - b[1])
    t0 = 0.0
    t1 = t0 + max(1e-6, math.sqrt(d(p0, p1)))
    t2 = t1 + max(1e-6, math.sqrt(d(p1, p2)))
    t3 = t2 + max(1e-6, math.sqrt(d(p2, p3)))
    u = t1 + (t2 - t1) * t

    def lerp(a, b, ta, tb):
        f = (u - ta) / (tb - ta)
        return (a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f)
    b1, b2, b3 = lerp(p0, p1, t0, t1), lerp(p1, p2, t1, t2), lerp(p2, p3, t2, t3)
    c1, c2 = lerp(b1, b2, t0, t2), lerp(b2, b3, t1, t3)
    return lerp(c1, c2, t1, t2)


def route_inset(route_path, box):
    """The smallest distance from the closed route's spline (200 samples per leg, as Route.swift) to the box edge."""
    wp = [(w["east"], w["north"]) for w in load_json(route_path)["waypoints"]]
    n = len(wp)
    x0, y0, x1, y1 = box
    best = float("inf")
    for i in range(n):
        p0, p1, p2, p3 = wp[(i - 1) % n], wp[i], wp[(i + 1) % n], wp[(i + 2) % n]
        for k in range(200):
            x, y = catmull_rom(p0, p1, p2, p3, k / 200)
            best = min(best, x - x0, x1 - x, y - y0, y1 - y)
    return best


def accept(city_dir, recipe, parts=0, parents=0):
    """The acceptance checks. The building count is the buildings the map draws or replaces with parts: the packer's
    solid count, less the `parts` written to building_part, plus the `parents` they replace (not drawn themselves)."""
    a = recipe["acceptance"]
    manifest = load_json(os.path.join(city_dir, "manifest.json"))
    names = {l["name"] for l in load_json(os.path.join(city_dir, "landmarks.json"))["landmarks"]}
    box = local_box(recipe)
    checks = []
    n = manifest["solidCount"] - parts + parents
    checks.append(("buildings", a["buildingsMin"] <= n <= a["buildingsMax"], f"{n} (accepted {a['buildingsMin']}-{a['buildingsMax']})"))
    missing = sorted(set(a["landmarkNames"]) - names)
    checks.append(("landmarks", not missing, f"{len(a['landmarkNames']) - len(missing)} of {len(a['landmarkNames'])}"
                   + (f"; missing: {', '.join(missing)}" if missing else "")))
    for route in ("scenic", "river"):
        p = os.path.join(city_dir, "routes", f"{route}.json")
        if not os.path.isfile(p):
            checks.append((route, False, "not built"))
            continue
        inset = route_inset(p, box)
        if route == "river":
            checks.append((route, inset >= a["riverInsetM"], f"spline {inset:.1f} m inside the edge (needs {a['riverInsetM']} m)"))
        else:
            checks.append((route, True, f"built; spline {inset:.1f} m inside the edge"))
    return checks


# --- drift and receipt ---------------------------------------------------------------------------------------------

def drift(lock, inputs, current, roster, moves):
    out = []
    for key, now in inputs.items():
        then = lock["sources"][key]
        for field in ("date", "release", "rows", "sha256"):
            if field in then and field in now and then[field] != now[field]:
                out.append(f"{key}: {field} {then[field]} -> {now[field]}")
    ids = {k for layer, k, _, _ in roster if layer == "current"}
    new = sorted({str(f["properties"].get("doitt_id")) for f in current} - ids)
    return out, new, moves


def output_manifest(city_dir):
    out = {}
    for dirpath, _, files in os.walk(city_dir):
        if os.path.relpath(dirpath, city_dir).split(os.sep)[0] == "raw":
            continue
        for base in sorted(files):
            p = os.path.join(dirpath, base)
            out[os.path.relpath(p, city_dir)] = sha256(p)
    return dict(sorted(out.items()))


def git_revision():
    try:
        return subprocess.run(["git", "-C", ROOT, "rev-parse", "--short", "HEAD"], capture_output=True, text=True,
                              check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return "unknown"


# --- fetching (only without --from) --------------------------------------------------------------------------------
# Hosts: data.cityofnewyork.us (NYC Open Data), services6.arcgis.com (the City's historical footprints),
# stac.overturemaps.org and the public S3 bucket overturemaps-us-west-2 (Overture, through the overturemaps package).

USER_AGENT = "Gullfire map recipe (nyc1976)"
BYTES_BY_HOST = {}          # response bytes per host for the City layers, written into the receipt
CURRENT_QUERY = ("SELECT the_geom, doitt_id, bin, construction_year, height_roof, shape_area, name, mappluto_bbl "
                 "WHERE bin >= 1000000 AND bin < 2000000 AND intersects(the_geom, 'POLYGON (({x0} {y0}, {x1} {y0}, "
                 "{x1} {y1}, {x0} {y1}, {x0} {y0}))') ORDER BY :id ASC LIMIT {limit} OFFSET {offset}")
HISTORICAL_WHERE = ("DEMOLITION_YEAR > 1976 AND ((BIN >= 1000000 AND BIN < 2000000) OR "
                    "((BIN IS NULL OR BIN = 0) AND BASE_BBL LIKE '1%'))")
HISTORICAL_FIELDS = "OBJECTID,DOITT_ID,BIN,BASE_BBL,CONSTRUCTION_YEAR,DEMOLITION_YEAR,HEIGHT_ROOF,LAST_STATUS_TYPE,NAME"


def http_get(url, tries=6):
    for attempt in range(tries):
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        try:
            with urllib.request.urlopen(req, timeout=120) as resp:
                body = resp.read()
            host = urllib.parse.urlparse(url).hostname
            BYTES_BY_HOST[host] = BYTES_BY_HOST.get(host, 0) + len(body)
            return body
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504) or attempt == tries - 1:
                raise
            retry = e.headers.get("Retry-After") or ""
            wait = min(60, int(retry)) if retry.isdigit() else min(60, 5 * 2 ** attempt)
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            if attempt == tries - 1:
                raise
            wait = min(60, 5 * 2 ** attempt)
        print(f"    {urllib.parse.urlparse(url).hostname} did not answer; trying again in {wait} s", flush=True)
        time.sleep(wait)
    raise RuntimeError("unreachable")


def fetch_current(recipe, folder, log):
    src = recipe["sources"]["current"]
    meta = lambda: json.loads(http_get(src["metadata"] + ".json"))["rowsUpdatedAt"]
    before = meta()
    x0, y0, x1, y1 = recipe["bbox"]
    features, offset, limit = [], 0, 2000
    while True:
        q = CURRENT_QUERY.format(x0=x0, y0=y0, x1=x1, y1=y1, limit=limit, offset=offset)
        body = json.loads(http_get(src["url"] + "?" + urllib.parse.urlencode({"$query": q})))
        if not isinstance(body, dict) or "features" not in body:
            raise SystemExit(f"NYC Open Data did not return footprints: {json.dumps(body)[:500]}")
        page = body["features"]
        features.extend(page)
        log(f"    current footprints: {len(features)} rows")
        if len(page) < limit:
            break
        offset += limit
        time.sleep(2)
    after = meta()
    date = datetime.datetime.fromtimestamp(after, datetime.timezone.utc).date().isoformat()
    warn = None if before == after else f"the City's footprints changed while paging ({before} -> {after})"
    write_atomic(os.path.join(folder, INPUTS["current"]), {"type": "FeatureCollection", "features": features})
    return date, warn


def fetch_historical(recipe, folder, log):
    src = recipe["sources"]["historical"]
    edit = lambda: json.loads(http_get(src["url"] + "?f=json")).get("editingInfo", {}).get("lastEditDate")
    before = edit()
    x0, y0, x1, y1 = recipe["bbox"]
    features, offset = [], 0
    while True:
        params = {"f": "geojson", "where": HISTORICAL_WHERE, "geometry": f"{x0},{y0},{x1},{y1}",
                  "geometryType": "esriGeometryEnvelope", "inSR": 4326, "outSR": 4326,
                  "spatialRel": "esriSpatialRelIntersects", "outFields": HISTORICAL_FIELDS, "returnGeometry": "true",
                  "orderByFields": "OBJECTID ASC", "resultRecordCount": 1000, "resultOffset": offset}
        doc = json.loads(http_get(src["url"] + "/query?" + urllib.parse.urlencode(params)))
        if "error" in doc or "features" not in doc:
            raise SystemExit(f"the City's ArcGIS service returned an error: {json.dumps(doc)[:500]}")
        page = doc["features"]
        features.extend(page)
        log(f"    historical footprints: {len(features)} rows")
        more = doc.get("exceededTransferLimit") or (doc.get("properties") or {}).get("exceededTransferLimit")
        if not page:
            if more:
                raise SystemExit("the City's ArcGIS service said there were more rows but sent none")
            break
        if not more and len(page) < 1000:
            break
        offset += len(page)
        time.sleep(2)
    after = edit()
    date = (datetime.datetime.fromtimestamp(after / 1000, datetime.timezone.utc).date().isoformat() if after else None)
    warn = None if before == after else f"the City's historical footprints changed while paging ({before} -> {after})"
    write_atomic(os.path.join(folder, INPUTS["historical"]), {"type": "FeatureCollection", "features": features})
    return date, warn


def overture_release(recipe):
    from overturemaps.core import get_available_releases
    releases, _ = get_available_releases()
    def key(r):
        date, _, n = r.partition(".")
        return (date, int(n) if n.isdigit() else 0)
    ok = sorted((r for r in releases if key(r) >= key(recipe["overture"]["minimumRelease"])), key=key)
    if not ok:
        raise SystemExit(f"Overture publishes no release at or after {recipe['overture']['minimumRelease']}")
    return ok[-1]


def fetch_overture(recipe, folder, layer, release, log):
    out = os.path.join(folder, INPUTS[layer])
    partial = out + ".partial"
    x0, y0, x1, y1 = recipe["bbox"]
    log(f"    Overture {layer}, release {release}")
    cmd = [sys.executable, "-m", "overturemaps", "download", f"--bbox={x0},{y0},{x1},{y1}", "-f", "geojsonseq",
           f"--type={layer}", "-o", partial, "-r", release]
    try:
        subprocess.run(cmd, check=True)
        os.replace(partial, out)
    finally:
        for leftover in (partial, partial + ".state"):
            if os.path.exists(leftover):
                os.remove(leftover)


def write_atomic(path, doc):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".partial", "w", encoding="utf-8") as fh:
        json.dump(doc, fh)
    os.replace(path + ".partial", path)


def fetch_all(recipe, folder, log):
    os.makedirs(folder, exist_ok=True)
    dates, warnings = {}, []
    log("==> fetching (NYC Open Data, the City's ArcGIS, Overture)")
    for key, fn in (("current", fetch_current), ("historical", fetch_historical)):
        date, warn = fn(recipe, folder, log)
        dates[key] = date
        if warn:
            warnings.append(warn)
    release = overture_release(recipe)
    for layer in ("segment", "water"):
        fetch_overture(recipe, folder, layer, release, log)
        dates[layer] = release
    return dates, warnings


# --- the run -------------------------------------------------------------------------------------------------------

def load_recipe():
    recipe = load_json(os.path.join(RECIPE_DIR, "recipe.json"))
    parts_path = os.path.join(RECIPE_DIR, "geometry", "parts.geojson")
    parts = load_json(parts_path) if os.path.isfile(parts_path) else copy.deepcopy(EMPTY_PARTS)
    return (recipe, load_json(os.path.join(RECIPE_DIR, "inputs.lock.json")),
            read_roster(os.path.join(RECIPE_DIR, "roster.tsv")),
            load_json(os.path.join(RECIPE_DIR, "corrections.json")),
            load_json(os.path.join(RECIPE_DIR, "geometry", "handmade.geojson")), parts)


def config_for(recipe, staging, dates, segment_path, parts_path=None):
    attribution = recipe["attribution"].replace("{city_date}", dates.get("current") or "unknown")
    config = {
        "format": "gullfire-city/1", "id": "nyc1976", "name": recipe["package"]["folder"],
        "bbox": recipe["bbox"], "origin": recipe["origin"], "river": recipe["river"], "note": recipe["note"],
        "landMask": "land_mask.geojson",
        "source": {
            "adapter": "geojson", "frame": "lonlat", "release": dates.get("segment") or "unknown",
            "attribution": attribution, "allowUnstated": [CURRENT_DATASET, HISTORIC_DATASET],
            "layers": {
                "building": {"path": "buildings_1976.geojson", "id": "doitt_id",
                             "properties": {"names.primary": "name"}, "dataset": CURRENT_DATASET},
                "segment": {"path": segment_path, "dataset": "Overture Transportation", "license": "ODbL-1.0"},
                "water": {"path": "water.geojsonl", "dataset": "Overture Base", "license": "ODbL-1.0"},
            },
        },
    }
    if parts_path:
        config["source"]["layers"]["building_part"] = {"path": parts_path}
    return config


def run(args, log=print):
    recipe, lock, roster, corrections, handmade, parts_asset = load_recipe()
    recipe.setdefault("sources", {k: lock["sources"][k] for k in ("current", "historical")})
    out_root = os.path.abspath(args.get("out") or os.path.join(ROOT, "Cities", "NewYork1976", "build"))
    folder = recipe["package"]["folder"]
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    work = os.path.join(out_root, f"{folder}.run-{stamp}")
    if args.get("check_only"):
        log(f"recipe: {len(roster)} roster rows, {len(corrections['entries'])} corrections, "
            f"{len(handmade['features'])} hand-made outlines; builds {os.path.join(out_root, folder)}")
        log("a fetch contacts data.cityofnewyork.us, services6.arcgis.com, stac.overturemaps.org and the S3 bucket "
            "overturemaps-us-west-2 (about 14 + 1.4 + 37 MB of results)")
        return 0
    warnings = []
    if args.get("from"):
        inputs_dir = os.path.abspath(args["from"])
        dates = {"current": lock["sources"]["current"]["date"], "historical": lock["sources"]["historical"]["date"],
                 "segment": None, "water": None}
        for layer in ("segment", "water"):
            state = os.path.join(inputs_dir, INPUTS[layer] + ".state")
            dates[layer] = load_json(state).get("last_release") if os.path.isfile(state) else None
        dates_note = "dates of City layers taken from the lock (inputs given with --from)"
        warnings.append(dates_note)
    else:
        if not args.get("yes"):
            try:
                answer = input("Fetch about 52 MB from NYC Open Data, the City's ArcGIS and Overture? [y/N] ")
            except EOFError:
                answer = ""
            if answer.strip().lower() not in ("y", "yes"):
                log("Nothing was fetched.")
                return 1
        inputs_dir = os.path.join(work, "inputs")
        dates, fetch_warnings = fetch_all(recipe, inputs_dir, log)
        warnings += fetch_warnings

    log(f"==> inputs: {inputs_dir}")
    paths, current, historical = read_inputs(inputs_dir)
    described = describe_inputs(paths, current, historical, dates)

    log("==> roster and corrections")
    try:
        buildings, moves = resolve(roster, current, historical)
        counts = apply_corrections(buildings, corrections, handmade)
        parts = apply_parts(buildings, corrections, parts_asset)
    except Unresolved as e:
        rows = e.args[0]
        log(f"{len(rows)} roster, correction or parts problems (a target missing from both City layers, or a part that fails its checks); nothing was built:")
        for r in rows[:50]:
            log("  " + ", ".join(f"{k} {v}" for k, v in r.items()))
        os.makedirs(work, exist_ok=True)
        write_atomic(os.path.join(work, "unresolved.json"), rows)
        if not args.get("from"):
            log(f"The fetched inputs are kept; build again from them with --from '{inputs_dir}'.")
        return 4
    log(f"    {len(buildings)} buildings; corrections {counts}; {len(moves)} found in the other City layer")
    if parts:
        log(f"    {len(parts)} building parts")

    staging = os.path.join(work, "staging")
    os.makedirs(staging, exist_ok=True)
    write_atomic(os.path.join(staging, "buildings_1976.geojson"),
                 {"type": "FeatureCollection", "features": [buildings[k] for k in sorted(buildings)]})
    shutil.copyfile(os.path.join(RECIPE_DIR, "land_mask.geojson"), os.path.join(staging, "land_mask.geojson"))
    water = water_filter(paths["water"], os.path.join(staging, "water.geojsonl"),
                         os.path.join(RECIPE_DIR, "land_mask.geojson"))
    log(f"    water records kept {water['kept']}, far-bank dropped {water['dropped']}")
    if parts:
        write_atomic(os.path.join(staging, "building_parts_1976.geojson"), {"type": "FeatureCollection", "features": parts})
    config_path = os.path.join(staging, "nyc1976.json")
    write_atomic(config_path, config_for(recipe, staging, dates, paths["segment"],
                                         "building_parts_1976.geojson" if parts else None))

    py = [sys.executable, "-I"]
    build = os.path.join(work, "build")
    city_dir = os.path.join(build, folder)
    log("==> convert")
    subprocess.run(py + [os.path.join(ROOT, "Tools", "convert_city.py"), config_path, "--out", build], check=True)
    before, after = hudson_trim(os.path.join(city_dir, "routes", "river_chains.json"), recipe)
    log(f"==> Hudson line trimmed: {before} -> {after} points")
    log("==> build steps 2 to 8")
    subprocess.run(["bash", os.path.join(ROOT, "Tools", "build_steps.sh"), city_dir], check=True)
    subprocess.run(py + [os.path.join(ROOT, "Tools", "convert_city.py"), "--validate", city_dir, config_path], check=True)

    log("==> acceptance")
    parents = len({f["properties"]["building_id"] for f in parts})     # each is a written building the packer hides
    checks = accept(city_dir, recipe, len(parts), parents)
    for name, ok, text in checks:
        log(f"    {'ok  ' if ok else 'FAIL'} {name}: {text}")
    passed = all(ok for _, ok, _ in checks)
    changed, new_rows, moves = drift(lock, described, current, roster, moves)
    receipt = {
        "format": "nyc1976-receipt/1", "builtUtc": stamp, "recipeRevision": git_revision(),
        "correctionsFormat": corrections["format"], "inputs": described, "warnings": warnings,
        "drift": {"againstLock": changed, "newCurrentRowsLeftOut": len(new_rows), "movedLayer": moves},
        "fetchedBytesByHost": dict(BYTES_BY_HOST),
        "buildings": len(buildings), "corrections": counts, "parts": len(parts),
        "solids": load_json(os.path.join(city_dir, "manifest.json"))["solidCount"], "water": water, "hudson": [before, after],
        "acceptance": [{"check": n, "ok": ok, "detail": t} for n, ok, t in checks],
        "output": output_manifest(city_dir),
    }
    write_atomic(os.path.join(work, "receipt.json"), receipt)
    with open(os.path.join(work, "drift.md"), "w", encoding="utf-8") as fh:
        fh.write(drift_text(receipt, new_rows))
    if not passed:
        log(f"Not accepted; the build stays in {work} and nothing was moved.")
        if not args.get("from"):
            log(f"The fetched inputs are kept; build again from them with --from '{inputs_dir}'.")
        return 1
    final = os.path.join(out_root, folder)
    if os.path.exists(final):
        previous = final + ".previous"
        if os.path.exists(previous):
            shutil.rmtree(previous)
        os.replace(final, previous)
    os.replace(city_dir, final)
    keep = args.get("keep_inputs") and not args.get("from")
    for base in ("receipt.json", "drift.md"):
        shutil.copyfile(os.path.join(work, base), os.path.join(out_root, f"{folder} {base}"))
    if keep:                                   # --keep-inputs: the fetched inputs stay for a later --from build
        shutil.rmtree(staging, ignore_errors=True)
        shutil.rmtree(build, ignore_errors=True)
    else:
        shutil.rmtree(work, ignore_errors=True)
    log(f"Built and accepted: {final}")
    if keep:
        log(f"Fetched inputs kept in {os.path.join(work, 'inputs')}")
    log(f"Receipt and drift report: {os.path.join(out_root, folder + ' receipt.json')} and '{folder} drift.md'")
    log("To fly it, copy the folder without raw/ into ~/Library/Application Support/Gullfire/Cities/:")
    log(f"  rsync -a --exclude raw/ '{final}/' ~/'Library/Application Support/Gullfire/Cities/{folder}/'")
    return 0


def drift_text(receipt, new_rows):
    lines = ["# NYC 1976: drift report", "", f"Built {receipt['builtUtc']} from recipe revision {receipt['recipeRevision']}.", ""]
    lines.append("## Against the reference build's inputs (inputs.lock.json)")
    lines += [f"- {c}" for c in receipt["drift"]["againstLock"]] or ["- no change"]
    lines += ["", f"- current City rows outside the roster, left out: {len(new_rows)}",
              f"- roster rows found in the other City layer: {len(receipt['drift']['movedLayer'])}"]
    lines += [f"  - {m['id']}: {m['from']} -> {m['to']}" for m in receipt["drift"]["movedLayer"]]
    lines += ["", "## Warnings"] + ([f"- {w}" for w in receipt["warnings"]] or ["- none"])
    lines += ["", "## Acceptance"] + [f"- {'ok' if a['ok'] else 'FAIL'} {a['check']}: {a['detail']}" for a in receipt["acceptance"]]
    return "\n".join(lines) + "\n"


def main(argv):
    args, i = {}, 0
    while i < len(argv):
        a = argv[i]
        if a in ("--from", "--out") and i + 1 < len(argv):
            args[a[2:]] = argv[i + 1]
            i += 2
        elif a in ("--yes", "--check-only", "--keep-inputs"):
            args[a[2:].replace("-", "_")] = True
            i += 1
        elif a in ("-h", "--help"):
            print(__doc__)
            return 0
        else:
            print(f"unknown argument {a}\n{__doc__}", file=sys.stderr)
            return 2
    try:
        return run(args, log=lambda *a: print(*a, flush=True))     # flushed, so lines keep their order beside the steps' output
    except subprocess.CalledProcessError as e:
        print(f"a step failed (exit {e.returncode}): {' '.join(map(str, e.cmd))}", file=sys.stderr)
        return 1
    except (OSError, urllib.error.URLError) as e:
        print(f"stopped: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
