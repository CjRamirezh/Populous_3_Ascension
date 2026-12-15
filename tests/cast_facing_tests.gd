extends RefCounted
#
# The cast turn, 0x4c1c26..0x4c1c97: the shaman faces from her EXACT point to
# the spell thing's exact point (s16-folded u16 deltas, the bearing of
# (dx, -dy)), and she turns even when LOCKED (0x4c1c04 skips only the state
# change to the pose). The old path binned CELL deltas and returned early for a
# locked shaman, so a shaman a fraction of a cell off the target's row kept
# her old facing, and a locked one never turned at all.

const MainScript = preload("res://Main.gd")
const Combat = preload("res://sim/Combat.gd")
const PrisonSim = preload("res://sim/Prison.gd")


func run(t) -> void:
	print("\n[cast pose faces the exact cast point]")
	# The bearing convention: x += sin a, y += cos a.
	t.eq(MainScript.cast_facing(Vector2i(1000, 1000), Vector2i(1000, 3000)), 0, "due +y is 0")
	t.eq(MainScript.cast_facing(Vector2i(1000, 1000), Vector2i(3000, 1000)), 512, "due +x is 512")
	t.eq(MainScript.cast_facing(Vector2i(1000, 1000), Vector2i(1000, 1000)), 0,
		"a zero delta still writes 0 (the arctangent's early exit)")
	# The torus fold: a target just across the seam is a short step, not a
	# long one the other way round.
	t.eq(MainScript.cast_facing(Vector2i(0xff00, 1000), Vector2i(0x0100, 1000)), 512,
		"across the x seam is +x (u16 delta folded to s16)")
	t.eq(MainScript.cast_facing(Vector2i(1000, 0x0100), Vector2i(1000, 0xff00)), 1024,
		"across the y seam is -y")
	# Sub-cell: same cell, target centre, shaman off-centre to the west.
	var m = MainScript.new()
	var c := Combat.cell_centre(60)
	var sh := {"kind": "shaman", "owner": 0, "node": null, "gx": 60, "gy": 60,
		"px": c - 200, "py": c}
	m._face_shaman_at(sh, 60, 60)
	t.eq(int(sh.get("pface", -1)), 512,
		"in the target's own cell she still turns to its exact point (east)")
	# An exact delta the cell bin could not give: one cell east, shaman a
	# third of a cell north of her centre.
	sh["px"] = c
	sh["py"] = c + 170
	m._face_shaman_at(sh, 61, 60)
	t.eq(int(sh["pface"]), Combat.bearing(512, -170) & 0x7ff,
		"the bearing is of the exact delta (512, -170), not of the cell delta (1, 0)")
	t.check(int(sh["pface"]) != 512, "...which is not due east")
	# Locked (Prison state with the no-pose flag): she still turns.
	var lk := {"kind": "shaman", "owner": 0, "node": null, "gx": 60, "gy": 60,
		"px": c, "py": c, "state": PrisonSim.STATE, "flags": 0x100000, "pface": 7}
	t.check(PrisonSim.casts_without_pose(lk), "fixture: the shaman is locked")
	m._face_shaman_at(lk, 60, 63)
	t.eq(int(lk["pface"]), 0, "a locked shaman turns to the cast point (+y)")
	t.check(m._cast_pose == null, "...but takes no cast pose")
	m.free()
