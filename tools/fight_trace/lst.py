import os
import sys
# usage: lst.py lo hi [lo hi ...]  (hex)
L = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))) + '/oldgamefiles/d3d_listing.txt'
rngs = [(int(sys.argv[i], 16), int(sys.argv[i + 1], 16)) for i in range(1, len(sys.argv), 2)]
for line in open(L):
    t = line.rstrip('\n').split('\t', 1)
    if len(t) < 2: continue
    try: a = int(t[1].split(':', 1)[0], 16)
    except ValueError: continue
    for lo, hi in rngs:
        if lo <= a <= hi:
            print(t[1]); break
