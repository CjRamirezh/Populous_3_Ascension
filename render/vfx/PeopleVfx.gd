extends Node3D
#
# THE ASCENSION PEOPLE-SPELL LOOKS — the one node Main talks to (OURS).
#
# Six look keys, one file per spell beside this one:
#   invisibility_vfx  InvisibilityVfx   per-person aura (AuraLayer)
#   shield_vfx        ShieldVfx         per-person aura (AuraLayer)
#   bloodlust_vfx     BloodlustVfx      per-person aura (AuraLayer)
#   hypnotism_vfx     HypnotismVfx      per-person aura (AuraLayer)
#   convert_vfx       ConvertVfx        per-conversion burst + per-effect halo
#   teleport_vfx      TeleportVfx       departure, arrival, and the beam
# "original" for any key means Main draws the decoded sprites exactly as
# before and this node draws nothing for that spell.
#
# Main's hooks are small on purpose: begin_pass/claim/invis_alpha/end_pass
# from _tick_status_overlays, tick() from the sim turn, and one-line asks from
# the convert and teleport spawners. Every variant applies LIVE: each pass
# re-reads the keys, the aura layers are reconfigured in place, and event
# nodes already playing finish as they were built.
#
# RENDER ONLY. This reads Main's people, person_spells.active and
# _teleport_beams and writes nothing back.

const AuraLayer = preload("res://render/vfx/AuraLayer.gd")
const ShieldVfx = preload("res://render/vfx/ShieldVfx.gd")
const BloodlustVfx = preload("res://render/vfx/BloodlustVfx.gd")
const HypnotismVfx = preload("res://render/vfx/HypnotismVfx.gd")
const InvisibilityVfx = preload("res://render/vfx/InvisibilityVfx.gd")
const ConvertVfx = preload("res://render/vfx/ConvertVfx.gd")
const TeleportVfx = preload("res://render/vfx/TeleportVfx.gd")
const SpellShot = preload("res://sim/SpellShot.gd")
const TurnClock = preload("res://sim/TurnClock.gd")

const AURAS := ["shield", "bloodlust", "hypnotism", "invisibility"]
const KEYS := {"shield": "shield_vfx", "bloodlust": "bloodlust_vfx",
	"hypnotism": "hypnotism_vfx", "invisibility": "invisibility_vfx"}
# The tribes' colours (blue, red, yellow, green): the hues the original's AL0
# ring tint lands on (Main.SHIELD_TRIBE_BLOCK).
const TRIBE := [Color(0.28, 0.50, 1.0), Color(1.0, 0.22, 0.14),
	Color(1.0, 0.86, 0.22), Color(0.26, 0.92, 0.34)]
const C_LUST := Color(1.0, 0.1, 0.05)
const WARM_S := 0.6                   # pipelines compile while sub-pixel

var main = null                       # Main (read only)
var _layers := {}                     # aura -> AuraLayer
var _layer_v := {}                    # aura -> the variant it is set up for
var _pass := {}                       # aura -> entries collected this pass
var _fx: Array = []                   # one-shot nodes: advance(dt) -> alive
var _halos: Array = []                # [{"e": convert effect, "node": ConvertVfx}]
var _beams: Array = []                # [{"b": Main beam entry, "node": TeleportVfx}]
var _warm_key := ""
var _warm_left := 0.0
var _warm_anchor: Node3D = null
var _warm_nodes: Array = []           # prewarm halos, released when warming ends


func v(key: String) -> String:
	var s = main.get("settings") if main != null else null
	if s == null:
		return "original"
	var val = s.get(key)
	return String(val) if val != null else "original"


static func tribe_colour(owner: int) -> Color:
	return TRIBE[clampi(owner, 0, 3)]


# --- the per-person auras ----------------------------------------------------

func begin_pass() -> void:
	for a in AURAS:
		_pass[a] = []


# One person's status this sim tick. Returns a mask of the overlays THIS node
# now draws, which Main's decoded sprites must not: 1 shield, 2 bloodlust,
# 4 hypnotised.
func claim(n: Node3D, owner: int, seed: float, shield: bool, shield_turns: int,
		lust: bool, lust_turns: int, hyp: bool) -> int:
	var m := 0
	if shield and v("shield_vfx") != "original":
		(_pass["shield"] as Array).append([n, tribe_colour(owner), seed,
			ShieldVfx.fade(shield_turns)])
		m |= 1
	if lust and v("bloodlust_vfx") != "original":
		(_pass["bloodlust"] as Array).append([n, C_LUST, seed,
			BloodlustVfx.fade(lust_turns)])
		m |= 2
	if hyp and v("hypnotism_vfx") != "original":
		(_pass["hypnotism"] as Array).append([n, HypnotismVfx.C_YELLOW, seed, 1.0])
		m |= 4
	return m


