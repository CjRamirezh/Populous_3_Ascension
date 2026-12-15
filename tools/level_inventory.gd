extends SceneTree
# Prints, per campaign level, the header's name, spells and buildings the human
# starts with (LevelHeader.apply_campaign_start, as if all earlier levels won).
const LH = preload("res://sim/LevelHeader.gd")
func _init() -> void:
	for n in range(1, 26):
		var h = LH.new()
		if not h.load_header(LevelSetsPath(n)):
			print("L%d (no header)" % n)
			continue
		h.apply_campaign_start(n, n > 20, n > 21)
		print("L%d \"%s\" spells=%s buildings=%s" % [n, h.level_name, ",".join(h.spells), ",".join(h.buildings)])
	quit()
func LevelSetsPath(n: int) -> String:
	return "res://gamedata/levl20%02d.hdr" % n
