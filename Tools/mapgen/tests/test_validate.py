"""Validation: a small generated raw/ folder passes, and each rule fails on its own broken copy.

Fixtures are made here in code: two buildings and a part, one road, one river line, one lake. No real map data."""
import copy
import json
import os
import tempfile
import unittest

from mapgen import validate as v

BBOX = (10.0, 50.0, 10.01, 50.01)
CITY = {"name": "Test", "bbox": BBOX, "origin": (10.005, 50.005), "source": {"adapter": "geojson"}}
SRC = [{"dataset": "Generated", "license": "CC0-1.0"}]


def square(x, y, d=0.0005):
    return {"type": "Polygon", "coordinates": [[[x, y], [x + d, y], [x + d, y + d], [x, y + d], [x, y]]]}


def feature(fid, geom, **props):
    f = {"type": "Feature", "properties": dict(props, sources=copy.deepcopy(SRC)), "geometry": geom}
    if fid is not None:
        f["id"] = fid
    return f


def fixture():
    """layer file name -> list of features, plus source.json."""
    layers = {
        "building.geojsonl": [
            feature("b1", square(10.002, 50.002), height=12.5),
            feature("b2", square(10.004, 50.004), num_floors=3, has_parts=True),
        ],
        "building_part.geojsonl": [
            feature("p1", square(10.004, 50.004, 0.0002), height=40, min_height=10, building_id="b2"),
        ],
        "segment.geojsonl": [
            feature("s1", {"type": "LineString", "coordinates": [[10.001, 50.001], [10.009, 50.009]]},
                    subtype="road", **{"class": "residential"}, names={"primary": "Test Street"}),
        ],
        "water.geojsonl": [
            feature("w1", {"type": "LineString", "coordinates": [[10.0, 50.005], [10.01, 50.006]]}, subtype="river"),
            feature("w2", square(10.006, 50.001, 0.001), subtype="lake"),
        ],
        "water_clipped.geojsonl": [
            {"type": "Feature", "properties": {"subtype": "river", "name": None},
             "geometry": {"type": "LineString", "coordinates": [[10.0, 50.005], [10.01, 50.006]]}},
            {"type": "Feature", "properties": {"subtype": "lake", "name": None}, "geometry": square(10.006, 50.001, 0.001)},
        ],
    }
    source = {"city": "Test", "bbox": {"minLon": 10.0, "minLat": 50.0, "maxLon": 10.01, "maxLat": 50.01},
              "origin": {"lon": 10.005, "lat": 50.005}, "overtureRelease": "none: test", "attribution": "Generated.",
              "licences": [{"dataset": "Generated", "license": "CC0-1.0", "count": 6}]}
    return layers, source


