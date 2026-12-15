extends RefCounted
#
# SHOCKWAVE: the Ascension custom spell (sim/ShockwaveSpell.gd, OURS). Who is
# pushed (enemies and friends, not her), the falloff, the slight damage (enemies
# only), the flight / landing / drowning through the game's own path (the Blast's
# knock into sim/Tornado.gd), her invulnerability, the blast on the slam frame of
# the baked clip, the fizzle, determinism, the rules gate, the registry entry and
# that Sacrifice shares the guard and the stage hook. run_tests.gd's
# test_shockwave hands itself in as `t`.

const PopWorld = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Tornado = preload("res://sim/Tornado.gd")
const Shockwave = preload("res://sim/Shockwave.gd")
const SpellRange = preload("res://sim/SpellRange.gd")
const ShockwaveSpell = preload("res://sim/ShockwaveSpell.gd")

const CX := 64
const CY := 64


func run(t) -> void:
	print("\n[shockwave: push, falloff, damage, flight, drowning, guard, slam frame, determinism]")
	_numbers(t)
	_slam_frame(t)
	_who_and_falloff(t)
	_damage(t)
	_flight_and_landing(t)
	_water(t)
	_invulnerable(t)
	_timing_and_fizzle(t)
	_determinism(t)
	_rules_registry_and_sharing(t)


func _flat(h: int):
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = h
	return w


# A flat world, the people, the tornado (the flight) and the Blast shockwave whose
# knock the spell borrows, wired as Main wires them.
func _setup(h := 300) -> Dictionary:
	var w = _flat(h)
	var ppl = People.new()
	var tor = Tornado.new()
	tor.world = w
	tor.people = ppl
	var sw = Shockwave.new()
	sw.world = w
	sw.people = ppl
	sw.tornado = tor
	var s = ShockwaveSpell.new()
	s.world = w
	s.people = ppl
	s.shock = sw
	return {"w": w, "ppl": ppl, "tor": tor, "sw": sw, "s": s}


func _find(evs: Array, kind: String) -> Variant:
	for e in evs:
		if String(e.get("kind", "")) == kind:
			return e
	return null


# Run the spell up to and including its slam turn; returns that turn's events.
func _to_slam(s) -> Array:
	var last: Array = []
	for _i in range(ShockwaveSpell.SLAM_AT):
		last = s.turn()
	return last


func _has(arr: Array, p) -> bool:
	for a in arr:
		if is_same(a, p):
			return true
	return false


func _dist(p: Dictionary) -> int:
	var q: Vector2i = ShockwaveSpell.point_of(p)
	return SpellRange.distance(q.x, q.y, CX * 512 + 256, CY * 512 + 256)


