extends RefCounted
#
# THE SCAR FIELD (OURS, Ascension look key `ground_scars`;
# docs/ascension/research_cinematic_spells.md 5.4). Persistent aftermath for the
# big spells without a single Decal (the doc measured a 12 s shader stall on the
# first one) and without a private scorch mesh per effect: ONE world-space
# 128x128 RGBA8 texture, a texel per grid cell, read by the terrain's ground
# pass (render/ground_fx.gdshaderinc, ground_scar, under TERRAIN_SCARS) exactly
# as `wear_tex` / `disturb_tex` are.
#
#   R  char / soot     darkens the ground toward black-brown; fades over ~2 min
#   G  wet             darker, a little richer; ~1 min (Thunderstorm re-stamps it)
#   B  ember heat      HDR glowing veins inside the char; cools in ~10 s
#   A  frost           pale blue-white rime (the Blizzard, OURS); melts in ~10 s
#
# Effects call the STATIC helpers (`stamp`, `stamp_star`, `wet`), which no-op
# while the key is off (no shared field), so a call site needs no check and the
# Faithful look pays nothing: with the key off the shader does not contain the
# code either (TerrainMaterial.defines_for -> TERRAIN_SCARS).
#
# RENDER ONLY. Nothing in sim/ reads the field, nothing writes to it but effect
# nodes, it is never saved (a loaded game starts unscarred) and it never touches
# a gameplay value: the sim's own burn / scorch bytes are a different thing and
# are drawn by their own systems. Positions are GAME-frame grid cells, like the
# VFX light field's. Ages on the GAME clock (Main._vfx_frame's game_dt), so a
# held game freezes it and a same-tick screenshot is reproducible.
#
# Cost: a stamp is a few dozen byte writes; the decay pass runs 4x a second over
# the LIVE texels only (a list kept beside the field); the texture uploads only
# when something changed. An idle field costs nothing per frame.

const SIZE := 128
const PASS_S := 0.25            # seconds between decay passes (game clock)
const EMBER_STEP := 6           # per pass: 255 -> 0 in ~10.6 s
const CHAR_STEP := 1            # per CHAR_EVERY passes: ~2 min
const CHAR_EVERY := 2
const WET_STEP := 1             # per pass: ~64 s
const FROST_STEP := 6           # per pass: 255 -> 0 in ~10.6 s (the melt after a Blizzard)

# Main's field while the key is on; null otherwise (every static no-ops).
static var shared = null

var enabled := false
var tex: ImageTexture
var counters := {"stamps": 0, "uploads": 0, "passes": 0}
var _px := PackedByteArray()    # RGBA8, y * SIZE + x
var _live := PackedInt32Array() # texel indices with any of R, G, B, A non-zero
var frost_hold := {}            # texel index -> true: frost under a live Blizzard, not melting
var _img: Image
var _acc := 0.0
var _pass := 0
var _dirty := false


func _init() -> void:
	_px.resize(SIZE * SIZE * 4)
	_img = Image.create_from_data(SIZE, SIZE, false, Image.FORMAT_RGBA8, _px)
	tex = ImageTexture.create_from_image(_img)


func set_enabled(on: bool) -> void:
	enabled = on


# Wipe the field (a new level).
func clear() -> void:
	_px.fill(0)
	_live = PackedInt32Array()
	frost_hold.clear()
	_dirty = true


# --- stamping ---------------------------------------------------------------------

