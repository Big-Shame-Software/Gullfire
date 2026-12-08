"""glTF 2.0 (.gltf, .glb) meshes as buildings, through the shared mesh code in mapgen/mesh.py (D-0030).

The reader returns one mesh per node that has a `mesh`, in world space (every node transform applied), in the
file's own units and axes. mesh.py does the up axis, scale and everything after. See mesh.py for the config's
"source" block ("adapter": "gltf", "mesh": {...}, optional GeoJSON "layers").

What it reads:
  - .glb (JSON chunk and optional BIN chunk) and .gltf (JSON). Buffers: the GLB's BIN chunk, a base64 data: URI,
    or a file in the .gltf's folder or below it. An absolute path, a URL, or a path that leads out of that folder
    (with ..) is refused: the reader never reads outside the glTF's folder and never touches the network.
  - The default scene (or scene 0) and its nodes, depth first in listed order; with no scenes, every node that
    is nobody's child. Local transform: `matrix`, else translation * rotation * scale. A node reached twice
    (instancing) gives two records. A node that is its own ancestor is refused.
  - Primitive modes 4 (triangles), 5 (strip) and 6 (fan). Points and lines (0 to 3) are skipped. All primitives
    of a mesh merge into one record. A node with no triangles is still returned, empty (mesh.py counts it).
  - POSITION as float VEC3 (interleaved views and offsets honoured); indices as unsigned byte, short or int, or
    none (then 0..count-1).

What it refuses, with a message that starts with the file's name: glTF other than 2.x; any extensionsRequired
(Draco, meshopt and the rest: the mesh is compressed or needs something this reader lacks, so re-export without
it); sparse accessors; POSITION that is not float VEC3; a read outside its buffer; a bad GLB header; bad JSON.
Accessors with no bufferView (all zeros by the spec) are refused too. Names: node name, else mesh name, else
node<index>; a repeated name gets #2, #3 in walk order.
"""
import base64
import binascii
import json
import os
import re
import struct
from urllib.parse import unquote

import numpy as np

from mapgen import mesh

ID = "gltf"
TAG = "public"
SUMMARY = "glTF 2.0 meshes (.gltf, .glb) as buildings"

GLB_MAGIC = b"glTF"
CHUNK_JSON = 0x4E4F534A
CHUNK_BIN = 0x004E4942
FLOAT = 5126
INDEX_TYPES = {5121: "<u1", 5123: "<u2", 5125: "<u4"}
MAX_VISITS = 1_000_000


def sources(config):
    """The mesh's dataset and licence, then those of any GeoJSON layers (shared with the OBJ adapter)."""
    return mesh.sources(config)


def convert(config, raw_dir):
    return mesh.convert(config, raw_dir, read_gltf)


