extends Control
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
#
# THE MODEL VIEWER (OURS): the Ascension page's "Viewer" tab (ui/PauseMenu.gd,
# ui/OptionsModel.gd). Nothing like it exists in the original; the Faithful
# edition never builds one.
#
# Every model with an Ascension replacement (render/AscensionCatalog.gd, the
# registry - one line per model) is listed by group. The selected one is shown
# twice, side by side:
#   LEFT   the ORIGINAL, exactly the mesh the Faithful game draws
#          (render/ModelLoader.gd: atlas, owner re-skin, morph keyframes);
#   RIGHT  the ASCENSION model (render/AscensionModels.gd), with the selected
#          tribe's recolour.
# Each view is its own SubViewport with its own world, camera and plain grey
# backdrop, over a one-cell grid. Both are framed by ONE camera transform from
# the bounds of BOTH meshes, in world units (1 cell = 1 wu, the frame both
# loaders build in), so a size difference on screen is a real one.
#
# ONE rotation value (`yaw`) turns both models: drag in either view, the
# Rotate slider, Left / Right. Pitch (drag up/down, the slider, Up / Down) and
# zoom (wheel, slider, + / -) are shared the same way; Space toggles the
# auto-spin, 1..4 pick the tribe, Page Up / Down the previous / next model.
#
# The materials are the game's own, COPIED per view with the curvature off
# (curve_k 0: the game's per-frame push puts the drop at the map's camera focus,
# which would sink a model standing at this world's origin) and the model haze
# off; the animated fire blocks run on the viewer's own clock from the same
# ANIBL table, so the game's shared materials are never written. Morph models
# (the Vault, the stone head, the totem) play their keyframes (the Clip picker).
#
# The VARIANT SWITCHER (a "Variant n of m" label and one toggle button per
# variant, under the Ascension model; [ / ] step it, wrapping) writes the family's look keys
# (AscensionCatalog.choice_for) through `look_changed`, which the pause menu
# hands to the Options model's set_look_value path - so it is persisted,
# flips with the look, and Main applies it to the map live.

const AscensionModels = preload("res://render/AscensionModels.gd")
const Catalog = preload("res://render/AscensionCatalog.gd")

signal look_changed(changes: Dictionary)

const FOV := 32.0
const PITCH_MIN := -0.15
const PITCH_MAX := 1.45
const ZOOM_MIN := 0.5
const ZOOM_MAX := 3.0
const SPIN_RATE := 0.6          # rad/s
const DRAG_RATE := 0.008        # rad per screen px
const KEY_YAW := deg_to_rad(15.0)
const KEY_PITCH := deg_to_rad(5.0)
const CYCLE_RATE := 0.5         # keyframes per second in the Cycle clip
const BG := Color(0.17, 0.18, 0.20)
const TEXT := Color(0.93, 0.86, 0.66)
const TRIBE_COLOURS := [Color(0.35, 0.55, 1.0), Color(1.0, 0.35, 0.3),
	Color(1.0, 0.9, 0.3), Color(0.4, 0.9, 0.4)]

var settings = null              # Main's Settings
var models = null                # Main's ModelLoader
var asc = null                   # Main's AscensionModels

var entry_id := ""
var tribe := 0
var yaw := 0.6
var pitch := 0.42
var zoom := 1.0
var spin := false
var clip := 0                    # 0 still, 1 cycle, 2+k keyframe k

# One per side: {svp, container, world_root, holder, mi, cam, label, pairs}.
var _views: Array = []
var _list: ItemList
var _list_ids: Array = []        # ItemList index -> entry id ("" = a group header)
var _tribe_buttons: Array = []
var _variant_label: Label        # "Variant 2 of 4", over the switcher
var _variant_flow: HFlowContainer  # the switcher: one button per variant
var _variant_buttons: Array = []
var _variant_sig := ""           # entry + variant list the buttons were built for
var _clip_pick: OptionButton
var _yaw_slider: HSlider
var _pitch_slider: HSlider
var _zoom_slider: HSlider
var _spin_box: Button
var _note: Label
var _dragging := false
var _anim_t := 0.0
var _cycle_t := 0.0
var _syncing := false            # widgets being set from code: ignore their signals
var _built := false
var _font_size := 14
var _h_clip := 0

