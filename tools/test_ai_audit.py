#!/usr/bin/env python3
"""Pins the claims in docs/ai-audit.md that `tools/ai_audit.py` computes.

    python3 tools/test_ai_audit.py

If a command is implemented (or a new one is used by a script) this fails and
the document's tables are stale: regenerate them with `ai_audit.py coverage --md`
and update §2.1/§3.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ai_audit as A

fails = []


def check(cond, msg):
    if not cond:
        fails.append(msg)
        print("FAIL:", msg)


c = A.coverage()
by_status = {}
for r in c["commands"]:
    by_status.setdefault(r["ours"], set()).add(r["name"])

# §2.1: the commands the campaign uses and the sim ignores.
# 2026-10-23: all twelve were built (docs/ai-audit.md section 6).
EXPECT_NOOP = set()
check(by_status.get("NO-OP", set()) == EXPECT_NOOP,
      "NO-OP set changed: %s" % sorted(by_status.get("NO-OP", set()) ^ EXPECT_NOOP))
# every command the scripts use must classify, and the four classes must cover them
check(sum(len(v) for v in by_status.values()) == len(c["commands"]), "unclassified command")
check(len(c["commands"]) == 113, "distinct DO commands used: %d (doc says 113)" % len(c["commands"]))

# §3: the two attributes the engine never reads are the two the sim never reads.
nocons = {a["index"] for a in c["attrs"] if a["ours"] != "consumed"}
check(nocons == {18, 47}, "attributes without a consumer: %s" % sorted(nocons))

# §1: every level named has at least one shipped script; 52 levels
check(len(c["levels"]) == 52, "levels with a shipped script: %d (doc says 52)" % len(c["levels"]))

# the symbol table and the opcode table agree on the command names we classify
for r in c["commands"]:
    check(r["token"] is not None and r["arity"] is not None,
          "%s has no token/arity in ai_opcodes.json" % r["name"])

# the static NO-OP verdict is the default arm: none of them has a match arm
arms, _msgs, _fly = A.match_arm_tokens()
for r in c["commands"]:
    if r["ours"] == "NO-OP":
        check(r["token"] not in arms, "%s is NO-OP but has an arm" % r["name"])

if fails:
    print("%d failed" % len(fails))
    sys.exit(1)
print("ai_audit: all checks passed")
