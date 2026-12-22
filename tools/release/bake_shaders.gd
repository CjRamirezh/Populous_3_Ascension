extends SceneTree
#
# OURS. Release builds: write every shader text the Ascension look uses
# (ascension_data/shader_manifest.json, ui/GraphicsPrep.gd) into ONE resource,
# so Godot's shader baker finds them. The looks assemble these texts while the
# game runs, and the baker only sees shaders that are saved in the project.
# The engine looks a baked shader up by its text, so nothing loads this file.
#
#   godot --headless --path STAGE -s res://tools/release/bake_shaders.gd -- OUT.tres
#
# Run by tools/release/build.sh in its stage.

const GraphicsPrep = preload("res://ui/GraphicsPrep.gd")
const VfxLights = preload("res://render/VfxLights.gd")


func _initialize() -> void:
	VfxLights.ensure_globals()
	var list: Array = []
	for e in GraphicsPrep.manifest():
		list.append(GraphicsPrep.material_from(e[0]))
	var holder := Resource.new()
	holder.set_meta("materials", list)
	var err := ResourceSaver.save(holder, OS.get_cmdline_user_args()[0])
	print("BAKE_LIST %d shaders, save=%d" % [list.size(), err])
	quit(0 if err == OK and not list.is_empty() else 1)
