#!/usr/bin/env python3
"""Which TRIBE COLOUR does a unit sprite draw in? Measured from the palette.

    tools/tribe_sprites.py <extracted-game-dir> [out-dir]

The engine draws four tribes. Two different mechanisms produce them, and both
are already in the decoded animation chain (docs/formats/unit-anim.md) — what
was missing was which index means which colour. This measures it from the
pixels rather than assuming:

  * SHARED-BODY people (braves, warriors, spies, preachers, fire warriors) are
    one body set wearing a swappable CLOTHING PATCH, VELE layer class 1. The
    bare class-0 body is the blue tribe; ids 2/4/6 overlay the other three.
  * WHOLE-SPRITE people (the shaman) have different art per tribe, in GROUPS OF
    FOUR consecutive animation banks.

The measurement: `pal0-*.dat` entries 128..255 are byte-identical in 34 of the
36 palettes, and four 8-entry ramps inside that range are the tribe colours —
216 blue, 224 green, 232 yellow, 240 red. So a sprite's tribe is just which
ramp its pixels come from. Nothing about colour names is inferred from the
animation tables; they only say "variant", never "red".

Writes <out>/tribe_units.json (the measured mapping + the evidence) and, with
--sheets, contact sheets of the composited units to look at.
"""
import collections
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import VAnim, SpriteBank, load_palette, write_png  # noqa: E402

# The four tribe ramps in pal0-*.dat, as measured (see doc above and
# docs/formats/tribe-colours.md). Each is 8 consecutive entries: a dark end and
# a light end of one hue.
RAMPS = {
    "blue": range(216, 224),
    "green": range(224, 232),
    "yellow": range(232, 240),
    "red": range(240, 248),
}

# Owner order used by the whole engine: owner 0 is blue, 1 red, 2 yellow,
# 3 green. Independently evidenced by the building model families
# (docs/formats/models.md) and by Bullfrog's own smoke.txt, which lists the
# non-blue buildings as Red, Yellow, Green (docs/formats/text-data.md).
TRIBE_ORDER = ["blue", "red", "yellow", "green"]


def ramp_of_index(i):
    for name, rng in RAMPS.items():
        if i in rng:
            return name
    return None


