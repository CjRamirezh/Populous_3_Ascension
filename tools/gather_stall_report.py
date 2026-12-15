#!/usr/bin/env python3
"""gather_stall_report.py LOG (a --plan-census-log all --gather-log all run): plans' longest state-1 span, class-B (cmd 7) bystander dwell,
and how many of those had a bogus (127,127)-style target (from GATHER_TRACE)."""
import re, sys
from collections import defaultdict

log = sys.argv[1]
first1, last1, reached2 = {}, {}, set()
dwell = defaultdict(int)          # id -> max dwell as a cmd-7 sub-0 bystander
b_rows = 0
bogus = set()
for line in open(log, errors="replace"):
    if line.startswith("PLAN_CENSUS "):
        m = dict(re.findall(r"(\w+)=(\S+)", line))
        pid, st, t = int(m["plan"]), int(m["state"]), int(m["tick"])
        if st == 1:
            first1.setdefault(pid, t)
            last1[pid] = t
        elif st >= 2:
            reached2.add(pid)
    elif line.startswith("BYSTANDER ") and "cmds=[7.0" in line:
        b_rows += 1
        m = dict(re.findall(r"(\w+)=(\S+)", line))
        dwell[m["id"]] = max(dwell[m["id"]], int(m["dwell"]))
    elif line.startswith("GATHER_TRACE") and "tgt=(127,127)" in line:
        bogus.add(re.search(r"id=(\d+)", line).group(1))
spans = sorted(((last1[p] - first1[p], p) for p in first1), reverse=True)
print("plans seen in state 1:", len(first1), "reached state>=2:", len(reached2 & set(first1)))
print("longest state-1 spans (ticks, plan):", spans[:5])
top = sorted(dwell.items(), key=lambda kv: -kv[1])
print("cmd-7 sub-0 bystander rows:", b_rows, "people:", len(dwell))
print("longest dwell:", top[:6])
print("over 300 ticks:", sum(1 for _, d in top if d > 300))
if bogus:
    print("GATHER_TRACE ids with a (127,127) target:", sorted(bogus, key=int))

# Sub-0 stalls from GATHER_TRACE (needs --gather-log all): head 7.0, not walking,
# outside the 0x838 window. Lines print on change, so a stall runs from its
# first stuck line to the id's next non-stuck line (or the log's last tick).
start, worst, last_tick = {}, defaultdict(int), 0
tcls, tcell = {}, {}      # id -> terrain class / cell of the target (cmd point) at its stall
fallbacks = 0
for line in open(log, errors="replace"):
    if not line.startswith("GATHER_TRACE"):
        continue
    if " rewalk-point " in line:
        fallbacks += 1          # a command walk stopped short and was restarted (PersonCommands._rewalk)
        continue
    t = int(re.search(r"tick=(\d+)", line).group(1)); last_tick = t
    i = re.search(r" id=(\d+)", line).group(1)
    stuck = "cmds=[7.0" in line and "ordered=false" in line and "win=false" in line \
        and "pending=false" in line
    if stuck:
        start.setdefault(i, t)
        mc = re.search(r"tcls=(\d+)", line)
        mt = re.search(r" tgt=\((\d+),(\d+)\)", line)
        if mc:
            tcls[i] = int(mc.group(1))
            tcell[i] = (int(mt.group(1)), int(mt.group(2)))
    elif i in start:
        worst[i] = max(worst[i], t - start.pop(i))
for i, s in start.items():
    worst[i] = max(worst[i], last_tick - s)
print("sub-0 stalls (ticks, id), worst first:",
      sorted(((d, i) for i, d in worst.items()), reverse=True)[:8])

# Class of each stalled target's cell: 0 = solid land (a stall there is a bug);
# a coast class (anything but 0/1: 2..15) can be the faithful 5.3 case, if the
# landward step crosses the file 0x8000 line (file column 63/64).
CLASS_DIR = [-1, -1, 4, 6, 0, 2, 5, 7, 1, 3, 1, 3, 5, 7, 1, 3]
rows = sorted(((d, i) for i, d in worst.items() if d > 50), reverse=True)
print("stalls over 50 ticks (ticks, id, target cell, class, landward dir):")
for d, i in rows[:12]:
    c = tcls.get(i, -1)
    print("  ", d, i, tcell.get(i), c, CLASS_DIR[c] if 0 <= c < 16 else "?")
print("walks restarted short of their window:", fallbacks, "times")
