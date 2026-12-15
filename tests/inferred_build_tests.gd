extends RefCounted
#
# Rows of docs/inferred-audit.md closed by the inferred-build batch: each was
# "decode exists, not built" (or an Impact M row decoded in the batch), and
# each check here fails when the new code is perturbed.

const MainScript = preload("res://Main.gd")
const PopWorld = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Shockwave = preload("res://sim/Shockwave.gd")


func _flat_world(alt := 200):
	var w = PopWorld.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, alt)
	return w


# S1: the killed angel's footer makes effect 7/1 with FUN_0050b6f0(e, 3, 2,
# 5, 0x62, 0x8c, 1, 0) at its own position, owned by its tribe — a real Blast
# shockwave (angel_of_death.md §2.6 / §2.8).
func run_s1(t) -> void:
	print("\n[S1: the angel's death explosion is a Blast shockwave]")
	var w = _flat_world()
	var ppl = People.new()
	var sw = Shockwave.new()
	sw.world = w
	sw.people = ppl
	var m = MainScript.new()
	m.world = w
	m.shockwave = sw
	var ap: Dictionary = ppl.spawn(Person.M_PERSON_ANGEL, 2, 40, 40)
	ap["x"] = 40 * 512 + 300
	ap["y"] = 40 * 512 + 100
	var enemy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	var own: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 2, 39, 40)
	var e0 := int(enemy["health"])
	var o0 := int(own["health"])
	var rec: Dictionary = m._angel_death_shock({"p": ap})
	t.eq(sw.list.size(), 1, "one shockwave is made")
	t.eq(int(rec.get("x", -1)), 40 * 512 + 300, "...at the angel's own x")
	t.eq(int(rec.get("y", -1)), 40 * 512 + 100, "...and y")
	t.eq(int(rec.get("owner", -1)), 2, "...owned by the angel's tribe")
	t.eq([int(rec.get("life", 0)), int(rec.get("r", 0)), int(rec.get("step", 0)),
		int(rec.get("rmax", 0)), int(rec.get("up", 0)), int(rec.get("lateral", 0))],
		[3, 2, 2, 5, 0x62, 0x8c], "FUN_0050b6f0(e, 3, 2, 5, 0x62, 0x8c, ...): life, r, step, rmax, lift, push")
	t.check(not bool(rec.get("stun_centre", true)), "a7 = 0: no centre stun")
	t.check(not bool(rec.get("stun", true)), "and no Firestorm stun")
	sw.turn()
	t.eq(int(enemy["health"]), e0 - Shockwave.BLAST_DAMAGE_PERSON,
		"an enemy brave one cell away takes BLAST_DAMAGE_PERSON on its first think")
	t.eq(int(own["health"]), o0, "the angel's own tribe is spared (not the last turn)")
	# And the event handler is what reaches it: the "angel_killed" arm calls it.
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var arm := src.find('"angel_killed":')
	var next_arm := src.find('"vanish":', arm)
	t.check(arm >= 0 and src.substr(arm, next_arm - arm).find("_angel_death_shock(ka)") >= 0,
		"Main's angel_killed arm spawns the shockwave")
	m.free()


# P10: FUN_005022d0's stand test is FUN_00518200(pos, 0) == 0, and answer 2
# is cell flag 4 (the level's NO_ENTRY fence): a fenced cell of flat land is
# stepped past, as a building's is.
func run_p10(t) -> void:
	print("\n[P10: a returning wild man is not put on a NO_ENTRY cell]")
	const Souls := preload("res://sim/Souls.gd")
	var w = PopWorld.new()
	for y in range(50, 54):
		for x in range(40, 44):
			w.set_alt(x, y, 200)
	var start := (90 << 8) | 82                      # cell (41, 45), heading +y
	var plain: Vector2i = Souls.wild_drop_point(w, start, 0)
	t.check(plain.x == 41 and plain.y >= 45, "unfenced: the first flat land on the ray (%s)" % str(plain))
	w.set_no_entry(plain.x, plain.y, true)
	var fenced: Vector2i = Souls.wild_drop_point(w, start, 0)
	t.eq(fenced, Vector2i(plain.x, plain.y + 1), "the fenced cell is passed by: the next one along")


