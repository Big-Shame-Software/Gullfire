"""The GeoJSON adapter and the convert core, on fixtures generated here (no real map data).

A made-up town: two buildings with heights in feet, a tower with a part, a road, a river line and a lake,
in a non-Overture property layout, mapped into the raw/ contract."""
import json
import os
import tempfile
import unittest

from mapgen import convert, discovery, rawdir
from mapgen.adapters import geojson as g

BBOX = [10.0, 50.0, 10.02, 50.02]
ORIGIN = [10.01, 50.01]


def square(x, y, d=0.0005):
    return {"type": "Polygon", "coordinates": [[[x, y], [x + d, y], [x + d, y + d], [x, y + d], [x, y]]]}


def fc(features, **extra):
    return dict({"type": "FeatureCollection", "features": features}, **extra)


def feat(geom, **props):
    return {"type": "Feature", "properties": props, "geometry": geom}


def town():
    return {
        "buildings.geojson": fc([
            feat(square(10.005, 50.005), BIN=101, HEIGHT_FT=100, NAME="Hall"),
            feat(square(10.007, 50.007), BIN=102, HEIGHT_FT="33", NAME=None),
            feat(square(10.009, 50.009), BIN=103, HEIGHT_FT=None, FLOORS=4, PARTS=True),
        ]),
        "parts.geojson": fc([
            feat(square(10.009, 50.009, 0.0002), PART_OF="103", TOP_FT=656.2, BOTTOM_FT=0),
        ]),
        "roads.geojson": fc([
            feat({"type": "LineString", "coordinates": [[10.002, 50.002], [10.018, 50.018]]}, KIND="residential",
                 STREET="Main Street"),
        ]),
        "water.geojson": fc([
            feat({"type": "LineString", "coordinates": [[10.0, 50.012], [10.02, 50.013]]}, TYPE="river", NAME="Test River"),
            feat(square(10.015, 50.002, 0.002), TYPE="lake", NAME="Test Lake"),
        ]),
    }


def source_block(**over):
    block = {
        "adapter": "geojson",
        "layers": {
            "building": {"path": "buildings.geojson", "id": "BIN", "dataset": "Test Footprints", "license": "CC0-1.0",
                         "properties": {"height": {"from": "HEIGHT_FT", "scale": 0.3048},
                                        "num_floors": "FLOORS", "names.primary": "NAME", "has_parts": "PARTS"}},
            "building_part": {"path": "parts.geojson", "dataset": "Test Footprints", "license": "CC0-1.0",
                              "properties": {"height": {"from": "TOP_FT", "scale": 0.3048},
                                             "min_height": {"from": "BOTTOM_FT", "scale": 0.3048},
                                             "building_id": "PART_OF"}},
            "segment": {"path": "roads.geojson", "dataset": "Test Roads", "license": "CC0-1.0",
                        "properties": {"subtype": {"value": "road"}, "class": "KIND", "names.primary": "STREET"}},
            "water": {"path": "water.geojson", "dataset": "Test Water", "license": "CC0-1.0",
                      "properties": {"subtype": "TYPE", "names.primary": "NAME"}},
        },
    }
    block.update(over)
    return block


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.data = os.path.join(self.tmp.name, "data")
        self.out = os.path.join(self.tmp.name, "out", "Town")
        os.makedirs(self.data)
        self.write_inputs(town())

    def tearDown(self):
        self.tmp.cleanup()

    def write_inputs(self, files):
        for base, doc in files.items():
            with open(os.path.join(self.data, base), "w", encoding="utf-8") as fh:
                if isinstance(doc, str):
                    fh.write(doc)
                else:
                    json.dump(doc, fh)

    def city(self, **over):
        return {"id": "town", "name": "Town", "bbox": tuple(BBOX), "origin": tuple(ORIGIN),
                "source": source_block(**over), "config_dir": self.data}

    def run_city(self, city=None):
        return convert.run(city or self.city(), self.out, log=lambda *a: None)

    def raw(self, layer):
        with open(os.path.join(self.out, "raw", f"{layer}.geojsonl"), encoding="utf-8") as fh:
            return [json.loads(line) for line in fh if line.strip()]


