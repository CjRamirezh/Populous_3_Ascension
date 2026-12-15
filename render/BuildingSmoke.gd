extends Node3D
#
# CHIMNEY SMOKE — the plume an OCCUPIED hut puts out.
#
# Self-contained: hand it a building node, the model it was drawn as, its
# building subtype and its file angle, then tell it how many people are inside.
# It parents itself to the building node, so it inherits that node's position,
# rotation and (on the flat world) its curvature drop for free.
#
#   var smoke = BuildingSmoke.new()
#   if smoke.setup(node, "obj145", type, angle, effect_sprites):
#       smoke.set_occupants(n)          # 0 = no smoke; call again when it moves
#
# Everything below is decoded from D3DPopTB.exe and the shipped data files;
# `tools/convert_smoke.py` writes the tables into gamedata/smoke/smoke.json and
# `docs/formats/building-smoke.md` is the write-up. Nothing here is fitted to
# footage (CLAUDE.md rule 7).
#
# --- THE TRIGGER IS OCCUPANCY, NOT EXISTENCE (FUN_0040c4e0 @0x40c4e0) --------
#
#   0x40c4ef  cmp [thing+0x2f], [0x89c6f0]     owner == the LOCAL tribe
#   0x40c50a  test [0x5a7228 + 0x4c*sub + 0x49], 0x10      the chimney bit
#   0x40c51b  ebx = [0x5a7228 + 0x4c*sub + 0x20]           capacity
#   0x40c521  esi = (signed) [thing+0xA6]                  occupants
#   0x40c599  occupants == 0            -> no smoke at all
#   0x40c5a1  capacity > occupants      -> effect subtype 0x4b
#             else (hut is FULL)        -> effect subtype 0x4a
#
# and the same test runs against the LIVE effect every pass (0x40c556), so a
# plume whose hut has emptied or filled is destroyed and replaced. It is called
# from the building's own per-turn function on a 32-turn phase (0x40359a,
# gated `test [esi+0x2e], 0x1f`) and immediately whenever someone enters or
# leaves (0x407463, 0x40765f — both right after comparing a headcount against
# the same capacity byte; `dec byte [edi+0xa6]` at 0x407511 is the leaver).
#
# The owner gate is real and slightly surprising: `0x89c6f0` is the tribe the
# LOCAL player controls (the same byte gates "my building made a sound" at
# 0x40b244), so in the original an enemy hut never smokes. `local_tribe`
# below reproduces that; set `owner` to -1 to opt out.
#
# --- THE TWO SMOKES (create 0x50c150, per-turn 0x50c260) ---------------------
#
# Both are type-7 effect things on anim 0x28 — `0x5a6af8 + 11*40` reads
# `01 10 00 04 01 00 00 0f 01 04 00`, so 16 frames and tint 0x0f, which
# `EffectSprites.normalise_tint` folds to the plain AL0 base like Blast's.
#
#   0x4a  FULL hut.     sprite base 0x531 = 1329, `word[+0x6c] = 0xffff` —
#         never expires. The art (1329..1344) is a boiling COLUMN whose mean
#         alpha holds flat at 22-24 across all sixteen frames: a seamless loop.
#         Its per-turn handler also drops an extra 0x4b puff at its own
#         position on 1 turn in 8 with p = 2/32.
#   0x4b  PARTLY occupied. base 0x569 = 1385, `word[+0x6c] = 0x10` — 16 turns,
#         one per frame. The art (1385..1400) is ONE puff that grows and
#         drifts up out of the frame: mean alpha 2.8 -> 18.1 -> 0.4. When it
#         expires it sets its own dormant flag (`+0x35 |= 0x10`, 0x50c360)
#         instead of dying, and each turn while dormant it re-rolls a 3-in-16
#         chance to restart at frame 0 (0x50c32e).
#
# Both runs are exactly sixteen 32x64 sprites, and the art agrees without being
# asked to: 1328 is 60x40 and 1401 is 12x34, so each run is bounded on both
# sides by differently sized frames.
#
# --- WHERE IT COMES OUT -----------------------------------------------------
#
# Three tables compose (0x404540 does it): the model's OBJS record picks a
# SHAPES.DAT record per orientation, the building table's +0x33 picks one of
# that record's attach triples (0 / 1 / 2 for the small / medium / large hut,
# 0 for the drum tower), and data/smoke.txt adds a per-model correction on top
# — the file is only for non-blue buildings because the attach point is
# authored on each family's BLUE model and all four tribes share it.
#
# convert_smoke.py bakes the first two into `attach_cells`, in cells relative
# to the model's own footprint centre, which is what our renderer centres a
# model on. The check that makes it a decode rather than a plausible reading:
# scaled the way the engine draws models, each chimney model's own topmost
# vertex lands within 0.03 cells of it (obj145, obj117 and obj141 all agree in
# both axes), and the three hut SIZES — one SHAPES record, three triples —
# come out in their models' own height order where the cross-pairings scatter.
#
# We apply the ORIENTATION-0 attach point in the building node's LOCAL frame
# rather than the per-orientation one in world axes. They are the same point:
# the four stored orientations are a 90-degree orbit of one another (solved
# about the box centre, exact to the ±1 the byte quantisation allows), so
# letting our own node rotation carry it is both equivalent and immune to this
# project's fitted ORIENT_ZERO_BEARING convention. Only smoke.txt's correction
# is genuinely per-orientation, and it is de-rotated back into the model frame.
#
# * The sprite's ANCHOR. The engine's display-list command carries a screen
#   x/y; bottom-centre is DECODED (building-smoke.md §6: class 1 -> opcode 1 ->
#   `x = px - w/2, y = py - h` at 0x468aec), and the art agrees:
#   the 0x4a column stands on the bottom edge of its 32x64 frame and the 0x4b
#   puff starts there and climbs out of the top, so the frame is a fixed
#   window and the rise lives in the texture — the same trick ANIBL uses for
#   flame.
#
# --- DEPARTURE ----------------------------------------------------------------
#
# * The RNG is the engine's own (`x = x*9377 + 0x24df; x = ror(x, 13)`,
#   0x50c286), but seeded per building instead of from the one global counter,
#   so plumes on different huts do not step together.

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const EffectSprites = preload("res://render/EffectSprites.gd")
const SpriteAnchor = preload("res://render/SpriteAnchor.gd")
const DrawClock = preload("res://sim/DrawClock.gd")
const AscSmoke = preload("res://render/vfx/AscSmoke.gd")
const ModelAnchors = preload("res://render/ModelAnchors.gd")

