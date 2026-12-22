extends Node3D
#
# One animated unit: a small stack of billboarded Sprite3Ds, because a unit in
# this game is NOT one sprite.
#
# VELE stores each frame as a list of elements — bank 0 frame 0 is a shadow
# plus a body — positioned relative to an anchor at the unit's feet, with a
# flag bit for half-alpha (that is how shadows are stored; there is no separate
# shadow system). See docs/formats/unit-anim.md.
#
# Children are pooled rather than rebuilt per frame: frame counts vary between
# 1 and 18 across the banks, and rebuilding nodes 20 times a second for every
# unit on screen would be the expensive way to do this.

const UnitAnimation = preload("res://render/UnitAnimation.gd")

var bank := 0
var direction := 0
var height := 1.0
# THE ANIMATION CLOCK IS THE STEPPER PASS, GATED BY THE TURN (frame_clock.md
# §4, corrected by decodes/pray_pose_clock.md): the engine's stepper
# (FUN_004ee7b0, kind 2) runs once per drawn frame, counts `+0x37` down and, at
# 0, reloads it with the selector's `step` and advances the frame - but for a
# PERSON only on a pass whose iteration ran a game turn (`turn_gated`), so one
# frame every `step + 1` TURNS, 12.05 / (step + 1) a second, at any frame rate
# from 12 up. `draw_step()` is the bare pass, `draw_tick(turned)` the gated
# one; Main calls it for every sprite on each DrawClock step (`step_all`).
# `advance()` no longer moves frames.
#
# STEP per animation: animations.json selectors[*].step. Every selector but
# three is 0; step 1 belongs to the super warrior's whole set (selector 18),
# BRAVE_SET_FIRE / SPY_SET_FIRE (19, 22) and the preacher's book out / in
# (19) - the banks only those use are listed here, and a super warrior's
# sprite carries `profession_step` for the banks it shares with everyone.
const BANK_STEP := {17: 1, 20: 1, 24: 1, 90: 1}
var profession_step := 0
# THE TURN GATE (docs/engine/decodes/pray_pose_clock.md): a PERSON steps only
# on a pass whose iteration ran a game turn (`+0x18 == [0x897981] ||
# !(+0x16 & 4)` at 0x4ee863, the bit set for every person by FUN_004d23d0) -
# so its frames advance ONCE A TURN, 12 a second, never at the 40 fps cap. A
# soul (type 10, a new thing without the bit) takes over this sprite and is
# draw-clocked: Main clears this when it hands the node over.
var turn_gated := true

# Bank switching for movement state. walk_bank is what setup() was given;
# stand_bank (-1 = none) is played instead while the unit is not moving, so an
# idle brave stands rather than jogging on the spot. set_moving() switches
# between them, keeping the facing — direction indexes mean the same thing in
# every bank.
var walk_bank := 0
var stand_bank := -1

# One variant per layer class > 0, as {layer_class: layer_id} — the profession
# kit worn over the shared body. Empty means the bare body.
var layers: Dictionary = {}

# 0 blue, 1 red, 2 yellow, 3 green. The tribe is a SELECTION, not a recolour:
# the element loops 0x45f4a0 / 0x45f9d0 draw a class-1 element iff
# `layer_id >> 1 == tribe` (unit-anim.md "The person draw chain" 5), so a red
# brave is the blue body plus Bullfrog's own red clothing patch (layer id 2),
# drawn in its stored palette indices; blue draws the three id-0 elements.
# `selection()` adds that class-1 pick unless `layers` already names one.
# Units whose whole sprite differs per tribe (the shaman) get a different BANK
# instead and carry no class-1 elements.
var tribe := 0

var _atlas
var _anim
var _pool: Array[Sprite3D] = []
var _cnt := 0                  # the stepper's `+0x37` countdown
var _frame := 0
var _applied := -1
var _applied_dir := -1


