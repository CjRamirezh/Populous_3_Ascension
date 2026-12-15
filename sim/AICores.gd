extends RefCounted
# Pure cores of the computer player's "rest of the update" routines, each held
# case for case to an oracle fixture in gamedata/oracle/ (D3DPopTB.exe run in
# Unicorn — tools/oracle_cases.py). docs/formats/ai-computer-player.md
# "Decoded: the rest of the computer player" (R.1..R.5) is the write-up.
#
# Everything here is a STATIC FUNCTION of plain values (ints, arrays, Callables)
# so a test can hold it to the exe without a world. sim/GameAISim.gd builds the
# arguments from the live game and applies the answers.


# =============================================================================
# R.1  THE TASK VALIDATOR — FUN_00461f90
# =============================================================================
#
# Every turn, before the script runs, every BUSY slot whose subject has gone is
# marked ABANDON (flags |= 2) — the bit fourteen executors test in their
# prologue. A word is "live" when it is non-zero, things[w]+0xc bit 0 is clear
# and things[w]+0x2a is non-zero; `dead(w)` is "non-zero and not live".
#
# `kinds` maps a thing index to "live" / "freed" / "type0" (index 0 is "zero").
# `slots` rows: [flags, type, state, T+0 (dword), T+6, T+0xa, T+0x16, T+0x18,
# T+0x32 (dword)]. Returns one [flags, T+0xa, T+0x32] per slot.

const T_FETCH_WOOD := 1
const T_HOUSE := 3
const T_TRAIN := 6
const T_POPULATE := 7
const T_DEFEND := 8
const T_DEFEND_BASE := 9
const T_PREACH := 0xb
const T_SABOTAGE := 0xd
const T_SPELL_ATTACK := 0xe
const T_FW_DEFEND := 0xf
const T_BUILD_VEHICLE := 0x10
const T_FETCH_LOST_PEOPLE := 0x11
const T_FETCH_LOST_VEHICLE := 0x12
const T_FETCH_FAR_VEHICLE := 0x13
const T_ATTACK := 0x14

const FLAG_IN_USE := 1
const FLAG_ABANDON := 2


# `dead(w)`: the thing is not live. Index 0 is NOT live (things[0] is a zeroed
# record: +0x2a == 0), so a bare test on an empty word reads "dead" — which is
# why several types abandon at once when their subject word was never filled.
static func _dead(kinds: Dictionary, w: int) -> bool:
	return String(kinds.get(w & 0xffff, "zero")) != "live"


# "word != 0 and dead" — the guarded form the table writes explicitly.
static func _dead_nz(kinds: Dictionary, w: int) -> bool:
	return (w & 0xffff) != 0 and _dead(kinds, w)


# A DWORD guarded the same way: non-zero as a dword (its high half counts),
# looked up by its low word.
static func _dead_dword_nz(kinds: Dictionary, v: int) -> bool:
	return v != 0 and _dead(kinds, v)


static func validate_core(has_shaman: bool, kinds: Dictionary, slots: Array) -> Array:
	var out: Array = []
	for s in slots:
		var flags: int = int(s[0])
		var type: int = int(s[1])
		var state: int = int(s[2])
		var t0: int = int(s[3])
		var t6: int = int(s[4])
		var ta: int = int(s[5])
		var t16: int = int(s[6])
		var t18: int = int(s[7])
		var t32: int = int(s[8])
		if (flags & FLAG_IN_USE) != 0:
			var gone := false
			match type:
				T_FETCH_WOOD:
					gone = _dead_nz(kinds, t6)
				T_HOUSE:
					gone = _dead_nz(kinds, t6) or _dead(kinds, t32)
				T_TRAIN, T_POPULATE, T_BUILD_VEHICLE:
					gone = _dead(kinds, t32)
				T_DEFEND:
					gone = state < 3 and _dead(kinds, t32)
				T_DEFEND_BASE:
					# Never abandoned: the found intruder is ZEROED instead.
					if _dead(kinds, ta):
						ta = 0
				T_PREACH:
					gone = state != 2 and state != 3 and _dead(kinds, t32)
				T_SABOTAGE:
					gone = _dead_dword_nz(kinds, t0) or _dead(kinds, t32)
				T_SPELL_ATTACK:
					gone = not has_shaman
				T_FW_DEFEND:
					gone = state > 4 and _dead(kinds, t32)
				T_FETCH_LOST_PEOPLE:
					gone = _dead_nz(kinds, t18) or _dead_nz(kinds, t16) \
						or _dead(kinds, t32)
				T_FETCH_LOST_VEHICLE:
					gone = _dead_nz(kinds, t18) or _dead_dword_nz(kinds, t32)
				T_FETCH_FAR_VEHICLE:
					gone = _dead_nz(kinds, t18) or _dead_nz(kinds, t16)
				T_ATTACK:
					# Never abandoned: the target is ZEROED instead.
					if _dead(kinds, t32):
						t32 = 0
			if gone:
				flags |= FLAG_ABANDON
		out.append([flags, ta, t32 & 0xffff])
	return out


