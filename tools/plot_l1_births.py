#!/usr/bin/env python3
"""Plot an untouched level 1's population against game turn: the original
(retail 1.02 capture, birth turns read off the panel counter,
docs/engine/decodes/game_clock_audit.md section 10.2) against ours (the
HUT_BIRTH / HUT_UPGRADE / BUILD_COMPLETE lines of a tools/clock_scenario.sh
log, or of a headless --hut-log run). Each upgrade is drawn as TWO events,
like for like: the COMMIT (the old hut replaced by the new one's scaffold,
dotted) and the COMPLETION (the new model finished, which raises the
population limit; solid). game_clock_audit.md section 10.7.

    tools/plot_l1_births.py <clock_scenario_faithful.log> <out.png>
"""
import re
import sys

import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt

# game_clock_audit.md 10.2 / 10.3: birth turns and hut model changes.
ORIG_BIRTHS = [110.4, 113.4, 1326.1, 1537.1, 2278.3, 3213.4, 3619.2, 3929.3,
               4059.2, 4850.3, 5195.3, 5430.4, 5491.1]
# 10.7: read frame by frame off the capture. A1's commit is not visible (the
# Medium's new wing rises behind hut A from this camera).
ORIG_COMMITS = [(3409, 'B'), (4701, 'A'), (5019, 'B')]
ORIG_DONE = [(3143, 'A'), (3512, 'B'), (4781, 'A'), (5124, 'B')]
END = 7650


def ours(path):
    births, ups, done = [], [], []
    for line in open(path, errors='replace'):
        m = re.search(r'HUT_BIRTH id=\S+ owner=0 .* gt=(\d+)', line)
        if m:
            births.append(int(m.group(1)))
        m = re.search(r'HUT_UPGRADE id=\S+ at \((\d+),(\d+)\) .* gt=(\d+)', line)
        if m:
            ups.append((int(m.group(3)), 'A' if m.group(1) == '59' else 'B'))
        m = re.search(r'BUILD_COMPLETE plan=\S+ at \((\d+),(\d+)\) .* gt=(\d+)', line)
        if m:
            done.append((int(m.group(3)), 'A' if m.group(1) == '59' else 'B'))
    return births, ups, done


def steps(births):
    xs, ys, pop = [0], [6], 6
    for t in births:
        xs += [t, t]
        ys += [pop, pop + 1]
        pop += 1
    xs.append(END)
    ys.append(pop)
    return xs, ys


def main():
    births, ups, done = ours(sys.argv[1])
    fig, ax = plt.subplots(figsize=(9, 4.8), dpi=110)
    ox, oy = steps(ORIG_BIRTHS)
    wx, wy = steps(births)
    ax.plot(ox, oy, color='#1f5fa8', lw=2.2, label='original (retail 1.02)')
    ax.plot(wx, wy, color='#d0602a', lw=1.6, ls='--', label='ours (Faithful)')
    for evs, ls, tag in ((ORIG_COMMITS, ':', ' commit'), (ORIG_DONE, '-', ' done')):
        for t, h in evs:
            ax.axvline(t, color='#1f5fa8', lw=0.8, ls=ls, alpha=0.6)
            ax.text(t, 6.2, 'orig ' + h + tag, rotation=90, fontsize=6.5,
                    color='#1f5fa8', va='bottom', ha='right')
    for evs, ls, tag in ((ups, ':', ' commit'), (done, '-', ' done')):
        for t, h in evs:
            ax.axvline(t, color='#d0602a', lw=0.8, ls=ls, alpha=0.8)
            ax.text(t, 20.6, 'ours ' + h + tag, rotation=90, fontsize=6.5,
                    color='#d0602a', va='top', ha='left')
    ax.set_xlim(0, END)
    ax.set_ylim(5.5, 21)
    ax.set_xlabel('game turn')
    ax.set_ylabel('braves (panel count)')
    ax.set_title('Untouched level 1: population, hut upgrade commits (dotted) and completions (solid)\n(A = left hut, B = right hut)', fontsize=10)
    ax.grid(alpha=0.25)
    ax.legend(loc='upper left', fontsize=8)
    fig.tight_layout()
    fig.savefig(sys.argv[2])


if __name__ == '__main__':
    main()
