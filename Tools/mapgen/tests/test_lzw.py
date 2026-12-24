"""LZW (compression 5) in the GeoTIFF reader: a hand-built stream, round trips through every layout and
predictor, libtiff's own output (tiffutil, where it exists), corrupt streams, and the geographic GeoKeys.
Everything is written to a temp folder."""
import os
import shutil
import struct
import subprocess
import tempfile
import unittest

import numpy as np

from mapgen import geotiff
from mapgen.tests import tiffwriter


def pack(codes, widths):
    """MSB-first bit packing of codes at the given widths: written here, apart from the encoder under test."""
    bits = "".join(format(c, f"0{w}b") for c, w in zip(codes, widths))
    bits += "0" * (-len(bits) % 8)
    return bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8))


class HandBuilt(unittest.TestCase):
    def test_known_stream(self):
        # Clear, A, B, 258 (AB), 260 (ABA, the code that is not yet in the table), EOI
        raw = pack([256, 65, 66, 258, 260, 257], [9] * 6)
        self.assertEqual(geotiff.lzw_decode(raw, 7), b"ABABABA")

    def test_stream_without_eoi_is_accepted_at_the_expected_size(self):
        raw = pack([256, 65, 66], [9] * 3)
        self.assertEqual(geotiff.lzw_decode(raw, 2), b"AB")

    def test_code_not_in_table(self):
        raw = pack([256, 65, 300, 257], [9] * 4)
        with self.assertRaises(geotiff.RasterError):
            geotiff.lzw_decode(raw, 5)

    def test_first_code_must_be_a_literal(self):
        raw = pack([256, 258, 257], [9] * 3)
        with self.assertRaises(geotiff.RasterError):
            geotiff.lzw_decode(raw, 2)

    def test_more_data_than_expected(self):
        raw = pack([256, 65, 66, 258, 257], [9] * 5)      # A B AB = 4 bytes
        with self.assertRaises(geotiff.RasterError):
            geotiff.lzw_decode(raw, 3)

    def test_ends_early(self):
        raw = pack([256, 65, 66, 257], [9] * 4)
        with self.assertRaises(geotiff.RasterError):
            geotiff.lzw_decode(raw, 10)

    def test_old_style_is_refused(self):
        with self.assertRaises(geotiff.RasterError) as ctx:
            geotiff.lzw_decode(b"\x00\x01\x02\x03", 4)
        self.assertIn("old-style", str(ctx.exception))

    def test_width_switches_early_and_table_resets(self):
        rng = np.random.default_rng(3)
        data = bytes(rng.integers(0, 256, 30000, dtype=np.uint8))      # fills the table several times over
        self.assertEqual(geotiff.lzw_decode(tiffwriter.lzw_encode(data), len(data)), data)
        text = bytes(rng.integers(0, 3, 30000, dtype=np.uint8))
        self.assertEqual(geotiff.lzw_decode(tiffwriter.lzw_encode(text), len(text)), text)

    def test_empty_block(self):
        self.assertEqual(geotiff.lzw_decode(tiffwriter.lzw_encode(b""), 0), b"")


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)

    def path(self, name="r.tif"):
        return os.path.join(self.dir, name)


def grid(dtype, h=21, w=37):
    base = np.arange(h * w, dtype=np.float64).reshape(h, w)
    if dtype == np.int16:
        return (base * 3 - 500).astype(np.int16)
    return (np.sin(base / 17.0) * 800 + base * 0.013).astype(dtype)


