"""The optional land mask (a config's "landMask"): roads are drawn only on the land it covers (D-0081).

The mask is a GeoJSON file of Polygon or MultiPolygon features in WGS84 lon/lat. Features whose "role"
property is "land", or that have no "role", make up the land; features with any other role (for example
"water") are ignored, so one file can carry a study's other layers too.

The converter clips raw/segment.geojsonl to the land, after it has clipped the water:
- a segment wholly on the land is written as the very same line it came in on;
- a segment wholly off it is dropped;
- a segment that crosses the edge is cut at it, each remaining piece written as its own LineString feature
  with the same properties ("<id>:<n>" ids when it falls into more than one piece);
- the bridge rule: a segment with an "is_bridge" road flag that touches the land also keeps its run over the
  water (raw/water_clipped.geojsonl) out from the land's edge, and is cut where it reaches land outside the
  mask again (the far shore). A bridge piece over water that does not start within SHORE_TOLERANCE of the land
  is dropped. Tunnels get no exception.

Everything downstream reads segment.geojsonl (the packer's road lines, the street graph, the map's roads and
street labels), so they all follow. Nothing else is clipped: buildings, water, places and the flight box are
as before, and the package format does not change. Without a "landMask" this module is never called.
"""
import hashlib
import json
import os

import shapely
from shapely.geometry import mapping, shape
from shapely.ops import linemerge, unary_union

from mapgen import rawdir

COPY_NAME = "land_mask.geojson"
# Degrees (about 5 m here): how close a bridge's water piece must start to the land to count as joined to it.
# The mask and the water are made from different data, so their edges do not meet exactly.
SHORE_TOLERANCE = 5e-5


class MaskError(ValueError):
    """The mask file can't be used. The message names the file and the problem."""


def load(path):
    """The land as one shapely geometry (lon/lat), or raise MaskError."""
    try:
        with open(path, encoding="utf-8") as fh:
            doc = json.load(fh)
    except OSError as e:
        raise MaskError(f"landMask {path}: cannot read it ({e.strerror})") from None
    except UnicodeDecodeError:
        raise MaskError(f"landMask {path}: not UTF-8 text, so not GeoJSON") from None
    except json.JSONDecodeError as e:
        raise MaskError(f"landMask {path}: not valid JSON (line {e.lineno}: {e.msg})") from None
    try:
        return _land(doc, path)
    except MaskError:
        raise
    except Exception as e:      # an odd feature or a polygon shapely can't read: a message, not a traceback
        raise MaskError(f"landMask {path}: cannot be read as land polygons ({type(e).__name__}: {e})") from None