# R4: event 0x19 on the local player's own shaman is never dropped for
# distance: past hearing, d2 becomes 0x6c00000 (0x48b195..0x48b1c1); inside
# hearing it is untouched.
func run_r4(t) -> void:
	print("\n[R4: the own shaman's event 0x19 is clamped in, not dropped]")
	const Sfx := preload("res://audio/SfxPlayer.gd")
	var far := Sfx.HEARING_SQ + 1
	t.eq(Sfx.attenuation(far, 0x200), [], "an ordinary sound past hearing is dropped")
	t.eq(Sfx.attenuation(far, 0x300, true), Sfx.attenuation(0x6c00000, 0x300),
		"the own shaman's: heard as if at d2 = 0x6c00000")
	t.eq(Sfx.attenuation(0x7fffffff, 0x100, true), Sfx.attenuation(0x6c00000, 0x100),
		"at any distance")
	t.eq(Sfx.attenuation(0x1000000, 0x300, true), Sfx.attenuation(0x1000000, 0x300),
		"inside hearing the distance is untouched (jle skips the clamp)")
	t.eq(Sfx.attenuation(Sfx.HEARING_SQ, 0x300, true), Sfx.attenuation(Sfx.HEARING_SQ, 0x300),
		"d2 == 0x9000000 is inside (jle)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.find("_event_sfx_at(25, float(sh.gx), float(sh.gy), null, 0, Callable(), false, true)") >= 0,
		"Main's shaman acknowledgement (event 25 = 0x19) marks its thing as the own shaman")


# R2: a Firestorm meteor that lands in water makes effect 43 (FUN_005136d0)
# at the landing point — the tornado's base splash: sprites 1152..1159, tint
# 5, sounds 0x2c (its create) and 0x55 (0x511934) on it — not the 0x41
# debris splash.
func run_r2(t) -> void:
	print("\n[R2: the meteor's water splash is effect 43]")
	const Spells := preload("res://sim/Spells.gd")
	const Tornado := preload("res://sim/Tornado.gd")
	var w = PopWorld.new()                               # all sea
	var sp = Spells.new()
	sp._meteor_land(w, {"dest": Vector3i(30 * 512 + 100, 40 * 512 + 400, 0), "owner": 1})
	var spl: Array = sp.fx.filter(func(f): return String(f.get("kind", "")) == "fs_splash")
	t.eq(spl.size(), 1, "one splash")
	if spl.size() == 1:
		var f: Dictionary = spl[0]
		t.eq([int(f["x"]), int(f["y"])], [30, 40], "on the landing cell")
		t.eq([int(f["px"]), int(f["py"])], [30 * 512 + 100, 40 * 512 + 400], "at the landing point itself")
		t.eq(int(f["tint"]), Tornado.TINT_WATER, "+0x3c = 5 on water (0x513770)")
		t.eq(f["sounds"], [0x2c, 0x55], "W_SPLASH from the create, then 0x55 from the meteor")
	t.eq(sp.fx.filter(func(f): return String(f.get("kind", "")) == "sfx").size(), 0,
		"no separate non-positional sound")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var arm := src.find('"fs_splash":')
	var body := src.substr(arm, 900)
	t.check(body.find("Tornado.SPLASH_BASE") >= 0 and body.find("EffectSprites.SPLASH_BASE") < 0,
		"Main draws effect 43's sprites (1152..), not the 0x41 splash run")
	t.eq(Tornado.SPLASH_BASE, 1152, "effect 43's sprites start at 1152 (kind 0x20 value 0x480)")


