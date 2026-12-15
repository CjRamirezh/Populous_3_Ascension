#!/usr/bin/env python3
"""Decode `levels/OBJECTIV.DAT` + `levels/LEVLSPC2.DAT` — the campaign's
objective table and the per-level rows that reference it.

    tools/decode_objectives.py <extracted-game-dir> [-o gamedata/objectives.json]
    tools/decode_objectives.py <extracted-game-dir> --verify

`OBJECTIV.DAT` is a flat array of 48 x 16-byte objective definitions:
byte +0 is the objective TYPE (1..8, 0 = unused slot) and the three little-endian
int32s at +4/+8/+12 are its parameters. `LEVLSPC2.DAT` holds one 24-byte row per
campaign level; three 4-byte slots in that row each name an objective by index
and say what completing it grants.

Both files are shipped once and are byte-identical in the base game and in the
Undiscovered Worlds expansion, so there is no second corpus to validate against.
The decode rests on the engine instead: the evaluator is `check_objective` at
0x4E5030 in D3DPopTB.exe, an eight-way jump table on the type byte, reading its
parameters at exactly `OBJECTIV.DAT + 16*index + 4/8/12`. Full evidence, per
field confidence and the dead ends: docs/formats/objectives.md.

Stdlib only. See CLAUDE.md — no numpy, no PIL on this machine.
"""
import argparse
import json
import os
import struct
import sys

OBJECTIV_NAME = "objectiv.dat"
LEVLSPC2_NAME = "levlspc2.dat"

OBJ_STRIDE = 16
OBJ_COUNT = 48                 # 768 bytes / 16, exactly the shipped file size

# LEVLSPC2.DAT: 24-byte rows. The engine indexes them as
#   base + 0x40 + 24*level0   (level0 = campaign level number - 1)
# and reads three dwords there; the level number itself sits 12 bytes further
# on, which is what fixes the row start at 0x38.
LSPC_ROW_BASE = 0x38
LSPC_ROW_STRIDE = 24
LSPC_SLOTS_OFF = 8             # three 4-byte slots
LSPC_LEVEL_OFF = 20            # uint32, 1-based campaign level number
LSPC_ROWS = 30

# Tribe index -> colour. Script token order (symbols.json 1118..1121).
TRIBES = ["blue", "red", "yellow", "green"]

# M_PERSON model ids. 1/2/7 are pinned by the level files themselves (model 1 is
# always owner 255 and abundant = Wildman, model 2 is the 6 starting units per
# tribe = Brave, model 7 is exactly one per tribe = Shaman). 3/4/5/6 follow the
# engine's own ordering and are NOT independently confirmed here.
PERSON = {
    1: "wildman", 2: "brave", 3: "preacher", 4: "spy",
    5: "warrior", 6: "firewarrior", 7: "shaman", 8: "angel",
}

# Reward masks. The runtime copy of the level header lives at 0x96070A; the
# objective code ORs a bit into it. Bit b of the 32-bit spell field is M_SPELL
# id b, and bit b of the building field is M_BUILDING id b — the same numbering
# sim/LevelHeader.gd already uses for the .hdr masks.
SPELL = {
    1: "burn", 2: "blast", 3: "lightning", 4: "tornado", 5: "swarm",
    6: "invisibility", 7: "hypnotism", 8: "firestorm", 9: "ghost_army",
    10: "erosion", 11: "swamp", 12: "land_bridge", 13: "angel_of_death",
    14: "earthquake", 15: "flatten", 16: "volcano", 17: "convert",
    18: "armageddon", 19: "shield", 20: "bloodlust", 21: "teleport",
}
BUILDING = {
    1: "small_hut", 2: "medium_hut", 3: "large_hut", 4: "drum_tower",
    5: "temple", 6: "spy_train", 7: "warrior_train", 8: "firewarrior_train",
    9: "reconversion", 10: "wall_piece", 11: "gate", 12: "curr_oe_slot",
    13: "boat_hut", 14: "boat_hut_2", 15: "airship_hut", 16: "airship_hut_2",
}

TYPE_NAMES = {
    0: "unused",
    1: "tribe_eliminated",
    2: "all_enemies_eliminated",
    3: "enemy_counter_total",
    4: "gather_at_point",
    5: "all_enemies_eliminated_and_flag_clear",
    6: "own_population",
    7: "all_enemies_eliminated_once",
    8: "own_unit_count",
}

REWARD_KINDS = {0: None, 1: "spell", 2: "building", 3: "header_word_0x34"}


# --- file location ----------------------------------------------------------


