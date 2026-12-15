#!/usr/bin/env python3
"""How much of D3DPopTB.exe's code does the repo's documentation / code mention?

    python3 tools/exe_coverage.py [--json out.json] [--top N] [--clusters N]

What it does
------------
1. Finds every routine start in `.text`: the target of any `call rel32`
   (E8), plus every address the three code censuses
   (docs/engine/unmapped/*.md) list as a routine, plus any 4-byte value in a
   data section that equals a call target or sits on a conventional prologue
   (function-pointer tables).  A routine's size runs to the next start, with
   trailing int3 / nop padding trimmed.
2. Scans every document and source file for hex addresses (`0x00412345`,
   `0x412345`, `FUN_00412345`, `LAB_`/`DAT_`, bare `00412345`).  The three
   census documents are EXCLUDED from this scan: they list every routine by
   construction, so counting them would make coverage 100% and say nothing.
   They are used only for classification (class / purpose / "our build").
3. A routine is `exact` when its start is cited, `inner` when only an address
   inside it is, and `none` otherwise.  Results are grouped by subsystem and
   the largest runs of uncited routines are listed as clusters, each with its
   size, external callers and the ASCII strings its code addresses (the
   cheapest hint at what feature a cluster belongs to).

Caveats (read before trusting a number)
---------------------------------------
* Docs also cite popTB.exe (software build) addresses, which use a different
  numbering; a popTB citation that happens to equal a D3D start counts as a
  D3D citation.  Coverage is therefore an UPPER bound.
* "Cited" means somebody wrote the address down, not that it is decoded; the
  census tables' `our build` column (MISSING / PARTIAL) is the better gap
  signal and is reported separately.
* Library code (>= 0x526000: Win32 layer, 2-D draw library, libpng/zlib, CRT,
  sound manager, video decoder) is bucketed by address range and reported but
  excluded from the "game" coverage figure.

The game directory defaults to ../oldgamefiles next to the repo, falling back
to <repo>/oldgamefiles; override with POP_GAME_DIR.
"""
import os
import re
import sys
import json
import struct
import collections

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

def find_game_dir():
    cands = [os.environ.get("POP_GAME_DIR"),
             os.path.join(REPO, "oldgamefiles"),
             os.path.join(REPO, "..", "..", "..", "oldgamefiles")]
    for c in cands:
        if c and os.path.exists(os.path.join(c, "extracted", "D3DPopTB.exe")):
            return os.path.abspath(c)
    sys.exit("cannot find oldgamefiles/extracted/D3DPopTB.exe (set POP_GAME_DIR)")

CENSUS_DIR = os.path.join(REPO, "docs", "engine", "unmapped")

# Address-range modules for library code (docs/engine/unmapped/0x4c0000-end.md s3).
LIB_RANGES = [
    (0x526000, 0x52f000, "lib-win32"),
    (0x52f000, 0x52fff0, "lib-crt"),
    (0x52fff0, 0x546c40, "lib-2d-draw"),
    (0x546c40, 0x55aca0, "lib-png-zlib"),
    (0x55aca0, 0x56cc00, "lib-crt"),
    (0x56cc00, 0x579900, "lib-sound-mgr"),
    (0x579900, 0x57b000, "lib-movie-stream"),
    (0x57b000, 0x583c00, "lib-tgq-video"),
    (0x583c00, 0x586000, "lib-crt"),
]

CLASS_MAP = {  # census class strings -> bucket
    "sim": "sim", "gameplay-sim": "sim", "gameplay sim": "sim",
    "ai": "ai", "ui": "ui", "render": "render", "rendering": "render",
    "audio": "audio", "net": "net", "network-multiplayer": "net",
    "fileio": "fileio", "file-io": "fileio", "file io": "fileio",
    "platform": "platform", "platform-d3d": "platform-d3d",
    "crt": "crt", "crt-library": "crt", "data": "data", "debug": "debug",
    "dead": "dead", "unknown": "unknown", "fragment": "data", "not code": "data",
}

