extends "res://ui/ShamanSwirl.gd"
#
# THE MANA DISCOVERY RIBBON — FUN_004815a0 starting the particle block 0x988a88
# (worship.md §5.7, discovery_swirl.md §5.2/§5.3/§8), stepped once per DRAWN frame
# by FUN_00482290. The shaman-death swirl's family, driven by a different script,
# and reached for every Discovery grant that is not a spell (kind 11) or a
# building (kind 2): `FUN_00481550`'s default arm.
#
# Two scripts, picked by whether the Discovery's own sprite is on screen
# (FUN_00481900), slot 0 never executed:
#
#   ON screen   {1,0} {2,3} {3,16} {4,0} {5,26}   attractor = the source
#               tint script {start 8, dur 16, tint 0}
#   OFF screen  {7,1} {3,16} {4,0} {5,26}         attractor = the view centre
#               tint script {start 10, dur 8, tint 0}
#
# ops (discovery_swirl.md §5.2): 1 emit all 200 at the source, any heading; 2
# drag (speed = max(speed*drag >> 6, 12)); 3 steer to the attractor; 4 the same
# with the wobble sweeping +8 a frame until it passes ((VP.w >> 3) * 5) / 2 -
# that sideways pull is what bends the plume into a RIBBON; 5 homing on the
# destination (the shaman portrait, widget 0x29); 7 all 200 re-emitted in a
# +-45 degree cone (a duration of 1 runs it twice). The spawn tint is 100, which
# is > 99: every particle picks a RANDOM tribe's AL0 shift, and the tint script
# whitens the first `n/dur` live ones a frame from its start frame - 12 a frame
# for 16 frames = 192 on screen (8 keep their colour), 25 a frame for 8 = all 200
# off screen (§5.3). A SECOND tint entry never fires (§5.3).
#
# Drawn frame by frame at the DrawClock's 20 Hz (the PARTICLES throttle is on
# while this lives). Positions are engine screen pixels; the engine's own atan
# table and sine table (EnginePhysics) move them. OURS, named: the RNG is Godot's
# (draw order per particle follows the decode), and the trail specks are the
# burst's white silhouettes, as ShamanSwirl's.

signal homing_started

const SCRIPT_ON := [[0, 0], [1, 0], [2, 3], [3, 16], [4, 0], [5, 26]]
const SCRIPT_OFF := [[0, 0], [7, 1], [3, 16], [4, 0], [5, 26]]
const TINTS_ON := [[8, 16, 0]]
const TINTS_OFF := [[10, 8, 0]]
const SPAWN_TINT := 100

var onscreen := true
var disc_id := -1
var ops: Array = []
# tint_script, the wobble direction/timer and the tint-script cursor live in
# ShamanSwirl with the common tail they feed (_tail, _tint_pass) — one stepper.
var _count_absorbed := 0


func _ready() -> void:
	_rng.randomize()
	ops = (SCRIPT_ON if onscreen else SCRIPT_OFF).duplicate(true)
	tint_script = (TINTS_ON if onscreen else TINTS_OFF).duplicate(true)
	_att = src if onscreen else vc
	_wobble = 0
	_dir = 1
	_adv = true
	for _r in range(DiscoveryBurst.TRAILS):
		_trails.append({"age": DiscoveryBurst.TRAILS, "pts": []})


# _process is ShamanSwirl's: per drawn frame, the singleton sparkle first,
# then this script's pass.
func _block_step() -> void:
	step_once()


# --- emission (draw order: sprite, speed, heading, max turn, drag, frame, tint) --

func _spawn(heading: int, speed: int, turn: int) -> Dictionary:
	var big := ((_rng.randi() >> 13) & 0xf) == 1
	var drag := 20 + _rng.randi() % 40
	var frame := _rng.randi() % FRAMES
	var tn := SPAWN_TINT
	if SPAWN_TINT > 99:
		tn = int(DiscoveryBurst.TRIBE_TINT[_rng.randi() & 3])
	return {"x": src.x, "y": src.y, "speed": speed, "heading": heading, "turn": turn,
		"drag": drag, "sprite": BIG if big else SMALL, "frame": frame, "tint": tn}


func _emit_random() -> void:
	_p.clear()
	for _i in range(COUNT):
		var h := _rng.randi() & 0x7ff
		var sp := 14 + _rng.randi() % 14
		var tr := 45 + _rng.randi() % 45
		_p.append(_spawn(h, sp, tr))


func _emit_cone() -> void:
	_p.clear()
	var base := DiscoveryBurst._aim(_att.x - src.x, _att.y - src.y)
	for _i in range(COUNT):
		var h := (base - 0x100 + (_rng.randi() & 0x1ff)) & 0x7ff
		var sp := 14 + _rng.randi() % 30
		var tr := 68 + _rng.randi() % 68
		_p.append(_spawn(h, sp, tr))


# --- one stepper pass ------------------------------------------------------------

func step_once() -> void:
	if _done:
		return
	if _adv:
		_adv = false
		_stage += 1
		_tick = 0
		_cap = CAP_START                 # +0x53 reset to 0x1c on each advance
		_bias = BIAS_START               # +0x55 reset to 0x0c
		if _stage >= ops.size():
			_finish()
			return
	var op: int = int(ops[_stage][0])
	var dur: int = int(ops[_stage][1])
	var steer := false
	var homing := false
	match op:
		1:
			_emit_random()
			_adv = true
		2:
			for p in _p:
				if int(p["sprite"]) != 0:
					p["speed"] = maxi((int(p["speed"]) * int(p["drag"])) >> 6, MIN_SPEED)
			if _tick >= dur:
				_adv = true
		3:
			steer = true
			if _tick >= dur:
				_adv = true
		4:
			steer = true
			if _tick == 0:
				_wobble = 0
			# the test reads the wobble BEFORE this frame's +8
			if _wobble > ((view_w >> 3) * 5) / 2:
				_adv = true
		5:
			steer = true
			homing = true
			_homing_frame(dur)
		7:
			_emit_cone()
			if _tick >= dur:
				_adv = true
	_tail(op, steer, homing)


# Op 5, every frame (§5.2).
func _homing_frame(dur: int) -> void:
	if _tick == 0:
		homing_started.emit()
	_cap = CAP_HOMING
	_bias = _tick * 3 + 2
	if _tick == 4:
		_arm_spark(_att, SPARK_ARRIVE_TTL)       # singleton sparkle at the attractor (0x482815)
	if _tick == LAND_TICK:
		landed.emit()                            # FUN_004811a0, the countdown cut
	var live := 0
	for p in _p:
		if int(p["sprite"]) == 0:
			continue
		if absi(int(p["x"]) - _att.x) < ABSORB and absi(int(p["y"]) - _att.y) < ABSORB:
			p["sprite"] = 0
			_count_absorbed += 1
		else:
			live += 1
	if live == 0 or _tick >= dur:
		_arm_spark(_att, SPARK_END_TTL)          # ttl 4 on landing (0x483268)
		_adv = true


# The common tail (§5.3) and the tint script are ShamanSwirl._tail / _tint_pass:
# the engine runs every script on this block through one stepper, FUN_00482290.
