extends RefCounted
#
# A BUILDING THAT WOBBLES — the two ways the engine's building drawers move a
# building's model away from its rest pose. Decoded 2026-10-15 from
# D3DPopTB.exe; the full write-up is docs/engine/guard-tower.md §6.3.
#
# 1. THE SHAKE — pitch `+0x6c` and roll `+0x6e`, in 2048ths of a turn.
#    Written by the building think's prologue (0x4033c2, sim/Buildings.gd
#    `_prologue_turn`) while `+0x9c & 2` is up: +-2 each, flipping with the
#    turn counter — the people hammering at a door (FUN_00407810, three
#    callers, all in the person building-attack code at 0x51b302/0x51b3ea/
#    0x51b661). The drawers (FUN_004708d0 0x470a24..0x470ad3, and the staged
#    twin FUN_00471c40) build the vertex matrix as
#        M = I                                  FUN_0042a070
#        M = Rx(+0x6c) . M                      FUN_0047f930 (rows 1/2: c,-s / s,c)
#        M = Rz(+0x6e) . M                      FUN_0047fa30 (rows 0/1: c,-s / s,c)
#        M = rotate rows 0 and 2 about row 1 by -yaw     FUN_0047fab0(M, -yaw, 2)
#    (each helper pre-multiplies: FUN_0047f7b0(dst, R, old) is dst = R . old),
#    and every model vertex goes through `M . v >> 14`. So the tilt happens in
#    the MODEL's own axes, pitch first, before the building's yaw — which in a
#    Godot node is `rest_basis * Rz(roll) * Rx(pitch)`. 2/2048 of a turn is
#    0.35 degrees: on a hut a pixel or so at the top. Faithful, and small.
#
# 2. THE BLAST'S BEND — `+0x65` a counter, `+0x61` a cell. The shockwave marks
#    every building it reaches (sim/Buildings.gd `mark_bend`); both drawers,
#    seeing `+0x65 != 0`, call FUN_004762b0(thing, vertices, model) AFTER the
#    vertices are transformed and placed (in camera-relative units, 256 to a
#    cell on all three axes):
#        c = ++[+0x65]; if (c > 4) { [+0x65] = 0; return }     signed byte
#        shift = c > 1 ? c - 1 : 0                              1, 2, 3
#        centre = the marked cell's centre
#        for each vertex v:
#            h = v.y - thing.z;  if (h <= 0) continue;  h = min(h, 0x100)
#            dx = v.x - centre.x;  dz = v.z - centre.z
#            d2 = min(dx*dx + dz*dz, 0x100000)
#            amp = ((h * 20 / 256) * (0x100000 - d2) / 0x100000) >> shift
#            if (amp > 0) { a = atan(dx, -dz)
#                           v.x += sin16[a] * amp >> 16;  v.z += cos16[a] * amp >> 16 }
#    — every vertex above the building's base pushed straight AWAY from the
#    blast, harder the higher it is (saturating one cell up) and the nearer to
#    the blast (nothing four cells out), at most 20 units = 0.08 of a cell
#    before the shift. The counter runs per DRAWN frame, so a mark is a
#    three-frame jolt that halves each frame (>>1, >>2, >>3) and is then
#    cleared — and the shockwave re-marks a building whose counter is back at
#    0 on each of its three turns. At the default 40 frames a second against
#    12 turns that is a jolt on the shockwave's first turn and another on its
#    third: the hut "wobbles" for a quarter of a second, leaning away from the
#    blast. The draw clock is DrawClock's (DrawFrameRateLimit, default 40).

const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

const SHAKE_TURN := 2048.0
const BEND_LAST := 4              # `cmp al, 4 ; jg` at 0x4762c5
const BEND_HEIGHT_CAP := 0x100    # `cmp eax, 0x100` at 0x4763bc
const BEND_GAIN := 20             # `shl 2 ; lea [eax+eax*4]` at 0x4763c8
const BEND_REACH2 := 0x100000     # `cmp edx, 0x100000` at 0x4763f9
const UNITS_PER_WU := 256.0       # the drawer's buffer: 256 to a cell, every axis


# The model-space tilt for pitch/roll in 2048ths: Rz(roll) . Rx(pitch).
static func shake_basis(pitch: int, roll: int) -> Basis:
	if pitch == 0 and roll == 0:
		return Basis.IDENTITY
	var rx := Basis(Vector3.RIGHT, float(pitch) / SHAKE_TURN * TAU)
	var rz := Basis(Vector3.BACK, float(roll) / SHAKE_TURN * TAU)
	return rz * rx


# One drawn frame of FUN_004762b0's counter: [new counter, shift], shift -1
# when the frame draws no bend (and the counter has been cleared).
static func bend_step(c: int) -> Array:
	var al := (c + 1) & 0xff
	if al >= 0x80:
		al -= 0x100
	if al > BEND_LAST:
		return [0, -1]
	return [al & 0xff, al - 1 if al > 1 else 0]


# FUN_004762b0's displacement of one vertex, in its own integer units.
static func bend_offset(vx: int, vy: int, vz: int, base_y: int, bx: int, bz: int,
		shift: int) -> Vector2i:
	var h := vy - base_y
	if h <= 0:
		return Vector2i.ZERO
	h = mini(h, BEND_HEIGHT_CAP)
	var dx := vx - bx
	var dz := vz - bz
	var d2 := mini(dx * dx + dz * dz, BEND_REACH2)
	var a := (h * BEND_GAIN) >> 8                    # h > 0: the cdq bias is 0
	var amp := (a * (BEND_REACH2 - d2)) >> 20        # both factors >= 0
	amp = amp >> shift
	if amp <= 0:
		return Vector2i.ZERO
	var ang := Phys.atan_engine(dx, -dz) & 0x7ff
	return Vector2i((Phys.sin16(ang) * amp) >> 16, (Phys.cos16(ang) * amp) >> 16)


# The shader's uniform for a bend: (centre x, centre z) in world units, the
# drawer's units per world unit (UNITS_PER_WU), then the vertex scale
# 1/2^shift — 0 when no bend is drawn this frame.
static func bend_uniform(centre: Vector3, shift: int) -> Vector4:
	if shift < 0:
		return Vector4.ZERO
	return Vector4(centre.x, centre.z, UNITS_PER_WU, 1.0 / float(1 << shift))


# Put a building node's pose on screen: the shake's tilt under its rest basis
# and the bend on every mesh inside it.
static func apply(node: Node3D, pitch: int, roll: int, bend: Vector4) -> void:
	if node == null or not is_instance_valid(node):
		return
	if not node.has_meta(&"rest_basis"):
		node.set_meta(&"rest_basis", node.basis)
	var rest: Basis = node.get_meta(&"rest_basis")
	node.basis = rest * shake_basis(pitch, roll)
	_set_bend(node, bend)


static func _set_bend(n: Node, bend: Vector4) -> void:
	# Only the model meshes: render/model.gdshader declares the uniform; the
	# flames and smoke a building carries as children are other shaders.
	if n is MeshInstance3D:
		(n as MeshInstance3D).set_instance_shader_parameter(&"blast_bend", bend)
	for ch in n.get_children():
		_set_bend(ch, bend)
