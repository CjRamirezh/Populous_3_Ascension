#!/usr/bin/env python3
"""unsourced_scan.py — find Faithful sim code that cites no source.

    python3 tools/unsourced_scan.py                 # markdown report on stdout
    python3 tools/unsourced_scan.py --json out.json # also the raw rows
    python3 tools/unsourced_scan.py --top 60        # longer function list

docs/inferred-audit.md lists the guesses someone LABELLED (INFERRED,
ESTIMATED, stand-in, ...). This is the complement: it looks for code with no
label at all, by finding code that names no source.

A CITATION is any of:
  * an exe address: 0x4xxxxx / 0x5xxxxx (code and data), 0x8xxxxx / 0x9xxxxx
    (the exe's BSS globals, e.g. [0x89d188]), or FUN_xxxxxxxx;
  * a constant.dat name (gamedata/constants.json, with or without P3CONST_,
    and every row of gamedata/bound_constants.json);
  * a docs/ path, or a bare decodes/... or *.md reference;
  * an INFERRED, ESTIMATED or OURS marker.

What is scanned: every function in sim/*.gd, and the GAMEPLAY functions of
Main.gd (those reachable from Main._sim_turn by name through the call graph,
minus render/UI/harness names, plus the order/command/cast handlers). The
top-level `const`/`var` block of each file is scanned as a pseudo-function
"<module>".

  * A FUNCTION is uncited when no citation appears in its header (the comment
    block directly above `func`), in the section banner it sits under
    (`# ===` / `# --- name ---`), or anywhere in its body.
  * A LITERAL (any number other than 0, 1, -1, 2, and the grid/unit masks in
    UNIT) is uncited when no citation sits in its function's header or banner
    or within WINDOW lines of it.

Skipped as Ascension: any function whose header says OURS or names Ascension,
and the indented block under any `if`/`elif` whose condition mentions
ascension, edition or rules(). Skipped as harness: blocks gated on debug,
audit, harness, bench, record or a `_*_tick` hook, and lines that print.

Blind spots (also written up in docs/inferred-audit.md): a citation is only a
STRING — a wrong address passes, and a citation 9 lines away fails. The call
graph links by method NAME across every file, so it over-reaches (any `turn`
links to every `turn`). A literal's role (gameplay vs. array index vs. loop
bound) is not understood. Nothing here reads the exe.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from dataclasses import dataclass, field

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WINDOW = 8

ADDR_RE = re.compile(r"\b0x(?:00)?(?:[4589][0-9a-fA-F]{5})\b|\bFUN_[0-9a-fA-F]{6,8}\b")
DOC_RE = re.compile(r"docs/[\w./-]+|\bdecodes/[\w./-]+|\b[\w-]+\.md\b")
MARK_RE = re.compile(r"\b(?:INFERRED|ESTIMATED?|OURS)\b")
FUNC_RE = re.compile(r"^(\s*)(?:static\s+)?func\s+([A-Za-z_]\w*)\s*\(")
CALL_RE = re.compile(r"(?:\b([A-Za-z_]\w*)\s*\.\s*)?\b([A-Za-z_]\w*)\s*\(")
NUM_RE = re.compile(r"(?<![\w.])(-?)(0x[0-9a-fA-F]+|\d+\.\d*|\.\d+|\d+)(?![\w.])")
ASC_GATE_RE = re.compile(r"^\s*(?:el)?if\b.*(?:ascension|\bedition\b|rules\(\)|asc_rules)", re.I)
HARNESS_GATE_RE = re.compile(
    r"^\s*(?:el)?if\b.*(?:debug|_audit|harness|bench|_record|_shot|\b_\w+_tick\b|_trace|verbose|_log\b|_watch)",
    re.I)
SKIP_LINE_RE = re.compile(r"\b(?:print|prints|printerr|push_error|push_warning|assert)\s*\(")
ASC_HEADER_RE = re.compile(r"\bOURS\b|\bAscension\b")
TRIVIAL = {0.0, 1.0, -1.0, 2.0}
BANNER_RE = re.compile(r"^#\s*(?:={5,}|-{3,}\s*\S)")
# Grid and unit masks that carry no tunable meaning: 128 cells (mask 127), 512
# units a cell (half 256, mask 511), 2048 angle units (mask 0x7ff), byte/word
# masks. Counted as checked, never as uncited.
UNIT = {127.0, 128.0, 255.0, 256.0, 511.0, 512.0, 2047.0, 2048.0, 65535.0, 65536.0,
        32768.0, 4294967295.0}

# Builtins / ubiquitous names the name-linked call graph must not follow.
CALL_STOP = set("""
if elif while for match return print str int float bool len range size get set has
append push_back pop_back erase clear keys values min max abs clamp clampi clampf mini
maxi absi floori ceili roundi sqrt sin cos atan2 floor ceil round is_empty duplicate
Vector2 Vector2i Vector3 Vector3i Color Array Dictionary PackedInt32Array
PackedByteArray PackedFloat32Array new find sort sort_custom insert remove_at resize
fill slice has_method call callv bind emit connect is_instance_valid typeof preload
load push_front pop_front front back hash weakref get_ref assert lerp lerpf posmod
fposmod wrapi wrapf sign signi signf randi randf append_array count map filter reduce
any all super _init _ready func
""".split())

MAIN_NONGAME_RE = re.compile(
    r"vfx|_fx|fx_|draw|hud|panel|sprite|mesh|camera|cam_|sound|music|audio|_ui|ui_|overlay|"
    r"hover|minimap|spark|light|sky|record|debug|audit|_test|test_|shot|bench|bookmark|"
    r"autoplay|census|trace|log|icon|marker|ring|glow|flash|tint|anim|portrait|cursor|"
    r"water|lava|fog|morph|ribbon|encyclop|message|msg|tooltip|popup|menu|label|text|"
    r"shader|material|texture|billboard|particle|smoke|flame|bolt_after|loading|warm|"
    r"pan_|quit|save|load_|wreck_vis|visual|render|node|scene|layer|pick|_vis\b|_vis_|"
    r"seam|ray|hull|overview|cover|puff|burst|debris|beam|zoom|swap|frame_box|body_new|"
    r"stage|_show|show_",
    re.I)
# Harness / reporting / save-file plumbing, in any file.
HARNESS_NAME_RE = re.compile(
    r"report|_trace|trace_|demo|stats|dump|audit|debug|_log$|^log_|_watch|"
    r"^_?save|^_?load_save|serial|^to_dict|^from_dict|snapshot|^apply$|_rec$|"
    r"look|bench|prof|harness|cmdline|matrix|restage|_test|test_", re.I)
# A header naming a command-line flag (`--yard`) or the harness.
HARNESS_HDR_RE = re.compile(r"`--[a-z]|\bHarness\b|\bharness[:,]|\bdebug\b", re.I)
MAIN_ORDER_RE = re.compile(r"^_?(?:order|command|cmd|issue|cast|give|send|select_order)", re.I)


def load_constant_names(root: str) -> set:
    names = set()
    p = os.path.join(root, "gamedata", "constants.json")
    if os.path.exists(p):
        for k in json.load(open(p)):
            names.add(k)
            if k.startswith("P3CONST_"):
                names.add(k[len("P3CONST_"):])
    p = os.path.join(root, "gamedata", "bound_constants.json")
    if os.path.exists(p):
        d = json.load(open(p))
        names.update(d.get("constants", d))
    # A short or underscore-less name ("MANA") is too common to count.
    return {n for n in names if "_" in n and len(n) >= 6}


class Citer:
    def __init__(self, const_names: set):
        self.const_re = None
        if const_names:
            alt = "|".join(sorted((re.escape(n) for n in const_names), key=len, reverse=True))
            self.const_re = re.compile(r"\b(?:" + alt + r")\b")

    def kind(self, text: str) -> str:
        """The first citation kind found in `text`, or ''."""
        if ADDR_RE.search(text):
            return "addr"
        if MARK_RE.search(text):
            return "marker"
        if DOC_RE.search(text):
            return "doc"
        if self.const_re is not None and self.const_re.search(text):
            return "const"
        return ""


def split_code_comment(line: str) -> tuple[str, str]:
    """(code with strings blanked, comment text). Strings never hide a '#'."""
    out = []
    i, n = 0, len(line)
    q = ""
    while i < n:
        c = line[i]
        if q:
            if c == "\\":
                out.append("  ")
                i += 2
                continue
            if c == q:
                q = ""
                out.append(c)
            else:
                out.append(" ")
        elif c in "\"'":
            q = c
            out.append(c)
        elif c == "#":
            return "".join(out), line[i + 1:]
        else:
            out.append(c)
        i += 1
    return "".join(out), ""


def indent_of(line: str) -> int:
    s = line.expandtabs(4)
    return len(s) - len(s.lstrip())


@dataclass
class Func:
    file: str
    name: str
    start: int            # 0-based line of `func`
    end: int              # exclusive
    header_start: int     # first line of the comment block above
    indent: int
    calls: set = field(default_factory=set)
    cited: bool = False
    header_cited: bool = False
    ascension: bool = False
    per_turn: bool = False
    gameplay: bool = True
    file_cited: bool = False   # the file's own opening comment cites a source
    file_ours: bool = False    # the file's first lines declare it ours / Ascension
    banner_cited: bool = False # the section banner (# === / # ---) above it cites
    literals: list = field(default_factory=list)   # (line_no, text, code)
    uncited_literals: list = field(default_factory=list)

    @property
    def size(self) -> int:
        return self.end - self.start


def parse_functions(path: str, rel: str, lines: list[str]) -> list[Func]:
    funcs = []
    for i, line in enumerate(lines):
        m = FUNC_RE.match(line)
        if not m:
            continue
        ind = indent_of(line)
        j = i + 1
        while j < len(lines):
            s = lines[j]
            st = s.strip()
            if st and not st.startswith("#") and indent_of(s) <= ind:
                break
            j += 1
        # trailing blank/comment lines belong to whatever follows
        end = j
        while end > i + 1 and (not lines[end - 1].strip() or lines[end - 1].strip().startswith("#")):
            end -= 1
        h = i
        while h > 0 and lines[h - 1].strip().startswith("#"):
            h -= 1
        funcs.append(Func(rel, m.group(2), i, end, h, ind))
    return funcs


def module_func(rel: str, lines: list[str], funcs: list[Func]) -> Func:
    """Top-level lines outside every function: consts, vars, enums."""
    first = funcs[0].header_start if funcs else len(lines)
    return Func(rel, "<module>", 0, first, 0, -1)


def gated_lines(lines: list[str], lo: int, hi: int) -> tuple[set, set]:
    """Line numbers inside an Ascension gate, and inside a harness gate."""
    asc, har = set(), set()
    i = lo
    while i < hi:
        line = lines[i]
        code, _ = split_code_comment(line)
        target = None
        if ASC_GATE_RE.match(code):
            target = asc
        elif HARNESS_GATE_RE.match(code):
            target = har
        if target is not None:
            ind = indent_of(line)
            target.add(i)
            j = i + 1
            # a multi-line condition continues with "\" or open brackets
            while j < hi and code.rstrip().endswith("\\"):
                target.add(j)
                code, _ = split_code_comment(lines[j])
                j += 1
            while j < hi:
                s = lines[j]
                st = s.strip()
                if st and not st.startswith("#") and indent_of(s) <= ind:
                    break
                target.add(j)
                j += 1
        i += 1
    return asc, har


def literal_value(tok: str) -> float | None:
    try:
        if tok.lower().startswith("0x"):
            return float(int(tok, 16))
        return float(tok)
    except ValueError:
        return None


def scan_file(path: str, rel: str, citer: Citer, is_main: bool) -> list[Func]:
    lines = open(path, encoding="utf-8").read().split("\n")
    funcs = parse_functions(path, rel, lines)
    mod = module_func(rel, lines, funcs)
    all_funcs = [mod] + funcs
    cite_line = [bool(citer.kind(l)) for l in lines]
    # prefix sums for window queries
    pref = [0]
    for c in cite_line:
        pref.append(pref[-1] + c)

    def any_cite(a: int, b: int) -> bool:
        a, b = max(0, a), min(len(lines), b)
        return a < b and pref[b] - pref[a] > 0

    asc, har = gated_lines(lines, 0, len(lines))
    # the file's opening comment block (after extends/class_name/blank lines)
    k = 0
    while k < len(lines) and (not lines[k].strip() or re.match(r"\s*(?:extends|class_name|@tool)\b", lines[k])):
        k += 1
    fh = k
    while fh < len(lines) and (lines[fh].strip().startswith("#") or not lines[fh].strip()):
        fh += 1
    file_hdr = "\n".join(lines[k:fh])
    file_cited = bool(citer.kind(file_hdr))
    # A whole file is ours only when its first lines say so ("an ASCENSION
    # spell", "# OURS: ...", "SAVED GAMES — ours."); a header that merely LISTS
    # its departures does not exempt the faithful code under it.
    top6 = "\n".join(lines[k:min(fh, k + 6)])
    file_ours = bool(re.search(r"\bASCENSION\b|^#\s*OURS\b|\bOURS[.:]|—\s*ours\b", top6, re.M))
    # Section banners: a "# ===" / "# --- name ---" comment block. Its citation
    # covers every function down to the next banner.
    banner_cite = [False] * (len(lines) + 1)
    cur = False
    for i, l in enumerate(lines):
        if BANNER_RE.match(l):
            a = i
            while a > 0 and lines[a - 1].strip().startswith("#"):
                a -= 1
            b = i + 1
            while b < len(lines) and lines[b].strip().startswith("#"):
                b += 1
            cur = any_cite(a, b)
        banner_cite[i] = cur
    for f in all_funcs:
        f.file_cited = file_cited
        f.banner_cited = f.name != "<module>" and banner_cite[f.header_start]
        f.file_ours = file_ours
        if f.name == "<module>":
            hdr_lo, hdr_hi = 0, 0
            body = range(0, f.end)
        else:
            hdr_lo, hdr_hi = f.header_start, f.start + 1
            body = range(f.start + 1, f.end)
        f.header_cited = any_cite(hdr_lo, hdr_hi)
        f.cited = f.header_cited or f.banner_cited or any_cite(body.start, body.stop)
        hdr_text = "\n".join(lines[hdr_lo:hdr_hi])
        f.ascension = bool(ASC_HEADER_RE.search(hdr_text)) or bool(
            re.search(r"asc(?:ension)?", f.name, re.I)) or file_ours
        if HARNESS_NAME_RE.search(f.name) or HARNESS_HDR_RE.search(hdr_text):
            f.gameplay = False
        for i in body:
            code, comment = split_code_comment(lines[i])
            if f.name == "<module>":
                # the module pseudo-function: only top-level declarations
                if indent_of(lines[i]) != 0 or not re.match(r"\s*(?:const|var|enum|static var)\b", code):
                    continue
            for m in CALL_RE.finditer(code):
                nm = m.group(2)
                if nm not in CALL_STOP:
                    f.calls.add((m.group(1) or "", nm))
            if i in asc or i in har or SKIP_LINE_RE.search(code):
                continue
            if re.match(r"\s*(?:static\s+)?func\b", code):
                continue
            for m in NUM_RE.finditer(code):
                tok = m.group(1) + m.group(2)
                v = literal_value(tok)
                if v is None or v in TRIVIAL:
                    continue
                f.literals.append((i + 1, tok, code.strip()))
                if f.header_cited or f.banner_cited or abs(v) in UNIT:
                    continue
                if f.name == "<module>":
                    # a top-level const's header is the comment block above it
                    h = i
                    while h > 0 and lines[h - 1].strip().startswith("#"):
                        h -= 1
                    ok = any_cite(h, i + 1) or any_cite(i - WINDOW, i + WINDOW + 1)
                else:
                    ok = any_cite(i - WINDOW, i + WINDOW + 1)
                if not ok:
                    f.uncited_literals.append((i + 1, tok, code.strip()))
    return all_funcs


def _norm(s: str) -> str:
    return s.replace("_", "").lower()


def mark_per_turn(funcs: list[Func], roots: list[tuple[str, str]]) -> None:
    """Name-linked reachability. `recv.m(` links to m in the file whose name
    matches the receiver (`combat.turn(` -> Combat.gd, `Person.x(` ->
    Person.gd); a bare `m(` links to m in the caller's own file; an
    unresolvable receiver links by name only if m is defined in at most
    AMBIG files (so a generic `turn`/`apply` does not reach everything)."""
    AMBIG = 2
    by_name: dict[str, list[Func]] = {}
    for f in funcs:
        by_name.setdefault(f.name, []).append(f)
    stems = {}
    for f in funcs:
        stems.setdefault(_norm(os.path.splitext(os.path.basename(f.file))[0]), f.file)
    stack = [f for f in funcs if (f.file, f.name) in roots]
    seen = set()
    while stack:
        f = stack.pop()
        key = (f.file, f.name, f.start)
        if key in seen:
            continue
        seen.add(key)
        f.per_turn = True
        for recv, nm in f.calls:
            cands = by_name.get(nm, ())
            if not cands:
                continue
            if recv in ("", "self"):
                tgt = [c for c in cands if c.file == f.file]
            else:
                r = _norm(recv)
                fil = stems.get(r) or next((v for k, v in stems.items() if len(r) >= 4 and (r.endswith(k) or k.endswith(r))), None)
                if fil is not None:
                    tgt = [c for c in cands if c.file == fil]
                elif len({c.file for c in cands}) <= AMBIG:
                    tgt = list(cands)
                else:
                    tgt = []
            stack.extend(tgt)


def scan(root: str, sim_glob_dir: str = "sim", main: str = "Main.gd",
         const_names: set | None = None) -> list[Func]:
    if const_names is None:
        const_names = load_constant_names(root)
    citer = Citer(const_names)
    funcs: list[Func] = []
    simdir = os.path.join(root, sim_glob_dir)
    if os.path.isdir(simdir):
        for fn in sorted(os.listdir(simdir)):
            if fn.endswith(".gd"):
                funcs += scan_file(os.path.join(simdir, fn), f"{sim_glob_dir}/{fn}", citer, False)
    mpath = os.path.join(root, main)
    main_funcs: list[Func] = []
    if os.path.exists(mpath):
        main_funcs = scan_file(mpath, main, citer, True)
        funcs += main_funcs
    mark_per_turn(funcs, [(main, "_sim_turn")])
    # Main's glue for an Ascension-only module (cast_hurricane_at,
    # _apply_shock_events, ...) is Ascension too: key on the module's stem.
    stems = set()
    for f in funcs:
        if f.file_ours and f.file != main:
            st = os.path.splitext(os.path.basename(f.file))[0]
            st = re.sub(r"(Custom)?(Spells?|Strike)$", "", st).lower()
            if len(st) >= 5 and st not in ("savegame", "cyclebreaker", "custom"):
                stems.add(st[:5])
    stem_re = re.compile("|".join(sorted(stems))) if stems else None
    for f in main_funcs:
        if stem_re is not None and stem_re.search(f.name.lower()):
            f.ascension = True
        if f.name == "<module>":
            f.gameplay = False      # Main's top block is mostly node/UI state
        elif not f.gameplay:
            pass                    # harness name, set in scan_file
        elif MAIN_ORDER_RE.search(f.name):
            f.gameplay = True
        else:
            f.gameplay = f.per_turn and not MAIN_NONGAME_RE.search(f.name)
    return funcs


def report(funcs: list[Func], top: int) -> str:
    live = [f for f in funcs if f.gameplay and not f.ascension]
    unc = [f for f in live if not f.cited and f.name != "<module>"]

    def score(f: Func) -> float:
        base = f.size * (3 if f.per_turn else 1) + 2 * len(f.uncited_literals)
        return base * (0.5 if f.file_cited else 1.0)

    unc.sort(key=lambda f: (-score(f), f.file, f.start))
    lit_funcs = [f for f in live if f.uncited_literals]
    lit_funcs.sort(key=lambda f: (-len(f.uncited_literals) * (2 if f.per_turn else 1), f.file, f.start))
    n_lit = sum(len(f.literals) for f in live)
    n_unc_lit = sum(len(f.uncited_literals) for f in live)
    out = []
    out.append("# Unsourced scan: Faithful sim code that cites no source\n")
    out.append("Generated by `python3 tools/unsourced_scan.py` (method and blind spots in its header "
               "and in `docs/inferred-audit.md`, section X).\n")
    out.append("## Totals\n")
    out.append(f"* functions scanned (gameplay, not Ascension): {len([f for f in live if f.name != '<module>'])}")
    out.append(f"* skipped as Ascension: {len([f for f in funcs if f.ascension])}; "
               f"Main.gd functions judged non-gameplay: {len([f for f in funcs if not f.gameplay])}")
    out.append(f"* uncited functions: {len(unc)} (on the per-turn path: {len([f for f in unc if f.per_turn])})")
    out.append(f"* literals checked: {n_lit}; uncited: {n_unc_lit} in {len(lit_funcs)} functions\n")
    out.append(f"## Uncited functions (top {top})\n")
    out.append("score = lines (x3 on the per-turn path) + 2 x uncited literals, halved when the "
               "file's own opening comment cites a source (column 'file').\n")
    out.append("| rank | where | function | lines | per-turn | file | uncited literals | score |")
    out.append("|---:|---|---|---:|:-:|:-:|---:|---:|")
    for k, f in enumerate(unc[:top], 1):
        out.append(f"| {k} | `{f.file}:{f.start + 1}` | `{f.name}` | {f.size} | "
                   f"{'Y' if f.per_turn else ''} | {'Y' if f.file_cited else ''} | "
                   f"{len(f.uncited_literals)} | {score(f):.0f} |")
    out.append("")
    out.append(f"## Uncited literals, grouped by function (top {top} functions)\n")
    for f in lit_funcs[:top]:
        out.append(f"### `{f.file}:{f.start + 1}` `{f.name}`"
                   f"{' (per-turn)' if f.per_turn else ''} — {len(f.uncited_literals)}\n")
        for ln, tok, code in f.uncited_literals[:12]:
            c = code if len(code) <= 110 else code[:107] + "..."
            out.append(f"* {ln}: `{tok}` — `{c.replace('`', chr(39))}`")
        if len(f.uncited_literals) > 12:
            out.append(f"* ... {len(f.uncited_literals) - 12} more")
        out.append("")
    return "\n".join(out) + "\n"


def to_json(funcs: list[Func]) -> list[dict]:
    rows = []
    for f in funcs:
        rows.append({
            "file": f.file, "func": f.name, "line": f.start + 1, "lines": f.size,
            "cited": f.cited, "header_cited": f.header_cited, "ascension": f.ascension,
            "per_turn": f.per_turn, "gameplay": f.gameplay, "file_cited": f.file_cited,
            "banner_cited": f.banner_cited,
            "uncited_literals": [[ln, tok] for ln, tok, _ in f.uncited_literals],
        })
    return rows


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--root", default=ROOT)
    ap.add_argument("--top", type=int, default=40)
    ap.add_argument("--json")
    ap.add_argument("--out")
    a = ap.parse_args(argv)
    funcs = scan(a.root)
    text = report(funcs, a.top)
    if a.out:
        open(a.out, "w").write(text)
    else:
        sys.stdout.write(text)
    if a.json:
        json.dump(to_json(funcs), open(a.json, "w"), indent=0)
    return 0


if __name__ == "__main__":
    sys.exit(main())
