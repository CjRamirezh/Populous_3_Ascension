"""Gallery: sprite banks (labelled contact sheets) and unit animation GIFs.

Sprites come out of the converted atlas (gamedata/sprites.png, validated by
the test suite) wherever one exists, and straight out of the PSFB decoder
(tools/popdata.py) for the banks no converter atlases.

The animation composer follows render/UnitAnimation.gd:elements() and
docs/formats/unit-anim.md / tribe-colours.md exactly:
  * class-0 elements always draw; class > 0 draw only if the unit's
    {layer_class: layer_id} selection names them (tribe patch = class 1,
    id 2*tribe; profession kit from the selector table);
  * a VSTART "flip" direction mirrors every element position
    (x' = -(x + w)) and flips its texels; VELE flag 1 is a per-element
    horizontal flip (XOR with the direction's), flag 2 vertical, flag 4 a
    50% draw (the shadows);
  * shaman anims are whole-sprite per tribe: bank + tribe, no layers.
"""
import json
import os
import struct

from PIL import Image

import popdata
from gallery_lib import (REPO, ci_path, draw_label, font, sheet, to_image,
                         save_png, ImageDraw)

SPR = "sprites"

# --- helpers -----------------------------------------------------------------


def _pal(game, name):
    return popdata.load_palette(ci_path(os.path.join(game, "data"), name))


def bank_images(bank, pal, indices=None):
    """[(index, RGBA image or None)] for a SpriteBank/TabSpriteBank."""
    out = []
    for i in (indices if indices is not None else range(len(bank))):
        try:
            w, h, rgba = bank.to_rgba(i, pal)
        except ValueError:
            out.append((i, None))
            continue
        out.append((i, to_image(w, h, rgba) if w and h else None))
    return out


def _chunks(seq, n):
    for i in range(0, len(seq), n):
        yield seq[i:i + n]


def bank_sheets(g, section, group, folder, stem, pairs, scale, per_sheet,
                caption, title, max_w=1800, backdrop=(52, 56, 66, 255),
                label_fmt="%d"):
    """Cut `pairs` ([(index, image)]) into labelled sheets."""
    pairs = [(i, im) for i, im in pairs if im is not None]
    n = 0
    for chunk in _chunks(pairs, per_sheet):
        lo, hi = chunk[0][0], chunk[-1][0]
        items = [(im, label_fmt % i) for i, im in chunk]
        t = "%s  %d-%d" % (title, lo, hi)
        s = sheet(items, max_w=max_w, scale=scale, title=t, backdrop=backdrop)
        rel = "%s/%s/%s_%05d-%05d.png" % (section, folder, stem, lo, hi)
        g.save_sheet(section, group, rel, s,
                     "%s (%d sprites, indices %d-%d, x%d)" % (
                         caption, len(chunk), lo, hi, scale))
        n += 1
    return n


# --- sprite banks --------------------------------------------------------------


