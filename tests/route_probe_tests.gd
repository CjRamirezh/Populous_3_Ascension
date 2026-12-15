extends RefCounted
#
# The route probe FUN_004ea970 and its airship finder FUN_00466920
# (sim/RouteProbe.gd, docs/engine/pathfinding.md "The route probe") held case
# for case to D3DPopTB.exe (oracles route_probe, vehicle_near). run_tests.gd's
# test_route_probe hands itself in as `t`.

const RP = preload("res://sim/RouteProbe.gd")


func run(t) -> void:
	print("\n[route probe FUN_004ea970 / airship finder FUN_00466920 held to the exe]")
	_probe_oracle(t)
	_finder_oracle(t)
	_exec_bit_oracle(t)
	_claim_bit_oracle(t)


func _fixture(t, name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s - run tools/oracle_cases.py)" % path)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	return doc if doc is Dictionary else {}


static func _n(v):
	if v is Array:
		var o: Array = []
		for x in v:
			o.append(_n(x))
		return o
	if v is float:
		return int(v)
	return v


static func _used_bit(hexs: String, i: int) -> bool:
	# '%0100x' of sum(1 << i): bit i is in hex digit (99 - i / 4).
	var d := hexs.substr(99 - (i >> 2), 1).hex_to_int()
	return (d >> (i & 3)) & 1 != 0


func _probe_oracle(t) -> void:
	var doc := _fixture(t, "route_probe")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var i: Array = _n(k[0])
		var e: Array = _n(k[1])
		var f93d: int = i[1]
		var f10: int = i[2]
		var cache: Array = (i[9] as Array).duplicate(true)
		var cursor: int = i[10]
		var used: String = String(k[0][11])
		var plans: Array = i[12]
		var vehs: Array = i[13]
		var vpos: Array = i[14]
		var log: Array = []
		var sc := {"plan": 0, "veh": 0, "cursor": cursor}
		var slot := func() -> int:
			var r := RP.pool_scan(int(sc["cursor"]), func(ix: int) -> bool:
				return _used_bit(used, ix))
			sc["cursor"] = r[1]
			return r[0]
		var plan := func(mode: int, f: Vector2i, to: Vector2i, m4: int, tr: bool) -> int:
			log.append(["plan", mode, f.x, f.y, to.x, to.y, m4, 1 if tr else 0])
			var r: int = plans[int(sc["plan"])]
			sc["plan"] = int(sc["plan"]) + 1
			return r
		var finder := func(pos: Vector2i, rmin: int, rmax: int):
			log.append(["veh", pos.x, pos.y, rmin, rmax])
			var n := int(sc["veh"])
			sc["veh"] = n + 1
			if int(vehs[n]) == 0:
				return null
			return Vector2i((int(vpos[n][0]) >> 8) & 0xff, (int(vpos[n][1]) >> 8) & 0xff)
		var st := {"f10": f10, "f14": int(i[18]), "auto": (f93d & 0x20) != 0, "aboard": int(i[3]) != 0,
			"from": Vector2i(i[4], i[5]), "to": Vector2i(i[6], i[7]), "mode4": i[8]}
		var res := RP.probe(st, cache, slot, plan, finder)
		var to: Vector2i = res["to"]
		# The caller's 4 bytes after the call: a vehicle arm stores a dword (the
		# airship's two bytes, then two bytes of the probe's stack scratch, here
		# zero); otherwise they are the staged 0x1234 high half.
		var to_dw := (to.x | (to.y << 8)) | (0 if bool(res["to_vehicle"]) else 0x12340000)
		var rec = -1
		if int(res["handle"]) != 0:
			var fill := RP.record_fill(int(i[17]), bool(res["to_vehicle"]), int(i[15]), i[16])
			rec = [fill[0], fill[1], 1, 1 if _used_bit(used, int(res["handle"]) - 1) else 0]
		var ours := [int(res["handle"]), int(res["f10"]), cache, int(sc["cursor"]), to_dw,
			log, rec]
		# The scratch half of the dword is not ours to model: compare its low word.
		var eng := e.duplicate(true)
		ours[4] = int(ours[4]) & (0xffff if bool(res["to_vehicle"]) else 0xffffffff)
		eng[4] = int(eng[4]) & (0xffff if bool(res["to_vehicle"]) else 0xffffffff)
		if str(ours) != str(eng):
			bad.append([i.slice(0, 9), eng, ours])
	t._oracle_verdict("route_probe", doc, bad)


func _finder_oracle(t) -> void:
	var doc := _fixture(t, "vehicle_near")
	if doc.is_empty():
		return
	var caps: Array = _n(doc["caps"])
	var bad: Array = []
	for k in doc["cases"]:
		var i: Array = _n(k[0])
		var e: int = int(k[1])
		var owner: int = i[0]
		var computer: bool = int(i[1]) == 1
		var list: Array = i[6]
		var eligible := func(v: Array) -> bool:
			if (int(v[4]) & 1) != 0:
				return false                                   # dying
			var cap: int = caps[int(v[2])]
			var cnt: int = int(v[3])
			if cnt >= 0x80:
				cnt -= 0x100                                   # (s8) compare
			if cap <= cnt:
				return false                                   # no free seat
			if int(v[5]) == 0:
				return false                                   # not parked
			if int(v[3]) != 0 and int(v[7]) != owner:
				return false                                   # someone else drives
			return not (computer and int(v[6]) != 0)           # the AI's claim
		var got := RP.nearest_vehicle(Vector2i(i[2], i[3]), i[4], i[5], list,
			func(v: Array) -> Vector2i: return Vector2i(v[0], v[1]), eligible)
		if got != e:
			bad.append([i, e, got])
	t._oracle_verdict("vehicle_near", doc, bad)


# State 10's once-in-8 block: P[+0x10] & 8 (RouteProbe.exec_vehicle_bit).
func _exec_bit_oracle(t) -> void:
	var doc := _fixture(t, "exec_vehicle_bit")
	if doc.is_empty():
		return
	t.check(str(_n(doc["flagged_types"])) == str(RP.NO_VEHICLE_CMDS),
		"exec_vehicle_bit: the flagged command types are the exe's %s" % str(doc["flagged_types"]))
	var bad: Array = []
	for k in doc["cases"]:
		var i: Array = _n(k[0])
		var e: Array = _n(k[1])
		var log: Array = []
		var veh: int = i[2]
		var f := RP.exec_vehicle_bit(int(i[1]), int(i[0]), veh,
			func() -> bool:
				log.append(["thing", veh])
				return int(i[3]) != 0,
			func() -> bool:
				log.append(["unload", 1, 0])
				return int(i[4]) != 0,
			func() -> bool:
				log.append(["getoff", 1, 0])
				return int(i[5]) != 0)
		var ours := [f & 0xffffffff, log]
		if str(ours) != str(e):
			bad.append([i, e, ours])
	t._oracle_verdict("exec_vehicle_bit", doc, bad)


# FUN_004f2440 / FUN_004f2520: the claim byte and the bits it clears.
func _claim_bit_oracle(t) -> void:
	var doc := _fixture(t, "claim_vehicle_bit")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var i: Array = _n(k[0])
		var e: Array = _n(k[1])
		var ours: Array = []
		if String(k[0][0]) == "one":
			ours.append(RP.claim_bits(int(i[1]), int(i[2]), int(i[4])))
		else:
			for q in (i[2] as Array):
				ours.append(RP.unclaim_bits(int(q[0]), int(q[1]), int(q[2]), int(i[1])))
		if str(ours) != str(e):
			bad.append([i, e, ours])
	t._oracle_verdict("claim_vehicle_bit", doc, bad)
