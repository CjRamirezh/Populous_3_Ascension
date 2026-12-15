# ASCENSION MESHY PER-TRIBE BUILDINGS (OURS) - fits a Meshy model of its OWN
# for each tribe's buildings and dwellings, and writes one glb per set holding
# four tribe nodes. The original gives every tribe its own shape for these
# (guard tower obj117..120, spy hut obj129..132, ...); the first Meshy set drew
# one model recoloured per tribe (fit_meshy_buildings.py; that set, the first
# small hut (fit_meshy_hut.py) and the dome hut (hut_tribes) are retired from
# gamedata/, see git history). Our own assets: exempt from
# CLAUDE.md rule 3 for now; the raw Meshy models are kept locally
# (ascension/meshy/README.md, .gitignore). Blender 5.0.1, ~4 min:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/fit_meshy_tribes.py
#
#   env TRIBES_ONLY=spyhut_tribes,guardtower_tribes   fit only these sets
#
# Writes, per set <set> (guardtower_tribes, spyhut_tribes, dwelling1_small_tribes...):
#   ascension_data/models/<set>_meshy.glb   one node per tribe that has a
#        model, named after THAT tribe's original ("obj117".."obj120"), each with
#        its own material "<set>_t<k>_tribe" (2048^2 JPEG albedo), COLOR_0 = 1
#   ascension_data/models/<set>_t<k>_tribe_normal.png   1024^2 OBJECT-space
#        normal map in the game frame, per tribe
#   ascension_data/models/<set>_meshy.json   "tribes" (the four tribes'
#        paint colours, texpage-0's emblem tiles, as every Meshy building),
#        mask_lo/hi, and "per_tribe": one entry per tribe (null where no model
#        exists yet) with that model's paint luma range, fit and checks
#
# THE FIT (fit_meshy_buildings.fit, opts "plain"): each tribe's model goes into
# ITS original's frame - a half-turn about the vertical (every one of these
# Meshy models has its door toward Blender -Y = game +z; the decoded door
# points sit on game -z), one horizontal scale onto the original's footprint
# box, height the original's, except where Meshy's proportions would be
# distorted by more than H_CLAMP (0.8..1.25): then the axis that would leave the
# original's box is reduced, so the model always stands INSIDE it. Meshy's
# paint is kept as it is: these models are painted blue on purpose (woven
# panels, roof bands, glyph discs) and every blue texel takes the tribe colour
# through ASC_TRIBE_PANEL, so nothing is pulled under the mask and no glyph is
# re-baked.
#
import bpy, bmesh, os, sys, json, math, tempfile, shutil
import numpy as np
from mathutils import Matrix, Vector

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fit_meshy_buildings as FB    # noqa: E402  (its __main__ loop does not run)
import meshy_tone                   # noqa: E402  (the wood and thatch colour grade, numpy only)
import meshy_leaves                 # noqa: E402  (leaf clumps for the spy huts)

ROOT = FB.ROOT
OUT_DIR = FB.OUT_DIR
TMP = tempfile.mkdtemp(prefix="fit_tribes_")
CACHE = os.environ.get("PREFIT_CACHE", "")       # dev: keep the fitted files here, skip the fit next time