static var last_entry := ""      # the viewer reopens on what was last shown


func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true


# Build the widgets and both views. Separate from _ready so the suite can build
# one off the tree.
func build(font_size := 14) -> void:
	if _built:
		return
	_built = true
	_font_size = font_size
	var th := Theme.new()
	th.default_font_size = font_size
	th.set_color("font_color", "Label", TEXT)
	th.set_color("font_color", "CheckBox", TEXT)
	th.set_color("font_color", "Button", TEXT)
	th.set_color("font_color", "ItemList", TEXT)
	theme = th
	var row := HBoxContainer.new()
	row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	row.add_theme_constant_override("separation", int(font_size * 0.8))
	add_child(row)
	_list = ItemList.new()
	_list.focus_mode = Control.FOCUS_NONE
	_list.custom_minimum_size = Vector2(font_size * 13, 0)
	_list.item_selected.connect(_on_list_selected)
	_list.add_theme_stylebox_override("panel", _box(Color(0, 0, 0, 0.35)))
	row.add_child(_list)
	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(col)
	var pair := HBoxContainer.new()
	pair.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pair.add_theme_constant_override("separation", int(font_size * 0.5))
	col.add_child(pair)
	for side in range(2):
		pair.add_child(_make_view(side))
	# The VARIANT SWITCHER sits under the Ascension model: a "Variant n of m"
	# label and one toggle button per variant of the entry (all from the
	# catalogue's per-entry list; none is named here).
	var sw := VBoxContainer.new()
	sw.add_theme_constant_override("separation", 1)
	_variant_label = _label("")
	_variant_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_variant_label.add_theme_color_override("font_color", TEXT.darkened(0.2))
	sw.add_child(_variant_label)
	_variant_flow = HFlowContainer.new()
	_variant_flow.alignment = FlowContainer.ALIGNMENT_CENTER
	_variant_flow.add_theme_constant_override("h_separation", 3)
	_variant_flow.add_theme_constant_override("v_separation", 2)
	sw.add_child(_variant_flow)
	col.add_child(sw)
	# row 1: tribe, variant, clip
	var r1 := HBoxContainer.new()
	col.add_child(r1)
	r1.add_child(_label("Tribe"))
	for t in range(4):
		var b := Button.new()
		b.text = Catalog.TRIBE_NAMES[t]
		b.toggle_mode = true
		b.focus_mode = Control.FOCUS_NONE
		b.add_theme_color_override("font_color", TRIBE_COLOURS[t])
		b.add_theme_color_override("font_pressed_color", Color.WHITE)
		b.pressed.connect(set_tribe.bind(t))
		r1.add_child(b)
		_tribe_buttons.append(b)
	r1.add_child(_label("  Clip"))
	_clip_pick = OptionButton.new()
	_clip_pick.focus_mode = Control.FOCUS_NONE
	_clip_pick.item_selected.connect(func(i): if not _syncing: set_clip(i))
	r1.add_child(_clip_pick)
	# row 2: rotate, pitch, zoom, spin
	var r2 := HBoxContainer.new()
	col.add_child(r2)
	# Auto-spin leads the row: it can never run off the right edge at a narrow
	# window, whatever the sliders and the font do.
	_spin_box = Button.new()
	_spin_box.toggle_mode = true
	_spin_box.text = "Auto-spin"
	_spin_box.focus_mode = Control.FOCUS_NONE
	_spin_box.add_theme_color_override("font_pressed_color", Color.WHITE)
	_spin_box.toggled.connect(func(on): if not _syncing: set_spin(on))
	r2.add_child(_spin_box)
	r2.add_child(_label(" Rotate"))
	_yaw_slider = _slider(0.0, 360.0, func(v): set_yaw(deg_to_rad(v)))
	_yaw_slider.size_flags_stretch_ratio = 2.0
	r2.add_child(_yaw_slider)
	r2.add_child(_label("Pitch"))
	_pitch_slider = _slider(rad_to_deg(PITCH_MIN), rad_to_deg(PITCH_MAX), func(v): set_pitch(deg_to_rad(v)))
	r2.add_child(_pitch_slider)
	r2.add_child(_label("Zoom"))
	_zoom_slider = _slider(ZOOM_MIN, ZOOM_MAX, func(v): set_zoom(v))
	_zoom_slider.step = 0.01
	r2.add_child(_zoom_slider)
	_note = _label("")
	_note.add_theme_color_override("font_color", TEXT.darkened(0.3))
	col.add_child(_note)
	_fill_list()
	_harness_args()
	if entry_id == "":
		entry_id = last_entry if Catalog.entry(last_entry).size() > 0 \
			else String(Catalog.ENTRIES[0]["id"])
	select(entry_id)
	if _h_clip > 0:
		set_clip(_h_clip)