class _Reader:
    def __init__(self, path):
        self.path = path
        self.base = os.path.basename(path)
        self.folder = os.path.dirname(os.path.abspath(path))
        self.bin = None
        self.buffers = {}
        self.cache = {}

    def fail(self, msg):
        raise mesh.MeshError(f"{self.base}: {msg}")

    # --- containers -------------------------------------------------------------------------------------------
    def load(self):
        try:
            with open(self.path, "rb") as fh:
                data = fh.read()
        except OSError as e:
            self.fail(f"cannot be read ({e.strerror or e})")
        if data[:4] == GLB_MAGIC:
            text = self.split_glb(data)
        elif self.path.lower().endswith(".glb"):
            self.fail("is not a GLB file (bad magic; a GLB starts with 'glTF')")
        else:
            text = data
        try:
            doc = json.loads(text.decode("utf-8") if isinstance(text, bytes) else text)
        except (UnicodeDecodeError, ValueError) as e:
            self.fail(f"is not valid glTF JSON ({e})")
        if not isinstance(doc, dict):
            self.fail("is not a glTF document (the JSON is not an object)")
        return doc

    def split_glb(self, data):
        if len(data) < 20:
            self.fail("is too short to be a GLB file")
        _, version, length = struct.unpack_from("<4sII", data, 0)
        if version != 2:
            self.fail(f"is GLB version {version}; only version 2 is supported")
        if length > len(data) or length < 20:
            self.fail(f"GLB header says {length} bytes but the file has {len(data)}")
        pos, text = 12, None
        while pos + 8 <= length:
            clen, ctype = struct.unpack_from("<II", data, pos)
            pos += 8
            if pos + clen > length:
                self.fail("GLB chunk runs past the end of the file")
            if pos == 20 and ctype != CHUNK_JSON:
                self.fail("GLB's first chunk is not JSON")
            if ctype == CHUNK_JSON and text is None:
                text = data[pos:pos + clen]
            elif ctype == CHUNK_BIN and self.bin is None:
                self.bin = data[pos:pos + clen]
            pos += clen
        if text is None:
            self.fail("GLB has no JSON chunk")
        return text

    # --- buffers and accessors --------------------------------------------------------------------------------
    def buffer(self, doc, i):
        if i in self.buffers:
            return self.buffers[i]
        bufs = doc.get("buffers")
        if not isinstance(bufs, list) or not isinstance(i, int) or isinstance(i, bool) or not 0 <= i < len(bufs) \
                or not isinstance(bufs[i], dict):
            self.fail(f"buffer {i} does not exist")
        spec = bufs[i]
        uri = spec.get("uri")
        if uri is None:
            if i != 0 or self.bin is None:
                self.fail(f"buffer {i} has no uri and there is no GLB BIN chunk for it")
            data = self.bin
        elif not isinstance(uri, str):
            self.fail(f"buffer {i} uri is not a string")
        elif uri.startswith("data:"):
            head, _, body = uri.partition(",")
            if not head.endswith(";base64"):
                self.fail(f"buffer {i} data: uri is not base64")
            try:
                data = base64.b64decode(body, validate=True)
            except (binascii.Error, ValueError):
                self.fail(f"buffer {i} data: uri is not valid base64")
        else:
            data = self.external(i, uri)
        n = spec.get("byteLength")
        if not isinstance(n, int) or isinstance(n, bool) or n < 0 or n > len(data):
            self.fail(f"buffer {i} says {n} bytes but holds {len(data)}")
        self.buffers[i] = data
        return data

    def external(self, i, uri):
        if re.match(r"^[A-Za-z][A-Za-z0-9+.\-]*:", uri):
            self.fail(f"buffer {i} uri {uri!r} is a URL or drive path; only a data: uri or a file next to the glTF is read")
        rel = unquote(uri)
        if os.path.isabs(rel) or rel.startswith(("/", "\\")):
            self.fail(f"buffer {i} uri {uri!r} is an absolute path; use a path relative to the glTF file")
        full = os.path.join(self.folder, rel)
        inside = os.path.realpath(self.folder)
        if not os.path.realpath(full).startswith(inside + os.sep):
            self.fail(f"buffer {i} uri {uri!r} points outside the glTF file's folder; keep buffers beside it or below it")
        try:
            with open(full, "rb") as fh:
                return fh.read()
        except OSError:
            self.fail(f"buffer {i} file {uri!r} cannot be read next to the glTF file")

    def accessor(self, doc, index, want_type, dtypes, role):
        """Read accessor `index` as an (count, ncomp) array of the file's own component type."""
        accs = doc.get("accessors")
        if not isinstance(accs, list) or not isinstance(index, int) or isinstance(index, bool) \
                or not 0 <= index < len(accs) or not isinstance(accs[index], dict):
            self.fail(f"{role}: accessor {index} does not exist")
        a = accs[index]
        who = f"{role} accessor {index}"
        if "sparse" in a:
            self.fail(f"{who} is sparse, which is not supported")
        ctype, count = a.get("componentType"), a.get("count")
        if a.get("type") != want_type:
            self.fail(f"{who} must be type {want_type}, not {a.get('type')!r}")
        if ctype not in dtypes:
            self.fail(f"{who} has componentType {ctype}; expected {', '.join(map(str, dtypes))}")
        if not isinstance(count, int) or isinstance(count, bool) or count < 0:
            self.fail(f"{who} has a bad count")
        dt = np.dtype(dtypes[ctype])
        ncomp = {"SCALAR": 1, "VEC3": 3}[want_type]
        if count == 0:
            return np.zeros((0, ncomp), dtype=dt)
        bvi = a.get("bufferView")
        views = doc.get("bufferViews")
        if bvi is None:
            self.fail(f"{who} has no bufferView (all-zero accessors are not supported)")
        if not isinstance(views, list) or not isinstance(bvi, int) or isinstance(bvi, bool) \
                or not 0 <= bvi < len(views) or not isinstance(views[bvi], dict):
            self.fail(f"{who}: bufferView {bvi} does not exist")
        v = views[bvi]
        buf = self.buffer(doc, v.get("buffer"))
        voff, vlen = v.get("byteOffset", 0), v.get("byteLength")
        aoff = a.get("byteOffset", 0)
        stride = v.get("byteStride")
        size = dt.itemsize * ncomp
        for name, val in (("byteOffset", voff), ("byteLength", vlen), ("accessor byteOffset", aoff)):
            if not isinstance(val, int) or isinstance(val, bool) or val < 0:
                self.fail(f"{who}: bufferView {bvi} has a bad {name}")
        if stride is None:
            stride = size
        elif not isinstance(stride, int) or isinstance(stride, bool) or stride < size:
            self.fail(f"{who}: byteStride {stride} is smaller than one element ({size} bytes)")
        start = voff + aoff
        need = (count - 1) * stride + size
        if aoff + need > vlen or start + need > len(buf):
            self.fail(f"{who} reads past the end of its data (offset {start}, {need} bytes, buffer {len(buf)} bytes)")
        if stride == size:
            arr = np.frombuffer(buf, dtype=dt, count=count * ncomp, offset=start).reshape(count, ncomp)
        else:
            raw = np.frombuffer(buf, dtype=np.uint8, count=need, offset=start)
            rows = np.lib.stride_tricks.as_strided(raw, shape=(count, size), strides=(stride, 1), writeable=False)
            arr = np.ascontiguousarray(rows).view(dt).reshape(count, ncomp)
        return arr

    # --- meshes -----------------------------------------------------------------------------------------------
    def mesh_local(self, doc, mi):
        """(vertices (N, 3) float64, triangles (M, 3) int64) of mesh `mi`, merged over its primitives."""
        if mi in self.cache:
            return self.cache[mi]
        meshes = doc.get("meshes")
        if not isinstance(meshes, list) or not isinstance(mi, int) or isinstance(mi, bool) \
                or not 0 <= mi < len(meshes) or not isinstance(meshes[mi], dict):
            self.fail(f"mesh {mi} does not exist")
        prims = meshes[mi].get("primitives", [])
        if not isinstance(prims, list):
            self.fail(f"mesh {mi} primitives must be a list")
        verts, tris, base = [], [], 0
        for pi, p in enumerate(prims):
            role = f"mesh {mi} primitive {pi}"
            if not isinstance(p, dict):
                self.fail(f"{role} is not an object")
            mode = p.get("mode", 4)
            if mode not in (0, 1, 2, 3, 4, 5, 6) or isinstance(mode, bool):
                self.fail(f"{role} has mode {mode!r}")
            if mode < 4:
                continue
            attrs = p.get("attributes")
            if not isinstance(attrs, dict) or "POSITION" not in attrs:
                self.fail(f"{role} has no POSITION attribute")
            pos = self.accessor(doc, attrs["POSITION"], "VEC3", {FLOAT: "<f4"}, f"{role} POSITION")
            if "indices" in p:
                idx = self.accessor(doc, p["indices"], "SCALAR", INDEX_TYPES, f"{role} indices")[:, 0].astype(np.int64)
                if len(idx) and int(idx.max()) >= len(pos):
                    self.fail(f"{role} has an index ({int(idx.max())}) beyond its {len(pos)} vertices")
            else:
                idx = np.arange(len(pos), dtype=np.int64)
            if mode == 4:
                if len(idx) % 3:
                    self.fail(f"{role} has {len(idx)} indices, not a multiple of 3")
                t = idx.reshape(-1, 3)
            elif len(idx) < 3:
                t = np.zeros((0, 3), dtype=np.int64)
            elif mode == 5:       # strip: odd triangles swap their first two so every one keeps the same winding
                i = np.arange(len(idx) - 2)
                odd = (i % 2).astype(bool)
                t = np.column_stack([idx[i], idx[i + 1], idx[i + 2]])
                t[odd, 0], t[odd, 1] = idx[i[odd] + 1], idx[i[odd]]
            else:                 # fan around the first index
                i = np.arange(1, len(idx) - 1)
                t = np.column_stack([np.full(len(i), idx[0]), idx[i], idx[i + 1]])
            verts.append(pos.astype(np.float64))
            tris.append(t.astype(np.int64) + base)
            base += len(pos)
        v = np.concatenate(verts) if verts else np.zeros((0, 3))
        t = np.concatenate(tris) if tris else np.zeros((0, 3), dtype=np.int64)
        self.cache[mi] = (v, t)
        return v, t

    # --- scene graph ------------------------------------------------------------------------------------------
    def local_matrix(self, node, ni):
        def nums(key, n):
            val = node.get(key)
            if not isinstance(val, list) or len(val) != n or not all(
                    isinstance(x, (int, float)) and not isinstance(x, bool) and np.isfinite(x) for x in val):
                self.fail(f"node {ni} {key} must be {n} finite numbers")
            return np.array(val, dtype=np.float64)
        if "matrix" in node:
            return nums("matrix", 16).reshape(4, 4, order="F")
        m = np.eye(4)
        s = nums("scale", 3) if "scale" in node else np.ones(3)
        x, y, z, w = nums("rotation", 4) if "rotation" in node else (0.0, 0.0, 0.0, 1.0)
        norm = (x * x + y * y + z * z + w * w) ** 0.5
        if norm == 0:
            self.fail(f"node {ni} rotation is the zero quaternion")
        x, y, z, w = x / norm, y / norm, z / norm, w / norm
        rot = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                        [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                        [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])
        m[:3, :3] = rot * s                      # R * S
        if "translation" in node:
            m[:3, 3] = nums("translation", 3)
        return m

    def roots(self, doc, nodes):
        scenes = doc.get("scenes")
        if isinstance(scenes, list) and scenes:
            si = doc.get("scene", 0)
            if not isinstance(si, int) or isinstance(si, bool) or not 0 <= si < len(scenes) \
                    or not isinstance(scenes[si], dict):
                self.fail(f"scene {si!r} does not exist")
            roots = scenes[si].get("nodes", [])
            if not isinstance(roots, list):
                self.fail(f"scene {si} nodes must be a list")
            return roots
        children = set()
        for n in nodes:
            c = n.get("children", []) if isinstance(n, dict) else []
            children.update(x for x in c if isinstance(x, int))
        return [i for i in range(len(nodes)) if i not in children]

    def read(self):
        doc = self.load()
        version = (doc.get("asset") or {}).get("version") if isinstance(doc.get("asset"), dict) else None
        if not isinstance(version, str) or not version.startswith("2"):
            self.fail(f"is glTF version {version!r}; only glTF 2.0 is supported")
        req = doc.get("extensionsRequired") or []
        if req:
            names = ", ".join(str(r) for r in req) if isinstance(req, list) else str(req)
            self.fail(f"requires the extension(s) {names}: the mesh is compressed or uses an extension this reader "
                      "does not support. Re-export it without that extension")
        nodes = doc.get("nodes", [])
        if not isinstance(nodes, list):
            self.fail("nodes must be a list")
        out, used = [], set()
        on_path, visits = set(), 0
        stack = [("enter", r, np.eye(4)) for r in reversed(self.roots(doc, nodes))]
        while stack:
            kind, ni, parent = stack.pop()
            if kind == "exit":
                on_path.discard(ni)
                continue
            if not isinstance(ni, int) or isinstance(ni, bool) or not 0 <= ni < len(nodes) \
                    or not isinstance(nodes[ni], dict):
                self.fail(f"node {ni!r} does not exist")
            if ni in on_path:
                self.fail(f"node {ni} is its own ancestor (the scene graph has a cycle)")
            visits += 1
            if visits > MAX_VISITS:
                self.fail("scene graph has too many node visits")
            node = nodes[ni]
            world = parent @ self.local_matrix(node, ni)
            if "mesh" in node:
                v, t = self.mesh_local(doc, node["mesh"])
                wv = v @ world[:3, :3].T + world[:3, 3] if len(v) else v.copy()
                name = node.get("name")
                if not isinstance(name, str) or not name:
                    mname = doc["meshes"][node["mesh"]].get("name")
                    name = mname if isinstance(mname, str) and mname else f"node{ni}"
                final, k = name, 1
                while final in used:
                    k += 1
                    final = f"{name}#{k}"
                used.add(final)
                out.append({"name": final, "vertices": wv, "triangles": t.copy()})
            kids = node.get("children", [])
            if not isinstance(kids, list):
                self.fail(f"node {ni} children must be a list")
            on_path.add(ni)
            stack.append(("exit", ni, None))
            stack.extend(("enter", c, world) for c in reversed(kids))
        return out


def read_gltf(path, options=None):
    """Read a .gltf or .glb file into [{"name", "vertices" (N, 3) float64, "triangles" (M, 3) int64}], world space."""
    r = _Reader(path)
    try:
        return r.read()
    except mesh.MeshError:
        raise
    except (KeyError, IndexError, TypeError, ValueError, AttributeError, struct.error) as e:
        raise mesh.MeshError(f"{r.base}: malformed glTF ({type(e).__name__}: {e})") from None
