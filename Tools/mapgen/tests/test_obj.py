"""The OBJ adapter and the shared mesh code, on boxes generated here (no game or real map data)."""
import json
import os
import tempfile
import unittest

import numpy as np

from mapgen import convert, mesh, rawdir
from mapgen.adapters import obj

BBOX = [10.0, 50.0, 10.02, 50.02]
ORIGIN = [10.01, 50.01]


def box(x0, y0, z0, dx, dy, dz, up="y", shared=True):
    """OBJ v and f lines for a box. In y-up, (x0, y0, z0) is (east, up, south) and dy is the height;
    in z-up it is (east, north, up) and dz is the height. shared=False repeats vertices per face."""
    corners = [(x0 + i * dx, y0 + j * dy, z0 + k * dz) for i in (0, 1) for j in (0, 1) for k in (0, 1)]
    faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    if shared:
        return [corners], faces
    return [[corners[i] for i in f] for f in faces], [(0, 1, 2, 3)] * 6


def obj_text(objects, keyword="o"):
    """objects: list of (name, [box(...), ...]). Faces use negative indices on purpose, half the time."""
    lines, count = ["# generated"], 0
    for name, boxes in objects:
        if name is not None:
            lines.append(f"{keyword} {name}")
        for groups, faces in boxes:
            for corners in groups:
                start = count
                for c in corners:
                    lines.append("v %r %r %r" % c)
                    count += 1
                for f in (faces if len(groups) == 1 else faces[:1]):
                    if len(groups) == 1:
                        lines.append("f " + " ".join(f"{start + i + 1}/1/1" for i in f))
                    else:
                        lines.append("f " + " ".join(f"{i - 4}//1" for i in range(4)))
    return "\n".join(lines) + "\n"


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.out = os.path.join(self.dir, "out", "Game")

    def tearDown(self):
        self.tmp.cleanup()

    def city(self, text, **mesh_opts):
        with open(os.path.join(self.dir, "city.obj"), "w") as fh:
            fh.write(text)
        m = {"path": "city.obj", "dataset": "Test Mesh", "license": "CC0-1.0"}
        m.update(mesh_opts)
        return {"id": "game", "name": "Game", "bbox": tuple(BBOX), "origin": tuple(ORIGIN),
                "source": {"adapter": "obj", "mesh": m}, "config_dir": self.dir}

    def run_city(self, city):
        return convert.run(city, self.out, log=lambda *a: None)

    def raw(self, layer):
        with open(os.path.join(self.out, "raw", f"{layer}.geojsonl")) as fh:
            return [json.loads(line) for line in fh if line.strip()]

    def footprint_m(self, feature):
        """A feature's outer ring back in metres about the origin."""
        ring = feature["geometry"]["coordinates"][0]
        return rawdir.local_frame(ORIGIN)(ring)