def _find(game_dir, name):
    """Locate a levels/ file case-insensitively; the CD ships them uppercase."""
    for sub in ("levels", "Levels", "LEVELS", ""):
        d = os.path.join(game_dir, sub) if sub else game_dir
        if not os.path.isdir(d):
            continue
        for entry in os.listdir(d):
            if entry.lower() == name:
                return os.path.join(d, entry)
    return None


# --- objectiv.dat -----------------------------------------------------------


def parse_objectives(blob):
    """Return the 48 raw objective records as dicts.

    Records with type 0 are unused: the engine does `dec eax; cmp eax,7; ja
    fail`, an UNSIGNED compare, so type 0 underflows to 0xFFFFFFFF and can never
    be satisfied. They are kept in the list so indices stay file-true.
    """
    if len(blob) != OBJ_STRIDE * OBJ_COUNT:
        raise ValueError("objectiv.dat: expected %d bytes, got %d"
                         % (OBJ_STRIDE * OBJ_COUNT, len(blob)))
    out = []
    for i in range(OBJ_COUNT):
        t, p1, p2, p3 = struct.unpack_from("<4i", blob, i * OBJ_STRIDE)
        out.append({
            "index": i,
            "type": t,
            "type_name": TYPE_NAMES.get(t, "unknown_%d" % t),
            "p1": p1, "p2": p2, "p3": p3,
            "describe": describe_objective(t, p1, p2, p3),
        })
    return out


def describe_objective(t, p1, p2, p3):
    if t == 0:
        return "(empty slot — never satisfied)"
    if t == 1:
        tribe = p1 - 1
        name = TRIBES[tribe] if 0 <= tribe < len(TRIBES) else "?"
        return "tribe %d (%s) has been wiped out (population == 0)" % (tribe, name)
    if t == 2:
        return "every enemy tribe has been wiped out"
    if t == 5:
        return "every enemy tribe wiped out AND engine counter 0x89bc76 == 0"
    if t == 7:
        return "every enemy tribe wiped out AND objective-state bit 3 clear"
    if t == 3:
        return "enemy per-tribe counters sum to >= %d" % p1
    if t == 6:
        return "your population is >= %d" % p1
    if t == 8:
        who = PERSON.get(p1, "model %d" % p1)
        return "you have >= %d %s" % (p2, who)
    if t == 4:
        x, y = (p1 & 0xFF) / 2.0, ((p1 >> 8) & 0xFF) / 2.0
        where = "anywhere" if p3 >= 128 else "within %d cells of (%g, %g)" % (p3, x, y)
        return ("units worth >= %d (weighted) %s, at least one of them model 4"
                % (p2, where))
    return "unknown type %d" % t


# --- levlspc2.dat -----------------------------------------------------------


def parse_levels(blob):
    """Return one entry per campaign level row of LEVLSPC2.DAT."""
    out = []
    for i in range(LSPC_ROWS):
        off = LSPC_ROW_BASE + i * LSPC_ROW_STRIDE
        if off + LSPC_ROW_STRIDE > len(blob):
            break
        level = struct.unpack_from("<I", blob, off + LSPC_LEVEL_OFF)[0]
        slots = []
        for k in range(3):
            idx, kind, bit, spare = blob[off + LSPC_SLOTS_OFF + 4 * k:
                                         off + LSPC_SLOTS_OFF + 4 * k + 4]
            if kind == 0:
                continue           # the engine skips a slot whose byte +1 is 0
            slots.append({
                "objective": idx,
                "reward_kind": REWARD_KINDS.get(kind, "unknown_%d" % kind),
                "reward_bit": bit,
                "reward_name": (SPELL.get(bit) if kind == 1 else
                                BUILDING.get(bit) if kind == 2 else None),
                "spare": spare,
            })
        out.append({
            "level": level,
            "head": blob[off:off + LSPC_SLOTS_OFF].hex(),
            "slots": slots,
        })
    return out


def decode(game_dir):
    op = _find(game_dir, OBJECTIV_NAME)
    lp = _find(game_dir, LEVLSPC2_NAME)
    if op is None or lp is None:
        raise SystemExit("ERROR: %s / %s not found under %s/levels"
                         % (OBJECTIV_NAME, LEVLSPC2_NAME, game_dir))
    ob = open(op, "rb").read()
    lb = open(lp, "rb").read()
    return {
        "format": "populous-tb-objectives",
        "objectiv_bytes": len(ob),
        "levlspc2_bytes": len(lb),
        "objectives": parse_objectives(ob),
        "levels": parse_levels(lb),
        # The NEW-GAME seed: 0x426B60 zeroes the 4,984-byte campaign block at
        # 0x89A3A9 and copies these two dwords into its first two — the spell
        # mask and the permanent building mask a campaign starts with.
        "campaign_start": {
            "spells": struct.unpack_from("<I", lb, 0x00)[0],
            "buildings": struct.unpack_from("<I", lb, 0x04)[0],
        },
    }


