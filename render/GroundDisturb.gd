extends RefCounted
# DISTURBED EARTH (OURS, Ascension look key `disturbed_earth`). Render-only: a
# 128x128 age field, 255 on a grid point whose altitude just changed and
# settling linearly to 0, so a raise, a lower, a quake scar or the opening
# flatten shows as fresh turned soil that grows back over SETTLE_TURNS turns
# (~42 s at the engine's 12 turns/s). The marks come from the world's own
# changed-cell list, the one the mesh and relief already follow
# (Main._drain_terrain_changes), so every altitude writer in the game feeds it
# and the load-time build (drained before the first frame) does not.
# terrain.gdshader reads it as `disturb_tex` (render/ground_fx.gdshaderinc
# ground_disturb); the ground clutter reads it too and keeps off fresh earth
# (render/ground_scatter.gdshader). Nothing in sim/ reads it; it is not saved.
# The field is the upload buffer itself (one byte a point). A settle pass
# touches only the LIVE points (a list kept beside the field), so a quiet map
# costs nothing per turn.

const SIZE := 128
const DECAY_EVERY := 2          # turns between settle passes
const STEP := 1                 # per pass, of 255
const SETTLE_TURNS := 255 * DECAY_EVERY / STEP

var _w := PackedByteArray()
var _live := PackedInt32Array()   # indices with _w != 0
var _img: Image
var tex: ImageTexture
var _turn := 0
var _dirty := false


func _init() -> void:
	_w.resize(SIZE * SIZE)
	_img = Image.create_from_data(SIZE, SIZE, false, Image.FORMAT_R8, _w)
	tex = ImageTexture.create_from_image(_img)


# Grid points (y * SIZE + x) whose altitude changed this frame: fresh earth.
func mark_cells(cells: PackedInt32Array) -> void:
	for i in cells:
		if i < 0 or i >= _w.size():
			continue
		if _w[i] == 0:
			_live.append(i)
		_w[i] = 255
		_dirty = true


# The same, marked lightly: raise a point to at least `v` (of 255) and leave a
# fresher mark alone. For ground a gentle effect moved (the rite's own flatten,
# Main._drain_terrain_changes): it shows faintly and settles in v * DECAY_EVERY
# turns.
func mark_cells_soft(cells: PackedInt32Array, v: int) -> void:
	v = clampi(v, 1, 255)
	for i in cells:
		if i < 0 or i >= _w.size() or _w[i] >= v:
			continue
		if _w[i] == 0:
			_live.append(i)
		_w[i] = v
		_dirty = true


# One game turn: settle every live point, upload if anything moved.
func turn() -> void:
	_turn += 1
	if _turn % DECAY_EVERY == 0 and not _live.is_empty():
		var keep := PackedInt32Array()
		for i in _live:
			var v := int(_w[i]) - STEP
			if v > 0:
				_w[i] = v
				keep.append(i)
			else:
				_w[i] = 0
		_live = keep
		_dirty = true
	if _dirty:
		_img.set_data(SIZE, SIZE, false, Image.FORMAT_R8, _w)
		tex.update(_img)
		_dirty = false


func live_count() -> int:
	return _live.size()


func value_at(x: int, y: int) -> int:
	return int(_w[posmod(y, SIZE) * SIZE + posmod(x, SIZE)])
