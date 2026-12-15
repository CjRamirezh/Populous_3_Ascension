#!/usr/bin/env python3
"""Coverage survey (QUEUE 2z): what of D3DPopTB.exe is still undecoded or unbuilt?

    python3 tools/coverage_survey.py routines   # section 1: routines, reachability, ranking
    python3 tools/coverage_survey.py fields     # section 2: record fields read vs modelled
    python3 tools/coverage_survey.py consts     # section 3: constant.dat / binding rows
    python3 tools/coverage_survey.py markers    # section 4: ESTIMATED/OPEN/TODO markers
    python3 tools/coverage_survey.py all

Each stage writes a JSON file into $SURVEY_OUT (default <repo>/.survey-cache, never
committed); tools/coverage_survey_doc.py turns them into docs/coverage-survey.md.
This tool is a MECHANICAL SURVEY: it collects and ranks leads, it decodes
nothing.  Read the "Blind spots" section of docs/coverage-survey.md before
trusting a number.

It builds on tools/exe_coverage.py (routine starts, citation scan, census
buckets).  New here: a capstone call graph over every routine (rel32 calls and
tail jumps, `push/mov imm` function pointers, and data-table pointers whose
table base is loaded by reachable code), BFS reachability from the in-game
frame / turn roots, a code-cited vs doc-only-cited split, and a cross-check
against the headless Ghidra server's function list (optional; start it with
~/ghidra-mcp/run-headless.sh, see the ghidra-headless-server memory note).
"""
import os
import re
import sys
import json
import bisect
import struct
import collections
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import exe_coverage as EC  # noqa: E402

REPO = EC.REPO
OUT = os.environ.get("SURVEY_OUT", os.path.join(REPO, ".survey-cache"))
os.makedirs(OUT, exist_ok=True)
GHIDRA = "http://127.0.0.1:8089"

# Roots.  The main loop 0x4a4450 (a bogus Ghidra "function" 0x48bc85 swallows it) switches on
# the game state at 0x4a474e; the in-game arm calls 0x4a4960, whose body (to 0x4a4df0) holds the
# input / turn / draw blocks.  0x4a5590 is the clock, 0x4ec6f0 the per-turn thing walker.
FRAME_LO, FRAME_HI = 0x4A4960, 0x4A4DF0
EXTRA_ROOTS = [0x4A4960, 0x4A5590, 0x4EC6F0, 0x4ED700]
MAIN_LOOP_ROOTS = [0x4A4450]


def ghidra(path):
    return urllib.request.urlopen(GHIDRA + path, timeout=120).read().decode()


def build_routines():
    import capstone
    game = EC.find_game_dir()
    census = EC.parse_census()
    cites, code_cites = EC.scan_mentions()
    base, text, datas = EC.load_exe(game)
    routines = EC.find_starts(text, datas, census, game)
    lo, data = text
    starts = [r["addr"] for r in routines]
    sset = set(starts)
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
    md.detail = True
    X_IMM, X_MEM = capstone.x86.X86_OP_IMM, capstone.x86.X86_OP_MEM
    rel_edges = collections.defaultdict(set)
    imm_edges = collections.defaultdict(set)
    imm_data = collections.defaultdict(set)
    callers_rel = collections.defaultdict(set)
    callers_abs = collections.defaultdict(set)
    ins_count = {}
    iat_calls = collections.defaultdict(int)
    for r in routines:
        a = r["addr"]
        code = data[a - lo:a - lo + r["size"]]
        n = 0
        for ins in md.disasm(code, a):
            n += 1
            if ins.mnemonic in ("call", "jmp") and ins.operands and ins.operands[0].type == X_IMM:
                t = ins.operands[0].imm
                if t in sset and t != a:
                    rel_edges[a].add(t)
                    callers_rel[t].add(a)
                continue
            for op in ins.operands:
                v = None
                if op.type == X_IMM:
                    v = op.imm & 0xFFFFFFFF
                elif op.type == X_MEM and op.mem.base == 0 and op.mem.disp:
                    v = op.mem.disp & 0xFFFFFFFF
                    if ins.mnemonic == "call" and op.mem.index == 0:
                        iat_calls[a] += 1
                if v is None:
                    continue
                if op.type == X_IMM and v in sset and v != a:
                    imm_edges[a].add(v)
                    callers_abs[v].add(a)
                elif v >= 0x587000:
                    imm_data[a].add(v)
        ins_count[a] = n
    table_ptrs = collections.defaultdict(list)
    for dlo, dd in datas:
        for i in range(0, len(dd) - 3, 4):
            v = struct.unpack_from("<I", dd, i)[0]
            if v in sset:
                table_ptrs[v].append(dlo + i)
    return dict(routines=routines, starts=starts, sset=sset, census=census, cites=cites,
                code_cites=code_cites, rel_edges=rel_edges, imm_edges=imm_edges, imm_data=imm_data,
                callers_rel=callers_rel, callers_abs=callers_abs, table_ptrs=table_ptrs,
                text=text, datas=datas, iat_calls=iat_calls, ins_count=ins_count, game=game)


