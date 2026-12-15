extends RefCounted
#
# The nodding stone head's idle loop (obj082, morph frames obj083/obj084),
# playing the engine's own morph cycle. Unlike the Vault (one-shot lifecycle,
# render/VaultAnimator.gd) this runs forever; unlike MorphAnimator (our fitted
# seconds_per_step playback for the Angel) this reproduces the engine's exact
# stepping, decoded from popTB.exe on 2026-08-02:
#
#   * morph0 load: FUN_0049b9b0 reads objects/morph0-N.dat into 0x8651a0
#     (0x23f0 bytes = 25 records x 368) and 0x49c150 post-processes each
#     record's tail into cycle tuples (from, to, steps, first, last):
#     tuple[i] = frames[i] -> frames[i+1], and the LAST tuple wraps to
#     frames[0] — the BASE OBJECT IS NOT IN THE LOOP. For the stone head
#     ({base 82, frames [83, 84], steps [9, 9]}, animation.json world 0-0)
#     the cycle is 83 -> 84 over 9 steps, 84 -> 83 over 9 steps: a ping-pong
#     nod, 18 steps per full cycle. obj083 is the head raised, obj084 bowed.
#   * playback: 0x49bd10 (called per drawn frame from the display-list
#     dispatcher 0x46fc30, draw-class 3). phase = (thing+0x37 >> 2) mod
#     total_steps — the anim counter advances FOUR ticks per morph step —
#     then the tuple with first <= phase <= last is found and the pose is
#     the linear blend from -> to at (phase - first) / steps. The pose is
#     quantised to whole steps: it changes only when phase does.
#   * the counter's clock is the engine's per-drawn-frame animation clock,
#     the same one that advances the ANIBL texture blocks (capped by the
#     registry's DrawFrameRateLimit, default 40, clamped 12..60 — see
#     ModelLoader.anim_advance_hz). At the 40 fps default a step is 4/40 s
#     and the full nod cycle 72 ticks = 1.8 s. The playtester's level-1 reference
#     footage measures ~1.5 s per cycle (motion-energy troughs at t=0.05,
#     1.61, 3.10 in a still-camera stretch), i.e. that machine's cap sat
#     near 48 fps; the arithmetic here is the decoded part, the wall-clock
#     rate rides on anim_advance_hz like every other animation.
#
# Blend-shape mapping: the mesh is built by ModelLoader.mesh_with_morphs on
# base obj082 with RELATIVE shapes [obj083, obj084]. A pose (1-u)*from + u*to
# between the two KEYFRAMES is weights {from: 1-u, to: u} — they sum to 1, so
# the base's own geometry cancels out exactly, matching the engine's loop
# never showing the base pose.

var _mi: MeshInstance3D
var _steps: Array = []      # morph steps per leg, e.g. [9, 9]
var _total := 0             # sum of _steps
var _counter := 0           # the engine's thing+0x37 anim counter
var _last_phase := -1


func setup(mi: MeshInstance3D, steps: Array) -> bool:
	if mi == null or mi.mesh == null:
		return false
	var mesh := mi.mesh as ArrayMesh
	if mesh == null or mesh.get_blend_shape_count() != steps.size():
		return false
	_mi = mi
	_steps = steps.duplicate()
	_total = 0
	for s in _steps:
		_total += maxi(int(s), 1)
	_apply_phase(0)
	return true


# Advance the anim counter by `ticks` of the engine's animation clock
# (anim_advance_hz). Called from Main once per drawn frame with the frame's
# share of that clock (Main._tick_morphs for the morph players; the stone heads
# themselves step on DrawClock in _draw_clock_effects).
func advance_ticks(ticks: int) -> void:
	if _mi == null or _total <= 0:
		return
	if _hold >= 0 and _run_to < 0:
		return
	_counter += ticks
	var phase := (_counter >> 2) % _total   # 0x49bd10: 4 ticks per morph step
	if _run_to >= 0 and phase >= mini(_run_to, _total - 1):
		_hold = mini(_run_to, _total - 1)
		_run_to = -1
		_apply_phase(_hold)
		return
	if phase != _last_phase:
		_apply_phase(phase)


# The trigger's morph control (FUN_004fbd20 via 0x40cb90/0x40cbb0/0x40cbf0,
# docs/engine/decodes/worship.md §5.1): "run" loops; "holdN" freezes on step N
# (`+0x35 & 0x400` with the phase at `+0x70`); "windup" runs to `step` and
# holds there (the obelisk's 51-turn build-up); "static" stops where it is.
var _hold := -1
var _run_to := -1


func set_mode(mode: String, step := 0) -> void:
	if _mi == null or _total <= 0:
		return
	match mode:
		"run":
			_hold = -1
			_run_to = -1
		"windup":
			_hold = -1
			_counter = 0
			_run_to = step
		"static":
			_hold = maxi(_last_phase, 0)
			_run_to = -1
		_:
			if mode.begins_with("hold"):
				_hold = clampi(int(mode.substr(4)), 0, _total - 1)
				_run_to = -1
				_apply_phase(_hold)


func _apply_phase(phase: int) -> void:
	_last_phase = phase
	# Find the leg (cycle tuple) holding this phase, and the step within it.
	var first := 0
	var leg := 0
	for i in range(_steps.size()):
		var len_i := maxi(int(_steps[i]), 1)
		if phase < first + len_i:
			leg = i
			break
		first += len_i
	var len_leg := maxi(int(_steps[leg]), 1)
	var u := float(phase - first) / float(len_leg)   # 0 at the leg's keyframe
	# Leg i runs keyframe i -> keyframe (i+1) mod N; weights sum to 1 so the
	# pose stays on the keyframe chord and the base never shows.
	var from := leg
	var to := (leg + 1) % _steps.size()
	for i in range(_steps.size()):
		var w := 0.0
		if i == from:
			w = 1.0 - u
		if i == to:
			w += u   # += so a hypothetical 1-frame record still lands on 1.0
		_mi.set_blend_shape_value(i, w)
