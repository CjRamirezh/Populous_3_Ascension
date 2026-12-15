#!/usr/bin/env python3
"""Survey stage 4: every ESTIMATED / OPEN / INFERRED / not-built / TODO / needs-decoding marker.

Scans docs/**/*.md (not the three census documents, the gap register, the audit documents
themselves, or the append-only history files) and every *.gd.  A hit is a line that states a gap
in one of the fixed phrasings below.  A hit is TRACKED when the same line shares a routine or
data address (0x4xxxxx..0x9xxxxx) or a distinctive identifier with docs/inferred-audit.md,
docs/status.md or docs/gap-register.md (so one decode agent already has it on a list); the rest
are UNTRACKED and listed.  Closed rows ("closed", "DECODED and BUILT", "no longer", "RETRACTED",
"was ESTIMATED", "formerly") are dropped by a text filter, which is blunt: a marker that mentions
its own closure on the same line is lost, a stale open marker beside a closed one survives.
"""
import os
import re
import sys
import json
import glob
import collections

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)

PAT = re.compile(
    r"\*\*(?:ESTIMATED|OPEN|INFERRED|UNBUILT|NOT BUILT|NOT YET BUILT)\*\*|\b(?:ESTIMATED|INFERRED):|"
    r"\bnot built\b|\bnot yet built\b|\bunbuilt\b|decoded,? (?:but )?not (?:yet )?built|\bTODO\b|\bFIXME\b|"
    r"needs? decoding|\bundecoded\b|\bnot decoded\b|\bstand-in\b|\bESTIMATE\b|\bOPEN:|\bstill open\b|"
    r"\bunverified\b|\bunexplained\b|\bnot modelled\b|\bnot implemented\b",
    re.I)
CLOSED = re.compile(r"\bclosed\b|DECODED and BUILT|no longer|RETRACTED|\bwas (?:ESTIMATED|INFERRED|OPEN)|formerly|"
                    r"\bresolved\b|\bfixed\b|used to read|\bnow (?:decoded|built|DECODED)|CLOSED|\bsuperseded\b|"
                    r"\bobsolete\b|\bANSWERED\b|\bis done\b", re.I)
ADDR = re.compile(r"0x0*([4-9][0-9a-f]{5})\b|FUN_00([4-9][0-9a-f]{5})", re.I)
SKIP_DOCS = ("docs/engine/unmapped/", "docs/gap-register", "docs/inferred-audit.md", "docs/status.md",
             "docs/overnight", "docs/soak", "docs/coverage-survey", "docs/ai-audit.md", "docs/decode-debt.md",
             "docs/audit/")


def tracked_keys():
    keys = set()
    for p in ("docs/inferred-audit.md", "docs/status.md", "docs/gap-register.md", "docs/decode-debt.md"):
        txt = open(os.path.join(REPO, p), encoding="utf-8", errors="replace").read()
        for m in ADDR.finditer(txt):
            keys.add(int(m.group(1) or m.group(2), 16))
    return keys


def run(outdir):
    tk = tracked_keys()
    hits = []
    files = [f for f in glob.glob(os.path.join(REPO, "docs/**/*.md"), recursive=True)]
    gds = [f for f in glob.glob(os.path.join(REPO, "**/*.gd"), recursive=True)
           if not os.path.relpath(f, REPO).startswith((".godot", ".claude", "tests", ".survey", "addons"))]
    for p in files + gds:
        rel = os.path.relpath(p, REPO)
        if rel.endswith(".md") and (rel.startswith(SKIP_DOCS) or os.path.basename(rel) == "README.md"):
            continue            # README files are indexes: their status words describe other documents
        try:
            lines = open(p, encoding="utf-8", errors="replace").read().split("\n")
        except OSError:
            continue
        for i, line in enumerate(lines, 1):
            if not PAT.search(line) or CLOSED.search(line):
                continue
            if rel.endswith(".md") and (line.startswith("|") and line.count("|") > 6 and "OPEN" not in line):
                pass
            addrs = {int(m.group(1) or m.group(2), 16) for m in ADDR.finditer(line)}
            near = " ".join(lines[max(0, i - 2):i + 1]) if rel.endswith(".gd") else line
            addrs |= {int(m.group(1) or m.group(2), 16) for m in ADDR.finditer(near)}
            tracked = bool(addrs & tk)
            hits.append({"file": rel, "line": i, "text": re.sub(r"\s+", " ", line.strip())[:170],
                         "tracked": tracked, "addrs": sorted(f"0x{a:06x}" for a in addrs)[:3],
                         "kind": "code" if rel.endswith(".gd") else "doc"})
    json.dump(hits, open(os.path.join(outdir, "markers.json"), "w"))
    n = len(hits)
    ut = [h for h in hits if not h["tracked"]]
    print(f"markers {n}: code {sum(1 for h in hits if h['kind']=='code')}, doc {sum(1 for h in hits if h['kind']=='doc')}; "
          f"tracked {n-len(ut)}, untracked {len(ut)}")
    by = collections.Counter(h["file"] for h in ut)
    print(by.most_common(15))


if __name__ == "__main__":
    run(os.environ.get("SURVEY_OUT", os.path.join(REPO, ".survey-cache")))