const DATA_PATH := "res://gamedata/smoke/smoke.json"
const CAMERA_PATH := "res://gamedata/camera.json"

# Effect subtypes, straight from the compare at 0x40c5a1.
const SUB_NONE := 0
const SUB_FULL := 0x4a
const SUB_PARTIAL := 0x4b

# One frame per game turn: the anim record's frame count (16) equals the
# effect's own lifetime in turns (16), the pattern EffectSprites already
# records for every effect whose create sets both. The turn clock is the
# engine's ~12 Hz one, shared with the sea and the reincarnation site.
# (Seconds per turn is GlobeMesh.game_turn_s(): 83 ms / (game speed + 1).)

# 0x50c32e: `al & 0xf <= 2`, every turn while dormant. (The full plume's own
# extra-puff roll — 0x50c2b8, `al & 0x1f <= 1` on one turn in eight — is
# decoded but not drawn here; see the header. It is deliberately NOT declared
# as a constant: an unread constant reads as a decode that shipped.)
const RESTART_ROLL := 16
const RESTART_HITS := 3

# Fallback only. The real value is derived from gamedata/camera.json below:
# wu/texel = slant_dist / (8 * zoom), the engine's 1:1 sprite blit — see
# Main.gd's SPRITE_WORLD_PER_TEXEL for the decode. Kept as a literal so a
# checkout with no converted camera still draws smoke at the right size.
const SPRITE_WORLD_PER_TEXEL_FALLBACK := 6500.0 / (8.0 * 40786.0)

