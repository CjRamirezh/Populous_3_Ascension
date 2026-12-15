extends RefCounted
#
# The win sequence, held to the footage audit's findings (docs/audit/pilot
# 2001.md / 2002.md): the celebration keeps its dancers' engine points, the
# elimination camera's lock lights the "Flyby mode" caption, the sky flash's
# clock, and the results box's geometry per resolution. run_tests.gd's
# test_victory_fixes hands itself in as `t`.

const Celebration = preload("res://sim/Celebration.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const WalkCast = preload("res://sim/WalkCast.gd")
const EngineWalk = preload("res://sim/EngineWalk.gd")
const Messages = preload("res://sim/Messages.gd")
const DrawClock = preload("res://sim/DrawClock.gd")
const IdleSim = preload("res://sim/Idle.gd")
const Victory = preload("res://sim/Victory.gd")


func run(t) -> void:
	print("\n[victory fixes]")
	_celebrant_keeps_point(t)
	_elim_lock_caption(t)
	_flash_clock(t)
	_results_box(t)
	_late_joiners(t)


# --- 1. A walker caught by the win keeps his engine point ----------------------
# FUN_00418e30 stamps state 0x29 on every one of the winner's people, walkers
# mid-route included. Main._halt_for_fight then clears `ordered`, and the next
# _ew_turns finished the engine walk with EngineWalk.finish -> WalkCast.release,
# which handed him back to the cell glide and ERASED px/py from under the dance:
# 112 'px' script errors in 360 ticks after a level-1 shaman kill.
func _celebrant_keeps_point(t) -> void:
	var ppl = People.new()
	ppl._world = t._mover_land()
	var cel = Celebration.new(ppl)
	var walker: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 41, 40)
	WalkCast.start(ppl, walker, 46, 40, 70, 3)
	walker["ew"] = true                       # an ordered engine walk (EngineWalk)
	walker["ordered"] = true
	t.check(walker.has("px") and bool(walker.get("wc_free", false)),
		"staging: the walker is on the engine mover")
	cel.start(0)
	t.eq(int(walker["state"]), Celebration.STATE, "the walker celebrates")
	t.check(walker.has("px") and walker.has("py"), "...on his engine point")
	t.check(not bool(walker.get("wc_free", false)) and not bool(walker.get("ew", false)),
		"...and the stamp ends his walk (state 0x29's think steers him now)")
	# What Main's _ew_turns does to a walker whose `ordered` went: finish him.
	walker["wc_free"] = true
	walker["ew"] = true
	EngineWalk.finish(ppl, walker, Vector2i(-1, -1))
	t.check(walker.has("px") and walker.has("py"),
		"a walk finished under a celebrant leaves px/py to the dance")
	WalkCast.release(walker)
	t.check(walker.has("px"), "...and so does a bare WalkCast.release")
	var ok := true
	for i in range(60):
		cel.turn()
		if not walker.has("px"):
			ok = false
	t.check(ok, "60 turns of the dance never lose the point")


# --- 2. The elimination camera's lock lights the "Flyby mode" caption -----------
# FUN_0041b6d0 state 0 `push 4 ; call 0x4af0a0` (0x41b705); FUN_004af0a0 ORs its
# argument into [0x89c6b1] (0x4af0ca); the caption FUN_00523200 tests that byte
# against 0xce (0x523238). 4 & 0xce != 0.
func _elim_lock_caption(t) -> void:
	t.eq(Messages.PAUSE_ELIM, 0x04, "the elimination camera's reason is bit 0x04")
	t.check((Messages.PAUSE_ELIM & Messages.CAPTION_MASK) != 0,
		"...which is inside the caption mask 0xce")
	var m = Messages.new()
	t.check(not m.caption_on(), "no caption with no reason set")
	m.pause_reasons |= Messages.PAUSE_ELIM
	t.check(m.caption_on(), "reason 4 alone captions 'Flyby mode'")
	m.pause_reasons &= ~Messages.PAUSE_ELIM
	t.check(not m.caption_on(), "...and the landing (FUN_004af1c0(4)) takes it down")
	# Main's lock goes through the same word (it used to be a private bool).
	var mn = load("res://Main.gd").new()
	mn.messages = Messages.new()
	mn._set_elim_lock(true)
	t.check(bool(mn._elim_locked) and mn.messages.caption_on(),
		"Main's elimination lock captions 'Flyby mode'")
	mn._set_elim_lock(false)
	t.check(not bool(mn._elim_locked) and not mn.messages.caption_on(),
		"...and its landing clears it")
	# The ORDER on a win: FUN_0041b610 only arms; the evaluator's
	# FUN_004af1c0(1) then clears every reason in the same turn; the lock is
	# taken on the next drawn frame by FUN_0041b6d0 state 0 and so survives.
	mn.shaman_home = {1: Vector2i(65, 87)}
	mn.focus_cell = Vector2(69.0, 52.0)
	mn._arm_elim_camera(1)
	t.check(mn._elim_cam != null and not bool(mn._elim_locked) and not mn.messages.caption_on(),
		"the arm (FUN_0041b610) takes no lock and starts no flight")
	mn._arma_unlock()                         # the win evaluator's FUN_004af1c0(1)
	mn._tick_camera_flight(0.0)               # the next drawn frame
	t.check(bool(mn._elim_locked) and mn.messages.caption_on(),
		"the first frame (FUN_0041b6d0 state 0) locks AFTER the win's clear: caption on")
	t.check(not mn._cflight.is_empty() and bool(mn._cflight["active"]),
		"...and starts the flight to the site")
	mn._cflight["active"] = false             # the flight lands (no world to step here)
	mn._tick_camera_flight(0.0)
	t.check(mn._elim_cam == null and not bool(mn._elim_locked) and not mn.messages.caption_on(),
		"the landing (FUN_004af1c0(4)) takes the lock and the caption down")
	mn.free()
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(not src.contains("_elim_locked = true") and src.count("_elim_locked = ") == 1,
		"nothing writes the lock bool except _set_elim_lock")


