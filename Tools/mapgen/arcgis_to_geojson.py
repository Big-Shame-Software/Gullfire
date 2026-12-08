#!/usr/bin/env python3
"""Download one layer of an ArcGIS feature service, inside a box, as GeoJSON in WGS84 lon/lat.

    python3 -I Tools/mapgen/arcgis_to_geojson.py <layer URL> <out.geojson> --bbox W S E N \\
        [--where "HEIGHT > 0"] [--fields HEIGHT,NAME] [--dataset "<name>" --license <id>] [--large]

Much public GIS data in the United States (federal agencies, states, cities) is published as ArcGIS REST
services. <layer URL> ends in /FeatureServer/<n> or /MapServer/<n>, for example
https://services2.arcgis.com/FiaPA4ga0iQKduv3/ArcGIS/rest/services/USA_Structures_View/FeatureServer/0

What it does:
1. Reads the layer's description (name, record limit, whether it can answer in GeoJSON) and prints it, with
   the layer's copyright text and, when the service names an ArcGIS Online item, that item's licence text.
   Read it yourself: this tool does not decide whether you may use the data.
2. Asks for the ids of the features that touch the box (and match --where), then fetches them in batches
   (--batch, at most the layer's record limit) as GeoJSON with outSR=4326. Batching by id works whether or
   not the server supports paging.
3. Drops features lying wholly outside the box (a server that keeps its data in another grid widens the box a
   little when it projects it), then writes one FeatureCollection. With --dataset and --license, each feature gets
   "sources": [{"dataset": ..., "license": ...}] for the converter's credits.
On HTTP 429 or 5xx, or a dropped connection, it waits 5 s (or the server's Retry-After) and doubles the wait,
up to six tries. More than 200,000 features is refused unless --large is given. If the server returns fewer
features than it listed, the tool stops without writing (--allow-short writes the incomplete file and says
so). When no item licence can be found it says why: read the publisher's own terms then. Standard library only.
"""
import argparse
import html
import json
import re
import time
import urllib.error
import urllib.parse
import urllib.request


def say(msg):
    """Print one progress line at once, also when the output is a file or a pipe."""
    print(msg, flush=True)


USER_AGENT = "gullfire-mapgen/1.6 (map converter; one-off download)"
MAX_FEATURES = 200000
MAX_RESPONSE = 200 * 1024 * 1024          # refuse a single answer larger than this
RETRY = (429, 500, 502, 503, 504)


def clean(text, limit=500):
    """Server text made safe to print: no control characters, no HTML tags, one line, at most `limit` chars."""
    t = html.unescape(re.sub(r"<[^>]+>", " ", str(text or "")))
    t = re.sub(r"\s+", " ", re.sub(r"[\x00-\x1f\x7f]", " ", t)).strip()
    return t if len(t) <= limit else t[:limit] + "..."


def request(url, params=None, tries=6, first_wait=5, log=say):
    """GET (no params) or POST form params; returns the parsed JSON object. Raises SystemExit on a final failure."""
    data = urllib.parse.urlencode(params).encode() if params else None
    wait = first_wait
    for attempt in range(1, tries + 1):
        req = urllib.request.Request(url, data=data, headers={"User-Agent": USER_AGENT})
        pause = wait
        try:
            with urllib.request.urlopen(req, timeout=300) as r:
                body = r.read(MAX_RESPONSE + 1)
            if len(body) > MAX_RESPONSE:
                raise SystemExit(f"{url}: the answer is over {MAX_RESPONSE // (1024 * 1024)} MB; use a smaller --batch")
            doc = json.loads(body)
            if not isinstance(doc, dict):
                raise SystemExit(f"{url}: the answer is not a JSON object")
            if "error" in doc:
                err = doc["error"] if isinstance(doc["error"], dict) else {"message": doc["error"]}
                code = err.get("code")
                if code in RETRY and attempt < tries:
                    log(f"  server error {code}: {clean(err.get('message'))}; waiting {wait} s")
                    time.sleep(wait)
                    wait *= 2
                    continue
                raise SystemExit(f"{url}: server error {code}: {clean(err.get('message'))} "
                                 f"{clean(err.get('details') or '')}")
            return doc
        except urllib.error.HTTPError as e:
            if e.code not in RETRY or attempt == tries:
                raise SystemExit(f"{url}: HTTP {e.code}") from None
            after = (e.headers.get("Retry-After") or "").strip() if e.headers else ""
            if after.isdigit():
                pause = max(wait, min(int(after), 600))
            log(f"  HTTP {e.code}; waiting {pause} s")
        except (OSError, ValueError) as e:      # URLError, timeouts and resets; a body that is not JSON
            if attempt == tries:
                raise SystemExit(f"{url}: {e}") from None
            log(f"  {clean(e)}; waiting {pause} s")
        time.sleep(pause)
        wait *= 2