class Measurer:
    def __init__(self, data_dir):
        self.anim = VAnim(data_dir)
        self.bank = SpriteBank(os.path.join(data_dir, "HSPR0-0.DAT"))
        self.pal = load_palette(os.path.join(data_dir, "pal0-0.dat"))
        self._ramp_of = {}
        for i in range(256):
            r = ramp_of_index(i)
            if r:
                self._ramp_of[i] = r
        self._cache = {}

    def sprite(self, sid):
        """(w, h, indices) or (0, 0, None)."""
        if sid not in self._cache:
            try:
                self._cache[sid] = self.bank.decode(sid)
            except (ValueError, IndexError):
                self._cache[sid] = (0, 0, None)
        return self._cache[sid]

    def counts(self, sid):
        """ramp name -> pixel count for one sprite, plus 'all'."""
        key = ("c", sid)
        if key in self._cache:
            return self._cache[key]
        c = collections.Counter()
        _w, _h, px = self.sprite(sid)
        if px is not None:
            for p in px:
                if p:
                    c["all"] += 1
                    r = self._ramp_of.get(p)
                    if r:
                        c[r] += 1
        self._cache[key] = c
        return c

    def frames_of(self, bank, direction):
        first, _mirror = self.anim.starts[bank * 8 + direction]
        return self.anim.frame_chain(first)

    def bank_ramp_mix(self, bank):
        """Ramp pixel shares over every class-0 (body) sprite in a bank."""
        c = collections.Counter()
        seen = set()
        for d in range(8):
            for f in self.frames_of(bank, d):
                for sid, _x, _y, _fl, cls, _lid in self.anim.frame_elements(f):
                    if cls != 0 or sid in seen:
                        continue
                    seen.add(sid)
                    c.update(self.counts(sid))
        return c

    def layer_ramp_mix(self):
        """(class, id) -> ramp pixel counts over every element that uses it."""
        by = collections.defaultdict(set)
        for off, _x, _y, packed, _nxt in self.anim.elements:
            by[((packed >> 4) & 0xF, packed >> 8)].add(off // 6)
        out = {}
        for k, sids in by.items():
            c = collections.Counter()
            for sid in sids:
                c.update(self.counts(sid))
            out[k] = c
        return out

    def patch_replaces_blue(self):
        """Per frame, does a class-1 patch carry exactly as much ink as the
        class-0 body's BLUE pixels? A recolour overlay must: it repaints the
        same clothing region. Nothing in VSTART/VFRA/VELE says so.

        Returns {layer_id: {"exact": n, "close": n, "total": n}}.
        """
        stats = collections.defaultdict(collections.Counter)
        for b in range(self.anim.bank_count):
            for d in range(8):
                for f in self.frames_of(b, d):
                    els = self.anim.frame_elements(f)
                    blue = 0
                    patch = collections.defaultdict(int)
                    for sid, _x, _y, _fl, cls, lid in els:
                        c = self.counts(sid)
                        if cls == 0:
                            blue += c["blue"]
                        elif cls == 1:
                            patch[lid] += c["all"]
                    if not blue:
                        continue
                    for lid, ink in patch.items():
                        stats[lid]["total"] += 1
                        if ink == blue:
                            stats[lid]["exact"] += 1
                        elif abs(ink - blue) <= 0.05 * blue:
                            stats[lid]["close"] += 1
        return stats

    def ink(self, sid, blue_only=False):
        """{(x, y): palette index} in the sprite's own coordinates."""
        key = ("i", sid, blue_only)
        if key in self._cache:
            return self._cache[key]
        w, _h, px = self.sprite(sid)
        out = {}
        if px is not None:
            for i, p in enumerate(px):
                if not p:
                    continue
                if blue_only and p not in RAMPS["blue"]:
                    continue
                out[(i % w, i // w)] = p
        self._cache[key] = out
        return out

    def recolour_map(self):
        """blue palette index -> {tribe index: count}, per layer id.

        Pairs each frame's class-0 BLUE footprint with the class-1 patch's
        footprint. The two are aligned by their BOUNDING BOXES, not by the
        VELE offsets — the patch footprint is congruent to the blue one, and
        that is what makes the correspondence readable even though the stored
        offsets do not place the patch on the clothing (see the doc).

        Returns (maps, congruent, sized) where `congruent` counts the frames
        whose footprints matched shape-for-shape and `sized` those that got as
        far as having the same pixel count.
        """
        maps = collections.defaultdict(
            lambda: collections.defaultdict(collections.Counter))
        congruent = collections.Counter()
        sized = collections.Counter()
        for b in range(self.anim.bank_count):
            for d in range(8):
                for f in self.frames_of(b, d):
                    els = self.anim.frame_elements(f)
                    bodies = [sid for sid, _x, _y, fl, cls, _lid in els
                              if cls == 0 and not (fl & 4)]
                    if len(bodies) != 1:
                        continue
                    blue = self.ink(bodies[0], blue_only=True)
                    if not blue:
                        continue
                    bx = min(k[0] for k in blue)
                    by = min(k[1] for k in blue)
                    nb = {(k[0] - bx, k[1] - by): v for k, v in blue.items()}
                    for lid in (2, 4, 6):
                        ps = [sid for sid, _x, _y, _fl, cls, l2 in els
                              if cls == 1 and l2 == lid]
                        if len(ps) != 1:
                            continue
                        pk = self.ink(ps[0])
                        if len(pk) != len(nb):
                            continue
                        sized[lid] += 1
                        px0 = min(k[0] for k in pk)
                        py0 = min(k[1] for k in pk)
                        npk = {(k[0] - px0, k[1] - py0): v
                               for k, v in pk.items()}
                        if set(npk) != set(nb):
                            continue
                        congruent[lid] += 1
                        for k, v in nb.items():
                            maps[lid][v][npk[k]] += 1
        return maps, congruent, sized

    def blue_left_over(self):
        """Blue pixels still visible if the patch is drawn at its stored VELE
        offset. A correct overlay would leave none — the tribe ramps are
        mutually exclusive in the shaman art, where a red shaman has 0.00%
        blue."""
        total = left = 0
        for b in range(self.anim.bank_count):
            for d in range(8):
                for f in self.frames_of(b, d):
                    els = self.anim.frame_elements(f)
                    blue = set()
                    for sid, x, y, fl, cls, _lid in els:
                        if cls == 0 and not (fl & 4):
                            blue |= {(x + k[0], y + k[1])
                                     for k in self.ink(sid, blue_only=True)}
                    if not blue:
                        continue
                    cover = set()
                    for sid, x, y, _fl, cls, lid in els:
                        if cls == 1 and lid == 2:
                            cover |= {(x + k[0], y + k[1])
                                      for k in self.ink(sid)}
                    if not cover:
                        continue
                    total += len(blue)
                    left += len(blue - cover)
        return left, total


# --- compositing, for the contact sheets -------------------------------------

def composite(m, bank, direction, frame_index, layers):
    """One animation frame as (w, h, rgba, anchor_x, anchor_y).

    Mirrors the renderer in render/UnitSprite.gd: elements are placed at
    (x, y) from an anchor at the unit's feet, later elements draw over
    earlier ones, and a mirrored direction flips each element about the
    anchor (x' = -(x + w)).
    """
    frames = m.frames_of(bank, direction)
    if not frames:
        return 0, 0, b"", 0, 0
    _first, mirror = m.anim.starts[bank * 8 + direction]
    flip = bool(mirror) and m.anim.starts[mirror][0] == \
        m.anim.starts[bank * 8 + direction][0]
    els = m.anim.frame_elements(frames[frame_index % len(frames)])

    placed = []
    for sid, x, y, flags, cls, lid in els:
        if cls != 0 and layers.get(cls, -1) != lid:
            continue
        w, h, px = m.sprite(sid)
        if px is None:
            continue
        if flip:
            x = -(x + w)
        placed.append((x, y, w, h, px, flags))
    if not placed:
        return 0, 0, b"", 0, 0
    x0 = min(p[0] for p in placed)
    y0 = min(p[1] for p in placed)
    x1 = max(p[0] + p[2] for p in placed)
    y1 = max(p[1] + p[3] for p in placed)
    W, H = x1 - x0, y1 - y0
    buf = bytearray(W * H * 4)
    for x, y, w, h, px, flags in placed:
        for row in range(h):
            src_row = (h - 1 - row) if (flags & 1) else row
            for col in range(w):
                p = px[src_row * w + col]
                if not p:
                    continue
                r, g, b = m.pal[p]
                o = ((y - y0 + row) * W + (x - x0 + col)) * 4
                buf[o:o + 4] = bytes((r, g, b, 255))
    return W, H, bytes(buf), -x0, -y0


def sheet(m, cells, cols, cell_w, cell_h, path, scale=3):
    """cells: list of (w, h, rgba, ax, ay). Drawn feet-centred in a grid.

    Scaled up nearest-neighbour, because these sprites are ~30 px tall and the
    whole point of a contact sheet is that a human can SEE it.
    """
    rows = (len(cells) + cols - 1) // cols
    W, H = cols * cell_w, rows * cell_h
    buf = bytearray(W * H * 4)
    for i in range(W * H):
        buf[i * 4:i * 4 + 4] = bytes((24, 24, 28, 255))
    for i, (w, h, rgba, ax, ay) in enumerate(cells):
        if not w:
            continue
        cx = (i % cols) * cell_w + cell_w // 2
        cy = (i // cols) * cell_h + cell_h - 6
        ox, oy = cx - ax, cy - ay
        for y in range(h):
            ty = oy + y
            if not (0 <= ty < H):
                continue
            for x in range(w):
                tx = ox + x
                if not (0 <= tx < W):
                    continue
                s = (y * w + x) * 4
                if rgba[s + 3]:
                    o = (ty * W + tx) * 4
                    buf[o:o + 4] = rgba[s:s + 4]
    if scale > 1:
        big = bytearray(W * scale * H * scale * 4)
        for y in range(H * scale):
            sy = y // scale
            for x in range(W * scale):
                s = (sy * W + x // scale) * 4
                o = (y * W * scale + x) * 4
                big[o:o + 4] = buf[s:s + 4]
        W, H, buf = W * scale, H * scale, big
    write_png(path, W, H, bytes(buf))
    return path


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    game = args[0]
    out = args[1] if len(args) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    out = os.path.abspath(out)
    os.makedirs(out, exist_ok=True)
    data_dir = os.path.join(game, "data")
    m = Measurer(data_dir)

    # 1. the clothing-patch layer ids
    layer_mix = m.layer_ramp_mix()
    layer_tribe = {}
    print("VELE layer class 1 — the clothing patch:")
    for (cls, lid), c in sorted(layer_mix.items()):
        if cls != 1 or not c["all"]:
            continue
        best = max(RAMPS, key=lambda r: c[r])
        share = 100.0 * c[best] / c["all"]
        layer_tribe[lid] = best
        print("  id %d  px=%-7d dominant %-6s %.1f%%  (%s)"
              % (lid, c["all"], best, share,
                 " ".join("%s %.1f%%" % (r[0].upper(), 100.0 * c[r] / c["all"])
                          for r in TRIBE_ORDER)))

    # the bare body is the fourth tribe: measure it the same way
    body = layer_mix.get((0, 0), collections.Counter())
    body_tribe = max(RAMPS, key=lambda r: body[r]) if body["all"] else None
    print("  class 0 (bare body)  px=%-7d dominant %s"
          % (body["all"], body_tribe))

    # 2. the four-consecutive-bank groups
    variants = {}
    names = {}
    anim_json = os.path.join(out, "animations.json")
    if os.path.exists(anim_json):
        doc = json.load(open(anim_json))
        variants = {int(k): v for k, v in doc.get("bank_variant_of", {}).items()}
        names = doc.get("bank_names", {})
    groups = collections.defaultdict(list)
    for v, base in variants.items():
        groups[base].append(v)
    bank_tribe = {}
    print("\nAnimation bank groups — measured colour of each member:")
    group_rows = []
    for base in sorted(groups):
        members = [base] + sorted(groups[base])
        row = []
        for k, b in enumerate(members):
            c = m.bank_ramp_mix(b)
            best = max(RAMPS, key=lambda r: c[r])
            share = 100.0 * c[best] / max(1, c["all"])
            row.append((b, best, share))
            bank_tribe[b] = best
        group_rows.append((base, row))
        print("  %-24s %s"
              % (names.get(str(base), ["?"])[0],
                 "  ".join("bank %-2d %-6s %4.1f%%" % r for r in row)))

    # 3. the prediction the animation files never state
    print("\nDoes a class-1 patch carry exactly the body's BLUE ink?")
    for lid, s in sorted(m.patch_replaces_blue().items()):
        print("  id %d  exact %d  within 5%% %d  of %d frames  (%.1f%%)"
              % (lid, s["exact"], s["close"], s["total"],
                 100.0 * (s["exact"] + s["close"]) / max(1, s["total"])))

    # 4. the recolour map, measured from the patch art itself
    maps, congruent, sized = m.recolour_map()
    print("\nThe patch footprint against the body's blue footprint:")
    for lid in (2, 4, 6):
        print("  id %d  same pixel count in %-5d frames, CONGRUENT in %-5d "
              "(%.1f%%)" % (lid, sized[lid], congruent[lid],
                            100.0 * congruent[lid] / max(1, sized[lid])))
    left, tot = m.blue_left_over()
    print("Blue still visible with the patch at its stored offset: "
          "%d of %d px (%.1f%%) — see the doc, this is UNRESOLVED"
          % (left, tot, 100.0 * left / max(1, tot)))

    recolour = {}
    print("\nblue index -> tribe index (modal, with agreement):")
    for k, name in enumerate(TRIBE_ORDER):
        if k == 0:
            continue
        lid = 2 * k
        row, agree = [], []
        for bi in RAMPS["blue"]:
            c = maps[lid][bi]
            n = sum(c.values())
            if not n:
                row.append(bi)
                agree.append(0.0)
                continue
            best, hits = c.most_common(1)[0]
            row.append(best)
            agree.append(hits / float(n))
        recolour[name] = row
        print("  %-6s %s" % (name, " ".join(
            "%d(%.0f%%)" % (v, 100.0 * a) for v, a in zip(row, agree))))

    # 5. verdict
    ok = True
    for k, name in enumerate(TRIBE_ORDER):
        if k == 0:
            continue
        if layer_tribe.get(2 * k) != name:
            print("MISMATCH: layer id %d measured %s, expected %s"
                  % (2 * k, layer_tribe.get(2 * k), name))
            ok = False
    if body_tribe != TRIBE_ORDER[0]:
        print("MISMATCH: bare body measured %s" % body_tribe)
        ok = False
    for base, row in group_rows:
        for k, (b, best, _share) in enumerate(row):
            if best != TRIBE_ORDER[k]:
                print("MISMATCH: bank %d is member %d of group %d but measures "
                      "%s" % (b, k, base, best))
                ok = False
    print("\nVERDICT: %s" % ("tribe k = layer id 2k = bank base+k, in "
                             "blue/red/yellow/green order" if ok
                             else "MAPPING NOT CONFIRMED"))

    # The renderer works in RGB (the atlas PNG has no palette), so ship the
    # colours as well as the indices: 8 source colours and 8 per tribe.
    def rgbs(idxs):
        return [list(m.pal[i]) for i in idxs]

    blue_idx = list(RAMPS["blue"])
    doc = {
        "source": "HSPR0-0.DAT + pal0-0.dat + VSTART/VFRA/VELE-0.ANI",
        "ramps": {k: [v.start, v.stop] for k, v in RAMPS.items()},
        "tribe_order": TRIBE_ORDER,
        "patch_layer_class": 1,
        "patch_layer_id_per_tribe": [0, 2, 4, 6],
        "bank_tribe": {str(b): TRIBE_ORDER.index(t)
                       for b, t in sorted(bank_tribe.items())},
        "recolour_from": blue_idx,
        "recolour_from_rgb": rgbs(blue_idx),
        "recolour_to": {k: v for k, v in recolour.items()},
        "recolour_to_rgb": {k: rgbs(v) for k, v in recolour.items()},
        "confirmed": ok,
    }
    path = os.path.join(out, "tribe_units.json")
    with open(path, "w") as f:
        json.dump(doc, f, indent=1, sort_keys=True)
    print("wrote %s" % path)

    if "--sheets" in sys.argv:
        sheets_dir = os.path.join(out, "..", "docs", "images")
        sheets_dir = os.environ.get("TRIBE_SHEET_DIR", sheets_dir)
        os.makedirs(sheets_dir, exist_ok=True)
        # braves: bank 6 stand + bank 5 run, all 8 directions, four tribes
        for bnk, label in ((6, "stand"), (5, "run")):
            cells = []
            for k in range(4):
                layers = {} if k == 0 else {1: 2 * k}
                for d in range(8):
                    cells.append(composite(m, bnk, d, 0, layers))
            sheet(m, cells, 8, 60, 70,
                  os.path.join(sheets_dir, "tribe_brave_%s.png" % label))
            print("  sheet: tribe_brave_%s.png (rows = %s)"
                  % (label, "/".join(TRIBE_ORDER)))
        # shaman: banks 53-56, all 8 directions
        cells = []
        for k in range(4):
            for d in range(8):
                cells.append(composite(m, 53 + k, d, 0, {}))
        sheet(m, cells, 8, 70, 90,
              os.path.join(sheets_dir, "tribe_shaman_stand.png"))
        print("  sheet: tribe_shaman_stand.png (rows = banks 53/54/55/56)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
