#!/usr/bin/env python3
"""Summarise tools/ai_soak_all.sh logs: one table per level and tribe, plus anomalies.

    python3 -I tools/ai_soak_summary.py <dir with L20NN.log, times.tsv> [--md out.md]

Reads the filtered logs (L<level>.log), the script-error excerpts
(L<level>.err) and times.tsv (level, exit code, seconds). Needs a run with
--ai-log --hut-log --tick-prof (the runner passes all three).

Filters on the stuck-walker rule (the audit lists these as "has not reached a
target" but they are not stuck): a drum tower's garrison (cells within 1 of an
AI_PLAN/AI_CONSTRUCT_SITE subtype 4 or AI_DT_EJECT) and a moored vehicle's
driver (target within 2 of a YARD_LAUNCH yard). What is left is real: crew
parked at a wood-starved plan, a gatherer that never arrives.

Units: "turn" is the AI turn the audit prints (turn = sim tick * 0.6); the
stuck-walker rule and the plateau rule are in turns, so the tick counts the
audit prints (AI_AUDIT stuck_units "forN" is ticks) are converted.

Line formats read (Main.gd): AI_AUDIT (every 100 turns), POP_AUDIT (every 500),
GATHERER (--hut-log), AI_CONSTRUCT_END, AI_ATTACK_PARTY/END, AI_SELF_CAST,
AI_ATTACK_CAST, AI_CAST_CONVERT, AI_BUILD_VEHICLE, SLOW_AI, TICK_PROF,
QUIT_TICK, SCRIPT ERROR.
"""
import os
import re
import sys
from collections import defaultdict

TRIBE = {0: "blue", 1: "red", 2: "yellow", 3: "green"}
TURN_PER_TICK = 0.6
CHECK_TURNS = (2000, 4000, 6000, 8000, 10000, 12000)
STUCK_TURNS = 1500          # same walker, same cell, same command
PLATEAU_TURNS = 4000        # pop flat/falling while under the limit
SLOW_TICK_MS = 200.0

KV = re.compile(r"(\w+)=(\S+)")


def kv(line):
    return {k: v for k, v in KV.findall(line)}


def int_dict(s):
    """Godot's str({1: 0, 2: 11}) -> {1: 0, 2: 11}."""
    return {int(a): int(b) for a, b in re.findall(r"(\d+): (-?\d+)", s)}


def field(line, name):
    """The text of `name={...}` or `name=[...]` up to the next ` word=`."""
    m = re.search(r"\b%s=(.*?)(?= \w+=|$)" % name, line)
    return m.group(1) if m else ""


class Level:
    def __init__(self, num):
        self.num = num
        self.rc = None
        self.secs = None
        self.reached_quit = False
        self.last_tick = 0
        self.last_turn = 0
        self.errors = []                       # (first line, stack lines)
        self.err_count = 0
        self.ais = set()                       # owners an AI script drives
        self.pop = defaultdict(dict)           # owner -> turn -> (pop, limit, occ, beds, weighted)
        self.deaths = defaultdict(dict)        # owner -> turn -> die_* since the last audit line
        self.huts = defaultdict(dict)        # owner -> turn -> huts dict string
        self.build_start = defaultdict(int)    # AI_BRAIN_CONSTRUCT
        self.build_done = defaultdict(int)     # AI_CONSTRUCT_END why=built
        self.build_ends = defaultdict(lambda: defaultdict(int))  # owner -> why -> n
        self.bldg_first = {}                   # "owner:subtype" at first AI_AUDIT
        self.bldg_last = {}
        self.bldg_max_total = defaultdict(int)
        self.attack_party = defaultdict(int)   # gathered > 0
        self.attack_party_all = defaultdict(int)
        self.attack_end = defaultdict(int)
        self.attack_cmds = defaultdict(int)    # AI_DO ATTACK(...): the script asks for a raid
        self.attack_outcomes = ""
        self.spells = defaultdict(lambda: defaultdict(int))   # owner -> name -> n
        self.state_on = defaultdict(dict)      # owner -> STATE_x -> last arg
        self.veh_ok = defaultdict(int)         # AI_BUILD_VEHICLE ret != 0
        self.veh_last = {}                     # owner -> last veh=[...]
        self.yard_cells = set()                # boat/balloon yards: a moored vehicle's driver is not a stuck walker
        self.tower_cells = set()             # drum-tower sites: their garrison is not a stuck walker
        self.stuck_units = {}                # (owner, sub, cell, target) -> max ticks
        self.stuck_tasks = {}                  # (owner, slot, type, state) -> max ticks
        self.gatherers = {}                    # (owner, thing, cell) -> [first tick, last tick, cmd]
        self.slow_ai = []                      # (ms, owner, tick, line)
        self.tick_prof_max = (0.0, 0, "")      # (sum ms, tick, top subsystem)
        self.vault_gather = 0
        self.lodger_cp = defaultdict(lambda: defaultdict(int))
        self.hut_io_in = defaultdict(int)
        self.hut_io_out = defaultdict(int)
        self.fights = defaultdict(int)


