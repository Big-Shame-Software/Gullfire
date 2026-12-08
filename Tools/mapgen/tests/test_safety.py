"""Fixes from the independent review (2026-11-29): ids, ownership of raw/, failures that must become messages,
route notes, the validator's extra rules, and config loading that a broken converter config cannot stop."""
import json
import os
import tempfile
import unittest

from mapgen import cityconfig, convert
from mapgen.tests.test_geojson import Base, fc, feat, square, town
from mapgen.tests import test_validate as tv


class Ids(Base):
    def lines_city(self, text):
        self.write_inputs({"roads.geojsonl": text})
        city = self.city()
        city["source"]["layers"]["segment"] = {"path": "roads.geojsonl", "dataset": "Test Roads", "license": "CC0-1.0",
                                               "properties": {"subtype": {"value": "road"}, "class": {"value": "residential"}}}
        return city

    def road(self, **extra):
        return json.dumps(dict(feat({"type": "LineString", "coordinates": [[10.002, 50.002], [10.018, 50.018]]}), **extra))

    def test_line_numbers_even_on_the_last_line_without_a_newline(self):
        # Line 1 blank; lines 2 and 3 have no id; line 3 has no final newline (the case the review found).
        self.run_city(self.lines_city("\n" + self.road() + "\n" + self.road()))
        self.assertEqual([f["id"] for f in self.raw("segment")], ["segment-2", "segment-3"])

    def test_generated_id_clashing_with_an_earlier_input_id(self):
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city(self.lines_city(self.road(id="segment-2") + "\n" + self.road() + "\n"))
        self.assertIn("the generated id 'segment-2' is already used", str(ctx.exception))

    def test_input_id_clashing_with_an_earlier_generated_id(self):
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city(self.lines_city(self.road() + "\n" + self.road(id="segment-1") + "\n"))
        self.assertIn("is the same as an id generated", str(ctx.exception))

    def test_an_id_must_be_a_string_or_whole_number(self):
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city(self.lines_city(self.road(id=[1, 2]) + "\n"))
        self.assertIn("an id must be a string or a whole number", str(ctx.exception))

    def test_missing_geometry_is_refused_before_the_water_is_clipped(self):
        files = town()
        files["water.geojson"]["features"][0]["geometry"] = None
        self.write_inputs(files)
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city()
        self.assertIn("water.geojson feature 1: has no geometry", str(ctx.exception))


class Ownership(Base):
    def test_a_folder_the_converter_did_not_write_is_refused(self):
        raw = os.path.join(self.out, "raw")
        os.makedirs(raw)
        with open(os.path.join(raw, "building.geojsonl"), "w") as fh:
            fh.write("{}\n")
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city()
        self.assertIn("holds files the converter did not write", str(ctx.exception))
        with open(os.path.join(raw, "building.geojsonl")) as fh:
            self.assertEqual(fh.read(), "{}\n")                       # untouched

    def test_rerun_removes_layers_the_config_no_longer_names(self):
        city = self.city()
        city["source"]["layers"]["division_area"] = {"path": "areas.geojson", "dataset": "Test Areas", "license": "CC0-1.0"}
        self.write_inputs({"areas.geojson": fc([feat(square(10.004, 50.004, 0.01), subtype="neighborhood",
                                                     names={"primary": "Old Town"})])})
        _, checked = self.run_city(city)
        self.assertTrue(checked.ok, checked.text())
        self.assertTrue(os.path.exists(os.path.join(self.out, "raw", "division_area.geojsonl")))
        _, checked = self.run_city()                                   # the same map without the areas
        self.assertTrue(checked.ok, checked.text())
        self.assertFalse(os.path.exists(os.path.join(self.out, "raw", "division_area.geojsonl")))

    def test_a_failed_run_leaves_nothing_packable(self):
        self.run_city()
        self.assertTrue(os.path.exists(os.path.join(self.out, "raw", "source.json")))
        city = self.city()
        city["source"]["layers"]["water"]["path"] = "none.geojson"
        with self.assertRaises(convert.ConvertError):
            self.run_city(city)
        raw = os.listdir(os.path.join(self.out, "raw"))
        self.assertNotIn("source.json", raw)
        self.assertNotIn("building.geojsonl.partial", raw)
        self.assertFalse(os.path.exists(os.path.join(self.out, "routes", "river_chains.json")))

    def test_leftover_partial_files_are_removed(self):
        self.run_city()
        open(os.path.join(self.out, "raw", "segment.geojsonl.partial"), "w").close()
        self.run_city()
        self.assertNotIn("segment.geojsonl.partial", os.listdir(os.path.join(self.out, "raw")))


