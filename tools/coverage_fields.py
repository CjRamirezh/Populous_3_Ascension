#!/usr/bin/env python3
"""Survey stage 2: which record fields does the exe READ, and which do our docs/code mention?

Two methods, because the exe reaches its records two ways.

A. ABSOLUTE records (player records 0x89d1c8 stride 3173, cell array 0x8a03e4 stride 16,
   level header 0x89b741 length 616): every instruction in the Ghidra+gap listing
   (oldgamefiles/d3d_listing.txt, from tools/popwrites.py dump) whose memory operand carries a
   displacement inside the record array gives a field offset = (disp - base) % stride.  That is
   exact for fields reached as `[reg + base + off]` and blind to fields reached through a
   pointer register loaded from the base (`mov ecx, base ... [ecx+off]`: popwrites' "BASE rows").
B. POINTER records (the thing: person, building, ..., one record with a type byte at +0x2a,
   dispatched by FUN_004ed700): Ghidra's decompiler is run over each type's per-turn handler and
   over every callee that is handed the thing as its FIRST argument (`FUN_x(param_1, ...)`),
   depth <= 4; every `param_1 + 0xNN` / `param_1[k]` is a field access.  Aliased pointers
   (`iVar1 = param_1`), a thing passed in another argument slot and any callee reached through a
   table are NOT followed, so the set is a lower bound.

An offset counts as MENTIONED when `+0xNN` / `[+0xNN]` / `thing[0xNN]` appears in the record's
documents or its .gd files.  A comment that names an offset is not proof it is modelled; it is
the cheapest mechanical proxy, and an UNMENTIONED offset is a strong lead.
"""
import os
import re
import sys
import json
import glob
import collections
import concurrent.futures
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
GHIDRA = "http://127.0.0.1:8089"


def game_dir():
    for c in (os.environ.get("POP_GAME_DIR"), os.path.join(REPO, "oldgamefiles"),
              os.path.join(REPO, "..", "..", "..", "oldgamefiles")):  # from a worktree
        if c and os.path.exists(os.path.join(c, "d3d_listing.txt")):
            return c
    sys.exit("oldgamefiles/d3d_listing.txt not found (tools/popwrites.py dump)")


ABS_RECORDS = {
    # name: (base, stride, count, doc globs, code globs, keyword that must be on a mentioning line)
    "player record": (0x89D1C8, 3173, 4,   # 4 records: the cell array (0x8a03e4) starts 0x108 bytes after the 4th ends
                      ["docs/engine/*.md", "docs/engine/decodes/*.md", "docs/formats/ai-*.md",
                       "docs/formats/victory-and-endgame.md", "docs/formats/objectives.md",
                       # the folders the first count missed (row 17, 2026-11-09)
                       "docs/engine/unmapped/*.md", "docs/formats/*.md"],
                      ["sim/Mana.gd", "sim/Victory.gd", "sim/Census.gd", "sim/People.gd", "sim/Campaign.gd",
                       "sim/AISim.gd", "sim/GameAISim.gd", "sim/SpellCharges.gd", "sim/LevelStats.gd", "sim/Rolling*.gd",
                       "sim/AI*.gd", "sim/Yards.gd", "sim/Armageddon.gd"],
                      re.compile(r"player|tribe|slot", re.I)),
    "cell record": (0x8A03E4, 16, 16384,
                    ["docs/engine/*.md", "docs/engine/decodes/*.md", "docs/formats/landscape.md",
                     "docs/formats/ground-markers.md", "docs/formats/water.md"],
                    ["sim/World.gd", "sim/CellObstacle.gd", "sim/Fog.gd", "sim/AINav.gd"],
                    re.compile(r"cell", re.I)),
    "level header": (0x89B741, 616, 1,
                     ["docs/formats/level-dat.md", "docs/formats/level-hdr-masks.md", "docs/formats/*.md"],
                     ["sim/LevelHeader.gd", "sim/LevelStats.gd", "sim/Campaign.gd"],
                     re.compile(r"hdr|header", re.I)),
}

