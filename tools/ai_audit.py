#!/usr/bin/env python3
"""Computer-player coverage audit — which AI-script commands and attributes the
shipped levels use, and what sim/GameAISim.gd does with each.

    python3 tools/ai_audit.py coverage [--md]     # the command/attribute tables
    python3 tools/ai_audit.py soak LOGDIR [--md]  # summarise headless soak logs
    python3 tools/ai_audit.py repeats LOGDIR      # walker legs ordered 40+ times
    python3 tools/ai_audit.py unhandled LOGDIR    # commands that hit the default arm

Everything is read from files in the checkout, nothing is run:

  * level -> scripts: level header bytes +0x58 (player count) and +0x59.. (the
    CPSCR/CPATR number of computer player k+1), `gamedata/levlNNNN.hdr`;
  * what a script uses: the disassembler's own listings, `gamedata/ai/cpscr*.txt`;
  * what the sim does: the arms of `GameAISim.command()`'s `match token:`, the
    `AIScript.STATE_TOGGLES` table, the message / flyby ranges Main hooks, and
    the `ATTR_*` constants that some code outside their definition reads.

"Ours" is a STATIC verdict. A runtime counter (`GameAISim.unhandled_cmds`,
printed in the `AI_AUDIT` line of an `--ai-log` run) cross-checks it: a command
this tool calls IMPLEMENTED must never show up there.
"""
import collections
import glob
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
# A 3000-tick headless soak at --time-scale 8 reaches about this many game turns
# (measured: tick 3000 = turn 1807); statements gated behind a later
# INT_GAME_TURN threshold are out of its reach.
SOAK_TURNS = 1807
GD = os.path.join(ROOT, "gamedata")


def load_symbols():
    d = json.load(open(os.path.join(HERE, "symbols.json")))
    return ({int(k): v for k, v in d["tokens"].items()},
            {int(k): v for k, v in d["internals"].items()})


TOKENS, INTERNALS = load_symbols()
NAME2TOK = {v: k for k, v in TOKENS.items()}
OPCODES = json.load(open(os.path.join(HERE, "ai_opcodes.json")))["commands"]
ATTR_NAMES = [INTERNALS[1000 + i] for i in range(48)]


# ---------------------------------------------------------------- levels
def shipped_scripts():
    return {int(os.path.basename(f)[5:8])
            for f in glob.glob(os.path.join(GD, "ai", "cpscr*.dat"))}


def level_scripts():
    """level number -> [(player, script number)] for scripts that ship."""
    ship = shipped_scripts()
    out = {}
    for f in sorted(glob.glob(os.path.join(GD, "levl2*.hdr"))):
        n = int(os.path.basename(f)[4:8])
        raw = open(f, "rb").read()
        nums = list(raw[0x59:0x59 + max(0, min(3, raw[0x58] - 1))])
        runs = [(k + 1, x) for k, x in enumerate(nums) if x in ship]
        if runs:
            out[n] = runs
    return out


def lvl_label(n):
    return "L%d" % (n - 2000) if n <= 2025 else str(n)


def fmt_levels(levels, all_levels=None):
    """'1-9 11 14-25 +2056 2057': campaign levels as ranges, the rest listed.
    `all_levels` (the set the table covers) turns a full set into 'all'."""
    lv = sorted(set(levels))
    if all_levels is not None and set(lv) == set(all_levels):
        return "all %d" % len(lv)
    camp = [n - 2000 for n in lv if n <= 2025]
    rest = [str(n) for n in lv if n > 2025]
    out = []
    i = 0
    while i < len(camp):
        j = i
        while j + 1 < len(camp) and camp[j + 1] == camp[j] + 1:
            j += 1
        out.append(str(camp[i]) if j == i else ("%d-%d" % (camp[i], camp[j]) if j > i + 1 else "%d %d" % (camp[i], camp[j])))
        i = j + 1
    s = " ".join(out)
    if rest:
        s += (" + " if s else "+ ") + " ".join(rest)
    return s or "-"


# ------------------------------------------------------------- listings
IF_RE = re.compile(r"^\s*IF \((.*)\)\s*$")
GATE_RE = re.compile(r"INT_GAME_TURN\s*(>=|>)\s*(\d+)")


