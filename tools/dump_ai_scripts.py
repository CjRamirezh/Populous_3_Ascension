#!/usr/bin/env python3
"""
Populous: The Beginning -- computer-player AI disassembler.

Decodes levels/cpscr###.dat (compiled AI script) and levels/cpatr###.dat
(computer-player attributes) into readable listings.

File format (cpscr###.dat) is a raw dump of the game's SCRIPTINFO struct:

    offset 0x0000  UWORD     Codes[4096]     token stream (8192 bytes)
    offset 0x2000  FIELDINFO Fields[512]     constant pool (4096 bytes)
    offset 0x3000  SLONG     UserVars[64]    (256 bytes, always zero on disk)
    offset 0x3100  ptr       FieldList       (4 bytes, stale in-memory pointer)
    offset 0x3104  ptr       CurrentCode     (4 bytes, stale in-memory pointer)
    total          12552 bytes

    FIELDINFO { ULONG Type; SLONG Value_or_Index; }   -- 8 bytes
        Type 0 CONSTANT_VAL  -> Value is a literal signed 32-bit number
        Type 1 USER_VAL      -> Index is a user variable slot 0..63  ($0..$63)
        Type 2 INTERNAL_VAL  -> Index is a built-in symbol:
                                  <1000 : INT_* game variables (INT_GAME_TURN=0 ...)
                                 >=1000 : INT_ATTR_* / INT_M_* / spell+unit consts,
                                          numbered from MAX_INT_OFFSET = 1000

Codes[0] is the script version (12). Codes[1] must be TOKEN_BEGIN.
Words >= TOKEN_OFFSET (1000) are language tokens; words < 1000 are indices
into Fields[].

Two campaign files are short (cpscr081=9480, cpscr099=8328); their Codes[]
array is smaller, so the Fields[] base is located by finding the 0x03-filled
tail of the constant pool.

cpatr###.dat is a raw COMPUTERPLAYERFILE (144 bytes):
    0x00  UBYTE Attribs[48]     indexed by ATTR_* 0..47
    0x30  char  Name[32]        e.g. "Doc 010"
    0x50  PLAYERTHINGS StartingThings (56 bytes)
    0x88  ULONG Spare1          (level index)
    0x8C  ULONG Spare2

Token / symbol names come from symbols.json, extracted verbatim from
script.h of the community World Editor (ALACN / OpenPop), which contains the
original compiler's reserved-word table.

Operand COUNTS come from ai_opcodes.json, which `extract_ai_opcodes.py` reads
out of the interpreter in D3DPopTB.exe (dispatcher 0x0048cc60, 196-entry jump
table 0x0048e770).  That is a different source of truth from the names, and a
different one again from the shipped scripts, so the three cross-check each
other.  Without it the disassembler had to guess where a DO command's operands
ended, by swallowing words until something that could only start a statement --
a heuristic that is self-consistent by construction and can never disagree
with itself.
"""

import json
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

TOKEN_OFFSET = 1000
MAX_INT_OFFSET = 1000
MAX_CODES = 4096
MAX_FIELDS = 512
MAX_VARS = 64
SCRIPT_VERSION = 12

CONSTANT_VAL, USER_VAL, INTERNAL_VAL = 0, 1, 2

# --- core language tokens (script.h, TOKEN_OFFSET = 1000) --------------------
T_IF, T_ELSE, T_ENDIF = 1000, 1001, 1002
T_BEGIN, T_END = 1003, 1004
T_EVERY, T_DO, T_SET = 1005, 1006, 1007
T_INCREMENT, T_DECREMENT = 1008, 1009
T_EXP_START, T_EXP_END = 1010, 1011
T_GT, T_LT, T_EQ, T_NE, T_GE, T_LE = 1012, 1013, 1014, 1015, 1016, 1017
T_SCRIPT_END = 1019
T_AND, T_OR = 1020, 1021
T_ON, T_OFF = 1022, 1023
T_COMPUTER_PLAYER = 1024
T_MULTIPLY, T_DIVIDE = 1025, 1026

