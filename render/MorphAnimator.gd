extends RefCounted
#
# Plays a morph0 animation on a MeshInstance3D built by
# ModelLoader.mesh_with_morphs().
#
# The game stores an animation as a base pose plus keyframe poses sharing the
# base's vertex count (docs/formats/models.md). ModelLoader turns each keyframe
# into a Godot blend shape holding the DELTA from the base, so playing the
# animation is just setting blend shape values — Godot does the interpolation
# on the GPU and nothing rebuilds a mesh per frame.
#
# Interpolating between keyframe i and i+1 at t means shape[i] = 1-t and
# shape[i+1] = t. In RELATIVE mode that evaluates to
#     base + (1-t)(k_i - base) + t(k_i+1 - base)  ==  (1-t)k_i + t k_i+1
# which is the straight linear blend between the two poses.
#
# `steps` is morph0's own per-keyframe tween length. It is used as a RELATIVE
# duration, not a frame count: the table says how long each leg of the loop
# takes compared with the others, and the Angel's are all equal (2,2,2,2,2,2)
# while other records vary (obj007 runs 2,2,2,7).

var _mi: MeshInstance3D
var _count := 0
var _steps: Array = []
var _total := 0        # total morph STEPS in the loop, an integer count

# The engine's own morph clock, decoded 2026-08-02 (popTB.exe 0x49bd10, the
# playback the display-list dispatcher 0x46fc30 runs per drawn frame):
#
#     phase = (thing+0x37 >> 2) mod total_steps
#
# i.e. the animation counter advances FOUR ticks per morph step, and the pose
# is quantised to whole steps — it changes only when phase does. `steps` from
# morph0 is therefore a real step count, not the relative weighting this file
# used to assume. render/StoneHeadAnimator.gd carries the full derivation;
# this is the same arithmetic, shared by every morph the engine plays.
#
# It replaces a hand-tuned `seconds_per_step := 0.16` ("our choice — tuned to
# look like the playthrough's wing-beat"). The Angel's six equal legs of 2
# steps are 12 steps = 48 ticks a cycle, so at the 40 fps DrawFrameRateLimit
# default the wing-beat is 1.2 s where the fitted constant gave 1.92 s. The
# wall-clock rate rides on ModelLoader.anim_advance_hz like every other
# animation, so a machine whose registry cap differs beats faster or slower —
# exactly as the original does.
const TICKS_PER_STEP := 4
const MorphModes = preload("res://render/MorphModes.gd")

# The thing's morph fields (D3DPopTB.exe 0x40c9f0): flags +0x35, counter +0x37,
# pinned frame +0x70, tween length +0x71, tween clock +0x72, tween from/to
# +0x74/+0x76. The MODES (pinned 0x400, one-shot 0x800, explicit tween 0x1000)
# live in render/MorphModes.gd, held to the exe by oracles d12_morph_frame and
# d12_morph_ctl; this class is their blend-shape consumer. With no mode set the
# pose is exactly the looping playback above.
var _thing := {"flags": 0, "counter": 0, "b70": 0, "b71": 0, "w72": 0, "w74": 0, "w76": 0}
var _tuples: Array = []     # [from shape, to shape, steps, first, last] per leg
var _last_key := ""


# `loop_n` > 0: only the first loop_n shapes form the loop; the shapes after
# them are explicit-tween targets only (the Angel's pose models 76..78).
func setup(mi: MeshInstance3D, steps: Array, loop_n := -1) -> bool:
	if mi == null or mi.mesh == null:
		return false
	var mesh := mi.mesh as ArrayMesh
	if mesh == null or mesh.get_blend_shape_count() == 0:
		return false
	_mi = mi
	_count = mesh.get_blend_shape_count()
	var n_loop := _count if loop_n <= 0 else mini(loop_n, _count)
	# One leg per keyframe, looping back to the first.
	_steps = steps.duplicate() if steps.size() == n_loop else []
	if _steps.is_empty():
		for i in range(n_loop):
			_steps.append(2)
	_total = 0
	_tuples = []
	for i in range(_steps.size()):
		var len_i := maxi(int(_steps[i]), 1)
		_tuples.append([i, (i + 1) % n_loop, len_i, _total, _total + len_i - 1])
		_total += len_i
	_thing = {"flags": 0, "counter": 0, "b70": 0, "b71": 0, "w72": 0, "w74": 0, "w76": 0}
	_last_key = ""
	_present()
	return true


