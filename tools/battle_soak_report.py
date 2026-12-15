#!/usr/bin/env python3
"""Rank the battle anomalies of a tools/battle_soak.sh run.

    tools/battle_soak_report.py DIR [--top N]

Reads DIR/L<n>.raw(.gz), writes DIR/report.md and DIR/report.json and prints
the report. Per level: battles (fights clustered in space and time), their
durations, deaths per side, and every anomaly. Anomalies are de-duplicated by
a CAUSE SIGNATURE (the detector plus the normalised reason, never the person
or the cell), then ranked by severity x frequency. Each distinct problem keeps
its first example with a repro command for a windowed run on the Mac.
docs/battle_soak.md explains every detector.
"""
import gzip
import json
import math
import os
import re
import sys
from collections import defaultdict

W = 128
BATTLE_GAP = 300        # ticks: a fight starting this long after a battle's last end opens a new one
BATTLE_R = 12           # cells: torus distance to the battle's last fight
MUSTER_WAIT_LIMIT = 0x708   # state 6's backstop (attack_states.md section 3), in game turns
MUSTER_SLOW = 3000      # turns from gather (3) to leaving the wait (6): reported, low severity

# Classes read against the engine and found FAITHFUL (docs/battle_soak.md):
# kept in the report for their rate, ranked below every suspect class.
FAITHFUL = {
    # a listener (state 0x17) runs no scan: Person.state_blocks_scan, decoded
    "idle_near_enemy why=gate(state=23": "listening to a preacher blocks the scan (decoded)",
    # attack sub-state 0 -> 2 -> 6 -> drop -> 0 while the target duels on a
    # footprint: every arm is oracle-held (c1_attack_sub0 / c1_attack_person);
    # only the cost is ours (the engine's route request is an ORDER here)
    "order_spam self-cell me=brave st=10 fight=False attack=false atk=true sub=0":
        "pick -> 6 -> drop loop while the target duels on a footprint (oracle-held arms)",
    # a held target who went into a building after the pick, duelled at the
    # door (mode 2): the engine makes the same duel (combat.md 31, oracle
    # c1_attack_indoor)
    "indoor": "a held target duelled after going indoors (decoded: the engine does too)",
}

# severity 1..5: 5 = the game is wrong for certain (error, impossible fight),
# 1 = a cost or a mechanism that also happens in the original, kept for its rate.
SEVERITY = {
    "script_error": 5, "ghost": 5, "same_owner": 5, "dup_unit": 4,
    "duel_stuck": 4, "order_spam": 4, "melee_far": 3, "duel_far": 3,
    "unseen": 3, "indoor": 1, "attack_frozen": 3, "muster_stuck": 3, "fight_open": 3,
    "idle_near_enemy": 2, "slow_ai": 2, "drift": 2, "facing": 1,
    "muster_slow": 1, "approach_timeout": 1, "cant_get_there": 1,
    "slow_turn": 1, "orphan": 2,
}

RE_TICK = re.compile(r"tick=(\d+)")
RE_CELL = re.compile(r"(?:sim|drawn)=\((\d+(?:\.\d+)?),(\d+(?:\.\d+)?)\)")


def torus_d(ax, ay, bx, by):
    dx = abs(ax - bx) % W
    dy = abs(ay - by) % W
    return max(min(dx, W - dx), min(dy, W - dy))


def open_log(d, lvl):
    for name in (f"L{lvl}.raw", f"L{lvl}.raw.gz"):
        p = os.path.join(d, name)
        if os.path.exists(p):
            return (gzip.open(p, "rt", errors="replace") if name.endswith(".gz")
                    else open(p, errors="replace"))
    return None


def norm_who(s):
    """'brave/t2/o0 st=23 sim=(..)' -> 'brave st=23' (no owner, no place)."""
    m = re.match(r"(\w+)/t\d+/o-?\d+ st=(-?\d+)", s or "")
    return f"{m.group(1)} st={m.group(2)}" if m else (s or "-")