COMPARISONS = {
    T_GT: ">", T_LT: "<", T_EQ: "==",
    T_NE: "!=", T_GE: ">=", T_LE: "<=",
}
LOGIC = {T_AND: "&&", T_OR: "||"}

# tokens that can only begin a statement -- they terminate an operand list
STATEMENT_TOKENS = {
    T_IF, T_ELSE, T_ENDIF, T_BEGIN, T_END, T_EVERY, T_DO, T_SET,
    T_INCREMENT, T_DECREMENT, T_SCRIPT_END, T_MULTIPLY, T_DIVIDE,
}

ATTR_NAMES = [
    "EXPANSION", "PREF_SPY_TRAINS", "PREF_RELIGIOUS_TRAINS",
    "PREF_WARRIOR_TRAINS", "PREF_FIREWARRIOR_TRAINS", "PREF_SPY_PEOPLE",
    "PREF_RELIGIOUS_PEOPLE", "PREF_WARRIOR_PEOPLE", "PREF_FIREWARRIOR_PEOPLE",
    "MAX_BUILDINGS_ON_GO", "HOUSE_PERCENTAGE", "AWAY_BRAVE", "AWAY_WARRIOR",
    "AWAY_RELIGIOUS", "DEFENSE_RAD_INCR", "MAX_DEFENSIVE_ACTIONS", "AWAY_SPY",
    "AWAY_FIREWARRIOR", "ATTACK_PERCENTAGE", "AWAY_SHAMAN", "PEOPLE_PER_BOAT",
    "PEOPLE_PER_BALLOON", "DONT_USE_BOATS", "MAX_SPY_ATTACKS",
    "ENEMY_SPY_MAX_STAND", "MAX_ATTACKS", "EMPTY_AT_WAYPOINT",
    "SPY_CHECK_FREQUENCY", "RETREAT_VALUE", "BASE_UNDER_ATTACK_RETREAT",
    "RANDOM_BUILD_SIDE", "USE_PREACHER_FOR_DEFENCE", "SHAMEN_BLAST",
    "MAX_TRAIN_AT_ONCE", "GROUP_OPTION", "PREF_BOAT_HUTS", "PREF_BALLOON_HUTS",
    "PREF_BOAT_DRIVERS", "PREF_BALLOON_DRIVERS", "FIGHT_STOP_DISTANCE",
    "SPY_DISCOVER_CHANCE", "COUNT_PREACH_DAMAGE", "DONT_GROUP_AT_DT",
    "SPELL_DELAY", "DONT_DELETE_USELESS_BOAT_HOUSE", "BOAT_HOUSE_BROKEN",
    "DONT_AUTO_TRAIN_PREACHERS", "SPARE_6",
]


def load_symbols(path=None):
    path = path or os.path.join(HERE, "symbols.json")
    with open(path) as fh:
        raw = json.load(fh)
    tokens = {int(k): v for k, v in raw["tokens"].items()}
    internals = {int(k): v for k, v in raw["internals"].items()}
    return tokens, internals


def load_opcodes(path=None):
    """token -> operand count, straight out of the shipped interpreter.

    Commands the VM does not implement (the jump table sends them to the
    default arm) map to None, as do any the extractor could not resolve.
    Returns {} if the table is missing, which puts the disassembler back on
    its old heuristic.
    """
    path = path or os.path.join(HERE, "ai_opcodes.json")
    try:
        with open(path) as fh:
            raw = json.load(fh)
    except OSError:
        return {}
    return {int(k): v["arity"] for k, v in raw["commands"].items()}


