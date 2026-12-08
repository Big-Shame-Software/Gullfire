"""The glTF adapter, on fixtures generated here with struct and json (no real map data)."""
import base64
import json
import math
import os
import struct
import tempfile
import unittest

import numpy as np

from mapgen import convert, mesh
from mapgen.adapters import gltf

BBOX = [10.0, 50.0, 10.02, 50.02]
ORIGIN = [10.01, 50.01]


def box(x0, y0, z0, x1, y1, z1):
    v = [(x, y, z) for x in (x0, x1) for y in (y0, y1) for z in (z0, z1)]      # index = 4*ix + 2*iy + iz
    quads = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    t = []
    for a, b, c, d in quads:
        t += [(a, b, c), (a, c, d)]
    return v, t


class Builder:
    """Collects binary data, buffer views and accessors for one glTF document."""
    def __init__(self):
        self.bin = bytearray()
        self.views, self.accs = [], []

    def view(self, data, stride=None):
        while len(self.bin) % 4:
            self.bin.append(0)
        v = {"buffer": 0, "byteOffset": len(self.bin), "byteLength": len(data)}
        if stride:
            v["byteStride"] = stride
        self.bin += data
        self.views.append(v)
        return len(self.views) - 1

    def acc(self, view, ctype, count, typ, **extra):
        self.accs.append(dict({"bufferView": view, "componentType": ctype, "count": count, "type": typ}, **extra))
        return len(self.accs) - 1

    def pos(self, verts):
        data = struct.pack(f"<{3 * len(verts)}f", *[c for v in verts for c in v])
        return self.acc(self.view(data), 5126, len(verts), "VEC3")

    def idx(self, ids, ctype=5123):
        fmt = {5121: "B", 5123: "H", 5125: "I"}[ctype]
        return self.acc(self.view(struct.pack(f"<{len(ids)}{fmt}", *ids)), ctype, len(ids), "SCALAR")

    def prim(self, verts, tris=None, ctype=5123, mode=4, flat=None):
        p = {"attributes": {"POSITION": self.pos(verts)}, "mode": mode}
        ids = flat if flat is not None else ([i for t in tris for i in t] if tris is not None else None)
        if ids is not None:
            p["indices"] = self.idx(ids, ctype)
        return p

    def doc(self, meshes, nodes, **extra):
        d = {"asset": {"version": "2.0"}, "meshes": meshes, "nodes": nodes, "scenes": [{"nodes": [0]}], "scene": 0}
        if self.bin:
            d["buffers"] = [{"byteLength": len(self.bin)}]
            d["bufferViews"] = self.views
            d["accessors"] = self.accs
        d.update(extra)
        return d


def glb_bytes(doc, binary=b"", magic=b"glTF", version=2):
    text = json.dumps(doc).encode()
    text += b" " * (-len(text) % 4)
    binary += b"\0" * (-len(binary) % 4)
    body = struct.pack("<II", len(text), 0x4E4F534A) + text
    if binary:
        body += struct.pack("<II", len(binary), 0x004E4942) + binary
    return struct.pack("<4sII", magic, version, 12 + len(body)) + body