func _box(c: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = c
	sb.set_content_margin_all(4)
	return sb


func _label(t: String) -> Label:
	var l := Label.new()
	l.text = t
	return l


func _slider(lo: float, hi: float, cb: Callable) -> HSlider:
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = 1.0
	s.focus_mode = Control.FOCUS_NONE
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	s.custom_minimum_size.x = 24.0         # shrinks with the window; never pushes Auto-spin out
	s.value_changed.connect(func(v): if not _syncing: cb.call(v))
	return s


func _make_view(side: int) -> Control:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var lab := _label("")
	lab.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(lab)
	var cont := SubViewportContainer.new()
	cont.stretch = true
	cont.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cont.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cont.mouse_filter = Control.MOUSE_FILTER_STOP
	cont.gui_input.connect(_on_view_input)
	box.add_child(cont)
	var svp := SubViewport.new()
	svp.own_world_3d = true
	svp.msaa_3d = Viewport.MSAA_4X
	svp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	svp.size = Vector2i(320, 240)
	cont.add_child(svp)
	var root := Node3D.new()
	svp.add_child(root)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = BG
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.6, 0.6, 0.6)
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var we := WorldEnvironment.new()
	we.environment = env
	root.add_child(we)
	# A key light for any surface that is not the engine's own unlit shading
	# (the game's model shaders light themselves from their sun uniform).
	var sun := DirectionalLight3D.new()
	sun.rotation = Vector3(-0.9, 0.7, 0.0)
	root.add_child(sun)
	root.add_child(_grid())
	var holder := Node3D.new()
	root.add_child(holder)
	var cam := Camera3D.new()
	cam.fov = FOV
	cam.near = 0.05
	cam.far = 400.0
	root.add_child(cam)
	cam.current = true
	_views.append({"svp": svp, "container": cont, "root": root, "holder": holder,
		"mi": null, "cam": cam, "label": lab, "pairs": [], "radius": 1.0, "centre": Vector3.ZERO})
	return box


# A faint one-cell grid on y = 0 (1 wu = 1 cell, the loaders' frame), the same
# under both models: a size reference that rotates with nothing.
func _grid() -> MeshInstance3D:
	var im := ImmediateMesh.new()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1, 1, 1, 0.13)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	im.surface_begin(Mesh.PRIMITIVE_LINES, mat)
	var n := 4
	for i in range(-n, n + 1):
		im.surface_add_vertex(Vector3(i, 0, -n))
		im.surface_add_vertex(Vector3(i, 0, n))
		im.surface_add_vertex(Vector3(-n, 0, i))
		im.surface_add_vertex(Vector3(n, 0, i))
	im.surface_end()
	var mi := MeshInstance3D.new()
	mi.mesh = im
	return mi


func _fill_list() -> void:
	_list.clear()
	_list_ids.clear()
	for g in Catalog.groups_present():
		var hi := _list.add_item(String(g).to_upper())
		_list.set_item_selectable(hi, false)
		_list.set_item_custom_fg_color(hi, TEXT.darkened(0.35))
		_list_ids.append("")
		for e in Catalog.entries_in(String(g)):
			_list.add_item("  " + String(e["label"]))
			_list_ids.append(String(e["id"]))


# --- the state: one value per control, every view follows it -----------------

func set_yaw(v: float) -> void:
	yaw = wrapf(v, 0.0, TAU)
	for vw in _views:
		(vw["holder"] as Node3D).rotation.y = yaw
	_sync_widgets()


func set_pitch(v: float) -> void:
	pitch = clampf(v, PITCH_MIN, PITCH_MAX)
	_place_cameras()
	_sync_widgets()