func _numbers(t) -> void:
	var S = ShockwaveSpell
	t.eq(S.RADIUS, 2816, "numbers: the radius is 5.5 cells")
	t.eq(S.strength_pct(0), 100, "numbers: full push at her feet")
	t.eq(S.strength_pct(S.RADIUS), 0, "numbers: no push at the rim")
	t.eq(S.strength_pct(S.RADIUS / 2), 50, "numbers: half the push at half the radius (the Blast's linear (R-d)/R)")
	t.eq(S.strength_pct(S.RADIUS * 3), 0, "numbers: ...and none past it")
	var falling := true
	var prev := 1000
	for d in range(0, S.RADIUS + 1, 64):
		var v: int = S.strength_pct(d)
		if v > prev:
			falling = false
		prev = v
	t.check(falling, "numbers: the push never rises with distance")
	t.eq(S.damage_at(0), S.DAMAGE_CORE, "numbers: full direct damage at her feet")
	t.eq(S.damage_at(S.RADIUS), S.DAMAGE_CORE * S.DAMAGE_EDGE_PCT / 100, "numbers: DAMAGE_EDGE_PCT of it at the rim")
	t.check(S.damage_at(S.RADIUS / 2) < S.damage_at(0) and S.damage_at(S.RADIUS / 2) > S.damage_at(S.RADIUS),
		"numbers: the damage falls between")
	t.check(S.DAMAGE_CORE > 0 and S.DAMAGE_CORE <= 150, "numbers: SLIGHT (a tenth of a brave's life, not a killer)")
	t.check(S.LATERAL <= 192, "numbers: the push is within the engine's horizontal speed clamp (192)")
	t.check(S.UP >= 200, "numbers: the throw lands past the fall-damage line (vz <= -200)")
	t.check(S.RADIUS > 0x500 * 2, "numbers: far wider than the Blast's own knock (R = 0x500)")
	# the timeline
	t.eq(S.stage_at(0), S.STAGE_WINDUP, "timeline: the cast starts in the wind-up")
	t.eq(S.stage_at(S.SLAM_AT - 1), S.STAGE_WINDUP, "timeline: ...until the turn before the slam")
	t.eq(S.stage_at(S.SLAM_AT), S.STAGE_SLAM, "timeline: the slam stage begins on the slam turn")
	t.check(absf(S.clip_phase(float(S.SLAM_AT)) - S.SLAM_PHASE) < 1e-6, "timeline: the clip is at SLAM_PHASE on the slam turn")
	t.check(S.clip_phase(0.0) == 0.0 and S.clip_phase(1000.0) == 1.0, "timeline: the clip starts at 0 and ends at 1")
	var mono := true
	var pp := -1.0
	for a in range(0, 80):
		var ph: float = S.clip_phase(float(a))
		if ph < pp:
			mono = false
		pp = ph
	t.check(mono, "timeline: the clip phase never runs backwards")
	t.check(S.END_AT > S.SLAM_AT, "timeline: the spell outlasts the slam (she stands back up)")
	# the lift: up, hold, hard drop, zero at the slam
	t.eq(S.lift_frac(0.0), 0.0, "lift: on the ground at the cast")
	t.check(S.lift_frac(float(S.RISE_END)) > 0.99, "lift: fully up by RISE_END")
	t.check(S.lift_frac(float(S.DROP_FROM)) > 0.99, "lift: held until DROP_FROM")
	t.check(S.lift_frac(float(S.SLAM_AT) - 0.01) < 0.01, "lift: back on the ground as the slam lands")
	t.eq(S.lift_frac(float(S.SLAM_AT)), 0.0, "lift: none from the slam on")
	var drop_fast: bool = (S.lift_frac(float(S.DROP_FROM) + 3.0) - S.lift_frac(float(S.SLAM_AT) - 0.01)) \
		> (S.lift_frac(float(S.RISE_END) - 3.0) - S.lift_frac(float(S.RISE_END) - 6.0))
	t.check(drop_fast, "lift: the drop is harder than the rise")