# An invisible person the local player may see. `ghost` is the original's
# translucent beat (false on the solid beats of the end-of-spell flicker);
# returns the sprite alpha to draw.
func invis_alpha(n: Node3D, seed: float, ghost: bool, want: float) -> float:
	var iv := v("invisibility_vfx")
	if iv == "original" or not ghost:
		return want
	(_pass["invisibility"] as Array).append([n, Color.WHITE, seed, 1.0])
	return InvisibilityVfx.body_alpha(iv)


func end_pass() -> void:
	for a in AURAS:
		var key: String = KEYS[a]
		var variant := v(key)
		var list: Array = _pass.get(a, [])
		if _warm_left > 0.0 and _warm_anchor != null and variant != "original":
			list.append([_warm_anchor, Color.WHITE, 0.0, 1.0])
		if list.is_empty():
			if _layers.has(a):
				(_layers[a] as Node).call("set_entries", [])
			continue
		var layer: MultiMeshInstance3D = _layer(a)
		if String(_layer_v.get(a, "")) != variant:
			_configure(a, layer, variant)
		layer.call("set_entries", list)


func _layer(a: String) -> MultiMeshInstance3D:
	if _layers.has(a) and is_instance_valid(_layers[a]):
		return _layers[a]
	var l: MultiMeshInstance3D
	match a:
		"shield": l = ShieldVfx.make_layer()
		"bloodlust": l = BloodlustVfx.make_layer()
		"hypnotism": l = HypnotismVfx.make_layer()
		_: l = InvisibilityVfx.make_layer()
	add_child(l)
	_layers[a] = l
	_layer_v.erase(a)
	return l


func _configure(a: String, layer: MultiMeshInstance3D, variant: String) -> void:
	match a:
		"shield": ShieldVfx.configure(layer, variant)
		"bloodlust": BloodlustVfx.configure(layer, variant)
		"hypnotism": HypnotismVfx.configure(layer, variant)
		_: InvisibilityVfx.configure(layer, variant)
	_layer_v[a] = variant


# How many people each aura is drawing (tests, logs).
func aura_counts() -> Dictionary:
	var d := {}
	for a in AURAS:
		d[a] = (_layers[a] as Node).call("count") if _layers.has(a) else 0
	return d


# --- Convert -----------------------------------------------------------------

# Main's _spawn_convert_burst asks first; true = drawn here, skip the sprite.
# `follow` is the new brave (his owner is the tribe the light turns to); null
# for the rite's own copy and the omniscient shaman's, which stay neutral.
func convert_burst(gx: int, gy: int, follow = null) -> bool:
	if v("convert_vfx") == "original" or main == null or main.world == null:
		return false
	var tribe := ConvertVfx.C_GOLD
	if follow is Dictionary and int(follow.get("owner", -1)) >= 0:
		tribe = tribe_colour(int(follow["owner"]))
	var n: Node3D = ConvertVfx.make_burst(main.world, gx, gy, Vector3.INF, tribe)
	add_child(n)
	_fx.append(n)
	return true


# The halo draws the sparkle ring's circle; the sparkles are then not drawn.
func hides_convert_sparks() -> bool:
	return v("convert_vfx") == "halo"


func _tick_halos(dt: float) -> void:
	var want := v("convert_vfx") == "halo"
	var live: Array = []
	var ps = main.get("person_spells") if main != null else null
	if want and ps != null:
		for e in ps.active:
			if String(e.get("spell", "")) == "convert" and not bool(e.get("done", false)):
				live.append(e)
	var keep: Array = []
	for h in _halos:
		var found := false
		for e in live:
			if is_same(e, h["e"]):
				found = true
				break
		var node: Node3D = h["node"]
		if not is_instance_valid(node):
			continue
		if not found:
			node.call("release")
		else:
			node.call("reseat")
		if bool(node.call("advance", dt)):
			keep.append(h)
	_halos = keep
	for e in live:
		var have := false
		for h in _halos:
			if is_same(h["e"], e):
				have = true
				break
		if not have and main.world != null:
			var n: Node3D = ConvertVfx.make_halo(main.world, int(e["cx"]), int(e["cy"]))
			add_child(n)
			_halos.append({"e": e, "node": n})


