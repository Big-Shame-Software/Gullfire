"""Footprint height transfer (Tools/mapgen/footprint_heights.py): matching by overlap with the building's own area,
fill and replace, scale and the height range, --keep-named, --unmatched clear and its refusal, credits, earlier
values kept as osm_*, odd geometry, argument checks, and the agreement report. Small synthetic squares in lon/lat
near New Orleans; nothing here makes a network request."""
import contextlib
import copy
import io
import json
import os
import tempfile
import unittest

from mapgen import footprint_heights as fh

ORIGIN_LON, ORIGIN_LAT = -90.07, 29.95       # a 0.0001 degree step is about 10 m here
REF_SOURCE = {"dataset": "REF", "license": "CC0-1.0", "property": "/properties/height"}
BASE = [{"dataset": "OSM", "license": "ODbL-1.0"}]


def box(x, y, w, h=None):
    """A closed rectangle, south-west corner (x, y), w by h degrees."""
    h = w if h is None else h
    return [[x, y], [x + w, y], [x + w, y + h], [x, y + h], [x, y]]


def cell(i, side=0.0002):
    """A house-sized square; cells are 0.001 degrees (about 100 m) apart, so they never touch."""
    return box(ORIGIN_LON + i * 0.001, ORIGIN_LAT, side)


def feature(ring, geom_type="Polygon", **props):
    """A Feature. For a Polygon, ring is one ring; for a MultiPolygon, ring is the list of polygons' coordinates."""
    coords = [ring] if geom_type == "Polygon" else ring
    return {"type": "Feature", "properties": dict(props), "geometry": {"type": geom_type, "coordinates": coords}}


def collection(*features):
    return {"type": "FeatureCollection", "features": list(features)}


def apply(buildings, refs, mode="replace", min_overlap=0.5, scale=1.0, base=BASE, **kw):
    """fh.run with the usual reference field and credit."""
    return fh.run(buildings, refs, "HEIGHT", scale, mode, min_overlap, dict(REF_SOURCE), base, **kw)


def scene(matched, unmatched=0, height=30, floors=8, name=None):
    """Buildings cell(0)..; the first `matched` have a reference of 12 m on them, the next `unmatched` do not.
    Each unmatched building is named `name` when given. Returns (buildings, refs)."""
    buildings, refs = [], []
    for i in range(matched + unmatched):
        props = {"height": height, "num_floors": floors}
        if i >= matched and name:
            props["name"] = name
        buildings.append(feature(cell(i), **props))
        if i < matched:
            refs.append(feature(cell(i), HEIGHT=12))
    return buildings, refs


