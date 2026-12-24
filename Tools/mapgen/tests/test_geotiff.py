"""The local GeoTIFF window reader (mapgen/geotiff.py) on files written here by tiffwriter: every layout the reader
claims to handle, windows inside, across and outside the raster, no-data, pixel-is-point, and the refusals.
No URLs and no network."""
import contextlib
import os
import re
import shutil
import tempfile
import unittest
import urllib.error
from unittest import mock

import numpy as np

from mapgen import geotiff
from mapgen.tests import tiffwriter

H, W = 37, 53              # not multiples of the 16-pixel tile: the edge tiles are partial
X0, Y0, CELL = 1000.0, 5000.0, 2.0


def known(dtype=np.float64):
    """A grid with distinct values everywhere (so a misplaced row or column shows), in range for the dtype."""
    base = np.arange(H * W, dtype=np.float64).reshape(H, W)
    if dtype == np.int16:
        return (base * 7 - 1000).astype(np.int16)     # -1000 .. 12727
    if dtype == np.uint16:
        return (base * 30).astype(np.uint16)          # 0 .. 58830
    return (base * 0.37 - 123.4).astype(dtype)


LAYOUTS = [("strips1", dict(rows_per_strip=1)), ("strips5", dict(rows_per_strip=5)),
           ("tiles16", dict(tiled=True, tile=16))]


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)

    def path(self, name="r.tif"):
        return os.path.join(self.dir, name)

    def full(self, r):
        return r.window(X0, Y0 - H * CELL, X0 + W * CELL, Y0)


class Layouts(Base):
    def test_every_layout_returns_the_exact_grid(self):
        for big in (False, True):
            for lname, lay in LAYOUTS:
                for comp in (1, 8):
                    for pred in (1, 2):
                        with self.subTest(big=big, layout=lname, compression=comp, predictor=pred):
                            arr = known(np.float32)
                            p = self.path()
                            tiffwriter.write_geotiff(p, arr, X0, Y0, CELL, epsg=32618, bigtiff=big,
                                                     compression=comp, predictor=pred, **lay)
                            w = self.full(geotiff.open_raster(p))
                            np.testing.assert_array_equal(w.data, arr.astype(np.float32))

    def test_predictor3_float32_and_float64(self):
        for big in (False, True):
            for lname, lay in LAYOUTS:
                for comp in (1, 8):
                    for dtype in (np.float32, np.float64):
                        with self.subTest(big=big, layout=lname, compression=comp,
                                          dtype=np.dtype(dtype).name):
                            arr = known(dtype)
                            p = self.path()
                            tiffwriter.write_geotiff(p, arr, X0, Y0, CELL, bigtiff=big, compression=comp,
                                                     predictor=3, **lay)
                            w = self.full(geotiff.open_raster(p))
                            np.testing.assert_array_equal(w.data, arr.astype(np.float32))

    def test_int16_and_uint16_with_predictor2_are_exact(self):
        for dtype in (np.int16, np.uint16):
            for lname, lay in [("strips5", dict(rows_per_strip=5)), ("tiles16", dict(tiled=True, tile=16))]:
                with self.subTest(dtype=np.dtype(dtype).name, layout=lname):
                    arr = known(dtype)
                    p = self.path()
                    tiffwriter.write_geotiff(p, arr, X0, Y0, CELL, compression=8, predictor=2, **lay)
                    r = geotiff.open_raster(p)
                    self.assertEqual(r.dtype, np.dtype(dtype).newbyteorder("<"))
                    np.testing.assert_array_equal(self.full(r).data, arr.astype(np.float32))

    def test_int16_negative_values_with_predictor2_wrap_correctly(self):
        arr = np.array([[-32768, 32767, -1, 0, 5, -300]] * 4, dtype=np.int16)
        p = self.path()
        tiffwriter.write_geotiff(p, arr, X0, Y0, CELL, predictor=2, rows_per_strip=2)
        w = geotiff.open_raster(p).window(X0, Y0 - 4 * CELL, X0 + 6 * CELL, Y0)
        np.testing.assert_array_equal(w.data, arr.astype(np.float32))