# THE SLAM FRAME. The blast must go off on the turn the baked clip's staff meets
# the ground. Read the clip's rows straight from the VAT (the poses the game
# plays): the lowest vertex of each row, in model metres. On row 11 the staff tip
# is at the ground (-0.02 m at worst), on row 12 it is buried 0.33 m; SLAM_ROW
# lies between them, and every earlier row is clear of the ground.
func _slam_frame(t) -> void:
	var dir := "res://ascension_data/units/"
	var info_f := FileAccess.open(dir + "shaman_blue.json", FileAccess.READ)
	var vat_f := FileAccess.open(dir + "shaman_blue_vat.bin", FileAccess.READ)
	if info_f == null or vat_f == null:
		t.check(false, "slam frame: the baked shaman files are missing")
		return
	var info: Dictionary = JSON.parse_string(info_f.get_as_text())
	var clip: Dictionary = info["clips"]["shock_cast"]
	var W := int(info["vat_width"])
	var bytes := vat_f.get_buffer(vat_f.get_length())
	var row0 := int(clip["row"])
	t.eq(int(clip["frames"]), ShockwaveSpell.CLIP_ROWS + 1, "slam frame: the clip has the 24 rows the timeline assumes")
	t.check(not bool(clip["loop"]), "slam frame: and plays once")
	t.check(absf(float(clip["fps"]) - ShockwaveSpell.CLIP_FPS) < 0.01, "slam frame: at the rate the timeline assumes")
	var ymin: Array = []
	for r in range(int(clip["frames"])):
		var lo := 1e9
		for x in range(W):
			var off := ((row0 + r) * W + x) * 8 + 2          # the y half of (x, y, z, w)
			lo = minf(lo, bytes.decode_half(off))
		ymin.append(lo)
	var clear := true
	for r in range(0, 11):
		if float(ymin[r]) < -0.03:
			clear = false
	t.check(clear, "slam frame: rows 0..10, the staff is above the ground")
	t.check(float(ymin[11]) > -0.05, "slam frame: row 11, the staff tip is at the ground")
	t.check(float(ymin[12]) < -0.25, "slam frame: row 12, the staff is buried")
	t.check(ShockwaveSpell.SLAM_ROW >= 11.0 and ShockwaveSpell.SLAM_ROW <= 12.0,
		"slam frame: SLAM_ROW is between the last clear row and the first buried one")
	# ...and the sim fires the wave on exactly that phase
	var st := _setup()
	var s = st["s"]
	var sh: Dictionary = st["ppl"].spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	s.cast(0, sh)
	var fired_at := -1
	for turn in range(1, ShockwaveSpell.END_AT + 2):
		if _find(s.turn(), "shockwave_slam") != null:
			fired_at = turn
	t.eq(fired_at, ShockwaveSpell.SLAM_AT, "slam frame: the wave fires on turn SLAM_AT, not a turn either side")
	var row := ShockwaveSpell.clip_phase(float(fired_at)) * float(ShockwaveSpell.CLIP_ROWS)
	t.check(absf(row - ShockwaveSpell.SLAM_ROW) < 0.01, "slam frame: ...when the clip is on SLAM_ROW")


