#!/usr/bin/env python3
"""Decoders for Populous: The Beginning asset formats, plus a tiny PNG writer.

Pure standard library — no PIL. Shared by the conversion scripts in this
directory. Format details and confidence levels: docs/formats/.
"""
import os
import struct
import zlib

# --- PNG output -------------------------------------------------------------


HDR_THEME_OFFSET = 96      # levl####.hdr: the level's landscape theme, 0..35
THEME_COUNT = 36


def theme_letter(n):
    """Theme number -> asset suffix, the original's own encoding at 0x42a39f:
    '0'-'9' then 'a'-'z'."""
    if not 0 <= n < THEME_COUNT:
        return None
    return chr(0x30 + n) if n < 10 else chr(0x57 + n)


def level_themes(game, extra=(), also=()):
    """Every theme suffix a SHIPPED LEVEL can ask for, read from the level
    headers rather than hardcoded.

    The theme is byte +96 of `levels/levl####.hdr` — decoded 2026-07-29 by
    tracing the original's loader into set_theme (docs/formats/level-dat.md).
    Deriving the converter's theme list from the levels themselves is what keeps
    `gamedata/` reproducible: convert what the game can actually request, and
    the list cannot drift out of date when levels are added.

    `extra` pins suffixes to keep converting even if no level uses them.

    `also` names further directories to scan — pass the OUTPUT gamedata/ dir.
    What has to be converted is what the levels WE SHIP can ask for, and those
    are not always the source game's: importing the expansion's maps brought in
    themes 2 and k, which no level under the original install uses, and the
    theme-coverage test caught the gap immediately.
    """
    import glob
    found = set()
    roots = [os.path.join(game, d) for d in ("levels", "levluw")] + list(also)
    for root in roots:
        for p in glob.glob(os.path.join(root, "levl2*.hdr")):
            with open(p, "rb") as f:
                raw = f.read()
            if len(raw) <= HDR_THEME_OFFSET:
                continue
            letter = theme_letter(raw[HDR_THEME_OFFSET])
            if letter:
                found.add(letter)
    return sorted(found | set(extra))


