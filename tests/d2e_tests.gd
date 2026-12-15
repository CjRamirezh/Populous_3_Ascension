extends RefCounted
#
# The 2026-10-21e D2 queue of docs/decode-debt.md (the draw clock, planet bodies,
# popup dissolve, ribbons, Vault sink, sound debounce, grief timer, speed bit).
# Bodies here; run_tests.gd's test_d2e_queue hands itself in as `t`.

const DrawClock = preload("res://sim/DrawClock.gd")
const Preaching = preload("res://sim/Preaching.gd")
const UnitSprite = preload("res://render/UnitSprite.gd")


func run(t) -> void:
	print("\n[D2 queue 2026-10-21e]")
	_draw_clock(t)
	_vault_creation_altitude(t)
	_grief_icons(t)
	_state_speed(t)
	_spell_ribbon(t)
	_mana_ribbon(t)
	_building_flight(t)
	_popup_dissolve(t)
	_popup_phases(t)


# --- 1. the draw clock (frame_clock.md) ---------------------------------------
# Feed `seconds` of wall time in frames of `dt`; return the steps taken.
func _steps_over(seconds: float, dt: float) -> int:
	var n := 0
	var acc := 0.0
	while acc < seconds - 1e-9:
		n += DrawClock.advance(dt)
		acc += dt
	return n


func _draw_clock(t) -> void:
	DrawClock.reset()
	# (a) never more than ONE step per call, and the rate is min(cap, frame rate).
	var worst := 0
	for dt in [1.0 / 144.0, 1.0 / 60.0, 1.0 / 30.0, 0.5]:
		DrawClock.reset()
		for _i in range(200):
			worst = maxi(worst, DrawClock.advance(dt))
	t.eq(worst, 1, "the stepper takes at most one pass per Godot frame (even after a 0.5 s hitch)")
	DrawClock.reset()
	t.check(absi(_steps_over(10.0, 1.0 / 144.0) - 400) <= 2, "144 Hz: 40 steps a second")
	DrawClock.reset()
	t.check(absi(_steps_over(10.0, 1.0 / 30.0) - 300) <= 2, "30 Hz: 30 steps a second (no catch-up)")
	DrawClock.reset()
	t.check(absi(_steps_over(10.0, 1.0 / 60.0) - 400) <= 2, "60 Hz: 40 steps a second")
	# throttles: bit 1 -> 24, bit 4 -> 20, bit 2 -> 14, later tests win.
	DrawClock.reset()
	DrawClock.set_throttle(DrawClock.PARTICLES)
	t.eq(DrawClock.cap_hz(), 20, "a live ribbon or swirl: 20")
	t.check(absi(_steps_over(10.0, 1.0 / 144.0) - 200) <= 2, "...and 20 steps a second at 144 Hz")
	DrawClock.set_throttle(DrawClock.FLYBY)
	t.eq(DrawClock.cap_hz(), 20, "flyby + particles: bit 4 wins over bit 1")
	DrawClock.set_throttle(DrawClock.DEMO)
	t.eq(DrawClock.cap_hz(), 14, "...and the tutorial bit wins over both")
	DrawClock.clear_throttle(DrawClock.PARTICLES | DrawClock.DEMO)
	t.eq(DrawClock.cap_hz(), 24, "flyby alone: 24")
	DrawClock.clear_throttle(DrawClock.FLYBY)
	t.eq(DrawClock.cap_hz(), 40, "no bits: DrawFrameRateLimit")
	DrawClock.set_limit(5)
	t.eq(DrawClock.cap_hz(), 12, "DrawFrameRateLimit clamps to 12..60 (low)")
	DrawClock.set_limit(500)
	t.eq(DrawClock.cap_hz(), 60, "...(high)")
	DrawClock.reset()
	t.eq(DrawClock.advance(1.0, true), 0, "paused: no pass")

	# (b) a 10-frame step-0 gesture ends after 10 draw steps whatever the turns.
	for spec in [[10, 0], [18, 0], [6, 1]]:
		var frames: int = spec[0]
		var step: int = spec[1]
		var cnt := 1
		var frame := 0
		var k := 0
		while not Preaching.gesture_done(cnt, frame, frames) and k < 500:
			var r: Vector2i = Preaching.anim_pass(cnt, frame, step, frames)
			cnt = r.x
			frame = r.y
			k += 1
		t.eq(k, frames + (frames - 1) * step, "gesture %d/%d: %d draw steps" % [frames, step, k])

	# (c) a step-s person animation advances 40/(s+1) frames per 40 steps.
	var SpriteAtlas = load("res://render/SpriteAtlas.gd")
	var UnitAnimation = load("res://render/UnitAnimation.gd")
	if FileAccess.file_exists("res://gamedata/sprites.json") \
			and FileAccess.file_exists("res://gamedata/animations.json"):
		var atlas = SpriteAtlas.new()
		var anim = UnitAnimation.new()
		t.check(atlas.load_atlas() and anim.load_animations(), "atlas + animations load")
		for prof in [0, 1]:
			var us = UnitSprite.new()
			us.profession_step = prof
			us.setup(atlas, anim, 5, 1.0, 0)
			t.root.add_child(us)
			var n: int = anim.frame_count(5, 0)
			var moved := 0
			var last: int = us.current_frame()
			for _i in range(40):
				us.draw_step()
				if us.current_frame() != last:
					moved += 1
				last = us.current_frame()
			t.eq(moved, 40 / (prof + 1), "step %d: %d frame changes per 40 draw steps" % [prof, 40 / (prof + 1)])
			t.root.remove_child(us)
			us.free()
		# a step-1 bank (SET_FIRE, 17) is slower by itself; a frozen one never moves
		var fire = UnitSprite.new()
		fire.setup(atlas, anim, 17, 1.0, 0)
		t.eq(fire.step_value(), 1, "the set-fire bank is selector 19/22: step 1")
		fire.free()
		var fz = UnitSprite.new()
		fz.setup(atlas, anim, 5, 1.0, 0)
		fz.freeze_at(2)
		for _i in range(9):
			fz.draw_step()
		t.eq(fz.current_frame(), 2, "a frozen sprite (+0x35 & 2) holds under the stepper")
		fz.free()
	# the kind-2 arithmetic itself, as the engine's loop reads it
	t.eq(UnitSprite.kind2_pass(0, 3, 1, 4), Vector2i(1, 0), "cnt 0: reload with step, frame wraps at the count")
	t.eq(UnitSprite.kind2_pass(1, 2, 1, 4), Vector2i(0, 2), "cnt > 0: only counts down")


