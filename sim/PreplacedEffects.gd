extends RefCounted
# Pre-placed level effects: which T_EFFECT records run at load, and what each
# does. docs/formats/level-dat.md "Pre-placed effects: live at load, or a
# trigger's template" (DECODED 2026-10-20), reference classifier
# tools/level_layers.effect_load_class — this file is its GDScript port and
# test_preplaced_effects holds the two equal over every shipped level
# (tests/fixtures/effect_classes.json is written by tools/dump_effect_classes.py).
#
# The loader CREATES every effect record and then (0x48506f -> FUN_004edf50)
# takes every thing a TRIGGER (6/6) names in its ten slot refs off the map into
# state 0. So a record is a dormant TEMPLATE (cloned when the trigger fires,
# `Worship.gd`'s `clone_unmodelled` event) or LIVE from the first turn.

const LevelObjects = preload("res://sim/LevelObjects.gd")
const PopWorld = preload("res://sim/World.gd")

const E_BOAT_HUT_REPAIR := 0x53
const E_REVEAL_FOG_AREA := 0x51
const E_LIGHTNING_BOLT := 17
const E_SWAMP := 18
const E_EXPLOSION_2 := 39
const E_REIN_ROCK_DEBRIS := 51
const E_SPARKLE := 60
const E_SMALL_SPARKLE := 61
const E_SPLASH := 65
const E_FIRESTORM_SMOKE := 79
const E_SWAMP_MIST := 85
const E_ATLANTIS_SET := 89
const E_BURN_CELL_OBSTACLES := 5
const E_LAVA_FLOW := 34
const E_MUCH_SIMPLER_BLAST := 56
const E_BIG_SPARKLE := 71
const E_BLDG_SMOKE_2_PARTIAL := 75
const E_ATLANTIS_INVOKE := 90
const E_FILL_ONE_SHOTS := 92
const E_LIGHTNING := 30
const E_STATUE_TO_AOD := 91

const CLASS_SKIP := "skip"
const CLASS_TEMPLATE := "template"
const CLASS_LIVE := "live"


# {slot: true} of every load slot a TRIGGER's refs name (tools/level_layers.
# trigger_refs). `objs` is a parsed level (LevelObjects.parse), any frame.
static func trigger_refs(objs: Array) -> Dictionary:
	var refs := {}
	for o in objs:
		if int(o["cat"]) == LevelObjects.CAT_SITE \
				and int(o["type"]) == LevelObjects.SITE_TRIGGER:
			for v in o["refs"]:
				if int(v) != 0:
					refs[int(v)] = true
	return refs


# 'skip' | 'template' | 'live' for a T_EFFECT record at level load — the port
# of tools/level_layers.effect_load_class. `players` is .hdr +0x58; a negative
# one (no header) disables the owner test, as LevelObjects.loader_rules does.
static func effect_load_class(slot: int, o: Dictionary, refs: Dictionary,
		players: int) -> String:
	var eid := int(o["type"])
	var own := int(o["owner"]) & 0xff
	if eid == E_BOAT_HUT_REPAIR:
		return CLASS_SKIP
	if eid == E_REVEAL_FOG_AREA:
		own = 0
	if players >= 0 and (own - 256 if own >= 128 else own) >= players:
		return CLASS_SKIP
	return CLASS_TEMPLATE if refs.has(slot) else CLASS_LIVE


# {slot: class} for every CAT_EFFECT record.
static func classify(objs: Array, players: int) -> Dictionary:
	var refs := trigger_refs(objs)
	var out := {}
	for o in objs:
		if int(o["cat"]) == LevelObjects.CAT_EFFECT:
			out[int(o["slot"])] = effect_load_class(int(o["slot"]), o, refs, players)
	return out


