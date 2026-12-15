extends Node3D
# A DROWNED building — thing type 10 subtype 0x13 — on screen.
#
# DECODED in docs/formats/building-destruction-visuals.md §2, from the create
# `FUN_00500d1b` and the state-18 think `FUN_00503550 @0x503550`, which
# sim/DrownWreck.gd ports in engine units (held turn by turn by the
# `drown_wreck` oracle fixture). This node only puts that state on screen.
#
# **There is no splash sprite anywhere in this path.** A building that loses its
# ground does not burst and does not puff: it CLONES ITS OWN GRAPHIC RECORD into
# a new thing (`+0x33..3c` copied wholesale) and that thing lists over, slides
# and goes under for 80 turns. So this module takes the building's existing
# mesh instance rather than building anything, which is also why it cannot be
# confused with the shatter — one throws 75 polygons, the other keeps all 75
# together.
#
# What the wreck's think does (DrownWreck.gd has the arithmetic): it measures
# the water under its own footprint every turn, turns toward it, tips toward it
# (8 x an octant step on pitch and roll a turn, clamped 0x271 off level), slides
# that way once tipped past 0x38, spins about its yaw, and sinks 1 altitude unit
# a turn at first, 2 more every eighth turn up to 20.
#
# The pose: the drawers build the model matrix as Rx(pitch) then Rz(roll) in
# the model's own axes, before the yaw (render/BuildingWobble.gd), about the
# model's ORIGIN at the thing's position — so the node is rebuilt each turn
# round that origin, not round the bbox centre the mesh is framed on.

const Wreck = preload("res://sim/DrownWreck.gd")
const Wobble = preload("res://render/BuildingWobble.gd")
const PopWorld = preload("res://sim/World.gd")

const ALT_PER_WU := 256.0       # altitude 1024 = 4 wu
const UNITS_PER_CELL := 512.0   # 0x200 engine units a cell, 1 wu a cell
const TURN_UNITS := 2048.0

var _turn_s := 1.0 / 12.0
var _turn_t := 0.0
var _d: Dictionary = {}
var _rec: Dictionary = {}
var _front := Vector2i.ZERO
var _world = null
var _x0 := 0
var _y0 := 0
var _z0 := 0
var _yaw0 := 0
var _pivot := Vector3.ZERO      # the model origin (global), where +0x3d is drawn
var _rest := Basis.IDENTITY     # the building's rest pose (yaw included)
var _local_off := Vector3.ZERO  # the node's bbox frame from the origin, in rest axes


# `node` is the building's own Node3D, reparented here — the engine clones the
# graphic record, we move the instance, and the effect is the same: the
# drowned thing IS the building's model. `b` carries the building's anchor
# (gx, gy), angle, pitch/roll and z; `rec` its SHAPES record; `front` the
# FUN_00404420 point's offset from the anchor corner, engine units.
func setup(node: Node3D, b: Dictionary, rec: Dictionary, front: Vector2i, world,
		turn_s: float) -> bool:
	if node == null or not is_instance_valid(node):
		return false
	_turn_s = turn_s
	_world = world
	_rec = rec
	_front = front
	var gx := PopWorld.wrapc(int(b.get("gx", 0)))
	var gy := PopWorld.wrapc(int(b.get("gy", 0)))
	var ax := (gx << 9) & 0xfe00
	var ay := (gy << 9) & 0xfe00
	_x0 = (ax + 0x100) & 0xffff
	_y0 = (ay + 0x100) & 0xffff
	_z0 = int(b.get("z", 0))
	_yaw0 = int(b.get("angle", 0)) & 0x7ff
	_d = Wreck.create(ax, ay, _x0, _y0, _z0, _yaw0, int(b.get("pitch", 0)),
		int(b.get("roll", 0)))
	var seat_off: Vector3 = node.get_meta(&"seat_off", Vector3.ZERO)
	_rest = node.get_meta(&"rest_basis", node.basis)
	_pivot = node.global_position - seat_off
	_local_off = _rest.inverse() * seat_off
	global_transform = node.global_transform
	var parent := node.get_parent()
	if parent != null:
		parent.remove_child(node)
	node.transform = Transform3D.IDENTITY
	add_child(node)
	_pose()
	return true


func _process(delta: float) -> void:
	_turn_t += delta
	while _turn_t >= _turn_s:
		_turn_t -= _turn_s
		if not _tick_turn():
			return


func _water(cx: int, cy: int) -> bool:
	if _world == null:
		return false
	return (int(_world.terrain_class_flags(cx, cy)) & PopWorld.CLASS_WATER) != 0


func _tick_turn() -> bool:
	if not Wreck.think(_d, _rec, _front, _water):
		queue_free()
		return false
	_pose()
	return true


func _pose() -> void:
	var dyaw := float((int(_d["yaw"]) - _yaw0) & 0x7ff) / TURN_UNITS * TAU
	# Bearing grows from north toward east (Main.model_basis); about +Y that is
	# a NEGATIVE rotation on the flat world (north = -Z, east = +X).
	var b := Basis(Vector3.UP, -dyaw) * _rest * Wobble.shake_basis(int(_d["pitch"]),
		int(_d["roll"]))
	var dx := float(Wreck._s16(int(_d["x"]) - _x0)) / UNITS_PER_CELL
	var dy := float(Wreck._s16(int(_d["y"]) - _y0)) / UNITS_PER_CELL
	var dz := float(int(_d["z"]) - _z0) / ALT_PER_WU
	var origin := _pivot + Vector3(dx, dz, -dy)
	global_transform = Transform3D(b, origin + b * _local_off)