# --- 6. the sound debounce (angel_of_death.md "The WINGFLAP repeat") ----------
class Em extends RefCounted:
	func current_frame() -> int:
		return 0
	func anim_id() -> int:
		return 0


class Clock extends RefCounted:
	var ms := 0
	func now() -> int:
		return ms


# Deferred (a voice cannot play outside a live tree): test_d2e_sfx.
func run_sfx(t) -> void:
	print("\n[D2 queue 2026-10-21e: sound debounce]")
	_sfx_debounce(t)


func _sfx_debounce(t) -> void:
	if not FileAccess.file_exists("res://gamedata/audio.json"):
		t.skipped += 1
		print("  SKIP: no converted audio")
		return
	var AudioBank = load("res://audio/AudioBank.gd")
	var b = AudioBank.new()
	b.load_manifest()
	if b.event_table.is_empty():
		t.skipped += 1
		return
	var sp = load("res://audio/SfxPlayer.gd").new()
	t.root.add_child(sp)
	t.check(sp.setup(b), "sfx player sets up")
	var clk := Clock.new()
	sp.now_ms = clk.now
	var wing := 219                      # ANGEL_WINGFLAP, a global-less thing event
	t.check(b.has_event_id(wing) and not b.event_samples(wing).is_empty(), "WINGFLAP has a sample")
	# 12 calls spread over one second (the angel's per-turn call, 83 ms apart)
	# -> 4 starts: at 0, 250, 500, 750 ms. `< 250` refuses, `>= 250` starts.
	var em := Em.new()
	for k in range(12):
		clk.ms = int(round(float(k) * 1000.0 / 12.0))
		sp.play_event(wing, 1.0, 0.0, em, 0)
	t.eq(sp.start_count, 4, "12 WINGFLAP calls in 1 s start 4 times")
	t.eq(sp.debounced, 8, "...and the other 8 are refused")
	sp.stop_all()
	# ANY emitter: a different thing asking inside the window is refused too.
	sp.start_count = 0
	clk.ms = 5000
	sp.play_event(wing, 1.0, 0.0, Em.new(), 0)
	clk.ms = 5100
	sp.play_event(wing, 1.0, 0.0, Em.new(), 0)
	t.eq(sp.start_count, 1, "a second thing inside 250 ms is refused (the allocator keys on the EVENT)")
	clk.ms = 5250
	sp.play_event(wing, 1.0, 0.0, Em.new(), 0)
	t.eq(sp.start_count, 2, "...and allowed at exactly 250 ms")
	sp.stop_all()
	# a DIFFERENT event is unaffected
	sp.start_count = 0
	clk.ms = 9000
	sp.play_event(wing, 1.0, 0.0, Em.new(), 0)
	sp.play_event(220, 1.0, 0.0, Em.new(), 0)
	t.eq(sp.start_count, 2, "another event id starts at once")
	sp.stop_all()
	# the voice-range per-thing block: a live id >= 0x74 on the thing blocks a
	# new 0x74..0x86 event on it (and an event above 0x86 is NOT blocked by it).
	sp.start_count = 0
	var th := Em.new()
	clk.ms = 20000
	sp.play_event(0x75, 1.0, 0.0, th, 0)
	clk.ms = 21000
	sp.play_event(0x76, 1.0, 0.0, th, 0)
	t.eq(sp.start_count, 1, "a second voice event on the same thing is refused")
	sp.play_event(0x76, 1.0, 0.0, Em.new(), 0)
	t.eq(sp.start_count, 2, "...another thing may speak")
	sp.play_event(0x87, 1.0, 0.0, th, 0)
	t.check(sp.start_count >= 2, "(0x87 is outside the voice range: not blocked by the per-thing rule)")
	sp.stop_all()
	t.root.remove_child(sp)
	sp.free()