func setup(atlas, anim, unit_bank: int, world_height: float,
		unit_tribe := 0) -> void:
	_atlas = atlas
	_anim = anim
	_n_bank = -2               # a new table: re-read advance()'s frame count
	bank = unit_bank
	walk_bank = unit_bank
	height = world_height
	tribe = unit_tribe
	# THE SCALE IS FIXED HERE, from the unit's own first pose (its walk or
	# stand bank), and every later bank draws at it. Taking it per frame from
	# that frame's tallest element blew a LYING body up to full standing
	# height — a dead shaman drawn huge (2026-10-12). The engine draws
	# every frame at one sprite scale.
	_ref_px = 0.0
	if _anim != null and _atlas != null:
		var els0: Array = _anim.elements(bank, 0, 0,
			func(id): return _atlas.sprite_size(id).x, selection())
		var t0 := 1.0
		for e in els0:
			t0 = maxf(t0, _atlas.sprite_size(e["sprite"]).y)
		if not els0.is_empty():
			_ref_px = height / t0
	_apply()


# Switch between the walk and stand banks, preserving direction. The frame
# clock restarts on a switch: the banks' cycle lengths differ, and resuming a
# stand mid-way through a stride index is how a unit freezes mid-step.
func set_moving(moving: bool) -> void:
	var want := walk_bank if moving or stand_bank < 0 else stand_bank
	if want == bank:
		return
	if _anim == null or _anim.frame_count(want, direction) == 0:
		return                       # missing bank: keep what we have
	bank = want
	# A new animation clears the hold, as set_bank does: a watcher ordered off
	# mid-pause (`+0x35 & 2`, freeze_first) otherwise ran his whole glide frozen
	# on the run bank's frame 0 (2026-10-23, `--gfx walker=glide`).
	frozen = false
	_frame = 0
	_cnt = 0
	_applied = -1
	_apply()


# Play an arbitrary bank — a fight's push, punch, kick or flinch. Same rules
# as set_moving: keep the direction, restart the frame clock, and refuse a
# bank with no frames rather than blanking the unit.
func set_bank(b: int) -> void:
	if b < 0 or b == bank:
		return
	frozen = false
	if _anim == null or _anim.frame_count(b, direction) == 0:
		return
	bank = b
	_frame = 0
	_cnt = 0
	_applied = -1
	_apply()


# The sound gate's view of this emitter (audio/SfxPlayer.gd, thing +0x39 /
# +0x33 in the engine): the current animation FRAME and the animation id, which
# here is the bank — a bank change is an animation change.
func current_frame() -> int:
	return _frame


func anim_id() -> int:
	return bank


# Hold the current bank on its LAST frame — the soul's ascent freezes the
# RISE animation there (0x502c09..0x502c1e).
var frozen := false


func freeze_last() -> void:
	var n: int = _anim.frame_count(bank, direction) if _anim != null else 0
	frozen = true
	_frame = maxi(0, n - 1)
	_applied = -1
	_apply()


# Hold the bank on whatever frame is CURRENT (`+0x35 |= 2` and nothing else):
# the guard-tower sit freezes the turn `+0x70` runs out, wherever the
# drawn-frame stepper has got to (frame_clock.md §4) - not on frame 0, not on
# the last.
func freeze_here() -> void:
	frozen = true
	_applied = -1
	_apply()


# Hold the current bank on its FIRST frame — a worshipper's pause between
# prayers (`+0x35 |= 2`, frame index 0; docs/engine/decodes/worship.md §2.1).
func freeze_first() -> void:
	frozen = true
	_frame = 0
	_cnt = 0
	_applied = -1
	_apply()


# Hold the current bank on frame `i` (`+0x39 = i`, `+0x35 |= 2`) — the
# conga's two held jump frames (FUN_004e2610 steps 2/3). A no-op when already
# held there, so it can be called every frame.
func freeze_at(i: int) -> void:
	var n: int = _anim.frame_count(bank, direction) if _anim != null else 0
	var f := clampi(i, 0, maxi(0, n - 1))
	if frozen and _frame == f:
		return
	frozen = true
	_frame = f
	_cnt = 0
	_applied = -1
	_apply()


