#!/usr/bin/env python3
"""Convert the gold panel chrome from the planet-select screen.

    tools/convert_panel.py <extracted-game-dir> [out-dir]

data/plspanel.spr and data/plsspace.spr are 'PSFB' banks — same header and same
row-RLE as HSPR — but their sprites are up to 638 px wide, which needs the
GENERALISED row grammar (chained skips). The old decoder handles 9 of 29
plspanel sprites and 0 of 14 plsspace sprites; popdata.decode_psfb_rows fixes
this. See docs/formats/panel-ui.md.

Writes into gamedata/panel/:
  panel/*.png       29 plspanel sprites, named by role where known
  nineslice.json    the sixteen 16x16 gold tiles, ready to drive a
                    NinePatchRect / StyleBoxTexture at any panel size
  space/*.png       14 plsspace sprites (starfields, nebula, glow blobs)
  planets/plstxNNN.png  the 25 512x512 world-surface maps, each through its
                    level's theme palette (FUN_00421320)
  plsdata.json      the solar system (deciphered data/plsdata.dat)
  plssphr.json      the planet mesh (deciphered data/plssphr.dat)
  sheet_panel.png   contact sheet — LOOK at this before trusting the output

CAVEAT worth repeating: this is the chrome of the BETWEEN-LEVELS PLANET SELECT
screen, not the in-game side panel. Same Bullfrog gold/bronze visual language,
so it will look right, but it is not a pixel-exact in-game side panel.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import SpriteBank, load_palette, write_png  # noqa: E402

# plspanel.spr contents, established by rendering every sprite and looking.
# The studs come in (gold, blue) PAIRS per size — the level bar draws
# `kind 2 -> 1, kind 1 -> 3, kind 0 -> 5`, +1 for a completed level (popTB
# FUN_00419e50, 2026-10-14). The first names here were read off the sheet as
# three golds then three blues, which put a blue stud under a gold name.
PANEL_NAMES = {
    0: "bar_638x61",        # riveted bronze bar, ~full 640 screen width
    1: "stud_gold_lg", 2: "stud_blue_lg", 3: "stud_gold_md",
    4: "stud_blue_md", 5: "stud_gold_sm", 6: "stud_blue_sm",
    7: "glow_lg", 8: "glow_md", 9: "glow_sm",
    10: "button_lit", 11: "button_unlit",   # 37x37 gold, shell/eye glyph
    12: "cursor",                           # 26x27 gold arrow
}
# 13..28 are the sixteen 16x16 nine-slice tiles.
NINESLICE_FIRST, NINESLICE_COUNT = 13, 16


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    args = [a for a in sys.argv[2:] if not a.startswith("--")]
    want_planets = "--planets" in sys.argv
    out = args[0] if args else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    dest = os.path.join(os.path.abspath(out), "panel")
    os.makedirs(dest, exist_ok=True)
    data = os.path.join(game, "data")

    pal_path = os.path.join(data, "plspl0-0.dat")
    if not os.path.exists(pal_path):
        print("ERROR: %s not found" % pal_path, file=sys.stderr)
        return 1
    # All 36 plspl0-* files are identical across the UI-chrome colour region,
    # so any of them renders the panel and space banks correctly.
    pal = load_palette(pal_path)

    manifest = {"palette": "data/plspl0-0.dat", "panel": {}, "space": {},
                "nineslice": {}}

    panel_sprites = _bank(os.path.join(data, "plspanel.spr"), pal,
                          os.path.join(dest, "panel"), PANEL_NAMES, manifest["panel"])
    _bank(os.path.join(data, "plsspace.spr"), pal,
          os.path.join(dest, "space"), {}, manifest["space"], prefix="space")

    # The planet-select TOOLTIP box (popTB FUN_0041a4a0 / D3D 0x47ea90): 4x4
    # tiles 19..27 of the front end's fenew/feboxes.spr (bank [0x96cf94],
    # loaded from 0x5a7e74 at 0x4dec29), drawn 1:1 through the screen's own
    # plspl0 palette. docs/formats/panel-ui.md "The tooltips".
    manifest["feboxes"] = {}
    fe = os.path.join(data, "fenew")
    boxes = None
    if os.path.isdir(fe):
        for name in os.listdir(fe):
            if name.lower() == "feboxes.spr":
                boxes = os.path.join(fe, name)
    if boxes is not None:
        _bank(boxes, pal, os.path.join(dest, "feboxes"), {}, manifest["feboxes"],
              prefix="box")

    for n in range(NINESLICE_COUNT):
        idx = NINESLICE_FIRST + n
        if idx in manifest["panel"]:
            manifest["nineslice"][str(n)] = manifest["panel"][idx]["file"]
    manifest["nineslice_note"] = (
        "Sixteen 16x16 gold tiles: rounded corners with a specular top edge, "
        "plain edge pieces and flat fills. Roles were read off the rendered "
        "sheet by eye, so verify against sheet_panel.png before wiring a "
        "specific tile to a specific NinePatch region.")

    manifest["star_ramp"] = _star_ramp(data)

    # The 25 world maps are part of every run now (the planet-select screen
    # reads them); --planets is accepted for compatibility.
    del want_planets
    manifest["planets"] = _planets(data, dest, game)

    sysd = _plsdata(data)
    if sysd is not None:
        with open(os.path.join(dest, "plsdata.json"), "w") as f:
            json.dump(sysd, f, indent=1)
        print("plsdata.json: %d bodies" % len(sysd["bodies"]))
    sh = _shades(data)
    if sh is not None:
        with open(os.path.join(dest, "planet_shades.json"), "w") as f:
            json.dump(sh, f)
    sph = _plssphr(data)
    if sph is not None:
        with open(os.path.join(dest, "plssphr.json"), "w") as f:
            json.dump(sph, f)
        print("plssphr.json: %d vertices, %d faces"
              % (len(sph["vertices"]), len(sph["faces"])))

    with open(os.path.join(dest, "panel.json"), "w") as f:
        json.dump(manifest, f, indent=1)

    _sheet(dest, panel_sprites)
    print("panel.json: %d panel + %d space sprites, %d nine-slice tiles"
          % (len(manifest["panel"]), len(manifest["space"]),
             len(manifest["nineslice"])))
    return 0


def _star_ramp(data, worlds=None):
    """The IN-GAME overview's EIGHT star brightnesses, per theme (REBUILT
    2026-10-21 from the right tables; DECODED, docs/engine/globe-renderer.md §6).

    `FUN_004d4930 @0x4d4930` is the starfield drawer. Before its 1000-star loop
    it gathers an eight-byte ramp:

        puVar4 = &DAT_00958f78 + shade;    // shade = byte [0x00884c95]
        for (i = 0; i < 8; i++) { ramp[i] = *puVar4; puVar4 += 0x400; }

    and each star writes `ramp[(rng >> 7) & 7]`.

    Both ends of that are named elsewhere in the engine:

      * `0x00884c95` is slot 9 of the fourteen colours `FUN_00450fc0 @0x450fc0`
        resolves against the live palette once per load; slot 9 asks for
        RGB(0xaa, 0xaa, 0xaa).
      * `0x00958f78` is `0x00957078 + 0x1f00`, and `0x00957078` is the live
        64x256 FADE table. 0x1f00 = row 31, and the 0x400 stride is FOUR ROWS,
        so the eight steps are rows 31, 35, 39, 43, 47, 51, 55, 59 of that
        table applied to the one base colour.

    WHICH TABLE: the previous version of this function used `plsft0` +
    `plspl0`. That is the PLANET-SELECT screen's table, and that screen never
    calls `0x4d4930`. Where the drawer runs (the in-game overview,
    `FUN_00427d10`) `0x957078` holds `fade0-<theme>` (`FUN_0044ff20` loads it
    there) and the palette is `pal0-<theme>` — so the ramp is per THEME, from
    those two files. Row 32 of fade0 is the identity (checked below), which
    pins the base offset exactly.
    """
    import glob
    out = {}
    if worlds is None:
        worlds = sorted(os.path.basename(p)[5] for p in glob.glob(
            os.path.join(data, "pal0-?.dat")))
    for w in worlds:
        pal_p = os.path.join(data, "pal0-%s.dat" % w)
        ft_p = os.path.join(data, "fade0-%s.dat" % w)
        if not (os.path.exists(pal_p) and os.path.exists(ft_p)):
            continue
        pal = load_palette(pal_p)
        ft = open(ft_p, "rb").read()
        if len(ft) < 64 * 256:
            continue
        assert all(ft[32 * 256 + i] == i for i in range(256)), \
            "fade0-%s row 32 is not the identity" % w
        base = min(range(len(pal)), key=lambda i: sum(
            (int(pal[i][c]) - 0xaa) ** 2 for c in range(3)))
        steps = []
        for k in range(8):
            entry = ft[(31 + 4 * k) * 256 + base]
            steps.append([int(v) for v in pal[entry]])
        out[w] = {"base_index": base, "base_rgb": [int(v) for v in pal[base]],
                  "rows": [31 + 4 * k for k in range(8)], "rgb": steps,
                  "source": "fade0-%s.dat + pal0-%s.dat" % (w, w)}
    print("star_ramp: %d theme(s) from fade0/pal0, theme 0 = %s"
          % (len(out), out.get("0", {}).get("rgb")))
    return out


def _bank(path, pal, dest, names, into, prefix="icon"):
    if not os.path.exists(path):
        print("skip %s: not found" % path)
        return []
    os.makedirs(dest, exist_ok=True)
    bank = SpriteBank(path)
    got, fail = [], 0
    for i in range(len(bank)):
        try:
            w, h, rgba = bank.to_rgba(i, pal)
        except ValueError as e:
            fail += 1
            print("  sprite %d failed: %s" % (i, e), file=sys.stderr)
            continue
        if not (w and h):
            continue
        base = names.get(i, "%s_%02d" % (prefix, i))
        fn = "%s.png" % base
        write_png(os.path.join(dest, fn), w, h, rgba)
        into[i] = {"file": os.path.basename(dest) + "/" + fn,   # a res:// path: "/" on every OS
                   "size": [w, h]}
        got.append((i, w, h, rgba))
    print("%-14s %d/%d sprites decoded%s"
          % (os.path.basename(path), len(got), len(bank),
             ", %d FAILED" % fail if fail else ""))
    return got


def _deblock(raw):
    """plstx###.dat: 512x512 stored as FOUR 256x256 quadrant blocks in
    row-major order (TL, TR, BL, BR). Rendering linearly at any width leaves
    visible block seams; de-blocking removes them entirely. Column-major block
    order leaves four obvious seams, so the ordering is pinned by comparison."""
    S, B = 512, 256
    px = bytearray(S * S)
    for blk in range(4):
        bx, by = (blk % 2) * B, (blk // 2) * B
        for y in range(B):
            src = blk * B * B + y * B
            dst = (by + y) * S + bx
            px[dst:dst + B] = raw[src:src + B]
    return px


def _pick_palette(px, pal_paths, stride=97):
    """Choose the palette that makes horizontally adjacent indices map to
    nearby colours. Each plstx uses its OWN plspl0-*, and a correct de-block
    under the wrong palette still renders as noise, so palette and layout have
    to be solved together. Correct palette typically scores ~2x the runner-up.
    """
    best = None
    for p in pal_paths:
        pal = load_palette(p)
        tot = n = 0
        for i in range(0, len(px) - 1, stride):
            if (i + 1) % 512 == 0:
                continue
            a, b = pal[px[i]], pal[px[i + 1]]
            tot += abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2])
            n += 1
        s = tot / max(1, n)
        if best is None or s < best[0]:
            best = (s, p, pal)
    return best


def _level_theme(game, n):
    """The level's theme byte: popTB FUN_0040cc10 reads LEVELS\\LEVL2%03d.HDR
    and hands back byte +0x60 (96), and FUN_00421320 turns it into the
    planet's palette letter — `theme < 10 ? '0' + theme : 'W' + theme`
    (so 10 -> 'a') — for plspl0-?, plsft0-? and plscv0-?. None when the
    header is missing."""
    for d in ("levels", "LEVELS", "Levels"):
        for name in ("levl2%03d.hdr" % n, "LEVL2%03d.HDR" % n):
            p = os.path.join(game, d, name)
            if os.path.exists(p):
                h = open(p, "rb").read()
                return h[96] if len(h) > 96 else None
    return None


def _theme_letter(t):
    return chr(ord("0") + t) if t < 10 else chr(0x57 + t)


def _planets(data, dest, game=None):
    import glob
    pdest = os.path.join(dest, "planets")
    os.makedirs(pdest, exist_ok=True)
    pal_paths = sorted(glob.glob(os.path.join(data, "plspl0-*.dat")))
    written = []
    for n in range(1, 26):
        src = os.path.join(data, "plstx%03d.dat" % n)
        if not os.path.exists(src) or not pal_paths:
            continue
        px = _deblock(open(src, "rb").read())
        # The engine's palette for this planet is its LEVEL's theme
        # (FUN_00421320). The smoothness pick stays as a fallback and as a
        # cross-check printed beside the decoded choice.
        score, pick_path, pal = _pick_palette(px, pal_paths)
        pal_path = pick_path
        theme = _level_theme(game, n) if game else None
        if theme is not None:
            tp = os.path.join(data, "plspl0-%s.dat" % _theme_letter(theme))
            if os.path.exists(tp):
                pal_path = tp
                pal = load_palette(tp)
        S = 512
        buf = bytearray(S * S * 4)
        for k in range(S * S):
            r, g, b = pal[px[k]]
            buf[k * 4:k * 4 + 4] = bytes((r, g, b, 255))
        fn = "plstx%03d.png" % n
        write_png(os.path.join(pdest, fn), S, S, buf)
        # The raw PALETTE INDEX per texel (red channel), for the globe shader:
        # the engine shades `PLSFT[row][index]` (globe-renderer.md §3/§4), and
        # snapping an RGB back to an index would be ambiguous.
        ibuf = bytearray(S * S * 4)
        for k in range(S * S):
            ibuf[k * 4:k * 4 + 4] = bytes((px[k], px[k], px[k], 255))
        ifn = "plstx%03d_idx.png" % n
        write_png(os.path.join(pdest, ifn), S, S, ibuf)
        written.append({"file": "planets/" + fn, "level": n,
                        "index_file": "planets/" + ifn,
                        "fade_file": "planets/plsft_%s.png" % (
                            _theme_letter(theme) if theme is not None else "0"),
                        "theme": theme,
                        "palette": os.path.basename(pal_path),
                        "smoothest": os.path.basename(pick_path),
                        "smoothness": round(score, 2)})
        print("  plstx%03d -> %-14s (theme %s; smoothest %s, %.1f)"
              % (n, os.path.basename(pal_path), theme,
                 os.path.basename(pick_path), score))
    print("planets: %d 512x512 world maps, de-blocked, palette = level theme"
          % len(written))
    # plsft0-<theme> resolved through plspl0-<theme>: (index, row) -> RGB, the
    # table the planet screen's globe shades through (256 x 64).
    letters = sorted({os.path.basename(w["fade_file"])[6] for w in written})
    for L in letters:
        fp = os.path.join(data, "plsft0-%s.dat" % L)
        pp = os.path.join(data, "plspl0-%s.dat" % L)
        if not (os.path.exists(fp) and os.path.exists(pp)):
            continue
        ft = open(fp, "rb").read()
        pal = load_palette(pp)
        fb = bytearray(256 * 64 * 4)
        for row in range(64):
            for i in range(256):
                r, g, b = pal[ft[row * 256 + i]]
                o = (row * 256 + i) * 4
                fb[o:o + 4] = bytes((r, g, b, 255))
        write_png(os.path.join(pdest, "plsft_%s.png" % L), 256, 64, fb)
        # The screen's own 8-bit frame, for the software orbit brush
        # (ui/PlanetSelect.gd _ring_raster_prims): the theme's palette
        # (plspl_<L>.png, 256 x 1) and the brush's three ramps whole
        # (plscv_<L>.png, 256 x 96, R = G = B = plscv[(32*ramp + lvl)*256 + pix]
        # at row 32*ramp + lvl, column pix), so a ring compounds over whatever
        # index is under it (a star, a sprite, a body), not only over black.
        cp = os.path.join(data, "plscv0-%s.dat" % L)
        if os.path.exists(cp):
            cv = open(cp, "rb").read()
            if len(cv) != 3 * 32 * 256:
                raise SystemExit("%s: unexpected size %d" % (cp, len(cv)))
            cb = bytearray(256 * 96 * 4)
            for k in range(256 * 96):
                cb[k * 4:k * 4 + 4] = bytes((cv[k], cv[k], cv[k], 255))
            write_png(os.path.join(pdest, "plscv_%s.png" % L), 256, 96, cb)
        pb = bytearray(256 * 4)
        for i in range(256):
            pb[i * 4:i * 4 + 4] = bytes(tuple(pal[i]) + (255,))
        write_png(os.path.join(pdest, "plspl_%s.png" % L), 256, 1, pb)
    return written


def _decipher(raw):
    """popTB FUN_0041f960(buf, len, 0): byte i -> ~(b ^ (1 << ((i - 3) & 7))).
    plsdata.dat and plssphr.dat are both TEXT behind it."""
    return bytes((~(b ^ (1 << ((i - 3) & 7)))) & 0xff for i, b in enumerate(raw))


def _plsdata(data):
    """data/plsdata.dat, deciphered: the SOLAR SYSTEM the planet-select screen
    draws. FUN_004202f0 sscanf()s every line not starting '#' as
    "%d %f %d %f %f %f %d" — index, planet radius, parent index (-1 = none),
    orbit radius, start angle (degrees), angular velocity, LEVEL. The angle
    advances `velocity * dt * 10` degrees a second (FUN_00421140)."""
    p = os.path.join(data, "plsdata.dat")
    if not os.path.exists(p):
        return None
    text = _decipher(open(p, "rb").read()).decode("latin-1")
    bodies = []
    for line in text.splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        f = line.split()
        bodies.append({"index": int(f[0]), "radius": float(f[1]),
                       "parent": int(f[2]), "orbit": float(f[3]),
                       "angle": float(f[4]), "velocity": float(f[5]),
                       "level": int(f[6])})
    return {"source": "data/plsdata.dat via FUN_0041f960 (decipher) and "
            "FUN_004202f0 (sscanf \"%d %f %d %f %f %f %d\")",
            "bodies": bodies}


# popTB 0x59abd0: the orbit brush, 5x5 ints, row-major.
_KERNEL = [
    [7, 10, 11, 10, 7],
    [10, 14, 16, 14, 10],
    [11, 18, 256, 18, 11],
    [10, 14, 16, 14, 10],
    [7, 10, 11, 10, 7],
]


def _shades(data):
    """The planet-select screen's colours, which are TABLE LOOKUPS in its 8-bit
    frame (popTB FUN_004102b0 and the routines it calls), resolved here to RGB
    so the screen can be drawn without the palettes at runtime:

      ring_brush   the orbit brush's lookup closure (FUN_004b9a80): the palette
                   indices a ring pixel can hold starting from black, their
                   RGB, and plscv[ramp][lvl] as positions in that list
                   (lookup[ramp][lvl][j]; lvl 0 is never used).
      ring_ramps   the orbit brush (FUN_004b9a80): every pixel under the 5x5
                   kernel 0x59abd0 becomes plscv[(32*ramp + level) * 256 + pix]
                   with level = kernel - (z >> 6), clamped to 31 — ramp 0 for a
                   ring with nothing played on it, 1 for one holding an earlier
                   level, 2 for the selected level's (0x420e2b). Resolved over
                   the BLACK of space (index 0), the only background a ring is
                   drawn over almost everywhere.
      star_ramp    the 1000 dots (FUN_004102b0 case 1): palette index 0x72
                   through plsft row 63 - clamp((z >> 6) - 0x53, 0, 63).
      noise_rgb    per level: the mean colour of the 32x32 plsnoise block
                   starting at rows 0..5 (data/plsnoise.dat, 32 bytes a row,
                   read raw to 0x5c4ff8) through that level's palette — the
                   texture a body is rasterised with (row 0 for a later level,
                   1 for an earlier one, a random 2..5 for the selected and
                   the sun; FUN_004102b0 case 3).
    All three come out identical across the 36 theme files in the region they
    use (checked here and stated in the output)."""
    import glob
    out = {}
    pals = sorted(glob.glob(os.path.join(data, "plspl0-*.dat")))
    if not pals:
        return None
    ramps_all, stars_all = [], []
    for pal_p in pals:
        letter = os.path.basename(pal_p)[7]
        cv_p = os.path.join(data, "plscv0-%s.dat" % letter)
        ft_p = os.path.join(data, "plsft0-%s.dat" % letter)
        if not (os.path.exists(cv_p) and os.path.exists(ft_p)):
            continue
        pal = load_palette(pal_p)
        cv = open(cv_p, "rb").read()
        ft = open(ft_p, "rb").read()
        ramps = [[list(pal[cv[(32 * k + lvl) * 256 + 0]]) for lvl in range(32)]
                 for k in range(3)]
        stars = [list(pal[ft[r * 256 + 0x72]]) for r in range(64)]
        # THE BRUSH'S LOOKUP CLOSURE: FUN_004b9a80 rewrites a pixel as
        # plscv[(32*ramp + lvl)*256 + pix] for lvl 1..31, once per kernel
        # entry that covers it, so starting from the black of space (index
        # 0) a ring pixel can only ever hold an index reachable from 0 under
        # those 93 lookups. Export exactly that: the indices, their RGB, and
        # each lookup as a position in the list, so ui/RingBrush.gd can run
        # the engine's compounding byte for byte (39 indices in every theme).
        reach = [0]
        seen = {0}
        i = 0
        while i < len(reach):
            p0 = reach[i]
            i += 1
            for k in range(3):
                for lvl in range(1, 32):
                    q = cv[(32 * k + lvl) * 256 + p0]
                    if q not in seen:
                        seen.add(q)
                        reach.append(q)
        pos = {v: j for j, v in enumerate(reach)}
        brush = {
            "index": reach,
            "rgb": [list(pal[v]) for v in reach],
            "lookup": [[[pos[cv[(32 * k + lvl) * 256 + v]] for v in reach]
                        for lvl in range(32)] for k in range(3)],
        }
        ramps_all.append((ramps, brush))
        stars_all.append(stars)
    out["ring_ramps"] = ramps_all[0][0]
    out["ring_brush"] = ramps_all[0][1]
    out["star_ramp"] = stars_all[0]
    out["themes_agree"] = all(r == ramps_all[0] for r in ramps_all) \
        and all(s == stars_all[0] for s in stars_all)
    noise_p = os.path.join(data, "plsnoise.dat")
    if os.path.exists(noise_p):
        noise = open(noise_p, "rb").read()
        per = {}
        for n in range(1, 26):
            src = os.path.join(data, "plspl0-%s.dat" % _theme_letter(
                _level_theme(os.path.dirname(data), n) or 0))
            pal = load_palette(src)
            rows = []
            for row in range(6):
                # A 32x32 block from this row (the triangle's UVs span
                # 0..31 both ways, FUN_004102b0 case 3).
                strip = noise[row * 32:(row + 32) * 32]
                rows.append([round(sum(pal[i][c] for i in strip) / len(strip))
                             for c in range(3)])
            per[str(n)] = rows
        out["noise_rgb"] = per
    print("shades: ring ramp ends %s / %s / %s; themes agree: %s"
          % (out["ring_ramps"][0][31], out["ring_ramps"][1][31],
             out["ring_ramps"][2][31], out["themes_agree"]))
    return out


def _plssphr(data):
    """data/plssphr.dat, deciphered: a 3D Studio ASCII export of "GeoSphere01"
    (Tri-mesh, 162 vertices, 320 faces) — the unit sphere every planet is
    drawn with (FUN_00410870: "Vertex %d: X:%f Y:%f Z:%f", "Face %d: A:%d
    B:%d C:%d ..."; the engine stores faces as A, C, B)."""
    import re
    p = os.path.join(data, "plssphr.dat")
    if not os.path.exists(p):
        return None
    text = _decipher(open(p, "rb").read()).decode("latin-1")
    verts, faces = [], []
    for m in re.finditer(r"Vertex (\d+):\s*X:\s*(\S+)\s*Y:\s*(\S+)\s*Z:\s*(\S+)", text):
        verts.append([float(m.group(2)), float(m.group(3)), float(m.group(4))])
    for m in re.finditer(r"Face (\d+):\s*A:(\d+) B:(\d+) C:(\d+)", text):
        faces.append([int(m.group(2)), int(m.group(3)), int(m.group(4))])
    return {"source": "data/plssphr.dat via FUN_0041f960 and FUN_00410870",
            "name": "GeoSphere01", "vertices": verts, "faces": faces}


def _sheet(dest, sprites, cols=6, cell=72, scale=3):
    """Icons at 3x on mid-grey, big sprites skipped — enough to see whether the
    gold chrome decoded or whether it is noise."""
    small = [(i, w, h, r) for i, w, h, r in sprites if w <= cell // scale + 8
             and h <= cell // scale + 8]
    if not small:
        return
    rows = (len(small) + cols - 1) // cols
    W, Hh = cols * cell, rows * cell
    buf = bytearray(W * Hh * 4)
    for i in range(W * Hh):
        buf[i * 4:i * 4 + 4] = bytes((60, 60, 68, 255))
    for n, (_, w, h, rgba) in enumerate(small):
        ox = (n % cols) * cell + max(0, (cell - w * scale) // 2)
        oy = (n // cols) * cell + max(0, (cell - h * scale) // 2)
        for y in range(h):
            for x in range(w):
                s = (y * w + x) * 4
                if rgba[s + 3] == 0:
                    continue
                for dy in range(scale):
                    py = oy + y * scale + dy
                    if py >= Hh:
                        continue
                    for dx in range(scale):
                        px = ox + x * scale + dx
                        if px >= W:
                            continue
                        d = (py * W + px) * 4
                        buf[d:d + 4] = rgba[s:s + 4]
    p = os.path.join(dest, "sheet_panel.png")
    write_png(p, W, Hh, buf)
    print("preview: %s (%d icons at %dx)" % (p, len(small), scale))


if __name__ == "__main__":
    sys.exit(main())
