#!/usr/bin/env python3
"""Pin the thing -> model decode (tools/convert_model_ids.py,
docs/formats/models.md "Which model a thing draws").

Runs on the committed gamedata/models/model_ids.json — no oldgamefiles/.

Two kinds of check:
  1. anchors that were established OUTSIDE this decode (the playtester's identifications,
     the morph table, the Vault's SetBuildingShape trace), which the
     byte-identity remap must reproduce;
  2. the predictions the tables never state: every id an engine table
     references resolves, in world 2, to a mesh with geometry — except a short
     list of cut features and one non-model draw class — and the remap is a
     FUNCTION (one world-0 twin per id) for every shipped world.
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PATH = os.path.join(ROOT, "gamedata", "models", "model_ids.json")

_ran = [0]
_fails = []


def check(cond, msg):
    _ran[0] += 1
    if not cond:
        _fails.append(msg)
        print("  FAIL:", msg)


def main():
    if not os.path.exists(PATH):
        print("SKIP: %s missing — run tools/convert_model_ids.py" % PATH)
        return 0
    d = json.load(open(PATH))
    rm = d["world_remap"]
    w2 = rm["2"]

    def w0(world, eid):
        return rm[str(world)].get(str(eid))

    # --- 1. anchors from outside this decode ---------------------------
    check(w0(2, 0) == 7, "engine 0 (Eagle, creature 4) is world-0 obj007, the bird the playtester named")
    check([w0(2, i) for i in (8, 9, 10, 11)] == [1, 2, 3, 4], "engine 8-11 = obelisk obj001-004")
    check(w0(2, 45) == 82 and w0(2, 46) == 83 and w0(2, 47) == 84, "stone head 45/46/47 = obj082-084")
    check(w0(2, 30) == 30, "RS pillar 30 = obj030 (the talon)")
    check(w0(2, 79) == 117 and w0(2, 82) == 120, "drum tower family 79-82 = obj117-120")
    check(w0(2, 107) == 145 and w0(2, 142) == 180, "dwellings 107-142 = obj145-180")
    check([w0(2, i) for i in (152, 153, 154, 155)] == [190, 191, 192, 193], "Vault 152-155 = obj190-193")
    check(w0(2, 143) == 181 and w0(2, 144) == 182, "boat/balloon 143/144 = obj181/182")
    check(w0(2, 62) == 100 and w0(2, 69) == 107, "AoD morph bases 62/69 = obj100/107")
    # --- the places where "+38" is WRONG -------------------------------
    check(w0(2, 156) == 94, "Prison (building 19, shape 156) = obj094, not obj194")
    check(w0(2, 5) == 12 and w0(2, 7) == 0, "scenery Fire model 5 = obj012, guard-post model 7 = obj000")
    check(w0(2, 51) == 90 and w0(2, 52) == 89 and w0(2, 53) == 91, "hut dressing 51/52/53 = obj090/089/091 (51/52 swapped)")
    check(w0(2, 39) == 75 and w0(2, 44) == 80, "sub/top level scenery 39/44 = obj075/080")
    check([w0(2, i) for i in (13, 14, 15, 16, 17, 18)] == [13, 14, 15, 13, 14, 15],
          "world 2 fruit trees 16-18 are byte-identical to 13-15")
    check([w0(6, i) for i in (13, 14, 15)] == [69, 70, 71], "world 6's trees are obj069-071")
    check([w0(3, i) for i in (13, 14, 15)] == [60, 61, 62], "world 3's trees are obj060-062")
    check(d["world0_unreachable"] == [16, 17, 18, 81], "only obj016-018 and obj081 are dev-only")

    # --- 2. predictions the tables never state -------------------------
    for w in ("2", "3", "4", "5", "6", "7"):
        bad = [k for k, v in rm[w].items() if not isinstance(v, int)]
        check(not bad, "world %s: every mesh has exactly one world-0 twin (%s)" % (w, bad))
    refs = set()
    for b in d["buildings"]:
        if b["dwelling"]:
            for base in b["dwelling_variant_bases"]:
                for t in range(4):
                    refs.add(base + b["dwelling_size"] + 3 * t)
        elif b["per_tribe"]:
            refs.update(b["shape"] + t for t in range(4))
        else:
            refs.add(b["shape"])
    refs.update(s["model"] for s in d["scenery"] if s["model"] is not None)
    refs.update(v["model"] for v in d["vehicles"])
    refs.update(x["model"] for x in d["hut_dressing"])
    refs.update(s["model"] for s in d["literal_sites"])
    empty = sorted(r for r in refs if str(r) not in w2)
    # 6 Gate, 12 Wall/Island, 26 Portal: cut features; 24: draw class 0xc,
    # which draws one FACS face and never reads a model.
    check(empty == [6, 12, 24, 26], "the only empty ids the tables name are cut features + debris: %s" % empty)
    dw = [b for b in d["buildings"] if b["dwelling"]]
    check([b["dwelling_size"] for b in dw] == [0, 1, 2], "dwelling sizes 0/1/2")
    check(dw[0]["dwelling_variant_bases"] == [107, 119, 131], "dwelling variant bases 107/119/131")
    check(all(d["draw_class"][str(dt)] in (3, 4, 15) for dt in (2, 4, 5, 10, 28, 36, 49)),
          "model draw types reach a model drawer")
    sc = {s["subtype"]: s for s in d["scenery"]}
    check(sc[18]["model"] == 44 and sc[19]["model"] == 39 and "model_from" in sc[18],
          "top/sub level scenery take the model from the level record")
    check(sc[7]["model"] is None and sc[8]["model"] is None and sc[11]["model"] is None
          and sc[13]["model"] is None, "plants, wood pile and rock are SPRITES")
    check(d["names"]["building"]["17"] == "Guard Post" and d["names"]["scenery"]["12"] == "Reincarnation Pillar",
          "engine debug names")
    check(194 in d["tribe_tiles"] and 226 in d["tribe_tiles"], "talon tile 194 and family tile 226 shift by owner")

    print("%d checks, %d failed" % (_ran[0], len(_fails)))
    return 1 if _fails else 0


if __name__ == "__main__":
    sys.exit(main())