# Take another unit's place in the same animation: its frame and the time
# into that frame (`+0x39` and `+0x37`, copied by a ring follower on entry).
func sync_from(other) -> void:
	if other == null or other.bank != bank:
		return
	var n: int = _anim.frame_count(bank, direction) if _anim != null else 0
	_frame = clampi(int(other._frame), 0, maxi(0, n - 1))
	_cnt = other._cnt
	_applied = -1
	_apply()


func unfreeze() -> void:
	frozen = false
	_frame = 0
	_cnt = 0


# A think's own write to the animation, applied AT ONCE: FUN_004d6b10's play
# entry (`+0x35 &= ~2; +0x37 = +0x39 = 0`) or hold entry (`+0x35 |= 2`, the
# same zeroing), and command 0x1b's sub 2 / sub 3 (decodes/pray_pose_clock.md
# §2, §5). `b` is the bank the think's anim names (-1 keeps the current one).
# It MUST land inside the turn, before that frame's stepper pass: Main syncs
# sprites from `anim_hold` at the START of the next sim tick, after the pass
# has already stepped, so a reset left to that sync arrives one pass late and
# the next turn's "back on frame 0?" sample reads the stale zero - the play
# ended after one forward frame and the raised arms were never drawn.
func restart_pose(b: int, hold: bool) -> void:
	if b >= 0 and b != bank:
		set_bank(b)
	if hold:
		freeze_first()
	else:
		unfreeze()
		_applied = -1
		_apply()


# The {layer_class: layer_id} pick the engine's element loop makes: the kit
# classes from `layers`, and class 1 = 2 * tribe (the clothing patch) unless
# the caller pinned class 1 itself (the soul's LAY/RISE).
func selection() -> Dictionary:
	if layers.has(1):
		return layers
	var sel := layers.duplicate()
	sel[1] = 2 * clampi(tribe, 0, 3)
	return sel


# A spy's look for the viewer (docs/engine/decodes/spy.md 4.1): the patch
# tribe and the kit layers, re-applied only when either changed.
func set_look(new_tribe: int, new_layers: Dictionary) -> void:
	if new_tribe == tribe and layers.hash() == new_layers.hash():
		return
	tribe = new_tribe
	layers = new_layers
	_applied = -1
	_apply()


# +0x35 & 0x8000 (spy.md 6): an AIRBORNE person carries no ground shadow. The
# element loops skip exactly the class-0 elements with layer_id >> 1 == 1
# (unit-anim.md "The person draw chain" 5) — UnitAnimation's `shadow` key.
var shadow_hidden := false


func set_shadow_hidden(on: bool) -> void:
	if on == shadow_hidden:
		return
	shadow_hidden = on
	_applied = -1
	_apply()


# THE 3D MODEL STANDS IN (render/UnitModels.gd, Settings.unit_model "meshy"):
# the body's elements are hidden and only the ground SHADOW elements (VELE
# half-alpha class-0 shadow, UnitAnimation's `shadow` key) still draw, under
# the model's feet. Everything else - bank, frame, clock, frame_px - runs
# exactly as before, because the model reads it.
var art_hidden := false


func set_art_hidden(on: bool) -> void:
	if on == art_hidden:
		return
	art_hidden = on
	_applied = -1
	_apply()


# OURS: the 3D model standing in casts a real sun shadow, so the painted one is
# hidden too. Its art is mirrored with the pose (VSTART 5..7), so beside a sun
# shadow it falls the wrong way for half the facings. Only counts while
# art_hidden: a person given his sprite back gets his painted shadow back.
var sun_shadowed := false


func set_sun_shadowed(on: bool) -> void:
	if on == sun_shadowed:
		return
	sun_shadowed = on
	_applied = -1
	_apply()