# --- 3. The sky flash steps once per main-loop ITERATION ------------------------
# FUN_0041b6d0 (one call per iteration, 0x4a4b7e) decrements [0x89d166] from 20
# and the draw indexes {48,72,96,72} by counter & 3. Footage of the original
# steps through exactly 72,96,72,48,... one level per DRAWN frame, so its length
# in seconds is the loop's drawn rate: 20 iterations, never 20 sim ticks or a
# wall-clock interval.
func _flash_clock(t) -> void:
	var M = load("res://Main.gd")
	var mn = M.new()
	var mat := ShaderMaterial.new()
	mn._sky_flash_mat = mat
	mn._flash_player = 1
	mn._flash_counter = M.FLASH_TURNS
	t.eq(int(M.FLASH_TURNS), 0x14, "armed with 20 (`mov byte [0x89d166], 0x14`)")
	DrawClock.reset()
	DrawClock.iter_steps = 0
	for i in range(30):
		mn._tick_flash(1.0)                 # a Godot frame with no loop iteration
	t.eq(int(mn._flash_counter), 20, "no iteration, no step - however long the frame")
	DrawClock.iter_steps = 1
	var alphas: Array = []
	var n := 0
	while int(mn._flash_counter) > 0 and n < 100:
		mn._tick_flash(0.0)
		n += 1
		var f: Vector4 = mat.get_shader_parameter("flash")
		alphas.append(int(round(f.w * 255.0)))
	t.eq(n, 20, "the flash lasts exactly 20 iterations")
	t.eq(alphas.slice(0, 8), [72, 96, 72, 48, 72, 96, 72, 48],
		"one tint level per iteration, starting on 72 - the footage's 30/48/30/12 R-B steps")
	t.eq(int(alphas[19]), 0, "the 20th iteration ends it (counter 0 draws nothing)")
	DrawClock.reset()
	mn.free()


# --- 4. The results box is a fixed pixel size from 640x480 up ------------------
# FUN_0042b940 (D3D) / FUN_00451b50 (sw): the box is built from f00t3's metrics,
# tile hfx 1462 and icon hfx 1028, all 1:1; only the font switch (4 below
# 640x480, FUN_0042bde0 0x42bdf1) and `hi` (> 220 lines) read the resolution.
# The retail capture's 302-of-640 px box is this 384 px box at 800x600.
func _results_box(t) -> void:
	var LS = load("res://sim/LevelStats.gd")
	var LE = load("res://ui/LevelEnd.gd")
	var PanelChrome = load("res://ui/PanelChrome.gd")
	var f: Dictionary = PanelChrome.bitmap_font(3)
	if f.is_empty():
		t.skipped += 1
		return
	var lang = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/lang00.json"))
	var strs: Array = lang["strings"]
	var tx := func(id: int) -> String: return String(strs[id])
	var a: Vector2i = LE.glyph_a(f)
	var lay: Dictionary = LS.results_layout(func(s: String) -> int: return LE.str_w(f, s),
		a.x, a.y, Vector2i(16, 16), Vector2i(36, 43), true, tx)
	t.eq([int(lay["box_w"]), int(lay["box_h"])], [384, 368], "font 3: a 24 x 23 tile box, 384 x 368")
	t.check(absf(float(lay["box_w"]) / 800.0 * 640.0 - 302.0) < 8.0,
		"...which is the capture's 302-of-640 px at 800x600 (%.1f)" % (float(lay["box_w"]) / 800.0 * 640.0))
	var sizes := {Vector2i(640, 480): 3, Vector2i(800, 600): 3, Vector2i(1024, 768): 3,
		Vector2i(512, 384): 4, Vector2i(639, 480): 4}
	for sz in sizes:
		t.eq(int(LE.results_font_for(sz)), int(sizes[sz]),
			"FUN_0042bde0: results font %d at %dx%d" % [sizes[sz], sz.x, sz.y])