def vspr_sections(game):
    p = ci_path(os.path.join(game, "data"), "vspr-0.inf")
    d = open(p, "rb").read()
    b = list(struct.unpack("<%dI" % (len(d) // 4), d))
    return b      # ascending boundaries; section k = [b[k-1], b[k])


def build_sprites(g, game):
    S = SPR
    g.section(S, "Sprite banks",
              "Every PSFB sprite bank, one labelled contact sheet per slice "
              "(index under each sprite, palette noted per bank, transparent "
              "background). Unit animations are in the Units section.",
              ["docs/formats/hspr.md", "docs/formats/unit-anim.md",
               "docs/formats/tribe-colours.md"])
    pal0 = _pal(game, "pal0-0.dat")
    data = os.path.join(game, "data")

    # -- HSPR0-0 -------------------------------------------------------------
    atlas = Image.open(os.path.join(g.gd, "sprites.png")).convert("RGBA")
    man = json.load(open(os.path.join(g.gd, "sprites.json")))
    rects = {int(k): v for k, v in man["rects"].items()}
    bnd = vspr_sections(game)
    n_total = len(rects)
    lo = 0
    nsheets = 0
    for k, hi in enumerate(bnd):
        hi = min(hi, 7953)
        ids = [i for i in range(lo, hi) if i in rects]
        pairs = []
        for i in ids:
            x, y, w, h = rects[i]
            pairs.append((i, atlas.crop((x, y, x + w, y + h))))
        if pairs:
            nsheets += bank_sheets(
                g, S, "HSPR0-0 - units (pal0-0)", "hspr0-0",
                "sec%02d" % k, pairs, 2, 160,
                "HSPR0-0.DAT section %d of vspr-0.inf [%d-%d)" % (k, lo, hi),
                "HSPR0-0 sec %02d" % k)
        lo = hi
    g.log("HSPR0-0: %d sprites in %d sheets" % (n_total, nsheets))

    # -- the other PSFB banks ------------------------------------------------
    def psfb(fname, label, folder, pal, scale, per, doc_cap, backdrop=(52, 56, 66, 255),
             max_w=1800, tab=None):
        path = ci_path(data, fname)
        bank = (popdata.TabSpriteBank(path, rec=tab) if tab
                else popdata.SpriteBank(path))
        pairs = bank_images(bank, pal)
        c = bank_sheets(g, S, label, folder, folder, pairs, scale, per,
                        doc_cap, label, max_w=max_w, backdrop=backdrop)
        g.log("%s: %d sprites, %d sheets" % (fname, len(bank), c))
        return bank

    psfb("POINT0-0.DAT", "POINT0-0 - cursors, spell and building icons (pal0-0)",
         "point0-0", pal0, 3, 120,
         "POINT0-0.DAT cursors, gold spell icons, teal building icons")
    psfb("hfx0-0.dat", "hfx0-0 - effects + HUD (pal0-0; blast frames hold AL0 row codes so look odd)",
         "hfx0-0", pal0, 2, 150,
         "hfx0-0.dat spell glyphs, captioned plates, blast frames "
         "(frames are AL0 row indices, not colours)")
    psfb("HFX20-0.DAT", "HFX20-0 - second effect bank (pal0-0)", "hfx20-0",
         pal0, 2, 150, "HFX20-0.DAT (headerless, HFX20-0.TAB directory)", tab=6)
    # HSPR0-1: the leftover bank, grouped by what the doc says is in it.
    bank01 = popdata.TabSpriteBank(ci_path(data, "HSPR0-1.DAT"), rec=16)
    pairs = bank_images(bank01, pal0)
    groups = [("walkers", 0, 81, "burning/hatted walkers x4 sets"),
              ("flags", 81, 89, "8 flags"),
              ("demon_band", 89, 169, "the demon rock band (2 guitarists, a singer)"),
              ("props", 169, 200, "ring-on-pole, arrow, floating island, buffalo, rings, props")]
    for name, a, b, cap in groups:
        sub = [(i, im) for i, im in pairs if a <= i < b]
        bank_sheets(g, S, "HSPR0-1 - leftover bank (pal0-0)", "hspr0-1",
                    name, sub, 3, 100, "HSPR0-1.DAT " + cap,
                    "HSPR0-1 " + name)
    g.log("HSPR0-1: %d sprites" % len(bank01))
    plp = _pal(game, "plspl0-0.dat")
    psfb("plspanel.spr", "plspanel - gold panel chrome (plspl0-0)", "plspanel",
         plp, 1, 40, "plspanel.spr panel chrome", max_w=1500)
    psfb("plsspace.spr", "plsspace - starfields, nebula, glow blobs (plspl0-0)",
         "plsspace", plp, 1, 40, "plsspace.spr starfields and glows",
         max_w=1500, backdrop=(0, 0, 0, 255))


# --- animation GIFs -----------------------------------------------------------------

BG = (40, 44, 54)
UNITS = ["wild", "brave", "warrior", "religious", "spy", "super", "shaman"]
# selector -> {layer_class: layer_id} kit (docs/formats/unit-anim.md, table of
# the selector record's +5/+6); 13 draws common elements only.
KIT = {13: None, 14: {}, 15: {2: 4}, 16: {3: 2}, 17: {2: 6}, 18: {2: 2},
       19: {}, 22: {2: 6}}
SCALE = 3


class Anim:
    def __init__(self, gd):
        self.doc = json.load(open(os.path.join(gd, "animations.json")))
        self.atlas = Image.open(os.path.join(gd, "sprites.png")).convert("RGBA")
        man = json.load(open(os.path.join(gd, "sprites.json")))
        self.rects = {int(k): v for k, v in man["rects"].items()}
        self._cache = {}

    def sprite(self, sid, fh, fv, half):
        key = (sid, fh, fv, half)
        im = self._cache.get(key)
        if im is None:
            x, y, w, h = self.rects[sid]
            im = self.atlas.crop((x, y, x + w, y + h))
            if fh:
                im = im.transpose(Image.FLIP_LEFT_RIGHT)
            if fv:
                im = im.transpose(Image.FLIP_TOP_BOTTOM)
            if half:
                a = im.getchannel("A").point(lambda v: v // 2)
                im.putalpha(a)
            self._cache[key] = im
        return im

    def elements(self, bank, d, frame, layers):
        dd = self.doc["banks"][bank][d]
        frames = dd["frames"]
        if not frames:
            return [], 0
        els = frames[frame % len(frames)]
        flip = dd.get("flip", False)
        out = []
        for sid, x, y, flags, cls, lid in els:
            if cls != 0 and layers.get(cls, -1) != lid:
                continue
            w = self.rects[sid][2]
            if flip:
                x = -(x + w)
            fh = flip != bool(flags & 1)
            out.append((self.sprite(sid, fh, bool(flags & 2), bool(flags & 4)),
                        x, y))
        return out, len(frames)

    def nframes(self, bank, d):
        return len(self.doc["banks"][bank][d]["frames"])

    def bbox(self, bank, layers_by_tribe):
        """Union box (l, t, r, b) over every frame/direction/layer set."""
        l = t = 10 ** 6
        r = b = -10 ** 6
        for layers in layers_by_tribe:
            for d in range(8):
                for f in range(max(1, self.nframes(bank, d))):
                    els, _n = self.elements(bank, d, f, layers)
                    for im, x, y in els:
                        l = min(l, x); t = min(t, y)
                        r = max(r, x + im.size[0]); b = max(b, y + im.size[1])
        if l > r:
            return (-8, -8, 8, 8)
        return (l - 2, t - 2, r + 2, b + 2)

    def render(self, bank, d, frame, layers, box):
        l, t, r, b = box
        im = Image.new("RGBA", (r - l, b - t), BG + (255,))
        for sprite, x, y in self.elements(bank, d, frame, layers)[0]:
            im.alpha_composite(sprite, (x - l, y - t))
        return im


def _grid_frames(anim, bank, rows, box, label_prefix=""):
    """rows: [(row_label, layers, bank_for_row)] -> list of PIL frames: a grid
    with one row per entry and eight direction columns (or 4x2 for one row)."""
    cw, ch = (box[2] - box[0]) * SCALE, (box[3] - box[1]) * SCALE
    single = len(rows) == 1
    cols = 4 if single else 8
    nrows = 2 if single else len(rows)
    nfr = 1
    for lab, layers, bk in rows:
        for d in range(8):
            nfr = max(nfr, anim.nframes(bk, d))
    # directions with different frame counts: run the max, wrap the others.
    frames = []
    for f in range(nfr):
        canvas = Image.new("RGB", (cols * cw, nrows * ch), BG)
        dr = ImageDraw.Draw(canvas)
        for ri, (lab, layers, bk) in enumerate(rows):
            for d in range(8):
                cell = anim.render(bk, d, f, layers, box)
                cell = cell.resize((cw, ch), Image.NEAREST).convert("RGB")
                if single:
                    cx, cy = d % 4, d // 4
                else:
                    cx, cy = d, ri
                canvas.paste(cell, (cx * cw, cy * ch))
                draw_label(dr, (cx * cw + 3, cy * ch + 2),
                           ("d%d" % d) if single or ri == 0 else "", 10)
        if not single:
            for ri, (lab, layers, bk) in enumerate(rows):
                draw_label(dr, (3, ri * ch + ch - 14), lab, 10)
        frames.append(canvas)
    return frames


def _save_gif(frames, path, ms):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    pf = [f.quantize(256, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
          for f in frames]
    pf[0].save(path, save_all=True, append_images=pf[1:], duration=ms, loop=0,
               disposal=1, optimize=False)


def layers_for(selector, tribe, shaman):
    if shaman:
        return {}
    kit = KIT.get(selector)
    if kit is None:
        return {}
    d = {1: 2 * tribe}
    d.update(kit)
    return d


def safe(s):
    return "".join(c if c.isalnum() or c in "-_" else "_" for c in s)


def build_units(g, game):
    U = "units"
    g.section(U, "Unit animations (GIF)",
              "Every person animation from the decoded VSTART/VFRA/VELE "
              "tables, composed exactly as the port draws them: eight "
              "compass directions per GIF (d0 faces the viewer, turning "
              "anticlockwise; 5-7 are the stored mirrors), blue tribe unless "
              "noted. Playback is a flat 10 fps with (step+1) turns per frame "
              "- illustrative, not the engine clock. 'units/' follows the "
              "engine's action table (unit type x action -> animation id -> "
              "bank + profession kit); 'banks/' holds the banks no person "
              "action reaches (animals, vehicles, effects people).",
              ["docs/formats/unit-anim.md", "docs/formats/tribe-colours.md"])
    A = Anim(g.gd)
    doc = A.doc
    anims = doc["anims"]
    sels = doc["selectors"]
    rows = doc["actions"]["rows"]
    labels = doc["actions"]["row_labels"]
    cols = doc["actions"]["columns"]
    used_banks = set()
    done = {}
    n = 0

    def step_ms(sel):
        st = sels.get(str(sel), {}).get("step", 0)
        return 100 * (st + 1)

    for ci, unit in enumerate(UNITS):
        shaman = unit == "shaman"
        for ri, lab in enumerate(labels):
            aid = rows[ri][ci]
            if aid is None:
                continue
            info = anims[str(aid)]
            bank, sel = info["bank"], info["selector"]
            used_banks.add(bank)
            if shaman:
                used_banks.update(range(bank, bank + 4))
            layers = layers_for(sel, 0, shaman)
            key = (bank, sel, shaman)
            box = A.bbox(bank, [layers])
            frames = _grid_frames(A, bank, [(unit, layers, bank)], box)
            name = "%s/%s/%02d_%s__%s.gif" % (U, unit, ri, lab,
                                              info["name"].replace("S_ANIM_", ""))
            _save_gif(frames, g.p(name), step_ms(sel))
            g.add(U, "units/" + unit, name,
                  "%s - %s (anim %d %s, bank %d, selector %d, %d frames)" % (
                      unit, lab, aid, info["name"], bank, sel, len(frames)))
            n += 1
            # four-tribe comparison for the two everyday actions
            if lab in ("stand", "move") and unit != "wild":
                trows = []
                for t in range(4):
                    bk = bank + t if shaman else bank
                    trows.append(("tribe %d %s" % (t, ["blue", "red", "yellow", "green"][t]),
                                  layers_for(sel, t, shaman), bk))
                tbox = A.bbox(bank, [r[1] for r in trows]) if not shaman else \
                    _union([A.bbox(r[2], [r[1]]) for r in trows])
                tf = _grid_frames(A, bank, trows, tbox)
                tname = "%s/%s/tribes_%02d_%s.gif" % (U, unit, ri, lab)
                _save_gif(tf, g.p(tname), step_ms(sel))
                g.add(U, "units/" + unit, tname,
                      "%s - %s in all four tribe colours (rows blue, red, yellow, green)" % (unit, lab))
                n += 1
    g.log("unit GIFs (action table): %d" % n)

    # banks no person action reaches
    bn = doc["bank_names"]
    var_of = doc["bank_variant_of"]
    m = 0
    for b in range(len(doc["banks"])):
        if b in used_banks:
            continue
        names = bn.get(str(b), [])
        base = var_of.get(str(b))
        nm = "+".join(x.replace("S_ANIM_", "") for x in names[:2]) or (
            "tribe_variant_of_%d" % base if base is not None else "unnamed")
        # animals/vehicles: kit-less; the shared person body banks get the
        # blue brave look so the figure reads.
        layers = {1: 0}
        box = A.bbox(b, [layers])
        fr = _grid_frames(A, b, [("bank %d" % b, layers, b)], box)
        name = "%s/banks/bank%02d_%s.gif" % (U, b, safe(nm)[:60])
        _save_gif(fr, g.p(name), 100)
        g.add(U, "banks (not reached by the person action table)", name,
              "bank %d: %s (%d frames)" % (b, ", ".join(names) or "no S_ANIM name", len(fr)))
        m += 1
    g.log("bank GIFs (leftover banks): %d" % m)


def _union(boxes):
    return (min(b[0] for b in boxes), min(b[1] for b in boxes),
            max(b[2] for b in boxes), max(b[3] for b in boxes))
