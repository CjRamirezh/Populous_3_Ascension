@tool
extends Node3D
#
# EDITOR LEVEL PREVIEW. Open tools/LevelPreview.tscn in the Godot editor and the
# chosen level stands in the 3D viewport, no Play needed: orbit, fly, screenshot.
#
#   level                campaign 2001..2025, tutorial 2079, or a UW level id
#   look                 "ascension" / "faithful" (the game's two looks)
#   show_*               buildings / trees + scenery / people at their start cells
#   rebuild              tick it to rebuild after changing anything above
#
# It builds ONLY inside the editor (Engine.is_editor_hint()): a running game that
# somehow loads this scene gets an empty node and no work. The building itself is
# tools/LevelPreviewBuilder.gd, which has no editor dependence, so the screenshot
# harness (tools/level_preview_shot.gd) shows exactly the same scene.
#
# Everything it adds has NO owner, so the editor never saves it into the .tscn
# (the scene file stays six lines) and it is rebuilt on every open.

const Builder = preload("res://tools/LevelPreviewBuilder.gd")

@export var level := 2001:
	set(v):
		level = v
@export_enum("ascension", "faithful") var look := "ascension":
	set(v):
		look = v
@export var show_buildings := true
@export var show_trees_scenery := true
@export var show_units := false
## Tick to (re)build the level; it unticks itself.
@export var rebuild := false:
	set(v):
		if v:
			_rebuild.call_deferred()
		rebuild = false

var _container: Node3D = null
var last_stats := {}


func _ready() -> void:
	if not _may_build():
		return
	_rebuild.call_deferred()


# The one gate: never in a running game.
static func _may_build() -> bool:
	return Engine.is_editor_hint()


func _rebuild() -> void:
	if not _may_build() or not is_inside_tree():
		return
	if _container != null and is_instance_valid(_container):
		_container.free()
	_container = Node3D.new()
	_container.name = "LevelPreviewContent"
	add_child(_container)             # no owner: not saved into the scene
	var t0 := Time.get_ticks_msec()
	var b = Builder.new()
	if not b.build(_container, level, look, show_buildings, show_trees_scenery, show_units):
		push_warning("LevelPreview: level %d did not load" % level)
		return
	last_stats = b.stats
	print("LEVEL_PREVIEW level=%d look=%s %s in %d ms (camera hint: EditorCameraHint)"
		% [level, look, str(b.stats), Time.get_ticks_msec() - t0])
