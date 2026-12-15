#!/usr/bin/env python3
"""Assertions for the computer-player AI decode.

Two halves, deliberately kept apart:

  * things that hold on a CLEAN CHECKOUT -- the committed opcode table and the
    committed listings in gamedata/ai/.
  * things that need the original game, which SKIP when oldgamefiles/ is
    absent.  These are the ones that matter most, because they include the
    HELD-OUT set: the 18 cpscr scripts in the Undiscovered Worlds expansion's
    levluw/ directory, which no decoder in this project was ever tuned on.

Run directly, or via tools/run_tests.sh which invokes it after the Godot suite.
"""

import glob
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PROJ = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import dump_ai_scripts as D          # noqa: E402

def _find_game():
    """oldgamefiles/ is gitignored and lives at the top of the real checkout,
    not in the git worktrees agents run from, so walk up looking for it."""
    root = os.environ.get("POP_GAME_ROOT")
    cands = [root] if root else []
    d = PROJ
    for _ in range(8):
        cands.append(d)
        parent = os.path.dirname(d)
        if parent == d:
            break
        d = parent
    for c in cands:
        if c and os.path.isdir(os.path.join(c, "oldgamefiles", "extracted",
                                            "levels")):
            return (os.path.join(c, "oldgamefiles", "extracted"),
                    os.path.join(c, "oldgamefiles", "expansion"))
    return (os.path.join(PROJ, "oldgamefiles", "extracted"),
            os.path.join(PROJ, "oldgamefiles", "expansion"))


GAME, EXPANSION = _find_game()

CAMPAIGN = os.path.join(GAME, "levels")
# The expansion's levels: oldgamefiles/expansion/levluw on an older local
# layout, or inside the extracted game itself (oldgamefiles/extracted/levluw,
# where the GOG install puts them and convert_uw_levels.py reads them).
HELD_OUT = next((d for d in (os.path.join(EXPANSION, "levluw"),
                             os.path.join(GAME, "levluw")) if os.path.isdir(d)),
                os.path.join(EXPANSION, "levluw"))

passed = failed = skipped = 0
SCRIPT_GLOB = "[Cc][Pp][Ss][Cc][Rr]*.[Dd][Aa][Tt]"
ATTRS_GLOB = "[Cc][Pp][Aa][Tt][Rr]*.[Dd][Aa][Tt]"


def check(cond, msg):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("  FAIL: %s" % msg)
    return cond


def eq(a, b, msg):
    check(a == b, "%s (got %r, expected %r)" % (msg, a, b))


def skip(msg):
    global skipped
    skipped += 1
    print("  SKIP: %s" % msg)


def level_of(path):
    return int(re.search(r"(\d+)", os.path.basename(path)).group(1))


# --------------------------------------------------------------------------
def test_opcode_table():
    print("\n[ai_opcodes.json -- the interpreter's command table]")
    path = os.path.join(HERE, "ai_opcodes.json")
    if not os.path.exists(path):
        return skip("no ai_opcodes.json")
    with open(path) as fh:
        doc = json.load(fh)
    eq(doc["command_base"], 1028, "DO commands start at token 1028")
    eq(doc["command_count"], 196, "196 slots in the jump table at 0x0048e770")
    cmds = doc["commands"]
    eq(len(cmds), 196, "one entry per slot")
    eq(sorted(int(k) for k in cmds), list(range(1028, 1028 + 196)),
       "tokens are contiguous 1028..1223")
    impl = [v for v in cmds.values() if v["source"] != "unimplemented"]
    eq(len(impl), 168, "168 slots have a real handler")
    eq(sum(1 for v in impl if v["arity"] is None), 0,
       "every implemented command has an operand count")
    eq(doc["unresolved"], [], "nothing left unresolved")
    for k, v in cmds.items():
        if v["arity"] is not None:
            check(0 <= v["arity"] <= 13, "token %s arity %s in range"
                  % (k, v["arity"]))
    # Every handler address must sit in .text, and the unimplemented ones must
    # all share the switch's single default arm.
    default = {v["handler"] for v in cmds.values()
               if v["source"] == "unimplemented"}
    eq(len(default), 1, "the unimplemented slots share one default arm")
    for v in impl:
        check(v["handler"] not in default,
              "implemented handler 0x%08x is not the default arm" % v["handler"])