# =============================================================================
# R.2  THE SHAMAN'S OWN SPELLS — FUN_004d0860 and its helpers
# =============================================================================

const SP_BLAST := 2
const SP_LIGHTNING := 3
const SP_SWARM := 5
const SP_SWAMP := 11
const SEA_MANA_MARGIN := 50000          # 0x4d08a4 and 0x4f4d40: `+ 50000`
const FLAG_TARGET_FW := 0x2000
const FLAG_TARGET_SHAMAN := 0x4000
const FLAG_TARGET_TOWERS := 0x8000
const FLAG_SHAMAN_HIT := 0x1000


# The ATTACK shots a claimed shaman still holds: FUN_004f2f50 sums the costs of
# the three queued spell ids when the task she is claimed by is type 0x14.
static func reserved_core(task_type: int, claimed: bool, shots: Array, costs: Array) -> int:
	if not claimed or task_type != T_ATTACK:
		return 0
	var n := 0
	for s in shots:
		var sp := int(s)
		if sp >= 0 and sp < costs.size():
			n += int(costs[sp])
	return n


# FUN_004f4d40: may she Blast people into the sea?
static func sea_gate_core(pop: int, mana: int, reserved: int, blast_cost: int) -> bool:
	var need := blast_cost + reserved + (SEA_MANA_MARGIN if pop < 10 else 0)
	return mana > need


# FUN_004d1450. `entries` rows [spell, margin]; `range_cells(spell)` is
# FUN_004c2e00 (her range >> 9). Returns the 8 castable bytes.
static func entry_castable_core(has_shaman: bool, mana: int, reserved: int,
		entries: Array, costs: Array, range_cells: Callable) -> Array:
	var out: Array = []
	for e in entries:
		var sp := int(e[0])
		var v := 0
		if has_shaman and sp != 0:
			if int(e[1]) + int(costs[sp]) + reserved <= mana:
				v = int(range_cells.call(sp)) & 0xff
		out.append(v)
	return out


# FUN_004d1340: the two-mode filter. `mark` is cell+0xf >> 4 (one bit per
# tribe), `counts` [+0x14, +0x16, +0x18, +0x22]; `entries` rows [spell,
# castable, op4, op5]. Returns the castable bytes after.
static func entry_filter_core(tribe: int, mark: int, counts: Array, entries: Array) -> Array:
	var own := ((mark >> tribe) & 1) != 0
	var out: Array = []
	for e in entries:
		var c := int(e[1])
		if own:
			if int(e[3]) == 0 or int(e[2]) > int(counts[0]) + int(counts[1]) + int(counts[2]):
				c = 0
		else:
			if int(e[3]) != 0 or int(e[2]) > int(counts[3]):
				c = 0
		out.append(c)
	return out


