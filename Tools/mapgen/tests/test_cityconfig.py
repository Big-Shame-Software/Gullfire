"""City config loader: the six maps load to the values fetch_city.py had in code, and each rule has a failing case."""
import json
import os
import tempfile
import unittest

from mapgen import cityconfig as cc

# fetch_city.py's CITIES dictionary as it was before the configs (git HEAD on 2026-11-29), the core keys only.
OLD_CITIES = {
    "chicago": {"name": "Chicago", "bbox": (-87.670, 41.850, -87.600, 41.920), "origin": (-87.635, 41.885)},
    "chicagowide": {"name": "ChicagoWide", "bbox": (-87.720, 41.848, -87.600, 41.925), "origin": (-87.635, 41.885)},
    "chicagowider": {"name": "ChicagoWider", "bbox": (-87.740, 41.848, -87.600, 41.935), "origin": (-87.635, 41.885)},
    "chicagocity": {"name": "ChicagoCity", "bbox": (-87.945, 41.640, -87.520, 42.025), "origin": (-87.635, 41.885)},
    "cookcounty": {"name": "CookCounty", "bbox": (-88.270, 41.465, -87.520, 42.160), "origin": (-87.635, 41.885)},
    "vienna": {"name": "Vienna", "bbox": (16.3396, 48.1788, 16.4204, 48.2512), "origin": (16.380, 48.215),
               "river": "Donaukanal"},
}

GOOD = {"format": "gullfire-city/1", "id": "town", "name": "Town", "bbox": [1.0, 2.0, 1.1, 2.1],
        "origin": [1.05, 2.05], "source": {"adapter": "geojson"}}


class ShippedConfigs(unittest.TestCase):
    def test_the_six_maps_match_the_old_dictionary(self):
        cities = cc.load_all()
        self.assertEqual(sorted(cities), sorted(OLD_CITIES))
        for cid, old in OLD_CITIES.items():
            core = {k: v for k, v in cities[cid].items() if k in ("name", "bbox", "origin", "river")}
            self.assertEqual(core, old, cid)
            self.assertIsInstance(cities[cid]["bbox"], tuple)
            self.assertIsInstance(cities[cid]["origin"], tuple)

    def test_all_six_are_overture(self):
        self.assertEqual(sorted(cc.by_adapter("overture")), sorted(OLD_CITIES))
        self.assertEqual(cc.by_adapter("geojson"), {})


class Rules(unittest.TestCase):
    def bad(self, change, message, drop=()):
        doc = json.loads(json.dumps(GOOD))
        doc.update(change)
        for k in drop:
            doc.pop(k)
        with self.assertRaises(cc.ConfigError) as ctx:
            cc.check(doc, "town.json", expected_id="town")
        self.assertIn(message, str(ctx.exception))
        self.assertIn("town.json", str(ctx.exception))

    def test_good_config_loads(self):
        city = cc.check(GOOD, "town.json", expected_id="town")
        self.assertEqual(city["bbox"], (1.0, 2.0, 1.1, 2.1))
        self.assertEqual(city["source"], {"adapter": "geojson"})
        self.assertNotIn("river", city)

    def test_format(self):
        self.bad({"format": "gullfire-city/2"}, '"format" must be')

    def test_unknown_key(self):
        self.bad({"colour": "red"}, "unknown key(s): colour")

    def test_id_must_match_file_name(self):
        self.bad({"id": "other"}, "is named town.json")

    def test_name_is_a_folder_name(self):
        self.bad({"name": "a/b"}, '"name" must be a folder name')
        self.bad({"name": ".hidden"}, '"name" must be a folder name')

    def test_bbox_shape(self):
        self.bad({"bbox": [1, 2, 3]}, '"bbox" must be')
        self.bad({"bbox": [1, 2, float("nan"), 3]}, '"bbox" must be')
        self.bad({"bbox": [1, 2, True, 3]}, '"bbox" must be')

    def test_bbox_min_below_max(self):
        self.bad({"bbox": [1.1, 2.0, 1.0, 2.1]}, "longitudes must be within -180..180 with min < max")
        self.bad({"bbox": [1.0, 2.1, 1.1, 2.1]}, "latitudes must be within -90..90 with min < max")

    def test_bbox_in_range(self):
        self.bad({"bbox": [-181, 2.0, 1.1, 2.1]}, "longitudes must be within")
        self.bad({"bbox": [1.0, 2.0, 1.1, 91]}, "latitudes must be within")

    def test_origin_inside_bbox(self):
        self.bad({"origin": [1.2, 2.05]}, "is outside")
        self.bad({"origin": [1.05]}, '"origin" must be')

    def test_river_and_note_types(self):
        self.bad({"river": ""}, '"river", when given')
        self.bad({"note": 3}, '"note", when given')

    def test_source_names_an_adapter(self):
        self.bad({"source": {}}, '"source" must be an object naming its "adapter"')
        self.bad({}, '"source" must be', drop=("source",))

    def test_land_mask_is_a_path_copied_to_the_city(self):
        city = cc.check(dict(GOOD, landMask="land.geojson"), "town.json", expected_id="town")
        self.assertEqual(city["landMask"], "land.geojson")
        self.assertNotIn("landMask", cc.check(GOOD, "town.json", expected_id="town"))

    def test_land_mask_must_be_a_non_empty_string(self):
        self.bad({"landMask": ""}, '"landMask", when given, must be the path of a GeoJSON file')
        self.bad({"landMask": 5}, '"landMask", when given, must be the path of a GeoJSON file')

    def test_land_mask_is_refused_for_an_overture_map(self):
        self.bad({"source": {"adapter": "overture"}, "landMask": "land.geojson"},
                 '"landMask" works only with converter maps')


class Files(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, base, text):
        with open(os.path.join(self.dir, base), "w", encoding="utf-8") as fh:
            fh.write(text)

    def test_bad_json_names_the_line(self):
        self.write("town.json", '{"format": ,}')
        with self.assertRaises(cc.ConfigError) as ctx:
            cc.load(os.path.join(self.dir, "town.json"))
        self.assertIn("not valid JSON (line 1", str(ctx.exception))

    def test_missing_file(self):
        with self.assertRaises(cc.ConfigError) as ctx:
            cc.load(os.path.join(self.dir, "none.json"))
        self.assertIn("cannot read it", str(ctx.exception))

    def test_load_all_skips_other_files_and_filters_by_adapter(self):
        self.write("town.json", json.dumps(GOOD))
        other = dict(GOOD, id="city", source={"adapter": "overture"})
        self.write("city.json", json.dumps(other))
        self.write("README.md", "not a config")
        self.write(".hidden.json", "{")
        self.assertEqual(list(cc.load_all(self.dir)), ["city", "town"])
        self.assertEqual(list(cc.by_adapter("geojson", self.dir)), ["town"])


if __name__ == "__main__":
    unittest.main()
