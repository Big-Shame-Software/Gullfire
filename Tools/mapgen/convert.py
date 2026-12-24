"""The converter's core: run a city config's adapter into <city-dir>/raw, then the shared steps
(water clipping, river chains, the licence scan and source.json), then validation.

It writes only raw/ and routes/river_chains.json. Packing and the routes are the existing build steps.

The converter owns a raw/ folder only when it made it: raw/.converter marks it. It refuses to write into a
raw/ that is not empty and has no marker (an Overture download, a hand-made folder, anything else), so it
can never overwrite data it did not write. In a folder it owns, it deletes its previous outputs first, so a
failed run never leaves old and new layers mixed: after a failure, raw/ has no source.json and cannot be packed.
"""
import datetime
import json
import os
import shutil

from mapgen import discovery, landmask, rawdir, validate

LAYERS = ["building", "building_part", "water", "segment"]     # as fetch_city.py records them in source.json
MARKER = ".converter"
OUTPUTS = ["building.geojsonl", "building_part.geojsonl", "segment.geojsonl", "water.geojsonl",
           "water_clipped.geojsonl", "division_area.geojsonl", "division.geojsonl", "source.json",
           landmask.COPY_NAME]


class ConvertError(Exception):
    """The conversion stopped. The message says why."""


def default_release(adapter_id, licences):
    datasets = sorted({str(e["dataset"]) for e in licences})
    return f"none: {adapter_id} ({', '.join(datasets) or 'no sources'})"


def claim(city_dir):
    """Make sure the converter may write <city_dir>/raw, mark it, and clear the converter's old outputs."""
    raw = os.path.join(city_dir, "raw")
    if os.path.isdir(raw) and os.listdir(raw) and not os.path.isfile(os.path.join(raw, MARKER)):
        what = ("an Overture download (.state files)" if any(b.endswith(".geojsonl.state") for b in os.listdir(raw))
                else "files the converter did not write")
        raise ConvertError(f"{raw} holds {what}. The converter will not write over it; choose another folder "
                           "(--out) or another map name")
    os.makedirs(raw, exist_ok=True)
    with open(os.path.join(raw, MARKER), "w") as fh:
        fh.write("Written by Tools/convert_city.py. The converter replaces this folder's map files on every run.\n")
    for base in os.listdir(raw):
        if base in OUTPUTS or base.endswith(".partial"):
            os.remove(os.path.join(raw, base))
    chains = os.path.join(city_dir, "routes", "river_chains.json")
    if os.path.isfile(chains):
        os.remove(chains)
    return raw


