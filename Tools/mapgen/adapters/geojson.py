"""GeoJSON and GeoJSON Lines in, Overture-shaped GeoJSON Lines out (raw/<layer>.geojsonl).

The config's "source" block:

    "source": {
      "adapter": "geojson",
      "frame": "lonlat",               or "local": coordinates are metres east and north of "origin" (D-0029)
      "release": "...",                optional: written as source.json's overtureRelease
      "attribution": "...",            optional: opens the credit line (default: none)
      "allowUnstated": ["..."],        datasets that have no licence on purpose
      "heightCap": 600,                optional: heights above this many metres are cut to it (and counted)
      "layers": {
        "building":      {LAYER},      required
        "building_part": {LAYER},      optional: an empty file is written when absent
        "segment":       {LAYER},      required
        "water":         {LAYER},      required (may be an empty file)
        "division_area": {LAYER},      optional
        "division":      {LAYER}       optional
      }
    }

    LAYER = {
      "path": "data/buildings.geojson",     relative to the config file's folder, or absolute; .geojson / .json
                                            hold one FeatureCollection or Feature; .geojsonl / .geojsons /
                                            .geojsonseq / .jsonl / .ndjson hold one feature per line
      "id": "BIN",                          optional: the property that holds the feature's id
      "properties": {                       optional: target <- source, both dot paths into "properties"
        "height": {"from": "heightroof", "scale": 0.3048},
        "names.primary": "name",
        "subtype": {"value": "road"}
      },
      "keep": true,                         keep the input's other properties (default true)
      "dataset": "NYC Building Footprints",  stamped into "sources" when a feature has none
      "license": "..."                      null when the dataset has no licence (then list it in allowUnstated)
    }

A feature that needs no change (it already has an id and sources, no mapping changes a value, no cap
applies, frame lonlat) is written as the very same line it came in on, byte for byte. That keeps an
Overture-shaped input identical through the converter. Any other feature is written as compact JSON.
A feature with no id gets "<layer>-<line or index>", stable for the same input.

Refused, naming the file and line: a CRS other than WGS84 lon/lat; a coordinate outside lon/lat range
(after the local frame, if any); a line that is not JSON or not a Feature; a missing input file.
"""
import copy
import json
import math
import os

ID = "geojson"
TAG = "public"
SUMMARY = "GeoJSON or GeoJSON Lines per layer, with a property mapping"

LAYERS = ("building", "building_part", "segment", "water", "division_area", "division")
REQUIRED = ("building", "segment", "water")
NUMERIC = ("height", "min_height", "num_floors")
LINES_EXT = (".geojsonl", ".geojsons", ".geojsonseq", ".jsonl", ".ndjson")
DOC_EXT = (".geojson", ".json")
WGS84 = ("urn:ogc:def:crs:OGC:1.3:CRS84", "urn:ogc:def:crs:OGC::CRS84", "EPSG:4326", "urn:ogc:def:crs:EPSG::4326")
LAYER_KEYS = {"path", "id", "properties", "keep", "dataset", "license"}
SOURCE_KEYS = {"adapter", "frame", "release", "attribution", "allowUnstated", "heightCap", "layers"}


class InputError(ValueError):
    """Input the adapter will not convert. The message names the file and, where it can, the line."""


def _layers(config, source_keys=SOURCE_KEYS, allowed=LAYERS, required=REQUIRED):
    """Check the source block and return its layers. The mesh adapters call this with their own keys and layers."""
    src = config["source"]
    unknown = sorted(set(src) - source_keys)
    if unknown:
        raise InputError(f"source: unknown key(s) {', '.join(unknown)}")
    layers = src.get("layers", {} if not required else None)
    if not isinstance(layers, dict):
        raise InputError('source.layers must be an object naming each layer\'s input')
    for name in layers:
        if name not in allowed:
            raise InputError(f"source.layers: unknown layer {name!r} (layers: {', '.join(allowed)})")
        bad = sorted(set(layers[name]) - LAYER_KEYS)
        if bad:
            raise InputError(f"source.layers.{name}: unknown key(s) {', '.join(bad)}")
        if not isinstance(layers[name].get("path"), str):
            raise InputError(f"source.layers.{name}.path must be a file path")
    for name in required:
        if name not in layers:
            raise InputError(f"source.layers.{name} is required")
    frame = src.get("frame", "lonlat")
    if frame not in ("lonlat", "local"):
        raise InputError('source.frame must be "lonlat" or "local"')
    cap = src.get("heightCap")
    if cap is not None and not (isinstance(cap, (int, float)) and not isinstance(cap, bool) and 0 < cap <= 1000):
        raise InputError("source.heightCap must be a number of metres, above 0 and at most 1000")
    return layers


def sources(config):
    """The datasets and licences the config stamps, one entry per distinct pair."""
    seen = []
    for name, spec in _layers(config).items():
        if spec.get("dataset"):
            pair = {"dataset": spec["dataset"], "license": spec.get("license")}
            if pair not in seen:
                seen.append(pair)
    return seen


def _resolve(config, path):
    path = os.path.expanduser(path)
    if not os.path.isabs(path):
        path = os.path.join(config.get("config_dir", os.getcwd()), path)
    return path


