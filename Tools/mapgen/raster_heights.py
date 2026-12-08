#!/usr/bin/env python3
"""Building heights, and tower-on-podium parts, from a lidar height raster (GUIDE.md §H, "When your data is thin").

    uv run --with numpy --with shapely python -I Tools/mapgen/raster_heights.py <buildings.geojson> \\
        --height <raster> --dataset "<name>" --license <id> \\
        --out-buildings data/buildings_measured.geojson --out-parts data/building_parts.geojson \\
        [--surface <DSM> --ground <DTM>] [--proj utm:18N] [--bbox W S E N] [--cache <folder>] \\
        [--base-dataset "<name>" --base-license <id>]

The raster is a single-band GeoTIFF, a local file or an http(s) URL (read in part with range requests, so a
1 GB map sheet costs only the rows or tiles under your buildings; see Tools/mapgen/geotiff.py). Two kinds:
  --height <raster>                   height above ground per cell: a canopy height model (CHM, "MHC" in
                                      French) or a normalised surface model (nDSM). In lidar surveys that do
                                      not separate buildings from trees, the canopy model includes roofs.
  --surface <DSM> --ground <DTM>      a surface model and a ground model on the same grid; height = DSM - DTM.
The raster's grid must be Transverse Mercator (UTM, MTM or another TM; see Tools/mapgen/tm.py). The projection
is read from the GeoTIFF's EPSG code when it is one tm.py knows; otherwise give --proj. Anything else
(Lambert, stereographic): reproject the raster with GDAL first.

Per building (outline projected to the raster's grid):
- cells = those whose centres lie inside the outline shrunk by 0.5 m (the whole outline when the shrunk one
  holds fewer than 4). Fewer than 4 cells with data: the building keeps what it had (an OSM height or floors).
- height = the 95th percentile (--percentile) of those cells, rounded to 0.1 m; kept when at least 2 m.
- Tower on a podium: when the outline is at least 300 m² and the 99.5th percentile is at least 12 m above the
  median, cells above halfway between them form the tower. If that is 1% to 80% of the outline, the building
  gets `has_parts: true`, a podium part (the whole outline, 0 m to the median of the other cells) and one part
  per tower piece of 40 m² or more (podium top to that piece's 95th percentile). With --bbox, pieces wholly
  outside the box are left out.
- One outline inside another (OpenStreetMap often draws a tower again inside its podium, or the same building
  twice): when building A lies at least 80% inside building B, an unnamed A is dropped, and a named A is cut
  out of an unnamed B, so the two do not overlap.
Each measured building and part gets `sources`: its own (or --base-dataset/--base-license) plus the raster's,
with "property": "/properties/height". A building's earlier `height` is kept as `osm_height`.
Prints counts, the tallest buildings, and how the raster compares with the heights the input already had.

Read the raster's licence yourself, and credit it in the config's "attribution".
"""
import argparse
import hashlib
import json
import os
import sys

import numpy as np
import shapely
from shapely.geometry import box, mapping, shape
from shapely.ops import unary_union

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from mapgen import geotiff, tm  # noqa: E402

MIN_CELLS = 4
MIN_HEIGHT = 2.0
TOWER_AREA = 300.0
TOWER_STEP = 12.0
TOWER_PIECE = 40.0
INSIDE = 0.8