def _land(doc, path):
    if isinstance(doc, dict) and doc.get("type") == "FeatureCollection":
        feats = doc.get("features") or []
    elif isinstance(doc, dict) and doc.get("type") == "Feature":
        feats = [doc]
    elif isinstance(doc, dict) and doc.get("type") in ("Polygon", "MultiPolygon"):
        feats = [{"type": "Feature", "properties": {}, "geometry": doc}]
    else:
        raise MaskError(f"landMask {path}: must be a GeoJSON FeatureCollection, Feature, Polygon or MultiPolygon")
    parts = []
    for f in feats:
        if not isinstance(f, dict):
            continue
        props = f.get("properties") if isinstance(f.get("properties"), dict) else {}
        geom = f.get("geometry") if isinstance(f.get("geometry"), dict) else {}
        if props.get("role") not in (None, "land") or geom.get("type") not in ("Polygon", "MultiPolygon"):
            continue
        parts.append(shapely.make_valid(shape(geom)))
    land = unary_union(parts) if parts else None
    if land is not None and land.geom_type == "GeometryCollection":     # make_valid can leave stray lines
        land = unary_union([g for g in land.geoms if g.geom_type in ("Polygon", "MultiPolygon")])
    if land is None or land.is_empty or land.area == 0:
        raise MaskError(f"landMask {path}: no land polygons (Polygon or MultiPolygon features with no \"role\" "
                        "or \"role\": \"land\")")
    return land


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for block in iter(lambda: fh.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def is_bridge(props):
    return any("is_bridge" in (r.get("values") or []) for r in props.get("road_flags") or [] if isinstance(r, dict))


def _lines(geom):
    """The LineStrings in a geometry, joined where they meet end to end."""
    if geom.is_empty:
        return []
    if geom.geom_type == "LineString":
        return [geom]
    lines = []
    for part in getattr(geom, "geoms", []):
        lines.extend(_lines(part))
    if len(lines) > 1:
        merged = linemerge(lines)
        lines = list(merged.geoms) if merged.geom_type == "MultiLineString" else [merged]
    return [l for l in lines if l.length > 0]


def water_area(raw_dir):
    """The union of raw/water_clipped.geojsonl's polygons (lon/lat), or None."""
    path = os.path.join(raw_dir, "water_clipped.geojsonl")
    polys = [shape(f["geometry"]) for f in rawdir.read_lines(path)
             if f["geometry"]["type"] in ("Polygon", "MultiPolygon")] if os.path.isfile(path) else []
    return shapely.make_valid(unary_union(polys)) if polys else None


def clip_segments(raw_dir, land, to_local):
    """Clip raw/segment.geojsonl to `land` in place (see the module notes). Returns the counts."""
    water = water_area(raw_dir)
    # Bridges are cut against land and water together, in one overlay, so a span is not split at the shore by
    # rounding where two separate cuts would meet.
    land_and_water = shapely.make_valid(unary_union([land, water])) if water is not None else None
    shapely.prepare(land)
    near_land = land.buffer(SHORE_TOLERANCE)
    shapely.prepare(near_land)
    stats = {"segments": 0, "whole": 0, "cut": 0, "dropped": 0, "bridgesOverWater": 0, "bridgeWaterM": 0}
    path = os.path.join(raw_dir, "segment.geojsonl")
    partial = path + ".partial"

    def metres(g):
        return shapely.transform(g, to_local).length

    try:
        with open(path, encoding="utf-8") as src, open(partial, "w", encoding="utf-8", newline="") as out:
            for line in src:
                if not line.strip():
                    continue
                feat = json.loads(line)
                stats["segments"] += 1
                geom = shape(feat["geometry"])
                if land.contains(geom):
                    out.write(line if line.endswith("\n") else line + "\n")
                    stats["whole"] += 1
                    continue
                props = feat.get("properties") or {}
                bridge = is_bridge(props)
                if not land.intersects(geom):
                    stats["dropped"] += 1
                    continue
                if geom.geom_type not in ("LineString", "MultiLineString"):
                    out.write(line if line.endswith("\n") else line + "\n")      # a point or area touching the land
                    stats["whole"] += 1
                    continue
                on_land = geom.intersection(land)
                pieces = _lines(on_land)
                if bridge and land_and_water is not None:
                    # The run over water out from the land's edge: pieces of the bridge on land or water that reach
                    # (within SHORE_TOLERANCE) the land; a piece only over far water, or past the far shore, is not kept.
                    joined = [p for p in _lines(geom.intersection(land_and_water)) if near_land.intersects(p)]
                    water_m = sum(metres(p) for p in joined) - sum(metres(p) for p in pieces)
                    if water_m > 0.5:
                        stats["bridgesOverWater"] += 1
                        stats["bridgeWaterM"] += water_m
                        pieces = joined
                if not pieces:
                    stats["dropped"] += 1
                    continue
                stats["cut"] += 1
                fid = feat.get("id")
                for n, piece in enumerate(pieces, 1):
                    new = dict(feat)
                    new["geometry"] = mapping(piece)
                    if len(pieces) > 1 and fid not in (None, ""):
                        new["id"] = f"{fid}:{n}"
                    out.write(json.dumps(new, separators=(",", ":"), ensure_ascii=False) + "\n")
        os.replace(partial, path)
    except BaseException:
        if os.path.exists(partial):
            os.remove(partial)
        raise
    stats["bridgeWaterM"] = round(stats["bridgeWaterM"])
    return stats
