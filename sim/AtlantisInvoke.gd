extends RefCounted
#
# ATLANTIS_INVOKE (effect 90) — raises the island ATLANTIS_SET sank, at the
# INVOKE's OWN cell. docs/formats/level-dat.md "ATLANTIS_INVOKE (90)", DECODED
# 2026-10-20b from FUN_00478ee0 (reached through the main-loop think list, not
# the effect dispatcher). levl2010: the island sank at file cell (64, 6) and
# rises at (1, 34), 63 cells away, out of open sea.
#
# One think per turn, by sub-state (`+0x2d`):
#   0  first turn: sound 0xaf, rise offset `+0x1c` = -1100, shore ring marked,
#      the area's things destroyed (buildings -> collapse, scenery deleted)    -> 1
#   1  the stored BUILDINGS and SCENERY are re-created riding the offset       -> 3
#   3  every turn `+0x1c += 4` (at >= 0 it is set to 0 and the state is 4):
#      275 turns
#   4  release the riders; create every row not yet made (persons, creatures,
#      vehicles) at ground, owner = the effect's                                -> 5
#   5  rebuild, delete itself
# Every turn of 1 and 3 writes the 25x25 window: for each stored byte b != 0,
# alt = max(0, off + (b == 0xff ? 0 : b)). Peaks are capped at 254 (the
# snapshot's cap). Screen shake every turn, a ramp (`shake_for`).
#
# ORDER within sub-state 3 — increment, THEN write — DECODED 2026-10-24:
# case 3 (0x479349, jump table 0x479828) does `+0x1c += 4` (0x479352), and on
# a non-negative result (`js` not taken, 0x479362) sets it to 0 and the state
# to 4; only then does it fall into the shared tail 0x479629, whose window
# write reads `+0x1c` (0x4796a1). So the turn that reaches 0 writes the whole
# shape back.
#
# Pure sim: the caller (Main) owns the nodes. `turn()` returns events:
#   {"kind": "sound", "id": 0xaf|0xb0}
#   {"kind": "destroy_area", "cx", "cy", "r"}   buildings collapse, scenery goes
#   {"kind": "create_riders", "rows": [...]}    buildings + scenery, with "z"
#   {"kind": "ride", "off": int}                every turn of 1 and 3
#   {"kind": "release", "rows": [...]}          riders let go (buildings -> normal)
#   {"kind": "create_rest", "rows": [...]}      persons etc., at ground
#   {"kind": "shake", "amp": int}
#   {"kind": "done"}

const PopWorld = preload("res://sim/World.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")

const RADIUS := 12                       # 25 = 2*12 + 1
const WIN := 25
const START_OFFSET := -1100              # 0xfbb4
const STEP := 4
const CAP := 254                         # the snapshot's 0xfe cap
const SHORE := 0xff                      # the marked ring: written, never rises
const SND_BEGIN := 0xaf
const SND_RISE := 0xb0

var cx := 0
var cy := 0
var owner := 0
var stored := PackedInt32Array()         # 625 bytes: 0 = unwritten, 0xff = shore
var rows: Array = []                     # {cat, type, x, y, px, py, z, angle, owner, made}
var sub := 0
var off := 0                             # `+0x1c`
var n := 0                               # `+0x6c`, the shake counter
var sound_latch := false                 # `+0x70`
var done := false


