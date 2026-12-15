#!/usr/bin/env python3
"""List GDScript constants / engine-address vars that are declared and never read.

    python3 tools/unwired_consts.py [--all] [--json out.json]

A decoded value that no code reads is a decode that never shipped (CLAUDE.md:
"A uniform that is DECLARED and never read is a decode that never shipped").
This scans sim/ render/ ui/ audio/ Main.gd Settings.gd for top-level
`const NAME`, `static var NAME`/`var NAME` whose declaration or trailing
comment carries an engine address, and `enum` members, then counts whole-word
uses of the identifier after stripping comments.  Output rows are identifiers
whose only occurrence in the production tree is the declaration itself.

Columns: where declared, the identifier, whether a TEST reads it (a test-only
reader means the value is pinned but not consumed by the game), the engine
address mentioned near the declaration (if any), and the declaration text.

Heuristics, so expect noise: an identifier used only through a string key
built at run time, via `get()/call()` with a computed name, or exported to a
scene will look unused.  `--all` also prints the ones with an address-free
declaration; the default keeps only those whose declaration or the three
comment lines above it mention an address (the real "decode leftovers").
"""
import os
import re
import sys
import json

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROD_DIRS = ["sim", "render", "ui", "audio"]
PROD_FILES = ["Main.gd", "Settings.gd"]
ALL_DIRS = PROD_DIRS + ["tests", "tools"]

ADDR = re.compile(r"0x[0-9a-fA-F]{5,8}|FUN_[0-9a-f]{8}")
DECL = re.compile(r"^(?:static\s+)?(const|var|enum)\s+([A-Za-z_][A-Za-z0-9_]*)")
ENUM_MEMBER = re.compile(r"([A-Z][A-Z0-9_]+)\s*(?:=|,|\})")


def gd_files(dirs, files=()):
    out = []
    for d in dirs:
        for root, _dn, fs in os.walk(os.path.join(REPO, d)):
            for f in fs:
                if f.endswith(".gd"):
                    out.append(os.path.join(root, f))
    for f in files:
        p = os.path.join(REPO, f)
        if os.path.exists(p):
            out.append(p)
    return sorted(out)


def strip_comment(line):
    """Drop a # comment, respecting simple string literals."""
    q = None
    for i, ch in enumerate(line):
        if q:
            if ch == q and line[i - 1] != "\\":
                q = None
        elif ch in "\"'":
            q = ch
        elif ch == "#":
            return line[:i]
    return line


def main():
    show_all = "--all" in sys.argv
    out_json = None
    if "--json" in sys.argv:
        out_json = sys.argv[sys.argv.index("--json") + 1]

    prod = gd_files(PROD_DIRS, PROD_FILES)
    tests = [p for p in gd_files(["tests", "tools"]) if p not in prod]

    def load(paths):
        d = {}
        for p in paths:
            lines = open(p, encoding="utf-8", errors="replace").read().split("\n")
            d[p] = lines
        return d

    prod_src, test_src = load(prod), load(tests)
    prod_text = {p: "\n".join(strip_comment(l) for l in ls) for p, ls in prod_src.items()}
    test_text = {p: "\n".join(strip_comment(l) for l in ls) for p, ls in test_src.items()}
    ident = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
    import collections
    prod_cnt = collections.Counter(ident.findall("\n".join(prod_text.values())))
    test_cnt = collections.Counter(ident.findall("\n".join(test_text.values())))
    # also: uses in gdshader / json that name the identifier are ignored on purpose.

    decls = []
    for p, ls in prod_src.items():
        for i, raw in enumerate(ls):
            if raw[:1] in (" ", "\t", "#", ""):
                continue
            m = DECL.match(raw)
            if not m:
                continue
            kind, name = m.group(1), m.group(2)
            ctx = raw + " " + " ".join(ls[max(0, i - 3):i]) + " " + (ls[i + 1] if i + 1 < len(ls) else "")
            addr = ADDR.search(ctx)
            names = [name]
            if kind == "enum":
                body = raw
                j = i
                while "}" not in body and j + 1 < len(ls):
                    j += 1
                    body += " " + ls[j]
                names = [n for n in ENUM_MEMBER.findall(strip_comment(body.split("{", 1)[-1]))]
            for nm in names:
                decls.append((p, i + 1, kind, nm, addr.group(0) if addr else "", raw.strip()[:140]))

    rows = []
    for p, ln, kind, nm, addr, text in decls:
        if kind == "var" and not addr:
            continue                      # plain state, not a decode leftover
        n_prod = prod_cnt.get(nm, 0)
        if n_prod > 1:
            continue
        n_test = test_cnt.get(nm, 0)
        if not addr and not show_all:
            continue
        rows.append({"file": os.path.relpath(p, REPO), "line": ln, "kind": kind, "name": nm,
                     "address": addr, "test_reads": n_test, "decl": text})

    rows.sort(key=lambda r: (r["file"], r["line"]))
    for r in rows:
        t = "test-only" if r["test_reads"] else "no reader"
        print(f"{r['file']}:{r['line']}  {r['name']}  [{t}]  {r['address'] or '-'}  | {r['decl']}")
    print(f"\n{len(rows)} unwired identifiers "
          f"({sum(1 for r in rows if not r['test_reads'])} unread anywhere, "
          f"{sum(1 for r in rows if r['test_reads'])} read only by tests); "
          f"scanned {len(prod)} production files, {len(decls)} declarations")
    if out_json:
        json.dump(rows, open(out_json, "w"), indent=1)


if __name__ == "__main__":
    main()
