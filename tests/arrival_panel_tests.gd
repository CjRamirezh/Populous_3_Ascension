extends RefCounted
#
# Two rows of docs/inferred-audit.md built from their decodes:
#   P16 - a routed walker's arrival point is where the LAST LEG of his route
#         enters the order's box (Main._arrive_offset_r / _arrive_from).
#   U17 - the action cursor over the side panel classifies the cell the camera
#         puts under the panel (Main._panel_hover_action), found from a SCREEN
#         point through a live frustum camera (GlobeMesh.camera_ray).

const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")


func _near(a: Vector2, b: Vector2) -> bool:
	return a.distance_to(b) < 1e-4


# P16, waypoint_step.md 1: the walker steers at each waypoint's cell centre in
# turn and the box test runs every turn, so he stops where the leg from the
# last waypoint before the goal's own cell first enters the box.
func run_p16(t) -> void:
	print("\n[P16: a routed walker arrives along the route's last leg]")
	var m = load("res://Main.gd").new()
	var r: float = m._arrive_r_for({"subtype": 2})
	t.check(absf(r - 440.0 / 512.0) < 1e-6, "a follower's box is 440 units (FUN_0043bb60)")
	# A route that bends: west of the goal, round to its south, then north.
	var u := {"gx": 10, "gy": 10, "subtype": 2,
		"path": [Vector2i(10, 13), Vector2i(14, 13), Vector2i(14, 12), Vector2i(14, 10)]}
	var off: Vector2 = m._arrive_offset_r(u, 14, 10, r)
	t.check(_near(off, Vector2(0.0, r)),
		"routed: he enters the box from the SOUTH, along (14,12) -> (14,10): %s" % str(off))
	t.check(not _near(off, Vector2(-r, 0.0)),
		"...not from the west, the straight line from where he was ordered")
	eq_f(t, float(u.get("arrive_r", -1.0)), r, "the box size is kept for the re-computation")
	# Straight: the last leg and the line from the start agree.
	var s := {"gx": 10, "gy": 10, "subtype": 2,
		"path": [Vector2i(11, 10), Vector2i(12, 10), Vector2i(13, 10), Vector2i(14, 10)]}
	t.check(_near(m._arrive_offset_r(s, 14, 10, r), Vector2(-r, 0.0)),
		"straight: the same point as the line from his start")
	# A diagonal last leg is clipped to the box on its longer axis.
	var dgl := {"gx": 10, "gy": 10, "subtype": 2, "path": [Vector2i(12, 12), Vector2i(14, 13)]}
	t.check(_near(m._arrive_offset_r(dgl, 14, 13, r), Vector2(-r, -r * 0.5)),
		"a diagonal last leg: the box edge on the long axis, in proportion on the short")
	# The route's only waypoint is the goal: the leg is from his start (sub-cell too).
	var one := {"gx": 10, "gy": 10, "sub": Vector2(0.25, 0.0), "subtype": 2,
		"path": [Vector2i(13, 10)]}
	t.check(_near(m._arrive_offset_r(one, 13, 10, r), Vector2(-r, 0.0)),
		"one waypoint (the goal): from his start")
	# A route ending elsewhere (a door, a plan that stops short) says nothing
	# about the arrival: from his start.
	var short := {"gx": 10, "gy": 10, "subtype": 2, "path": [Vector2i(10, 13), Vector2i(12, 13)]}
	t.check(_near(m._arrive_offset_r(short, 14, 10, r), Vector2(-r, 0.0)),
		"a route that does not end on the goal: from his start")
	# Across the seam: wrap-safe.
	var seam := {"gx": 125, "gy": 10, "subtype": 2, "path": [Vector2i(1, 14), Vector2i(1, 10)]}
	t.check(_near(m._arrive_offset_r(seam, 1, 10, r), Vector2(0.0, r)),
		"a last leg across the x seam is measured the short way")
	# Already inside the box from the last waypoint: stop where that is.
	var tight := {"gx": 10, "gy": 10, "subtype": 2,
		"path": [Vector2i(14, 11), Vector2i(14, 10)]}
	t.check(_near(m._arrive_offset_r(tight, 14, 10, 1.5), Vector2(0.0, 1.0)),
		"a box larger than the last leg: the waypoint itself")
	m.free()

	# The whole order path: _order_unit plans the route, and the arrival point
	# follows it. A sea channel splits the island at x = 24..26 for y 20..27,
	# so a walk from (22,22) to (28,22) has to go round by the south.
	var rig = t._cgt_rig()
	rig._route_budget_left = 1000000000
	for y in range(18, 28):
		for x in range(24, 27):
			rig.world.set_alt(x, y, 0)
	var w: Dictionary = t._cgt_person(rig, 2, 0, 22, 22)
	rig._order_unit(w, 28, 22, false)
	var path: Array = w.get("path", [])
	t.check(path.size() >= 2 and path.back() == Vector2i(28, 22),
		"(staged) a route round the channel, ending on the goal: %s" % str(path))
	var ao: Vector2 = w.get("arrive_off", Vector2.ZERO)
	var lastwp: Vector2i = path[path.size() - 2] if path.size() >= 2 else Vector2i(22, 22)
	t.check(lastwp.y > 22, "(staged) the last leg comes up from the south (%s)" % str(lastwp))
	t.check(ao.y > 0.0, "_order_unit: he stops on the goal's SOUTH side, where the last leg enters (%s)" % str(ao))
	var want: Vector2 = Vector2(float(lastwp.x - 28), float(lastwp.y - 22))
	want *= r / maxf(absf(want.x), absf(want.y))
	t.check(_near(ao, want), "...exactly the box edge on the line from %s (%s, want %s)"
		% [str(lastwp), str(ao), str(want)])
	# A queued plan (over this tick's budget): the start line until the route
	# exists, then the route's last leg.
	var q: Dictionary = t._cgt_person(rig, 2, 0, 22, 23)
	rig._route_budget_left = 0
	rig._order_unit(q, 28, 22, false)
	t.check(_near(q["arrive_off"], Vector2(-r, r / 6.0)),
		"queued: the line from his start until the route is planned (%s)" % str(q["arrive_off"]))
	rig._route_budget_left = 1000000000
	rig._drain_route_queue()
	t.check((q["arrive_off"] as Vector2).y > 0.0 and (q["arrive_off"] as Vector2).x > -r + 1e-3,
		"...and the route's last leg once _plan_order_route has run (%s)" % str(q["arrive_off"]))
	# Straight on open ground: unchanged.
	var st: Dictionary = t._cgt_person(rig, 2, 0, 22, 22)
	rig._order_unit(st, 22, 27, false)
	t.check(_near(st["arrive_off"], Vector2(0.0, -r)),
		"a straight order stops on the side he came from (%s)" % str(st["arrive_off"]))
	rig.free()