def box_doc(b=None, nodes=None, **extra):
    b = b or Builder()
    v, t = box(0, 0, 0, 10, 20, 30)
    meshes = [{"name": "Box", "primitives": [b.prim(v, t)]}]
    return b, b.doc(meshes, nodes or [{"mesh": 0, "name": "Hall"}], **extra)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, name, data):
        path = os.path.join(self.dir, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb" if isinstance(data, bytes) else "w") as fh:
            fh.write(data)
        return path

    def gltf(self, doc, name="a.gltf"):
        return self.write(name, json.dumps(doc))

    def glb(self, b, doc, name="a.glb"):
        return self.write(name, glb_bytes(doc, bytes(b.bin)))

    def read(self, b, doc):
        return gltf.read_gltf(self.glb(b, doc), {})

    def refuses(self, path, *words):
        with self.assertRaises(mesh.MeshError) as cm:
            gltf.read_gltf(path, {})
        msg = str(cm.exception)
        self.assertTrue(msg.startswith(os.path.basename(path)), msg)
        for w in words:
            self.assertIn(w, msg)
        return msg


class Reading(Base):
    def test_single_box(self):
        b, doc = box_doc()
        (m,) = self.read(b, doc)
        self.assertEqual(m["name"], "Hall")
        self.assertEqual(m["vertices"].shape, (8, 3))
        self.assertEqual(m["triangles"].shape, (12, 3))
        self.assertEqual(m["vertices"].dtype, np.float64)
        self.assertEqual(m["triangles"].dtype, np.int64)
        self.assertEqual(m["vertices"].min(axis=0).tolist(), [0, 0, 0])
        self.assertEqual(m["vertices"].max(axis=0).tolist(), [10, 20, 30])

    def test_translation_rotation_scale(self):
        b = Builder()
        v, t = [(1, 0, 0), (0, 1, 0), (0, 0, 1)], [(0, 1, 2)]
        s = math.sqrt(0.5)
        node = {"mesh": 0, "translation": [10, 20, 30], "rotation": [0, s, 0, s], "scale": [2, 3, 4]}
        doc = b.doc([{"primitives": [b.prim(v, t)]}], [node])
        (m,) = self.read(b, doc)
        # scale first, then 90 degrees about y (x -> -z, z -> x), then translate
        expect = [[10, 20, 30 - 2], [10, 23, 30], [10 + 4, 20, 30]]
        np.testing.assert_allclose(m["vertices"], expect, atol=1e-5)
        self.assertEqual(m["name"], "node0")

    def test_matrix_is_column_major(self):
        b = Builder()
        mat = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 5, 6, 7, 1]
        doc = b.doc([{"name": "M", "primitives": [b.prim([(1, 1, 1), (2, 1, 1), (1, 2, 1)], [(0, 1, 2)])]}],
                    [{"mesh": 0, "matrix": mat}])
        (m,) = self.read(b, doc)
        np.testing.assert_allclose(m["vertices"][0], [6, 7, 8])
        self.assertEqual(m["name"], "M")

    def test_parent_and_child_compose(self):
        b = Builder()
        mesh_ = {"primitives": [b.prim([(1, 0, 0), (0, 1, 0), (0, 0, 1)], [(0, 1, 2)])]}
        nodes = [{"translation": [100, 0, 0], "scale": [2, 2, 2], "children": [1]},
                 {"mesh": 0, "translation": [1, 0, 0], "name": "kid"}]
        (m,) = self.read(b, b.doc([mesh_], nodes))
        np.testing.assert_allclose(m["vertices"][0], [100 + 2 * (1 + 1), 0, 0])
        np.testing.assert_allclose(m["vertices"][2], [100 + 2, 0, 2])

    def test_glb_gltf_datauri_and_external_bin(self):
        b, doc = box_doc()
        a = self.read(b, doc)[0]
        uri = "data:application/octet-stream;base64," + base64.b64encode(bytes(b.bin)).decode()
        d2 = json.loads(json.dumps(doc))
        d2["buffers"][0]["uri"] = uri
        c = gltf.read_gltf(self.gltf(d2, "uri.gltf"), {})[0]
        d3 = json.loads(json.dumps(doc))
        d3["buffers"][0]["uri"] = "sub%20dir/box.bin"
        self.write("sub dir/box.bin", bytes(b.bin))
        e = gltf.read_gltf(self.gltf(d3, "ext.gltf"), {})[0]
        for other in (c, e):
            np.testing.assert_array_equal(a["vertices"], other["vertices"])
            np.testing.assert_array_equal(a["triangles"], other["triangles"])

    def test_index_widths(self):
        for ctype in (5121, 5123, 5125):
            b = Builder()
            v = [(0, 0, 0), (1, 0, 0), (0, 1, 0), (1, 1, 0)]
            doc = b.doc([{"primitives": [b.prim(v, [(0, 1, 2), (2, 1, 3)], ctype=ctype)]}], [{"mesh": 0}])
            (m,) = self.read(b, doc)
            self.assertEqual(m["triangles"].tolist(), [[0, 1, 2], [2, 1, 3]], ctype)

    def test_no_indices(self):
        b = Builder()
        v = [(0, 0, 0), (1, 0, 0), (0, 1, 0), (5, 5, 5), (6, 5, 5), (5, 6, 5)]
        (m,) = self.read(b, b.doc([{"primitives": [b.prim(v)]}], [{"mesh": 0}]))
        self.assertEqual(m["triangles"].tolist(), [[0, 1, 2], [3, 4, 5]])

    def test_interleaved_stride_and_accessor_offset(self):
        b = Builder()
        verts = [(1.0, 2.0, 3.0), (4.0, 5.0, 6.0), (7.0, 8.0, 9.0)]
        data = b"".join(struct.pack("<4s3f8s", b"junk", *v, b"padpadpa") for v in verts)      # 24 bytes each
        view = b.view(data, stride=24)
        acc = b.acc(view, 5126, 3, "VEC3", byteOffset=4)
        doc = b.doc([{"primitives": [{"attributes": {"POSITION": acc}}]}], [{"mesh": 0}])
        (m,) = self.read(b, doc)
        np.testing.assert_allclose(m["vertices"], verts)
        self.assertEqual(m["triangles"].tolist(), [[0, 1, 2]])

    def test_strip_and_fan(self):
        b = Builder()
        v = [(0, 0, 0), (1, 0, 0), (0, 1, 0), (1, 1, 0), (2, 1, 0)]
        strip = b.prim(v, flat=[0, 1, 2, 3, 4], mode=5)
        fan = b.prim(v, flat=[0, 1, 2, 3, 4], mode=6)
        (s,) = self.read(b, b.doc([{"primitives": [strip]}], [{"mesh": 0}]))
        self.assertEqual(s["triangles"].tolist(), [[0, 1, 2], [2, 1, 3], [2, 3, 4]])
        (f,) = self.read(b, b.doc([{"primitives": [fan]}], [{"mesh": 0}]))
        self.assertEqual(f["triangles"].tolist(), [[0, 1, 2], [0, 2, 3], [0, 3, 4]])

    def test_line_skipped_and_empty_node_kept(self):
        b = Builder()
        lines = b.prim([(0, 0, 0), (1, 0, 0)], flat=[0, 1], mode=1)
        tri = b.prim([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [(0, 1, 2)])
        doc = b.doc([{"primitives": [lines]}, {"primitives": [lines, tri]}],
                    [{"children": [1, 2]}, {"mesh": 0, "name": "L"}, {"mesh": 1, "name": "T"}])
        ms = self.read(b, doc)
        self.assertEqual([m["name"] for m in ms], ["L", "T"])
        self.assertEqual(ms[0]["triangles"].shape, (0, 3))
        self.assertEqual(ms[1]["triangles"].shape, (1, 3))

    def test_primitives_merge_with_offset(self):
        b = Builder()
        p1 = b.prim([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [(0, 1, 2)])
        p2 = b.prim([(5, 0, 0), (6, 0, 0), (5, 1, 0)], [(0, 1, 2)])
        (m,) = self.read(b, b.doc([{"primitives": [p1, p2]}], [{"mesh": 0}]))
        self.assertEqual(len(m["vertices"]), 6)
        self.assertEqual(m["triangles"].tolist(), [[0, 1, 2], [3, 4, 5]])

    def test_repeated_names(self):
        b = Builder()
        tri = {"name": "Tri", "primitives": [b.prim([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [(0, 1, 2)])]}
        nodes = [{"children": [1, 2, 3, 4]}, {"mesh": 0, "name": "A"}, {"mesh": 0, "name": "A"},
                 {"mesh": 0, "name": "A"}, {"mesh": 0}]
        ms = self.read(b, b.doc([tri], nodes))
        self.assertEqual([m["name"] for m in ms], ["A", "A#2", "A#3", "Tri"])

    def test_scene_selection_and_no_scenes(self):
        b = Builder()
        tri = {"primitives": [b.prim([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [(0, 1, 2)])]}
        nodes = [{"mesh": 0, "name": "zero"}, {"mesh": 0, "name": "one"}, {"children": [3]},
                 {"mesh": 0, "name": "child"}]
        doc = b.doc([tri], nodes, scenes=[{"nodes": [0]}, {"nodes": [1]}], scene=1)
        self.assertEqual([m["name"] for m in self.read(b, doc)], ["one"])
        del doc["scenes"], doc["scene"]
        self.assertEqual([m["name"] for m in self.read(b, doc)], ["zero", "one", "child"])


class Refusals(Base):
    def test_required_extension(self):
        b, doc = box_doc(extensionsRequired=["KHR_draco_mesh_compression"])
        self.refuses(self.glb(b, doc), "KHR_draco_mesh_compression", "compressed", "Re-export")

    def test_sparse_accessor(self):
        b, doc = box_doc()
        doc["accessors"][0]["sparse"] = {"count": 1}
        self.refuses(self.glb(b, doc), "sparse", "accessor 0")

    def test_position_not_float(self):
        b = Builder()
        acc = b.acc(b.view(struct.pack("<9H", *range(9))), 5123, 3, "VEC3")
        doc = b.doc([{"primitives": [{"attributes": {"POSITION": acc}}]}], [{"mesh": 0}])
        self.refuses(self.glb(b, doc), "POSITION accessor 0", "5123")

    def test_gltf_1(self):
        b, doc = box_doc()
        doc["asset"]["version"] = "1.0"
        self.refuses(self.glb(b, doc), "2.0")

    def test_bad_glb(self):
        self.refuses(self.write("magic.glb", glb_bytes({"asset": {"version": "2.0"}}, magic=b"nope")), "magic")
        self.refuses(self.write("short.glb", b"glTF\x02\0\0\0"), "short")
        self.refuses(self.write("ver.glb", glb_bytes({"asset": {"version": "2.0"}}, version=1)), "version 1")

    def test_bad_json(self):
        self.refuses(self.write("bad.gltf", "{not json"), "JSON")

    def test_out_of_range_read(self):
        b, doc = box_doc()
        doc["accessors"][0]["count"] = 1000
        self.refuses(self.glb(b, doc), "past the end")
        b, doc = box_doc()
        doc["accessors"][1]["byteOffset"] = 10 ** 6
        self.refuses(self.glb(b, doc), "past the end")

    def test_index_out_of_range(self):
        b = Builder()
        doc = b.doc([{"primitives": [b.prim([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [(0, 1, 7)])]}], [{"mesh": 0}])
        self.refuses(self.glb(b, doc), "index")

    def test_uri_absolute_or_url(self):
        for uri in ("/etc/passwd", "http://x.test/a.bin", "https://x.test/a.bin", "file:///tmp/a.bin", "C:/a.bin"):
            b, doc = box_doc()
            doc["buffers"][0]["uri"] = uri
            self.refuses(self.gltf(doc), "buffer 0")

    def test_uri_leaving_the_folder(self):
        # A real file one folder up, so the refusal is about the path, not a missing file.
        b, doc = box_doc()
        outside = os.path.join(os.path.dirname(self.dir), "outside-" + os.path.basename(self.dir) + ".bin")
        with open(outside, "wb") as fh:
            fh.write(bytes(b.bin))
        self.addCleanup(os.remove, outside)
        doc["buffers"][0]["uri"] = "../" + os.path.basename(outside)
        self.refuses(self.gltf(doc), "points outside the glTF file's folder")

    def test_node_cycle(self):
        b, doc = box_doc(nodes=[{"mesh": 0, "children": [1]}, {"children": [0]}])
        self.refuses(self.glb(b, doc), "cycle")


class EndToEnd(Base):
    def test_stacked_boxes_become_one_building_with_two_parts(self):
        b = Builder()
        base_v, base_t = box(-10, 0, -10, 10, 30, 10)
        tower_v, tower_t = box(-5, 30, -5, 5, 90, 5)
        prims = [b.prim(base_v, base_t), b.prim(tower_v, tower_t)]
        doc = b.doc([{"primitives": prims}], [{"mesh": 0, "name": "Tower"}])
        self.write("tower.glb", glb_bytes(doc, bytes(b.bin)))
        city = {"id": "town", "name": "Town", "bbox": tuple(BBOX), "origin": tuple(ORIGIN), "config_dir": self.dir,
                "source": {"adapter": "gltf",
                           "mesh": {"path": "tower.glb", "dataset": "Test Tower", "license": "CC0-1.0"}}}
        out = os.path.join(self.dir, "out", "Town")
        _, checked = convert.run(city, out, log=lambda *a: None)
        self.assertTrue(checked.ok, checked.text())

        def rows(layer):
            with open(os.path.join(out, "raw", f"{layer}.geojsonl"), encoding="utf-8") as fh:
                return [json.loads(line) for line in fh if line.strip()]
        (bld,) = rows("building")
        self.assertTrue(bld["properties"]["has_parts"])
        self.assertEqual(bld["properties"]["height"], 90)
        parts = sorted(rows("building_part"), key=lambda p: p["properties"]["height"])
        self.assertEqual([p["properties"]["height"] for p in parts], [30, 90])
        self.assertEqual([p["properties"]["min_height"] for p in parts], [0, 30])
        self.assertEqual(gltf.sources(city), [{"dataset": "Test Tower", "license": "CC0-1.0"}])


if __name__ == "__main__":
    unittest.main()