# --- Teleport ----------------------------------------------------------------

# The beam variant draws the sinking sphere as a shaft; Main hides its sparkles.
func hides_teleport_sparkles() -> bool:
	return v("teleport_vfx") == "beam"


# The shaman goes: called before Main moves her. `from` is where she stood.
func teleport_go(from_fx: float, from_fy: float, gx: int, gy: int) -> void:
	var tv := v("teleport_vfx")
	if tv == "original" or main == null or main.world == null:
		return
	var d: Node3D = TeleportVfx.make_depart(main.world, from_fx, from_fy)
	add_child(d)
	_fx.append(d)
	var a: Node3D = TeleportVfx.make_arrive(main.world, float(gx), float(gy))
	add_child(a)
	_fx.append(a)
	for bm in _beams:
		var node = bm["node"]
		if is_instance_valid(node) and bool(node.call("is_for", gx, gy)):
			node.call("release")


func _tick_beams(dt: float) -> void:
	var want := v("teleport_vfx") == "beam"
	var src: Array = main.get("_teleport_beams") if main != null else []
	if src == null:
		src = []
	var keep: Array = []
	for bm in _beams:
		var node = bm["node"]
		if not is_instance_valid(node):
			continue
		if not src.has(bm["b"]):
			node.call("land")
		if not want:
			node.call("release")
		if bool(node.call("advance", dt)):
			keep.append(bm)
	_beams = keep
	if not want:
		return
	for b in src:
		var have := false
		for bm in _beams:
			if is_same(bm["b"], b):
				have = true
				break
		if have:
			continue
		var gx := int(b["gx"])
		var gy := int(b["gy"])
		var ground: int = SpellShot.alt_to_units(main.world.get_alt(gx, gy))
		var c: Vector2i = SpellShot.cell_units(gx, gy)
		var pos_of := func(z: int) -> Vector3:
			return main._shot_world_pos(Vector3i(c.x, c.y, z))
		var n: Node3D = TeleportVfx.make_beam(main.world, gx, gy, b, pos_of,
				TurnClock.PERIOD_S, ground)
		add_child(n)
		_beams.append({"b": b, "node": n})


# --- the clock -----------------------------------------------------------------

# Main's sim turn (game clock: a paused game freezes these as it does Blast).
func tick(dt: float) -> void:
	var live: Array = []
	for n in _fx:
		if is_instance_valid(n) and bool((n as Node).call("advance", dt)):
			live.append(n)
	_fx = live
	_tick_halos(dt)
	_tick_beams(dt)
	_tick_warm(dt)


# FIRST-USE COST (as BlastVfx.prewarm): a look change compiles its shaders and
# particle pipelines now, far down the view axis where they are sub-pixel,
# rather than on the first cast.
func _tick_warm(dt: float) -> void:
	var key := ""
	for k in ["shield_vfx", "bloodlust_vfx", "hypnotism_vfx", "invisibility_vfx",
			"convert_vfx", "teleport_vfx"]:
		key += v(k) + ","
	if key != _warm_key and (main == null or not main.has_method("vfx_warm_take")
			or bool(main.vfx_warm_take())):
		_warm_key = key
		_warm(key)
	if _warm_left > 0.0:
		_warm_left -= dt
		if _warm_left <= 0.0:
			if _warm_anchor != null:
				_warm_anchor.queue_free()
				_warm_anchor = null
			for n in _warm_nodes:
				if is_instance_valid(n):
					n.call("release")
			_warm_nodes = []


func _warm(_key: String) -> void:
	var cam: Camera3D = main.get("camera") if main != null else null
	if cam == null or not cam.is_inside_tree() or main.world == null:
		return
	var t := cam.global_transform
	var at := t.origin - t.basis.z * 90.0
	if _warm_anchor == null:
		_warm_anchor = Node3D.new()
		add_child(_warm_anchor)
	_warm_anchor.global_position = at
	_warm_left = WARM_S
	if v("convert_vfx") != "original":
		for n in [ConvertVfx.make_burst(main.world, 0, 0, at),
				ConvertVfx.make_halo(main.world, 0, 0, at)]:
			add_child(n)
			_fx.append(n)
			if n.get("variant") == "halo":
				_warm_nodes.append(n)
	if v("teleport_vfx") != "original":
		for n in [TeleportVfx.make_depart(main.world, 0.0, 0.0, at),
				TeleportVfx.make_arrive(main.world, 0.0, 0.0, at)]:
			add_child(n)
			_fx.append(n)