class Windows(Base):
    def setUp(self):
        super().setUp()
        self.arr = known(np.float32)
        self.p = self.path()
        tiffwriter.write_geotiff(self.p, self.arr, X0, Y0, CELL, epsg=32618, tiled=True, tile=16)
        self.r = geotiff.open_raster(self.p)

    def test_middle_window_not_aligned_to_blocks(self):
        # cells cols 10..30, rows 5..20 (the bounds sit inside cells, so the cover is exact)
        w = self.r.window(X0 + 10.5 * CELL, Y0 - 20.5 * CELL, X0 + 30.2 * CELL, Y0 - 5.2 * CELL)
        np.testing.assert_array_equal(w.data, self.arr[5:21, 10:31].astype(np.float32))
        self.assertEqual(w.x0, X0 + 10 * CELL)
        self.assertEqual(w.y0, Y0 - 5 * CELL)
        self.assertEqual(w.cell, CELL)

    def test_window_partly_outside_is_clipped(self):
        w = self.r.window(X0 - 50, Y0 - H * CELL - 50, X0 + 10 * CELL, Y0 + 30)
        np.testing.assert_array_equal(w.data, self.arr[:, :10].astype(np.float32))
        self.assertEqual((w.x0, w.y0), (X0, Y0))

    def test_window_wholly_outside_raises(self):
        with self.assertRaises(geotiff.RasterError):
            self.r.window(X0 + W * CELL + 10, Y0 - 10, X0 + W * CELL + 50, Y0)
        with self.assertRaises(geotiff.RasterError):
            self.r.window(X0 - 100, Y0 + 10, X0 - 50, Y0 + 60)

    def test_nodata_cells_come_back_nan(self):
        arr = known(np.float32)
        arr[3, 4] = -9999.0
        arr[30, 50] = -9999.0
        p = self.path("nd.tif")
        tiffwriter.write_geotiff(p, arr, X0, Y0, CELL, nodata=-9999, tiled=True, tile=16, compression=8)
        r = geotiff.open_raster(p)
        self.assertEqual(r.nodata, -9999.0)
        w = self.full(r)
        self.assertTrue(np.isnan(w.data[3, 4]))
        self.assertTrue(np.isnan(w.data[30, 50]))
        self.assertEqual(np.isnan(w.data).sum(), 2)
        self.assertEqual(w.data[0, 0], np.float32(arr[0, 0]))

    def test_pixel_is_point_shifts_to_the_true_corner(self):
        p = self.path("pip.tif")
        tiffwriter.write_geotiff(p, self.arr, X0, Y0, CELL, epsg=32618, pixel_is_point=True)
        r = geotiff.open_raster(p)
        self.assertEqual(r.x0, X0)
        self.assertEqual(r.y0, Y0)
        w = self.full(r)
        np.testing.assert_array_equal(w.data, self.arr.astype(np.float32))

    def test_epsg_and_describe(self):
        r = geotiff.open_raster(self.p)
        self.assertEqual(r.epsg, 32618)
        self.assertEqual((r.width, r.height, r.cell), (W, H, CELL))
        self.assertEqual((r.x0, r.y0), (X0, Y0))
        text = r.describe()
        self.assertIsInstance(text, str)
        self.assertIn("53 x 37", text)
        self.assertIn("32618", text)

    def test_no_epsg_reads_as_none(self):
        p = self.path("noepsg.tif")
        tiffwriter.write_geotiff(p, self.arr, X0, Y0, CELL)
        self.assertIsNone(geotiff.open_raster(p).epsg)

    def test_window_save_and_load_round_trip(self):
        w = self.r.window(X0 + 3 * CELL, Y0 - 9 * CELL, X0 + 20 * CELL, Y0 - 1 * CELL)
        p = self.path("win.npz")
        w.save(p)
        back = geotiff.Window.load(p)
        np.testing.assert_array_equal(back.data, w.data)
        self.assertEqual((back.x0, back.y0, back.cell), (w.x0, w.y0, w.cell))