# set -> the blue model, the id step between tribes, and each tribe's Meshy
# source (folder, glb under ascension/meshy/) or None (no model yet)
SETS = {
    # The guard tower: every tribe's own model (guardtower_<tribe>_v1, a tall
    # waisted stone-and-plaster tower with a round lookout pod, a wide thatched
    # cone roof and a thatched door porch on a ring of rocks; 6.4-7.0M verts
    # raw, decimated and baked to ~6k by FB.lowpoly_bake). The porch faces
    # Blender -Y, so the usual half-turn puts it on game -z. Fitted "plain"
    # into each tribe's own original box (obj117..120).
    # PREVIOUS SOURCES (restore these four lines for the old towers, and drop
    # "opts"; the old fit had no lowpoly step):
    #   ("cine_tower_v1", "cine_tower_3d.glb"), ("tower_red_v1", "tower_red_3d.glb"),
    #   ("tower_yellow_v2", "tower_yellow_3d.glb"), ("tower_green_v2", "tower_green_3d.glb")
    # No thatch/wood grade (meshy_tone: value x0.72, saturation x0.8 on every warm
    # texel): lowpoly_bake itself keeps the colour (measured: matched surface
    # points read 0.99 of the raw texture), the grade was what left these murky.
    "guardtower_tribes": {"first": 117, "stride": 1, "opts": {"lowpoly": 6000}, "grade": False, "sources": [
        ("guardtower_blue_v1", "guardtower_blue_3d.glb"), ("guardtower_red_v1", "guardtower_red_3d.glb"),
        ("guardtower_yellow_v1", "guardtower_yellow_3d.glb"), ("guardtower_green_v1", "guardtower_green_3d.glb")]},
    # The guard tower, REMADE (Settings.tower_lookout "v2"): Meshy models with REAL
    # open lookout windows (guardtower_<tribe>_v2: 1.4M / 2.4M triangles raw, thin
    # lattice webbing inside thick frames), so no cavity or window cuts are needed.
    # Decimated like the others (voxel remesh to one closed shell, then collapse;
    # a collapse of the raw open shells tore the thatch into see-through
    # slivers), but with a vertex-group weight: FB.lowpoly_bake `band` = the
    # lookout's Blender-z range at weight 1, everything else at 0.5, so the
    # frames and webbing keep more of the 9,000 triangles. All four tribes are remade now (make_towers_v2.py's FALLBACK is empty). A tribe
    # with no source (None) would be filled from the v1 set. ADDING
    # ONE LATER IS ONE LINE: put its (folder, glb) in "sources" and its band in
    # "tribe_opts" (and drop it from FALLBACK in make_towers_v2.py).
    "guardtower_tribes_v2": {"first": 117, "stride": 1, "grade": False,
        "opts": {"lowpoly": 9000},
        "tribe_opts": [{"band": (0.08, 0.50, 0.5)}, {"band": (0.22, 0.58, 0.5)},
                       {"band": (0.10, 0.55, 0.5)}, {"band": (0.10, 0.50, 0.5)}],
        "sources": [
        ("guardtower_blue_v2", "Meshy_AI_Azure_Thatch_Watchtow_1108220835_texture.glb"),
        ("guardtower_red_v2", "Meshy_AI_Tribal_Watchtower_1108215335_texture.glb"),
        # yellow and green came as FBX + PNGs: tools/blender/convert_meshy_fbx.py made these glbs
        ("guardtower_yellow_v2", "Meshy_AI_Golden_Thatch_Watchtower_20261114_texture.glb"),
        ("guardtower_green_v2", "Meshy_AI_Verdant_Thatch_Watchtower_20261101_texture.glb")]},
    # The spy hut, second set (spyhut_<tribe>_v2/v3: leaf-thatched roundhouses with
    # painted tribe glyph panels, 11-19M verts raw, decimated and baked to ~6k by
    # FB.lowpoly_bake). They carry their own leaf thatch, so the added leaf clumps
    # of the first set (meshy_leaves.py, "leaves") are not used. Each is scaled
    # evenly onto its original's own depth (obj129 +-0.876, obj130 +-0.912,
    # obj131 +-0.813, obj132 +-0.884). The first set, to restore it: "leaves": True,
    # no opts, sources spyhut_blue_v2, spyhut_red_v1, spyhut_yellow_v1, spyhut_green_v1
    # (same file names, spyhut_<tribe>_3d.glb).
    # No thatch/wood grade either (see the guard tower): Meshy's own paint as it is.
    "spyhut_tribes": {"first": 129, "stride": 1, "grade": False, "opts": {
        "lowpoly": 6000, "span_z": (-0.876, 0.876), "tall": 1.0},
        # red's roof is squat for its depth: let its height reach the original's (tall 1.15)
        "tribe_opts": [{}, {"span_z": (-0.912, 0.912), "tall": 1.15}, {"span_z": (-0.813, 0.813)},
                       {"span_z": (-0.884, 0.884)}],
        "sources": [
        ("spyhut_blue_v3", "spyhut_blue_3d.glb"), ("spyhut_red_v2", "spyhut_red_3d.glb"),
        ("spyhut_yellow_v2", "spyhut_yellow_3d.glb"), ("spyhut_green_v2", "spyhut_green_3d.glb")]},
    # The boat hut: blue's own model (boathut_blue_v3, ~2M faces raw, decimated
    # and baked to ~8k by FB.lowpoly_bake). Its bay faces Blender -Y = game +z
    # and its door +Y = game -z already, so NO half-turn; the whole z extent
    # (hut + plank ramp) goes onto obj121's box, z -1.683..+1.85 (the original's
    # back to just short of the launch cell, whose centre, where boats appear, is
    # z 2.0). It has its own bay and ramp, so no add_boathut_slip. Other tribes
    # keep the first Meshy boat hut until their models exist.
    "boathut_tribes": {"first": 121, "stride": 1, "opts": {
        "lowpoly": 8000, "no_turn": True, "span_z": (-1.683, 1.85), "tall": 1.15},
        # each tribe's original has its own footprint: the back of the box
        # (obj122 -1.609, obj123 -1.545, obj124 -1.683) is where its model's door side goes
        # art direction: no thatch/wood grade (yellow's roof is the colour to
        # aim for as Meshy painted it), and the other roofs matched to it
        "grade": False, "roof_ref": "obj123",
        "tribe_opts": [{}, {"span_z": (-1.609, 1.85)}, {"span_z": (-1.545, 1.85)}, {"span_z": (-1.683, 1.85)}],
        # red: boathut_red_v1 as Meshy made it (it has its door); green:
        # boathut_green_v2_door, Meshy's model plus a door slab and plank floor
        # (tools/blender/add_boathut_door.py). Yellow: boathut_yellow_v2 as exported (door and floor included).
        "sources": [
        ("boathut_blue_v3", "boathut_blue_v3_raw.glb"), ("boathut_red_v1", "boathut_red_3d.glb"),
        ("boathut_yellow_v2", "boathut_yellow_v2_3d.glb"), ("boathut_green_v2", "boathut_green_v2_door.glb")]},
    # The warrior hut: yellow's own model (warriorhut_yellow_v1, a C-shaped walled
    # compound, ~145 MB raw, decimated and baked by FB.lowpoly_bake). Its open
    # front (the gap between the spike clusters, a path to the arched hall door)
    # faces game +z once baked and imported (checked by render: fitted without the
    # turn it opened away from obj143's door side), so the usual half-turn puts
    # the opening on game -z with the tower at the back on -x, as obj143 has them.
    # Fitted to obj143's whole
    # footprint (z -1.381..1.381) and height (the Meshy model is squat, 0.877 of
    # a 1.9 plan: `tall` lets the height reach the original's). Its yellow glyph,
    # tower band and shields are Meshy's own paint ("plain": no discs re-baked),
    # no thatch/wood grade. Red, green and blue (warriorhut_blue_v1, obj141's
    # depth +-1.456 in the original's frame) have their own models likewise.
    "warriorhut_tribes": {"first": 141, "stride": 1, "opts": {
        # tall 1.0: scaled evenly (height never above the footprint's scale),
        # so the compound keeps Meshy's low, wide proportions
        "lowpoly": 12000, "span_z": (-1.381, 1.381), "tall": 1.0},
        # thatch moment-matched to the yellow boat hut's roof (match_roofs_to_glb)
        "grade": False, "roof_glb": ("boathut_tribes_meshy.glb", "obj123"),
        # each original's own footprint depth (obj142 +-1.462, obj143 +-1.381,
        # obj144 +-1.460); red and green share yellow's layout and orientation
        "tribe_opts": [{"span_z": (-1.456, 1.456)}, {"span_z": (-1.462, 1.462)}, {}, {"span_z": (-1.460, 1.460)}],
        "sources": [("warriorhut_blue_v1", "warriorhut_blue_3d.glb"), ("warriorhut_red_v1", "warriorhut_red_3d.glb"),
                    ("warriorhut_yellow_v1", "warriorhut_yellow_3d.glb"),
                    ("warriorhut_green_v1", "warriorhut_green_3d.glb")]},
    # The temple: blue's own model (temple_blue_v1, a walled hall with a thatched
    # entrance porch, ~3.2M faces / 102 MB raw, decimated and baked to ~12k by
    # FB.lowpoly_bake). Its porch is at Blender -Y; the usual half-turn puts it on
    # game -z where obj133's door is. Scaled evenly onto obj133's whole depth
    # (z -2.319..2.319; tall 1.0: height never above that scale). Blue crosses and
    # the roof-cap band are Meshy's blue paint (-> tribe colour through the mask);
    # the red banners stay red. Thatch matched to the yellow boat hut's roof.
    # Red, yellow and green have their own models too (temple_<tribe>_v1, the
    # tribe's paint kept as Meshy made it: only blue paint takes the tribe
    # colour, and each model is drawn for its own tribe only), each fitted to its
    # original's own depth (obj134 +-1.848, obj135 +-1.880, obj136 +-2.212).
    "temple_tribes": {"first": 133, "stride": 1, "opts": {
        "lowpoly": 12000, "span_z": (-2.319, 2.319), "tall": 1.0},
        "grade": False, "roof_glb": ("boathut_tribes_meshy.glb", "obj123"),
        "tribe_opts": [{}, {"span_z": (-1.848, 1.848)}, {"span_z": (-1.880, 1.880)},
                       {"span_z": (-2.212, 2.212)}],
        "sources": [("temple_blue_v1", "temple_blue_3d.glb"), ("temple_red_v1", "temple_red_3d.glb"),
                    ("temple_yellow_v1", "temple_yellow_3d.glb"), ("temple_green_v1", "temple_green_3d.glb")]},
    # The firewarrior hut: every tribe's own model (firewarriorhut_<tribe>_v1, a
    # palisade ring with thatched turrets round a central tower - blue's with a
    # flat hex roof, as obj137 has; 1-3.4M faces raw, decimated and baked to ~12k
    # by FB.lowpoly_bake). Each gate faces Blender -Y, so the usual half-turn puts
    # it on game -z where the originals' doors are. Scaled evenly onto each
    # original's depth (obj137 +-1.851, obj138 +-1.853, obj139 +-1.851, obj140
    # +-1.921; tall 1.0, so the low compound keeps Meshy's proportions). Blue's
    # glyph panels are Meshy's blue paint (-> tribe colour); the red corner
    # banners stay red on every tribe, as the originals have them.
    "firewarriorhut_tribes": {"first": 137, "stride": 1, "opts": {
        "lowpoly": 12000, "span_z": (-1.851, 1.851), "tall": 1.0},
        "grade": False, "roof_glb": ("boathut_tribes_meshy.glb", "obj123"),
        "tribe_opts": [{}, {"span_z": (-1.853, 1.853)}, {}, {"span_z": (-1.921, 1.921)}],
        "sources": [("firewarriorhut_blue_v1", "firewarriorhut_blue_3d.glb"),
                    ("firewarriorhut_red_v1", "firewarriorhut_red_3d.glb"),
                    ("firewarriorhut_yellow_v1", "firewarriorhut_yellow_3d.glb"),
                    ("firewarriorhut_green_v1", "firewarriorhut_green_3d.glb")]},
    # The balloon hut: every tribe's own model (balloonhut_<tribe>_v1, decimated
    # and baked by FB.lowpoly_bake), fitted onto the originals' whole depth (all
    # four obj125..obj128 span z +-2.538: a 5.06-deep launch pen, 1.46-1.80
    # tall). Green's is the mostly plain wooden lodge.
    "balloonhut_tribes": {"first": 125, "stride": 1, "opts": {
        "lowpoly": 12000, "span_z": (-2.538, 2.538), "tall": 1.0},
        "grade": False, "roof_glb": ("boathut_tribes_meshy.glb", "obj123"),
        "sources": [("balloonhut_blue_v1", "balloonhut_blue_3d.glb"), ("balloonhut_red_v1", "balloonhut_red_3d.glb"),
                    ("balloonhut_yellow_v1", "balloonhut_yellow_3d.glb"), ("balloonhut_green_v1", "balloonhut_green_3d.glb")]},
    # THE DESIGN-1 DWELLINGS (the playtester's "Design 1": three Meshy models, variant 0 of
    # `145 + variant*12 + tribe*3 + size`). One set per SIZE, each a node per tribe
    # (first = 145 + size, stride 3); every model is painted blue,
    # so each is BLUE's (tribe 0) and the other tribes keep theirs. Size by
    # proportion against obj145..147 (all three originals stand in the same
    # +-1.466 yard; small = one round hut, medium = one wider hut under a broad
    # lobed roof, large = two huts side by side): the Hearthstead (one round hut
    # on a hearth court) is the small, the Chieftain Hut (one wide hall) the
    # medium, the Twin Totem Huts the large. Each is 0.8-3M faces raw, decimated
    # and baked by FB.lowpoly_bake. The door faces Blender -Y, so the usual
    # half-turn puts it on game -z. The yard's z extent (the Meshy yard is
    # narrower than square) goes onto the original's +-1.466, one scale both ways
    # so a round hut stays round; height the original's, at most `tall` x that.
    # Meshy's paint as it is: no thatch/wood grade.
    "dwelling1_small_tribes": {"first": 145, "stride": 3, "opts": {
        "lowpoly": 9000, "span_z": (-1.466, 1.466), "tall": 1.15}, "grade": False, "sources": [
        ("dwelling_blue_design1_v3", "Meshy_AI_Thatched_Tribal_Hut_C_1102225400_texture.glb"),
        ("dwelling_red_design1_v1", "Meshy_AI_Tribal_Hut_Enclosure_1102142925_texture (1).glb"),
        ("dwelling_yellow_v1", "Meshy_AI_Thatched_Tribal_Hut_E_1102114957_texture.glb"),
        ("dwelling_green_design1_v1", "Meshy_AI_Thatched_Tribal_Hut_w_1101230226_texture.glb")],
        "tribe_opts": [{}, {}, {}, {"span_z": (-1.451, 1.451), "tall": 1.25}]},
    "dwelling1_medium_tribes": {"first": 146, "stride": 3, "opts": {
        "lowpoly": 11000, "span_z": (-1.466, 1.466), "tall": 1.15}, "grade": False, "sources": [
        ("dwelling_blue_design1_v3", "Meshy_AI_Tribal_Hut_Enclosure_1102225407_texture.glb"),
        ("dwelling_red_design1_v1", "Meshy_AI_Thatched_Tribal_Hut_w_1102143000_texture (1).glb"),
        ("dwelling_yellow_v1", "Meshy_AI_Thatched_Tribal_Hut_1102114945_texture.glb"),
        ("dwelling_green_design1_v1", "Meshy_AI_Thatched_Village_Hut_1101230235_texture.glb")],
        "tribe_opts": [{}, {"span_z": (-1.42, 1.42)}, {}, {"span_z": (-1.451, 1.451), "tall": 1.25}]},
    "dwelling1_large_tribes": {"first": 147, "stride": 3, "opts": {
        # REMADE large (dwelling_design1_v2: thin rail fence, doorway fixed, one front fence
        # opening). It is low (0.79 tall for a 1.9 yard), so `tall` 1.4 lets its height reach
        # ~0.93 of obj147's. The first large, to restore it: dwelling_design1_v1,
        # Meshy_AI_Twin_Totem_Huts_1101213106_texture.glb, "tall" 1.25.
        "lowpoly": 12500, "span_z": (-1.466, 1.466), "tall": 1.4}, "grade": False, "sources": [
        # RED's slot: the Twin Thatched Tribal hut with its wall glyphs repainted
        # (tools/blender/fix_red_hut_glyphs.py made _texture_fixed.glb from the _texture.glb beside it).
        ("dwelling_blue_design1_v3", "Meshy_AI_Twin_Thatch_Tribal_Hu_1102225414_texture.glb"), ("dwelling_red_design1_v1", "Meshy_AI_Twin_Thatched_Tribal__1102152113_texture_fixed.glb"),
        ("dwelling_yellow_v1", "Meshy_AI_Sunflower_Thatched_Vi_1102115025_texture.glb"),
        ("dwelling_green_design1_v1", "Meshy_AI_Twin_Thatch_Huts_1101230248_texture.glb")],
        "tribe_opts": [{}, {}, {}, {"span_z": (-1.451, 1.451), "tall": 1.3}]},
    # THE DESIGN-2 DWELLINGS (the playtester's "Design 2": variant 1, `157 + tribe*3 + size`),
    # the same way as Design 1 above: one set per size, blue's model only (all three
    # are painted blue). The originals' variant 1 grows steeply with size
    # (obj157/158/159 stand 1.48 / 1.98 / 2.78 tall in the same +-1.466 yard): the
    # Tribal Hut Turnaround (one cone-roofed hut in a rail compound) is the small, the
    # Twin Thatch Hut Compound (a big cone and a smaller one) the medium, the Mushroom
    # Manor (three huts and a spire) the large, as Mushroom_Manor_gate_closed.glb (its side fence
    # opening closed by tools/blender/close_dwelling_side_gate.py). These are the REMADE design 2 (thin open
    # rail fence, dwelling_design2_v2); the first (picket) design 2 is superseded. Fitted "plain" (no span_z): one
    # horizontal scale onto the original's box, the height the original's, the squat
    # ones' yard narrower where their proportions would be squashed past H_CLAMP.
    "dwelling2_small_tribes": {"first": 157, "stride": 3, "opts": {"lowpoly": 9000}, "grade": False, "sources": [
        ("dwelling_design2_v2", "Meshy_AI_Tribal_Hut_Turnaround_1101222007_texture.glb"),
        ("dwelling_red_design2_v1", "Meshy_AI_Tribal_Thatched_Hut_E_1102140405_texture.glb"),
        ("dwelling_yellow_v1", "Meshy_AI_Thatched_Tribal_Hut_1102115003_texture.glb"),
        ("dwelling_green_design2_v1", "Meshy_AI_Thatched_Tribal_Hut_1101230357_texture.glb")]},
    "dwelling2_medium_tribes": {"first": 158, "stride": 3, "opts": {"lowpoly": 12000}, "grade": False, "sources": [
        ("dwelling_design2_v2", "Meshy_AI_Twin_Thatch_Hut_Compo_1101222015_texture.glb"),
        ("dwelling_red_design2_v1", "Meshy_AI_Twin_Thatch_Tribal_Hu_1102140209_texture.glb"),
        ("dwelling_yellow_v1", "Meshy_AI_Twin_Thatch_Hut_Compo_1102115030_texture.glb"),
        ("dwelling_green_design2_v1", "Meshy_AI_Thatched_Turtle_Hut_V_1101230406_texture.glb")]},
    "dwelling2_large_tribes": {"first": 159, "stride": 3, "opts": {"lowpoly": 12500}, "grade": False, "sources": [
        ("dwelling_design2_v2", "Mushroom_Manor_gate_closed.glb"),
        ("dwelling_red_design2_v1", "Meshy_AI_Tribal_Thatched_Hut_C_1102140217_texture.glb"),
        ("dwelling_yellow_v1", "Meshy_AI_Tribal_Thatched_Hut_C_1102115014_texture.glb"),
        ("dwelling_green_design2_v1", "Meshy_AI_Thatchwood_Totem_Hous_1101230413_texture.glb")]},
    # THE DESIGN-3 DWELLINGS (the playtester's "Design 3": variant 2, `169 + tribe*3 + size`), as
    # Design 2, with a THIN OPEN RAIL FENCE (two-rail post fence) instead of the picket
    # yards. Tribal Hut A (one round hut and a stone chimney) is the small (obj169,
    # 1.48 tall), the Thatchstone Tribal Hut (a main hut with a lower side wing) the
    # medium (obj170, 1.48 but wider-roofed), the Thatched Hearthstead (a long hall with
    # two roof turrets) the large (obj171, 1.99). Nothing here is tuned to a fence.
    "dwelling3_small_tribes": {"first": 169, "stride": 3, "opts": {"lowpoly": 9000}, "grade": False, "sources": [
        ("dwelling_design3_v1", "Meshy_AI_Thatched_Tribal_Hut_A_1101220036_texture.glb"),
        ("dwelling_red_design3_v1", "Meshy_AI_Thatched_Tribal_Hut_1102142103_texture.glb"),
        ("dwelling_yellow_v1", "Meshy_AI_Thatched_Sunflower_Hu_1102115010_texture.glb"),
        ("dwelling_green_design3_v1", "Meshy_AI_Thatchwood_Enclosure_1101231409_texture.glb")]},
    "dwelling3_medium_tribes": {"first": 170, "stride": 3, "opts": {"lowpoly": 11000}, "grade": False, "sources": [
        ("dwelling_design3_v1", "Meshy_AI_Thatchstone_Tribal_Hu_1101220045_texture.glb"),
        ("dwelling_red_design3_v1", "Meshy_AI_Tribal_Thatched_Hut_A_1102140202_texture.glb"),
        ("dwelling_yellow_v1", "Meshy_AI_Thatched_Sunflower_Hu_1102115020_texture.glb"),
        ("dwelling_green_design3_v1", "Meshy_AI_Thatched_Tribal_Hut_M_1101231418_texture.glb")]},
    "dwelling3_large_tribes": {"first": 171, "stride": 3, "opts": {"lowpoly": 12500}, "grade": False, "sources": [
        ("dwelling_design3_v1", "Meshy_AI_Thatched_Hearthstead_1101220054_texture.glb"),
        ("dwelling_red_design3_v1", "Meshy_AI_Tribal_Thatched_Hut_C_1102142134_texture.glb"),
        ("dwelling_yellow_v1", "Meshy_AI_Sunfire_Tribal_Hut_1102115042_texture.glb"),
        ("dwelling_green_design3_v1", "Meshy_AI_Thatched_Woodland_Hut_1101231425_texture.glb")]},
    # GREEN (tribe 3: `145 + variant*12 + 9 + size`, obj154-156 / 166-168 / 178-180) is the
    # fourth source of each of the nine sets above: its own Meshy models
    # (dwelling_green_design1..3_v1, painted green, a front fence gate in line with the
    # door, darker grey-brown thatch than blue's - left as Meshy painted it, no grade).
    # Sizes by silhouette against blue's sets and the originals' proportions: design 1
    # small / medium / large = Thatched Tribal Hut w (0.96 tall for a 1.9 yard), Village
    # Hut (one low hall), Twin Thatch Huts; design 2 = Tribal Hut, Turtle Hut, Totem House
    # (0.85 / 1.06 / 1.49 tall, rising as the originals' 1.39 / 1.88 / 2.63 do); design 3 =
    # Thatchwood Enclosure, Tribal Hut M, Woodland Hut (0.93 / 0.91 / 1.15 against 1.66 / 1.66 / 2.18).
}