# thing types: handler from the 11-way switch at FUN_004ed700; docs/code globs for the MENTIONED test
THING_TYPES = {
    # The M_ enum order (docs/formats/engine-enums.md lists PERSON, BUILDING, VEHICLE, SCENERY, SPELL;
    # 3 and 6/9/10 follow docs/engine/decodes/turn_order.md:46).
    1: ("person", 0x4D32B0, ["docs/engine/person.md", "docs/engine/people.md", "docs/formats/person-states.md",
                             "docs/engine/decodes/angel_of_death*.md", "docs/engine/decodes/spy.md",
                             "docs/engine/decodes/prison.md", "docs/engine/decodes/idle_movement.md",
                             "docs/engine/decodes/mover.md", "docs/engine/decodes/knockback_recovery.md"],
        ["sim/Person.gd", "sim/People.gd", "sim/PersonCommands.gd", "sim/PersonMover.gd", "sim/PersonSpells.gd",
         "sim/Combat.gd", "sim/Idle.gd", "sim/AttackStates.gd", "sim/EngineWalk.gd", "sim/EnginePhysics.gd"]),
    2: ("building", 0x403280, ["docs/formats/building-*.md", "docs/engine/construction.md", "docs/building-construction.md",
                               "docs/formats/hut-occupancy.md", "docs/engine/guard-tower.md"],
        ["sim/Buildings.gd", "sim/Construction.gd", "sim/BuildingAttack.gd", "sim/BuildingLatch.gd", "sim/GuardPost.gd"]),
    3: ("creature (cut content)", 0x446120, ["docs/engine/decodes/creatures.md"], ["sim/Wild.gd"]),
    4: ("vehicle (boat/airship)", 0x463780, ["docs/engine/decodes/vehicles.md", "docs/engine/decodes/ai_vehicles.md",
                                              "docs/engine/construction.md", "docs/engine/decodes/walker_draw.md", "docs/formats/models.md"],
        ["sim/Vehicles.gd", "sim/AIVehicles.gd", "sim/AIVehicleTasks.gd", "sim/Yards.gd"]),
    5: ("scenery", 0x4A6480, ["docs/formats/landscape.md", "docs/engine/decodes/wood_visuals.md",
                              "docs/engine/decodes/worship.md", "docs/engine/decodes/wood_list.md",
                              "docs/engine/decodes/wood_carry.md", "docs/engine/decodes/monument_spells.md",
                              # the fire thing (5/10) and the row-14 field audit
                              "docs/formats/building-destruction-visuals.md", "docs/formats/lightning.md",
                              "docs/engine/decodes/scenery_fields.md"],
        ["sim/SceneryFire.gd", "sim/SceneryLight.gd", "sim/WoodPiles.gd", "sim/LevelObjects.gd", "sim/Worship.gd"]),
    6: ("general (turn_order.md:46)", 0x4FA8F0, ["docs/formats/reincarnation-site.md", "docs/formats/ground-markers.md",
                                               # type 6 is the worship site / stone head / Vault / yard family
                                               "docs/engine/decodes/worship.md", "docs/engine/decodes/discovery_swirl.md",
                                               "docs/engine/decodes/angel_of_death_person_side.md",
                                               "docs/formats/dynamic-lights.md", "docs/formats/spell-cursors.md",
                                               "docs/engine/decodes/vehicles.md", "docs/engine/construction.md"],
        ["sim/ReincarnationSite.gd", "sim/Worship.gd", "sim/Yards.gd", "render/VaultAnimator.gd", "render/StoneHeadAnimator.gd"]),
    7: ("effect", 0x50A750, ["docs/formats/lightning.md", "docs/formats/land-shaping-sparkles.md", "docs/engine/spells.md",
                             "docs/formats/building-smoke.md", "docs/formats/sky-effects.md", "docs/engine/decodes/tornado.md",
                             "docs/engine/decodes/volcano_quake_fire.md", "docs/engine/decodes/scorch_stain.md",
                             "docs/engine/decodes/discovery_swirl.md", "docs/engine/decodes/swamp_visual.md",
                             "docs/engine/decodes/effect_flight.md", "docs/engine/decodes/armageddon.md",
                             "docs/engine/decodes/guard_order.md", "docs/formats/land-bridge-dust.md",
                             "docs/formats/spell-damage.md", "docs/formats/unit-state-visuals.md",
                             "docs/formats/building-destruction-visuals.md"],
        ["sim/PersonSpells.gd", "sim/GuardOrder.gd", "sim/DrownWreck.gd", "sim/VolcanoRock.gd", "sim/EffectPiece.gd", "render/EffectSprites.gd",
         "sim/Spells.gd", "sim/PreplacedEffects.gd", "sim/SmokeColumn.gd", "sim/Shockwave.gd", "sim/Tornado.gd",
         "sim/Angel.gd", "sim/Armageddon.gd"]),
    8: ("shot", 0x4BAE30, ["docs/engine/spell-shot.md"], ["sim/SpellShot.gd"]),
    9: ("shape = construction plan (status.md:394)", 0x4B81E0, ["docs/engine/construction.md", "docs/building-construction.md", "docs/formats/building-footprints.md"], ["sim/Construction.gd", "sim/Placement.gd"]),
    10: ("internal (debris/smoke/visuals)", 0x500EC0, ["docs/formats/building-destruction-visuals.md", "docs/formats/unit-state-visuals.md", "docs/formats/building-smoke.md"], ["sim/SmokeColumn.gd", "sim/DrownWreck.gd", "sim/DebrisFlight.gd"]),
    11: ("spell", 0x4C1940, ["docs/engine/spells.md", "docs/formats/spell-cast-orders.md"], ["sim/Spells.gd", "sim/SpellCharges.gd"]),
}