# FUN_004d11b0. `slots` the four noted cell words (in/out); `cell_info(w)` ->
# {own, cls, worth, counts} ; `bucket(sp)`, `in_range(sp, w)`, `aim(sp, w)` (->
# aimed word, or -1) and `cast(sp, w)` are the engine's. Returns nothing; the
# slots are mutated.
static func entry_cast_core(tribe: int, slots: Array, entries: Array,
		class_flags: Array, cell_info: Callable, bucket: Callable,
		in_range: Callable, aim: Callable, cast: Callable) -> void:
	for k in range(4):
		var w := int(slots[k])
		if w == 0:
			continue
		slots[k] = 0
		var info: Dictionary = cell_info.call(w)
		if int(info["worth"]) == 0:
			continue
		var mark: int = (1 << tribe) if bool(info["own"]) else 0
		var cs := entry_filter_core(tribe, mark, info["counts"], entries)
		for i in range(entries.size()):
			var e: Array = entries[i]
			var sp := int(e[0])
			if sp == 0 or cs[i] == 0:
				continue
			if not bool(bucket.call(sp)):
				continue
			if not bool(in_range.call(sp, w)):
				continue
			if sp == SP_SWAMP and (int(class_flags[int(info["cls"]) & 15]) & 1) == 0:
				continue
			var a := int(aim.call(sp, w))
			if a < 0:
				continue
			cast.call(sp, a)
			break
		return


# FUN_004f2fc0: two cell words within 3 bytes on both axes (wrapped).
static func near_cell_word(a: int, b: int) -> bool:
	var dx := ((a & 0xff) - (b & 0xff) + 128) & 0xff
	dx -= 128
	var dy := (((a >> 8) & 0xff) - ((b >> 8) & 0xff) + 128) & 0xff
	dy -= 128
	return absi(dx) <= 3 and absi(dy) <= 3


static func cell_word(cx: int, cy: int) -> int:
	return ((cx * 2) & 0xff) | (((cy * 2) & 0xff) << 8)


# A thing position's half-cell word from its two position words
# (+0x3d, +0x3f): the high byte of each, even.
static func pos_word(xw: int, yw: int) -> int:
	return ((xw >> 8) & 0xfe) | (((yw >> 8) & 0xfe) << 8)


# FUN_004d0860. `c` carries plain values and the engine's callees as Callables
# (see tests/ai_rest_tests.gd for the fixture's staging). Mutates `c.st`
# ({cursor, limit, b53a, slots}) and `c.entries` castable bytes; returns the new
# `+0x596` flags (the hit latch may clear).
static func _dbg(c: Dictionary, key: String) -> void:
	if c.has("dbg"):
		var d: Dictionary = c["dbg"]
		d[key] = int(d.get(key, 0)) + 1