def first_cell(line):
    m = RE_CELL.search(line)
    if m:
        return int(float(m.group(1))), int(float(m.group(2)))
    m = re.search(r"\((\d+),(\d+)\)", line)
    if m:
        return int(m.group(1)), int(m.group(2))
    return None


def watch_signature(kind, line):
    """The cause key for a COMBAT_WATCH / FIGHT_AUDIT line."""
    if kind == "idle_near_enemy":
        why = re.search(r"why=(.*?) me=", line)
        why = why.group(1) if why else "?"
        # keep the gate's state and command, drop the rest of the numbers
        why = re.sub(r"held=\d+ ", "", why)
        me = re.search(r" me=(\S+ st=\d+)", line)
        return f"idle_near_enemy why={why} me={norm_who(me.group(1)) if me else '?'}"
    if kind == "order_spam":
        me = re.search(r" me=(\S+ st=\d+)", line)
        self_n = int(re.search(r"self=(\d+)", line).group(1))
        fight = re.search(r"fight=(\d+)", line).group(1) != "0"
        att = re.search(r"attack=(\w+)", line).group(1)
        atk = re.search(r" atk=(\w+)", line)
        sub = re.search(r" sub=(\d+) a8=(0x[0-9a-f]+)", line)
        cmd = re.search(r" cmd=(-?\d+)/", line)
        extra = ""
        if atk:
            extra += f" atk={atk.group(1)}"
        if sub:
            extra += f" sub={sub.group(1)}"
        if cmd and cmd.group(1) != "-1":
            extra += f" cmd={cmd.group(1)}"
        return (f"order_spam {'self-cell' if self_n >= 10 else 'many'} "
                f"me={norm_who(me.group(1)) if me else '?'} fight={fight} attack={att}{extra}")
    if kind == "attack_frozen":
        me = re.search(r" me=(\S+ st=\d+)", line)
        tg = re.search(r"target=(\S+ st=\d+|\S+)", line)
        return (f"attack_frozen me={norm_who(me.group(1)) if me else '?'} "
                f"target={norm_who(tg.group(1)) if tg else '?'}")
    a = re.search(r" a=(\S+ st=-?\d+|-)", line)
    return f"{kind} a={norm_who(a.group(1)) if a else '?'}"


class Level:
    def __init__(self, lvl):
        self.lvl = lvl
        self.fights = {}          # id -> dict(start, end, kind, x, y, owners)
        self.deaths = defaultdict(lambda: defaultdict(int))   # owner -> cause -> n
        self.death_ev = []        # (tick, owner, x, y, cause)
        self.anoms = []           # dict(kind, sig, tick, cell, line)
        self.last_tick = 0
        self.endgame = "-"
        self.turn_of_tick = []    # (tick, game turn)
        self.prof_peak = (0.0, 0)
        self.slow_turns = 0
        self.last_clear = -1      # last tick FIGHT_AUDIT_SUM saw no live fight

    def tick_of_turn(self, turn):
        best = None
        for t, g in self.turn_of_tick:
            if g >= turn:
                return t if best is None else best[0] + (t - best[0]) * (turn - best[1]) / max(1, g - best[1])
            best = (t, g)
        return best[0] if best else 0


