#!/usr/bin/env python3
"""Tests for tools/unsourced_scan.py — the census of uncited Faithful code.

    python3 tools/test_unsourced_scan.py

Self-contained: builds a throwaway project root with one sim/ file and no
gamedata/, so it needs nothing from oldgamefiles/ or the real tree.

The fixture holds one CITED and one UNCITED constant, one cited and one
uncited function, an Ascension-gated block, an OURS function and a function
whose citation sits in its section banner. Each assertion is checked against
a perturbation (the citation deleted) so the test can fail.
"""
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unsourced_scan as us  # noqa: E402

FIXTURE = """extends RefCounted

# The cited constant: read at 0x4d3b3f.
const CITED := 37
""" + "".join("var _pad_a%d := false\n" % i for i in range(10)) + """
const UNCITED := 41
""" + "".join("var _pad_b%d := false\n" % i for i in range(10)) + """


# Cited in its header: FUN_004055f0.
func cited_fn(x: int) -> int:
	return x * 23
""" + "".join("var _pad_c%d := false\n" % i for i in range(10)) + """


func uncited_fn(x: int) -> int:
	var y := x + 19
	if rules() == "ascension":
		y += 77
	return y
""" + "".join("var _pad_d%d := false\n" % i for i in range(10)) + """

# OURS: our own helper, not a decode.
func ours_fn() -> int:
	return 55


# =============================================================================
# A SECTION — think 0x50d1a0
# =============================================================================


func banner_fn() -> int:
	return 91
"""


def scan_text(text: str):
    with tempfile.TemporaryDirectory() as root:
        os.makedirs(os.path.join(root, "sim"))
        with open(os.path.join(root, "sim", "Fixture.gd"), "w") as f:
            f.write(text)
        funcs = us.scan(root, main="NoMain.gd", const_names=set())
    return {f.name: f for f in funcs}


FAILS = 0


def check(cond, msg):
    global FAILS
    if not cond:
        FAILS += 1
        print("FAIL:", msg)


def lit_tokens(f):
    return [tok for _, tok, _ in f.uncited_literals]


def main():
    fs = scan_text(FIXTURE)
    mod = fs["<module>"]
    check("37" not in lit_tokens(mod), "a constant cited in its comment is cited")
    check("41" in lit_tokens(mod), "a constant with no citation nearby is uncited")
    check(fs["cited_fn"].cited and not fs["cited_fn"].uncited_literals,
          "a function cited in its header is cited, and so are its literals")
    u = fs["uncited_fn"]
    check(not u.cited, "a function with no citation is uncited")
    check("19" in lit_tokens(u), "its literal is uncited")
    check("77" not in lit_tokens(u), "a literal under an Ascension gate is skipped")
    check(fs["ours_fn"].ascension, "an OURS header marks the function Ascension/ours")
    check(fs["banner_fn"].cited and fs["banner_fn"].banner_cited,
          "a citation in the section banner covers the function under it")
    # The report runs and lists the uncited function and constant.
    rep = us.report(list(fs.values()), 10)
    check("uncited_fn" in rep and "`41`" in rep, "the report lists the uncited rows")

    # Perturbations: remove each citation and the verdict must flip.
    p1 = scan_text(FIXTURE.replace("read at 0x4d3b3f", "read somewhere"))
    check("37" in lit_tokens(p1["<module>"]),
          "perturbed: the constant loses its citation -> uncited")
    p2 = scan_text(FIXTURE.replace("FUN_004055f0", "some routine"))
    check(not p2["cited_fn"].cited, "perturbed: the header loses its address -> uncited")
    p3 = scan_text(FIXTURE.replace("think 0x50d1a0", "think somewhere"))
    check(not p3["banner_fn"].cited, "perturbed: the banner loses its address -> uncited")
    # Every citation kind is recognised.
    c = us.Citer({"HUT1_SPROG_TIME"})
    for text, kind in [("at 0x0043b180", "addr"), ("FUN_00497030", "addr"),
                       ("[0x89d188]", "addr"), ("docs/engine/combat.md", "doc"),
                       ("INFERRED from footage", "marker"), ("ESTIMATED", "marker"),
                       ("HUT1_SPROG_TIME", "const")]:
        check(c.kind(text) == kind, f"citation kind {kind!r} for {text!r}")
    check(c.kind("0x1ff and 0x7ff") == "", "a small mask is not an address")

    if FAILS:
        print(f"test_unsourced_scan: {FAILS} FAILED")
        return 1
    print("test_unsourced_scan: all passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