# Soft disc at grid point (gx, gy) (fractional cells, torus wrap): each channel
# amount 0..1 is blended in "screen" style (v += (255 - v) * a * w), so repeated
# stamps deepen a mark without ever overflowing, and its falloff is a smooth
# bell with a noise-free edge (the shader breaks the edge up).
func stamp_disc(gx: float, gy: float, radius: float, char_a: float, ember_a := 0.0,
		wet_a := 0.0) -> void:
	if not enabled or radius <= 0.0:
		return
	counters["stamps"] += 1
	var x0 := int(floorf(gx - radius))
	var x1 := int(ceilf(gx + radius))
	var y0 := int(floorf(gy - radius))
	var y1 := int(ceilf(gy + radius))
	var r2 := radius * radius
	for j in range(y0, y1 + 1):
		var dy := float(j) - gy
		for i in range(x0, x1 + 1):
			var dx := float(i) - gx
			var d2 := dx * dx + dy * dy
			if d2 >= r2:
				continue
			var t := 1.0 - d2 / r2
			var w := t * t * (3.0 - 2.0 * t)      # smooth bell
			_blend(posmod(i, SIZE), posmod(j, SIZE), w * char_a, w * wet_a, w * ember_a)
	_dirty = true


# A fulgurite: a small dark star (the strike's own arms, 6 lobes) with a hot
# centre. Lobes are a cosine of the polar angle, stamped into the same field.
func stamp_star(gx: float, gy: float, radius: float, char_a: float, ember_a: float,
		phase := 0.0, arms := 6.0) -> void:
	if not enabled or radius <= 0.0:
		return
	counters["stamps"] += 1
	var x0 := int(floorf(gx - radius))
	var x1 := int(ceilf(gx + radius))
	var y0 := int(floorf(gy - radius))
	var y1 := int(ceilf(gy + radius))
	for j in range(y0, y1 + 1):
		var dy := float(j) - gy
		for i in range(x0, x1 + 1):
			var dx := float(i) - gx
			var d := sqrt(dx * dx + dy * dy)
			if d >= radius:
				continue
			var lobe := 0.55 + 0.45 * cos(arms * atan2(dy, dx) + phase)
			var t := 1.0 - d / radius
			var w := t * t * (0.35 + 0.65 * lobe) * 1.3 + (0.7 if d < 0.7 else 0.0)
			w = clampf(w, 0.0, 1.0)
			_blend(posmod(i, SIZE), posmod(j, SIZE), w * char_a, 0.0, w * ember_a)
	_dirty = true


# An irregular PATCH (a landing's soot): a disc whose edge wanders (a few
# harmonics of the polar angle, phases from `sd`), with a per-cell speckle in
# its weight and two small satellite patches thrown off to the side. Where a
# plain disc stacked into one uniform blob under a whole Firestorm, patches
# overlap into a mottled mark with bare ground showing between them.
func stamp_blob(gx: float, gy: float, radius: float, char_a: float, ember_a := 0.0,
		sd := 0.0, wet_a := 0.0) -> void:
	if not enabled or radius <= 0.0:
		return
	counters["stamps"] += 1
	var p1 := sd * 2.399 + 0.7
	var p2 := sd * 1.731 + 2.1
	var p3 := sd * 3.113 + 4.4
	var reach := radius * 1.35
	var x0 := int(floorf(gx - reach))
	var x1 := int(ceilf(gx + reach))
	var y0 := int(floorf(gy - reach))
	var y1 := int(ceilf(gy + reach))
	for j in range(y0, y1 + 1):
		var dy := float(j) - gy
		for i in range(x0, x1 + 1):
			var dx := float(i) - gx
			var d := sqrt(dx * dx + dy * dy)
			var a := atan2(dy, dx)
			var rr := radius * (0.82 + 0.22 * sin(2.0 * a + p1) + 0.14 * sin(3.0 * a + p2)
					+ 0.09 * sin(5.0 * a + p3))
			if d >= rr:
				continue
			var t := 1.0 - d / rr
			var w := t * t * (3.0 - 2.0 * t)
			w *= 0.55 + 0.45 * _cell_hash(i, j, sd)
			_blend(posmod(i, SIZE), posmod(j, SIZE), w * char_a, w * wet_a, w * ember_a)
	# satellites
	for k in range(2):
		var ang := p1 * float(k + 1) * 1.9 + float(k) * 3.4
		var off := radius * (1.05 + 0.35 * float(k))
		stamp_disc(gx + cos(ang) * off, gy + sin(ang) * off, radius * (0.38 + 0.1 * float(k)),
			char_a * 0.8, ember_a * 0.6, wet_a)
	_dirty = true


