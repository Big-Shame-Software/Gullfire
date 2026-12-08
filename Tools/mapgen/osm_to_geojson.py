#!/usr/bin/env python3
"""OpenStreetMap to the GeoJSON layers Tools/convert_city.py reads (GUIDE.md §G, "A map from OpenStreetMap").

Two steps, run on one folder:

  uv run --with shapely python -I Tools/mapgen/osm_to_geojson.py fetch   <folder> --bbox W S E N
  uv run --with shapely python -I Tools/mapgen/osm_to_geojson.py convert <folder> --bbox W S E N

fetch   writes four Overpass queries to <folder>/source/q_<layer>.overpassql and downloads each answer to
        <folder>/source/<layer>.osm.json from the public Overpass API (or --server). On "server at capacity"
        (HTTP 429, 502, 503, 504) it waits 20 s and doubles the wait, up to six tries. A box over 100 km² is
        refused unless --large is given: the public server is meant for small, human-sized queries.
convert reads those four files and writes <folder>/data/buildings.geojson, roads.geojson, water.geojson and
        areas.geojson, in WGS84 longitude and latitude. It prints counts for each, and the names of the river
        and canal lines, so you can pick the config's "river".

What convert does:
  buildings  closed ways and multipolygon relations tagged building=* -> Polygon / MultiPolygon, with `height`
             (only when the tag is a plain number of metres, "12" or "12 m"), `num_floors` (building:levels)
             and `name`.
  roads      highway=motorway ... living_street (the classes the converter knows; "_link" is dropped) ->
             LineString with `class` and `name`. bridge=* and tunnel=* become Overture-style
             `road_flags` [{"values": ["is_bridge"]}], and layer >= 1 becomes `level_rules` [{"value": n}], so
             street routes keep out from under bridges. Footways, service roads and paths are not fetched.
  water      waterway=river/canal lines -> LineString (`subtype` river/canal); natural=water and
             waterway=riverbank areas -> Polygon / MultiPolygon (`subtype` river, canal, lake or water),
             clipped to the box plus --margin metres (a river's outline can run 50 km past the map).
  areas      boundary=administrative relations of admin_level 9 and 10 -> `subtype` macrohood / neighborhood
             (the area labels), clipped to the box; an area with under a quarter of itself inside is left out.
             Cities number their levels differently; --area-levels changes which levels are used.
Every feature gets `osm_id` ("way/123") and `sources` [{"dataset": "OpenStreetMap", "license": "ODbL-1.0"}].
A feature wholly outside the box is dropped, so a smaller box than the download's never fails validation.

OpenStreetMap data is under the Open Database License (ODbL 1.0): credit "© OpenStreetMap contributors", and
anything you share that is built from it is under the same licence. Read https://www.openstreetmap.org/copyright
yourself. This tool does not decide whether you may use or share what you make.
"""
import argparse
import http.client
import json
import math
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter

from shapely.geometry import LineString, Polygon, box, mapping, shape
from shapely.ops import polygonize, unary_union

SERVER = "https://overpass-api.de/api/interpreter"
def say(msg):
    """Print one progress line at once, also when the output is a file or a pipe."""
    print(msg, flush=True)


USER_AGENT = "gullfire-mapgen/1.6 (map converter; small one-off queries)"
SOURCES = [{"dataset": "OpenStreetMap", "license": "ODbL-1.0"}]
ROAD_CLASSES = ("motorway", "trunk", "primary", "secondary", "tertiary", "residential", "unclassified", "living_street")
NUM = re.compile(r"^\s*(\d+(?:\.\d+)?)\s*(m|metres|meters)?\s*$")
LAYERS = ("building", "road", "water", "area")
OUT = {"building": "buildings.geojson", "road": "roads.geojson", "water": "water.geojson", "area": "areas.geojson"}
MAX_KM2 = 100.0


# --------------------------------------------------------------------------------------------- queries

