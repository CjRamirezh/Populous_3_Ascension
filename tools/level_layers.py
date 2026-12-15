#!/usr/bin/env python3
"""The level file's per-cell layers after the altitudes, and the names of the
level-object categories 6 and 7. Decoded 2026-10-20 — see
docs/formats/level-dat.md, "The layers at 0x8000..0x14000".

    tools/level_layers.py gamedata/levl2002.dat [...]

What the engine's only levl*.dat reader (D3DPopTB 0x484a40, popTB 0x40c480,
D3DPopTBUW 0x4997xx) does with the bytes, in file order:

  0x00000  0x8000  altitudes                   -> cell+4
  0x08000  0x4000  read into scratch, DISCARDED (overwritten by the next read)
  0x0c000  0x4000  read into scratch, DISCARDED
  0x10000  0x4000  one byte per cell; non-zero -> cell flag 0x4, the engine's
                   E2_ME_FLAGS_NO_ENTRY (0x484dbe: `or dword [ecx], 4`)

The two discarded chunks are, in every shipped level (66/66), byte-for-byte
copies of the file's first 0x4000 bytes — the top half of the altitude map,
twice. That is a stale save buffer, not data; nothing reads it.
"""
import sys

GRID = 128
STALE_A = 0x8000
STALE_B = 0xC000
NO_ENTRY_OFF = 0x10000
LAYER = 0x4000

# Thing categories (record +4), from the Multiverse Populous.dll enum
# registration (values read from `mov [ebp-0x10], imm` before each name push).
THING_TYPES = {1: "PERSON", 2: "BUILDING", 3: "CREATURE", 4: "VEHICLE",
               5: "SCENERY", 6: "GENERAL", 7: "EFFECT", 8: "SHOT", 9: "SHAPE",
               10: "INTERNAL", 11: "SPELL"}

# Record +3 when +4 == 6 (T_GENERAL).
GENERAL_MODELS = {1: "LIGHT", 2: "DISCOVERY", 3: "DEBUG_STATIC",
                  4: "DEBUG_FLYING", 5: "DEBUG_FLAG", 6: "TRIGGER",
                  7: "VEHICLE_CONSTRUCTION", 8: "MAPWHO_THING",
                  9: "BUILDING_ADD_ON", 10: "DISCOVERY_MARKER"}

# Record +3 when +4 == 7 (T_EFFECT): the EFFECT ID (thing +0x2b, the index of
# the create dispatcher 0x509c10's 93-entry table), NOT the model. Only the ids
# that occur in shipped levels are listed. 31 = FLATTEN is DECODED from the
# exe (the DLL registers it through a form the extractor did not resolve):
# spell 15's spell-table record (0x5a80d0 + 62*15, +0x28) lists effect 31 and
# the create dispatcher 0x509c10 sends 31 (0x509ec7) to the Flatten create
# 0x5126a0. Every other value was read off the registration code, and
# 15/17/23/24/30/58/61/88 agree with independent retail-exe decodes.
EFFECT_IDS = {5: "BURN_CELL_OBSTACLES", 15: "VOLCANO", 17: "LIGHTNING_BOLT",
              18: "SWAMP", 19: "ANGEL_OF_DEATH", 22: "FIRESTORM",
              23: "EROSION", 24: "LAND_BRIDGE", 26: "EARTHQUAKE",
              30: "LIGHTNING", 31: "FLATTEN", 34: "LAVA_FLOW",
              39: "EXPLOSION_2", 51: "REIN_ROCK_DEBRIS",
              56: "MUCH_SIMPLER_BLAST", 58: "CONVERSION_FLASH",
              60: "SPARKLE", 61: "SMALL_SPARKLE", 65: "SPLASH",
              71: "BIG_SPARKLE", 75: "BLDG_SMOKE_2_PARTIAL",
              79: "FIRESTORM_SMOKE", 81: "REVEAL_FOG_AREA", 82: "SHIELD",
              83: "BOAT_HUT_REPAIR", 85: "SWAMP_MIST", 87: "BLOODLUST",
              88: "TELEPORT", 89: "ATLANTIS_SET", 90: "ATLANTIS_INVOKE",
              91: "STATUE_TO_AOD", 92: "FILL_ONE_SHOTS"}


def stale_layers_are_altitude_copies(blob):
    """True when 0x8000..0x10000 is two copies of blob[0:0x4000]."""
    head = blob[0:LAYER]
    return blob[STALE_A:STALE_A + LAYER] == head and blob[STALE_B:STALE_B + LAYER] == head


def no_entry_cells(blob):
    """[(x, y)] of cells the loader marks E2_ME_FLAGS_NO_ENTRY (0x4).

    Row-major like the altitudes: byte i is cell (i % 128, i // 128)."""
    layer = blob[NO_ENTRY_OFF:NO_ENTRY_OFF + LAYER]
    return [(i % GRID, i // GRID) for i, v in enumerate(layer) if v]


def effect_point(rec):
    """A T_EFFECT record's (+10, +14) u16 pair, which the loader stores at
    thing +0x57/+0x59 (0x485da0). For LAND_BRIDGE it is the far end of the
    bridge, for LIGHTNING_BOLT the foot; both in world units (512 per cell)."""
    return (rec[10] | rec[11] << 8, rec[14] | rec[15] << 8)


# --- Which T_EFFECT records run at level load (decoded 2026-10-20) ----------
#
# The loader creates every record (0x4ed8a0, create dispatcher 0x509c10 runs
# for type 7), then post-load (0x48506f -> FUN_004edf50) takes EVERY thing a
# TRIGGER (6/6) names in its ten slot refs (+16..+35) off the map and into
# state 0 — a dormant TEMPLATE. A template effect only acts when the trigger
# fires and clones it (0x4fbb57 create + 0x4fbb67 FUN_004ede10 copy, which
# keeps the clone's own state byte +0x2c but takes the template's +0x57/+0x59);
# every other effect is LIVE from the first turn. See docs/formats/level-dat.md
# "Pre-placed effects".
#
# Loader skips (0x484f0e..0x484ffa): 7/0x53 BOAT_HUT_REPAIR, and any record
# whose owner, read signed, is >= the header's player count (+0x58); owner is
# forced to 0 for 7/0x51 REVEAL_FOG_AREA first.

def trigger_refs(slots):
    """{slot} of every load slot named by a TRIGGER's ten refs.
    `slots` is dump_objects.object_slots(blob) as a dict {slot: record}."""
    refs = set()
    for r in slots.values():
        if r[4] == 6 and r[3] == 6:
            for i in range(10):
                v = r[16 + 2 * i] | r[17 + 2 * i] << 8
                if v:
                    refs.add(v)
    return refs


def effect_load_class(slot, rec, refs, players):
    """'skip' | 'template' | 'live' for a T_EFFECT record at level load."""
    eid, own = rec[3], rec[5]
    if eid == 0x53:
        return "skip"
    if eid == 0x51:
        own = 0
    if (own - 256 if own >= 128 else own) >= players:
        return "skip"
    return "template" if slot in refs else "live"


def main(argv):
    for p in argv:
        b = open(p, "rb").read()
        cells = no_entry_cells(b)
        print("%s stale-copy=%s no_entry=%d" % (p, stale_layers_are_altitude_copies(b), len(cells)))


if __name__ == "__main__":
    main(sys.argv[1:])
