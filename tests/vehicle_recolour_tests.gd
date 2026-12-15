extends RefCounted
#
# A captured vehicle changes colour (vehicles.md 6.1: the engine draws tile +
# owner every frame). Main builds a vehicle's node once with the owner it was
# created under; _sync_vehicle_nodes rebuilds it when this predicate says the
# node's owner differs from V["owner"] (flipped by an empty boarding).

const MainScript = preload("res://Main.gd")


func run(t) -> void:
	print("\n[vehicle node re-tints on capture]")
	var n := Node3D.new()
	n.set_meta(&"owner", 2)
	var V := {"owner": 2}
	t.check(not MainScript.vehicle_node_stale(n, V), "same owner: node kept")
	V["owner"] = 0
	t.check(MainScript.vehicle_node_stale(n, V), "owner flipped 2 -> 0: node rebuilt")
	n.set_meta(&"owner", 0)
	t.check(not MainScript.vehicle_node_stale(n, V), "after the rebuild: stable again")
	n.free()