class Mapping(Base):
    def test_town_converts_and_validates(self):
        report, checked = self.run_city()
        self.assertTrue(checked.ok, checked.text())
        self.assertEqual(report["layers"]["building"]["features"], 3)
        self.assertEqual(dict(checked.heights), {"measured": 3})     # 101 and 102 measured; 103 has parts; the part

    def test_scale_turns_feet_into_metres(self):
        self.run_city()
        b = {f["id"]: f["properties"] for f in self.raw("building")}
        self.assertAlmostEqual(b["101"]["height"], 30.48)
        self.assertAlmostEqual(b["102"]["height"], 33 * 0.3048)         # a numeric string is read as a number
        self.assertNotIn("height", b["103"])                             # null stays missing
        self.assertEqual(b["103"]["num_floors"], 4)
        self.assertEqual(b["101"]["names"]["primary"], "Hall")
        self.assertTrue(b["103"]["has_parts"])
        part = self.raw("building_part")[0]["properties"]
        self.assertAlmostEqual(part["height"], 656.2 * 0.3048)
        self.assertEqual(part["building_id"], "103")

    def test_ids_from_a_property_are_strings(self):
        self.run_city()
        self.assertEqual([f["id"] for f in self.raw("building")], ["101", "102", "103"])

    def test_generated_ids_are_stable(self):
        self.run_city()
        first = [f["id"] for f in self.raw("segment")] + [f["id"] for f in self.raw("water")]
        self.assertEqual(first, ["segment-1", "water-1", "water-2"])
        before = open(os.path.join(self.out, "raw", "segment.geojsonl"), "rb").read()
        self.run_city()
        self.assertEqual(open(os.path.join(self.out, "raw", "segment.geojsonl"), "rb").read(), before)

    def test_sources_are_stamped(self):
        self.run_city()
        self.assertEqual(self.raw("segment")[0]["properties"]["sources"], [{"dataset": "Test Roads", "license": "CC0-1.0"}])
        with open(os.path.join(self.out, "raw", "source.json"), encoding="utf-8") as fh:
            src = json.load(fh)
        self.assertEqual(sorted(e["dataset"] for e in src["licences"]), ["Test Footprints", "Test Roads", "Test Water"])
        self.assertEqual(src["attribution"], "CC0-1.0 (Test Footprints, Test Roads, Test Water).")
        self.assertEqual(src["overtureRelease"], "none: geojson (Test Footprints, Test Roads, Test Water)")
        self.assertEqual(src["converter"], {"adapter": "geojson", "config": "town"})
        self.assertEqual(g.sources(self.city()), [{"dataset": "Test Footprints", "license": "CC0-1.0"},
                                                  {"dataset": "Test Roads", "license": "CC0-1.0"},
                                                  {"dataset": "Test Water", "license": "CC0-1.0"}])

    def test_release_and_attribution_from_the_config(self):
        self.run_city(self.city(release="2026-11-18.0", attribution="Map data from the test."))
        with open(os.path.join(self.out, "raw", "source.json"), encoding="utf-8") as fh:
            src = json.load(fh)
        self.assertEqual(src["overtureRelease"], "2026-11-18.0")
        self.assertTrue(src["attribution"].startswith("Map data from the test. CC0-1.0"))

    def test_unstated_licence_needs_allow(self):
        city = self.city()
        city["source"]["layers"]["segment"]["license"] = None
        _, checked = self.run_city(city)
        self.assertEqual(checked.codes(), ["unstated-licence"])
        city["source"]["allowUnstated"] = ["Test Roads"]
        _, checked = self.run_city(city)
        self.assertTrue(checked.ok, checked.text())
        with open(os.path.join(self.out, "raw", "source.json"), encoding="utf-8") as fh:
            self.assertIn("Includes Test Roads data.", json.load(fh)["attribution"])

    def test_water_is_clipped_and_the_river_chained(self):
        self.run_city()
        clipped = self.raw("water_clipped")
        self.assertEqual(sorted(f["properties"]["subtype"] for f in clipped), ["lake", "river"])
        with open(os.path.join(self.out, "routes", "river_chains.json"), encoding="utf-8") as fh:
            chains = json.load(fh)
        self.assertEqual(chains["riverNames"], ["Test River"])
        self.assertEqual(len(chains["chains"]), 1)
        self.assertGreater(chains["chains"][0]["lengthM"], 1300)

    def test_empty_building_part_when_not_given(self):
        city = self.city()
        del city["source"]["layers"]["building_part"]
        city["source"]["layers"]["building"]["properties"].pop("has_parts")
        _, checked = self.run_city(city)
        self.assertTrue(checked.ok, checked.text())
        self.assertEqual(os.path.getsize(os.path.join(self.out, "raw", "building_part.geojsonl")), 0)

    def test_height_cap(self):
        _, checked = self.run_city(self.city(heightCap=150))
        self.assertTrue(checked.ok)
        self.assertEqual(self.raw("building_part")[0]["properties"]["height"], 150)

    def test_height_over_1000_without_cap_fails_validation(self):
        files = town()
        files["parts.geojson"]["features"][0]["properties"]["TOP_FT"] = 4000
        self.write_inputs(files)
        _, checked = self.run_city()
        self.assertEqual(checked.codes(), ["height-range"])

    def test_keep_false_drops_unmapped_properties(self):
        city = self.city()
        city["source"]["layers"]["segment"]["keep"] = False
        self.run_city(city)
        props = self.raw("segment")[0]["properties"]
        self.assertNotIn("KIND", props)
        self.assertEqual(props["class"], "residential")
        building = self.raw("building")[0]["properties"]
        self.assertIn("HEIGHT_FT", building)                    # keep defaults to true

    def test_geojson_lines_and_record_separators(self):
        lines = "\x1e" + json.dumps(town()["roads.geojson"]["features"][0]) + "\n\n"
        self.write_inputs({"roads.geojsons": lines})
        city = self.city()
        city["source"]["layers"]["segment"]["path"] = "roads.geojsons"
        _, checked = self.run_city(city)
        self.assertTrue(checked.ok, checked.text())
        self.assertEqual(self.raw("segment")[0]["id"], "segment-1")


