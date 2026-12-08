"""The optional land mask (a config's "landMask", D-0081): roads are kept on the land, bridges over water to the
far shore, on fixtures generated here (no real map data). The made-up town is near lon 10, lat 50, as in
test_geojson.py: land on the west, a river polygon in the middle, and far land (neither) to the east."""
import hashlib
import json
import math
import os
import tempfile
import unittest

from mapgen import convert

BBOX = [10.0, 50.0, 10.02, 50.02]
ORIGIN = [10.01, 50.01]
EDGE = 10.01            # the land's east edge
TOL = 1e-9


def square(x, y, d=0.0005):
    return {"type": "Polygon", "coordinates": [[[x, y], [x + d, y], [x + d, y + d], [x, y + d], [x, y]]]}


def fc(features, **extra):
    return dict({"type": "FeatureCollection", "features": features}, **extra)


def feat(geom, **props):
    return {"type": "Feature", "properties": props, "geometry": geom}


def band(x0, x1):
    """A polygon from lon x0 to x1 over the whole latitude range of the test town."""
    return {"type": "Polygon", "coordinates": [[[x0, 49.9], [x1, 49.9], [x1, 50.1], [x0, 50.1], [x0, 49.9]]]}


def land():
    return band(10.0, EDGE)


def river():
    return band(EDGE, 10.015)


# (id, coordinates, road flag or None)
ROADS = [
    ("onland", [[10.002, 50.003], [10.008, 50.004]], None),
    ("far", [[10.016, 50.003], [10.019, 50.004]], None),
    ("cross", [[10.005, 50.006], [10.018, 50.006]], None),
    ("bridge", [[10.005, 50.008], [10.018, 50.008]], "is_bridge"),
    ("tunnel", [[10.005, 50.010], [10.018, 50.010]], "is_tunnel"),
    ("overwater", [[10.012, 50.012], [10.018, 50.012]], "is_bridge"),
    ("u", [[10.008, 50.016], [10.017, 50.016], [10.017, 50.018], [10.008, 50.018]], None),
]


def roads_doc(roads=ROADS):
    out = []
    for rid, coords, flag in roads:
        props = {"RID": rid, "KIND": "residential", "STREET": f"Street {rid}"}
        if flag:
            props["road_flags"] = [{"values": [flag]}]
        out.append(feat({"type": "LineString", "coordinates": coords}, **props))
    return fc(out)


def source_block():
    return {
        "adapter": "geojson",
        "layers": {
            "building": {"path": "buildings.geojson", "id": "BIN", "dataset": "Test Footprints", "license": "CC0-1.0",
                         "properties": {"height": {"from": "HEIGHT_FT", "scale": 0.3048},
                                        "num_floors": "FLOORS", "names.primary": "NAME", "has_parts": "PARTS"}},
            "building_part": {"path": "parts.geojson", "dataset": "Test Footprints", "license": "CC0-1.0",
                              "properties": {"height": {"from": "TOP_FT", "scale": 0.3048},
                                             "min_height": {"from": "BOTTOM_FT", "scale": 0.3048},
                                             "building_id": "PART_OF"}},
            "segment": {"path": "roads.geojson", "id": "RID", "dataset": "Test Roads", "license": "CC0-1.0",
                        "properties": {"subtype": {"value": "road"}, "class": "KIND", "names.primary": "STREET"}},
            "water": {"path": "water.geojson", "dataset": "Test Water", "license": "CC0-1.0",
                      "properties": {"subtype": "TYPE", "names.primary": "NAME"}},
        },
    }


def read(path):
    with open(path, "rb") as fh:
        return fh.read()


def segment_lines(out):
    return read(os.path.join(out, "raw", "segment.geojsonl")).decode("utf-8").splitlines(keepends=True)


def segments(out):
    return {f["id"]: f for f in (json.loads(line) for line in segment_lines(out) if line.strip())}


def source(out):
    return json.loads(read(os.path.join(out, "raw", "source.json")).decode("utf-8"))


def lons(f):
    return [c[0] for c in f["geometry"]["coordinates"]]


def snapshot(out):
    raw = os.path.join(out, "raw")
    return {name: read(os.path.join(raw, name)) for name in sorted(os.listdir(raw))}