# --- What a template becomes when its trigger fires ---------------------------
#
# The engine creates a fresh effect of that id at the template's point and
# copies the template over it (0x4fbb57 + FUN_004ede10), so the effect is "as if
# cast" there — with the template's second point (+0x57/+0x59: LAND_BRIDGE's far
# end, LIGHTNING_BOLT's foot). Effect id -> the spell name Main already casts
# through its impact path. Ids absent here are the template-only effects Main
# handles itself (`_clone_template_effect`): BURN_CELL_OBSTACLES 5, LAVA_FLOW 34,
# MUCH_SIMPLER_BLAST 56, BIG_SPARKLE 71, BLDG_SMOKE_2_PARTIAL 75,
# ATLANTIS_INVOKE 90 (sim/AtlantisInvoke.gd, raises the snapshot below),
# FILL_ONE_SHOTS 92 (`fill_one_shots`), LIGHTNING 30 (`lightning_clone`) and
# STATUE_TO_AOD 91 (Main._start_statue -> sim/Angel.gd statue_start).
const TEMPLATE_SPELL := {
	15: "volcano", 17: "lightning", 18: "swamp", 19: "aod", 22: "firestorm",
	23: "erode", 24: "landbridge", 26: "quake", 31: "flatten",
	82: "shield", 87: "bloodlust", 88: "teleport",
}


# --- LIGHTNING (effect 30), the bolt generator, as a template's clone ---------
#
# DECODED (docs/formats/lightning.md "A cloned LIGHTNING"). The create
# `0x509e97` sets the state, `+0x6c = 0`, `+0x76 = 9` points, `+0x72` = the
# global seed (inert) and raises sound event 0xa2 = 162 at the thing. The think
# `0x511ae0` counts `+0x6c` up; on its first think it works the ground at the
# FOOT `+0x57/+0x59/+0x5b`, on every think it builds the nine points from its
# own position toward the foot and hands out eight one-turn segments, and on
# its third it deletes itself. Spawned by the Lightning spell (`0x511f70`) it
# is given the spell's target as its foot; a template's clone keeps the
# template's copy (FUN_004ede10), which the object loader wrote from the
# record's +10/+14 words (`0x485da0`, unconditionally) - zero in all 11
# shipped records (levl2020, levl2063) - and z 0 for both the clone's own
# point and its foot (the loader creates at z 0, `0x484efd`; nothing writes
# +0x5b). So a cloned LIGHTNING strikes the map's corner, file (0, 0), from a
# strand that starts at sea level on its own point.
#
# `px, py`: the template's point; `p2x, p2y`: its second point; raw units in
# the frame the caller works in. Returns the generator's inputs.
static func lightning_clone(px: int, py: int, p2x: int, p2y: int) -> Dictionary:
	var foot := Vector3i(p2x & 0xffff, p2y & 0xffff, 0)
	return {
		"apex": Vector3i(px & 0xffff, py & 0xffff, 0),
		"foot": foot,
		# 0x511b17..0x511b33: `(word >> 8) & 0xfe`, the half-cell pair = x >> 9.
		"foot_cell": Vector2i(foot.x >> 9, foot.y >> 9),
		"turns": 3,          # 0x511ecc: deleted by the think that brings +0x6c to 3
		"sound": 0xa2,       # 0x509eb6, raised at the thing (0x48a050)
	}


static func template_spell(effect_id: int) -> String:
	return String(TEMPLATE_SPELL.get(effect_id, ""))


# --- ATLANTIS_SET (effect 89, create 0x478c00, first think 0x478c60) ----------
#
# SNAPSHOTS the 25x25 cells centred on itself (altitudes, capped 0xfe, into
# 0x96a4bf) and up to 50 things (0x96a730), then sets all 625 altitudes to 0,
# deletes every non-template thing there, rebuilds, and deletes itself.
# ATLANTIS_INVOKE (90, a template) raises it again at its own cell — built in
# sim/AtlantisInvoke.gd (docs/formats/level-dat.md "What the template-only
# effects do"); the snapshot is kept for it.
const ATLANTIS_RADIUS := 12            # 25 = 2*12 + 1
const ATLANTIS_SNAPSHOT_THINGS := 50