def _decode_dir(d, label, opcodes, tokens, internals):
    """Disassemble every script in `d`; return per-file results."""
    out = []
    for p in sorted(glob.glob(os.path.join(d, SCRIPT_GLOB))):
        with open(p, "rb") as fh:
            data = fh.read()
        s = D.Script(data, tokens, internals)
        dis = D.Disassembler(s, opcodes)
        lines = dis.run()
        last_nz = max((i for i, w in enumerate(s.codes) if w), default=-1)
        out.append(dict(path=p, name=os.path.basename(p), script=s, dis=dis,
                        lines=lines, consumed=dis.p, prefix=last_nz + 1))
    return out


def test_corpus(d, label, expect_files):
    print("\n[%s]" % label)
    if not os.path.isdir(d):
        return skip("%s not present" % d)
    tokens, internals = D.load_symbols()
    opcodes = D.load_opcodes()
    if not opcodes:
        return skip("no ai_opcodes.json, nothing to validate against")
    res = _decode_dir(d, label, opcodes, tokens, internals)
    eq(len(res), expect_files, "%s: script count" % label)
    if not res:
        return
    for r in res:
        # The decisive structural property. The disassembler now takes every
        # operand count from the interpreter, so landing exactly on the end of
        # the non-zero prefix is a prediction, not a fitted result.
        eq(r["consumed"], r["prefix"],
           "%s: consumed exactly the non-zero prefix of Codes[]" % r["name"])
        eq(r["dis"].errors, [], "%s: no parse errors" % r["name"])
        eq(r["dis"].arity_mismatches, [],
           "%s: no operand count disagreed with the interpreter" % r["name"])
        eq(r["script"].version, 12, "%s: SCRIPT_VERSION is 12" % r["name"])
        depth = 0
        low = 0
        for line in r["lines"]:
            t = line.strip()
            if t == "{":
                depth += 1
            elif t == "}":
                depth -= 1
                low = min(low, depth)
        eq(depth, 0, "%s: braces balance" % r["name"])
        eq(low, 0, "%s: never closes more blocks than it opens" % r["name"])
    return res


def test_every_masks():
    print("\n[EVERY is a bitmask test, not a modulo]")
    tokens, internals = D.load_symbols()
    dirs = [x for x in (CAMPAIGN, HELD_OUT) if os.path.isdir(x)]
    if not dirs:
        return skip("no original game data")
    total = pow2 = 0
    for d in dirs:
        for p in sorted(glob.glob(os.path.join(d, SCRIPT_GLOB))):
            with open(p, "rb") as fh:
                data = fh.read()
            s = D.Script(data, tokens, internals)
            c = s.codes
            for i, w in enumerate(c):
                if w != 1005 or i + 1 >= len(c):
                    continue
                v = s.const(c[i + 1])
                if v is None:
                    continue
                total += 1
                if v >= 0 and ((v + 1) & v) == 0:
                    pow2 += 1
    # The interpreter does `test [Fields[op1]+4], turn+offset / jne skip`, so
    # operand 1 is an AND mask and must be 2^k-1 for the block to fire on a
    # regular period. Base rate for values of that form in 0..16383 is
    # 14/16384 = 0.085%.
    eq(pow2, total, "all %d EVERY masks are 2^k-1" % total)
    # A floor against a parse that finds nothing. The campaign scripts alone
    # hold 470; with the expansion's levluw (absent from some copies, e.g. the
    # cloud sessions' gamefiles/) there are more than 500.
    floor = 500 if HELD_OUT in dirs else 400
    check(total > floor, "found a meaningful number of EVERY statements (%d, floor %d)"
          % (total, floor))