# U15: the spell bar's twinkle (0x49e370..0x49e493). Gate: cap > held, the
# drip +0x951 != 0, its hold +0xa05 == 0; then visual RNG & 7 == 1 and the
# next draw & 3 picks hfx 1300..1303, blitted 1:1 at
# (x1 - (w >> 1), (y0 + y1) / 2 + trunc(-(h * 0xb0) / 256)).
func run_u15(t) -> void:
	print("\n[U15: the spell bar's twinkle]")
	const Tile := preload("res://ui/SpellTile.gd")
	var seq := [9, 6]
	var draws := [0]
	var rng := func() -> int:
		draws[0] += 1
		return int(seq[(draws[0] - 1) % seq.size()])
	t.eq(Tile.twinkle_pick(3, 1, 500, 0, rng), 2, "9 & 7 == 1: a twinkle, sprite 6 & 3 = 2")
	t.eq(draws[0], 2, "...two draws of the visual RNG")
	draws[0] = 0
	seq.clear()
	seq.append(10)
	t.eq(Tile.twinkle_pick(3, 1, 500, 0, rng), -1, "10 & 7 != 1: none")
	t.eq(draws[0], 1, "...one draw")
	draws[0] = 0
	seq.clear()
	seq.append_array([1, 3])
	t.eq(Tile.twinkle_pick(3, 3, 500, 0, rng), -1, "sockets full (cap <= held): none")
	t.eq(Tile.twinkle_pick(3, 1, 0, 0, rng), -1, "no drip: none")
	t.eq(Tile.twinkle_pick(3, 1, 500, 7, rng), -1, "drip on hold: none")
	t.eq(draws[0], 0, "...and the closed gates draw nothing")
	t.eq(Tile.twinkle_pick(3, 2, 1, 0, rng), 3, "the last free socket and a drip of 1: open")
	t.eq(Tile.twinkle_at(30, 40, 45, 100, 100), Vector2i(30 - 50, 42 - 68),
		"x1 - (w >> 1), (y0 + y1) / 2 - trunc(h * 176 / 256)")
	t.eq(Tile.twinkle_at(31, 40, 44, 7, 3), Vector2i(31 - 3, 42 - 2),
		"trunc toward zero: -(3 * 176) / 256 = -2")
	t.eq(Tile.twinkle_at(10, -5, 0, 2, 0), Vector2i(9, -2), "(y0 + y1) / 2 truncates toward zero")
	t.eq(Tile.TWINKLE_BASE, 1300, "hfx 1300 = [0x59df14] + 0x28a0")
	t.check(FileAccess.file_exists("res://gamedata/ui_chrome/spell_bar_twinkle_3.png"),
		"the four sprites are converted (tools/convert_ui.py, 1300 + k)")
	var SidePanelScript = load("res://ui/SidePanel.gd")
	var sp = SidePanelScript.new()
	sp.drip_pool = 77
	sp.drip_hold = 0
	sp._charges = {"blast": [1, 0, 0.5, 10, 20, true, 4, true, 2]}
	var st: Dictionary = sp._tile_state("blast")
	t.eq([int(st.get("drip", -1)), int(st.get("drip_hold", -1))], [77, 0],
		"the panel hands the tile the drip and its hold")
	sp.free()
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.find("panel.drip_pool = int(mana_econ.drip_pool.get(0, 0))") >= 0
		and src.find("panel.drip_hold = int(mana_econ.drip_hold.get(0, 0))") >= 0,
		"Main pushes the local player's +0x951 / +0xa05")


