extends RefCounted
#
# Level start: the reincarnation site centre, run-time fog reveals, flyby and
# start-camera residue (gap register WP11). run_tests.gd's
# test_level_start_wp11 hands itself in as `t` for check()/eq().

const PopWorld = preload("res://sim/World.gd")
const ReincSite = preload("res://sim/ReincarnationSite.gd")
const Fog = preload("res://sim/Fog.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")
const CheatPrompt = preload("res://ui/CheatPrompt.gd")


class _Templates:
	var slots := {}
	func is_template(slot: int) -> bool:
		return slots.has(slot)


func run(t) -> void:
	print("\n[level start (WP11)]")
	_site_centre(t)
	_reveal_templates(t)
	_vessel_fog(t)
	_free_spells_cheat(t)
	_stone_debris(t)
	_flyby_residue(t)


func _main_src() -> String:
	return FileAccess.get_file_as_string("res://Main.gd")


func _fn_body(src: String, name: String) -> String:
	var i := src.find("func %s(" % name)
	if i < 0:
		return ""
	var j := src.find("\nfunc ", i + 10)
	return src.substr(i, (j if j > 0 else src.length()) - i)


# player[+0x911] for a slot with no shaman: FUN_00419810 leaves position 0, so
# the site is FILE cell (0,0) — in the game frame, the recentre shift.
func _site_centre(t) -> void:
	var homes := {0: Vector2i(70, 52), 3: Vector2i(10, 20)}
	t.eq(ReincSite.shamanless_slots(homes, 4), [1, 2],
		"site: slots 1 and 2 of 4 have no shaman")
	t.eq(ReincSite.shamanless_slots(homes, 2), [1],
		"site: only slots below the header's player count get a site")
	t.eq(ReincSite.shamanless_slots({}, 9), [0, 1, 2, 3],
		"site: at most four tribe slots")
	t.eq(ReincSite.site_of_no_shaman(Vector2i(37, 130)), Vector2i(37, 2),
		"site: file (0,0) moved by the recentre shift, wrapped")
	t.check(_main_src().contains("\t\t_seed_shamanless_sites()\n"),
		"site: the level load seeds the shaman-less slots' sites")


# REVEAL_FOG_AREA held by a trigger is a dormant template: not revealed at
# load, revealed on the clone's firing turn; a run-time one reveals too.
func _reveal_templates(t) -> void:
	var tp := _Templates.new()
	tp.slots[489] = true
	var rv := {"cat": LevelObjects.CAT_EFFECT, "type": LevelObjects.EFFECT_REVEAL_FOG_AREA,
		"slot": 489, "x": 40, "y": 40}
	var live := rv.duplicate()
	live["slot"] = 12
	var portal := {"cat": LevelObjects.CAT_SCENERY, "type": 14, "slot": 7, "x": 1, "y": 1}
	var tree := {"cat": LevelObjects.CAT_SCENERY, "type": 1, "slot": 8, "x": 1, "y": 1}
	t.check(not Fog.reveals_at_load(rv, tp), "fog: a trigger-held REVEAL_FOG_AREA waits for its trigger")
	t.check(Fog.reveals_at_load(live, tp), "fog: a live REVEAL_FOG_AREA reveals at load")
	t.check(Fog.reveals_at_load(rv, null), "fog: no trigger system - every record is live")
	t.check(Fog.reveals_at_load(portal, tp), "fog: a portal reveals at creation")
	t.check(not Fog.reveals_at_load(tree, tp), "fog: other scenery does not reveal")
	var src := _main_src()
	var body := _fn_body(src, "_clone_template_misc")
	t.check(body.contains("PreplacedEffects.E_REVEAL_FOG_AREA:") and body.contains("reveal_area_if_fog("),
		"fog: a fired REVEAL_FOG_AREA template reveals its area")
	t.check(not src.contains("get(&\"fog\")"), "fog: the run-time arm no longer looks up a missing member")
	t.check(_fn_body(src, "_setup_fog").contains("Fog.reveals_at_load(o, worship)"),
		"fog: the load reveal skips templates")
	# The clone's reveal is the loader's 3x3 x r5.
	var w := PopWorld.new()
	w.fog_on = true
	var n := w.reveal_area_if_fog(40, 40)
	t.check(n > 81 and w.explored[PopWorld.idx(40, 46)] == 1 and w.explored[PopWorld.idx(40, 47)] == 0,
		"fog: the area reveal reaches r5 beyond the 3x3 (%d cells)" % n)


