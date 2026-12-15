"""Minimal glb (glTF binary) reader/writer: enough to read a node's accessors and to
swap one embedded image's bytes in place, leaving geometry, UVs and every other
image byte-identical (used by match_tree_colours.py)."""
import json
import struct

import numpy as np

_NC = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}
_DT = {5126: "<f4", 5123: "<u2", 5125: "<u4", 5121: "u1", 5120: "i1", 5122: "<i2"}


def read_glb(path):
    b = open(path, "rb").read()
    magic, ver, ln = struct.unpack("<III", b[:12])
    assert magic == 0x46546C67, "not a glb"
    o = 12
    doc = None
    binc = b""
    while o < ln:
        cl, ct = struct.unpack("<II", b[o:o + 8])
        data = b[o + 8:o + 8 + cl]
        if ct == 0x4E4F534A:
            doc = json.loads(data)
        elif ct == 0x004E4942:
            binc = data
        o += 8 + cl
    return doc, binc


def accessor(doc, binc, i):
    a = doc["accessors"][i]
    bv = doc["bufferViews"][a["bufferView"]]
    n, nc = a["count"], _NC[a["type"]]
    off = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
    return np.frombuffer(binc, _DT[a["componentType"]], n * nc, off).reshape(n, nc)


def image_bytes(doc, binc, img_index=0):
    bv = doc["bufferViews"][doc["images"][img_index]["bufferView"]]
    off = bv.get("byteOffset", 0)
    return binc[off:off + bv["byteLength"]]


def replace_image(doc, binc, img_index, new_bytes):
    """Return (doc, bin) with image `img_index`'s bytes replaced and every later
    bufferView shifted (4-byte aligned, as glTF requires)."""
    doc = json.loads(json.dumps(doc))
    bvs = doc["bufferViews"]
    target = doc["images"][img_index]["bufferView"]
    order = sorted(range(len(bvs)), key=lambda k: bvs[k].get("byteOffset", 0))
    out = bytearray()
    for k in order:
        bv = bvs[k]
        off = bv.get("byteOffset", 0)
        data = new_bytes if k == target else binc[off:off + bv["byteLength"]]
        while len(out) % 4:
            out.append(0)
        bv["byteOffset"] = len(out)
        bv["byteLength"] = len(data)
        out += data
    while len(out) % 4:
        out.append(0)
    doc["buffers"][0]["byteLength"] = len(out)
    return doc, bytes(out)


def write_glb(path, doc, binc):
    js = json.dumps(doc, separators=(",", ":")).encode()
    while len(js) % 4:
        js += b" "
    bn = binc + b"\0" * (-len(binc) % 4)
    total = 12 + 8 + len(js) + 8 + len(bn)
    with open(path, "wb") as f:
        f.write(struct.pack("<III", 0x46546C67, 2, total))
        f.write(struct.pack("<II", len(js), 0x4E4F534A))
        f.write(js)
        f.write(struct.pack("<II", len(bn), 0x004E4942))
        f.write(bn)