def _real_stuck(self):
    """stuck_units minus anyone standing within a cell of a drum tower: the
    audit lists a tower's garrison as a unit that "has not reached" a target."""
    out = {}
    for k, fr in self.stuck_units.items():
        x, y = k[2]
        if any(abs(x - tx) <= 1 and abs(y - ty) <= 1 for tx, ty in self.tower_cells):
            continue
        gx, gy = k[3]
        if any(abs(gx - tx) <= 2 and abs(gy - ty) <= 2 for tx, ty in self.yard_cells):
            continue
        out[k] = fr
    return out


Level.real_stuck = _real_stuck


def parse_level(path, lv):
    with open(path, errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("AI_AUDIT "):
                d = kv(line.split(" pop=")[0])
                turn = int(d["turn"])
                tick = int(d["tick"])
                lv.last_turn, lv.last_tick = max(lv.last_turn, turn), max(lv.last_tick, tick)
                lv.ais |= set(int_dict(field(line, "pop")))
                blds = {}
                for k, n in re.findall(r'"(\d+:\d+)": (\d+)', field(line, "buildings")):
                    blds[k] = int(n)
                if not lv.bldg_first:
                    lv.bldg_first = dict(blds)
                lv.bldg_last = blds
                per = defaultdict(int)
                for k, n in blds.items():
                    per[int(k.split(":")[0])] += n
                for o, n in per.items():
                    lv.bldg_max_total[o] = max(lv.bldg_max_total[o], n)
                for m in re.finditer(r"p(\d+)/sub(\d+)/\((\d+),(\d+)\)->\((\d+),(\d+)\)/for(\d+)",
                                     field(line, "stuck_units")):
                    o, sub, x, y, tx, ty, fr = map(int, m.groups())
                    key = (o, sub, (x, y), (tx, ty))
                    lv.stuck_units[key] = max(lv.stuck_units.get(key, 0), fr)
                for m in re.finditer(r"p(\d+)/slot(\d+)/type(\d+)/state(\d+)/for(\d+)",
                                     field(line, "stuck_tasks")):
                    o, slot, ty, st, fr = map(int, m.groups())
                    key = (o, slot, ty, st)
                    lv.stuck_tasks[key] = max(lv.stuck_tasks.get(key, 0), fr)
                lv.attack_outcomes = field(line, "attack").strip()
            elif line.startswith("POP_AUDIT ") and " owner=" in line:
                d = kv(line.split(" huts=")[0])
                o, turn = int(d["owner"]), int(d["turn"])
                m = re.search(r"occ=(\d+)/(\d+)", line)
                occ, beds = (int(m.group(1)), int(m.group(2))) if m else (0, 0)
                lv.pop[o][turn] = (int(d["pop"]), int(d["limit"]), occ, beds, int(d["weighted"]))
                lv.huts[o][turn] = field(line, "huts")
                lv.deaths[o][turn] = sum(int(n) for k, n in re.findall(r'"(die_\w+)": (\d+)', line.split(" since=")[-1]))
                lv.last_turn = max(lv.last_turn, turn)
            elif line.startswith(("AI_PLAN ", "AI_CONSTRUCT_SITE ")) and "subtype=4 " in line:
                m = re.search(r"at \((\d+),(\d+)\)", line)
                if m:
                    lv.tower_cells.add((int(m.group(1)), int(m.group(2))))
            elif line.startswith("YARD_LAUNCH "):
                m = re.search(r" at \((\d+),(\d+)\)", line)
                if m:
                    lv.yard_cells.add((int(m.group(1)), int(m.group(2))))
            elif line.startswith("AI_DT_EJECT "):
                m = re.search(r"at \((\d+),(\d+)\)", line)
                if m:
                    lv.tower_cells.add((int(m.group(1)), int(m.group(2))))
            elif line.startswith("AI_BRAIN_CONSTRUCT "):
                lv.build_start[int(kv(line)["p"])] += 1
            elif line.startswith("AI_CONSTRUCT_END "):
                d = kv(line)
                o = int(d["p"])
                lv.build_ends[o][d.get("why", "?")] += 1
                if d.get("why") == "built":
                    lv.build_done[o] += 1
            elif line.startswith("AI_ATTACK_PARTY "):
                d = kv(line)
                o = int(d["p"])
                lv.attack_party_all[o] += 1
                if int(d.get("gathered", "0")) > 0:
                    lv.attack_party[o] += 1
            elif line.startswith("AI_ATTACK_END "):
                lv.attack_end[int(kv(line)["p"])] += 1
            elif line.startswith("AI_SELF_CAST "):
                d = kv(line)
                lv.spells[int(d["p"])][d.get("spell", "?")] += 1
            elif line.startswith("AI_ATTACK_CAST "):
                m = re.match(r"AI_ATTACK_CAST p=(\d+) (\S+) .* ok=(\w+)", line)
                if m and m.group(3) == "true":
                    lv.spells[int(m.group(1))][m.group(2)] += 1
            elif line.startswith("AI_CAST_CONVERT "):
                lv.spells[int(kv(line)["p"])]["convert"] += 1
            elif line.startswith("AI_DO ") and " ATTACK(" in line:
                lv.attack_cmds[int(kv(line)["p"])] += 1
            elif line.startswith("AI_DO ") and "STATE_" in line:
                m = re.match(r"AI_DO p=(\d+) (STATE_\w+)\((.*)\)", line)
                if m:
                    lv.state_on[int(m.group(1))][m.group(2)] = m.group(3)
            elif line.startswith("AI_BUILD_VEHICLE "):
                d = kv(line.split(" avail=")[0])
                o = int(d["p"])
                if d.get("ret", "0") != "0":
                    lv.veh_ok[o] += 1
                m = re.search(r" veh=(\[[^\]]*\])", line)
                if m:
                    lv.veh_last[o] = m.group(1)
            elif line.startswith("GATHERER "):
                d = kv(line.split(" cmd=")[0])
                key = (int(d["owner"]), int(d["thing"]), d["cell"])
                t = int(d["tick"])
                e = lv.gatherers.get(key)
                if e is None:
                    lv.gatherers[key] = [t, t, line.split(" cmd=")[1][:90]]
                else:
                    e[1] = t
                if d["cell"] == "(40,45)" and lv.num == 2009:
                    lv.vault_gather += 1
            elif line.startswith("LODGER_CP_"):
                m = re.match(r"LODGER_CP_(\w+) .*owner=(\d+)", line)
                if m:
                    lv.lodger_cp[int(m.group(2))][m.group(1)] += 1
            elif line.startswith("HUT_IO "):
                m = re.search(r" (IN|OUT) owner=(\d+)", line)
                if m:
                    (lv.hut_io_in if m.group(1) == "IN" else lv.hut_io_out)[int(m.group(2))] += 1
            elif line.startswith("SLOW_AI "):
                m = re.match(r"SLOW_AI p=(\d+) (\d+)ms tick=(\d+)", line)
                if m:
                    lv.slow_ai.append((int(m.group(2)), int(m.group(1)), int(m.group(3)), line[:300]))
            elif line.startswith("TICK_PROF "):
                d = kv(line.split(" units=")[0])
                parts = re.findall(r"([\w.]+)=([\d.]+)", line.split(" units=")[1].split(" ", 1)[1]) \
                    if " units=" in line and " " in line.split(" units=")[1] else []
                tot = sum(float(v) for _, v in parts)
                if tot > lv.tick_prof_max[0]:
                    top = parts[0][0] if parts else ""
                    lv.tick_prof_max = (tot, int(d["tick"]), top)
            elif line.startswith("QUIT_TICK"):
                lv.reached_quit = True
            elif "SCRIPT ERROR" in line:
                lv.err_count += 1
                if len(lv.errors) < 6:
                    lv.errors.append(line[:300])
            elif line.startswith("COMBAT_WATCH") or line.startswith("FIGHT_AUDIT"):
                lv.fights[0] += 1


def load_err(path, lv):
    if not os.path.exists(path):
        return
    with open(path, errors="replace") as f:
        txt = f.read()
    n = txt.count("SCRIPT ERROR")
    lv.err_count = max(lv.err_count, n)
    if n and not lv.errors:
        lv.errors = [l[:300] for l in txt.splitlines() if "SCRIPT ERROR" in l][:6]


def plateau(series, turns_min):
    """Longest window with no new high above the window's start, under the limit."""
    keys = sorted(series)
    best = (0, None, None, None)
    for i, t0 in enumerate(keys):
        p0, lim0 = series[t0][0], series[t0][1]
        if p0 == 0 or p0 >= lim0:
            continue
        last_ok = t0
        for t in keys[i + 1:]:
            p, lim = series[t][0], series[t][1]
            if p > p0 or p >= lim:
                break
            last_ok = t
        if last_ok - t0 > best[0]:
            best = (last_ok - t0, t0, last_ok, p0)
    return best


def analyse(lv):
    """Return the anomaly list [(severity, text)]."""
    an = []
    name = "L%d" % lv.num
    if lv.err_count:
        an.append(("ERROR", "%s: %d SCRIPT ERROR line(s); first: %s" % (name, lv.err_count, lv.errors[0] if lv.errors else "")))
    if lv.reached_quit and lv.rc not in (0, None):
        # Godot aborts inside GDScript::clear() at teardown (a recursive_mutex
        # lock on a Callable dictionary), AFTER QUIT_TICK: the soak data is whole.
        an.append(("INFO", "%s: exit code %s after QUIT_TICK (engine teardown abort; the log is complete)" % (name, lv.rc)))
    elif lv.rc not in (0, None) or not lv.reached_quit:
        an.append(("ERROR", "%s: did not finish (rc=%s, reached QUIT_TICK=%s, last tick %d / turn %d, %ss)"
                   % (name, lv.rc, lv.reached_quit, lv.last_tick, lv.last_turn, lv.secs)))
    for o in sorted(lv.ais):
        tn = "%s(%d)" % (TRIBE.get(o, "?"), o)
        ser = lv.pop.get(o, {})
        if not ser or max(v[0] for v in ser.values()) == 0:
            continue
        dur, t0, t1, p0 = plateau(ser, PLATEAU_TURNS)
        if dur > PLATEAU_TURNS:
            lost = sum(n for t, n in lv.deaths[o].items() if t0 < t <= t1)
            an.append(("WARN", "%s %s: population flat or falling for %d turns (%d..%d) at %d, under the limit; %d died in the window%s (%s)"
                       % (name, tn, dur, t0, t1, p0, lost,
                          " - a war loss, not a growth stall" if lost >= max(10, p0 // 3) else "",
                          ", ".join("%d:%d/%d" % (t, ser[t][0], ser[t][1]) for t in sorted(ser) if t0 <= t <= t1))))
        st = lv.state_on.get(o, {})
        wants_build = st.get("STATE_CONSTRUCT_BUILDING") == "1022" or lv.build_start[o] > 0
        built = lv.build_done[o] + sum(max(0, n - lv.bldg_first.get(k, 0))
                                       for k, n in lv.bldg_last.items() if k.startswith("%d:" % o))
        if st.get("STATE_CONSTRUCT_BUILDING") == "1022" and built == 0 and lv.build_start[o] == 0:
            an.append(("WARN", "%s %s: script switches CONSTRUCT_BUILDING on but the tribe never starts or finishes a building (AI_BRAIN_CONSTRUCT 0)" % (name, tn)))
        elif lv.build_start[o] > 0 and built == 0:
            an.append(("WARN", "%s %s: %d construct task(s) started, none built" % (name, tn, lv.build_start[o])))
        ends = lv.build_ends.get(o, {})
        churn = sum(n for w, n in ends.items() if w != "built")
        if churn >= 20:
            an.append(("INFO", "%s %s: %d construct tasks ended without a building (%s) against %d built"
                       % (name, tn, churn, ", ".join("%s %d" % (w, n) for w, n in sorted(ends.items())), ends.get("built", 0))))
        if lv.attack_cmds[o] > 0 and lv.attack_party_all[o] == 0 and lv.attack_end[o] == 0:
            an.append(("WARN", "%s %s: the script issued ATTACK %d time(s); no attack party formed in %d turns (outcomes %s)"
                       % (name, tn, lv.attack_cmds[o], lv.last_turn, lv.attack_outcomes)))
    cl = defaultdict(list)
    for (o, sub, cell, tgt), fr in lv.real_stuck().items():
        if fr * TURN_PER_TICK >= STUCK_TURNS:
            cl[(o, cell)].append((sub, tgt, fr))
    for (o, cell), L in sorted(cl.items()):
        sev = "WARN" if len(L) >= 2 else "INFO"
        an.append((sev, "%s %s: %d walker(s) stuck >= %d turns at cell %s: %s" %
                   (name, TRIBE.get(o, o), len(L), STUCK_TURNS, cell,
                    "; ".join("sub%d -> %s for %d turns" % (s, t, int(f * TURN_PER_TICK)) for s, t, f in L[:4]))))
    gat = defaultdict(list)
    for (o, thing, cell), (a, b, cmd) in lv.gatherers.items():
        if (b - a) * TURN_PER_TICK >= STUCK_TURNS:
            gat[(o, cell)].append((thing, int((b - a) * TURN_PER_TICK), cmd))
    for (o, cell), L in sorted(gat.items()):
        sev = "WARN" if len(L) >= 2 else "INFO"
        an.append((sev, "%s %s: %d command-7 gatherer(s) parked at %s >= %d turns: %s" %
                   (name, TRIBE.get(o, o), len(L), cell, STUCK_TURNS,
                    "; ".join("thing %d for %d turns" % (t, d) for t, d, _ in L[:4]))))
    for (o, slot, ty, st), fr in sorted(lv.stuck_tasks.items(), key=lambda kv_: -kv_[1])[:3]:
        if fr * TURN_PER_TICK >= 4000:
            an.append(("INFO", "%s %s: task slot %d type %d sat in state %d for %d turns" %
                       (name, TRIBE.get(o, o), slot, ty, st, int(fr * TURN_PER_TICK))))
    if lv.slow_ai:
        w = max(lv.slow_ai)
        an.append(("WARN", "%s: %d SLOW_AI hit(s), worst %d ms: %s" % (name, len(lv.slow_ai), w[0], w[3])))
    if lv.tick_prof_max[0] > SLOW_TICK_MS:
        an.append(("WARN", "%s: a 100-tick mean of %.0f ms per tick at tick %d (top: %s)" % ((name,) + lv.tick_prof_max)))
    return an


def fmt_series(lv, o):
    out = []
    ser = lv.pop.get(o, {})
    for t in CHECK_TURNS:
        if t in ser:
            p, lim, occ, beds, _ = ser[t]
            out.append("%d/%d/%d" % (p, lim, occ))
        else:
            out.append("-")
    return out


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    d = argv[1]
    md = None
    if "--md" in argv:
        md = argv[argv.index("--md") + 1]
    times = {}
    tp = os.path.join(d, "times.tsv")
    if os.path.exists(tp):
        for l in open(tp):
            p = l.split()
            if len(p) == 3:
                times[int(p[0])] = (int(p[1]), int(p[2]))
    levels = sorted({int(m.group(1)) for f in os.listdir(d) for m in [re.match(r"L(\d+)\.(log|err)$", f)] if m} | set(times))
    out = []
    all_an = []
    done = {}
    out.append("| level | tribe | pop/limit/lodgers at turn 2k | 4k | 6k | 8k | 10k | 12k | built | started | attacks (parties/ended) | spells | vehicles built | stuck | SLOW_AI / worst tick ms |")
    out.append("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for num in levels:
        lv = Level(num)
        lv.rc, lv.secs = times.get(num, (None, None))
        lp = os.path.join(d, "L%d.log" % num)
        if os.path.exists(lp):
            parse_level(lp, lv)
        load_err(os.path.join(d, "L%d.err" % num), lv)
        an = analyse(lv)
        done[num] = lv
        all_an += an
        owners = sorted(o for o in lv.ais if lv.pop.get(o) and max(v[0] for v in lv.pop[o].values()) > 0)
        if not owners:
            out.append("| %d | (no AI tribe with people) | | | | | | | | | | | | | %s |" % (num, "DNF" if not lv.reached_quit else ""))
        for o in owners:
            built = lv.build_done[o]
            sp = ", ".join("%s %d" % (k, v) for k, v in sorted(lv.spells[o].items())) or "-"
            nstuck = sum(1 for (oo, *_), fr in lv.real_stuck().items() if oo == o and fr * TURN_PER_TICK >= STUCK_TURNS) \
                + sum(1 for (oo, *_), (a, b, _c) in lv.gatherers.items() if oo == o and (b - a) * TURN_PER_TICK >= STUCK_TURNS)
            veh = "%d %s" % (lv.veh_ok[o], lv.veh_last.get(o, "")) if o in lv.veh_last else "-"
            slow = "%d / %.0f" % (len(lv.slow_ai), lv.tick_prof_max[0])
            out.append("| %d | %s | %s | %d | %d | %d/%d | %s | %s | %d | %s |" % (
                num, TRIBE.get(o, o), " | ".join(fmt_series(lv, o)), built, lv.build_start[o],
                lv.attack_party[o], lv.attack_end[o], sp, veh, nstuck, slow))
        if lv.err_count or not lv.reached_quit:
            out.append("| %d | **%s** | | | | | | | | | | | | | |" % (
                num, ("%d script error(s)" % lv.err_count) if lv.err_count else "DNF"))
    out.append("")
    out.append("Cells are pop / population limit / lodgers (people inside dwellings). built = AI_CONSTRUCT_END why=built; started = AI_BRAIN_CONSTRUCT.")
    out.append("")
    out.append("## Run status")
    out.append("")
    out.append("| level | exit | wall s | reached QUIT_TICK | last turn |")
    out.append("|---|---|---|---|---|")
    for num in levels:
        rc, secs = times.get(num, (None, None))
        lp = os.path.join(d, "L%d.log" % num)
        reached = num in done and done[num].reached_quit
        out.append("| %d | %s | %s | %s | %d |" % (num, rc, secs, reached, done[num].last_turn if num in done else 0))
    out.append("")
    out.append("## Anomalies")
    out.append("")
    if not all_an:
        out.append("none")
    for sev, text in sorted(all_an, key=lambda a: {"ERROR": 0, "WARN": 1, "INFO": 2}[a[0]]):
        out.append("- **%s** %s" % (sev, text))
    text = "\n".join(out) + "\n"
    if md:
        with open(md, "w") as f:
            f.write(text)
    print(text)
    return 1 if any(s == "ERROR" for s, _ in all_an) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
