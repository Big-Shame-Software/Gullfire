"""Wavefront OBJ meshes as buildings (D-0030). The source block is described in Tools/mapgen/mesh.py.

Reads v and f lines (f with v, v/vt, v//vn or v/vt/vn, negative indices allowed; polygons are split into
triangles as a fan) and o or g lines for names (source.mesh.groupBy). Everything else (vt, vn, usemtl,
mtllib, s, l, p) is ignored. Faces before the first name belong to an object named after the file. A name
that comes back later adds to the same object.
"""
import os

import numpy as np

from mapgen import mesh

ID = "obj"
TAG = "public"
SUMMARY = "Wavefront OBJ meshes as buildings"


def sources(config):
    return mesh.sources(config)


def read_obj(path, options):
    base = os.path.basename(path)
    keyword = "o" if options.get("groupBy", "object") == "object" else "g"
    verts = []
    objects = {}          # name -> list of [a, b, c] global vertex indices
    order = []
    current = os.path.splitext(base)[0]

    def start(name):
        nonlocal current
        current = name
        if name not in objects:
            objects[name] = []
            order.append(name)

    start(current)
    with open(path, encoding="utf-8", errors="replace") as fh:
        for n, line in enumerate(fh, 1):
            parts = line.split("#", 1)[0].split()
            if not parts:
                continue
            tag = parts[0]
            if tag == "v":
                try:
                    x, y, z = (float(v) for v in parts[1:4])
                except ValueError:
                    raise mesh.MeshError(f"{base} line {n}: a vertex needs three numbers") from None
                verts.append((x, y, z))
            elif tag == "f":
                if len(parts) < 4:
                    raise mesh.MeshError(f"{base} line {n}: a face needs at least three vertices")
                idx = []
                for item in parts[1:]:
                    try:
                        i = int(item.split("/", 1)[0])
                    except ValueError:
                        raise mesh.MeshError(f"{base} line {n}: {item!r} is not a vertex index") from None
                    i = i - 1 if i > 0 else len(verts) + i
                    if not (0 <= i < len(verts)):        # 0 is never valid: it lands on len(verts)
                        raise mesh.MeshError(f"{base} line {n}: vertex index {item} is out of range")
                    idx.append(i)
                tris = objects[current]
                for k in range(1, len(idx) - 1):
                    tris.append((idx[0], idx[k], idx[k + 1]))
            elif tag == keyword:
                start(" ".join(parts[1:]) or f"unnamed line {n}")
    all_v = np.asarray(verts, dtype=float).reshape(-1, 3)
    out = []
    for name in order:
        tris = np.asarray(objects[name], dtype=np.int64).reshape(-1, 3)
        if name == os.path.splitext(base)[0] and len(tris) == 0 and len(order) > 1:
            continue          # the file-named object only exists when faces come before the first name
        used, local = np.unique(tris, return_inverse=True)
        out.append({"name": name, "vertices": all_v[used], "triangles": local.reshape(-1, 3).astype(np.int64)})
    return out


def convert(config, raw_dir):
    return mesh.convert(config, raw_dir, read_obj)
