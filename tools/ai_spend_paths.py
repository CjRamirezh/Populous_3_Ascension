#!/usr/bin/env python3
"""Which mana-spending paths each shipped computer-player script can reach.

    python3 tools/ai_spend_paths.py [level ...]       # campaign levels, default all

A computer player's mana leaves its pool by exactly these routes (docs/engine/
decodes/ai_mana_use.md): SHAMAN_GET_WILDS' Convert, `DO ATTACK` parties whose
three spell slots name a spell, `DO SPELL_ATTACK`, the shaman's own spells
(`SET_SPELL_ENTRY` rows and the `TARGET_BLUE_*` flags), STATE_SPELL_DEFENCE and
the engine's sea Blast (no script statement). Reads gamedata/ai/cpscrNNN.dat.txt
(the disassembly) and the level header's script numbers from the converted
levl20NN.hdr (byte +0x58 count, +0x59.. numbers).
"""
import re
import sys
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
AI = os.path.join(ROOT, "gamedata", "ai")


SPELLS = {"INT_" + n for n in (
    "BLAST CONVERT SWARM INVISIBILITY SHIELD LAND_BRIDGE LIGHTNING HYPNOTISM TORNADO SWAMP "
    "FLATTEN EARTHQUAKE EROSION FIRESTORM ANGEL_OF_DEATH VOLCANO").split()}


def scripts_for(level):
    hdr = open(os.path.join(ROOT, "gamedata", "levl20%02d.hdr" % level), "rb").read()
    n = hdr[0x58]
    return [hdr[0x59 + k] for k in range(max(0, min(3, n - 1)))]


def stats(num):
    p = os.path.join(AI, "cpscr%03d.dat.txt" % num)
    if not os.path.exists(p):
        return None
    t = open(p).read()
    att = [ln.split() for ln in t.splitlines() if ln.strip().startswith("DO ATTACK ")]
    named = sum(1 for a in att if any(x in SPELLS for x in a))
    return {
        "entry": t.count("SET_SPELL_ENTRY"),
        "spell_attack": len(re.findall(r"DO SPELL_ATTACK", t)),
        "defence": len(re.findall(r"STATE_SPELL_DEFENCE \d+ \d+ ON", t)),
        "attack": len(att),
        "attack_spell": named,
        "target_flags": len(re.findall(r"TARGET_BLUE", t)),
        "wilds": 1 if "STATE_SHAMAN_GET_WILDS ON" in t else 0,
    }


def main():
    levels = [int(a) for a in sys.argv[1:]] or list(range(1, 26))
    print("| level | scripts | SET_SPELL_ENTRY | SPELL_ATTACK | STATE_SPELL_DEFENCE | ATTACK (with a named spell) | TARGET_BLUE_* | GET_WILDS |")
    print("|---|---|---|---|---|---|---|---|")
    for L in levels:
        ss = scripts_for(L)
        cells = []
        for k in ("entry", "spell_attack", "defence", "attack_spell", "target_flags", "wilds"):
            cells.append("/".join(str(stats(s)[k]) if stats(s) else "-" for s in ss))
        atk = "/".join("%d (%d)" % (stats(s)["attack"], stats(s)["attack_spell"]) if stats(s) else "-" for s in ss)
        print("| %d | %s | %s | %s | %s | %s | %s | %s |" % (
            L, "/".join("%03d" % s for s in ss), cells[0], cells[1], cells[2], atk, cells[4], cells[5]))


if __name__ == "__main__":
    main()
