"""Meshes to buildings, shared by the OBJ and glTF adapters (D-0030).

A reader turns a file into a list of named meshes:

    {"name": str, "vertices": float64 array (N, 3), "triangles": int64 array (M, 3)}

in the file's own units and axes (glTF: world space, node transforms applied). This module turns them into
Overture-shaped building and building_part features: each footprint is the union of the mesh's triangles
seen from above, and each height runs from the ground to the mesh's top. Coordinates are metres about the
config's origin, placed at lon/lat with the inverse of the local frame (D-0029), so the map's place is a placeholder.

The config's "source" block for a mesh adapter:

    "source": {
      "adapter": "obj",                 or "gltf"
      "mesh": {
        "path": "city.obj",             relative to the config file's folder, or absolute
        "up": "y",                      "y" (default; glTF is always y-up) or "z"
        "mirror": false,                true flips north and south (for files from a left-handed world)
        "scale": 1.0,                   metres per file unit
        "offset": [0, 0],               metres east and north added after scaling
        "ground": "lowest",             "lowest" (the lowest included vertex) or a height in metres
        "include": ["*"],               object names to use (shell patterns, as fnmatch)
        "exclude": [],                  object names to leave out (after include)
        "buildings": "objects",         "objects": one building per object; "components": one per connected piece
        "parts": "components",          with "objects": the pieces of an object become building parts ("none": no parts)
        "minArea": 4,                   square metres; smaller footprints are dropped (and counted)
        "minHeight": 2,                 metres; lower buildings and parts are dropped (and counted)
        "weld": 0.001,                  metres; vertices this close count as one when finding pieces
        "groupBy": "object",            OBJ only: "object" (o lines) or "group" (g lines)
        "dataset": "My City", "license": "..."    stamped into every building's "sources"
        "names": {...}                  optional: names for buildings, from points or object names (below)
      },
      "layers": {...},                  optional GeoJSON layers for segment, water, division_area, division
      "frame": "lonlat",                the frame of those GeoJSON layers ("local" for metres about the origin)
      "release", "attribution", "allowUnstated", "heightCap"   as for the GeoJSON adapter
    }

Roads and water rarely come apart cleanly in a mesh, so they come from GeoJSON layers or are left empty.

Names. A mesh has no names, so a building gets `names.primary` only from source.mesh.names:

    "names": {
      "objects": {"tower_*": "Main Tower"},   optional: object-name patterns (as include) -> a name; first match wins
      "path": "data/names.geojson",            optional: a GeoJSON or GeoJSON Lines file of Points, in source.frame
      "properties": {"names.primary": "NAME"}, where each point's name is (default: its own names.primary)
      "maxDistance": 25,                       metres: a point inside no footprint names the nearest building this close
      "dataset": "My names", "license": "..."  added to a named building's "sources", with "property": "names"
    }

Object names are applied first. Then each point, in file order: the tallest building whose footprint holds it
(the boundary counts), else the nearest building within maxDistance, else it is unmatched. A building has one
name; a point that lands on a named building is counted as a duplicate. The app makes a landmark only of a
named building whose top reaches the map's landmark height: 150 m (PackageWriter.landmarkMinHeight) unless the
city config sets "landmarkMinHeight" (D-0055); lower ones keep the name in raw/.
"""
import fnmatch
import json
import math
import os

import numpy as np
import shapely
from shapely.geometry import mapping

from mapgen import rawdir
from mapgen.adapters import geojson

MESH_KEYS = {"path", "up", "mirror", "scale", "offset", "ground", "include", "exclude", "buildings", "parts",
             "minArea", "minHeight", "weld", "groupBy", "dataset", "license", "names"}
NAMES_KEYS = {"objects", "path", "properties", "maxDistance", "dataset", "license"}
SOURCE_KEYS = {"adapter", "mesh", "layers", "frame", "release", "attribution", "allowUnstated", "heightCap"}
OTHER_LAYERS = ("segment", "water", "division_area", "division")
MIN_TRIANGLE_M2 = 1e-6


class MeshError(ValueError):
    """A mesh or mesh option the adapter will not use. The message names the file or the option."""


