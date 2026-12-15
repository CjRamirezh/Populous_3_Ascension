extends RefCounted
#
# THE ASCENSION MODEL CATALOGUE (OURS): what the Ascension page's MODEL VIEWER
# (ui/ModelViewer.gd) lists, and which look keys choose a variant for each
# FAMILY of models, per tribe where the models are owned. Nothing here exists in
# the original; the Faithful edition never builds a viewer.
#
# Two tables, both data:
#
#   FAMILIES  one line per family of Ascension models that share a look key:
#             {mode_key, variants, names, tribe_keys, tribe_mode, aliases}.
#             `mode_key` is the family's Settings look key; its value is one of
#             `variants` (every model of the family draws that variant),
#             "original" (the decoded models - the Faithful look), or
#             `tribe_mode` ("tribe") when the family has `tribe_keys`: then each
#             tribe's key (blue, red, yellow, green - owner 0..3) names its
#             variant. `aliases` maps other mode values onto a variant (the
#             talon's "ascension" is its "carved" design).
#
#   ENTRIES   one line per model the viewer shows: {id, label, group, family,
#             kind, model[, frames]}. `kind` says how the two sides are built:
#               dwelling  model = the tribe-0 id; the tribe's original is
#                         model + 3*tribe (SetBuildingShape's 145 + variant*12 +
#                         tribe*3 + size, docs/formats/models.md)
#               talon     obj030, one model whose tile 194 + owner the loader
#                         re-skins per tribe
#               tree      an unowned model, one per id
#               monument  a morph model (base + keyframes as blend shapes)
#               meshy_building  one of the seven Meshy non-dwelling buildings
#                         (render/AscensionModels.gd MESHY_BUILDINGS): model =
#                         the blue id, the tribe's original is model + tribe;
#                         the variant is a hut_model-style choice read by
#                         AscensionModels.meshy_building_mesh
#               glb       a model whose Ascension variants are plain glb files
#                         ({variant: path} in "glbs", node = the model's name,
#                         `tribe_stride` > 0 when one original id per tribe),
#                         read by AscensionModels.glb_node_mesh. The shape for a
#                         family that is only being fitted (the guard towers,
#                         obj117..obj120): one FAMILIES line and one ENTRIES line
#                         make it appear in the viewer; drawing it on the map is
#                         a separate change in Main (_ascension_mesh).
#
# An ENTRY with "no_original": true has no decoded model (the wood pile is a sprite),
# so the viewer's Original side is empty.
#
# An ENTRY may carry its own `variants` (a subset of its family's): the choices
# that actually change THAT model. The family's list is only what the look key
# accepts; "meshy_door" changes the Vault alone, and the thunderbird totem has no
# Ascension design but the Meshy one. An entry with none offers its family's whole list.
#
# The viewer's groups, in order; a group with no entry is not shown.
const GROUPS := ["Buildings", "Huts", "Monuments", "Scenery", "Vehicles", "Creatures",
	"Reincarnation stones", "Trees", "Units"]

const TRIBE_NAMES := ["Blue", "Red", "Yellow", "Green"]

