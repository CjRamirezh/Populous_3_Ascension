#!/usr/bin/env python3
"""Convert Populous object meshes (OBJS/FACS/PNTS *.DAT) to Wavefront OBJ.

    tools/convert_models.py [extracted-game-dir] [out-dir]

Format per docs/formats/models.md (decoded 2026-07-26, matches ALACN's
pop3dobj spec). All little-endian, no headers, flat fixed-size records:

  PNTS: 6-byte records, int16 (x, y, z). Y is up.
  OBJS: 54-byte records. +2 i16 NumFaces; +4 i16 NumPoints;
        +16 u32 StartFace (1-BASED into FACS); +24 u32 StartPoint
        (1-BASED into PNTS); ends at +20/+28 are exclusive.
  FACS: 60-byte records. +2 u8 TextureIdx (tile 0..255; +3 is 0xFF when the
        face is untextured, so the i16 at +2 reads as -1);
        +6 u8 NumPoints (0=unused slot, 3=tri, 4=quad);
        +7 i8 PolyDrawMode (0x20 = double-sided attachment/billboard faces);
        +8 4x(i32 U, i32 V) UVs, 16.16 fixed point = texel/65536 INSIDE the
        face's own 32x32 tile (so value/0x200000 is the 0..1 tile UV);
        +40 4x i16 PointOffsets, LOCAL to the object:
        PNTS index = StartPoint + off - 1.

Textured vs untextured: the discriminator is the TILE INDEX at +2, not
PolyDrawMode. Measured over FACS0-0, every tile-less face (i16 at +2 == -1,
all-zero UVs) has PolyDrawMode 0 — but 32 faces have PolyDrawMode 0 *and* a
real tile with real UVs (in objects 12, 147, 150, 153, 156), so keying off the
mode alone would flatten geometry that is genuinely textured.

Textures: data/BL320-<X>.DAT is the shared 32x32-tile texture page (see
docs/formats/models.md). This script bakes it into a gutter-padded atlas PNG
and rewrites each face's per-tile UVs into atlas space, so one material
covers every textured face.

Output: one .obj per world (models0-0.obj ...), each game object as its own
'o objNNN' group with real 'f' face lines, plus a shared models.mtl and
texpage-0.png. Textured faces carry 'vt' atlas UVs and sit under
'usemtl pop_textured'; untextured faces carry NO vt reference at all and sit
under 'usemtl pop_untextured', so a consumer that ignores the material still
cannot mistake them for atlas texel (0,0). Attachment faces (PolyDrawMode
0x20) are kept but written to a separate '_attach' group per object so they
are easy to hide; they reference far-out anchor vertices and look like spikes
if drawn as solid geometry.

Faces whose tile is an ANIBL target block (data/ANIBL0-0.DAT — the Vault's
braziers, the temple fires, the firewarrior hut) go under
'usemtl pop_anim_<block>' so a renderer can give them their own surface and
slide their UVs to the animation's current block. Statically they are exactly
'pop_textured'; frame 0 of every record IS the target block.

Faces with PolyDrawMode 0x03 go under 'usemtl pop_fullbright': the engine
draws them with a rasteriser that writes the RAW palette texel, with no FADE
shade lookup and no distance haze (see MAT_LIT below). That is the Vault of
Knowledge's brazier.

Faces with PolyDrawMode 0x04 go under 'usemtl pop_keyed' — the same raw texel,
but the span SKIPS the store when the fetched byte is zero, so palette index 0
is a transparency key on those faces alone (see MAT_KEYED).

Faces with PolyDrawMode 0x01 go under 'usemtl pop_fill_<index>' and carry NO
UVs: that span never fetches a texel at all, it floods the run with one
precomputed byte, and the byte is the face's own +2 read as a PALETTE INDEX
(see MAT_FILL).
"""
import json
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import popdata

SUFFIXES = ["0-0", "0-1", "0-2", "0-3", "0-4", "0-5", "0-6", "0-7", "0-8"]

# Every BL320 variant a level can select. 35 of the 36 share one payload;
# only BL320-G (snow/ice) has distinct texels. Per-world colour comes from the
# matching pal0-<x>.dat, so each suffix still gives a distinct-looking page.
PAGE_SUFFIXES = [chr(c) for c in range(ord("0"), ord("9") + 1)] + \
                [chr(c) for c in range(ord("A"), ord("Z") + 1)]
DEFAULT_PAGE = "0"

MTL_NAME = "models.mtl"
# The construction FRAME tile. A face drawn in the frame style is emitted with
# `item+0x44 = 0xfb` and `item+0x45 = 7` (0x4727a4/0x4727a0) — the tile byte is
# 1-based (`INC AL` on the normal path at 0x4727d4), so this is BL320 tile 250,
# a dark plank panel with a speckled timber rim — over the fixed UV block at
# 0x87cb03, which FUN_0040cde0 fills with the tile's four corners. Mode 7 is
# SHADED AND KEYED (MAT_KEYED_SHADED): 728 of the tile's 1024 texels are index
# 0, so only the rim survives and a frame face draws as an OUTLINE — the
# original's under-construction building is a cage of thin timber sticks.
FRAME_TILE = 0xfb - 1
MAT_TEX = "pop_textured"
MAT_FLAT = "pop_untextured"
# Faces whose tile is an ANIBL target block: the engine repoints that block at
# a different one every drawn frame (data/ANIBL0-0.DAT, executor popTB.exe
# 0x4ea0e0). They need their own surface so a renderer can slide their UVs to
# the current frame's atlas cell — see popdata.load_anibl.
MAT_ANIM = "pop_anim_%d"