def _num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def options(config):
    """Check source.mesh and return it with every default filled in."""
    m = config["source"].get("mesh")
    if not isinstance(m, dict):
        raise MeshError("source.mesh must be an object naming the mesh file and its options")
    bad = sorted(set(m) - MESH_KEYS)
    if bad:
        raise MeshError(f"source.mesh: unknown key(s) {', '.join(bad)}")
    o = {"up": "y", "mirror": False, "scale": 1.0, "offset": [0.0, 0.0], "ground": "lowest", "include": ["*"],
         "exclude": [], "buildings": "objects", "parts": "components", "minArea": 4.0, "minHeight": 2.0,
         "weld": 0.001, "groupBy": "object", "dataset": None, "license": None}
    o.update(m)
    if not isinstance(o.get("path"), str):
        raise MeshError("source.mesh.path must be a file path")
    checks = [
        (o["up"] in ("y", "z"), 'up must be "y" or "z"'),
        (isinstance(o["mirror"], bool), "mirror must be true or false"),
        (_num(o["scale"]) and o["scale"] > 0, "scale must be a number above 0"),
        (isinstance(o["offset"], list) and len(o["offset"]) == 2 and all(_num(v) for v in o["offset"]),
         "offset must be [east, north] in metres"),
        (o["ground"] == "lowest" or _num(o["ground"]), 'ground must be "lowest" or a number of metres'),
        (isinstance(o["include"], list) and all(isinstance(p, str) for p in o["include"]), "include must be a list of names"),
        (isinstance(o["exclude"], list) and all(isinstance(p, str) for p in o["exclude"]), "exclude must be a list of names"),
        (o["buildings"] in ("objects", "components"), 'buildings must be "objects" or "components"'),
        (o["parts"] in ("components", "none"), 'parts must be "components" or "none"'),
        (_num(o["minArea"]) and o["minArea"] >= 0, "minArea must be a number of square metres"),
        (_num(o["minHeight"]) and o["minHeight"] >= 0, "minHeight must be a number of metres"),
        (_num(o["weld"]) and o["weld"] > 0, "weld must be a number of metres above 0"),
        (o["groupBy"] in ("object", "group"), 'groupBy must be "object" or "group"'),
    ]
    for ok, msg in checks:
        if not ok:
            raise MeshError(f"source.mesh: {msg}")
    if "names" in m:
        o["names"] = names_options(m["names"])
    else:
        o["names"] = None
    return o


def names_options(n):
    """Check source.mesh.names and return it with its defaults."""
    def fail(msg):
        raise MeshError(f"source.mesh.names: {msg}")
    if not isinstance(n, dict):
        fail("must be an object")
    bad = sorted(set(n) - NAMES_KEYS)
    if bad:
        fail(f"unknown key(s) {', '.join(bad)}")
    if "path" not in n and "objects" not in n:
        fail('needs "path" (a file of points) or "objects" (object-name patterns), or both')
    out = {"objects": {}, "path": None, "properties": {"names.primary": "names.primary"}, "maxDistance": 25.0,
           "dataset": None, "license": None}
    out.update(n)
    if not isinstance(out["objects"], dict) or not all(isinstance(k, str) and isinstance(v, str) and v.strip()
                                                       for k, v in out["objects"].items()):
        fail('objects must map name patterns to non-empty names, as {"pattern": "Name"}')
    if out["path"] is not None and not isinstance(out["path"], str):
        fail("path must be a file path")
    if not isinstance(out["properties"], dict) or "names.primary" not in out["properties"]:
        fail('properties must map "names.primary" to where each point keeps its name')
    if not (_num(out["maxDistance"]) and out["maxDistance"] >= 0):
        fail("maxDistance must be a number of metres, 0 or more")
    for key in ("dataset", "license"):
        if out[key] is not None and not (isinstance(out[key], str) and out[key]):
            fail(f"{key} must be a non-empty string")
    return out


def to_enu(vertices, o):
    """File coordinates -> metres east, north, up (about the origin, before the ground is taken off)."""
    v = np.asarray(vertices, dtype=float) * o["scale"]
    if o["up"] == "y":                    # right-handed y-up (glTF): east = x, north = -z, up = y
        east, north, up = v[:, 0], -v[:, 2], v[:, 1]
    else:                                 # right-handed z-up: east = x, north = y, up = z
        east, north, up = v[:, 0], v[:, 1], v[:, 2]
    if o["mirror"]:
        north = -north
    return np.column_stack([east + o["offset"][0], north + o["offset"][1], up])