func set_zoom(v: float) -> void:
	zoom = clampf(v, ZOOM_MIN, ZOOM_MAX)
	_place_cameras()
	_sync_widgets()


func set_spin(on: bool) -> void:
	spin = on
	_sync_widgets()


func set_tribe(t: int) -> void:
	tribe = clampi(t, 0, 3)
	_rebuild_models()


func set_clip(i: int) -> void:
	clip = maxi(i, 0)
	_cycle_t = 0.0
	_apply_clip()
	_sync_widgets()


func select(id: String) -> void:
	if Catalog.entry(id).is_empty():
		return
	entry_id = id
	last_entry = id
	clip = 0
	_rebuild_models()


# The entry `dir` steps away in the list (Page Up / Down).
func step_entry(dir: int) -> void:
	var order: Array = []
	for g in Catalog.groups_present():
		for e in Catalog.entries_in(String(g)):
			order.append(String(e["id"]))
	var i := order.find(entry_id)
	select(String(order[posmod(i + dir, order.size())]))


# The Ascension variant the right view shows for the current tribe: what the
# game draws for it now, or the family's first variant when the look has the
# original selected.
func shown_variant() -> String:
	var e := Catalog.entry(entry_id)
	var fam := String(e.get("family", ""))
	var v := Catalog.tribe_variant(settings, fam, tribe)
	if v == "":
		var vs0: Array = Catalog.entry_variants(e)
		return String(vs0[0]) if not vs0.is_empty() else ""
	return Catalog.variant_for_entry(e, v)


# --- the meshes ------------------------------------------------------------

func original_mesh(e: Dictionary, t: int) -> Mesh:
	if models == null or e.is_empty():
		return null
	var id := Catalog.original_id(e, t)
	if not models.has_model(id):
		return null
	var ws: float = models.world_size(id)
	if String(e["kind"]) == "monument":
		return models.mesh_with_morphs(id, AscensionModels.MONUMENTS.get(id, []), ws)
	var owner := Catalog.original_owner(e, t)
	return models.mesh_for(id, ws, owner if models.owner_tinted(id) else 0)


func ascension_mesh(e: Dictionary, t: int, variant: String) -> Mesh:
	if asc == null or e.is_empty() or variant == "":
		return null
	var id := Catalog.original_id(e, t)
	match String(e["kind"]):
		"dwelling":
			if variant.begins_with("meshy") and AscensionModels.hut_meshy_any(id):
				var hm: ArrayMesh = asc.hut_meshy_mesh(id, variant)
				if hm != null:
					return hm
			return asc.mesh_for(id)
		"talon":
			return asc.talon_mesh(clampi(t, 0, 3), variant)
		"tree":
			return asc.mesh_for(id, variant)
		"monument":
			var orig: Mesh = original_mesh(e, t)
			var vv := AscensionModels.variant_for(id, variant)
			if AscensionModels.monument_glb(id, vv) == "":
				return null
			return asc.monument_mesh(id, orig, models.fire_materials() if models != null else [], vv)
		"meshy_building":
			if not variant.begins_with("meshy"):
				return null
			return asc.meshy_building_mesh(id, variant)
		"glb":
			var path := String((e.get("glbs", {}) as Dictionary).get(variant, ""))
			return asc.glb_node_mesh(path, id) if path != "" else null
	return null


