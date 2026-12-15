"""Shared plumbing for tools/build_gallery.py (see docs/gallery.md).

  * path discovery (the extracted game, the converted gamedata/, the output)
  * a Gallery object that owns the output folder and the index.html catalogue
  * a labelled, shelf-packed contact-sheet builder (PIL)

Nothing in here decodes game data; the decoders are tools/popdata.py.
"""
import json
import os
import shutil
import subprocess
import sys
import time

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, ".."))
sys.path.insert(0, HERE)

# --- discovery ---------------------------------------------------------------


def find_game():
    """The extracted original. $POP_GAME wins; then ./oldgamefiles/extracted;
    then the MAIN checkout's copy (a git worktree has none of its own, because
    oldgamefiles/ is gitignored and so never copied into a worktree)."""
    cands = []
    if os.environ.get("POP_GAME"):
        cands.append(os.environ["POP_GAME"])
    cands.append(os.path.join(REPO, "oldgamefiles", "extracted"))
    try:
        common = subprocess.check_output(
            ["git", "rev-parse", "--git-common-dir"], cwd=REPO,
            stderr=subprocess.DEVNULL).decode().strip()
        common = os.path.abspath(os.path.join(REPO, common))
        cands.append(os.path.join(os.path.dirname(common), "oldgamefiles",
                                  "extracted"))
    except Exception:
        pass
    for c in cands:
        if os.path.isdir(os.path.join(c, "data")):
            return os.path.abspath(c)
    sys.exit("No extracted game found. Set POP_GAME=<dir containing data/>.\n"
             "Looked in: " + ", ".join(cands))


def ci_path(root, rel):
    """Case-insensitive path lookup (the GOG install mixes DATA/dat)."""
    p = os.path.join(root, rel)
    if os.path.exists(p):
        return p
    cur = root
    for part in rel.replace("\\", "/").split("/"):
        try:
            names = os.listdir(cur)
        except OSError:
            return None
        hit = [n for n in names if n.lower() == part.lower()]
        if not hit:
            return None
        cur = os.path.join(cur, hit[0])
    return cur


# --- fonts / labels ------------------------------------------------------------

_FONTS = {}


def font(size=11):
    f = _FONTS.get(size)
    if f is None:
        for path in ("/System/Library/Fonts/Menlo.ttc",
                     "/System/Library/Fonts/Monaco.ttf",
                     "/Library/Fonts/Arial.ttf",
                     "/System/Library/Fonts/Supplemental/Courier New.ttf",
                     "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"):
            try:
                f = ImageFont.truetype(path, size)
                break
            except Exception:
                f = None
        if f is None:
            f = ImageFont.load_default()
        _FONTS[size] = f
    return f


LABEL_FILL = (240, 232, 190, 255)
LABEL_EDGE = (0, 0, 0, 255)


def draw_label(d, xy, text, size=11, fill=LABEL_FILL, anchor="la"):
    """Text with a 1px black outline: readable on a white, grey or black
    viewer background, which is the point of keeping sheets transparent."""
    f = font(size)
    x, y = xy
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            if dx or dy:
                d.text((x + dx, y + dy), text, font=f, fill=LABEL_EDGE,
                       anchor=anchor)
    d.text((x, y), text, font=f, fill=fill, anchor=anchor)


def text_w(text, size=11):
    return int(font(size).getlength(text))


# --- contact sheets --------------------------------------------------------------


def to_image(w, h, rgba):
    return Image.frombytes("RGBA", (w, h), bytes(rgba))


