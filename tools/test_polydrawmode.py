#!/usr/bin/env python3
"""Tests for the PolyDrawMode splits in convert_models.py — 0x03, 0x04, 0x01.

    tools/test_polydrawmode.py

Runs with no arguments and touches nothing in oldgamefiles/: it reads
gamedata/models/, which IS committed, and skips cleanly when that is absent.

WHAT IS BEING TESTED. The claim (docs/formats/models.md, "The span table")
is that FACS +7 does not merely pick a rasteriser, it picks the LIGHTING:

  mode 6/7   span 0x97fac8, body 0x97fbe1   MOV AL,[EAX+0x957078]  FADE[shade][t]
  mode 0x20  span 0x981478, body 0x981586   MOV AL,[EAX+0x867598]  ALPHA[t][dst]
  mode 0x03  span 0x97f038, body 0x97f131   MOV AL,[texture] / MOV [EDI],AL
  mode 0x04  span 0x9820a8, body 0x98227e   ... plus OR AL,AL / JE at 0x982294
  mode 0x01  span 0x97dec3, body 0x97e013   MOV [EDI],BL — no texture at all

— so a mode-3 face is drawn at exactly its palette colour: no ambient, no
N.L term, and no distance haze. The Vault of Knowledge's brazier is five such
faces on tile 190, a cream -> gold -> orange -> red gradient, and shading them
like stone (about 0.5x at a normal camera distance) is what made the playtester report
"the brazier on the vault is now visible, but missing the flame".

The exe decode is the proof; these checks are what stops it regressing:

  * the SPLIT reached the shipped OBJ, under its own material, in the visible
    shell rather than a hidden `_attach` group (the mistake that cost the fire
    panels a fortnight — see test_anibl.py);
  * every fullbright face is TEXTURED. The census over all nine worlds' FACS
    found zero mode-3 faces without a tile, and the OBJ can falsify that: a
    face with no `vt` reference would mean the converter is sending a
    tile-less face down a path whose whole point is "draw this texel raw";
  * and the check the OBJ never states — that exactly five of `obj190`'s
    seventeen fullbright faces have all four UVs inside TILE 190's atlas cell.
    Nothing in the file says which tile a face landed on once the UVs are
    baked into atlas space; recovering the brazier from the geometry alone
    means the material split, the tile index and the atlas bake all agree.

MODE 0x04 (`pop_keyed`) is the same raw texel plus `OR AL,AL / JE 0x9823f0`,
i.e. palette index 0 skips the store. The dangerous half of wiring it is that
the keyed tiles are SHARED with ordinary faces — 30 of obj187's solid faces sit
on tile 159 beside its 4 keyed ones — so the checks below pin the thing that
makes that safe: the alpha punch is per-TILE but the discard is per-MATERIAL.
Tile 159's atlas cell must contain transparent texels AND obj187 must still
have 30 faces on `pop_textured` inside that same cell, while tile 167 (used by
obj187's other 17 faces and by no keyed face) must contain none.

MODE 0x01 (`pop_fill_<index>`) fetches no texel at all; its colour is
FADE[shade][FACS +2], so +2 is a PALETTE index and the face has no UVs. The
cross-file check is that the same 25 faces show the same {9: 17, 175: 2,
239: 6} split in seven separately written .obj files.
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import popdata  # noqa: E402
MODELS = os.path.join(os.path.dirname(HERE), "gamedata", "models")

MAT_LIT = "pop_fullbright"
MAT_KEYED = "pop_keyed"
MAT_FILL = "pop_fill_"
# tools/convert_models.py / render/ModelLoader.gd: the baked atlas is a uniform
# 8 x 32 grid of cells (a 32x32 block plus its 1px wrapped gutter), so cell
# geometry needs no pixel sizes.
TEX_COLS = 8
TEX_ROWS = 32
BRAZIER_TILE = 190

# From the FACS census over worlds 0-7 (docs/formats/models.md). obj190-193 are
# the four Vault poses; the rest are the Angel of Death's base, a boat hut and
# its stages, and one glowing ring.
EXPECTED = {
    "obj100": 13, "obj107": 13,
    "obj121": 13, "obj122": 13, "obj123": 13, "obj124": 13,
    "obj181": 3,
    "obj190": 17, "obj191": 17, "obj192": 17, "obj193": 17,
}

# PolyDrawMode 0x04, world 0: the four boat houses (2 faces each on tile 134, a
# reed screen keyed along its slits) and the totem pole with its two morph
# frames (4 faces each on tile 159, the feathered headdress keyed against sky).
EXPECTED_KEYED = {
    "obj121": 2, "obj122": 2, "obj123": 2, "obj124": 2,
    "obj187": 4, "obj188": 4, "obj189": 4,
}
KEYED_TILES = {"obj121": 134, "obj187": 159}
# obj187's other tile: 17 solid faces, no keyed face anywhere in any world.
# It is the control for "the punch is driven by the face, not by the tile".
CONTROL_TILE = 167

# PolyDrawMode 0x01, world 0: the bird. FACS +2 is a palette index here, so
# these are colours, not tiles — pal0-0 (90,52,10) brown, (47,51,47) grey,
# (251,215,95) cream: a brown body, grey feet, a cream beak.
FILL_HIST = {9: 17, 175: 2, 239: 6}
# ...and the same mesh ships as obj000 in worlds 1-6 and obj007 again in 8.
FILL_GROUPS = {"0-0": "obj007", "0-1": "obj000", "0-2": "obj000",
               "0-3": "obj000", "0-4": "obj000", "0-5": "obj000",
               "0-6": "obj000", "0-8": "obj007"}
# The bird's remaining faces are ordinary shaded geometry, all on one tile.
BIRD_TEX_TILE = 191
BIRD_TEX_FACES = 22

passed = 0
failed = 0


def check(cond, msg):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("  FAIL: %s" % msg)


def eq(a, b, msg):
    check(a == b, "%s (got %r, expected %r)" % (msg, a, b))


def parse_obj(path):
    """-> (uvs, {group: {material: [face, ...]}}), face = [(v, vt), ...].

    `usemtl` state persists until the next `usemtl` line, exactly as OBJ
    specifies and as render/ModelLoader.gd reads it.
    """
    uvs = []
    groups = {}
    group = None
    mat = ""
    for line in open(path):
        if line.startswith("vt "):
            p = line.split()
            uvs.append((float(p[1]), float(p[2])))
        elif line.startswith(("o ", "g ")):
            group = line.split()[1]
        elif line.startswith("usemtl "):
            mat = line.split()[1]
        elif line.startswith("f ") and group:
            face = []
            for tok in line.split()[1:]:
                bits = tok.split("/")
                vt = int(bits[1]) if len(bits) > 1 and bits[1] else 0
                face.append((int(bits[0]), vt))
            groups.setdefault(group, {}).setdefault(mat, []).append(face)
    return uvs, groups


def tile_cell(tile):
    """The atlas UV box of one tile, in OBJ `vt` space (BOTTOM-left origin, so
    v is flipped against the top-left row index the atlas is built with)."""
    col, row = tile % TEX_COLS, tile // TEX_COLS
    u0, u1 = col / TEX_COLS, (col + 1) / TEX_COLS
    v1, v0 = 1.0 - row / TEX_ROWS, 1.0 - (row + 1) / TEX_ROWS
    return u0, u1, v0, v1


def test_split_reached_the_obj():
    print("\n[the fullbright split reached the shipped OBJ]")
    path = os.path.join(MODELS, "models0-0.obj")
    if not os.path.exists(path):
        print("  SKIP: no gamedata/models/models0-0.obj")
        return None
    uvs, groups = parse_obj(path)
    counts = {g: len(m[MAT_LIT]) for g, m in groups.items() if MAT_LIT in m}
    eq(counts, EXPECTED, "exactly the eleven objects with PolyDrawMode 0x03 "
                         "faces, with the counts the FACS census gives")
    check(not any(g.endswith("_attach") for g in counts),
          "no fullbright face is left in a hidden _attach group")
    total = sum(counts.values())
    eq(total, 149, "149 fullbright faces in world 0")

    # Every one of them is textured. A mode-3 face with no tile would be a
    # contradiction: the span's whole content is a texture fetch.
    untextured = 0
    for g, mats in groups.items():
        for face in mats.get(MAT_LIT, []):
            if any(vt == 0 for _v, vt in face):
                untextured += 1
    eq(untextured, 0, "every fullbright face carries atlas UVs")
    return uvs, groups


def test_the_brazier_is_five_faces_on_tile_190(parsed):
    print("\n[the Vault's brazier — five fullbright faces on tile 190]")
    if parsed is None:
        print("  SKIP: no gamedata/models/models0-0.obj")
        return
    uvs, groups = parsed
    u0, u1, v0, v1 = tile_cell(BRAZIER_TILE)
    eps = 1e-6
    for name in ("obj190", "obj191", "obj192", "obj193"):
        faces = groups.get(name, {}).get(MAT_LIT, [])
        on_tile = 0
        quads = 0
        for face in faces:
            if len(face) == 4:
                quads += 1
            pts = [uvs[vt - 1] for _v, vt in face]
            if all(u0 - eps <= u <= u1 + eps and v0 - eps <= v <= v1 + eps
                   for u, v in pts):
                on_tile += 1
        eq(on_tile, 5,
           "%s: five fullbright faces land in tile 190's atlas cell — the "
           "bowl floor and its four inner walls" % name)
        eq(quads, len(faces),
           "%s: every fullbright face is a quad" % name)

    # ...and the brazier faces are NOT reachable from the shaded material: if
    # any tile-190 face were still `pop_textured`, half the bowl would be lit
    # one way and half the other, which is exactly what a partial migration
    # looks like.
    stray = 0
    for mat, faces in groups.get("obj190", {}).items():
        if mat == MAT_LIT:
            continue
        for face in faces:
            pts = [uvs[vt - 1] for _v, vt in face if vt]
            if pts and all(u0 - eps <= u <= u1 + eps and v0 - eps <= v <= v1 + eps
                           for u, v in pts):
                stray += 1
    eq(stray, 0, "no tile-190 face is left on a shaded material")


def faces_in_cell(uvs, faces, tile):
    """How many of `faces` have EVERY baked UV inside `tile`'s atlas cell."""
    u0, u1, v0, v1 = tile_cell(tile)
    eps = 1e-6
    n = 0
    for face in faces:
        pts = [uvs[vt - 1] for _v, vt in face if vt]
        if len(pts) == len(face) and all(
                u0 - eps <= u <= u1 + eps and v0 - eps <= v <= v1 + eps
                for u, v in pts):
            n += 1
    return n


