"""Building heights from a height raster (mapgen/raster_heights.py), run through main() on a scene made here:
a 300 m utm:18N raster at 1 m, with buildings painted into it and written as lon/lat GeoJSON. Checks the output
files and the printed counts; no map data, no network."""
import contextlib
import io
import json
import os
import shutil
import tempfile
import unittest

import numpy as np
import shapely
from shapely.geometry import shape

from mapgen import raster_heights, tm
from mapgen.tests import tiffwriter

PROJ = tm.parse("utm:18N")
X0, Y0, SIZE = 499850.0, 4983100.0, 300        # top-left corner of the raster, metres; 300 x 300 cells of 1 m
RASTER_SOURCE = {"dataset": "D", "license": "CC-BY-4.0", "property": "/properties/height"}
OWN = [{"dataset": "Test Footprints", "license": "CC0-1.0"}]


def paint(arr, e0, n0, e1, n1, value):
    """Set the cells whose centres lie in the metre box (e0, n0)-(e1, n1) to value."""
    arr[int(Y0 - n1):int(Y0 - n0), int(e0 - X0):int(e1 - X0)] = value


def blank():
    return np.full((SIZE, SIZE), -9999.0, np.float32)     # -9999 is the raster's no-data


def to_lonlat_ring(e0, n0, e1, n1):
    lon, lat = PROJ.inverse(np.array([e0, e1, e1, e0, e0]), np.array([n0, n0, n1, n1, n0]))
    return [[float(x), float(y)] for x, y in zip(lon, lat)]


def building(osm_id, e0, n0, e1, n1, sources=OWN, **props):
    p = {"osm_id": osm_id, **props}
    if sources is not None:
        p["sources"] = sources
    return {"type": "Feature", "properties": p,
            "geometry": {"type": "Polygon", "coordinates": [to_lonlat_ring(e0, n0, e1, n1)]}}


def metres(geometry):
    """A lon/lat GeoJSON geometry as a shapely shape in utm:18N metres."""
    return shapely.transform(shape(geometry), lambda xy: np.column_stack(PROJ.forward(xy[:, 0], xy[:, 1])))


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)

    def path(self, name):
        return os.path.join(self.dir, name)

    def write_raster(self, name, arr, epsg=32618):
        p = self.path(name)
        tiffwriter.write_geotiff(p, arr, X0, Y0, 1.0, epsg=epsg, nodata=-9999, tiled=True, tile=16,
                                 compression=8)
        return p

    def run_main(self, features, source_args, extra=()):
        """Returns (building features, part features, printed text). SystemExit propagates."""
        src = self.path("in.geojson")
        with open(src, "w", encoding="utf-8") as fh:
            json.dump({"type": "FeatureCollection", "features": features}, fh)
        out_b, out_p = self.path("out_buildings.geojson"), self.path("out_parts.geojson")
        argv = [src, *source_args, "--dataset", "D", "--license", "CC-BY-4.0",
                "--out-buildings", out_b, "--out-parts", out_p, *extra]
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            raster_heights.main(argv)
        with open(out_b, encoding="utf-8") as fh:
            buildings = json.load(fh)["features"]
        with open(out_p, encoding="utf-8") as fh:
            parts = json.load(fh)["features"]
        return buildings, parts, buf.getvalue()

    def height_run(self, features, arr, extra=()):
        return self.run_main(features, ["--height", self.write_raster("h.tif", arr)], extra)