func _explored_n(w) -> int:
	var n := 0
	for i in range(PopWorld.CELLS):
		n += w.explored[i]
	return n


# A boat or airship reveals for its DRIVER on every step (0x4e86b7 /
# 0x4e8d9b): look-ahead from the driver along his facing, r5 at the VESSEL's
# cell. Passengers being re-seated reveal nothing themselves.
func _vessel_fog(t) -> void:
	var People = load("res://sim/People.gd")
	var Person = load("res://sim/Person.gd")
	var Vehicles = load("res://sim/Vehicles.gd")
	var w := PopWorld.new()
	w.fog_on = true
	for y in range(0, 128):
		for x in range(0, 50):
			w.explored[PopWorld.idx(x, y)] = 1
	var ppl = People.new()
	ppl.fog_world = w
	ppl.local_player = 0
	var veh = Vehicles.new()
	veh.people = ppl
	var V := {"x": 20 * 512 + 256, "y": 60 * 512 + 256}
	var d: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 46, 60)
	d["px"] = 46 * 512 + 256
	d["py"] = 60 * 512 + 256
	d["facing"] = 0x600                    # sin = -1: due -x, all explored
	t.eq(veh.fog_vessel(V, d), 0, "vessel: nothing unexplored ahead of the driver, no reveal")
	d["facing"] = 0x200                    # due +x: reaches x = 50, unexplored
	var n: int = veh.fog_vessel(V, d)
	t.eq(n, 0, "vessel: the reveal is round the VESSEL's cell (20,60), all explored there")
	V["x"] = 48 * 512 + 256
	n = veh.fog_vessel(V, d)
	t.check(n > 0 and w.explored[PopWorld.idx(53, 60)] == 1 and w.explored[PopWorld.idx(54, 60)] == 0,
		"vessel: r5 round the vessel when the driver's look-ahead meets fog (%d)" % n)
	var w0 := _explored_n(w)
	d["owner"] = 1
	V["x"] = 60 * 512 + 256
	t.eq(veh.fog_vessel(V, d), 0, "vessel: an enemy driver reveals nothing")
	d["owner"] = 0
	ppl.fog_world = null
	t.eq(veh.fog_vessel(V, d), 0, "vessel: no fog, no reveal")
	ppl.fog_world = w
	# A passenger re-seated into fog: People._fog_step skips him.
	var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 49, 70)
	p["veh"] = 7
	p["facing"] = 0x200
	ppl.move_to(p, 50, 70)
	t.eq(_explored_n(w), w0, "vessel: a passenger moved aboard reveals nothing himself")
	p.erase("veh")
	ppl.move_to(p, 51, 70)
	t.check(_explored_n(w) > w0, "vessel: ...the same man walking does")