def cell_alpha_zero(tile):
    """Transparent texels inside one tile's atlas cell, or None if no atlas."""
    path = os.path.join(MODELS, "texpage-0.png")
    if not os.path.exists(path):
        return None
    w, h, rgba = popdata.read_png(path)
    cw, ch = w // TEX_COLS, h // TEX_ROWS
    col, row = tile % TEX_COLS, tile // TEX_COLS
    n = 0
    for y in range(row * ch, (row + 1) * ch):
        base = y * w
        for x in range(col * cw, (col + 1) * cw):
            if rgba[(base + x) * 4 + 3] == 0:
                n += 1
    return n


def test_keyed_split_reached_the_obj(parsed):
    print("\n[PolyDrawMode 0x04 — the colour-keyed split]")
    if parsed is None:
        print("  SKIP: no gamedata/models/models0-0.obj")
        return
    uvs, groups = parsed
    counts = {g: len(m[MAT_KEYED]) for g, m in groups.items() if MAT_KEYED in m}
    eq(counts, EXPECTED_KEYED,
       "exactly the seven objects with PolyDrawMode 0x04 faces, with the "
       "counts the FACS census gives")
    check(not any(g.endswith("_attach") for g in counts),
          "no keyed face is left in a hidden _attach group")
    eq(sum(counts.values()), 20, "20 keyed faces in world 0")

    untextured = 0
    for g, mats in groups.items():
        for face in mats.get(MAT_KEYED, []):
            if any(vt == 0 for _v, vt in face):
                untextured += 1
    eq(untextured, 0, "every keyed face carries atlas UVs — the span's whole "
                      "content is a texture fetch")

    # The check the OBJ never states: recover each object's keyed TILE from the
    # baked UVs alone. Nothing in the file records it once the UVs are in atlas
    # space, so agreement means the material split, the tile index and the
    # atlas bake are all reading the same face.
    for name, tile in sorted(KEYED_TILES.items()):
        faces = groups.get(name, {}).get(MAT_KEYED, [])
        eq(faces_in_cell(uvs, faces, tile), len(faces),
           "%s: every keyed face lands in tile %d's atlas cell"
           % (name, tile))


