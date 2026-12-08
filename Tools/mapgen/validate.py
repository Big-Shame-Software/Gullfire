"""Check a city's raw/ folder before it is packed. Fails loudly and never guesses.

    cd Tools && python3 -m mapgen.validate <city-dir> <config-id-or-path>      (exit 1 on any error)

Standard library only. The converter runs it before packing; this form is for checking a folder by hand.

What is an error (each has a code, used by the tests):
  bad-json        a line that is not JSON, or not a GeoJSON Feature
  missing-layer   building, building_part, segment or water_clipped is missing (it may be empty)
  no-geometry     a feature with no geometry
  wrong-type      a geometry type the layer does not take
  crs             a feature declares a CRS other than WGS84 lon/lat
  bad-coordinate  a coordinate that is not two or three finite numbers, or outside -180..180 / -90..90
  ring-open       a polygon ring whose last point is not its first
  ring-short      a polygon ring with fewer than 3 distinct points
  outside-box     a feature whose bounding box lies more than OUTSIDE_SLACK degrees (about 8 to 11 m) outside the
                  map's box (division points: the box padded by 0.1 degrees, as fetch_city.py downloads them).
                  Features crossing the edge are kept whole and counted; so are features just outside, within the
                  slack (Overture's box query returns some up to about 1 m out: 8 in Chicago, 2026-11-29)
  height-range    height, num_floors or min_height not a number; height, num_floors x 3.4 or min_height not
                  finite or outside 0..1000 m; min_height not below the top (an upside-down solid)
  missing-id      a building or segment with no "id"
  bad-id          an "id" that is not a string (the packer reads only string ids and skips the rest)
  duplicate-id    an "id" used twice in one layer
  no-source       a feature with no "sources" entry naming a dataset
  unstated-licence  a source with no licence, unless the config lists its dataset in source.allowUnstated
  source-json     raw/source.json missing, a required field missing, or bbox / origin not the config's
  not-credited    a dataset and licence found in the data that raw/source.json "licences" does not list

Counted and printed, not errors: water subtypes and road classes the packer does not draw, water lines
that are not river or canal, features crossing the box edge, and features just outside it.
"""
import collections
import json
import math
import os
import sys

DIVISION_POINTS_PAD = 0.1          # as fetch_city.py
OUTSIDE_SLACK = 0.0001             # degrees; see outside-box above
MAX_HEIGHT = 1000.0
FLOOR_M = 3.4                      # PackageWriter.heightRule
DEFAULT_M = 6.0
POLY = ("Polygon", "MultiPolygon")
WATER_DRAWN = ("river", "lake", "water", "canal")     # PackageWriter waterSubtypes
WATER_LINES = ("river", "canal")
ROADS_DRAWN = ("motorway", "trunk", "primary", "secondary", "tertiary", "residential")
ROADS_ROUTED = ROADS_DRAWN + ("unclassified", "living_street")
WGS84 = ("urn:ogc:def:crs:OGC:1.3:CRS84", "urn:ogc:def:crs:OGC::CRS84", "EPSG:4326", "urn:ogc:def:crs:EPSG::4326")
SOURCE_FIELDS = {"city": str, "bbox": dict, "origin": dict, "overtureRelease": str, "attribution": str, "licences": list}

# layer: (file, required, geometry types, id required, scanned for sources)
LAYERS = {
    "building": ("building.geojsonl", True, POLY, True, True),
    "building_part": ("building_part.geojsonl", True, POLY, False, True),
    "segment": ("segment.geojsonl", True, ("LineString", "MultiLineString"), True, True),
    "water_clipped": ("water_clipped.geojsonl", True, POLY + ("LineString", "MultiLineString"), False, False),
    "division_area": ("division_area.geojsonl", False, POLY, False, True),
    "division": ("division.geojsonl", False, ("Point",), False, True),
}
# Sources are read from the unclipped water when it is there: water_clipped keeps only subtype and name.
SOURCE_ONLY = {"water": "water.geojsonl"}


