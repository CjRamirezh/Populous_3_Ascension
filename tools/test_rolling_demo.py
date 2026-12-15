#!/usr/bin/env python3
"""Tests for tools/rolling_demo.py (docs/formats/rolling-demo.md).

Self-contained: the vectors below are bytes of the shipped RD001GP.DAT,
RD001CP.DAT, RD003CP.DAT and RD001GM.VER, plus synthetic snapshots. When the
extracted game is present the six shipped replays are checked as well — the
predictions those checks make are ones the files never state.
"""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rolling_demo as R

FAILS = []
PASSES = [0]


def check(cond, msg):
    if cond:
        PASSES[0] += 1
    else:
        FAILS.append(msg)
        print("FAIL:", msg)


# RD001GP.DAT, whole (128 bytes).
GP1 = bytes.fromhex(
    "710300001200010060585c008903000000000000fb0600007b00790300001200010060585c00"
    "910300002100fc004c1403005700a4040000120001007fcce600bc0400000000000000000000"
    "1e00a50400001200010075cce600bd04000000000000000000001e001a06000000000000ffff"
    "ffff00000000600300001a060000")
# RD001CP.DAT, first three records.
CP1 = bytes.fromhex(
    "6d03000008000a04283daa1500003b016e03000008000a04283daa1500003c016f0300000800"
    "0a04283daa1500003d01")
# RD003CP.DAT, last 32 bytes: a camera key, the {turn, 0, 0, 0xff} release, and
# a sentinel whose length word is 0xff.
CP3_TAIL = bytes.fromhex(
    "ed2d000008000a04a1f5813c0000a805ef2d0000000000ffffffffff000000ff"[:64])
VER1 = bytes.fromhex(
    "6a00000046473100cc147281442e7181302561000100000000000000cc147281010000005365"
    "7020333020313939382031363a33353a34390000000098f6ea0000000000")


def test_gp_stream():
    recs, foot = R.read_stream(GP1, footer=True)
    check(foot == (864, 1562), "GP footer {start, end} = (864, 1562)")
    check([r["turn"] for r in recs] == [881, 889, 1188, 1189, 1562],
          "GP: four orders then the terminator at the end turn")
    check(recs[-1]["kind"] == 0 and recs[-1]["len"] == 0, "GP terminator: kind 0, no payload")
    check(all(r["kind"] == R.KIND_ORDER and r["len"] == 18 for r in recs[:-1]),
          "GP: every order record is kind 1 with an 18-byte payload")
    o = R.orders(recs)
    check([x["id"] for x in o] == [0x7b, 0x57, 0x1e, 0x1e], "GP order ids 0x7b 0x57 0x1e 0x1e")
    check(o[0]["b"] == 0x6fb and o[0]["a"] == 0, "0x7b: a = Ctrl 0, b = thing 1787")
    check(o[1]["a"] == 0x00fc0021 and o[1]["b"] == 0x0003144c,
          "0x57: a = kind 0x21 | thing 252 << 16, b = cell bytes + flags")
    check(o[0]["stamp"] - o[0]["turn"] == 24, "the order's own stamp is its INPUT turn (888 at the snapshot, +17)")
    n = R.check_nibbles(o[0]["check"])
    check((n["rng"], n["pop"], n["free_lo_idx"], n["free_lo_sum"], n["free_hi_idx"], n["free_hi_sum"])
          == (0, 6, 8, 5, 0xc, 5), "FUN_004439d0's word split nibble by nibble")
    check(o[0]["check"] >> 24 == 0, "the check word's top byte is always 0")


def test_cp_stream():
    recs, foot = R.read_stream(CP1)
    check(foot is None, "CP has no footer")
    c = R.cameras(recs)
    check(len(c) == 3 and c[0] == {"turn": 877, "flags": 4, "x": 0x3d28, "y": 0x15aa,
                                   "zoom8": 0, "bearing": 0x13b},
          "CP kind 10: {u16 x, u16 y, s16 zoom*8, u16 bearing}, flags in arg")
    check([k["bearing"] for k in c] == [0x13b, 0x13c, 0x13d], "CP: one key a turn, bearing stepping")
    recs3, _ = R.read_stream(CP3_TAIL)
    check(len(recs3) == 2 and recs3[1]["kind"] == 0 and recs3[1]["arg"] == 0xff,
          "CP tail: a camera key, then the {turn, 0, 0, 0xff} marker; the sentinel stops the read")
    check(R.cameras(recs3)[0]["turn"] == 0x2ded, "CP tail key turn")


def test_ver():
    v = R.read_ver(VER1)
    check(v["version"] == 0x6a, "GM.VER: snapshot version 0x6a (migrated by 0x428120)")
    check(v["name"] == "FG1", "GM.VER: name FG1")
    check(v["build"] == "Sep 30 1998 16:35:49", "GM.VER: the September build stamp")


def _snap():
    return bytearray(R.SNAP_SIZE)


def _put(b, addr, fmt, v):
    struct.pack_into(fmt, b, addr - R.SNAP_BASE, v)