# --- FULLBRIGHT (PolyDrawMode 0x03): the span that skips FADE ----------------
#
# Byte-decoded from popTB.exe, 2026-08-03, and it is what puts the FLAME in the
# Vault of Knowledge's brazier.
#
# The scanline walker re-dispatches per draw mode through the span table at
# 0x9864b0 (indexed mode-1), and the three spans that matter differ only in
# what they do between the texture fetch and the framebuffer store:
#
#   mode 6/7  0x97fac8, body 0x97fbe1:  MOV AH,shade / MOV AL,[texture]
#                                       MOV AL,[EAX+0x957078]   FADE[shade][t]
#   mode 0x20 0x981478, body 0x981586:  MOV AH,[texture] / MOV AL,[fb]
#                                       MOV AL,[EAX+0x867598]   ALPHA[t][dst]
#   mode 0x03 0x97f038, body 0x97f131:  MOV AL,[texture]
#                                       MOV [EDI],AL            <- RAW TEXEL
#
# The mode-3 span references NEITHER table — a whole-span byte scan finds 0
# occurrences of the FADE base 0x957078 and 0 of the alpha base 0x867598 in
# 0x97f038..0x97fac8, against 64 FADE references in the mode-6 span and 32
# alpha references in the mode-0x20 one. So a mode-3 face is drawn at exactly
# its palette colour: no ambient, no N.L term, and no distance haze (the shade
# only ever reaches the screen through FADE, and this span never looks).
#
# 149 faces in worlds 0-7, on 11 objects, and five of them are the Vault's
# brazier: obj190-193 local faces 19/90/94/98/102, the bowl floor and its four
# inner walls, all on tile 190 — a cream -> gold -> orange -> red gradient. The
# engine blazes that at full palette brightness while the stone around it is
# shaded and hazed; our model.gdshader was multiplying it by the same
# 2^((shade-32)/16) as the stone (about 0.5x at a normal camera distance), so
# the brazier read as a dull brass block. Feedback: "the brazier on the vault is
# now visible, but missing the flame."
#
# One table-less span is decoded and still NOT wired:
#   mode 0x13  0x983d28, body 0x983e46:  a dst blend through a THIRD table at
#              0x95caf8; unused by any face in worlds 0-8, so there is nothing
#              to render and nothing to check it against.
MAT_LIT = "pop_fullbright"

# PolyDrawMode 0x00 faces that DO carry a tile go under 'usemtl pop_pick': the
# engine never draws mode 0. popTB.exe's executor (0x46daf0) sends it to
# 0x46dbbd, which only advances to the next item, and D3DPopTB's dispatch
# (0x469947) sends it to 0x46a608, a point-in-triangle MOUSE PICK that writes
# `[0x87cace]` and draws nothing. These are a model's pick shape: the four log
# piles under every building flame (obj012, tile 136 — the "little logs" The playtester
# saw burning on a hut) and five tile-144 faces on obj147/150/153/156. The
# untextured mode-0 faces are the morph keyframes, which are blend-shape
# sources and go under MAT_FLAT as before.
MAT_PICK = "pop_pick"

# --- KEYED FULLBRIGHT (PolyDrawMode 0x04) ------------------------------------
#
# Byte-decoded from popTB.exe, 2026-08-04. Same raw-texel store as mode 3, plus
# a transparency test — and the test is on the TEXEL, before the store:
#
#   0098225c  MOV ESI,[0x98a004]        ; the face's 32x32 block base
#   0098228f  MOV BL,DL                 ; BX = (v_row << 8) | u_col
#   00982291  MOV AL,[EBX+ESI]          ; AL = the texel
#   00982294  OR AL,AL
#   00982296  JE  0x9823f0              ; texel 0 -> the NO-STORE run
#   009822aa  MOV [EDI],AL              ; otherwise the raw palette byte
#
# and 0x9823f0 is the mirror-image loop: it advances the u/v gradients and EDI
# with no store at all and jumps back to 0x982270 the moment a non-zero texel
# turns up. A two-state run-length keyed mapper, and the key is palette index
# ZERO exactly — this is the one place in the model rasteriser where that is
# DECODED rather than inferred from the art (see docs/formats/models.md; the
# mode-0x20 key is still an inference from a border statistic).
#
# The span holds 0 references to FADE's base 0x957078 and 0 to the alpha base
# 0x867598, so like mode 3 it is FULLBRIGHT: no shade, no distance haze.
#
# 20 faces in worlds 0-7, 71 in world 8. World 0: obj121-124 (the four boat
# houses, 2 faces each on tile 134 — a reed screen whose index-0 texels are the
# horizontal SLITS between the reeds) and obj187-189 (the totem pole and its
# two morph frames, 4 faces each on tile 159 — a feathered headdress whose
# index-0 texels are the sky behind the feathers). World 8 puts 71 faces on
# tile 131, which is 72.6% index 0: a hanging rope swag that is a brown box
# unless it is keyed.
#
# THE TRAP. Those tiles are ALSO used by ordinary shaded faces — 28 of obj187's
# mode-6 faces and 2 of its mode-7 faces sit on tile 159 — so "key tile 159"
# would punch holes in solid geometry. It does not, because the choice is made
# by the FACE's material and not by the tile: the atlas punches alpha into the
# cell, and only `pop_keyed` (and the animated materials) discard on it. Every
# other material ignores the alpha channel entirely — render/model.gdshader
# deliberately never writes ALPHA.
MAT_KEYED = "pop_keyed"

# --- SHADED + KEYED (PolyDrawMode 0x07) --------------------------------------
#
# Byte-decoded 2026-10-04, from both renderers. models.md had mode 7 down as
# "normal shaded geometry" beside mode 6; it is not the same span.
#
#   popTB.exe, the software span for mode 7 (0x982e68, SPAN table 0x9864b0):
#     0098306c  OR AL,AL / JE 0x983210      ; index 0: store NOTHING
#     0098307d  MOV AL,[EAX+0x957078]       ; else FADE[shade][texel] — shaded
#   D3DPopTB.exe, the display-list arm for mode 7 (0x469eb1, picked through
#   0x46c278/0x46c264) pushes draw flags 0x82, where modes 5/6 push 0x80, mode 3
#   (fullbright) 0x90 and mode 4 (fullbright + key) 0x92: 0x02 is the KEY bit.
#
# So a mode-7 face is lit like any other and see-through wherever its tile holds
# palette index 0. It is the most common textured mode (4834 faces in world 0
# against 3505 for mode 6) and 4742 of them sit on tiles that HAVE index 0 —
# the hut fence (tile 21, 462 keyed texels) is a picket fence, not a plank wall.
# Same trap and same answer as MAT_KEYED: the key is chosen by the face's
# material, so mode-6 faces sharing a punched tile stay solid.
MAT_KEYED_SHADED = "pop_keyed_shaded"