def components(enu, triangles, weld):
    """Split triangles into connected pieces; vertices within `weld` metres count as one. Returns index arrays."""
    if len(triangles) == 0:
        return []
    keys = np.round(enu / weld).astype(np.int64)
    _, vid = np.unique(keys, axis=0, return_inverse=True)
    vid = vid.reshape(-1)
    parent = np.arange(vid.max() + 1)

    def find(a):
        root = a
        while parent[root] != root:
            root = parent[root]
        while parent[a] != root:
            parent[a], a = root, parent[a]
        return root

    tv = vid[triangles]
    for a, b, c in tv.tolist():
        ra = find(a)
        for x in (b, c):
            rx = find(x)
            if rx != ra:
                parent[rx] = ra
    roots = np.array([find(a) for a in tv[:, 0]])
    order = np.argsort(roots, kind="stable")
    split = np.flatnonzero(np.diff(roots[order])) + 1
    return [np.sort(group) for group in np.split(order, split)]


def footprint(enu, triangles):
    """The union of the triangles seen from above, as a shapely (Multi)Polygon in metres, or None."""
    if len(triangles) == 0:
        return None
    pts = enu[:, :2][triangles]                                    # (M, 3, 2)
    a, b, c = pts[:, 0], pts[:, 1], pts[:, 2]
    area = 0.5 * np.abs((b[:, 0] - a[:, 0]) * (c[:, 1] - a[:, 1]) - (c[:, 0] - a[:, 0]) * (b[:, 1] - a[:, 1]))
    pts = pts[area > MIN_TRIANGLE_M2]
    if len(pts) == 0:
        return None
    rings = np.concatenate([pts, pts[:, :1]], axis=1)              # close each triangle
    geom = shapely.union_all(shapely.polygons(rings), grid_size=1e-4)
    geom = shapely.make_valid(geom)
    polys = [g for g in getattr(geom, "geoms", [geom]) if g.geom_type in ("Polygon", "MultiPolygon")]
    if not polys:
        return None
    geom = _drop_slivers(shapely.union_all(polys).simplify(0.01))
    return geom if geom is not None and not geom.is_empty and geom.area > 0 else None


SLIVER_M = 0.01    # a hole or piece that vanishes when shrunk by this much (narrower than 2 cm) is a sliver


def _drop_slivers(geom):
    """Remove holes and pieces narrower than 2 cm: gaps left where faces almost meet. Rounding to 1e-8 degrees
    (about 1 mm) can collapse such a ring to under 3 distinct points, which validation refuses (ring-short)."""
    out = []
    for p in getattr(geom, "geoms", [geom]):
        if p.geom_type != "Polygon" or p.is_empty or p.buffer(-SLIVER_M).is_empty:
            continue
        holes = [r for r in p.interiors if not shapely.Polygon(r).buffer(-SLIVER_M).is_empty]
        out.append(shapely.Polygon(p.exterior, holes))
    if not out:
        return None
    return out[0] if len(out) == 1 else shapely.MultiPolygon(out)


def _lonlat(geom, origin):
    """Metres about origin -> lon/lat (the inverse of rawdir.local_frame), rounded to 1e-8 degrees."""
    lon0, lat0 = origin
    kx = math.cos(math.radians(lat0)) * 111320.0
    ky = 110574.0
    out = shapely.transform(geom, lambda c: np.column_stack([lon0 + c[:, 0] / kx, lat0 + c[:, 1] / ky]))
    g = mapping(out)

    def rnd(c):
        if isinstance(c, (list, tuple)) and c and isinstance(c[0], (int, float)):
            return [round(c[0], 8), round(c[1], 8)]
        return [rnd(x) for x in c]
    return {"type": g["type"], "coordinates": rnd(g["coordinates"])}


def wanted(name, o):
    return (any(fnmatch.fnmatchcase(name, p) for p in o["include"])
            and not any(fnmatch.fnmatchcase(name, p) for p in o["exclude"]))