# --- 5. the Vault sinks from its CREATE altitude; the stray campfire reset ------
func _vault_creation_altitude(t) -> void:
	const LevelObjects := preload("res://sim/LevelObjects.gd")
	const Worship := preload("res://sim/Worship.gd")
	const People := preload("res://sim/People.gd")
	const SpellCharges := preload("res://sim/SpellCharges.gd")
	const GuardPost := preload("res://sim/GuardPost.gd")
	var objs: Array = LevelObjects.parse("res://gamedata/levl2001.dat")
	if objs.is_empty():
		t.skipped += 1
		return
	var w = Worship.new()
	var world = t._spell_flat_world(75)
	w.world = world
	w.people = People.new()
	w.charges = SpellCharges.new(null)
	w.setup(objs)
	var vc := Vector2i(1, 125)
	var v = w.vault_at(vc)
	t.check(v != null, "the Vault exists")
	t.eq(int(v["z0"]), 75, "its create altitude is read from the ground at load")
	# someone digs under it afterwards...
	for dx in range(-3, 4):
		for dy in range(-3, 4):
			world.set_alt(vc.x + dx, vc.y + dy, 400)
	w.vault_close(vc)
	t.eq(int(v["z"]), 75, "...the sink still starts from the CREATE altitude, not the new ground")
	var turns := 0
	var gone := -1
	for i in range(1, 400):
		turns = i
		for e in w.turn():
			if String(e["kind"]) == "vault_sunk":
				gone = i
		if gone > 0:
			break
	t.eq(gone, 250, "level 1's Vault is gone 250 turns after state 8 whatever was dug under it")
	# the stray [0x89ce61] reset and the census at the delete
	var gp = GuardPost.new()
	t.eq(gp.smoke_period, 0, "no campfire census yet: no smoke period")
	gp.vault_dirt_reset()
	t.eq(gp.smoke_period, 2, "the Vault's dirt step writes [0x89ce61] = 2")
	gp.recount()
	t.eq(gp.smoke_period, GuardPost.period_for(0), "its delete re-runs the census (FUN_00503230)")
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("guard_post.vault_dirt_reset()") and msrc.contains("guard_post.recount()"),
		"Main wires both to the Vault's dirt step and its delete")