func _rebuild_models() -> void:
	if not _built:
		return
	var e := Catalog.entry(entry_id)
	var v := shown_variant()
	var meshes := [original_mesh(e, tribe), ascension_mesh(e, tribe, v)]
	for side in range(2):
		var vw: Dictionary = _views[side]
		if vw["mi"] != null:
			(vw["mi"] as Node).free()
			vw["mi"] = null
		vw["pairs"] = []
		var m: Mesh = meshes[side]
		if m != null:
			var mi := MeshInstance3D.new()
			mi.mesh = m
			mi.extra_cull_margin = 4.0
			vw["pairs"] = _studio_materials(mi)
			(vw["holder"] as Node3D).add_child(mi)
			vw["mi"] = mi
	var id := Catalog.original_id(e, tribe) if not e.is_empty() else ""
	var fam := String(e.get("family", ""))
	var owned := Catalog.owned(e)
	(_views[0]["label"] as Label).text = "Faithful  (%s)" % id if meshes[0] != null \
		else "Faithful: not loaded"
	# "Ascension" alone when the entry has one design; its name when it has several.
	var several := Catalog.entry_variants(e).size() > 1
	var vname := Catalog.variant_name(fam, v)
	var asc_name := ("Ascension: %s" % vname) if several and vname != "Ascension" else "Ascension"
	(_views[1]["label"] as Label).text = asc_name if meshes[1] != null \
		else "Ascension: none for %s" % vname
	_frame(meshes)
	set_yaw(yaw)
	_fill_variants(fam, owned)
	_fill_clips()
	_apply_clip()
	var now := Catalog.tribe_variant(settings, fam, tribe)
	var who := "%s's" % Catalog.TRIBE_NAMES[tribe] if owned else "the"
	_note.text = ("In game, %s %s draw %s." % [who, String(Catalog.family(fam).get("label", "")).to_lower(),
		Catalog.variant_name(fam, now) if now != "" else "the original (Faithful look)"])
	for i in range(_list_ids.size()):
		if _list_ids[i] == entry_id:
			_list.select(i)
			_list.ensure_current_is_visible()
	_sync_widgets()


# Copy every surface's material for this view: curvature and haze off (see the
# header). Returns [[source, copy], ...] for the fire clock.
func _studio_materials(mi: MeshInstance3D) -> Array:
	var pairs: Array = []
	var m: Mesh = mi.mesh
	for si in range(m.get_surface_count()):
		var src := m.surface_get_material(si)
		if not (src is ShaderMaterial):
			continue
		var d: ShaderMaterial = (src as ShaderMaterial).duplicate()
		d.set_shader_parameter("curve_k", 0.0)
		d.set_shader_parameter("fade_enabled", false)
		mi.set_surface_override_material(si, d)
		pairs.append([src, d])
	return pairs


# Both views get ONE camera framing from the bounds of BOTH meshes (the turntable
# sweeps a model's corners round the y axis, so the horizontal reach is the
# corner radius), so their scale is the same.
func _frame(meshes: Array) -> void:
	var h := 0.2
	var reach := 0.2
	for m in meshes:
		if m == null:
			continue
		var b: AABB = (m as Mesh).get_aabb()
		h = maxf(h, b.end.y)
		for x in [b.position.x, b.end.x]:
			for z in [b.position.z, b.end.z]:
				reach = maxf(reach, Vector2(x, z).length())
	var centre := Vector3(0, h * 0.5, 0)
	var radius := Vector2(reach, h * 0.5).length()
	for vw in _views:
		vw["centre"] = centre
		vw["radius"] = radius
	_place_cameras()


func _place_cameras() -> void:
	for vw in _views:
		var r: float = vw["radius"]
		var c: Vector3 = vw["centre"]
		var dist := r / sin(deg_to_rad(FOV) * 0.5) * 0.95 / zoom
		var cam: Camera3D = vw["cam"]
		var pos := c + Vector3(0, sin(pitch), cos(pitch)) * dist
		# by hand: look_at() wants the node inside the tree
		cam.transform = Transform3D(Basis.looking_at(c - pos, Vector3.UP), pos)


func _fill_variants(fam: String, owned: bool) -> void:
	_syncing = true
	var vs: Array = Catalog.entry_variants(Catalog.entry(entry_id))
	var sig := entry_id + "|" + ",".join(PackedStringArray(vs.map(func(x): return String(x))))
	if sig != _variant_sig:
		_variant_sig = sig
		for b in _variant_buttons:
			(b as Node).free()
		_variant_buttons.clear()
		for i in range(vs.size()):
			var b := Button.new()
			b.text = Catalog.variant_name(fam, String(vs[i]))
			b.toggle_mode = true
			b.focus_mode = Control.FOCUS_NONE
			b.add_theme_color_override("font_pressed_color", Color.WHITE)
			b.add_theme_stylebox_override("pressed", _box(Color(0.55, 0.42, 0.12, 0.95)))
			b.add_theme_stylebox_override("hover_pressed", _box(Color(0.62, 0.48, 0.14, 0.95)))
			b.pressed.connect(_on_variant_picked.bind(i))
			_variant_flow.add_child(b)
			_variant_buttons.append(b)
	var cur := maxi(vs.find(shown_variant()), 0)
	for i in range(_variant_buttons.size()):
		(_variant_buttons[i] as Button).button_pressed = i == cur
	_variant_label.text = "Variant %d of %d   ( [ ] to switch )" % [cur + 1, vs.size()] if vs.size() > 1 \
		else "Variant 1 of 1"
	for t in range(_tribe_buttons.size()):
		(_tribe_buttons[t] as Button).button_pressed = t == tribe
		(_tribe_buttons[t] as Button).disabled = not owned
	_syncing = false