def test_the_key_is_per_material_not_per_tile(parsed):
    print("\n[the keyed tiles are SHARED — the punch must not reach solid faces]")
    if parsed is None:
        print("  SKIP: no gamedata/models/models0-0.obj")
        return
    uvs, groups = parsed
    keyed_alpha = cell_alpha_zero(KEYED_TILES["obj187"])
    if keyed_alpha is None:
        print("  SKIP: no gamedata/models/texpage-0.png")
        return
    check(keyed_alpha > 0,
          "tile %d's atlas cell has transparent texels (%d)"
          % (KEYED_TILES["obj187"], keyed_alpha))
    eq(cell_alpha_zero(CONTROL_TILE), 0,
       "control: tile %d, used by 17 of obj187's solid faces and by no keyed "
       "face in any world, has NO transparent texel" % CONTROL_TILE)

    # ...and the trap itself: obj187's ordinary faces sit on the punched tile
    # too. They stay solid only because `pop_textured` never tests alpha, so a
    # regression that keyed by TILE instead of by FACE would show up here as
    # these faces having moved onto the keyed material.
    #
    # Mode 0x07 is keyed too (shaded + key: popTB.exe span 0x982e68 skips index
    # 0 at 0x98306c, D3D pushes key bit 0x02), so of the 30 shaded faces on
    # tile 159 the 28 mode-6 ones stay on the solid material and the 2 mode-7
    # ones move to `pop_keyed_shaded`; likewise 13 + 4 on tile 167.
    solid = groups.get("obj187", {}).get("", []) + \
        groups.get("obj187", {}).get("pop_textured", [])
    kshade = groups.get("obj187", {}).get("pop_keyed_shaded", [])
    eq(faces_in_cell(uvs, solid, KEYED_TILES["obj187"]), 28,
       "obj187 keeps its 28 mode-6 faces SOLID inside the punched tile 159's cell")
    eq(faces_in_cell(uvs, kshade, KEYED_TILES["obj187"]), 2,
       "...and its 2 mode-7 faces there are on the shaded + keyed material")
    eq(faces_in_cell(uvs, solid, CONTROL_TILE), 13,
       "...13 mode-6 faces on the unpunched tile 167")
    eq(faces_in_cell(uvs, kshade, CONTROL_TILE), 4,
       "...and 4 mode-7 ones")