func _who_and_falloff(t) -> void:
	var st := _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var enemy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 1, CY)
	var friend: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX - 1, CY)
	var friend_w: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, CX, CY + 2)
	var mid: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 3, CY)
	var wild: Dictionary = ppl.spawn(Person.M_PERSON_WILD, Person.OWNER_NONE, CX, CY - 2)
	var other_sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 1, CX + 2, CY + 2)
	var far: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 8, CY)
	var shielded: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX - 2, CY + 1)
	shielded["flags3"] = int(shielded["flags3"]) | Person.FLAG3_SHIELDED
	var aboard: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 1, CY - 1)
	aboard["veh"] = 5
	var dead: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX - 1, CY - 1)
	dead["dead"] = true
	var allied_p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 2, CX + 1, CY + 1)
	s.cast(0, sh)
	var evs := _to_slam(s)
	var e = _find(evs, "shockwave_slam")
	t.check(e != null, "who: the slam event fires")
	var pushed: Array = e["pushed"]
	t.check(_has(pushed, enemy), "who: an enemy brave is pushed")
	t.check(_has(pushed, friend) and _has(pushed, friend_w), "who: her own people are pushed too")
	t.check(_has(pushed, wild), "who: a wild man is pushed")
	t.check(_has(pushed, other_sh), "who: another tribe's shaman is pushed")
	t.check(_has(pushed, allied_p), "who: a third tribe's man is pushed")
	t.check(_has(pushed, mid), "who: a man 3 cells out is pushed")
	t.check(not _has(pushed, sh), "who: NOT her")
	t.check(not _has(pushed, far), "who: not a man 8 cells out (the radius is 5.5)")
	t.check(not _has(pushed, shielded), "who: not a man under a Magical Shield")
	t.check(not _has(pushed, aboard), "who: not someone aboard a vehicle")
	t.check(not _has(pushed, dead), "who: not the dead")
	t.eq(int(sh.get("vx", 0)) + int(sh.get("vy", 0)), 0, "who: she has no velocity")
	t.check(not bool(sh.get("thrown", false)), "who: ...and is never thrown")
	t.check(bool(enemy.get("thrown", false)), "who: the pushed are flagged thrown (the tornado's flight)")
	t.check(st["tor"].victims.has(enemy), "who: ...and handed to Tornado.launch")
	# the direction: away from her, on each side
	t.check(int(enemy["vx"]) > 0 and int(friend["vx"]) < 0, "push: away from her, east and west")
	t.check(int(friend_w["vy"]) > 0 and int(wild["vy"]) < 0, "push: ...and south and north (grid y)")
	# the falloff, by distance: near > mid
	var vn := absi(int(enemy["vx"]))
	var vm := absi(int(mid["vx"]))
	t.check(vn > vm and vm > 0, "falloff: the man at 1 cell is pushed harder than the man at 3 cells (%d > %d)" % [vn, vm])
	t.check(int(enemy["vz"]) > int(mid["vz"]), "falloff: ...and thrown higher")
	# exact figure: the Blast's `lateral * (R - d) / R`, d from FUN_004503f0
	var d1 := _dist(enemy)
	var want := ShockwaveSpell.LATERAL * (ShockwaveSpell.RADIUS - d1) / ShockwaveSpell.RADIUS
	# FUN_004e93f0 adds its slope term: on flat ground the speed is 1/16 up (m clamps to 1).
	want += want / 16
	t.check(absi(absi(int(enemy["vx"])) - want) <= 2, "falloff: the impulse is lateral * (R - d) / R, slope-scaled (%d vs %d)" % [int(enemy["vx"]), want])
	# the events Main reports: one entry per pushed, no extras left on the borrowed shockwave
	t.eq(st["sw"].events.size(), 0, "who: the borrowed Blast shockwave's own event list is untouched")


func _damage(t) -> void:
	var st := _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var enemy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 1, CY)
	var enemy_far: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX, CY - 4)
	var friend: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX - 1, CY)
	var wild: Dictionary = ppl.spawn(Person.M_PERSON_WILD, Person.OWNER_NONE, CX, CY + 2)
	var h_enemy := int(enemy["health"])
	var h_far := int(enemy_far["health"])
	var h_friend := int(friend["health"])
	var h_wild := int(wild["health"])
	var d_enemy := _dist(enemy)
	var d_far := _dist(enemy_far)
	s.cast(0, sh)
	_to_slam(s)
	var lost := h_enemy - int(enemy["health"])
	t.eq(lost, ShockwaveSpell.damage_at(d_enemy), "damage: an enemy 1 cell out loses damage_at(d) (%d)" % lost)
	var lost_far := h_far - int(enemy_far["health"])
	t.eq(lost_far, ShockwaveSpell.damage_at(d_far), "damage: ...an enemy 4 cells out loses less (%d)" % lost_far)
	t.check(lost > lost_far and lost_far > 0, "damage: falls with distance but is not zero inside the radius")
	t.check(lost < 150, "damage: SLIGHT: nowhere near a brave's life")
	t.eq(h_friend - int(friend["health"]), 0, "damage: her own man takes no direct damage")
	t.eq(h_wild - int(wild["health"]), 0, "damage: nor a wild man")
	t.check(int(enemy["health"]) > 0, "damage: and nobody dies of it")