def reach(S, roots, tables=True):
    """BFS over rel32 + imm-pointer edges.  A data-table pointer joins when reachable code loads
    the table's base (an immediate within 0x800 below the pointer's slot)."""
    seen = set(r for r in roots if r in S["sset"])
    stack = list(seen)
    # Group pointer slots into runs of consecutive dwords (a jump/callback table); reachable code
    # "loads" a run when an immediate / displacement lies in [run start, run end].
    slots = sorted((s, t) for t, ss in S["table_ptrs"].items() for s in ss)
    runs = []
    for s, t in slots:
        if runs and s - runs[-1]["end"] <= 4:
            runs[-1]["end"] = s
            runs[-1]["targets"].append(t)
        else:
            runs.append({"start": s, "end": s, "targets": [t]})
    keys = [r["start"] for r in runs]
    order = sorted(range(len(runs)), key=lambda i: keys[i])
    keys = [keys[i] for i in order]
    runs = [runs[i] for i in order]
    loaded = set()
    while stack:
        a = stack.pop()
        for t in S["rel_edges"].get(a, set()) | S["imm_edges"].get(a, set()):
            if t not in seen:
                seen.add(t)
                stack.append(t)
        for v in (S["imm_data"].get(a, ()) if tables else ()):
            j = bisect.bisect_right(keys, v) - 1
            # runs may overlap windows; scan back a few
            for k in range(j, max(j - 4, -1), -1):
                r = runs[k]
                if r["start"] <= v <= r["end"] + 3 and id(r) not in loaded:
                    loaded.add(id(r))
                    for t in r["targets"]:
                        if t not in seen:
                            seen.add(t)
                            stack.append(t)
    return seen


def frame_roots(S):
    import capstone
    lo, data = S["text"]
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
    roots = set(EXTRA_ROOTS)
    for ins in md.disasm(data[FRAME_LO - lo:FRAME_HI - lo], FRAME_LO):
        if ins.mnemonic in ("call", "jmp") and ins.op_str.startswith("0x"):
            t = int(ins.op_str, 16)
            if t in S["sset"]:
                roots.add(t)
        elif ins.mnemonic in ("push", "mov"):
            m = re.search(r"0x([0-9a-f]{6})\b", ins.op_str)
            if m and int(m.group(1), 16) in S["sset"]:
                roots.add(int(m.group(1), 16))
    return roots


