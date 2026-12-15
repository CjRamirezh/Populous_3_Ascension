#!/usr/bin/env python3
"""Write the four tribal shamans' state-to-clip tables,
ascension_data/units/shaman_<tribe>_clips.json (OURS, docs/ascension/units.md
"The tribal shamans"). The four are one table with a different "owners" filter,
so one script keeps them in step. Same rules as brave_clips.json.

  python3 tools/make_shaman_clip_tables.py
"""
import json, os

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ascension_data", "units")
TRIBES = ["blue", "red", "yellow", "green"]          # owner 0..3
# Measured, not carried over from the cine shaman (docs/ascension/units.md "Size"): each
# shaman beside a brave on a clean level at the default view with
#   --unit-model-side --unit-model-measure   (UNIT_SIZE_UPRIGHT medians), the scale then
# set so her model/sprite height ratio equals the brave's in the same run (1.09: the
# brave's 1.16 is held there). The committed tables carry these values; this
# generator has since drifted from them in other fields, so patch screen_match there. Her headdress and staff differ per tribe, so the
# factor does too. Measured at 0.85 with the staff fix baked: 0.906 / 0.937 / 0.913 / 0.974.
SCREEN_MATCH = [1.02, 0.99, 1.01, 0.95]

# base VSTART bank -> (clip, engine anim, timing). Each is four consecutive banks,
# base + tribe (SpriteIds.tribe_bank; D3DPopTB.exe 0x450ea4).
STATES = [
    (53, "stand", "S_ANIM_SHAMEN_STAND", {"cycles": 10}),
    (57, "slash", "S_ANIM_SHAMEN_PUNCH", {"cycles": 1}),
    (61, "fly", "S_ANIM_SHAMEN_FLY", {"cycles": 4}),
    (65, "cast", "S_ANIM_SHAMEN_LEVITATE / S_ANIM_FSHAMEN_CAST",
     {"warp": [[0, 0], [0.164, 0.319], [0.927, 0.511], [1, 1]]}),
    (69, "slash", "S_ANIM_FSHAMEN_KICK", {"cycles": 1}),
    (73, "knocked", "S_ANIM_FSHAMEN_ROLL", {}),
    (77, "walk", "S_ANIM_SHAMEN_RUN", {"cycles": 1}),
    (85, "die", "S_ANIM_FSHAMEN_FALL", {}),
    (93, "pray", "S_ANIM_SHAMEN_PRAY", {"phase": 0.0}),
    # OURS, no engine bank: the Ascension Sacrifice spell's stages (Main.SAC_STAGE_BANKS).
    # 201+tribe plays the Mixamo charge and holds its last pose through the float;
    # 205+tribe the two-handed area cast. The sprite falls back to 93 / 65.
    (201, "sac_charge", "SACRIFICE_CHARGE (ours)", {}),
    (205, "sac_cast", "SACRIFICE_CAST (ours)", {}),
    # 209+tribe: the Ascension Shockwave spell's cast (lift, then the staff slam).
    (209, "shock_cast", "SHOCKWAVE_CAST (ours)", {}),
]

DOC = ("Ascension 3D %s SHAMAN (her Meshy model holding her tribe's staff): which baked clip "
       "(shaman_%s.json) plays for which engine animation. OURS (docs/ascension/units.md 'The tribal "
       "shamans'); written by tools/make_shaman_clip_tables.py. Same rules as brave_clips.json. The "
       "shaman's art is per tribe, four consecutive VSTART banks base + tribe (SpriteIds.tribe_bank; "
       "D3DPopTB.exe 0x450ea4), so every state lists all four; 'owners' makes this renderer draw only "
       "this tribe's shaman (0 blue, 1 red, 2 yellow, 3 green). A bank not listed is drawn with the "
       "sprite. 'heading' names the unit key her facing is read from first: pface, the +0x26 drawn "
       "angle Main keeps for her (walk, cast, rite, fight).")


def table(owner):
    t = TRIBES[owner]
    banks = {}
    for base, clip, anim, extra in STATES:
        for k in range(4):
            e = {"clip": clip, "anim": anim}
            e.update(extra)
            banks[str(base + k)] = e
    return {
        "_doc": DOC % (t, t),
        "unit": "shaman_" + t,
        "subtypes": [7],
        "kinds": ["shaman"],
        "owners": [owner],
        "heading": "pface",
        "screen_match": SCREEN_MATCH[owner],
        "upright_banks": [53, 54, 55, 56, 77, 78, 79, 80],
        "banks": banks,
        "overrides": [
            {"_doc": "drowning (Person.STATE_SINK) - whatever bank the sprite holds", "state": 2,
             "clip": "drown", "cycles": 4}],
        "sprite_fallback": {
            "_doc": "shaman banks left on the sprite (no clip yet): stuck, electrocuted; and LAY 44 / RISE 45, "
                    "which only her soul plays (UnitModels.forget hands the sprite over at death)",
            "banks": [81, 82, 83, 84, 98, 44, 45],
            "anims": ["STUCK", "ELECTRIC", "LAY", "RISE"]},
    }


if __name__ == "__main__":
    for o, t in enumerate(TRIBES):
        p = os.path.join(OUT, "shaman_%s_clips.json" % t)
        with open(p, "w") as f:
            json.dump(table(o), f, indent=1)
            f.write("\n")
        print("wrote", os.path.normpath(p))
