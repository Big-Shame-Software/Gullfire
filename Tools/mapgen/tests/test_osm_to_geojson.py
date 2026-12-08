"""OpenStreetMap converter (Tools/mapgen/osm_to_geojson.py): queries, each layer's rules, clipping, convert, and the
size refusal in fetch. Synthetic Overpass documents only. Nothing here makes a network request."""
import contextlib
import http.client
import io
import json
import math
import os
import tempfile
import unittest
import urllib.error
from unittest import mock

from shapely.geometry import shape

from mapgen import osm_to_geojson as osm

BBOX = (-75.10, 45.00, -75.00, 45.10)          # W, S, E, N
ODBL = [{"dataset": "OpenStreetMap", "license": "ODbL-1.0"}]


def way(i, tags, lonlat, **extra):
    e = {"type": "way", "id": i, "tags": tags, "geometry": [{"lat": la, "lon": lo} for lo, la in lonlat]}
    e.update(extra)
    return e


def member(role, lonlat):
    return {"type": "way", "role": role, "geometry": [{"lat": la, "lon": lo} for lo, la in lonlat]}


def relation(i, tags, members):
    return {"type": "relation", "id": i, "tags": tags, "members": members}


def square(w, s, d):
    return [(w, s), (w + d, s), (w + d, s + d), (w, s + d), (w, s)]


def doc(*elements):
    return {"elements": list(elements)}


def layer(name, *elements, bbox=BBOX, **kw):
    feats, counts = osm.convert_layer(name, doc(*elements), bbox, **kw)
    return feats, counts


def props(feats):
    return [f["properties"] for f in feats]


class Queries(unittest.TestCase):
    def test_every_query_has_the_bbox_head_and_ends_with_out_geom(self):
        w, s, e, n = BBOX
        qs = osm.queries(BBOX)
        self.assertEqual(sorted(qs), ["area", "building", "road", "water"])
        for layer_name, q in qs.items():
            self.assertIn(f"[bbox:{s},{w},{n},{e}]", q, layer_name)
            self.assertTrue(q.rstrip().endswith("out geom;"), layer_name)

    def test_road_query_has_the_classes_and_their_links(self):
        q = osm.queries(BBOX)["road"]
        self.assertIn("primary_link", q)
        self.assertIn("living_street", q)
        self.assertNotIn("footway", q)

    def test_area_levels_go_into_the_area_query(self):
        self.assertIn('"admin_level"~"^(8)$"', osm.queries(BBOX, area_levels=("8",))["area"])