class Report:
    def __init__(self):
        self.errors = collections.defaultdict(list)    # code -> messages
        self.counts = collections.OrderedDict()
        self.heights = collections.Counter()
        self.crossing = collections.Counter()
        self.just_outside = collections.Counter()
        self.ignored = collections.Counter()
        self.licences = collections.Counter()

    def error(self, code, message):
        self.errors[code].append(message)

    @property
    def ok(self):
        return not self.errors

    def codes(self):
        return sorted(self.errors)

    def text(self, limit=10):
        out = ["layers: " + ", ".join(f"{k} {v}" for k, v in self.counts.items())]
        out.append(f"heights (solids, as the packer counts them): measured {self.heights['measured']}, "
                   f"floors {self.heights['floors']}, default {self.heights['default']}")
        if self.crossing:
            out.append("crossing the box edge (kept whole): " + ", ".join(f"{k} {v}" for k, v in sorted(self.crossing.items())))
        if self.just_outside:
            out.append(f"just outside the box (within {OUTSIDE_SLACK} degrees, kept): "
                       + ", ".join(f"{k} {v}" for k, v in sorted(self.just_outside.items())))
        if self.ignored:
            out.append("not drawn by the packer: " + ", ".join(f"{k} {v}" for k, v in sorted(self.ignored.items())))
        out.append("licences found:")
        for (dataset, licence), n in sorted(self.licences.items()):
            out.append(f"  {dataset}: {licence} ({n})")
        if self.ok:
            out.append("no errors")
        for code in self.codes():
            msgs = self.errors[code]
            out.append(f"ERROR {code}: {len(msgs)}")
            out.extend("  " + m for m in msgs[:limit])
            if len(msgs) > limit:
                out.append(f"  ... and {len(msgs) - limit} more")
        return "\n".join(out)


def _positions(geom):
    """Every position of a geometry, with the ring structure for polygons: yields (kind, sequence)."""
    t, c = geom.get("type"), geom.get("coordinates")
    if t == "Point":
        yield "points", [c]
    elif t in ("LineString", "MultiPoint"):
        yield "points", c
    elif t == "MultiLineString":
        for line in c:
            yield "points", line
    elif t == "Polygon":
        for ring in c:
            yield "ring", ring
    elif t == "MultiPolygon":
        for poly in c:
            for ring in poly:
                yield "ring", ring


def _finite_pair(p):
    return (isinstance(p, list) and len(p) in (2, 3)
            and all(isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v) for v in p))


def _check_geometry(geom, where, report):
    """Check coordinates and rings; return the bounding box (minx, miny, maxx, maxy) or None when unusable."""
    minx = miny = math.inf
    maxx = maxy = -math.inf
    try:
        parts = list(_positions(geom))
    except TypeError:
        parts = None
    if not parts:
        report.error("bad-coordinate", f"{where}: no usable coordinates")
        return None
    for kind, seq in parts:
        if not isinstance(seq, list) or not seq:
            report.error("bad-coordinate", f"{where}: an empty or malformed coordinate list")
            return None
        for p in seq:
            if not _finite_pair(p):
                report.error("bad-coordinate", f"{where}: coordinate {p!r} is not two or three finite numbers")
                return None
            x, y = p[0], p[1]
            if not (-180 <= x <= 180 and -90 <= y <= 90):
                report.error("bad-coordinate", f"{where}: coordinate {x}, {y} is outside lon/lat range "
                                               "(projected coordinates? convert to WGS84 lon/lat first)")
                return None
            minx, miny, maxx, maxy = min(minx, x), min(miny, y), max(maxx, x), max(maxy, y)
        if kind == "ring":
            if seq[0][:2] != seq[-1][:2]:
                report.error("ring-open", f"{where}: a polygon ring does not end where it starts")
            if len({tuple(p[:2]) for p in seq}) < 3:
                report.error("ring-short", f"{where}: a polygon ring has fewer than 3 distinct points")
    return minx, miny, maxx, maxy


def _crs_ok(crs):
    if not isinstance(crs, dict):
        return False
    name = (crs.get("properties") or {}).get("name")
    return isinstance(name, str) and name in WGS84


def _number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def _height_kind(p):
    """PackageWriter.heightRule: measured, else floors x 3.4, else 6 m. Returns (kind, top)."""
    if _number(p.get("height")):
        return "measured", float(p["height"])
    if _number(p.get("num_floors")):
        return "floors", float(p["num_floors"]) * FLOOR_M
    return "default", DEFAULT_M