class Matching(unittest.TestCase):
    """Rule: the largest-overlap reference matches when its overlap covers at least min_overlap of the
    building's own area."""

    def test_reference_over_a_terrace_gives_its_height_to_each_house(self):
        houses = [feature(cell(i)) for i in range(3)]
        terrace = feature(box(ORIGIN_LON - 0.0001, ORIGIN_LAT - 0.0001, 0.0026, 0.0004), HEIGHT=9)
        counts, _ = apply(houses, [terrace])
        self.assertEqual(counts["matched"], 3)
        for h in houses:
            self.assertEqual(h["properties"]["height"], 9.0)

    def test_small_shed_wholly_inside_a_large_building_does_not_match(self):
        building = feature(box(ORIGIN_LON, ORIGIN_LAT, 0.002))                             # 4e-6 deg²
        shed = feature(box(ORIGIN_LON + 0.0005, ORIGIN_LAT + 0.0005, 0.000632), HEIGHT=4)   # about 10% of it
        counts, _ = apply([building], [shed])
        self.assertEqual(counts["matched"], 0)
        self.assertEqual(counts["no match"], 1)
        self.assertNotIn("height", building["properties"])

    def test_reference_covering_ninety_percent_of_a_building_matches(self):
        building = feature(box(-90.0, 30.0, 1.0, 1.0))
        ref = feature(box(-90.0, 30.0, 0.9, 1.0), HEIGHT=7)
        counts, _ = apply([building], [ref])
        self.assertEqual(counts["matched"], 1)
        self.assertEqual(building["properties"]["height"], 7.0)

    def test_overlap_exactly_half_the_building_matches(self):
        building = feature(box(-90.0, 30.0, 1.0, 1.0))
        ref = feature(box(-90.0, 30.0, 0.5, 1.0), HEIGHT=7)               # overlap 0.5 exactly
        counts, _ = apply([building], [ref])
        self.assertEqual(counts["matched"], 1)
        self.assertEqual(building["properties"]["height"], 7.0)

    def test_overlap_just_under_half_the_building_does_not_match(self):
        building = feature(box(-90.0, 30.0, 1.0, 1.0))
        ref = feature(box(-90.0, 30.0, 0.49, 1.0), HEIGHT=7)              # overlap 0.49
        counts, _ = apply([building], [ref])
        self.assertEqual(counts["matched"], 0)
        self.assertNotIn("height", building["properties"])

    def test_largest_overlap_wins_when_two_references_touch_a_building(self):
        building = feature(box(-90.0, 30.0, 1.0, 1.0))
        mid = feature(box(-90.0, 30.0, 0.6, 1.0), HEIGHT=9)               # overlap 0.6, listed first
        big = feature(box(-90.0, 30.0, 0.9, 1.0), HEIGHT=5)               # overlap 0.9
        apply([building], [mid, big])
        self.assertEqual(building["properties"]["height"], 5.0)

    def test_bow_tie_building_does_not_crash(self):
        bow = feature([[-90.0, 30.0], [-89.0, 31.0], [-89.0, 30.0], [-90.0, 31.0], [-90.0, 30.0]])
        ref = feature(box(-90.5, 29.5, 2.0, 2.0), HEIGHT=6)
        counts, _ = apply([bow], [ref])
        self.assertEqual(counts["matched"], 1)

    def test_bow_tie_reference_does_not_crash(self):
        building = feature(box(-90.0, 30.0, 1.0, 1.0))
        bow = feature([[-90.0, 30.0], [-89.0, 31.0], [-89.0, 30.0], [-90.0, 31.0], [-90.0, 30.0]], HEIGHT=6)
        counts, _ = apply([building], [bow])
        self.assertEqual(counts["matched"], 1)
        self.assertEqual(building["properties"]["height"], 6.0)

    def test_multipolygon_building_matches_by_its_whole_area(self):
        building = feature([[box(-90.0, 30.0, 1.0, 1.0)], [box(-88.0, 30.0, 1.0, 1.0)]], "MultiPolygon")  # area 2
        ref = feature(box(-90.0, 30.0, 3.0, 1.0), HEIGHT=8)               # covers both parts: overlap 2
        counts, _ = apply([building], [ref])
        self.assertEqual(counts["matched"], 1)
        self.assertEqual(building["properties"]["height"], 8.0)

    def test_multipolygon_reference_matches_a_building_it_covers(self):
        building = feature(box(-90.0, 30.0, 1.0, 1.0))
        ref = feature([[box(-90.0, 30.0, 1.0, 1.0)], [box(-88.0, 30.0, 1.0, 1.0)]], "MultiPolygon", HEIGHT=6)
        counts, _ = apply([building], [ref])
        self.assertEqual(counts["matched"], 1)
        self.assertEqual(building["properties"]["height"], 6.0)

    def test_a_building_with_no_geometry_is_skipped_and_counted(self):
        odd = {"type": "Feature", "properties": {"height": 4}, "geometry": None}
        counts, _ = apply([odd], [feature(cell(0), HEIGHT=9)])
        self.assertEqual(counts["building: not a polygon, skipped"], 1)
        self.assertEqual(odd["properties"], {"height": 4})


