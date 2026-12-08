"""Transverse Mercator (mapgen/tm.py): a reference point, round trips on random points, projection names and
refusals. No map data; the points are generated here."""
import unittest

import numpy as np

from mapgen import tm


def _same(a, b):
    return (a.lon0, a.k0, a.fe, a.fn) == (b.lon0, b.k0, b.fe, b.fn)


class ForwardInverse(unittest.TestCase):
    def test_utm18n_reference_point(self):
        e, n = tm.parse("utm:18N").forward(-75.0, 45.0)
        self.assertAlmostEqual(float(e), 500000.000, delta=0.01)
        self.assertAlmostEqual(float(n), 4982950.400, delta=0.01)

    def test_central_meridian_on_equator_is_the_false_origin(self):
        p = tm.parse("utm:18N")
        e, n = p.forward(-75.0, 0.0)
        self.assertAlmostEqual(float(e), 500000.0, places=6)
        self.assertAlmostEqual(float(n), 0.0, places=6)

    def test_southern_zone_has_the_10000000_false_northing(self):
        e, n = tm.parse("utm:33S").forward(15.0, 0.0)
        self.assertAlmostEqual(float(e), 500000.0, places=6)
        self.assertAlmostEqual(float(n), 10000000.0, places=6)

    def _round_trip(self, spec, lat_lo, lat_hi):
        p = tm.parse(spec)
        rng = np.random.default_rng(1234)
        lon = p.lon0 + rng.uniform(-3.0, 3.0, 1000)
        lat = rng.uniform(lat_lo, lat_hi, 1000)
        e, n = p.forward(lon, lat)
        lon2, lat2 = p.inverse(e, n)
        self.assertLess(float(np.max(np.abs(lon2 - lon))), 1e-8)
        self.assertLess(float(np.max(np.abs(lat2 - lat))), 1e-8)

    def test_round_trip_utm18n(self):
        self._round_trip("utm:18N", 0.5, 80.0)

    def test_round_trip_utm33s(self):
        self._round_trip("utm:33S", -80.0, -0.5)

    def test_round_trip_mtm7(self):
        self._round_trip("mtm:7", 40.0, 60.0)


class Names(unittest.TestCase):
    def test_mtm7_fields(self):
        p = tm.parse("mtm:7")
        self.assertEqual(p.lon0, -70.5)
        self.assertEqual(p.k0, 0.9999)
        self.assertEqual(p.fe, 304800)
        self.assertEqual(p.fn, 0)

    def test_epsg_2949_is_mtm7(self):
        self.assertTrue(_same(tm.parse("epsg:2949"), tm.parse("mtm:7")))

    def test_epsg_codes_for_utm18n(self):
        self.assertTrue(_same(tm.parse("epsg:32618"), tm.parse("utm:18N")))
        self.assertTrue(_same(tm.parse("epsg:26918"), tm.parse("utm:18N")))

    def test_epsg_32718_is_utm18s(self):
        self.assertTrue(_same(tm.parse("epsg:32718"), tm.parse("utm:18S")))

    def test_generic_tm_string(self):
        p = tm.parse("tm:-70.5,0.9999,304800,0")
        self.assertEqual((p.lon0, p.k0, p.fe, p.fn), (-70.5, 0.9999, 304800.0, 0.0))

    def test_names_are_case_and_space_insensitive(self):
        self.assertTrue(_same(tm.parse(" UTM:18n "), tm.parse("utm:18N")))

    def test_refusals(self):
        for spec in ["epsg:32198", "mtm:1", "mtm:11", "utm:61N", "utm:0N", "lambert", ""]:
            with self.subTest(spec=spec), self.assertRaises(ValueError):
                tm.parse(spec)


if __name__ == "__main__":
    unittest.main()