# A whole-sprite alpha, for the soul's 50% blend (the AL0 flag at 0x502bf7).
# Through modulate, which may DIM but never brighten (CLAUDE.md).
func set_alpha(a: float) -> void:
	var was_solid := alpha >= 0.99
	alpha = a
	for i in range(_pool.size()):
		_pool[i].modulate.a = a * (0.5 if _half[i] else 1.0)
	if outline_on and (a >= 0.99) != was_solid:
		_applied = -1
		_apply()


# A whole-sprite TINT (OURS: the Blizzard's icy blue on a chilled person,
# Main._blizzard_draw). Through modulate, so it can only DIM channels toward
# the tint, never brighten (CLAUDE.md: modulate clamps at 1.0). White = none.
func set_tint(c: Color) -> void:
	if c == tint:
		return
	tint = c
	for i in range(_pool.size()):
		var a: float = _pool[i].modulate.a
		_pool[i].modulate = Color(c.r, c.g, c.b, a)


var tint := Color(1, 1, 1)
# Kept across frame changes, which rebuild every element's modulate.
var alpha := 1.0
# The current frame's scale (world units per art pixel) and the height of its
# element bounding box in art pixels — the engine's VFRA record +3, which the
# status overlays are placed against (Main._tick_status_overlays).
var frame_px := 0.0
var frame_h := 0.0
var frame_w := 0.0             # VFRA +2, the hover bracket's width (0x468d93)
var _ref_px := 0.0             # world units per art pixel, fixed at setup
# Per pool slot: was its element last drawn at 50% (VELE flag 4)? set_alpha
# needs it. Was a "half" meta on each Sprite3D, written on every frame change.
var _half: Array[bool] = []

# A frame applied while this node is HIDDEN has not been pushed to its
# Sprite3Ds yet; showing the node pushes it (NOTIFICATION_VISIBILITY_CHANGED).
# Nothing can see a hidden unit's sprites, and every unit outside the drawn
# region is hidden, so on a big map most frame changes used to write sprites
# nobody would ever see. frame_px/frame_h are still kept current every frame —
# the status overlays read them.
var _stale := false

# THE FRAME MEMO, shared by every unit. A frame's element list — and the sizes
# and bbox _apply derives from it — is a pure function of (bank, direction,
# frame, layers) for one animation table and one atlas, yet every unit on the
# map rebuilt it on every frame change: a fresh Array of fresh Dictionaries,
# through a fresh lambda, ~8 times a second each. Entries are SHARED and must
# never be mutated. test_unit_sprite_frame_memo holds the memo equal to the
# unmemoised path for every bank, direction and frame.
static var _memo := {}
static var _memo_anim: Object = null
static var _memo_atlas: Object = null


# frame_count(bank, direction), remembered for the pair it was read for:
# advance() runs for every person every tick, and the count only changes
# when the bank or the facing does.
var _n_bank := -2
var _n_dir := -2
var _n := 0


# The per-tick refresh (a bank or facing changed, a one-frame bank): NO frame
# advance - that is draw_step()'s, on the drawn-frame clock.
func advance(_delta := 0.0) -> void:
	if frozen:
		return
	_refresh_count()
	if _n <= 1:
		if _applied != 0 or _applied_dir != direction:
			_frame = 0
			_apply()
		return
	if _frame != _applied or direction != _applied_dir:
		_apply()


func _refresh_count() -> void:
	if bank != _n_bank or direction != _n_dir:
		_n = _anim.frame_count(bank, direction) if _anim != null else 0
		_n_bank = bank
		_n_dir = direction


# (+0x39 frame, +0x37 countdown, frame count of the playing record) — what a
# think that samples the animation reads (FUN_004d6b10's "back on frame 0",
# command 0x1b's "on the last frame"). The thinks run BEFORE the frame's pass,
# so they see the frame the previous pass left, as in the engine (§3 of
# frame_clock.md).
func anim_state() -> Vector3i:
	_refresh_count()
	return Vector3i(_frame, _cnt, _n)


