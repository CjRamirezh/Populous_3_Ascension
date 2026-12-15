extends Node2D
# Instrument self-test renders for tools/footage_panel.py: the side panel at
# KNOWN population and charge-bar values, one PNG per state, from one launch.
#
#   POP_SHOT_RES=800x600 tools/panel_sweep.sh <outdir> [n] [seed]
#
# The panel lays out against the viewport as the engine does (art 1:1 in
# screen pixels), so running this at --resolution 800x600 gives the pixels the
# original drew at 800x600; the reader's python side then upscales to the
# footage's 960x720 and compresses. states.json lists every state's truth.

const SidePanel = preload("res://ui/SidePanel.gd")


func _ready() -> void:
	RenderingServer.set_default_clear_color(Color(0.0, 0.0, 0.0))
	var out := "/tmp/panel_sweep"
	var n := 60
	var seed_v := 7
	var a := OS.get_cmdline_user_args()
	for i in range(a.size()):
		if a[i] == "--out" and i + 1 < a.size():
			out = a[i + 1]
		if a[i] == "--n" and i + 1 < a.size():
			n = int(a[i + 1])
		if a[i] == "--seed" and i + 1 < a.size():
			seed_v = int(a[i + 1])
	DirAccess.make_dir_recursive_absolute(out)

	var scene: PackedScene = load("res://ui/SidePanel.tscn")
	var panel: Control = scene.instantiate()
	add_child(panel)
	await get_tree().process_frame
	await get_tree().process_frame

	# `--gauge-states heads,limit,frame;...`: render just those gauge states,
	# the drawn-frame counter pinned (SidePanel.gauge_frame), one PNG each —
	# the population gauge's red / green / flicker states against footage
	# (decodes/ghost_census_gauge.md).
	for i in range(a.size()):
		if a[i] == "--gauge-states" and i + 1 < a.size():
			var k := 0
			for st in String(a[i + 1]).split(";", false):
				var v := st.split(",")
				var heads := int(v[0])
				panel.set_follower_counts({SidePanel.ROW_UNITS[0]: heads})
				panel.gauge_frame = int(v[2]) if v.size() > 2 else 0
				panel.set_population_gauge(1 + heads, int(v[1]))
				for _f in range(4):
					await get_tree().process_frame
				var gi := get_viewport().get_texture().get_image()
				gi.save_png(out.path_join("g%02d_h%d_l%d_f%d.png" % [k, heads, int(v[1]),
					panel.gauge_frame]))
				k += 1
			print("PANEL_SWEEP_DONE ", k)
			get_tree().quit()
			return

	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	var fixed_heads := [0, 1, 5, 9, 10, 11, 99, 100, 101, 150, 199]
	var fixed_mana := [0.0, 1.0, 0.5, 0.25, 0.75, 0.9]
	var states := []
	for k in range(n):
		# heads 0..199 (the count drawn); limit 6..200; full cases included
		var heads: int = fixed_heads[k] if k < fixed_heads.size() else rng.randi_range(1, 199)
		var limit: int = rng.randi_range(6, 200)
		if k % 7 == 3:
			limit = mini(heads + 1, 200)         # at the cap: solid red
		var mana: float = fixed_mana[k] if k < fixed_mana.size() else rng.randf()
		# spread the heads over the five unit cells like a real mid-game row
		var left := heads
		var cnt := [0, 0, 0, 0, 0]
		for c in range(4):
			var take := rng.randi_range(0, left / 2) if left > 0 else 0
			cnt[c] = take
			left -= take
		cnt[4] = left
		var by_id := {}
		for c in range(5):
			by_id[SidePanel.ROW_UNITS[c]] = cnt[c]
		panel.set_follower_counts(by_id)
		panel.set_population_gauge(1 + heads, limit)
		panel.set_mana(mana)
		for _f in range(4):
			await get_tree().process_frame
		var img := get_viewport().get_texture().get_image()
		var fname := "s%03d.png" % k
		img.save_png(out.path_join(fname))
		states.append({"file": fname, "heads": heads, "cur": 1 + heads, "limit": limit,
			"gauge": minf(float(1 + heads) / float(limit), 1.0), "mana": mana,
			"counts": cnt, "w": img.get_width(), "h": img.get_height()})
	var f := FileAccess.open(out.path_join("states.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(states, "  "))
	f.close()
	print("PANEL_SWEEP_DONE ", states.size())
	get_tree().quit()