def buildings(meshes, o, origin, cap=None):
    """Turn meshes into (building features, part features, stats, shapes): shapes[i] is (footprint in metres, top)
    for building i, for matching names."""
    stats = {"objects": len(meshes), "excluded": 0, "empty": 0, "tooSmall": 0, "tooLow": 0, "buildings": 0,
             "parts": 0, "capped": 0, "triangles": 0}
    kept = []
    for m in meshes:
        if not wanted(m["name"], o):
            stats["excluded"] += 1
            continue
        tris = np.asarray(m["triangles"], dtype=np.int64).reshape(-1, 3)
        if len(tris) == 0:
            stats["empty"] += 1
            continue
        kept.append((m["name"], to_enu(m["vertices"], o), tris))
        stats["triangles"] += len(tris)
    if o["ground"] == "lowest":
        ground = min((float(enu[tris.reshape(-1), 2].min()) for _, enu, tris in kept), default=0.0)
    else:
        ground = float(o["ground"])
    stamp = None
    if o["dataset"]:
        stamp = {"dataset": o["dataset"]}
        if o["license"]:
            stamp["license"] = o["license"]

    def top_of(enu, tris):
        h = float(enu[tris.reshape(-1), 2].max()) - ground
        if cap is not None and h > cap:
            stats["capped"] += 1
            return float(cap)
        return h

    def solid(enu, tris):
        """(footprint, base, top) for a set of triangles, or None when dropped."""
        fp = footprint(enu, tris)
        if fp is None or fp.area < o["minArea"]:
            stats["tooSmall"] += 1
            return None
        base = max(0.0, float(enu[tris.reshape(-1), 2].min()) - ground)
        top = top_of(enu, tris)
        if top - base < o["minHeight"] or top <= 0:
            stats["tooLow"] += 1
            return None
        return fp, base, top

    out_b, out_p, shapes = [], [], []
    for name, enu, tris in kept:
        pieces = components(enu, tris, o["weld"]) if (o["buildings"] == "components" or o["parts"] == "components") else [np.arange(len(tris))]
        groups = [[p] for p in pieces] if o["buildings"] == "components" else [pieces]
        for gi, group in enumerate(groups):
            all_tris = tris[np.concatenate(group)]
            whole = solid(enu, all_tris)
            if whole is None:
                continue
            fp, _, top = whole
            fid = f"{name}-{gi + 1}" if o["buildings"] == "components" else name
            parts = []
            if o["buildings"] == "objects" and o["parts"] == "components" and len(group) > 1:
                for pi, piece in enumerate(group):
                    s = solid(enu, tris[piece])
                    if s is not None:
                        parts.append((pi, s))
            props = {"height": round(top, 2), "mesh_object": name}
            if len(parts) > 1:
                props["has_parts"] = True
            if stamp:
                props["sources"] = [dict(stamp)]
            out_b.append({"type": "Feature", "id": fid, "properties": props, "geometry": _lonlat(fp, origin)})
            shapes.append((fp, top))
            stats["buildings"] += 1
            if len(parts) > 1:
                for pi, (pfp, base, ptop) in parts:
                    pprops = {"building_id": fid, "height": round(ptop, 2), "min_height": round(base, 2),
                              "mesh_object": name}
                    if stamp:
                        pprops["sources"] = [dict(stamp)]
                    out_p.append({"type": "Feature", "id": f"{fid}-part-{pi + 1}", "properties": pprops,
                                  "geometry": _lonlat(pfp, origin)})
                    stats["parts"] += 1
    stats["ground"] = round(ground, 3)
    return out_b, out_p, stats, shapes


def _write(path, features):
    partial = path + ".partial"
    try:
        with open(partial, "w", encoding="utf-8") as fh:
            for f in features:
                fh.write(json.dumps(f, separators=(",", ":"), ensure_ascii=False) + "\n")
        os.replace(partial, path)
    finally:
        if os.path.exists(partial):
            os.remove(partial)


def convert(config, raw_dir, reader):
    """The whole mesh adapter: reader(path, options) -> meshes; writes every raw layer and returns the report."""
    try:
        layers = geojson._layers(config, source_keys=SOURCE_KEYS, allowed=OTHER_LAYERS, required=())
    except geojson.InputError as e:
        raise MeshError(str(e)) from None
    o = options(config)
    path = geojson._resolve(config, o["path"])
    if not os.path.isfile(path):
        raise MeshError(f"source.mesh.path: {path} is not a file")
    meshes = reader(path, o)
    b, p, stats, shapes = buildings(meshes, o, config["origin"], config["source"].get("heightCap"))
    names_stats, names_notes = None, []
    if o["names"] is not None:
        points = read_name_points(config, o["names"]) if o["names"]["path"] else []
        names_stats, names_notes = apply_names(b, shapes, o["names"], points)
    os.makedirs(raw_dir, exist_ok=True)
    _write(os.path.join(raw_dir, "building.geojsonl"), b)
    _write(os.path.join(raw_dir, "building_part.geojsonl"), p)
    report = {"layers": {"mesh": stats}, "inputs": {"mesh": path}, "notes": names_notes}
    if names_stats is not None:
        report["layers"]["names"] = names_stats
    for name in ("segment", "water"):
        if name not in layers:
            open(os.path.join(raw_dir, f"{name}.geojsonl"), "w").close()
            report["layers"][name] = geojson.empty_stats()
    geojson.write_layers(config, raw_dir, layers, report)
    return report