class Masked(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.data = os.path.join(self.tmp.name, "data")
        os.makedirs(self.data)
        self.out = os.path.join(self.tmp.name, "out", "Town")
        self.write_inputs({
            "buildings.geojson": fc([feat(square(10.005, 50.005), BIN=101, HEIGHT_FT=100, NAME="Hall")]),
            "parts.geojson": fc([]),
            "roads.geojson": roads_doc(),
            "water.geojson": fc([feat(river(), TYPE="river", NAME="Test River")]),
            "land.geojson": fc([feat(land())]),
        })

    def tearDown(self):
        self.tmp.cleanup()

    def write_inputs(self, files):
        for base, doc in files.items():
            with open(os.path.join(self.data, base), "w", encoding="utf-8") as fh:
                if isinstance(doc, str):
                    fh.write(doc)
                else:
                    json.dump(doc, fh)

    def city(self, mask="land.geojson"):
        city = {"id": "town", "name": "Town", "bbox": tuple(BBOX), "origin": tuple(ORIGIN),
                "source": source_block(), "config_dir": self.data}
        if mask is not None:
            city["landMask"] = mask
        return city

    def run_to(self, name, city=None):
        out = os.path.join(self.tmp.name, name, "Town")
        report, checked = convert.run(city or self.city(), out, log=lambda *a: None)
        return out, checked


class NoMask(Masked):
    def test_without_a_mask_the_output_is_the_same_every_time(self):
        a, _ = self.run_to("a", self.city(mask=None))
        b, _ = self.run_to("b", self.city(mask=None))
        self.assertEqual(read(os.path.join(a, "raw", "segment.geojsonl")), read(os.path.join(b, "raw", "segment.geojsonl")))
        sa, sb = source(a), source(b)
        sa.pop("generatedUtc")
        sb.pop("generatedUtc")
        self.assertEqual(sa, sb)
        self.assertNotIn("landMask", sa)
        self.assertFalse(os.path.exists(os.path.join(a, "raw", "land_mask.geojson")))
        self.assertIn("far", segments(a))                       # every road is kept without a mask


class Clipping(Masked):
    def test_a_road_wholly_on_land_is_the_same_line(self):
        plain, _ = self.run_to("plain", self.city(mask=None))
        masked, _ = self.run_to("masked")
        before = [l for l in segment_lines(plain) if json.loads(l)["id"] == "onland"]
        after = [l for l in segment_lines(masked) if json.loads(l)["id"] == "onland"]
        self.assertEqual(len(before), 1)
        self.assertEqual(before, after)

    def test_a_road_wholly_on_far_land_is_gone(self):
        masked, _ = self.run_to("masked")
        self.assertNotIn("far", segments(masked))

    def test_a_road_crossing_the_edge_is_cut_and_keeps_its_properties(self):
        plain, _ = self.run_to("plain", self.city(mask=None))
        masked, _ = self.run_to("masked")
        piece = segments(masked)["cross"]
        self.assertTrue(all(x <= EDGE + TOL for x in lons(piece)), lons(piece))
        self.assertAlmostEqual(min(lons(piece)), 10.005, places=9)
        self.assertEqual(piece["properties"], segments(plain)["cross"]["properties"])
        self.assertEqual(piece["properties"]["class"], "residential")
        self.assertEqual(piece["properties"]["names"]["primary"], "Street cross")

    def test_a_bridge_is_kept_over_the_water_to_the_far_shore(self):
        masked, _ = self.run_to("masked")
        piece = segments(masked)["bridge"]
        self.assertAlmostEqual(min(lons(piece)), 10.005, places=6)
        self.assertAlmostEqual(max(lons(piece)), 10.015, places=6)
        self.assertEqual(source(masked)["landMask"]["segments"]["bridgesOverWater"], 1)

    def test_a_kept_bridge_keeps_its_direction_and_measures_its_water_run(self):
        masked, _ = self.run_to("masked")
        coords = segments(masked)["bridge"]["geometry"]["coordinates"]
        self.assertAlmostEqual(coords[0][0], 10.005, places=6)          # it still starts on the land
        self.assertAlmostEqual(coords[-1][0], 10.015, places=6)
        # 0.005 degrees of longitude over the water, at the town's local frame (rawdir.local_frame, origin lat 50.01)
        expected = 0.005 * math.cos(math.radians(ORIGIN[1])) * 111320.0
        self.assertAlmostEqual(source(masked)["landMask"]["segments"]["bridgeWaterM"], expected, delta=1)

    def test_a_tunnel_gets_no_exception(self):
        masked, _ = self.run_to("masked")
        piece = segments(masked)["tunnel"]
        self.assertTrue(all(x <= EDGE + TOL for x in lons(piece)), lons(piece))
        self.assertAlmostEqual(min(lons(piece)), 10.005, places=9)

    def test_a_bridge_wholly_off_land_is_dropped(self):
        masked, _ = self.run_to("masked")
        self.assertNotIn("overwater", segments(masked))

    def test_a_bridge_whose_water_does_not_start_at_the_land_is_dropped(self):
        # The water is only 10.012-10.015 here, so the bridge's water piece does not reach the land.
        self.write_inputs({"water.geojson": fc([feat(band(10.012, 10.015), TYPE="river", NAME="Far River")]),
                           "roads.geojson": roads_doc([("span", [[10.002, 50.015], [10.014, 50.015]], "is_bridge")])})
        masked, _ = self.run_to("masked")
        piece = segments(masked)["span"]
        self.assertAlmostEqual(max(lons(piece)), EDGE, places=9)
        self.assertEqual(source(masked)["landMask"]["segments"]["bridgesOverWater"], 0)

    def test_a_road_that_leaves_and_returns_to_land_gives_two_pieces(self):
        masked, _ = self.run_to("masked")
        segs = segments(masked)
        self.assertNotIn("u", segs)
        self.assertEqual(sorted(segs), sorted(["onland", "cross", "bridge", "tunnel", "u:1", "u:2"]))
        for rid in ("u:1", "u:2"):
            self.assertTrue(all(x <= EDGE + TOL for x in lons(segs[rid])), (rid, lons(segs[rid])))

    def test_roles_other_than_land_in_the_mask_are_ignored(self):
        land_only, _ = self.run_to("land")
        self.write_inputs({"both.geojson": fc([feat(land()), feat(band(9.9, 10.1), role="water")])})
        both, _ = self.run_to("both", self.city(mask="both.geojson"))
        self.assertEqual(segment_lines(land_only), segment_lines(both))
        self.assertNotIn("far", segments(both))


class BadMask(Masked):
    def test_a_bad_mask_stops_before_raw_is_touched(self):
        good, _ = self.run_to("out")
        before = snapshot(good)
        self.write_inputs({
            "line.geojson": fc([feat({"type": "LineString", "coordinates": [[10.0, 50.0], [10.01, 50.01]]})]),
            "water_only.geojson": fc([feat(land(), role="water")]),
            "odd_properties.geojson": fc([{"type": "Feature", "properties": "x", "geometry": "x"}, 5]),
            "not_utf8.geojson": "",
        })
        with open(os.path.join(self.data, "not_utf8.geojson"), "wb") as fh:
            fh.write(b"\xff\xfe{")
        for mask in ("missing.geojson", "line.geojson", "water_only.geojson", "odd_properties.geojson",
                     "not_utf8.geojson"):
            with self.subTest(mask=mask):
                with self.assertRaises(convert.ConvertError):
                    self.run_to("out", self.city(mask=mask))
                self.assertEqual(snapshot(good), before)

    def test_a_bad_mask_does_not_create_raw(self):
        with self.assertRaises(convert.ConvertError):
            self.run_to("fresh", self.city(mask="missing.geojson"))
        self.assertFalse(os.path.exists(os.path.join(self.tmp.name, "fresh", "Town", "raw")))


class Record(Masked):
    def test_the_mask_is_copied_hashed_and_counted(self):
        masked, checked = self.run_to("masked")
        mask_bytes = read(os.path.join(self.data, "land.geojson"))
        self.assertEqual(read(os.path.join(masked, "raw", "land_mask.geojson")), mask_bytes)
        block = source(masked)["landMask"]
        self.assertEqual(block["file"], "land_mask.geojson")
        self.assertEqual(block["sha256"], hashlib.sha256(mask_bytes).hexdigest())
        counts = block["segments"]
        self.assertEqual(counts["segments"], len(ROADS))
        self.assertEqual(counts["whole"] + counts["cut"] + counts["dropped"], counts["segments"])
        self.assertEqual((counts["whole"], counts["cut"], counts["dropped"]), (1, 4, 2))
        self.assertEqual(counts["bridgesOverWater"], 1)

    def test_a_masked_run_validates(self):
        _, checked = self.run_to("masked")
        self.assertTrue(checked.ok, checked.text())


if __name__ == "__main__":
    unittest.main()