# U2: throttle bit 2 is the ROLLING DEMO's (set with TPS 14 at 0x4b3703 and
# every replay open, cleared with the TPS restore on every stop): 14 fps.
func run_u2(t) -> void:
	print("\n[U2: the rolling demo's 14 fps draw throttle]")
	const DrawClock := preload("res://sim/DrawClock.gd")
	var keep: int = DrawClock.throttle
	t.eq(DrawClock.DEMO, 2, "bit 2 (push 2 at every demo site)")
	t.check(MainScript.demo_throttle_on({"a": 1}, false), "a replay playing: on")
	t.check(not MainScript.demo_throttle_on({"a": 1}, true), "the replay finished (a stop path): off")
	t.check(not MainScript.demo_throttle_on(null, false), "no demo: off")
	DrawClock.throttle = 0
	var m = MainScript.new()
	m.demo_replay = {"stand-in": true}
	m._update_draw_throttle()
	t.eq(DrawClock.cap_hz(), 14, "Main sets it while a replay plays: the cap is 14")
	m._demo_done = true
	m._update_draw_throttle()
	t.eq(DrawClock.throttle & DrawClock.DEMO, 0, "...and clears it at the stop")
	m.demo_replay = null
	m.free()
	DrawClock.throttle = keep


# S4: FUN_0041b8b0's person arm (0x41b96e..0x41b996): the eliminated tribe's
# ghosts are destroyed outright, its angels get health 2 (their think then
# dies); other tribes and ordinary people are untouched.
func run_s4(t) -> void:
	print("\n[S4: elimination destroys the tribe's ghosts and dooms its angels]")
	var ppl = People.new()
	var ghost: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 2, 30, 30)
	ghost["flags2"] = int(ghost.get("flags2", 0)) | Person.FLAG2_GHOST
	var angel: Dictionary = ppl.spawn(Person.M_PERSON_ANGEL, 2, 31, 30)
	angel["health"] = 9000
	var brave: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 2, 32, 30)
	var other_angel: Dictionary = ppl.spawn(Person.M_PERSON_ANGEL, 1, 33, 30)
	other_angel["health"] = 9000
	var other_ghost: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 34, 30)
	other_ghost["flags2"] = int(other_ghost.get("flags2", 0)) | Person.FLAG2_GHOST
	var bh := int(brave["health"])
	var evs: Array = MainScript.elimination_person_arm(ppl, 2)
	t.check(not ppl.list.has(ghost), "the tribe's ghost is destroyed (FUN_004ef180)")
	t.eq(evs.size(), 1, "one destroy event")
	if evs.size() == 1:
		t.check(is_same(evs[0]["person"], ghost) and bool(evs[0]["ghost"]),
			"...flagged a destroy (no death routine, no soul)")
	t.eq(int(angel["health"]), 2, "its angel's +0x6e = 2")
	t.eq(int(brave["health"]), bh, "an ordinary follower is untouched here")
	t.eq(int(other_angel["health"]), 9000, "another tribe's angel is untouched")
	t.check(ppl.list.has(other_ghost), "another tribe's ghost is untouched")
	const Angel := preload("res://sim/Angel.gd")
	var w = _flat_world()
	var an = Angel.new()
	an.world = w
	an.people = ppl
	var a2 = an._spawn_angel(2, 40 * 512 + 256, 40 * 512 + 256)
	if a2 != null:
		ppl.list.erase(ghost)
		MainScript.elimination_person_arm(ppl, 2)
		an._think(a2)
		t.check(bool(a2["dying"]), "health 2 -> the role-0 think marks it dying (+0x93 |= 1)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var f := src.find("func _cleanup_eliminated(")
	t.check(src.substr(f, 2500).find("elimination_person_arm(people, tribe)") >= 0,
		"_cleanup_eliminated runs it")


# A1: CONSTRUCT state 5 is FUN_004f8490(player, 2, 2, -1, 1, site, 0, 2):
# braves the shared gather offers under flags 0, nearest the site, always 2,
# each parked (state 0xe); state 7 un-parks them after the dispatch.
func run_a1(t) -> void:
	print("\n[A1: the AI construction gather is FUN_004f8490 with flags 0]")
	var g: Dictionary = t._attack_world(0)
	var sim = g["sim"]
	var ppl = g["people"]
	var near: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	var mid: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 43, 40)
	var far: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 47, 40)
	var warrior: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 40, 40)
	var task := {"site": Vector2i(40, 40), "crew": [near]}
	var got: Array = sim._gather_builders(1, task)
	t.eq(got.size(), 2, "the count is FUN_004f5d20() = 2, whatever the crew already holds")
	t.check(got.size() == 2 and is_same(got[0], near) and is_same(got[1], mid),
		"nearest the site first (0x4f8390), braves only (the warrior at the site is not taken)")
	t.check(not got.has(far), "the third is left")
	# The candidate test is the gather's own: a brave the flags-0 test refuses
	# is not taken, one it accepts is.
	for p in [near, mid, far]:
		t.eq(sim._gather_available(1, p, Person.M_PERSON_BRAVE, 0), true,
			"setup: an idle brave is available under flags 0")
	near["held"] = 1
	var avail_held: bool = sim._gather_available(1, near, Person.M_PERSON_BRAVE, 0)
	var got2: Array = sim._gather_builders(1, {"site": Vector2i(40, 40), "crew": []})
	t.eq(got2.has(near), avail_held, "a brave is taken exactly when _gather_available(.., 0) offers him")
	near["held"] = 0
	# State 5 parks the takers; state 7 dispatches and un-parks.
	var src := FileAccess.get_file_as_string("res://sim/GameAISim.gd")
	var s5 := src.find("var got := _gather_builders(player, t)")
	t.check(s5 >= 0 and src.substr(s5, 700).find("park_person(q)") >= 0, "state 5 parks each taker (0x4c7048..0x4c7062)")
	var s7 := src.find('n = int(join_plan.call(int(t["plan"]), t["crew"]))')
	t.check(s7 >= 0 and src.substr(s7, 300).find("unpark_all(player)") >= 0,
		"state 7 un-parks after the dispatch (0x4c7178)")
	t.check(src.find("func _free_brave(") < 0, "the hand-written filter is gone")
	t.eq(warrior["owner"], 1, "(warrior kept for the subtype check)")