class Fill(unittest.TestCase):
    def test_fill_gives_the_reference_height_and_moves_num_floors_aside(self):
        b = feature(cell(0), num_floors=3)
        apply([b], [feature(cell(0), HEIGHT=12)], mode="fill")
        p = b["properties"]
        self.assertEqual(p["height"], 12.0)
        self.assertNotIn("num_floors", p)
        self.assertEqual(p["osm_num_floors"], 3)
        self.assertNotIn("osm_height", p)
        self.assertEqual(p["sources"], BASE + [REF_SOURCE])

    def test_fill_leaves_a_building_with_a_height_untouched(self):
        own = [{"dataset": "OSM", "license": "ODbL-1.0"}]
        b = feature(cell(0), height=20, num_floors=5, sources=own)
        before = copy.deepcopy(b)
        apply([b], [feature(cell(0), HEIGHT=12)], mode="fill")
        self.assertEqual(b, before)

    def test_fill_leaves_a_non_numeric_height_string_alone(self):
        b = feature(cell(0), height="12 m")
        before = copy.deepcopy(b)
        apply([b], [feature(cell(0), HEIGHT=12)], mode="fill")
        self.assertEqual(b, before)

    def test_fill_with_keep_named_fills_a_named_building_without_a_height(self):
        b = feature(cell(0), name="Hall")
        apply([b], [feature(cell(0), HEIGHT=12)], mode="fill", keep_named=True)
        self.assertEqual(b["properties"]["height"], 12.0)

    def test_fill_with_keep_named_leaves_a_named_building_with_a_height(self):
        b = feature(cell(0), name="Hall", height=30)
        before = copy.deepcopy(b)
        apply([b], [feature(cell(0), HEIGHT=12)], mode="fill", keep_named=True)
        self.assertEqual(b, before)


class Replace(unittest.TestCase):
    def test_replace_sets_the_height_and_keeps_the_old_one_as_osm_height(self):
        b = feature(cell(0), height=12, num_floors=3)
        apply([b], [feature(cell(0), HEIGHT=5)], mode="replace")
        p = b["properties"]
        self.assertEqual(p["height"], 5.0)
        self.assertEqual(p["osm_height"], 12.0)
        self.assertNotIn("num_floors", p)
        self.assertEqual(p["osm_num_floors"], 3)
        self.assertEqual(p["sources"], BASE + [REF_SOURCE])

    def test_replace_keeps_a_non_numeric_height_string_as_osm_height(self):
        b = feature(cell(0), height="12 m")
        apply([b], [feature(cell(0), HEIGHT=5)], mode="replace")
        self.assertEqual(b["properties"]["height"], 5.0)
        self.assertEqual(b["properties"]["osm_height"], "12 m")

    def test_replace_with_properties_null_does_not_crash(self):
        b = {"type": "Feature", "properties": None,
             "geometry": {"type": "Polygon", "coordinates": [cell(0)]}}
        apply([b], [feature(cell(0), HEIGHT=5)], mode="replace")
        self.assertEqual(b["properties"]["height"], 5.0)


class Credits(unittest.TestCase):
    def test_only_the_height_credit_is_replaced_and_other_credits_are_kept(self):
        b = feature(cell(0), sources=[
            {"dataset": "OSM", "license": "ODbL-1.0"},
            {"dataset": "OLD", "license": "X", "property": "/properties/height"},
            {"dataset": "Names", "license": "Y", "property": "/properties/name"}])
        apply([b], [feature(cell(0), HEIGHT=9)], mode="replace")
        self.assertEqual(b["properties"]["sources"], [
            {"dataset": "OSM", "license": "ODbL-1.0"},
            {"dataset": "Names", "license": "Y", "property": "/properties/name"},
            REF_SOURCE])

    def test_base_credit_goes_first_when_no_outline_credit_remains(self):
        b = feature(cell(0), sources=[
            {"dataset": "OLD", "license": "X", "property": "/properties/height"},
            {"dataset": "Names", "license": "Y", "property": "/properties/name"}])
        apply([b], [feature(cell(0), HEIGHT=9)], mode="replace")
        self.assertEqual(b["properties"]["sources"], BASE + [
            {"dataset": "Names", "license": "Y", "property": "/properties/name"}, REF_SOURCE])