# --- 7. the grief timer's opponent icon (people.md "Not decoded", FUN_0049d2a0) ----
func _grief_icons(t) -> void:
	var SP = load("res://ui/SidePanel.gd")
	# every 4 drawn frames: lit on frames with bit 4, normal on the rest
	var seq := ""
	for f in range(16):
		seq += "L" if SP.strip_lit(true, f) else "n"
	t.eq(seq, "nnnnLLLLnnnnLLLL", "grief: normal / lit alternate every 4 drawn frames")
	t.check(not SP.strip_lit(false, 4), "no grief timer: never lit")
	var hid := ""
	for f in range(8):
		hid += "-" if SP.strip_hidden(true, f) else "#"
	t.eq(hid, "##--##--", "a beaten tribe's icon is blank on frames with bit 1 (2 on / 2 off)")
	t.check(not SP.strip_hidden(false, 2), "a tribe still in the game is never blanked")
	# the live widget swaps its nine-slice and visibility
	var panel: Control = load("res://ui/SidePanel.tscn").instantiate()
	t.root.add_child(panel)
	panel.set_enemy_tribes(["red"])
	panel._rebuild()
	t.eq(panel.strip_state("red"), 0, "the red strip exists, in its normal state")
	panel.update_strips({"red": true}, {}, 4)
	t.eq(panel.strip_state("red"), 1, "frame 4 with grief: lit")
	var lit_box = panel._strips["red"]["lit"]
	t.check(lit_box != null, "the lit nine-slice art exists (red_highlighted_icon_*, hfx 915..923)")
	t.check(panel._strips["red"]["panel"].get_theme_stylebox("panel") == lit_box, "...and is the box drawn")
	panel.update_strips({"red": true}, {}, 0)
	t.eq(panel.strip_state("red"), 0, "frame 0: back to normal")
	panel.update_strips({"red": false}, {"red": true}, 2)
	t.check(not panel._strips["red"]["panel"].visible, "beaten, frame 2: not drawn")
	panel.update_strips({"red": false}, {"red": true}, 4)
	t.check(panel._strips["red"]["panel"].visible, "beaten, frame 4: drawn")
	panel.queue_free()
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("panel.update_strips(grief, beaten, DrawClock.iterations)"),
		"Main drives it from the drawn-frame counter")


# --- 8. the per-state "keep the walking speed" bit (person-states.md §8) -------------
func _state_speed(t) -> void:
	const People := preload("res://sim/People.gd")
	const Person := preload("res://sim/Person.gd")
	# the bit is flags1 bit 0x02: states 10, 22 and 40 only
	var keepers: Array = []
	for s in range(48):
		if Person.state_keeps_speed(s):
			keepers.append(s)
	t.eq(keepers, [10, 22, 40], "only states 10, 22 and 40 keep the speed across the entry")
	var ppl = People.new()
	var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	p["speed"] = 12345
	ppl.seed = 0x1234567
	var probe = People.new()
	probe.seed = 0x1234567
	var want: int = 70 + probe.rand() % (70 >> 2)
	ppl.set_state(p, 11)
	t.eq(int(p["speed"]), want, "entering a state without the bit rolls base + rand % (base >> 2) (brave 70)")
	t.eq(ppl.seed, probe.seed, "...with exactly ONE draw of the shared game RNG")
	t.check(int(p["speed"]) >= 70 and int(p["speed"]) < 70 + 17, "...inside [70, 87)")
	# a keeper leaves it, and draws nothing
	p["speed"] = 777
	var seed0: int = ppl.seed
	ppl.set_state(p, 10)
	t.eq(int(p["speed"]), 777, "entering state 10 keeps the speed")
	t.eq(ppl.seed, seed0, "...and draws nothing")
	# bloodlust doubles (+0x16 & 8)
	p["flags3"] = Person.FLAG3_BLOODLUST
	probe.seed = ppl.seed
	var w2: int = (70 + probe.rand() % (70 >> 2)) * 2
	ppl.set_state(p, 11)
	t.eq(int(p["speed"]), w2, "bloodlust doubles the rolled speed")
	# the angel has no movement row here: untouched, no draw
	var a: Dictionary = ppl.spawn(Person.M_PERSON_ANGEL, 0, 41, 41)
	a["speed"] = 999
	var s1: int = ppl.seed
	ppl.set_state(a, 11)
	t.check(int(a["speed"]) == 999 and ppl.seed == s1, "the angel's own speed is untouched")