# R1: the triplanar rock on steep faces is OURS — a look key, off in the
# Faithful look (the engine's only steepness term is cliff0), applied live
# through the terrain material's cliff_amount.
func run_r1(t) -> void:
	print("\n[R1: the rock blend is an Ascension look key, off in Faithful]")
	const SettingsScript := preload("res://Settings.gd")
	const LookRows := preload("res://ui/LookRows.gd")
	t.eq(SettingsScript.LOOK_FAITHFUL.get("rock_blend", "missing"), "off", "Faithful look: no rock blend")
	var st = SettingsScript.new()
	t.eq(st.rock_blend, "on", "the Ascension default keeps it")
	var row := {}
	for r in LookRows.ROWS:
		if String(r["key"]) == "rock_blend":
			row = r
	t.check(not row.is_empty() and String(row["group"]) == "Terrain"
		and (row["choices"] as Array).has("off"), "a Terrain row on the Ascension page, Faithful value included")
	t.check("rock_blend" in MainScript.LOOK_TERRAIN_KEYS, "a terrain key: the material is re-applied live")
	t.eq([MainScript.rock_blend_amount("off"), MainScript.rock_blend_amount("on")], [0.0, 1.0],
		"cliff_amount 0 / 1")
	var m = MainScript.new()
	m.settings = st
	var sm := ShaderMaterial.new()
	sm.shader = preload("res://render/terrain.gdshader")
	st.rock_blend = "off"
	m._apply_ground_look(sm)
	t.eq(float(sm.get_shader_parameter("cliff_amount")), 0.0, "the Faithful look writes 0 into the terrain")
	st.rock_blend = "on"
	m._apply_ground_look(sm)
	t.eq(float(sm.get_shader_parameter("cliff_amount")), 1.0, "...and the Ascension look 1")
	m.free()