func _on_variant_picked(i: int) -> void:
	var vs: Array = Catalog.entry_variants(Catalog.entry(entry_id))
	if i < 0 or i >= vs.size():
		return
	# a click on the already-shown one just re-asserts its toggle state
	choose_variant(String(vs[i]))


# The variants of the shown entry, and which one is up (0-based).
func variant_list() -> Array:
	return Catalog.entry_variants(Catalog.entry(entry_id))


func variant_index() -> int:
	return maxi(variant_list().find(shown_variant()), 0)


# Step the switcher `dir` places, wrapping ([ and ]).
func cycle_variant(dir: int) -> void:
	var vs := variant_list()
	if vs.size() < 2:
		return
	choose_variant(String(vs[posmod(variant_index() + dir, vs.size())]))


# Make the current tribe draw `variant` in the game (and here). This writes the
# player's look keys through `look_changed` (as the old dropdown did): it is
# persisted, flips with the look, and Main applies it to the map live.
func choose_variant(variant: String) -> void:
	var fam := String(Catalog.entry(entry_id).get("family", ""))
	var ch := Catalog.choice_for(settings, fam, tribe, variant)
	if ch.is_empty():
		return
	look_changed.emit(ch)
	_rebuild_models()


# --- clips: a morph model's keyframes -------------------------------------------

func _shape_count() -> int:
	var n := 0
	for vw in _views:
		if vw["mi"] != null and (vw["mi"] as MeshInstance3D).mesh is ArrayMesh:
			n = maxi(n, ((vw["mi"] as MeshInstance3D).mesh as ArrayMesh).get_blend_shape_count())
	return n


func _fill_clips() -> void:
	_syncing = true
	_clip_pick.clear()
	_clip_pick.add_item("Still")
	var n := _shape_count()
	if n > 0:
		_clip_pick.add_item("Cycle")
		for k in range(n):
			_clip_pick.add_item("Keyframe %d" % (k + 1))
	clip = mini(clip, _clip_pick.item_count - 1)
	_clip_pick.select(clip)
	_clip_pick.disabled = n == 0
	_syncing = false


# The blend-shape weights of the clip at the cycle time: Still = the base,
# Keyframe k = that pose, Cycle = base -> 1 -> ... -> n -> base, linearly.
func clip_weights(n: int) -> Array:
	var w: Array = []
	w.resize(n)
	w.fill(0.0)
	if clip >= 2 and clip - 2 < n:
		w[clip - 2] = 1.0
	elif clip == 1 and n > 0:
		var t := fposmod(_cycle_t, float(n + 1))
		var a := int(floor(t))        # from pose a (0 = base) to pose a+1
		var f := t - a
		if a >= 1:
			w[a - 1] = 1.0 - f
		if a + 1 <= n:
			w[a] = f
	return w


func _apply_clip() -> void:
	for vw in _views:
		var mi: MeshInstance3D = vw["mi"]
		if mi == null or not (mi.mesh is ArrayMesh):
			continue
		var n: int = (mi.mesh as ArrayMesh).get_blend_shape_count()
		var w := clip_weights(n)
		for k in range(n):
			mi.set_blend_shape_value(k, w[k])


# --- per frame -------------------------------------------------------------

func _process(delta: float) -> void:
	if not _built:
		return
	if spin and not _dragging:
		set_yaw(yaw + SPIN_RATE * delta)
	if clip == 1:
		_cycle_t += delta * CYCLE_RATE
		_apply_clip()
	# the fire panels' ANIBL blocks, on our own clock
	_anim_t += delta
	if models != null:
		var fr := int(_anim_t * float(models.anim_advance_hz))
		for vw in _views:
			for p in vw["pairs"]:
				var off = models.anim_offset_for(p[0], fr)
				if off != null:
					(p[1] as ShaderMaterial).set_shader_parameter("uv_offset", off)