class Reader(Base):
    def test_names_faces_and_negative_indices(self):
        text = obj_text([(None, [box(0, 0, 0, 1, 1, 1)]), ("A", [box(5, 0, 5, 2, 2, 2)]),
                         ("B", [box(9, 0, 9, 1, 1, 1, shared=False)])])
        with open(os.path.join(self.dir, "x.obj"), "w") as fh:
            fh.write(text)
        meshes = obj.read_obj(os.path.join(self.dir, "x.obj"), {"groupBy": "object"})
        self.assertEqual([m["name"] for m in meshes], ["x", "A", "B"])
        self.assertEqual(meshes[1]["vertices"].shape, (8, 3))
        self.assertEqual(meshes[1]["triangles"].shape, (12, 3))            # six quads, two triangles each
        self.assertEqual(meshes[2]["vertices"].shape, (24, 3))
        self.assertEqual(float(meshes[1]["vertices"][:, 0].max()), 7.0)

    def test_group_lines_when_asked(self):
        text = obj_text([("A", [box(0, 0, 0, 1, 1, 1)])], keyword="g")
        with open(os.path.join(self.dir, "x.obj"), "w") as fh:
            fh.write(text)
        self.assertEqual([m["name"] for m in obj.read_obj(os.path.join(self.dir, "x.obj"), {"groupBy": "group"})], ["A"])
        self.assertEqual([m["name"] for m in obj.read_obj(os.path.join(self.dir, "x.obj"), {"groupBy": "object"})], ["x"])

    def test_bad_lines(self):
        for text, msg in (("v 1 2\n", "line 1: a vertex needs three numbers"),
                          ("v 0 0 0\nv 1 0 0\nv 1 1 0\nf 1 2 9\n", "line 4: vertex index 9 is out of range"),
                          ("v 0 0 0\nv 1 0 0\nv 1 1 0\nf 1 2 0\n", "vertex index 0 is out of range"),
                          ("v 0 0 0\nf 1 1\n", "a face needs at least three vertices"),
                          ("v 0 0 0\nv 1 0 0\nv 1 1 0\nf 1 2 x\n", "'x' is not a vertex index")):
            with open(os.path.join(self.dir, "bad.obj"), "w") as fh:
                fh.write(text)
            with self.assertRaises(mesh.MeshError) as ctx:
                obj.read_obj(os.path.join(self.dir, "bad.obj"), {})
            self.assertIn(msg, str(ctx.exception))
            self.assertTrue(str(ctx.exception).startswith("bad.obj"))