class Buildings(unittest.TestCase):
    def test_closed_way_with_a_metre_height(self):
        feats, counts = layer("building", way(1, {"building": "yes", "height": "12 m"}, square(-75.05, 45.05, 0.001)))
        self.assertEqual(len(feats), 1)
        self.assertEqual(feats[0]["geometry"]["type"], "Polygon")
        self.assertEqual(feats[0]["properties"]["height"], 12.0)
        self.assertEqual(counts["with height"], 1)

    def test_plain_number_height_is_accepted(self):
        feats, _ = layer("building", way(1, {"building": "yes", "height": "12"}, square(-75.05, 45.05, 0.001)))
        self.assertEqual(feats[0]["properties"]["height"], 12.0)

    def test_feet_height_is_not_used_and_is_counted(self):
        feats, counts = layer("building", way(1, {"building": "yes", "height": "40'"}, square(-75.05, 45.05, 0.001)))
        self.assertEqual(len(feats), 1)
        self.assertNotIn("height", feats[0]["properties"])
        self.assertEqual(counts["height tag not a plain number of metres, ignored"], 1)
        self.assertEqual(counts["no height (6 m default)"], 1)

    def test_levels_without_height_give_num_floors(self):
        feats, counts = layer("building", way(1, {"building": "yes", "building:levels": "3"},
                                              square(-75.05, 45.05, 0.001)))
        self.assertEqual(feats[0]["properties"]["num_floors"], 3.0)
        self.assertNotIn("height", feats[0]["properties"])
        self.assertEqual(counts["with floors only"], 1)

    def test_open_way_is_dropped_and_counted(self):
        open_line = [(-75.05, 45.05), (-75.049, 45.05), (-75.049, 45.051), (-75.05, 45.051)]
        feats, counts = layer("building", way(2, {"building": "yes"}, open_line))
        self.assertEqual(feats, [])
        self.assertEqual(counts["dropped (no closed outline)"], 1)

    def test_multipolygon_with_split_outer_and_one_inner(self):
        outer_a = [(-75.05, 45.05), (-75.04, 45.05), (-75.04, 45.06)]
        outer_b = [(-75.04, 45.06), (-75.05, 45.06), (-75.05, 45.05)]
        inner = square(-75.047, 45.053, 0.004)
        rel = relation(9, {"building": "yes", "name": "Hall"},
                       [member("outer", outer_a), member("outer", outer_b), member("inner", inner)])
        feats, counts = layer("building", rel)
        self.assertEqual(len(feats), 1, counts)
        g = feats[0]["geometry"]
        self.assertEqual(g["type"], "Polygon")
        self.assertEqual(len(g["coordinates"]), 2)          # outer ring and one interior ring
        self.assertEqual(feats[0]["properties"]["name"], "Hall")
        self.assertEqual(feats[0]["properties"]["osm_id"], "relation/9")

    def test_every_feature_has_osm_id_and_sources(self):
        feats, _ = layer("building", way(1, {"building": "yes"}, square(-75.05, 45.05, 0.001)),
                         relation(9, {"building": "yes"}, [member("outer", square(-75.06, 45.06, 0.001))]))
        self.assertEqual(sorted(p["osm_id"] for p in props(feats)), ["relation/9", "way/1"])
        for p in props(feats):
            self.assertEqual(p["sources"], ODBL)

    def test_building_wholly_outside_is_dropped(self):
        feats, counts = layer("building", way(1, {"building": "yes"}, square(-74.9, 45.05, 0.001)))
        self.assertEqual(feats, [])
        self.assertEqual(counts["wholly outside the box, dropped"], 1)

    def test_building_crossing_the_edge_is_kept_whole(self):
        feats, _ = layer("building", way(1, {"building": "yes"}, square(-75.101, 45.05, 0.002)))
        self.assertEqual(len(feats), 1)
        minx = shape(feats[0]["geometry"]).bounds[0]
        self.assertAlmostEqual(minx, -75.101, places=9)     # not clipped


class Roads(unittest.TestCase):
    LINE = [(-75.06, 45.05), (-75.05, 45.05)]

    def test_link_road_takes_the_base_class(self):
        feats, _ = layer("road", way(1, {"highway": "primary_link"}, self.LINE))
        self.assertEqual(feats[0]["properties"]["class"], "primary")
        self.assertEqual(feats[0]["geometry"]["type"], "LineString")

    def test_footway_is_skipped(self):
        feats, counts = layer("road", way(1, {"highway": "footway"}, self.LINE))
        self.assertEqual(feats, [])
        self.assertEqual(counts["skipped"], 1)

    def test_bridge_gives_is_bridge(self):
        feats, _ = layer("road", way(1, {"highway": "primary", "bridge": "yes"}, self.LINE))
        self.assertEqual(feats[0]["properties"]["road_flags"], [{"values": ["is_bridge"]}])

    def test_tunnel_gives_is_tunnel(self):
        feats, _ = layer("road", way(1, {"highway": "primary", "tunnel": "yes"}, self.LINE))
        self.assertEqual(feats[0]["properties"]["road_flags"], [{"values": ["is_tunnel"]}])

    def test_bridge_no_gives_no_flags(self):
        feats, _ = layer("road", way(1, {"highway": "primary", "bridge": "no"}, self.LINE))
        self.assertNotIn("road_flags", feats[0]["properties"])

    def test_layer_two_gives_a_level_rule(self):
        feats, _ = layer("road", way(1, {"highway": "primary", "layer": "2"}, self.LINE))
        self.assertEqual(feats[0]["properties"]["level_rules"], [{"value": 2}])

    def test_negative_layer_gives_no_level_rule(self):
        feats, _ = layer("road", way(1, {"highway": "primary", "layer": "-1"}, self.LINE))
        self.assertNotIn("level_rules", feats[0]["properties"])