# --- shared, loaded once -----------------------------------------------------
static var _data: Dictionary = {}
static var _tried := false
static var _texel := 0.0


static func data() -> Dictionary:
	if _tried:
		return _data
	_tried = true
	if FileAccess.file_exists(DATA_PATH):
		var parsed = JSON.parse_string(FileAccess.get_file_as_string(DATA_PATH))
		if typeof(parsed) == TYPE_DICTIONARY:
			_data = parsed
		else:
			push_warning("Malformed " + DATA_PATH)
	else:
		push_warning("Missing %s — run tools/convert_smoke.py" % DATA_PATH)
	return _data


static func world_per_texel() -> float:
	if _texel > 0.0:
		return _texel
	_texel = SPRITE_WORLD_PER_TEXEL_FALLBACK
	if FileAccess.file_exists(CAMERA_PATH):
		var cam = JSON.parse_string(FileAccess.get_file_as_string(CAMERA_PATH))
		if typeof(cam) == TYPE_DICTIONARY and cam.has("modes"):
			var m = cam["modes"][0][0]
			var zoom := float(m.get("zoom", 0.0))
			var d := float(m.get("slant_dist", 0.0))
			if zoom > 0.0 and d > 0.0:
				_texel = d / (8.0 * zoom)
	return _texel


# The building table's own fields, by subtype. Empty for anything the table
# does not cover, which callers must read as "no chimney".
static func building_row(subtype: int) -> Dictionary:
	var d := data()
	if not d.has("buildings"):
		return {}
	var rows: Array = d["buildings"]
	if subtype < 0 or subtype >= rows.size():
		return {}
	return rows[subtype]


# `test [table + 0x49], 0x10` at 0x40c50a. Huts 1/2/3 and the drum tower 4
# carry it; the temple and the three training huts do not, and the Vault's
# +0x49 is 0x80.
static func has_chimney(subtype: int) -> bool:
	var row := building_row(subtype)
	return bool(row.get("chimney", false))


static func capacity_of(subtype: int) -> int:
	return int(building_row(subtype).get("capacity", 0))


# The whole decision at 0x40c599..0x40c5aa, as a pure function so a test can
# pin it without a scene.
static func subtype_for(occupants: int, capacity: int) -> int:
	if occupants <= 0:
		return SUB_NONE
	return SUB_PARTIAL if capacity > occupants else SUB_FULL


# The engine's owner gate at 0x40c4ef. `local_tribe` is `[0x89c6f0]`.
static func draws_for_owner(owner: int, local_tribe: int) -> bool:
	return owner < 0 or owner == local_tribe


# smoke.txt's row for a model, or -1 for a blue building (which takes the
# switch's default arm at 0x4047b0 and so gets no correction at all).
static func smoke_row_for(model: String) -> int:
	var d := data()
	var map: Dictionary = d.get("model_to_row", {})
	return int(map.get(model, -1))


# THE LOOK (OURS, Settings.chimney_smoke): false draws the decoded sprite plume
# above, true the Ascension plume (render/vfx/AscSmoke.gd) - same trigger, same
# occupant count, same chimney point (or the Ascension model's own "smoke"
# anchor when it carries one). Main sets it every frame; a live plume swaps on
# its next drawn frame. The sim state here (subtype, life, dormancy, RNG) keeps
# running under either look, so flipping back resumes the faithful plume.
static var ascension := false

