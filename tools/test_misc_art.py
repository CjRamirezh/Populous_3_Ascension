#!/usr/bin/env python3
"""Tests for tools/convert_misc_art.py and the leftover-file decodes in
docs/formats/leftover-files.md.

    python3 tools/test_misc_art.py

The parser vectors are built here and need nothing from oldgamefiles/. When the
extracted game is present the decodes are checked against the real files —
including the facts the docs rest on that no single file states (EDIT0-0.TAB is
stale by exactly sprite 0's stream; MSHAD0's literal runs carry no colour), the
exe-string NEGATIVES that make a file a leftover, and that the committed
gamedata/misc/ is byte-identical to a fresh conversion (CLAUDE.md rule 3).
"""
import os
import struct
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import popdata  # noqa: E402
import convert_misc_art as cma  # noqa: E402

GAME = os.path.join(HERE, "..", "oldgamefiles", "extracted")
GAMEDATA = os.path.join(HERE, "..", "gamedata")
EXES = ("D3DPopTB.exe", "popTB.exe", "D3DPopTBUW.exe", "popTBUW.exe")

checks = [0]
skips = [0]


def check(cond, msg):
    if not cond:
        raise AssertionError(msg)
    checks[0] += 1


def eq(a, b, msg):
    check(a == b, "%s (got %r, expected %r)" % (msg, a, b))


# --- parsers, self-contained -------------------------------------------------

def test_playlist_grammar():
    text = ("# RDMN000.DAT Max 32 Entries\r\n"
            "# MONTYPE_GAME\t\t10\t\t50\r\n"       # commented out
            "\r\n"
            "MONTYPE_GAME\t\t1\t\t0\r\n"
            "   \tMONTYPE_GAME 7 40\r\n"             # leading whitespace is skipped
            "MONTYPE_game 2 3\r\n"                   # type compared by _stricmp
            "montype_GAME 9 9\r\n"                   # prefix compared byte by byte
            "MONTYPE_GAME 4\r\n"                     # sscanf must convert 3 fields
            "MONTYPE_GAME x 1\r\n"
            "MONTYPE_FLY 1 1\r\n"                    # unknown type dropped
            "MONTYPE_STOP 0 0\r\n"
            "MONTYPE_RESTART\t0\t0")                # no trailing newline
    got = cma.parse_rolling_demo(text)
    eq([e["type"] for e in got], ["GAME", "GAME", "GAME", "STOP", "RESTART"], "kept entries")
    eq([(e["game"], e["frames"]) for e in got if e["type"] == "GAME"],
       [(1, 0), (7, 40), (2, 3)], "game / frames fields")
    eq([e["code"] for e in got], [3, 3, 3, 1, 2], "engine type codes")
    check("game" not in got[3] and "frames" not in got[4], "STOP/RESTART keep no numbers")
    eq(cma.parse_rolling_demo("MONTYPE_GAME 257 65537"),
       [{"type": "GAME", "code": 3, "game": 1, "frames": 1}], "byte / word truncation")
    eq(cma._ld("-12abc"), -12, "%ld reads leading digits")


def test_logo_mask():
    w, h = 3, 2
    rgba = cma.logo_mask_to_rgba(bytes([0, 255, 254, 0, 1, 0]), w, h)
    eq([rgba[4 * k + 3] for k in range(6)], [0, 255, 255, 0, 255, 0], "non-zero = lit")
    eq(rgba[4:8], b"\xff\xff\xff\xff", "lit pixels are white (the blit writes 0xffff)")
    try:
        cma.logo_mask_to_rgba(bytes(20929))
        check(False, "a short mask must be refused")
    except ValueError:
        checks[0] += 1


# --- the real files -----------------------------------------------------------

def _data(name):
    return cma._find(GAME, "data/" + name)