def licence_text(layer_url, log=say):
    """The service item's licence and credit, or (None, why) when they can't be found."""
    service = layer_url.rsplit("/", 1)[0]
    try:
        sdoc = request(service + "?f=json", tries=2, log=log)
    except SystemExit as e:
        return None, f"the service description could not be read ({e})"
    item = str(sdoc.get("serviceItemId") or "")
    if not re.fullmatch(r"[0-9a-fA-F]{32}", item):
        return None, "the service names no ArcGIS Online item"
    try:
        idoc = request(f"https://www.arcgis.com/sharing/rest/content/items/{item}?f=json", tries=2, log=log)
    except SystemExit as e:
        return None, f"its item {item} could not be read on arcgis.com ({e}); a portal of its own may hold it"
    return {"item": item, "title": clean(idoc.get("title")), "licence": clean(idoc.get("licenseInfo"), 2000),
            "credit": clean(idoc.get("accessInformation"))}, None


def _coords(g):
    """Every [x, y] position in a GeoJSON geometry."""
    if not isinstance(g, dict):
        return
    if g.get("type") == "GeometryCollection":
        for sub in g.get("geometries") or []:
            yield from _coords(sub)
        return

    def walk(c):
        if isinstance(c, (list, tuple)) and c and isinstance(c[0], (int, float)):
            yield c
        elif isinstance(c, (list, tuple)):
            for x in c:
                yield from walk(x)
    yield from walk(g.get("coordinates"))


def touches(geometry, bbox):
    """False when the geometry's bounding box lies wholly outside bbox (W, S, E, N); True otherwise, and for a
    feature with no geometry (kept for the caller to judge)."""
    pts = [p for p in _coords(geometry) if len(p) >= 2]
    if not pts:
        return True
    w, s, e, n = bbox
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    return not (max(xs) < w or min(xs) > e or max(ys) < s or min(ys) > n)


def layer_url_ok(layer_url):
    u = urllib.parse.urlsplit(layer_url.strip())
    if u.scheme not in ("http", "https") or not u.netloc:
        raise SystemExit(f"{layer_url}: give an http(s) URL of a layer, ending in /FeatureServer/<n> or /MapServer/<n>")
    if u.query or u.fragment:
        raise SystemExit(f"{layer_url}: leave out the ?query part; the tool adds its own")
    return urllib.parse.urlunsplit((u.scheme, u.netloc, u.path.rstrip("/"), "", ""))


