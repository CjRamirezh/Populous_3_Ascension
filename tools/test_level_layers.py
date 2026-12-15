#!/usr/bin/env python3
"""Tests for tools/level_layers.py (CLAUDE.md rule 6).

Runs over the full-size levels committed in gamedata/; with none present only
the embedded vectors run. Each corpus claim is one the files never state:

  * 0x8000..0x10000 is two exact copies of bytes 0..0x4000 — 2 x 16 KB matching
    by chance is impossible, and it must hold in EVERY level, not most
  * the NO_ENTRY layer holds only 0/1 and is non-zero in exactly the two levels
    known to carry it (2002, 2079) — a misframed read would see altitude bytes
  * every T_EFFECT LAND_BRIDGE record's (+10,+14) point lies exactly 8 cells
    (Chebyshev) from the record's own position, and every LIGHTNING_BOLT's is
    the record's own position — two different geometric predictions from one
    field, where a uniform u16 pair lands on either with p ~ 1e-4 per record
"""
import glob
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import level_layers as L
import dump_objects as D

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
fails = 0
checks = 0


def check(cond, msg):
    global fails, checks
    checks += 1
    if not cond:
        fails += 1
        print("FAIL:", msg)


# --- embedded vectors -------------------------------------------------------
blob = bytearray(0x14000)
for i in range(0x8000):
    blob[i] = (i * 7) & 0xFF
blob[0x8000:0xC000] = blob[0:0x4000]
blob[0xC000:0x10000] = blob[0:0x4000]
blob[0x10000 + 3 * 128 + 5] = 1
check(L.stale_layers_are_altitude_copies(bytes(blob)), "vector: stale copy not recognised")
check(L.no_entry_cells(bytes(blob)) == [(5, 3)], "vector: no_entry cell must be (x=5, y=3)")
blob[0xC000] ^= 1
check(not L.stale_layers_are_altitude_copies(bytes(blob)), "vector: a one-byte change must break the copy test")
rec = bytearray(55)
rec[10:12] = (0x1234).to_bytes(2, "little")
rec[14:16] = (0xABCD).to_bytes(2, "little")
check(L.effect_point(bytes(rec)) == (0x1234, 0xABCD), "vector: effect_point reads +10 and +14")


# --- corpus -----------------------------------------------------------------
def cheb(ax, ay, bx, by):
    def d(p, q):
        v = (p - q) & 0xFFFF
        return min(v, 0x10000 - v)
    return max(d(ax, bx), d(ay, by)) / 512.0


levels = [f for f in sorted(glob.glob(os.path.join(ROOT, "levl2*.dat")))
          if os.path.getsize(f) == D.FULL_SIZE]
flagged = {}
bridges = bolts = 0
for f in levels:
    b = open(f, "rb").read()
    name = os.path.basename(f)[4:8]
    check(L.stale_layers_are_altitude_copies(b), "levl%s: 0x8000 layer is not two altitude copies" % name)
    layer = b[L.NO_ENTRY_OFF:L.NO_ENTRY_OFF + L.LAYER]
    check(set(layer) <= {0, 1}, "levl%s: NO_ENTRY layer holds values other than 0/1" % name)
    cells = L.no_entry_cells(b)
    if cells:
        flagged[name] = len(cells)
    for r in D.object_records(b):
        if r[4] != 7:
            continue
        x, y = r[6] | r[7] << 8, r[8] | r[9] << 8
        px, py = L.effect_point(r)
        if r[3] == 24:
            bridges += 1
            check(cheb(x, y, px, py) == 8.0, "levl%s: land bridge target not 8 cells away" % name)
        if r[3] == 17:
            bolts += 1
            check((px, py) == (x, y), "levl%s: lightning bolt foot is not its own position" % name)

# --- pre-placed effects: live at load vs trigger template ---------------------
# The prediction the files never state: every effect that is a TERRAIN SPELL
# (or a spell-strength effect) is a trigger TEMPLATE in every level that has
# one — a volcano erupting on its own at load would make no level design sense
# — while the ambience effects (mist, smoke, fog reveal, splashes) are mostly
# live. An off-by-one slot numbering scatters the spells across both classes.
SPELLS = {15, 19, 22, 23, 24, 26, 30, 31, 34, 56, 82, 87, 88}
live_by_id = {}
spell_live = spell_tmpl = splash_dry = 0
for f in levels:
    b = open(f, "rb").read()
    name = os.path.basename(f)[4:8]
    players = open(f[:-3] + "hdr", "rb").read()[0x58]
    slots = dict(D.object_slots(b))
    refs = L.trigger_refs(slots)
    alt = D.read_altitudes(b)
    for s, r in slots.items():
        if r[4] != 7:
            continue
        k = L.effect_load_class(s, r, refs, players)
        if k == "live":
            live_by_id[r[3]] = live_by_id.get(r[3], 0) + 1
        if r[3] in SPELLS:
            spell_live += k == "live"
            spell_tmpl += k == "template"
        if r[3] == 65:
            cx, cy = (r[6] | r[7] << 8) >> 9, (r[8] | r[9] << 8) >> 9
            a = alt[cy][cx] if isinstance(alt[0], list) else alt[cy * 128 + cx]
            splash_dry += a != 0
rec = bytearray(55)
rec[3], rec[4], rec[5] = 0x51, 7, 3
check(L.effect_load_class(1, bytes(rec), set(), 1) == "live", "vector: REVEAL_FOG owner forced to 0")
rec[3] = 0x53
check(L.effect_load_class(1, bytes(rec), set(), 4) == "skip", "vector: BOAT_HUT_REPAIR skipped")
rec[3], rec[5] = 24, 255
check(L.effect_load_class(7, bytes(rec), {7}, 2) == "template", "vector: owner 255 reads -1, a ref is a template")
rec[5] = 2
check(L.effect_load_class(7, bytes(rec), {7}, 2) == "skip", "vector: owner >= players skipped")

if levels:
    check(spell_live == 0 and spell_tmpl == 280,
          "spell effects at load: %d live, %d template (want 0 / 280)" % (spell_live, spell_tmpl))
    check(splash_dry == 0, "%d SPLASH records not on sea-level cells" % splash_dry)
    check(live_by_id == {17: 1, 18: 1, 39: 3, 51: 24, 60: 31, 61: 119, 65: 8,
                         79: 27, 81: 237, 85: 134, 89: 1},
          "live-at-load effects moved: %r" % live_by_id)
    check(len(levels) >= 66, "expected the 66 shipped full-size levels, found %d" % len(levels))
    check(flagged == {"2002": 40, "2079": 174}, "NO_ENTRY levels changed: %r" % flagged)
    check(bridges == 8 and bolts == 34, "effect record counts moved: bridges %d bolts %d" % (bridges, bolts))
else:
    print("SKIP: no full-size levels in gamedata/; vectors only")

print("test_level_layers: %d checks, %d failed" % (checks, fails))
sys.exit(1 if fails else 0)