class Buildings(Base):
    def test_one_box_y_up(self):
        report, checked = self.run_city(self.city(obj_text([("Hall", [box(0, 0, 0, 20, 30, 10)])])))
        self.assertTrue(checked.ok, checked.text())
        b = self.raw("building")
        self.assertEqual(len(b), 1)
        self.assertEqual(b[0]["id"], "Hall")
        self.assertEqual(b[0]["properties"]["height"], 30)
        self.assertEqual(b[0]["properties"]["sources"], [{"dataset": "Test Mesh", "license": "CC0-1.0"}])
        pts = self.footprint_m(b[0])
        # y-up: east = x (0..20), north = -z (0..-10).
        self.assertAlmostEqual(float(pts[:, 0].min()), 0, places=3)
        self.assertAlmostEqual(float(pts[:, 0].max()), 20, places=3)
        self.assertAlmostEqual(float(pts[:, 1].min()), -10, places=3)
        self.assertAlmostEqual(float(pts[:, 1].max()), 0, places=3)
        self.assertEqual(report["layers"]["mesh"]["buildings"], 1)
        self.assertEqual(self.raw("building_part"), [])
        self.assertEqual(self.raw("segment"), [])

    def test_z_up_scale_offset_and_mirror(self):
        text = obj_text([("A", [box(0, 0, 0, 2000, 1000, 4500, up="z")])])
        self.run_city(self.city(text, up="z", scale=0.01, offset=[100, 50]))
        b = self.raw("building")[0]
        self.assertEqual(b["properties"]["height"], 45)
        pts = self.footprint_m(b)
        self.assertAlmostEqual(float(pts[:, 0].min()), 100, places=3)
        self.assertAlmostEqual(float(pts[:, 1].max()), 60, places=3)
        self.run_city(self.city(text, up="z", scale=0.01, mirror=True))
        pts = self.footprint_m(self.raw("building")[0])
        self.assertAlmostEqual(float(pts[:, 1].min()), -10, places=3)

    def test_ground(self):
        text = obj_text([("Low", [box(0, 5, 0, 10, 10, 10)]), ("High", [box(20, 5, 0, 10, 40, 10)])])
        self.run_city(self.city(text))
        self.assertEqual([f["properties"]["height"] for f in self.raw("building")], [10, 40])   # ground = 5, the lowest
        self.run_city(self.city(text, ground=0))
        self.assertEqual([f["properties"]["height"] for f in self.raw("building")], [15, 45])

    def test_stacked_pieces_become_parts(self):
        tower = [box(0, 0, 0, 20, 30, 20), box(5, 30.5, 5, 10, 59.5, 10)]
        _, checked = self.run_city(self.city(obj_text([("Tower", tower)])))
        self.assertTrue(checked.ok, checked.text())
        b = self.raw("building")
        self.assertEqual(len(b), 1)
        self.assertTrue(b[0]["properties"]["has_parts"])
        self.assertEqual(b[0]["properties"]["height"], 90)
        parts = sorted((p["properties"]["min_height"], p["properties"]["height"]) for p in self.raw("building_part"))
        self.assertEqual(parts, [(0, 30), (30.5, 90)])
        self.assertTrue(all(p["properties"]["building_id"] == "Tower" for p in self.raw("building_part")))
        self.assertEqual(dict(checked.heights), {"measured": 2})            # the parts are drawn, the building is not

    def test_parts_none_and_buildings_components(self):
        tower = [box(0, 0, 0, 20, 30, 20), box(40, 0, 0, 10, 60, 10)]
        self.run_city(self.city(obj_text([("Two", tower)]), parts="none"))
        self.assertEqual(len(self.raw("building")), 1)
        self.assertEqual(self.raw("building_part"), [])
        self.run_city(self.city(obj_text([("Two", tower)]), buildings="components"))
        self.assertEqual(sorted(f["id"] for f in self.raw("building")), ["Two-1", "Two-2"])
        self.assertEqual(sorted(f["properties"]["height"] for f in self.raw("building")), [30, 60])

    def test_unshared_vertices_still_weld(self):
        _, checked = self.run_city(self.city(obj_text([("A", [box(0, 0, 0, 10, 10, 10, shared=False)])])))
        self.assertTrue(checked.ok, checked.text())
        self.assertNotIn("has_parts", self.raw("building")[0]["properties"])

    def test_include_exclude(self):
        text = obj_text([("bldg_1", [box(0, 0, 0, 10, 10, 10)]), ("bldg_2", [box(20, 0, 0, 10, 10, 10)]),
                         ("tree_1", [box(40, 0, 0, 3, 8, 3)])])
        report, _ = self.run_city(self.city(text, include=["bldg_*"], exclude=["*_2"]))
        self.assertEqual([f["id"] for f in self.raw("building")], ["bldg_1"])
        self.assertEqual(report["layers"]["mesh"]["excluded"], 2)

    def test_small_and_low_are_dropped(self):
        text = obj_text([("Big", [box(0, 0, 0, 10, 10, 10)]), ("Tiny", [box(20, 0, 0, 1, 10, 1)]),
                         ("Flat", [box(40, 0, 0, 10, 1, 10)])])
        report, _ = self.run_city(self.city(text))
        self.assertEqual([f["id"] for f in self.raw("building")], ["Big"])
        self.assertEqual(report["layers"]["mesh"]["tooSmall"], 1)
        self.assertEqual(report["layers"]["mesh"]["tooLow"], 1)

    def test_height_cap(self):
        city = self.city(obj_text([("Spire", [box(0, 0, 0, 10, 1500, 10)])]))
        _, checked = self.run_city(city)
        self.assertEqual(checked.codes(), ["height-range"])
        city["source"]["heightCap"] = 800
        _, checked = self.run_city(city)
        self.assertTrue(checked.ok, checked.text())
        self.assertEqual(self.raw("building")[0]["properties"]["height"], 800)

    def test_geojson_roads_beside_the_mesh(self):
        road = {"type": "FeatureCollection", "features": [{"type": "Feature", "properties": {"KIND": "primary"},
                "geometry": {"type": "LineString", "coordinates": [[-300, -300], [300, 300]]}}]}
        with open(os.path.join(self.dir, "roads.geojson"), "w") as fh:
            json.dump(road, fh)
        city = self.city(obj_text([("A", [box(0, 0, 0, 10, 10, 10)])]))
        city["source"]["frame"] = "local"
        city["source"]["layers"] = {"segment": {"path": "roads.geojson", "dataset": "Test Roads", "license": "CC0-1.0",
                                                "properties": {"subtype": {"value": "road"}, "class": "KIND"}}}
        _, checked = self.run_city(city)
        self.assertTrue(checked.ok, checked.text())
        seg = self.raw("segment")[0]
        back = rawdir.local_frame(ORIGIN)(seg["geometry"]["coordinates"])
        self.assertAlmostEqual(float(back[0][0]), -300, places=5)
        self.assertEqual(obj.sources(city), [{"dataset": "Test Mesh", "license": "CC0-1.0"},
                                             {"dataset": "Test Roads", "license": "CC0-1.0"}])

    def test_options_are_checked(self):
        for opts, msg in (({"up": "x"}, 'up must be "y" or "z"'), ({"scale": 0}, "scale must be a number above 0"),
                          ({"colour": 1}, "unknown key(s) colour"), ({"ground": "sea"}, 'ground must be "lowest"'),
                          ({"buildings": "all"}, 'buildings must be "objects" or "components"')):
            with self.assertRaises(convert.ConvertError) as ctx:
                self.run_city(self.city(obj_text([("A", [box(0, 0, 0, 10, 10, 10)])]), **opts))
            self.assertIn(msg, str(ctx.exception))

    def test_missing_file(self):
        city = self.city("")
        city["source"]["mesh"]["path"] = "none.obj"
        with self.assertRaises(convert.ConvertError) as ctx:
            self.run_city(city)
        self.assertIn("none.obj is not a file", str(ctx.exception))


