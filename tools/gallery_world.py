"""Gallery: terrain, sky, UI and leftover-file sheets, plus audio.

Mostly assembled from the converted PNGs in gamedata/ (each is already a
validated decode); the leftovers are decoded straight from the extracted game
with tools/popdata.py because no converter keeps their sheets.
"""
import glob
import json
import os
import shutil

from PIL import Image

import popdata
from gallery_lib import ci_path, sheet, to_image, save_png

NEAR = Image.NEAREST


def _open(p):
    return Image.open(p).convert("RGBA")


def _files_sheet(g, section, group, rel, files, caption, title, scale=1,
                 max_w=1800, label=None, backdrop=(52, 56, 66, 255), fit=None):
    items = []
    for f in files:
        im = _open(f)
        if fit and max(im.size) > fit:
            r = fit / max(im.size)
            im = im.resize((max(1, int(im.size[0] * r)), max(1, int(im.size[1] * r))),
                           Image.LANCZOS)
        lab = label(f) if label else os.path.splitext(os.path.basename(f))[0]
        items.append((im, lab))
    s = sheet(items, max_w=max_w, scale=scale, title=title, backdrop=backdrop)
    g.save_sheet(section, group, rel, s, caption)


def _glob(gd, pat):
    return sorted(glob.glob(os.path.join(gd, pat)))


# --- terrain ---------------------------------------------------------------------------


def build_terrain(g):
    T = "terrain"
    gd = os.path.join(g.gd, "landscape")
    g.section(T, "Terrain",
              "Per-theme ground art: the 36 palettes, the BL320 texture page "
              "(32x32 tiles, 34 px cells with a wrapped gutter; the same page "
              "tiles the ground AND textures every 3D model), the bigf0 "
              "altitude/light colour table, fade0, cliff0 (relief half / "
              "burn half) and disp0. Theme letters are the 0-9/a-z file "
              "suffixes; only 29 themes ship terrain pages.",
              ["docs/formats/landscape.md", "docs/formats/water.md",
               "docs/rendering.md"])
    pals = _glob(gd, "palette_*.png")
    items = []
    for f in pals:
        p = _open(f)
        grid = Image.new("RGBA", (16, 16))
        grid.putdata(list(p.getdata())[:256])
        items.append((grid, os.path.basename(f)[8:-4]))
    g.save_sheet(T, "palettes", "terrain/palettes.png",
                 sheet(items, scale=6, title="pal0-<theme> palettes, 16x16, index 0 top-left; "
                       "0-127 theme terrain, 128-255 fixed UI/fire/tribe colours",
                       max_w=1800), "All 36 theme palettes as 16x16 swatch grids")
    tp = _glob(gd, "terrain_*.png")
    _files_sheet(g, T, "texture pages", "terrain/texture_pages.png", tp,
                 "BL320 texture page of every theme with terrain art (272x1088, "
                 "8 x 32 tiles of 34 px cells)", "BL320 texture pages by theme",
                 scale=1, max_w=2000,
                 label=lambda f: os.path.basename(f)[8:-4])
    # theme 0 and G (snow, the one page with different texels) with tile numbers
    for th in ("0", "g"):
        f = os.path.join(gd, "terrain_%s.png" % th)
        if not os.path.exists(f):
            continue
        page = _open(f)
        tiles = []
        for t in range(256):
            cx, cy = t % 8, t // 8
            tiles.append((page.crop((cx * 34, cy * 34, cx * 34 + 34, cy * 34 + 34)),
                          str(t)))
        s = sheet(tiles, max_w=8 * 100, scale=2, pad=4,
                  title="BL320 theme %s - tile index under each tile" % th)
        g.save_sheet(T, "texture pages", "terrain/tiles_theme_%s.png" % th, s,
                     "BL320 theme %s with tile indices (FACS TextureIdx / ground tile numbers)" % th)
    lab = lambda f: os.path.basename(f).split("_", 1)[1][:-4]
    _files_sheet(g, T, "bigf0", "terrain/bigf0_ramps.png", _glob(gd, "bigfade_?.png"),
                 "bigf0 ground colour tables (256 x 1152: altitude rows x light "
                 "columns), every theme", "bigf0 altitude/light colour tables",
                 scale=1, max_w=2000, label=lab)
    _files_sheet(g, T, "bigf0", "terrain/bigramp_columns.png", _glob(gd, "bigramp_?.png"),
                 "The altitude ramp column of bigf0 per theme (1 x 1024, drawn 8 px wide)",
                 "bigf0 altitude ramps", scale=1, max_w=1800, label=lab)
    _files_sheet(g, T, "fade0", "terrain/fade0.png", _glob(gd, "fade_?.png"),
                 "fade0 shade ramps per theme (256 x 64)", "fade0 shade tables",
                 scale=2, max_w=1800, label=lab)
    _files_sheet(g, T, "cliff0", "terrain/cliff0.png", _glob(gd, "cliff_?.png"),
                 "cliff0: rows 0-31 local relief, 32-63 burn ramp (128 x 64) per theme",
                 "cliff0 relief / burn tables", scale=2, max_w=1800, label=lab)
    _files_sheet(g, T, "disp0", "terrain/disp0.png", _glob(gd, "disp0_?.png"),
                 "disp0 displacement/grain maps (256 x 256) per theme",
                 "disp0 grain", scale=1, max_w=1900, label=lab)
    extra = [os.path.join(gd, n) for n in ("lava_alpha.png", "marker_alpha.png",
                                           "water_disp.png")
             if os.path.exists(os.path.join(gd, n))]
    extra += _glob(gd, "preview_*.png")
    _files_sheet(g, T, "misc", "terrain/lava_marker_water.png", extra,
                 "Lava alpha (alavaa), ground-marker alpha tiles, water displacement, "
                 "and the converters' own previews", "lava / markers / watdisp",
                 scale=1, max_w=1800, fit=900)


