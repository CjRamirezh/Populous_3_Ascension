extends RefCounted
#
# Gap register rows WP01..WP10 closed on 2026-10-27 (docs/gap-register.md):
# the route planner's way-round candidates (WP01-19), the sinking rock's tilt
# kick reaching the sim (WP08-19) and the fireball bursts' life (WP08-26).
# The arithmetic itself is held to the exe by test_engine_oracle (tilt_kick,
# burst_light, volcano_rock); these pin the wiring and the scenarios.
# Its own file; run_tests.gd's test_gap_wp01_10 hands itself in as `t`.

const RoutePlanner = preload("res://sim/RoutePlanner.gd")
const Rock = preload("res://sim/VolcanoRock.gd")
const EffectSprites = preload("res://render/EffectSprites.gd")


func run(t) -> void:
	print("\n[gap register WP01-WP10: wrap candidates, tilt kick, burst life]")
	_wrap_candidates(t)
	_wrap_long_way_round(t)
	_rock_tilts_toward_water(t)
	_burst_life_wired(t)


# 0x00420dd0's table, order included (pathfinding.md).
func _wrap_candidates(t) -> void:
	# Both axes differ: four, (px,py) (ax,py) (px,ay) (ax,ay).
	t.eq(RoutePlanner.wrap_candidates(Vector2i(10, 20), Vector2i(40, 230)),
		[Vector2i(40, -26), Vector2i(-216, -26), Vector2i(40, 230), Vector2i(-216, 230)],
		"wrap candidates: x the short way (+30), y the short way (-46) first, then the alternatives")
	# One axis agrees: two, the other way on the axis that differs.
	t.eq(RoutePlanner.wrap_candidates(Vector2i(10, 20), Vector2i(10, 30)),
		[Vector2i(10, 30), Vector2i(10, -226)],
		"wrap candidates: y only differs -> (px,py), (px,ay)")
	t.eq(RoutePlanner.wrap_candidates(Vector2i(200, 20), Vector2i(10, 20)),
		[Vector2i(266, 20), Vector2i(10, 20)],
		"wrap candidates: x only differs, the short way crosses the seam")
	# The tie at exactly half the world goes to the unwrapped point (jge).
	t.eq(RoutePlanner.wrap_candidates(Vector2i(0, 5), Vector2i(128, 5)),
		[Vector2i(128, 5), Vector2i(-128, 5)],
		"wrap candidates: a 0x80 tie keeps the unwrapped destination first")


# A wall all the way round the torus between start and goal on the short side:
# the short way can only fail, and the engine then tries the long way round.
func _wrap_long_way_round(t) -> void:
	var rp = RoutePlanner.new()
	rp.passable = func(x: int, _y: int, _l: int) -> bool: return x != 25
	var r: int = rp.find(Vector2i(10, 64), Vector2i(40, 64))
	t.eq(r, RoutePlanner.R_REACHED,
		"a wall ring on the short side: reached the long way round (0x00420aee's second candidate)")
	var last: Vector2i = rp.route[rp.route.size() - 1] if not rp.route.is_empty() else Vector2i(-1, -1)
	t.eq(Vector2i(RoutePlanner.wrap_half(last.x), RoutePlanner.wrap_half(last.y)), Vector2i(40, 64),
		"...and the route ends on the goal")
	t.check(last.x < 0, "...through the seam (the destination is the -0x100 candidate, x %d)" % last.x)


# FUN_004a6fd0 on a sinking rock: the first water cell among the eight compass
# points 0x200 out tilts it (FUN_00503e60) — every turn, the deleting one too.
class SeaWorld:
	func get_alt(_x: int, _y: int) -> int:
		return 0
	func terrain_class_flags(x: int, _y: int) -> int:
		return 2 if x >= 41 else 0x01          # water east of x 41, else land-ish
	func land_at(_x: int, _y: int) -> bool:
		return false


func _rock_tilts_toward_water(t) -> void:
	var d := {"x": 40 * 512 + 256, "y": 40 * 512 + 256, "z": 0, "state": Rock.STATE_SINK,
		"pitch": 0, "roll": 0, "gone": false}
	Rock._sink(SeaWorld.new(), d, {"seed": 1})
	# Direction 0 (+y) lands on cell (40, 41): not water. Direction 1 (k << 8 =
	# 0x100, between +y and +x) lands on (40,41)/(41,41): x = 40*512+256 +
	# sin(0x100)*0x200 >> 16 = +362 -> cell 41 -> water. Octant 1 = (1, -1) * 8.
	t.eq([int(d["pitch"]), int(d["roll"])], [8, 0x7f8],
		"sinking rock: tipped by octant 1, (+8, -8) wrapped to 11 bits")
	# A second turn kicks again, the same way.
	Rock._sink(SeaWorld.new(), d, {"seed": 1})
	t.eq([int(d["pitch"]), int(d["roll"])], [16, 0x7f0], "...and again the next turn")


func _burst_life_wired(t) -> void:
	t.eq([EffectSprites.FIREBALL_BURST_SMALL_LIFE, EffectSprites.FIREBALL_BURST_BIG_LIFE], [14, 16],
		"fireball bursts: life 14 / 16 turns (0x50a250 / 0x50a2a6)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var i := src.find("func _fireball_burst(")
	var body := src.substr(i, 1200) if i >= 0 else ""
	t.check(body.contains("FIREBALL_BURST_BIG_LIFE") and body.contains("FIREBALL_BURST_SMALL_LIFE")
		and body.contains("frames, life,"),
		"Main._fireball_burst runs the burst (and so its light) for the effect's LIFE, not its frame count")