const FAMILIES := {
	"huts": {"label": "Huts", "mode_key": "hut_model",
		"variants": ["meshy"], "names": ["Ascension"]},
	# The seven Meshy non-dwelling buildings (hut_model "meshy"; "original" draws
	# the decoded one): each tribe its own model.
	"towers": {"label": "Guard towers", "mode_key": "hut_model",
		"variants": ["meshy"], "names": ["Ascension"]},
	"bldgs": {"label": "Buildings", "mode_key": "hut_model",
		"variants": ["meshy"], "names": ["Ascension"]},
	"talon": {"label": "Reincarnation stones", "mode_key": "talon_model", "tribe_mode": "tribe",
		"tribe_keys": ["talon_blue", "talon_red", "talon_yellow", "talon_green"],
		"variants": ["crescent", "claw", "stack", "fork", "twin", "carved"],
		"names": ["Crescent", "Claw", "Stacked", "Forked", "Twin horns", "Carved"],
		"aliases": {"ascension": "carved"}},
	"trees": {"label": "Trees", "mode_key": "tree_model",
		"variants": ["meshy"], "names": ["Ascension"]},
	# The Meshy props (AscensionModels.MESHY_PROPS) and flying creatures: plain
	# glb files, one node per original id (kind "glb").
	# The Guard Post's own key (drawn Meshy only under a "meshy*" hut_model).
	"guardpost": {"label": "Guard Post", "mode_key": "guardpost_model",
		"variants": ["fire_low"], "names": ["Ascension"]},
	"scenery": {"label": "Scenery", "mode_key": "monument_model",
		"variants": ["meshy"], "names": ["Ascension"]},
	# The wood pile: the original draws a SPRITE (HFX 23), so the viewer's
	# Original side is empty; its three Ascension stages are fullness stages of
	# one glb (tools/blender/make_woodpile_meshy.py: 1 and 2 stacked layers of one row of four logs), one entry each.
	"woodpile": {"label": "Wood piles", "mode_key": "woodpile_model",
		"variants": ["ascension"], "names": ["3D logs"]},
	"boats": {"label": "Boats", "mode_key": "boat_model",
		"variants": ["meshy"], "names": ["Ascension"]},
	"balloons": {"label": "Balloons", "mode_key": "balloon_model",
		"variants": ["meshy"], "names": ["Ascension"]},
	"creatures": {"label": "Flying creatures", "mode_key": "creature_model",
		"variants": ["meshy"], "names": ["Ascension"]},
	"monuments": {"label": "Monuments", "mode_key": "monument_model",
		"variants": ["meshy"],
		"names": ["Ascension"]},
}