# The stepper's reload value for what is playing now.
# The current bank's frame count in the current facing (the stepper's wrap).
func frame_total() -> int:
	return _anim.frame_count(bank, direction) if _anim != null else 0


func step_value() -> int:
	return maxi(int(BANK_STEP.get(bank, 0)), profession_step)


# Engine kind-2 pass (0x4ee85e..0x4ee8a9): count down; at 0 reload with the
# step and advance, wrapping at the record's frame count. Returns (cnt, frame).
static func kind2_pass(cnt: int, frame: int, step: int, frames: int) -> Vector2i:
	if cnt != 0:
		return Vector2i(cnt - 1, frame)
	frame += 1
	if frames <= frame:
		frame = 0
	return Vector2i(step, frame)


# ONE stepper pass, once per DrawClock step.
func draw_step() -> void:
	if frozen:
		return
	_refresh_count()
	if _n <= 1:
		return
	var r := kind2_pass(_cnt, _frame, step_value(), _n)
	_cnt = r.x
	_frame = r.y
	if _frame != _applied or direction != _applied_dir:
		_apply()


# One stepper pass through the turn gate: `turned` = a game turn ran in this
# pass's iteration (DrawClock.turned).
func draw_tick(turned: bool) -> void:
	if turn_gated and not turned:
		return
	draw_step()


# Every live sprite, once per DrawClock step (Main._process).
static func step_all(tree: SceneTree, n: int, turned := true) -> void:
	for _i in range(n):
		tree.call_group("unit_sprites", "draw_tick", turned)


func _enter_tree() -> void:
	add_to_group("unit_sprites")


func _notification(what: int) -> void:
	# Godot only sends VISIBILITY_CHANGED inside the tree, so a node shown
	# while detached catches up when it enters.
	if (what == NOTIFICATION_VISIBILITY_CHANGED or what == NOTIFICATION_ENTER_TREE) \
			and _stale and visible:
		_apply()


# {layer_class: layer_id} packed into one int for the memo key: a byte per
# class 1..3 holding id + 1. -1 = not packable (the memo is skipped, never
# guessed): any other key, a non-int, or an id outside 0..254.
static func layer_sig(l: Dictionary) -> int:
	var sig := 0
	for k in l:
		var v = l[k]
		if typeof(k) != TYPE_INT or typeof(v) != TYPE_INT:
			return -1
		var c: int = k
		var id: int = v
		if c < 1 or c > 3 or id < 0 or id > 254:
			return -1
		sig |= (id + 1) << (8 * (c - 1))
	return sig


# [elements, tallest, frame height, sizes, frame width] for a frame —
# UnitAnimation.elements plus the per-element atlas sizes. Width and height
# are VFRA's own +2/+3, the frame box the person draw stores (0x468d93 /
# 0x468d9c, UnitAnimation.frame_size); the element bbox is only the fallback
# for data without the "size" array (it matches VFRA on 99.56% of frames,
# docs/formats/unit-anim.md, so it is not the same thing).
static func frame_record(anim, atlas, b: int, d: int, f: int,
		l: Dictionary) -> Array:
	var els: Array = anim.elements(b, d, f,
		func(id): return atlas.sprite_size(id).x, l)
	var sizes: Array = []
	var tallest := 1.0
	var top := 0.0
	var bottom := 0.0
	var left := INF
	var right := -INF
	for e in els:
		var size: Vector2 = atlas.sprite_size(e["sprite"])
		sizes.append(size)
		tallest = maxf(tallest, size.y)
		top = minf(top, float(e["y"]))
		bottom = maxf(bottom, float(e["y"]) + size.y)
		left = minf(left, float(e["x"]))
		right = maxf(right, float(e["x"]) + size.x)
	var vf: Vector2i = anim.frame_size(b, d, f) if anim.has_method("frame_size") \
		else Vector2i.ZERO
	if vf.x > 0 and vf.y > 0:
		return [els, tallest, float(vf.y), sizes, float(vf.x)]
	return [els, tallest, bottom - top, sizes,
		right - left if right > left else 0.0]


