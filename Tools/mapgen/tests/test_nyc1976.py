"""Unit tests for the pure functions of the NYC 1976 recipe script (Tools/build_nyc1976.py). The fixtures are tiny made-up
GeoJSON dicts near lon 10, lat 50, as in test_landmask.py. Nothing is fetched, no subprocess runs, and run() and the
fetch functions are never called."""
import json
import os
import tempfile
import unittest

import build_nyc1976 as nyc

ORIGIN = [10.0, 50.0]
BBOX = [9.99, 49.99, 10.01, 50.01]
RECIPE = {"origin": ORIGIN, "bbox": BBOX, "hudsonTrim": {"clearanceM": 100}}
HISTORIC = "NYC OTI Historic Building Footprints"


def square(x, y, d=0.0005):
    return {"type": "Polygon", "coordinates": [[[x, y], [x + d, y], [x + d, y + d], [x, y + d], [x, y]]]}


def band(x0, x1):
    return {"type": "Polygon", "coordinates": [[[x0, 49.9], [x1, 49.9], [x1, 50.1], [x0, 50.1], [x0, 49.9]]]}


def feat(geom, **props):
    return {"type": "Feature", "properties": props, "geometry": geom}


def fc(features):
    return {"type": "FeatureCollection", "features": features}


class TmpCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def path(self, name):
        return os.path.join(self.tmp.name, name)

    def write_json(self, name, doc):
        p = self.path(name)
        with open(p, "w", encoding="utf-8") as fh:
            json.dump(doc, fh)
        return p