class Passthrough(Base):
    def test_overture_shaped_lines_are_copied_byte_for_byte(self):
        lines = [
            {"id": "a1", "type": "Feature", "geometry": square(10.005, 50.005),
             "properties": {"height": 20.0, "sources": [{"dataset": "X", "license": "CC0-1.0", "record_id": "1"}]}},
            {"id": "a2", "type": "Feature", "geometry": square(10.006, 50.006),
             "properties": {"num_floors": 2, "sources": [{"dataset": "X", "license": "CC0-1.0"}]}},
        ]
        # Odd spacing and key order on purpose: an unchanged line must not be re-serialised.
        text = "".join(json.dumps(f, indent=None, separators=(", ", " : ")) + "\n" for f in lines)
        self.write_inputs({"b.geojsonl": text})
        city = self.city()
        city["source"]["layers"]["building"] = {"path": "b.geojsonl"}
        report, _ = self.run_city(city)
        with open(os.path.join(self.out, "raw", "building.geojsonl"), encoding="utf-8") as fh:
            self.assertEqual(fh.read(), text)
        self.assertEqual(report["layers"]["building"]["unchanged"], 2)

    def test_a_mapping_that_changes_nothing_keeps_the_line(self):
        line = json.dumps({"id": "a1", "type": "Feature", "geometry": square(10.005, 50.005),
                           "properties": {"height": 20.0, "names": {"primary": "A"},
                                          "sources": [{"dataset": "X", "license": "CC0-1.0"}]}}) + "\n"
        self.write_inputs({"b.geojsonl": line})
        city = self.city()
        city["source"]["layers"]["building"] = {"path": "b.geojsonl", "properties": {"names.primary": "names.primary"}}
        report, _ = self.run_city(city)
        self.assertEqual(report["layers"]["building"]["unchanged"], 1)