# --- instance ---------------------------------------------------------------
var _fx = null                    # EffectSprites
var _sprite: Sprite3D
var _sub := SUB_NONE
var _base := 0                    # sprite base for the current subtype
var _frames := 16
var _tint := 0
var _frame := 0
var _turn_t := 0.0
var _dormant := false             # 0x4b between puffs (+0x35 bit 0x10)
var _life := -1                   # turns remaining, -1 = never expires
var _rng := 1
var _occupants := 0
var _capacity := 0
var _model := ""
var _orient := 0
var _slot := 0
var _local := Vector3.ZERO        # chimney offset in the building's local frame
var _ready_ok := false
var _asc_mi: MeshInstance3D = null  # the Ascension plume, made on first use
var _asc_on := false              # which look this plume is drawing now
var _seed_f := 0.0


# Attach to a building. `angle` is the level file's raw orientation (2048 to a
# turn), the same number Main.gd hands _place_building_node.
func setup(building: Node3D, model: String, subtype: int, angle: int,
		fx = null) -> bool:
	if building == null or not has_chimney(subtype):
		return false
	var d := data()
	if d.is_empty() or not d.has("models"):
		return false
	var models: Dictionary = d["models"]
	if not models.has(model):
		return false
	_model = model
	_capacity = capacity_of(subtype)
	_slot = int(building_row(subtype).get("attach_slot", 0))
	# orient = angle >> 9, the engine's own `sar eax, 9` at 0x40c5d8.
	_orient = (angle >> 9) & 3
	var at = attach_local(model, _slot, angle)
	if at == null:
		# The table has no triple for this size; the engine would read zeros.
		return false
	_local = at

	_fx = fx
	if _fx == null:
		_fx = EffectSprites.new()
		if not _fx.load_bank():
			return false
	elif not _fx.loaded:
		return false

	var anim: Dictionary = d.get("anim", {})
	_frames = int(anim.get("frames", 16))
	_tint = EffectSprites.normalise_tint(int(anim.get("tint", 0)))
	# Deterministic per building, so two huts side by side do not puff in step.
	_rng = hash(model + str(building.get_instance_id())) & 0x7fffffff
	if _rng == 0:
		_rng = 1
	_seed_f = float(_rng % 1000) / 1000.0

	position = _local
	building.add_child(self)
	_ready_ok = true
	set_process(false)
	return true


# The whole of `FUN_00404540`'s point, in the building node's LOCAL frame and
# in cells: SHAPES attach `slot` (orientation 0, carried round by the node's own
# rotation — see the header) plus smoke.txt's correction for slots 0..2. Null
# when the slot is all zeros, which the chimney reads as "no point". The info
# popup (Main._building_popup_point) asks for the same point with the same slot
# — `typerec[+0x33]` again, at 0x50922a — and reads a zero HEIGHT as its cue to
# fall back to the building's front point instead.
static func attach_local(model: String, slot: int, angle: int) -> Variant:
	var d := data()
	if d.is_empty() or not d.has("models"):
		return null
	var models: Dictionary = d["models"]
	if not models.has(model):
		return null
	var per_orient: Array = models[model].get("attach_cells", [])
	if per_orient.is_empty() or per_orient[0] == null:
		return null
	var slots: Array = per_orient[0]
	if slot < 0 or slot >= slots.size() or slots[slot] == null:
		return null
	var a: Array = slots[slot]
	var at := Vector3(float(a[0]), float(a[1]), float(a[2]))
	# `if (slot < 3)` at 0x4045b4: only the first three take the correction.
	if slot < 3:
		at += smoke_offset(model, (angle >> 9) & 3)
	# The table is the ENGINE's model-local frame; ModelLoader mirrors the mesh
	# in x (docs/formats/models.md "Model orientation"), so the node-local
	# frame these points are consumed in has x negated. (Until 2026-10-20 mesh
	# and points were both in the un-mirrored frame and agreed with each other.)
	at.x = -at.x
	return at


# A model's door or front point (`which` = "door" / "front", decoded in
# tools/convert_smoke.py's door_point) in the node's LOCAL frame, orientation
# 0 like attach_local, on the ground (y 0). Null if the model has no record.
static func door_local(model: String, which := "door") -> Variant:
	var doors: Dictionary = data().get("doors", {})
	if not doors.has(model):
		return null
	var per_orient: Array = doors[model]
	if per_orient.is_empty() or per_orient[0] == null:
		return null
	var p: Array = per_orient[0].get(which, [])
	if p.size() < 2:
		return null
	return Vector3(-float(p[0]), 0.0, float(p[1]))   # mirrored frame, see attach_local


