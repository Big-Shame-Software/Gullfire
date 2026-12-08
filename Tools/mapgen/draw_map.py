#!/usr/bin/env python3
"""A top-down check picture of a converted or built map: buildings by height, water, roads and the routes.

    uv run --with numpy --with shapely python -I Tools/mapgen/draw_map.py "<map folder>" picture.png [--px 4]

<map folder> holds raw/ (after convert_city.py); routes are drawn when routes/ exists (after build_steps.sh).
--px is metres per pixel (default 3). North is up.

Colours: water blue; roads grey lines; buildings from dark grey (2 m) to white (40 m), orange above 60 m (a
building with parts is drawn part by part); street routes red; River route cyan; Scenic route magenta.

What right looks like: blocks along streets, roads in the gaps between them, the river where you know it is,
tall buildings where you know they are. What wrong looks like: a mirror image (swap or flip an axis), roads
through the blocks (two layers in different frames), everything grey and low (the height mapping missed).
PNG written with the standard library (zlib), as EXTRACTING.md §I describes.
"""
import argparse
import glob
import json
import math
import os
import struct
import sys
import zlib

import numpy as np
import shapely
from shapely.geometry import shape


def png(path, rgb):
    h, w, _ = rgb.shape
    raw = b"".join(b"\x00" + rgb[y].tobytes() for y in range(h))

    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("city", help="the map folder (holding raw/, and routes/ once built)")
    ap.add_argument("out", help="the PNG to write")
    ap.add_argument("--px", type=float, default=3.0, help="metres per pixel (default 3)")
    a = ap.parse_args()
    if not 0.5 <= a.px <= 100:
        raise SystemExit("--px must be between 0.5 and 100 metres per pixel")
    city, out, px = a.city, a.out, a.px
    with open(os.path.join(city, "raw", "source.json"), encoding="utf-8") as fh:
        src = json.load(fh)
    lon0, lat0 = src["origin"]["lon"], src["origin"]["lat"]
    b = src["bbox"]
    w, s, e, n = b["minLon"], b["minLat"], b["maxLon"], b["maxLat"]
    kx, ky = math.cos(math.radians(lat0)) * 111320, 110574

    def local(g):
        return shapely.transform(g, lambda xy: np.column_stack([(xy[:, 0] - lon0) * kx, (xy[:, 1] - lat0) * ky]))
    E0, E1, N0, N1 = (w - lon0) * kx, (e - lon0) * kx, (s - lat0) * ky, (n - lat0) * ky
    W, H = int((E1 - E0) / px), int((N1 - N0) / px)
    img = np.full((H, W, 3), 18, np.uint8)

    def fill(g, colour):
        a, b, c, d = g.bounds
        i0, i1 = max(0, int((a - E0) / px)), min(W, int((c - E0) / px) + 1)
        j0, j1 = max(0, int((N1 - d) / px)), min(H, int((N1 - b) / px) + 1)
        if i1 <= i0 or j1 <= j0:
            return
        ii, jj = np.meshgrid(np.arange(i0, i1), np.arange(j0, j1))
        m = shapely.contains_xy(g, E0 + (ii + 0.5) * px, N1 - (jj + 0.5) * px)
        img[jj[m], ii[m]] = colour

    def line(pts, colour, width=1):
        pts = np.asarray(pts, float)
        for (x0, y0), (x1, y1) in zip(pts[:-1], pts[1:]):
            k = max(2, int(math.hypot(x1 - x0, y1 - y0) / (px / 2)))
            xs, ys = np.linspace(x0, x1, k), np.linspace(y0, y1, k)
            for dx in range(-(width // 2), width // 2 + 1):
                for dy in range(-(width // 2), width // 2 + 1):
                    i = ((xs - E0) / px).astype(int) + dx
                    j = ((N1 - ys) / px).astype(int) + dy
                    ok = (i >= 0) & (i < W) & (j >= 0) & (j < H)
                    img[j[ok], i[ok]] = colour

    def layer(name):
        p = os.path.join(city, "raw", name)
        if not os.path.exists(p):
            return []
        with open(p, encoding="utf-8") as fh:
            return [json.loads(line) for line in fh]

    for f in layer("water_clipped.geojsonl"):
        g = local(shape(f["geometry"]))
        if g.geom_type in ("Polygon", "MultiPolygon"):
            fill(g, (30, 70, 140))
    for f in layer("segment.geojsonl"):
        g = local(shape(f["geometry"]))
        for part in getattr(g, "geoms", [g]):
            line(part.coords, (95, 95, 95))
    parts = {}
    for f in layer("building_part.geojsonl"):
        parts.setdefault(f["properties"].get("building_id"), []).append(f)

    def shade(h):
        if h > 60:
            return (240, 150, 40)
        t = min(1.0, max(0.0, (h - 2) / 38))
        v = int(70 + 185 * t)
        return (v, v, v)
    solids = []
    for f in layer("building.geojsonl"):
        p = f["properties"]
        if p.get("has_parts"):
            solids += [(q["properties"].get("height", 6), q["geometry"]) for q in parts.get(f.get("id", p.get("id")), [])]
        else:
            h = p.get("height") or (p["num_floors"] * 3.4 if p.get("num_floors") else 6)
            solids.append((h, f["geometry"]))
    for h, geom in sorted(solids, key=lambda t: t[0]):
        fill(local(shape(geom)), shade(h))
    routes = os.path.join(city, "routes")
    for path in sorted(glob.glob(os.path.join(routes, "street-*.json"))):
        if path.endswith(".report.json"):
            continue
        with open(path, encoding="utf-8") as fh:
            wp = json.load(fh)["waypoints"]
        line([(q["east"], q["north"]) for q in wp], (220, 40, 40), 3)
    for name, colour in (("river.json", (40, 220, 230)), ("scenic.json", (230, 60, 230))):
        p = os.path.join(routes, name)
        if os.path.exists(p):
            with open(p, encoding="utf-8") as fh:
                wp = json.load(fh)["waypoints"]
            line([(q["east"], q["north"]) for q in wp] + [(wp[0]["east"], wp[0]["north"])], colour, 3)
    png(out, img)
    print(f"wrote {out}: {W} x {H} px at {px} m per pixel; {len(solids)} solids")


if __name__ == "__main__":
    main()
