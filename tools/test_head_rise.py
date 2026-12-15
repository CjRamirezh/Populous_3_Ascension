#!/usr/bin/env python3
"""Hold sim/Worship.gd's head RISE constants to D3DPopTB.exe's own bytes.

docs/engine/decodes/head_rise.md (audit R3, the brown disc at every tutorial
obelisk). Skips when the extracted game is absent. Each check reads the
instruction the decode names and compares it to the value Worship.gd carries;
the last block perturbs each expectation by one and requires a failure, so the
test is shown to bite.
"""
import os, re, struct, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXE = os.path.join(ROOT, "oldgamefiles/extracted/D3DPopTB.exe")
if not os.path.exists(EXE):
    print("test_head_rise: SKIP (no D3DPopTB.exe)")
    sys.exit(0)
import pefile

pe = pefile.PE(EXE, fast_load=True)
BASE = pe.OPTIONAL_HEADER.ImageBase


def at(va, n):
    return pe.get_data(va - BASE, n)


src = open(os.path.join(ROOT, "sim/Worship.gd")).read()


def const(name):
    m = re.search(r"^const %s := (-?(?:0x)?[0-9a-fA-F]+)" % name, src, re.M)
    return int(m.group(1), 0)


def expectations(w):
    """(label, observed, expected) rows for one reading of Worship.gd."""
    rows = []
    # 0x4a5fc9: jmp [eax*4 + 0x4a61bc], eax = subtype - 1 -> subtype 9's arm.
    tbl = struct.unpack("<19I", at(0x4a61bc, 76))
    rows.append(("subtype 9's create arm", tbl[9 - 1], 0x4a5fd0))
    # 0x4a5fed: cmp dword [0x89d188], 2 ; ja 0x4a6006
    rows.append(("load-turn compare", at(0x4a5fed, 8), bytes.fromhex("833d88d18900") + bytes([w["RISE_LOAD_TURNS"]]) + b"\x77"))
    # 0x4a601a: mov byte [esi+0x2c], 0xb  (state RISE)
    rows.append(("state 0xb store", at(0x4a601a, 4), bytes.fromhex("c6462c0b")))
    # the rate word and its negation for state 0xb
    rate = struct.unpack("<h", at(0x5a79b0 + 24 * 9 + 0xc, 2))[0]
    rows.append(("rate word", rate, -w["RISE_RATE"]))
    rows.append(("neg ax at 0x4a88b6", at(0x4a88b6, 3), bytes.fromhex("66f7d8")))
    # depth by kind: the init's jump table 0x4a8940 -> mov eax, imm32
    tbl = struct.unpack("<4I", at(0x4a8940, 16))
    for kind, name in ((1, "SINK_LIMIT_OBELISK"), (2, "SINK_LIMIT_STONE_HEAD"), (3, "SINK_LIMIT_OTHER"), (4, "SINK_LIMIT_OTHER")):
        a = tbl[kind - 1]
        op = at(a, 5)
        rows.append(("depth kind %d" % kind, (op[0], struct.unpack("<i", op[1:])[0]), (0xb8, w[name])))
    dflt = at(0x4a88d6, 5)
    rows.append(("depth default", struct.unpack("<i", dflt[1:])[0], w["SINK_LIMIT_OTHER"]))
    # gargoyle wait: mov word [esi+0x7c], 0x80
    rows.append(("gargoyle wait", at(0x4a88a8, 6), bytes.fromhex("66c7467c") + struct.pack("<H", w["SINK_DELAY_GARGOYLE"])))
    # the dirt flag set by the init, and cleared when the rise reaches >= 0
    rows.append(("dirt flag set", at(0x4a8899, 7), bytes.fromhex("814e1400004000")))
    rows.append(("rise end test", at(0x4a89cf, 3), bytes.fromhex("6685c0")))
    rows.append(("rise end jl", at(0x4a89d2, 2), bytes.fromhex("0f8c")))
    rows.append(("dirt flag cleared", at(0x4a89d8, 7), bytes.fromhex("8166" "14ffffbfff")))
    return rows


w = {n: const(n) for n in ("RISE_RATE", "RISE_LOAD_TURNS", "SINK_LIMIT_OBELISK",
                           "SINK_LIMIT_STONE_HEAD", "SINK_LIMIT_OTHER", "SINK_DELAY_GARGOYLE")}
fails = 0
passed = 0
for label, got, want in expectations(w):
    if got == want:
        passed += 1
    else:
        fails += 1
        print("FAIL %s: exe %r, ours %r" % (label, got, want))

# Perturbation: every constant moved by one must break at least one row.
for n in w:
    pw = dict(w)
    pw[n] += 1
    if all(g == x for _, g, x in expectations(pw)):
        fails += 1
        print("FAIL perturbing %s by +1 broke nothing" % n)
    else:
        passed += 1

print("test_head_rise: %d passed, %d failed" % (passed, fails))
sys.exit(1 if fails else 0)