def parse_listing(num):
    """Statements of cpscrNNN: [{'kind','name','gate'}] with the lower bound on
    INT_GAME_TURN that the enclosing IFs impose (0 if none)."""
    path = os.path.join(GD, "ai", "cpscr%03d.dat.txt" % num)
    stmts = []
    stack = []
    pending = None
    for line in open(path):
        s = line.strip()
        m = IF_RE.match(line)
        if m:
            pending = m.group(1)
            for sym in re.findall(r"\bINT_\w+", pending):
                kind = "ATTR_READ" if sym.startswith("INT_ATTR_") else "INT_READ"
                stmts.append({"kind": kind, "name": sym, "gate": max(stack) if stack else 0})
            continue
        if s == "{":
            gate = 0
            if pending and "||" not in pending:
                g = GATE_RE.search(pending)
                if g:
                    gate = int(g.group(2)) + (1 if g.group(1) == ">" else 0)
            stack.append(gate)
            pending = None
            continue
        if s == "}":
            if stack:
                stack.pop()
            continue
        if s in ("ELSE", "ENDIF") or s.startswith("EVERY"):
            pending = None
            continue
        gate = max(stack) if stack else 0
        m = re.match(r"(DO) (\w+)", s)
        if m:
            stmts.append({"kind": "DO", "name": m.group(2), "gate": gate})
            continue
        m = re.match(r"(SET|INCREMENT|DECREMENT|MULTIPLY|DIVIDE) (INT_ATTR_\w+)", s)
        if m:
            stmts.append({"kind": "ATTR_SET", "name": m.group(2), "gate": gate})
        rest = s if not m else s[m.end():]
        for sym in re.findall(r"\bINT_\w+", rest):
            kind = "ATTR_READ" if sym.startswith("INT_ATTR_") else "INT_READ"
            stmts.append({"kind": kind, "name": sym, "gate": gate})
    return stmts


# --------------------------------------------------------------- ours
def read(rel):
    return open(os.path.join(ROOT, rel)).read()


def sim_consts(src):
    return {m.group(1): int(m.group(2), 0)
            for m in re.finditer(r"^const (CMD_\w+)\s*:?=\s*(0x[0-9a-fA-F]+|\d+)", src, re.M)}


def match_arm_tokens():
    """Tokens that have an arm in GameAISim.command()'s match."""
    src = read("sim/GameAISim.gd")
    consts = sim_consts(src)
    a = src.index("\nfunc command(player: int, token: int")
    b = src.index("\tif answered:", a)
    body = src[a:b]
    toks = set()
    for line in body.splitlines():
        m = re.match(r"^\t\t((?:CMD_\w+|\d+)(?:\s*,\s*(?:CMD_\w+|\d+))*)\s*:\s*(#.*)?$", line)
        if not m:
            continue
        for t in re.split(r"\s*,\s*", m.group(1)):
            toks.add(consts[t] if t.startswith("CMD_") else int(t))
    msg = re.search(r"const MESSAGE_TOKENS := \[(.*?)\]", src, re.S).group(1)
    msg_toks = {int(x) for x in re.findall(r"\d+", msg)}
    fl = (int(re.search(r"const FLYBY_FIRST := (\d+)", src).group(1)),
          int(re.search(r"const FLYBY_LAST := (\d+)", src).group(1)))
    return toks, msg_toks, fl


def state_toggle_tokens():
    src = read("sim/AIScript.gd")
    body = re.search(r"const STATE_TOGGLES := \{(.*?)\}", src, re.S).group(1)
    return {int(k): int(v) for k, v in re.findall(r"(\d+)\s*:\s*(\d+)", body)}