def _check_heights(p, where, report):
    for key in ("height", "num_floors", "min_height"):
        v = p.get(key)
        if v is not None and not _number(v):
            report.error("height-range", f"{where}: {key} is {v!r}, not a number (the packer would use the 6 m default)")
            return "default"
    kind, top = _height_kind(p)
    if not (math.isfinite(top) and 0 <= top <= MAX_HEIGHT):
        what = "height" if kind == "measured" else f"num_floors x {FLOOR_M}"
        report.error("height-range", f"{where}: {what} is {top}; it must be finite and within 0..{MAX_HEIGHT:.0f} m")
    if "min_height" in p and p["min_height"] is not None:
        b = p["min_height"]
        if not (_number(b) and math.isfinite(b) and 0 <= b <= MAX_HEIGHT):
            report.error("height-range", f"{where}: min_height is {b!r}; it must be finite and within 0..{MAX_HEIGHT:.0f} m")
        elif b >= top:
            report.error("height-range", f"{where}: min_height {b} is not below the top ({top:g} m)")
    return kind


def _read(path, label, report):
    """Yield (line number, feature) for each non-blank line; bad lines are reported and skipped."""
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            line = line.strip()
            if not line:
                continue
            try:
                feat = json.loads(line)
            except json.JSONDecodeError as e:
                report.error("bad-json", f"{label} line {n}: not JSON ({e.msg})")
                continue
            if not isinstance(feat, dict) or feat.get("type") != "Feature":
                report.error("bad-json", f"{label} line {n}: not a GeoJSON Feature")
                continue
            if not isinstance(feat.get("properties"), dict):
                feat["properties"] = {}
            yield n, feat


def _scan_sources(feat, where, allow_unstated, report):
    srcs = [s for s in (feat["properties"].get("sources") or []) if isinstance(s, dict) and s.get("dataset")]
    if not srcs:
        report.error("no-source", f"{where}: no \"sources\" entry naming a dataset")
        return
    for s in srcs:
        licence = s.get("license")
        if not licence:
            if s["dataset"] not in allow_unstated:
                report.error("unstated-licence", f"{where}: source {s['dataset']!r} has no licence "
                                                 "(list the dataset in the config's source.allowUnstated if that is deliberate)")
            licence = "unstated"
        report.licences[(s["dataset"], licence)] += 1


def validate(city_dir, city, allow_unstated=None):
    """Check <city_dir>/raw against the city config (as cityconfig loads it). Returns a Report."""
    report = Report()
    raw = os.path.join(city_dir, "raw")
    if allow_unstated is None:
        allow_unstated = set(city.get("source", {}).get("allowUnstated", []))
    minx, miny, maxx, maxy = city["bbox"]
    unclipped_water = os.path.join(raw, SOURCE_ONLY["water"])

    for layer, (base, required, types, id_required, scan) in LAYERS.items():
        path = os.path.join(raw, base)
        if not os.path.exists(path):
            if required:
                report.error("missing-layer", f"raw/{base} is missing (it may be empty, but it must be there)")
            continue
        pad = DIVISION_POINTS_PAD if layer == "division" else 0.0
        box = (minx - pad, miny - pad, maxx + pad, maxy + pad)
        seen = set()
        n_feat = 0
        for n, feat in _read(path, f"raw/{base}", report):
            n_feat += 1
            p = feat["properties"]
            fid = feat.get("id")
            where = f"raw/{base} line {n}" + (f" (id {fid})" if fid is not None else "")
            if "crs" in feat and not _crs_ok(feat["crs"]):
                report.error("crs", f"{where}: declares a CRS other than WGS84 lon/lat ({json.dumps(feat['crs'])[:80]})")
                continue
            if fid is None or fid == "":
                if id_required:
                    report.error("missing-id", f"{where}: has no \"id\" (the packer skips it)")
            elif not isinstance(fid, str):
                report.error("bad-id", f"{where}: id {fid!r} is not a string (the packer reads only string ids)")
            elif fid in seen:
                report.error("duplicate-id", f"{where}: id {fid!r} is used twice in this layer")
            else:
                seen.add(fid)
            geom = feat.get("geometry")
            if not isinstance(geom, dict) or not geom.get("type"):
                report.error("no-geometry", f"{where}: has no geometry")
                continue
            if geom["type"] not in types:
                report.error("wrong-type", f"{where}: a {geom['type']} in a layer that takes {', '.join(types)}")
                continue
            bb = _check_geometry(geom, where, report)
            if bb is None:
                continue
            if bb[2] < box[0] or bb[0] > box[2] or bb[3] < box[1] or bb[1] > box[3]:
                gap = max(box[0] - bb[2], bb[0] - box[2], box[1] - bb[3], bb[1] - box[3])
                if gap > OUTSIDE_SLACK:
                    report.error("outside-box", f"{where}: lies wholly outside the map's box, {gap:.6f} degrees out")
                else:
                    report.just_outside[layer] += 1
            elif bb[0] < box[0] or bb[2] > box[2] or bb[1] < box[1] or bb[3] > box[3]:
                report.crossing[layer] += 1
            if layer in ("building", "building_part"):
                kind = _check_heights(p, where, report)
                drawn = layer == "building_part" or not (p.get("has_parts") is True or p.get("is_underground") is True)
                if drawn:
                    report.heights[kind] += 1
            elif layer == "segment":
                if p.get("subtype") == "road" and p.get("class") not in ROADS_ROUTED:
                    report.ignored[f"road class {p.get('class')}"] += 1
            elif layer == "water_clipped":
                sub = p.get("subtype")
                if sub not in WATER_DRAWN:
                    report.ignored[f"water subtype {sub}"] += 1
                elif geom["type"] != "Polygon" and geom["type"] != "MultiPolygon" and sub not in WATER_LINES:
                    report.ignored[f"water line of subtype {sub}"] += 1
            if scan:
                _scan_sources(feat, where, allow_unstated, report)
        report.counts[layer] = n_feat

    if os.path.exists(unclipped_water):
        for n, feat in _read(unclipped_water, "raw/water.geojsonl", report):
            _scan_sources(feat, f"raw/water.geojsonl line {n}", allow_unstated, report)
    elif report.counts.get("water_clipped"):
        report.error("no-source", "raw/water.geojsonl is missing, so the water's sources cannot be read")

    _check_source_json(raw, city, report)
    return report


