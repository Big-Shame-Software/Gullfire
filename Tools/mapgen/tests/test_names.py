"""Names for mesh buildings (source.mesh.names): points in footprints, nearest within a distance, duplicates,
object-name patterns, both frames, sources, and refusals. Boxes generated here; y-up, so a box at x 0..20,
z 0..10 covers east 0..20, north -10..0."""
import json
import os

from mapgen import convert
from mapgen.tests.test_obj import ORIGIN, Base, box, obj_text

KX, KY = 111320.0 * 0.6427876096865394, 110574.0     # metres per degree at the test origin's latitude (50.01)


def points(*items):
    """A FeatureCollection of named points; items are (name, east, north) in metres, or (name, lon, lat)."""
    return {"type": "FeatureCollection", "features": [
        {"type": "Feature", "properties": {"NAME": n}, "geometry": {"type": "Point", "coordinates": [x, y]}}
        for n, x, y in items]}


class Names(Base):
    def city_with(self, objects, names_block, frame="local", pts=None):
        if pts is not None:
            with open(os.path.join(self.dir, "names.geojson"), "w") as fh:
                json.dump(pts, fh)
        city = self.city(obj_text(objects), names=names_block)
        city["source"]["frame"] = frame
        return city

    def names_of(self):
        return {f["id"]: (f["properties"].get("names") or {}).get("primary") for f in self.raw("building")}

    def point_block(self, **extra):
        return dict({"path": "names.geojson", "properties": {"names.primary": "NAME"},
                     "dataset": "Test Names", "license": "CC0-1.0"}, **extra)

    def test_a_point_inside_a_footprint(self):
        report, checked = self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)]), ("B", [box(50, 0, 0, 20, 30, 10)])],
                                                       self.point_block(), pts=points(("Hall", 10, -5))))
        self.assertTrue(checked.ok, checked.text())
        self.assertEqual(self.names_of(), {"A": "Hall", "B": None})
        self.assertEqual(report["layers"]["names"]["matched"], 1)

    def test_a_point_in_two_footprints_goes_to_the_tallest(self):
        objects = [("Low", [box(0, 0, 0, 40, 20, 40)]), ("High", [box(10, 0, 10, 10, 90, 10)])]   # High stands inside Low
        self.run_city(self.city_with(objects, self.point_block(), pts=points(("Spire", 15, -15))))
        self.assertEqual(self.names_of(), {"Low": None, "High": "Spire"})

    def test_a_point_near_a_building(self):
        report, _ = self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)])], self.point_block(),
                                                 pts=points(("Kiosk", 30, -5))))           # 10 m east of the box
        self.assertEqual(self.names_of(), {"A": "Kiosk"})
        self.assertEqual((report["layers"]["names"]["matched"], report["layers"]["names"]["nearest"]), (0, 1))

    def test_a_point_too_far_away_is_unmatched_and_listed(self):
        report, checked = self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)])], self.point_block(),
                                                       pts=points(("Lost", 120, -5))))
        self.assertTrue(checked.ok)
        self.assertEqual(self.names_of(), {"A": None})
        self.assertEqual(report["layers"]["names"]["unmatched"], 1)
        self.assertIn("names not placed (no building within 25 m): 'Lost' at E 120 N -5", report["notes"][0])
        report, _ = self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)])], self.point_block(maxDistance=150),
                                                 pts=points(("Lost", 120, -5))))
        self.assertEqual(self.names_of(), {"A": "Lost"})

    def test_two_points_on_one_building(self):
        report, _ = self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)])], self.point_block(),
                                                 pts=points(("First", 5, -5), ("Second", 15, -5))))
        self.assertEqual(self.names_of(), {"A": "First"})
        self.assertEqual(report["layers"]["names"]["duplicate"], 1)

    def test_points_in_lonlat(self):
        lon, lat = ORIGIN[0] + 10 / KX, ORIGIN[1] - 5 / KY
        _, checked = self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)])], self.point_block(), frame="lonlat",
                                                  pts=points(("Hall", lon, lat))))
        self.assertTrue(checked.ok, checked.text())
        self.assertEqual(self.names_of(), {"A": "Hall"})

    def test_sources_record_the_names_dataset(self):
        self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)])], self.point_block(), pts=points(("Hall", 10, -5))))
        self.assertEqual(self.raw("building")[0]["properties"]["sources"],
                         [{"dataset": "Test Mesh", "license": "CC0-1.0"},
                          {"dataset": "Test Names", "license": "CC0-1.0", "property": "names"}])
        with open(os.path.join(self.out, "raw", "source.json")) as fh:
            self.assertIn({"dataset": "Test Names", "license": "CC0-1.0", "count": 1}, json.load(fh)["licences"])

    def test_points_without_a_name_are_counted(self):
        report, _ = self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)])], self.point_block(),
                                                 pts=points(("", 10, -5), (None, 12, -5))))
        self.assertEqual(report["layers"]["names"]["unnamed"], 2)
        self.assertEqual(self.names_of(), {"A": None})

    def test_object_patterns(self):
        objects = [("tower_1", [box(0, 0, 0, 20, 160, 10)]), ("house_1", [box(50, 0, 0, 20, 10, 10)])]
        report, checked = self.run_city(self.city_with(objects, {"objects": {"tower_*": "Main Tower"}}))
        self.assertTrue(checked.ok, checked.text())
        self.assertEqual(self.names_of(), {"tower_1": "Main Tower", "house_1": None})
        self.assertEqual(report["layers"]["names"]["byObject"], 1)

    def test_object_names_come_first(self):
        block = self.point_block(objects={"tower_*": "Main Tower"})
        report, _ = self.run_city(self.city_with([("tower_1", [box(0, 0, 0, 20, 160, 10)])], block,
                                                 pts=points(("Other Name", 10, -5))))
        self.assertEqual(self.names_of(), {"tower_1": "Main Tower"})
        self.assertEqual(report["layers"]["names"]["duplicate"], 1)

    def test_no_names_block_changes_nothing(self):
        report, _ = self.run_city(self.city(obj_text([("A", [box(0, 0, 0, 20, 30, 10)])])))
        self.assertNotIn("names", report["layers"])
        self.assertNotIn("names", self.raw("building")[0]["properties"])

    def test_bad_options_are_refused(self):
        cases = [("not an object", "source.mesh.names: must be an object"),
                 ({"colour": 1, "path": "x"}, "unknown key(s) colour"),
                 ({"dataset": "X"}, 'needs "path"'),
                 ({"objects": {"a*": ""}}, "objects must map name patterns to non-empty names"),
                 ({"path": "names.geojson", "maxDistance": -1}, "maxDistance must be a number"),
                 ({"path": "names.geojson", "properties": {"height": "H"}}, 'properties must map "names.primary"'),
                 ({"path": "missing.geojson"}, "names.path:")]
        for block, msg in cases:
            with self.assertRaises(convert.ConvertError) as ctx:
                self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)])], block, pts=points(("Hall", 10, -5))))
            self.assertIn(msg, str(ctx.exception))

    def test_a_names_file_holds_points_only(self):
        line = {"type": "FeatureCollection", "features": [{"type": "Feature", "properties": {"NAME": "Road"},
                "geometry": {"type": "LineString", "coordinates": [[0, 0], [10, 10]]}}]}
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)])], self.point_block(), pts=line))
        self.assertIn("a names file holds Points only", str(ctx.exception))

    def test_lonlat_points_outside_range_are_refused(self):
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city(self.city_with([("A", [box(0, 0, 0, 20, 30, 10)])], self.point_block(), frame="lonlat",
                                         pts=points(("Far", 500000.0, 4000000.0))))
        self.assertIn("outside lon/lat range", str(ctx.exception))


if __name__ == "__main__":
    import unittest
    unittest.main()