# STATE_* bit -> the sim code that consults it (a task type's allocation gate).
# Grounded in `can_allocate(player, TASK_TYPE_*)` call sites; the three "cut"
# bits are the task types the engine has no executor for either
# (ai-computer-player.md: 12, 21, 22, 23 are dead executor entries).
STATE_CONSUMER = {
    0: "CONSTRUCT (brain module 0)", 1: "FETCH_WOOD (module 10)",
    2: "SHAMAN_GET_WILDS (module 1)", 3: "HOUSE_A_PERSON (module 4)",
    4: "SEND_GHOSTS — gate only, no executor", 5: "BRING_NEW_PEOPLE_BACK (module 11)",
    6: "TRAIN_PEOPLE (module 2)", 7: "POPULATE_DRUM_TOWER (module 9)",
    8: "DEFEND (task 8)", 9: "DEFEND_BASE (task 9)",
    11: "PREACH (task 0xb)", 12: "BUILD_WALLS — cut in the engine too",
    13: "SABOTAGE (module 8)", 14: "SPELL_OFFENSIVE (task 0xe)",
    15: "FIREWARRIOR_DEFEND (task 0xf)", 16: "BUILD_VEHICLE (module 3)",
    17: "FETCH_LOST_PEOPLE (module 5)", 18: "FETCH_LOST_VEHICLE (module 6)",
    19: "FETCH_FAR_VEHICLE (module 7)", 20: "AUTO_ATTACK (task 0x14)",
    22: "FLATTEN_BASE — cut in the engine too",
    23: "BUILD_OUTER_DEFENCES — cut in the engine too",
}


def attr_consumers():
    """attribute index -> True if some sim code reads it."""
    srcs = {}
    for f in glob.glob(os.path.join(ROOT, "sim", "*.gd")) + [os.path.join(ROOT, "Main.gd")]:
        srcs[f] = open(f).read()
    consts = {}
    for f, s in srcs.items():
        for m in re.finditer(r"^const (ATTR_\w+)\s*:?=\s*(\d+)", s, re.M):
            consts.setdefault(m.group(1), int(m.group(2)))
    used = set()
    for name, idx in consts.items():
        n = 0
        for s in srcs.values():
            n += len(re.findall(r"\b%s\b" % name, s))
        if n > 1 or name == "ATTR_SPELL_DELAY":
            used.add(idx)
    # numeric-table consumers (CONSTRUCT_TRAIN_ORDER, TRAIN_TABLE) and literal
    # indices in Main (9, 10, 40)
    used |= {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 40}
    return used


def ours_for(tok, arms, msgs, fly, toggles):
    if fly[0] <= tok <= fly[1]:
        return "HOOKED", "flyby (Main._flyby_command)"
    if tok in msgs:
        return "HOOKED", "message/UI (Main message_command)"
    if tok in toggles:
        bit = toggles[tok]
        what = STATE_CONSUMER.get(bit)
        if what is None:
            return "NO-OP", "bit %d has no consumer" % bit
        return "TOGGLE", "bit %d -> %s" % (bit, what)
    if tok == 1038:
        return "IMPL", "STATE_SPELL_DEFENCE: set_spell_defence + shaman_defence_turn"
    if tok == 1081:
        return "IMPL", "SET_ATTACK_VARIABLE: AIScript -> set_attack_variable"
    if tok in arms:
        return "IMPL", "match arm in GameAISim.command"
    return "NO-OP", "default arm (query returns 0 / action does nothing)"


DOC_FILES = ["docs/formats/ai-scripts.md", "docs/formats/ai-computer-player.md"] + \
    sorted(os.path.relpath(p, ROOT) for p in glob.glob(os.path.join(ROOT, "docs/engine/*.md")) +
           glob.glob(os.path.join(ROOT, "docs/engine/decodes/*.md")))


def doc_status():
    """command name -> 'DECODED' if some doc line names it beside a 0x00 address,
    'arity only' otherwise (every command's arity/operand kinds are decoded from
    the dispatcher: ai-scripts.md)."""
    text = {f: open(os.path.join(ROOT, f)).read().splitlines() for f in DOC_FILES
            if os.path.exists(os.path.join(ROOT, f))}
    out = {}
    for tok, name in TOKENS.items():
        if tok < 1028 or tok > 1246:
            continue
        pat = re.compile(r"\b%s\b" % re.escape(name))
        files = set()
        decoded = False
        for f, lines in text.items():
            for i, l in enumerate(lines):
                if pat.search(l):
                    files.add(f)
                    ctx = " ".join(lines[max(0, i - 1):i + 3])
                    if re.search(r"0x00[45][0-9a-f]{5}|0x4[0-9a-f]{5}", ctx):
                        decoded = True
        out[tok] = ("DECODED" if decoded else ("mentioned" if files else "arity only"), len(files))
    return out


