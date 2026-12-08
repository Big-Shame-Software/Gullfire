"""Per-map landmark height (D-0055): the config key, its copy into raw/source.json, and the validation of that copy.

The end-to-end cases use the generated example town (Tools/mapgen/examples/make_town.py), so no map data is needed."""
import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest

from mapgen import cityconfig as cc
from mapgen import convert
from mapgen import validate as v

HERE = os.path.dirname(os.path.abspath(__file__))
MAKE_TOWN = os.path.join(HERE, "..", "examples", "make_town.py")

GOOD = {"format": "gullfire-city/1", "id": "town", "name": "Town", "bbox": [1.0, 2.0, 1.1, 2.1],
        "origin": [1.05, 2.05], "source": {"adapter": "geojson"}}


class Config(unittest.TestCase):
    def check(self, extra):
        doc = dict(GOOD, **extra)
        return cc.check(doc, "town.json", expected_id="town")

    def test_accepts_whole_and_fractional_heights(self):
        self.assertEqual(self.check({"landmarkMinHeight": 60})["landmarkMinHeight"], 60.0)
        self.assertEqual(self.check({"landmarkMinHeight": 60.5})["landmarkMinHeight"], 60.5)
        self.assertIsInstance(self.check({"landmarkMinHeight": 60})["landmarkMinHeight"], float)

    def test_accepts_the_upper_limit(self):
        self.assertEqual(self.check({"landmarkMinHeight": 1000})["landmarkMinHeight"], 1000.0)

    def test_absent_key_is_absent_from_the_city(self):
        self.assertNotIn("landmarkMinHeight", self.check({}))

    def test_rejects_bad_values_and_names_the_key(self):
        for bad in (0, -1, 1001, "60", True, None, [60]):
            with self.subTest(value=bad):
                with self.assertRaises(cc.ConfigError) as ctx:
                    self.check({"landmarkMinHeight": bad})
                self.assertIn("landmarkMinHeight", str(ctx.exception))
                self.assertIn("town.json", str(ctx.exception))


class Example(unittest.TestCase):
    """The example town, converted and validated, with and without the key."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        subprocess.run([sys.executable, "-I", MAKE_TOWN, self.dir], check=True, capture_output=True)
        self.config_path = os.path.join(self.dir, "town.json")
        self.out = os.path.join(self.dir, "out")

    def tearDown(self):
        self.tmp.cleanup()

    def convert(self, extra=None):
        with open(self.config_path, encoding="utf-8") as fh:
            config = json.load(fh)
        config.update(extra or {})
        with open(self.config_path, "w", encoding="utf-8") as fh:
            json.dump(config, fh)
        city = cc.load(self.config_path)
        with contextlib.redirect_stdout(io.StringIO()):     # the converter prints its river notes
            convert.run(city, self.out, log=lambda *a: None)
        return city

    def source(self):
        with open(os.path.join(self.out, "raw", "source.json"), encoding="utf-8") as fh:
            return json.load(fh)

    def write_source(self, doc):
        with open(os.path.join(self.out, "raw", "source.json"), "w", encoding="utf-8") as fh:
            json.dump(doc, fh)

    def test_key_is_copied_into_source_json(self):
        city = self.convert({"landmarkMinHeight": 40})
        self.assertEqual(self.source()["landmarkMinHeight"], 40.0)
        report = v.validate(self.out, city)
        self.assertTrue(report.ok, report.text())

    def test_without_the_key_source_json_has_none_and_validation_passes(self):
        city = self.convert()
        self.assertNotIn("landmarkMinHeight", self.source())
        report = v.validate(self.out, city)
        self.assertTrue(report.ok, report.text())

    def test_editing_source_json_is_a_source_json_error(self):
        city = self.convert({"landmarkMinHeight": 40})
        doc = self.source()
        doc["landmarkMinHeight"] = 41.0
        self.write_source(doc)
        report = v.validate(self.out, city)
        self.assertFalse(report.ok)
        self.assertEqual(report.codes(), ["source-json"], report.text())
        self.assertTrue(any("landmarkMinHeight" in m for m in report.errors["source-json"]), report.text())

    def test_source_json_with_a_height_the_config_does_not_have_is_an_error(self):
        city = self.convert()
        doc = self.source()
        doc["landmarkMinHeight"] = 40.0
        self.write_source(doc)
        report = v.validate(self.out, city)
        self.assertEqual(report.codes(), ["source-json"], report.text())


if __name__ == "__main__":
    unittest.main()