def src_path(folder, glb):
    for base in (os.path.join(ROOT, "ascension", "meshy"), os.path.join(FB.MAIN, "ascension", "meshy")):
        p = os.path.join(base, folder, glb)
        if os.path.exists(p):
            return p
    raise FileNotFoundError(folder + "/" + glb)


def grade_albedo(ob):
    """Tone the object's albedo (meshy_tone.grade: yellow-orange wood and
    thatch only, the tribe-blue range and the glyph discs untouched)."""
    nt = ob.active_material.node_tree
    img = next(n.image for n in nt.nodes if n.type == "TEX_IMAGE" and n.image is not None
               and n.image.colorspace_settings.name == "sRGB")      # the albedo (the glb's other is non-colour)
    A = FB.image_px(img).copy()
    A[..., :3] = meshy_tone.grade(A[..., :3])
    img.pixels.foreach_set(A.ravel())
    img.update()


def roof_texels(ob):
    """(albedo image, boolean mask of the texels the roof faces cover): faces
    that face up (normal z > 0.35, Blender z up) above 55% of the height - the
    thatch above the eave. Rasterised from each face's UV triangle(s)."""
    me = ob.data
    nt = ob.active_material.node_tree
    img = next(n.image for n in nt.nodes if n.type == "TEX_IMAGE" and n.image is not None
               and n.image.colorspace_settings.name == "sRGB")
    w, h = img.size
    uv = me.uv_layers.active.data
    zmax = max(v.co.z for v in me.vertices)
    mask = np.zeros((h, w), bool)
    for p in me.polygons:
        if not (p.normal.z > 0.35 and p.center.z > 0.55 * zmax):
            continue
        L = [np.array([uv[l].uv[0] * w, uv[l].uv[1] * h]) for l in p.loop_indices]
        for i in range(1, len(L) - 1):
            a, b, c = L[0], L[i], L[i + 1]
            x0, x1 = int(max(0, min(a[0], b[0], c[0]))), int(min(w - 1, max(a[0], b[0], c[0])))
            y0, y1 = int(max(0, min(a[1], b[1], c[1]))), int(min(h - 1, max(a[1], b[1], c[1])))
            if x1 < x0 or y1 < y0:
                continue
            xs, ys = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
            d = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
            if abs(d) < 1e-9:
                continue
            l1 = ((b[1] - c[1]) * (xs - c[0]) + (c[0] - b[0]) * (ys - c[1])) / d
            l2 = ((c[1] - a[1]) * (xs - c[0]) + (a[0] - c[0]) * (ys - c[1])) / d
            ins = (l1 >= -0.02) & (l2 >= -0.02) & (1 - l1 - l2 >= -0.02)
            mask[y0:y1 + 1, x0:x1 + 1] |= ins
    return img, mask