static func in_atlantis(cx: int, cy: int, x: int, y: int) -> bool:
	return absi(PopWorld.wrap_delta(cx, x)) <= ATLANTIS_RADIUS \
		and absi(PopWorld.wrap_delta(cy, y)) <= ATLANTIS_RADIUS


# Sink the area round (cx, cy) in `w` and drop everything standing in it from
# `objs` except dormant templates (`refs`) — the ATLANTIS_SET record itself goes
# too. Returns {"objs": the surviving list, "snapshot": {...}} where the
# snapshot holds the pre-sink altitudes (raw, row-major over the 25x25 window
# starting at (cx-12, cy-12)) and the first 50 removed things.
static func atlantis_apply(w, objs: Array, cx: int, cy: int,
		refs: Dictionary) -> Dictionary:
	var alts := PackedInt32Array()
	for dy in range(-ATLANTIS_RADIUS, ATLANTIS_RADIUS + 1):
		for dx in range(-ATLANTIS_RADIUS, ATLANTIS_RADIUS + 1):
			alts.append(w.get_alt(cx + dx, cy + dy))
			w.set_alt(PopWorld.wrapc(cx + dx), PopWorld.wrapc(cy + dy), 0)
	var kept: Array = []
	var gone: Array = []
	for o in objs:
		if in_atlantis(cx, cy, int(o["x"]), int(o["y"])) \
				and not refs.has(int(o["slot"])):
			if gone.size() < ATLANTIS_SNAPSHOT_THINGS \
					and not (int(o["cat"]) == LevelObjects.CAT_EFFECT
						and int(o["type"]) == E_ATLANTIS_SET):
				gone.append(o)
			continue
		kept.append(o)
	return {"objs": kept, "snapshot": {"centre": Vector2i(cx, cy),
		"alts": alts, "things": gone}}


# --- Ambient (permanent, looping) effects --------------------------------------
#
# Their art steps once per DRAWN frame and loops; they have no life counter, so
# a loaded one lives for the level. Sprite ids are hfx0-0.dat (docs/formats/
# level-dat.md table rows 79 and 85).
const AMBIENT := {
	# FIRESTORM_SMOKE: case 0x4e, anim 0x1f base 0x559, 1369..1380 (12 frames,
	# 32x80, AL0 block 2 white), tint 0. z = max(z, ground) from the generic
	# create prelude FUN_0050bcd0, so the column stands ON the terrain.
	79: {"base": 1369, "frames": 12, "tint": 0},
	# SWAMP_MIST: 0x50c050, anim 0x33 base 0x626, 1574..1583 (10 frames, 97x57,
	# AL0 block 2), tint 0, random start frame (+0x37 += (rng % 10) * 4).
	# z = max(z, ground) = the ground.
	85: {"base": 1574, "frames": 10, "tint": 0},
}

static func ambient_spec(effect_id: int) -> Dictionary:
	return AMBIENT.get(effect_id, {})


# The mist's random start frame, made deterministic per record (the engine uses
# the render RNG 0x89bc72, which no replay depends on): rng % 10.
static func mist_start_frame(slot: int) -> int:
	return int((slot * 2654435761) >> 8) % 10


# --- FILL_ONE_SHOTS (92): FUN_0041aeb0 on the effect's owner -----------------
#
# A HUMAN player (`+0xc1f != 1`): every spell in the tribe's permanent mask has
# its charge accumulator zeroed and its charges set to the cap (SpellCharges.
# fill_owned is that routine). A COMPUTER player: mana = MAX_MANA. An unowned
# effect (255) does nothing (0x50afac tests owner != 255). Returns which arm ran.
static func fill_one_shots(owner: int, spell_charges, mana_econ, owned_mask: int) -> String:
	if owner < 0 or owner == 255:
		return "none"
	var kind: int = mana_econ.player_kind(owner) if mana_econ != null else 2
	if kind != 1:                       # Mana.KIND_COMPUTER == 1
		if spell_charges != null:
			spell_charges.fill_owned(owner, owned_mask)
		return "human"
	if mana_econ != null:
		mana_econ.set_mana(owner, mana_econ.MAX_MANA)
	return "computer"