# --- FLAT COLOUR FILL (PolyDrawMode 0x01) ------------------------------------
#
# Byte-decoded from popTB.exe, 2026-08-04. This span fetches NO texel: it
# broadcasts one byte into EBX and floods the run with it, 4 pixels at a time.
#
#   0097df29  MOV CL,[0x98a008]         ; the fill colour, ONE byte
#   0097df2f  MOV BL,CL / MOV BH,CL / ROL EBX,0x10 / MOV BL,CL / MOV BH,CL
#   0097e013  MOV [EDI],BL              ; ... and MOV [EDI],EBX for aligned runs
#
# A whole-span byte scan finds 0 references to the texture base 0x98a004 and 2
# to the fill byte 0x98a008, against 2 texture-base references and 0 fill
# references in the mode-3 span. So there is no texture and no UV in this mode,
# whatever the face record happens to carry.
#
# WHERE THE COLOUR COMES FROM. 0x98a008 is set by the display-list executor
# before it calls the triangle rasteriser. FUN_0046d9a0 switches on the display
# item's +0x45 (the PolyDrawMode) through the byte table at 0x46dc00 and the
# jump table at 0x46dbec; mode 1 is the only case that lands on 0x46db34:
#
#   0046db3c  MOV ECX,[item+0x16]       ; the face's SHADE
#   0046db3f  SHL ECX,8
#   0046db42  MOV AL,[item+0x44]
#   0046db45  MOV AL,[EAX+ECX+0x957077] ; FADE[shade][ item+0x44 - 1 ]
#   0046db91  MOV [0x98a008],AL
#
# and the model face emitter fills those two item fields from FACS directly:
# 0x471445 `MOV AL,[face+7]` -> item+0x45 (the draw mode), 0x47144b/0x47145f
# `MOV AX,[face+2] ... INC AL` -> item+0x44 (the tile byte, made 1-BASED), and
# 0x4714d1 writes the computed shade into all three vertices' +0x16 (flat
# shading, as everywhere else in this renderer).
#
# So for a mode-1 face, FACS +2 is NOT a tile index — it is a PALETTE INDEX,
# and the pixel is FADE[shade][index]: shaded through the ordinary ramp, unlike
# modes 3 and 4. FADE row 32 is the exact identity (256/256 entries in
# data/fade0-0.dat), so the unshaded colour is simply pal[index].
#
# The corroboration the file cannot give: world 0's 25 mode-1 faces are all on
# obj007, the BIRD, and split 17 / 2 / 6 across indices 9, 175 and 239 —
# pal0-0 (90,52,10) dark brown, (47,51,47) dark grey and (251,215,95) pale
# cream. A brown body, grey feet and a cream beak. Read as TILE indices those
# same faces are meaningless: 18 of the 25 have all-zero UVs and would sample
# one corner texel of three unrelated tiles.
#
# (An earlier note here said "25 faces, obj012 only". obj012 is the unreferenced
# boat-hull junk mesh and has no mode-1 face at all; the census is obj007 in
# worlds 0 and 8, obj000 in worlds 1-6, plus obj020 (3 faces) and obj039 (31)
# in world 8.)
MAT_FILL = "pop_fill_%d"

# --- FIRE (PolyDrawMode 0x20) texels are NOT palette indices -----------------
#
# Byte-decoded from popTB.exe, 2026-08-02. The dispatcher's scanline walker
# (0x97deb6) re-dispatches per mode through the span table 0x9864b0[mode-1];
# mode 0x20's span is 0x981478, and its unrolled per-pixel body is
#
#     MOV AH, [texture]            ; AH = the fetched TEXEL
#     MOV AL, [framebuffer]        ; AL = the DESTINATION pixel
#     MOV AL, [EAX + 0x867598]     ; AL = alpha_table[texel*256 + dst]
#     MOV [framebuffer], AL
#
# — a destination blend through a 64KB palette-space table, with NO shade term
# (the ordinary textured span at 0x97fbe1 is FADE[shade*256 + texel] instead:
# fire is unshaded). The table builder (0x4bc850 -> 0x4bc910, cached to
# data\alpha.dat) fills it in 16-row banks from the colour list at 0x5a6730
# (identical list in D3DPopTB.exe at 0x5ada20): bank k's row i maps every
# destination d to nearest_palette(pal[d] + (colour[k] - pal[d]) * i / 15).
# So a fire texel t means: blend the pixel behind the face toward
# FIRE_BANKS[t >> 4] with alpha (t & 15) / 15. Row 0 is the identity (alpha 0)
# and row 15 is the solid bank colour — both verified structurally against the
# shipped data/alpha.dat (row 0 of all 16 banks is the identity permutation
# bar 3 duplicate palette entries; row 15 of every bank is one constant index,
# with banks 5-14 all landing on the same white and banks 2/15 on the same
# yellow, exactly as this list predicts).
#
# We render RGB, so the nearest-palette snap (0x50f7f0) drops out: the decode
# is simply colour = FIRE_BANKS[t >> 4], alpha = (t & 15) / 15.
FIRE_BANKS = [
    (255, 0, 0),        # 0: red
    (255, 127, 0),      # 1: orange
    (255, 255, 0),      # 2: yellow
    (0, 255, 0),        # 3: green
    (0, 0, 255),        # 4: blue
] + [(255, 255, 255)] * 10 + [  # 5-14: white
    (255, 255, 0),      # 15: yellow again (the list at 0x5a6730 really does
]                       #     repeat it; terminator (0,0,0) follows)


def fire_rgba(texel):
    """RGBA for one fire texel: bank colour + alpha (t&15)/15 as 0..255.
    (t & 15) * 17 == round((t & 15) / 15 * 255) exactly."""
    r, g, b = FIRE_BANKS[texel >> 4]
    return r, g, b, (texel & 15) * 17


def find_fire_targets(objects_dir, anim_targets):
    """The ANIBL targets whose faces the engine sends to the fire rasteriser.

    In the ENGINE the choice is per-face — PolyDrawMode 0x20 at draw time —
    not per-block, so a block is a "fire block" for us iff some face
    references it with mode 0x20. Census over all worlds' FACS: targets 88
    and 92 are referenced by mode-0x20 faces (56 and 1066 of them), targets
    72/84/232 never are (windmill sail et al. — modes 6/3/0, 7 and 0x15).
    Worlds 0-7 are clean; only world 8 mixes in 28 ordinary-mode faces on
    tile 92 (obj020/037/052), which will inherit the fire material — a known,
    accepted approximation confined to that world.
    """
    fire = set()
    for suffix in SUFFIXES:
        p = find_file(objects_dir, "facs%s.dat" % suffix)
        if not p:
            continue
        raw = open(p, "rb").read()
        for off in range(0, len(raw) - 59, 60):
            tex = struct.unpack_from("<h", raw, off + 2)[0]
            npts, pdm = struct.unpack_from("<Bb", raw, off + 6)
            if npts in (3, 4) and pdm == 0x20 and tex in anim_targets:
                fire.add(tex)
    return fire


