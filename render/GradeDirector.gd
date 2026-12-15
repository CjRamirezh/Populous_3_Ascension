extends RefCounted
#
# THE GRADE DIRECTOR (OURS; research_cinematic_spells.md 5.3). ONE owner for
# everything that changes the whole frame's exposure and grade, so two spells
# can never fight over `Environment.adjustment_*` (the Hurricane used to save and
# restore them itself) or stack two white rectangles.
#
# Effects REQUEST, every drawn frame they want the result (a request lives for
# the frame it was refreshed in, then expires - an effect that is freed or held
# simply stops asking, and the world returns to its saved values):
#
#   grade(key, d_brightness, d_saturation, d_contrast, priority)
#       a held change of the whole look (the Hurricane's gloom). Several at
#       once blend as a WEIGHTED MEAN (weights = priority), never a sum, so two
#       storms do not darken the frame twice as hard.
#   flash(key, amount 0..1, priority)
#       a short exposure SPIKE: the replacement, in the Ascension look
#       (Settings.spell_flash = "exposure"), for the white / blue full-screen
#       ColorRect that Lightning, Meteor and Sacrifice used to lay over the 3D
#       view. Several at once take the MAX (the arbiter), not the sum.
#
# The result is written ONCE per frame, in `tick`, to Environment.adjustment_*
# (they run inside the tonemap pass that is already there: no extra pass, no
# blended layer) and a brief lift of glow_intensity so the spike's hot core
# blooms. Photosensitivity: strong flashes are limited to FLASH_RATE_MAX a second
# (a fourth in one second is cut to a third of its strength), and
# `camera_impulse = reduced` softens every spike to REDUCED_K.
#
# PHASE B (Settings.spell_peak): the same arbiter carries the Meteor's and the
# Sacrifice's PEAK BEAT. `peak` says the key is on; the effects then (a) ask for a
# held darkening before the strike (a darken-then-light beat: the dark is what the
# flash lands against) and (b) call request_hold for HOLD_FRAMES drawn frames on
# the peak frame: a desaturated, high-contrast grade with the core pushed toward
# white, while the EFFECT's own clock stands still. The simulation, the input and
# the audio never pause (the doc rejects a sim hit-stop for an RTS), and a held
# game does not consume hold frames.
#
# Tier B of the doc (one tinted / vignetted full-screen quad) is not built: the
# exposure spike needs neither, and nothing here adds a layer.

const FLASH_BRIGHT := 0.55         # brightness added at flash amount 1.0
const FLASH_CONTRAST := 0.14       # contrast added at flash amount 1.0
const FLASH_GLOW := 0.6            # glow_intensity added at flash amount 1.0
const FLASH_RATE_MAX := 3          # strong flashes (> STRONG) a second
const STRONG := 0.5
const REDUCED_K := 0.6
const HOLD_FRAMES := 3             # drawn frames the peak frame is held (2-3, per the doc)
const HOLD_SAT := -0.5             # the held frame's saturation change (was -0.85: grey)...
const HOLD_CONTRAST := 0.10        # ...contrast change (was 0.30: the world crushed to black)...
const HOLD_FLASH := 0.40           # ...and the core's push toward white (< STRONG: not a counted flash)

# Main's director; static helpers no-op without one.
static var shared = null

var env: Environment = null
var exposure_flash := false        # Settings.spell_flash == "exposure"
var reduced := false               # camera_impulse == "reduced"
var peak := false                  # Settings.spell_peak == "on"
var holds := 0                     # hold frames requested (tests, the harness log)

var _grades := {}                  # key -> {db, ds, dc, pri, frame}
var _flashes := {}                 # key -> {amount, pri, frame}
var _saved := {}                   # the environment's own values while we own them
var _owning := false
var _edges: Array = []             # wall times (s) of strong-flash rising edges
var _was_strong := {}              # key -> bool
var _clock := 0.0
var last := {"b": 1.0, "s": 1.0, "c": 1.0, "flash": 0.0}   # what the last tick wrote (tests, debug)


func set_environment(e: Environment) -> void:
	# A rebuilt Environment carries its own base values; whatever we saved
	# belonged to the old one.
	env = e
	_saved.clear()
	_owning = false


# --- requests ----------------------------------------------------------------------

func grade(key, db: float, ds: float, dc: float, priority := 1.0) -> void:
	_grades[key] = {"db": db, "ds": ds, "dc": dc, "pri": maxf(priority, 0.01),
		"frame": Engine.get_process_frames()}


func flash(key, amount: float, priority := 1.0) -> void:
	if amount <= 0.0:
		return
	var strong := amount > STRONG
	if strong and not bool(_was_strong.get(key, false)):
		# a rising edge: count it against the rate cap
		_edges = _edges.filter(func(t): return _clock - float(t) < 1.0)
		if _edges.size() >= FLASH_RATE_MAX:
			amount *= 0.33
		else:
			_edges.append(_clock)
	_was_strong[key] = strong and amount > STRONG
	_flashes[key] = {"amount": amount, "pri": priority, "frame": Engine.get_process_frames()}


