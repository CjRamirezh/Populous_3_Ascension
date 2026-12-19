extends RefCounted
#
# A TORNADO OVER A GUARD TOWER'S MAN (play report, level 2: after a Tornado on
# the first guard tower "the Warrior just chilling in the air, but can't be
# interacted with, hit with spells or fought", and units sent at him "running
# around on the hill next to where the Guard Tower stood").
#
# The funnel's person case (0x50f6d9..0x50f7be, docs/engine/decodes/tornado.md
# 2.2) puts anyone inside a building OUT before it takes him:
# `if (P[+0x0c] & 0x800000) FUN_00407490(building on his cell, P)`, whose mode 1
# clears FROZEN and the inside bit and leaves him where he stands
# (guard-tower.md 8). Ours took the tower's man with his tower record still on
# him, so he was simulated where the funnel threw him and drawn on the tower.
#
# Real code throughout: People, Buildings, TowerOccupant.occupy, Tornado.

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Tornado = preload("res://sim/Tornado.gd")
const Buildings = preload("res://sim/Buildings.gd")
const TowerOcc = preload("res://sim/TowerOccupant.gd")
const Smoke = preload("res://render/BuildingSmoke.gd")
const Constants = preload("res://sim/GameConstants.gd")


func _rig(c, locked := false) -> Dictionary:
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 300
	var ppl = People.new(c)
	var bl = Buildings.new(c)
	bl.register(7, "obj118", 60, 60, 0, TowerOcc.BUILDING_TOWER, 1)
	bl.set_capacity(7, bl.types.capacity(TowerOcc.BUILDING_TOWER))
	var war: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 60, 60)
	bl.enter(7, 1, war)
	var st: Vector3i = TowerOcc.occupy(war, ppl, bl.items[7], Smoke.data())
	if locked:
		war["flags"] = int(war["flags"]) | Person.FLAG_LOCKED
	var tor = Tornado.new()
	tor.world = w
	tor.people = ppl
	tor.buildings = bl
	return {"w": w, "ppl": ppl, "bl": bl, "war": war, "st": st, "tor": tor}


func run(t) -> void:
	print("\n[a Tornado over a guard tower's man: put out, then carried]")
	var c = Constants.new()
	if not c.load_file():
		print("  (skip: no gamedata/constants.json)")
		return
	var r := _rig(c)
	var war: Dictionary = r["war"]
	var bl = r["bl"]
	var tor = r["tor"]
	var st: Vector3i = r["st"]
	t.check(war.has("tower") and int(bl.items[7]["occupants"]) == 1,
		"control: he is up the tower, its one occupant")
	var funnel := {"id": 1, "owner": 0}
	tor._person_case(funnel, war)
	t.check(not war.has("tower"), "the funnel puts him out first: no tower record")
	t.eq(int(war["flags"]) & (Tornado.FLAG_FROZEN | Tornado.FLAG_IN_BUILDING), 0,
		"...FROZEN and the inside bit cleared (mode 1, 0x4d81d2/0x4d81da)")
	t.eq(int(bl.items[7]["occupants"]), 0, "...his slot handed back (FUN_00407490)")
	t.eq(Vector2i(int(war["px"]), int(war["py"])), Vector2i(st.x, st.y),
		"...taken from where he stood (mode 1 drops him in place)")
	t.eq(int(war["state"]), Tornado.STATE_WHIRLWIND, "...and then carried (state 0x18)")
	t.check(tor.victims.has(war), "...in the funnel's list")
	var ev: Dictionary = {}
	for e in tor.events:
		if String(e.get("kind", "")) == "pickup" and is_same(e["person"], war):
			ev = e
	t.eq(String(ev.get("left", "")), "tower", "the pickup tells Main to drop his tower pose")
	t.check(not bl.pick_vetoed(war), "pickable again (FUN_004de610 no longer vetoes him)")

	# The lock test comes AFTER the eject (0x50f74e): a locked man is put out
	# and left standing.
	var r2 := _rig(c, true)
	var w2: Dictionary = r2["war"]
	r2["tor"]._person_case({"id": 1, "owner": 0}, w2)
	t.check(not w2.has("tower") and int(r2["bl"].items[7]["occupants"]) == 0,
		"a LOCKED man is put out too (the eject is before the lock test)")
	t.check(int(w2["state"]) != Tornado.STATE_WHIRLWIND and not r2["tor"].victims.has(w2),
		"...and not carried")

	# Someone NOT inside a building: no eject, the event says so.
	var r3 := _rig(c)
	var brave: Dictionary = r3["ppl"].spawn(Person.M_PERSON_BRAVE, 1, 62, 60)
	r3["tor"]._person_case({"id": 1, "owner": 0}, brave)
	var left3 := "?"
	for e in r3["tor"].events:
		if String(e.get("kind", "")) == "pickup" and is_same(e["person"], brave):
			left3 = String(e.get("left", "?"))
	t.eq(left3, "", "a man on open ground is carried with nothing to undo")
	t.eq(int(r3["bl"].items[7]["occupants"]), 1, "...and the tower keeps its own man")