# player[+0x93d] & 8 has one writer: command 0x41 (0x43f3dc), sent by the
# cheat key Tab + F2 (row 0x5d5f20, a cheat row with the Tab-held callback).
func _free_spells_cheat(t) -> void:
	var CK = preload("res://sim/CheatKeys.gd")
	var tab := func(n: String) -> bool: return CK.callback(n, CK.LATCH_TAB)
	var none := func(n: String) -> bool: return CK.callback(n, 0)
	t.check(CK.lookup(0x3c, 0, CK.EDGE_PRESS, true, none) != CK.EV_FREE_SPELLS,
		"cheat: plain F2 is not the cheat key")
	t.check(CK.lookup(0x3c, 0, CK.EDGE_PRESS, false, tab) == 0,
		"cheat: Tab + F2 does nothing with cheats off")
	t.check(CK.lookup(0x3c, 1, CK.EDGE_PRESS, true, tab) != CK.EV_FREE_SPELLS,
		"cheat: a modifier misses the row (mask 0)")
	t.eq(CK.lookup(0x3c, 0, CK.EDGE_PRESS, true, tab), CK.EV_FREE_SPELLS,
		"cheat: Tab + F2 with cheats on is event 0x54 (command 0x41)")
	var src := _main_src()
	var body := _fn_body(src, "_run_cheat_order")
	t.check(body.contains("CheatKeys.EV_FREE_SPELLS") and body.contains("see_invisible = true")
		and body.contains("free_spells_cheat = true") and body.contains("LANG_FREE_SPELLS"),
		"cheat: command 0x41 sets the viewer bit, lang 69")
	t.check(_fn_body(src, "_charge_covers").contains("free_spells_cheat and spell_charges.owns_spell("),
		"cheat: an owned spell casts free under the bit (FUN_004c29a0 code 3)")


# A stone's rise makes ONE REIN_ROCK_DEBRIS at it on its first think
# (0x4a7f6b); the sparkle trail is the decoded one-per-head copy.
func _stone_debris(t) -> void:
	var src := _main_src()
	var body := _fn_body(src, "_reinc_stone_landed")
	t.check(body.contains("_spawn_sink_dust(cell.x * 512 + 256, cell.y * 512 + 256, SINK_DUST_STONE_PRE)"),
		"stone: the rise's first think drops REIN_ROCK_DEBRIS at the stone, its timer pre-advanced (0x4a7f77)")
	t.check(not src.contains("STAND-IN tracer"), "stone: the beam is the decoded bolt, no tracer stand-in left")
	var tick := _fn_body(src, "_reinc_tick_sparkles")
	t.check(tick.contains("ReincSite.trail_pos(r.cx, r.cy, i, r.turn)") and not tick.contains("prev != Vector2.INF"),
		"sparkles: a trail copy every think, the first think's at the centre")


# FUN_0041c700's region, the message line over the caption, the mouse under
# the input-disabled bit (decodes/flyby.md 6.3 / 8).
func _flyby_residue(t) -> void:
	var Flyby = load("res://sim/Flyby.gd")
	t.eq(Flyby.zoom_region(0, 25), {}, "flyby region: z = 0 copies record 0 whole")
	t.eq(Flyby.zoom_region(100, 25), {"quad": false, "r": 25.0}, "flyby region: mid-zoom is a circle of 50")
	t.eq(Flyby.zoom_region(-0x3fff, 40), {"quad": false, "r": 25.0}, "flyby region: still 50 one short of the end")
	t.eq(Flyby.zoom_region(0x4000, 75), {"quad": false, "r": 37.5}, "flyby region: +0x4000 takes the far record's radius")
	t.eq(Flyby.zoom_region(-0x4000, 40), {"quad": false, "r": 20.0}, "flyby region: -0x4000 takes the near record's")
	# Behaviour, not source text: the bar's chooser (MessageLayer.bar_line).
	var ML = load("res://ui/MessageLayer.gd")
	t.eq(ML.bar_line(true, true, false, false), "line",
		"message line: an active line wins over the Flyby mode caption (0x52322f)")
	t.eq(ML.bar_line(true, false, false, false), "caption",
		"...and with no line the caption shows")
	var src := _main_src()
	var ui := _fn_body(src, "_unhandled_input")
	var gate := ui.find("and (_flyby.input_locked() or _arma_locked or _elim_locked or _statue_locked):")
	t.check(gate > 0 and ui.find("if _msg_input(event):") < gate and gate < ui.find("THE INFO POPUP'S OWN CLICKS"),
		"mouse: the input-disabled bit swallows world mouse events after the message box")
	t.check(src.contains("Flyby.zoom_region(int(_flyby.cam_z), _flyby_target_radius())"),
		"flyby region: the camera uses the decoded region")
