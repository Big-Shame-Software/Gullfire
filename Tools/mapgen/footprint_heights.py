#!/usr/bin/env python3
"""Copy building heights from another footprint dataset whose outlines differ (GUIDE.md §H, "Heights in another
dataset").

    uv run --with shapely python -I Tools/mapgen/footprint_heights.py <buildings.geojson> <reference.geojson> \\
        --field HEIGHT --dataset "<reference name>" --license <id> --out <buildings_out.geojson> \\
        [--scale 0.3048] [--mode fill|replace|compare] [--min-overlap 0.5] [--keep-named] [--unmatched clear] \\
        [--base-dataset "<name>" --base-license <id>]

Typical use: outlines, names and roads from OpenStreetMap, heights from a government footprint layer (for
example FEMA's USA Structures, downloaded with Tools/mapgen/arcgis_to_geojson.py), when the two draw the
same buildings with different outlines. Both files are GeoJSON FeatureCollections in WGS84 lon/lat.

Matching: for each building, the reference footprint with the largest overlap, if that overlap covers at least
--min-overlap (default 0.5) of the building's own area. So a reference footprint drawn round a whole terrace
still gives its height to each house in it (it covers each house), and a small reference shed inside a large
building does not (it covers a small part of the building). The reference height is `--field` times `--scale` (0.3048 for feet), used when it is a number from 2 to
1000 m.

Modes:
  compare   change nothing; report how the two agree where both have a height (the default: look first)
  fill      give a height to buildings that have none (their OpenStreetMap `num_floors` is replaced)
  replace   give every matched building the reference height; an earlier `height` is kept as `osm_height`
            and an earlier `num_floors` as `osm_num_floors`
Two options for when neither source is right everywhere (as in New Orleans, GUIDE.md §H):
  --keep-named          a building with a `name` and a height of its own keeps its height. Named buildings
                        are usually mapped by hand from published figures, while a footprint dataset may
                        average a tower with its podium.
  --unmatched clear     a building no reference footprint matches loses its `height` (kept as `osm_height`),
                        unless it is named; a hand-mapped `num_floors` stays, else it is drawn at the 6 m
                        default. Use it when the input's own heights are machine estimates you don't trust.
                        It refuses to run when under a quarter of the buildings match the reference (a
                        reference for the wrong area, or a wrong --field or --scale).
Each building that takes a height gets the reference's credit in `sources`, with "property":
"/properties/height", after its own credits (any earlier height credit is replaced; an outline credit comes from
its `sources`, or --base-dataset/--base-license). --out must be a new file, not the input.
Prints how many matched, how many took a height, and the agreement (median difference, the middle half, the
share within 3 m) so you can choose between fill and replace with numbers in front of you.

Read the reference's licence yourself and credit it in the config's "attribution".
"""
import argparse
import json
import math
import os
from collections import Counter

import shapely
from shapely.geometry import shape

MIN_H, MAX_H = 2.0, 1000.0


