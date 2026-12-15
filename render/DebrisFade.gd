extends Node3D
#
# A LANDED ASCENSION DEBRIS CHUNK settling and fading out (OURS; render only;
# render/BuildingDebris.gd hand_off_chunk, Settings.debris_style "chunks").
# Never saved: its script is not one SaveGame rebuilds, and the sim's piece is
# freed at exactly the turn it always was. Stepped once per GAME TURN by Main
# (`turn_fade`), so a harness shot at a fixed tick sees a fixed fade. It holds
# for HOLD turns, then over FADE turns sinks SINK wu into the ground, shrinks a
# little and turns transparent; in water it goes at once and faster.

const HOLD := 6            # half a second at rest
const FADE := 18           # then a second and a half to nothing
const SINK := 0.06
var age := 0
var hold := HOLD
var fade := FADE
var _mi: MeshInstance3D = null
var _rest := Transform3D.IDENTITY


func setup(mesh: Mesh, xf: Transform3D, splash: bool) -> void:
	_mi = MeshInstance3D.new()
	_mi.mesh = mesh
	_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_mi)
	_rest = xf
	transform = xf
	if splash:
		hold = 0
		fade = 8


# One game turn; false once it has gone.
func turn_fade() -> bool:
	age += 1
	var t := clampf(float(age - hold) / float(fade), 0.0, 1.0)
	var e := t * t * (3.0 - 2.0 * t)
	transform = Transform3D(_rest.basis.scaled(Vector3.ONE * (1.0 - 0.35 * e)),
		_rest.origin - Vector3(0.0, SINK * e, 0.0))
	_mi.transparency = e
	return age < hold + fade