class Script:
    """A parsed cpscr###.dat."""

    def __init__(self, data, tokens, internals):
        self.raw = data
        self.tokens = tokens
        self.internals = internals
        self.fields_base = self._find_fields_base(data)
        self.codes = list(struct.unpack(
            "<%dH" % (self.fields_base // 2), data[:self.fields_base]))
        self.fields = []
        for i in range(MAX_FIELDS):
            off = self.fields_base + i * 8
            if off + 8 > len(data):
                break
            self.fields.append(struct.unpack("<Ii", data[off:off + 8]))
        self.version = self.codes[0] if self.codes else -1

    @staticmethod
    def _find_fields_base(data):
        """Unused Fields[] entries are filled with 0x03 bytes; the pool is
        4096 bytes and its tail is that fill, so the fill's end locates it."""
        best = None
        i, n = 0, len(data)
        while i < n:
            if data[i] == 0x03:
                j = i
                while j < n and data[j] == 0x03:
                    j += 1
                if j - i >= 64 and (best is None or j - i > best[1] - best[0]):
                    best = (i, j)
                i = j
            else:
                i += 1
        if best:
            base = best[1] - 4096
            if 0 < base <= len(data) - 4096:
                return base
        # fall back to the canonical full-size layout
        return 0x2000

    # -- field rendering ----------------------------------------------------
    def field(self, idx):
        if idx < 0 or idx >= len(self.fields):
            return "<BAD_FIELD %d>" % idx
        typ, val = self.fields[idx]
        if typ == CONSTANT_VAL:
            return str(val)
        if typ == USER_VAL:
            if 0 <= val < MAX_VARS:
                return "$%d" % val
            return "<BAD_VAR %d>" % val
        if typ == INTERNAL_VAL:
            return self.internals.get(val, "INT_UNKNOWN_%d" % val)
        return "<BAD_FIELD_TYPE %d idx=%d>" % (typ, val)

    def const(self, idx):
        if 0 <= idx < len(self.fields) and self.fields[idx][0] == CONSTANT_VAL:
            return self.fields[idx][1]
        return None

    def tok(self, value):
        return self.tokens.get(value, "TOKEN_%d" % value)


class Disassembler:
    def __init__(self, script, opcodes=None):
        self.s = script
        self.p = 0
        self.out = []
        self.indent = 0
        self.errors = []
        self.cmd_arity = {}      # command token -> set of observed operand counts
        # token -> operand count from the interpreter; {} falls back to the
        # old "swallow words until a statement token" heuristic.
        self.opcodes = opcodes if opcodes is not None else load_opcodes()
        self.arity_mismatches = []

    # -- stream helpers -----------------------------------------------------
    def cur(self):
        return self.s.codes[self.p] if self.p < len(self.s.codes) else 0

    def adv(self):
        self.p += 1

    def emit(self, text):
        self.out.append("    " * self.indent + text)

    def err(self, text):
        self.errors.append("word %d: %s" % (self.p, text))
        self.emit("### ERROR: %s" % text)

    # -- grammar ------------------------------------------------------------
    def run(self):
        if self.s.version != SCRIPT_VERSION:
            self.emit("### warning: script version %d (expected %d)"
                      % (self.s.version, SCRIPT_VERSION))
        self.p = 1
        if self.cur() != T_BEGIN:
            self.err("expected BEGIN, found %d" % self.cur())
            return self.out
        self.block()
        if self.cur() == T_SCRIPT_END:
            self.emit("SCRIPT_END")
            self.adv()
        else:
            self.err("expected SCRIPT_END, found %d" % self.cur())
        return self.out

    def block(self):
        if self.cur() != T_BEGIN:
            self.err("expected '{', found %d" % self.cur())
            return
        self.emit("{")
        self.adv()
        self.indent += 1
        guard = 0
        while True:
            guard += 1
            if guard > MAX_CODES:
                self.err("runaway block")
                break
            c = self.cur()
            if c == T_END:
                self.adv()
                self.indent -= 1
                self.emit("}")
                return
            if c == 0:
                self.err("premature end of code")
                self.indent -= 1
                return
            if c == T_DO:
                self.do_stmt()
            elif c == T_EVERY:
                self.every_stmt()
            elif c in (T_SET, T_INCREMENT, T_DECREMENT):
                self.set_stmt()
            elif c in (T_MULTIPLY, T_DIVIDE):
                self.muldiv_stmt()
            elif c == T_IF:
                self.if_stmt()
            else:
                self.err("unknown statement token %d (%s)"
                         % (c, self.s.tok(c)))
                self.adv()
                # resynchronise on the next language token
                while self.p < len(self.s.codes) and self.cur() < TOKEN_OFFSET:
                    self.adv()

    def set_stmt(self):
        name = {T_SET: "SET", T_INCREMENT: "INCREMENT",
                T_DECREMENT: "DECREMENT"}[self.cur()]
        self.adv()
        lhs = self.s.field(self.cur()); self.adv()
        rhs = self.s.field(self.cur()); self.adv()
        self.emit("%s %s %s" % (name, lhs, rhs))

    def muldiv_stmt(self):
        name = "MULTIPLY" if self.cur() == T_MULTIPLY else "DIVIDE"
        self.adv()
        a = self.s.field(self.cur()); self.adv()
        b = self.s.field(self.cur()); self.adv()
        c = self.s.field(self.cur()); self.adv()
        self.emit("%s %s %s %s" % (name, a, b, c))

    def every_stmt(self):
        """EVERY <period> [offset]

        The interpreter (0x0048c844) runs the block when

            ((GameTurn + perPlayerStagger + offset) & Fields[op1].Value) == 0

        -- a bitmask test, not a modulo, which is why the period must be a
        power of two and why operand 1 is stored as period-1.  The offset is
        ADDED RAW (it is the second argument of that sum), so it is printed
        as-is; an earlier revision printed it +1 by analogy with the period.
        All 615 EVERY statements across the 58 campaign and 18 expansion
        scripts store a mask of the form 2^k-1 (base rate for values of that
        form in 0..16383: 14/16384 = 0.085%).
        """
        self.adv()
        v1 = self.s.const(self.cur())
        if v1 is None:
            self.err("EVERY needs a constant")
            return
        if v1 < 0 or (v1 + 1) & v1:
            self.err("EVERY mask %d is not 2^k-1" % v1)
        self.adv()
        parts = [str(v1 + 1)]
        if self.cur() != T_BEGIN:
            v2 = self.s.const(self.cur())
            if v2 is None:
                self.err("EVERY offset must be a constant")
                return
            self.adv()
            parts.append("+%d" % v2)
        self.emit("EVERY " + " ".join(parts))
        self.block()

    def condition(self):
        c = self.cur()
        if c in LOGIC:
            op = LOGIC[c]
            self.adv()
            a = self.condition()
            b = self.condition()
            return "%s %s %s" % (a, op, b)
        if c in COMPARISONS:
            op = COMPARISONS[c]
            self.adv()
            lhs = self.s.field(self.cur()); self.adv()
            rhs = self.s.field(self.cur()); self.adv()
            return "%s %s %s" % (lhs, op, rhs)
        self.err("unknown operator %d in condition" % c)
        self.adv()
        return "<?>"

    def if_stmt(self):
        self.adv()
        cond = self.condition()
        self.emit("IF ( %s )" % cond)
        self.block()
        if self.cur() == T_ELSE:
            self.adv()
            self.emit("ELSE")
            self.block()
        if self.cur() == T_ENDIF:
            self.adv()
            self.emit("ENDIF")
        else:
            self.err("expected ENDIF, found %d" % self.cur())

    def _operand(self, w):
        return self.s.tok(w) if w >= TOKEN_OFFSET else self.s.field(w)

    def do_stmt(self):
        self.adv()
        cmd = self.cur()
        name = self.s.tok(cmd)
        self.adv()
        want = self.opcodes.get(cmd)
        if want is None:
            # No interpreter arity for this token: fall back to the heuristic.
            args = []
            while self.p < len(self.s.codes):
                w = self.cur()
                if w == 0 or (w >= TOKEN_OFFSET and w in STATEMENT_TOKENS):
                    break
                args.append(self._operand(w))
                self.adv()
            if cmd not in self.opcodes:
                self.err("no interpreter arity for command token %d" % cmd)
        else:
            args = []
            for _ in range(want):
                args.append(self._operand(self.cur()))
                self.adv()
            # Exact-consumption check: after `want` operands the next word must
            # be able to start a statement.  If it cannot, the arity and the
            # data disagree and the listing below it would be garbage.
            nxt = self.cur()
            if not (nxt in STATEMENT_TOKENS or nxt == T_ELSE
                    or nxt == T_ENDIF or nxt == T_END):
                self.arity_mismatches.append((cmd, want, self.p, nxt))
                self.err("after %d operands of %s the next word is %d, which "
                         "cannot start a statement" % (want, name, nxt))
        self.cmd_arity.setdefault(cmd, set()).add(len(args))
        self.emit(("DO %s " % name) + " ".join(args) if args
                  else "DO %s" % name)


# --------------------------------------------------------------------------
def disassemble(path, tokens, internals, opcodes=None):
    with open(path, "rb") as fh:
        data = fh.read()
    s = Script(data, tokens, internals)
    d = Disassembler(s, opcodes)
    lines = d.run()
    return s, d, lines


def read_attribs(path):
    """Parse cpatr###.dat -- a raw COMPUTERPLAYERFILE (144 bytes).

        0x00 UBYTE Attribs[48]
        0x30 char  Name[32]
        0x50 PLAYERTHINGS StartingThings (56 bytes):
             0x50 ULONG SpellsAvailable
             0x54 ULONG BuildingsAvailable
             0x58 ULONG BuildingsAvailableLevel
             0x5C ULONG BuildingsAvailableOnce
             0x60 ULONG SpellsAvailableLevel / SpellsNotCharging
             0x64 UBYTE SpellsAvailableOnce[32]
             0x84 UWORD VehiclesAvailable
             0x86 UBYTE TrainingManaOff
             0x87 UBYTE Flags
        0x88 ULONG Spare1  (level index)
        0x8C ULONG Spare2
    """
    with open(path, "rb") as fh:
        data = fh.read()
    if len(data) != 144:
        raise ValueError("%s: expected 144 bytes, got %d" % (path, len(data)))
    spells, buildings, bld_level, bld_once, spells_level = struct.unpack(
        "<5I", data[0x50:0x64])
    vehicles, mana_off, flags = struct.unpack("<HBB", data[0x84:0x88])
    spare1, spare2 = struct.unpack("<II", data[0x88:0x90])
    return {
        "attribs": list(data[0x00:0x30]),
        "name": data[0x30:0x50].split(b"\x00")[0].decode("latin-1"),
        "spells_available": spells,
        "buildings_available": buildings,
        "buildings_available_level": bld_level,
        "buildings_available_once": bld_once,
        "spells_available_level": spells_level,
        "spells_available_once": list(data[0x64:0x84]),
        "vehicles_available": vehicles,
        "training_mana_off": mana_off,
        "flags": flags,
        "index": spare1,
        "spare2": spare2,
    }


def format_attribs(info):
    out = ["Name:  %s" % info["name"], "Index: %d" % info["index"], "",
           "Attribs[48]:"]
    for i, v in enumerate(info["attribs"]):
        out.append("  [%2d] INT_ATTR_%-32s %d" % (i, ATTR_NAMES[i], v))
    out += [
        "",
        "StartingThings (PLAYERTHINGS):",
        "  SpellsAvailable            0x%08x" % info["spells_available"],
        "  BuildingsAvailable         0x%08x" % info["buildings_available"],
        "  BuildingsAvailableLevel    0x%08x" % info["buildings_available_level"],
        "  BuildingsAvailableOnce     0x%08x" % info["buildings_available_once"],
        "  SpellsAvailableLevel       0x%08x" % info["spells_available_level"],
        "  SpellsAvailableOnce[32]    %s" % (
            "all zero" if not any(info["spells_available_once"])
            else info["spells_available_once"]),
        "  VehiclesAvailable          0x%04x" % info["vehicles_available"],
        "  TrainingManaOff            %d" % info["training_mana_off"],
        "  Flags                      0x%02x" % info["flags"],
    ]
    return "\n".join(out)


def _ci_glob(levels_dir, prefix):
    """`<prefix>###.dat` under `levels_dir`, matched CASE-INSENSITIVELY.

    The game ran on Windows, whose file names ignore case, and the expansion's
    `levluw/` ships `CPATR002.DAT` beside `cpatr001.dat`. A case-sensitive glob
    silently drops such a file; the output is always written lower-case, which
    is how every base-game file is already named."""
    out = []
    for name in os.listdir(levels_dir):
        low = name.lower()
        if low.startswith(prefix) and low.endswith(".dat"):
            out.append(os.path.join(levels_dir, name))
    return sorted(out, key=lambda p: os.path.basename(p).lower())


def dump_all(levels_dir, out_dir):
    """Disassemble every cpscr###.dat / cpatr###.dat under `levels_dir`.

    Driven by tools/convert_assets.sh. The listings are the readable form of
    the original computer players' behaviour — build order, training ratios,
    spell selection, attack triggers, retreat thresholds — so they are worth
    keeping beside the converted game data rather than reproduced by hand.
    """
    import shutil
    tokens, internals = load_symbols()
    os.makedirs(out_dir, exist_ok=True)
    ok = stub = errs = attrs = raws = 0
    for path in _ci_glob(levels_dir, "cpscr"):
        name = os.path.basename(path).lower()
        try:
            s, d, lines = disassemble(path, tokens, internals)
        except Exception as e:                                  # noqa: BLE001
            print("  %s: FAILED (%s)" % (name, e), file=sys.stderr)
            errs += 1
            continue
        if d.errors:
            errs += 1
        with open(os.path.join(out_dir, name + ".txt"), "w") as f:
            f.write("; %s\n; script version %d, Codes[%d], Fields[] at 0x%04x\n"
                    % (name, s.version, len(s.codes), s.fields_base))
            f.write("; %d code words consumed%s\n\n"
                    % (d.p, ", %d PARSE ERRORS" % len(d.errors) if d.errors else ""))
            f.write("\n".join(lines) + "\n")
        if len(lines) < 20:
            stub += 1
        ok += 1
        # The listing is for humans; the RUNTIME needs the token stream, so the
        # raw SCRIPTINFO goes across too, exactly like levl*.dat.  sim/AIScript.gd
        # parses these and executes them -- a decode with no consumer is a decode
        # that never shipped (see CLAUDE.md), and the disassembler's text output
        # is not something an interpreter can run.
        shutil.copyfile(path, os.path.join(out_dir, name))
        raws += 1
    for path in _ci_glob(levels_dir, "cpatr"):
        name = os.path.basename(path).lower()
        try:
            text = format_attribs(read_attribs(path))
        except Exception as e:                                  # noqa: BLE001
            print("  %s: FAILED (%s)" % (name, e), file=sys.stderr)
            continue
        with open(os.path.join(out_dir, name + ".txt"), "w") as f:
            f.write(text + "\n")
        shutil.copyfile(path, os.path.join(out_dir, name))
        attrs += 1
    print("%d cpscr disassembled (%d stubs, %d with parse errors), %d cpatr dumped"
          "; %d cpscr + %d cpatr raw files copied for the VM"
          % (ok, stub, errs, attrs, raws, attrs))
    print("  -> %s" % out_dir)
    return 0


def main():
    tokens, internals = load_symbols()
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    if sys.argv[1] == "--all":
        if len(sys.argv) < 4:
            print("usage: dump_ai_scripts.py --all <levels-dir> <out-dir>")
            return 2
        return dump_all(sys.argv[2], sys.argv[3])
    target = sys.argv[1]
    base = os.path.basename(target).lower()
    if base.startswith("cpatr"):
        print(format_attribs(read_attribs(target)))
        return 0
    s, d, lines = disassemble(target, tokens, internals)
    print("; %s" % os.path.basename(target))
    print("; script version %d, Codes[%d], Fields[] at 0x%04x"
          % (s.version, len(s.codes), s.fields_base))
    used = sum(1 for t, v in s.fields if t in (0, 1, 2) and t != 0x03030303)
    print("; %d code words consumed, %d constant-pool entries"
          % (d.p, used))
    if d.errors:
        print("; %d PARSE ERRORS" % len(d.errors))
    print()
    print("\n".join(lines))
    return 0


if __name__ == "__main__":
    sys.exit(main())