# ------------------------------------------------------------- coverage
def coverage():
    ls = level_scripts()
    scripts = {}
    for lv, runs in ls.items():
        for _, num in runs:
            scripts.setdefault(num, set()).add(lv)
    stmts = {num: parse_listing(num) for num in scripts}
    cmd_levels = collections.defaultdict(set)
    cmd_n = collections.Counter()
    cmd_gate = {}  # (cmd) -> min gate over its uses (lowest turn it can first fire)
    attr_w = collections.defaultdict(set)
    attr_r = collections.defaultdict(set)
    for num, ss in stmts.items():
        for s in ss:
            if s["kind"] == "DO":
                cmd_levels[s["name"]] |= scripts[num]
                cmd_n[s["name"]] += 1
                cmd_gate[s["name"]] = min(cmd_gate.get(s["name"], 10 ** 9), s["gate"])
            elif s["kind"] == "ATTR_SET":
                attr_w[s["name"]] |= scripts[num]
            elif s["kind"] == "ATTR_READ":
                attr_r[s["name"]] |= scripts[num]
    arms, msgs, fly = match_arm_tokens()
    toggles = state_toggle_tokens()
    docs = doc_status()
    rows = []
    for name, lv in cmd_levels.items():
        tok = NAME2TOK.get(name)
        status, how = ours_for(tok, arms, msgs, fly, toggles)
        # The 22 STATE_ toggles are one decoded mechanism (0x0048cc94: bit =
        # token - 1028 of player+0x59a), not 22 separate readings.
        doc = "DECODED" if status in ("TOGGLE",) else docs.get(tok, ("?", 0))[0]
        rows.append({"token": tok, "name": name, "levels": sorted(lv), "uses": cmd_n[name],
                     "ours": status, "how": how, "doc": doc,
                     "first_turn": cmd_gate[name],
                     "arity": OPCODES.get(str(tok), {}).get("arity")})
    rows.sort(key=lambda r: r["token"])
    used_cons = attr_consumers()
    arows = []
    for i, name in enumerate(ATTR_NAMES):
        arows.append({"index": i, "name": name, "set_in": sorted(attr_w.get(name, [])),
                      "read_in": sorted(attr_r.get(name, [])),
                      "ours": "consumed" if i in used_cons else "NO CONSUMER"})
    unused_cmds = []
    for tok in sorted(OPCODES, key=int):
        name = TOKENS.get(int(tok), "?")
        if name not in cmd_levels and OPCODES[tok].get("arity") is not None:
            unused_cmds.append((int(tok), name, ours_for(int(tok), arms, msgs, fly, toggles)[0]))
    reach = {}
    for num, ss in stmts.items():
        dos = [x for x in ss if x["kind"] == "DO"]
        late = [x for x in dos if x["gate"] > SOAK_TURNS]
        reach[num] = {"do": len(dos), "late": len(late),
                      "late_cmds": sorted({x["name"] for x in late
                                           if not x["name"].startswith(("STATE_", "FLYBY", "CREATE_MSG"))})}
    return {"levels": ls, "scripts": {k: sorted(v) for k, v in scripts.items()},
            "commands": rows, "attrs": arows, "unused_commands": unused_cmds,
            "reach": reach}


def md_coverage(c):
    o = []
    o.append("| token | command | uses | levels | first turn | ours | doc |")
    o.append("|---|---|---|---|---|---|---|")
    for r in c["commands"]:
        o.append("| %d | `%s` | %d | %s | %s | %s | %s |" % (
            r["token"], r["name"], r["uses"], fmt_levels(r["levels"], c["levels"].keys()),
            r["first_turn"] if r["first_turn"] else "0", r["ours"], r["doc"]))
    o.append("")
    o.append("| # | attribute | SET in | read in script | ours |")
    o.append("|---|---|---|---|---|")
    for a in c["attrs"]:
        o.append("| %d | `%s` | %s | %s | %s |" % (
            a["index"], a["name"].replace("INT_ATTR_", ""),
            fmt_levels(a["set_in"], c["levels"].keys()), fmt_levels(a["read_in"], c["levels"].keys()), a["ours"]))
    return "\n".join(o)


