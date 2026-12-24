"""Read a window of a single-band GeoTIFF, from a local file or over HTTP(S) with range requests.

Standard library and numpy only. Made for Tools/mapgen/raster_heights.py: lidar height rasters are often
published as one large GeoTIFF per map sheet (1 GB or more), and only the part under a map is needed. Over
HTTP only the header, the strip or tile tables, and the strips or tiles that cross the window are fetched.

Handles: little-endian TIFF and BigTIFF; strips or tiles; uncompressed, Deflate or LZW data (LZW as libtiff 5
and later writes it: most significant bit first; the old least-significant-bit-first kind is refused);
predictor none, horizontal (2) or floating point (3); one sample per pixel of float32/float64, int16/int32 or
uint8/16/32; georeferencing by ModelPixelScale and ModelTiepoint with no rotation; GDAL's no-data tag. The
GeoKeys that say what the raster is are read: model type (projected or geographic, so `geographic`), the
projected CRS (`epsg`), the geographic CRS (`geog_epsg`), the datum, the angular units and the vertical CRS.
Anything else (big-endian, JPEG, LERC, several bands, a rotated grid) stops with a message: convert the file
with GDAL (gdal_translate -co COMPRESS=DEFLATE) first.

    uv run --with numpy python -I Tools/mapgen/geotiff.py <path or URL>    prints size, grid, projection, layout

    from mapgen import geotiff
    r = geotiff.open_raster(path_or_url)
    window = r.window(min_east, min_north, max_east, max_north)   # float32, NaN for no-data
    window.data, window.x0, window.y0, window.cell                 # x0, y0: the top-left corner

Some servers refuse Python's HTTPS client but serve curl; when urllib fails, curl is tried if it is installed.
"""
import os
import shutil
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.request
import zlib

import numpy as np

USER_AGENT = "gullfire-mapgen (map converter; one-off range reads)"
BATCH_BYTES = 64 * 1024 * 1024    # most bytes read in one batch of block rows

_TYPES = {1: ("B", 1), 2: ("s", 1), 3: ("H", 2), 4: ("I", 4), 6: ("b", 1), 8: ("h", 2), 9: ("i", 4),
          11: ("f", 4), 12: ("d", 8), 16: ("Q", 8), 17: ("q", 8)}
_DTYPES = {(1, 8): "u1", (1, 16): "<u2", (1, 32): "<u4", (2, 16): "<i2", (2, 32): "<i4", (3, 32): "<f4", (3, 64): "<f8"}


class RasterError(ValueError):
    pass


MAX_READ = 512 * 1024 * 1024      # refuse any single read larger than this (a bad or hostile file)
MAX_TAGS = 4096                    # refuse an IFD with more entries than this
MAX_TAG_BYTES = 64 * 1024 * 1024   # refuse a tag (for example an offset table) larger than this


class _Local:
    def __init__(self, path):
        self.path = os.path.expanduser(path)
        self.size = os.path.getsize(self.path)
        self.fetched = 0

    def read(self, start, end, allow_short=False):
        if end - start + 1 > MAX_READ:
            raise RasterError(f"{self.path}: refusing to read {end - start + 1} bytes at once")
        with open(self.path, "rb") as f:
            f.seek(start)
            data = f.read(end - start + 1)
        if len(data) != end - start + 1 and not allow_short:
            raise RasterError(f"{self.path}: the file ends at byte {self.size}, before byte {end} it refers to")
        return data