# The flight is the game's: land, take the landing damage, get up. A man at her
# feet is thrown ~14 turns and lands at vz <= -200 (fall damage); he comes down
# farther away than he started, and the tornado pass is the only thing moving him.
func _flight_and_landing(t) -> void:
	var st := _setup()
	var w = st["w"]
	var ppl = st["ppl"]
	var tor = st["tor"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var friend: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 1, CY)
	var feet: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX, CY)
	var hp0 := int(friend["health"])
	var feet_hp0 := int(feet["health"])
	var x0 := int(friend.get("px", int(friend["gx"]) * 512 + 256))
	s.cast(0, sh)
	_to_slam(s)
	var landed := false
	var damaged := false
	var feet_damaged := false
	var airborne := false
	var settled := false
	for _i in range(120):
		for e in tor.turn():
			if e["person"] == feet and String(e["kind"]) == "land":
				feet_damaged = feet_damaged or bool(e["damage"])
			if e["person"] != friend:
				continue
			match String(e["kind"]):
				"land":
					landed = true
					damaged = damaged or bool(e["damage"])
				"settle":
					settled = true
		if bool(friend.get("airborne", false)):
			airborne = true
		ppl.turn(w)
		if settled and feet_damaged:
			break
	t.check(airborne, "flight: the man is thrown into the air")
	t.check(landed and settled, "flight: he lands and gets up (the tornado pass's own events)")
	t.check(feet_damaged and int(feet["health"]) < feet_hp0,
		"flight: the man thrown from her feet lands at vz <= -200 and the landing hurts (the game's own fall damage)")
	t.check(not damaged, "flight: ...while one thrown a cell out lands gently (weaker throw, under the line)")
	var x1 := int(friend["px"])
	t.check(x1 - x0 > 512 * 2, "flight: he comes down well away from her (%d units east)" % (x1 - x0))
	t.check(int(friend["health"]) > 0, "flight: and lives")
	t.check(not bool(sh.get("thrown", false)), "flight: she stays where she is")
	# a man out at the rim is hardly moved
	var st2 := _setup()
	var sh2: Dictionary = st2["ppl"].spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var rim: Dictionary = st2["ppl"].spawn(Person.M_PERSON_BRAVE, 0, CX + 5, CY)
	var near: Dictionary = st2["ppl"].spawn(Person.M_PERSON_BRAVE, 0, CX + 1, CY - 1)
	st2["s"].cast(0, sh2)
	_to_slam(st2["s"])
	t.check(absi(int(rim["vx"])) < absi(int(near["vx"])) / 3, "flight: a man at the rim gets under a third of a near man's push")


func _water(t) -> void:
	var st := _setup()
	var w = st["w"]
	var ppl = st["ppl"]
	var tor = st["tor"]
	var s = st["s"]
	# open sea from 3 cells east of her
	for y in range(CY - 6, CY + 7):
		for x in range(CX + 3, CX + 14):
			w.set_alt(x, y, 0)
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 1, CY)
	var dry: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX - 2, CY)
	ppl.turn(w)
	s.cast(0, sh)
	_to_slam(s)
	var sank := false
	var water_land := false
	for _i in range(160):
		for e in tor.turn():
			if e["person"] == b and String(e["kind"]) == "land" and bool(e["water"]):
				water_land = true
		for e in ppl.turn(w):
			if e["person"] == b and String(e["kind"]) == "sink":
				sank = true
	t.check(water_land, "water: the man thrown east comes down in the sea")
	t.check(sank, "water: ...and drowns through the normal path (a 'sink' event from the person think)")
	t.check(int(dry["state"]) != Person.STATE_SINK and int(dry["health"]) > 0,
		"water: the man thrown west, over land, is fine")
	t.check(int(sh["health"]) > 0, "water: and she is untouched")