def stage_routines():
    S = build_routines()
    R = S["routines"]
    cites_sorted = sorted(S["cites"])
    code_sorted = sorted(S["code_cites"])
    roots = frame_roots(S)
    ingame = reach(S, roots, tables=False)          # direct calls / tail jumps / pushed pointers only
    ingame_t = reach(S, roots, tables=True)         # ... plus data tables whose run is loaded
    anyreach = reach(S, roots | set(MAIN_LOOP_ROOTS) | {S["starts"][0]}, tables=True)
    turn = reach(S, [0x4EC6F0], tables=False)
    try:
        bodies = json.load(open(os.path.join(OUT, "ghidra_bodies.json")))
        gh = {int(a, 16): v[0] for a, v in bodies.items() if v[0]}
    except Exception:
        gh = {}
    # Ghidra call-graph in-degree (distinct callers), as a third caller count.
    gh_callers = collections.defaultdict(set)
    p = os.path.join(OUT, "cg.txt")
    if os.path.exists(p):
        for line in open(p):
            m = re.match(r"\S+@([0-9a-f]+) -> \S+@([0-9a-f]+)", line)
            if m:
                gh_callers[int(m.group(2), 16)].add(int(m.group(1), 16))

    def cited(a, size, srt, tbl):
        if a in tbl:
            return "exact", tbl[a]
        j = bisect.bisect_left(srt, a)
        if j < len(srt) and srt[j] < a + size:
            return "inner", tbl[srt[j]]
        return "none", ""

    # census notes: lines of the three census documents that mention a routine OUTSIDE its table row
    # (the census is excluded from the citation scan, so this is where "dead / no writer / editor only"
    # verdicts about uncited routines live).
    notes = {}
    for fn in sorted(os.listdir(EC.CENSUS_DIR)):
        if not fn.endswith(".md"):
            continue
        for ln, line in enumerate(open(os.path.join(EC.CENSUS_DIR, fn), encoding="utf-8"), 1):
            if line.startswith("| `"):
                continue
            for rx in (EC.HEX, EC.BARE):
                for m in rx.finditer(line):
                    v = int(m.group(1), 16)
                    e = notes.setdefault(v, [0, f"{fn}:{ln}", line.strip()[:240]])
                    e[0] += 1
    rows = []
    for r in R:
        a = r["addr"]
        c, where = cited(a, r["size"], cites_sorted, S["cites"])
        cc, cwhere = cited(a, r["size"], code_sorted, S["code_cites"])
        cen = S["census"].get(a, {})
        rows.append(dict(
            addr=a, size=r["size"], rel=len(S["callers_rel"].get(a, ())),
            absrefs=len(S["callers_abs"].get(a, ())) + len(S["table_ptrs"].get(a, ())),
            ghcallers=len(gh_callers.get(a, ())),
            bucket=EC.bucket_for(r, S["census"]), ingame=a in ingame, ingame_t=a in ingame_t, turn=a in turn,
            anyreach=a in anyreach, ghidra=a in gh, ins=S["ins_count"].get(a, 0),
            iat=S["iat_calls"].get(a, 0), cite=c, where=where, codecite=cc, codewhere=cwhere,
            purpose=cen.get("purpose", "")[:200], ourbuild=cen.get("ourbuild", "")[:120],
            census_file=cen.get("census_file", ""),
            note_n=notes.get(a, [0, "", ""])[0], note_where=notes.get(a, [0, "", ""])[1],
            note=notes.get(a, [0, "", ""])[2]))
    meta = dict(roots=sorted(roots), n_ingame=len(ingame), n_ingame_tables=len(ingame_t), n_turn=len(turn), n_any=len(anyreach),
                n_ghidra_functions=len(gh), n_routines=len(R), n_gh_cg_nodes=len(gh_callers))
    json.dump(dict(meta=meta, rows=rows), open(os.path.join(OUT, "routines.json"), "w"))
    return meta, rows


def main():
    stage = sys.argv[1] if len(sys.argv) > 1 else "routines"
    if stage in ("routines", "all"):
        meta, rows = stage_routines()
        print(meta)
    if stage in ("fields", "all"):
        import coverage_fields
        coverage_fields.run(OUT)
    if stage in ("consts", "all"):
        import coverage_consts
        coverage_consts.run(OUT)
    if stage in ("markers", "all"):
        import coverage_markers
        coverage_markers.run(OUT)


if __name__ == "__main__":
    main()
