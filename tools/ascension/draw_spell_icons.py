#!/usr/bin/env python3
"""Draws the Ascension custom-spell tile glyphs (OURS; rule 3 exemption, but kept
as a script so they can be tweaked).  Output: ascension/spell_icons/<id>.png,
28x25 like the engine's spell glyph plates (gamedata/ui_chrome/spell_tile_354..).

Style matched to the originals' RESTING series (354-371), measured from the
converted plates: binary alpha; a dark brown-plum body (67,43,43) with
(75,59,43) and (51,43,27) shading, speckled with purple (71,31,75) and
(103,43,103); light edge pixels (155,119,83)/(123,95,67) on the upper-left rim.
SpellTile derives the gold (dim) and white (lit) states from this one image
(CustomSpells.glyph_variant), as the engine does with its three series.

Run: python3 tools/ascension/draw_spell_icons.py
"""
import math
import os
from PIL import Image, ImageDraw

W, H, SS = 28, 25, 8
OUT = os.path.join(os.path.dirname(__file__), "..", "..", "ascension", "spell_icons")

BODY = [(67, 43, 43)] * 6 + [(75, 59, 43)] * 2 + [(51, 43, 27)] * 2
PURPLE = [(71, 31, 75)] * 3 + [(103, 43, 103)]
RIM = [(155, 119, 83)] * 3 + [(123, 95, 67)] * 2 + [(147, 111, 79)]


def h(x, y, salt):
    v = (x * 73856093) ^ (y * 19349663) ^ (salt * 83492791)
    v = (v ^ (v >> 13)) * 1274126177 & 0xFFFFFFFF
    return (v ^ (v >> 16)) & 0xFFFF


def paint(mask, salt):
    """mask: 'L' image W*SS x H*SS, 255 inside.  Returns RGBA W x H."""
    small = mask.resize((W, H), Image.BOX)
    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    inside = [[small.getpixel((x, y)) >= 110 for x in range(W)] for y in range(H)]
    for y in range(H):
        for x in range(W):
            if not inside[y][x]:
                continue
            r = h(x, y, salt)
            up_left = (x == 0 or not inside[y][x - 1]) or (y == 0 or not inside[y - 1][x])
            if up_left and r % 3 != 0:
                c = RIM[r % len(RIM)]
            elif r % 100 < 30:
                c = PURPLE[(r >> 4) % len(PURPLE)]
            else:
                c = BODY[(r >> 4) % len(BODY)]
            img.putpixel((x, y), c + (255,))
    return img


def new_mask():
    m = Image.new("L", (W * SS, H * SS), 0)
    return m, ImageDraw.Draw(m)


def P(x, y):
    return (x * SS, y * SS)


def meteor_mask():
    m, d = new_mask()
    # flame trail: a tapering, licking wedge from the rock to the top right
    d.polygon([P(9, 13), P(13, 8), P(15, 10), P(17, 5), P(19.5, 7.5), P(22, 2), P(23.5, 5),
               P(27, 0.5), P(25.5, 7), P(27.5, 9), P(22, 11), P(23, 14), P(17, 14.5),
               P(15.5, 19), P(12, 17)], fill=255)
    # lower tongue
    d.polygon([P(8, 14), P(13, 19), P(11, 22), P(9, 21)], fill=255)
    # the rock: round, with bites out of it
    d.ellipse([P(1.5, 10.5), P(13.5, 23.5)], fill=255)
    for cx, cy, r in ((4.2, 14.2, 1.1), (9.6, 21.0, 0.9)):
        d.ellipse([P(cx - r, cy - r), P(cx + r, cy + r)], fill=0)
    # a gap between rock and flame so the rock reads as a separate mass
    d.line([P(12.3, 12.2), P(14.3, 16.7)], fill=0, width=int(0.9 * SS))
    # fire sparks
    for sx, sy in ((20.5, 17.5), (24.5, 14.5)):
        d.rectangle([P(sx, sy), P(sx + 1.5, sy + 1.5)], fill=255)
    return m