def parse(d, lvl):
    f = open_log(d, lvl)
    if f is None:
        return None
    L = Level(lvl)
    attack = {}               # (p, slot) -> dict(state, since_turn, gather_turn, cell)
    err_pending = None
    for line in f:
        line = line.rstrip("\n")
        if err_pending is not None:
            m = re.search(r"at: (.*)", line)
            if m:
                err_pending["sig"] += " @ " + m.group(1).strip()
                L.anoms.append(err_pending)
                err_pending = None
                continue
            L.anoms.append(err_pending)
            err_pending = None
        if line.startswith("SCRIPT ERROR") or line.startswith("Parse Error"):
            msg = re.sub(r"\d+", "N", line.split(":", 1)[-1].strip())[:160]
            err_pending = {"kind": "script_error", "sig": f"script_error {msg}",
                           "tick": L.last_tick, "cell": None, "line": line}
            continue
        head = line.split(" ", 1)[0]
        if head == "TURNS":
            m = re.match(r"TURNS tick=(\d+) game=(\d+)", line)
            if m:
                L.last_tick = int(m.group(1))
                L.turn_of_tick.append((int(m.group(1)), int(m.group(2))))
        elif head in ("COMBAT_DUEL", "COMBAT_MELEE"):
            m = re.match(r"COMBAT_\w+ id=(\d+) at \((\d+),(\d+)\) tick=(\d+)", line)
            if m:
                i = int(m.group(1))
                L.fights.setdefault(i, {"start": int(m.group(4)), "end": None,
                                        "kind": "duel" if head == "COMBAT_DUEL" else "melee",
                                        "x": int(m.group(2)), "y": int(m.group(3)), "owners": ""})
        elif head == "BATTLE_FIGHT_END":
            m = re.match(r"BATTLE_FIGHT_END kind=(\w+) id=(\d+) start=(\d+) end=(\d+) dur=(\d+) "
                         r"at=\((-?\d+),(-?\d+)\) owners=(\S*)", line)
            if m:
                i = int(m.group(2))
                fr = L.fights.setdefault(i, {"start": int(m.group(3)), "kind": m.group(1),
                                             "x": int(m.group(6)), "y": int(m.group(7))})
                fr["end"] = int(m.group(4))
                fr["owners"] = m.group(8)
                # a duel's mode and end reason (Main, since 2026-11-16: row 3)
                mm = re.search(r" mode=(\d+) why=(\S+)", line)
                if mm:
                    fr["mode"] = int(mm.group(1))
                    fr["why"] = mm.group(2)
        elif head == "PERSON_DEATH":
            m = re.match(r"PERSON_DEATH (\S+) owner=(-?\d+) cell=\((\d+),(\d+)\) killer=(-?\d+) "
                         r"cause=(\w+) .*tick=(\d+)", line)
            if m and int(m.group(2)) >= 0:
                o = int(m.group(2))
                L.deaths[o][m.group(6)] += 1
                L.death_ev.append((int(m.group(7)), o, int(m.group(3)), int(m.group(4)), m.group(6)))
        elif head in ("COMBAT_WATCH", "FIGHT_AUDIT"):
            parts = line.split(" ")
            if len(parts) < 2:
                continue
            kind = parts[1]
            m = RE_TICK.search(line)
            L.anoms.append({"kind": kind, "sig": watch_signature(kind, line),
                            "tick": int(m.group(1)) if m else L.last_tick,
                            "cell": first_cell(line), "line": line})
        elif head == "COMBAT_DROP":
            m = re.match(r"COMBAT_DROP (\S+) owner=(-?\d+) at \((\d+),(\d+)\) why=(\w+) tick=(\d+)", line)
            if m and m.group(5) in ("approach_timeout", "cant_get_there"):
                L.anoms.append({"kind": m.group(5), "sig": f"{m.group(5)} {m.group(1)}",
                                "tick": int(m.group(6)), "cell": (int(m.group(3)), int(m.group(4))),
                                "line": line})
        elif head == "SLOW_AI":
            m = re.match(r"SLOW_AI p=(\d+) (\d+)ms tick=(\d+)", line)
            if m:
                L.anoms.append({"kind": "slow_ai", "sig": "slow_ai", "tick": int(m.group(3)),
                                "cell": None, "line": line[:300], "ms": int(m.group(2))})
        elif head == "SLOW_TURN":
            m = re.match(r"SLOW_TURN ms=(\d+) tick=(\d+) people=(-?\d+) fights=(\d+)", line)
            if m:
                L.slow_turns += 1
                L.anoms.append({"kind": "slow_turn", "sig": "slow_turn",
                                "tick": int(m.group(2)), "cell": None, "line": line,
                                "ms": int(m.group(1))})
        elif head == "TICK_PROF":
            m = re.match(r"TICK_PROF tick=(\d+) units=\d+ (.*)", line)
            if m:
                tot = 0.0
                for kv in m.group(2).split(" "):
                    k, _, v = kv.partition("=")
                    if "." not in k and v:       # top-level subsystems only
                        try:
                            tot += float(v)
                        except ValueError:
                            pass
                if tot > L.prof_peak[0]:
                    L.prof_peak = (tot, int(m.group(1)))
        elif head == "ATTACK_TRACE":
            m = re.match(r"ATTACK_TRACE turn=(-?\d+) p=(\d+) slot=(\d+) ([T-]) (\d+)\([^)]*\)->(\d+)\(", line)
            if not m:
                continue
            turn, key = int(m.group(1)), (int(m.group(2)), int(m.group(3)))
            prev, st = int(m.group(5)), int(m.group(6))
            pm = re.search(r"party=\[\d+:s\d+/st\d+@\((\d+),(\d+)\)", line)
            a = attack.get(key)
            if a is None or (m.group(4) == "T" and prev in (0, 0x17)):
                a = attack[key] = {"gather": turn, "wait": None, "cell": None, "flag": False}
            if pm:
                a["cell"] = (int(pm.group(1)), int(pm.group(2)))
            if st == 6 and a["wait"] is None:
                a["wait"] = turn
            if st >= 7 and st != 0x17:
                a["left"] = turn
            in_muster = st in (3, 4, 5, 6) and "left" not in a
            if in_muster and not a["flag"]:
                if a["wait"] is not None and turn - a["wait"] > MUSTER_WAIT_LIMIT + 64:
                    a["flag"] = True
                    L.anoms.append({"kind": "muster_stuck", "sig": "muster_stuck (state 6 past 0x708 turns)",
                                    "tick": None, "turn": turn, "cell": a["cell"], "line": line[:400]})
                elif turn - a["gather"] > MUSTER_SLOW:
                    a["flag"] = True
                    L.anoms.append({"kind": "muster_slow", "sig": f"muster_slow (state {st})",
                                    "tick": None, "turn": turn, "cell": a["cell"], "line": line[:400]})
        elif head == "FIGHT_AUDIT_SUM":
            m = re.match(r"FIGHT_AUDIT_SUM tick=(\d+) fighters=\d+ \(draw_px \d+\) duels=(\d+) melees=(\d+)", line)
            if m and m.group(2) == "0" and m.group(3) == "0":
                L.last_clear = int(m.group(1))
        elif head == "ENDGAME":
            L.endgame = line.split(" ")[1] if len(line.split(" ")) > 1 else "?"
    if err_pending is not None:
        L.anoms.append(err_pending)
    f.close()
    for a in L.anoms:
        if a.get("tick") is None:
            a["tick"] = int(L.tick_of_turn(a.get("turn", 0)))
    # Fights still open at the end: one that had run 600+ ticks never resolved.
    for i, fr in L.fights.items():
        # A fight shorter than one watch sample (10 ticks) never gets an end
        # line; a later FIGHT_AUDIT_SUM with no live fight closes it.
        if fr.get("end") is None and fr["start"] < L.last_clear:
            fr["end"] = fr["start"]
        if fr.get("end") is None and L.last_tick - fr["start"] > 600:
            L.anoms.append({"kind": "fight_open", "sig": f"fight_open {fr['kind']}",
                            "tick": fr["start"], "cell": (fr["x"], fr["y"]),
                            "line": f"{fr['kind']} id={i} started {fr['start']} still open at {L.last_tick}"})
    return L