# S2: FUN_004d92b0's way back, 0x4d937c..0x4d93de: a returnee whose tribe is a
# computer player (+0xc1f == 1) is given command 3 (0x43b2a0) to that
# player's base point FUN_004f6020; a human's is not.
func run_s2(t) -> void:
	print("\n[S2: a computer player's hypnotised man is sent home]")
	var ppl = People.new()
	ppl.hypno_ai_home = func(o: int) -> Vector2i:
		return Vector2i(10, 12) if o == 2 else Vector2i(-1, -1)
	for home in [2, 0]:
		var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 40, 40)
		p["flags2"] = int(p["flags2"]) | Person.FLAG2_HYPNOTISED
		p["hypno_owner"] = home
		p["hypno_turns"] = 1
		p["phase"] = 0
		ppl.events.clear()
		ppl._hypno_turn(p)
		var ev: Dictionary = {}
		for e in ppl.events:
			if String(e["kind"]) == "unhypnotised":
				ev = e
		t.check(not ev.is_empty() and int(ev["person"]["owner"]) == home, "home %d: the new person is his" % home)
		if home == 2:
			t.eq(ev.get("ai_cmd3", null), Vector2i(10, 12), "a computer player's: command 3 to its base point")
		else:
			t.check(not ev.has("ai_cmd3"), "a human's: no command")
	# Main's answer is the AI's base for a computer slot, none for a human.
	const GameAISim := preload("res://sim/GameAISim.gd")
	var m = MainScript.new()
	m.ai_sim = GameAISim.new()
	m.ai_sim.computer_players = {2: true}
	m.ai_sim.base_latch = {2: Vector2i(33, 44)}
	t.eq(m._hypno_ai_home(2), Vector2i(33, 44), "computer slot: GameAISim._base_cell (FUN_004f6020)")
	t.eq(m._hypno_ai_home(0), Vector2i(-1, -1), "human slot: none (+0xc1f != 1)")
	m.free()
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.find('_ai_order_party_to(int(e.person.owner), [e["person"]], hc.x, hc.y, "hypno_home")') >= 0,
		"Main issues the order on the unhypnotised event")