def meteor():
    return paint(meteor_mask(), 7)


def hurricane_mask():
    m, d = new_mask()
    cx, cy = 13.5, 12.0
    arms = 3
    for a in range(arms):
        base = a * 2 * math.pi / arms
        pts = []
        steps = 40
        for i in range(steps + 1):
            t = i / steps
            th = base + t * 2.0
            r = 6.0 + t * 5.4
            pts.append((cx + r * math.cos(th) * 1.08, cy + r * math.sin(th) * 0.95))
        # swept band: thick at the start, tapering to a point at the tail
        left, right = [], []
        for i, (x, y) in enumerate(pts):
            t = i / steps
            wd = 6.0 * (1 - t) ** 0.6 + 0.8
            nx, ny = (x - cx), (y - cy)
            ln = math.hypot(nx, ny) or 1
            left.append(P(x + nx / ln * wd * 0.5, y + ny / ln * wd * 0.5))
            right.append(P(x - nx / ln * wd * 0.5, y - ny / ln * wd * 0.5))
        d.polygon(left + right[::-1], fill=255)
    # clear eye with a thin dark ring so it stays an eye at 1x
    d.ellipse([P(cx - 3.6, cy - 3.3), P(cx + 3.6, cy + 3.3)], fill=0)
    d.ellipse([P(cx - 1.6, cy - 1.5), P(cx + 1.6, cy + 1.5)], fill=255)
    return m


def hurricane():
    return paint(hurricane_mask(), 11)


def thunderstorm_mask():
    """A heavy cloud with a bolt falling out of it and two rain streaks."""
    m, d = new_mask()
    # the cloud: overlapping puffs on a flat base
    for cx, cy, r in ((7.0, 8.0, 4.2), (12.5, 5.5, 5.0), (18.5, 6.5, 4.4), (22.5, 9.0, 3.4)):
        d.ellipse([P(cx - r, cy - r), P(cx + r, cy + r)], fill=255)
    d.rectangle([P(3.5, 8.0), P(25.5, 12.0)], fill=255)
    # a dark seam under the top puffs so the cloud reads as billows
    d.arc([P(8.0, 2.0), P(17.0, 11.0)], 20, 160, fill=0, width=int(0.8 * SS))
    # the bolt: a fat zigzag from the cloud's belly to the bottom edge
    d.polygon([P(13.0, 11.0), P(18.5, 11.0), P(15.5, 15.5), P(19.0, 15.5),
               P(11.0, 24.5), P(13.5, 18.0), P(10.5, 18.0)], fill=255)
    # rain streaks either side
    for x0, y0 in ((6.0, 14.0), (22.0, 14.0)):
        d.line([P(x0, y0), P(x0 - 1.6, y0 + 6.5)], fill=255, width=int(1.3 * SS))
    return m


def thunderstorm():
    return paint(thunderstorm_mask(), 13)


def sacrifice_mask():
    """A fat radiant starburst with four small figures feeding it."""
    m, d = new_mask()
    cx, cy = 14.0, 12.5
    pts = []
    for i in range(16):
        r = 9.4 if i % 4 == 0 else (8.0 if i % 2 == 0 else 5.2)
        a = i * math.pi / 8 - math.pi / 2
        pts.append(P(cx + r * math.cos(a) * 1.1, cy + r * math.sin(a)))
    d.polygon(pts, fill=255)
    d.ellipse([P(cx - 2.8, cy - 2.8), P(cx + 2.8, cy + 2.8)], fill=0)
    d.ellipse([P(cx - 1.4, cy - 1.4), P(cx + 1.4, cy + 1.4)], fill=255)
    # four small figures (head + body), kept clear of the star's rays
    for fx, fy in ((3.2, 4.0), (24.8, 4.0), (3.2, 20.5), (24.8, 20.5)):
        d.ellipse([P(fx - 1.9, fy - 3.2), P(fx + 1.9, fy + 0.6)], fill=255)
        d.polygon([P(fx - 2.8, fy + 3.6), P(fx - 1.6, fy + 1.0), P(fx + 1.6, fy + 1.0),
                   P(fx + 2.8, fy + 3.6)], fill=255)
    return m