def match_roofs(obs_by_model, ref_model):
    """Art direction: every boat hut's thatch takes the REFERENCE tribe's
    (yellow's) roof colour - per-channel mean and spread of its roof texels,
    matched on the roofs only (walls, glyphs and wood are left as painted).
    Returns {model: (before, after)} mean RGB 0..255 of each roof."""
    ref_img, ref_mask = roof_texels(obs_by_model[ref_model])
    R = FB.image_px(ref_img)[..., :3][ref_mask]
    tm, ts = R.mean(0), R.std(0)
    out = {}
    for model, ob in obs_by_model.items():
        img, mask = roof_texels(ob)
        A = FB.image_px(img).copy()
        T = A[..., :3][mask]
        before = T.mean(0) * 255
        if model != ref_model:
            A[..., :3][mask] = np.clip((T - T.mean(0)) / np.maximum(T.std(0), 1e-4) * ts + tm, 0, 1)
            img.pixels.foreach_set(A.ravel())
            img.update()
        out[model] = (before.round(1).tolist(), (A[..., :3][mask].mean(0) * 255).round(1).tolist())
    return out


def match_roofs_to_glb(obs, glb, node):
    """Art direction for a set whose own tribes are not the reference: the
    thatch (roof texels, minus saturated paint - the tower's yellow band) of
    each object takes the per-channel mean and spread of node `node` of the
    finished glb `glb` (the yellow boat hut's roof). Returns the reference's
    mean and {model: (before, after)} means, RGB 0..255."""
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=glb)
    new = [o for o in bpy.data.objects if o not in before and o.type == "MESH"]
    ref = next(o for o in new if o.name.startswith(node))
    ref_img, ref_mask = roof_texels(ref)
    R = FB.image_px(ref_img)[..., :3][ref_mask]
    tm, ts = R.mean(0), R.std(0)
    out = {}
    for ob in obs:
        img, mask = roof_texels(ob)
        A = FB.image_px(img).copy()
        mx, mn = A[..., :3].max(-1), A[..., :3].min(-1)
        sat = (mx - mn) / np.maximum(mx, 1e-4)
        mask = mask & (sat < 0.55)               # thatch only: the band's yellow is paint
        T = A[..., :3][mask]
        b = T.mean(0) * 255
        A[..., :3][mask] = np.clip((T - T.mean(0)) / np.maximum(T.std(0), 1e-4) * ts + tm, 0, 1)
        img.pixels.foreach_set(A.ravel())
        img.update()
        out[ob.name] = (b.round(1).tolist(), (A[..., :3][mask].mean(0) * 255).round(1).tolist(),
                        int(mask.sum()))
    for o in new:
        bpy.data.objects.remove(o, do_unlink=True)
    return {"reference": node, "reference_mean_rgb": (tm * 255).round(1).tolist(), "per_model": out}


