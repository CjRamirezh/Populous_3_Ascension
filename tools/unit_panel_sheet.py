#!/usr/bin/env python3
"""Reference panels of the original game's units (see unit_panel_sheet.gd).

Runs the headless Godot composer into <out_dir>/<unit>/ (8 stand directions,
walk_strip.png, action_strip.png, tribes.png for tribed units), then lays out
a labelled <unit>/sheet.jpg per unit in the style of meshy_panel_sheet.py.

    python3 tools/unit_panel_sheet.py <out_dir>            # render + sheets
    python3 tools/unit_panel_sheet.py <out_dir> --sheets   # sheets only
"""
import os
import subprocess
import sys
from PIL import Image, ImageDraw, ImageFont

GODOT = os.environ.get("GODOT", "/opt/homebrew/bin/godot")
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VIEWS = [("1_front", "Front (facing viewer)"), ("2_left", "Left"),
         ("3_back", "Back"), ("4_right", "Right"),
         ("v_front_left", "Front-left 3/4"), ("v_front_right", "Front-right 3/4"),
         ("v_back_left", "Back-left 3/4"), ("v_back_right", "Back-right 3/4")]
STRIPS = [("walk_strip", "Walk, front-right 3/4, all frames"),
          ("action_strip", "Action, front, all frames"),
          ("tribes", "Front stand: blue, red, yellow, green")]
W, TILE, TITLE_H, CAP_H = 1024, 256, 60, 34
TITLE_BG, CAP_BG, TEXT = (41, 42, 46), (29, 25, 24), (235, 235, 235)
TITLES = {
    "brave": "Brave - stand/walk banks 6/5, action PUNCH 13",
    "warrior": "Warrior - stand/walk banks 6/5 + kit (2,4), action PUNCH 13",
    "preacher": "Preacher - stand/walk banks 6/5 + kit (3,2), action PREACH 21",
    "spy": "Spy - stand/walk banks 6/5 + kit (2,6), action SET_FIRE 17",
    "firewarrior": "Fire warrior - stand/walk banks 6/5 + kit (2,2), action FIST_ATTACK 7",
    "wildman": "Wild man - stand 1, walk 0, action EAT 2 (no tribe)",
    "shaman": "Shaman - stand 53 / run 77 / cast 65, one bank per tribe (+tribe)",
}


def font(size, bold=False):
    for path, idx in (("/System/Library/Fonts/Helvetica.ttc", 1 if bold else 0),
                      ("/Library/Fonts/Arial.ttf", 0)):
        try:
            return ImageFont.truetype(path, size, index=idx)
        except OSError:
            continue
    return ImageFont.load_default()


def sheet(d, title):
    strips = [(n, c) for n, c in STRIPS if os.path.exists(os.path.join(d, n + ".png"))]
    imgs = []
    for n, c in strips:
        im = Image.open(os.path.join(d, n + ".png")).convert("RGB")
        s = min(W / im.width, TILE / im.height)
        imgs.append((c, im.resize((round(im.width * s), round(im.height * s)), Image.NEAREST)))
    H = TITLE_H + 2 * (TILE + CAP_H) + sum(im.height + CAP_H for _, im in imgs)
    out = Image.new("RGB", (W, H), CAP_BG)
    dr = ImageDraw.Draw(out)
    dr.rectangle((0, 0, W, TITLE_H - 1), fill=TITLE_BG)
    dr.text((16, TITLE_H // 2), title, font=font(26, True), fill=TEXT, anchor="lm")
    f = font(18)
    for i, (n, label) in enumerate(VIEWS):
        x, y = (i % 4) * TILE, TITLE_H + (i // 4) * (TILE + CAP_H)
        out.paste(Image.open(os.path.join(d, n + ".png")).convert("RGB").resize((TILE, TILE), Image.NEAREST), (x, y))
        dr.text((x + 8, y + TILE + CAP_H // 2), label, font=f, fill=TEXT, anchor="lm")
    y = TITLE_H + 2 * (TILE + CAP_H)
    for c, im in imgs:
        out.paste(im, (0, y))
        dr.text((8, y + im.height + CAP_H // 2), c, font=f, fill=TEXT, anchor="lm")
        y += im.height + CAP_H
    out.save(os.path.join(d, "sheet.jpg"), quality=92)


def main():
    out = os.path.abspath(sys.argv[1])
    if "--sheets" not in sys.argv:
        subprocess.run([GODOT, "--headless", "--path", ROOT, "--script",
                        "res://tools/unit_panel_sheet.gd", "--", out], check=True)
    for unit, title in TITLES.items():
        sheet(os.path.join(out, unit), title)
    print("UNIT_SHEETS_OK", out)


if __name__ == "__main__":
    main()
