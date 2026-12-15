#!/usr/bin/env python3
"""Markdown table of a tools/campaign_autoplay.sh sweep.

    python3 tools/campaign_autoplay_table.py DIR [DIR ...]

Each DIR holds L<n>.raw (the Godot logs) and summary.tsv. Later DIRs win when a
level appears in several. Prints one row per level: outcome, sim tick of the
verdict (or the last census tick), the script slot 0 ran, and the census at the
start and at the end (people per tribe, p0's shaman).
"""
import re
import sys
from pathlib import Path


def pops(line):
    return {int(m.group(1)): int(m.group(2)) for m in re.finditer(r"p(\d):ppl=(\d+)", line)}


def sham0(line):
    m = re.search(r"p0:ppl=\d+,sham=(\d)", line)
    return int(m.group(1)) if m else -1


def main(dirs):
    raws = {}
    walls = {}
    for d in dirs:
        for f in Path(d).glob("L*.raw"):
            raws[int(f.stem[1:])] = f
        sm = Path(d) / "summary.tsv"
        if sm.exists():
            for ln in sm.read_text().splitlines():
                p = ln.split("\t")
                if len(p) >= 3:
                    walls[int(p[0])] = (int(p[1]), int(p[2]))
    print("| level | outcome | sim tick | script | start pop (p0 / enemies) | end pop (p0 / enemies) | p0 shaman at last census | wall s |")
    print("|---|---|---|---|---|---|---|---|")
    for L in range(1, 26):
        if L not in raws:
            print(f"| {L} | (not run) | | | | | | |")
            continue
        raw = raws[L].read_text(errors="replace")
        cen = [l for l in raw.splitlines() if l.startswith("AUTOPLAY_CENSUS")]
        scr = re.search(r"AUTOPLAY_PLAYER slot=0 script=(\d+)", raw)
        en = re.search(r"^ENDGAME (\w+) turn=(\d+) populations=\{(.*?)\}", raw, re.M)
        tick = re.search(r"tick=(\d+)", cen[-1]) if cen else None
        a = pops(cen[0]) if cen else {}
        b = pops(cen[-1]) if cen else {}
        if en:   # the verdict's own population line beats a census taken before it
            b = {int(k): int(v) for k, v in re.findall(r"(\d+): (\d+)", en.group(3))}
        fmt = lambda p: "%d / %s" % (p.get(0, 0), "+".join(str(v) for k, v in sorted(p.items()) if k and v)) if p else "-"
        rc, wall = walls.get(L, (-1, 0))
        if en:
            out, t = en.group(1), en.group(2)
        elif rc == 142:
            out, t = "NONE (wall cap)", tick.group(1) if tick else "-"
        else:
            out, t = "NONE (tick cap)", tick.group(1) if tick else "-"
        print(f"| {L} | {out} | {t} | {scr.group(1) if scr else '-'} | {fmt(a)} | {fmt(b)} | "
              f"{'alive' if cen and sham0(cen[-1]) == 1 else 'dead' if cen else '-'} | {wall} |")


if __name__ == "__main__":
    main(sys.argv[1:] or ["."])