# ----------------------------------------------------------------- soak
# `--ai-log` prints an AI_AUDIT line every 100 game turns (Main._ai_audit_line).
ACTS_IN_AIScript = re.compile(r"^(STATE_\w+|SET_ATTACK_VARIABLE)$")
ATTACK_RE = re.compile(r"^AI_DO p=(\d+) ATTACK\(.*\) -> (\S+)")
MOVE_RE = re.compile(r"^AI_ATTACK_MOVE p=(\d+) (\S*)\s*party=(\d+) moved=(\d+).*?from=\((\d+),(\d+)\).*?to=\((\d+),(\d+)\) tick=(\d+)")
STATE_RE = re.compile(r"state (\d+)")


def parse_dict(txt):
    """'{ "a": 1, "b": 2 }' (GDScript print) -> dict"""
    out = {}
    for k, v in re.findall(r'"?([\w:]+)"?\s*:\s*(-?\d+)', txt):
        out[k] = int(v)
    return out


def field(line, name):
    m = re.search(r"\b%s=(\{[^}]*\}|\[[^\]]*\]|\S+)" % name, line)
    return m.group(1) if m else ""


def soak(logdir):
    res = {}
    for f in sorted(glob.glob(os.path.join(logdir, "l2*.log"))):
        lv = int(os.path.basename(f)[1:5])
        d = {"script_errors": [], "slow_ai": [], "faults": [], "attack_outcomes": collections.Counter(),
             "attack_states": collections.Counter(), "attack_end": 0, "stuck_tasks": set(),
             "stuck_units": set(), "audits": 0, "last_audit": "", "first_audit": "",
             "ticks": 0, "move_repeats": collections.Counter(), "scripts": "",
             "brain_starts": "", "build_stage": 0, "orders": 0}
        prev_move = {}
        for line in open(f, errors="replace"):
            if "SCRIPT ERROR" in line or line.startswith("SCRIPT ERROR"):
                d["script_errors"].append(line.strip()[:220])
            elif line.startswith("ERROR:") and "resources still in use" not in line \
                    and "Pages in use" not in line:
                d["script_errors"].append(line.strip()[:220])
            elif line.startswith("SLOW_AI"):
                d["slow_ai"].append(line.strip())
            elif line.startswith("AI_FAULT"):
                d["faults"].append(line.strip()[:220])
            elif line.startswith("AI_AUDIT"):
                d["audits"] += 1
                if not d["first_audit"]:
                    d["first_audit"] = line.strip()
                d["last_audit"] = line.strip()
                for t in re.findall(r"p\d+/slot\d+/type\d+/state\d+", field(line, "stuck_tasks")):
                    d["stuck_tasks"].add(t)
                for t in re.findall(r"p\d+/sub\d+/\(\d+,\d+\)->\(\d+,\d+\)", field(line, "stuck_units")):
                    d["stuck_units"].add(t)
                m = re.search(r"tick=(\d+)", line)
                if m:
                    d["ticks"] = int(m.group(1))
            elif line.startswith("AI_ATTACK_PARTY"):
                m = STATE_RE.search(line)
                if m:
                    d["attack_states"]["party->%s" % m.group(1)] += 1
            elif line.startswith("AI_ATTACK_END"):
                d["attack_end"] += 1
            elif line.startswith("AI_ATTACK_"):
                d["attack_states"][line.split()[0]] += 1
            elif line.startswith("AI_SCRIPTS"):
                d["scripts"] = line.strip()
            elif line.startswith("AI_BRAIN_STATE"):
                d["brain_starts"] = line.strip()
            elif line.startswith("BUILD_STAGE"):
                d["build_stage"] += 1
            elif line.startswith("ORDER "):
                d["orders"] += 1
            m = ATTACK_RE.match(line)
            if m:
                d["attack_outcomes"][m.group(2).split("@")[0]] += 1
            m = MOVE_RE.match(line)
            if m:
                key = (m.group(1), m.group(2), m.group(3), m.group(7), m.group(8))
                d["move_repeats"][key] += 1
        res[lv] = d
    return res