class _Remote:
    def __init__(self, url, retries=5):
        self.url, self.retries, self.use_curl, self.fetched, self.size = url, retries, False, 0, None

    def _urllib(self, start, end):
        req = urllib.request.Request(self.url, headers={"Range": f"bytes={start}-{end}", "User-Agent": USER_AGENT})
        try:
            with urllib.request.urlopen(req, timeout=600) as r:
                if r.status != 206:
                    raise RasterError(f"{self.url}: the server does not answer range requests (HTTP {r.status})")
                total = (r.headers.get("Content-Range") or "").rpartition("/")[2]
                if total.isdigit():
                    self.size = int(total)
                return r.read(end - start + 1)
        except urllib.error.HTTPError as e:
            if 400 <= e.code < 500 and e.code not in (408, 429):
                raise RasterError(f"{self.url}: HTTP {e.code} {e.reason}") from None
            raise OSError(f"HTTP {e.code}") from None

    def _curl(self, start, end):
        r = subprocess.run(["curl", "-sS", "-f", "-L", "-A", USER_AGENT, "--max-time", "1800",
                            "-r", f"{start}-{end}", self.url], capture_output=True)
        if r.returncode != 0:
            err = r.stderr.decode(errors="replace").strip()
            code = err.rpartition("error: ")[2][:3]
            if r.returncode == 22 and code.isdigit() and code.startswith("4") and code not in ("408", "429"):
                raise RasterError(f"{self.url}: HTTP {code}")
            raise OSError(f"curl exit {r.returncode}: {err}")
        return r.stdout

    def read(self, start, end, allow_short=False):
        if end - start + 1 > MAX_READ:
            raise RasterError(f"{self.url}: refusing to read {end - start + 1} bytes at once")
        wait = 5
        for attempt in range(self.retries + 1):
            try:
                data = self._curl(start, end) if self.use_curl else self._urllib(start, end)
                if len(data) != end - start + 1 and not (allow_short and data):
                    raise OSError(f"short read: {len(data)} of {end - start + 1} bytes")
                self.fetched += len(data)
                return data
            except RasterError:
                raise
            except OSError as e:
                if not self.use_curl and shutil.which("curl"):
                    print(f"  urllib failed ({e}); using curl", file=sys.stderr, flush=True)
                    self.use_curl = True
                    continue
                if attempt == self.retries:
                    raise RasterError(f"{self.url}: could not read bytes {start}-{end}: {e}") from None
                print(f"  {e}; retrying in {wait} s", file=sys.stderr, flush=True)
                time.sleep(wait)
                wait *= 2


def lzw_decode(raw, need, where="LZW data"):
    """Decode one TIFF LZW block (libtiff 5+: MSB-first codes of 9 to 12 bits, Clear 256, EOI 257, early change).

    `need` is the number of bytes the block must hold; a stream that gives more, or ends with less, is refused,
    as is a code that is not in the table. A stream with no EOI code is accepted once it has given `need` bytes."""
    if len(raw) >= 2 and raw[0] == 0 and raw[1] & 1:
        raise RasterError(f"{where}: old-style (least-significant-bit-first) LZW is not handled; "
                          f"gdal_translate -co COMPRESS=DEFLATE makes a file that is")
    base = [bytes((i,)) for i in range(256)] + [b"", b""]
    table = list(base)
    out, total = bytearray(need), 0
    acc = nacc = pos = 0
    n = len(raw)
    width, limit, nxt, prev = 9, 511, 258, None
    while total < need:
        while nacc < width:
            if pos >= n:
                break
            acc = (acc << 8) | raw[pos]
            pos += 1
            nacc += 8
        if nacc < width:
            break
        nacc -= width
        code = (acc >> nacc) & ((1 << width) - 1)
        acc &= (1 << nacc) - 1
        if code == 257:
            break
        if code == 256:
            del table[258:]
            width, limit, nxt, prev = 9, 511, 258, None
            continue
        if prev is None:
            if code > 255:
                raise RasterError(f"{where}: corrupt LZW data (code {code} after a clear code)")
            entry = table[code]
        else:
            if code < nxt:
                entry = table[code]
                new = prev + entry[:1]
            elif code == nxt:
                entry = new = prev + prev[:1]
            else:
                raise RasterError(f"{where}: corrupt LZW data (code {code} is not in the table of {nxt})")
            if nxt < 4096:
                table.append(new)
                nxt += 1
                if nxt == limit and width < 12:
                    width += 1
                    limit = limit * 2 + 1
        end = total + len(entry)
        if end > need:
            raise RasterError(f"{where}: corrupt LZW data (more than the {need} bytes the block holds)")
        out[total:end] = entry
        total = end
        prev = entry
    if total < need:
        raise RasterError(f"{where}: LZW data ends after {total} of {need} bytes")
    return bytes(out)