# --- the modes (FUN_0040cb90 / cbb0 / cbd0 / cbf0 / cc10 / cc30) ----------------

# Freeze on step `frame` of the loop (0x40cb90).
func pin(frame: int) -> void:
	MorphModes.pin(_thing, frame)
	_present()


# Run the loop on and freeze on `frame` when it gets there (0x40cbb0): the frame
# before it clears the one-shot bit, the next is pinned.
func play_once_to(frame: int) -> void:
	MorphModes.play_once(_thing, frame)
	_present()


# Stand still where it is (0x40cbd0).
func freeze() -> void:
	MorphModes.freeze(_thing)
	_present()


# Back to looping (0x40cbf0; an explicit tween keeps its pin).
func release() -> void:
	MorphModes.release(_thing)
	_present()


# Pinned and finished (0x40cc10): held and not still running toward the pin.
func is_held() -> bool:
	return MorphModes.held(_thing)


# Blend keyframe shape `a` into shape `b` over `n` drawn frames (0x40cc30). The
# blend ends exactly on `b`, where the thing freezes.
func start_tween(a: int, b: int, n: int) -> void:
	MorphModes.start_tween(_thing, a, b, n)
	_present()


# `+0x74`, the frame in play (a loop's current from; an explicit tween keeps it).
func source() -> int:
	return int(_thing["w74"])


# FUN_004ee700 setting this anim afresh: the flag word rewritten from the draw
# kind's record (no mode bit survives), the counter back to 0, `+0x74` kept.
func restart() -> void:
	_thing["flags"] = 0
	_thing["counter"] = 0
	_present()


func flags() -> int:
	return int(_thing["flags"])


# Advance the anim counter by `ticks` of the engine's animation clock — the
# SAME counter that drives the ANIBL texture blocks and the stone heads' nod,
# fed from Main's fixed step so playback never varies with framerate (rule 4).
# One draw frame is TICKS_PER_STEP ticks (the kind record's +3), and the modes'
# arithmetic is per draw frame (a one-shot tests `+0x70 - frame == 1`), so a
# longer span is fed through one frame at a time.
func advance_ticks(ticks: int) -> void:
	if _mi == null or _count == 0 or _total <= 0:
		return
	while ticks > 0:
		var step := mini(ticks, TICKS_PER_STEP)
		ticks -= step
		if int(_thing["flags"]) & MorphModes.F_EXPLICIT:
			MorphModes.tween_clock(_thing, step)
		else:
			MorphModes.loop_clock(_thing, step, _total - 1)
		# 0x40c9f0 runs every drawn frame, so the one-shot's clearing frame is seen.
		_present()


# The pose for the current state: resolve the mode, then set the blend shapes.
func _present() -> void:
	var r: Dictionary = MorphModes.resolve(_thing, _tuples)
	_thing["flags"] = int(r["flags"])
	_thing["w74"] = int(r["w74"])      # 0x40c9f0: a loop writes its from to +0x74
	var key := ""
	if bool(r["explicit"]):
		key = "x%d:%d:%d:%d" % [int(r["from"]), int(r["to"]), int(r["t"]), int(r["n"])]
	else:
		key = "l%d:%d:%d" % [int(r["from"]), int(r["to"]), int(r["t"])]
	if key == _last_key:
		return                    # the pose changes only when the frame does
	_last_key = key
	var from := int(r["from"])
	var to := int(r["to"])
	if from < 0 or from >= _count or to < 0 or to >= _count:
		return
	var n := maxi(int(r["n"]), 1)
	var frac := float(int(r["t"])) / float(n)
	for i in range(_count):
		var v := 0.0
		if i == from:
			v = 1.0 - frac
		if i == to:
			# `+=`, not `elif`: a ONE-keyframe record has to == from, and the
			# separate branch left it at 1 - frac, so the weights summed to
			# 0.5 mid-leg and the base pose bled half way in.
			v += frac
		_mi.set_blend_shape_value(i, v)


# Freeze on one keyframe — useful for screenshots and for checking a pose
# without waiting for the loop to come round.
func set_pose(index: int) -> void:
	if _mi == null:
		return
	for i in range(_count):
		_mi.set_blend_shape_value(i, 1.0 if i == index else 0.0)
