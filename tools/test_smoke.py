#!/usr/bin/env python3
"""Tests for tools/convert_smoke.py — the chimney-smoke tables.

Self-contained: the parser vectors are embedded, so this runs with no
oldgamefiles/ present. Where gamedata/smoke/smoke.json exists (it is
committed) the shipped table is checked too, and skipped cleanly if not.

Run via tools/run_tests.sh, or directly: python3 tools/test_smoke.py
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import convert_smoke as cs  # noqa: E402

PASS = [0]


def check(cond, msg):
    if cond:
        PASS[0] += 1
    else:
        raise AssertionError(msg)


def eq(a, b, msg):
    check(a == b, "%s (got %r, expected %r)" % (msg, a, b))


# The real file's own header and a representative slice of its rows, verbatim
# — tabs, comments, the negative offsets and the blank lines included.
SAMPLE = """#
#\t\tThis file defines smoke offsets for non-blue buildings
#
#=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=
#\t\tBuilding  Orient  Xoffset Yoffset Zoffset
#\t\t (0-29)   (0-3)
#

SMOKE\t  0\t\t\t0\t\t11\t\t-10\t\t-26\t\t# Red Drum Tower Orient 0
SMOKE\t  0\t\t\t1\t\t-15\t\t-10\t\t-5\t\t# Red Drum Tower Orient 1
SMOKE\t  0\t\t\t2\t\t0\t\t-10\t\t15\t\t# Red Drum Tower Orient 2
SMOKE\t  0\t\t\t3\t\t25\t\t-10\t\t5\t\t# Red Drum Tower Orient 3
SMOKE\t  29\t\t0\t\t2\t\t25\t\t20\t\t# Green Wide Shape Level 3 Orient 0
SMOKE\t  29\t\t1\t\t20\t\t25\t\t-2\t\t# Green Wide Shape Level 3 Orient 1
SMOKE\t  29\t\t2\t\t-2\t\t25\t\t-20\t\t# Green Wide Shape Level 3 Orient 2
SMOKE\t  29\t\t3\t\t-20\t\t25\t\t2\t\t# Green Wide Shape Level 3 Orient 3
"""


def test_parse():
    rows, notes = cs.parse_smoke_txt(SAMPLE)
    eq(len(rows), 8, "eight SMOKE rows parsed, comments and blanks ignored")
    eq(rows[(0, 0)], (11, -10, -26), "row 0 orient 0")
    eq(rows[(0, 1)], (-15, -10, -5), "negative X survives")
    eq(rows[(29, 3)], (-20, 25, 2), "the last row")
    eq(notes[0], "Red Drum Tower", "the row comment names the model")
    eq(notes[29], "Green Wide Shape Level 3", "...and its size")
    # The header line contains digits but is a comment; a parser that scanned
    # for numbers without the SMOKE gate would pick up "0-29" and "0-3".
    check((0, 3) in rows and len(rows) == 8, "the '(0-29)' header is not a row")
    print("[parse] 8 rows, comments as names")


def test_parse_rejects():
    for bad, why in (("SMOKE 0 0 1 2\n", "four numbers is a short row"),
                     ("SMOKE 30 0 1 2 3\n", "building 30 is out of range"),
                     ("SMOKE 0 4 1 2 3\n", "orientation 4 is out of range"),
                     ("SMOKE 0 0 40000 2 3\n", "an offset must fit int16")):
        try:
            cs.parse_smoke_txt(bad)
        except ValueError:
            PASS[0] += 1
        else:
            raise AssertionError("accepted a bad row: " + why)
    print("[parse_rejects] 4 malformed rows refused")


def test_table_arithmetic():
    # The engine's own indexing, 0x404755..0x40478b: 6 bytes per record at
    # building*4 + orient. 30 x 4 x 6 = 720 = the 0xb4 dwords zeroed at
    # 0x404651, which is the check that the row/orient counts are right.
    eq(cs.SMOKE_ROWS * cs.SMOKE_ORIENTS * 6, 0xb4 * 4,
       "the table exactly fills the block the engine clears")
    # attach_point: the offset is measured from the footprint BOX CENTRE, and
    # a 5-cell box in 32-unit steps has its centre at 40.
    shapes = [{"box": [5, 5], "origin": [4, 4],
               "attach": [[36, 25, 52]] + [[0, 0, 0]] * 12}]
    p = cs.attach_point(shapes, 0, 0)
    eq(p, [-0.25, 1.5625, 0.75], "obj145's chimney, in cells from the centre")
    check(cs.attach_point(shapes, 0, 1) is None,
          "an all-zero triple is an unused slot, not a point at the corner")
    print("[table] 720-byte table, box-centre attach arithmetic")


def _shipped():
    here = os.path.dirname(os.path.abspath(__file__))
    p = os.path.join(here, '..', 'gamedata', 'smoke', 'smoke.json')
    if not os.path.exists(p):
        return None
    with open(p) as f:
        return json.load(f)


def test_shipped():
    d = _shipped()
    if d is None:
        print("[shipped] SKIP — no gamedata/smoke/smoke.json")
        return
    eq(len(d["offsets"]), 30, "30 rows")
    check(all(len(r) == 4 for r in d["offsets"]), "4 orientations each")

    # THE GATE. Huts and the drum tower smoke; the temple, the three training
    # huts and the Vault do not.
    by_sub = {b["subtype"]: b for b in d["buildings"]}
    for st in (1, 2, 3, 4):
        check(by_sub[st]["chimney"], "subtype %d has a chimney" % st)
    for st in (0, 5, 6, 7, 8, 18):
        check(not by_sub[st]["chimney"],
              "subtype %d has no chimney" % st)
    eq(by_sub[18]["flags"], 0x80, "the Vault's +0x49 is 0x80")
    # Capacity and attach slot, the two other fields the smoke path reads.
    eq([by_sub[s]["capacity"] for s in (1, 2, 3, 4)], [3, 4, 5, 1],
       "hut capacities 3/4/5 and the tower's 1")
    eq([by_sub[s]["attach_slot"] for s in (1, 2, 3)], [0, 1, 2],
       "the three hut sizes take the three attach triples")

    # "NON-BLUE": every blue building shape takes the switch's default arm.
    # Blue is tribe 0 of `107 + variant*12 + tribe*3 + size`, plus shape 79.
    blue = [79, 107, 108, 109, 119, 120, 121, 131, 132, 133]
    for s in blue:
        check(str(s) not in d["shape_to_row"],
              "blue shape %d has no smoke.txt row" % s)
    # ...and every one of the 30 rows belongs to a red/yellow/green model.
    eq(len(d["shape_to_row"]), 30, "30 shapes mapped, one per row")
    eq(sorted(int(v) for v in d["shape_to_row"].values()), list(range(30)),
       "the mapping is a bijection onto the file's rows")
    for shape, row in d["shape_to_row"].items():
        name = d["row_names"][row]
        check(name.split()[0] in ("Red", "Yellow", "Green"),
              "row %d (%s) is a non-blue model" % (row, name))
        # The dwelling formula's tribe, straight out of the shape id.
        s = int(shape)
        if s >= 107:
            tribe = ((s - 107) % 12) // 3
            eq(name.split()[0], ["Blue", "Red", "Yellow", "Green"][tribe],
               "shape %d's tribe matches its row name" % s)

    # The effect chain.
    eq(d["anim"]["frames"], 16, "anim 0x28 has 16 frames")
    eq(d["effects"]["0x4a"]["sprite_base"], 0x531, "full hut base 0x531")
    eq(d["effects"]["0x4b"]["sprite_base"], 0x569, "partial hut base 0x569")
    eq(d["effects"]["0x4a"]["turns"], -1, "the full-hut plume never expires")
    eq(d["effects"]["0x4b"]["turns"], 16, "the partial puff runs 16 turns")
    check(len(d["effects"]["0x4a"]["sprite_ids"]) == 16,
          "16 sprite ids per effect")

    # Placement: the four orientations of one model are a 90-degree orbit, so
    # the module can use orientation 0 in the model's own frame.
    a = d["models"]["obj145"]["attach_cells"]
    p0, p1 = a[0][0], a[1][0]
    check(abs(p0[1] - p1[1]) < 1e-6,
          "a chimney's HEIGHT does not change when the hut rotates")
    check(abs(p1[0] - p0[2]) <= 0.0626 and abs(p1[2] + p0[0]) <= 0.0626,
          "orientation 1 is orientation 0 rotated a quarter turn")
    print("[shipped] gate, non-blue mapping, effect chain, rotation orbit")


def main():
    test_parse()
    test_parse_rejects()
    test_table_arithmetic()
    test_shipped()
    print("%d checks passed" % PASS[0])
    return 0


if __name__ == '__main__':
    sys.exit(main())