# data/smoke.txt's correction for this model and orientation, in cells, rotated
# back into the model frame. Zero for every blue building by construction.
static func smoke_offset(model: String, orient: int) -> Vector3:
	var d := data()
	var row := smoke_row_for(model)
	if row < 0:
		return Vector3.ZERO
	var offsets: Array = d.get("offsets", [])
	if row >= offsets.size():
		return Vector3.ZERO
	var v: Array = offsets[row][orient]
	var shift := int(d.get("unit_shift", 2))
	var xz := float(int(d.get("units_per_cell_xz", 512)))
	var uy := float(int(d.get("units_per_cell_y", 256)))
	var scale := float(1 << shift)
	var u := float(v[0]) * scale / xz
	var w := float(v[2]) * scale / xz
	var h := float(v[1]) * scale / uy
	# The stored orientations are a 90-degree orbit (u, w) -> (w, -u) per step
	# (solved off SHAPES.DAT's own four records); undo it `orient` times to get
	# back into the model's frame, which is where our node rotation starts.
	for _i in range(orient):
		var t := u
		u = -w
		w = t
	return Vector3(u, h, w)


# The only call a caller has to keep making. Everything else follows.
# DELETE_SMOKE_STUFF (FUN_004f1ed0) took this plume's effect away. The hut
# makes a new one only when FUN_0040c4e0 next runs for it: its 32-turn check
# (`test [b+0x2e], 0x1f`, 0x40359a) or an entry / exit (0x407463, 0x40765f).
var deleted := false
var _del_occ := -1


# FUN_004f1ed0's arm for the chimney plume: only effect 0x4b (the partial
# hut's puff) is in its table (0x4f1fcc); a full hut's 0x4a is not touched.
func delete_effect() -> bool:
	if _sub != SUB_PARTIAL:
		return false
	_stop()
	_sub = SUB_NONE
	deleted = true
	_del_occ = _occupants
	return true


# `recheck`: this is the building's 32-turn FUN_0040c4e0 turn.
func set_occupants(n: int, recheck := true) -> void:
	if not _ready_ok:
		return
	if deleted:
		if maxi(0, n) == _del_occ and not recheck:
			return                       # no entry, exit or check since the delete
		deleted = false
	_occupants = maxi(0, n)
	var want := subtype_for(_occupants, _capacity)
	if want != _sub:
		_start(want)
	_apply_style()


# The Ascension plume's strength for the current headcount (0 = none drawn).
func ascension_density() -> float:
	return AscSmoke.chimney_density(_occupants, _capacity)


func is_ascension_drawn() -> bool:
	return _asc_on and _asc_mi != null and _asc_mi.visible


# Show whichever look `ascension` asks for; hide the other.
func _apply_style() -> void:
	_asc_on = ascension
	var dens := ascension_density() if _sub != SUB_NONE else 0.0
	if _asc_on and dens > 0.0:
		if _asc_mi == null:
			_asc_mi = AscSmoke.make_chimney(_seed_f)
			add_child(_asc_mi)
		# The Ascension building model's own chimney top, when it carries one
		# (ModelAnchors "smoke", node-local); else the decoded point this node
		# already stands on.
		var host := get_parent()
		var at = ModelAnchors.point(host, "smoke") if host != null else null
		_asc_mi.position = ((at as Vector3) - _local) if at != null else Vector3.ZERO
		_asc_mi.set_instance_shader_parameter(&"density", dens)
		_asc_mi.visible = true
	elif _asc_mi != null:
		_asc_mi.visible = false
	if _sprite != null:
		_sprite.visible = (not _asc_on) and _sub != SUB_NONE and not _dormant


func occupants() -> int:
	return _occupants