# --- sky ----------------------------------------------------------------------------------


def build_sky(g):
    K = "sky"
    gd = os.path.join(g.gd, "backgrounds")
    g.section(K, "Sky and backdrops",
              "The 35 sky0-* cloud sheets, the DSky D3D skies (three sheets per "
              "theme: 1, 2, b), sky fade ramps, the front-end backdrops. Cloud "
              "sheets are shown with their theme ramp applied, as converted.",
              ["docs/formats/backgrounds.md", "docs/formats/sky-effects.md"])
    lab = lambda f: os.path.splitext(os.path.basename(f))[0]
    _files_sheet(g, K, "cloud sheets", "sky/cloud_sheets.png",
                 _glob(gd, "sky_?.png"), "sky0-<x> software cloud sheets",
                 "sky0 cloud sheets", scale=1, max_w=2000, label=lab, fit=256)
    _files_sheet(g, K, "cloud sheets", "sky/sky_fades.png", _glob(gd, "sky_fade_*.png"),
                 "sky fade ramps", "sky fades", scale=1, max_w=1800, label=lab, fit=256)
    _files_sheet(g, K, "D3D skies", "sky/dsky.png", _glob(gd, "dsky_*.png"),
                 "DSky0-<x>1/2/b D3D sky sheets per theme", "DSky sheets",
                 scale=1, max_w=2000, label=lab, fit=200)
    one = [os.path.join(gd, n) for n in ("clouds_tile.png", "globe_base.png", "glow.png",
                                         "level_select.png", "menu_main.png",
                                         "menu_multi.png", "menu_wall.png", "title.png")
           if os.path.exists(os.path.join(gd, n))]
    _files_sheet(g, K, "backdrops", "sky/backdrops.png", one,
                 "Cloud tile, globe base, glow, level select, menu backdrops, title",
                 "backdrops", scale=1, max_w=2000, label=lab, fit=480)


# --- UI ----------------------------------------------------------------------------------