def _get(props, dotted):
    cur = props
    for key in dotted.split("."):
        if not isinstance(cur, dict) or key not in cur:
            return None, False
        cur = cur[key]
    return cur, True


def _set(props, dotted, value):
    """Set a dot path; return True when it changed what was there."""
    keys = dotted.split(".")
    cur = props
    for key in keys[:-1]:
        if not isinstance(cur.get(key), dict):
            cur[key] = {}
        cur = cur[key]
    if keys[-1] in cur and cur[keys[-1]] == value and type(cur[keys[-1]]) is type(value):
        return False
    cur[keys[-1]] = value
    return True


def _number(v, where, target):
    if isinstance(v, bool):
        raise InputError(f"{where}: {target} is {v!r}, not a number")
    if isinstance(v, (int, float)):
        return v
    if isinstance(v, str):
        text = v.strip()
        if not text:
            return None
        try:
            return float(text)
        except ValueError:
            pass
    raise InputError(f"{where}: {target} is {v!r}, not a number")


def _map_value(spec, props, target, where):
    """The value a mapping entry gives, and whether it gives one at all."""
    if isinstance(spec, str):
        spec = {"from": spec}
    if not isinstance(spec, dict) or not ({"from", "value"} & set(spec)):
        raise InputError(f"{where}: the mapping for {target} must be a property name, or an object with \"from\" or \"value\"")
    if "value" in spec:
        return spec["value"], True
    value, found = _get(props, spec["from"])
    if not found or value is None:
        if "default" in spec:
            return spec["default"], True
        return None, False
    if "scale" in spec or target in NUMERIC:
        value = _number(value, where, target)
        if value is None:
            return (spec["default"], True) if "default" in spec else (None, False)
        if "scale" in spec:
            value = value * spec["scale"]
    return value, True


def _crs_ok(crs):
    name = (crs.get("properties") or {}).get("name") if isinstance(crs, dict) else None
    return isinstance(name, str) and name in WGS84


def _transform(coords, fn):
    if isinstance(coords, list) and coords and isinstance(coords[0], (int, float)) and not isinstance(coords[0], bool):
        return fn(coords)
    if isinstance(coords, list):
        return [_transform(c, fn) for c in coords]
    return coords


def _check_range(coords, where):
    def check(p):
        if len(p) < 2 or not all(isinstance(v, (int, float)) and math.isfinite(v) for v in p[:2]):
            raise InputError(f"{where}: coordinate {p!r} is not finite numbers")
        if not (-180 <= p[0] <= 180 and -90 <= p[1] <= 90):
            raise InputError(f"{where}: coordinate {p[0]}, {p[1]} is outside lon/lat range. Projected data must be "
                             "converted to WGS84 lon/lat first, or use \"frame\": \"local\" for metres about the origin")
        return p
    _transform(coords, check)


def _local_to_lonlat(origin):
    """The inverse of rawdir.local_frame: metres east/north about origin -> lon/lat."""
    lon0, lat0 = origin
    kx = math.cos(math.radians(lat0)) * 111320.0
    ky = 110574.0
    return lambda p: [lon0 + p[0] / kx, lat0 + p[1] / ky] + list(p[2:])


def _features(path, label):
    """Yield (where, number, raw line or None, feature). number is the line number in a lines file and the
    feature's position in a document; generated ids use it, so they stay the same for the same input."""
    lower = path.lower()
    if lower.endswith(LINES_EXT):
        with open(path, encoding="utf-8", newline="") as fh:
            for n, line in enumerate(fh, 1):
                body = line.lstrip("\x1e")          # RFC 8142 record separators
                if not body.strip():
                    continue
                where = f"{label} line {n}"
                try:
                    feat = json.loads(body)
                except json.JSONDecodeError as e:
                    raise InputError(f"{where}: not JSON ({e.msg})") from None
                keep_line = line if line.endswith("\n") and line == body else None
                yield where, n, keep_line, feat
    elif lower.endswith(DOC_EXT):
        with open(path, encoding="utf-8") as fh:
            try:
                doc = json.load(fh)
            except json.JSONDecodeError as e:
                raise InputError(f"{label}: not JSON (line {e.lineno}: {e.msg})") from None
        if isinstance(doc, dict) and "crs" in doc and not _crs_ok(doc["crs"]):
            raise InputError(f"{label}: declares a CRS other than WGS84 lon/lat ({json.dumps(doc['crs'])[:80]})")
        if isinstance(doc, dict) and doc.get("type") == "FeatureCollection" and isinstance(doc.get("features"), list):
            for i, feat in enumerate(doc["features"], 1):
                yield f"{label} feature {i}", i, None, feat
        elif isinstance(doc, dict) and doc.get("type") == "Feature":
            yield f"{label} feature 1", 1, None, doc
        else:
            raise InputError(f"{label}: must hold a FeatureCollection or a Feature")
    else:
        raise InputError(f"{label}: unknown file type; use {', '.join(DOC_EXT + LINES_EXT)}")


def empty_stats():
    return {"features": 0, "unchanged": 0, "generatedIds": 0, "stamped": 0, "capped": 0}