func _invulnerable(t) -> void:
	var st := _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var control: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 1, CX + 20, CY)
	var hp := int(sh["health"])
	t.check(ppl.damage(control, 500, 1) > 0, "invulnerable: control (unguarded) takes damage")
	s.cast(0, sh)
	t.check(bool(sh.get("sac_guard", false)), "invulnerable: the cast guards her (Sacrifice's own guard)")
	t.eq(ppl.damage(sh, 5000, 1), 0, "invulnerable: an ordinary hit does nothing")
	t.eq(ppl.damage(sh, 5000, 1, true), 0, "invulnerable: ...nor a shield-ignoring one")
	t.check((int(sh["flags3"]) & Person.FLAG3_SHIELDED) != 0, "invulnerable: the shield bit is up for the paths that respect one")
	# guarded to the very end, through the slam
	for _i in range(ShockwaveSpell.END_AT - 1):
		s.turn()
	t.check(bool(sh.get("sac_guard", false)) and int(sh["health"]) == hp, "invulnerable: guarded through the slam, the turn before the end")
	var evs: Array = s.turn()
	t.check(_find(evs, "shockwave_end") != null, "invulnerable: the spell ends on END_AT")
	t.check(not sh.has("sac_guard"), "invulnerable: the guard lifts")
	t.check((int(sh["flags3"]) & Person.FLAG3_SHIELDED) == 0, "invulnerable: the borrowed shield bit is gone")
	t.check(ppl.damage(sh, 100, 1) > 0, "invulnerable: and she can be hurt again")
	# a shield she already had is kept
	var st2 := _setup()
	var sh2: Dictionary = st2["ppl"].spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	sh2["flags3"] = int(sh2["flags3"]) | Person.FLAG3_SHIELDED
	st2["s"].cast(0, sh2)
	for _i in range(ShockwaveSpell.END_AT):
		st2["s"].turn()
	t.check((int(sh2["flags3"]) & Person.FLAG3_SHIELDED) != 0, "invulnerable: a Magical Shield she already carried survives the spell")


func _timing_and_fizzle(t) -> void:
	var st := _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var enemy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 1, CY)
	var dead_sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 20, 20)
	dead_sh["dead"] = true
	t.check(s.cast(0, dead_sh).is_empty() and not s.is_busy(), "cast: a dead shaman cannot cast")
	t.check(not ShockwaveSpell.shaman_ready(null) and not ShockwaveSpell.shaman_ready(ppl.spawn(Person.M_PERSON_BRAVE, 0, 3, 3)),
		"cast: nor nobody, nor a brave")
	var h: Dictionary = s.cast(0, sh)
	t.check(not h.is_empty() and s.is_busy(), "cast: a living shaman starts it")
	t.check(_find(s.take_new(), "shockwave_new") != null, "cast: and announces it")
	var early := false
	for _i in range(ShockwaveSpell.SLAM_AT - 1):
		if _find(s.turn(), "shockwave_slam") != null:
			early = true
	t.check(not early, "timing: nothing fires before the slam turn")
	t.eq(int(enemy.get("vx", 0)), 0, "timing: nobody has moved the turn before the slam")
	t.check(_find(s.turn(), "shockwave_slam") != null, "timing: the slam fires on SLAM_AT")
	t.check(int(enemy["vx"]) != 0, "timing: ...and the push lands that same turn")
	var again := 0
	for _i in range(ShockwaveSpell.END_AT):
		if _find(s.turn(), "shockwave_slam") != null:
			again += 1
	t.eq(again, 0, "timing: it fires once")
	t.check(not s.is_busy(), "timing: and is over after END_AT")
	# a fizzle: she dies before the slam
	var st2 := _setup()
	var sh2: Dictionary = st2["ppl"].spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var e2: Dictionary = st2["ppl"].spawn(Person.M_PERSON_BRAVE, 1, CX + 1, CY)
	st2["s"].cast(0, sh2)
	for _i in range(10):
		st2["s"].turn()
	sh2["dead"] = true
	var evs: Array = st2["s"].turn()
	t.check(_find(evs, "shockwave_abort") != null, "fizzle: losing her aborts the spell")
	var slammed := false
	for _i in range(ShockwaveSpell.END_AT):
		if _find(st2["s"].turn(), "shockwave_slam") != null:
			slammed = true
	t.check(not slammed, "fizzle: and no slam ever fires")
	t.eq(int(e2.get("vx", 0)), 0, "fizzle: the enemy was never touched")
	t.check(not sh2.has("sac_guard") and not st2["s"].is_busy(), "fizzle: the guard is lifted and the spell is gone")


