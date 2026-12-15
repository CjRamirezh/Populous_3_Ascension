#!/usr/bin/env python3
"""Compare the game clock of the original against ours, event by event.

    python3 -I tools/clock_compare.py --ours-log run.log [--orig orig.csv] [--fps 60]
    python3 -I tools/clock_compare.py --ours-log run.log --write-csv ours.csv
    python3 -I tools/clock_compare.py --detect-video capture.mp4 [--threshold 0.25]

Docs: docs/engine/decodes/clock_probe_scenario.md (how to record the original).

OURS comes from `CLOCK_EVENT <kind> wall_ms=.. game_turn=.. ...` lines in the
log of tools/clock_scenario.sh. Game turns are exact there.

THE ORIGINAL cannot print a turn number, only be filmed. Its CSV is hand-filled
(or taken from --detect-video candidates), one event per row:

    event,frame            e.g.  birth,1893      (a frame number of the capture)
    event,seconds=12.35    or a time in seconds instead of a frame

Event names are the ones the scenario logs: level_start (the first frame in
which the game runs, i.e. the first frame you can see people moving), birth,
msg_open (the box is fully drawn), msg_ok (the frame after you click OK),
walk_depart (the frame you click), walk_arrive (the first frame she stands
still), blast_cast (the frame you click), blast_recharged (the first frame the
spell tile is lit again). Extra rows `pause_start,<frame>` / `pause_end,<frame>`
mark any other time the game was stopped (the pause menu). The time between
msg_open and msg_ok is always treated as paused: the game turn freezes behind a
message box.

THE IDEA. The same events take the same number of game turns in both games, so
the original's turn rate is   (ours' game turns for an interval) divided by
(the original's UNPAUSED seconds for that interval)   and should be 12.048
(= 1000 / 83) at game speed 0. A ratio of 1.00 against 12.048 means the clocks
agree; 1.25 would mean the original runs a quarter faster than ours.
"""
import argparse
import csv
import re
import subprocess
import sys

RATE = 1000.0 / 83.0  # input and game turns a second at game speed 0, 12.048

EVENT_RE = re.compile(r"CLOCK_EVENT (\w+) wall_ms=(-?\d+) game_turn=(\d+) input_turn=(\d+) drawn_frames=(\d+)\s*(.*)")


def read_ours(path):
    ev = []
    with open(path, errors="replace") as f:
        for line in f:
            m = EVENT_RE.search(line)
            if m:
                kind = m.group(1)
                if kind == "birth" and "owner=0" not in m.group(6):
                    kind = "birth_other"      # only the player's own births are visible in the original
                ev.append({"kind": kind, "wall_ms": int(m.group(2)), "turn": int(m.group(3)),
                           "input": int(m.group(4)), "frames": int(m.group(5)), "extra": m.group(6).strip()})
    return ev


def read_orig(path, fps):
    ev = []
    pauses = []
    open_p = None
    with open(path, newline="") as f:
        for row in csv.reader(f):
            if not row or row[0].strip().startswith("#") or row[0].strip() == "event":
                continue
            kind = row[0].strip()
            v = row[1].strip()
            sec = float(v.split("=", 1)[1]) if v.startswith("seconds=") else float(v) / fps
            if kind == "pause_start":
                open_p = sec
            elif kind == "pause_end" and open_p is not None:
                pauses.append((open_p, sec))
                open_p = None
            else:
                ev.append({"kind": kind, "sec": sec})
    return ev, pauses


def unpaused(sec, t0, pauses):
    """Seconds from t0 to sec with every paused span removed."""
    total = sec - t0
    for a, b in pauses:
        lo, hi = max(a, t0), min(b, sec)
        if hi > lo:
            total -= hi - lo
    return total


def nth(events, kind, n):
    k = [e for e in events if e["kind"] == kind]
    return k[n] if n < len(k) else None


def write_csv(ours, path):
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["event", "seconds", "game_turn", "input_turn", "extra"])
        for e in ours:
            w.writerow([e["kind"], "%.3f" % (e["wall_ms"] / 1000.0), e["turn"], e["input"], e["extra"]])