def queries(bbox, area_levels=("9", "10")):
    """The Overpass QL for each layer, for bbox (W, S, E, N)."""
    w, s, e, n = bbox
    head = f"[out:json][timeout:180][bbox:{s},{w},{n},{e}];"
    roads = "|".join(ROAD_CLASSES + tuple(c + "_link" for c in ROAD_CLASSES[:5]))
    levels = "|".join(area_levels)
    return {
        "building": head + '\n(way["building"];relation["building"]["type"="multipolygon"];);\nout geom;\n',
        "road": head + f'\nway["highway"~"^({roads})$"];\nout geom;\n',
        "water": head + '\n(way["waterway"~"^(river|canal)$"];way["natural"="water"];way["waterway"="riverbank"];'
                        'relation["natural"="water"];relation["waterway"="riverbank"];);\nout geom;\n',
        "area": head + f'\nrelation["boundary"="administrative"]["admin_level"~"^({levels})$"];\nout geom;\n',
    }


def box_km2(bbox):
    w, s, e, n = bbox
    return (e - w) * 111.32 * math.cos(math.radians((s + n) / 2)) * (n - s) * 110.574


def fetch(folder, bbox, server=SERVER, large=False, area_levels=("9", "10"), tries=6, first_wait=20, log=say,
          between=2):
    if box_km2(bbox) > MAX_KM2 and not large:
        raise SystemExit(f"the box is {box_km2(bbox):.0f} km², over {MAX_KM2:.0f} km². The public Overpass server is "
                         f"for small queries: use a smaller box, a planet extract, or pass --large if you mean it.")
    src = os.path.join(folder, "source")
    os.makedirs(src, exist_ok=True)
    for layer, q in queries(bbox, area_levels).items():
        qpath = os.path.join(src, f"q_{layer}.overpassql")
        with open(qpath, "w", encoding="utf-8") as fh:
            fh.write(q)
        out = os.path.join(src, f"{layer}.osm.json")
        wait = first_wait
        for attempt in range(1, tries + 1):
            req = urllib.request.Request(server, data=urllib.parse.urlencode({"data": q}).encode(),
                                         headers={"User-Agent": USER_AGENT})
            pause = wait
            try:
                with urllib.request.urlopen(req, timeout=300) as r:
                    body = r.read()
                doc = json.loads(body)
                if doc.get("remark"):
                    raise SystemExit(f"{layer}: Overpass says its answer may be incomplete, so it was not saved "
                                     f"(often a timeout: try a smaller box): {doc['remark']}")
                with open(out, "wb") as fh:
                    fh.write(body)
                log(f"{layer}: {len(body) / 1e6:.1f} MB -> {out}")
                break
            except urllib.error.HTTPError as err:
                if err.code not in (429, 502, 503, 504) or attempt == tries:
                    raise SystemExit(f"{layer}: HTTP {err.code} from {server}") from None
                after = (err.headers.get("Retry-After") or "").strip() if err.headers else ""
                if after.isdigit():
                    pause = max(wait, int(after))
                log(f"{layer}: HTTP {err.code} (server busy), waiting {pause} s")
            except (OSError, http.client.HTTPException, json.JSONDecodeError) as err:
                # URLError, timeouts and resets are OSErrors; IncompleteRead is an HTTPException
                if attempt == tries:
                    raise SystemExit(f"{layer}: {err}") from None
                log(f"{layer}: {err}, waiting {pause} s")
            time.sleep(pause)
            wait *= 2
        time.sleep(between)          # a short pause between layers, out of courtesy to a shared server


# --------------------------------------------------------------------------------------------- geometry

def number(value):
    m = NUM.match(value or "")
    return float(m.group(1)) if m else None


def coords(geometry):
    return [(p["lon"], p["lat"]) for p in geometry or [] if p]


def way_polygon(e):
    pts = coords(e.get("geometry"))
    if len(pts) < 4 or pts[0] != pts[-1]:
        return None
    poly = Polygon(pts)
    return poly if poly.is_valid else poly.buffer(0)


def relation_polygon(e):
    """Join a relation's outer and inner member ways into rings, then outers minus inners."""
    def rings(role):
        lines = [LineString(coords(m.get("geometry"))) for m in e.get("members", [])
                 if m.get("type") == "way" and m.get("role", "") == role and len(coords(m.get("geometry"))) >= 2]
        return list(polygonize(unary_union(lines))) if lines else []
    outer = rings("outer") or rings("")
    if not outer:
        return None
    shape_ = unary_union(outer)
    inner = rings("inner")
    if inner:
        shape_ = shape_.difference(unary_union(inner))
    return None if shape_.is_empty else shape_


