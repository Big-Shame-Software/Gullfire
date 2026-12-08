"""City configs: one JSON file per map in Tools/city-configs/<id>.json (format gullfire-city/1).

A config names the map and its box, and says where its data comes from:

    {
      "format": "gullfire-city/1",
      "id": "chicago",                 the file name without .json
      "name": "Chicago",               the package folder and the city name in source.json
      "bbox": [minLon, minLat, maxLon, maxLat],
      "origin": [lon, lat],            the centre of the local frame; inside the box
      "river": "Donaukanal",           optional: the river the River route follows
      "landmarkMinHeight": 60,         optional: metres; a named building this tall is a landmark (default 150, D-0055)
      "landMask": "land.geojson",      optional, converter maps only: roads are kept only on this land (D-0081;
                                       mapgen/landmask.py); relative to the config file's folder, or absolute
      "note": "...",                   optional: free text for people
      "source": {"adapter": "overture", ...}
    }

The "source" block belongs to the adapter it names; this module checks only that it names one.
Standard library only, so it also runs under python -I with nothing installed.
"""
import json
import math
import os

FORMAT = "gullfire-city/1"
CITIES_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "city-configs"))
KEYS = {"format", "id", "name", "bbox", "origin", "river", "landmarkMinHeight", "landMask", "note", "source"}


class ConfigError(ValueError):
    """A city config that is missing, unreadable or wrong. The message names the file and the problem."""


def _number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def check(doc, where, expected_id=None):
    """Return the config as the tools use it (bbox and origin as tuples), or raise ConfigError."""
    def fail(msg):
        raise ConfigError(f"{where}: {msg}")

    if not isinstance(doc, dict):
        fail("the file must hold one JSON object")
    unknown = sorted(set(doc) - KEYS)
    if unknown:
        fail(f"unknown key(s): {', '.join(unknown)}")
    if doc.get("format") != FORMAT:
        fail(f'"format" must be "{FORMAT}"')
    cid = doc.get("id")
    if not isinstance(cid, str) or not cid:
        fail('"id" must be a non-empty string')
    if expected_id is not None and cid != expected_id:
        fail(f'"id" is {cid!r} but the file is named {expected_id}.json')
    name = doc.get("name")
    if not isinstance(name, str) or not name or "/" in name or name.startswith("."):
        fail('"name" must be a folder name: not empty, no "/", not starting with "."')
    bbox = doc.get("bbox")
    if not (isinstance(bbox, list) and len(bbox) == 4 and all(_number(v) for v in bbox)):
        fail('"bbox" must be [minLon, minLat, maxLon, maxLat], four numbers')
    minx, miny, maxx, maxy = bbox
    if not (-180 <= minx < maxx <= 180):
        fail(f'"bbox" longitudes must be within -180..180 with min < max (got {minx}, {maxx})')
    if not (-90 <= miny < maxy <= 90):
        fail(f'"bbox" latitudes must be within -90..90 with min < max (got {miny}, {maxy})')
    origin = doc.get("origin")
    if not (isinstance(origin, list) and len(origin) == 2 and all(_number(v) for v in origin)):
        fail('"origin" must be [lon, lat], two numbers')
    if not (minx <= origin[0] <= maxx and miny <= origin[1] <= maxy):
        fail(f'"origin" {origin} is outside "bbox" {bbox}')
    if "river" in doc and (not isinstance(doc["river"], str) or not doc["river"]):
        fail('"river", when given, must be a non-empty string')
    if "landmarkMinHeight" in doc:
        lm = doc["landmarkMinHeight"]
        if not _number(lm) or not 0 < lm <= 1000:
            fail('"landmarkMinHeight", when given, must be a number of metres above 0 and at most 1000')
    if "landMask" in doc and (not isinstance(doc["landMask"], str) or not doc["landMask"]):
        fail('"landMask", when given, must be the path of a GeoJSON file')
    if "note" in doc and not isinstance(doc["note"], str):
        fail('"note", when given, must be a string')
    source = doc.get("source")
    if not isinstance(source, dict) or not isinstance(source.get("adapter"), str) or not source["adapter"]:
        fail('"source" must be an object naming its "adapter"')
    if "landMask" in doc and source["adapter"] == "overture":
        fail('"landMask" works only with converter maps, not with "adapter": "overture"')

    city = {"name": name, "bbox": tuple(bbox), "origin": tuple(origin)}
    if "river" in doc:
        city["river"] = doc["river"]
    if "landmarkMinHeight" in doc:
        city["landmarkMinHeight"] = float(doc["landmarkMinHeight"])
    if "landMask" in doc:
        city["landMask"] = doc["landMask"]
    city["id"] = cid
    city["source"] = source
    return city


def load(path):
    """Load and check one config file."""
    base = os.path.basename(path)
    if not base.endswith(".json"):
        raise ConfigError(f"{path}: a city config must be a .json file")
    try:
        with open(path, encoding="utf-8") as fh:
            doc = json.load(fh)
    except OSError as e:
        raise ConfigError(f"{path}: cannot read it ({e.strerror})") from None
    except json.JSONDecodeError as e:
        raise ConfigError(f"{path}: not valid JSON (line {e.lineno}, column {e.colno}: {e.msg})") from None
    city = check(doc, path, expected_id=base[:-len(".json")])
    city["config_dir"] = os.path.dirname(os.path.abspath(path))   # adapters resolve relative input paths against it
    return city


def load_all(folder=CITIES_DIR):
    """Every config in the folder, keyed by id, in file-name order."""
    cities = {}
    for base in sorted(os.listdir(folder)):
        if base.endswith(".json") and not base.startswith("."):
            city = load(os.path.join(folder, base))
            cities[city["id"]] = city
    return cities


def _declared_adapter(path):
    """The adapter a config file names, read without checking anything else (None when unreadable)."""
    try:
        with open(path, encoding="utf-8") as fh:
            src = json.load(fh).get("source")
        return src.get("adapter") if isinstance(src, dict) else None
    except (OSError, ValueError, AttributeError):
        return None


def by_adapter(adapter, folder=CITIES_DIR):
    """The configs whose source names this adapter, keyed by id, in file-name order.

    A config that plainly names another adapter is skipped without being checked, so a broken converter
    config cannot stop fetch_city.py from building the Overture maps. Any other bad file is still an error."""
    cities = {}
    for base in sorted(os.listdir(folder)):
        if not base.endswith(".json") or base.startswith("."):
            continue
        path = os.path.join(folder, base)
        declared = _declared_adapter(path)
        if declared is not None and declared != adapter:
            continue
        city = load(path)
        if city["source"]["adapter"] == adapter:
            cities[city["id"]] = city
    return cities