class Heights(Base):
    def test_flat_building_gets_the_raster_height_and_keeps_osm_height(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        feats, parts, _ = self.height_run([building(1, 499990, 4982940, 500010, 4982960, height=8)], arr)
        p = feats[0]["properties"]
        self.assertAlmostEqual(p["height"], 10.0, delta=0.1)
        self.assertEqual(p["osm_height"], 8)
        self.assertNotIn("has_parts", p)
        self.assertEqual(p["sources"], OWN + [RASTER_SOURCE])
        self.assertEqual(parts, [])

    def test_building_without_osm_height_gets_no_osm_height(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        feats, _, _ = self.height_run([building(1, 499990, 4982940, 500010, 4982960)], arr)
        self.assertNotIn("osm_height", feats[0]["properties"])
        self.assertAlmostEqual(feats[0]["properties"]["height"], 10.0, delta=0.1)

    def test_tower_on_podium_gives_podium_and_tower_parts(self):
        arr = blank()
        paint(arr, 499980, 4982930, 500020, 4982970, 15.0)
        paint(arr, 499995, 4982945, 500005, 4982955, 60.0)
        b = building(1, 499980, 4982930, 500020, 4982970)
        feats, parts, _ = self.height_run([b], arr)
        p = feats[0]["properties"]
        self.assertTrue(p["has_parts"])
        self.assertAlmostEqual(p["height"], 60.0, delta=0.1)
        self.assertEqual(len(parts), 2)
        podium = next(x for x in parts if x["properties"]["osm_id"] == "1#podium")
        tower = next(x for x in parts if x["properties"]["osm_id"] != "1#podium")
        self.assertEqual(podium["properties"]["building_id"], 1)
        self.assertEqual(podium["properties"]["min_height"], 0)
        self.assertAlmostEqual(podium["properties"]["height"], 15.0, delta=0.1)
        self.assertEqual(podium["geometry"], b["geometry"])
        tp = tower["properties"]
        self.assertEqual(tp["building_id"], 1)
        self.assertAlmostEqual(tp["min_height"], 15.0, delta=0.1)
        self.assertAlmostEqual(tp["height"], 60.0, delta=0.1)
        tg = metres(tower["geometry"])
        self.assertTrue(70 <= tg.area <= 130, tg.area)
        block = (499995, 4982945, 500005, 4982955)
        for got, want in zip(tg.bounds, block):
            self.assertLess(abs(got - want), 1.5)

    def test_building_outside_the_raster_is_unchanged_and_counted(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        inside = building(1, 499990, 4982940, 500010, 4982960)
        outside = building(2, 500400, 4982940, 500420, 4982960, height=12)
        feats, _, out = self.height_run([inside, outside], arr)
        self.assertEqual(len(feats), 2)
        self.assertEqual(feats[1]["properties"], outside["properties"])
        self.assertIn("no raster cells: kept as it was: 1", out)
        self.assertAlmostEqual(feats[0]["properties"]["height"], 10.0, delta=0.1)

    def test_one_metre_building_is_unchanged(self):
        arr = blank()
        paint(arr, 499980, 4982940, 500020, 4982960, 10.0)
        tiny = building(3, 499990, 4982945, 499991, 4982946, height=5)
        feats, _, _ = self.height_run([tiny], arr)
        self.assertEqual(feats[0]["properties"], tiny["properties"])

    def test_unnamed_building_inside_another_is_removed(self):
        arr = blank()
        paint(arr, 499970, 4982920, 500030, 4982980, 10.0)
        outer = building(1, 499970, 4982920, 500030, 4982980)
        inner = building(2, 499995, 4982945, 500005, 4982955)
        feats, _, out = self.height_run([outer, inner], arr)
        self.assertEqual([f["properties"]["osm_id"] for f in feats], [1])
        self.assertIn("outline inside another, dropped: 1", out)

    def test_named_building_inside_unnamed_one_is_kept_and_cut_out(self):
        arr = blank()
        paint(arr, 499980, 4982930, 500020, 4982970, 10.0)
        paint(arr, 499995, 4982945, 500005, 4982955, 12.0)     # 12 m, not 10: avoids the tie in the printed list
        outer = building(1, 499980, 4982930, 500020, 4982970)
        inner = building(2, 499995, 4982945, 500005, 4982955, name="Tiny Hall")
        feats, _, _ = self.height_run([outer, inner], arr)
        by_id = {f["properties"]["osm_id"]: f for f in feats}
        self.assertEqual(set(by_id), {1, 2})
        self.assertEqual(by_id[2]["properties"]["name"], "Tiny Hall")
        cut = metres(by_id[1]["geometry"])
        self.assertAlmostEqual(cut.area, 1600 - 100, delta=1.0)
        self.assertEqual(len(cut.interiors), 1)

    def test_equal_heights_with_a_name_and_an_id_do_not_crash_the_listing(self):
        # Regression: main() once sorted (height, name or osm_id) tuples for its "tallest" print, so a named and an
        # unnamed building at the same height compared str with int and raised TypeError after writing its outputs.
        arr = blank()
        paint(arr, 499980, 4982930, 500020, 4982970, 10.0)
        paint(arr, 499900, 4982900, 499920, 4982920, 10.0)
        a = building(1, 499980, 4982930, 500020, 4982970)
        b = building(2, 499900, 4982900, 499920, 4982920, name="Corner Shop")
        self.height_run([a, b], arr)

    def test_buildings_without_sources_need_a_base_licence(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        b = building(1, 499990, 4982940, 500010, 4982960, sources=None)
        with self.assertRaises(SystemExit):
            self.height_run([b], arr)

    def test_base_licence_starts_the_sources(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        b = building(1, 499990, 4982940, 500010, 4982960, sources=None)
        feats, _, _ = self.height_run([b], arr,
                                      extra=["--base-dataset", "OSM", "--base-license", "ODbL"])
        srcs = feats[0]["properties"]["sources"]
        self.assertEqual(srcs[0], {"dataset": "OSM", "license": "ODbL"})
        self.assertEqual(srcs[-1], RASTER_SOURCE)
        self.assertEqual(len(srcs), 2)

    def test_surface_minus_ground_matches_the_height_run(self):
        arr = blank()
        paint(arr, 499980, 4982930, 500020, 4982970, 15.0)
        paint(arr, 499995, 4982945, 500005, 4982955, 60.0)
        paint(arr, 499900, 4982900, 499920, 4982920, 10.0)
        feats_in = [building(1, 499980, 4982930, 500020, 4982970),
                    building(2, 499900, 4982900, 499920, 4982920)]
        h_feats, h_parts, _ = self.height_run(feats_in, arr)

        col = np.arange(SIZE, dtype=np.float32) + 0.5
        ground = np.tile(50.0 + 0.05 * col, (SIZE, 1)).astype(np.float32)
        dsm = np.where(arr == -9999, np.float32(-9999), ground + arr).astype(np.float32)
        dsm_p = self.write_raster("dsm.tif", dsm)
        dtm_p = self.write_raster("dtm.tif", ground)
        s_feats, s_parts, _ = self.run_main(feats_in, ["--surface", dsm_p, "--ground", dtm_p])

        for hf, sf in zip(h_feats, s_feats):
            self.assertAlmostEqual(sf["properties"]["height"], hf["properties"]["height"], delta=0.1)
        self.assertEqual(len(h_parts), len(s_parts))
        self.assertEqual(len(s_parts), 2)
        self.assertAlmostEqual(s_feats[0]["properties"]["height"], 60.0, delta=0.1)
        self.assertAlmostEqual(s_feats[1]["properties"]["height"], 10.0, delta=0.1)

    def test_proj_names_a_raster_without_epsg(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        p = self.write_raster("noepsg.tif", arr, epsg=None)
        feats, _, _ = self.run_main([building(1, 499990, 4982940, 500010, 4982960)],
                                    ["--height", p], extra=["--proj", "utm:18N"])
        self.assertAlmostEqual(feats[0]["properties"]["height"], 10.0, delta=0.1)

    def test_raster_without_epsg_and_no_proj_is_refused(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        p = self.write_raster("noepsg.tif", arr, epsg=None)
        with self.assertRaises(SystemExit):
            self.run_main([building(1, 499990, 4982940, 500010, 4982960)], ["--height", p])

    def test_bbox_leaves_out_a_tower_wholly_outside_it(self):
        arr = blank()
        paint(arr, 499980, 4982930, 500020, 4982970, 15.0)
        paint(arr, 500005, 4982945, 500015, 4982955, 60.0)     # the tower is on the east side
        feats_in = [building(1, 499980, 4982930, 500020, 4982970)]
        _, parts, _ = self.height_run(feats_in, arr)
        self.assertEqual(len(parts), 2)                        # control: without a box the tower is there

        w, s = PROJ.inverse(499900.0, 4982900.0)
        e, n = PROJ.inverse(499990.0, 4983000.0)
        feats, parts, _ = self.height_run(feats_in, arr, extra=["--bbox", str(w), str(s), str(e), str(n)])
        self.assertEqual(parts, [])
        self.assertNotIn("has_parts", feats[0]["properties"])


BASE = {"dataset": "OSM", "license": "ODbL"}


def tower_scene():
    """A 40 x 40 m building (15 m podium, 10 x 10 m tower at 60 m) and its raster."""
    arr = blank()
    paint(arr, 499980, 4982930, 500020, 4982970, 15.0)
    paint(arr, 499995, 4982945, 500005, 4982955, 60.0)
    return arr


class Nesting(Base):
    def nested_features(self):
        """Named A inside unnamed B inside unnamed C (concentric squares)."""
        return [building(1, 499995, 4982945, 500005, 4982955, name="Tiny Hall"),
                building(2, 499980, 4982930, 500020, 4982970),
                building(3, 499970, 4982920, 500030, 4982980)]

    def test_nested_chain_keeps_a_and_c_with_a_hole_in_either_order(self):
        arr = blank()
        paint(arr, 499970, 4982920, 500030, 4982980, 10.0)
        results = []
        for feats_in in (self.nested_features(), list(reversed(self.nested_features()))):
            feats, _, _ = self.height_run(feats_in, arr)
            results.append(({f["properties"]["osm_id"] for f in feats},
                            {f["properties"]["osm_id"]: metres(f["geometry"]).area for f in feats}))
        self.assertEqual(results[0][0], {1, 3})
        self.assertEqual(results[1][0], {1, 3})
        for oid in (1, 3):
            self.assertAlmostEqual(results[0][1][oid], results[1][1][oid], delta=0.01)
        c_area = results[0][1][3]
        self.assertAlmostEqual(c_area, 3600 - 100, delta=1.0)
        feats, _, _ = self.height_run(self.nested_features(), arr)
        c = next(f for f in feats if f["properties"]["osm_id"] == 3)
        self.assertEqual(len(metres(c["geometry"]).interiors), 1)

    def test_identical_unnamed_outlines_keep_one(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        a = building(1, 499990, 4982940, 500010, 4982960)
        b = building(2, 499990, 4982940, 500010, 4982960)
        feats, _, _ = self.height_run([a, b], arr)
        self.assertEqual(len(feats), 1)

    def test_identical_named_and_unnamed_keep_the_named_either_order(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        named = building(1, 499990, 4982940, 500010, 4982960, name="Hall")
        unnamed = building(2, 499990, 4982940, 500010, 4982960)
        for order in ([named, unnamed], [unnamed, named]):
            with self.subTest(first=order[0]["properties"]["osm_id"]):
                feats, _, _ = self.height_run(order, arr)
                self.assertEqual([f["properties"]["osm_id"] for f in feats], [1])
                self.assertEqual(feats[0]["properties"]["name"], "Hall")


class Credit(Base):
    def test_parts_carry_the_buildings_credit_then_the_raster(self):
        feats_in = [building(1, 499980, 4982930, 500020, 4982970)]
        feats, parts, _ = self.height_run(feats_in, tower_scene())
        want = feats[0]["properties"]["sources"]
        self.assertEqual(want, OWN + [RASTER_SOURCE])
        self.assertEqual(len(parts), 2)
        for part in parts:
            with self.subTest(part=part["properties"]["osm_id"]):
                self.assertEqual(part["properties"]["sources"], want)

    def test_property_only_credit_falls_back_to_the_base_entry(self):
        prop_only = [{"dataset": "X", "license": "Y", "property": "/properties/height"}]
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        b = building(1, 499990, 4982940, 500010, 4982960, sources=prop_only)
        feats, _, _ = self.height_run([b], arr, extra=["--base-dataset", "OSM", "--base-license", "ODbL"])
        srcs = feats[0]["properties"]["sources"]
        self.assertEqual(srcs, [BASE, RASTER_SOURCE])
        with self.assertRaises(SystemExit):
            self.height_run([b], arr)

    def test_unmeasured_building_without_credit_gets_the_base_only(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        inside = building(1, 499990, 4982940, 500010, 4982960)
        outside = building(2, 500400, 4982940, 500420, 4982960, sources=None, height=12)
        feats, _, _ = self.height_run([inside, outside], arr,
                                      extra=["--base-dataset", "OSM", "--base-license", "ODbL"])
        by_id = {f["properties"]["osm_id"]: f["properties"] for f in feats}
        self.assertEqual(by_id[2]["sources"], [BASE])
        self.assertNotIn("osm_height", by_id[2])
        self.assertEqual(by_id[2]["height"], 12)


class Repair(Base):
    def test_bow_tie_outline_is_repaired_not_a_crash(self):
        arr = blank()
        paint(arr, 499980, 4982930, 500020, 4982970, 10.0)
        lon, lat = PROJ.inverse(np.array([499980.0, 500020.0, 500020.0, 499980.0, 499980.0]),
                                np.array([4982930.0, 4982970.0, 4982930.0, 4982970.0, 4982930.0]))
        ring = [[float(x), float(y)] for x, y in zip(lon, lat)]
        bow = {"type": "Feature", "properties": {"osm_id": 1, "sources": OWN},
               "geometry": {"type": "Polygon", "coordinates": [ring]}}
        self.assertFalse(metres(bow["geometry"]).is_valid)
        feats, _, out = self.height_run([bow], arr)
        self.assertIn("invalid outline repaired: 1", out)
        self.assertTrue(metres(feats[0]["geometry"]).is_valid)
        self.assertAlmostEqual(metres(feats[0]["geometry"]).area, 800, delta=10)


class Arguments(Base):
    def test_percentile_below_50_is_refused(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        with self.assertRaises(SystemExit):
            self.height_run([building(1, 499990, 4982940, 500010, 4982960)], arr, extra=["--percentile", "40"])

    def test_base_dataset_needs_base_license_and_the_reverse(self):
        arr = blank()
        paint(arr, 499990, 4982940, 500010, 4982960, 10.0)
        b = [building(1, 499990, 4982940, 500010, 4982960)]
        with self.assertRaises(SystemExit):
            self.height_run(b, arr, extra=["--base-dataset", "OSM"])
        with self.assertRaises(SystemExit):
            self.height_run(b, arr, extra=["--base-license", "ODbL"])


if __name__ == "__main__":
    unittest.main()
