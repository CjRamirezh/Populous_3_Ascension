extends RefCounted
#
# COMMAND 0x22, SEEK_NEAREST_BLDGS — FUN_00435ef0(player, btype), the work behind
# a Shift-click on a building tile of the side panel. docs/engine/decodes/
# pointer_actions.md §10.1; held case for case to the exe's own execution by
# test_oracle_seek_buildings (gamedata/oracle/seek_buildings.json, 240 cases).
#
# The selected followers are each sent into one building of the type, one
# GO_IN_BLDG (command 8) record per building, shared by everyone sent there:
#
#   * a TRAINING building (typerec +0x48 bit 1: temple, spy, warrior,
#     firewarrior, reconversion) shares the selection evenly: every building of
#     EXACTLY btype is a candidate with quota ceil(selected / count) (selected
#     counted over the whole people list);
#   * anything else (huts, tower, yards): every building on the upgrade chain
#     btype -> typerec[+0x34] -> ... that has room, quota capacity - occupants.
#   * pass 0 takes the selected people without `+0x0e & 0x80`, pass 1 those with
#     it; each takes the LAST candidate in list order that still has quota.
#
# THE "NEAREST" IS NEVER COMPUTED: the engine measures the distance and keeps
# the candidate if it is below the constant 0xfffffff, never updating a running
# minimum, so every candidate with quota passes and the last wins. The list runs
# oldest -> newest (the census head-inserts), so the NEWEST building fills first.

const CMD_GO_IN_BLDG := 8


# `blds` = [{type, occ}, ...] in the player's building-list order (oldest first);
# `ppl` = [{selected, late}, ...] in the people-list order; `types` answers
# trains_units / capacity / upgrades_to. `tower_busy` is FUN_0040a3f0(p, 4), the
# tower occupant test (a person for whom it holds is skipped when btype is 4).
# Returns {"ret": int, "out": [[person, building, CMD_GO_IN_BLDG, slot], ...]}.
static func plan(btype: int, blds: Array, ppl: Array, types, tower_busy := Callable()) -> Dictionary:
	var quota: Dictionary = {}                     # building index -> quota left
	var order: Array = []                          # candidate indices, list order
	if types.trains_units(btype):
		var sel := 0
		for p in ppl:
			if bool(p["selected"]):
				sel += 1
		var same: Array = []
		for i in range(blds.size()):
			if int(blds[i]["type"]) == btype:
				same.append(i)
		var n := same.size()
		var q: int = (sel + n - 1) / n if n > 1 else sel
		for i in same:
			quota[i] = q
			order.append(i)
	else:
		var chain: Array = []
		var t := btype
		while t != 0 and not chain.has(t):
			chain.append(t)
			t = types.upgrades_to(t)
		for i in range(blds.size()):
			var bt := int(blds[i]["type"])
			if not chain.has(bt):
				continue
			var room: int = types.capacity(bt) - int(blds[i]["occ"])
			if room > 0:
				quota[i] = room
				order.append(i)
	var out: Array = []
	var given := 0
	for pass_no in range(2):
		for pi in range(ppl.size()):
			var p: Dictionary = ppl[pi]
			if not bool(p["selected"]) or bool(p["late"]) != (pass_no == 1):
				continue
			if btype == 4 and tower_busy.is_valid() and bool(tower_busy.call(pi)):
				continue
			var pick := -1
			for i in order:                        # the LAST with quota left
				if int(quota[i]) > 0:
					pick = i
			if pick < 0:
				continue
			quota[pick] = int(quota[pick]) - 1
			out.append([pi, pick, CMD_GO_IN_BLDG, 0])
			given += 1
	return {"ret": given, "out": out}