def write_png(path, width, height, rgba):
    """Write an RGBA8 PNG. `rgba` is a bytes-like of width*height*4."""
    raw = bytearray()
    stride = width * 4
    for y in range(height):
        raw.append(0)  # filter: none
        raw += rgba[y * stride:(y + 1) * stride]

    def chunk(tag, data):
        c = tag + data
        return struct.pack(">I", len(data)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 6))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def read_png(path):
    """Read an 8-bit RGB or RGBA PNG. Returns (width, height, rgba bytearray).

    Stdlib only, and deliberately so: the tools that measure our own converted
    assets have to run on a clean checkout, where gamedata/ is present but the
    extracted game is not — and this machine's python has no numpy or PIL.
    Handles the non-interlaced 8-bit colour types we emit; anything else raises
    rather than returning quietly wrong pixels.
    """
    d = open(path, "rb").read()
    if d[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("%s: not a PNG" % path)
    pos, idat, w, h, depth, ct, interlace = 8, b"", 0, 0, 0, 0, 0
    while pos < len(d):
        ln = struct.unpack(">I", d[pos:pos + 4])[0]
        typ, body = d[pos + 4:pos + 8], d[pos + 8:pos + 8 + ln]
        if typ == b"IHDR":
            w, h, depth, ct, _, _, interlace = struct.unpack(">IIBBBBB", body[:13])
        elif typ == b"IDAT":
            idat += body
        elif typ == b"IEND":
            break
        pos += 12 + ln
    if depth != 8 or ct not in (2, 6) or interlace:
        raise ValueError("%s: only 8-bit non-interlaced RGB/RGBA is supported "
                         "(depth=%d colour_type=%d interlace=%d)" % (path, depth, ct, interlace))
    bpp = 4 if ct == 6 else 3
    stride = w * bpp
    raw = zlib.decompress(idat)
    out = bytearray(w * h * 4)
    prev = bytearray(stride)
    p = 0
    for y in range(h):
        f = raw[p]
        p += 1
        line = bytearray(raw[p:p + stride])
        p += stride
        if f:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                if f == 1:
                    line[i] = (line[i] + a) & 255
                elif f == 2:
                    line[i] = (line[i] + b) & 255
                elif f == 3:
                    line[i] = (line[i] + (a + b) // 2) & 255
                elif f == 4:
                    pp = a + b - c
                    pa, pb, pc = abs(pp - a), abs(pp - b), abs(pp - c)
                    line[i] = (line[i] + (a if (pa <= pb and pa <= pc) else (b if pb <= pc else c))) & 255
                else:
                    raise ValueError("%s: bad filter %d on row %d" % (path, f, y))
        for x in range(w):
            o, s = (y * w + x) * 4, x * bpp
            out[o] = line[s]
            out[o + 1] = line[s + 1]
            out[o + 2] = line[s + 2]
            out[o + 3] = line[s + 3] if bpp == 4 else 255
        prev = line
    return w, h, out


# --- Palette ----------------------------------------------------------------


def load_palette(path):
    """pal0-*.dat / BACKPAL.DAT: 256 entries of R,G,B,pad (8-bit each).

    Returns a list of 256 (r,g,b) tuples. Index 0 is treated as transparent by
    the sprite decoder, not here.
    """
    d = open(path, "rb").read()
    if len(d) < 1024:
        raise ValueError("%s: expected >=1024 bytes, got %d" % (path, len(d)))
    pal = [(d[i * 4], d[i * 4 + 1], d[i * 4 + 2]) for i in range(256)]
    # Some Bullfrog palettes are 6-bit VGA; scale up if so.
    if max(max(c) for c in pal) <= 63:
        pal = [(r * 255 // 63, g * 255 // 63, b * 255 // 63) for r, g, b in pal]
    return pal


# --- BL320 3D texture page --------------------------------------------------

TEX_TILE = 32          # texels per tile edge
TEX_COLS = 8           # tiles across the stored page
TEX_ROWS = 32          # tiles down the stored page
TEX_PAGE_W = TEX_COLS * TEX_TILE    # 256
TEX_PAGE_H = TEX_ROWS * TEX_TILE    # 1024
TEX_COUNT = TEX_COLS * TEX_ROWS     # 256 addressable tiles


def load_texture_page(path):
    """data/BL320-*.DAT — the shared 3D texture page for landscape AND objects.

    Raw 8-bit palette indices, no header, no compression: a plain top-down
    256x1024 raster (262,144 bytes), which is an 8-column x 32-row grid of
    32x32 tiles. Returns the raw index bytes.

    Pair with data/pal0-<x>.dat of the matching suffix via load_palette().
    """
    d = open(path, "rb").read()
    if len(d) != TEX_PAGE_W * TEX_PAGE_H:
        raise ValueError("%s: expected %d bytes, got %d"
                         % (path, TEX_PAGE_W * TEX_PAGE_H, len(d)))
    return d


def tile_origin(tex_idx):
    """Top-left texel of tile `tex_idx` in the stored page. Row-major, 8 wide."""
    return (tex_idx % TEX_COLS) * TEX_TILE, (tex_idx // TEX_COLS) * TEX_TILE


def texture_atlas_rgba(page, palette, gutter=1):
    """Expand a texture page into an RGBA atlas with a wrapped gutter.

    Each 32x32 tile is copied into a (32+2*gutter) square cell whose border is
    filled by wrapping the tile (texel (x-g) mod 32). Tiles are independently
    repeating textures in the engine, so the gutter is what stops bilinear
    filtering from bleeding a neighbouring tile in at the seams while still
    giving the correct wrapped colour at the tile edge.

    Returns (width, height, rgba_bytes, cell) where `cell` is the cell pitch.
    """
    cell = TEX_TILE + 2 * gutter
    w, h = TEX_COLS * cell, TEX_ROWS * cell
    out = bytearray(w * h * 4)
    for t in range(TEX_COUNT):
        ox, oy = tile_origin(t)
        cx0, cy0 = (t % TEX_COLS) * cell, (t // TEX_COLS) * cell
        for cy in range(cell):
            ty = (cy - gutter) % TEX_TILE
            src = (oy + ty) * TEX_PAGE_W
            dst = ((cy0 + cy) * w + cx0) * 4
            for cx in range(cell):
                tx = (cx - gutter) % TEX_TILE
                r, g, b = palette[page[src + ox + tx]]
                o = dst + cx * 4
                out[o] = r
                out[o + 1] = g
                out[o + 2] = b
                out[o + 3] = 255
    return w, h, bytes(out), cell


# --- HSPR sprite bank -------------------------------------------------------


def decode_psfb_rows(d, off, w, h, tag="sprite"):
    """Decode one PSFB row-RLE pixel stream at `d[off:]` into w*h indices.

    Returns (indices, end_offset). Index 0 is transparent.

    The row grammar is a FLAT command stream — this is the generalised form,
    see docs/formats/hspr.md:

        0x00          -> end of row (the rest of the row is transparent)
        b >= 0x80     -> skip (256 - b) transparent pixels, and NOTHING more
        0x01..0x7F    -> literal run of b palette indices

    The older "a skip is always followed by a count byte" reading is a special
    case that only holds because HSPR sprites are at most 44 px wide, so two
    skips never chain. A 638-px-wide row (data/plspanel.spr) needs chained
    skips: 80 80 80 80 82 00 = 128*4 + 126 = 638 transparent.

    VERIFIED byte-identical to the old decoder on all 7,939 non-empty
    HSPR0-0.DAT sprites and all 162 POINT0-0.DAT sprites, while raising
    plspanel.spr from 9/29 to 29/29 and plsspace.spr from 0/14 to 14/14.
    """
    px = bytearray(w * h)
    p = off
    for y in range(h):
        x = 0
        while True:
            if p >= len(d):
                raise ValueError("%s row %d: ran off end of file" % (tag, y))
            b = d[p]
            p += 1
            if b == 0:
                break
            if b >= 0x80:
                x += 256 - b
                if x > w:
                    raise ValueError("%s row %d: skip past width (%d > %d)"
                                     % (tag, y, x, w))
                continue
            n = b
            if x + n > w:
                raise ValueError("%s row %d: literal overflow (%d+%d > %d)"
                                 % (tag, y, x, n, w))
            if p + n > len(d):
                raise ValueError("%s row %d: literal ran off end of file" % (tag, y))
            px[y * w + x:y * w + x + n] = d[p:p + n]
            p += n
            x += n
    return px, p


def indices_to_rgba(px, count, palette, transparent=0):
    """Palette-expand `count` indices to RGBA8. `transparent` may be None."""
    out = bytearray(count * 4)
    for k in range(count):
        v = px[k]
        if v == transparent:
            continue  # leave fully transparent
        r, g, b = palette[v]
        o = k * 4
        out[o] = r
        out[o + 1] = g
        out[o + 2] = b
        out[o + 3] = 255
    return bytes(out)


class SpriteBank:
    """A 'PSFB' sprite bank — HSPR*.DAT, POINT0-0.DAT, hfx0-0.dat,
    data/plspanel.spr, data/plsspace.spr.

    Layout (VERIFIED against HSPR0-0.DAT, 7953 sprites, zero decode failures):
        0x00  char[4]  magic 'PSFB'
        0x04  uint32   sprite count
        0x08  entry[count], 8 bytes each:
                  uint16 width
                  uint16 height
                  uint32 offset of pixel data, absolute from file start

    Pixel data is row-major RLE — see decode_psfb_rows() for the grammar.
    Palette index 0 is transparent.

    HSPR/POINT/hfx banks leave ONE trailing byte between a sprite's stream and
    its successor's offset; the .spr banks leave none. Neither matters, because
    every stream is located by its own table entry.
    """

    MAGIC = b"PSFB"

    def __init__(self, path):
        self.path = path
        self.data = open(path, "rb").read()
        if self.data[:4] != self.MAGIC:
            raise ValueError("%s: bad magic %r (expected PSFB)" % (path, self.data[:4]))
        self.count = struct.unpack_from("<I", self.data, 4)[0]
        self.entries = [struct.unpack_from("<HHI", self.data, 8 + i * 8)
                        for i in range(self.count)]

    def __len__(self):
        return self.count

    def decode(self, i):
        """Return (width, height, indices) where indices is a bytearray of
        palette indices, 0 = transparent. Returns (0,0,None) for empty slots.
        Raises ValueError if the stream is malformed."""
        w, h, off = self.entries[i]
        if w == 0 or h == 0:
            return 0, 0, None
        px, _ = decode_psfb_rows(self.data, off, w, h, "sprite %d" % i)
        return w, h, px

    def to_rgba(self, i, palette):
        """Decode sprite i to (w, h, rgba_bytes). Index 0 -> transparent."""
        w, h, px = self.decode(i)
        if px is None:
            return 0, 0, b""
        return w, h, indices_to_rgba(px, w * h, palette)


class TabSpriteBank:
    """A headerless PSFB bank with its directory split into a .TAB.

    The .DAT is bare PSFB row-RLE streams back to back. Two .TAB record
    shapes exist, selected by `rec`:

    rec=6 (HFX20-0.TAB, 342 records):
        +0x00  uint32  absolute offset into the .DAT
        +0x04  uint8   width
        +0x05  uint8   height

    rec=16 (HSPR0-1.TAB, 188 records):
        +0x00  uint32  absolute offset
        +0x04  uint32  width
        +0x08  uint32  height
        +0x0c  uint32  always 0

    Confidence HIGH for both: HFX20 decodes 333/341 non-empty records,
    HSPR0-1 all 187, and every success ends exactly ONE byte before the
    next record's offset — the same trailing byte HSPR uses. (HSPR0-0.TAB
    shares the 16-byte shape but indexes sprite data NOT shipped in this
    build — see docs/formats/hspr.md.)
    """

    def __init__(self, dat_path, tab_path=None, rec=6):
        if tab_path is None:
            tab_path = os.path.splitext(dat_path)[0] + ".TAB"
        self.path = dat_path
        self.rec = rec
        self.data = open(dat_path, "rb").read()
        tab = open(tab_path, "rb").read()
        self.count = len(tab) // rec
        self.entries = []
        for i in range(self.count):
            if rec == 6:
                off, w, h = struct.unpack_from("<IBB", tab, i * rec)
            else:
                off, w, h, _z = struct.unpack_from("<IIII", tab, i * rec)
            self.entries.append((w, h, off))

    def __len__(self):
        return self.count

    def decode(self, i):
        w, h, off = self.entries[i]
        if w == 0 or h == 0 or off >= len(self.data):
            return 0, 0, None
        px, _ = decode_psfb_rows(self.data, off, w, h, "record %d" % i)
        return w, h, px

    def to_rgba(self, i, palette):
        w, h, px = self.decode(i)
        if px is None:
            return 0, 0, b""
        return w, h, indices_to_rgba(px, w * h, palette)


# --- Raw 8-bit indexed images ------------------------------------------------


def load_indexed_image(path, width, height, palette, base=0, offset=0):
    """Raw headerless 8-bit palette-indexed image -> (w, h, rgba_bytes).

    `base` is added to every stored byte before the palette lookup. It is 0 for
    ordinary backgrounds, but MUST be 112 for the sky0-*.dat cloud textures,
    whose bytes are 0..15 offsets into a 16-entry sky ramp at palette entries
    112..127. Rendering those as direct indices gives near-black garbage that
    still looks statistically plausible — exactly the failure mode to guard.

    Index 0 is NOT transparent here — these are opaque pictures, unlike sprites.
    """
    d = open(path, "rb").read()
    need = width * height
    if len(d) < offset + need:
        raise ValueError("%s: need %d bytes from offset %d, have %d"
                         % (path, need, offset, len(d)))
    out = bytearray(need * 4)
    for k in range(need):
        r, g, b = palette[(d[offset + k] + base) & 0xFF]
        o = k * 4
        out[o] = r
        out[o + 1] = g
        out[o + 2] = b
        out[o + 3] = 255
    return width, height, bytes(out)


# --- Level heightmap --------------------------------------------------------


def load_heightmap(path, size=128):
    """levl####.dat: size*size little-endian uint16 altitudes at offset 0."""
    d = open(path, "rb").read()
    need = size * size * 2
    if len(d) < need:
        raise ValueError("%s: too small (%d < %d)" % (path, len(d), need))
    return list(struct.unpack_from("<%dH" % (size * size), d, 0))


# --- Model animation: morph0 / aniob0 ---------------------------------------

MORPH_SLOTS = 25         # records per file, used or not
MORPH_REC = 368          # bytes per record (92 int32)
MORPH_MAX_TARGETS = 20   # the head has room for this many
MORPH_TAIL = 168         # byte offset of the tail block within a record


def load_morph(path):
    """objects/morph0-<x>.dat — keyframe table for morphing object meshes.

    25 fixed 368-byte records. Unused slots have base == -1. See
    docs/formats/models.md for the evidence; layout, all little-endian:

        +0     int32              base object id, or -1 for an unused slot
        +4     int32              N, number of keyframes
        +8     int32[N]           keyframe object ids (padded to 20)
        +88    int32[N]           steps-1 for each keyframe (padded to 20)
        +168   uint16[5][...]     tail: (from, to, steps, first, last)

    The head is per-world and is what a renderer should drive from: its ids
    index that world's OBJS. The tail is internally exact but its ids only
    agree with the head in world 0, so it is returned raw and NOT trusted —
    see the "id space" note in the docs.
    """
    d = open(path, "rb").read()
    if len(d) != MORPH_SLOTS * MORPH_REC:
        raise ValueError("%s: expected %d bytes, got %d"
                         % (path, MORPH_SLOTS * MORPH_REC, len(d)))
    out = []
    for r in range(MORPH_SLOTS):
        off = r * MORPH_REC
        base, n = struct.unpack_from("<2i", d, off)
        if base < 0 or n <= 0:
            continue
        if n > MORPH_MAX_TARGETS:
            raise ValueError("%s: record %d claims %d keyframes (max %d)"
                             % (path, r, n, MORPH_MAX_TARGETS))
        frames = list(struct.unpack_from("<%di" % n, d, off + 8))
        steps = [s + 1 for s in struct.unpack_from("<%di" % n, d, off + 88)]
        tail = []
        for i in range(off + MORPH_TAIL, off + MORPH_REC - 9, 10):
            t = struct.unpack_from("<5H", d, i)
            if t == (0, 0, 0, 0, 0) or 0xFFFF in t:
                break
            tail.append(t)
        # Exact invariants — all three hold across every shipped morph file.
        # A decode that merely looked plausible would break one of them.
        for (_a, _b, st, first, last) in tail:
            if last - first + 1 != st:
                raise ValueError("%s: record %d tail span != steps" % (path, r))
        for i in range(min(n, len(tail))):
            if steps[i] != tail[i][2]:
                raise ValueError("%s: record %d steps disagree with tail"
                                 % (path, r))
        expect = 0
        for (_a, _b, st, first, last) in tail[:n]:
            if first != expect:
                raise ValueError("%s: record %d timeline not contiguous"
                                 % (path, r))
            expect = last + 1
        out.append(dict(slot=r, base=base, frames=frames, steps=steps,
                        tail=tail))
    return out


ANIBL_SLOTS = 25         # records per file, used or not
ANIBL_REC = 20           # bytes per record
ANIBL_MAX_FRAMES = 12    # room between +0x04 and +0x0F


def load_anibl(path):
    """data/ANIBL0-0.DAT — the ANIMATED TEXTURE BLOCK table.

    500 bytes = 25 fixed 20-byte records. This is what makes the Vault of
    Knowledge's braziers, the temple fires and the firewarrior hut flicker:
    the engine does not animate geometry for them, it swaps which 32x32 BL320
    block a texture index points at.

        +0x00  uint32     saved page pointer — RUNTIME state, saved into the
                          shipped file mid-animation. Not input; see below.
        +0x04  uint8[12]  frame block indices
        +0x10  uint8      target block index (the one faces reference)
        +0x11  uint8      frame count; 0 = record carries no animation
        +0x12  uint8      current frame — runtime, reset to 0 on load
        +0x13  uint8      flags, bit0 = end of list

    The executor is popTB.exe 0x4ea0e0, called once per drawn frame from the
    main loop at 0x4ba7c8:

        rec = &table[0]
        while (rec->flags & 1) == 0:                 # bit0 ends the walk
            if rec->count != 0:
                if ++rec->current >= rec->count: rec->current = 0
                blk = rec->frames[rec->current]
                page[rec->target] = (blk == rec->target) ? rec->saved
                                                         : page[blk]
            rec = rec + 1

    `page` is the 256-entry block pointer table at 0x95c6f8, filled at
    0x4511f8 as `base + (b/8)*blockH*pageW + (b%8)*blockW`. So the animation
    is a pure BLOCK REMAP: every face using the target block draws the current
    frame's block instead. Nothing per-object, nothing per-face.

    The loader (0x451110) reads the file whole and calls the reset at
    0x4ea140, which recomputes the end-of-list flags — walking backwards from
    the last record and setting bit0 while count == 0 — so the stored flags
    are advisory. We recompute them the same way rather than trusting them.

    Returns the full 25 records in file order, each a dict with `slot`,
    `target`, `frames` (trimmed to `count`), `count`, `raw_frames`,
    `saved_ptr`, `end_of_list` (recomputed) and `stored_flags`.
    """
    d = open(path, "rb").read()
    if len(d) != ANIBL_SLOTS * ANIBL_REC:
        raise ValueError("%s: expected %d bytes, got %d"
                         % (path, ANIBL_SLOTS * ANIBL_REC, len(d)))
    recs = []
    for r in range(ANIBL_SLOTS):
        off = r * ANIBL_REC
        (saved,) = struct.unpack_from("<I", d, off)
        raw_frames = list(d[off + 4:off + 4 + ANIBL_MAX_FRAMES])
        target, count, current, flags = d[off + 0x10:off + 0x14]
        if count > ANIBL_MAX_FRAMES:
            raise ValueError("%s: record %d claims %d frames (max %d)"
                             % (path, r, count, ANIBL_MAX_FRAMES))
        if count and raw_frames[0] != target:
            # 0x4ea140 saves page[target] into +0x00, and 0x4ea0e0 restores it
            # only when the current frame IS the target — so frame 0 being the
            # target is what makes the cycle return to the original texels.
            raise ValueError("%s: record %d frame 0 (%d) is not its target (%d)"
                             % (path, r, raw_frames[0], target))
        recs.append(dict(slot=r, target=target, count=count,
                         frames=raw_frames[:count], raw_frames=raw_frames,
                         saved_ptr=saved, current=current, stored_flags=flags,
                         end_of_list=False))
    # The engine's own reset (0x4ea140): walk backwards from the last record,
    # marking end-of-list while the count is zero. Everything from the first
    # non-empty record onward is live.
    for r in range(ANIBL_SLOTS - 1, -1, -1):
        if recs[r]["count"] != 0:
            break
        recs[r]["end_of_list"] = True
    return recs


def anibl_live(recs):
    """The records the executor actually walks: up to the first end-of-list,
    and only those with a non-zero frame count."""
    out = []
    for r in recs:
        if r["end_of_list"]:
            break
        if r["count"]:
            out.append(r)
    return out


def load_aniob(path):
    """objects/aniob0-<x>.dat — animation sequences as object-id playlists.

    250 bytes, byte-identical in all eight worlds. A flat uint8 stream of
    object ids, each sequence terminated by 0; trailing zeros pad the file.
    Only two sequences are populated, both over the Angel of Death range.
    """
    d = open(path, "rb").read()
    seqs, cur = [], []
    for b in d:
        if b:
            cur.append(b)
        elif cur:
            seqs.append(cur)
            cur = []
    if cur:
        seqs.append(cur)
    return seqs


# --- unit sprite animations -------------------------------------------------

class VAnim:
    """The unit animation chain — data/VSTART-0.ANI, VFRA-0.ANI, VELE-0.ANI.

    Three flat tables that turn (bank, direction) into a looping sequence of
    composited HSPR sprites. popTB.exe references all three by name, plus
    VSPR-0.INF.

    VSTART-0.ANI — 4-byte records, 8 per bank, one per compass direction
    (792 records = 99 banks x 8):
        +0  uint16  first frame index into VFRA
        +2  uint16  mirror source: the global VSTART record index this
                    direction is the horizontal flip of; 0 = drawn as stored.
                    The ENGINE flips whenever the LOW BYTE is non-zero
                    (loader 0x42c509 copies it to the runtime record's flip
                    byte; the draw at 0x468d5a / 0x450eb9 tests only that) —
                    including the 10 records (banks 14/15/17/66) that carry
                    their own frame chain. Those chains reuse the linked
                    direction's body sprites at the same offsets, so they
                    are NOT pre-mirrored art (an earlier reading here said
                    they were, and left them unflipped; docs/formats/
                    unit-anim.md, 2026-10-20).

    VFRA-0.ANI — 8-byte frame records (3,961):
        +0  uint16  first element index into VELE
        +2  uint8   frame width
        +3  uint8   frame height
        +4  uint8   always 0
        +5  uint8   1 iff some VSTART record starts here (the 505 flagged
                    frames are exactly the 505 distinct start frames)
        +6  uint16  next frame; 0 ends, loops link back to their start

    VELE-0.ANI — 10-byte element records (16,076):
        +0  uint16  (sprite id + 1) * 6 — the id is ONE-BASED. The engine's
                    load-time fixup at 0x42c59c computes (field/6 - 1) * 8:
                    div by 6, restride to the runtime table's 8 bytes, and
                    SUBTRACT ONE RECORD (`sub ax, 8`), byte-identical in all
                    four shipped builds. Id 1 (field 6) maps to offset 0,
                    which the draw path at 0x45f54d treats as "no sprite"
                    (`jbe skip`); id 0 appears only on unreachable elements.
                    Read as 0-based this is invisible everywhere except
                    where an animation's last sprite sits against a boundary
                    between two art sets — which is how it shipped here for
                    weeks: frame bboxes match VFRA 99.56% under id-1 vs
                    6.18% under id, and the max value 6*7953 lands on the
                    last real sprite (7952) instead of dangling past it.
        +2  int16   x offset from the frame anchor
        +4  int16   y offset from the frame anchor
        +6  uint8   layer_class << 4 | flags
                    (flags, DECODED from the engine 2026-10-20: 1 = flip
                    HORIZONTAL — the mirrored-direction draw XORs it
                    (0x45f7da) and the software blitter's X clip tests it
                    (popTB 0x51d589); 2 = flip vertical (never set); 4 =
                    translucent, rewritten to runtime bit 8 by the loader
                    (0x42c5da); 8 = dropped by the loader. Observed: bit 1
                    on 71 elements, 4 on every shadow. The old "1 = flip
                    vertical" reading came from CorsixTH and was wrong: with
                    it a tribe patch on those 71 elements leaves 90% of the
                    blue clothing showing, with H-flip 0%.)
        +7  uint8   layer_id — same class + same position + different id are
                    runtime-selectable variants of one attachment point.
                    Observed: classes 0-3; ids 2/4/6 within classes 1-3.
                    Class 0 (body and shadow) always draws.
        +8  uint16  next element in this frame's list; 0 ends

    The anchor is at the unit's feet: y offsets run -87..+5. Directions
    rotate anticlockwise from 0 = facing the viewer; 5..7 mirror 3..1.

    This is Bullfrog's Theme Hospital animation format with Populous strides:
    TH's VLIST indirection is dropped, element offsets widen to int16, and
    the frame's element index shrinks to uint16. Field semantics follow the
    theme-hospital-spec / CorsixTH documentation of the same chain.
    """

    def __init__(self, data_dir, world=0):
        def rd(name):
            return open(os.path.join(data_dir, name % world), "rb").read()
        vs, vf, ve = rd("VSTART-%d.ANI"), rd("VFRA-%d.ANI"), rd("VELE-%d.ANI")
        if len(vs) % 4 or len(vf) % 8 or len(ve) % 10:
            raise ValueError("VSTART/VFRA/VELE sizes not multiples of 4/8/10")
        self.starts = [struct.unpack_from("<HH", vs, i * 4)
                       for i in range(len(vs) // 4)]
        self.frames = [struct.unpack_from("<HBBBBH", vf, i * 8)
                       for i in range(len(vf) // 8)]
        self.elements = [struct.unpack_from("<HhhHH", ve, i * 10)
                         for i in range(len(ve) // 10)]
        if len(self.starts) % 8:
            raise ValueError("VSTART count %d not a multiple of 8"
                             % len(self.starts))
        for off, _x, _y, _u, _nxt in self.elements:
            if off % 6:
                raise ValueError("VELE sprite offset %d not divisible by 6"
                                 % off)

    @property
    def bank_count(self):
        return len(self.starts) // 8

    def frame_chain(self, first):
        """Frame indices from `first` until the chain ends or repeats."""
        seq, seen, f = [], set(), first
        while f not in seen:
            seen.add(f)
            seq.append(f)
            f = self.frames[f][5]
            if f == 0:
                break
        return seq

    def frame_elements(self, frame):
        """[(sprite_id, x, y, flags, layer_class, layer_id), ...] for one
        frame, in draw order. Sprite ids are 0-based indices into the HSPR
        bank; the file stores them 1-based (see VELE +0 above), and ids 0/1
        are the engine's "no sprite" — such elements are skipped exactly as
        its draw path skips them."""
        out, seen, e = [], set(), self.frames[frame][0]
        while e and e not in seen:
            seen.add(e)
            off, x, y, packed, nxt = self.elements[e]
            if off // 6 >= 2:
                out.append((off // 6 - 1, x, y,
                            packed & 0xF, (packed >> 4) & 0xF, packed >> 8))
            e = nxt
        return out

    def expand(self, bank, direction):
        """(flip, frames) for one bank+direction; frames is a list of
        element lists as returned by frame_elements()."""
        first, mirror = self.starts[bank * 8 + direction]
        # The engine's rule (0x42c509 / 0x468d5a): flip iff the link's low
        # byte is non-zero. No VSTART link in the shipped file has a zero
        # low byte, so this is also `bool(mirror)`.
        flip = (mirror & 0xFF) != 0
        return flip, [self.frame_elements(f) for f in self.frame_chain(first)]


# --- AL0 alpha/tint tables ---------------------------------------------------

# The eight tint targets of AL0-*.DAT, identical across all 36 themes.
# Blocks 8..15 all fade to black (the shadow ramp).
ALPHA_TARGETS = [
    (245, 49, 37),    # 0 red
    (247, 175, 0),    # 1 orange
    (245, 223, 204),  # 2 white
    (0, 255, 0),      # 3 green
    (0, 0, 255),      # 4 blue
    (251, 215, 51),   # 5 yellow
    (145, 105, 70),   # 6 brown
    (175, 185, 255),  # 7 pale blue
]


def generate_alpha_table(pal):
    """Regenerate a data/AL0-<x>.DAT from its theme palette. DECODED.

    The 65,536-byte table is 16 blocks of 16 rows; a row index is
    (block << 4) | step. Blocks 0..7 tint toward the eight fixed
    ALPHA_TARGETS; blocks 8..15 are byte-identical copies of the
    fade-to-black block (shadows; the engine's 50%-alpha element flag
    reads mid-steps of it). Step 0 is identity, 15 the pure target.

    Cell (row, col): per channel, mixed = pal[col] + trunc_toward_zero(
    (target - pal[col]) * step / 15); the output byte is the palette
    index minimising the lexicographic key (squared Euclidean RGB
    distance, Manhattan distance, 16r+15g+2b of the candidate, index).

    Confidence: as high as it gets — regenerates AL0-0.DAT byte-for-byte
    from pal0-0.dat (65,536/65,536), and all 36 themes at 99.98% where
    every residual mismatch is an exact-distance tie (verified thrice
    independently). Corroborates and corrects the community's
    PopResourceEditor Alpha.cpp (its /16 ramp and first-wins ties score
    only 67%). tools/verify_alpha.py asserts this stays true.
    """
    def td(a, b):
        q = abs(a) // b
        return q if a >= 0 else -q

    lum = [16 * r + 15 * g + 2 * b for r, g, b in pal]

    def nearest(m):
        return min(range(256), key=lambda j: (
            (pal[j][0] - m[0]) ** 2 + (pal[j][1] - m[1]) ** 2
            + (pal[j][2] - m[2]) ** 2,
            abs(pal[j][0] - m[0]) + abs(pal[j][1] - m[1])
            + abs(pal[j][2] - m[2]),
            lum[j], j))

    out = bytearray(65536)
    cache = {}
    for blk in range(9):
        t = ALPHA_TARGETS[blk] if blk < 8 else (0, 0, 0)
        for s in range(16):
            for c in range(256):
                m = tuple(pal[c][i] + td((t[i] - pal[c][i]) * s, 15)
                          for i in range(3))
                if m not in cache:
                    cache[m] = nearest(m)
                out[(blk * 16 + s) * 256 + c] = cache[m]
    for blk in range(9, 16):
        out[blk * 4096:(blk + 1) * 4096] = out[8 * 4096:9 * 4096]
    return bytes(out)


def generate_ghost_table(pal, percent=34):
    """Best-known regeneration of data/ghost0-<x>.dat from its theme palette.

    The MIX stage is PROVEN exactly (collision argument over all 36 themes:
    zero inconsistencies, every rival formula produces hundreds): per channel
        mix = (percent * pal[src] + (100 - percent) * pal[dst]) // 100
    with percent = 34, matching LbPalette_GenerateGhostTable in the leaked
    PopTB Platform source. The engine indexes table[sprite<<8 | background]
    (draw flag Lb_SPRITE_TRANSPAR4; viewport field 'Spooky' points at it),
    so a ghosted sprite contributes 34% over 66% background.

    The offline QUANTIZER (mix colour -> palette index) is NOT byte-exact:
    Bullfrog used a fourth nearest-colour variant we have not fully pinned.
    The best closed form (integer quadratic 4dR^2+7dG^2+3dB^2-2dRdB-2dGdB,
    lowest index on ties) reproduces ~90% of bytes across all themes.
    For faithful rendering ship the original tables; use this generator
    only where a table must be built for a NEW palette. The modern path
    needs none of it: real alpha at 34/66 is exact by construction.
    """
    def key_metric(m, j):
        dr = m[0] - pal[j][0]
        dg = m[1] - pal[j][1]
        db = m[2] - pal[j][2]
        return (4 * dr * dr + 7 * dg * dg + 3 * db * db
                - 2 * dr * db - 2 * dg * db, j)

    cache = {}
    out = bytearray(65536)
    q = 100 - percent
    for s in range(256):
        ps = pal[s]
        for d in range(256):
            pd = pal[d]
            m = ((ps[0] * percent + pd[0] * q) // 100,
                 (ps[1] * percent + pd[1] * q) // 100,
                 (ps[2] * percent + pd[2] * q) // 100)
            if m not in cache:
                cache[m] = min(range(256), key=lambda j: key_metric(m, j))
            out[s * 256 + d] = cache[m]
    return bytes(out)


# --- SDT sound banks --------------------------------------------------------


class SoundBank:
    """*.SDT — Bullfrog sound archive.

    Layout (VERIFIED: the parsed entries account for 99.6-100% of every SDT
    shipped with the game):
        0x00  uint32   offset count
        0x04  uint32[count]  absolute offsets of entry headers

    Entry header (40 bytes):
        +0x00  uint32  header size (always 40) — data starts at entry+this
        +0x04  uint32  data size in bytes
        +0x08  char[16] NUL-padded name ("convert", "fire", "10a", "idea11")
        +0x18  uint16  sample rate (22050, sometimes 11025)
        +0x1A  uint8   bits per sample (always 16)
        +0x1B  uint8   flags — partly decoded, see below
        +0x1C  uint32  zero in every entry of every shipped bank
        +0x20  uint32  loop start, in BYTES from the payload start
        +0x24  uint32  loop end, in BYTES

    Payload is raw signed little-endian PCM at the stated rate: MONO when flag
    bit 0x01 is clear, interleaved L/R STEREO when it is set (nChannels is
    built from that bit at 0x5711c0 — DECODED 2026-10-21; an earlier "it is
    mono" finding sampled nine bit-0-clear entries and was wrong for the 91
    stereo ones: every drum stem and the ambience loops). Stereo entries are
    recognisable by lag-2 autocorrelation exceeding lag-1. See
    docs/formats/sdt-audio.md.

    Loop points are nonzero on exactly four entries in the whole game, all in
    Soundd2.sdt: fire, warloop, Shield, tweets — precisely the four sounds you
    would sustain. All eight values are even, i.e. 16-bit frame boundaries.

    Flags: bit 0x20 means the payload is an MPEG-2 Layer II bitstream rather
    than PCM (see COMPRESSED_FLAG); across all 1032 entries in the game it is
    set on exactly 5, the ambient drones. Bit 0x10 marks the compressed entries
    of soundd2low.SDT and appears nowhere else. Bits 0x01/0x02/0x80 are not
    decoded (bit 0x01 is stereo, above); in particular do not infer looping from them — the loop fields
    above are where looping actually lives.
    """

    COMPRESSED_FLAG = 0x20

    def __init__(self, path):
        self.path = path
        self.data = open(path, "rb").read()
        d = self.data
        n = struct.unpack_from("<I", d, 0)[0]
        offs = struct.unpack_from("<%dI" % n, d, 4)
        self.entries = []
        seen = set()
        for o in offs:
            if o + 40 > len(d):
                continue
            hdr_sz, data_sz = struct.unpack_from("<II", d, o)
            name = d[o + 8:o + 24].split(b"\0")[0].decode("latin1", "replace")
            rate, bits, flags = struct.unpack_from("<HBB", d, o + 24)
            unknown, loop_start, loop_end = struct.unpack_from("<III", d, o + 28)
            data_off = o + hdr_sz
            if data_off in seen or data_off + data_sz > len(d) or data_sz == 0:
                continue
            seen.add(data_off)
            compressed = bool(flags & self.COMPRESSED_FLAG)
            # For MPEG entries +0x20 is reused as the decoded PCM size (see
            # docs/formats/media.md), so it is not a loop point there.
            self.entries.append({
                "name": name, "rate": rate, "bits": bits, "flags": flags,
                "offset": data_off, "size": data_sz,
                "compressed": compressed,
                "unknown": unknown,
                "loop_start": 0 if compressed else loop_start,
                "loop_end": 0 if compressed else loop_end,
            })

    def __len__(self):
        return len(self.entries)

    def pcm(self, i):
        e = self.entries[i]
        return self.data[e["offset"]:e["offset"] + e["size"]]


def write_wav(path, pcm, rate, bits=16, channels=1):
    """Canonical 44-byte-header PCM WAV, so the Godot-side loader can assume
    a fixed layout instead of walking RIFF chunks."""
    byte_rate = rate * channels * bits // 8
    block_align = channels * bits // 8
    hdr = b"RIFF" + struct.pack("<I", 36 + len(pcm)) + b"WAVEfmt "
    hdr += struct.pack("<IHHIIHH", 16, 1, channels, rate, byte_rate, block_align, bits)
    hdr += b"data" + struct.pack("<I", len(pcm))
    with open(path, "wb") as f:
        f.write(hdr)
        f.write(pcm)