def build_ui(g):
    U = "ui"
    gd = g.gd
    g.section(U, "UI art, icons and fonts",
              "Panel art, spell/building icons, cursors, chrome tiles, planet "
              "maps, every font strip, front-end art and the FMV stills.",
              ["docs/formats/panel-layout.md", "docs/formats/panel-ui.md",
               "docs/formats/menu-system.md", "docs/formats/media.md"])
    lab = lambda f: os.path.splitext(os.path.basename(f))[0]
    _files_sheet(g, U, "icons", "ui/icons.png", _glob(gd, "ui_icons/*.png"),
                 "Spell, building and unit icons (ui_icons/)", "icons",
                 scale=2, max_w=1800, label=lab)
    _files_sheet(g, U, "icons", "ui/chrome.png", _glob(gd, "ui_chrome/*.png"),
                 "Panel chrome tiles: buttons, markers, enemy icons (ui_chrome/)",
                 "ui chrome", scale=3, max_w=1900, label=lab)
    _files_sheet(g, U, "icons", "ui/cursors.png", _glob(gd, "cursors/*.png"),
                 "OS pointer frames", "cursors", scale=4, max_w=1500, label=lab)
    _files_sheet(g, U, "panel", "ui/panel_parts.png", _glob(gd, "panel/panel/*.png"),
                 "Panel pieces: bar, buttons, glows, ring, sun, insect, pls",
                 "panel parts", scale=1, max_w=1800, label=lab, fit=700)
    _files_sheet(g, U, "panel", "ui/planets.png", _glob(gd, "panel/planets/*.png"),
                 "Planet-select world maps (plsft/plscv/pls*)", "planets",
                 scale=1, max_w=2000, label=lab, fit=256)
    _files_sheet(g, U, "panel", "ui/space.png", _glob(gd, "panel/space/*.png"),
                 "Starfields / space (plsspace)", "space", scale=1, max_w=2000,
                 label=lab, fit=256)
    one = [os.path.join(gd, n) for n in ("ui.png", "menu_bg.png", "preview_sprites.png",
                                         "preview_animations.png")
           if os.path.exists(os.path.join(gd, n))]
    _files_sheet(g, U, "atlases", "ui/atlases.png", one,
                 "ui.png atlas (POINT0-0), BACKPIC menu backdrop, converter previews",
                 "atlases", scale=1, max_w=2200, label=lab, fit=1000)
    _files_sheet(g, U, "front end", "ui/fe_art.png", _glob(gd, "fe_art/*.png"),
                 "Front-end art (fenew): backdrops, logo, glow, pointer, sliders",
                 "front-end art", scale=1, max_w=2000, label=lab, fit=420)
    _files_sheet(g, U, "front end", "ui/fmv_stills.png", _glob(gd, "media/fmv/*.png"),
                 "FMV stills", "fmv", scale=1, max_w=2000, label=lab, fit=420)
    for sub, title in (("ui_fonts", "UI fonts (f00t*)"), ("ig_fonts", "In-game fonts"),
                       ("fe_fonts", "Front-end fonts")):
        files = [f for f in _glob(gd, sub + "/*.png") if "palette" not in f]
        items = [(_open(f), lab(f)) for f in files]
        s = sheet(items, max_w=2600, scale=2, title=title, backdrop=(40, 44, 54, 255))
        g.save_sheet(U, "fonts", "ui/%s.png" % sub, s,
                     "%s: one strip per font, glyph = char code order" % title)
    for sub in ("effects",):
        for f in _glob(gd, sub + "/sheet_*.png"):
            g.copy(U, "effects", f, "ui/effects_" + os.path.basename(f),
                   "converter sheet: " + os.path.basename(f))


# --- leftovers ----------------------------------------------------------------------------


def _mask(d, off, w, h):
    """Coverage mask of a PSFB stream (literal run = lit, whatever its byte)."""
    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    px = out.load()
    p = off
    for y in range(h):
        x = 0
        while True:
            b = d[p]; p += 1
            if b == 0:
                break
            if b >= 0x80:
                x += 256 - b
                continue
            for k in range(b):
                if x + k < w:
                    px[x + k, y] = (255, 255, 255, 255)
            p += b
            x += b
    return out