func eq_f(t, a: float, b: float, msg: String) -> void:
	t.check(absf(a - b) < 1e-6, "%s (%f vs %f)" % [msg, a, b])


# U17, pointer_actions.md 9 / 10.7: the per-frame classifier has no panel term,
# so a pointer over the side panel classifies the cell the camera's own
# projection puts there. A hut there offers ENTER (command 8) to braves.
func run_u17(t) -> void:
	print("\n[U17: the action cursor over the panel classifies the cell under it]")
	var cfg = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/camera.json"))
	var v0: Dictionary = cfg["modes"][1][3]
	var tilt: float = deg_to_rad(float(v0["tilt_deg"]))
	var save := [GlobeMesh.flat, GlobeMesh.origin, GlobeMesh.curve_k, GlobeMesh.region_on]
	GlobeMesh.flat = true
	GlobeMesh.region_on = false
	GlobeMesh.origin = Vector2(64.0, 64.0)
	GlobeMesh.curve_k = 0.0
	var vp := SubViewport.new()
	vp.size = Vector2i(800, 600)
	t.root.add_child(vp)
	var cam := Camera3D.new()
	vp.add_child(cam)
	cam.current = true
	cam.near = t.PICK_NEAR
	cam.far = t.PICK_FAR
	cam.projection = Camera3D.PROJECTION_FRUSTUM
	cam.size = 2.0 * t.PICK_NEAR * 300.0 / float(v0["f_px"])
	# The frustum shifted right as our camera's is for the panel, so the screen
	# point under the panel is off the projection's centre.
	cam.frustum_offset = t.PICK_OFFSET
	var fp := Vector3(64.0, 0.0, -64.0)
	var eye := fp + Vector3(0.0, sin(tilt), cos(tilt)) * float(v0["slant_dist"]) / 256.0
	cam.global_transform = Transform3D(Basis.IDENTITY, eye).looking_at(fp, Vector3.UP)
	var Stub := GDScript.new()
	Stub.source_code = "extends RefCounted\nvar edge := 0.0\nfunc screen_right_edge():\n\treturn edge\nfunc strip_at(_p):\n\treturn 0\n"
	Stub.reload()
	var panel = Stub.new()
	panel.edge = 260.0
	var m = load("res://Main.gd").new()
	m.world = PopWorld.new()
	for i in range(PopWorld.CELLS):
		m.world.alt[i] = 100
	m.camera = cam
	m.flat_world = true
	m.panel = panel
	m.buildings = load("res://sim/Buildings.gd").new()
	# An own hut on a cell the camera draws left of the panel's edge.
	var hut := Vector2i(59, 68)
	var hut_node := Node.new()           # an id the model pick skips (not a Node3D)
	m.buildings.items[hut_node.get_instance_id()] = {"subtype": 1, "owner": 0, "gx": hut.x, "gy": hut.y,
		"cells": [hut], "state": 2}
	var sp: Vector2 = cam.unproject_position(GlobeMesh.cell_pos(m.world, hut.x, hut.y))
	t.check(sp.x >= 0.0 and sp.x < panel.edge and sp.y >= 0.0 and sp.y < 600.0,
		"(staged) the hut's cell projects under the panel (%s, edge %.0f)" % [str(sp), panel.edge])
	var pc: Vector2 = m._pick_cell(sp)
	t.eq(Vector2i(int(pc.x), int(pc.y)), hut, "_pick_cell finds the hut's cell from that screen point")
	var BRAVES := 1 << 2
	var pa: Dictionary = m._panel_hover_action(BRAVES, sp)
	t.eq(int(pa.get("cmd", -1)), 8, "braves over the panel, a hut under it: ENTER (command 8)")
	t.eq(pa.get("cell", Vector2i(-1, -1)), hut, "...carrying the hut's cell")
	t.check((int(pa.get("f", 0)) & m.F_WORLD) != 0, "...with the over-the-world bit")
	# Bare ground under the panel: a legal move.
	var bare := Vector2i(59, 63)
	var sb: Vector2 = cam.unproject_position(GlobeMesh.cell_pos(m.world, bare.x, bare.y))
	t.check(sb.x >= 0.0 and sb.x < panel.edge, "(staged) bare ground under the panel too (%s)" % str(sb))
	var pb: Dictionary = m._panel_hover_action(BRAVES, sb)
	t.eq(int(pb.get("cmd", -1)), 3, "bare ground under the panel: MOVE")
	t.eq(pb.get("cell", Vector2i(-1, -1)), bare, "...on that cell")
	t.check(not bool(pb.get("refused", true)), "...and a legal one")
	# Sea under the panel: the move veto on that cell.
	m.world.set_alt(bare.x, bare.y, 0)
	for d in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
			Vector2i(1, 1), Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1)]:
		m.world.set_alt(bare.x + d.x, bare.y + d.y, 0)
	sb = cam.unproject_position(GlobeMesh.cell_pos(m.world, bare.x, bare.y))
	var ps: Dictionary = m._panel_hover_action(BRAVES, sb)
	t.eq(ps.get("cell", Vector2i(-1, -1)), bare, "sea under the panel is classified as its own cell")
	t.check(bool(ps.get("refused", false)), "...and the move is refused there, as it is in the view")
	# A click is the panel's: the click's classifier still skips the world.
	var pf: Dictionary = m._pointer_flags(sp)
	t.check((int(pf["f"]) & m.F_WORLD) == 0, "the click path over the panel still picks no cell")
	t.check(m._panel_hover_action(0, sp).is_empty(), "nothing selected: no action cursor")
	m.free()
	hut_node.free()
	vp.queue_free()
	GlobeMesh.flat = save[0]
	GlobeMesh.origin = save[1]
	GlobeMesh.curve_k = save[2]
	GlobeMesh.region_on = save[3]
