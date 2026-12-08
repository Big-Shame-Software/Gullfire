"""Shared helpers for writing a city's raw/ folder: the local frame, GeoJSON Lines reading, water clipping,
river chains, the licence scan and credit line, and the source.json writer.

Used by Tools/fetch_city.py (Overture) and the map converter (Tools/mapgen). Moved here unchanged from
fetch_city.py in 1.6; Tools/test_mapgen.sh checks that fetch_city.py's output did not change.
"""
import collections
import json
import math
import os

import numpy as np
import shapely
from shapely.geometry import box, mapping, shape
from shapely.ops import linemerge, unary_union

WATER_POLY = ("lake", "river", "water", "canal")
RIVER_LINE = ("river", "canal")


def local_frame(origin):
    """Return a function mapping an (N, 2) lon/lat array to metres east/north."""
    lon0, lat0 = origin
    kx = math.cos(math.radians(lat0)) * 111320.0
    ky = 110574.0

    def to_local(coords):
        arr = np.asarray(coords, dtype=float)
        return np.column_stack([(arr[:, 0] - lon0) * kx, (arr[:, 1] - lat0) * ky])

    return to_local


def read_lines(path):
    with open(path) as fh:
        for line in fh:
            line = line.strip()
            if line:
                yield json.loads(line)


def clip_water(city, raw_dir, to_local):
    """Write raw/water_clipped.geojsonl: water features clipped to the box, in lon/lat."""
    clip = box(*city["bbox"])
    kept = collections.Counter()
    out_path = os.path.join(raw_dir, "water_clipped.geojsonl")
    with open(out_path, "w") as out:
        for feat in read_lines(os.path.join(raw_dir, "water.geojsonl")):
            props = feat["properties"]
            subtype = props.get("subtype")
            geom = shape(feat["geometry"])
            is_poly = geom.geom_type in ("Polygon", "MultiPolygon") and subtype in WATER_POLY
            is_line = geom.geom_type == "LineString" and subtype in RIVER_LINE
            if not (is_poly or is_line):  # human_made, reservoir, pond and others are excluded
                continue
            clipped = geom.intersection(clip)
            if clipped.is_empty:
                continue
            kept[(subtype, clipped.geom_type)] += 1
            out.write(json.dumps({
                "type": "Feature",
                "properties": {"subtype": subtype,
                               "name": (props.get("names") or {}).get("primary")},
                "geometry": mapping(clipped),
            }) + "\n")
    print("water kept:", dict(kept), flush=True)
    return out_path