# --- 4. the Discovery ribbons (worship.md §5.7) -------------------------------------
const DiscoveryFlight = preload("res://ui/DiscoveryFlight.gd")


# One row per drawn frame, the fields the fixture records.
func _flight_row(f) -> Array:
	return [f._stage, f._tick, f._pos.x, f._pos.y, f._heading, f._speed, f._angle,
		f._spin, f._size, 1 if f._glyph_done else 0]


func _spell_ribbon(t) -> void:
	var doc: Dictionary = t._oracle("spell_ribbon")
	if doc.is_empty():
		return
	var bad: Array = []
	var first_diff := ""
	for k in doc["cases"]:
		var f = DiscoveryFlight.new()
		f.src = Vector2i(int(k[0][0]), int(k[0][1]))
		f.dst = Vector2i(int(k[1][0]), int(k[1][1]))
		f.vc = Vector2i(320, 240)             # the 640x480 viewport's centre
		var rows: Array = k[2]
		var ok := true
		for i in range(rows.size()):
			f.step_once()
			var got := _flight_row(f)
			var want: Array = rows[i]
			var same := got.size() == want.size()
			for j in range(want.size()):
				if int(got[j]) != int(want[j]):
					same = false
			if not same:
				ok = false
				if first_diff == "":
					first_diff = "src %s row %d got %s want %s" % [str(k[0]), i, str(got), str(want)]
				break
		if ok and not f._glyph_done:
			ok = false
		f.free()
		if not ok:
			bad.append(first_diff)
	if first_diff != "":
		print("  first spell_ribbon disagreement: ", first_diff)
	t._oracle_verdict("spell_ribbon", doc, bad)


# The mana ribbon (discovery_swirl.md §5.3, §8): the swirl's particle system on the
# two mana scripts. No fixture exists for the particle block, so this holds the
# decoded ARITHMETIC: stage lengths, the tint script's recolour counts (192 on
# screen, 200 off - "8 keep their spawn colour" is the dead-entry consequence of
# integer n/dur), the sweep length, the single landing, 200 particles.
const ManaRibbon = preload("res://ui/ManaRibbon.gd")


func _mana_run(onscreen: bool, view_w: int) -> Dictionary:
	var r = ManaRibbon.new()
	r.onscreen = onscreen
	r.src = Vector2i(700, 300)
	r.vc = Vector2i(640, 360)
	r.view_w = view_w
	r.dst = Vector2i(60, 130)
	r._ready()
	var out := {"stage_len": {}, "white_at": {}, "live_at": {}, "homing": 0, "landed": 0, "steps": 0,
		"homing_step": -1}
	r.homing_started.connect(func(): out["homing"] = int(out["homing"]) + 1)
	r.landed.connect(func(): out["landed"] = int(out["landed"]) + 1)
	var n := 0
	while not r._done and n < 400:
		var before: int = r._stage
		r.step_once()
		n += 1
		if r._done:
			break
		var st: int = r._stage
		out["stage_len"][st] = int(out["stage_len"].get(st, 0)) + 1
		if int(out["homing"]) > 0 and int(out["homing_step"]) < 0:
			out["homing_step"] = n
		var live := 0
		var white := 0
		for p in r._p:
			if int(p["sprite"]) != 0:
				live += 1
				if int(p["tint"]) == 0:
					white += 1
		out["white_at"][n] = white
		out["live_at"][n] = live
	out["steps"] = n
	r.free()
	return out