# --- 5. Whoever runs out of jobs after the win joins the celebration ----------
# The play-test report: "Level Complete" up, and the braves walking about as
# usual. The win's stamp (0x418fed) only reaches the people standing on the
# map at that turn; everyone else is caught later by the state-10 executor's
# NO-COMMAND tail, which asks FUN_004e32a0 (0x432cdc, its only caller) and gets
# 0x29 instead of the jobless 17: a brave born in a hut after the win, one
# leaving a building, one on his feet again after a knock-down. Ours stood all
# of those in Idle's slots and wander, as if nothing had happened.
func _late_joiners(t) -> void:
	var ppl = People.new()
	ppl._world = t._mover_land()
	var cel = Celebration.new(ppl)
	var idle = IdleSim.new()
	idle.people = ppl
	idle.world = ppl._world
	idle.rand = func() -> int: return ppl.rand()
	idle.celebration = cel
	var early: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var sunk: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 44, 40)
	sunk["flags"] = int(sunk.get("flags", 0)) | Person.FLAG_LOCKED
	var foe: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 60, 60)
	for q in [early, sunk, foe]:
		q["node"] = true                          # on the map (Idle's own test)
	t.eq(cel.start(0), 1, "the stamp skips a LOCKED person (`test [esi+0xc], 0x100000`, 0x418fd9)")
	t.check(int(sunk["state"]) != Celebration.STATE, "...who keeps his state")
	# A newborn of the winner's, in his default state 10 with no command.
	var born: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 42, 42)
	born["node"] = true
	t.eq(int(born["state"]), Person.STATE_IDLE, "staging: a newborn starts in state 10")
	# The stamped brave knocked down and back on his feet: the stun hands him
	# back his type's default state (People, 0x4d39e7).
	ppl.set_state(early, Person.STATE_STUNNED)
	ppl.set_state(early, Person.idle_state(Person.M_PERSON_BRAVE))
	# The locked one released (the sink's 0x4d5c2a): flag cleared, default state.
	sunk["flags"] = int(sunk["flags"]) & ~Person.FLAG_LOCKED
	idle.turn()
	t.eq(int(born["state"]), Celebration.STATE, "a brave born after the win celebrates on his first idle turn")
	t.eq(int(early["state"]), Celebration.STATE, "...and one back on his feet goes back to celebrating")
	t.eq(int(sunk["state"]), Celebration.STATE, "...and so does one the stamp skipped, once he is free")
	t.check(not born.has("stand") and not early.has("stand"), "...none is given an idle slot")
	t.check(int(foe["state"]) != Celebration.STATE and foe.has("stand"),
		"the loser's man is not claimed (`cmp [eax+0x2f], [0x89c6f0]`, 0x4e32d4): he idles")
	# A man still under an order is not at the tail: he finishes first.
	var busy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 46, 46)
	busy["node"] = true
	busy["ordered"] = true
	idle.turn()
	t.check(int(busy["state"]) != Celebration.STATE, "a man walking an order is left to finish it")
	# The shaman meets the same tail: 0x29, and her own sub-state 8.
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 48, 48)
	sh["node"] = true
	idle.turn()
	t.eq(int(sh["state"]), Celebration.STATE, "the shaman back in state 10 celebrates too")
	cel.turn()
	t.eq(int(sh["state_sub"]), 8, "...as the shaman (sub-state 8)")

	# A DEFEAT stamps nobody (0x41905e..0x4190f4 holds no 0x29 store), and the
	# survivors join only while FUN_0041b5e0 counts at most one player left.
	var ppl2 = People.new()
	ppl2._world = t._mover_land()
	var cel2 = Celebration.new(ppl2)
	var idle2 = IdleSim.new()
	idle2.people = ppl2
	idle2.world = ppl2._world
	idle2.rand = func() -> int: return ppl2.rand()
	idle2.celebration = cel2
	var alive := [2]
	cel2.survivors = func() -> int: return int(alive[0])
	var a: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 1, 20, 20)
	var b: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 2, 30, 30)
	a["node"] = true
	b["node"] = true
	t.eq(cel2.start(-1, true), 0, "a defeat stamps nobody")
	idle2.turn()
	t.check(int(a["state"]) != Celebration.STATE and int(b["state"]) != Celebration.STATE,
		"...and with two players left nobody celebrates")
	alive[0] = 1
	var c: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 2, 34, 34)
	c["node"] = true
	idle2.turn()
	t.eq(int(c["state"]), Celebration.STATE, "one player left: a survivor at the tail celebrates, whoever he is")
	t.check(int(b["state"]) != Celebration.STATE,
		"...but a man already standing jobless (17) stays as he is")

	# FUN_0041b5e0 itself: four slots, active (+0xc20) and marker (+0x949) zero.
	var v = Victory.new(null, 0, 3)
	t.eq(v.surviving_players(), 3, "three active slots, none marked: 3 survivors")
	v.mark[1] = 1
	t.eq(v.surviving_players(), 2, "a marked (eliminated) slot does not count")
	v.mark[2] = 0x61
	t.eq(v.surviving_players(), 1, "...nor an empty one (0x61)")

	# Reachability: Main hands the Idle pass the celebration at the decision, and
	# the ORDER_DONE return asks the same claims test.
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("idle_sim.celebration = celebration"), "Main wires the celebration into the Idle pass")
	t.check(src.contains("celebration.survivors = "), "...and the survivor count into the celebration")
	t.check(src.contains("celebration.claims(u)"), "the finished-order path asks Celebration.claims")