def resample(line, step):
    n = int(line.length // step)
    return [line.interpolate(i * step) for i in range(n + 1)]


def chaikin(points, rounds=3):
    for _ in range(rounds):
        out = [points[0]]
        for a, b in zip(points, points[1:]):
            out.append((0.75 * a[0] + 0.25 * b[0], 0.75 * a[1] + 0.25 * b[1]))
            out.append((0.25 * a[0] + 0.75 * b[0], 0.25 * a[1] + 0.75 * b[1]))
        points = out + [points[-1]]
    return points


def derive_river(city, raw_dir, to_local, out_dir):
    """Chain river centrelines into runs.

    Writes routes/river_chains.json. Closing the loop (8.3 step 4) and the
    tall-building check (step 5) belong to the M4 route work; they are not here.
    """
    (x0, y0), (x1, y1) = to_local(np.array([city["bbox"][:2], city["bbox"][2:]]))
    clip_local = box(x0, y0, x1, y1)
    lines = []
    for feat in read_lines(os.path.join(raw_dir, "water_clipped.geojsonl")):
        if feat["geometry"]["type"] != "LineString" or feat["properties"]["subtype"] not in RIVER_LINE:
            continue
        ls = shapely.transform(shape(feat["geometry"]), to_local)
        clipped = ls.intersection(clip_local)
        if not clipped.is_empty:
            lines.append((feat["properties"].get("name"), clipped))
    # unary_union dissolves duplicated and overlapping centrelines before merging,
    # as the verified river spike does; without it the chain lengths differ.
    # A single line dissolves to a LineString, which linemerge refuses (it happened with one river line;
    # Chicago and Vienna always have several, so their output is the same as before).
    dissolved = unary_union([l for _, l in lines]) if lines else None
    merged = linemerge(dissolved) if dissolved is not None and dissolved.geom_type == "MultiLineString" else dissolved
    chains = []
    if merged is not None:
        parts = list(merged.geoms) if merged.geom_type == "MultiLineString" else [merged]
        for part in sorted(parts, key=lambda l: -l.length):
            pts = [(p.x, p.y) for p in resample(part, 60.0)]
            smooth = chaikin(pts)
            chains.append({
                "lengthM": round(part.length),
                "points": [[round(x, 1), round(y, 1)] for x, y in smooth],
            })
    names = sorted({n for n, _ in lines if n})
    route_dir = os.path.join(out_dir, "routes")
    os.makedirs(route_dir, exist_ok=True)
    doc = {"formatVersion": 1, "status": "centreline only; loop closure is M4",
           "riverNames": names, "chains": chains}
    path, shift = river_path(city, lines, (x0, y0, x1, y1))
    if path:
        doc["riverName"] = city["river"]
        doc["path"] = path
        doc["returnShift"] = shift
    with open(os.path.join(route_dir, "river_chains.json"), "w") as fh:
        json.dump(doc, fh, indent=1)
    print("river chains (m):", [c["lengthM"] for c in chains], flush=True)
    return len(chains)


PATH_MARGIN = 600.0      # River low leg stays this far inside the edge (the boundary guard acts within 400 m)
JOIN_GAP = 120.0         # chains of the named river closer than this are joined end to end
RETURN_SHIFT = 600.0     # sideways distance of the high return leg


def river_path(city, lines, extent):
    """One path for the river named in the city config, plus the shift of the return leg.

    `lines` is a list of (name, local LineString). Chains of that name are merged, joined end to end
    where they lie within JOIN_GAP, smoothed like the other chains, trimmed to PATH_MARGIN inside the
    package edge and oriented to start at the eastern end. The return shift is perpendicular to the
    chord from start to end, on the side where the shifted path stays inside the package.
    Returns (path, shift) or (None, None) when the config names no river.
    """
    name = city.get("river")
    if not name:
        return None, None
    named = [l for n, l in lines if n == name]
    if not named:
        raise SystemExit(f"river {name!r} not found in the water layer")
    dissolved = unary_union(named)
    merged = linemerge(dissolved) if dissolved.geom_type == "MultiLineString" else dissolved
    parts = sorted(merged.geoms if merged.geom_type == "MultiLineString" else [merged], key=lambda l: -l.length)

    def smooth(part):
        return chaikin([(p.x, p.y) for p in resample(part, 60.0)])

    path = smooth(parts[0])
    rest = [smooth(p) for p in parts[1:] if p.length > 200]
    joined = True
    while joined and rest:
        joined = False
        for r in list(rest):
            for cand in (r, r[::-1]):
                if math.dist(path[-1], cand[0]) < JOIN_GAP:
                    path = path + cand
                elif math.dist(cand[-1], path[0]) < JOIN_GAP:
                    path = cand + path
                else:
                    continue
                rest.remove(r)
                joined = True
                break
    if rest:
        print(f"note: {len(rest)} chain(s) of {name} not joined (more than {JOIN_GAP:.0f} m away)", flush=True)

    inner = (extent[0] + PATH_MARGIN, extent[1] + PATH_MARGIN, extent[2] - PATH_MARGIN, extent[3] - PATH_MARGIN)
    inside = [inner[0] <= x <= inner[2] and inner[1] <= y <= inner[3] for x, y in path]
    best, run = (0, 0), None   # longest run of points inside the margin
    for i, ok in enumerate(inside + [False]):
        if ok and run is None:
            run = i
        elif not ok and run is not None:
            if i - run > best[1] - best[0]:
                best = (run, i)
            run = None
    path = path[best[0]:best[1]]
    if len(path) < 2:
        raise SystemExit(f"river {name!r} has no stretch more than {PATH_MARGIN:.0f} m inside the map's edge, "
                         "so there is no River route path; make the box larger or leave \"river\" out")
    if path[0][0] < path[-1][0]:
        path = path[::-1]
    (ax, ay), (bx, by) = path[0], path[-1]
    chord = math.hypot(bx - ax, by - ay)
    nx, ny = -(by - ay) / chord, (bx - ax) / chord
    margin = PATH_MARGIN + 100.0

    def fits(sx, sy):
        return sum(extent[0] + margin <= x + sx <= extent[2] - margin and extent[1] + margin <= y + sy <= extent[3] - margin
                   for x, y in path)
    shift = max(((RETURN_SHIFT * nx, RETURN_SHIFT * ny), (-RETURN_SHIFT * nx, -RETURN_SHIFT * ny)), key=lambda t: fits(*t))
    outside = len(path) - fits(*shift)
    print(f"river path {name}: {len(path)} points, {round(sum(math.dist(a, b) for a, b in zip(path, path[1:])))} m, "
          f"shift ({shift[0]:.0f}, {shift[1]:.0f}), {outside} return points outside the margin", flush=True)
    return [[round(x, 1), round(y, 1)] for x, y in path], [round(shift[0], 1), round(shift[1], 1)]


def scan_licences(raw_dir):
    """Collect every distinct source dataset in the data, with its licence.

    A source with no licence string is kept and marked "unstated": USGS Lidar
    supplies most building heights and carries none, so dropping it hid it
    from the credits.
    """
    found = collections.Counter()
    for layer in ("building.geojsonl", "building_part.geojsonl", "segment.geojsonl", "water.geojsonl", "division_area.geojsonl",
                  "division.geojsonl"):
        path = os.path.join(raw_dir, layer)
        if not os.path.exists(path):
            continue
        for feat in read_lines(path):
            for src in (feat["properties"].get("sources") or []):
                found[(src.get("dataset"), src.get("license"))] += 1
    entries = [{"dataset": d or "unnamed", "license": l or "unstated", "count": n}
               for (d, l), n in found.items()]
    return sorted(entries, key=lambda e: (str(e["dataset"]), str(e["license"])))


OVERTURE_CREDIT = "Map data \u00a9 OpenStreetMap contributors, Overture Maps Foundation."


def attribution(licences, prefix=OVERTURE_CREDIT, unstated_text="Building heights include {} data."):
    """The credit line, built from the sources actually present in the data.

    OpenStreetMap and Overture are always credited. Each stated licence is named with the
    datasets under it (ODbL-1.0 covers OpenStreetMap, Microsoft ML Buildings and TomTom in
    Chicago). Any source whose licence is unstated (USGS Lidar in Chicago) is named on its own,
    because it needs crediting. The USGS 3DEP program page (usgs.gov/3d-elevation-program) says its
    products are free of charge and without use restrictions; it does not call the data public domain,
    so no licence is claimed here. The About window shows this line.

    prefix opens the line. The default is the Overture credit; the converter passes the config's own text
    (empty for none), so a map with no OpenStreetMap or Overture data does not credit them. unstated_text
    names the sources with no licence; the converter says "Includes {} data.", since they may not be heights.
    """
    text = prefix
    by_licence = collections.defaultdict(set)
    for e in licences:
        if e["license"] != "unstated":
            by_licence[e["license"]].add(str(e["dataset"]))
    for lic in sorted(by_licence):
        text += f" {lic} ({', '.join(sorted(by_licence[lic]))})."
    unstated = sorted({str(e["dataset"]) for e in licences if e["license"] == "unstated"})
    if unstated:
        text += " " + unstated_text.format(" and ".join(unstated))
    return text.strip()


def write_source(raw_dir, source):
    """Write raw/source.json (indented by 2, with a final newline) and say so."""
    path = os.path.join(raw_dir, "source.json")
    with open(path, "w") as fh:
        json.dump(source, fh, indent=2)
        fh.write("\n")
    print("wrote", path, flush=True)
    return path