def sheet(items, max_w=1800, scale=2, pad=6, label_size=11, title=None,
          min_cell_w=0, bg=(0, 0, 0, 0), backdrop=None, resample=Image.NEAREST):
    """Shelf-pack (RGBA image, label) pairs into one labelled sheet.

    Items keep their order; a row fills left to right and wraps at max_w.
    Each cell is as wide as its image (or its label, if wider) so sprites
    from 3x2 to 638x61 live on the same sheet. `backdrop` (an RGBA tuple)
    paints a swatch behind every image so very dark sprites stay visible.
    Returns a PIL image (transparent background unless `bg` says otherwise).
    """
    lab_h = label_size + 4
    cells = []
    for im, lab in items:
        if im is None:
            im = Image.new("RGBA", (1, 1), (0, 0, 0, 0))
        w, h = im.size
        if scale != 1:
            im = im.resize((max(1, w * scale), max(1, h * scale)), resample)
        cw = max(im.size[0], text_w(lab, label_size) + 2, min_cell_w)
        cells.append((im, lab, cw, im.size[1]))
    rows, cur, curw = [], [], pad
    for c in cells:
        if cur and curw + c[2] + pad > max_w:
            rows.append(cur)
            cur, curw = [], pad
        cur.append(c)
        curw += c[2] + pad
    if cur:
        rows.append(cur)
    title_h = (label_size + 8) if title else 0
    total_w = max([sum(c[2] + pad for c in r) + pad for r in rows] +
                  [text_w(title or "", label_size + 2) + 2 * pad])
    total_h = title_h + pad + sum(max(c[3] for c in r) + lab_h + pad
                                  for r in rows)
    out = Image.new("RGBA", (total_w, max(total_h, 8)), bg)
    d = ImageDraw.Draw(out)
    if title:
        draw_label(d, (pad, 3), title, label_size + 2)
    y = title_h + pad
    for r in rows:
        rh = max(c[3] for c in r)
        x = pad
        for im, lab, cw, ch in r:
            if backdrop is not None:
                d.rectangle([x, y, x + cw - 1, y + rh - 1], fill=backdrop)
            out.alpha_composite(im, (x + (cw - im.size[0]) // 2,
                                     y + (rh - ch)))
            draw_label(d, (x + 1, y + rh + 1), lab, label_size)
            x += cw + pad
        y += rh + lab_h + pad
    return out


def save_png(im, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    im.save(path, optimize=False)


# --- the gallery ---------------------------------------------------------------------


class Gallery:
    def __init__(self, root, game, gamedata):
        self.root = os.path.abspath(root)
        self.game = game
        self.gd = gamedata
        self.sections = []       # [(id, title, blurb, doc)]
        self.entries = []        # dicts: section, group, rel, caption, thumb
        self.t0 = time.time()

    def section(self, sid, title, blurb, docs=()):
        self.sections.append((sid, title, blurb, list(docs)))

    def p(self, rel):
        full = os.path.join(self.root, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        return full

    def add(self, section, group, rel, caption, thumb=None):
        self.entries.append({"section": section, "group": group, "rel": rel,
                             "caption": caption, "thumb": thumb})

    def save_sheet(self, section, group, rel, im, caption):
        save_png(im, self.p(rel))
        self.add(section, group, rel, caption)

    def copy(self, section, group, src, rel, caption):
        shutil.copyfile(src, self.p(rel))
        self.add(section, group, rel, caption)

    def log(self, msg):
        print("[%5.1fs] %s" % (time.time() - self.t0, msg), flush=True)

    # -- sizes --
    def du(self):
        tot = 0
        for dp, _dn, fn in os.walk(self.root):
            for f in fn:
                tot += os.path.getsize(os.path.join(dp, f))
        return tot

    def section_sizes(self):
        out = {}
        for sid, _t, _b, _d in self.sections:
            tot = 0
            for dp, _dn, fn in os.walk(os.path.join(self.root, sid)):
                for f in fn:
                    tot += os.path.getsize(os.path.join(dp, f))
            out[sid] = tot
        return out


def human(n):
    for u in ("B", "KB", "MB", "GB"):
        if n < 1024 or u == "GB":
            return "%.1f %s" % (n, u) if u != "B" else "%d B" % n
        n /= 1024.0