const ENTRIES := [
	{"id": "guardtower", "label": "Guard tower", "group": "Buildings", "family": "towers", "kind": "meshy_building", "model": "obj117"},
	{"id": "boathut", "label": "Boat hut", "group": "Buildings", "family": "bldgs", "kind": "meshy_building", "model": "obj121"},
	{"id": "balloonhut", "label": "Balloon hut", "group": "Buildings", "family": "bldgs", "kind": "meshy_building", "model": "obj125"},
	{"id": "spyhut", "label": "Spy hut", "group": "Buildings", "family": "bldgs", "kind": "meshy_building", "model": "obj129"},
	{"id": "temple", "label": "Temple", "group": "Buildings", "family": "bldgs", "kind": "meshy_building", "model": "obj133"},
	{"id": "firewarriorhut", "label": "Firewarrior hut", "group": "Buildings", "family": "bldgs", "kind": "meshy_building", "model": "obj137"},
	{"id": "warriorhut", "label": "Warrior hut", "group": "Buildings", "family": "bldgs", "kind": "meshy_building", "model": "obj141"},
	{"id": "hut_1s", "label": "Hut, design 1, small", "group": "Huts", "family": "huts", "kind": "dwelling", "model": "obj145"},
	{"id": "hut_1m", "label": "Hut, design 1, medium", "group": "Huts", "family": "huts", "kind": "dwelling", "model": "obj146"},
	{"id": "hut_1l", "label": "Hut, design 1, large", "group": "Huts", "family": "huts", "kind": "dwelling", "model": "obj147"},
	{"id": "hut_2s", "label": "Hut, design 2, small", "group": "Huts", "family": "huts", "kind": "dwelling", "model": "obj157"},
	{"id": "hut_2m", "label": "Hut, design 2, medium", "group": "Huts", "family": "huts", "kind": "dwelling", "model": "obj158"},
	{"id": "hut_2l", "label": "Hut, design 2, large", "group": "Huts", "family": "huts", "kind": "dwelling", "model": "obj159"},
	{"id": "hut_3s", "label": "Hut, design 3, small", "group": "Huts", "family": "huts", "kind": "dwelling", "model": "obj169"},
	{"id": "hut_3m", "label": "Hut, design 3, medium", "group": "Huts", "family": "huts", "kind": "dwelling", "model": "obj170"},
	{"id": "hut_3l", "label": "Hut, design 3, large", "group": "Huts", "family": "huts", "kind": "dwelling", "model": "obj171"},
	{"id": "vault", "label": "Vault of Knowledge", "group": "Monuments", "family": "monuments", "kind": "monument", "model": "obj190", "variants": ["meshy"]},
	{"id": "stone_head", "label": "Stone head", "group": "Monuments", "family": "monuments", "kind": "monument", "model": "obj082", "variants": ["meshy"]},
	{"id": "totem", "label": "Worship totem", "group": "Monuments", "family": "monuments", "kind": "monument", "model": "obj187", "variants": ["meshy"]},
	{"id": "guardpost", "label": "Guard Post", "group": "Buildings", "family": "guardpost", "kind": "glb", "model": "obj000", "glbs": {"fire": "res://ascension_data/models/guardpost_bonfire_meshy.glb", "fire_low": "res://ascension_data/models/guardpost_bonfire_meshy.glb", "banner": "res://ascension_data/models/guardpost_meshy.glb"}},
	{"id": "gargoyle", "label": "Gargoyle", "group": "Scenery", "family": "scenery", "kind": "glb", "model": "obj019", "glbs": {"meshy": "res://ascension_data/models/gargoyle_meshy.glb"}},
	{"id": "campfire", "label": "Campfire", "group": "Scenery", "family": "scenery", "kind": "glb", "model": "obj012", "glbs": {"meshy": "res://ascension_data/models/campfire_meshy.glb"}},
	{"id": "magicgate", "label": "Magic gate", "group": "Scenery", "family": "scenery", "kind": "glb", "model": "obj080", "glbs": {"meshy": "res://ascension_data/models/magicgate_meshy.glb"}},
	{"id": "prison", "label": "Prison", "group": "Scenery", "family": "scenery", "kind": "glb", "model": "obj094", "glbs": {"meshy": "res://ascension_data/models/prison_meshy.glb"}},
	{"id": "pillars", "label": "Stone pillars", "group": "Scenery", "family": "scenery", "kind": "glb", "model": "obj075", "glbs": {"meshy": "res://ascension_data/models/pillars_meshy.glb"}},
	{"id": "storehut", "label": "Store hut", "group": "Scenery", "family": "scenery", "kind": "glb", "model": "obj089", "glbs": {"meshy": "res://ascension_data/models/storehut_meshy.glb"}},
	{"id": "windmill", "label": "Windmill", "group": "Scenery", "family": "scenery", "kind": "glb", "model": "obj090", "glbs": {"meshy": "res://ascension_data/models/windmill_meshy.glb"}},
	{"id": "donkey", "label": "Nodding Donkey", "group": "Scenery", "family": "scenery", "kind": "glb", "model": "obj091", "glbs": {"meshy": "res://ascension_data/models/donkey_meshy.glb"}},
	{"id": "woodpile_s1", "label": "Wood pile, full", "group": "Scenery", "family": "woodpile", "kind": "glb", "no_original": true, "model": "woodpile_s1", "glbs": {"ascension": "res://ascension_data/models/woodpile.glb"}},
	{"id": "woodpile_s0", "label": "Wood pile, half", "group": "Scenery", "family": "woodpile", "kind": "glb", "no_original": true, "model": "woodpile_s0", "glbs": {"ascension": "res://ascension_data/models/woodpile.glb"}},
	{"id": "boat", "label": "Boat", "group": "Vehicles", "family": "boats", "kind": "glb", "model": "obj181", "glbs": {"meshy": "res://ascension_data/models/boat_v2_meshy.glb"}},
	{"id": "balloon", "label": "Balloon", "group": "Vehicles", "family": "balloons", "kind": "glb", "model": "obj182", "glbs": {"meshy": "res://ascension_data/models/balloon_v3_meshy.glb"}},
	{"id": "aod_cruise", "label": "Angel of Death (cruise)", "group": "Creatures", "family": "creatures", "kind": "glb", "model": "obj107", "glbs": {"meshy": "res://ascension_data/models/aod_meshy.glb"}},
	{"id": "aod_dive", "label": "Angel of Death (dive)", "group": "Creatures", "family": "creatures", "kind": "glb", "model": "obj100", "glbs": {"meshy": "res://ascension_data/models/aod_meshy.glb"}},
	{"id": "eagle", "label": "Eagle", "group": "Creatures", "family": "creatures", "kind": "glb", "model": "obj007", "glbs": {"meshy": "res://ascension_data/models/bird_meshy.glb"}},
	{"id": "talon", "label": "Talon stone", "group": "Reincarnation stones", "family": "talon", "kind": "talon", "model": "obj030"},
	{"id": "tree_013", "label": "Mass tree", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj013", "variants": ["meshy"]},
	{"id": "tree_014", "label": "Special tree 1", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj014", "variants": ["meshy"]},
	{"id": "tree_015", "label": "Special tree 2", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj015", "variants": ["meshy"]},
	{"id": "tree_060", "label": "World 3 tree 1", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj060", "variants": ["meshy"]},
	{"id": "tree_061", "label": "World 3 tree 2", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj061", "variants": ["meshy"]},
	{"id": "tree_062", "label": "World 3 tree 3", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj062", "variants": ["meshy"]},
	{"id": "tree_063", "label": "World 4 tree 1", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj063", "variants": ["meshy"]},
	{"id": "tree_064", "label": "World 4 tree 2", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj064", "variants": ["meshy"]},
	{"id": "tree_065", "label": "World 4 tree 3", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj065", "variants": ["meshy"]},
	{"id": "tree_066", "label": "World 5 tree 1", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj066", "variants": ["meshy"]},
	{"id": "tree_067", "label": "World 5 tree 2", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj067", "variants": ["meshy"]},
	{"id": "tree_068", "label": "World 5 tree 3", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj068", "variants": ["meshy"]},
	{"id": "tree_069", "label": "World 6 tree 1", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj069", "variants": ["meshy"]},
	{"id": "tree_070", "label": "World 6 tree 2", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj070", "variants": ["meshy"]},
	{"id": "tree_071", "label": "World 6 tree 3", "group": "Trees", "family": "trees", "kind": "tree", "model": "obj071", "variants": ["meshy"]},
]


static func entry(id: String) -> Dictionary:
	for e in ENTRIES:
		if String(e["id"]) == id:
			return e
	return {}


static func family(name: String) -> Dictionary:
	return FAMILIES.get(name, {})


# The groups that have at least one entry, in GROUPS order.
static func groups_present() -> Array:
	var out: Array = []
	for g in GROUPS:
		for e in ENTRIES:
			if String(e["group"]) == g:
				out.append(g)
				break
	return out


static func entries_in(group: String) -> Array:
	return ENTRIES.filter(func(e): return String(e["group"]) == group)


# Every look key a family reads (its mode key and its tribe keys).
static func family_keys(name: String) -> Array:
	var f := family(name)
	if f.is_empty():
		return []
	var out: Array = [String(f["mode_key"])]
	out.append_array(f.get("tribe_keys", []))
	return out


# Every look key any family reads.
static func all_keys() -> Array:
	var out: Array = []
	for n in FAMILIES:
		out.append_array(family_keys(n))
	return out


static func is_per_tribe(name: String) -> bool:
	return not (family(name).get("tribe_keys", []) as Array).is_empty()


# The variants the viewer offers for entry `e`.
static func entry_variants(e: Dictionary) -> Array:
	if e.has("variants"):
		return e["variants"]
	return family(String(e.get("family", ""))).get("variants", [])


# The variant `e` shows when the look key holds `v`, which may be one that
# changes another model only: the family's alias, else "meshy", else the first.
static func variant_for_entry(e: Dictionary, v: String) -> String:
	var vs: Array = entry_variants(e)
	if v in vs:
		return v
	var f := family(String(e.get("family", "")))
	var a := String((f.get("aliases", {}) as Dictionary).get(v, ""))
	if a in vs:
		return a
	if v == "meshy_door" or v.begins_with("meshy"):
		if "meshy" in vs:
			return "meshy"
	return String(vs[0]) if not vs.is_empty() else ""


static func variant_name(name: String, variant: String) -> String:
	var f := family(name)
	var i: int = (f.get("variants", []) as Array).find(variant)
	return String(f["names"][i]) if i >= 0 else (variant.capitalize() if variant != "" else "Faithful")


# The variant `tribe` (0..3; anything else = an unowned model) draws under the
# current settings, "" for the original model. `settings` is anything with
# get(key) (Settings, or a Dictionary for the suite).
static func tribe_variant(settings, name: String, tribe: int) -> String:
	var f := family(name)
	if f.is_empty() or settings == null:
		return ""
	var variants: Array = f["variants"]
	var mode := String(settings.get(String(f["mode_key"])))
	var orig_vals: Array = f.get("original_values", [])
	if mode == "original" or mode in orig_vals:
		return ""
	if mode in variants:
		return mode
	var aliases: Dictionary = f.get("aliases", {})
	if aliases.has(mode):
		return String(aliases[mode])
	var keys: Array = f.get("tribe_keys", [])
	if not keys.is_empty() and mode == String(f.get("tribe_mode", "tribe")):
		var t := tribe if tribe >= 0 and tribe < keys.size() else 0
		var v := String(settings.get(String(keys[t])))
		if v in orig_vals:
			return ""
		if v in variants:
			return v
		return String(aliases.get(v, variants[0]))
	return String(variants[0])


# The look-key changes that make `tribe` draw `variant` and leave every other
# tribe drawing what it draws now: a per-tribe family is put in its tribe mode
# with the other tribes' keys pinned to their current variants; an unowned
# family's mode key is simply set (every model of it changes).
static func choice_for(settings, name: String, tribe: int, variant: String) -> Dictionary:
	var f := family(name)
	if f.is_empty() or not variant in (f["variants"] as Array):
		return {}
	var keys: Array = f.get("tribe_keys", [])
	if keys.is_empty():
		return {String(f["mode_key"]): variant}
	var out := {}
	out[String(f["mode_key"])] = String(f.get("tribe_mode", "tribe"))
	for t in range(keys.size()):
		# The other tribes keep what they draw now - the raw mode value when it is
		# a per-tribe value (so a "meshy_v3" tower survives a hut choice), the raw
		# tribe key in tribe mode, else the resolved variant.
		var rawmode := String(settings.get(String(f["mode_key"])))
		var cur := tribe_variant(settings, name, t)
		var v: String
		if t == clampi(tribe, 0, keys.size() - 1):
			v = variant
		elif rawmode in (f.get("tribe_values", []) as Array):
			v = rawmode
		elif rawmode == String(f.get("tribe_mode", "tribe")):
			v = String(settings.get(String(keys[t])))
		else:
			v = cur if cur != "" else String(settings.get(String(keys[t])))
		out[String(keys[t])] = v
	return out


# The original model id an entry draws for `tribe`.
static func original_id(e: Dictionary, tribe: int) -> String:
	var m := String(e["model"])
	var t := clampi(tribe, 0, 3)
	match String(e.get("kind", "")):
		"dwelling":
			return "obj%03d" % (m.substr(3).to_int() + 3 * t)
		"meshy_building":
			return "obj%03d" % (m.substr(3).to_int() + t)
		"glb":
			var st := int(e.get("tribe_stride", 0))
			return "obj%03d" % (m.substr(3).to_int() + st * t) if st > 0 else m
	return m


# The owner the loader re-skins an entry's original with (talon only: one
# model, tile 194 + owner).
static func original_owner(e: Dictionary, tribe: int) -> int:
	return clampi(tribe, 0, 3) if String(e.get("kind", "")) == "talon" else 0


# Whether the entry's models differ per tribe at all (the trees and monuments
# have no owner: the tribe selector leaves them alone).
static func owned(e: Dictionary) -> bool:
	return String(e.get("kind", "")) in ["dwelling", "talon", "meshy_building"] \
		or (String(e.get("kind", "")) == "glb" and int(e.get("tribe_stride", 0)) > 0)