def _check_source_json(raw, city, report):
    path = os.path.join(raw, "source.json")
    try:
        with open(path, encoding="utf-8") as fh:
            doc = json.load(fh)
    except OSError:
        report.error("source-json", "raw/source.json is missing")
        return
    except json.JSONDecodeError as e:
        report.error("source-json", f"raw/source.json is not valid JSON ({e.msg})")
        return
    for key, kind in SOURCE_FIELDS.items():
        if not isinstance(doc.get(key), kind):
            report.error("source-json", f"raw/source.json: \"{key}\" is missing or not a {kind.__name__}")
    minx, miny, maxx, maxy = city["bbox"]
    if doc.get("bbox") != {"minLon": minx, "minLat": miny, "maxLon": maxx, "maxLat": maxy}:
        report.error("source-json", f"raw/source.json: bbox {doc.get('bbox')} is not the config's {list(city['bbox'])}")
    if doc.get("origin") != {"lon": city["origin"][0], "lat": city["origin"][1]}:
        report.error("source-json", f"raw/source.json: origin {doc.get('origin')} is not the config's {list(city['origin'])}")
    if doc.get("landmarkMinHeight") != city.get("landmarkMinHeight"):
        report.error("source-json", f"raw/source.json: landmarkMinHeight {doc.get('landmarkMinHeight')} is not the "
                                    f"config's {city.get('landmarkMinHeight')}")
    listed = {(e.get("dataset"), e.get("license")) for e in doc.get("licences") or [] if isinstance(e, dict)}
    for key in sorted(report.licences):
        if key not in listed:
            report.error("not-credited", f"raw/source.json: licences does not list {key[0]!r} under {key[1]!r}")


def main(argv):
    if len(argv) != 3:
        print("usage: (from Tools/) python3 -m mapgen.validate <city-dir> <config-id-or-path>", file=sys.stderr)
        return 2
    from mapgen import cityconfig
    try:
        city = cityconfig.load(argv[2] if argv[2].endswith(".json")
                               else os.path.join(cityconfig.CITIES_DIR, argv[2] + ".json"))
    except cityconfig.ConfigError as e:
        print(f"bad city config: {e}", file=sys.stderr)
        return 2
    report = validate(argv[1], city)
    print(report.text())
    return 0 if report.ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
