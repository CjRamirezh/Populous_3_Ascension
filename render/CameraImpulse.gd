extends RefCounted
#
# THE CAMERA IMPULSE LAYER (OURS, Ascension look only; CLAUDE.md rule 5, key
# `camera_impulse` off | reduced | full; research_cinematic_spells.md 5.2).
#
# A render-only trauma shake for big impacts (Blast, Lightning, Meteor,
# Sacrifice, Shockwave, a Firestorm landing, an Earthquake or Volcano peak).
# The model is the GDC "juicing your cameras" one: effects add TRAUMA (0..1,
# distance- and cap-limited), trauma decays linearly, and the drawn offset is
# trauma squared times smooth noise (summed sines sampled at wall time, never
# randf), so a small kick is nearly nothing and a big one is violent.
#
# WHAT IT MAY TOUCH: only Camera3D.h_offset / v_offset - a translation of the
# DRAWN view in the camera's own plane, which no gameplay code reads. It never
# writes focus_cell, cam_bearing, the camera's transform or its projection (the
# decoded sim/CamShake.gd owns the first two and picking reads all of them).
# GlobeMesh.camera_ray also SUBTRACTS this offset (GlobeMesh.impulse_offset), so
# the pick ray and _pick_cell answer exactly as they would with no shake: a click
# lands where the un-shaken camera points, whatever the screen is doing.
#
# Roll and a FOV punch (the doc's optional extras) are NOT built: both would
# have to write the camera's transform or its size, which picking reads.
#
# `reduced` halves the amplitude. The screenshot harness pins the layer OFF
# unless `--impulse <mode>` is passed (CLAUDE.md: the harness owns every input).

const DECAY_PER_S := 1.2           # trauma lost per second
const AMP_FRAC := 0.045            # peak offset as a fraction of the camera's distance to its focus
const FALLOFF_CELLS := 14.0        # a kick at this distance from the focus is worth half
const HZ_A := 9.0                  # Hz of the main shake component
const HZ_B := 17.0

# Main's layer (null = off); the static helpers no-op without it.
static var shared = null

var mode := "off"                  # off | reduced | full
var trauma := 0.0
var offset := Vector2.ZERO         # the offset last written to the camera (world units)
var _t := 0.0
var _applied := false


static func effective_mode(setting: String, args: PackedStringArray) -> String:
	var i := args.find("--impulse")
	if i >= 0 and i + 1 < args.size() and args[i + 1] in ["off", "reduced", "full"]:
		return args[i + 1]
	if "--shot" in args:
		return "off"                # a harness pins the layer off unless asked
	return setting if setting in ["off", "reduced", "full"] else "off"


static func amplitude_scale(m: String) -> float:
	match m:
		"full":
			return 1.0
		"reduced":
			return 0.5
	return 0.0


# Add trauma from an impact at grid (gx, gy), `focus` the camera's focus cell.
# `cap` limits how high THIS kick can push the total (a Firestorm's twenty small
# landings must not sum to an earthquake).
func kick(strength: float, gx: float, gy: float, focus: Vector2, cap := 1.0) -> void:
	if mode == "off" or strength <= 0.0:
		return
	var dx := wrap_d(gx - focus.x)
	var dy := wrap_d(gy - focus.y)
	var d := sqrt(dx * dx + dy * dy)
	var fall := 1.0 / (1.0 + (d / FALLOFF_CELLS) * (d / FALLOFF_CELLS))
	var add := strength * fall * (0.5 if mode == "reduced" else 1.0)
	trauma = minf(trauma + add, maxf(minf(cap, 1.0), trauma))
	print("IMPULSE_KICK strength=%.2f dist=%.1f -> trauma=%.2f mode=%s" % [strength, d, trauma, mode])


static func wrap_d(d: float) -> float:
	return d - 128.0 * floorf(d / 128.0 + 0.5)


# The unit-ish noise at time t: two incommensurate sine pairs per axis.
static func noise(t: float) -> Vector2:
	return Vector2(
		0.62 * sin(t * HZ_A * TAU + 0.4) + 0.38 * sin(t * HZ_B * TAU + 2.1),
		0.58 * sin(t * (HZ_A + 4.0) * TAU + 1.3) + 0.42 * sin(t * (HZ_B - 5.0) * TAU + 4.2))


# The offset (world units) the current trauma draws at wall time t and camera
# distance `dist`. Pure, so a test can pin it.
func offset_at(t: float, dist: float) -> Vector2:
	var k := trauma * trauma * AMP_FRAC * dist
	return noise(t) * k


# One drawn frame (wall dt). Writes h_offset/v_offset and the pick-ray subtrahend.
func tick(dt: float, camera: Camera3D, focus_world: Vector3) -> void:
	_t += dt
	if mode == "off":
		trauma = 0.0
	else:
		trauma = maxf(0.0, trauma - DECAY_PER_S * dt)
	if trauma <= 0.0:
		if _applied:
			_apply(camera, Vector2.ZERO)
		return
	var dist := 30.0
	if camera != null and camera.is_inside_tree():
		dist = camera.global_position.distance_to(focus_world)
	_apply(camera, offset_at(_t, dist))


func _apply(camera: Camera3D, o: Vector2) -> void:
	offset = o
	_applied = o != Vector2.ZERO
	if camera != null:
		camera.h_offset = o.x
		camera.v_offset = o.y
	GlobeMeshRef.impulse_offset = o


const GlobeMeshRef = preload("res://render/GlobeMesh.gd")


# --- static call-site helper (no-op while the layer is off) -------------------------

static func kick_at(strength: float, gx: float, gy: float, cap := 1.0) -> void:
	if shared != null:
		shared.kick(strength, gx, gy, shared.focus, cap)


var focus := Vector2.ZERO          # kept current by Main every frame