class Refusals(Base):
    def setUp(self):
        super().setUp()
        self.arr = known(np.float32)

    def write(self, name="x.tif"):
        p = self.path(name)
        tiffwriter.write_geotiff(p, self.arr, X0, Y0, CELL, epsg=32618, rows_per_strip=5)
        return p

    def test_big_endian_header(self):
        p = self.write()
        with open(p, "r+b") as f:
            f.write(b"MM")
        with self.assertRaises(geotiff.RasterError):
            geotiff.open_raster(p)

    def test_lzw_compression_reads_exactly(self):
        p = self.path("lzw.tif")
        tiffwriter.write_geotiff(p, self.arr, X0, Y0, CELL, compression=5, rows_per_strip=5)
        np.testing.assert_array_equal(self.full(geotiff.open_raster(p)).data, self.arr.astype(np.float32))

    def test_unhandled_compression_is_refused(self):
        for code in (7, 34887):                # JPEG, LERC
            p = self.path(f"c{code}.tif")
            tiffwriter.write_geotiff(p, self.arr, X0, Y0, CELL, compression=code, rows_per_strip=5)
            with self.assertRaises(geotiff.RasterError) as ctx:
                geotiff.open_raster(p)
            self.assertIn(f"compression {code}", str(ctx.exception))

    def test_two_samples_per_pixel(self):
        p = self.write("two.tif")
        tiffwriter.set_short(p, 277, 2)
        with self.assertRaises(geotiff.RasterError):
            geotiff.open_raster(p)

    def test_no_model_tiepoint(self):
        p = self.write("notie.tif")
        tiffwriter.retag(p, 33922, 33923)
        with self.assertRaises(geotiff.RasterError):
            geotiff.open_raster(p)


class FakeResponse:
    def __init__(self, data, start, size):
        self._data, self.status = data, 206
        self.headers = {"Content-Range": f"bytes {start}-{start + len(data) - 1}/{size}"} if data else {}

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def read(self, n=-1):
        return self._data if n < 0 else self._data[:n]


class FakeServer:
    """Stands in for urllib.request.urlopen: answers Range requests from a local file the way a web server would.
    A range that starts at or beyond the end raises OSError; a range that runs past the end gets what is there."""

    def __init__(self, path, fail_code=None):
        self.path, self.fail_code = path, fail_code
        self.size = os.path.getsize(path)
        self.calls = []                  # the Range header of every request

    def urlopen(self, req, timeout=None):
        rng = req.get_header("Range") or ""
        self.calls.append(rng)
        if self.fail_code:
            raise urllib.error.HTTPError(req.full_url, self.fail_code, "Not Found", {}, None)
        m = re.fullmatch(r"bytes=(\d+)-(\d+)", rng)
        start, end = int(m.group(1)), int(m.group(2))
        if start >= self.size:
            raise OSError("range starts beyond the end of the file")
        with open(self.path, "rb") as f:
            f.seek(start)
            data = f.read(min(end, self.size - 1) - start + 1)
        return FakeResponse(data, start, self.size)


@contextlib.contextmanager
def remote(path, fail_code=None):
    """Points the HTTP reader at a local file. No curl fallback, and a retry (a sleep) fails the test."""
    server = FakeServer(path, fail_code)
    with mock.patch("urllib.request.urlopen", server.urlopen), \
            mock.patch("mapgen.geotiff.shutil.which", return_value=None), \
            mock.patch("mapgen.geotiff.time.sleep", side_effect=AssertionError("the reader retried (slept)")):
        yield server


URL = "https://example.invalid/map.tif"