def test_attribs(d, label, expect_files, expect_blank):
    """The struct offsets are pinned by Name[32] alone: bytes 48..79 can only
    decode as ASCII if Attribs[] is exactly 48 bytes long."""
    print("\n[%s -- cpatr###.dat]" % label)
    if not os.path.isdir(d):
        return skip("%s not present" % d)
    paths = sorted(glob.glob(os.path.join(d, ATTRS_GLOB)))
    eq(len(paths), expect_files, "%s: cpatr file count" % label)
    blank = []
    for p in paths:
        info = D.read_attribs(p)          # raises unless the file is 144 bytes
        name = info["name"]
        base = os.path.basename(p)
        check(len(info["attribs"]) == 48, "%s: 48 attribute bytes" % base)
        if not name and not any(info["attribs"]):
            blank.append(base)            # an all-zero placeholder record
            continue
        # Printable ASCII is the whole point: bytes 48..79 could only read as
        # text if Attribs[] is exactly 48 bytes. The campaign names are all
        # "Doc NNN"; the expansion's designers used real ones ("Soul Survivor
        # (RED)"), so do not assert the convention, only the encoding.
        check(bool(name) and all(32 <= ord(ch) < 127 for ch in name),
              "%s: Name[32] is printable ASCII (%r)" % (base, name))
    eq(sorted(blank), sorted(expect_blank),
       "%s: all-zero placeholder records" % label)


def test_stub_correspondence():
    """A prediction neither file states.

    cpatr's Spare1 at 0x88 is read as the level index. On 9 of the 58 campaign
    files it does not equal the filename's number -- and those 9 are exactly
    the 8 levels whose cpscr is a stub, plus level 81 (one of the two files
    with a short Codes[]). Two halves of the format, decoded separately,
    agree about which levels are anomalous.
    """
    print("\n[cpatr/cpscr agree about which levels are anomalous]")
    if not os.path.isdir(CAMPAIGN):
        return skip("no original game data")
    tokens, internals = D.load_symbols()
    opcodes = D.load_opcodes()
    stubs = set()
    for p in sorted(glob.glob(os.path.join(CAMPAIGN, SCRIPT_GLOB))):
        s, dis, lines = D.disassemble(p, tokens, internals, opcodes)
        if len(lines) < 20:
            stubs.add(level_of(p))
    eq(sorted(stubs), [80, 82, 83, 84, 101, 112, 120, 122],
       "the 8 stub scripts")
    mism = set()
    for p in sorted(glob.glob(os.path.join(CAMPAIGN, ATTRS_GLOB))):
        if D.read_attribs(p)["index"] != level_of(p):
            mism.add(level_of(p))
    eq(sorted(mism), sorted(stubs | {81}),
       "cpatr Spare1 mismatches are exactly the stub levels plus 81")


def test_arity_agrees_with_data():
    """The interpreter never saw a script; the scripts never saw the exe."""
    print("\n[interpreter arity vs. shipped data]")
    dirs = [(CAMPAIGN, "campaign"), (HELD_OUT, "held-out expansion")]
    dirs = [(d, n) for d, n in dirs if os.path.isdir(d)]
    if not dirs:
        return skip("no original game data")
    tokens, internals = D.load_symbols()
    opcodes = D.load_opcodes()
    for d, name in dirs:
        obs = {}
        for p in sorted(glob.glob(os.path.join(d, SCRIPT_GLOB))):
            s, dis, lines = D.disassemble(p, tokens, internals, opcodes)
            for cmd, ars in dis.cmd_arity.items():
                obs.setdefault(cmd, set()).update(ars)
        agree = 0
        for cmd, ars in sorted(obs.items()):
            want = opcodes.get(cmd)
            check(want is not None,
                  "%s: command token %d has an interpreter arity" % (name, cmd))
            if want is None:
                continue
            eq(sorted(ars), [want],
               "%s: token %d operand count matches the interpreter"
               % (name, cmd))
            agree += 1
        print("   %s: %d distinct commands, %d checked against the exe"
              % (name, len(obs), agree))