func _frame_record() -> Array:
	var sel := selection()
	var sig := layer_sig(sel)
	if sig < 0 or bank < 0 or bank > 1023 or direction < 0 or direction > 63 \
			or _frame < 0 or _frame > 1023:
		return frame_record(_anim, _atlas, bank, direction, _frame, sel)
	if not is_same(_memo_anim, _anim) or not is_same(_memo_atlas, _atlas):
		_memo.clear()
		_memo_anim = _anim
		_memo_atlas = _atlas
	var key := ((((bank << 6) | direction) << 10) | _frame) << 24 | sig
	var rec = _memo.get(key)
	if rec == null:
		rec = frame_record(_anim, _atlas, bank, direction, _frame, sel)
		_memo[key] = rec
	return rec


func _apply() -> void:
	if _anim == null or _atlas == null:
		return
	var rec: Array = _frame_record()
	var els: Array = rec[0]
	var sizes: Array = rec[3]
	_applied = _frame
	_applied_dir = direction

	# The anchor is at the unit's FEET, and a frame's tallest element sets the
	# scale — so a unit does not change size as its limbs move.
	var px: float = _ref_px if _ref_px > 0.0 else height / float(rec[1])
	frame_px = px
	frame_h = rec[2]
	frame_w = rec[4]

	if not visible:
		_stale = true
		return
	_stale = false

	# Grow the pool if this frame needs more sprites than any so far.
	while _pool.size() < els.size():
		var s := Sprite3D.new()
		s.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		s.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
		# UNSHADED IS NOT A STYLE CHOICE — it is what the engine does, and
		# nothing may light this sprite. The sprite display-list command is
		# 14 bytes with NO shade field at all (FUN_00470030 @0x470030), and
		# the sprite blit library never once references the FADE brightness
		# ramp at 0x957078 — all 14 references to it live in palette setup,
		# terrain, or the MODEL rasteriser. Models get real directional
		# shading (render/model.gdshader); sprites get their palette colours
		# and nothing else. See docs/rendering.md, "Sprites are never lit".
		s.shaded = false
		# And never a shadow CASTER: sprite shadows are stored as ART (the
		# 50% draw, below), and a walking unit that casts would dirty the
		# directional cascades every step — cascade re-render is the cost
		# that shadows actually carry (measured 2026-08-02, PERF harness).
		s.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		# Elements are ordered back-to-front in the source data, so later
		# children must win. Without this the shadow draws over the body.
		#
		# Keep the DEFAULT blended transparency here (alpha_cut disabled).
		# Alpha scissor is the usual advice for billboards, and it is wrong
		# for these: VELE flag bit 4 asks for a 50% draw (that is how the
		# game stores shadows, see UnitAnimation), and 1.0 * 0.5 = 0.5 does
		# not fall under a 0.5 scissor — the shadow survives as a SOLID
		# silhouette. Faithfulness agrees: the engine has no per-pixel Z for
		# sprites at all. Every draw class pushes into one depth-bucketed
		# linked list (bucket = (view_depth + 0x7000 + bias) >> 4 at
		# 0x699a64) that is painted back to front, which is exactly Godot's
		# blended path. Occlusion by terrain still works, because a blended
		# material still depth-TESTS against opaque geometry — verified by
		# render: three braves stood 5 wu behind a raised mound are hidden.
		s.render_priority = _pool.size()
		add_child(s)
		_pool.append(s)
		_half.append(false)

	for i in range(_pool.size()):
		var s := _pool[i]
		if i >= els.size():
			s.visible = false
			continue
		var e: Dictionary = els[i]
		var tex: Texture2D = _atlas.tribe_texture(e["sprite"], 0)   # stored art
		if tex == null or (shadow_hidden and bool(e.get("shadow", false))) \
				or (art_hidden and (sun_shadowed or not bool(e.get("shadow", false)))):
			s.visible = false
			continue
		var size: Vector2 = sizes[i]
		s.visible = true
		s.texture = tex
		s.pixel_size = px
		s.flip_v = e["flip_v"]
		# Mirrored directions (VSTART links 5..7 -> 3..1) need the TEXELS
		# flipped as well as the mirrored offset below — with only the offset,
		# every mirrored direction wears the other side's body and the unit
		# appears to run backwards. flip_h flips within the sprite's own rect,
		# which composes with the mirrored top-left into a true reflection
		# about the anchor.
		s.flip_h = e["flip_h"]
		# Element (x, y) is the sprite's TOP-LEFT relative to the anchor, with
		# y growing downward. Sprite3D centres on its origin and 3D y grows up,
		# so shift by half the sprite and negate y.
		s.offset = Vector2(float(e["x"]) + size.x * 0.5,
				-(float(e["y"]) + size.y * 0.5))
		s.modulate = Color(tint.r, tint.g, tint.b, 0.5 * alpha if e["half_alpha"] else alpha)
		_half[i] = bool(e["half_alpha"])
	_apply_outline(els, sizes, px)