static func shaman_spells_core(c: Dictionary) -> int:
	var st: Dictionary = c["st"]
	var flags: int = c["flags"]
	var costs: Array = c["costs"]
	var A: int = c["A"]
	var tribe: int = c["tribe"]
	var turn: int = c["turn"]
	var mana: int = c["mana"]
	var can: Callable = c["can"]
	var bucket: Callable = c["bucket"]
	var in_range: Callable = c["in_range"]
	var cast: Callable = c["cast"]
	var avail: Callable = c["avail"]
	var entries: Array = c["entries"]
	_dbg(c, "turns")
	if not bool(c["has_shaman"]):
		_dbg(c, "no_shaman")
		st["cursor"] = 0
		st["b53a"] = 0
		for k in range(4):
			st["slots"][k] = 0
		return flags
	var here: int = ((int(c["sx"]) & 0xfe)) | ((int(c["sy"]) & 0xfe) << 8)
	var mask := 4 * A - 1
	# 1. self-defence Blast
	if A != 0 and mana > int(costs[SP_BLAST]) + SEA_MANA_MARGIN:
		var ss: int = c["sstate"]
		if ss == 0x19 or ss == 0x1d:
			if bool(can.call()) and (turn & mask) == 0 and bool(bucket.call(SP_BLAST)):
				cast.call(SP_BLAST, here)
				return flags
		elif (flags & FLAG_TARGET_FW) != 0 and (flags & FLAG_SHAMAN_HIT) != 0 \
				and bool(can.call()):
			flags &= ~FLAG_SHAMAN_HIT
			var a := int(c["aim"].call(SP_BLAST, here))
			if a >= 0 and bool(in_range.call(SP_BLAST, a)) and bool(bucket.call(SP_BLAST)):
				cast.call(SP_BLAST, a)
				return flags
	# 2. TARGET_BLUE_SHAMAN
	if (flags & FLAG_TARGET_SHAMAN) != 0 and A != 0 and bool(can.call()) \
			and ((tribe + turn) & mask) == 0 and bool(bucket.call(SP_LIGHTNING)):
		var es: Dictionary = c["enemy_shaman"].call(int(c["target"]))
		if not es.is_empty() and not bool(c["allied"].call(int(c["target"]))) \
				and (int(es["fc"]) & 0x82007) == 0 and (int(es["f11"]) & 4) == 0 \
				and (int(avail.call(SP_LIGHTNING)) == 3 or mana >= int(costs[SP_LIGHTNING])) \
				and bool(in_range.call(SP_LIGHTNING, int(es["pos"]))):
			cast.call(SP_LIGHTNING, int(es["pos"]))
			return flags
	# 3. TARGET_BLUE_DRUM_TOWERS
	if (flags & FLAG_TARGET_TOWERS) != 0 and A != 0 and bool(can.call()) \
			and ((tribe + 2 * A + turn) & mask) == 0 \
			and (int(avail.call(SP_LIGHTNING)) == 3 or mana >= int(costs[SP_LIGHTNING])) \
			and bool(bucket.call(SP_LIGHTNING)):
		for b in c["target_buildings"].call(int(c["target"])):
			if int(b["state"]) != 2 or int(b["occ"]) == 0 or int(b["sub"]) != 4:
				continue
			var f := int(b["first"])
			if f != 6 and f != 4:
				continue
			if bool(in_range.call(SP_LIGHTNING, int(b["pos"]))):
				cast.call(SP_LIGHTNING, int(b["pos"]))
				return flags
	# 4. the SET_SPELL_ENTRY scan
	var rows: Array = []
	for e in entries:
		rows.append([int(e["spell"]), int(e["margin"])])
	var cb := entry_castable_core(true, mana, int(c["reserved"]), rows, costs, c["range_cells"])
	for i in range(entries.size()):
		entries[i]["castable"] = cb[i]
	var v := 0
	for x in cb:
		v = maxi(v, int(x))
	if v == 0:
		_dbg(c, "nothing_castable")
		st["cursor"] = 0
		st["b53a"] = 0
		for k in range(4):
			st["slots"][k] = 0
		return flags
	# +0x530 and the cursor +0x52e are WORDS (`imul ax, si ; shl ax, 2 ; dec
	# ax` at 0x4d0d43, `inc word [ebx+0x52e]` at 0x4d0dc8, the unsigned `jbe` at
	# 0x4d0d5e): a castable byte above 127 wraps the limit, which only the
	# marker overrun's garbage range reaches.
	st["limit"] = (4 * v * (v + 1) - 1) & 0xffff
	if int(st["cursor"]) > int(st["limit"]):
		st["cursor"] = 0
	_dbg(c, "scan_turns")
	if int(st["b53a"]) == 0:
		var scx: int = int(c["sx"]) >> 1
		var scy: int = int(c["sy"]) >> 1
		var slots: Array = st["slots"]
		for k in range(80):
			var idx: int = (int(st["cursor"]) + k) & 0xffff
			var off: Vector2i = c["spiral"].call(idx)
			var cx := (scx + off.x) & 127
			var cy := (scy + off.y) & 127
			for p in c["people_at"].call(cx, cy):
				if int(p["type"]) != 1 or int(p["sub"]) == 1 or int(p["owner"]) == tribe \
						or bool(c["allied"].call(int(p["owner"]))) \
						or (int(p["f11"]) & 0x10) != 0 or bool(c["disguised"].call(p)):
					continue
				_dbg(c, "enemy_seen")
				var w := cell_word(cx, cy)
				if w == 0:
					w = 1
				var noted := false
				for s in slots:
					if int(s) != 0 and near_cell_word(w, int(s)):
						noted = true
				if not noted:
					for j in range(4):
						if int(slots[j]) == 0:
							slots[j] = w         # EVERY empty slot — the engine's bug
				if int(p["sub"]) == 4 and (int(p["f76"]) & 0x40) != 0 and bool(can.call()):
					for sp in [SP_BLAST, SP_SWARM, SP_LIGHTNING]:
						if int(avail.call(sp)) != 0 and mana >= int(costs[sp]) \
								and bool(bucket.call(sp)) and bool(in_range.call(sp, w)):
							cast.call(sp, w)
							break
				break
		st["cursor"] = (int(st["cursor"]) + 80) & 0xffff
	if bool(can.call()) and (turn & 0xf) == 0:
		_dbg(c, "entry_cast_calls")
		c["entry_cast"].call()
	return flags