def test_operand_types():
    """The other half of what the interpreter gives you, and the sharper test.

    Each handler either pushes an operand word through EvalField -- so it is a
    constant-pool index -- or compares it against language tokens, so it is an
    enum (ON/OFF, a tribe colour, ATTACK_MARKER, ATTACK_BY_BOAT...). Neither
    fact is stated anywhere in the .dat files.

    The base rate is what makes this evidence: 15.5% of all operand-word
    OCCURRENCES in the corpus are tokens rather than pool indices, so a
    classification drawn out of a hat would put thousands of tokens into
    'value' slots. It puts none. (The figure printed below is over DISTINCT
    words per slot, which is a different and much smaller denominator.)
    """
    print("\n[operand types vs. shipped data]")
    dirs = [x for x in (CAMPAIGN, HELD_OUT) if os.path.isdir(x)]
    path = os.path.join(HERE, "ai_opcodes.json")
    if not dirs or not os.path.exists(path):
        return skip("no original game data / no ai_opcodes.json")
    with open(path) as fh:
        doc = json.load(fh)
    kinds = {int(k): v.get("operands", []) for k, v in doc["commands"].items()}
    tokens, internals = D.load_symbols()
    opcodes = D.load_opcodes()

    T_DO = 1006
    seen = {}
    for d in dirs:
        for p in sorted(glob.glob(os.path.join(d, SCRIPT_GLOB))):
            with open(p, "rb") as fh:
                data = fh.read()
            s = D.Script(data, tokens, internals)
            c = s.codes
            for idx, w in enumerate(c):
                if w != T_DO or idx + 1 >= len(c):
                    continue
                cmd = c[idx + 1]
                a = opcodes.get(cmd)
                if a is None:
                    continue
                for k in range(a):
                    if idx + 2 + k < len(c):
                        seen.setdefault((cmd, k), set()).add(c[idx + 2 + k])

    val_slots = enum_slots = 0
    val_words = enum_words = tok_words = all_words = 0
    for (cmd, k), words in sorted(seen.items()):
        ks = kinds.get(cmd, [])
        all_words += len(words)
        tok_words += sum(1 for w in words if w >= 1000)
        if k >= len(ks):
            continue
        kind = ks[k]["kind"]
        if kind == "value":
            val_slots += 1
            for w in words:
                val_words += 1
                check(w < 1000,
                      "%s operand %d is evaluated, so it must be a pool index "
                      "(saw token %d)" % (tokens.get(cmd, cmd), k + 1, w))
        elif kind == "enum":
            enum_slots += 1
            lo, hi = min(ks[k]["tokens"]), max(ks[k]["tokens"])
            for w in words:
                enum_words += 1
                check(w < 1000 or lo <= w <= hi,
                      "%s operand %d is compared against tokens %d..%d "
                      "(saw %d)" % (tokens.get(cmd, cmd), k + 1, lo, hi, w))
    check(val_slots > 100, "checked a real number of value slots (%d)"
          % val_slots)
    check(enum_slots > 20, "checked a real number of enum slots (%d)"
          % enum_slots)
    print("   %d value slots, %d enum slots; %.1f%% of distinct operand words "
          "in the corpus are tokens" % (val_slots, enum_slots,
                                        100.0 * tok_words / max(all_words, 1)))

    # ATTACK is the command the format doc calls out as unexplained.
    atk = kinds.get(1059, [])
    eq(len(atk), 13, "ATTACK has 13 typed operands")
    eq(atk[0]["kind"], "enum", "ATTACK operand 1 is a tribe/player token")
    eq(atk[2]["kind"], "enum", "ATTACK operand 3 is the ATTACK_* target kind")
    eq(atk[8]["kind"], "enum", "ATTACK operand 9 is the ATTACK_* transport")


