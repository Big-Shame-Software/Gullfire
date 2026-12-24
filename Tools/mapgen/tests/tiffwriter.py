"""Writes small little-endian GeoTIFFs for the tests: classic or BigTIFF, strips or tiles, deflate or none,
predictors 2 and 3. Not a test module (no test_ prefix), so unittest discovery skips it.

Compression 8 (or 32946) deflates each block; 5 compresses it with LZW (lzw_encode, as libtiff writes it); any
other value writes the blocks uncompressed under that tag, which is how the tests make a file the reader must
refuse (for example 7, JPEG).

Geographic rasters: geog_epsg=4269 writes model type 2 (lon/lat) and GeoKey 2048; x0, y0 and cell are then degrees.
extra_keys adds more (key, value) SHORT GeoKeys, for example (2050, 6269) or (2054, 9102).

Layout: by default the image data follows the header and the tag values and IFD come after it (the layout GDAL
and libtiff write for ordinary files, so the reader must fetch the IFD where it is). ifd_first=True puts the IFD
and tag values right after the header instead.
"""
import struct
import zlib

import numpy as np

_SHORT, _LONG, _ASCII, _DOUBLE, _LONG8 = 3, 4, 2, 12, 16


def _encode(block, predictor):
    """One block (2-D, little-endian dtype) as bytes, after the predictor; each row is predicted on its own."""
    a = np.ascontiguousarray(block)
    b = a.dtype.itemsize
    rows, cols = a.shape
    if predictor == 1:
        return a.tobytes()
    if predictor == 2:
        u = a.view(f"<u{b}")                       # wrapping subtraction on the raw bits (ints or floats)
        out = u.copy()
        out[:, 1:] = u[:, 1:] - u[:, :-1]
        return out.tobytes()
    if predictor == 3:
        raw = a.view(np.uint8).reshape(rows, cols, b)          # little-endian bytes of each sample
        planes = raw[:, :, ::-1].transpose(0, 2, 1).reshape(rows, b * cols)   # most significant byte plane first
        out = planes.copy()
        out[:, 1:] = planes[:, 1:] - planes[:, :-1]            # uint8 wrap
        return out.tobytes()
    raise ValueError(f"predictor {predictor} is not one of 1, 2, 3")


def lzw_encode(data):
    """TIFF LZW as libtiff 5 writes it: MSB-first codes of 9 to 12 bits, Clear 256 first, EOI 257, the table
    cleared when it holds 4094 codes. Slow (pure Python); the tests keep blocks small."""
    out = bytearray()
    acc = nacc = 0
    state = {"width": 9, "next": 258}

    def emit(code):
        nonlocal acc, nacc
        acc = (acc << state["width"]) | code
        nacc += state["width"]
        while nacc >= 8:
            nacc -= 8
            out.append((acc >> nacc) & 0xFF)
        acc &= (1 << nacc) - 1

    def grew():
        """The encoder's table gained an entry: clear it when full, else widen the codes when needed."""
        state["next"] += 1
        if state["next"] == 4094:
            emit(256)
            state["width"], state["next"] = 9, 258
            return True
        if state["next"] > (1 << state["width"]) - 1:
            state["width"] += 1
        return False

    emit(256)
    table = {}
    cur = None
    for byte in bytes(data):
        if cur is None:
            cur = byte
            continue
        key = cur * 256 + byte
        code = table.get(key)
        if code is not None:
            cur = code
            continue
        emit(cur)
        table[key] = state["next"]
        if grew():
            table.clear()
        cur = byte
    if cur is not None:
        emit(cur)
        if grew():
            table.clear()
    emit(257)
    if nacc:
        out.append((acc << (8 - nacc)) & 0xFF)
    return bytes(out)