def scan_draw_modes(objects_dir):
    """-> (keyed_tiles, fill_indices) over EVERY world's FACS.

    Both sets drive shared output — one atlas and one models.mtl serve all
    nine .obj files — so both have to be censused across all of them, the same
    way find_fire_targets is.

    keyed_tiles: the tiles a PolyDrawMode 0x04 or 0x07 face references, plus
    the construction FRAME_TILE (drawn as mode 7). Their atlas cells get palette
    index 0 punched to alpha 0; see MAT_KEYED for why that is safe for the
    ordinary faces that share those tiles.

    fill_indices: the +2 byte of every PolyDrawMode 0x01 face, which that mode
    reads as a palette index rather than a tile; see MAT_FILL. One material is
    declared per distinct index.
    """
    keyed, fill = {FRAME_TILE}, set()
    for suffix in SUFFIXES:
        p = find_file(objects_dir, "facs%s.dat" % suffix)
        if not p:
            continue
        raw = open(p, "rb").read()
        for off in range(0, len(raw) - 59, 60):
            tex = struct.unpack_from("<h", raw, off + 2)[0]
            npts, pdm = struct.unpack_from("<Bb", raw, off + 6)
            if npts not in (3, 4) or not (0 <= tex < popdata.TEX_COUNT):
                continue
            if pdm in (0x04, 0x07):
                keyed.add(tex)
            elif pdm == 0x01:
                fill.add(tex)
    return keyed, fill


def find_file(objects_dir, stem):
    """Case-insensitive lookup of e.g. 'facs0-0.dat'."""
    want = stem.lower()
    for name in os.listdir(objects_dir):
        if name.lower() == want:
            return os.path.join(objects_dir, name)
    return None


def load_world(objects_dir, suffix):
    paths = {}
    for kind in ("pnts", "facs", "objs"):
        p = find_file(objects_dir, "%s%s.dat" % (kind, suffix))
        if not p:
            return None
        paths[kind] = p

    raw = open(paths["pnts"], "rb").read()
    pnts = [struct.unpack_from("<3h", raw, i) for i in range(0, len(raw) - 5, 6)]

    raw = open(paths["facs"], "rb").read()
    facs = []
    for off in range(0, len(raw) - 59, 60):
        tex = struct.unpack_from("<h", raw, off + 2)[0]
        npts, pdm = struct.unpack_from("<Bb", raw, off + 6)
        uvs = struct.unpack_from("<8i", raw, off + 8)
        poffs = struct.unpack_from("<4h", raw, off + 40)
        # +0x3b, the construction-stage mask. The building drawer that runs
        # while a building is under construction (D3DPopTB.exe FUN_00471c40,
        # draw kind 4, reached for draw type 10) skips a face unless
        # `face[+0x3b] & (1 << stage)` (0x47253a), and draws it re-skinned in
        # the frame style when `face[+0x3b] & (0x10 << stage)` (0x47254b ->
        # 0x4727a0). See ModelLoader.construction_mesh.
        cflags = raw[off + 0x3b]
        facs.append((tex, npts, pdm, uvs, poffs, cflags))

    raw = open(paths["objs"], "rb").read()
    objs = []
    for off in range(0, len(raw) - 53, 54):
        _flags, nf, np_ = struct.unpack_from("<Hhh", raw, off)
        # +0x0C is the shape's own SCALE, and it is load-bearing: the model
        # renderer transforms every point as `p * scale >> 8` (popTB.exe
        # 0x471730, decoded 2026-08-02), so a shape's true size in cells is
        # span * scale / 65536 — 256 for the shift, 256 for units-per-cell.
        # Stock values are 160 for most shapes and 150 for the Vault and
        # stone heads, i.e. models draw at 0.63x/0.59x their stored size.
        # Without this the only way to size a model is to guess, and guessing
        # got huts 32% too small while trees came out 76% too big.
        (scale,) = struct.unpack_from("<i", raw, off + 12)
        sf, _ef, sp, _ep = struct.unpack_from("<4I", raw, off + 16)
        # +0x20..+0x2b: six i16, min x/y/z then max x/y/z, in the shape's own
        # units and LARGER than the mesh's vertex bounds (obj082: max y 1312
        # against 1114). The engine reads it as data, not geometry: the info
        # popup lifts a model-drawn thing by max y / 2 (FUN_00509000,
        # `*(short*)(OBJS + 0x28) / 2` at 0x509090), so export the field
        # itself rather than recomputing anything from vertices.
        bbox = list(struct.unpack_from("<6h", raw, off + 0x20))
        objs.append((nf, np_, sf, sp, scale, bbox))
    return pnts, facs, objs