def test_holes_are_operand_keywords():
    """The 28 slots with no handler are not dropped commands.

    The compiler shares one token space between command names and operand
    keywords, so the jump table has a hole wherever a word can only appear as
    an operand. Every token that some handler compares an operand against is a
    hole -- 13 of 13, against a base rate of 28/196 = 14.3% -- and none of the
    28 is ever used as a DO command in the corpus. The two facts come from
    the jump table and from the handler bodies respectively; neither knows
    about the other.
    """
    print("\n[jump-table holes are operand keywords]")
    path = os.path.join(HERE, "ai_opcodes.json")
    if not os.path.exists(path):
        return skip("no ai_opcodes.json")
    with open(path) as fh:
        doc = json.load(fh)
    cmds = doc["commands"]
    holes = {int(k) for k, v in cmds.items() if v["source"] == "unimplemented"}
    eq(len(holes), 28, "28 slots have no handler")
    named = set()
    for v in cmds.values():
        for o in v.get("operands", []):
            if o["kind"] == "enum":
                named |= set(o["tokens"])
    named -= {1022, 1023}          # ON / OFF sit below the command base
    check(len(named) >= 12, "handlers name a real number of enum tokens (%d)"
          % len(named))
    for t in sorted(named):
        check(t in holes,
              "token %d is compared against as an operand, so it must be a "
              "jump-table hole" % t)

    dirs = [x for x in (CAMPAIGN, HELD_OUT) if os.path.isdir(x)]
    if not dirs:
        return skip("no original game data for the DO-usage half")
    tokens, internals = D.load_symbols()
    used = set()
    for d in dirs:
        for p in sorted(glob.glob(os.path.join(d, SCRIPT_GLOB))):
            with open(p, "rb") as fh:
                data = fh.read()
            s = D.Script(data, tokens, internals)
            c = s.codes
            for i, w in enumerate(c):
                if w == 1006 and i + 1 < len(c):
                    used.add(c[i + 1])
    eq(sorted(holes & used), [],
       "no handler-less token is ever used as a DO command")


# Words a `symbol` operand's switch dispatches on (0x004916f0 / 0x00491570):
# the spell arm (0x4a0..0x4b0, 0x4db..0x4de) and the building arm
# (0x4b7..0x4be, 0x4c2, 0x4c4).  Anything else falls out of the switch.
SYMBOL_CASES = (set(range(0x4a0, 0x4b1)) | set(range(0x4db, 0x4df))
                | set(range(0x4b7, 0x4bf)) | {0x4c2, 0x4c4})