class RoundTrips(Base):
    def test_layouts_predictors_and_formats(self):
        cases = [(np.float32, 1), (np.float32, 2), (np.float32, 3), (np.int16, 2), (np.float64, 3), (np.float32, 1)]
        for dtype, pred in cases:
            for big in (False, True):
                for layout in (dict(rows_per_strip=4), dict(tiled=True, tile=16)):
                    a = grid(dtype)
                    p = self.path("l.tif")
                    tiffwriter.write_geotiff(p, a, 100.0, 50.0, 1.0, compression=5, predictor=pred, bigtiff=big, **layout)
                    r = geotiff.open_raster(p)
                    self.assertEqual(r.compression, 5)
                    w = r.window(100.0, 50.0 - a.shape[0], 100.0 + a.shape[1], 50.0)
                    np.testing.assert_array_equal(w.data, a.astype(np.float32),
                                                  err_msg=f"{np.dtype(dtype)} predictor {pred} big={big} {layout}")

    def test_lzw_matches_deflate(self):
        a = grid(np.float32)
        for pred in (1, 2, 3):
            tiffwriter.write_geotiff(self.path("a.tif"), a, 0.0, 30.0, 1.0, compression=5, predictor=pred, rows_per_strip=3)
            tiffwriter.write_geotiff(self.path("b.tif"), a, 0.0, 30.0, 1.0, compression=8, predictor=pred, rows_per_strip=3)
            wa = geotiff.open_raster(self.path("a.tif")).window(0, 9, 37, 30)
            wb = geotiff.open_raster(self.path("b.tif")).window(0, 9, 37, 30)
            np.testing.assert_array_equal(wa.data, wb.data)

    def test_a_corrupt_strip_is_refused(self):
        a = grid(np.float32)
        p = self.path("c.tif")
        tiffwriter.write_geotiff(p, a, 0.0, 30.0, 1.0, compression=5, rows_per_strip=21)
        r = geotiff.open_raster(p)
        with open(p, "r+b") as f:                 # the one strip starts at byte 8: wreck its codes
            f.seek(8 + 40)
            f.write(bytes([0xFF] * 12))
        with self.assertRaises(geotiff.RasterError):
            r.window(0, 9, 37, 30)

    def test_a_truncated_strip_is_refused(self):
        a = grid(np.float32)
        p = self.path("t.tif")
        tiffwriter.write_geotiff(p, a, 0.0, 30.0, 1.0, compression=5, rows_per_strip=21)
        r = geotiff.open_raster(p)
        r.counts = (r.counts[0] // 2,) + tuple(r.counts[1:])
        with self.assertRaises(geotiff.RasterError):
            r.window(0, 9, 37, 30)


def _big_endian_strips(path):
    """(width, rows per strip, [strip bytes]) of an uncomplicated big-endian classic TIFF (tiffutil's output)."""
    with open(path, "rb") as f:
        d = f.read()
    assert d[:2] == b"MM"
    ifd = struct.unpack(">I", d[4:8])[0]
    n = struct.unpack(">H", d[ifd:ifd + 2])[0]
    tags = {}
    for i in range(n):
        tag, typ, cnt = struct.unpack(">HHI", d[ifd + 2 + 12 * i:ifd + 10 + 12 * i])
        size = {3: 2, 4: 4}.get(typ, 1) * cnt
        raw = d[ifd + 10 + 12 * i:ifd + 14 + 12 * i]
        if size > 4:
            off = struct.unpack(">I", raw)[0]
            raw = d[off:off + size]
        fmt = {3: "H", 4: "I"}.get(typ)
        tags[tag] = struct.unpack(">" + fmt * cnt, raw[:size]) if fmt else raw
    return tags, d


@unittest.skipUnless(os.path.exists("/usr/bin/tiffutil"), "needs macOS tiffutil")
class Libtiff(Base):
    def test_strips_written_by_tiffutil_decode_to_the_source(self):
        rng = np.random.default_rng(7)
        a = (np.cumsum(rng.integers(-3, 4, (60, 90)), axis=1) % 251).astype(np.uint8)
        a[:, 40:] = a[:, :50]                                  # repeats, so the table grows and resets
        plain, packed = self.path("plain.tif"), self.path("lzw.tif")
        tiffwriter.write_geotiff(plain, a, 0.0, 100.0, 1.0, compression=1, rows_per_strip=8)
        done = subprocess.run(["/usr/bin/tiffutil", "-lzw", plain, "-out", packed], capture_output=True)
        self.assertEqual(done.returncode, 0, done.stderr)
        tags, d = _big_endian_strips(packed)
        self.assertEqual(tags[259], (5,))
        width, rps = tags[256][0], tags[278][0]
        offs, cnts = tags[273], tags[279]
        out = b""
        for k, (o, c) in enumerate(zip(offs, cnts)):
            rows = min(rps, a.shape[0] - k * rps)
            out += geotiff.lzw_decode(d[o:o + c], rows * width)
        if tags.get(317) == (2,):                              # libtiff may add the horizontal predictor
            out = np.cumsum(np.frombuffer(out, np.uint8).reshape(-1, width), axis=1, dtype=np.uint8).tobytes()
        self.assertEqual(tags.get(277, (1,)), (1,))
        self.assertEqual(out, a.tobytes())


class GeoKeys(Base):
    def test_projected_default_is_unchanged(self):
        p = self.path("p.tif")
        tiffwriter.write_geotiff(p, grid(np.float32), 0.0, 30.0, 1.0, epsg=32618)
        r = geotiff.open_raster(p)
        self.assertFalse(r.geographic)
        self.assertEqual((r.model_type, r.epsg, r.geog_epsg), (1, 32618, None))

    def test_geographic_keys(self):
        p = self.path("g.tif")
        tiffwriter.write_geotiff(p, grid(np.float32), -112.0, 36.0, 1 / 3600, geog_epsg=4269,
                                 extra_keys=[(2050, 6269), (2054, 9102), (4096, 5703)])
        r = geotiff.open_raster(p)
        self.assertTrue(r.geographic)
        self.assertEqual((r.model_type, r.geog_epsg, r.geodetic_datum, r.angular_units, r.vertical_epsg),
                         (2, 4269, 6269, 9102, 5703))
        self.assertIsNone(r.epsg)
        self.assertIn("geographic EPSG 4269", r.describe())


if __name__ == "__main__":
    unittest.main()
