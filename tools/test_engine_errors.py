#!/usr/bin/env python3
"""Self-test of the engine-ERROR guard (tools/engine_errors.sh): lines a clean
run prints pass, anything else is reported. A guard nobody has seen fail is a
guess, so this feeds it the real offender (the planet overview's polygon error)
and a made-up one."""
import os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SH = os.path.join(HERE, "engine_errors.sh")
SUITE = os.path.join(HERE, "engine_error_allowlist_suite.txt")


def run(log, extra=None):
    with tempfile.NamedTemporaryFile("w", suffix=".log", delete=False) as f:
        f.write(log)
        path = f.name
    cmd = 'source "%s"; engine_errors "%s" %s' % (SH, path, '"%s"' % extra if extra else "")
    out = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True).stdout
    os.unlink(path)
    return out.strip()


fails = 0


def check(cond, msg):
    global fails
    print(("ok   " if cond else "FAIL ") + msg)
    fails += 0 if cond else 1


CLEAN = ("Loaded level x\n"
         "ERROR: 38 resources still in use at exit (run with --verbose for details).\n"
         "ERROR: Pages in use exist at exit in PagedAllocator: N7Variant5Pools12BucketMediumE\n")
check(run(CLEAN) == "", "the shutdown leak report is allowed")
POLY = "ERROR: Invalid polygon data, triangulation failed.\n   at: canvas_item_add_polygon\n"
check("Invalid polygon data" in run(CLEAN + POLY), "the overview's polygon error is reported")
check("bogus" in run("ERROR: a bogus new error\n"), "an unknown ERROR line is reported")
check(run("SCRIPT ERROR: x\nWARNING: y\n") == "", "only bare ERROR: lines are this guard's business")
TREE = 'ERROR: Condition "!is_inside_tree()" is true.\n'
check(run(TREE) != "", "!is_inside_tree() is NOT allowed in a game/shot run")
check(run(TREE, SUITE) != "", "...and not in the suite either (its tests run in a live tree; the allowlist is empty)")
check(run(TREE + POLY, SUITE) != "", "the suite allowlist does not hide a real error")
sys.exit(1 if fails else 0)