# Documents that describe the GENERIC routines every thing type runs (the mover, the turn walker, the
# type dispatchers) and the per-region lists of routines nobody has named yet.  Row 15-17 re-count
# (2026-11-09): the first count searched only each type's own documents, so a field documented in the
# mover or in an unmapped-routine note read as unmentioned.
GENERIC_DOCS = ["docs/engine/decodes/mover.md", "docs/engine/decodes/turn_order.md", "docs/engine/unmapped/*.md"]

COMMON_HEADER = [0x04, 0x0c, 0x10, 0x14, 0x18, 0x20, 0x24, 0x26, 0x2a, 0x2b, 0x2c, 0x2d, 0x2e, 0x2f, 0x30, 0x33,
                 0x35, 0x3d, 0x3f, 0x41, 0x49, 0x4b, 0x4d, 0x57, 0x5d]

WRITERS = {"MOV", "OR", "AND", "XOR", "ADD", "SUB", "ADC", "SBB", "INC", "DEC", "NEG", "NOT", "SHL", "SHR",
           "SAR", "ROL", "ROR", "SETZ", "SETNZ", "XCHG", "POP", "STOSD", "MOVZX_NO"}


def read_files(globs):
    text = []
    for g in globs:
        for p in sorted(glob.glob(os.path.join(REPO, g))):
            try:
                for ln, line in enumerate(open(p, encoding="utf-8", errors="replace"), 1):
                    text.append((os.path.relpath(p, REPO), ln, line))
            except OSError:
                pass
    return text


OFF = re.compile(r"(?:\+|\[)0x([0-9a-fA-F]{1,4})\b|\bthing\[0x([0-9a-fA-F]{1,4})\]|\b[a-z_]+\[\+0x([0-9a-fA-F]{1,4})\]")


def mentioned(globs_docs, globs_code, keyword=None):
    out = collections.defaultdict(list)
    for rel, ln, line in read_files(globs_docs) + read_files(globs_code):
        if keyword and not keyword.search(line):
            continue
        for m in OFF.finditer(line):
            v = int(next(g for g in m.groups() if g), 16)
            if len(out[v]) < 2:
                out[v].append(f"{rel}:{ln}")
    return out