# One held frame of the peak beat; the effect calls it once per drawn frame for
# HOLD_FRAMES frames and does not advance its own clock meanwhile.
func hold(key, strength := 1.0) -> void:
	var k := strength * (REDUCED_K if reduced else 1.0)
	holds += 1
	grade(key, 0.04 * k, HOLD_SAT * k, HOLD_CONTRAST * k, 8.0)
	flash(key, HOLD_FLASH * k, 4.0)


func live_requests() -> int:
	return _grades.size() + _flashes.size()


# --- the one resolve ---------------------------------------------------------------

# The blended result of the current requests, as {b, s, c, flash}. Pure of the
# environment, so a test can pin the arbiter.
func resolve() -> Dictionary:
	var sum_w := 0.0
	var b := 0.0
	var s := 0.0
	var c := 0.0
	for k in _grades:
		var g: Dictionary = _grades[k]
		var w: float = g["pri"]
		sum_w += w
		b += float(g["db"]) * w
		s += float(g["ds"]) * w
		c += float(g["dc"]) * w
	var norm := maxf(1.0, sum_w)
	b /= norm
	s /= norm
	c /= norm
	var f := 0.0
	for k in _flashes:
		f = maxf(f, float((_flashes[k] as Dictionary)["amount"]))
	if reduced:
		f *= REDUCED_K
	return {"b": 1.0 + b + f * FLASH_BRIGHT, "s": 1.0 + s, "c": 1.0 + c + f * FLASH_CONTRAST,
		"flash": f}


# Once per drawn frame, AFTER the effects have refreshed their requests.
func tick(dt: float) -> void:
	_clock += dt
	var frame := Engine.get_process_frames()
	for k in _grades.keys():
		if int((_grades[k] as Dictionary)["frame"]) < frame:
			_grades.erase(k)
	for k in _flashes.keys():
		if int((_flashes[k] as Dictionary)["frame"]) < frame:
			_flashes.erase(k)
			_was_strong.erase(k)
	if env == null:
		return
	if _grades.is_empty() and _flashes.is_empty():
		if _owning:
			_restore()
		return
	if not _owning:
		_saved = {"on": env.adjustment_enabled, "b": env.adjustment_brightness,
			"s": env.adjustment_saturation, "c": env.adjustment_contrast,
			"glow": env.glow_intensity, "exp": env.tonemap_exposure}
		_owning = true
	var r := resolve()
	last = r
	env.adjustment_enabled = true
	# DIMMING goes through the tonemapper's exposure, not adjustment_brightness:
	# the adjustment runs AFTER the tonemap clip, so dimming a frame with HDR
	# cores in it (a fire, an ember vein, the rock's head) shifted their hue
	# (orange cores went green-cyan, measured under the Firestorm's pall);
	# exposure scales the HDR value before the clip and keeps the hue. Brightening
	# (the flash spike) stays on the adjustment, as tuned in phase A.
	var rb := float(r["b"])
	if rb < 1.0:
		env.tonemap_exposure = float(_saved["exp"]) * rb
		env.adjustment_brightness = 1.0
	else:
		env.tonemap_exposure = float(_saved["exp"])
		env.adjustment_brightness = rb
	env.adjustment_saturation = float(r["s"])
	env.adjustment_contrast = float(r["c"])
	if env.glow_enabled:
		env.glow_intensity = float(_saved["glow"]) + FLASH_GLOW * float(r["flash"])


func _restore() -> void:
	_owning = false
	if env == null or _saved.is_empty():
		return
	env.adjustment_enabled = bool(_saved["on"])
	env.adjustment_brightness = float(_saved["b"])
	env.adjustment_saturation = float(_saved["s"])
	env.adjustment_contrast = float(_saved["c"])
	env.glow_intensity = float(_saved["glow"])
	env.tonemap_exposure = float(_saved["exp"])
	last = {"b": 1.0, "s": 1.0, "c": 1.0, "flash": 0.0}


func owning() -> bool:
	return _owning


# --- static call-site helpers --------------------------------------------------------

# True while the exposure spike replaces the screen rectangle.
static func uses_exposure() -> bool:
	return shared != null and shared.exposure_flash


# True while the peak beat (darken-then-light, the visual hold) is on.
static func peak_on() -> bool:
	return shared != null and shared.peak


static func request_hold(key, strength := 1.0) -> void:
	if shared != null and shared.peak:
		shared.hold(key, strength)


static func request_flash(key, amount: float, priority := 1.0) -> void:
	if shared != null:
		shared.flash(key, amount, priority)


static func request_grade(key, db: float, ds: float, dc: float, priority := 1.0) -> void:
	if shared != null:
		shared.grade(key, db, ds, dc, priority)