class Atlas:
    """Gutter-padded RGBA atlas built from a BL320 page, plus the UV remap.

    Game UVs are texel coordinates inside a face's own 32x32 tile and repeat.
    Baking every tile into one image means repeats cannot be represented, so a
    face's UV span is first translated by whole tiles to bring it back to the
    origin; only spans genuinely wider than one tile are clamped (0.25% of
    faces across all 9 worlds, max span 2 tiles).
    """

    def __init__(self, page_path, pal_path, gutter=1, keyed_blocks=(),
                 fire_blocks=()):
        page = popdata.load_texture_page(page_path)
        pal = popdata.load_palette(pal_path)
        self.w, self.h, self.rgba, self.cell = popdata.texture_atlas_rgba(
            page, pal, gutter)
        self.gutter = gutter
        self.clamped = 0
        self.keyed = self._punch_index0(page, keyed_blocks)
        self.fired = self._bake_fire(page, fire_blocks)

    def _bake_fire(self, page, blocks):
        """Rewrite the fire blocks' cells from palette space to BLEND space.

        A mode-0x20 face's texels are rows of the engine's alpha table, not
        palette indices (see FIRE_BANKS above): texel t = blend toward
        FIRE_BANKS[t>>4] at alpha (t&15)/15. Baked through the palette these
        cells came out the accidental dark browns of low palette indices —
        the Vault's flames the playtester could hardly see. The bank colours are pure
        constants from the exe, so these cells are identical in every themed
        page, and (t&15)==0 texels (the keyed border, texel 0 included) get
        alpha 0 with no separate punch step.
        """
        if not blocks:
            return 0
        rgba = bytearray(self.rgba)
        g, cell, T = self.gutter, self.cell, popdata.TEX_TILE
        n = 0
        for t in blocks:
            ox, oy = popdata.tile_origin(t)
            cx0 = (t % popdata.TEX_COLS) * cell
            cy0 = (t // popdata.TEX_COLS) * cell
            for cy in range(cell):
                ty = (cy - g) % T
                for cx in range(cell):
                    tx = (cx - g) % T
                    texel = page[(oy + ty) * popdata.TEX_PAGE_W + ox + tx]
                    o = ((cy0 + cy) * self.w + cx0 + cx) * 4
                    rgba[o:o + 4] = bytes(fire_rgba(texel))
                    n += 1
        self.rgba = bytes(rgba)
        return n

    def _punch_index0(self, page, blocks):
        """Alpha 0 wherever a KEYED block's texel is palette index 0.

        Index 0 is BL320's transparency key — `tools/convert_landscape.py`
        already relies on that for the terrain decals. It is NOT keyed for
        ordinary model faces (models.md; 84 of 123 used blocks contain some
        index 0 and they are opaque brown there), so the punch is restricted to
        blocks that some face actually asks to be keyed, and only the materials
        that ask discard on it (render/model.gdshader `alpha_cut`). Every other
        material ignores the alpha channel, so punching a cell can never make a
        solid face see-through even when the two share a tile — which they do:
        28 of obj187's ordinary faces sit on tile 159 beside its four keyed
        ones.

        Two independent kinds of block land here:

        * the blocks an ANIBL record cycles through. INFERRED: their index-0
          texels form the tile BORDER, i.e. the background behind a silhouette.
          Face-weighted, PolyDrawMode 0x20 faces sit on blocks whose border is
          67.7% index 0 against 0.0-24.1% for every other draw mode — and the
          engine sends mode 0x20 to a DIFFERENT rasteriser (jump table
          0x986660 entry `mode-1`: 0x97ce4a, where modes 6/7 use 0x97d4f8).
        * the tiles a PolyDrawMode 0x04 face references. DECODED, not inferred:
          that span tests the fetched texel and skips the store when it is
          zero (`OR AL,AL / JE` at popTB.exe 0x982294 — see MAT_KEYED).
        """
        if not blocks:
            return 0
        rgba = bytearray(self.rgba)
        g, cell, T = self.gutter, self.cell, popdata.TEX_TILE
        n = 0
        for t in blocks:
            ox, oy = popdata.tile_origin(t)
            cx0 = (t % popdata.TEX_COLS) * cell
            cy0 = (t // popdata.TEX_COLS) * cell
            for cy in range(cell):
                ty = (cy - g) % T
                for cx in range(cell):
                    tx = (cx - g) % T
                    if page[(oy + ty) * popdata.TEX_PAGE_W + ox + tx]:
                        continue
                    rgba[((cy0 + cy) * self.w + cx0 + cx) * 4 + 3] = 0
                    n += 1
        self.rgba = bytes(rgba)
        return n

    def write(self, path):
        popdata.write_png(path, self.w, self.h, self.rgba)

    def face_uvs(self, tex, uvs, npts):
        """Per-tile fixed-point UVs -> atlas UVs in OBJ (bottom-left) space."""
        T = popdata.TEX_TILE
        us = [uvs[2 * a] / 65536.0 for a in range(npts)]
        vs = [uvs[2 * a + 1] / 65536.0 for a in range(npts)]
        out = []
        axes = []
        for vals in (us, vs):
            base = (min(vals) // T) * T          # translate whole tiles back
            shifted = [x - base for x in vals]
            if max(shifted) > T + 1e-6:
                self.clamped += 1
                shifted = [min(max(x, 0.0), float(T)) for x in shifted]
            axes.append([min(max(x, 0.0), float(T)) for x in shifted])
        col, row = tex % popdata.TEX_COLS, tex // popdata.TEX_COLS
        for a in range(npts):
            px = col * self.cell + self.gutter + axes[0][a]
            py = row * self.cell + self.gutter + axes[1][a]
            # v runs top-down in the page; OBJ 'vt' origin is bottom-left.
            out.append((px / self.w, 1.0 - py / self.h))
        return out


def write_mtl(path, texture_name, anim_targets=(), fill_colours=()):
    with open(path, "w") as f:
        f.write("# Populous object materials — see docs/formats/models.md\n"
                "# Swap the map_Kd below for another texpage-<X>.png to\n"
                "# re-theme (ice, desert, volcanic...).\n\n")
        f.write("newmtl %s\n" % MAT_TEX)
        f.write("Ka 1.000 1.000 1.000\nKd 1.000 1.000 1.000\n"
                "Ks 0.000 0.000 0.000\nd 1.0\nillum 1\n")
        f.write("map_Kd %s\n\n" % texture_name)
        f.write("# Faces the game marks untextured (no tile index, zero UVs).\n"
                "# Kd is mirrored by ModelLoader.FLAT_ALBEDO and\n"
                "# model_sheet.FLAT_RGB — keep the three in step.\n")
        f.write("newmtl %s\n" % MAT_FLAT)
        f.write("Ka 0.400 0.387 0.367\nKd 0.600 0.580 0.550\n"
                "Ks 0.000 0.000 0.000\nd 1.0\nillum 1\n")
        f.write("\n# PolyDrawMode 0x03: the engine's span writes the raw texel\n"
                "# with no FADE lookup (popTB.exe 0x97f038 — see MAT_LIT), so\n"
                "# these faces are SELF-LIT. Same atlas, `illum 0` so a viewer\n"
                "# that honours it skips lighting too.\n")
        f.write("newmtl %s\n" % MAT_LIT)
        f.write("Ka 1.000 1.000 1.000\nKd 1.000 1.000 1.000\n"
                "Ks 0.000 0.000 0.000\nd 1.0\nillum 0\n")
        f.write("map_Kd %s\n" % texture_name)
        f.write("\n# PolyDrawMode 0x04: the same raw texel as pop_fullbright,\n"
                "# but the span SKIPS the store when the fetched byte is zero\n"
                "# (popTB.exe 0x9820a8; `OR AL,AL / JE 0x9823f0` at 0x982294 —\n"
                "# see MAT_KEYED). Palette index 0 is the key on these faces\n"
                "# ONLY; the atlas punches alpha into their tiles' cells and no\n"
                "# other material discards on it. `map_d` so a viewer that\n"
                "# honours it cuts out too.\n")
        f.write("newmtl %s\n" % MAT_KEYED)
        f.write("Ka 1.000 1.000 1.000\nKd 1.000 1.000 1.000\n"
                "Ks 0.000 0.000 0.000\nd 1.0\nillum 0\n")
        f.write("map_Kd %s\nmap_d %s\n" % (texture_name, texture_name))
        f.write("\n# PolyDrawMode 0x07: SHADED like pop_textured, KEYED like\n"
                "# pop_keyed (popTB.exe span 0x982e68 skips index 0 at 0x98306c;\n"
                "# D3D pushes the key bit 0x02 at 0x46a20a — see\n"
                "# MAT_KEYED_SHADED).\n")
        f.write("newmtl %s\n" % MAT_KEYED_SHADED)
        f.write("Ka 1.000 1.000 1.000\nKd 1.000 1.000 1.000\n"
                "Ks 0.000 0.000 0.000\nd 1.0\nillum 2\n")
        f.write("map_Kd %s\nmap_d %s\n" % (texture_name, texture_name))
        f.write("\n# PolyDrawMode 0x00 with a tile: NEVER DRAWN — the engine's\n"
                "# mouse-pick shape (popTB.exe 0x46dbbd skips it; D3D 0x46a608\n"
                "# only hit-tests it). Fully transparent here for any generic\n"
                "# viewer; ModelLoader keeps these faces for picking only.\n")
        f.write("newmtl %s\n" % MAT_PICK)
        f.write("Kd 1.000 0.000 1.000\nd 0.0\nillum 0\n")
        if fill_colours:
            f.write("\n# PolyDrawMode 0x01: a flat colour FILL. The span never\n"
                    "# fetches a texel (popTB.exe 0x97dec3, store 0x97e013); it\n"
                    "# floods the run with one byte that the display-list\n"
                    "# executor precomputed as FADE[shade][face+2] at 0x46db34.\n"
                    "# So FACS +2 is a PALETTE INDEX here, not a tile, and the\n"
                    "# face carries no UVs at all. Kd below is pal0-%s's entry,\n"
                    "# i.e. the colour at FADE's identity row 32; ModelLoader\n"
                    "# reads these Kd lines back, so re-theming the atlas means\n"
                    "# rewriting this file too.\n" % DEFAULT_PAGE)
            for idx in sorted(fill_colours):
                r, g, b = fill_colours[idx]
                f.write("\nnewmtl %s\n" % (MAT_FILL % idx))
                # Six decimals, not the three the cosmetic materials above use:
                # this Kd is DATA — ModelLoader reads it back and must recover
                # the exact palette byte, and 3 decimals leaves only ~0.4/255
                # of headroom on some entries.
                f.write("Ka %.3f %.3f %.3f\nKd %.6f %.6f %.6f\n"
                        "Ks 0.000 0.000 0.000\nd 1.0\nillum 1\n"
                        % (r / 255.0 * 0.667, g / 255.0 * 0.667,
                           b / 255.0 * 0.667, r / 255.0, g / 255.0, b / 255.0))
        if anim_targets:
            f.write("\n# ANIBL animated blocks. The split exists so a renderer\n"
                    "# can animate them (Blender shows frame 0, the target\n"
                    "# block itself). FIRE blocks (see FIRE_BANKS) are baked in\n"
                    "# blend space — bank colour + alpha — not palette colours,\n"
                    "# so a static viewer shows them as flat saturated panels.\n")
            for t in sorted(anim_targets):
                f.write("\nnewmtl %s\n" % (MAT_ANIM % t))
                f.write("Ka 1.000 1.000 1.000\nKd 1.000 1.000 1.000\n"
                        "Ks 0.000 0.000 0.000\nd 1.0\nillum 1\n")
                f.write("map_Kd %s\n" % texture_name)


def convert(objects_dir, suffix, out_path, atlas, anim_targets=(),
            fill_indices=()):
    world = load_world(objects_dir, suffix)
    if world is None:
        return None
    pnts, facs, objs = world

    n_objects = n_faces = n_flat = n_skipped = n_anim = n_lit = 0
    n_keyed = n_fill = n_pick = 0
    construct = {}
    with open(out_path, "w") as f:
        f.write("# Populous object meshes, world %s (objs/facs/pnts%s.dat)\n"
                % (suffix, suffix))
        f.write("# Decoded per docs/formats/models.md. Y is up.\n")
        f.write("mtllib %s\n" % MTL_NAME)
        vbase = 0   # OBJ v indices are global and 1-based
        vtbase = 0
        for oi, (nf, np_, sf, sp, _scale, _bbox) in enumerate(objs):
            if nf <= 0 or np_ <= 0:
                continue
            if sf < 1 or sf - 1 + nf > len(facs) or sp < 1 or sp - 1 + np_ > len(pnts):
                n_skipped += 1
                continue
            # Emit the object's whole point block; faces index into it.
            f.write("o obj%03d\n" % oi)
            for x, y, z in pnts[sp - 1:sp - 1 + np_]:
                f.write("v %d %d %d\n" % (x, y, z))

            # Bucket by (attachment, material name) so 'usemtl' does not
            # thrash. MAT_FLAT first, then MAT_TEX, then one bucket per
            # animated target block.
            mat_order = ([MAT_TEX, MAT_KEYED_SHADED, MAT_LIT, MAT_KEYED, MAT_FLAT, MAT_PICK]
                         + [MAT_FILL % i for i in sorted(fill_indices)]
                         + [MAT_ANIM % t for t in sorted(anim_targets)])
            buckets = {(a, m): [] for a in (0, 1) for m in mat_order}
            for fi in range(sf - 1, sf - 1 + nf):
                tex, npts, pdm, uvs, poffs, cflags = facs[fi]
                if npts not in (3, 4):
                    continue
                if any(not (0 <= poffs[a] < np_) for a in range(npts)):
                    n_skipped += 1
                    continue
                # No tile index means no texture: the UVs are all zero and
                # there is nothing in the atlas to sample. Emit those faces
                # with a bare vertex index and no 'vt', so the absence of
                # texturing is in the geometry itself rather than only in the
                # material name. Writing 'vt 0 0' instead made every such face
                # sample the atlas corner and come out a flat brown.
                textured = 0 <= tex < popdata.TEX_COUNT
                # PolyDrawMode 0x01 samples no texture AT ALL — its span holds
                # zero references to the texture base (see MAT_FILL) — so its
                # +2 is a palette index and its UVs are dead bytes. Emitting a
                # `vt` for it would be the same mistake as texturing a face
                # with no tile: 18 of world 0's 25 have all-zero UVs and would
                # sample the atlas corner.
                filled = textured and pdm == 0x01
                verts = []
                if textured and not filled:
                    uv = atlas.face_uvs(tex, uvs, npts)
                    for a in range(npts):
                        f.write("vt %.6f %.6f\n" % uv[a])
                        vtbase += 1
                        verts.append("%d/%d" % (vbase + poffs[a] + 1, vtbase))
                else:
                    if not filled:
                        n_flat += 1
                    for a in range(npts):
                        verts.append("%d" % (vbase + poffs[a] + 1))
                mat = MAT_FLAT
                animated = textured and not filled and tex in anim_targets
                if filled:
                    mat = MAT_FILL % tex
                    n_fill += 1
                elif textured:
                    if animated:
                        # The ANIBL split WINS over the fullbright one: a
                        # renderer keys the UV slide off the material name, and
                        # losing the animation is more visible than losing the
                        # shade. It costs 18 faces, all in world 0-8
                        # (obj130/131/132 on block 72), which are the only ones
                        # in any world that are mode 0x03 *and* animated.
                        mat = MAT_ANIM % tex
                        n_anim += 1
                    elif pdm == 0x04:
                        # Fullbright AND colour-keyed. Its tile's atlas cell
                        # has index 0 punched to alpha 0 (Atlas._punch_index0);
                        # ordinary faces sharing that tile are unaffected
                        # because only this material discards.
                        mat = MAT_KEYED
                        n_keyed += 1
                    elif pdm == 0x03:
                        mat = MAT_LIT
                        n_lit += 1
                    elif pdm == 0x07:
                        mat = MAT_KEYED_SHADED
                    elif pdm == 0x00:
                        mat = MAT_PICK
                        n_pick += 1
                    else:
                        mat = MAT_TEX
                # PolyDrawMode 0x20 normally lands in the hideable "_attach"
                # group. An animated block is the exception and must stay in
                # the visible shell: in worlds 0-7 EVERY mode-0x20 face is a
                # fire panel on ANIBL block 92 (the Vault's braziers, the
                # temples, the firewarrior huts), a well-formed quad inside
                # the model's own bounds — not a spike on an outlier vertex.
                # Dropping them is why the Vault rendered as dead stone.
                attach = 1 if (pdm == 0x20 and not animated) else 0
                buckets[(attach, mat)].append(("f %s\n" % " ".join(verts), cflags))
                n_faces += 1

            # The construction mask of every face, in the order the faces are
            # WRITTEN (bucketed, attachment group last) — the order a loader
            # meets them in, which is all it has to pair them up by.
            emitted = []
            for mat in mat_order:
                if buckets[(0, mat)]:
                    f.write("usemtl %s\n" % mat)
                    f.writelines(ln for ln, _c in buckets[(0, mat)])
                    emitted += [c for _ln, c in buckets[(0, mat)]]
            if any(buckets[(1, m)] for m in mat_order):
                f.write("g obj%03d_attach\n" % oi)
                for mat in mat_order:
                    if buckets[(1, mat)]:
                        f.write("usemtl %s\n" % mat)
                        f.writelines(ln for ln, _c in buckets[(1, mat)])
                        emitted += [c for _ln, c in buckets[(1, mat)]]
                f.write("g obj%03d\n" % oi)
            if any(emitted):
                construct["obj%03d" % oi] = emitted
            vbase += np_
            n_objects += 1

    # The per-shape draw scale, beside the mesh. A renderer cannot size a
    # model without it (see load_world), and OBJ has nowhere to put it.
    scales = {"obj%03d" % oi: sc
              for oi, (nf, np_, _sf, _sp, sc, _bb) in enumerate(objs)
              if nf > 0 and np_ > 0}
    bboxes = {"obj%03d" % oi: bb
              for oi, (nf, np_, _sf, _sp, _sc, bb) in enumerate(objs)
              if nf > 0 and np_ > 0}
    with open(os.path.splitext(out_path)[0] + "_scales.json", "w") as f:
        json.dump({"units_per_cell": 256, "shift": 8, "scales": scales,
                   "bbox": bboxes,
                   "bbox_fields": "OBJS +0x20..+0x2b: min x, y, z, max x, y, z"},
                  f, indent=1, sort_keys=True)
    # FACS +0x3b per face, for every object that has any non-zero mask (the
    # buildings and their dressing): the construction stages. OBJ has nowhere
    # to put a per-face byte either.
    with open(os.path.splitext(out_path)[0] + "_construct.json", "w") as f:
        json.dump({"source": "FACS +0x3b; draw if mask & (1 << stage), frame "
                   "style if mask & (0x10 << stage) — FUN_00471c40",
                   "frame_tile": FRAME_TILE, "masks": construct}, f,
                  sort_keys=True)
    return (n_objects, n_faces, n_flat, n_skipped, n_anim, n_lit, n_keyed,
            n_fill, n_pick)


def load_anibl_records(data_dir):
    """data/ANIBL0-0.DAT — the animated texture blocks. One file, no per-world
    variants, so it applies to every world's meshes."""
    p = find_file(data_dir, "anibl0-0.dat")
    if not p:
        return None
    return popdata.load_anibl(p)


def convert_animation(objects_dir, out_path, anibl=None, fire=()):
    """Emit the morph/aniob tables as JSON for the engine and the test suite.

    Both are tiny and world-scoped, so one file holds every world. Keyed by
    the same suffix as the .obj files, so a consumer that has models0-2.obj
    looks up "0-2" here.
    """
    worlds = {}
    for suffix in SUFFIXES:
        entry = {}
        mp = find_file(objects_dir, "morph%s.dat" % suffix)
        if mp:
            entry["morph"] = [
                {"base": r["base"], "frames": r["frames"], "steps": r["steps"]}
                for r in popdata.load_morph(mp)
            ]
        ap = find_file(objects_dir, "aniob%s.dat" % suffix)
        if ap:
            entry["aniob"] = popdata.load_aniob(ap)
        if entry:
            worlds[suffix] = entry
    if not worlds:
        return None
    doc = {"worlds": worlds}
    n_blocks = 0
    if anibl:
        live = popdata.anibl_live(anibl)
        n_blocks = len(live)
        doc["texblocks"] = {
            # One advance per DRAWN FRAME (popTB.exe: executor 0x4ea0e0 called
            # unconditionally from the main loop at 0x4ba7c8), and the loop is
            # capped by "DrawFrameRateLimit", default 0x28 = 40 (set at
            # 0x4ba39e, clamped 12..60 at 0x4ba3c9/0x4ba3d6, deadline written
            # at 0x4ba699 and waited on at 0x4ba8ac). So the flames run at 40
            # Hz on a stock install.
            "advance_hz": 40,
            "records": [{"slot": r["slot"], "target": r["target"],
                         "frames": r["frames"]} for r in live],
            # Targets whose faces the engine draws with the mode-0x20 FIRE
            # rasteriser: a dst blend toward FIRE_BANKS[t>>4] at (t&15)/15,
            # unshaded (popTB.exe span 0x981478 — see FIRE_BANKS above). The
            # renderer gives these an alpha-blended unshaded material; their
            # atlas cells are baked in blend space by Atlas._bake_fire.
            "fire_targets": sorted(fire),
        }
    with open(out_path, "w") as f:
        json.dump(doc, f, indent=1, sort_keys=True)
    n_morph = sum(len(w.get("morph", [])) for w in worlds.values())
    n_aniob = sum(len(w.get("aniob", [])) for w in worlds.values())
    return len(worlds), n_morph, n_aniob, n_blocks


def main():
    tools_dir = os.path.dirname(os.path.abspath(__file__))
    game = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        tools_dir, "..", "oldgamefiles", "extracted")
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        tools_dir, "..", "gamedata", "models")
    game = os.path.abspath(game)
    objects_dir = os.path.join(game, "objects")
    if not os.path.isdir(objects_dir):
        print("No objects/ dir under %s" % game)
        print(__doc__)
        return 2
    data_dir = os.path.join(game, "data")
    out = os.path.abspath(out)
    os.makedirs(out, exist_ok=True)

    def page_paths(x):
        return (find_file(data_dir, "bl320-%s.dat" % x.lower()),
                find_file(data_dir, "pal0-%s.dat" % x.lower()))

    page, pal = page_paths(DEFAULT_PAGE)
    if not page or not pal:
        print("Missing data/BL320-%s.DAT or data/pal0-%s.dat under %s"
              % (DEFAULT_PAGE, DEFAULT_PAGE, game))
        return 2
    anibl = load_anibl_records(data_dir)
    anim_targets = set()
    fire = set()
    keyed = set()
    fire_cells = set()
    if anibl:
        for r in popdata.anibl_live(anibl):
            anim_targets.add(r["target"])
        fire = find_fire_targets(objects_dir, anim_targets)
        for r in popdata.anibl_live(anibl):
            # Fire cells are rewritten wholesale in blend space; only the
            # remaining animated blocks (windmill sail et al., ordinary draw
            # modes) keep the index-0 colour key.
            (fire_cells if r["target"] in fire else keyed).update(r["frames"])

    # The two draw modes wired 2026-08-04. Mode 0x04 needs its tiles keyed;
    # mode 0x01 needs one flat-colour material per palette index it names.
    keyed_tiles, fill_indices = scan_draw_modes(objects_dir)
    # A tile cannot be both: fire cells are rewritten wholesale in blend space,
    # which would throw the key away. Nothing in the shipped data does it, and
    # a future world that did would need deciding rather than silently losing.
    clash = keyed_tiles & fire_cells
    if clash:
        print("WARNING: PolyDrawMode 0x04/0x07 tiles %s are also ANIBL fire frames; "
              "the blend-space bake wins" % sorted(clash))
    keyed |= keyed_tiles - fire_cells

    palette = popdata.load_palette(pal)
    fill_colours = {i: tuple(palette[i]) for i in fill_indices}

    atlas = Atlas(page, pal, keyed_blocks=keyed, fire_blocks=fire_cells)
    tex_name = "texpage-%s.png" % DEFAULT_PAGE
    atlas.write(os.path.join(out, tex_name))
    write_mtl(os.path.join(out, MTL_NAME), tex_name, anim_targets, fill_colours)
    print("%-14s -> %s (%dx%d atlas, %d tiles + %dpx gutter, %d keyed texels "
          "in %d blocks [%d animated + %d PolyDrawMode 0x04/0x07: %s], %d fire "
          "texels in %d blend-space blocks, %d flat-fill colours) + %s"
          % ("BL320-%s.DAT" % DEFAULT_PAGE, tex_name, atlas.w, atlas.h,
             popdata.TEX_COUNT, atlas.gutter, atlas.keyed, len(keyed),
             len(keyed) - len(keyed_tiles - fire_cells),
             len(keyed_tiles - fire_cells), sorted(keyed_tiles),
             atlas.fired, len(fire_cells), len(fill_colours), MTL_NAME))

    if "--all-pages" in sys.argv:
        n = 0
        for x in PAGE_SUFFIXES:
            if x == DEFAULT_PAGE:
                continue
            p, q = page_paths(x)
            if not p or not q:
                continue
            Atlas(p, q, keyed_blocks=keyed, fire_blocks=fire_cells).write(
                os.path.join(out, "texpage-%s.png" % x))
            n += 1
        print("%-14s -> %d extra themed pages (texpage-<X>.png)" % ("", n))

    any_done = False
    for suffix in SUFFIXES:
        dst = os.path.join(out, "models%s.obj" % suffix)
        res = convert(objects_dir, suffix, dst, atlas, anim_targets,
                      fill_indices)
        if res is None:
            continue
        any_done = True
        (n_objects, n_faces, n_flat, n_skipped, n_anim, n_lit, n_keyed,
         n_fill, n_pick) = res
        print("%-14s -> %s (%d objects, %d faces, %d untextured, %d animated, "
              "%d fullbright, %d keyed, %d flat-fill, %d pick-only, %d skipped)"
              % ("*%s.dat" % suffix, os.path.basename(dst),
                 n_objects, n_faces, n_flat, n_anim, n_lit, n_keyed, n_fill,
                 n_pick, n_skipped))
    if not any_done:
        print("No objs/facs/pnts triples found in %s" % objects_dir)
        return 1

    anim = convert_animation(objects_dir, os.path.join(out, "animation.json"),
                             anibl, fire)
    if anim:
        n_worlds, n_morph, n_aniob, n_blocks = anim
        print("%-14s -> animation.json (%d worlds, %d morph entries, "
              "%d aniob sequences, %d animated texture blocks)"
              % ("morph/aniob", n_worlds, n_morph, n_aniob, n_blocks))

    if atlas.clamped:
        print("\n%d face UV axes spanned >1 tile and were clamped "
              "(repeats cannot be baked into an atlas)." % atlas.clamped)
    print("\nOpen in Blender: File > Import > Wavefront (.obj)")
    print("Set the texture's interpolation to Closest for crisp 32x32 texels.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