func _mana_ribbon(t) -> void:
	var on := _mana_run(true, 540)
	t.check(int(on["steps"]) < 400, "the on-screen ribbon finishes")
	t.eq(int(on["live_at"][2]), 200, "op 1 emits all 200 particles at once")
	t.eq(int(on["stage_len"][3]), 17, "op 3 steers for 17 frames (ticks 0..16)")
	t.eq(int(on["stage_len"][4]), 22, "the sweep is 22 frames at VP.w = 540 (5*VP.w/128)")
	t.eq(int(on["homing"]), 1, "homing starts once")
	t.eq(int(on["landed"]), 1, "...and lands once (the tick-10 countdown cut)")
	t.eq(int(on["white_at"][24]), 192, "on screen: 12 a frame for 16 frames = 192 whitened, 8 keep their colour")
	t.check(int(on["white_at"][5]) == 0, "nothing is white before the tint entry starts (frame 8)")
	var off := _mana_run(false, 540)
	t.eq(int(off["live_at"][1]), 200, "off screen: op 7's cone emits all 200 ...")
	t.eq(int(off["white_at"][30]), 200, "...and 25 a frame for 8 frames whitens ALL 200")
	t.eq(int(off["stage_len"][1]), 2, "op 7 with a duration of 1 runs TWICE")
	t.eq(int(off["stage_len"][2]), 17, "...then op 3 steers for 17 frames")
	t.check(int(off["steps"]) < int(on["steps"]), "the off-screen script has no drag stage: it is shorter")
	# the spawn tint is 100 (> 99): every particle starts in a RANDOM tribe's colour
	var r = ManaRibbon.new()
	r.onscreen = true
	r.vc = Vector2i(640, 360)
	r.view_w = 540
	r._ready()
	r.step_once()
	var seen := {}
	for p in r._p:
		seen[int(p["tint"])] = true
	t.check(seen.size() >= 3 and not seen.has(0), "particles start in several tribe colours, none white")
	r.free()
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("_start_mana_ribbon(cd, spot)"), "Main starts it for a local grant that is neither spell nor building")


# The building flight STAND-IN (discovery_swirl.md §7): the script's stage lengths,
# the endpoints and the sounds are the engine's; the exploded-face draw is not.
const BuildingFlight = preload("res://ui/BuildingFlight.gd")


func _building_flight(t) -> void:
	var f = BuildingFlight.new()
	f.src = Vector2i(900, 400)
	f.vc = Vector2i(640, 360)
	f.dst = Vector2i(52, 430)
	f.gid = 5                       # the temple: one of the types whose t == 30 cut runs
	var sounds: Array = []
	f.sound.connect(func(id: int): sounds.append(id))
	var landed := [0]
	f.landed.connect(func(): landed[0] += 1)
	f._ready()
	t.eq(sounds, [0xcc, 0xcb], "the start plays DISCOBLDG_START and DISCOBLDG together")
	var lens := {}
	var n := 0
	var pos_after := {}
	while not f._done and n < 400:
		f.step_once()
		n += 1
		if f._done:
			break
		lens[f._stage] = int(lens.get(f._stage, 0)) + 1
		pos_after[n] = [f._pos, f._scale]
	t.eq(int(lens[1]), 19, "op 2 runs 19 frames (script slot {2, 18}, slot 0 never runs)")
	t.eq(int(lens[2]), 23, "op 4 runs 23 frames")
	t.eq(int(lens[3]), 31, "op 5 runs 31 frames")
	t.check(int(lens[4]) <= 101, "the last stage runs at most 101 frames")
	t.eq(Vector2i(pos_after[19][0]), f.vc, "after op 2 the model is at the view centre")
	t.eq(int(pos_after[19][1]), BuildingFlight.SCALE_PEAK, "...at scale 40 (grown from 8)")
	t.eq(landed[0], 1, "it lands on the tile once")
	t.eq(sounds.count(0xce), 1, "DISCOBLDG_CIRC once, at op 2's first frame")
	t.eq(sounds.count(0xcd), 1, "DISCOBLDG_END once, as the last stage begins")
	t.check(sounds.find(0xce) < sounds.find(0xcd), "...in that order")
	f.free()
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("_start_building_flight(cd, spot)"), "Main starts it for a local building grant")


# --- 3. the popup dissolve masks (building-info-popup.md 7.3.13) --------------------
const PopupDissolve = preload("res://ui/PopupDissolve.gd")


func _popup_dissolve(t) -> void:
	var doc: Dictionary = t._oracle("popup_dissolve")
	if doc.is_empty():
		return
	var bad: Array = []
	var first := ""
	for k in doc["cases"]:
		var m = PopupDissolve.new()
		m.init(int(k[0]), int(k[1]) == 1, int(k[2]), int(k[3]), 3, int(k[4]))
		var ok := true
		for i in range(3):
			m.step()
			if m.hex() != String(k[5][i]):
				ok = false
				if first == "":
					first = "style %d in=%d %dx%d step %d" % [int(k[0]), int(k[1]), int(k[2]), int(k[3]), i]
				break
		if not ok:
			bad.append(first)
	if first != "":
		print("  first popup_dissolve disagreement: ", first)
	t._oracle_verdict("popup_dissolve", doc, bad)