def test_flat_fill_faces_carry_no_uvs(parsed):
    print("\n[PolyDrawMode 0x01 — the flat colour fill]")
    if parsed is None:
        print("  SKIP: no gamedata/models/models0-0.obj")
        return
    uvs, groups = parsed
    hist = {}
    everywhere = {}
    for g, mats in groups.items():
        per = {int(m[len(MAT_FILL):]): len(f)
               for m, f in mats.items() if m.startswith(MAT_FILL)}
        if per:
            everywhere[g] = per
    eq(everywhere, {"obj007": FILL_HIST},
       "only obj007 — the bird — has PolyDrawMode 0x01 faces in world 0, and "
       "they split 17/2/6 across palette indices 9, 175 and 239")
    hist = everywhere.get("obj007", {})

    # The whole point of the mode: the span never fetches a texel, so these
    # faces must not carry a UV. Emitting one would send them to the atlas
    # corner — which is exactly what used to happen, and is why the bird had a
    # bright cyan beak.
    stray = 0
    for m, faces in groups.get("obj007", {}).items():
        if not m.startswith(MAT_FILL):
            continue
        for face in faces:
            if any(vt != 0 for _v, vt in face):
                stray += 1
    eq(stray, 0, "no flat-fill face carries a `vt` reference")
    eq(sum(hist.values()), 25, "25 flat-fill faces in world 0")

    # The bird's OTHER faces are ordinary textured geometry, and recovering
    # their single tile from the baked UVs is a claim the OBJ never makes.
    tex = groups.get("obj007", {}).get("pop_textured", [])
    eq(len(tex), BIRD_TEX_FACES, "the bird's remaining %d faces are shaded"
       % BIRD_TEX_FACES)
    eq(faces_in_cell(uvs, tex, BIRD_TEX_TILE), BIRD_TEX_FACES,
       "...and all of them land in tile %d's atlas cell" % BIRD_TEX_TILE)


def test_the_same_bird_ships_in_seven_files():
    print("\n[the flat-fill split agrees across separately written .obj files]")
    seen = 0
    for suffix, group in sorted(FILL_GROUPS.items()):
        path = os.path.join(MODELS, "models%s.obj" % suffix)
        if not os.path.exists(path):
            continue
        seen += 1
        _uvs, groups = parse_obj(path)
        per = {int(m[len(MAT_FILL):]): len(f)
               for m, f in groups.get(group, {}).items()
               if m.startswith(MAT_FILL)}
        eq(per, FILL_HIST,
           "world %s %s carries the same 17/2/6 fill split" % (suffix, group))
    check(seen >= 8, "at least eight worlds' .obj files were checked "
                     "(saw %d)" % seen)


