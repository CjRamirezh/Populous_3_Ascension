#!/usr/bin/env python3
"""Survey helper: a quick, MECHANICAL look at routines through Ghidra's decompiler.

    python3 tools/coverage_lookat.py 0x4741b0 0x424ab0 ...      # print a digest of each
    python3 tools/coverage_lookat.py --lead-file routines.json N # digest the top N leads

A digest is: decompiled line count, callers per Ghidra, string literals, the globals (DAT_xxxxxx) it
touches most, the callees, and the first lines.  It exists so a lead is not obviously dead code
(a stub, a thunk, a table) before an Opus agent spends a decode on it.  It does not interpret anything.
Needs the headless Ghidra server on :8089 with D3DPopTB.exe loaded and analysed.
"""
import os
import re
import sys
import json
import collections
import urllib.request

GHIDRA = "http://127.0.0.1:8089"


def get(path):
    return urllib.request.urlopen(GHIDRA + path, timeout=120).read().decode()


def digest(addr):
    txt = get(f"/decompile_function?address=0x{addr:x}")
    lines = [l for l in txt.split("\n") if l.strip()]
    strs = re.findall(r'"([^"\\]{3,60})"', txt)
    glob = collections.Counter(re.findall(r"\b(?:DAT|PTR_DAT|s_[A-Za-z0-9_]*)_?0?0?([0-9a-f]{6})\b", txt))
    callees = []
    for m in re.finditer(r"\bFUN_00([0-9a-f]{6})\(", txt):
        c = m.group(1)
        if c not in callees:
            callees.append(c)
    try:
        callers = get(f"/get_function_callers?address=0x{addr:x}").strip().split("\n")
    except Exception:
        callers = []
    return {"addr": addr, "lines": len(lines), "strings": strs[:6], "globals": [f"0x{g}" for g, _ in glob.most_common(6)],
            "callees": callees[:10], "ncallers": len([c for c in callers if c.strip()]),
            "head": [l.strip()[:110] for l in lines[:14]]}


if __name__ == "__main__":
    args = [a for a in sys.argv[1:]]
    if args and args[0] == "--lead-file":
        D = json.load(open(args[1]))["rows"]
        n = int(args[2])
        want = [r["addr"] for r in D][:n]
    else:
        want = [int(a, 0) for a in args]
    out = []
    for a in want:
        d = digest(a)
        out.append(d)
        print(f"== 0x{a:06x}: {d['lines']} decompiled lines, {d['ncallers']} callers (Ghidra), strings {d['strings']}")
        print("   globals", d["globals"], "callees", d["callees"])
        for l in d["head"][:int(os.environ.get('HEADLINES', '6'))]:
            print("     ", l)
    if os.environ.get("LOOKAT_JSON"):
        json.dump(out, open(os.environ["LOOKAT_JSON"], "w"))