def battles(L):
    """Cluster fights into battles: same area, overlapping or close in time."""
    out = []
    for fr in sorted(L.fights.values(), key=lambda r: r["start"]):
        end = fr.get("end") or L.last_tick
        for b in reversed(out):
            if fr["start"] <= b["end"] + BATTLE_GAP and torus_d(fr["x"], fr["y"], b["x"], b["y"]) <= BATTLE_R:
                b["end"] = max(b["end"], end)
                b["n"] += 1
                b["x"], b["y"] = fr["x"], fr["y"]
                b["owners"] |= set(o for o in (fr.get("owners") or "").split(",") if o)
                break
        else:
            out.append({"start": fr["start"], "end": end, "n": 1, "x": fr["x"], "y": fr["y"],
                        "x0": fr["x"], "y0": fr["y"],
                        "owners": set(o for o in (fr.get("owners") or "").split(",") if o)})
    for b in out:
        b["deaths"] = defaultdict(int)
        for (t, o, x, y, c) in L.death_ev:
            if b["start"] - 20 <= t <= b["end"] + 60 and c == "hit" and \
                    torus_d(x, y, b["x0"], b["y0"]) <= BATTLE_R + 4:
                b["deaths"][o] += 1
    return out


def repro(game_args, lvl, tick, cell):
    args = game_args.replace("--campaign-level N", f"--campaign-level {lvl}")
    # the windowed repro needs only the sim flags + the watch, not the heavy traces
    args = re.sub(r" --(attack-trace|tick-prof|fight-audit)", "", args)
    args = re.sub(r" --census-every \d+", "", args)
    t = max(0, int(tick) - 20)
    fc = f" --focus-cell {cell[0]},{cell[1]}" if cell else ""
    return f"tools/screenshot.sh /tmp/bs_L{lvl}_{t}.png 40 {args} --ticks {t}{fc} --debug-hud"


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    d = sys.argv[1]
    top = 25
    if "--top" in sys.argv:
        top = int(sys.argv[sys.argv.index("--top") + 1])
    ga_path = os.path.join(d, "game_args")
    game_args = open(ga_path).read().strip() if os.path.exists(ga_path) else \
        "--campaign --campaign-level N --autoplay-player --no-flyby --no-start-cam --msg-auto-ok " \
        "--deterministic --quit-on-endgame --battle-log"
    summary = {}
    if os.path.exists(os.path.join(d, "summary.tsv")):
        for row in open(os.path.join(d, "summary.tsv")):
            p = row.split("\t")
            if len(p) >= 4:
                summary[int(p[0])] = {"rc": p[1], "wall": int(p[2]), "tick": int(p[3])}
    levels = []
    for lvl in range(1, 26):
        L = parse(d, lvl)
        if L is not None:
            levels.append(L)
    groups = {}
    per_level_rows = []
    for L in levels:
        bs = battles(L)
        durs = sorted(b["end"] - b["start"] for b in bs)
        dead = {o: sum(c.values()) for o, c in L.deaths.items()}
        hit = {o: c.get("hit", 0) for o, c in L.deaths.items()}
        kinds = defaultdict(int)
        for a in L.anoms:
            kinds[a["kind"]] += 1
            g = groups.setdefault(a["sig"], {"sig": a["sig"], "kind": a["kind"], "n": 0,
                                             "levels": defaultdict(int), "ex": None})
            g["n"] += 1
            g["levels"][L.lvl] += 1
            if g["ex"] is None or (g["ex"]["cell"] is None and a.get("cell")):
                g["ex"] = {"level": L.lvl, "tick": a["tick"], "cell": a.get("cell"), "line": a["line"][:400]}
        sm = summary.get(L.lvl, {})
        per_level_rows.append({
            "level": L.lvl, "last_tick": L.last_tick, "wall_s": sm.get("wall"),
            "endgame": L.endgame, "battles": len(bs), "fights": len(L.fights),
            "battle_dur_median": durs[len(durs) // 2] if durs else 0,
            "battle_dur_max": durs[-1] if durs else 0,
            "deaths": dict(sorted(dead.items())), "combat_deaths": dict(sorted(hit.items())),
            "anomalies": dict(sorted(kinds.items())),
            "mode2_duels": sum(1 for f in L.fights.values() if f.get("mode") == 2),
            "mode2_front_timeouts": sum(1 for f in L.fights.values()
                                        if str(f.get("why", "")).startswith("front_")),
            "prof_peak_ms": round(L.prof_peak[0], 1), "prof_peak_tick": L.prof_peak[1],
            "top_battles": [{"start": b["start"], "dur": b["end"] - b["start"], "fights": b["n"],
                             "cell": [b["x0"], b["y0"]], "sides": sorted(b["owners"]),
                             "deaths": dict(sorted(b["deaths"].items()))}
                            for b in sorted(bs, key=lambda b: -b["n"])[:5]],
        })
    ranked = sorted(groups.values(), key=lambda g: -(SEVERITY.get(g["kind"], 2)
                                                    * math.log2(1 + g["n"]) * (1 + 0.25 * len(g["levels"]))))
    for g in groups.values():
        g["faithful"] = next((why for k, why in FAITHFUL.items() if g["sig"].startswith(k)), "")
    ranked.sort(key=lambda g: 1 if g["faithful"] else 0)
    for g in ranked:
        g["severity"] = 0 if g["faithful"] else SEVERITY.get(g["kind"], 2)
        g["levels"] = dict(sorted(g["levels"].items()))
        ex = g["ex"]
        g["repro"] = repro(game_args, ex["level"], ex["tick"], ex["cell"])
    json.dump({"levels": per_level_rows, "problems": ranked}, open(os.path.join(d, "report.json"), "w"),
              indent=1, default=str)
    out = []
    wall = open(os.path.join(d, "wall_total_s")).read().strip() if os.path.exists(os.path.join(d, "wall_total_s")) else "?"
    out.append(f"# Battle soak report ({len(levels)} levels, total wall {wall} s)\n")
    out.append("## Per level\n")
    out.append("| lvl | last tick | wall s | end | battles | fights | mode-2 duels / front timeouts | battle dur med/max | combat deaths by tribe | all deaths by tribe | anomalies | peak ms/tick |")
    out.append("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for r in per_level_rows:
        an = " ".join(f"{k}:{v}" for k, v in r["anomalies"].items())
        out.append(f"| {r['level']} | {r['last_tick']} | {r['wall_s']} | {r['endgame']} | {r['battles']} | "
                   f"{r['fights']} | {r['mode2_duels']}/{r['mode2_front_timeouts']} | "
                   f"{r['battle_dur_median']}/{r['battle_dur_max']} | "
                   f"{' '.join(f'{k}:{v}' for k, v in r['combat_deaths'].items())} | "
                   f"{' '.join(f'{k}:{v}' for k, v in r['deaths'].items())} | {an} | "
                   f"{r['prof_peak_ms']}@{r['prof_peak_tick']} |")
    out.append("\n## Distinct problems, ranked (severity x log frequency x spread)\n")
    out.append("| # | sev | count | levels | signature | example (level, tick, cell) |")
    out.append("|---|---|---|---|---|---|")
    for i, g in enumerate(ranked[:top], 1):
        ex = g["ex"]
        lv = ",".join(str(k) for k in g["levels"])
        out.append(f"| {i} | {g['severity']} | {g['n']} | {lv} | `{g['sig']}` | "
                   f"L{ex['level']} t{ex['tick']} {tuple(ex['cell']) if ex['cell'] else '-'}"
                   + (f" (faithful: {g['faithful']})" if g['faithful'] else "") + " |")
    out.append("\n## Repro commands (windowed, on the Mac)\n")
    for i, g in enumerate(ranked[:top], 1):
        out.append(f"{i}. `{g['sig']}`\n   example: `{g['ex']['line'][:300]}`\n")
        out.append(f"   ```bash\n   {g['repro']}\n   ```")
    text = "\n".join(out) + "\n"
    open(os.path.join(d, "report.md"), "w").write(text)
    print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