func _sync_widgets() -> void:
	if not _built:
		return
	_syncing = true
	_yaw_slider.value = rad_to_deg(yaw)
	_pitch_slider.value = rad_to_deg(pitch)
	_zoom_slider.value = zoom
	_spin_box.button_pressed = spin
	_spin_box.text = "Auto-spin"            # the pressed state shows On / Off
	if _clip_pick.item_count > 0:
		_clip_pick.select(mini(clip, _clip_pick.item_count - 1))
	_syncing = false


# --- input -------------------------------------------------------------------

func _on_list_selected(i: int) -> void:
	if i >= 0 and i < _list_ids.size() and _list_ids[i] != "":
		select(_list_ids[i])


func _on_view_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_dragging = mb.pressed
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			set_zoom(zoom * 1.1)
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			set_zoom(zoom / 1.1)
	elif event is InputEventMouseMotion and _dragging:
		var mm := event as InputEventMouseMotion
		set_yaw(yaw + mm.relative.x * DRAG_RATE)
		set_pitch(pitch + mm.relative.y * DRAG_RATE)


# A key the pause menu passes on; true when the viewer used it.
# Left / Right turn the models and [ / ] step the variants: the viewer takes the
# arrows before the pause menu's tab strip ever sees them, so the arrows keep
# turning (Tab / Shift+Tab still change tab) and the brackets clash with nothing.
func handle_key(ev: InputEventKey) -> bool:
	match ev.keycode:
		KEY_LEFT:
			set_yaw(yaw - KEY_YAW)
		KEY_RIGHT:
			set_yaw(yaw + KEY_YAW)
		KEY_UP:
			set_pitch(pitch + KEY_PITCH)
		KEY_DOWN:
			set_pitch(pitch - KEY_PITCH)
		KEY_EQUAL, KEY_PLUS, KEY_KP_ADD:
			set_zoom(zoom * 1.1)
		KEY_MINUS, KEY_KP_SUBTRACT:
			set_zoom(zoom / 1.1)
		KEY_SPACE:
			set_spin(not spin)
		KEY_1, KEY_2, KEY_3, KEY_4:
			set_tribe(ev.keycode - KEY_1)
		KEY_BRACKETLEFT:
			cycle_variant(-1)
		KEY_BRACKETRIGHT:
			cycle_variant(1)
		KEY_PAGEUP:
			step_entry(-1)
		KEY_PAGEDOWN:
			step_entry(1)
		_:
			return false
	return true


# Harness (verification only): `--viewer-entry <id>`, `--viewer-yaw <deg>`,
# `--viewer-pitch <deg>`, `--viewer-zoom <f>`, `--viewer-tribe <0..3>`,
# `--viewer-clip <n>`, `--viewer-spin`, and `--viewer-variant <v>` (picks the
# tribe's variant, as a click on the picker does - applied once the entry is up).
func _harness_args() -> void:
	var a := LaunchArgs.user_args()
	for i in range(a.size()):
		var nxt := a[i + 1] if i + 1 < a.size() else ""
		match a[i]:
			"--viewer-entry": entry_id = nxt
			"--viewer-yaw": yaw = deg_to_rad(float(nxt))
			"--viewer-pitch": pitch = clampf(deg_to_rad(float(nxt)), PITCH_MIN, PITCH_MAX)
			"--viewer-zoom": zoom = clampf(float(nxt), ZOOM_MIN, ZOOM_MAX)
			"--viewer-tribe": tribe = clampi(int(nxt), 0, 3)
			"--viewer-clip": _h_clip = maxi(int(nxt), 0)
			"--viewer-spin": spin = true


func harness_variant() -> void:
	var a := LaunchArgs.user_args()
	var i := a.find("--viewer-variant")
	if i >= 0 and i + 1 < a.size():
		var v: String = a[i + 1]
		if v.is_valid_int():                  # a number is the 1-based place in the switcher
			var vs := variant_list()
			var k := int(v) - 1
			if k >= 0 and k < vs.size():
				choose_variant(String(vs[k]))
		else:
			choose_variant(v)