HEX = re.compile(r"(?<![0-9A-Za-z_])(?:0x|FUN_|LAB_|DAT_|PTR_|SUB_)([0-9a-fA-F]{5,8})\b")
BARE = re.compile(r"(?<![0-9A-Za-z_.])(00[45][0-9a-f]{5})\b")


def split_row(line):
    cells = re.split(r"(?<!\\)\|", line.strip())
    return [c.strip() for c in cells[1:-1]]


def parse_census():
    """addr -> dict(class, purpose, ourbuild, doc, status)."""
    out = {}
    for fn in sorted(os.listdir(CENSUS_DIR)):
        if not fn.endswith(".md"):
            continue
        heading_class = None
        for line in open(os.path.join(CENSUS_DIR, fn), encoding="utf-8"):
            if line.startswith("#### "):
                m = re.match(r"#### (.+?) \(\d+\)", line)
                heading_class = m.group(1).strip().lower() if m else None
                continue
            if not line.startswith("| `"):
                continue
            c = split_row(line)
            m = re.match(r"`(?:0x)?([0-9a-f]{5,8})`", c[0])
            if not m:
                continue
            a = int(m.group(1), 16)
            try:
                csize = int(c[1])
            except ValueError:
                csize = 0
            rec = {"census_file": fn, "class": None, "purpose": "", "ourbuild": "", "doc": "", "size": csize}
            if fn.startswith("0x401000") and len(c) >= 8:
                rec.update({"class": c[4], "purpose": c[6], "ourbuild": c[7]})
            elif fn.startswith("0x460000") and len(c) >= 8:
                rec.update({"class": c[4], "purpose": c[5], "doc": c[6],
                            "ourbuild": "UNKNOWN" if c[3] == "UNKNOWN" else "KNOWN"})
            elif fn.startswith("0x4c0000") and len(c) >= 4:
                rec.update({"class": heading_class, "purpose": c[3], "ourbuild": "UNKNOWN"})
            else:
                continue
            k = (rec["class"] or "unknown").strip("` ").lower()
            rec["bucket"] = CLASS_MAP.get(k, k)
            out[a] = rec
    return out


def scan_mentions():
    """Return (exact_set_of_ints, per-address first citation 'file:line')."""
    cites = {}
    code_cites = {}
    roots = []
    for d, _dirs, files in os.walk(REPO):
        rel = os.path.relpath(d, REPO)
        if (rel.startswith(".git") or rel.startswith(".godot") or rel.startswith("gamedata")
                or rel.startswith(os.path.join("docs", "engine", "unmapped"))
                or rel.startswith(".claude") or rel.startswith(".scratch") or "/img" in rel):
            continue
        for f in files:
            if f.endswith((".md", ".gd", ".py", ".sh", ".gdshader", ".txt")) and \
                    f not in ("gap-register.md", "exe_coverage.py", "DECODE_LIST.md") and not f.startswith(("coverage_", "coverage-survey")):
                roots.append(os.path.join(d, f))
    for p in roots:
        try:
            text = open(p, encoding="utf-8", errors="replace").read()
        except OSError:
            continue
        rel = os.path.relpath(p, REPO)
        for ln, line in enumerate(text.split("\n"), 1):
            for rx in (HEX, BARE):
                for m in rx.finditer(line):
                    v = int(m.group(1), 16)
                    if 0x401000 <= v < 0x586000:
                        if v not in cites:
                            cites[v] = f"{rel}:{ln}"
                        if v not in code_cites and rel.endswith(".gd"):
                            code_cites[v] = f"{rel}:{ln}"
    return cites, code_cites


def load_exe(game):
    import pefile
    pe = pefile.PE(os.path.join(game, "extracted", "D3DPopTB.exe"), fast_load=True)
    base = pe.OPTIONAL_HEADER.ImageBase
    text = None
    datas = []
    for s in pe.sections:
        lo = base + s.VirtualAddress
        if s.Characteristics & 0x20000000:
            if text is None:
                text = (lo, s.get_data())
        else:
            datas.append((lo, s.get_data()))
    return base, text, datas


