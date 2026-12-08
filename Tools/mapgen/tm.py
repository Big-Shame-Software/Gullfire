"""Transverse Mercator, forward and inverse, for matching lon/lat footprints to a projected raster.

The converter itself does not reproject (GUIDE §B.3). This module exists for Tools/mapgen/raster_heights.py,
which reads height rasters in their own projected grid. Krüger's series to the third order on the GRS80
ellipsoid: well under a millimetre within a zone, which is far finer than a 1 m raster. Lon/lat is taken as
WGS84; NAD83-based grids differ from WGS84 by a metre or two, which is below the raster's cell size.

Projections are named as strings:
  "utm:<zone><N|S>"            UTM, for example "utm:18N" (k0 0.9996, false easting 500,000 m, 10,000,000 m south)
  "mtm:<zone>"                 Québec / Maritimes MTM zones 3 to 10 (central meridian -(49.5 + 3 x zone),
                               k0 0.9999, false easting 304,800 m), for example "mtm:7"
  "tm:<lon0>,<k0>,<fe>,<fn>"   any other Transverse Mercator, for example "tm:-70.5,0.9999,304800,0"
  "epsg:<code>"                the codes in EPSG below, or as read from a GeoTIFF
Anything else (Lambert, stereographic and the rest) is refused: reproject such a raster with GDAL first.
"""
import math
import re

import numpy as np

A = 6378137.0                  # GRS80, equal to WGS84 at this precision
F = 1 / 298.257222101

_n = F / (2 - F)
_A = A / (1 + _n) * (1 + _n**2 / 4 + _n**4 / 64)
_ALPHA = (_n / 2 - 2 * _n**2 / 3 + 5 * _n**3 / 16, 13 * _n**2 / 48 - 3 * _n**3 / 5, 61 * _n**3 / 240)
_BETA = (_n / 2 - 2 * _n**2 / 3 + 37 * _n**3 / 96, _n**2 / 48 + _n**3 / 15, 17 * _n**3 / 480)
_DELTA = (2 * _n - 2 * _n**2 / 3 - 2 * _n**3, 7 * _n**2 / 3 - 8 * _n**3 / 5, 56 * _n**3 / 15)
_E = math.sqrt(F * (2 - F))


def _epsg_table():
    t = {}
    for z in range(1, 61):
        t[32600 + z] = f"utm:{z}N"          # WGS 84 / UTM north
        t[32700 + z] = f"utm:{z}S"          # WGS 84 / UTM south
    for z in range(1, 24):
        t[26900 + z] = f"utm:{z}N"          # NAD83 / UTM zones 1N to 23N
    t[2949] = "mtm:7"                       # NAD83(CSRS) / MTM zone 7 (checked against Québec's lidar tile index)
    return t


EPSG = _epsg_table()


class TM:
    """One Transverse Mercator projection. forward(lon, lat) -> (east, north); inverse(east, north) -> (lon, lat)."""

    def __init__(self, lon0, k0, fe, fn, name=""):
        self.lon0, self.k0, self.fe, self.fn, self.name = float(lon0), float(k0), float(fe), float(fn), name

    def __repr__(self):
        return f"TM({self.name or ''} lon0={self.lon0}, k0={self.k0}, fe={self.fe}, fn={self.fn})"

    def forward(self, lon, lat):
        lam = np.radians(np.asarray(lon, dtype=float) - self.lon0)
        phi = np.radians(np.asarray(lat, dtype=float))
        t = np.sinh(np.arctanh(np.sin(phi)) - _E * np.arctanh(_E * np.sin(phi)))
        xi = np.arctan2(t, np.cos(lam))
        eta = np.arctanh(np.sin(lam) / np.sqrt(1 + t * t))
        x, y = eta.copy(), xi.copy()
        for j, a in enumerate(_ALPHA, 1):
            x = x + a * np.cos(2 * j * xi) * np.sinh(2 * j * eta)
            y = y + a * np.sin(2 * j * xi) * np.cosh(2 * j * eta)
        return self.fe + self.k0 * _A * x, self.fn + self.k0 * _A * y

    def inverse(self, east, north):
        xi = (np.asarray(north, dtype=float) - self.fn) / (self.k0 * _A)
        eta = (np.asarray(east, dtype=float) - self.fe) / (self.k0 * _A)
        xp, ep = xi.copy(), eta.copy()
        for j, b in enumerate(_BETA, 1):
            xp = xp - b * np.sin(2 * j * xi) * np.cosh(2 * j * eta)
            ep = ep - b * np.cos(2 * j * xi) * np.sinh(2 * j * eta)
        chi = np.arcsin(np.sin(xp) / np.cosh(ep))
        phi = chi.copy()
        for j, d in enumerate(_DELTA, 1):
            phi = phi + d * np.sin(2 * j * chi)
        lam = np.arctan2(np.sinh(ep), np.cos(xp))
        return self.lon0 + np.degrees(lam), np.degrees(phi)


def parse(spec):
    """A projection from its name (see the module docstring). Raises ValueError for anything else."""
    s = str(spec).strip().lower()
    m = re.fullmatch(r"epsg:(\d+)", s)
    if m:
        code = int(m.group(1))
        if code not in EPSG:
            raise ValueError(f"EPSG:{code} is not a Transverse Mercator grid this tool knows. Give the projection "
                             f"as utm:<zone><N|S>, mtm:<zone> or tm:<lon0>,<k0>,<fe>,<fn>, or reproject the raster "
                             f"with GDAL (gdalwarp -t_srs EPSG:326NN) first.")
        return parse(EPSG[code])
    m = re.fullmatch(r"utm:(\d{1,2})([ns])", s)
    if m:
        z = int(m.group(1))
        if not 1 <= z <= 60:
            raise ValueError(f"UTM zone {z} is outside 1 to 60")
        return TM(-183 + 6 * z, 0.9996, 500000, 0 if m.group(2) == "n" else 10000000, f"utm:{z}{m.group(2).upper()}")
    m = re.fullmatch(r"mtm:(\d{1,2})", s)
    if m:
        z = int(m.group(1))
        if not 3 <= z <= 10:
            raise ValueError(f"MTM zone {z}: only zones 3 to 10 follow the regular rule; give tm:<lon0>,<k0>,<fe>,<fn>")
        return TM(-(49.5 + 3 * z), 0.9999, 304800, 0, f"mtm:{z}")
    m = re.fullmatch(r"tm:([-+0-9.e]+),([-+0-9.e]+),([-+0-9.e]+),([-+0-9.e]+)", s)
    if m:
        return TM(*map(float, m.groups()), name=s)
    raise ValueError(f"unknown projection {spec!r}: use utm:<zone><N|S>, mtm:<zone>, tm:<lon0>,<k0>,<fe>,<fn> "
                     f"or epsg:<code>")