class HeightValues(unittest.TestCase):
    def test_feet_are_converted_with_scale(self):
        b = feature(cell(0))
        apply([b], [feature(cell(0), HEIGHT=40)], mode="replace", scale=0.3048)
        self.assertEqual(b["properties"]["height"], 12.2)

    def test_height_below_two_metres_is_ignored_and_counted(self):
        b = feature(cell(0))
        counts, _ = apply([b], [feature(cell(0), HEIGHT=1)], mode="replace")
        self.assertEqual(counts["reference: height outside 2 to 1000 m, ignored"], 1)
        self.assertNotIn("height", b["properties"])

    def test_height_above_1000_metres_is_ignored_and_counted(self):
        b = feature(cell(0))
        counts, _ = apply([b], [feature(cell(0), HEIGHT=2000)], mode="replace")
        self.assertEqual(counts["reference: height outside 2 to 1000 m, ignored"], 1)
        self.assertNotIn("height", b["properties"])

    def test_the_two_and_1000_metre_limits_are_accepted(self):
        low, high = feature(cell(0)), feature(cell(1))
        apply([low, high], [feature(cell(0), HEIGHT=2), feature(cell(1), HEIGHT=1000)], mode="replace")
        self.assertEqual(low["properties"]["height"], 2.0)
        self.assertEqual(high["properties"]["height"], 1000.0)

    def test_non_numeric_and_boolean_heights_are_ignored_and_counted(self):
        a, b = feature(cell(0)), feature(cell(1))
        counts, _ = apply([a, b], [feature(cell(0), HEIGHT="tall"), feature(cell(1), HEIGHT=True)], mode="replace")
        self.assertEqual(counts["reference: no number in the height field"], 2)
        self.assertNotIn("height", a["properties"])
        self.assertNotIn("height", b["properties"])


class KeepNamed(unittest.TestCase):
    def test_named_building_with_a_height_keeps_it(self):
        b = feature(cell(0), name="Tower", height=30)
        counts, _ = apply([b], [feature(cell(0), HEIGHT=20)], mode="replace", keep_named=True)
        self.assertEqual(counts["named: kept its own height"], 1)
        self.assertEqual(b["properties"]["height"], 30)
        self.assertNotIn("osm_height", b["properties"])

    def test_unnamed_building_takes_the_reference_height(self):
        b = feature(cell(0), height=30)
        counts, _ = apply([b], [feature(cell(0), HEIGHT=20)], mode="replace", keep_named=True)
        self.assertNotIn("named: kept its own height", counts)
        self.assertEqual(b["properties"]["height"], 20.0)
        self.assertEqual(b["properties"]["osm_height"], 30.0)