def merge(name, parts, info, grade=True, roof_ref=None, roof_glb=None):
    """Import each tribe's fitted glb, name its node after that tribe's
    original, and write them as one glb."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    obs = []
    for model, path in parts:
        before = set(bpy.data.objects)
        bpy.ops.import_scene.gltf(filepath=path)
        new = [o for o in bpy.data.objects if o not in before and o.type == "MESH"]
        assert len(new) == 1
        ob = new[0]
        ob.name = model
        ob.data.name = model
        if grade:
            grade_albedo(ob)
        obs.append(ob)
    if roof_glb:
        info["roof_match"] = match_roofs_to_glb(obs, os.path.join(OUT_DIR, roof_glb[0]), roof_glb[1])
        print("ROOF_MATCH", info["roof_match"])
    elif roof_ref:
        info["roof_match"] = {"reference": roof_ref, "roof_mean_rgb_before_after":
                              match_roofs({o.name: o for o in obs}, roof_ref)}
        print("ROOF_MATCH", info["roof_match"])
    info["tone_grade"] = {"strength": meshy_tone.GRADE_STRENGTH, "sat_gain": meshy_tone.SAT_GAIN,
                          "val_gain": meshy_tone.VAL_GAIN, "hue_shift": meshy_tone.HUE_SHIFT}
    FB.select_only(obs, obs[0])
    out = os.path.join(OUT_DIR, name + "_meshy.glb")
    bpy.ops.export_scene.gltf(filepath=out, use_selection=True, export_format="GLB",
                              export_yup=True, export_apply=False, export_texcoords=True,
                              export_normals=True, export_tangents=False,
                              export_materials="EXPORT",
                              export_image_format="JPEG", export_jpeg_quality=88,
                              export_vertex_color="NAME", export_vertex_color_name="Col",
                              export_all_vertex_colors=False)
    json.dump(info, open(os.path.join(OUT_DIR, name + "_meshy.json"), "w"), indent=1)
    print("TRIBES_SET %s nodes %s glb=%d" % (name, [m for m, _ in parts], os.path.getsize(out)))


def add_leaves(glb, k, out_nrm):
    """Open a fitted tribe glb, add its leaf clumps (meshy_leaves.py: geometry,
    the albedo's leaf strip, the normal map's) and write it back."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    ob = FB.import_glb(glb)
    added = meshy_leaves.add_leaves(ob, k, out_nrm)
    FB.select_only([ob], ob)
    bpy.ops.export_scene.gltf(filepath=glb, use_selection=True, export_format="GLB",
                              export_yup=True, export_apply=False, export_texcoords=True,
                              export_normals=True, export_tangents=False,
                              export_materials="EXPORT",
                              export_image_format="JPEG", export_jpeg_quality=88,
                              export_vertex_color="NAME", export_vertex_color_name="Col",
                              export_all_vertex_colors=False)
    return added