def abs_census(listing):
    """-> {record: {offset: {reads, writes, fns:set, sites:[addr]}}}"""
    res = {k: collections.defaultdict(lambda: {"r": 0, "w": 0, "fns": set(), "sites": []}) for k in ABS_RECORDS}
    pat = re.compile(r"0x0*([0-9a-f]{6})\b")
    spans = {k: (v[0], v[0] + v[1] * v[2]) for k, v in ABS_RECORDS.items()}
    with open(listing, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            try:
                fn, rest = line.rstrip("\n").split("\t", 1)
                addr, ins = rest.split(": ", 1)
            except ValueError:
                continue
            if "[" not in ins:
                continue
            mnem = ins.split(" ", 1)[0].upper()
            if mnem in ("LEA", "NOP"):
                continue
            ops = ins[len(mnem):]
            first_mem = ops.lstrip().startswith(("byte ptr [", "word ptr [", "dword ptr [", "qword ptr [", "["))
            for br in re.findall(r"\[([^\]]*)\]", ops):
                for m in pat.finditer(br):
                    d = int(m.group(1), 16)
                    for name, (lo, hi) in spans.items():
                        if lo <= d < hi:
                            base, stride, _n, *_ = ABS_RECORDS[name]
                            off = (d - base) % stride
                            e = res[name][off]
                            if mnem in WRITERS and first_mem and mnem != "MOV_" and not mnem.startswith("CMP"):
                                e["w"] += 1
                            else:
                                e["r"] += 1
                            e["fns"].add(fn)
                            if len(e["sites"]) < 3:
                                e["sites"].append(addr)
    return res


_dec_cache = {}


def decompile(addr, outdir):
    p = os.path.join(outdir, "decomp", f"{addr:06x}.c")
    if os.path.exists(p):
        return open(p).read()
    try:
        t = urllib.request.urlopen(f"{GHIDRA}/decompile_function?address=0x{addr:x}", timeout=120).read().decode()
    except Exception:
        t = ""
    os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, "w").write(t)
    return t


ACC = re.compile(r"\*\(\s*(?:[A-Za-z_][\w ]*?)\s*\*\)\s*\(\s*(?:\(\w+\s*\*?\))?param_1\s*\+\s*(0x[0-9a-f]+|\d+)\s*\)\s*(\|=|&=|\+=|-=|\^=|=(?!=))?")
ACC2 = re.compile(r"\bparam_1\[(\d+)\]\s*(\|=|&=|\+=|-=|\^=|=(?!=))?")
ACC3 = re.compile(r"\(param_1\s*\+\s*(0x[0-9a-f]+)\)")
# `FUN_x(param_1, ...)` / `FUN_x(param_1)` only: `FUN_x(param_1 + 0x3d, ...)` hands the callee a
# POINTER INTO the thing (a position), so its `param_1 + 1` is the thing's +0x3e, not a field +0x1.
CALL1 = re.compile(r"\bFUN_00([0-9a-f]{6})\(param_1\s*[,)]")
# A switch on the thing's own TYPE byte (FUN_004ed640 the state change, FUN_004ef180 the delete, ...):
# only the arm for the type being surveyed is followed (row 14, 2026-11-09: following every arm
# filed 24 person/building/vehicle/shape fields under scenery).
TYPE_SWITCH = re.compile(r"switch\s*\(\s*\*\s*\((?:undefined1|byte|char)\s*\*\)\s*\(param_1\s*\+\s*0x2a\)\s*\)\s*\{")
TYPE_IF = re.compile(r"if\s*\(\s*\*\s*\((?:undefined1|byte|char)\s*\*\)\s*\(param_1\s*\+\s*0x2a\)\s*(==|!=)\s*('(?:\\x[0-9a-f]{2}|\\.|[^'])'|0x[0-9a-f]+|\d+)\s*\)")
_ESC = {"0": 0, "a": 7, "b": 8, "t": 9, "n": 10, "v": 11, "f": 12, "r": 13}