def test_fill_materials_are_declared_and_used():
    print("\n[models.mtl declares exactly the fill colours the OBJs name]")
    mtl = os.path.join(MODELS, "models.mtl")
    if not os.path.exists(mtl):
        print("  SKIP: no gamedata/models/models.mtl")
        return
    declared = {}
    idx = -1
    for line in open(mtl):
        line = line.strip()
        if line.startswith("newmtl "):
            n = line.split()[1]
            idx = int(n[len(MAT_FILL):]) if n.startswith(MAT_FILL) else -1
        elif idx >= 0 and line.startswith("Kd "):
            p = line.split()
            declared[idx] = tuple(int(round(float(c) * 255)) for c in p[1:4])
            idx = -1

    used = set()
    for suffix in ["0-%d" % i for i in range(9)]:
        path = os.path.join(MODELS, "models%s.obj" % suffix)
        if not os.path.exists(path):
            continue
        for line in open(path):
            if line.startswith("usemtl ") and MAT_FILL in line:
                used.add(int(line.split()[1][len(MAT_FILL):]))
    eq(sorted(declared), sorted(used),
       "every pop_fill_<index> a face names is declared, and none is spare")
    # Kd is a palette entry, so it must be a byte triple, and the three world-0
    # ones are the bird's brown / grey / cream.
    eq({k: declared.get(k) for k in (9, 175, 239)},
       {9: (90, 52, 10), 175: (47, 51, 47), 239: (251, 215, 95)},
       "the bird's three fill colours are pal0-0 entries 9, 175 and 239")
    body = open(mtl).read()
    block = body.split("newmtl %s9\n" % MAT_FILL, 1)[1].split("newmtl", 1)[0]
    check("map_Kd" not in block,
          "a fill material samples no texture — the span never fetches one")


def test_material_is_declared():
    print("\n[models.mtl declares the fullbright material]")
    path = os.path.join(MODELS, "models.mtl")
    if not os.path.exists(path):
        print("  SKIP: no gamedata/models/models.mtl")
        return
    body = open(path).read()
    for name in (MAT_LIT, MAT_KEYED):
        check("newmtl %s" % name in body, "models.mtl declares " + name)
        block = body.split("newmtl %s\n" % name, 1)[1].split("newmtl", 1)[0]
        check("illum 0" in block,
              "%s: illum 0, so an OBJ viewer that honours it skips lighting "
              "too" % name)
        check("map_Kd" in block, "%s: still samples the shared atlas" % name)
    block = body.split("newmtl %s\n" % MAT_KEYED, 1)[1].split("newmtl", 1)[0]
    check("map_d" in block,
          "%s: carries map_d, so the colour key survives into Blender"
          % MAT_KEYED)


def test_mode0_textured_faces_are_pick_only():
    """PolyDrawMode 0x00 is never drawn by the engine (popTB.exe 0x46dbbd
    skips it; D3D 0x46a608 only mouse-picks it). The textured ones — the log
    piles under every building flame and five faces on each large hut — must
    land under pop_pick, which ModelLoader keeps out of every drawn surface."""
    print("\n[mode 0x00 with a tile is pick-only]")
    path = os.path.join(MODELS, "models0-0.obj")
    uvs, groups = parse_obj(path)
    eq(len(groups.get("obj012", {}).get("pop_pick", [])), 12,
       "obj012 (the building flame): its 12 log faces are pick-only")
    eq(len(groups.get("obj012", {}).get("pop_textured", [])), 0,
       "...and none of its faces is drawn plain-textured")
    for obj in ("obj147", "obj150", "obj153", "obj156"):
        eq(len(groups.get(obj, {}).get("pop_pick", [])), 5,
           "%s (a large hut): 5 pick-only faces" % obj)
    total = sum(len(m.get("pop_pick", [])) for m in groups.values())
    eq(total, 32, "32 pick-only faces in world 0, as the face census found")


def main():
    print("=== PolyDrawMode 0x03 / 0x04 / 0x01 ===")
    parsed = test_split_reached_the_obj()
    test_the_brazier_is_five_faces_on_tile_190(parsed)
    test_keyed_split_reached_the_obj(parsed)
    test_the_key_is_per_material_not_per_tile(parsed)
    test_flat_fill_faces_carry_no_uvs(parsed)
    test_the_same_bird_ships_in_seven_files()
    test_fill_materials_are_declared_and_used()
    test_material_is_declared()
    test_mode0_textured_faces_are_pick_only()
    print("\n%d checks passed" % passed)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