def convert(config, raw_dir):
    """Write raw/<layer>.geojsonl for each configured layer (and an empty building_part when none is given).

    Returns {"layers": {layer: {"features", "unchanged", "generatedIds", "stamped", "capped"}}, "inputs": {...}}."""
    layers = _layers(config)
    report = {"layers": {}, "inputs": {}}
    os.makedirs(raw_dir, exist_ok=True)
    if "building_part" not in layers:
        open(os.path.join(raw_dir, "building_part.geojsonl"), "w").close()
        report["layers"]["building_part"] = empty_stats()
    write_layers(config, raw_dir, layers, report)
    return report


def write_layers(config, raw_dir, layers, report):
    """Write raw/<layer>.geojsonl for each layer in `layers` (already checked by _layers), filling `report`."""
    src = config["source"]
    to_lonlat = _local_to_lonlat(config["origin"]) if src.get("frame", "lonlat") == "local" else None
    cap = src.get("heightCap")
    for name in LAYERS:
        out_path = os.path.join(raw_dir, f"{name}.geojsonl")
        if name not in layers:
            continue
        spec = layers[name]
        path = _resolve(config, spec["path"])
        if not os.path.isfile(path):
            raise InputError(f"source.layers.{name}.path: {path} is not a file")
        report["inputs"][name] = path
        stats = empty_stats()
        mapping = spec.get("properties") or {}
        keep = spec.get("keep", True)
        partial = out_path + ".partial"
        try:
            with open(partial, "w", encoding="utf-8", newline="") as out:
                ids, generated = set(), set()
                for where, number, line, feat in _features(path, os.path.basename(path)):
                    if not isinstance(feat, dict) or feat.get("type") != "Feature":
                        raise InputError(f"{where}: not a GeoJSON Feature")
                    if "crs" in feat and not _crs_ok(feat["crs"]):
                        raise InputError(f"{where}: declares a CRS other than WGS84 lon/lat")
                    stats["features"] += 1
                    new = feat
                    changed = line is None
                    props = new.get("properties")
                    if not isinstance(props, dict):
                        props = {}
                        new["properties"] = props
                        changed = True
                    original = copy.deepcopy(props)     # mappings read the input as it came, not as it is being changed
                    if not keep:
                        props = {k: props[k] for k in ("sources",) if k in props}
                        new["properties"] = props
                        changed = True
                    for target, entry in mapping.items():
                        value, found = _map_value(entry, original, target, where)
                        if found and _set(props, target, value):
                            changed = True
                    if spec.get("id"):
                        value, found = _get(original, spec["id"])
                        if found and value not in (None, ""):
                            if not isinstance(value, (str, int)) or isinstance(value, bool):
                                raise InputError(f"{where}: id property {spec['id']} is {value!r}; an id must be a string or a whole number")
                            if new.get("id") != str(value):
                                new["id"] = str(value)
                                changed = True
                    fid = new.get("id")
                    if fid not in (None, "") and not isinstance(fid, str):
                        if not isinstance(fid, int) or isinstance(fid, bool):
                            raise InputError(f"{where}: id is {fid!r}; an id must be a string or a whole number")
                        new["id"] = str(fid)            # the packer reads only string ids
                        changed = True
                    if new.get("id") in (None, ""):
                        new["id"] = f"{name}-{number}"
                        if new["id"] in ids:
                            raise InputError(f"{where}: the generated id {new['id']!r} is already used by a feature in "
                                             f"the input. Name the layer's id property in the config (\"id\")")
                        generated.add(new["id"])
                        stats["generatedIds"] += 1
                        changed = True
                    elif new["id"] in generated:
                        raise InputError(f"{where}: id {new['id']!r} is the same as an id generated for an earlier "
                                         "feature without one. Name the layer's id property in the config (\"id\")")
                    ids.add(new["id"])
                    if not props.get("sources") and spec.get("dataset"):
                        stamp = {"dataset": spec["dataset"]}
                        if spec.get("license"):
                            stamp["license"] = spec["license"]
                        props["sources"] = [stamp]
                        stats["stamped"] += 1
                        changed = True
                    if cap is not None:
                        for key in ("height", "min_height"):
                            v = props.get(key)
                            if isinstance(v, (int, float)) and not isinstance(v, bool) and v > cap:
                                props[key] = cap
                                stats["capped"] += 1
                                changed = True
                    geom = new.get("geometry")
                    if not isinstance(geom, dict) or not geom.get("type") or "coordinates" not in geom:
                        raise InputError(f"{where}: has no geometry (or a geometry without coordinates)")
                    if to_lonlat is not None:
                        geom["coordinates"] = _transform(geom["coordinates"], to_lonlat)
                        changed = True
                    _check_range(geom["coordinates"], where)
                    if changed:
                        out.write(json.dumps(new, separators=(",", ":"), ensure_ascii=False) + "\n")
                    else:
                        out.write(line)
                        stats["unchanged"] += 1
            os.replace(partial, out_path)
        except BaseException:
            if os.path.exists(partial):
                os.remove(partial)
            raise
        report["layers"][name] = stats
    return report