func subtype() -> int:
	return _sub


func _start(sub: int) -> void:
	_sub = sub
	if sub == SUB_NONE:
		_stop()
		return
	var d := data()
	var eff: Dictionary = d.get("effects", {}).get("0x%02x" % sub, {})
	_base = int(eff.get("sprite_base", 0))
	_life = int(eff.get("turns", -1))
	_frame = 0
	_turn_t = 0.0
	_dormant = false
	if _sprite == null:
		_sprite = _make_sprite()
		add_child(_sprite)
	_sprite.visible = true
	_apply_frame()
	set_process(true)


func _stop() -> void:
	set_process(false)
	if _sprite != null:
		_sprite.visible = false
	if _asc_mi != null:
		_asc_mi.visible = false


# One billboard, drawn exactly like every other effect sprite here: unlit,
# never a shadow caster, one art texel to one screen pixel.
func _make_sprite() -> Sprite3D:
	var s := Sprite3D.new()
	s.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	s.shaded = false
	s.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	s.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	s.pixel_size = world_per_texel()
	# Sprite3D centres its texture on the node; the art is anchored at the
	# BOTTOM of its frame (see the header) — _apply_frame sets the offset.
	s.centered = true
	return s


func _apply_frame() -> void:
	if _sprite == null or _fx == null:
		return
	var id := _base + (_frame % maxi(1, _frames))
	var tex: ImageTexture = _fx.texture_for_tint(id, _tint)
	if tex == null:
		_sprite.visible = false
		return
	_sprite.texture = tex
	_sprite.visible = not _dormant and not _asc_on
	# Bottom-centre anchoring, per frame, in SCREEN space as the engine's 2D
	# quad (render/SpriteAnchor.gd): the node stays on the point.
	_sprite.offset = SpriteAnchor.sprite3d_offset(id, tex.get_width(), tex.get_height())
	_sprite.position = Vector3.ZERO


# The engine's own generator, 0x50c286: multiply, add, rotate right 13.
func _roll() -> int:
	_rng = (_rng * 9377 + 0x24df) & 0xffffffff
	_rng = ((_rng >> 13) | (_rng << 19)) & 0xffffffff
	return _rng


# TWO CLOCKS (frame_clock.md §4): the plume's FRAMES step once per DRAWN frame
# (a kind-1, step-4 effect: `+0x37 += 4`, frame = `+0x37 >> 2`), its LIFE and
# dormancy count game TURNS. 16 frames cycle in 0.4 s at 40 fps, ~3.3 times
# over a 16-turn life - so the 0x4b puff LOOPS during its life (sprite 1385 is
# not in the one-shot list) rather than holding its last frame.
func _process(delta: float) -> void:
	if not _ready_ok or _sub == SUB_NONE:
		return
	if ascension != _asc_on:
		_apply_style()
	_turn_t += delta
	var turn_s := GlobeMesh.game_turn_s()
	while _turn_t >= turn_s:
		_turn_t -= turn_s
		_turn()
	if DrawClock.steps > 0 and not _dormant:
		draw_step()


# One stepper pass: the next frame, wrapping at the anim record's count.
func draw_step() -> void:
	_frame = (_frame + 1) % maxi(1, _frames)
	_apply_frame()


# One game TURN: the dormant re-roll, and the 0x4b lifetime.
func _turn() -> void:
	if _dormant:
		# 0x50c2f0: while dormant, roll to restart at frame 0.
		if (_roll() & (RESTART_ROLL - 1)) < RESTART_HITS:
			_dormant = false
			_frame = 0
			_life = int(data().get("effects", {})
				.get("0x%02x" % _sub, {}).get("turns", -1))
			_apply_frame()
		return
	# 0x4b: count the lifetime down, then go dormant rather than die. The full
	# plume (life 0xffff) never expires.
	if _life > 0:
		_life -= 1
		if _life == 0:
			_dormant = true
			if _sprite != null:
				_sprite.visible = false