class RemoteReads(Base):
    def test_file_smaller_than_64_kb_opens_over_the_remote_reader(self):
        arr = known(np.float32)
        p = self.path("small.tif")
        tiffwriter.write_geotiff(p, arr, X0, Y0, CELL, epsg=32618, rows_per_strip=5)
        self.assertLess(os.path.getsize(p), 65536)
        with remote(p):
            r = geotiff.open_raster(URL)
            w = self.full(r)
        self.assertEqual(r.epsg, 32618)
        np.testing.assert_array_equal(w.data, arr.astype(np.float32))

    def test_small_corner_of_a_several_mb_file_fetches_a_fraction(self):
        big = (np.arange(1200 * 1200, dtype=np.float32).reshape(1200, 1200) * 0.5)      # 5.8 MB, uncompressed
        for ifd_first in (False, True):
            with self.subTest(ifd_first=ifd_first):
                p = self.path(f"big_{ifd_first}.tif")
                tiffwriter.write_geotiff(p, big, X0, Y0, CELL, epsg=32618, tiled=True, tile=256, compression=1,
                                         ifd_first=ifd_first)
                size = os.path.getsize(p)
                if not ifd_first:
                    self.assertGreater(tiffwriter.ifd_position(p), 65535)     # the IFD really is past the head
                with remote(p) as server:
                    r = geotiff.open_raster(URL)
                    w = r.window(X0, Y0 - 100 * CELL, X0 + 100 * CELL, Y0)
                np.testing.assert_array_equal(w.data, big[:100, :100])
                self.assertLess(r.src.fetched, 0.25 * size)
                self.assertGreater(len(server.calls), 1)

    def test_local_reader_reads_an_ifd_at_the_end_of_a_large_file(self):
        big = (np.arange(1200 * 1200, dtype=np.float32).reshape(1200, 1200) * 0.5)
        p = self.path("bigloc.tif")
        tiffwriter.write_geotiff(p, big, X0, Y0, CELL, epsg=32618, tiled=True, tile=256, compression=8)
        self.assertGreater(tiffwriter.ifd_position(p), 65535)
        r = geotiff.open_raster(p)
        self.assertEqual(r.epsg, 32618)
        w = r.window(X0, Y0 - 1200 * CELL, X0 + 1200 * CELL, Y0)
        np.testing.assert_array_equal(w.data, big)


class Batching(Base):
    def test_strip_file_is_read_in_few_batches(self):
        arr = known(np.float32)                              # 37 strips of 212 bytes
        p = self.path("strips.tif")
        tiffwriter.write_geotiff(p, arr, X0, Y0, CELL, rows_per_strip=1, compression=1)
        with mock.patch.object(geotiff, "BATCH_BYTES", 2048), remote(p) as server:
            r = geotiff.open_raster(URL)
            w = self.full(r)
        np.testing.assert_array_equal(w.data, arr.astype(np.float32))
        strips = H
        self.assertGreater(len(server.calls), 1)
        self.assertLessEqual(len(server.calls), strips / 4)

    def test_tiled_file_with_small_batches_is_exact(self):
        arr = known(np.float32)
        p = self.path("tiles.tif")
        tiffwriter.write_geotiff(p, arr, X0, Y0, CELL, tiled=True, tile=16, compression=8, predictor=2)
        with mock.patch.object(geotiff, "BATCH_BYTES", 2048), remote(p) as server:
            w = self.full(geotiff.open_raster(URL))
        np.testing.assert_array_equal(w.data, arr.astype(np.float32))
        self.assertGreater(len(server.calls), 1)


class MoreRefusals(Base):
    def test_empty_local_file(self):
        p = self.path("empty.tif")
        open(p, "wb").close()
        with self.assertRaises(geotiff.RasterError):
            geotiff.open_raster(p)

    def test_ten_byte_local_file(self):
        p = self.path("ten.tif")
        with open(p, "wb") as f:
            f.write(b"II*\x00\x08\x00\x00\x00\x00\x00")
        with self.assertRaises(geotiff.RasterError):
            geotiff.open_raster(p)

    def test_strip_offsets_count_does_not_match_the_strips(self):
        p = self.path("count.tif")
        tiffwriter.write_geotiff(p, known(np.float32), X0, Y0, CELL, rows_per_strip=5)   # 8 strips
        tiffwriter.set_count(p, 273, 7)
        with self.assertRaises(geotiff.RasterError):
            geotiff.open_raster(p)

    def test_ifd_with_too_many_entries(self):
        p = self.path("ifd.tif")
        tiffwriter.write_geotiff(p, known(np.float32), X0, Y0, CELL, rows_per_strip=5)
        tiffwriter.set_ifd_count(p, geotiff.MAX_TAGS + 1)
        with self.assertRaises(geotiff.RasterError):
            geotiff.open_raster(p)

    def test_remote_404_fails_at_once_without_retry(self):
        p = self.path("missing.tif")
        tiffwriter.write_geotiff(p, known(np.float32), X0, Y0, CELL, rows_per_strip=5)
        with remote(p, fail_code=404) as server:
            with self.assertRaises(geotiff.RasterError):
                geotiff.open_raster(URL)
        self.assertEqual(len(server.calls), 1)


if __name__ == "__main__":
    unittest.main()