class Unmatched(unittest.TestCase):
    """--unmatched clear: four of five buildings match, so the clear is allowed."""

    def test_clear_moves_an_unmatched_unnamed_height_aside_and_keeps_floors(self):
        buildings, refs = scene(matched=4, unmatched=1)
        apply(buildings, refs, mode="replace", unmatched="clear")
        p = buildings[4]["properties"]
        self.assertNotIn("height", p)
        self.assertEqual(p["osm_height"], 30)
        self.assertEqual(p["num_floors"], 8)

    def test_clear_reports_the_cleared_count(self):
        buildings, refs = scene(matched=4, unmatched=1)
        counts, _ = apply(buildings, refs, mode="replace", unmatched="clear")
        self.assertEqual(counts["no match: estimated height cleared (floors, else 6 m default)"], 1)

    def test_clear_keeps_an_unmatched_named_building(self):
        buildings, refs = scene(matched=4, unmatched=1, name="Hall")
        apply(buildings, refs, mode="replace", unmatched="clear")
        self.assertEqual(buildings[4]["properties"], {"height": 30, "num_floors": 8, "name": "Hall"})

    def test_default_keep_changes_nothing_when_a_building_is_unmatched(self):
        buildings, refs = scene(matched=1, unmatched=4)
        before = copy.deepcopy(buildings[1])
        apply(buildings, refs, mode="replace")
        self.assertEqual(buildings[1]["properties"], before["properties"])

    def test_compare_mode_changes_nothing_even_with_clear(self):
        buildings, refs = scene(matched=1, unmatched=4)
        before = copy.deepcopy(buildings)
        apply(buildings, refs, mode="compare", unmatched="clear")
        self.assertEqual(buildings, before)

    def test_clear_refuses_when_one_of_five_match(self):
        buildings, refs = scene(matched=1, unmatched=4)
        before = copy.deepcopy(buildings)
        with self.assertRaises(SystemExit) as ctx:
            apply(buildings, refs, mode="replace", unmatched="clear")
        self.assertIn("1 of 5", str(ctx.exception))
        self.assertEqual(buildings, before)

    def test_clear_does_not_refuse_at_exactly_a_quarter(self):
        buildings, refs = scene(matched=1, unmatched=3)          # 1 of 4 is exactly 0.25
        counts, _ = apply(buildings, refs, mode="replace", unmatched="clear")
        self.assertEqual(counts["matched"], 1)

    def test_keep_never_refuses_on_a_poor_match(self):
        buildings, refs = scene(matched=1, unmatched=4)
        apply(buildings, refs, mode="replace", unmatched="keep")

    def test_compare_never_refuses_on_a_poor_match(self):
        buildings, refs = scene(matched=1, unmatched=4)
        apply(buildings, refs, mode="compare", unmatched="clear")


