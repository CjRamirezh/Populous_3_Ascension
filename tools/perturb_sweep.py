#!/usr/bin/env python3
"""Perturbation sweep: find numeric literals in the sim that NO test pins.

For every numeric literal (other than 0 and 1, so -1 too) in `sim/*.gd` and
the gameplay functions of `Main.gd`, nudge it (±1 for small integers, x2 / /2
for large ones and for floats), run the tests that can reach it, and record
whether any test failed. A literal whose every perturbation passes is a
SURVIVOR: either decoded behaviour no test holds, or an unnoticed guess.

Why it is fast enough to run at all: one Godot start costs ~14 s here (the
suite compiles ~300k lines of GDScript before the first check), so a
subprocess per perturbation would take days. Instead:

  1. `coverage`  — copy the tree, insert a hit counter at the top of every
     function of every target file, run the whole suite ONCE, and record which
     test reaches which function (`perturb_cov.json`). A literal inside a
     function no test reaches is a survivor without running anything.
  2. `run`       — start Godot ONCE per worker in server mode
     (tools/perturb_server.gd, which extends tests/run_tests.gd) in a scratch
     copy of the tree. Per perturbation the server writes the perturbed file
     into ITS copy, `reload()`s it in place, reloads every script that names a
     perturbed constant (GDScript folds `Other.CONST` into the referencing
     script at compile time, reading the dependency's FILE, so both the write
     and the dependent reloads are needed; tests/run_tests.gd itself can be
     reloaded under the running server), runs only the tests that reach the
     literal, stops at the first failure, then writes the original back and
     reloads again. ~0.1-6 s per perturbation instead of ~14 s of start-up.
  3. `report`    — survivors with file, line, function, a decode-citation flag
     (an address / decode doc / constant.dat name within a few lines) and an
     on-per-turn-path flag (the function is reached by a headless game run,
     see `turnpath`).

The working tree is NEVER edited: perturbations happen in scratch copies of
the tree (build/perturb/tree*). `git diff` after a killed run is therefore
clean by construction; `verify-clean` checks. Method, totals and blind spots:
docs/audit/perturbation-sweep.md.

Subcommands: list | coverage | turnpath | run | report | validate | verify-clean
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEF_OUT = os.path.join(ROOT, "build", "perturb")
GODOT = os.environ.get("GODOT") or shutil.which("godot") or os.path.expanduser("~/godot/godot")

# ---------------------------------------------------------------------------
# Targets
# ---------------------------------------------------------------------------

# Main.gd is 49k lines of wiring, rendering and UI. Its GAMEPLAY parts are the
# functions a headless game run reaches on the per-turn path (`turnpath`) plus
# the ones whose names say they drive the sim. Everything else in Main is
# out of scope (render/UI belong to other sweeps).
MAIN_GAMEPLAY_NAME = re.compile(
    r"(tick|turn|_sim|order|command|spell|cast|mana|combat|build|place|people|"
    r"person|unit|vehicle|ai_|victory|reinc|convert|wild|wood|attack|guard|"
    r"select|deform|sculpt|land|flatten)", re.I)


def target_files():
    out = sorted(os.path.join("sim", f) for f in os.listdir(os.path.join(ROOT, "sim"))
                 if f.endswith(".gd"))
    out.append("Main.gd")
    return out


# ---------------------------------------------------------------------------
# GDScript tokenizer (just enough: strings, comments, numbers, identifiers)
# ---------------------------------------------------------------------------

NUM_RE = re.compile(
    r"0[xX][0-9a-fA-F_]+|0[bB][01_]+|"
    r"(?:\d[\d_]*\.\d[\d_]*|\.\d[\d_]*|\d[\d_]*\.(?![\w.]))(?:[eE][+-]?\d+)?|"
    r"\d[\d_]*[eE][+-]?\d+|\d[\d_]*")
IDENT_RE = re.compile(r"[A-Za-z_]\w*")


def tokenize(src):
    """Yield (kind, start, end, text) for NUM and IDENT tokens; skips strings
    and comments. Kinds: 'num', 'id', 'op'."""
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c == "#":
            j = src.find("\n", i)
            i = n if j < 0 else j
            continue
        if c in "\"'" or (c in "&^rR" and i + 1 < n and src[i + 1] in "\"'"):
            if c in "&^rR":
                i += 1
            q = src[i]
            if src.startswith(q * 3, i):
                j = src.find(q * 3, i + 3)
                i = n if j < 0 else j + 3
                continue
            j = i + 1
            while j < n and src[j] != q and src[j] != "\n":
                if src[j] == "\\":
                    j += 1
                j += 1
            i = j + 1
            continue
        if c.isalpha() or c == "_":
            m = IDENT_RE.match(src, i)
            yield ("id", i, m.end(), m.group())
            i = m.end()
            continue
        if c.isdigit() or (c == "." and i + 1 < n and src[i + 1].isdigit()
                           and not (i > 0 and (src[i - 1].isalnum() or src[i - 1] in "_)]"))):
            m = NUM_RE.match(src, i)
            yield ("num", i, m.end(), m.group())
            i = m.end()
            continue
        if not c.isspace():
            yield ("op", i, i + 1, c)
        i += 1


def num_value(text):
    t = text.replace("_", "")
    if t[:2] in ("0x", "0X"):
        return int(t, 16), "hex"
    if t[:2] in ("0b", "0B"):
        return int(t, 2), "bin"
    if any(ch in t for ch in ".eE"):
        return float(t), "float"
    return int(t), "int"


LARGE = 64


def perturbations(text):
    """The replacement texts to try, most likely killer first."""
    v, kind = num_value(text)
    if kind == "float":
        if v == 0.0:
            return []
        return [repr(v * 2.0), repr(v * 0.5)]
    if kind in ("hex", "bin"):
        if v >= 3 and (v & (v + 1)) == 0:
            # an all-ones mask (0xff, 0x7ff): x2 only clears bit 0 and is
            # often an EQUIVALENT mutant under a following shift; drop the top
            # bit instead, then the bottom one.
            alts = [v >> 1, v & ~1]
        else:
            alts = [v * 2, v // 2] if v >= LARGE else [v + 1, v - 1]
        fmt = (lambda x: hex(x)) if kind == "hex" else (lambda x: bin(x))
        return [fmt(a) for a in alts if a >= 0]
    if v >= LARGE:
        return [str(v * 2), str(v // 2)]
    return [str(v + 1), str(v - 1)]


# ---------------------------------------------------------------------------
# Function structure
# ---------------------------------------------------------------------------

FUNC_RE = re.compile(r"^([ \t]*)(?:static[ \t]+)?func[ \t]+(\w+)")
CLASS_RE = re.compile(r"^([ \t]*)class[ \t]+(\w+)")
CONST_RE = re.compile(r"^[ \t]*(?:static[ \t]+)?(const|var|enum)[ \t]+(\w+)?")


def indent_of(line):
    return len(line) - len(line.lstrip(" \t"))


def function_spans(lines):
    """[(name, def_line0, body_first0, end0_exclusive, indent)] for every func,
    nested class methods named Class.func."""
    spans = []
    classes = []  # (indent, name)
    n = len(lines)
    i = 0
    while i < n:
        line = lines[i]
        stripped = line.strip()
        if stripped and not stripped.startswith("#"):
            ind = indent_of(line)
            while classes and ind <= classes[-1][0]:
                classes.pop()
            mc = CLASS_RE.match(line)
            if mc:
                classes.append((ind, mc.group(2)))
            mf = FUNC_RE.match(line)
            if mf:
                name = ".".join([c[1] for c in classes] + [mf.group(2)])
                # signature may span lines: find the line whose paren depth
                # returns to 0 and that ends with ':'
                depth, j = 0, i
                while True:
                    for kind, s, e, t in tokenize(lines[j] + "\n"):
                        if t in "([{":
                            depth += 1
                        elif t in ")]}":
                            depth -= 1
                    code = lines[j].split("#")[0].rstrip()
                    if depth <= 0 and code.endswith(":"):
                        break
                    if depth <= 0 and not code.endswith(("(", ",", "\\")) and j > i and code.endswith(":"):
                        break
                    j += 1
                    if j >= n:
                        break
                body0 = j + 1
                one_liner = not lines[j].split("#")[0].rstrip().endswith(":")
                # end: first non-blank, non-comment line with indent <= ind
                k = body0
                while k < n:
                    s2 = lines[k].strip()
                    if s2 and not s2.startswith("#") and indent_of(lines[k]) <= ind:
                        break
                    k += 1
                spans.append({"name": name, "def": i, "body": body0, "end": k,
                              "indent": ind, "one_liner": one_liner})
                i = j + 1
                continue
        i += 1
    return spans


def enclosing(spans, line0):
    best = None
    for s in spans:
        if s["def"] <= line0 < s["end"]:
            if best is None or s["def"] > best["def"]:
                best = s
    return best


# ---------------------------------------------------------------------------
# Literal sites
# ---------------------------------------------------------------------------

CITE_RE = re.compile(
    r"0x[0-9a-fA-F]{5,8}|FUN_[0-9a-fA-F]{6,8}|decodes?/|docs/|\.md\b|"
    r"constant\.dat|DECODED|binding|typerec|\+0x[0-9a-fA-F]+|oracle", re.I)
GUESS_RE = re.compile(r"ESTIMATED|INFERRED|guess|tuned|fitted|eyeball|placeholder|TODO", re.I)
LOG_RE = re.compile(r"\b(print|printerr|prints|push_warning|push_error|print_debug|assert|"
                    r"_log|log_line|SessionLog|_audit|_debug)\w*\s*\(")


def sites_for_file(rel):
    path = os.path.join(ROOT, rel)
    src = open(path, encoding="utf-8").read()
    lines = src.split("\n")
    line_starts = [0]
    for ln in lines:
        line_starts.append(line_starts[-1] + len(ln) + 1)
    spans = function_spans(lines)
    out = []
    import bisect
    prev = None
    toks = list(tokenize(src))
    for idx, (kind, s, e, text) in enumerate(toks):
        if kind != "num":
            continue
        # skip numbers that belong to identifiers like Vector2 (tokenizer
        # already makes those idents) and annotation args (@export_range)
        try:
            v, vk = num_value(text)
        except ValueError:
            continue
        if v in (0, 1) or (vk == "float" and v in (0.0, 1.0)):
            continue
        ln0 = bisect.bisect_right(line_starts, s) - 1
        line = lines[ln0]
        if line.lstrip().startswith("@"):
            continue
        fn = enclosing(spans, ln0)
        if fn is not None and ln0 == fn["def"]:
            ctx = "default_arg"
        elif fn is None:
            ctx = "class"
        else:
            ctx = "func"
        decl = None
        decl_line = ln0
        if ctx == "class":
            m = CONST_RE.match(line)
            if m:
                decl = (m.group(1), m.group(2))
            else:
                # continuation line of a multi-line const: walk up to its head
                k = ln0 - 1
                while k >= 0 and k > ln0 - 400:
                    m = CONST_RE.match(lines[k])
                    if m and indent_of(lines[k]) == 0:
                        decl = (m.group(1), m.group(2))
                        decl_line = k
                        break
                    if lines[k].strip() and indent_of(lines[k]) == 0 and not lines[k].lstrip().startswith(("#", "]", "}", ")")):
                        break
                    k -= 1
        lo, hi = max(0, ln0 - 6), min(len(lines), ln0 + 3)
        window = "\n".join(lines[lo:hi])
        if fn is not None:
            # also the function's doc comment block above the def
            d = fn["def"] - 1
            while d >= 0 and lines[d].lstrip().startswith("#") and d > fn["def"] - 25:
                window += "\n" + lines[d]
                d -= 1
        if decl is not None:
            # the table's head line and the comment block above it
            window += "\n" + "\n".join(lines[max(0, decl_line - 2):decl_line + 1])
            d = decl_line - 1
            while d >= 0 and lines[d].lstrip().startswith("#") and d > ln0 - 25:
                window += "\n" + lines[d]
                d -= 1
        col = s - line_starts[ln0]
        out.append({
            "id": "%s:%d:%d" % (rel, ln0 + 1, col),
            "file": rel, "line": ln0 + 1, "col": col, "start": s, "end": e,
            "text": text, "func": fn["name"] if fn else None,
            "ctx": ctx, "decl": list(decl) if decl else None,
            "cited": bool(CITE_RE.search(window)),
            "flagged_guess": bool(GUESS_RE.search(window)),
            "log": bool(LOG_RE.search(line)),
            "src": line.strip()[:160],
            "perts": perturbations(text),
            "in_table": decl is not None and (decl_line != ln0 or bool(re.search(r"[\[{]", line.split("=", 1)[-1]))),
        })
    return out


def all_sites(files=None, main_funcs=None):
    sites = []
    for rel in files or target_files():
        ss = sites_for_file(rel)
        if rel == "Main.gd":
            keep = []
            for s in ss:
                if s["func"] is None:
                    continue  # Main's class-level constants: mostly UI/render
                if main_funcs is not None:
                    if s["func"] in main_funcs:
                        keep.append(s)
                elif MAIN_GAMEPLAY_NAME.search(s["func"]):
                    keep.append(s)
            ss = keep
        sites.extend(ss)
    return sites


# ---------------------------------------------------------------------------
# Scratch tree
# ---------------------------------------------------------------------------

LINK_DIRS = {"ascension_data", "gamefiles", "oldgamefiles", "docs",
             "populous_menu_screenshots", "site", ".git", "build"}


def make_scratch(dst):
    """A copy of the tree that may be edited freely; big read-only data dirs
    are symlinked."""
    if os.path.exists(dst):
        shutil.rmtree(dst)
    os.makedirs(dst)
    for name in os.listdir(ROOT):
        s, d = os.path.join(ROOT, name), os.path.join(dst, name)
        if name in LINK_DIRS:
            if name != ".git" and name != "build":
                os.symlink(os.path.realpath(s), d)
        elif os.path.isdir(s):
            shutil.copytree(s, d, symlinks=True)
        else:
            shutil.copy2(s, d)
    return dst


# ---------------------------------------------------------------------------
# Coverage: which test reaches which function
# ---------------------------------------------------------------------------

COV_GD = '''extends RefCounted
# Generated by tools/perturb_sweep.py coverage (scratch tree only).
static var hits := PackedByteArray()
static func h(i: int) -> void:
	hits[i] = 1
static func reset(n: int) -> void:
	hits = PackedByteArray()
	hits.resize(n)
static func take() -> PackedInt32Array:
	var out := PackedInt32Array()
	for i in hits.size():
		if hits[i]:
			out.append(i)
			hits[i] = 0
	return out
'''


def instrument_file(path, rel, table):
    lines = open(path, encoding="utf-8").read().split("\n")
    spans = function_spans(lines)
    inserts = []
    for sp in spans:
        if sp["one_liner"] or sp["body"] >= len(lines):
            continue
        k = sp["body"]
        while k < sp["end"] and (not lines[k].strip() or lines[k].lstrip().startswith("#")):
            k += 1
        if k >= sp["end"]:
            continue
        ind = lines[k][:indent_of(lines[k])]
        fid = len(table)
        table.append("%s::%s" % (rel, sp["name"]))
        inserts.append((k, '%spreload("res://tools/_perturb_cov.gd").h(%d)' % (ind, fid)))
    for k, text in sorted(inserts, reverse=True):
        lines.insert(k, text)
    open(path, "w", encoding="utf-8").write("\n".join(lines))


RUNNER_HOOK_FIND = "\tcall(name)\n"


def patch_runner_for_coverage(path, n):
    src = open(path, encoding="utf-8").read()
    assert RUNNER_HOOK_FIND in src, "run_tests.gd _run changed; update RUNNER_HOOK_FIND"
    hook = ('\tvar __pc = load("res://tools/_perturb_cov.gd")\n'
            '\tif __pc.hits.size() == 0: __pc.reset(%d)\n'
            '\t__pc.take()\n'
            '\tcall(name)\n'
            '\tprint("PCOV %%s %%s" %% [name, ",".join(Array(__pc.take()).map(func(x): return str(x)))])\n' % n)
    src = src.replace(RUNNER_HOOK_FIND, hook, 1)
    open(path, "w", encoding="utf-8").write(src)


def instrument_tree(dst, extra_files=()):
    table = []
    files = target_files() + list(extra_files)
    for rel in files:
        instrument_file(os.path.join(dst, rel), rel, table)
    open(os.path.join(dst, "tools", "_perturb_cov.gd"), "w").write(COV_GD)
    return table


def cmd_coverage(args):
    out = args.out
    os.makedirs(out, exist_ok=True)
    dst = make_scratch(os.path.join(out, "covtree"))
    table = instrument_tree(dst)
    patch_runner_for_coverage(os.path.join(dst, "tests", "run_tests.gd"), len(table))
    log = os.path.join(out, "coverage.log")
    t0 = time.time()
    with open(log, "w") as f:
        subprocess.run([GODOT, "--headless", "--path", dst, "--script", "res://tests/run_tests.gd"],
                       stdout=f, stderr=subprocess.STDOUT, timeout=3600)
    by_test = {}
    for line in open(log, errors="replace"):
        if line.startswith("PCOV "):
            parts = line.rstrip("\n").split(" ", 2)
            ids = [int(x) for x in parts[2].split(",")] if len(parts) > 2 and parts[2] else []
            by_test[parts[1]] = ids
    by_func = {}
    for t, ids in by_test.items():
        for i in ids:
            by_func.setdefault(table[i], []).append(t)
    tail = subprocess.run(["tail", "-3", log], capture_output=True, text=True).stdout
    json.dump({"table": table, "by_func": by_func, "tests": sorted(by_test)},
              open(os.path.join(out, "perturb_cov.json"), "w"))
    errs = sum(1 for l in open(log, errors="replace") if "SCRIPT ERROR" in l or "Parse Error" in l)
    print("coverage: %d functions, %d reached, %d tests, %.0fs, script errors %d\n%s"
          % (len(table), len(by_func), len(by_test), time.time() - t0, errs, tail))


# ---------------------------------------------------------------------------
# Turn path: which functions a headless GAME (not a test) reaches
# ---------------------------------------------------------------------------

DUMP_GD = '''extends Node
# Generated by tools/perturb_sweep.py turnpath (scratch tree only).
func _exit_tree() -> void:
	var pc = load("res://tools/_perturb_cov.gd")
	var f := FileAccess.open(OS.get_environment("POP_PCOV_OUT"), FileAccess.WRITE)
	var ids := []
	for i in pc.hits.size():
		if pc.hits[i]:
			ids.append(str(i))
	f.store_string(",".join(ids))
'''

# Faithful-rules campaign games, AI against AI (the player's own command paths
# are what the tests drive; a headless --rolling-demo opens the title screen).
TURNPATH_RUNS = [
    ["--campaign", "--campaign-level", n, "--quit-tick", "6000"] for n in ("2", "4", "9", "14", "21")
] + [["--uw-campaign", "--campaign", "--campaign-level", "3", "--quit-tick", "6000"]]


def cmd_turnpath(args):
    out = args.out
    cov = json.load(open(os.path.join(out, "perturb_cov.json")))
    dst = os.path.join(out, "covtree")
    proj = os.path.join(dst, "project.godot")
    s = open(proj).read()
    if "PCovDump" not in s:
        s = s.replace("[autoload]\n", "[autoload]\n\nPCovDump=\"*res://tools/_perturb_dump.gd\"\n", 1)
        open(proj, "w").write(s)
    open(os.path.join(dst, "tools", "_perturb_dump.gd"), "w").write(DUMP_GD)
    # the cov script's array starts empty in a game run: size it on first use
    covgd = os.path.join(dst, "tools", "_perturb_cov.gd")
    open(covgd, "w").write(COV_GD.replace(
        "\thits[i] = 1",
        "\tif hits.size() == 0:\n\t\thits.resize(%d)\n\thits[i] = 1" % len(cov["table"])))
    hit = set()

    def one(k, extra):
        o = os.path.join(out, "turnpath_%d.txt" % k)
        log = os.path.join(out, "turnpath_%d.log" % k)
        env = dict(os.environ, POP_PCOV_OUT=o)
        with open(log, "w") as f:
            try:
                subprocess.run([GODOT, "--headless", "--fixed-fps", "60", "--path", dst, "--",
                                "--deterministic", "--msg-auto-ok", "--no-flyby", "--no-start-cam",
                                "--time-scale", "8"] + extra,
                               stdout=f, stderr=subprocess.STDOUT, env=env, timeout=1500)
            except subprocess.TimeoutExpired:
                pass
        if os.path.exists(o):
            txt = open(o).read().strip()
            return [int(x) for x in txt.split(",") if x]
        return []

    with ThreadPoolExecutor(args.jobs) as ex:
        for ids in ex.map(lambda kv: one(*kv), enumerate(TURNPATH_RUNS)):
            hit.update(ids)
    funcs = sorted(cov["table"][i] for i in hit)
    json.dump(funcs, open(os.path.join(out, "turnpath.json"), "w"), indent=0)
    print("turnpath: %d functions reached by %d game runs" % (len(funcs), len(TURNPATH_RUNS)))


# ---------------------------------------------------------------------------
# Test selection
# ---------------------------------------------------------------------------

def _word_re(name):
    return re.compile(r"(?<![\w$])%s(?!\w)" % re.escape(name))


class Selector:
    """Maps a literal site to the tests that can see it, and decides whether
    an in-process reload is exact for it."""

    def __init__(self, cov):
        self.cov = cov
        self.by_func = {k: set(v) for k, v in cov["by_func"].items()}
        self.file_tests = {}
        for k, ts in self.by_func.items():
            self.file_tests.setdefault(k.split("::")[0], set()).update(ts)
        # function bodies, for constant-name lookups
        self.bodies = {}  # "file::func" -> text
        self.srcs = {}
        for rel in target_files():
            lines = open(os.path.join(ROOT, rel), encoding="utf-8").read().split("\n")
            for sp in function_spans(lines):
                self.bodies["%s::%s" % (rel, sp["name"])] = "\n".join(lines[sp["def"]:sp["end"]])
        # every other script a constant could be folded into
        self.others = {}
        for d in ("sim", "render", "ui", "audio", "tests", "harness", "enhanced", "tools"):
            for base, _, fs in os.walk(os.path.join(ROOT, d)):
                for f in fs:
                    if f.endswith(".gd") and not f.startswith("_perturb"):
                        rel = os.path.relpath(os.path.join(base, f), ROOT)
                        self.others[rel] = open(os.path.join(base, f), encoding="utf-8").read()
        for f in ("Main.gd", "Settings.gd"):
            self.others[f] = open(os.path.join(ROOT, f), encoding="utf-8").read()
        self.runner_src = self.others["tests/run_tests.gd"]
        # test bodies in run_tests.gd, for tests that name a constant
        rl = self.runner_src.split("\n")
        self.test_bodies = {}
        for sp in function_spans(rl):
            if sp["name"].startswith("test_"):
                self.test_bodies[sp["name"]] = "\n".join(rl[sp["def"]:sp["end"]])

    def select(self, site):
        """-> (tests, mode, reload_also). mode: 'inproc' | 'subproc'."""
        rel = site["file"]
        if site["ctx"] in ("func", "default_arg"):
            key = "%s::%s" % (rel, site["func"])
            if key in self.by_func:
                return self.by_func[key], "inproc", []
            if key in self.bodies:
                return set(), "inproc", []  # instrumented and never reached
            return self.file_tests.get(rel, set()), "inproc", []
        decl = site.get("decl")
        if not decl or not decl[1]:
            return self.file_tests.get(rel, set()), "subproc", []
        kind, name = decl
        wr = _word_re(name)
        tests = set()
        for k, body in self.bodies.items():
            if k in self.by_func and wr.search(body):
                tests |= self.by_func[k]
        named_in_runner = bool(wr.search(self.runner_src))
        for t, body in self.test_bodies.items():
            if wr.search(body):
                tests.add(t)
        tests &= set(self.cov["tests"])
        also = []
        if kind in ("const", "enum"):
            for orel, src in self.others.items():
                if orel != rel and orel != "tests/run_tests.gd" and wr.search(src):
                    also.append("res://" + orel)
            # sim first (others fold from it), the 75k-line runner last
            also.sort(key=lambda p: (not p.startswith("res://sim/"), p == "res://Main.gd", p))
            if named_in_runner:
                also.append("res://tests/run_tests.gd")
        return tests, "inproc", also


# ---------------------------------------------------------------------------
# Workers
# ---------------------------------------------------------------------------

def apply_pert(src, site, new):
    s, e = site["start"], site["end"]
    assert src[s:e] == site["text"], (site["id"], src[s:e], site["text"])
    return src[:s] + new + src[e:]


MAX_RSS_MB = int(os.environ.get("POP_PERTURB_MAX_RSS_MB", "2500"))


class Server:
    """One long-lived Godot in perturb_server mode."""

    def __init__(self, wid, out, tree):
        self.wid, self.out, self.tree = wid, out, tree
        self.p = None
        self.n = 0
        self.tmp = os.path.join(out, "w%d" % wid)
        os.makedirs(self.tmp, exist_ok=True)

    def start(self):
        env = dict(os.environ, POP_TEST_ONLY="__perturb_server__")
        self.log = open(os.path.join(self.tmp, "server.log"), "a")
        self.p = subprocess.Popen(
            [GODOT, "--headless", "--path", self.tree, "--script", "res://tools/perturb_server.gd"],
            stdin=subprocess.PIPE, stdout=self.log, stderr=subprocess.PIPE, text=True,
            env=env, bufsize=1)
        self.q = []
        self.cv = threading.Condition()
        threading.Thread(target=self._reader, args=(self.p,), daemon=True).start()
        r = self._wait(300)
        if not r or not r.get("ready"):
            raise RuntimeError("server %d did not start" % self.wid)
        self.n = 0

    def _reader(self, p):
        for line in p.stderr:
            if line.startswith("PRES "):
                with self.cv:
                    self.q.append(json.loads(line[5:]))
                    self.cv.notify_all()
            else:
                self.log.write(line)
        with self.cv:
            self.q.append(None)
            self.cv.notify_all()

    def _wait(self, timeout):
        end = time.time() + timeout
        with self.cv:
            while not self.q:
                left = end - time.time()
                if left <= 0:
                    return "timeout"
                self.cv.wait(left)
            return self.q.pop(0)

    def stop(self):
        if self.p is not None:
            try:
                self.p.kill()
                self.p.wait(10)
            except Exception:
                pass
            self.p = None

    def rss_mb(self):
        try:
            return int(open("/proc/%d/statm" % self.p.pid).read().split()[1]) * 4096 // 1048576
        except Exception:
            return 0

    def run(self, cmd, timeout, retry=True):
        # The suite leaks a little per test and four servers share one memory
        # limit: restart on size (an OOM kill would read as a crash).
        if (self.p is None or self.p.poll() is not None or self.n >= 400
                or self.rss_mb() > MAX_RSS_MB):
            self.stop()
            self.start()
        self.n += 1
        try:
            self.p.stdin.write(json.dumps(cmd) + "\x1e\n")
            self.p.stdin.flush()
        except BrokenPipeError:
            self.stop()
            if retry:
                return self.run(cmd, timeout, retry=False)
            return "crash"
        r = self._wait(timeout)
        if r == "timeout":
            self.stop()
            return "timeout"
        if r is None:
            self.stop()
            if retry:
                # usually memory: the kernel killed us. Once more, afresh.
                return self.run(cmd, timeout, retry=False)
            return "crash"
        return r


def run_subproc(tree, rel, new_src, tests, timeout):
    """The exact check: write the perturbed file into a scratch tree and run the
    named tests in a fresh Godot. Returns 'pass' | 'fail' | 'timeout'."""
    path = os.path.join(tree, rel)
    orig = open(path, encoding="utf-8").read()
    open(path, "w", encoding="utf-8").write(new_src)
    try:
        env = dict(os.environ, POP_TEST_ONLY=",".join(sorted(tests)))
        try:
            r = subprocess.run([GODOT, "--headless", "--path", tree, "--script", "res://tests/run_tests.gd"],
                               capture_output=True, text=True, env=env, timeout=timeout)
        except subprocess.TimeoutExpired:
            return "timeout"
        txt = r.stdout + r.stderr
        m = re.search(r"(\d+) passed, (\d+) failed", txt)
        bad = (r.returncode != 0 or m is None or int(m.group(2)) > 0
               or re.search(r"SCRIPT ERROR|Parse Error|Failed to load script", txt))
        return "fail" if bad else "pass"
    finally:
        open(path, "w", encoding="utf-8").write(orig)


# ---------------------------------------------------------------------------
# run
# ---------------------------------------------------------------------------

def load_sites(out):
    tp_path = os.path.join(out, "turnpath.json")
    main_funcs = None
    if os.path.exists(tp_path):
        tp = json.load(open(tp_path))
        main_funcs = {k.split("::", 1)[1] for k in tp if k.startswith("Main.gd::")
                      and MAIN_GAMEPLAY_NAME.search(k.split("::", 1)[1])}
    return all_sites(main_funcs=main_funcs)


def cmd_run(args):
    out = args.out
    cov = json.load(open(os.path.join(out, "perturb_cov.json")))
    sel = Selector(cov)
    sites = load_sites(out)
    if args.ids:
        want_ids = set(open(args.ids).read().split())
        sites = [s for s in sites if s["id"] in want_ids]
    if args.files:
        want = set(args.files.split(","))
        sites = [s for s in sites if s["file"] in want or os.path.basename(s["file"]) in want]
    import random
    # shuffled, so a run's partial results are a fair sample of the whole
    random.Random(args.seed).shuffle(sites)
    if args.limit:
        sites = sites[:args.limit]
    res_path = os.path.join(out, args.results)
    done = set()
    if os.path.exists(res_path):
        for line in open(res_path):
            try:
                done.add(json.loads(line)["id"])
            except Exception:
                pass
    todo = [s for s in sites if s["id"] not in done]
    print("run: %d sites, %d already done, %d to do" % (len(sites), len(done), len(todo)), flush=True)
    lock = threading.Lock()
    resf = open(res_path, "a")

    # Baseline in-process: durations, and tests that do not pass in-process at
    # all (those cannot judge anything and are dropped, as a blind spot).
    base_path = os.path.join(out, "baseline.json")
    if os.path.exists(base_path):
        base = json.load(open(base_path))
    else:
        srv = Server(99, out, make_scratch(os.path.join(out, "tree99")))
        srv.start()
        r = srv.run({"op": "run", "tests": cov["tests"], "stop_on_fail": False}, 3600)
        srv.stop()
        base = {"dur": {}, "bad": []}
        for x in r["results"]:
            base["dur"][x["t"]] = x["us"] / 1e6
            if x["f"] or x["e"]:
                base["bad"].append(x["t"])
        json.dump(base, open(base_path, "w"), indent=1)
        print("baseline: %d tests, %.0fs, %d not passing in-process: %s"
              % (len(base["dur"]), sum(base["dur"].values()), len(base["bad"]), base["bad"]), flush=True)
    dur = base["dur"]
    bad = set(base["bad"])
    # Tests slower than --heavy seconds are left out of the per-perturbation
    # runs (test_sacrifice alone is ~430 s in a cloud container): a blind spot
    # the report names, listing which survivors such a test could reach.
    heavy = {t for t, d in dur.items() if d > args.heavy}
    if heavy:
        print("heavy tests left out: %s" % sorted(heavy), flush=True)
    bad |= heavy
    kills = {}

    def order(tests):
        return sorted(tests, key=lambda t: (-kills.get(t, 0), dur.get(t, 5.0)))

    queue = list(todo)
    qlock = threading.Lock()
    t_start = time.time()
    stats = {"n": 0}

    def worker(wid):
        tree = make_scratch(os.path.join(out, "tree%d" % wid))
        srv = Server(wid, out, tree)
        while True:
            with qlock:
                if not queue:
                    break
                site = queue.pop(0)
            rec = {k: site[k] for k in ("id", "file", "line", "col", "func", "ctx", "decl", "text",
                                        "cited", "flagged_guess", "log", "src")}
            tests, mode, also = sel.select(site)
            tests = set(tests) - bad
            rec["n_tests"] = len(tests)
            rec["n_also"] = len(also)
            outcomes = []
            if site["log"]:
                rec["verdict"] = "log"
            elif not site["perts"]:
                rec["verdict"] = "noperts"
            elif not tests:
                rec["verdict"] = "unreached"
            else:
                src = open(os.path.join(ROOT, site["file"]), encoding="utf-8").read()
                ordered = order(tests)
                budget = sum(dur.get(t, 5.0) for t in ordered)
                for new in site["perts"]:
                    t_p = time.time()
                    psrc = apply_pert(src, site, new)
                    pf = os.path.join(srv.tmp, "p.gd")
                    open(pf, "w", encoding="utf-8").write(psrc)
                    cmd = {"op": "run", "tests": ordered, "stop_on_fail": True,
                           "patch": {"path": "res://" + site["file"], "src_file": pf},
                           "reload_also": also, "budget_us": int(args.budget * 1e6)}
                    r = srv.run(cmd, 120 + 3 * min(budget, args.budget) + 4 * len(also))
                    if r in ("crash", "timeout"):
                        # the server died mid-patch: put the scratch file back
                        shutil.copy2(os.path.join(ROOT, site["file"]), os.path.join(tree, site["file"]))
                        outcomes.append({"to": new, "r": r})
                    elif r.get("compile", 0) != 0:
                        outcomes.append({"to": new, "r": "compile", "msg": r.get("compile_msg", "")[:200]})
                    else:
                        killer = [x for x in r["results"] if x["f"] or x["e"]]
                        o = {"to": new, "ran": len(r["results"]), "reload_s": round(r["reload_us"] / 1e6, 2),
                             "test_s": round(sum(x["us"] for x in r["results"]) / 1e6, 2)}
                        if killer:
                            o.update(r="fail", by=killer[0]["t"])
                            if killer[0].get("msg"):
                                o["msg"] = killer[0]["msg"][:200]
                            with lock:
                                kills[killer[0]["t"]] = kills.get(killer[0]["t"], 0) + 1
                        else:
                            o["r"] = "pass"
                            if r.get("partial"):
                                o["partial"] = True
                        outcomes.append(o)
                        if r.get("restore", 0) != 0:
                            srv.stop()  # a failed restore poisons the server: start afresh
                    outcomes[-1]["sec"] = round(time.time() - t_p, 2)
                    if outcomes[-1]["r"] != "pass":
                        break
                rec["verdict"] = "survived" if all(o["r"] == "pass" for o in outcomes) else "killed"
            rec["outcomes"] = outcomes
            with lock:
                resf.write(json.dumps(rec) + "\n")
                resf.flush()
                stats["n"] += 1
                if stats["n"] % 50 == 0:
                    el = time.time() - t_start
                    print("  %d/%d  %.0fs  (%.2fs/site)" % (stats["n"], len(todo), el, el / stats["n"]),
                          flush=True)
        srv.stop()

    with ThreadPoolExecutor(args.jobs) as ex:
        list(ex.map(worker, range(args.jobs)))
    print("run: done in %.0fs" % (time.time() - t_start))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", choices=["list", "coverage", "turnpath", "run", "report", "validate",
                                    "verify-clean"])
    ap.add_argument("--out", default=DEF_OUT)
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2)))
    ap.add_argument("--files", default="")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--results", default="results.jsonl")
    ap.add_argument("--heavy", type=float, default=20.0)
    ap.add_argument("--validate-all", action="store_true")
    ap.add_argument("--tsv", default="", help="report: also write every survivor to this TSV")
    ap.add_argument("--ids", default="", help="run: only the site ids listed in this file")
    ap.add_argument("--control", type=int, default=200)
    ap.add_argument("--first-only", action="store_true",
                    help="validate only each survivor's first perturbation")
    ap.add_argument("--budget", type=float, default=20.0,
                    help="seconds of tests per perturbation before a pass is called partial")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    {"list": cmd_list, "coverage": cmd_coverage, "turnpath": cmd_turnpath, "run": cmd_run,
     "report": lambda a: cmd_report(a), "validate": lambda a: cmd_validate(a),
     "verify-clean": lambda a: cmd_verify_clean(a)}[args.cmd](args)


def cmd_list(args):
    sites = load_sites(args.out)
    import collections
    print("%d literal sites" % len(sites))
    for f, n in collections.Counter(s["file"] for s in sites).most_common():
        print("  %5d %s" % (n, f))


# ---------------------------------------------------------------------------
# validate: re-judge in-process verdicts with fresh, fully compiled runs
# ---------------------------------------------------------------------------

def read_results(out, name="results.jsonl"):
    recs = {}
    p = os.path.join(out, name)
    if os.path.exists(p):
        for line in open(p):
            r = json.loads(line)
            recs[r["id"]] = r
    return recs


def run_group(tree, items, tests, timeout):
    """Apply several perturbations at once (items: [(site, new)]) and run."""
    by_file = {}
    for site, new in items:
        by_file.setdefault(site["file"], []).append((site, new))
    origs = {}
    try:
        for rel, its in by_file.items():
            path = os.path.join(tree, rel)
            src = open(path, encoding="utf-8").read()
            origs[path] = src
            for site, new in sorted(its, key=lambda x: -x[0]["start"]):
                src = apply_pert(src, site, new)
            open(path, "w", encoding="utf-8").write(src)
        env = dict(os.environ, POP_TEST_ONLY=",".join(sorted(tests)))
        try:
            r = subprocess.run([GODOT, "--headless", "--path", tree, "--script", "res://tests/run_tests.gd"],
                               capture_output=True, text=True, env=env, timeout=timeout)
        except subprocess.TimeoutExpired:
            return "timeout"
        txt = r.stdout + r.stderr
        m = re.search(r"(\d+) passed, (\d+) failed", txt)
        bad = (r.returncode != 0 or m is None or int(m.group(2)) > 0
               or re.search(r"SCRIPT ERROR|Parse Error|Failed to load script", txt))
        return "fail" if bad else "pass"
    finally:
        for path, src in origs.items():
            open(path, "w", encoding="utf-8").write(src)


def cmd_validate(args):
    """Survivors: group-test them (both directions) in fresh subprocesses and
    bisect any failing group; records in validate.jsonl. Kills: re-run a random
    sample through a fresh subprocess with only the killing test."""
    out = args.out
    cov = json.load(open(os.path.join(out, "perturb_cov.json")))
    sel = Selector(cov)
    base = json.load(open(os.path.join(out, "baseline.json")))
    dur, bad = base["dur"], set(base["bad"])
    bad |= {t for t, d in dur.items() if d > args.heavy}
    sites = {s["id"]: s for s in load_sites(out)}
    recs = read_results(out, args.results)
    surv = [sites[i] for i, r in recs.items() if r["verdict"] == "survived" and i in sites]
    # Which survivors: every PARTIAL one in classes (a)/(b) (it never ran its
    # whole test set in-process), plus a random sample of the complete ones as
    # a control on the in-process verdicts. --validate-all takes them all.
    if not args.validate_all:
        import random
        cls = {r["id"]: r.get("cls") for r in json.load(open(os.path.join(out, "survivors.json")))}
        partial = {i for i, r in recs.items() if any(o.get("partial") for o in r.get("outcomes", []))}
        pick = [s_ for s_ in surv if s_["id"] in partial and cls.get(s_["id"]) in ("a", "b")]
        rest = [s_ for s_ in surv if s_["id"] not in partial]
        random.Random(args.seed).shuffle(rest)
        surv = pick + rest[:args.control]
        print("validate: %d partial (a)/(b) survivors + %d complete ones as a control"
              % (len(pick), min(args.control, len(rest))), flush=True)
    vpath = os.path.join(out, "validate.jsonl")
    vdone = read_results(out, "validate.jsonl")
    surv = [s for s in surv if s["id"] not in vdone]
    print("validate: %d survivors to re-check" % len(surv), flush=True)
    lock = threading.Lock()
    vf = open(vpath, "a")
    trees = [make_scratch(os.path.join(out, "vtree%d" % k)) for k in range(args.jobs)]
    free = list(trees)
    tlock = threading.Condition()

    def tests_of(s):
        return set(sel.select(s)[0]) - bad

    def judge(group, direction):
        items = [(s, s["perts"][min(direction, len(s["perts"]) - 1)]) for s in group]
        tests = set().union(*[tests_of(s) for s in group])
        budget = sum(dur.get(t, 5.0) for t in tests)
        with tlock:
            while not free:
                tlock.wait()
            tree = free.pop()
        try:
            r = run_group(tree, items, tests, 200 + 3 * budget)
        finally:
            with tlock:
                free.append(tree)
                tlock.notify()
        if r == "pass":
            return {s["id"]: "pass" for s in group}
        if len(group) == 1:
            return {group[0]["id"]: r}
        mid = len(group) // 2
        a = judge(group[:mid], direction)
        b = judge(group[mid:], direction)
        a.update(b)
        return a

    groups = []
    # group within a file (shared tests keep the union small), 24 at a time
    byf = {}
    for s in surv:
        byf.setdefault(s["file"], []).append(s)
    for f, ss in byf.items():
        for k in range(0, len(ss), 24):
            groups.append(ss[k:k + 24])

    def do(group):
        v0 = judge(group, 0)
        two = [s for s in group if len(s["perts"]) > 1 and v0[s["id"]] == "pass"]
        v1 = judge(two, 1) if two and not args.first_only else {}
        with lock:
            for s in group:
                r = {"id": s["id"], "d0": v0[s["id"]], "d1": v1.get(s["id"], "-")}
                r["confirmed"] = r["d0"] == "pass" and r["d1"] in ("pass", "-")
                vf.write(json.dumps(r) + "\n")
            vf.flush()

    t0 = time.time()
    with ThreadPoolExecutor(args.jobs) as ex:
        for k, _ in enumerate(ex.map(do, groups)):
            if k % 10 == 0:
                print("  group %d/%d %.0fs" % (k, len(groups), time.time() - t0), flush=True)

    # kill sample
    import random
    kills = [r for r in recs.values() if r["verdict"] == "killed"
             and r["outcomes"] and r["outcomes"][0].get("by")]
    random.Random(args.seed).shuffle(kills)
    sample = kills[:args.limit or 40]
    kpath = os.path.join(out, "validate_kills.jsonl")
    kf = open(kpath, "w")

    def kcheck(r):
        s = sites[r["id"]]
        o = r["outcomes"][0]
        with tlock:
            while not free:
                tlock.wait()
            tree = free.pop()
        try:
            src = open(os.path.join(ROOT, s["file"]), encoding="utf-8").read()
            v = run_subproc(tree, s["file"], apply_pert(src, s, o["to"]), [o["by"]],
                            200 + 3 * dur.get(o["by"], 5.0))
        finally:
            with tlock:
                free.append(tree)
                tlock.notify()
        with lock:
            kf.write(json.dumps({"id": r["id"], "by": o["by"], "fresh": v}) + "\n")
            kf.flush()
        return v

    with ThreadPoolExecutor(args.jobs) as ex:
        vs = list(ex.map(kcheck, sample))
    print("kill sample: %d/%d also fail in a fresh run" % (vs.count("fail") + vs.count("timeout"), len(vs)))


def cmd_verify_clean(args):
    """No perturbation may be left in the working tree."""
    r = subprocess.run(["git", "-C", ROOT, "status", "--porcelain", "--", "sim", "Main.gd"],
                       capture_output=True, text=True)
    if r.stdout.strip():
        print("DIRTY:\n" + r.stdout)
        sys.exit(1)
    print("clean: sim/ and Main.gd match HEAD")


# ---------------------------------------------------------------------------
# report
# ---------------------------------------------------------------------------

# Files whose numbers drive only what is drawn or heard, or harness plumbing:
# a survivor there is class (c) unless it is on the per-turn path AND moves
# sim state, which the reader judges from the listing.
COSMETIC_FILES = {
    "sim/CamShake.gd", "sim/DynamicLights.gd", "sim/SessionLog.gd", "sim/DragBandMesh.gd",
    "sim/FlattenSparkles.gd", "sim/SmokeColumn.gd", "sim/SceneryLight.gd", "sim/DrawClock.gd",
    "sim/CycleBreaker.gd", "sim/DemoShadowPool.gd", "sim/MusicLevel.gd", "sim/DrumAlarm.gd",
    "sim/CameraFlight.gd", "sim/Flyby.gd", "sim/MiddleDrag.gd", "sim/EscKey.gd", "sim/PauseKey.gd",
    "sim/KeyTable.gd", "sim/CheatKeys.gd", "sim/SaveGame.gd", "sim/SaveState.gd",
    "sim/AIMockSim.gd", "sim/EffectPiece.gd", "sim/DiscoveryPeel.gd",
}
# Ascension-only rules (OURS by design, CLAUDE.md rule 5): not Faithful, so a
# survivor there is no hidden guess about the original.
ASCENSION_FILES = {
    "sim/BlizzardCustomSpell.gd", "sim/BlizzardSpell.gd", "sim/HurricaneCustomSpell.gd",
    "sim/HurricaneSpell.gd", "sim/MeteorSpell.gd", "sim/MeteorStrike.gd",
    "sim/SacrificeCustomSpell.gd", "sim/SacrificeSpell.gd", "sim/ShockwaveCustomSpell.gd",
    "sim/ShockwaveSpell.gd", "sim/ThunderstormCustomSpell.gd", "sim/ThunderstormSpell.gd",
    "sim/CustomSpells.gd", "sim/CastGuard.gd", "sim/Frost.gd",
}
PLUMB_RE = re.compile(r"substr\(|hex_to_int|\.resize\(|range\(\s*\d+\s*\)\s*:|PackedByteArray|"
                      r"\bseek\(|get_buffer|decode_u|decode_s|\[\s*\d+\s*\]\s*$", re.I)
SOUND_RE = re.compile(r"\b(SND_|SFX|sound|snd|_sfx|volume|pitch|music|anim|frame|sprite|draw|"
                      r"colour|color|alpha|shake|caption|text|font|px|pixel)", re.I)


HARNESS_FUNC_RE = re.compile(r"cmdline|harness|debug|audit|dump|_shot|bench|watch|_print|_log|prof|"
                             r"_report|_trace|verify|selftest|_hud|record", re.I)
RENDER_FUNC_RE = re.compile(r"draw|node|visual|sprite|vfx|anim|camera|cam_|render|mesh|panel|hud|"
                            r"sound|sfx|music|tooltip|caption|cursor|_ui|popup|portrait|minimap|"
                            r"overlay|glow|shake|fade|icon|font|message", re.I)
SYMBOLIC_RE = re.compile(r"^(S|ST|STATE|T|CMD|TOK|TOKEN|OP|K|KIND|SUB|TYPE|MODE|ROW|PHASE|ACT|ORDER|"
                         r"JOB|TASK|ATTR|FLAG|BIT|EV|EVENT|MSG|SND|SFX|SP|SPELL|M|BLD|PERSON|"
                         r"VEH|EFFECT|EFF|SHOT|MODEL|ID|IDX|SLOT|KEY|CODE|DIR|PRIO|R)_[A-Z0-9_]+$")
COORD_VALUES = {512, 256, 0xffff, 0x10000, 0xff, 0x7ff, 127, 0x7f, 0x1ff, 0x3ff, 0x800, 8, 9, 128}


def _neighbours(line, col, text):
    before = line[:col].rstrip()
    after = line[col + len(text):].lstrip()
    return before, after


def classify(r, line=None):
    """(a) cited but untested, (b) uncited and untested, (c) plumbing or
    cosmetic. Heuristic: the doc lists the rules, and the top (b) rows are
    read by hand before they go into docs/inferred-audit.md."""
    if r["verdict"] == "log":
        return "c", "log line"
    if r["file"] in ASCENSION_FILES:
        return "c", "Ascension-only rule"
    if r["file"] in COSMETIC_FILES:
        return "c", "cosmetic or harness file"
    fn = r["func"] or ""
    if fn and HARNESS_FUNC_RE.search(fn):
        return "c", "harness / debug function"
    if r["file"] == "Main.gd" and RENDER_FUNC_RE.search(fn):
        return "c", "Main render / UI function"
    s = r["src"]
    if line is not None:
        try:
            v, _ = num_value(r["text"])
        except ValueError:
            v = None
        col = int(r["id"].rsplit(":", 1)[1])
        before, after = _neighbours(line, col, r["text"])
        if v in COORD_VALUES or v in (512.0, 256.0):
            if before.endswith(("&", "<<", ">>", "%")) or after.startswith(("&",)) \
                    or (v in (512, 256, 512.0, 256.0, 0x10000) and (before.endswith(("*", "/", "+", "-"))
                                                                  or after.startswith(("*", "/")))):
                return "c", "coordinate / angle unit or wrap mask"
        if re.search(r"(size\(\)|len\()\s*[<>=!]+\s*$", before) or re.search(r"\w\[$", before):
            return "c", "container index / size"
        # the fallback of a lookup the data always answers: an equivalent mutant
        if re.search(r"\b(get|geti|getf|runtime|_constant|constant|get_meta)\([^()]*,\s*$", before):
            return "c", "fallback default (the data supplies the value)"
    name = (r.get("decl") or [None, ""])[1] or ""
    if r.get("ctx") == "class" and r["decl"] and r["decl"][0] in ("const", "enum") \
            and SYMBOLIC_RE.match(name) and not r.get("decl_is_table"):
        return "c", "symbolic id (state / command / token code)"
    if PLUMB_RE.search(s):
        return "c", "byte / record plumbing"
    if SOUND_RE.search(name) or (r["file"] == "Main.gd" and SOUND_RE.search(s.split("#")[0])):
        return "c", "sound / drawing value"
    if line is not None and re.search(r"\[\s*\"(state|sub|st|phase|mode)\"\s*\]\s*=|^\s*(0x[0-9a-fA-F]+|\d+)\s*:|\b(state|st|sub|mode|phase|kind|cmd_type|type)\s*[!=]=", line):
        return ("a", "cited, state / case code") if r["cited"] else ("b", "uncited, state / case code")
    return ("a", "cited") if r["cited"] else ("b", "uncited")


def cmd_report(args):
    out = args.out
    recs = read_results(out)
    val = read_results(out, "validate.jsonl")
    # Full-budget in-process re-runs (run --budget 100000 --ids ... --results
    # val_partial.jsonl) of a sample of PARTIAL survivors.
    full = read_results(out, "val_partial.jsonl")
    tp = set(json.load(open(os.path.join(out, "turnpath.json")))) if os.path.exists(
        os.path.join(out, "turnpath.json")) else set()
    sel = Selector(json.load(open(os.path.join(out, "perturb_cov.json"))))
    tp_bodies = [b for k, b in sel.bodies.items() if k in tp]
    import collections
    verdicts = collections.Counter(r["verdict"] for r in recs.values())
    fresh = {x["id"]: x for x in all_sites()}
    survivors = []
    file_lines = {}
    for r in recs.values():
        if r["verdict"] not in ("survived", "unreached"):
            continue
        v = val.get(r["id"])
        if r["verdict"] == "survived" and v is not None and not v["confirmed"]:
            r["verdict"] = "killed-on-validate"
            continue
        r["partial"] = any(o.get("partial") for o in r.get("outcomes", []))
        f = full.get(r["id"])
        if r["partial"] and f is not None:
            if f["verdict"] != "survived":
                r["verdict"] = "killed-on-validate"
                continue
            r["partial"] = False
            r["validated"] = True
        if r["func"]:
            r["turn"] = ("%s::%s" % (r["file"], r["func"])) in tp
        elif r.get("decl") and r["decl"][1]:
            wr = _word_re(r["decl"][1])
            r["turn"] = any(wr.search(b) for b in tp_bodies)
        else:
            r["turn"] = False
        if r["id"] in fresh:
            f = fresh[r["id"]]
            r["cited"], r["flagged_guess"] = f["cited"], f["flagged_guess"]
            r["decl_is_table"] = f["in_table"]
        fl = file_lines.setdefault(r["file"], open(os.path.join(ROOT, r["file"]), encoding="utf-8").read().split("\n"))
        r["cls"], r["why"] = classify(r, fl[r["line"] - 1])
        survivors.append(r)
    # Which survivors a HEAVY test (left out of every run) can reach: those are
    # the blind spot, not evidence. test_engine_oracle alone holds dozens of
    # small engine routines.
    base = json.load(open(os.path.join(out, "baseline.json")))
    heavy = {t for t, d in base["dur"].items() if d > args.heavy}
    site_by_id = {x["id"]: x for x in fresh.values()}
    for r in survivors:
        st = site_by_id.get(r["id"])
        r["heavy"] = sorted(set(sel.select(st)[0]) & heavy) if st else []
    pins_p = os.path.join(out, "pins_check.json")
    pinned = json.load(open(pins_p)) if os.path.exists(pins_p) else {}
    for r in survivors:
        r["pinned_now"] = pinned.get(r["id"]) == "fail"
    survivors.sort(key=lambda r: (r["cls"], not r["turn"], r["file"], r["line"]))
    json.dump(survivors, open(os.path.join(out, "survivors.json"), "w"), indent=1)
    if args.tsv:
        with open(args.tsv, "w") as f:
            f.write("# tools/perturb_sweep.py report: every survivor of the perturbation sweep "
                    "(docs/audit/perturbation-sweep.md). Columns: class (a/b/c), why, on the "
                    "per-turn path, partial (passed only its first 6 s of tests), unreached "
                    "(no test reaches it), pinned by test_perturb_pins since, heavy tests that "
                    "could reach it but were left out, site, literal, "
                    "function or constant, source line.\n")
            for r in survivors:
                f.write("\t".join([r["cls"], r["why"], "turn" if r["turn"] else "-",
                                   "partial" if r["partial"] else "-",
                                   "unreached" if r["verdict"] == "unreached" else "-",
                                   "pinned" if r["pinned_now"] else "-",
                                   ",".join(r["heavy"]) or "-", r["id"], r["text"],
                                   r["func"] or ((r.get("decl") or ["", ""])[1] or ""),
                                   r["src"].replace("\t", " ")]) + "\n")
    cls = collections.Counter(r["cls"] for r in survivors)
    print("sites judged: %d   %s" % (len(recs), dict(verdicts)))
    print("validated survivors: %d checked, %d confirmed" % (len(val), sum(v["confirmed"] for v in val.values())))
    print("survivors: %d  (a=%d b=%d c=%d)  on turn path: %d" % (
        len(survivors), cls["a"], cls["b"], cls["c"], sum(r["turn"] for r in survivors)))
    conf = [r for r in survivors if not r["partial"]]
    cc = collections.Counter(r["cls"] for r in conf)
    pc = collections.Counter(r["cls"] for r in survivors if r["partial"])
    print("  complete (all tests ran, or no test reaches it): %d (a=%d b=%d c=%d)"
          % (len(conf), cc["a"], cc["b"], cc["c"]))
    print("  partial (passed its first %gs of tests only): %d (a=%d b=%d c=%d)"
          % (6, sum(pc.values()), pc["a"], pc["b"], pc["c"]))
    print("  unreached: %d   turn path: %d" % (sum(r["verdict"] == "unreached" for r in survivors),
                                              sum(r["turn"] for r in survivors)))
    fv = collections.Counter(f["verdict"] for f in full.values())
    print("  partial sample re-run with every test: %s" % dict(fv))
    print("  pinned by test_perturb_pins since: %d" % sum(r["pinned_now"] for r in survivors))
    hv = [r for r in survivors if r["heavy"]]
    print("  reachable by a left-out heavy test: %d (%s)" % (len(hv), dict(collections.Counter(
        t for r in hv for t in r["heavy"]))))
    print("  ... of them 'unreached' only because the heavy test was left out: %d"
          % sum(r["verdict"] == "unreached" for r in hv))
    by = collections.Counter((r["file"], r["cls"]) for r in survivors)
    files = sorted({f for f, _ in by}, key=lambda f: -sum(by[(f, c)] for c in "abc"))
    for f in files[:args.limit or 40]:
        print("  %-34s a=%-4d b=%-4d c=%-4d" % (f, by[(f, "a")], by[(f, "b")], by[(f, "c")]))


if __name__ == "__main__":
    main()
