import os
import sys, subprocess, re
W = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))) + '/'
S = os.environ.get('FIGHT_TRACE_SCRATCH', '/tmp/fight_trace/')
abl = {
    'nocheerdiv': [('sim/PersonMover.gd', 'div = int(p.get("cheer7e", 0))', 'pass')],
    'norethink': [('sim/Combat.gd', 'people.idle.rethink_step(p, int(p["speed"]))', 'pass')],
    'noentry': [('sim/Idle.gd', 'p["dest"] = stand_dest(p)\n\tp["speed"] = sp\n\tp["opx"]',
                 'p["dest"] = Vector2i(int(p["px"]), int(p["py"]))\n\tp["speed"] = sp\n\tp["opx"]')],
    'norepick': [('sim/Combat.gd', '\tp["atk_who"] = t2\n\tp["atk_cl"] = {"close_fresh": was_fresh, "t70": APPROACH_TURNS, "goal": goal0}\n',
                  '\tp.erase("atk_who")\n')],
}
for name in sys.argv[1:]:
    baks = {}
    for f, a, b in abl.get(name, []):
        s = open(W + f).read()
        baks[f] = s
        assert a in s, (name, f)
        open(W + f, 'w').write(s.replace(a, b, 1))
    try:
        out = subprocess.run([S + 'fo.sh'], capture_output=True, text=True).stdout
    finally:
        for f, s in baks.items():
            open(W + f, 'w').write(s)
    print('==', name)
    for l in out.splitlines():
        if re.search('diverges|first divergence|SCRIPT ERR|failed', l):
            print(re.sub(r'\(recorded.*?\):', ':', l)[:150])