class Files(unittest.TestCase):
    """Runs fh.main on temp GeoJSON files and captures stdout."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.out = os.path.join(self.tmp.name, "out.geojson")

    def write(self, name, doc):
        path = os.path.join(self.tmp.name, name)
        with open(path, "w", encoding="utf-8") as fh_:
            json.dump(doc, fh_)
        return path

    def main(self, buildings, refs, *args):
        b = self.write("b.geojson", collection(*buildings))
        r = self.write("r.geojson", collection(*refs))
        with contextlib.redirect_stdout(io.StringIO()) as buf:
            fh.main([b, r, "--field", "HEIGHT", "--dataset", "REF", "--license", "CC0-1.0", *args])
        return buf.getvalue()

    def read_out(self):
        with open(self.out, encoding="utf-8") as fh_:
            return json.load(fh_)


class Compare(Files):
    def test_compare_prints_agreement_and_writes_no_file_even_with_out(self):
        buildings = [feature(cell(0), height=10), feature(cell(1), height=10), feature(cell(2), height=10),
                     feature(cell(3))]                       # the fourth has no height: matched, not compared
        refs = [feature(cell(0), HEIGHT=11), feature(cell(1), HEIGHT=12), feature(cell(2), HEIGHT=16),
                feature(cell(3), HEIGHT=20)]
        printed = self.main(buildings, refs, "--out", self.out)
        self.assertFalse(os.path.exists(self.out))
        self.assertIn("matched: 4", printed)
        self.assertIn("3 buildings have both", printed)
        self.assertIn("median +2.0 m", printed)
        self.assertIn("middle half +2.0 to +6.0 m", printed)
        self.assertIn("67% within 3 m", printed)

    def test_compare_needs_no_credit_for_outlines(self):
        self.main([feature(cell(0))], [feature(cell(0), HEIGHT=9)])     # no --base-dataset, no sources: fine

    def test_compare_with_clear_on_a_poor_match_still_runs(self):
        buildings, refs = scene(matched=1, unmatched=4)
        printed = self.main(buildings, refs, "--unmatched", "clear")
        self.assertIn("matched: 1", printed)


class MainModes(Files):
    def test_fill_through_main_writes_the_file_with_both_credits(self):
        self.main([feature(cell(0), num_floors=2)], [feature(cell(0), HEIGHT=12)],
                  "--mode", "fill", "--out", self.out, "--base-dataset", "OSM", "--base-license", "ODbL-1.0")
        p = self.read_out()["features"][0]["properties"]
        self.assertEqual(p["height"], 12.0)
        self.assertNotIn("num_floors", p)
        self.assertEqual(p["osm_num_floors"], 2)
        self.assertEqual(p["sources"], BASE + [REF_SOURCE])

    def test_scale_through_main_converts_feet(self):
        self.main([feature(cell(0))], [feature(cell(0), HEIGHT=40)],
                  "--mode", "replace", "--scale", "0.3048", "--out", self.out, "--base-dataset", "OSM",
                  "--base-license", "ODbL-1.0")
        self.assertEqual(self.read_out()["features"][0]["properties"]["height"], 12.2)

    def test_building_without_sources_and_no_base_is_refused(self):
        with self.assertRaises(SystemExit) as ctx:
            self.main([feature(cell(0))], [feature(cell(0), HEIGHT=9)], "--mode", "fill", "--out", self.out)
        self.assertIn("--base-dataset", str(ctx.exception))
        self.assertFalse(os.path.exists(self.out))

    def test_building_with_its_own_sources_needs_no_base(self):
        self.main([feature(cell(0), sources=BASE)], [feature(cell(0), HEIGHT=9)],
                  "--mode", "replace", "--out", self.out)
        self.assertEqual(self.read_out()["features"][0]["properties"]["sources"], BASE + [REF_SOURCE])

    def test_clear_refusal_through_main_writes_nothing(self):
        buildings, refs = scene(matched=1, unmatched=4)
        with self.assertRaises(SystemExit) as ctx:
            self.main(buildings, refs, "--mode", "replace", "--unmatched", "clear", "--out", self.out,
                      "--base-dataset", "OSM", "--base-license", "ODbL-1.0")
        self.assertIn("Nothing was written", str(ctx.exception))
        self.assertFalse(os.path.exists(self.out))

    def test_out_equal_to_the_input_is_refused_and_the_input_is_untouched(self):
        b = self.write("b.geojson", collection(feature(cell(0))))
        r = self.write("r.geojson", collection(feature(cell(0), HEIGHT=9)))
        with open(b, encoding="utf-8") as fh_:
            before = fh_.read()
        with self.assertRaises(SystemExit) as ctx:
            fh.main([b, r, "--field", "HEIGHT", "--dataset", "REF", "--license", "CC0-1.0",
                     "--mode", "replace", "--out", b, "--base-dataset", "OSM", "--base-license", "ODbL-1.0"])
        self.assertIn("must not be the input", str(ctx.exception))
        with open(b, encoding="utf-8") as fh_:
            self.assertEqual(fh_.read(), before)


class Arguments(Files):
    def assertRefused(self, fragment, *args):
        b = [feature(cell(0))]
        r = [feature(cell(0), HEIGHT=9)]
        with self.assertRaises(SystemExit) as ctx:
            self.main(b, r, *args)
        self.assertIn(fragment, str(ctx.exception))

    def test_fill_without_out_is_refused(self):
        self.assertRefused("--out", "--mode", "fill", "--base-dataset", "OSM", "--base-license", "ODbL-1.0")

    def test_min_overlap_zero_is_refused(self):
        self.assertRefused("--min-overlap", "--min-overlap", "0")

    def test_min_overlap_above_one_is_refused(self):
        self.assertRefused("--min-overlap", "--min-overlap", "1.5")

    def test_scale_zero_is_refused(self):
        self.assertRefused("--scale", "--scale", "0")

    def test_base_dataset_without_base_license_is_refused(self):
        self.assertRefused("--base-license", "--base-dataset", "OSM")


class Report(unittest.TestCase):
    def test_agreement_with_no_pairs(self):
        self.assertEqual(fh.agreement([]), "no building has both heights")


if __name__ == "__main__":
    unittest.main()