def build_leftovers(g, game):
    L = "leftovers"
    data = os.path.join(game, "data")
    g.section(L, "Leftover files",
              "Files no shipped exe opens (or that no converter keeps): the cut "
              "editor's tool buttons, the shadow masks, an earlier font cut, the "
              "loading logos, D3D-only textures and the noise frames. Each is "
              "decoded straight from the extracted game.",
              ["docs/formats/leftover-files.md", "docs/formats/hspr.md"])
    pal = popdata.load_palette(ci_path(data, "pal0-0.dat"))
    # EDIT0
    b = popdata.SpriteBank(ci_path(data, "EDIT0-0.DAT"))
    items = []
    for i in range(len(b)):
        w, h, rgba = b.to_rgba(i, pal)
        if w:
            items.append((to_image(w, h, rgba), str(i)))
    g.save_sheet(L, "editor", "leftovers/edit0_sheet.png",
                 sheet(items, scale=4, max_w=1800, title="EDIT0-0 - the cut level editor's 26x26 tool buttons",
                       backdrop=(52, 56, 66, 255)),
                 "EDIT0-0.DAT: 81 editor tool buttons (MARK/ADD/OBJ/COPY/PASTE/CLEAR...)")
    # MSHAD0 / SHAD0 masks
    b = popdata.SpriteBank(ci_path(data, "MSHAD0-0.DAT"))
    items = []
    for i, (w, h, off) in enumerate(b.entries):
        if w and h:
            items.append((_mask(b.data, off, w, h), str(i)))
    g.save_sheet(L, "shadows", "leftovers/mshad0_sheet.png",
                 sheet(items, scale=6, max_w=1800, title="MSHAD0-0 - projected-shadow coverage masks (16 headings x 5)",
                       backdrop=(30, 30, 40, 255)),
                 "MSHAD0-0.DAT: 80 shadow masks (white = covered), 16 headings x (blob + 4 lengths)")
    t = popdata.TabSpriteBank(ci_path(data, "SHAD0-0.DAT"), rec=6)
    items = []
    for i, (w, h, off) in enumerate(t.entries):
        if w and h and off < len(t.data):
            try:
                items.append((_mask(t.data, off, w, h), str(i)))
            except IndexError:
                pass
    g.save_sheet(L, "shadows", "leftovers/shad0_sheet.png",
                 sheet(items, scale=6, max_w=1800, title="SHAD0-0 - one-pixel stick shadow masks",
                       backdrop=(30, 30, 40, 255)),
                 "SHAD0-0.DAT: the older stick-shadow masks, same 16 x 5 layout")
    # font5 vs f00t5
    rows = []
    for name in ("font5-0.dat", "f00t5-0.dat"):
        fb = popdata.SpriteBank(ci_path(data, name))
        gl = []
        for i in range(len(fb)):
            w, h, rgba = fb.to_rgba(i, pal)
            gl.append((to_image(w, h, rgba) if w else None, "%d" % (i + 32)))
        rows.append((name, gl))
    items = []
    for name, gl in rows:
        for im, lab in gl:
            items.append((im, lab))
    # one sheet per font so the rows are comparable by glyph code
    from gallery_lib import ImageDraw  # noqa
    parts = []
    for name, gl in rows:
        parts.append(sheet(gl, scale=3, max_w=2400, pad=3, label_size=9,
                           title=name + (" (225 glyphs, extra blank slot at 0xA1)" if "font5" in name
                                         else " (224 glyphs, mouse pictograms at { and |)"),
                           backdrop=(40, 44, 54, 255)))
    W = max(p.size[0] for p in parts)
    H = sum(p.size[1] for p in parts)
    out = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    y = 0
    for p in parts:
        out.alpha_composite(p, (0, y))
        y += p.size[1]
    g.save_sheet(L, "fonts", "leftovers/font5_vs_f00t5.png", out,
                 "font5-0.dat above f00t5-0.dat - glyph i = char i+32")
    # logos
    items = []
    for name in ("LOADLOG2.DAT", "LOADLOGO.DAT"):
        d = open(ci_path(data, name), "rb").read()
        im = Image.new("RGBA", (130, 161), (0, 0, 0, 0))
        px = im.load()
        for k, v in enumerate(d[:130 * 161]):
            if v:
                px[k % 130, k // 130] = (255, 255, 255, 255)
        items.append((im, name))
    g.save_sheet(L, "logos", "leftovers/loadlogo.png",
                 sheet(items, scale=3, max_w=1200, title="Loading-screen Bullfrog logo (TM vs R)",
                       backdrop=(30, 30, 40, 255)),
                 "LOADLOG2.DAT (TM, used) and LOADLOGO.DAT (R, unused) raw 130x161 masks")
    # d3d misc
    items = []
    d3d = ci_path(data, "d3d")
    for n in ("sun.png", "pls.png", "ring.png", "insect.png", "tst1.bmp"):
        p = ci_path(d3d, n)
        if p:
            items.append((_open(p), n))
    g.save_sheet(L, "d3d", "leftovers/d3d_misc.png",
                 sheet(items, scale=3, max_w=1500, title="D3D-only textures", backdrop=(30, 30, 40, 255)),
                 "data/d3d: sun, pls (flares), ring (comets), insect (swarm moth), tst1 test pattern")
    # prt noise frames
    items = []
    for n in range(8):
        d = open(ci_path(data, "prt%03d.dat" % n), "rb").read()
        im = Image.frombytes("L", (64, 64), d[:4096]).convert("RGBA")
        items.append((im, "prt%03d" % n))
    g.save_sheet(L, "noise", "leftovers/prt_sheet.png",
                 sheet(items, scale=3, max_w=1500, title="prt000-007: 64x64 8-bit greyscale noise, 8-frame loop"),
                 "prt000..007.dat raw greyscale noise frames (not palette indices)")


# --- audio -----------------------------------------------------------------------------------


def _link(src, dst):
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    if os.path.exists(dst):
        os.remove(dst)
    shutil.copyfile(src, dst)


def build_audio(g):
    A = "audio"
    gd = g.gd
    doc = json.load(open(os.path.join(gd, "audio.json")))
    g.section(A, "Audio",
              "Every sound effect and music stem as a WAV (drones as MP3). "
              "sfx/ is named <event id>_<EVENT NAME>__<sample>.wav from the "
              "engine's sound-event table (Soundd2/POPfightnew banks); "
              "sfx_unreferenced/ holds samples no event names; sfx_low/ is the "
              "low-quality bank (index_name); music/ groups stems by drum bank "
              "(the engine loads one bank per level and plays one stem at a "
              "time).", ["docs/formats/sdt-audio.md", "docs/formats/media.md",
                         "docs/formats/expansion-sfx.md"])
    by_name = {k.lower(): v for k, v in doc["sfx"].items()}
    used = set()
    n = 0
    for ev in doc["event_table"]:
        evn = ev["event"].replace("SND_EVENT_", "")
        for s in ev["samples"]:
            e = by_name.get(s.lower())
            if not e:
                continue
            used.add(s.lower())
            rel = "audio/sfx/%03d_%s__%s.wav" % (ev["id"], evn, s)
            _link(os.path.join(gd, e["file"]), g.p(rel))
            g.add(A, "sfx by event", rel,
                  "event %d %s - %s (%.2fs, %d Hz, bank %s)" % (
                      ev["id"], ev["event"], s, e["seconds"], e["rate"], e["bank"]))
            n += 1
    m = 0
    for k, e in sorted(doc["sfx"].items()):
        if k.lower() in used:
            continue
        rel = "audio/sfx_unreferenced/%s.wav" % k
        _link(os.path.join(gd, e["file"]), g.p(rel))
        g.add(A, "sfx not named by any event", rel,
              "%s (%.2fs, %d Hz, bank %s)" % (k, e["seconds"], e["rate"], e["bank"]))
        m += 1
    for e in doc["low_bank"]:
        src = os.path.join(gd, e["file"]) if e.get("file") else None
        if src and os.path.exists(src):
            rel = "audio/sfx_low/" + os.path.basename(e["file"])
            _link(src, g.p(rel))
            g.add(A, "low-quality bank", rel, "low bank %d %s (%.2fs, %d Hz)" % (
                e["index"], e["name"], e["seconds"], e["rate"]))
    for k, e in sorted(doc["music"].items()):
        rel = "audio/music/%s/%s" % (e["role"], os.path.basename(e["file"]))
        _link(os.path.join(gd, e["file"]), g.p(rel))
        g.add(A, "music stems - " + e["role"], rel,
              "%s from %s (%.1fs, stereo %d Hz%s)" % (k, e["bank"], e["seconds"], e["rate"],
                                                    ", rest stem" if e.get("rest") else ""))
    for f in _glob(gd, "media/drones/*.mp3"):
        rel = "audio/music/drones/" + os.path.basename(f)
        _link(f, g.p(rel))
        g.add(A, "music stems - drones", rel, "drone bed " + os.path.basename(f))
    g.log("audio: %d event samples, %d unreferenced" % (n, m))