def summarise(d):
    last = d["last_audit"]
    unh = parse_dict(field(last, "unhandled"))
    unh = {k: v for k, v in unh.items() if not ACTS_IN_AIScript.match(k)}
    built = parse_dict(field(last, "delta"))
    blds = parse_dict(field(last, "buildings"))
    people = parse_dict(field(last, "people"))
    idle = parse_dict(field(last, "idle"))
    att = parse_dict(field(last, "attack"))
    worst_move = d["move_repeats"].most_common(1)
    return {"people": people, "idle": idle, "buildings": blds, "built": built,
            "unhandled": unh, "attack": att, "ticks": d["ticks"],
            "slow": len(d["slow_ai"]),
            "slow_max": max([int(re.search(r"(\d+)ms", s).group(1)) for s in d["slow_ai"]] or [0]),
            "errors": len(d["script_errors"]), "faults": len(d["faults"]),
            "stuck_tasks": sorted(d["stuck_tasks"]), "stuck_units": sorted(d["stuck_units"]),
            "attack_outcomes": dict(d["attack_outcomes"]),
            "attack_states": dict(d["attack_states"]), "attack_end": d["attack_end"],
            "worst_repeat": worst_move[0] if worst_move else None}


def md_soak(res):
    o = ["| level | scripts | ticks | people (idle) | AI built | errors | SLOW_AI (max ms) | ATTACK outcomes | party states | stuck tasks / units | stubbed hit |",
         "|---|---|---|---|---|---|---|---|---|---|---|"]
    for lv in sorted(res):
        s = summarise(res[lv])
        scripts = re.search(r"players=\[([^\]]*)\]", res[lv]["scripts"])
        o.append("| %s | %s | %d | %s | %s | %d | %d (%d) | %s | %s | %d / %d | %s |" % (
            lvl_label(lv), scripts.group(1) if scripts else "-", s["ticks"],
            " ".join("%s:%d(%d)" % (p, n, s["idle"].get(p, 0)) for p, n in sorted(s["people"].items())) or "-",
            " ".join("%s+%d" % (k, v) for k, v in sorted(s["built"].items()) if v > 0) or "-",
            s["errors"] + s["faults"], s["slow"], s["slow_max"],
            " ".join("%s:%d" % kv for kv in sorted(s["attack_outcomes"].items())) or "-",
            " ".join("%s:%d" % kv for kv in sorted(s["attack_states"].items())) or "-",
            len(s["stuck_tasks"]), len(s["stuck_units"]),
            " ".join(sorted(s["unhandled"])) or "-"))
    return "\n".join(o)


def repeats(logdir, floor=40):
    """level -> [(leg, orders)]: the walker legs ordered at least `floor` times.
    One walker leg ordered dozens of times means a walk that never lands (an
    `ORDER_ROUTE` line is printed once per planned route)."""
    out = {}
    for f in sorted(glob.glob(os.path.join(logdir, "l2*.log"))):
        lv = int(os.path.basename(f)[1:5])
        c = collections.Counter()
        for line in open(f, errors="replace"):
            if line.startswith("ORDER_ROUTE "):
                leg = re.sub(r" \d+ waypoints.*$", "", line[len("ORDER_ROUTE "):].strip())
                c[leg] += 1
        top = [(k, n) for k, n in c.most_common(4) if n >= floor]
        if top:
            out[lv] = top
    return out


def unhandled_union(logdir):
    """Every command name that ever reached the default arm, over all logs."""
    names = set()
    for d in soak(logdir).values():
        names |= set(parse_dict(field(d["last_audit"], "unhandled")))
    return sorted(n for n in names if not ACTS_IN_AIScript.match(n))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    if sys.argv[1] == "coverage":
        c = coverage()
        if "--md" in sys.argv:
            print(md_coverage(c))
        else:
            json.dump(c, sys.stdout, indent=1, default=list)
        return 0
    if sys.argv[1] == "soak":
        r = soak(sys.argv[2])
        if "--md" in sys.argv:
            print(md_soak(r))
        else:
            json.dump({lv: summarise(d) for lv, d in r.items()}, sys.stdout, indent=1, default=list)
        return 0
    if sys.argv[1] == "repeats":
        for lv, top in repeats(sys.argv[2]).items():
            print(lvl_label(lv), "; ".join("%s x%d" % kv for kv in top))
        return 0
    if sys.argv[1] == "unhandled":
        print(" ".join(unhandled_union(sys.argv[2])))
        return 0
    print(__doc__)
    return 1


if __name__ == "__main__":
    sys.exit(main())