# =============================================================================
# R.3  BLAST INTO THE SEA — FUN_004c6a20
# =============================================================================
# Every 32 turns, with the shaman alive and `gate` (sea_gate_core) open: walk
# spiral indices 24..78 round her cell. A cell qualifies when it is SHORE
# (flag 0x3c) with an OPEN-WATER neighbour (flag 2), or SOLID (flag 1) with a
# SHORE neighbour — neighbours tried y+1, y-1, x+1, x-1, the first wins — and
# its enemy score is > 0. Then, if she can cast and the bucket allows, Blast the
# cell one step on the side AWAY from that neighbour. The walk goes on after a
# cast; returns true if anything was cast (which skips R.2 this turn).
const NEIGHBOURS := [Vector2i(0, 1), Vector2i(0, -1), Vector2i(1, 0), Vector2i(-1, 0)]


static func sea_blast_core(tribe: int, turn: int, has_shaman: bool, sx: int, sy: int,
		gate: Callable, can: Callable, bucket: Callable, class_flags_at: Callable,
		score_at: Callable, spiral: Callable, cast: Callable, dbg := {}) -> bool:
	if ((tribe + turn + 7) & 0x1f) != 0 or not has_shaman:
		return false
	dbg["sea_phase_turns"] = int(dbg.get("sea_phase_turns", 0)) + 1
	if not bool(gate.call()):
		dbg["sea_gate_closed"] = int(dbg.get("sea_gate_closed", 0)) + 1
		return false
	var scx := sx >> 1
	var scy := sy >> 1
	var did := false
	for i in range(24, 0x4f):
		var off: Vector2i = spiral.call(i)
		var cx := (scx + off.x) & 127
		var cy := (scy + off.y) & 127
		var f: int = int(class_flags_at.call(cx, cy))
		var dir := Vector2i.ZERO
		var hit := false
		if (f & 0x3c) != 0:
			for d in NEIGHBOURS:
				if (int(class_flags_at.call((cx + d.x) & 127, (cy + d.y) & 127)) & 2) != 0:
					dir = d
					hit = true
					break
		elif (f & 1) != 0:
			for d in NEIGHBOURS:
				if (int(class_flags_at.call((cx + d.x) & 127, (cy + d.y) & 127)) & 0x3c) != 0:
					dir = d
					hit = true
					break
		if not hit:
			continue
		dbg["sea_edge_cells"] = int(dbg.get("sea_edge_cells", 0)) + 1
		if int(score_at.call(cx, cy)) <= 0:
			continue
		dbg["sea_scored_cells"] = int(dbg.get("sea_scored_cells", 0)) + 1
		if bool(can.call()) and bool(bucket.call(SP_BLAST)):
			cast.call(SP_BLAST, cell_word(cx - dir.x, cy - dir.y))
			did = true
	return did


# =============================================================================
# R.4  PEOPLE MOVED BETWEEN HUTS — FUN_004c6760
# =============================================================================
# Every 64 turns ((tribe + turn + 3) & 0x3f == 0). `buildings` rows (list
# order): [idx, sub, state, upgrade progress +0xa0, occupant count +0xa6,
# occupants [[idx, sub, state, kind] x6]]; `caps` is typerec+0x20 by subtype,
# `work` typerec+0x36. Returns [[person, building]] — each one is a command 8
# with the AI-order bit (+0x14 |= 1).
static func _live_occ(b: Array) -> Array:
	var out: Array = []
	for o in b[5]:
		if String(o[3]) == "live":
			out.append(o)
	return out


static func _has_brave(b: Array) -> bool:
	for o in _live_occ(b):
		if int(o[1]) == 2:
			return true
	return false


