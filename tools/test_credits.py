#!/usr/bin/env python3
"""Tests for tools/convert_credits.py (FUN_004a99d0's parse of credits.txt,
docs/formats/credits.md).

    python3 tools/test_credits.py

The vectors are built here; when the extracted game is present the committed
gamedata/credits.json must equal a fresh conversion (CLAUDE.md rule 3).
"""
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import convert_credits as cc  # noqa: E402

GAME = os.path.join(HERE, "..", "oldgamefiles", "extracted")
GAMEDATA = os.path.join(HERE, "..", "gamedata")
checks = [0]


def eq(a, b, what):
    checks[0] += 1
    if a != b:
        print("FAIL %s: %r != %r" % (what, a, b))
        sys.exit(1)


B = cc.STRING_BASE
# An id line, then names: the id goes on the node the names open.
eq(cc.parse(b"1\r\nAl\r\nBo\r\n"), [[B + 1, "Al"], [0, "Bo"], [0, None]], "id + two names")
# Blank lines make no node; a line of spaces is a node of spaces.
eq(cc.parse(b"\r\n\r\n  \r\n\r\nX\r\n"), [[0, "  "], [0, "X"], [0, None]], "blank vs spaces")
# Multi-digit ids; the id lands on the CURRENT node even after text.
eq(cc.parse(b"107\r\nZ"), [[B + 107, "Z"]], "three digits, no final CR")
eq(cc.parse(b"Ab3c\r\n"), [[B + 3, "Abc"], [0, None]], "a digit mid-line is an id")
# LF and other controls are skipped; bytes >= 0x80 are Latin-1 code units.
eq(cc.parse(b"A\nB\tC\xe9\r\n"), [[0, "ABCé"], [0, None]], "controls skipped, latin-1")
# 16-bit add.
eq(cc.parse(b"65535\r\n")[0][0], (65535 + B) & 0xFFFF, "u16 wrap")
# A second id line before any text overwrites the first.
eq(cc.parse(b"1\r\n2\r\nN\r\n")[0], [B + 2, "N"], "second id overwrites")

src = os.path.join(GAME, "data", "credits.txt")
if os.path.exists(src):
    with tempfile.TemporaryDirectory() as td:
        fresh = cc.convert(GAME, td)
        with open(os.path.join(td, "credits.json"), "rb") as a, \
                open(os.path.join(GAMEDATA, "credits.json"), "rb") as b:
            eq(a.read(), b.read(), "committed credits.json == fresh conversion")
    nodes = fresh["nodes"]
    eq(len(nodes), 280, "node count")
    eq(nodes[0], [B, "  "], "first node: lang 1071 'Production' over a spaces line")
    eq(nodes[1], [B + 1, "Richard Leinfellner"], "second node")
    eq(max(i for i, _ in nodes) - B, 107, "highest id")
else:
    print("test_credits: extracted game absent, real-file checks skipped")
print("test_credits: %d checks passed" % checks[0])