def sources(config):
    """The datasets and licences a mesh config stamps: the mesh's own, then its GeoJSON layers'."""
    seen = []
    m = config["source"].get("mesh") or {}
    if m.get("dataset"):
        seen.append({"dataset": m["dataset"], "license": m.get("license")})
    for spec in (config["source"].get("layers") or {}).values():
        if isinstance(spec, dict) and spec.get("dataset"):
            pair = {"dataset": spec["dataset"], "license": spec.get("license")}
            if pair not in seen:
                seen.append(pair)
    return seen


def read_name_points(config, n):
    """[(name or None, x, y, where)] in metres about the origin, from the names file, in file order."""
    path = geojson._resolve(config, n["path"])
    if not os.path.isfile(path):
        raise MeshError(f"source.mesh.names.path: {path} is not a file")
    frame = config["source"].get("frame", "lonlat")
    to_local = None if frame == "local" else rawdir.local_frame(config["origin"])
    out = []
    try:
        for where, _, _, feat in geojson._features(path, os.path.basename(path)):
            geom = feat.get("geometry") if isinstance(feat, dict) else None
            if not isinstance(geom, dict) or geom.get("type") != "Point":
                raise MeshError(f"{where}: a names file holds Points only")
            c = geom.get("coordinates")
            if not (isinstance(c, list) and len(c) >= 2 and all(_num(v) for v in c[:2])):
                raise MeshError(f"{where}: coordinate {c!r} is not two finite numbers")
            if to_local is None:
                x, y = float(c[0]), float(c[1])
            else:
                geojson._check_range(c, where)
                x, y = (float(v) for v in to_local([c[:2]])[0])
            props = feat.get("properties") if isinstance(feat.get("properties"), dict) else {}
            value, found = geojson._map_value(n["properties"]["names.primary"], props, "names.primary", where)
            name = value.strip() if found and isinstance(value, str) and value.strip() else None
            out.append((name, x, y, where))
    except geojson.InputError as e:
        raise MeshError(str(e)) from None
    return out


def apply_names(features, shapes, n, points):
    """Put names.primary on building features (in place). Returns (stats, notes)."""
    stats = {"points": len(points), "matched": 0, "nearest": 0, "unmatched": 0, "duplicate": 0, "unnamed": 0,
             "byObject": 0}
    named = [None] * len(features)

    def give(i, name):
        props = features[i]["properties"]
        props["names"] = {"primary": name}
        if n["dataset"]:
            src = {"dataset": n["dataset"]}
            if n["license"]:
                src["license"] = n["license"]
            src["property"] = "names"
            props.setdefault("sources", []).append(src)
        named[i] = name

    for i, f in enumerate(features):
        obj = f["properties"].get("mesh_object", "")
        for pattern, name in n["objects"].items():
            if fnmatch.fnmatchcase(obj, pattern):
                give(i, name.strip())
                stats["byObject"] += 1
                break

    unmatched = []
    if points and features:
        tree = shapely.STRtree([fp for fp, _ in shapes])
        for name, x, y, where in points:
            if name is None:
                stats["unnamed"] += 1
                continue
            pt = shapely.Point(x, y)
            hits = sorted(int(i) for i in tree.query(pt, predicate="intersects"))
            if hits:
                target, how = max(hits, key=lambda i: (shapes[i][1], -i)), "matched"
            else:
                near = tree.query_nearest(pt, max_distance=n["maxDistance"], all_matches=True) if n["maxDistance"] > 0 else []
                near = sorted(int(i) for i in near)
                if not near:
                    stats["unmatched"] += 1
                    unmatched.append(f"{name!r} at E {x:.0f} N {y:.0f}")
                    continue
                target, how = near[0], "nearest"
            if named[target] is not None:
                stats["duplicate"] += 1
                continue
            give(target, name)
            stats[how] += 1
    else:
        for name, x, y, where in points:
            if name is None:
                stats["unnamed"] += 1
            else:
                stats["unmatched"] += 1
                unmatched.append(f"{name!r} at E {x:.0f} N {y:.0f}")
    notes = []
    if unmatched:
        more = f" and {len(unmatched) - 10} more" if len(unmatched) > 10 else ""
        notes.append(f"names not placed (no building within {n['maxDistance']:g} m): "
                     + "; ".join(unmatched[:10]) + more)
    return stats, notes