class Water(unittest.TestCase):
    def test_named_river_line(self):
        feats, _ = layer("water", way(1, {"waterway": "river", "name": "Test River"},
                                      [(-75.08, 45.05), (-75.07, 45.06)]))
        self.assertEqual(feats[0]["geometry"]["type"], "LineString")
        self.assertEqual(feats[0]["properties"]["subtype"], "river")
        self.assertEqual(feats[0]["properties"]["name"], "Test River")

    def test_canal_line(self):
        feats, _ = layer("water", way(1, {"waterway": "canal", "name": "Test Canal"},
                                      [(-75.08, 45.05), (-75.07, 45.06)]))
        self.assertEqual(feats[0]["properties"]["subtype"], "canal")

    def test_natural_water_lake(self):
        feats, _ = layer("water", way(1, {"natural": "water", "water": "lake"}, square(-75.09, 45.02, 0.01)))
        self.assertEqual(feats[0]["properties"]["subtype"], "lake")
        self.assertEqual(feats[0]["geometry"]["type"], "Polygon")

    def test_water_river_area(self):
        feats, _ = layer("water", way(1, {"natural": "water", "water": "river"}, square(-75.09, 45.02, 0.01)))
        self.assertEqual(feats[0]["properties"]["subtype"], "river")

    def test_large_polygon_is_clipped_to_the_box_plus_margin(self):
        feats, _ = layer("water", way(1, {"natural": "water", "water": "lake"}, square(-75.4, 44.7, 0.9)),
                         margin=500.0)
        self.assertEqual(len(feats), 1)
        w, s, e, n = BBOX
        dlat = 500.0 / 110574
        dlon = 500.0 / (111320 * math.cos(math.radians((s + n) / 2)))
        got = shape(feats[0]["geometry"]).bounds
        expected = (w - dlon, s - dlat, e + dlon, n + dlat)
        for g, x in zip(got, expected):
            self.assertAlmostEqual(g, x, places=9)


class Areas(unittest.TestCase):
    def admin(self, i, level, name, ring):
        tags = {"boundary": "administrative", "admin_level": level}
        if name:
            tags["name"] = name
        return relation(i, tags, [member("outer", ring)])

    def test_level_ten_mostly_inside_is_a_neighbourhood_clipped_to_the_box(self):
        ring = square(-75.12, 45.02, 0.06)               # about two thirds inside the box
        feats, _ = layer("area", self.admin(1, "10", "Old Town", ring))
        self.assertEqual(len(feats), 1)
        self.assertEqual(feats[0]["properties"]["subtype"], "neighborhood")
        w, s, e, n = shape(feats[0]["geometry"]).bounds
        self.assertAlmostEqual(w, -75.10, places=9)
        self.assertAlmostEqual(e, -75.06, places=9)

    def test_level_nine_is_a_macrohood(self):
        feats, _ = layer("area", self.admin(1, "9", "Central", square(-75.09, 45.02, 0.02)))
        self.assertEqual(feats[0]["properties"]["subtype"], "macrohood")

    def test_mostly_outside_is_dropped_and_counted(self):
        feats, counts = layer("area", self.admin(1, "10", "Far", square(-75.20, 45.02, 0.11)))   # about 9 % inside
        self.assertEqual(feats, [])
        self.assertEqual(counts["mostly outside the box"], 1)

    def test_unnamed_area_is_ignored(self):
        feats, counts = layer("area", self.admin(1, "10", None, square(-75.09, 45.02, 0.02)))
        self.assertEqual(feats, [])
        self.assertEqual(counts, {})

    def test_area_levels_can_make_level_eight_a_neighbourhood(self):
        rings = square(-75.09, 45.02, 0.02)
        feats, _ = layer("area", self.admin(1, "8", "Eight", rings), area_levels=("8",))
        self.assertEqual(feats[0]["properties"]["subtype"], "neighborhood")
        feats, _ = layer("area", self.admin(2, "10", "Ten", rings), area_levels=("8",))
        self.assertEqual(feats, [])


class Remarks(unittest.TestCase):
    def test_an_overpass_remark_is_an_error(self):
        with self.assertRaises(ValueError) as ctx:
            osm.convert_layer("building", {"elements": [], "remark": "runtime error: out of memory"}, BBOX)
        self.assertIn("out of memory", str(ctx.exception))