def test_decoded_operands():
    """The 58 slots the kind walk leaves `unclassified`, read by hand.

    Each `how` makes a prediction about the shipped data that a wrong reading
    would break, and the predictions are DIFFERENT per kind, so they cannot
    all pass by accident: a `dest` must be a USER_VAL field (Type 1), a
    `symbol` must be an INTERNAL field (Type 2) whose index lands on the
    handler's switch, a `token` must be one of the handler's tokens, and an
    `eval`/`player` word must be a pool index (or a tribe token).  Swapping
    any two kinds' rows fails at least one shipped occurrence.
    """
    print("\n[decoded operand slots vs. shipped data]")
    path = os.path.join(HERE, "ai_opcodes.json")
    if not os.path.exists(path):
        return skip("no ai_opcodes.json")
    with open(path) as fh:
        cmds = json.load(fh)["commands"]
    unc = dec = 0
    for k, v in cmds.items():
        ops = v.get("operands", [])
        d = v.get("decoded") or [None] * len(ops)
        eq(len(d), len(ops), "token %s decoded list matches its arity" % k)
        for i, o in enumerate(ops):
            if o["kind"] == "unclassified":
                unc += 1
                check(d[i] is not None,
                      "token %s operand %d is unclassified and undecoded"
                      % (k, i))
            if d[i] is not None:
                dec += 1
                check(d[i]["how"] in ("eval", "player", "symbol", "token",
                                      "dest", "raw_value"),
                      "token %s operand %d has a known how" % (k, i))
    eq(unc, 58, "the kind walk leaves 58 slots unclassified")
    eq(dec, 58, "all 58 are decoded")
    dests = sum(1 for v in cmds.values() for x in (v.get("decoded") or [])
                if x and x["how"] == "dest")
    eq(dests, 30, "30 destination slots (28 queries, 1191 has three)")

    dirs = [x for x in (CAMPAIGN, HELD_OUT) if os.path.isdir(x)]
    if not dirs:
        return skip("no original game data for the corpus half")
    tokens, internals = D.load_symbols()
    tok_sets = {(1083, 5): {1087, 1088}, (1084, 6): {1087, 1088},
                (1142, 1): {1022, 1023}}
    seen = {}
    for dd in dirs:
        for p in sorted(glob.glob(os.path.join(dd, SCRIPT_GLOB))):
            with open(p, "rb") as fh:
                data = fh.read()
            s = D.Script(data, tokens, internals)
            c = s.codes
            for idx, w in enumerate(c):
                if w != 1006 or idx + 1 >= len(c):
                    continue
                v = cmds.get(str(c[idx + 1]))
                if not v or not v.get("decoded"):
                    continue
                for i, x in enumerate(v["decoded"]):
                    if x is None or idx + 2 + i >= len(c):
                        continue
                    word = c[idx + 2 + i]
                    how = x["how"]
                    seen[how] = seen.get(how, 0) + 1
                    where = "%s %s op %d" % (os.path.basename(p),
                                             tokens.get(c[idx + 1]), i)
                    if how == "token":
                        check(word in tok_sets[(c[idx + 1], i)],
                              "%s: token slot holds %d" % (where, word))
                        continue
                    if how == "player" and 1118 <= word <= 1121:
                        continue
                    if not check(word < len(s.fields),
                                 "%s: %d is a pool index" % (where, word)):
                        continue
                    ftype, fval = s.fields[word]
                    if how == "dest":
                        eq(ftype, 1, "%s: a destination is a USER_VAL" % where)
                    elif how == "symbol":
                        eq(ftype, 2, "%s: a symbol is an INTERNAL_VAL" % where)
                        check(fval in SYMBOL_CASES,
                              "%s: symbol %d is on the handler's switch"
                              % (where, fval))
                    elif how == "raw_value":
                        check(ftype in (0, 1, 2), "%s: a field" % where)
    for how in ("dest", "eval", "token", "symbol", "player", "raw_value"):
        check(seen.get(how, 0) > 0, "the corpus exercises how=%s (%d)"
              % (how, seen.get(how, 0)))


def test_listings_present():
    print("\n[gamedata/ai listings]")
    d = os.path.join(PROJ, "gamedata", "ai")
    if not os.path.isdir(d):
        return skip("gamedata/ai absent")
    scr = sorted(glob.glob(os.path.join(d, "cpscr*.txt")))
    atr = sorted(glob.glob(os.path.join(d, "cpatr*.txt")))
    eq(len(scr), 58, "58 script listings committed")
    eq(len(atr), 58, "58 attribute listings committed")
    for p in scr:
        text = open(p).read()
        check("PARSE ERRORS" not in text, "%s clean" % os.path.basename(p))
        check("### ERROR" not in text, "%s no inline errors"
              % os.path.basename(p))


def main():
    print("=== computer-player AI decode ===")
    test_opcode_table()
    test_listings_present()
    test_corpus(CAMPAIGN, "campaign scripts", 58)
    test_corpus(HELD_OUT, "HELD-OUT expansion scripts (levluw)", 18)
    test_attribs(CAMPAIGN, "campaign", 58, [])
    test_attribs(HELD_OUT, "HELD-OUT expansion", 19,
                 ["cpatr000.dat"])
    test_every_masks()
    test_stub_correspondence()
    test_arity_agrees_with_data()
    test_operand_types()
    test_holes_are_operand_keywords()
    test_decoded_operands()
    print("\n%d passed, %d failed, %d skipped" % (passed, failed, skipped))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