def _lit(v):
    """A Ghidra comparison literal: 5, 0x5, '\x05', '\a', '\n' ..."""
    if v.startswith("'"):
        c = v[1:-1]
        if c.startswith("\\x"):
            return int(c[2:], 16)
        if c.startswith("\\"):
            return _ESC.get(c[1], ord(c[1]))
        return ord(c)
    return int(v, 0)


def _block_end(body, i):
    """Index just past the brace block opening at body[i] == '{'."""
    depth = 0
    for j in range(i, len(body)):
        if body[j] == "{":
            depth += 1
        elif body[j] == "}":
            depth -= 1
            if depth == 0:
                return j + 1
    return len(body)


SWITCH_LABEL = re.compile(r"^(switchD_\w+):[ \t]*$", re.M)


def _blank_orphan_labels(orig, kept):
    """Ghidra emits the body of a nested switch case that other code shares as `switchD_xxx_caseD_NN:`
    AFTER the function's last `return`, reached by `goto` from inside one type's arm (FUN_004ef180: the
    effect's subtype 0x4f arm).  Once that arm is blanked nothing reaches the label, but its text, which
    follows the switch, was still counted for every other type.  Blank such a label block when the
    original had a `goto` to it and the filtered text has none left."""
    out = list(kept)
    for m in SWITCH_LABEL.finditer(kept):
        name = m.group(1)
        if ("goto " + name + ";") in orig and ("goto " + name + ";") not in kept:
            nxt = re.compile(r"^\w+:[ \t]*$|^}", re.M).search(kept, m.end())
            hi = nxt.start() if nxt else len(kept)
            for j in range(m.start(), hi):
                out[j] = " "
    return "".join(out)


def type_filtered(body, t):
    """`body` with the arms of every type switch that cannot run for type `t` blanked out, and the
    then-block of every `if (param_1+0x2a == N)` for N != t (and `!= t`) blanked out."""
    out = list(body)
    for m in TYPE_SWITCH.finditer(body):
        lo = m.end() - 1
        hi = _block_end(body, lo)
        arms = list(re.finditer(r"\bcase\s+(0x[0-9a-f]+|\d+)\s*:|\bdefault\s*:", body[lo:hi]))
        for k, a in enumerate(arms):
            a_lo = lo + a.start()
            a_hi = lo + arms[k + 1].start() if k + 1 < len(arms) else hi - 1
            if a.group(1) is None:
                keep = not any(int(x.group(1), 0) == t for x in arms if x.group(1))
            else:
                # fall-through: an empty arm runs the next arm's code
                keep = int(a.group(1), 0) == t
                if not keep:
                    kk = k
                    while kk > 0 and not body[lo + arms[kk - 1].end():lo + arms[kk].start()].strip():
                        kk -= 1
                        if arms[kk].group(1) and int(arms[kk].group(1), 0) == t:
                            keep = True
            if not keep:
                for j in range(a_lo, a_hi):
                    out[j] = " "
    body2 = "".join(out)
    body2 = _blank_orphan_labels(body, body2)
    for m in TYPE_IF.finditer(body2):
        n = _lit(m.group(2))
        dead = (m.group(1) == "==" and n != t) or (m.group(1) == "!=" and n == t)
        rest = body2[m.end():]
        k = len(rest) - len(rest.lstrip())
        if dead and rest[k:k + 1] == "{":
            lo = m.end() + k
            hi = _block_end(body2, lo)
            out = list(body2)
            for j in range(lo, hi):
                out[j] = " "
            body2 = "".join(out)
    return body2