def test_snapshot_synthetic():
    try:
        R.Snapshot(b"\0" * 100)
        check(False, "a short snapshot is refused")
    except ValueError:
        check(True, "a short snapshot is refused")
    b = _snap()
    _put(b, R.RNG, "<I", 0x3d59c150)
    _put(b, R.GAME_TURN, "<I", 864)
    _put(b, R.CELLS + 16 * (5 + 128 * 7) + 4, "<h", 321)
    k = 1787
    a = R.POOL + R.THING * k
    _put(b, a + 0x24, "<H", k)
    _put(b, a + 0x2a, "<B", 1)
    _put(b, a + 0x2b, "<B", 7)
    _put(b, a + 0x2f, "<b", 0)
    _put(b, a + 0x3d, "<H", 14845)
    _put(b, a + 0x3f, "<H", 5275)
    _put(b, a + 0x26, "<H", 0x1234)
    _put(b, a + 0x7a, "<B", 0x81)
    p0 = R.PLAYERS
    _put(b, p0 + 0x89d, "<I", a + R.POINTER_DELTA)     # a September-build pointer
    _put(b, p0 + 0x91d, "<i", 11)
    _put(b, p0 + 0x94d, "<i", 777)
    _put(b, R.LEVEL_RECORD + 0x14 + 3, "<B", 0x24)     # charges 4, high nibble ignored
    _put(b, R.LEVEL_RECORD + R.LEVEL_RECORD_STRIDE + 0x14 + 3, "<B", 2)
    s = R.Snapshot(bytes(b))
    check(s.summary()["rng"] == 0x3d59c150 and s.summary()["game_turn"] == 864, "RNG and the game turn")
    check(s.altitudes()[5 + 128 * 7] == 321, "cell i = x + 128 y, altitude at +4")
    th = s.things()
    check(len(th) == 1 and th[0]["idx"] == k, "only a thing with a TYPE byte is live (0x4ee300)")
    check(th[0]["angle"] == 0x234, "angle = +0x26 & 0x7ff")
    check(th[0]["groups"] == 0x81, "+0x7a: selected bit and group bits")
    pl = s.player(0)
    check(pl["shaman"] == k, "a stored pointer is rebased by POINTER_DELTA onto the pool")
    check(pl["population"] == 11 and pl["mana"] == 777, "player +0x91d and +0x94d")
    check(pl["charges"][3] == 4 and s.player(1)["charges"][3] == 2, "charges: low nibbles, 56-byte stride")
    check(s.thing_of_pointer(a + R.POINTER_DELTA + 1) is None, "a pointer off a record boundary is not a thing")
    check(s.thing_of_pointer(0) is None, "a null pointer is nobody")


def test_shipped():
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "oldgamefiles", "extracted")
    rd, lv = os.path.join(root, "rddata"), os.path.join(root, "levels")
    if not os.path.isdir(rd):
        print("  (skip: no extracted rddata)")
        return
    want_level = {1: "levl2004.dat", 2: "levl2004.dat", 3: "levl2004.dat",
                  4: "levl2010.dat", 5: "levl2013.dat", 6: "levl2023.dat"}
    for n in range(1, 7):
        r = R.load_replay(rd, n)
        s = r["snap"]
        summ = s.summary()
        start, end = r["footer"]
        check(start == summ["game_turn"], "RD%d: the GP footer's start is the snapshot's turn" % n)
        check(r["gp"][-1]["turn"] == end and r["gp"][-1]["kind"] == 0,
              "RD%d: the terminator sits at the footer's end turn" % n)
        o = R.orders(r["gp"])
        check(all(x["id"] in R.ORDER_NAMES for x in o), "RD%d: every order id is a known one" % n)
        # The check word's population nibble at the FIRST order equals the
        # snapshot's own (followers + buildings) & 0xf: a 1-in-16 chance each.
        pop = sum(p["population"] + p["buildings"] for p in summ["players"] if p["in_play"])
        check(R.check_nibbles(o[0]["check"])["pop"] == pop & 0xf,
              "RD%d: order 1's pop nibble = the snapshot's population" % n)
        # Live people per owner = each player's +0x91d.
        th = s.things()
        for p, pl in enumerate(summ["players"]):
            cnt = sum(1 for t in th if t["type"] == 1 and t["owner"] == p)
            check(cnt == pl["population"], "RD%d: player %d's people = +0x91d (%d)" % (n, p, cnt))
            if pl["shaman"] is not None:
                sh = s.thing(pl["shaman"])
                check(sh["type"] == 1 and sh["subtype"] == 7 and sh["owner"] == p,
                      "RD%d: player %d's shaman pointer lands on her" % (n, p))
        c = R.cameras(r["cp"])
        p0 = summ["players"][0]
        check((c[0]["x"], c[0]["y"]) == (p0["cam_x"], p0["cam_y"]),
              "RD%d: the first camera key is the snapshot's camera" % n)
        for x in o:
            if x["id"] == 0x7b:
                t = s.thing(x["b"] & 0xffff)
                check(t["type"] == 1 and t["owner"] == 0, "RD%d: 0x7b names one of OUR people" % n)
            if x["id"] in (0x60, 0x67):
                t = s.thing((x["a"] if x["id"] == 0x60 else x["b"]) & 0xffff)
                check(t["type"] == 4 and t["owner"] == 0, "RD%d: 0x%x names one of our VEHICLES" % (n, x["id"]))
        if os.path.isdir(lv):
            ranked = R.identify_level(s.altitudes(), lv)
            check(ranked[0][1] == want_level[n], "RD%d is played on %s" % (n, want_level[n]))
            check(R.header_theme(lv, ranked[0][1]) == summ["theme"],
                  "RD%d: the snapshot's theme copy 0x96ead0 = the level header's +96" % n)


if __name__ == "__main__":
    test_gp_stream()
    test_cp_stream()
    test_ver()
    test_snapshot_synthetic()
    test_shipped()
    print("rolling_demo: %d passed, %d failed" % (PASSES[0], len(FAILS)))
    sys.exit(1 if FAILS else 0)