def number(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return float(v) if math.isfinite(v) else None
    try:
        return float(str(v).strip())
    except ValueError:
        return None


def polygonal(g):
    if g.is_valid:
        return g
    fixed = shapely.make_valid(g)
    polys = [p for p in getattr(fixed, "geoms", [fixed]) if p.geom_type in ("Polygon", "MultiPolygon")]
    return shapely.union_all(polys) if polys else g.buffer(0)


def reference_heights(ref_feats, field, scale, counts):
    shapes, heights = [], []
    for f in ref_feats:
        h = number((f.get("properties") or {}).get(field))
        if h is None:
            counts["reference: no number in the height field"] += 1
            continue
        h *= scale
        if not MIN_H <= h <= MAX_H:
            counts["reference: height outside 2 to 1000 m, ignored"] += 1
            continue
        g = f.get("geometry")
        if not g or g.get("type") not in ("Polygon", "MultiPolygon"):
            counts["reference: not a polygon, ignored"] += 1
            continue
        shapes.append(polygonal(shape(g)))
        heights.append(round(h, 1))
    return shapes, heights


def match(g, tree, ref_shapes, min_overlap):
    """Index of the reference footprint with the largest overlap, if it is enough; else None."""
    best, best_area = None, 0.0
    for j in tree.query(g, predicate="intersects"):
        a = g.intersection(ref_shapes[j]).area
        if a > best_area:
            best, best_area = j, a
    if best is None:
        return None
    return best if g.area > 0 and best_area >= min_overlap * g.area else None


HEIGHT_PROPERTY = "/properties/height"
CLEAR_MIN_SHARE = 0.25     # --unmatched clear refuses when fewer buildings than this share matched


def run(feats, ref_feats, field, scale, mode, min_overlap, ref_source, base, log=print, keep_named=False,
        unmatched="keep"):
    counts = Counter()
    ref_shapes, ref_heights = reference_heights(ref_feats, field, scale, counts)
    tree = shapely.STRtree(ref_shapes)
    diffs = []
    matches = []
    for f in feats:
        p = f.get("properties") or {}
        f["properties"] = p
        g = f.get("geometry")
        if not g or g.get("type") not in ("Polygon", "MultiPolygon"):
            counts["building: not a polygon, skipped"] += 1
            matches.append(None)
            continue
        matches.append(match(polygonal(shape(g)), tree, ref_shapes, min_overlap))
    polys = sum(1 for f in feats if (f.get("geometry") or {}).get("type") in ("Polygon", "MultiPolygon"))
    matched = sum(1 for j in matches if j is not None)
    if mode != "compare" and unmatched == "clear" and polys and matched < CLEAR_MIN_SHARE * polys:
        raise SystemExit(f"--unmatched clear: only {matched} of {polys} buildings ({matched / polys:.0%}) match the "
                         f"reference, so it probably covers a different area, or --field or --scale is wrong. "
                         f"Nothing was written.")
    for f, j in zip(feats, matches):
        p = f["properties"]
        if (f.get("geometry") or {}).get("type") not in ("Polygon", "MultiPolygon"):
            continue
        if j is None:
            counts["no match"] += 1
            if mode != "compare" and unmatched == "clear" and not p.get("name") and p.get("height") is not None:
                p["osm_height"] = p.pop("height")
                counts["no match: estimated height cleared (floors, else 6 m default)"] += 1
            continue
        counts["matched"] += 1
        h = ref_heights[j]
        old = number(p.get("height"))
        if old is not None:
            diffs.append(h - old)
        if mode == "compare" or (mode == "fill" and p.get("height") is not None):
            continue
        if keep_named and p.get("name") and old is not None:
            counts["named: kept its own height"] += 1
            continue
        if p.get("height") is not None:
            p["osm_height"] = old if old is not None else p["height"]
        if p.get("num_floors") is not None:
            p["osm_num_floors"] = p.pop("num_floors")
        p["height"] = h
        kept = [x for x in (p.get("sources") or []) if isinstance(x, dict) and x.get("property") != HEIGHT_PROPERTY]
        if not [x for x in kept if not x.get("property")]:
            kept = [dict(x) for x in base] + kept
        p["sources"] = kept + [dict(ref_source)]
        counts["took the reference height"] += 1
    return counts, diffs


def agreement(diffs):
    if not diffs:
        return "no building has both heights"
    d = sorted(diffs)

    def q(x):
        return d[min(len(d) - 1, int(x * (len(d) - 1) + 0.5))]
    within = sum(1 for v in d if abs(v) <= 3) / len(d)
    return (f"{len(d)} buildings have both: reference minus input, median {q(0.5):+.1f} m, middle half "
            f"{q(0.25):+.1f} to {q(0.75):+.1f} m, {within:.0%} within 3 m")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("buildings")
    ap.add_argument("reference")
    ap.add_argument("--field", required=True, help="the reference's height property, for example HEIGHT")
    ap.add_argument("--scale", type=float, default=1.0, help="metres per unit of --field (0.3048 for feet)")
    ap.add_argument("--mode", choices=["compare", "fill", "replace"], default="compare")
    ap.add_argument("--min-overlap", type=float, default=0.5)
    ap.add_argument("--dataset", required=True, help="the reference's dataset name, for the credits")
    ap.add_argument("--license", required=True, help="the reference's licence id")
    ap.add_argument("--base-dataset", help="the outlines' dataset, for buildings that carry no sources")
    ap.add_argument("--base-license", help="with --base-dataset")
    ap.add_argument("--out", help="output buildings GeoJSON (required unless --mode compare)")
    ap.add_argument("--keep-named", action="store_true", help="named buildings with a height keep it")
    ap.add_argument("--unmatched", choices=["keep", "clear"], default="keep",
                    help="clear: unmatched, unnamed buildings lose their height (6 m default)")
    a = ap.parse_args(argv)
    if a.mode != "compare" and not a.out:
        raise SystemExit("--out is needed with --mode fill or replace")
    if not 0 < a.min_overlap <= 1:
        raise SystemExit("--min-overlap must be above 0 and at most 1")
    if not a.scale > 0:
        raise SystemExit("--scale must be above 0")
    if bool(a.base_dataset) != bool(a.base_license):
        raise SystemExit("give --base-dataset and --base-license together")
    if a.out and os.path.abspath(a.out) == os.path.abspath(a.buildings):
        raise SystemExit("--out must not be the input file: write to a new file")
    with open(a.buildings, encoding="utf-8") as fh:
        doc = json.load(fh)
    with open(a.reference, encoding="utf-8") as fh:
        ref = json.load(fh)
    feats = doc.get("features") or []
    base = [{"dataset": a.base_dataset, "license": a.base_license}] if a.base_dataset else []
    if a.mode != "compare" and not base and any(
            not [s for s in (f.get("properties") or {}).get("sources") or [] if not s.get("property")] for f in feats):
        raise SystemExit("some buildings carry no credit for their outline in \"sources\": give --base-dataset and "
                         "--base-license")
    ref_source = {"dataset": a.dataset, "license": a.license, "property": "/properties/height"}
    counts, diffs = run(feats, ref.get("features") or [], a.field, a.scale, a.mode, a.min_overlap, ref_source, base,
                        keep_named=a.keep_named, unmatched=a.unmatched)
    print(f"{len(feats)} buildings, {len(ref.get('features') or [])} reference footprints ({a.mode})")
    for k in sorted(counts):
        print(f"  {k}: {counts[k]}")
    print(f"  agreement: {agreement(diffs)}")
    if a.mode != "compare":
        with open(a.out, "w", encoding="utf-8") as fh:
            json.dump(doc, fh, ensure_ascii=False)
        print(f"wrote {a.out}")


if __name__ == "__main__":
    main()