def area_geom(e):
    return way_polygon(e) if e["type"] == "way" else relation_polygon(e)


def feature(e, geom, props):
    p = {"osm_id": f'{e["type"]}/{e["id"]}', **{k: v for k, v in props.items() if v is not None}}
    p["sources"] = [dict(s) for s in SOURCES]
    return {"type": "Feature", "properties": p, "geometry": mapping(geom)}


# --------------------------------------------------------------------------------------------- layers

def buildings(elements, counts, **_):
    for e in elements:
        t = e.get("tags", {})
        if "building" not in t:
            continue
        g = area_geom(e)
        if g is None or g.is_empty or g.geom_type not in ("Polygon", "MultiPolygon"):
            counts["dropped (no closed outline)"] += 1
            continue
        h = number(t.get("height"))
        if t.get("height") and h is None:
            counts["height tag not a plain number of metres, ignored"] += 1
        lv = number(t.get("building:levels"))
        counts["with height" if h is not None else "with floors only" if lv is not None else "no height (6 m default)"] += 1
        yield feature(e, g, {"height": h, "num_floors": lv if h is None else None, "name": t.get("name")})


def roads(elements, counts, **_):
    for e in elements:
        t = e.get("tags", {})
        cls = (t.get("highway") or "").removesuffix("_link")
        pts = coords(e.get("geometry"))
        if e["type"] != "way" or cls not in ROAD_CLASSES or len(pts) < 2:
            counts["skipped"] += 1
            continue
        flags = [f for f, key in (("is_bridge", "bridge"), ("is_tunnel", "tunnel")) if t.get(key) not in (None, "no")]
        layer = number(t.get("layer"))
        counts[cls] += 1
        if flags:
            counts["bridges and tunnels"] += 1
        yield feature(e, LineString(pts), {
            "class": cls, "name": t.get("name"),
            "road_flags": [{"values": flags}] if flags else None,
            "level_rules": [{"value": int(layer)}] if layer and layer >= 1 else None,
        })


def water_subtype(t):
    if t.get("waterway") in ("river", "riverbank") or t.get("water") in ("river", "oxbow"):
        return "river"
    if t.get("waterway") == "canal" or t.get("water") in ("canal", "lock"):
        return "canal"
    if t.get("water") in ("lake", "pond", "reservoir", "basin", "lagoon"):
        return "lake"
    return "water"


def water(elements, counts, clip=None, **_):
    for e in elements:
        t = e.get("tags", {})
        if e["type"] == "way" and t.get("waterway") in ("river", "canal"):
            pts = coords(e.get("geometry"))
            if len(pts) >= 2:
                counts[f'{t["waterway"]} line'] += 1
                yield feature(e, LineString(pts), {"subtype": t["waterway"], "name": t.get("name")})
            continue
        g = area_geom(e)
        if g is None:
            counts["dropped (no closed outline)"] += 1
            continue
        if clip is not None:
            g = g.intersection(clip)
        if g.is_empty or g.geom_type not in ("Polygon", "MultiPolygon"):
            counts["outside the box"] += 1
            continue
        sub = water_subtype(t)
        counts[f"{sub} area"] += 1
        yield feature(e, g, {"subtype": sub, "name": t.get("name")})


def areas(elements, counts, inside=None, area_levels=("9", "10"), **_):
    kinds = {area_levels[0]: "macrohood", area_levels[-1]: "neighborhood"} if len(area_levels) > 1 \
        else {area_levels[0]: "neighborhood"}
    for e in elements:
        t = e.get("tags", {})
        sub = kinds.get(t.get("admin_level"))
        if e["type"] != "relation" or sub is None or not t.get("name"):
            continue
        g = relation_polygon(e)
        if g is None or g.area == 0:
            counts["dropped (no closed outline)"] += 1
            continue
        c = g.intersection(inside) if inside is not None else g
        if c.is_empty or c.area < 0.25 * g.area or c.geom_type not in ("Polygon", "MultiPolygon"):
            counts["mostly outside the box"] += 1
            continue
        counts[sub] += 1
        yield feature(e, c, {"subtype": sub, "name": t["name"]})