class Failures(Base):
    def test_a_crash_in_the_shared_steps_is_a_message(self):
        files = town()
        files["water.geojson"]["features"][0]["properties"]["sources"] = ["not an object"]
        self.write_inputs(files)
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city()
        self.assertIn("the shared steps failed", str(ctx.exception))

    def test_a_river_with_no_path_inside_the_margin(self):
        # The only river line runs 100 m inside the south edge: nothing is 600 m inside.
        files = town()
        files["water.geojson"]["features"][0]["geometry"]["coordinates"] = [[10.0, 50.001], [10.02, 50.001]]
        self.write_inputs(files)
        city = self.city()
        city["river"] = "Test River"
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city(city)
        self.assertIn("has no stretch more than 600 m inside", str(ctx.exception))

    def test_route_notes(self):
        report, _ = self.run_city()
        self.assertEqual(len(report["notes"]), 1)
        self.assertIn('the config names no "river"', report["notes"][0])
        city = self.city()
        city["river"] = "Test River"
        report, _ = self.run_city(city)
        self.assertEqual(report["notes"], [])
        files = town()
        files["water.geojson"] = fc([])
        self.write_inputs(files)
        report, _ = self.run_city()
        self.assertIn("no river or canal lines in the box", report["notes"][0])


class ValidatorRules(unittest.TestCase):
    # The validation fixture's helpers, borrowed rather than inherited so its tests do not run twice.
    setUp, tearDown, write, run_with, fails = (tv.Validate.setUp, tv.Validate.tearDown, tv.Validate.write,
                                               tv.Validate.run_with, tv.Validate.fails)

    def test_id_must_be_a_string(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["id"] = 5
        self.fails("bad-id", "id 5 is not a string", change)

    def test_heights_must_be_numbers(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["properties"]["height"] = "12"
        self.fails("height-range", "height is '12', not a number", change)

        def boolean(layers, source):
            layers["building.geojsonl"][0]["properties"]["height"] = True
        self.fails("height-range", "height is True, not a number", boolean)

    def test_min_height_below_the_top(self):
        def change(layers, source):
            layers["building_part.geojsonl"][0]["properties"]["min_height"] = 40
        self.fails("height-range", "min_height 40 is not below the top (40 m)", change)


class ConfigLoading(unittest.TestCase):
    def test_a_broken_converter_config_does_not_stop_the_overture_maps(self):
        with tempfile.TemporaryDirectory() as d:
            good = {"format": "gullfire-city/1", "id": "a", "name": "A", "bbox": [1, 2, 1.1, 2.1], "origin": [1.05, 2.05],
                    "source": {"adapter": "overture"}}
            with open(os.path.join(d, "a.json"), "w") as fh:
                json.dump(good, fh)
            broken = dict(good, id="b", origin=[50, 50], source={"adapter": "geojson"})     # origin outside the box
            with open(os.path.join(d, "b.json"), "w") as fh:
                json.dump(broken, fh)
            self.assertEqual(list(cityconfig.by_adapter("overture", d)), ["a"])
            with self.assertRaises(cityconfig.ConfigError):
                cityconfig.by_adapter("geojson", d)
            with self.assertRaises(cityconfig.ConfigError):
                cityconfig.load_all(d)
            with open(os.path.join(d, "c.json"), "w") as fh:
                fh.write("{not json")
            with self.assertRaises(cityconfig.ConfigError):            # unreadable: it might be an Overture map
                cityconfig.by_adapter("overture", d)


if __name__ == "__main__":
    unittest.main()