class Window:
    def __init__(self, data, x0, y0, cell):
        self.data, self.x0, self.y0, self.cell = data, x0, y0, cell

    def save(self, path):
        np.savez_compressed(path, data=self.data, x0=self.x0, y0=self.y0, cell=self.cell)

    @staticmethod
    def load(path):
        with np.load(path) as z:
            return Window(z["data"], float(z["x0"]), float(z["y0"]), float(z["cell"]))


class Raster:
    def __init__(self, source):
        self.source = source
        self.src = _Remote(source) if source.startswith(("http://", "https://")) else _Local(source)
        head = self.src.read(0, 65535, allow_short=True)       # the file may be shorter than 64 KB
        if len(head) < 16:
            raise RasterError(f"{source}: too short to be a TIFF")
        self._parse(head)

    # ---------------------------------------------------------------- header
    def _parse(self, head):
        def at(offset, length):
            """Bytes offset..offset+length-1: from the first 64 KB when they are in it, else read exactly."""
            if length <= 0:
                return b""
            if offset + length <= len(head):
                return head[offset:offset + length]
            return self.src.read(offset, offset + length - 1)

        if head[:2] != b"II":
            raise RasterError(f"{self.source}: only little-endian TIFF is handled (convert with gdal_translate)")
        magic = struct.unpack("<H", head[2:4])[0]
        if magic == 42:
            off, cnt_fmt, ent, hl, inline = struct.unpack("<I", head[4:8])[0], "<H", 12, 8, 4
            ent_fmt, off_fmt = "<HHI", "<I"
        elif magic == 43:
            off, cnt_fmt, ent, hl, inline = struct.unpack("<Q", head[8:16])[0], "<Q", 20, 12, 8
            ent_fmt, off_fmt = "<HHQ", "<Q"
        else:
            raise RasterError(f"{self.source}: not a TIFF")
        csz = struct.calcsize(cnt_fmt)
        n = struct.unpack(cnt_fmt, at(off, csz))[0]       # the IFD is often at the end of a file: read it where it is
        if not 0 < n <= MAX_TAGS:
            raise RasterError(f"{self.source}: {n} tags in the first IFD; not a usable TIFF")
        entries = at(off + csz, ent * n)
        tags = {}
        for i in range(n):
            e = entries[ent * i: ent * (i + 1)]
            tag, typ, cnt = struct.unpack(ent_fmt, e[:hl])
            if typ not in _TYPES:
                continue
            fmt, sz = _TYPES[typ]
            total = cnt * sz
            if total > MAX_TAG_BYTES:
                raise RasterError(f"{self.source}: tag {tag} claims {total} bytes; not a usable TIFF")
            if total <= inline:
                data = e[hl:hl + total]
            else:
                data = at(struct.unpack(off_fmt, e[hl:hl + inline])[0], total)
            tags[tag] = data.decode("latin-1").rstrip("\x00") if typ == 2 else struct.unpack("<" + fmt * cnt, data)
        self.tags = tags

        def one(tag, default=None):
            v = tags.get(tag)
            return v[0] if v else default
        self.width, self.height = one(256), one(257)
        bits, fmt = one(258, 1), one(339, 1)
        self.compression, self.predictor = one(259, 1), one(317, 1)
        if one(277, 1) != 1:
            raise RasterError(f"{self.source}: {one(277)} samples per pixel; one band is handled (gdal_translate -b 1)")
        if (fmt, bits) not in _DTYPES:
            raise RasterError(f"{self.source}: sample format {fmt} of {bits} bits is not handled")
        self.dtype = np.dtype(_DTYPES[(fmt, bits)])
        if self.compression not in (1, 5, 8, 32946):
            raise RasterError(f"{self.source}: compression {self.compression} is not handled; "
                              f"gdal_translate -co COMPRESS=DEFLATE makes one that is")
        if self.predictor not in (1, 2, 3):
            raise RasterError(f"{self.source}: predictor {self.predictor} is not handled")
        if 33550 not in tags or 33922 not in tags:
            raise RasterError(f"{self.source}: no ModelPixelScale/ModelTiepoint: not a north-up GeoTIFF")
        if 34264 in tags:
            raise RasterError(f"{self.source}: a transformation matrix (rotated grid) is not handled")
        sx, sy = tags[33550][0], tags[33550][1]
        if abs(sx - sy) > 1e-9 * max(sx, sy):
            raise RasterError(f"{self.source}: cells are {sx} by {sy}; square cells are handled")
        self.cell = float(sx)
        i, j, _, x, y, _ = tags[33922][:6]
        keys = tags.get(34735, ())
        geo = {keys[k]: keys[k + 3] for k in range(4, len(keys) - 3, 4) if keys[k + 1] == 0}
        self.geokeys = {keys[k]: (keys[k + 1], keys[k + 2], keys[k + 3]) for k in range(4, len(keys) - 3, 4)}
        ascii_params = tags.get(34737) or ""
        cit = self.geokeys.get(2049)
        self.geog_citation = (ascii_params[cit[2]:cit[2] + cit[1]].rstrip("|\x00")
                              if cit and cit[0] == 34737 and isinstance(ascii_params, str) else None)
        self.epsg = geo.get(3072)
        self.model_type = geo.get(1024)           # 1 projected, 2 geographic (lon/lat)
        self.geog_epsg = geo.get(2048)            # 32767 means user-defined: see geodetic_datum
        self.geodetic_datum = geo.get(2050)
        self.angular_units = geo.get(2054)        # 9102 degree
        self.vertical_epsg = geo.get(4096)
        shift = 0.5 * self.cell if geo.get(1025) == 2 else 0.0      # PixelIsPoint: the tiepoint is a cell centre
        self.x0 = x - i * self.cell - shift
        self.y0 = y + j * self.cell + shift
        nd = tags.get(42113)
        self.nodata = float(nd) if nd not in (None, "") else None
        self.tiled = 322 in tags
        if self.tiled:
            self.tw, self.th = one(322), one(323)
            self.offsets, self.counts = tags.get(324, ()), tags.get(325, ())
        else:
            self.tw, self.th = self.width, min(one(278, self.height), self.height)
            self.offsets, self.counts = tags.get(273, ()), tags.get(279, ())
        if not (self.width and self.height and self.tw and self.th):
            raise RasterError(f"{self.source}: no image size or block size")
        blocks = -(-self.width // self.tw) * -(-self.height // self.th)
        if len(self.offsets) != blocks or len(self.counts) != blocks:
            raise RasterError(f"{self.source}: {len(self.offsets)} block offsets and {len(self.counts)} sizes for "
                              f"{blocks} blocks; not a usable TIFF")
        if max(self.counts) > MAX_READ:
            raise RasterError(f"{self.source}: a block claims {max(self.counts)} bytes; not a usable TIFF")

    def geokeys_text(self):
        """Every GeoKey as key=value (value inline, or the tag it points into), for messages."""
        parts = []
        for k in sorted(self.geokeys):
            loc, cnt, val = self.geokeys[k]
            parts.append(f"{k}={val}" if loc == 0 else f"{k}=<tag {loc}, {cnt} values>")
        if self.geog_citation:
            parts.append(f"citation {self.geog_citation!r}")
        return ", ".join(parts) or "none"

    @property
    def geographic(self):
        """True when the GeoKeys say the raster is in longitude/latitude (model type 2); x, y are degrees."""
        return self.model_type == 2

    def describe(self):
        crs = f"geographic EPSG {self.geog_epsg}" if self.geographic else f"EPSG {self.epsg}"
        unit = "degrees" if self.geographic else "m"
        return (f"{self.width} x {self.height} cells of {self.cell} {unit}, {self.dtype}, "
                f"{'tiles ' + str(self.tw) + 'x' + str(self.th) if self.tiled else 'strips of ' + str(self.th) + ' rows'}, "
                f"compression {self.compression}, predictor {self.predictor}, {crs}, no-data {self.nodata}; "
                f"east {self.x0:.1f} to {self.x0 + self.width * self.cell:.1f}, "
                f"north {self.y0 - self.height * self.cell:.1f} to {self.y0:.1f}")

    # ---------------------------------------------------------------- blocks
    def _decode(self, raw, rows, cols):
        b = self.dtype.itemsize
        need = rows * cols * b
        if self.compression in (8, 32946):
            raw = zlib.decompress(raw)
        elif self.compression == 5:
            raw = lzw_decode(raw, need, self.source)
        if len(raw) < need:
            raise RasterError(f"{self.source}: a block holds {len(raw)} bytes, expected {need}")
        raw = raw[:need]
        if self.predictor == 3:
            a = np.frombuffer(raw, np.uint8).reshape(rows, b * cols)
            a = np.cumsum(a, axis=1, dtype=np.uint8)
            a = a.reshape(rows, b, cols).transpose(0, 2, 1)[:, :, ::-1]      # byte planes, most significant first
            return np.ascontiguousarray(a).view(self.dtype.newbyteorder("<")).reshape(rows, cols)
        a = np.frombuffer(raw, self.dtype).reshape(rows, cols)
        if self.predictor == 2:
            if self.dtype.kind == "f":
                u = np.dtype(f"<u{b}")
                a = np.cumsum(a.view(u), axis=1, dtype=u).view(self.dtype)
            else:
                a = np.cumsum(a, axis=1, dtype=self.dtype)
        return a

    def _fetch(self, ids):
        """Bytes of each block id, reading runs of blocks that sit next to each other in one request."""
        out, run = {}, []

        def flush():
            if run:
                s = self.offsets[run[0]]
                e = self.offsets[run[-1]] + self.counts[run[-1]] - 1
                blob = self.src.read(s, e)
                for k in run:
                    a = self.offsets[k] - s
                    out[k] = blob[a:a + self.counts[k]]
                run.clear()
        for k in sorted(ids, key=lambda k: self.offsets[k]):
            if self.counts[k] == 0:
                out[k] = None
                continue
            if run and self.offsets[k] != self.offsets[run[-1]] + self.counts[run[-1]]:
                flush()
            run.append(k)
        flush()
        return out

    def window(self, e0, n0, e1, n1):
        """Cells covering east e0..e1 and north n0..n1, clipped to the raster. float32; no-data is NaN."""
        c0 = max(0, int((e0 - self.x0) // self.cell))
        c1 = min(self.width, int(np.ceil((e1 - self.x0) / self.cell)))
        r0 = max(0, int((self.y0 - n1) // self.cell))
        r1 = min(self.height, int(np.ceil((self.y0 - n0) / self.cell)))
        if c1 <= c0 or r1 <= r0:
            raise RasterError(f"{self.source}: the window lies outside the raster ({self.describe()})")
        out = np.full((r1 - r0, c1 - c0), np.nan, np.float32)
        across = -(-self.width // self.tw)
        brow0, brow1 = r0 // self.th, (r1 - 1) // self.th
        bcol0, bcol1 = c0 // self.tw, (c1 - 1) // self.tw
        # Block rows are fetched in batches of up to BATCH_BYTES, so a strip file (one row per strip) costs a few
        # large range requests, not one request per row; neighbouring blocks in a batch share a request.
        brows = list(range(brow0, brow1 + 1))
        while brows:
            batch, size = [], 0
            while brows and (not batch or size < BATCH_BYTES):
                br = brows.pop(0)
                ids = [br * across + bc for bc in range(bcol0, bcol1 + 1)]
                batch.append((br, ids))
                size += sum(self.counts[k] for k in ids)
            blocks = self._fetch([k for _, ids in batch for k in ids])
            for br, ids in batch:
                for bc, k in zip(range(bcol0, bcol1 + 1), ids):
                    ty, tx = br * self.th, bc * self.tw
                    rows = self.th if self.tiled else min(self.th, self.height - ty)
                    cols = self.tw
                    if blocks[k] is None:
                        continue
                    a = self._decode(blocks[k], rows, cols).astype(np.float32)
                    ys, ye = max(ty, r0), min(ty + rows, r1)
                    xs, xe = max(tx, c0), min(tx + cols, c1)
                    out[ys - r0:ye - r0, xs - c0:xe - c0] = a[ys - ty:ye - ty, xs - tx:xe - tx]
            del blocks
        if self.nodata is not None:
            out[out == np.float32(self.nodata)] = np.nan
        return Window(out, self.x0 + c0 * self.cell, self.y0 - r0 * self.cell, self.cell)


def open_raster(source):
    return Raster(source)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    try:
        print(open_raster(sys.argv[1]).describe())
    except (RasterError, OSError) as e:
        sys.exit(f"error: {e}")