class Validate(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.city_dir = self.tmp.name
        os.mkdir(os.path.join(self.city_dir, "raw"))

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, layers, source, raw_lines=None):
        raw = os.path.join(self.city_dir, "raw")
        for base, feats in layers.items():
            with open(os.path.join(raw, base), "w", encoding="utf-8") as fh:
                for f in feats:
                    fh.write(json.dumps(f) + "\n")
                for line in (raw_lines or {}).get(base, []):
                    fh.write(line + "\n")
        if source is not None:
            with open(os.path.join(raw, "source.json"), "w", encoding="utf-8") as fh:
                json.dump(source, fh)

    def run_with(self, change=None, raw_lines=None, city=CITY, **kw):
        layers, source = fixture()
        if change:
            source = change(layers, source) or source
        self.write(layers, source, raw_lines)
        return v.validate(self.city_dir, city, **kw)

    def fails(self, code, text, change=None, **kw):
        report = self.run_with(change, **kw)
        self.assertEqual(report.codes(), [code], report.text())
        self.assertTrue(any(text in m for m in report.errors[code]), report.text())
        return report

    # --- the good fixture --------------------------------------------------------------------------------

    def test_good_fixture_passes(self):
        report = self.run_with()
        self.assertTrue(report.ok, report.text())
        self.assertEqual(report.counts["building"], 2)
        # b1 measured; b2 has parts so is not drawn; p1 measured.
        self.assertEqual(dict(report.heights), {"measured": 2})
        self.assertEqual(report.licences[("Generated", "CC0-1.0")], 6)
        self.assertIn("no errors", report.text())

    def test_floors_and_default_are_counted(self):
        def change(layers, source):
            layers["building.geojsonl"].append(feature("b3", square(10.006, 50.006), num_floors=2))
            layers["building.geojsonl"].append(feature("b4", square(10.007, 50.007)))
        report = self.run_with(change)
        self.assertTrue(report.ok, report.text())
        self.assertEqual(dict(report.heights), {"measured": 2, "floors": 1, "default": 1})

    def test_division_layers_are_optional(self):
        self.assertFalse(os.path.exists(os.path.join(self.city_dir, "raw", "division.geojsonl")))
        self.assertTrue(self.run_with().ok)

    # --- one failing case per rule ----------------------------------------------------------------------

    def test_bad_json(self):
        self.fails("bad-json", "not JSON", raw_lines={"segment.geojsonl": ["{not json"]})
        self.fails("bad-json", "not a GeoJSON Feature", raw_lines={"segment.geojsonl": ['{"type": "Point"}']})

    def test_missing_layer(self):
        def change(layers, source):
            del layers["building_part.geojsonl"]
        self.fails("missing-layer", "raw/building_part.geojsonl is missing", change)

    def test_no_geometry(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["geometry"] = None
        self.fails("no-geometry", "line 1 (id b1): has no geometry", change)

    def test_wrong_type(self):
        def change(layers, source):
            layers["segment.geojsonl"][0]["geometry"] = square(10.001, 50.001)
        self.fails("wrong-type", "a Polygon in a layer that takes LineString", change)

    def test_crs(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["crs"] = {"type": "name", "properties": {"name": "EPSG:3857"}}
        self.fails("crs", "declares a CRS other than WGS84", change)

    def test_wgs84_crs_is_accepted(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["crs"] = {"type": "name",
                                                    "properties": {"name": "urn:ogc:def:crs:OGC:1.3:CRS84"}}
        self.assertTrue(self.run_with(change).ok)

    def test_bad_coordinate_not_finite(self):
        def change(layers, source):
            layers["segment.geojsonl"][0]["geometry"]["coordinates"][1] = [10.009, float("nan")]
        self.fails("bad-coordinate", "is not two or three finite numbers", change)

    def test_bad_coordinate_projected(self):
        def change(layers, source):
            layers["segment.geojsonl"][0]["geometry"]["coordinates"] = [[1113194.9, 6446275.8], [1114307.0, 6447000.0]]
        self.fails("bad-coordinate", "outside lon/lat range (projected coordinates?", change)

    def test_ring_open(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["geometry"]["coordinates"][0].pop()
        self.fails("ring-open", "does not end where it starts", change)

    def test_ring_short(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["geometry"] = {
                "type": "Polygon", "coordinates": [[[10.002, 50.002], [10.003, 50.002], [10.002, 50.002], [10.002, 50.002]]]}
        self.fails("ring-short", "fewer than 3 distinct points", change)

    def test_outside_box(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["geometry"] = square(10.02, 50.002)
        self.fails("outside-box", "lies wholly outside the map's box", change)

    def test_just_outside_and_crossing_are_counted_not_errors(self):
        def change(layers, source):
            layers["building.geojsonl"].append(feature("b5", square(10.01005, 50.005, 0.00001)))   # 0.00005 out
            layers["building.geojsonl"].append(feature("b6", square(10.0098, 50.005)))             # crosses the edge
        report = self.run_with(change)
        self.assertTrue(report.ok, report.text())
        self.assertEqual(report.just_outside["building"], 1)
        self.assertEqual(report.crossing["building"], 1)

    def test_division_points_use_the_padded_box(self):
        def change(layers, source):
            layers["division.geojsonl"] = [feature("d1", {"type": "Point", "coordinates": [10.05, 50.005]},
                                                   local_type="town")]
        self.assertTrue(self.run_with(change).ok)

        def far(layers, source):
            layers["division.geojsonl"] = [feature("d1", {"type": "Point", "coordinates": [10.2, 50.005]})]
        self.fails("outside-box", "division.geojsonl line 1", far)

    def test_height_range(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["properties"]["height"] = 1200
        self.fails("height-range", "height is 1200.0", change)

    def test_height_range_floors_and_min_height(self):
        def floors(layers, source):
            layers["building.geojsonl"][0]["properties"] = dict(layers["building.geojsonl"][0]["properties"],
                                                                height=None, num_floors=400)
        self.fails("height-range", "num_floors x 3.4 is 1360.0", floors)

        def base(layers, source):
            layers["building_part.geojsonl"][0]["properties"]["min_height"] = -5
        self.fails("height-range", "min_height is -5", base)

    def test_missing_id(self):
        def change(layers, source):
            del layers["segment.geojsonl"][0]["id"]
        self.fails("missing-id", "has no \"id\"", change)

    def test_part_without_id_is_allowed(self):
        def change(layers, source):
            del layers["building_part.geojsonl"][0]["id"]
        self.assertTrue(self.run_with(change).ok)

    def test_duplicate_id(self):
        def change(layers, source):
            layers["building.geojsonl"][1]["id"] = "b1"
        self.fails("duplicate-id", "id 'b1' is used twice", change)

    def test_no_source(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["properties"]["sources"] = []
        self.fails("no-source", "no \"sources\" entry naming a dataset", change)

    def test_unstated_licence(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["properties"]["sources"] = [{"dataset": "Survey"}]
            source["licences"].append({"dataset": "Survey", "license": "unstated", "count": 1})
        self.fails("unstated-licence", "source 'Survey' has no licence", change)

    def test_unstated_licence_allowed_on_purpose(self):
        def change(layers, source):
            layers["building.geojsonl"][0]["properties"]["sources"] = [{"dataset": "Survey"}]
            source["licences"].append({"dataset": "Survey", "license": "unstated", "count": 1})
        city = dict(CITY, source={"adapter": "geojson", "allowUnstated": ["Survey"]})
        report = self.run_with(change, city=city)
        self.assertTrue(report.ok, report.text())
        self.assertEqual(report.licences[("Survey", "unstated")], 1)

    def test_source_json_field_missing(self):
        def change(layers, source):
            del source["overtureRelease"]
        self.fails("source-json", "\"overtureRelease\" is missing", change)

    def test_source_json_box_differs(self):
        def change(layers, source):
            source["origin"] = {"lon": 10.0, "lat": 50.0}
        self.fails("source-json", "is not the config's", change)

    def test_not_credited(self):
        def change(layers, source):
            layers["segment.geojsonl"][0]["properties"]["sources"].append({"dataset": "Other", "license": "ODbL-1.0"})
        self.fails("not-credited", "does not list 'Other' under 'ODbL-1.0'", change)

    def test_water_sources_need_the_unclipped_file(self):
        def change(layers, source):
            del layers["water.geojsonl"]
        self.fails("no-source", "raw/water.geojsonl is missing", change)


class SourceJsonMissing(unittest.TestCase):
    def test_missing_file_is_an_error(self):
        with tempfile.TemporaryDirectory() as d:
            os.mkdir(os.path.join(d, "raw"))
            layers, _ = fixture()
            for base, feats in layers.items():
                with open(os.path.join(d, "raw", base), "w") as fh:
                    fh.writelines(json.dumps(f) + "\n" for f in feats)
            report = v.validate(d, CITY)
        self.assertEqual(report.codes(), ["source-json"])
        self.assertIn("raw/source.json is missing", report.errors["source-json"][0])


if __name__ == "__main__":
    unittest.main()