func _determinism(t) -> void:
	var out: Array = []
	for _run in range(2):
		var st := _setup()
		var ppl = st["ppl"]
		var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
		for k in range(12):
			ppl.spawn(Person.M_PERSON_BRAVE, k % 3, CX - 5 + (k * 7) % 11, CY - 4 + (k * 5) % 9)
		st["s"].cast(0, sh)
		_to_slam(st["s"])
		for _i in range(40):
			st["tor"].turn()
			ppl.turn(st["w"])
		var sig := ""
		for p in ppl.list:
			sig += "%d,%d,%d;" % [int(p["gx"]), int(p["gy"]), int(p["health"])]
		out.append(sig)
	t.check(out[0] == out[1] and out[0].length() > 20, "determinism: two runs of the same crowd end identically")


func _rules_registry_and_sharing(t) -> void:
	t.check(ShockwaveSpell.allowed("ascension") and not ShockwaveSpell.allowed("faithful"), "rules: Ascension only")
	var CS = load("res://sim/CustomSpells.gd")
	CS.clear()
	CS.load_modules()
	var e = CS.get_entry("shockwave")
	t.check(e != null, "registry: Shockwave is on the second page")
	if e != null:
		var hur = CS.get_entry("hurricane")
		var sac = CS.get_entry("sacrifice")
		t.check(int(e["cost"]) < int(hur["cost"]), "registry: cheaper than the Hurricane")
		t.check(int(e["recharge_turns"]) < int(hur["recharge_turns"]) and int(e["recharge_turns"]) < int(sac["recharge_turns"]),
			"registry: recharges faster than the Hurricane and Sacrifice (an escape tool)")
		t.check(int(e["charges"]) >= 1 and int(e["cap"]) >= 2, "registry: a charge in hand and room to hold more")
		t.check(FileAccess.file_exists(String(e["icon"])), "registry: its icon exists")
		var cur: Texture2D = CS.cursor_texture("shockwave")
		t.check(cur != null and cur.get_width() == 22, "registry: and its own cursor glyph")
		var slots: Dictionary = CS.slot_order()
		var taken := {}
		var unique := true
		for id in slots:
			if taken.has(slots[id]):
				unique = false
			taken[slots[id]] = true
		t.check(unique and slots.has("shockwave"), "registry: it has its own page cell")
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("if not ShockwaveSpell.allowed(rules()):"), "rules: Main's cast refuses outside Ascension rules")
	t.check(main_src.contains("_cast_stage(sh, SAC_STAGE_BANKS") and main_src.contains("_cast_stage(sh, SHOCK_STAGE_BANKS"),
		"sharing: Sacrifice and Shockwave go through the one stage hook")
	# Sacrifice's guard IS the shared guard
	var Sac = load("res://sim/SacrificeSpell.gd")
	var d := {"flags3": 0}
	Sac.guard(d)
	t.check(bool(d.get("sac_guard", false)) and (int(d["flags3"]) & Person.FLAG3_SHIELDED) != 0, "sharing: Sacrifice.guard still guards")
	Sac.release(d)
	t.check(not d.has("sac_guard") and int(d["flags3"]) == 0, "sharing: ...and releases")
	# the clip table: banks 209..212 -> shock_cast for every tribe
	for tribe in ["blue", "red", "yellow", "green"]:
		var f := FileAccess.open("res://ascension_data/units/shaman_%s_clips.json" % tribe, FileAccess.READ)
		var d2: Dictionary = JSON.parse_string(f.get_as_text())
		var ok := true
		for b in ["209", "210", "211", "212"]:
			if String(d2["banks"][b]["clip"]) != "shock_cast":
				ok = false
		t.check(ok, "clips: %s shaman banks 209..212 play shock_cast" % tribe)
	CS.clear()