# --- verification -----------------------------------------------------------


def _owner_set(path):
    """Tribe ids that own at least one object record in a level .dat."""
    d = open(path, "rb").read()
    end = len(d)
    while end > 0 and d[end - 1] == 0:
        end -= 1
    owners = set()
    off = 0x14000 + 64
    while off + 55 <= end:
        rec = d[off:off + 55]
        if any(rec):
            owners.add(rec[5])
        off += 55
    return owners


def verify(game_dir, data):
    """The two checks that carry this decode. Both are predictions that neither
    OBJECTIV.DAT nor LEVLSPC2.DAT states anywhere.

    1. Every tribe named by a type-1 objective must actually be present in that
       level's object records.
    2. Whatever a level's objective grants must be OFF in that level's own .hdr
       mask (granting it would otherwise be a no-op) and ON in the NEXT level's
       header, because campaign unlocks persist.
    """
    lv = _find(game_dir, "levl2001.dat")
    if lv is None:
        raise SystemExit("ERROR: no campaign levels found under %s" % game_dir)
    ldir = os.path.dirname(lv)

    def lev(n, ext):
        for entry in os.listdir(ldir):
            if entry.lower() == "levl%04d.%s" % (2000 + n, ext):
                return os.path.join(ldir, entry)
        return None

    objs = data["objectives"]
    named_hits = named_tot = 0
    chance = 1.0
    off_now = on_next = grant_tot = next_tot = 0
    lines = []
    for row in data["levels"]:
        n = row["level"]
        dat, hdr = lev(n, "dat"), lev(n, "hdr")
        if dat is None or hdr is None:
            continue
        enemies = {t for t in _owner_set(dat) if 1 <= t <= 3}
        h = open(hdr, "rb").read()
        nh = lev(n + 1, "hdr")
        h2 = open(nh, "rb").read() if nh else None
        for slot in row["slots"]:
            o = objs[slot["objective"]]
            if o["type"] == 1:
                named_tot += 1
                hit = (o["p1"] - 1) in enemies
                named_hits += hit
                chance *= len(enemies) / 3.0
            kind, bit = slot["reward_kind"], slot["reward_bit"]
            field = {"spell": 0, "building": 4, "header_word_0x34": 0x34}.get(kind)
            if field is None:
                continue
            width = 2 if field == 0x34 else 4
            cur = struct.unpack_from("<H" if width == 2 else "<I", h, field)[0]
            grant_tot += 1
            off_now += ((cur >> bit) & 1) == 0
            if h2 is not None:
                nxt = struct.unpack_from("<H" if width == 2 else "<I", h2, field)[0]
                next_tot += 1
                on_next += ((nxt >> bit) & 1) == 1
            lines.append("  L%-2d obj%-2d %-8s %-18s own=%d next=%s"
                         % (n, slot["objective"], kind,
                            slot["reward_name"] or "bit %d" % bit,
                            (cur >> bit) & 1,
                            ((nxt >> bit) & 1) if h2 is not None else "-"))
    print("\n".join(lines))
    print()
    print("type-1 objectives naming a tribe that is present : %d/%d"
          % (named_hits, named_tot))
    print("  joint chance of that under a uniform tribe pick: %.3g" % chance)
    print("grant is OFF in the level's own header           : %d/%d"
          % (off_now, grant_tot))
    print("grant is ON in the next level's header           : %d/%d"
          % (on_next, next_tot))
    return named_hits == named_tot


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("game", help="extracted game directory (contains levels/)")
    ap.add_argument("-o", "--out", help="write JSON here")
    ap.add_argument("--verify", action="store_true",
                    help="cross-check against the campaign level files")
    args = ap.parse_args(argv)

    data = decode(args.game)
    if args.verify:
        ok = verify(args.game, data)
        return 0 if ok else 1

    if args.out:
        os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
        with open(args.out, "w") as f:
            json.dump(data, f, indent=1)
        live = sum(1 for o in data["objectives"] if o["type"])
        used = sorted({s["objective"] for r in data["levels"] for s in r["slots"]})
        print("%s: %d objective records (%d non-empty, %d referenced: %s), "
              "%d level rows" % (args.out, len(data["objectives"]), live,
                                 len(used), used, len(data["levels"])))
    else:
        json.dump(data, sys.stdout, indent=1)
        print()
    return 0


if __name__ == "__main__":
    sys.exit(main())