def sacrifice():
    return paint(sacrifice_mask(), 17)


def shockwave_mask():
    """A staff slammed into the ground, three rings of shockwave spreading out of it."""
    m, d = new_mask()
    cx, cy = 14.0, 16.5
    # the rings: flattened half-ellipses, widest outermost, drawn as thick arcs
    for rx, ry, wd in ((12.8, 6.2, 1.5), (8.8, 4.3, 1.4), (4.9, 2.4, 1.3)):
        d.arc([P(cx - rx, cy - ry), P(cx + rx, cy + ry)], 180, 360, fill=255, width=int(wd * SS))
        d.arc([P(cx - rx, cy - ry), P(cx + rx, cy + ry)], 0, 180, fill=255, width=int(wd * SS * 0.75))
    # the staff, leaning a little, with a knob on top
    d.polygon([P(cx - 0.9, 1.5), P(cx + 0.9, 1.5), P(cx + 0.9, cy), P(cx - 0.9, cy)], fill=255)
    d.ellipse([P(cx - 2.0, 0.2), P(cx + 2.0, 3.6)], fill=255)
    # the impact star
    d.polygon([P(cx, cy - 2.6), P(cx + 1.0, cy - 0.5), P(cx + 2.8, cy), P(cx + 1.0, cy + 0.6),
               P(cx, cy + 2.0), P(cx - 1.0, cy + 0.6), P(cx - 2.8, cy), P(cx - 1.0, cy - 0.5)], fill=255)
    # flung debris
    for fx, fy in ((3.0, 9.0), (25.0, 9.0), (6.5, 5.5), (21.5, 5.5)):
        d.ellipse([P(fx - 1.0, fy - 1.0), P(fx + 1.0, fy + 1.0)], fill=255)
    return m


def shockwave():
    return paint(shockwave_mask(), 19)


def blizzard_mask():
    """A six-armed snowflake with wind streaks blowing across it."""
    m, d = new_mask()
    cx, cy = 14.5, 12.5
    for k in range(6):
        a = k * math.pi / 3 + math.pi / 2
        ex, ey = cx + 8.8 * math.cos(a) * 1.05, cy - 8.8 * math.sin(a)
        d.line([P(cx, cy), P(ex, ey)], fill=255, width=int(2.6 * SS))
        # the barbs, one pair per arm
        for t, bl in ((0.62, 3.2),):
            bx, by = cx + (ex - cx) * t, cy + (ey - cy) * t
            for s in (-1, 1):
                b = a + s * math.pi / 4
                d.line([P(bx, by), P(bx + bl * math.cos(b), by - bl * math.sin(b))],
                       fill=255, width=int(1.9 * SS))
    d.ellipse([P(cx - 2.6, cy - 2.6), P(cx + 2.6, cy + 2.6)], fill=255)
    d.ellipse([P(cx - 1.1, cy - 1.1), P(cx + 1.1, cy + 1.1)], fill=0)
    # wind streaks at the left edge
    for y0, x0, ln in ((4.0, 0.3, 5.0), (19.5, 0.8, 4.0)):
        d.line([P(x0, y0), P(x0 + ln, y0 - 0.6)], fill=255, width=int(1.3 * SS))
    return m


def blizzard():
    return paint(blizzard_mask(), 23)


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    meteor().save(os.path.join(OUT, "meteor.png"))
    hurricane().save(os.path.join(OUT, "hurricane.png"))
    thunderstorm().save(os.path.join(OUT, "thunderstorm.png"))
    sacrifice().save(os.path.join(OUT, "sacrifice.png"))
    shockwave().save(os.path.join(OUT, "shockwave.png"))
    blizzard().save(os.path.join(OUT, "blizzard.png"))
    print("wrote", os.path.normpath(OUT))