class RosterFile(TmpCase):
    def test_round_trip_writes_equal_keys_as_equals_and_reads_them_back(self):
        rows = [("current", "101", "101", square(10.0, 50.0)),
                ("current", "102", "9001", square(10.0, 50.0)),
                ("historical", "55", "55", square(10.0, 50.0))]
        p = self.path("roster.tsv")
        nyc.write_roster(rows, p)
        with open(p, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        self.assertTrue(lines[0].startswith("#"))
        fp = nyc.fingerprint(square(10.0, 50.0))
        self.assertEqual(lines[1:], [f"current\t101\t=\t{fp}", f"current\t102\t9001\t{fp}", f"historical\t55\t=\t{fp}"])
        self.assertEqual(nyc.read_roster(p), [("current", "101", "101", fp), ("current", "102", "9001", fp),
                                              ("historical", "55", "55", fp)])

    def test_a_malformed_line_stops_the_read(self):
        bad_lines = ["current\t101\t=\n",            # three columns
                     "tower\t101\t=\t-\n",           # unknown layer
                     "current\t101\t=\t-\textra\n"]   # five columns
        for line in bad_lines:
            with self.subTest(line=line):
                p = self.path("bad.tsv")
                with open(p, "w", encoding="utf-8") as fh:
                    fh.write(line)
                with self.assertRaises(SystemExit):
                    nyc.read_roster(p)

    def test_comment_and_blank_lines_are_skipped(self):
        p = self.path("roster.tsv")
        with open(p, "w", encoding="utf-8") as fh:
            fh.write("# a comment\n\ncurrent\t101\t=\t-\n# another comment\n")
        self.assertEqual(nyc.read_roster(p), [("current", "101", "101", "-")])


class Resolve(TmpCase):
    def test_a_current_row_becomes_a_feature_with_height_in_metres(self):
        roster = [("current", "101", "101", "-")]
        current = [feat(square(10.002, 50.002), doitt_id="101", height_roof="100", name=" ",
                        construction_year="1930", bin="1000001")]
        found, moves = nyc.resolve(roster, current, [])
        props = found["101"]["properties"]
        self.assertEqual(found["101"]["type"], "Feature")
        self.assertEqual(props["doitt_id"], "101")
        self.assertAlmostEqual(props["height"], 30.48, places=9)
        self.assertIsNone(props["name"])
        self.assertEqual(found["101"]["geometry"], current[0]["geometry"])
        self.assertEqual(moves, [])

    def test_the_output_id_replaces_the_doitt_id_on_the_feature(self):
        roster = [("current", "101", "9001", "-")]
        current = [feat(square(10.002, 50.002), doitt_id="101", height_roof="100")]
        found, _ = nyc.resolve(roster, current, [])
        self.assertEqual(list(found), ["9001"])
        self.assertEqual(found["9001"]["properties"]["doitt_id"], "9001")

    def test_a_historical_row_is_found_by_objectid_with_feet_converted(self):
        roster = [("historical", "55", "55", "-")]
        historical = [feat(square(10.004, 50.004), OBJECTID=55, DOITT_ID="0", HEIGHT_ROOF="100",
                           NAME="Old Hall", CONSTRUCTION_YEAR=1900, DEMOLITION_YEAR=1990)]
        found, moves = nyc.resolve(roster, [], historical)
        props = found["55"]["properties"]
        self.assertEqual(props["doitt_id"], "55")
        self.assertAlmostEqual(props["height"], 30.48, places=9)
        self.assertEqual(props["name"], "Old Hall")
        self.assertEqual(props["sources"], [{"dataset": HISTORIC}])
        self.assertEqual(moves, [])

    def test_a_current_row_missing_from_current_is_found_in_historical_and_moved(self):
        roster = [("current", "101", "101", "-")]
        historical = [feat(square(10.004, 50.004), OBJECTID=7, DOITT_ID="101", HEIGHT_ROOF="50", NAME=None)]
        found, moves = nyc.resolve(roster, [], historical)
        self.assertEqual(found["101"]["properties"]["sources"], [{"dataset": HISTORIC}])
        self.assertEqual(moves, [{"id": "101", "from": "current", "to": "historical"}])

    def test_a_row_absent_from_both_layers_raises_unresolved_listing_it(self):
        roster = [("current", "999", "999", "-"), ("historical", "12", "12", "-")]
        with self.assertRaises(nyc.Unresolved) as cm:
            nyc.resolve(roster, [], [])
        rows = cm.exception.args[0]
        self.assertEqual([r["key"] for r in rows], ["999", "12"])
        self.assertIn("absent", rows[0]["why"])

    def test_two_current_rows_with_the_same_doitt_id_make_the_row_unresolved(self):
        roster = [("current", "101", "101", "-")]
        current = [feat(square(10.002, 50.002), doitt_id="101"), feat(square(10.006, 50.006), doitt_id="101")]
        with self.assertRaises(nyc.Unresolved) as cm:
            nyc.resolve(roster, current, [])
        rows = cm.exception.args[0]
        self.assertEqual(rows[0]["id"], "101")
        self.assertIn("current: 2 rows", rows[0]["why"])


def building(doitt, x, height=30.48, name="Old"):
    return {"type": "Feature", "properties": {"doitt_id": doitt, "height": height, "name": name},
            "geometry": square(x, 50.0)}


HANDMADE = fc([
    {"type": "Feature", "id": "H1", "properties": {"name": "Hand One"}, "geometry": square(10.003, 50.003)},
    {"type": "Feature", "id": "H2", "properties": {"name": "Hand Two"}, "geometry": square(10.007, 50.007)},
])


def corrections(entries):
    return {"format": "nyc1976-corrections/1", "entries": entries}


class Corrections(unittest.TestCase):
    def test_updates_adds_and_removes_are_applied_and_counted(self):
        buildings = {"101": building("101", 10.001), "102": building("102", 10.002, name="Two"),
                     "103": building("103", 10.0025)}
        entries = {
            "101": {"operation": "update", "values": {"height_m": 20.0, "name": "Renamed"}},
            "102": {"operation": "update", "values": {"name": None}},
            "103": {"operation": "update", "geometry": {"asset": "H1", "id": "H1"}, "values": {"height_m": 15.0}},
            "900": {"operation": "add", "geometry": {"asset": "H2", "id": "H2"},
                    "values": {"height_m": 9.0, "name": "New Hall"}},
            "104": {"operation": "remove"},
        }
        counts = nyc.apply_corrections(buildings, corrections(entries), HANDMADE)
        self.assertEqual(counts, {"update": 3, "add": 1, "remove": 1})

        self.assertEqual(buildings["101"]["properties"]["height"], 20.0)
        self.assertEqual(buildings["101"]["properties"]["name"], "Renamed")
        self.assertIsNone(buildings["102"]["properties"]["name"])
        self.assertEqual(buildings["103"]["geometry"], HANDMADE["features"][0]["geometry"])
        self.assertEqual(buildings["103"]["properties"]["height"], 15.0)
        self.assertEqual(buildings["900"]["geometry"], HANDMADE["features"][1]["geometry"])
        self.assertEqual(buildings["900"]["properties"]["height"], 9.0)
        self.assertEqual(buildings["900"]["properties"]["name"], "New Hall")
        self.assertNotIn("104", buildings)

    def test_a_removal_of_a_building_still_in_the_roster_raises_unresolved(self):
        buildings = {"101": building("101", 10.001)}
        with self.assertRaises(nyc.Unresolved) as cm:
            nyc.apply_corrections(buildings, corrections({"101": {"operation": "remove"}}), HANDMADE)
        self.assertEqual([r["id"] for r in cm.exception.args[0]], ["101"])

    def test_an_update_for_an_id_not_in_the_roster_raises_unresolved(self):
        buildings = {"101": building("101", 10.001)}
        entries = {"777": {"operation": "update", "values": {"height_m": 5.0}}}
        with self.assertRaises(nyc.Unresolved) as cm:
            nyc.apply_corrections(buildings, corrections(entries), HANDMADE)
        self.assertEqual([r["id"] for r in cm.exception.args[0]], ["777"])


class HudsonTrim(TmpCase):
    # With origin 10.0, 50.0 and the bbox above, the local box is about x -715.5..715.5, y -1105.7..1105.7 metres.
    # With clearanceM 100 the usable part is x -615.5..615.5 and y -1005.7..1005.7.

    def chains(self, pts, shift=(0, 0), **extra):
        doc = dict({"path": [list(p) for p in pts], "returnShift": list(shift)}, **extra)
        return self.write_json("river_chains.json", doc)

    def test_points_near_the_edge_are_cut_and_the_longest_run_is_kept(self):
        p = self.chains([(-800, 0), (-100, 0), (0, 0), (100, 0), (700, 0), (0, 500), (0, 1050), (0, 900)])
        before, after = nyc.hudson_trim(p, RECIPE)
        self.assertEqual((before, after), (8, 3))
        self.assertEqual(nyc.load_json(p)["path"], [[-100, 0], [0, 0], [100, 0]])

    def test_the_longest_run_is_kept_even_when_it_comes_later(self):
        p = self.chains([(0, 0), (700, 0), (0, 0), (100, 0), (200, 0)])
        before, after = nyc.hudson_trim(p, RECIPE)
        self.assertEqual((before, after), (5, 3))
        self.assertEqual(nyc.load_json(p)["path"], [[0, 0], [100, 0], [200, 0]])

    def test_the_shifted_return_leg_must_also_stay_inside(self):
        p = self.chains([(-100, 0), (450, 0), (500, 0)], shift=(200, 0), name="Hudson")
        before, after = nyc.hudson_trim(p, RECIPE)
        self.assertEqual((before, after), (3, 1))
        doc = nyc.load_json(p)
        self.assertEqual(doc["path"], [[-100, 0]])
        self.assertEqual(doc["returnShift"], [200, 0])
        self.assertEqual(doc["name"], "Hudson")

    def test_no_good_points_leaves_an_empty_path(self):
        p = self.chains([(800, 0), (0, 1200)])
        self.assertEqual(nyc.hudson_trim(p, RECIPE), (2, 0))
        self.assertEqual(nyc.load_json(p)["path"], [])


class WaterFilter(TmpCase):
    def test_polygons_outside_the_mask_are_dropped_and_other_records_are_kept_as_they_are(self):
        mask = self.write_json("mask.geojson", fc([feat(band(10.0, 10.02))]))
        lines = [
            json.dumps(feat(square(10.005, 50.005), subtype="water", names={"primary": "Pond"})) + "\n",   # inside: kept
            json.dumps(feat(square(10.5, 50.5), subtype="lake")) + "\n",                                    # outside: dropped
            json.dumps(feat({"type": "LineString", "coordinates": [[10.5, 50.5], [10.6, 50.6]]},
                            subtype="river")) + "\n",                                                       # line: kept
            json.dumps(feat(square(10.5, 50.5), subtype="human_made")) + "\n",                              # not water: kept
        ]
        src = self.path("water.geojsonl")
        with open(src, "w", encoding="utf-8", newline="") as fh:
            fh.writelines(lines)
        dst = self.path("out.geojsonl")
        counts = nyc.water_filter(src, dst, mask)
        self.assertEqual(counts, {"kept": 3, "dropped": 1})
        with open(dst, "rb") as fh:
            written = fh.read()
        self.assertEqual(written, "".join([lines[0], lines[2], lines[3]]).encode("utf-8"))


class Acceptance(TmpCase):
    WAYPOINTS = [(-300, -300), (300, -300), (300, 300), (-300, 300)]
    BOX = (-1000.0, -1000.0, 1000.0, 1000.0)

    def route(self, pts):
        return self.write_json("route.json", {"waypoints": [{"east": e, "north": n} for e, n in pts]})

    def test_catmull_rom_passes_through_its_middle_two_points(self):
        p0, p1, p2, p3 = (0.0, 0.0), (100.0, 0.0), (100.0, 100.0), (0.0, 100.0)
        for t, want in ((0.0, p1), (1.0, p2)):
            got = nyc.catmull_rom(p0, p1, p2, p3, t)
            self.assertAlmostEqual(got[0], want[0], places=6)
            self.assertAlmostEqual(got[1], want[1], places=6)

    def test_a_route_well_inside_the_box_has_a_positive_inset_no_larger_than_its_nearest_waypoint(self):
        x0, y0, x1, y1 = self.BOX
        nearest = min(min(x - x0, x1 - x, y - y0, y1 - y) for x, y in self.WAYPOINTS)
        inset = nyc.route_inset(self.route(self.WAYPOINTS), self.BOX)
        self.assertGreater(inset, 0)
        self.assertLessEqual(inset, nearest + 1.0)

    def test_a_route_with_a_waypoint_outside_the_box_has_a_negative_inset(self):
        pts = self.WAYPOINTS[:2] + [(1200, 0)] + self.WAYPOINTS[3:]
        self.assertLess(nyc.route_inset(self.route(pts), self.BOX), 0)


class Drift(unittest.TestCase):
    def lock(self):
        return {"sources": {
            "current": {"file": "buildings.geojson", "rows": 2, "sha256": "aaa", "date": "2025-01-01"},
            "historical": {"file": "historical_footprints.geojson", "rows": 1, "sha256": "hhh", "date": "2024-06-01"},
            "segment": {"file": "segment.geojsonl", "rows": 10, "sha256": "sss", "release": "2026-01-21.0"},
        }}

    def same_inputs(self):
        return {k: dict(v) for k, v in self.lock()["sources"].items()}

    def test_changed_inputs_name_the_source_and_the_field(self):
        inputs = self.same_inputs()
        inputs["current"].update(rows=3, sha256="bbb")
        inputs["segment"]["release"] = "2026-02-18.0"
        out, _, _ = nyc.drift(self.lock(), inputs, [], [], [])
        self.assertEqual(out, ["current: rows 2 -> 3", "current: sha256 aaa -> bbb",
                               "segment: release 2026-01-21.0 -> 2026-02-18.0"])

    def test_an_unchanged_input_gives_no_line(self):
        out, _, _ = nyc.drift(self.lock(), self.same_inputs(), [], [], [])
        self.assertEqual(out, [])

    def test_current_ids_missing_from_the_roster_are_returned_sorted(self):
        roster = [("current", "101", "101", "-"), ("current", "150", "150", "-"), ("historical", "55", "55", "-")]
        current = [feat(square(10.0, 50.0), doitt_id="101"), feat(square(10.0, 50.0), doitt_id="205"),
                   feat(square(10.0, 50.0), doitt_id=102), feat(square(10.0, 50.0), doitt_id="150")]
        _, new, _ = nyc.drift(self.lock(), self.same_inputs(), current, roster, [])
        self.assertEqual(new, ["102", "205"])

    def test_moves_are_passed_through(self):
        moves = [{"id": "101", "from": "current", "to": "historical"}]
        _, _, returned = nyc.drift(self.lock(), self.same_inputs(), [], [], moves)
        self.assertEqual(returned, moves)


class ReviewFixes(unittest.TestCase):
    """Checks added after the N5b review: duplicate ids, unknown values, renumbered OBJECTIDs, mismatched targets."""

    def feat(self, props, x=10.0):
        return {"type": "Feature", "properties": props, "geometry": square(x, 50.0)}

    def test_two_roster_rows_with_one_output_id_are_refused(self):
        current = [self.feat({"doitt_id": "1", "height_roof": "10"}), self.feat({"doitt_id": "2", "height_roof": "10"}, 10.01)]
        roster = [("current", "1", "same", "-"), ("current", "2", "same", "-")]
        with self.assertRaises(nyc.Unresolved) as e:
            nyc.resolve(roster, current, [])
        self.assertIn("second roster row", e.exception.args[0][0]["why"])

    def test_a_historical_row_whose_objectid_changed_is_found_by_its_doitt_id(self):
        historical = [self.feat({"OBJECTID": 999, "DOITT_ID": 4242, "HEIGHT_ROOF": 50})]
        found, moves = nyc.resolve([("historical", "77", "4242", "-")], [], historical)
        self.assertIn("4242", found)
        self.assertEqual(moves, [])          # the same layer, only a new OBJECTID

    def test_a_historical_row_does_not_borrow_a_current_row_by_its_objectid(self):
        # Output id "=" means the key, an OBJECTID; it must not be looked up as a City doitt_id.
        current = [self.feat({"doitt_id": "77", "height_roof": "10"})]
        with self.assertRaises(nyc.Unresolved):
            nyc.resolve([("historical", "77", "77", "-")], current, [])

    def test_an_unknown_value_in_a_correction_is_refused(self):
        buildings = {"1": self.feat({"doitt_id": "1", "height": 3.0})}
        corrections = {"entries": {"1": {"operation": "update", "values": {"height_ft": 10}}}}
        with self.assertRaises(nyc.Unresolved):
            nyc.apply_corrections(buildings, corrections, {"features": []})

    def test_an_update_made_for_another_objectid_is_refused(self):
        buildings = {"5": self.feat({"doitt_id": "5", "archive_objectid": 12, "height": 3.0})}
        corrections = {"entries": {"5": {"operation": "update", "target": {"layer": "historical", "objectid": 13},
                                          "values": {"height_m": 20.0}}}}
        with self.assertRaises(nyc.Unresolved):
            nyc.apply_corrections(buildings, corrections, {"features": []})


class Fingerprint(unittest.TestCase):
    """Same id, centroid within 2 m, area within 2 %."""

    def rect(self, x, y, w_deg, h_deg):
        return {"type": "Polygon", "coordinates": [[[x, y], [x + w_deg, y], [x + w_deg, y + h_deg], [x, y + h_deg], [x, y]]]}

    def test_a_dash_matches_any_geometry(self):
        self.assertTrue(nyc.fingerprint_matches("-", square(10.0, 50.0)))
        self.assertTrue(nyc.fingerprint_matches("-", {"type": "Point", "coordinates": [10.0, 50.0]}))

    def test_the_same_footprint_matches_itself(self):
        g = self.rect(10.0, 50.0, 0.0004, 0.0003)
        fp = nyc.fingerprint(g)
        self.assertRegex(fp, r"^-?\d+\.\d{6},-?\d+\.\d{6},\d+\.\d$")
        self.assertTrue(nyc.fingerprint_matches(fp, g))

    def test_a_small_vertex_edit_still_matches(self):
        g = self.rect(10.0, 50.0, 0.0004, 0.0003)              # about 29 x 33 m
        moved = self.rect(10.0, 50.0, 0.000404, 0.0003)        # one side 0.3 m longer: area +1 %, centroid 0.15 m
        self.assertTrue(nyc.fingerprint_matches(nyc.fingerprint(g), moved))

    def test_a_centroid_more_than_2_m_away_does_not_match(self):
        g = self.rect(10.0, 50.0, 0.0004, 0.0003)
        shifted = self.rect(10.0, 50.00003, 0.0004, 0.0003)    # 3.3 m north, same area
        self.assertFalse(nyc.fingerprint_matches(nyc.fingerprint(g), shifted))

    def test_an_area_more_than_2_percent_different_does_not_match(self):
        g = self.rect(10.0, 50.0, 0.0004, 0.0003)
        bigger = self.rect(9.99999, 50.0, 0.00042, 0.0003)     # area +5 %, centroid within 0.1 m
        self.assertFalse(nyc.fingerprint_matches(nyc.fingerprint(g), bigger))

    def test_a_roster_line_with_a_malformed_fingerprint_stops_the_read(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = os.path.join(tmp, "roster.tsv")
            with open(p, "w") as fh:
                fh.write("current\t1\t=\tnot,a,fingerprint\n")
            with self.assertRaises(SystemExit):
                nyc.read_roster(p)

    def test_resolve_refuses_a_different_building_under_the_same_id(self):
        g = self.rect(10.0, 50.0, 0.0004, 0.0003)
        other = self.rect(10.001, 50.001, 0.0004, 0.0003)
        current = [{"type": "Feature", "properties": {"doitt_id": "7", "height_roof": "10"}, "geometry": other}]
        with self.assertRaises(nyc.Unresolved) as e:
            nyc.resolve([("current", "7", "7", nyc.fingerprint(g))], current, [])
        self.assertIn("different footprint", e.exception.args[0][0]["why"])

if __name__ == "__main__":
    unittest.main()