class LocalFrame(Base):
    def test_metres_become_lonlat_and_back(self):
        metres = fc([feat({"type": "Polygon", "coordinates": [[[100, 200], [150, 200], [150, 260], [100, 260], [100, 200]]]},
                          H=30)])
        self.write_inputs({"m.geojson": metres})
        city = self.city(frame="local")
        city["source"]["layers"]["building"] = {"path": "m.geojson", "dataset": "Game", "license": "CC0-1.0",
                                                "properties": {"height": "H"}}
        for layer in ("building_part", "segment", "water"):
            city["source"]["layers"].pop(layer)
        self.write_inputs({"none.geojson": fc([])})
        city["source"]["layers"]["segment"] = {"path": "none.geojson"}
        city["source"]["layers"]["water"] = {"path": "none.geojson"}
        _, checked = self.run_city(city)
        self.assertTrue(checked.ok, checked.text())
        ring = self.raw("building")[0]["geometry"]["coordinates"][0]
        back = rawdir.local_frame(ORIGIN)(ring)
        for (x, y), (ex, ey) in zip(back.tolist(), [[100, 200], [150, 200], [150, 260], [100, 260], [100, 200]]):
            self.assertAlmostEqual(x, ex, places=6)
            self.assertAlmostEqual(y, ey, places=6)


class Refusals(Base):
    def refused(self, city, text):
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city(city)
        self.assertIn(text, str(ctx.exception))

    def test_projected_crs_on_the_collection(self):
        files = town()
        files["roads.geojson"]["crs"] = {"type": "name", "properties": {"name": "urn:ogc:def:crs:EPSG::3857"}}
        self.write_inputs(files)
        self.refused(self.city(), "declares a CRS other than WGS84")

    def test_projected_crs_on_a_feature(self):
        f = dict(town()["roads.geojson"]["features"][0], crs={"type": "name", "properties": {"name": "EPSG:2263"}})
        self.write_inputs({"roads.geojson": fc([f])})
        self.refused(self.city(), "roads.geojson feature 1: declares a CRS")

    def test_projected_coordinates(self):
        self.write_inputs({"roads.geojson": fc([feat({"type": "LineString", "coordinates": [[987654.0, 210000.0], [988000.0, 210500.0]]})])})
        self.refused(self.city(), "outside lon/lat range")

    def test_not_a_number(self):
        files = town()
        files["buildings.geojson"]["features"][0]["properties"]["HEIGHT_FT"] = "tall"
        self.write_inputs(files)
        self.refused(self.city(), "height is 'tall', not a number")

    def test_missing_input(self):
        city = self.city()
        city["source"]["layers"]["water"]["path"] = "nope.geojson"
        self.refused(city, "nope.geojson is not a file")

    def test_unknown_layer_and_keys(self):
        city = self.city()
        city["source"]["layers"]["trees"] = {"path": "x.geojson"}
        self.refused(city, "unknown layer 'trees'")
        self.refused(self.city(colour="red"), "unknown key(s) colour")

    def test_required_layer(self):
        city = self.city()
        del city["source"]["layers"]["segment"]
        self.refused(city, "source.layers.segment is required")

    def test_overture_config(self):
        city = self.city()
        city["source"] = {"adapter": "overture"}
        self.refused(city, "is an Overture map")

    def test_will_not_write_over_an_overture_download(self):
        os.makedirs(os.path.join(self.out, "raw"))
        open(os.path.join(self.out, "raw", "building.geojsonl.state"), "w").close()
        self.refused(self.city(), "holds an Overture download")

    def test_unknown_adapter(self):
        city = self.city()
        city["source"]["adapter"] = "nothing"
        self.refused(city, "no adapter 'nothing'")

    def test_geojson_is_found_as_public(self):
        found = discovery.discover(use_env=False)
        self.assertEqual({k: (a.tag, a.private) for k, a in found.items()},
                         {"geojson": ("public", False), "gltf": ("public", False), "obj": ("public", False)})


if __name__ == "__main__":
    unittest.main()