def thing_census(outdir, depth=4, cap=2000):
    res = {}
    for t, (name, h, *_rest) in THING_TYPES.items():
        seen = {h: 0}
        queue = [h]
        fields = collections.defaultdict(lambda: {"r": 0, "w": 0, "fns": set()})
        while queue and len(seen) < cap:
            a = queue.pop(0)
            txt = decompile(a, outdir)
            if not txt:
                continue
            body = type_filtered(txt, t)
            hits = []
            for m in ACC.finditer(body):
                off = int(m.group(1), 0)
                hits.append((off, bool(m.group(2) and m.group(2) == "=") or bool(m.group(2)), m.group(2)))
            for m in ACC2.finditer(body):
                hits.append((int(m.group(1)) * 4, bool(m.group(2)), m.group(2)))
            seen_off_pos = set(int(m.group(1), 0) for m in ACC.finditer(body))
            for m in ACC3.finditer(body):
                off = int(m.group(1), 16)
                if off not in seen_off_pos:       # `(param_1 + 0x..)` in an arithmetic / call context
                    hits.append((off, False, None))
            for off, isw, op in hits:
                f = fields[off]
                if op in ("|=", "&=", "+=", "-=", "^="):
                    f["r"] += 1
                    f["w"] += 1
                elif isw:
                    f["w"] += 1
                else:
                    f["r"] += 1
                f["fns"].add(a)
            d = seen[a]
            if d < depth:
                for m in CALL1.finditer(body):
                    c = int(m.group(1), 16)
                    if c not in seen:
                        seen[c] = d + 1
                        queue.append(c)
        res[t] = {"name": name, "handler": h, "functions": len(seen),
                  "fields": {off: {"r": f["r"], "w": f["w"], "fns": sorted(f["fns"])[:6], "nfn": len(f["fns"])}
                             for off, f in sorted(fields.items())}}
    return res


def run(outdir):
    listing = os.path.join(game_dir(), "d3d_listing.txt")
    out = {"abs": {}, "thing": {}}
    cen = abs_census(listing)
    for name, (base, stride, n, dg, cg, kw) in ABS_RECORDS.items():
        ment = mentioned(dg, cg, kw)
        rows = []
        for off, e in sorted(cen[name].items()):
            rows.append({"off": off, "r": e["r"], "w": e["w"], "nfn": len(e["fns"]), "sites": e["sites"],
                         "mentioned": bool(ment.get(off)), "where": ment.get(off, [""])[0]})
        out["abs"][name] = {"base": base, "stride": stride, "rows": rows}
    tc = thing_census(outdir)
    for t, rec in tc.items():
        name, _h, dg, cg = THING_TYPES[t]
        ment = mentioned(dg, cg)
        gen = mentioned(GENERIC_DOCS, [])       # reported separately: these three globs are so broad they name nearly everything
        if t != 1:                      # the common thing header is documented once, in person.md
            for off in COMMON_HEADER:
                if not ment.get(off):
                    ment[off] = ["docs/engine/person.md (common header)"]
        rows = []
        for off, f in rec["fields"].items():
            if off > 0x200:
                continue
            rows.append({"off": off, "r": f["r"], "w": f["w"], "nfn": f["nfn"], "fns": [f"0x{x:06x}" for x in f["fns"]],
                         "mentioned": bool(ment.get(off)), "where": ment.get(off, [""])[0],
                         "generic": bool(gen.get(off)) and not ment.get(off)})
        out["thing"][str(t)] = {"name": name, "handler": rec["handler"], "functions": rec["functions"], "rows": rows,
                                "has_docs": bool(dg)}
    json.dump(out, open(os.path.join(outdir, "fields.json"), "w"))
    for name, r in out["abs"].items():
        rr = r["rows"]
        print(f"{name}: {len(rr)} offsets touched, {sum(1 for x in rr if x['mentioned'])} mentioned")
    for t, r in out["thing"].items():
        rr = r["rows"]
        print(f"thing type {t} {r['name']}: {r['functions']} fns, {len(rr)} offsets, {sum(1 for x in rr if x['mentioned'])} mentioned, "
              f"{sum(1 for x in rr if x['generic'])} more only in the generic docs")


if __name__ == "__main__":
    run(os.environ.get("SURVEY_OUT", os.path.join(REPO, ".survey-cache")))
