extends RefCounted
#
# Standing a level's buildings and scenery on the map: the pieces Main's level
# dressing (`_dress_props`) and the editor's level preview
# (tools/LevelPreviewBuilder.gd) share, as statics so both call ONE copy.
#
#   ascension_mesh      which Ascension / Meshy mesh a finished model draws under
#                       the host's look keys (Main._ascension_mesh delegates)
#   model_basis         the engine's model orientation (Main.model_basis delegates)
#   place_building_node the seat, basis and anchor of a standing model
#                       (Main._place_building_node delegates)
#
# `host` is anything with `settings`, `models` and `ascension_models` members:
# Main itself in the game, a small holder in the preview.

const AscensionModels = preload("res://render/AscensionModels.gd")
const AscensionCatalog = preload("res://render/AscensionCatalog.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PopWorld = preload("res://sim/World.gd")
const ReincSite = preload("res://sim/ReincarnationSite.gd")

const ORIENT_ZERO_BEARING := PI          # angle 0 points south
const ANGLE_TURN := 2048.0               # file units in a full circle


# The guard towers' lookout (Settings.tower_lookout) is read by the static
# AscensionModels.meshy_building_file: copy it across before any tower mesh.
static func sync_tower_lookout(host) -> void:
	var settings = host.settings
	if settings != null:
		AscensionModels.tower_lookout = str(settings.tower_lookout)
		AscensionModels.crest_look = str(settings.hut_crest)
		AscensionModels.yard_look = str(settings.hut_yard)


# The Ascension mesh for `model` at `size` if its look key selects it, else null.
static func ascension_mesh(host, model: String, size: float, owner := 0) -> Mesh:
	var settings = host.settings
	var models = host.models
	if settings == null or models == null or not models.loaded:
		return null
	# THE MESHY PROPS (AscensionModels.MESHY_PROPS): each on its own look key
	# (the Guard Post fire on hut_model, the boat on boat_model, the balloon on balloon_model,
	# the scenery on monument_model), drawn when that key says "meshy*". The
	# Guard Post keeps the original's fire panels on its pit.
	sync_tower_lookout(host)
	var prop_key := AscensionModels.meshy_prop_key(model)
	if prop_key != "":
		if not AscensionModels.meshy_prop_on(model, str(settings.get(prop_key))) \
				or not is_equal_approx(size, models.world_size(model)):
			return null
		# a prop with more than one Meshy model (the Guard Post: guardpost_model,
		# "original" keeping the decoded one; the boat and balloon: boat_model, balloon_model)
		var pv := AscensionModels.meshy_prop_variant(model, settings)
		if pv == "original":
			return null
		if host.ascension_models == null:
			host.ascension_models = AscensionModels.new()
			models.ascension = host.ascension_models
		# `owner` colours a tribe prop's paint (ignored on the others); every
		# fire surface of the original (only the Guard Post has one) is kept.
		return host.ascension_models.meshy_prop_mesh(model, owner, models.mesh_for(model, size),
			models.fire_materials(), pv)
	# The seven non-dwelling buildings: hut_model "meshy" draws their Meshy
	# models, "original" the decoded ones.
	if AscensionModels.meshy_building(model) != "":
		# (render/AscensionCatalog.gd "towers"/"bldgs"): a "meshy*" value draws
		# the Meshy model, anything else the decoded one.
		if not is_equal_approx(size, models.world_size(model)):
			return null
		var bfam := "towers" if AscensionModels.meshy_building(model) == "guardtower" else "bldgs"
		# tower_lookout "original": the decoded tower under Meshy buildings.
		if bfam == "towers" and str(settings.tower_lookout) == "original":
			return null
		var bv := AscensionCatalog.tribe_variant(settings, bfam,
			AscensionModels.meshy_building_tribe(model))
		if not bv.begins_with("meshy"):
			return null
		if host.ascension_models == null:
			host.ascension_models = AscensionModels.new()
			models.ascension = host.ascension_models
		# the original's fire panels go along where the Meshy model's sidecar
		# moves them (the firewarrior hut's gate torches, ModelAnchors "flames")
		return host.ascension_models.meshy_building_mesh(model, bv, models.mesh_for(model, size),
			models.fire_materials())
	var key := AscensionModels.setting_key(model)
	if key == "":
		return null
	if AscensionModels.is_monument(model) or AscensionModels.is_talon(model):
		return null    # morph models: _monument_mesh; talons: _talon_mesh
	var mode := str(settings.get(key))
	# hut_model "meshy": every dwelling is its Meshy model. tree_model "meshy":
	# every tree.
	var meshy := mode.begins_with("meshy") and key == "hut_model"
	var meshy_tree := mode == "meshy" and key == "tree_model" \
		and model in AscensionModels.TREE_MODELS
	if not meshy and not meshy_tree:
		return null
	# Built in the original's frame at ITS world size; any other size is a
	# caller drawing the model for something else (a preview, a debris piece).
	if not is_equal_approx(size, models.world_size(model)):
		return null
	if host.ascension_models == null:
		host.ascension_models = AscensionModels.new()
		models.ascension = host.ascension_models
	if meshy and AscensionModels.hut_meshy_any(model):
		var hm: ArrayMesh = host.ascension_models.hut_meshy_mesh(model, mode)
		return hm
	return host.ascension_models.mesh_for(model)


# The basis a model is placed with: model +z along the engine bearing `angle`
# (docs/formats/models.md "Model orientation").
static func model_basis(up: Vector3, east: Vector3, angle: int) -> Basis:
	var north := up.cross(east).normalized()
	var bearing := ORIENT_ZERO_BEARING + float(angle) / ANGLE_TURN * TAU
	var facing := (north * cos(bearing) + east * sin(bearing)).normalized()
	return Basis(up.cross(-facing).normalized(), up, -facing)


# The horizontal offset that puts a building model's ORIGIN on the engine's seat
# (see Main.building_seat_offset). ZERO for a model with no seat.
static func seat_offset_for(bl, ml, model: String, angle: int, gx: int, gy: int,
		basis: Basis) -> Vector3:
	if model == "" or bl == null or ml == null or not ml.loaded or not bl.has_seat(model):
		return Vector3.ZERO
	var d: Vector2 = bl.draw_origin_cells(model, angle, gx, gy)
	var k: Vector3 = ml.seat_shift(model, ml.world_size(model))
	# grid x -> +X, grid y -> -Z (GlobeMesh.flat_pos)
	return Vector3(d.x, 0.0, -d.y) + basis * k


# Put `node` on cell (gx, gy) facing `angle` (-1: no orientation known), seated
# as the engine seats it. Idempotent given (gx, gy, angle); the meta Main's
# reseat and anchor refresh read are set here.
static func place_building_node(world, buildings, models, node: Node3D, gx: int,
		gy: int, angle := -1, no_seat := false) -> void:
	node.set_meta("stand_cell", Vector3i(gx, gy, angle))
	var ground := GlobeMesh.cell_pos(world, gx, gy)
	node.set_meta(&"seat_off", Vector3.ZERO)
	var up := GlobeMesh.surf_up(ground)
	node.position = ground
	if angle < 0:
		var bx := up.cross(Vector3.FORWARD)
		if bx.length_squared() < 1e-4:
			bx = up.cross(Vector3.RIGHT)
		bx = bx.normalized()
		node.basis = Basis(bx, up, bx.cross(up))
		return
	var east := GlobeMesh.east_at(float(PopWorld.wrapc(gx)))
	node.basis = model_basis(up, east, angle)
	node.set_meta(&"rest_basis", node.basis)
	var model := String(node.get_meta(&"seat_model", node.get_meta(&"site_model", "")))
	var off := Vector3.ZERO
	if not no_seat and GlobeMesh.flat:
		off = seat_offset_for(buildings, models, model, angle, gx, gy, node.basis)
	if off != Vector3.ZERO:
		node.set_meta(&"seat_off", off)
		node.position = ground + off


# The focus FUN_00419790 leaves, in game-frame cells (Main.start_view_focus).
static func start_view_focus(shaman: Vector2i, shift: Vector2i) -> Vector2:
	if shaman.x < 0:
		var c: Vector2i = ReincSite.site_of_no_shaman(shift)
		return Vector2(float(c.x), float(c.y))
	return Vector2(float(shaman.x), float(shaman.y) + 0.5)