class Grid:
    """A raster window and the cells under a shape."""

    def __init__(self, window):
        self.a, self.x0, self.y0, self.cell = window.data, window.x0, window.y0, window.cell

    def cells(self, g):
        if g.is_empty:
            return np.empty(0, int), np.empty(0, int)
        a, b, c, d = g.bounds
        i0 = max(0, int((a - self.x0) // self.cell))
        i1 = min(self.a.shape[1], int(np.ceil((c - self.x0) / self.cell)))
        j0 = max(0, int((self.y0 - d) // self.cell))
        j1 = min(self.a.shape[0], int(np.ceil((self.y0 - b) / self.cell)))
        if i1 <= i0 or j1 <= j0:
            return np.empty(0, int), np.empty(0, int)
        ii, jj = np.meshgrid(np.arange(i0, i1), np.arange(j0, j1))
        ins = shapely.contains_xy(g, self.x0 + (ii + 0.5) * self.cell, self.y0 - (jj + 0.5) * self.cell)
        return jj[ins], ii[ins]

    def values(self, g):
        jj, ii = self.cells(g)
        v = self.a[jj, ii]
        ok = np.isfinite(v)
        return jj[ok], ii[ok], v[ok]


def read_window(source, bounds, cache):
    if cache:
        os.makedirs(cache, exist_ok=True)
        key = hashlib.sha1(f"{source}|{[round(b, 1) for b in bounds]}".encode()).hexdigest()[:12]
        path = os.path.join(cache, f"{os.path.basename(source.split('?')[0])}.{key}.npz")
        if os.path.exists(path):
            print(f"  {source}: window from cache {path}", flush=True)
            return geotiff.Window.load(path)
    r = geotiff.open_raster(source)
    print(f"  {source}: {r.describe()}", flush=True)
    w = r.window(*bounds)
    if getattr(r.src, "fetched", 0):
        print(f"  fetched {r.src.fetched / 1e6:.0f} MB", flush=True)
    if cache:
        w.save(path)
    return w


def height_grid(args, bounds):
    if args.height:
        return Grid(read_window(args.height, bounds, args.cache))
    s = read_window(args.surface, bounds, args.cache)
    g = read_window(args.ground, bounds, args.cache)
    if abs(s.cell - g.cell) > 1e-6:
        raise SystemExit(f"--surface cells are {s.cell} m and --ground cells {g.cell} m: they must match")
    dj, di = round((g.y0 - s.y0) / s.cell), round((s.x0 - g.x0) / s.cell)
    if abs((g.y0 - s.y0) / s.cell - dj) > 0.01 or abs((s.x0 - g.x0) / s.cell - di) > 0.01:
        raise SystemExit("--surface and --ground are not on the same grid (their cell corners do not line up)")
    ground = np.full_like(s.data, np.nan)
    h, w = s.data.shape
    ys, xs = max(0, -dj), max(0, -di)
    gy, gx = ys + dj, xs + di
    rows, cols = min(h - ys, g.data.shape[0] - gy), min(w - xs, g.data.shape[1] - gx)
    if rows > 0 and cols > 0:
        ground[ys:ys + rows, xs:xs + cols] = g.data[gy:gy + rows, gx:gx + cols]
    s.data = s.data - ground
    return Grid(s)


def projection(args):
    if args.proj:
        return tm.parse(args.proj)
    src = args.height or args.surface
    r = geotiff.open_raster(src)
    if r.epsg is None:
        raise SystemExit(f"{src} names no EPSG code: give --proj (utm:<zone><N|S>, mtm:<zone> or tm:...)")
    try:
        return tm.parse(f"epsg:{r.epsg}")
    except ValueError as e:
        raise SystemExit(str(e)) from None


def polygonal(g):
    """A valid Polygon/MultiPolygon from any input outline (OpenStreetMap has self-crossing rings)."""
    if g.is_valid:
        return g
    fixed = shapely.make_valid(g)
    polys = [p for p in getattr(fixed, "geoms", [fixed]) if p.geom_type in ("Polygon", "MultiPolygon")]
    return unary_union(polys) if polys else g.buffer(0)


def overlaps(feats, shapes, counts):
    """One outline inside another. Building A is "inside" B when at least INSIDE of A's area lies in B and B is
    larger (for two identical outlines, the earlier one counts as the larger). Then an unnamed A is dropped, and a
    named A is cut out of every unnamed outline it lies inside. Each decision depends only on the pair, so the
    result does not depend on the order of the input or of the spatial index."""
    tree = shapely.STRtree(shapes)
    drop, cut_from = set(), {}
    for i, (f, g) in enumerate(zip(feats, shapes)):
        if g.area == 0:
            continue
        around = [j for j in tree.query(g, predicate="intersects")
                  if j != i and (shapes[j].area > g.area or (shapes[j].area == g.area and j < i))
                  and g.intersection(shapes[j]).area >= INSIDE * g.area]
        if not around:
            continue
        if not f["properties"].get("name"):
            drop.add(i)
        else:
            for j in around:
                if not feats[j]["properties"].get("name"):
                    cut_from.setdefault(j, []).append(g)
    cut = 0
    for j, inner in cut_from.items():
        if j in drop:
            continue
        rest = shapes[j].difference(unary_union(inner))
        cut += 1
        if rest.is_empty or rest.area < 20e-10:
            drop.add(j)
        else:
            feats[j]["geometry"] = mapping(rest)
            shapes[j] = rest
    counts["outline inside another, dropped"] = len(drop)
    counts["named outline cut out of a larger one"] = cut
    keep = [i for i in range(len(feats)) if i not in drop]
    return [feats[i] for i in keep], [shapes[i] for i in keep]


def measure(feats, grid, proj, raster_source, base_sources, percentile, inside, counts):
    """Write heights into feats (in place) and return the parts."""
    parts = []
    for f in feats:
        p = f["properties"]
        g = shapely.transform(shape(f["geometry"]), lambda xy: np.column_stack(proj.forward(xy[:, 0], xy[:, 1])))
        jj, ii, v = grid.values(g.buffer(-0.5))
        if len(v) < MIN_CELLS:
            jj, ii, v = grid.values(g)
        if len(v) < MIN_CELLS or np.percentile(v, percentile) < MIN_HEIGHT:
            counts["too small or under 2 m: kept as it was" if len(v) >= MIN_CELLS else
                   "no raster cells: kept as it was"] += 1
            continue
        top, med = float(np.percentile(v, percentile)), float(np.median(v))
        if p.get("height") is not None:
            p["osm_height"] = p["height"]
        p["height"] = round(top, 1)
        p.pop("num_floors", None)
        own = [x for x in (p.get("sources") or []) if not x.get("property")] or list(base_sources)
        p["sources"] = own + [raster_source]
        counts["measured"] += 1
        peak = float(np.percentile(v, 99.5))
        if g.area < TOWER_AREA or peak - med < TOWER_STEP:
            continue
        hi = v > (med + peak) / 2
        if not 0.01 <= hi.mean() <= 0.80:
            continue
        cell = grid.cell
        squares = [box(grid.x0 + i * cell, grid.y0 - (j + 1) * cell, grid.x0 + (i + 1) * cell, grid.y0 - j * cell)
                   for j, i in zip(jj[hi], ii[hi])]
        tower = unary_union(squares).simplify(0.7 * cell).intersection(g)
        pieces = [t for t in getattr(tower, "geoms", [tower]) if t.geom_type == "Polygon" and t.area >= TOWER_PIECE]
        if inside is not None:
            pieces = [t for t in pieces if t.intersects(inside)]
        if not pieces:
            continue
        podium = max(MIN_HEIGHT, round(float(np.median(v[~hi])), 1))
        made = []
        for k, t in enumerate(pieces):
            tv = grid.values(t)[2]
            ptop = round(float(np.percentile(tv, percentile)), 1) if len(tv) >= MIN_CELLS else p["height"]
            if ptop <= podium + 1:
                continue
            ll = shapely.transform(t, lambda xy: np.column_stack(proj.inverse(xy[:, 0], xy[:, 1])))
            made.append({"type": "Feature", "properties": {
                "osm_id": f'{p.get("osm_id", f.get("id"))}#tower{k}', "building_id": p.get("osm_id", f.get("id")),
                "height": ptop, "min_height": podium, "sources": p["sources"]}, "geometry": mapping(ll)})
        if not made:
            continue
        bid = p.get("osm_id", f.get("id"))
        p["has_parts"] = True
        p["height"] = max([p["height"]] + [m["properties"]["height"] for m in made])
        parts.append({"type": "Feature", "properties": {
            "osm_id": f"{bid}#podium", "building_id": bid, "height": podium, "min_height": 0.0,
            "sources": p["sources"]}, "geometry": f["geometry"]})
        parts += made
        counts["with tower parts"] += 1
    return parts


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("buildings", help="input buildings GeoJSON (FeatureCollection), WGS84 lon/lat")
    ap.add_argument("--height", help="height-above-ground raster (CHM / nDSM): path or URL")
    ap.add_argument("--surface", help="surface model (DSM): path or URL; needs --ground")
    ap.add_argument("--ground", help="ground model (DTM): path or URL; needs --surface")
    ap.add_argument("--dataset", required=True, help="the raster's dataset name, for the credits")
    ap.add_argument("--license", required=True, help="the raster's licence id, for example CC-BY-4.0")
    ap.add_argument("--base-dataset", help="dataset of the outlines, for buildings that carry no sources")
    ap.add_argument("--base-license", help="licence of the outlines, with --base-dataset")
    ap.add_argument("--out-buildings", required=True)
    ap.add_argument("--out-parts", required=True)
    ap.add_argument("--proj", help="the raster grid's projection when it cannot be read: utm:18N, mtm:7, tm:...")
    ap.add_argument("--bbox", nargs=4, type=float, metavar=("W", "S", "E", "N"),
                    help="the map's box: tower pieces wholly outside it are left out")
    ap.add_argument("--percentile", type=float, default=95.0)
    ap.add_argument("--cache", help="folder to keep the raster windows in, so a second run reads nothing")
    a = ap.parse_args(argv)
    if not 50 <= a.percentile <= 100:
        raise SystemExit("--percentile must be between 50 and 100")
    if bool(a.height) == bool(a.surface) or bool(a.surface) != bool(a.ground):
        raise SystemExit("give either --height, or --surface with --ground")

    with open(a.buildings, encoding="utf-8") as fh:
        doc = json.load(fh)
    feats = doc.get("features", [])
    if not feats:
        raise SystemExit(f"{a.buildings}: no features")
    if bool(a.base_dataset) != bool(a.base_license):
        raise SystemExit("give --base-dataset and --base-license together")
    base = [{"dataset": a.base_dataset, "license": a.base_license}] if a.base_dataset else []

    def own_credit(f):
        return [x for x in (f["properties"].get("sources") or []) if not x.get("property")]
    lacking = [f for f in feats if not own_credit(f)]
    if lacking and not base:
        raise SystemExit(f"{len(lacking)} buildings carry no credit for their outline in \"sources\": give "
                         f"--base-dataset and --base-license for the outlines")
    for f in lacking:            # every building, measured or not, leaves with a credit for its outline
        f["properties"]["sources"] = [dict(x) for x in base] + list(f["properties"].get("sources") or [])
    proj = projection(a)
    print(f"projection {proj}", flush=True)
    class C(dict):
        def __missing__(self, k):
            return 0
    counts = C()
    shapes = []
    for f in feats:
        g = shape(f["geometry"])
        v = polygonal(g)
        if v is not g:
            f["geometry"] = mapping(v)
            counts["invalid outline repaired"] += 1
        shapes.append(v)
    feats, shapes = overlaps(feats, shapes, counts)
    projected = [shapely.transform(g, lambda xy: np.column_stack(proj.forward(xy[:, 0], xy[:, 1]))) for g in shapes]
    b = np.array([g.bounds for g in projected])
    bounds = (b[:, 0].min() - 10, b[:, 1].min() - 10, b[:, 2].max() + 10, b[:, 3].max() + 10)
    inside = None
    if a.bbox:
        w, s, e, n = a.bbox
        xs, ys = proj.forward([w, e, w, e], [s, s, n, n])
        inside = box(min(xs), min(ys), max(xs), max(ys))
        bounds = (max(bounds[0], inside.bounds[0] - 50), max(bounds[1], inside.bounds[1] - 50),
                  min(bounds[2], inside.bounds[2] + 50), min(bounds[3], inside.bounds[3] + 50))
    try:
        grid = height_grid(a, bounds)
    except (geotiff.RasterError, OSError) as e:
        raise SystemExit(f"error: {e}") from None
    raster_source = {"dataset": a.dataset, "license": a.license, "property": "/properties/height"}
    parts = measure(feats, grid, proj, raster_source, base, a.percentile, inside, counts)
    doc["features"] = feats
    with open(a.out_buildings, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, ensure_ascii=False)
    with open(a.out_parts, "w", encoding="utf-8") as fh:
        json.dump({"type": "FeatureCollection", "features": parts}, fh, ensure_ascii=False)
    print(f"{len(feats)} buildings -> {a.out_buildings}; {len(parts)} parts -> {a.out_parts}")
    for k in sorted(counts):
        print(f"  {k}: {counts[k]}")
    tallest = sorted(((f["properties"].get("height") or 0), str(f["properties"].get("name") or f["properties"].get("osm_id", "?")))
                     for f in feats)[-10:][::-1]
    print("  tallest:", "; ".join(f"{nm} {h} m" for h, nm in tallest))
    cmp = [f["properties"]["height"] - f["properties"]["osm_height"] for f in feats if "osm_height" in f["properties"]]
    if cmp:
        print(f"  against the {len(cmp)} heights the input had: median {np.median(cmp):+.1f} m, "
              f"middle half {np.percentile(cmp, 25):+.1f} to {np.percentile(cmp, 75):+.1f} m")


if __name__ == "__main__":
    main()