def load_listing_owner(game):
    """address -> owning Ghidra function, from oldgamefiles/d3d_listing.txt if present (optional)."""
    p = os.path.join(game, "d3d_listing.txt")
    owner = {}
    if not os.path.exists(p):
        return owner
    with open(p, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            try:
                f, rest = line.split("\t", 1)
                a = rest.split(":", 1)[0]
                fa, aa = int(f, 16), int(a, 16)
            except ValueError:
                continue
            if fa == 0x48bc85 and aa in owner:
                continue
            owner[aa] = fa
    return owner


def find_starts(text, datas, census, game=None):
    lo, data = text
    hi = lo + len(data)
    call_targets = collections.Counter()
    for op in (0xE8, 0xE9):
        i = 0
        while True:
            i = data.find(bytes([op]), i)
            if i == -1 or i + 5 > len(data):
                break
            rel = struct.unpack_from("<i", data, i + 1)[0]
            t = lo + i + 5 + rel
            if lo <= t < hi:
                call_targets[(t, op)] += 1
            i += 1
    calls = collections.Counter()
    for (t, op), n in call_targets.items():
        if op == 0xE8:
            calls[t] += n
    starts = set(calls)
    # function-pointer tables: aligned dwords in data that hit a call target or a prologue
    prologues = (b"\x55\x8b\xec", b"\x83\xec", b"\x81\xec", b"\x53\x56", b"\x56\x57", b"\x8b\x44\x24", b"\x8b\x4c\x24", b"\x6a\xff")
    ptr_refs = collections.Counter()
    for dlo, dd in datas:
        for i in range(0, len(dd) - 3, 4):
            v = struct.unpack_from("<I", dd, i)[0]
            if lo <= v < hi:
                ptr_refs[v] += 1
    # also pointers stored inside .text itself (push imm / mov imm) are handled by calls only
    for v in ptr_refs:
        off = v - lo
        if v in calls or any(data[off:off + len(p)] == p for p in prologues):
            starts.add(v)
    for a in census:
        if lo <= a < hi:
            starts.add(a)
    # A call target that has no census row but lies inside a census-listed routine is an
    # internal label (SEH funclet / shared tail), not a function: drop it.
    spans = sorted((a, a + c.get("size", 0)) for a, c in census.items() if c.get("size", 0) > 0)
    import bisect as _b
    keys = [a for a, _ in spans]
    def inside(v):
        j = _b.bisect_right(keys, v) - 1
        return j >= 0 and spans[j][0] < v < spans[j][1]
    owner = load_listing_owner(game) if game else {}
    def inner_listing(v):
        f = owner.get(v)
        return f is not None and f != v and f != 0x48bc85
    def starts_with_jcc(v):          # a function never opens with a conditional jump: mid-function label
        b = data[v - lo:v - lo + 2]
        return len(b) == 2 and (0x70 <= b[0] <= 0x7F or (b[0] == 0x0F and 0x80 <= b[1] <= 0x8F))
    starts = sorted(v for v in starts if v in census or not (inside(v) or inner_listing(v) or starts_with_jcc(v)))
    # sizes: next start, trailing padding trimmed
    routines = []
    for k, a in enumerate(starts):
        end = starts[k + 1] if k + 1 < len(starts) else hi
        body = data[a - lo:end - lo]
        n = len(body)
        while n > 1 and body[n - 1] in (0xCC, 0x90, 0x00):
            n -= 1
        routines.append({"addr": a, "size": n, "calls": calls.get(a, 0), "ptr_refs": ptr_refs.get(a, 0)})
    return routines


def strings_touched(text, datas, r, md):
    lo, data = text
    off = r["addr"] - lo
    code = data[off:off + r["size"]]
    found = []
    for ins in md.disasm(code, r["addr"]):
        for tok in (ins.op_str or "").replace("[", " ").replace("]", " ").replace(",", " ").split():
            if tok.startswith("0x"):
                try:
                    v = int(tok, 16)
                except ValueError:
                    continue
                for dlo, dd in datas:
                    if dlo <= v < dlo + len(dd):
                        o = v - dlo
                        s = dd[o:o + 48].split(b"\x00")[0]
                        if len(s) >= 5 and all(32 <= ch < 127 for ch in s) and re.search(rb"[A-Za-z]{4}", s):
                            found.append(s.decode())
                        break
    seen, out = set(), []
    for s in found:
        if s not in seen:
            seen.add(s)
            out.append(s)
    return out[:4]


def bucket_for(r, census):
    a = r["addr"]
    for lo, hi, name in LIB_RANGES:
        if lo <= a < hi:
            return name
    c = census.get(a)
    if c:
        return c["bucket"]
    return "game (class not in census)"


def main():
    args = sys.argv[1:]
    out_json = None
    top = 15
    ncl = 25
    i = 0
    while i < len(args):
        if args[i] == "--json":
            out_json = args[i + 1]; i += 2
        elif args[i] == "--top":
            top = int(args[i + 1]); i += 2
        elif args[i] == "--clusters":
            ncl = int(args[i + 1]); i += 2
        else:
            i += 1
    import capstone
    game = find_game_dir()
    census = parse_census()
    cites, code_cites = scan_mentions()
    base, text, datas = load_exe(game)
    routines = find_starts(text, datas, census, game)
    lo, data = text
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
    md.detail = False
    cited_sorted = sorted(cites)
    import bisect
    for r in routines:
        a, end = r["addr"], r["addr"] + r["size"]
        if a in cites:
            r["cite"] = "exact"; r["where"] = cites[a]
        else:
            j = bisect.bisect_left(cited_sorted, a)
            if j < len(cited_sorted) and cited_sorted[j] < end:
                r["cite"] = "inner"; r["where"] = cites[cited_sorted[j]]
            else:
                r["cite"] = "none"; r["where"] = ""
        r["bucket"] = bucket_for(r, census)
        c = census.get(a)
        r["purpose"] = c["purpose"][:160] if c else ""
        r["ourbuild"] = c["ourbuild"][:160] if c else ""

    tot = collections.OrderedDict()
    for r in routines:
        t = tot.setdefault(r["bucket"], {"n": 0, "bytes": 0, "exact": 0, "inner": 0, "none": 0,
                                         "bytes_none": 0, "bytes_cited": 0})
        t["n"] += 1; t["bytes"] += r["size"]; t[r["cite"]] += 1
        if r["cite"] == "none":
            t["bytes_none"] += r["size"]
        else:
            t["bytes_cited"] += r["size"]
    libs = lambda b: b.startswith("lib-")
    game_b = [b for b in tot if not libs(b)]
    gn = sum(tot[b]["n"] for b in game_b)
    gc = sum(tot[b]["exact"] + tot[b]["inner"] for b in game_b)
    gb = sum(tot[b]["bytes"] for b in game_b)
    gbc = sum(tot[b]["bytes_cited"] for b in game_b)
    an = sum(t["n"] for t in tot.values())
    ac = sum(t["exact"] + t["inner"] for t in tot.values())
    ab = sum(t["bytes"] for t in tot.values())
    abc = sum(t["bytes_cited"] for t in tot.values())

    print(f"D3DPopTB.exe .text: {len(data):,} bytes, {an} routine starts")
    print(f"census rows parsed: {len(census)}; distinct cited addresses in .text: {len(cites)}")
    print(f"ALL routines   : cited {ac}/{an} ({100*ac/an:.1f}%), bytes {abc:,}/{ab:,} ({100*abc/ab:.1f}%)")
    print(f"GAME (non-lib) : cited {gc}/{gn} ({100*gc/gn:.1f}%), bytes {gbc:,}/{gb:,} ({100*gbc/gb:.1f}%)")
    print()
    print(f"{'subsystem':<20}{'routines':>9}{'exact':>7}{'inner':>7}{'none':>7}{'cov%':>7}{'bytes':>10}{'bytes none':>11}{'bytes%':>8}")
    for b, t in sorted(tot.items(), key=lambda kv: -kv[1]["bytes_none"]):
        cov = 100 * (t["exact"] + t["inner"]) / t["n"]
        bcov = 100 * t["bytes_cited"] / max(t["bytes"], 1)
        print(f"{b:<20}{t['n']:>9}{t['exact']:>7}{t['inner']:>7}{t['none']:>7}{cov:>7.1f}{t['bytes']:>10,}{t['bytes_none']:>11,}{bcov:>8.1f}")

    # clusters: consecutive uncited routines of the same bucket (library excluded)
    clusters, cur = [], None
    for r in routines:
        if r["cite"] != "none" or libs(r["bucket"]) or r["bucket"].startswith("game ("):
            cur = None
            continue
        if cur and cur["bucket"] == r["bucket"] and r["addr"] - cur["end"] <= 0x40:
            cur["routines"].append(r); cur["end"] = r["addr"] + r["size"]
        else:
            cur = {"bucket": r["bucket"], "start": r["addr"], "end": r["addr"] + r["size"], "routines": [r]}
            clusters.append(cur)
    for c in clusters:
        c["bytes"] = sum(r["size"] for r in c["routines"])
        own = {r["addr"] for r in c["routines"]}
        c["ext_callers"] = sum(r["calls"] for r in c["routines"])
    big = sorted(clusters, key=lambda c: -c["bytes"])[:ncl]
    for c in big:
        strs = []
        for r in sorted(c["routines"], key=lambda r: -r["size"])[:6]:
            for s in strings_touched(text, datas, r, md):
                if s not in strs:
                    strs.append(s)
        c["strings"] = strs[:5]
        c["purposes"] = [r["purpose"][:90] for r in sorted(c["routines"], key=lambda r: -r["size"])[:2] if r["purpose"]]
    un = [r for r in routines if r["bucket"].startswith("game (") and r["cite"] == "none"]
    print(f"\n(note) {len(un)} uncited call targets have no census row; most are raw E8 hits inside data or mid-function labels")
    print("       (e.g. 0x507e56) and are left out of the clusters below.")
    print()
    print(f"Largest uncited game clusters (top {len(big)}):")
    for c in big:
        print(f"  0x{c['start']:06x}-0x{c['end']:06x} {c['bytes']:>6,} B  {len(c['routines']):>3} routines  "
              f"{c['bucket']:<14} callers={c['ext_callers']:<4} strings={c['strings'][:3]}")
        for p in c["purposes"][:1]:
            print(f"      {p}")
    print()
    print("Census 'our build' = MISSING / PARTIAL rows (the better gap signal):")
    gaps = [(a, c) for a, c in sorted(census.items()) if re.match(r"(MISSING|PARTIAL)", c["ourbuild"])]
    for a, c in gaps[:top * 4]:
        cc = code_cites.get(a)
        print(f"  0x{a:06x} [{c['bucket']}] {c['ourbuild'][:80]}" + (f"  << now cited in {cc}" if cc else ""))
    print(f"  ({len(gaps)} rows)")

    if out_json:
        res = {
            "summary": {"routines": an, "cited": ac, "game_routines": gn, "game_cited": gc,
                        "bytes": ab, "bytes_cited": abc, "game_bytes": gb, "game_bytes_cited": gbc},
            "by_bucket": tot,
            "clusters": [{"start": f"0x{c['start']:06x}", "end": f"0x{c['end']:06x}", "bytes": c["bytes"],
                          "routines": len(c["routines"]), "bucket": c["bucket"], "callers": c["ext_callers"],
                          "strings": c["strings"], "purposes": c["purposes"]} for c in big],
            "uncited": {b: sorted(([f"0x{r['addr']:06x}", r["size"], r["calls"], r["purpose"][:110]]
                                   for r in routines if r["bucket"] == b and r["cite"] == "none"),
                                  key=lambda x: -x[1])
                        for b in tot if not libs(b)},
            "census_gaps": [{"addr": f"0x{a:06x}", "bucket": c["bucket"], "ourbuild": c["ourbuild"],
                             "purpose": c["purpose"], "code_cite": code_cites.get(a, "")} for a, c in gaps],
        }
        json.dump(res, open(out_json, "w"), indent=1)


if __name__ == "__main__":
    main()