def download(layer_url, bbox, where="1=1", fields="*", batch=None, large=False, dataset=None, license=None,
             log=say, sleep_between=0.5, allow_short=False):
    layer_url = layer_url_ok(layer_url)
    info = request(layer_url + "?f=json", log=log)
    if not isinstance(info.get("fields"), list):
        raise SystemExit(f"{layer_url}: not a feature layer (no fields); the URL should end in /FeatureServer/<n> "
                         f"or /MapServer/<n>")
    formats = str(info.get("supportedQueryFormats") or "").lower()
    if "geojson" not in formats:
        raise SystemExit(f"{layer_url}: the server does not answer in GeoJSON (formats: {formats or 'none listed'}). "
                         f"If this is a MapServer layer, look for a FeatureServer version of the same service.")
    try:
        limit = max(1, int(info.get("maxRecordCount") or 1000))
    except (TypeError, ValueError):
        limit = 1000
    size = min(batch or limit, limit)
    log(f"layer: {clean(info.get('name'))} ({clean(info.get('geometryType'))}), record limit {limit}")
    if info.get("copyrightText"):
        log(f"copyright text: {clean(info['copyrightText'])}")
    lic, why = licence_text(layer_url, log=log)
    if lic:
        log(f"item {lic['item']} ({lic['title']}): licence: {lic['licence'] or '(none stated on the item)'}")
        if lic["credit"]:
            log(f"  credit: {lic['credit']}")
    else:
        log(f"no item licence found: {why}. Read the publisher's own terms page yourself before you use the data.")
    w, s, e, n = bbox
    geom = {"geometry": f"{w},{s},{e},{n}", "geometryType": "esriGeometryEnvelope", "inSR": "4326",
            "spatialRel": "esriSpatialRelIntersects", "where": where}
    ids = request(layer_url + "/query", {**geom, "returnIdsOnly": "true", "f": "json"}, log=log).get("objectIds") or []
    ids = sorted(i for i in ids if isinstance(i, int))
    log(f"{len(ids)} features in the box")
    if len(ids) > MAX_FEATURES and not large:
        raise SystemExit(f"{len(ids)} features is over {MAX_FEATURES}; use a smaller box, or --large if you mean it")
    feats, short, outside = [], 0, 0
    for k in range(0, len(ids), size):
        chunk = ids[k:k + size]
        doc = request(layer_url + "/query", {"objectIds": ",".join(map(str, chunk)), "outFields": fields,
                                             "outSR": "4326", "returnGeometry": "true", "f": "geojson"}, log=log)
        got = [f for f in (doc.get("features") or []) if isinstance(f, dict)]
        exceeded = doc.get("exceededTransferLimit") or (doc.get("properties") or {}).get("exceededTransferLimit")
        if len(got) < len(chunk) or exceeded:
            short += max(len(chunk) - len(got), 1 if exceeded else 0)
            log(f"  batch {k // size + 1}: asked for {len(chunk)}, got {len(got)}"
                f"{' (the server says it hit its transfer limit)' if exceeded else ''}")
        inside = [f for f in got if touches(f.get("geometry"), bbox)]
        outside += len(got) - len(inside)
        got = inside
        for f in got:
            f["properties"] = f.get("properties") or {}
            if dataset:
                f["properties"]["sources"] = [{"dataset": dataset, "license": license}]
        feats += got
        log(f"  {len(feats)} of {len(ids)}")
        time.sleep(sleep_between)
    if outside:
        log(f"{outside} features lying wholly outside the box were dropped (the server widens a box when it "
            f"projects it into its own grid)")
    if short and not allow_short:
        raise SystemExit(f"{short} of {len(ids)} features did not come back (the server returned fewer than asked "
                         f"for). Try a smaller --batch, or pass --allow-short to keep an incomplete file.")
    if short:
        log(f"WARNING: {short} of {len(ids)} features are missing from the file (--allow-short)")
    return {"type": "FeatureCollection", "features": feats}, info, lic


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("layer_url")
    ap.add_argument("out")
    ap.add_argument("--bbox", nargs=4, type=float, metavar=("W", "S", "E", "N"), required=True)
    ap.add_argument("--where", default="1=1", help='an SQL filter the server applies, for example "HEIGHT > 0"')
    ap.add_argument("--fields", default="*", help="comma-separated field names to keep (default: all)")
    ap.add_argument("--batch", type=int, help="features per request (default: the layer's record limit)")
    ap.add_argument("--dataset", help="dataset name written into each feature's sources")
    ap.add_argument("--license", help="licence id written into each feature's sources (with --dataset)")
    ap.add_argument("--large", action="store_true", help=f"allow more than {MAX_FEATURES} features")
    ap.add_argument("--allow-short", action="store_true",
                    help="write the file even when the server returned fewer features than it listed")
    a = ap.parse_args(argv)
    w, s, e, n = a.bbox
    if not (-180 <= w < e <= 180 and -90 <= s < n <= 90):
        raise SystemExit("--bbox is W S E N in degrees, west < east and south < north")
    if bool(a.dataset) != bool(a.license):
        raise SystemExit("give --dataset and --license together")
    if a.batch is not None and a.batch < 1:
        raise SystemExit("--batch must be at least 1")
    fc, _, _ = download(a.layer_url, a.bbox, a.where, a.fields, a.batch, a.large, a.dataset, a.license,
                        allow_short=a.allow_short)
    with open(a.out, "w", encoding="utf-8") as fh:
        json.dump(fc, fh, ensure_ascii=False)
    print(f"wrote {len(fc['features'])} features to {a.out}")


if __name__ == "__main__":
    main()