def fit_building(name, cfg, tribes, smoke):
    parts = []
    per = []
    for k, sv in enumerate(cfg["sources"]):
        model = "obj%03d" % (cfg["first"] + cfg["stride"] * k)
        if sv is None:
            per.append(None)
            continue
        mat = "%s_t%d_tribe" % (name, k)
        out_glb = os.path.join(TMP, "%s_t%d.glb" % (name, k))
        out_json = os.path.join(TMP, "%s_t%d.json" % (name, k))
        out_nrm = os.path.join(OUT_DIR, mat + "_normal.png")
        cached = [os.path.join(CACHE, os.path.basename(p)) for p in (out_glb, out_json, out_nrm)] if CACHE else []
        if CACHE and all(os.path.exists(c) for c in cached):
            # a dev loop on what comes after the fit (the leaves): reuse the fitted files
            for c, dst in zip(cached, (out_glb, out_json, out_nrm)):
                shutil.copy(c, dst)
            r = {"glb": out_glb, "json": out_json, "tris": json.load(open(out_json))["tris_fit"]}
        else:
            r = FB.fit(name, (cfg["first"], sv[0], sv[1], None, None), tribes, smoke, {
                "model": model, "src": src_path(*sv), "matname": mat, "plain": True,
                "out_glb": out_glb, "out_json": out_json, **cfg.get("opts", {}),
                **cfg.get("tribe_opts", [{}] * 4)[k]})
            if CACHE:
                os.makedirs(CACHE, exist_ok=True)
                jj = json.load(open(out_json))
                jj["tris_fit"] = r["tris"]
                json.dump(jj, open(out_json, "w"))
                for c, src_ in zip(cached, (out_glb, out_json, out_nrm)):
                    shutil.copy(src_, c)
        j = json.load(open(r["json"]))
        j["tris"] = r["tris"]
        if cfg.get("leaves"):
            j["leaf_tris"] = add_leaves(r["glb"], k, os.path.join(OUT_DIR, mat + "_normal.png"))
            j["tris"] += j["leaf_tris"]
        j.pop("tribes", None)
        j.pop("tone_grade", None)
        j.pop("tris_fit", None)
        per.append(j)
        parts.append((model, r["glb"]))
    info = {"set": name, "models": ["obj%03d" % (cfg["first"] + cfg["stride"] * k) for k in range(4)],
            "mask_lo": FB.MASK_LO, "mask_hi": FB.MASK_HI, "tribes": tribes, "per_tribe": per}
    merge(name, parts, info, grade=cfg.get("grade", True), roof_ref=cfg.get("roof_ref"),
          roof_glb=cfg.get("roof_glb"))


smoke = json.load(open(FB.SMOKE))
bpy.ops.wm.read_factory_settings(use_empty=True)
TRIBES = FB.tribe_colours()
only = [t.strip() for t in os.environ.get("TRIBES_ONLY", "").split(",") if t.strip()]
for name, cfg in SETS.items():
    if only and name not in only:
        continue
    fit_building(name, cfg, TRIBES, smoke)
print("TRIBES_OK")