def table(ours, orig, pauses):
    # ours' pauses: the opening box (msg_open .. msg_ok) freezes game turns
    # but not wall time, so ours' unpaused seconds = turns / RATE only if the
    # clock is right; we compare turns directly instead.
    rows = []
    start = nth(orig, "level_start", 0)
    t0 = start["sec"] if start else 0.0
    box = []
    mo, mk = nth(orig, "msg_open", 0), nth(orig, "msg_ok", 0)
    if mo and mk:
        box.append((mo["sec"], mk["sec"]))
    allp = pauses + box
    # absolute events: game turn since level start (ours) vs unpaused seconds
    for kind in ("birth", "msg_open"):
        n = 0
        while True:
            o, g = nth(ours, kind, n), nth(orig, kind, n)
            if o is None or g is None:
                break
            s = unpaused(g["sec"], t0, allp)
            if s > 0 and o["turn"] > 0:
                rows.append(("%s #%d" % (kind, n + 1), o["turn"], s, o["turn"] / s))
            n += 1
    # intervals
    for a, b, label in (("walk_depart", "walk_arrive", "walk leg"), ("blast_cast", "blast_recharged", "blast recharge")):
        n = 0
        while True:
            oa, ob = nth(ours, a, n), nth(ours, b, n)
            ga, gb = nth(orig, a, n), nth(orig, b, n)
            if None in (oa, ob, ga, gb):
                break
            s = unpaused(gb["sec"], ga["sec"], allp)
            dt = ob["turn"] - oa["turn"]
            if s > 0 and dt > 0:
                rows.append(("%s %d" % (label, n + 1), dt, s, dt / s))
            n += 1
    return rows


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--ours-log")
    ap.add_argument("--orig", help="CSV of the original's events (see above)")
    ap.add_argument("--fps", type=float, default=60.0, help="frame rate of the capture (default 60)")
    ap.add_argument("--write-csv", help="write our events as a CSV")
    ap.add_argument("--detect-video", help="list big screen changes (box appearing / vanishing) in a capture")
    ap.add_argument("--threshold", type=float, default=0.25, help="ffmpeg scene score for --detect-video")
    a = ap.parse_args()

    if a.detect_video:
        detect_video(a.detect_video, a.threshold)
        return
    if not a.ours_log:
        ap.error("--ours-log is required")
    ours = read_ours(a.ours_log)
    if not ours:
        sys.exit("no CLOCK_EVENT lines in %s" % a.ours_log)
    if a.write_csv:
        write_csv(ours, a.write_csv)
    print("OURS (%s): %d events" % (a.ours_log, len(ours)))
    kinds = {}
    for e in ours:
        kinds.setdefault(e["kind"], []).append(e)
    for k, v in kinds.items():
        print("  %-16s x%d  first: turn %d at %.1f s" % (k, len(v), v[0]["turn"], v[0]["wall_ms"] / 1000.0))
    births = kinds.get("birth", [])
    if len(births) > 1:
        gaps = [births[i + 1]["turn"] - births[i]["turn"] for i in range(len(births) - 1)]
        print("  birth gaps (game turns): %s" % gaps)
    if not a.orig:
        return
    orig, pauses = read_orig(a.orig, a.fps)
    rows = table(ours, orig, pauses)
    if not rows:
        sys.exit("no event of the original matched ours; check the event names")
    print("\n%-18s %12s %14s %14s %8s" % ("event", "ours turns", "orig unpaused s", "orig turns/s", "ratio"))
    by_kind = {}
    for name, turns, sec, rate in rows:
        print("%-18s %12d %14.2f %14.3f %8.3f" % (name, turns, sec, rate, rate / RATE))
        by_kind.setdefault(re.sub(r" ?#?\d+$", "", name), []).append((turns, sec))
    print("\nper event type (turns summed / seconds summed), against %.3f turns/s:" % RATE)
    for k, v in by_kind.items():
        t = sum(x[0] for x in v)
        s = sum(x[1] for x in v)
        print("  %-16s %8.3f turns/s   ratio %.3f   (n=%d)" % (k, t / s, t / s / RATE, len(v)))


def detect_video(path, thr):
    """Candidate event times: frames where the picture changes a lot. A message
    box opening or closing, the flyby ending and the results screen all do."""
    cmd = ["ffmpeg", "-hide_banner", "-nostats", "-i", path, "-vf",
           "select='gt(scene,%g)',showinfo" % thr, "-an", "-f", "null", "-"]
    p = subprocess.run(cmd, capture_output=True, text=True)
    n = 0
    print("big scene changes in %s (score > %g):" % (path, thr))
    for line in p.stderr.splitlines():
        m = re.search(r"n:\s*(\d+).*pts_time:([\d.]+)", line)
        if m:
            n += 1
            print("  t=%8.3f s   (selected frame #%s)" % (float(m.group(2)), m.group(1)))
    if n == 0:
        print("  none; lower --threshold")
    print("Read the exact frame by scrubbing to these times; then fill the CSV.")


if __name__ == "__main__":
    main()