static func hut_shuffle_core(tribe: int, turn: int, buildings: Array,
		caps: Array, work: Array) -> Array:
	var moves: Array = []
	if ((tribe + turn + 3) & 0x3f) != 0:
		return moves
	for bi in range(buildings.size()):
		var b: Array = buildings[bi]
		var sub := int(b[1])
		if int(b[2]) != 2 or int(b[4]) == 0:
			continue
		if sub == 1 or sub == 2:
			if int(b[3]) < int(work[sub]) or _has_brave(b):
				continue
			var occ := _live_occ(b)
			if occ.is_empty():
				continue
			var mover: Array = occ[occ.size() - 1]
			for tb in buildings:
				var ts := int(tb[1])
				if (ts == 1 or ts == 2) and int(tb[2]) == 2 and int(tb[3]) < int(work[ts]) \
						and int(tb[4]) < int(caps[ts]) and tb[0] != b[0]:
					moves.append([int(mover[0]), int(tb[0])])
					return moves
			return moves
		if sub == 3:
			var occ3: Array = []
			for o in _live_occ(b):
				if int(o[2]) != 0xe:
					occ3.append(o)
			if occ3.is_empty():
				continue
			var m3: Array = occ3[0]
			for tb in buildings:
				var ts := int(tb[1])
				if (ts != 1 and ts != 2) or int(tb[2]) != 2:
					continue
				if int(tb[4]) < int(caps[ts]):
					moves.append([int(m3[0]), int(tb[0])])
					return moves
				if int(m3[1]) == 2 and not _has_brave(tb):
					var tl := _live_occ(tb)
					moves.append([int(m3[0]), int(tb[0])])
					if not tl.is_empty():
						moves.append([int(tl[tl.size() - 1][0]), int(b[0])])
					return moves
			return moves
	return moves


# =============================================================================
# R.5  THE RANDOM GUARD / PREACH SPOT — state 2 of PREACH (0xb) and
# FIREWARRIOR_DEFEND (0xf), FUN_004c8c50 / FUN_004c8fe0
# =============================================================================
# Window w = (byte +0x36c - DEFENSE_RAD_INCR) * 4 as a signed int, or 24
# (preach) / 12 (firewarrior) when that is 0; two rand draws r1, r2; the centre
# is home + (r1 % w - w/2, r2 % w - w/2) in half-cell bytes. THE MODULUS IS
# UNSIGNED: when +0x36c < DEFENSE_RAD_INCR the window is a huge number and the
# offset is effectively a random byte — anywhere on the map. Spiral indices
# 0..22 from the centre: the first cell standable (`standable(cx, cy) == 0`,
# FUN_00518200) AND on our territory becomes T+0x36 (the spiral's raw word: the centre BYTES plus 2 per cell, low bits kept) and
# the state goes to 3 (preach) / 4 (firewarrior); none: the state stays 2 and
# the next step draws again. Preach also sets T+0x32 = 1.
# Returns [state, T+0x36, T+0x32, seed after].
static func rng_step(seed: int) -> int:
	var s := (seed * 0x24a1 + 0x24df) & 0xffffffff
	return ((s >> 13) | (s << 19)) & 0xffffffff


static func defend_spot_core(kind: int, r36c: int, incr: int, home: int, seed: int,
		standable: Callable, territory: Callable, spiral: Callable) -> Array:
	var w: int = ((r36c & 0xff) - (incr & 0xff)) * 4
	if w == 0:
		w = 24 if kind == T_PREACH else 12
	var wu: int = w & 0xffffffff
	seed = rng_step(seed)
	var r1: int = seed
	seed = rng_step(seed)
	var r2: int = seed
	var offx: int = (r1 % wu) - (w >> 1)
	var offy: int = (r2 % wu) - (w >> 1)
	var bx: int = ((home & 0xff) + offx) & 0xff
	var by: int = (((home >> 8) & 0xff) + offy) & 0xff
	var ccx: int = bx >> 1
	var ccy: int = by >> 1
	var t32 := 1 if kind == T_PREACH else 0
	for i in range(23):
		var off: Vector2i = spiral.call(i)
		var cx: int = (ccx + off.x) & 127
		var cy: int = (ccy + off.y) & 127
		if int(standable.call(cx, cy)) != 0:
			continue
		if not bool(territory.call(cx, cy)):
			continue
		return [3 if kind == T_PREACH else 4,
			((bx + 2 * off.x) & 0xff) | (((by + 2 * off.y) & 0xff) << 8), t32, seed]
	return [2, 0, t32, seed]