# `snapshot` is PreplacedEffects.atlantis_apply's ({"centre", "alts", "things"});
# (cx, cy) the INVOKE's cell; `own` its owner (255 reads as 0, 0x478ee0).
func setup(snapshot: Dictionary, icx: int, icy: int, own: int) -> void:
	cx = PopWorld.wrapc(icx)
	cy = PopWorld.wrapc(icy)
	owner = 0 if own == 255 or own < 0 else own
	var alts: PackedInt32Array = snapshot["alts"]
	stored.resize(WIN * WIN)
	for i in range(WIN * WIN):
		stored[i] = mini(CAP, maxi(0, alts[i]))
	_mark_shore()
	var sc: Vector2i = snapshot["centre"]
	rows.clear()
	for o in snapshot["things"]:
		var dx := PopWorld.wrap_delta(sc.x, int(o["x"]))
		var dy := PopWorld.wrap_delta(sc.y, int(o["y"]))
		if absi(dx) > RADIUS or absi(dy) > RADIUS:
			continue
		var gx := PopWorld.wrapc(cx + dx)
		var gy := PopWorld.wrapc(cy + dy)
		var r := (o as Dictionary).duplicate()
		r["x"] = gx
		r["y"] = gy
		r["px"] = (gx * 512 + (int(o.get("px", 0)) & 511)) & 0xffff
		r["py"] = (gy * 512 + (int(o.get("py", 0)) & 511)) & 0xffff
		r["z"] = mini(CAP, int(alts[(dy + RADIUS) * WIN + dx + RADIUS]))
		r["owner"] = owner
		r["made"] = false
		rows.append(r)


# Every zero cell 8-adjacent to a non-zero one, rows/cols 1..23 only.
func _mark_shore() -> void:
	var marks: Array = []
	for y in range(1, WIN - 1):
		for x in range(1, WIN - 1):
			if stored[y * WIN + x] != 0:
				continue
			var touch := false
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var v := stored[(y + dy) * WIN + x + dx]
					if v != 0 and v != SHORE:
						touch = true
			if touch:
				marks.append(y * WIN + x)
	for m in marks:
		stored[m] = SHORE


# `FUN_00478ee0`'s shake ramp, n = the counter AFTER this turn's increment.
static func shake_for(count: int) -> int:
	if count < 35:
		return count * 32 / 34
	if count < 207:
		return 32
	return maxi(0, (275 - count) * 32 / 69)


# The altitude a stored byte is written as at rise offset `o`.
static func alt_for(b: int, o: int) -> int:
	return maxi(0, o + (0 if b == SHORE else b))


func is_riding_row(r: Dictionary) -> bool:
	var c := int(r["cat"])
	return c == LevelObjects.CAT_BUILDING or c == LevelObjects.CAT_SCENERY


# Write the window (only bytes != 0). Returns how many cells changed.
func write_window(w) -> int:
	var changed := 0
	for y in range(WIN):
		for x in range(WIN):
			var b := stored[y * WIN + x]
			if b == 0:
				continue
			var gx := PopWorld.wrapc(cx + x - RADIUS)
			var gy := PopWorld.wrapc(cy + y - RADIUS)
			var a := alt_for(b, off)
			if w.get_alt(gx, gy) != a:
				w.set_alt(gx, gy, a)
				changed += 1
			if a > 0 and not sound_latch:
				sound_latch = true
	return changed


func turn(w) -> Array:
	var ev: Array = []
	if done:
		return ev
	n += 1
	ev.append({"kind": "shake", "amp": shake_for(n)})
	match sub:
		0:
			ev.append({"kind": "sound", "id": SND_BEGIN})
			off = START_OFFSET
			write_window(w)
			ev.append({"kind": "destroy_area", "cx": cx, "cy": cy, "r": RADIUS})
			sub = 1
		1:
			write_window(w)
			var made: Array = []
			for r in rows:
				if is_riding_row(r):
					r["made"] = true
					made.append(r)
			ev.append({"kind": "create_riders", "rows": made})
			ev.append({"kind": "ride", "off": off})
			sub = 3
		3:
			off += STEP
			if off >= 0:
				off = 0
				sub = 4
			var had_latch := sound_latch
			write_window(w)
			if sound_latch and not had_latch:
				ev.append({"kind": "sound", "id": SND_RISE})
			ev.append({"kind": "ride", "off": off})
		4:
			write_window(w)
			var rel: Array = []
			var rest: Array = []
			for r in rows:
				if bool(r["made"]):
					rel.append(r)
				else:
					rest.append(r)
					r["made"] = true
			ev.append({"kind": "release", "rows": rel})
			ev.append({"kind": "create_rest", "rows": rest})
			sub = 5
		5:
			done = true
			ev.append({"kind": "done"})
	return ev