static func _cell_hash(i: int, j: int, sd: float) -> float:
	var h := sin(float(i) * 127.1 + float(j) * 311.7 + sd * 74.7) * 43758.5453
	return h - floorf(h)


# A ring of scorched ground (the Sacrifice's flattened circle): a bell centred on
# `radius`, `width` cells wide either side.
func stamp_ring(gx: float, gy: float, radius: float, width: float, char_a: float,
		ember_a := 0.0) -> void:
	if not enabled or radius <= 0.0 or width <= 0.0:
		return
	counters["stamps"] += 1
	var out := radius + width
	var x0 := int(floorf(gx - out))
	var x1 := int(ceilf(gx + out))
	var y0 := int(floorf(gy - out))
	var y1 := int(ceilf(gy + out))
	for j in range(y0, y1 + 1):
		var dy := float(j) - gy
		for i in range(x0, x1 + 1):
			var dx := float(i) - gx
			var t := 1.0 - absf(sqrt(dx * dx + dy * dy) - radius) / width
			if t <= 0.0:
				continue
			var w := t * t * (3.0 - 2.0 * t)
			_blend(posmod(i, SIZE), posmod(j, SIZE), w * char_a, 0.0, w * ember_a)
	_dirty = true


func _blend(x: int, y: int, ch: float, we: float, em: float, fr := 0.0) -> void:
	var k := (y * SIZE + x) * 4
	var was_live := _px[k] != 0 or _px[k + 1] != 0 or _px[k + 2] != 0 or _px[k + 3] != 0
	if ch > 0.0:
		_px[k] = _screen(_px[k], ch)
	if we > 0.0:
		_px[k + 1] = _screen(_px[k + 1], we)
	if em > 0.0:
		_px[k + 2] = _screen(_px[k + 2], em)
	if fr > 0.0:
		_px[k + 3] = _screen(_px[k + 3], fr)
	if not was_live and (_px[k] != 0 or _px[k + 1] != 0 or _px[k + 2] != 0 or _px[k + 3] != 0):
		_live.append(y * SIZE + x)


static func _screen(v: int, a: float) -> int:
	return clampi(v + int(roundf(float(255 - v) * clampf(a, 0.0, 1.0))), 0, 255)


# --- time -------------------------------------------------------------------------

# One game-clock step (a drawn frame's game_dt): cool and fade the live texels
# every PASS_S, upload if anything moved.
func tick(dt: float) -> void:
	if not enabled:
		return
	_acc += dt
	while _acc >= PASS_S:
		_acc -= PASS_S
		_decay_pass()
	if _dirty:
		_img.set_data(SIZE, SIZE, false, Image.FORMAT_RGBA8, _px)
		tex.update(_img)
		counters["uploads"] += 1
		_dirty = false


func _decay_pass() -> void:
	_pass += 1
	counters["passes"] += 1
	if _live.is_empty():
		return
	var do_char := _pass % CHAR_EVERY == 0
	var keep := PackedInt32Array()
	for idx in _live:
		var k := idx * 4
		var c := int(_px[k])
		var w := int(_px[k + 1])
		var e := int(_px[k + 2])
		var f := int(_px[k + 3])
		if f > 0 and not frost_hold.has(idx):
			f = maxi(0, f - FROST_STEP)
		if do_char and c > 0:
			c = maxi(0, c - CHAR_STEP)
		if w > 0:
			w = maxi(0, w - WET_STEP)
		if e > 0:
			e = maxi(0, e - EMBER_STEP)
		_px[k] = c
		_px[k + 1] = w
		_px[k + 2] = e
		_px[k + 3] = f
		if c != 0 or w != 0 or e != 0 or f != 0:
			keep.append(idx)
	_live = keep
	_dirty = true