# U7: a type-0x13 building's popup point is its anchor cell's centre
# ((x & 0xfe00) + 0x100) on the ground, lifted 0x140 — whatever seat offset
# the drawn node carries.
func run_u7(t) -> void:
	print("\n[U7: the type-0x13 popup point is the anchor cell's centre]")
	const GlobeMesh := preload("res://render/GlobeMesh.gd")
	var was_flat: bool = GlobeMesh.flat
	GlobeMesh.flat = true
	var w = _flat_world(300)
	var ground: Vector3 = GlobeMesh.cell_pos(w, 50, 60)
	var off := Vector3(0.37, 0.0, -0.21)
	var lift := MainScript.POPUP_LIFT_0x13 / MainScript.ALT_PER_CELL
	var want: Vector3 = ground + Vector3(0.0, lift, 0.0)
	var xf := Transform3D(Basis.IDENTITY, ground + off)
	var got: Vector3 = MainScript.type13_popup_point(xf, off)
	t.check(got.distance_to(want) < 1e-4,
		"the seat offset is taken back off: cell_pos(anchor) + 0x140 up (%s vs %s)" % [str(got), str(want)])
	var yaw := Transform3D(Basis(Vector3.UP, 1.1), ground + off)
	t.check(MainScript.type13_popup_point(yaw, off).distance_to(want) < 1e-4,
		"...at any facing (the lift is along the node's up)")
	t.eq(MainScript.POPUP_LIFT_0x13, 0x140, "record[+8] = 0x140 for type 0x13 (FUN_00509000)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.find("return type13_popup_point(n3.global_transform,") >= 0, "the popup path uses it")
	GlobeMesh.flat = was_flat


# A7: WORSHIP state 3's shaman step (0x4cf706..0x4cf74d) skips her — and does
# not count her — when FUN_004f2430 says another task has claimed her (+0xaf).
func run_a7(t) -> void:
	print("\n[A7: the worship gather passes by a claimed shaman]")
	for claim in [0, 3]:
		var g: Dictionary = t._attack_world(0)
		var sim = g["sim"]
		var sh: Dictionary = g["people"].spawn(Person.M_PERSON_MEDICINE_MAN, 1, 40, 40)
		sh["ai_claim"] = claim
		var task := {"cursor": 5, "party": [], "got": 0, "count": 1,
			"quota": {2: 0, 3: 0, 4: 0, 5: 0, 6: 0, 7: 1, 1: 0}, "marker": 0,
			"_cell": Vector2i(40, 40), "state": 3}
		sim._pray_class_step(1, task)
		if claim == 0:
			t.check((task["party"] as Array).has(sh), "unclaimed: she joins")
		else:
			t.check(not (task["party"] as Array).has(sh), "claimed (+0xaf = 3): she is passed by")
			t.eq(int(task["got"]), 0, "...and not counted (0x4cf72a jumps past the inc)")


# A2 (state 5): DEFEND_BASE's dispatch, 0x4c62a0..0x4c634d — preachers get a
# command-3 ring to the target when FUN_004f5d30 finds standable ground there
# (or in the 24-cell spiral round it); everyone else, and the preachers when
# it does not, get command 0x13 radius 8.
func run_a2(t) -> void:
	print("\n[A2: DEFEND_BASE state 5 dispatch and its sea check]")
	const PersonCommands := preload("res://sim/PersonCommands.gd")
	var g: Dictionary = t._attack_world(0)
	var sim = g["sim"]
	var ppl = g["people"]
	var pr: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 1, 38, 40)
	var wa: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 38, 41)
	var calls: Array = []
	sim.order_ring = func(_pl: int, party: Array, _wp: Vector2i, cmds: Array) -> int:
		calls.append([party.duplicate(), int((cmds[0] as Dictionary)["type"]), cmds[0]])
		return party.size()
	var task := {"party": [pr, wa], "target": Vector2i(40, 40)}
	t.check(sim.defend_sea_ok(Vector2i(40, 40)), "setup: the target is on land")
	sim._defend_dispatch(1, task, Vector2i(40, 40))
	t.eq(calls.size(), 2, "two rings")
	if calls.size() == 2:
		t.check(calls[0][0] == [pr] and int(calls[0][1]) == PersonCommands.CMD_MOVE,
			"first: the preacher alone, command 3")
		t.check(calls[1][0] == [wa] and int(calls[1][1]) == PersonCommands.CMD_ATTACK_AREA
			and int(calls[1][2]["rx"]) == 8 and int(calls[1][2]["ry"]) == 8,
			"then the rest: command 0x13, radius 0x808")
	calls.clear()
	# A target in open sea with no standable cell within the spiral.
	var sea := Vector2i(100, 100)
	t.check(not sim.defend_sea_ok(sea), "open sea: FUN_004f5d30 finds nothing")
	sim._defend_dispatch(1, task, sea)
	t.eq(calls.size(), 1, "one ring")
	if calls.size() == 1:
		t.check((calls[0][0] as Array).has(pr) and (calls[0][0] as Array).has(wa)
			and int(calls[0][1]) == PersonCommands.CMD_ATTACK_AREA,
			"the preacher attacks with the rest")
	# The spiral: water on the target, land one cell off still passes.
	t.check(sim.defend_sea_ok(Vector2i(50, 40)) == (sim.stand_code(Vector2i(50, 40)) == 0
		or range(24).any(func(k): return sim.stand_code(Vector2i(50, 40) + sim.spiral_off(k)) == 0)),
		"the answer is the stand test over the cell and its 24-cell spiral")