def run(city, city_dir, adapters=None, log=print):
    """Convert one city. Returns (adapter report, validation Report). Raises ConvertError."""
    adapter_id = city["source"]["adapter"]
    if adapter_id == "overture":
        raise ConvertError(f"{city['id']} is an Overture map; build it with Tools/build_city.sh or Tools/fetch_city.py")
    if adapters is None:
        try:
            adapters = discovery.discover()
        except discovery.AdapterError as e:
            raise ConvertError(str(e)) from None
    if adapter_id not in adapters:
        raise ConvertError(f"no adapter {adapter_id!r} (adapters found: {', '.join(sorted(adapters)) or 'none'})")
    adapter = adapters[adapter_id]
    if getattr(adapter, "kind", "city") != "city":
        raise ConvertError(f"{adapter.id} is a {adapter.kind} adapter; build terrain maps with Tools/convert_terrain.py")
    mask_path = mask = None
    if city.get("landMask"):
        mask_path = city["landMask"]
        if not os.path.isabs(mask_path):
            mask_path = os.path.join(city.get("config_dir") or os.getcwd(), mask_path)
        try:
            mask = landmask.load(mask_path)        # before claim(), so a bad mask leaves raw/ as it was
        except landmask.MaskError as e:
            raise ConvertError(str(e)) from None
    raw = claim(city_dir)

    log(f"==> {adapter.id} ({adapter.tag}{', private' if adapter.private else ''}): writing {raw}")
    try:
        report = adapter.convert(city, raw)
    except Exception as e:  # an adapter's refusal (ValueError) or a crash; either way a message, not a traceback
        kind = "" if isinstance(e, (ValueError, OSError)) else f"{type(e).__name__}: "
        raise ConvertError(f"{adapter.id}: {kind}{e}") from None
    for layer, stats in report.get("layers", {}).items():
        log(f"    {layer}: " + ", ".join(f"{k} {v}" for k, v in stats.items()))

    log("==> water, river chains, credits")
    src = city["source"]
    try:
        to_local = rawdir.local_frame(city["origin"])
        rawdir.clip_water(city, raw, to_local)
        mask_report = None
        if mask is not None:
            log("==> land mask: roads")
            try:
                mask_report = landmask.clip_segments(raw, mask, to_local)
                shutil.copyfile(mask_path, os.path.join(raw, landmask.COPY_NAME))
            except Exception as e:
                raise ConvertError(f"the land mask step failed on {raw}/segment.geojsonl ({type(e).__name__}: {e}). Check "
                                   "the road layer's geometry and the mask file") from None
            log("    segments: " + ", ".join(f"{k} {v}" for k, v in mask_report.items()))
        chains = rawdir.derive_river(city, raw, to_local, city_dir)
        licences = rawdir.scan_licences(raw)
        attribution = rawdir.attribution(licences, prefix=src.get("attribution", ""), unstated_text="Includes {} data.")
    except ConvertError:                    # the land mask step's own message
        raise
    except SystemExit as e:                 # river_path's refusals
        raise ConvertError(str(e)) from None
    except Exception as e:                  # for example invalid water polygons, or a malformed "sources" entry
        raise ConvertError(f"the shared steps failed on {raw} ({type(e).__name__}: {e}). Check the water layer's "
                           "geometry and every feature's \"sources\"") from None
    minx, miny, maxx, maxy = city["bbox"]
    source = {
        "city": city["name"],
        "bbox": {"minLon": minx, "minLat": miny, "maxLon": maxx, "maxLat": maxy},
        "origin": {"lon": city["origin"][0], "lat": city["origin"][1]},
        "overtureRelease": src.get("release") or default_release(adapter.id, licences),
        "generatedUtc": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
        "layers": LAYERS,
        "attribution": attribution,
        "licences": licences,
        "riverChains": chains,
        "converter": {"adapter": adapter.id, "config": city["id"]},
    }
    if "landmarkMinHeight" in city:          # D-0055: the map's own landmark height, read by gullfire-pack
        source["landmarkMinHeight"] = city["landmarkMinHeight"]
    if mask_report is not None:               # D-0081: what the land mask cut, for the record; nothing reads it
        source["landMask"] = {"file": landmask.COPY_NAME, "sha256": landmask.sha256(mask_path), "segments": mask_report}
    rawdir.write_source(raw, source)
    report["notes"] = list(report.get("notes") or []) + route_notes(city_dir)    # the adapter's own notes first
    for note in report["notes"]:
        log(f"note: {note}")

    log("==> validate")
    checked = validate.validate(city_dir, city)
    log(checked.text())
    return report, checked


def route_notes(city_dir):
    """What the river chains mean for the Scenic and River routes (build steps 3 and 4)."""
    with open(os.path.join(city_dir, "routes", "river_chains.json"), encoding="utf-8") as fh:
        doc = json.load(fh)
    if doc.get("path"):
        return []
    if not doc.get("chains"):
        return ["no river or canal lines in the box, so there is no River route and no Scenic route "
                "(both start from the river). Flying by hand and endless flight do not need one"]
    return ["the config names no \"river\", so the routes use Chicago's rule (a branch and a main stem meeting at a fork). "
            "If this map's rivers are not shaped that way, the Scenic and River routes will not build; name the "
            "river in the config (\"river\": \"<name>\") to follow it instead"]