MAKERS = {"building": buildings, "road": roads, "water": water, "area": areas}


def convert_layer(layer, overpass_doc, bbox, margin=500.0, area_levels=("9", "10")):
    """Features for one layer from an Overpass answer, and a Counter of what happened."""
    if overpass_doc.get("remark"):
        raise ValueError(f"Overpass remark (the answer may be incomplete): {overpass_doc['remark']}")
    w, s, e, n = bbox
    dlat = margin / 110574
    dlon = margin / (111320 * math.cos(math.radians((s + n) / 2)))
    inside = box(w, s, e, n)
    clip = box(w - dlon, s - dlat, e + dlon, n + dlat)
    counts = Counter()
    feats = []
    for f in MAKERS[layer](overpass_doc.get("elements", []), counts, clip=clip, inside=inside, area_levels=area_levels):
        if shape(f["geometry"]).intersects(inside):
            feats.append(f)
        else:
            counts["wholly outside the box, dropped"] += 1
    return feats, counts


def convert(folder, bbox, margin=500.0, area_levels=("9", "10"), log=say):
    data = os.path.join(folder, "data")
    os.makedirs(data, exist_ok=True)
    rivers = Counter()
    for layer in LAYERS:
        src = os.path.join(folder, "source", f"{layer}.osm.json")
        if not os.path.exists(src):
            if layer == "area":
                log("area: no source/area.osm.json; no area labels")
                continue
            raise SystemExit(f"{src} is missing: run fetch first")
        with open(src, encoding="utf-8") as fh:
            feats, counts = convert_layer(layer, json.load(fh), bbox, margin, area_levels)
        out = os.path.join(data, OUT[layer])
        with open(out, "w", encoding="utf-8") as fh:
            json.dump({"type": "FeatureCollection", "features": feats}, fh, ensure_ascii=False)
        log(f"{layer}: {len(feats)} features -> {out}")
        for k, v in sorted(counts.items()):
            log(f"  {k}: {v}")
        if layer == "water":
            for f in feats:
                p = f["properties"]
                if f["geometry"]["type"] == "LineString" and p.get("name"):
                    rivers[(p["subtype"], p["name"])] += shape(f["geometry"]).length
    if rivers:
        log("named river and canal lines (for the config's \"river\"):")
        for (sub, name), _ in sorted(rivers.items(), key=lambda kv: -kv[1]):
            log(f"  {sub}: {name}")
    else:
        log("no named river or canal lines: leave \"river\" out of the config")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("step", choices=["fetch", "convert"])
    ap.add_argument("folder")
    ap.add_argument("--bbox", nargs=4, type=float, metavar=("W", "S", "E", "N"), required=True)
    ap.add_argument("--margin", type=float, default=500.0, help="metres kept round the box when clipping water areas")
    ap.add_argument("--area-levels", default="9,10", help="admin_level values for macrohood,neighborhood (default 9,10)")
    ap.add_argument("--server", default=SERVER, help="Overpass API endpoint (fetch)")
    ap.add_argument("--large", action="store_true", help=f"allow a box over {MAX_KM2:.0f} km² (fetch)")
    a = ap.parse_args(argv)
    w, s, e, n = a.bbox
    if not (-180 <= w < e <= 180 and -90 <= s < n <= 90):
        raise SystemExit("--bbox is W S E N in degrees, west < east and south < north")
    levels = tuple(x.strip() for x in a.area_levels.split(",") if x.strip())
    if not 1 <= len(levels) <= 2 or not all(x.isdigit() for x in levels):
        raise SystemExit("--area-levels is one or two admin_level numbers: macrohood,neighborhood (default 9,10)")
    if a.step == "fetch":
        fetch(a.folder, a.bbox, a.server, a.large, levels)
    else:
        convert(a.folder, a.bbox, a.margin, levels)


if __name__ == "__main__":
    main()