# --- HIGH-VISIBILITY OUTLINE (OURS, Settings.unit_outline) -------------------------
# One twin quad per drawn body element (render/sprite_outline.gdshader), behind
# every person, in the owner's colour. Built lazily and only while the key is
# on, so off costs nothing. Shadow and 50% elements are not outlined.
const OUTLINE_SHADER = preload("res://render/sprite_outline.gdshader")
# sRGB, blue 0 .. green 3. The outline's job is to tell the tribes apart at a
# glance, so these stay saturated; OUTLINE_STYLE decides how much of it shows.
const OUTLINE_RGB := [Color(0.10, 0.36, 1.0), Color(1.0, 0.08, 0.08),
	Color(1.0, 0.86, 0.0), Color(0.10, 0.85, 0.10)]
# THE ONE PLACE TO TUNE THE OUTLINE'S STRENGTH. OURS, tuned by eye (the first
# version, "solid", was 4 px of opaque colour and read as a sticker).
#   layers: [[reach, opacity], ...]: each is a ring from the person's edge out to
#           `reach` screen px (at 1080 high), drawn over the one before. Where
#           rings overlap their opacities compound, so a wide faint layer under
#           narrow stronger ones is a fade from the person outward.
#   dark:   [px, opacity] of the near-black inner edge ([0, 0] = none).
#   pastel: 0..1, how far the tribe colour is mixed toward white.
# docs/ascension/outline/strength_options.jpg shows each side by side.
const OUTLINE_STYLE := "B"
const OUTLINE_STYLES := {
	"solid": {"layers": [[4.0, 1.0]], "dark": [1.0, 1.0], "pastel": 0.0},
	"A": {"layers": [[3.0, 1.0]], "dark": [1.0, 1.0], "pastel": 0.0},
	"B": {"layers": [[3.0, 0.7]], "dark": [1.0, 0.5], "pastel": 0.25},
	"C": {"layers": [[3.0, 0.4], [2.0, 0.5], [1.0, 0.6]], "dark": [0.0, 0.0], "pastel": 0.0},
}


static func outline_style() -> Dictionary:
	return OUTLINE_STYLES[OUTLINE_STYLE]


# The tribe's outline colour, sRGB, after the style's pastel mix.
static func outline_srgb(tribe: int) -> Color:
	var c: Color = OUTLINE_RGB[tribe]
	return c.lerp(Color.WHITE, float(outline_style()["pastel"]))


# Whole reach of the colour ring, screen px at 1080 high.
static func outline_reach() -> float:
	var r := 0.0
	for l in outline_style()["layers"]:
		r = maxf(r, float(l[0]))
	return maxf(r, float(outline_style()["dark"][0]))