class Pieces(unittest.TestCase):
    def test_components_and_footprint(self):
        # Two triangles sharing an edge form one piece; a third far away is another.
        enu = np.array([[0, 0, 0], [10, 0, 0], [10, 10, 0], [0, 10, 0], [50, 50, 0], [51, 50, 0], [50, 51, 0]], float)
        tris = np.array([[0, 1, 2], [0, 2, 3], [4, 5, 6]])
        pieces = mesh.components(enu, tris, 0.001)
        self.assertEqual(sorted(len(p) for p in pieces), [1, 2])
        fp = mesh.footprint(enu, tris[:2])
        self.assertAlmostEqual(fp.area, 100, places=3)
        self.assertIsNone(mesh.footprint(np.array([[0, 0, 0], [0, 0, 5], [0, 0, 9]], float), np.array([[0, 1, 2]])))

    @staticmethod
    def frame(hole):
        """Triangles of a 20 x 10 m slab with a rectangular hole (x0, y0, x1, y1), as four rectangles."""
        x0, y0, x1, y1 = hole
        rects = [(0, 0, x0, 10), (x1, 0, 20, 10), (x0, 0, x1, y0), (x0, y1, x1, 10)]
        enu, tris = [], []
        for a, b, c, d in rects:
            n = len(enu)
            enu += [[a, b, 0], [c, b, 0], [c, d, 0], [a, d, 0]]
            tris += [[n, n + 1, n + 2], [n, n + 2, n + 3]]
        return np.array(enu, float), np.array(tris)

    def test_sliver_hole_is_dropped(self):
        # Faces that almost meet leave a hole 2 mm wide. Rounded to 1e-8 degrees it could collapse to under
        # 3 distinct points (validation: ring-short), so it is dropped. A real 2 x 2 m courtyard is kept.
        enu, tris = self.frame((5, 5, 15, 5.002))
        fp = mesh.footprint(enu, tris)
        self.assertEqual(fp.geom_type, "Polygon")
        self.assertEqual(len(fp.interiors), 0)
        enu, tris = self.frame((9, 4, 11, 6))
        fp = mesh.footprint(enu, tris)
        self.assertEqual(len(fp.interiors), 1)
        self.assertAlmostEqual(fp.area, 196, places=2)
        ring = mesh._lonlat(fp, (0.0, 0.0))["coordinates"][1]
        self.assertGreaterEqual(len({tuple(c) for c in ring}), 3)


if __name__ == "__main__":
    unittest.main()
