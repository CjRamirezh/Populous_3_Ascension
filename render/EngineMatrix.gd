extends RefCounted
#
# THE ENGINE'S ROTATION MATRICES, in the engine's own axes and in ours
# (docs/engine/decodes/render_ui_r1.md §5, oracles r1_face_tumble /
# r1_face_push).
#
# The axis routines (0x47f930 X, 0x47f9b0 Y, 0x47fa30 Z) build the textbook
# right-handed rotations about the model axes (PNTS x, y UP, z), 2048 units to
# the turn:
#     Rx(a) = [1 0 0; 0 c -s; 0 s c]   Ry(a) = [c 0 s; 0 1 0; -s 0 c]
#     Rz(a) = [c -s 0; s c 0; 0 0 1]
# which are exactly Godot's Basis(axis, angle). The engine keeps them as 14-bit
# integers (sin/cos >> 2, each product >> 14); these float forms agree with the
# executed chains to a couple of LSB of 16384.
#
# ModelLoader MIRRORS x at load (`_mirror`, x -> -x), so a matrix M built in
# engine axes acts on our meshes as S . M . S with S = diag(-1, 1, 1): a turn
# about x keeps its sense, turns about y and z reverse.

const EP = preload("res://sim/EnginePhysics.gd")
const UNITS := 2048.0
const S := Basis(Vector3(-1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, 1))
# The flight's screen: x right, y UP (`cy - y * scale / 256`) and the viewer on
# the -z side of the view space (pitch 0x600 = -90 deg shows the model's TOP,
# whose z' = -y is negative). Godot's camera looks down -z, so z is flipped.
const F := Basis(Vector3(1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, -1))


static func rx(a: int) -> Basis:
	return Basis(Vector3.RIGHT, float(a & 0x7ff) * TAU / UNITS)


static func ry(a: int) -> Basis:
	return Basis(Vector3.UP, float(a & 0x7ff) * TAU / UNITS)


static func rz(a: int) -> Basis:
	return Basis(Vector3.BACK, float(a & 0x7ff) * TAU / UNITS)


# A building-flight face's tumble (FUN_00473210 0x47348b..0x4735e4):
# Z(face+6) . X(face+4) . Y(face+2), applied about the face's centroid.
static func face_tumble(r_2: int, r_4: int, r_6: int) -> Basis:
	return rz(r_6) * rx(r_4) * ry(r_2)


# The flight's view (0x473260..0x473297): X(pitch) . Ry(yaw).
static func flight_view(yaw: int, pitch: int) -> Basis:
	return rx(pitch) * ry(yaw)


# A debris piece (FUN_00470160 0x4701c1): Ry(+0x26) . Rz(+0x6e) . Rx(+0x6c).
static func debris(yaw: int, pitch: int, roll: int) -> Basis:
	return ry(yaw) * rz(roll) * rx(pitch)


# An engine-axes matrix as it acts on our (x-mirrored) meshes.
static func to_mesh(m: Basis) -> Basis:
	return S * m * S


# The face push (0x47336b..0x47346e), integer-exact: a face whose first vertex
# is (x0, z0) in raw model units moves (dx, dz) =
# ((sin a * push) >> 16, (cos a * push) >> 16), a = (atan(x0, -z0) & 0x7ff) - off
# — outward through that vertex, turned by MINUS off.
static func face_push(x0: int, z0: int, push: int, off: int) -> Vector2i:
	var a: int = ((int(EP.atan_engine(x0, -z0)) & 0x7ff) - off) & 0x7ff
	return Vector2i((int(EP.sin16(a)) * push) >> 16, (int(EP.cos16(a)) * push) >> 16)