# The popup's phases (7.3.13): open 3 masked frames, close 3, one style per CREATE
# cycling 1..13, `--gfx popup_dissolve=off` = the D3D look (no mask, instant hide).
const InfoPopup = preload("res://ui/BuildingInfoPopup.gd")


func _drive(p, n: int) -> void:
	for _i in range(n):
		DrawClock.advance(1.0)
		p._process(0.0)


func _popup_phases(t) -> void:
	InfoPopup.dissolve_on = true
	InfoPopup._style_counter = 0
	var seen: Array = []
	for _i in range(15):
		seen.append(InfoPopup.next_style())
	t.eq(seen, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 1, 2], "the style counter cycles 1..13 and never yields 0")
	InfoPopup._style_counter = 12
	DrawClock.reset()
	var info := {"capacity": 3, "occupants": [2], "bars": [], "tribe": 0, "mine": true}
	var p = InfoPopup.new()
	t.root.add_child(p)
	p.set_target(info)
	t.eq(p.dissolve_phase(), InfoPopup.PHASE_OPEN, "a CREATE starts the opening phase")
	t.eq(p.dissolve_style(), 13, "...with the counter's next style")
	# the paint builds the mask (step 1) and shows it; then 2 more steps, then direct
	var box := Rect2(10, 10, 89, 37)
	p._dissolve_paint(box, 1.0)
	t.eq(p._dissolve_draws, 1, "frame 1 is painted through the mask")
	t.eq(p._shown, 1, "...after ONE mask step")
	_drive(p, 1)
	p._dissolve_paint(box, 1.0)
	_drive(p, 1)
	p._dissolve_paint(box, 1.0)
	t.eq(p._dissolve_draws, 3, "three masked frames in all")
	t.eq(p._shown, 3, "...the mask stepped 3 times")
	t.check(p.in_dissolve(), "the third masked frame is still a dissolve frame")
	_drive(p, 1)
	t.check(not p.in_dissolve(), "the step after the third ends the phase: the hold paints directly")
	p._dissolve_paint(box, 1.0)
	t.eq(p._dissolve_draws, 3, "...and no fourth masked paint")
	# the close: 3 masked frames, then the record is gone
	p.clear_target()
	t.eq(p.dissolve_phase(), InfoPopup.PHASE_CLOSE, "leaving starts the closing phase")
	t.check(p.visible, "...the popup is still on screen while it dissolves out")
	t.eq(p.dissolve_style(), 13, "the close uses the CREATE's style")
	var all_set := true
	for y in range(37):
		for x in range(89):
			if p._mask.bit(x, y) == 0:
				all_set = false
	t.check(not all_set, "after its first step the closing mask has started clearing")
	p._dissolve_paint(box, 1.0)
	_drive(p, 1)
	p._dissolve_paint(box, 1.0)
	_drive(p, 1)
	t.check(p.visible and p.in_dissolve(), "two closing steps in: still dissolving")
	_drive(p, 1)
	t.check(not p.visible and not p.in_dissolve(), "the close's end deletes the record (hides it)")
	# a fresh popup takes the NEXT style
	var q = InfoPopup.new()
	t.root.add_child(q)
	q.set_target(info)
	t.eq(q.dissolve_style(), 1, "the next CREATE takes the next style (13 wraps to 1)")
	q.queue_free()
	p.queue_free()
	# D3D look
	InfoPopup.dissolve_on = false
	var d = InfoPopup.new()
	t.root.add_child(d)
	d.set_target(info)
	d._dissolve_paint(box, 1.0)
	t.check(not d.in_dissolve(), "popup_dissolve=off: no phase, no mask")
	d.clear_target()
	t.check(not d.visible, "...and the popup hides at once")
	d.queue_free()
	InfoPopup.dissolve_on = true
	var sh := FileAccess.get_file_as_string("res://render/popup_dissolve.gdshader")
	t.check(sh.contains("msize") and sh.contains("discard"),
		"the shader clips to the W x H box (the +28 overflow) and to the mask")
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("BuildingInfoPopup.dissolve_on = settings == null or str(settings.popup_dissolve) != \"off\""),
		"Main sets the toggle from Settings.popup_dissolve before it builds a popup")
	DrawClock.reset()