class ConvertFolder(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        src = os.path.join(self.dir, "source")
        os.makedirs(src)
        answers = {
            "building": doc(way(1, {"building": "yes", "height": "12"}, square(-75.05, 45.05, 0.001))),
            "road": doc(way(2, {"highway": "primary", "name": "Main"}, [(-75.06, 45.05), (-75.05, 45.05)])),
            "water": doc(way(3, {"waterway": "river", "name": "Test River"}, [(-75.08, 45.05), (-75.07, 45.06)]),
                         way(4, {"waterway": "canal", "name": "Test Canal"}, [(-75.09, 45.03), (-75.085, 45.04)])),
            "area": doc(relation(5, {"boundary": "administrative", "admin_level": "10", "name": "Hill"},
                                 [member("outer", square(-75.09, 45.02, 0.02))])),
        }
        for name, answer in answers.items():
            with open(os.path.join(src, f"{name}.osm.json"), "w", encoding="utf-8") as fh:
                json.dump(answer, fh)

    def tearDown(self):
        self.tmp.cleanup()

    def test_convert_writes_four_feature_collections_and_names_the_rivers(self):
        logs = []
        osm.convert(self.dir, BBOX, log=logs.append)
        data = os.path.join(self.dir, "data")
        for name in ("buildings", "roads", "water", "areas"):
            with open(os.path.join(data, f"{name}.geojson"), encoding="utf-8") as fh:
                fc = json.load(fh)
            self.assertEqual(fc["type"], "FeatureCollection", name)
            self.assertTrue(fc["features"], name)
        text = "\n".join(logs)
        self.assertIn("named river and canal lines", text)
        self.assertIn("river: Test River", text)
        self.assertIn("canal: Test Canal", text)

    def test_missing_layer_file_stops_with_a_message(self):
        os.remove(os.path.join(self.dir, "source", "road.osm.json"))
        with self.assertRaises(SystemExit) as ctx:
            osm.convert(self.dir, BBOX, log=lambda *_: None)
        self.assertIn("road.osm.json", str(ctx.exception))


class Fetch(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.tmp.cleanup()

    def test_box_over_100_km2_is_refused_before_any_request(self):
        big = (-76.0, 44.0, -75.0, 45.0)                 # about 8,700 km²
        self.assertGreater(osm.box_km2(big), osm.MAX_KM2)
        with mock.patch("urllib.request.urlopen", side_effect=AssertionError("a request was made")) as up:
            with self.assertRaises(SystemExit) as ctx:
                osm.fetch(self.tmp.name, big, log=lambda *_: None)
        self.assertFalse(up.called)
        self.assertIn("km²", str(ctx.exception))
        self.assertFalse(os.path.exists(os.path.join(self.tmp.name, "source")))

    def test_remark_in_a_fetched_answer_stops_fetch(self):
        class Answer:
            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

            def read(self):
                return json.dumps({"elements": [], "remark": "partial"}).encode()

        with mock.patch("urllib.request.urlopen", return_value=Answer()):
            with self.assertRaises(SystemExit) as ctx:
                osm.fetch(self.tmp.name, (-75.10, 45.00, -75.09, 45.01), log=lambda *_: None)
        self.assertIn("partial", str(ctx.exception))


class BoxArea(unittest.TestCase):
    def test_tenth_degree_box_at_45_north(self):
        # The brief's figure is about 87.5 km²; the formula in osm_to_geojson gives about 87.0.
        self.assertAlmostEqual(osm.box_km2((0.0, 44.95, 0.1, 45.05)), 87.5, delta=1.0)



class Reply:
    """What urlopen returns: a context manager whose read() returns the body, or raises read_error."""

    def __init__(self, body=b"", read_error=None):
        self.body, self.read_error = body, read_error

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def read(self):
        if self.read_error is not None:
            raise self.read_error
        return self.body


SMALL = (-75.10, 45.00, -75.09, 45.01)          # about 1 km², so fetch does not refuse it
LAYERS = ("building", "road", "water", "area")


class FetchRetries(unittest.TestCase):
    """fetch's retry rules with urlopen and time.sleep replaced: nothing reaches the network and nothing waits."""

    GOOD = json.dumps({"elements": []}).encode()

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.sleeps, self.script, self.calls = [], [], 0
        for p in (mock.patch("time.sleep", side_effect=self.sleeps.append),
                  mock.patch("urllib.request.urlopen", side_effect=self.urlopen)):
            p.start()
            self.addCleanup(p.stop)

    def urlopen(self, req, timeout=None):
        self.calls += 1
        if self.script:
            item = self.script.pop(0)
            if isinstance(item, BaseException):
                raise item
            return item
        return Reply(self.GOOD)

    def http_error(self, code, retry_after=None):
        headers = {"Retry-After": retry_after} if retry_after is not None else {}
        return urllib.error.HTTPError(osm.SERVER, code, "test", headers, None)

    def saved(self):
        return [name for name in LAYERS if os.path.exists(os.path.join(self.tmp.name, "source", f"{name}.osm.json"))]

    def test_retry_after_beats_the_first_wait(self):
        self.script = [self.http_error(429, "7")]
        logs = []
        osm.fetch(self.tmp.name, SMALL, first_wait=1, between=0, log=logs.append)
        self.assertEqual(self.saved(), list(LAYERS))
        self.assertEqual(self.sleeps[0], 7)                   # the 7 s from Retry-After, not the 1 s wait
        self.assertIn(7, self.sleeps)
        self.assertTrue(any("waiting 7 s" in line for line in logs), logs)
        self.assertEqual(self.calls, 5)                       # one retry, then one answer per layer

    def test_a_read_that_breaks_part_way_is_retried(self):
        self.script = [Reply(read_error=http.client.IncompleteRead(b""))]
        osm.fetch(self.tmp.name, SMALL, first_wait=1, between=0, log=lambda *_: None)
        self.assertEqual(self.saved(), list(LAYERS))
        self.assertEqual(self.sleeps[0], 1)

    def test_http_400_stops_at_once(self):
        self.script = [self.http_error(400)]
        with self.assertRaises(SystemExit) as ctx:
            osm.fetch(self.tmp.name, SMALL, first_wait=1, between=0, log=lambda *_: None)
        self.assertIn("HTTP 400", str(ctx.exception))
        self.assertEqual(self.sleeps, [])
        self.assertEqual(self.calls, 1)

    def test_retries_run_out_and_name_the_layer(self):
        self.script = [self.http_error(503), self.http_error(503)]
        with self.assertRaises(SystemExit) as ctx:
            osm.fetch(self.tmp.name, SMALL, tries=2, first_wait=1, between=0, log=lambda *_: None)
        self.assertIn("building", str(ctx.exception))
        self.assertIn("503", str(ctx.exception))
        self.assertEqual(self.calls, 2)
        self.assertEqual(self.sleeps, [1])                    # a pause between the tries, none after the last

    def test_an_incomplete_answer_is_not_saved_and_not_retried(self):
        self.script = [Reply(json.dumps({"elements": [], "remark": "timeout"}).encode())]
        with self.assertRaises(SystemExit) as ctx:
            osm.fetch(self.tmp.name, SMALL, first_wait=1, between=0, log=lambda *_: None)
        self.assertIn("not saved", str(ctx.exception))
        self.assertEqual(self.calls, 1)
        self.assertEqual(self.sleeps, [])
        self.assertEqual(self.saved(), [])


class MainArguments(unittest.TestCase):
    """The command line checks in main(), before any request or conversion."""

    BBOX = ["--bbox", "-75.10", "45.00", "-75.00", "45.10"]

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.calls = 0

    def no_request(self, req, timeout=None):
        self.calls += 1
        raise AssertionError("a request was made")

    def test_area_levels_must_be_one_or_two_numbers(self):
        for bad in ("", "8,9,10"):
            with self.subTest(levels=bad):
                with self.assertRaises(SystemExit) as ctx:
                    osm.main(["convert", self.tmp.name, *self.BBOX, "--area-levels", bad])
                self.assertIn("--area-levels", str(ctx.exception))

    def test_two_area_levels_are_accepted(self):
        src = os.path.join(self.tmp.name, "source")
        os.makedirs(src)
        answers = {
            "building": {"elements": [way(1, {"building": "yes"}, square(-75.05, 45.05, 0.001))]},
            "road": {"elements": []}, "water": {"elements": []},
            "area": {"elements": [relation(5, {"boundary": "administrative", "admin_level": "10", "name": "Hill"},
                                           [member("outer", square(-75.09, 45.02, 0.02))])]},
        }
        for name, answer in answers.items():
            with open(os.path.join(src, f"{name}.osm.json"), "w", encoding="utf-8") as fh:
                json.dump(answer, fh)
        with contextlib.redirect_stdout(io.StringIO()):
            osm.main(["convert", self.tmp.name, *self.BBOX, "--area-levels", "9,10"])
        self.assertTrue(os.path.exists(os.path.join(self.tmp.name, "data", "areas.geojson")))

    def test_a_west_greater_than_east_box_stops_before_any_request(self):
        with mock.patch("urllib.request.urlopen", side_effect=self.no_request):
            with self.assertRaises(SystemExit) as ctx:
                osm.main(["fetch", self.tmp.name, "--bbox", "10", "0", "9", "1"])
        self.assertIn("--bbox", str(ctx.exception))
        self.assertEqual(self.calls, 0)
        self.assertFalse(os.path.exists(os.path.join(self.tmp.name, "source")))


if __name__ == "__main__":
    unittest.main()