def _tab16(path):
    t = open(path, "rb").read()
    return [struct.unpack_from("<IIII", t, i * 16) for i in range(len(t) // 16)]


def test_real_playlist_and_logo():
    p = cma._find(GAME, "rddata/rdmn001.dat")
    got = cma.parse_rolling_demo(open(p, "rb").read().decode("latin-1"))
    eq([(e["type"], e.get("game")) for e in got],
       [("GAME", 1), ("GAME", 5), ("GAME", 2), ("GAME", 6), ("GAME", 3), ("RESTART", None)],
       "shipped playlist (game 4 is commented out)")
    for e in got:
        if e["type"] == "GAME":
            for part in ("GM", "GP", "CP"):
                check(cma._find(GAME, "rddata/RD%03d%s.DAT" % (e["game"], part)),
                      "replay RD%03d%s.DAT ships" % (e["game"], part))
    d = open(_data("LOADLOG2.DAT"), "rb").read()
    eq(len(d), cma.LOGO_W * cma.LOGO_H, "LOADLOG2 is 130 x 161 bytes")
    eq(sorted(set(d)), [0, 254, 255], "LOADLOG2 byte values")
    eq(len(open(_data("LOADLOGO.DAT"), "rb").read()), len(d), "LOADLOGO same size")


def test_edit0_bank():
    b = popdata.SpriteBank(_data("EDIT0-0.DAT"))
    eq(b.count, 81, "EDIT0 sprite count")
    dims = {}
    for i in range(b.count):
        w, h, px = b.decode(i)          # raises on any malformed stream
        dims[(w, h)] = dims.get((w, h), 0) + 1
    eq(dims, {(26, 26): 76, (6, 6): 4, (6, 5): 1}, "EDIT0 dimensions")
    eq(struct.unpack_from("<H", b.data, 8 + 8 * b.count)[0], 82, "sub-file count word")
    # The .TAB predates sprite 0: its record 0 is the empty sentinel and every
    # later record sits exactly 656 (header) + 41 (sprite 0's stream + 0x7F)
    # bytes before the PSFB's own offset. A prediction the TAB never states.
    recs = _tab16(_data("EDIT0-0.TAB"))
    eq(recs[0], (0, 0, 0, 0), "TAB record 0 is the sentinel")
    eq(b.entries[1][2] - b.entries[0][2], 41, "sprite 0's stream + trailer")
    for k in range(1, len(recs)):
        off, w, h, z = recs[k]
        eq((w, h, off + 656 + 41, z), (b.entries[k][0], b.entries[k][1], b.entries[k][2], 0),
           "EDIT0 TAB record %d" % k)


def _covered(d, off, w, h):
    """Literal-run bytes of one PSFB stream (their VALUES), and the pixel count."""
    vals, p, n = [], off, 0
    for _ in range(h):
        while True:
            c = d[p]
            p += 1
            if c == 0:
                break
            if c >= 0x80:
                continue
            vals += d[p:p + c]
            n += c
            p += c
    return vals, n


def test_shadow_banks():
    m = popdata.SpriteBank(_data("MSHAD0-0.DAT"))
    eq(m.count, 80, "MSHAD0 sprite count")
    small = []
    for i in range(m.count):
        w, h, off = m.entries[i]
        m.decode(i)
        vals, n = _covered(m.data, off, w, h)
        check(n > 0 and set(vals) == {0}, "MSHAD0 %d: literal runs carry index 0 only" % i)
        if i % 5 == 0:
            small.append(w * h)
    check(max(small) <= 12, "every 5th MSHAD0 mask is the tiny base blob")
    for k in range(16):
        areas = [m.entries[5 * k + j][0] * m.entries[5 * k + j][1] for j in range(1, 5)]
        check(areas == sorted(areas), "MSHAD0 heading %d grows with length" % k)
    recs = _tab16(_data("MSHAD0-0.TAB"))
    eq(recs[0], (0, 0, 0, 0), "MSHAD0 TAB sentinel")
    for k in range(1, len(recs)):
        off, w, h, _z = recs[k]
        eq((w, h, off + 8 + 8 * m.count), m.entries[k - 1], "MSHAD0 TAB record %d" % k)
    s = popdata.TabSpriteBank(_data("SHAD0-0.DAT"), _data("SHAD0-0.TAB"), rec=6)
    eq(s.count, 81, "SHAD0 TAB records")
    eq(s.entries[0], (0, 0, 0), "SHAD0 TAB sentinel")
    for k in range(1, s.count):
        w, h, off = s.entries[k]
        s.decode(k)
        vals, n = _covered(s.data, off, w, h)
        check(n > 0 and set(vals) == {0}, "SHAD0 %d: colourless mask" % k)


def test_font5_is_an_earlier_f00t5():
    a = popdata.SpriteBank(_data("font5-0.dat"))
    b = popdata.SpriteBank(_data("f00t5-0.dat"))
    eq((a.count, b.count), (225, 224), "glyph counts")
    da = [a.decode(i) for i in range(a.count)]
    db = [b.decode(i) for i in range(b.count)]
    same = [i for i in range(95) if da[i] == db[i]]
    eq(sorted(set(range(95)) - set(same)), [ord("{") - 32, ord("|") - 32],
       "printable ASCII identical except { | (braces vs mouse icons)")
    eq([i + 32 for i in range(95, 129) if da[i] != db[i]], [], "0x7f..0xa0 identical")
    eq([i + 32 for i in range(129, 224) if da[i + 1] != db[i]], [202, 234],
       "font5 has one extra slot at 0xa1, so 0xa1..0xff sit one later (and only "
       "E/e-circumflex were redrawn)")


def test_levlspec_records():
    d = open(_data("LEVLSPEC.DAT"), "rb").read()
    eq(len(d), 31 * 437, "LEVLSPEC = 31 x 437")
    # Non-zero runs recur with the record stride (81 -> 518 -> 955 ...).
    check(d[81] != 0 and d[81 + 437] != 0 and d[81 + 2 * 437] != 0, "stride 437")


def test_leftovers_never_named_by_an_exe():
    # The searches behind "no shipped exe opens it": case-insensitive, ASCII
    # and UTF-16LE, over the whole PE. (A name BUILT from a format string would
    # escape this — the format strings were enumerated separately; see the doc.)
    gone = ["edit0", "mshad", "shad0-", "font5", "font%d", "levlspec", "loadlogo",
            "blkclrs", "blksides", "bridges.dat", "cpwal", "interp.dat", "prt0", "uk.map",
            "editor.dat"]
    used = ["loadlog2.dat", "rd%s%03d", "montype_", "d3d\\sun.png", "d3d\\pls.png",
            "d3d\\ring.png", "d3d\\insect.png", "d3d\\tst1.bmp"]
    for exe in EXES:
        blob = open(os.path.join(GAME, exe), "rb").read().lower()
        for s in gone:
            for enc in ("ascii", "utf-16-le"):
                check(s.encode(enc) not in blob, "%s names %s (%s)" % (exe, s, enc))
    d3d = open(os.path.join(GAME, "D3DPopTB.exe"), "rb").read().lower()
    for s in used:
        check(s.encode() in d3d, "D3DPopTB.exe names %s" % s)


def test_gamedata_reproducible():
    with tempfile.TemporaryDirectory() as tmp:
        cma.main(GAME, tmp)
        for root, _ds, fs in os.walk(os.path.join(tmp, "misc")):
            for f in fs:
                rel = os.path.relpath(os.path.join(root, f), tmp)
                committed = os.path.join(GAMEDATA, rel)
                check(os.path.exists(committed), "gamedata/%s committed" % rel)
                eq(open(committed, "rb").read(), open(os.path.join(root, f), "rb").read(),
                   "gamedata/%s matches a fresh conversion" % rel)


def main():
    test_playlist_grammar()
    test_logo_mask()
    real = [test_real_playlist_and_logo, test_edit0_bank, test_shadow_banks,
            test_font5_is_an_earlier_f00t5, test_levlspec_records,
            test_leftovers_never_named_by_an_exe, test_gamedata_reproducible]
    if os.path.isdir(GAME):
        for t in real:
            t()
    else:
        skips[0] += len(real)
    print("test_misc_art: %d checks passed, %d skipped" % (checks[0], skips[0]))


if __name__ == "__main__":
    main()