# Compounded colour opacity at distance d px from the person's edge.
static func outline_alpha_at(d: float) -> float:
	var keep := 1.0
	for l in outline_style()["layers"]:
		if d <= float(l[0]):
			keep *= 1.0 - float(l[1])
	return 1.0 - keep


static var outline_on := false
static var _outline_mesh: ArrayMesh = null
var outline_tribe := -1          # the owner's tribe 0..3, -1 = none (a wild man)
var _tw: Array[MeshInstance3D] = []
var _tw_tex: Array = []


static func _quad() -> ArrayMesh:
	if _outline_mesh == null:
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0),
			Vector3(1, 1, 0), Vector3(0, 1, 0)])
		arr[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
		_outline_mesh = ArrayMesh.new()
		_outline_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return _outline_mesh


func set_outline_tribe(t: int) -> void:
	if t == outline_tribe:
		return
	outline_tribe = t
	if outline_on:
		_applied = -1
		_apply()


# The static toggle's per-node catch-up (Main walks the people when the key moves).
func refresh_outline() -> void:
	_applied = -1
	_apply()


func _apply_outline(els: Array, sizes: Array, px: float) -> void:
	var want := outline_on and outline_tribe >= 0 and outline_tribe < 4 and alpha >= 0.99
	if not want:
		for m in _tw:
			m.visible = false
		return
	while _tw.size() < _pool.size():
		var m := MeshInstance3D.new()
		m.mesh = _quad()
		m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		m.custom_aabb = AABB(Vector3(-6, -6, -6), Vector3(12, 12, 12))
		var sm := ShaderMaterial.new()
		sm.shader = OUTLINE_SHADER
		sm.render_priority = -100    # before every body, so no outline covers a neighbour
		m.material_override = sm
		m.visible = false
		add_child(m)
		_tw.append(m)
		_tw_tex.append(null)
	var lin: Color = outline_srgb(outline_tribe).srgb_to_linear()
	var reach := outline_reach()
	var dk: Array = outline_style()["dark"]
	var ramp := Vector4()
	for k in 4:
		ramp[k] = outline_alpha_at((float(k) + 0.5) * reach / 4.0)
	for i in range(_tw.size()):
		var m := _tw[i]
		if i >= els.size() or i >= _pool.size() or not _pool[i].visible \
				or bool(els[i].get("shadow", false)) or bool(els[i]["half_alpha"]):
			m.visible = false
			continue
		var e: Dictionary = els[i]
		var tex: Texture2D = _pool[i].texture
		var sm := m.material_override as ShaderMaterial
		if _tw_tex[i] != tex:
			_tw_tex[i] = tex
			if tex is AtlasTexture:
				var at := tex as AtlasTexture
				sm.set_shader_parameter("tex", at.atlas)
				sm.set_shader_parameter("region", Vector4(at.region.position.x,
					at.region.position.y, at.region.size.x, at.region.size.y))
			else:
				sm.set_shader_parameter("tex", tex)
				sm.set_shader_parameter("region", Vector4(0, 0, tex.get_width(), tex.get_height()))
		var size: Vector2 = sizes[i]
		sm.set_shader_parameter("rect", Vector4(float(e["x"]) * px,
			-(float(e["y"]) + size.y) * px, size.x * px, size.y * px))
		sm.set_shader_parameter("flip", Vector2(1.0 if e["flip_h"] else 0.0,
			1.0 if e["flip_v"] else 0.0))
		sm.set_shader_parameter("col", Vector3(lin.r, lin.g, lin.b))
		sm.set_shader_parameter("out_px", reach)
		sm.set_shader_parameter("dark_px", float(dk[0]))
		sm.set_shader_parameter("dark_a", float(dk[1]))
		sm.set_shader_parameter("ramp", ramp)
		m.visible = true