def write_geotiff(path, array, x0, y0, cell, *, epsg=None, nodata=None, bigtiff=False, tiled=False, tile=16,
                  rows_per_strip=1, compression=8, predictor=1, pixel_is_point=False, ifd_first=False,
                  geog_epsg=None, extra_keys=()):
    """Write a single-band GeoTIFF. Row 0 is the north edge; (x0, y0) is the top-left corner in metres.

    With pixel_is_point the tiepoint is the centre of the top-left cell and GeoKey 1025 says so; x0, y0 stay the
    corner. Any dtype other than float32/float64/int16/uint16/int32/uint8 is refused.
    """
    arr = np.asarray(array)
    if arr.ndim != 2:
        raise ValueError("array must be 2-D")
    kinds = {np.dtype("float32"): 3, np.dtype("float64"): 3, np.dtype("int16"): 2, np.dtype("uint16"): 1,
             np.dtype("int32"): 2, np.dtype("uint8"): 1}
    if arr.dtype not in kinds:
        raise ValueError(f"dtype {arr.dtype} is not written by this helper")
    sfmt = kinds[arr.dtype]
    if predictor == 3 and sfmt != 3:
        raise ValueError("predictor 3 is for floating point data only")
    le = arr.dtype.newbyteorder("<")
    a = arr.astype(le)
    h, w = a.shape
    bits = a.dtype.itemsize * 8

    if tiled:
        across, down = -(-w // tile), -(-h // tile)
        blocks = []
        for tr in range(down):
            for tc in range(across):
                t = np.zeros((tile, tile), le)                        # edge tiles are padded to full size
                part = a[tr * tile:(tr + 1) * tile, tc * tile:(tc + 1) * tile]
                t[:part.shape[0], :part.shape[1]] = part
                blocks.append(t)
        rows_per_block = tile
    else:
        blocks = [a[r:r + rows_per_strip] for r in range(0, h, rows_per_strip)]
        rows_per_block = rows_per_strip

    data = [_encode(b, predictor) for b in blocks]
    if compression in (8, 32946):
        data = [zlib.compress(d) for d in data]
    elif compression == 5:
        data = [lzw_encode(d) for d in data]
    sizes = [len(d) for d in data]

    big = bool(bigtiff)
    header_len = 16 if big else 8
    inline = 8 if big else 4
    off_type, off_fmt = (_LONG8, "Q") if big else (_LONG, "I")

    def num(typ, fmt, vals):
        return (typ, len(vals), struct.pack("<" + fmt * len(vals), *vals))

    def meta(start, offsets):
        """The tag values and the IFD, laid out from byte `start`. Returns (bytes, IFD position)."""
        specs = {
            256: num(_LONG, "I", [w]),
            257: num(_LONG, "I", [h]),
            258: num(_SHORT, "H", [bits]),
            259: num(_SHORT, "H", [compression]),
            262: num(_SHORT, "H", [1]),
            277: num(_SHORT, "H", [1]),
            284: num(_SHORT, "H", [1]),
            317: num(_SHORT, "H", [predictor]),
            339: num(_SHORT, "H", [sfmt]),
        }
        if tiled:
            specs[322] = num(_LONG, "I", [tile])
            specs[323] = num(_LONG, "I", [tile])
            specs[324] = num(off_type, off_fmt, offsets)
            specs[325] = num(off_type, off_fmt, sizes)
        else:
            specs[273] = num(off_type, off_fmt, offsets)
            specs[278] = num(_LONG, "I", [rows_per_block])
            specs[279] = num(off_type, off_fmt, sizes)
        specs[33550] = num(_DOUBLE, "d", [cell, cell, 0.0])
        tie_x, tie_y = (x0 + cell / 2, y0 - cell / 2) if pixel_is_point else (x0, y0)
        specs[33922] = num(_DOUBLE, "d", [0.0, 0.0, 0.0, tie_x, tie_y, 0.0])
        keys = [(1024, 2 if geog_epsg is not None else 1), (1025, 2 if pixel_is_point else 1)]
        if geog_epsg is not None:
            keys.append((2048, int(geog_epsg)))
        keys += [(int(k), int(v)) for k, v in extra_keys]
        if epsg is not None:
            keys.append((3072, int(epsg)))
        flat = [1, 1, 0, len(keys)]
        for k, v in keys:
            flat += [k, 0, 1, v]
        specs[34735] = num(_SHORT, "H", flat)
        if nodata is not None:
            text = str(nodata).encode("ascii") + b"\0"
            specs[42113] = (_ASCII, len(text), text)

        out = bytearray()
        entries = []
        for tag in sorted(specs):
            typ, count, payload = specs[tag]
            if len(payload) <= inline:
                value = payload.ljust(inline, b"\0")
            else:
                value = struct.pack("<Q" if big else "<I", start + len(out))
                out += payload
            entries.append((tag, typ, count, value))
        ifd = start + len(out)
        if big:
            out += struct.pack("<Q", len(entries))
            for tag, typ, count, value in entries:
                out += struct.pack("<HHQ", tag, typ, count) + value
            out += struct.pack("<Q", 0)
        else:
            out += struct.pack("<H", len(entries))
            for tag, typ, count, value in entries:
                out += struct.pack("<HHI", tag, typ, count) + value
            out += struct.pack("<I", 0)
        return bytes(out), ifd

    if ifd_first:
        size = len(meta(header_len, [0] * len(data))[0])     # the size does not depend on the offset values
        pos = header_len + size
        offsets = []
        for d in data:
            offsets.append(pos)
            pos += len(d)
        tail, ifd = meta(header_len, offsets)
        body = tail + b"".join(data)
    else:
        offsets, pos = [], header_len
        for d in data:
            offsets.append(pos)
            pos += len(d)
        tail, ifd = meta(pos, offsets)
        body = b"".join(data) + tail

    if big:
        header = b"II" + struct.pack("<HHH", 43, 8, 0) + struct.pack("<Q", ifd)
    else:
        header = b"II" + struct.pack("<HI", 42, ifd)
    with open(path, "wb") as f:
        f.write(header + body)


def _entries(path):
    """(magic, {tag: position of its IFD entry}) for a little-endian file."""
    with open(path, "rb") as f:
        data = f.read()
    magic = struct.unpack_from("<H", data, 2)[0]
    if magic == 42:
        ifd = struct.unpack_from("<I", data, 4)[0]
        n, first, size = struct.unpack_from("<H", data, ifd)[0], ifd + 2, 12
    else:
        ifd = struct.unpack_from("<Q", data, 8)[0]
        n, first, size = struct.unpack_from("<Q", data, ifd)[0], ifd + 8, 20
    pos = {struct.unpack_from("<H", data, first + size * i)[0]: first + size * i for i in range(n)}
    return magic, pos


def ifd_position(path):
    """Byte offset of the first IFD, from the header."""
    with open(path, "rb") as f:
        head = f.read(16)
    if struct.unpack_from("<H", head, 2)[0] == 43:
        return struct.unpack_from("<Q", head, 8)[0]
    return struct.unpack_from("<I", head, 4)[0]


def set_short(path, tag, value):
    """Overwrite the one-value SHORT in tag's IFD entry (the value field is 4 bytes classic, 8 BigTIFF)."""
    magic, pos = _entries(path)
    p = pos[tag] + (8 if magic == 42 else 12)
    with open(path, "r+b") as f:
        f.seek(p)
        f.write(struct.pack("<H", value))


def set_count(path, tag, n):
    """Overwrite the value count in tag's IFD entry (the count field sits 4 bytes into the entry in both formats)."""
    magic, pos = _entries(path)
    with open(path, "r+b") as f:
        f.seek(pos[tag] + 4)
        f.write(struct.pack("<I" if magic == 42 else "<Q", n))


def set_ifd_count(path, n):
    """Overwrite the number of entries in the first IFD."""
    magic, _ = _entries(path)
    ifd = ifd_position(path)
    with open(path, "r+b") as f:
        f.seek(ifd)
        f.write(struct.pack("<H" if magic == 42 else "<Q", n))


def retag(path, old, new):
    """Rename tag `old` to `new` in the IFD, so the reader no longer finds it."""
    _, pos = _entries(path)
    with open(path, "r+b") as f:
        f.seek(pos[old])
        f.write(struct.pack("<H", new))