# --- inspection (tests, tools) --------------------------------------------------------

func live_count() -> int:
	return _live.size()


# The frost channel at grid cell (x, y), 0..255.
func frost_at(x: int, y: int) -> int:
	return int(_px[(posmod(y, SIZE) * SIZE + posmod(x, SIZE)) * 4 + 3])


# The three channels at grid cell (x, y), 0..255.
func at(x: int, y: int) -> Vector3i:
	var k := (posmod(y, SIZE) * SIZE + posmod(x, SIZE)) * 4
	return Vector3i(_px[k], _px[k + 1], _px[k + 2])


func total(channel: int) -> int:
	var s := 0
	for i in range(SIZE * SIZE):
		s += int(_px[i * 4 + channel])
	return s


# --- static call-site helpers (no-ops while the key is off) -------------------------

static func mark(gx: float, gy: float, radius: float, char_a: float, ember_a := 0.0,
		wet_a := 0.0) -> void:
	if shared != null:
		shared.stamp_disc(gx, gy, radius, char_a, ember_a, wet_a)


# A landing's irregular soot patch (see stamp_blob).
static func patch(gx: float, gy: float, radius: float, char_a: float, ember_a := 0.0,
		sd := 0.0) -> void:
	if shared != null:
		shared.stamp_blob(gx, gy, radius, char_a, ember_a, sd)


static func fulgurite(gx: float, gy: float, radius := 2.4, char_a := 1.0,
		ember_a := 0.9) -> void:
	if shared != null:
		shared.stamp_star(gx, gy, radius, char_a, ember_a, fposmod(gx * 1.7 + gy * 2.3, 6.28))


static func streaks(gx: float, gy: float, radius: float, char_a: float, arms := 11.0) -> void:
	if shared != null:
		shared.stamp_star(gx, gy, radius, char_a, 0.0, fposmod(gx * 0.9 + gy * 1.3, 6.28), arms)


static func ring(gx: float, gy: float, radius: float, width: float, char_a: float,
		ember_a := 0.0) -> void:
	if shared != null:
		shared.stamp_ring(gx, gy, radius, width, char_a, ember_a)


# FROST (the Blizzard, OURS): a soft disc of rime that deepens with each stamp
# and, while `hold` lists its texels, does not melt (the storm is still over
# it); once the storm goes the texels melt at FROST_STEP a pass.
func stamp_frost(gx: float, gy: float, radius: float, amount: float, hold := true) -> void:
	if not enabled or radius <= 0.0:
		return
	counters["stamps"] += 1
	var x0 := int(floorf(gx - radius))
	var x1 := int(ceilf(gx + radius))
	var y0 := int(floorf(gy - radius))
	var y1 := int(ceilf(gy + radius))
	var r2 := radius * radius
	for j in range(y0, y1 + 1):
		var dy := float(j) - gy
		for i in range(x0, x1 + 1):
			var dx := float(i) - gx
			var d2 := dx * dx + dy * dy
			if d2 >= r2:
				continue
			var t := 1.0 - d2 / r2
			var w := t * (2.0 - t)                 # a broad cap: frost reaches the rim
			var x := posmod(i, SIZE)
			var y := posmod(j, SIZE)
			_blend(x, y, 0.0, 0.0, 0.0, w * amount)
			if hold:
				frost_hold[y * SIZE + x] = true
	_dirty = true


static func frost(gx: float, gy: float, radius: float, amount: float, hold := true) -> void:
	if shared != null:
		shared.stamp_frost(gx, gy, radius, amount, hold)


# The storms are gone (or have moved on): every held frost texel melts again.
static func frost_release() -> void:
	if shared != null:
		shared.frost_hold.clear()


static func soak(gx: float, gy: float, radius: float, amount: float) -> void:
	if shared != null:
		shared.stamp_disc(gx, gy, radius, 0.0, 0.0, amount)
