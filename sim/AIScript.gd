# Bullfrog's computer-player script VM, ported from the interpreter in
# `D3DPopTB.exe`. Loads a compiled `cpscr###.dat` and runs it, one pass per
# game turn per computer player, exactly as `ScriptExec` does.
#
# docs/formats/ai-scripts.md has the container format and the opcode table.
# Everything below cites the engine address it came from. Nothing here is
# inferred from the shipped scripts: the shipped scripts are the TEST
# (tests/run_tests.gd::test_ai_vm runs all 58 through this and asserts none
# hits an unknown opcode, an operand underrun or a stall).
#
# ADDRESSES (D3DPopTB.exe, ImageBase 0x400000)
#   0x0048c6b0  ScriptExec        the outer loop
#   0x0048c980  ExecuteBlock      the statement loop -- same body, recursive
#   0x0048c844  EVERY             the bitmask scheduler, inline in both
#   0x0048cc60  the DO dispatcher, `token - 0x404`, bound 0xc3
#   0x0048e770  the 196-entry command jump table
#   0x0048ef00  SET / INCREMENT / DECREMENT
#   0x0048ed90  MULTIPLY / DIVIDE
#   0x0048f130  a comparison         0x0048f060 / 0x0048f230  && and ||
#   0x0048f350  EvalField
#   0x004615f0  the per-player AI update that CALLS ScriptExec, once a turn
#
# WHAT THIS OWNS vs WHAT THE SIM OWNS: see sim/AISim.gd. Short version --
# this owns the script's own memory (code, pool, $0..$63, the 48 INT_ATTR_*
# bytes) and every rule the interpreter itself implements; the sim owns the
# world. The VM never touches grid coordinates: operands are integers it hands
# over unchanged.
extends RefCounted

const AISim := preload("res://sim/AISim.gd")

# --- container (loader 0x00486560: `buffer += 0x3108` per player) ------------
# The in-memory record is Codes (0x2000) + Fields (0x1000) + UserVars (0x100) +
# two stale pointers (+0x3100 FieldList, +0x3104 CurrentCode) = 0x3108 bytes;
# files on disk can be shorter (see `parse`), so nothing here reads that size.
const CODES_BYTES := 0x2000          # UWORD Codes[4096]
const POOL_BYTES := 0x1000           # FIELDINFO Fields[512]
const MAX_FIELDS := 512
const MAX_VARS := 64                 # SLONG UserVars[64] at +0x3000
const SCRIPT_VERSION := 12

# --- FIELDINFO.Type (EvalField's three-way switch) --------------------------
const CONSTANT_VAL := 0
const USER_VAL := 1
const INTERNAL_VAL := 2

# --- language tokens --------------------------------------------------------
const T_IF := 1000
const T_ELSE := 1001
const T_ENDIF := 1002
const T_BEGIN := 1003                # '{'
const T_END := 1004                  # '}'
const T_EVERY := 1005
const T_DO := 1006
const T_SET := 1007
const T_INCREMENT := 1008
const T_DECREMENT := 1009
const T_GT := 1012
const T_LT := 1013
const T_EQ := 1014
const T_NE := 1015
const T_GE := 1016
const T_LE := 1017
const T_SCRIPT_END := 1019
const T_AND := 1020
const T_OR := 1021
const T_ON := 1022
const T_OFF := 1023
const T_MULTIPLY := 1025
const T_DIVIDE := 1026

const CMD_BASE := 1028               # dispatcher: `lea eax,[ecx-0x404]`
const CMD_COUNT := 196               # `cmp eax,0xc3; ja default`

# Tribe tokens BLUE..GREEN. Several handlers range-check `0x45e <= w <= 0x461`
# and use `w - 0x45e` as the tribe index, falling back to EvalField otherwise
# (GIVE_PLAYER_SPELL 0x004916f0, REMOVE_PLAYER_THING 0x00491570 -- these two
# were swapped here until 2026-10-20 -- and COUNT_PEOPLE_IN_MARKER 0x00492680).
const T_BLUE := 1118
const T_GREEN := 1121

# The 22 pure flag commands. The dispatcher shares one arm for them
# (0x0048cc60 cases 0..9, 0xb..0x14, 0x16, 0x17): `bit = token - 1028`, then
# ON sets and OFF clears that bit of the player record's 32-bit state mask at
# +0x59a. 1038 (STATE_SPELL_DEFENCE, arity 3) and 1049 (STATE_SHAMAN_DEFEND,
# a jump-table hole) are deliberately NOT in this range.
const STATE_TOGGLES := {
	1028: 0, 1029: 1, 1030: 2, 1031: 3, 1032: 4, 1033: 5, 1034: 6, 1035: 7,
	1036: 8, 1037: 9, 1039: 11, 1040: 12, 1041: 13, 1042: 14, 1043: 15,
	1044: 16, 1045: 17, 1046: 18, 1047: 19, 1048: 20, 1050: 22, 1051: 23,
}

# DO SET_ATTACK_VARIABLE: `mov word ptr [edi+0x5a8], cx` where cx is the RAW
# Fields[w].Value, never put through EvalField (0x0048cf50).
const T_SET_ATTACK_VARIABLE := 1081

# The 28 QUERY commands: their handler ends with
#     UserVars[ Fields[operand].Value ] = result
# i.e. `mov [ecx + edx*4 + 0x3000], eax`. Found mechanically -- every handler
# and its callees were scanned for a store whose displacement is 0x3000, the
# UserVars base inside SCRIPTINFO -- and now read from the `decoded` list in
# tools/ai_opcodes.json (every operand whose `how` is "dest"), not typed in
# here. Value: the operand indices holding destinations, in order. Almost all
# have ONE; 1191 CHECK_IF_PERSON_PREACHED_TO (0x0048e1ba -> 0x00490ed0) has
# three, and writes ops 1/2 only when op 0's result is non-zero.
static var QUERY_DEST: Dictionary = {}

# --- EvalField's pure constants (0x0048f350, cases 0x4a0..0x4de) -------------
# These are literal `return N` arms: the language's spell, person and building
# ids. They are the VM's, not the sim's. 1215 (INT_RECONVERSION) is the single
# index in 1000..1246 that lands on the switch's default arm and yields 0 --
# the community symbol table names it, the engine does not implement it.
const INTERNAL_CONST := {
	1184: 1, 1185: 2, 1186: 3, 1187: 4, 1188: 5, 1189: 6, 1190: 7, 1191: 8,
	1192: 9, 1193: 10, 1194: 11, 1195: 12, 1196: 13, 1197: 14, 1198: 15,
	1199: 16, 1200: 18,
	1201: 2, 1202: 3, 1203: 4, 1204: 5, 1205: 6, 1206: 7,
	1207: 1, 1208: 2, 1209: 3, 1210: 4, 1211: 5, 1212: 6, 1213: 7, 1214: 8,
	1215: 0,
	1216: 10, 1217: 11, 1218: 13, 1219: 14, 1220: 15, 1221: 16,
	1222: 0, 1223: 0, 1224: 0, 1225: 999,
	1243: 19, 1244: 17, 1245: 21, 1246: 20,
}
const INTERNAL_ATTR_LO := 1000       # INT_ATTR_* -> Attribs[index - 1000]
const INTERNAL_ATTR_HI := 1047       # `999 < i && i < 0x418` in the SET path
const INTERNAL_RANDOM := 1237        # INT_RANDOM_100
const INTERNAL_MAX := 1246           # `sub/cmp 0xf6/ja` bound
const ATTRIB_COUNT := 48             # cpatr Attribs[48]; stride 0x30 per player

# Runaway guards. The engine has none -- a malformed script hangs it. We stop
# and record a fault instead, which is what makes "all 58 run clean" a claim
# that could fail.
const STEP_LIMIT := 400000
const DEPTH_LIMIT := 64

# --- state ------------------------------------------------------------------
var codes: PackedInt32Array = PackedInt32Array()      # the token stream
var field_type: PackedInt32Array = PackedInt32Array()
var field_value: PackedInt32Array = PackedInt32Array()
var user_vars: PackedInt32Array = PackedInt32Array()  # $0..$63
var attribs: PackedByteArray = PackedByteArray()      # INT_ATTR_* 0..47
var player: int = 0
var version: int = 0
var codes_base: int = 0              # Fields[] offset; two files are short

var faults: PackedStringArray = PackedStringArray()
var halted := false
var steps := 0
var commands_run := 0
var pc := 0                          # word index; the engine's CurrentCode/2

var _sim: AISim = null
var _turn := 0
var _depth := 0

# COVERAGE MODE, for tests only. The schedule means a single turn reaches only
# the blocks whose mask matches it, and periods in the shipped scripts run up to
# 8192 turns -- so "it ran without faulting" would only ever be a claim about the
# statements that happened to be due. With this set, EVERY always enters its
# block and IF runs the ELSE arm as well as the THEN arm, which visits every
# statement in the file in one pass. Both substitutions leave the instruction
# pointer exactly where the skip they replace would have: `_exec_block` and
# `_skip_block` both finish one word past the matching '}'. It is NOT faithful
# execution and nothing but a test should set it.
var force_all_branches := false

static var _opcodes: Dictionary = {}
static var _names: Dictionary = {}
static var _loaded := false


# --- loading ----------------------------------------------------------------

static func load_tables(opcodes_path := "res://tools/ai_opcodes.json",
		symbols_path := "res://tools/symbols.json") -> bool:
	# The opcode table is the VM spec: arity and operand kind per command,
	# extracted from the jump table at 0x0048e770 by tools/extract_ai_opcodes.py.
	# Names come from the community compiler's reserved-word table and are
	# cosmetic -- the VM runs on numbers.
	if _loaded:
		return true
	if not FileAccess.file_exists(opcodes_path):
		return false
	var doc = JSON.parse_string(FileAccess.get_file_as_string(opcodes_path))
	if doc == null or not (doc is Dictionary):
		return false
	if int(doc["command_base"]) != CMD_BASE or int(doc["command_count"]) != CMD_COUNT:
		return false
	_opcodes = {}
	QUERY_DEST = {}
	for key in (doc["commands"] as Dictionary):
		var e: Dictionary = doc["commands"][key]
		if String(e["source"]) == "unimplemented" or e["arity"] == null:
			continue
		var kinds: Array = []
		for o in (e.get("operands", []) as Array):
			kinds.append(String(o["kind"]))
		# The decode (`decoded`, generated from DECODED in
		# tools/extract_ai_opcodes.py) says how the HANDLER reads each word the
		# CFG walk could not classify; where it has an answer it replaces the
		# walk's kind. A slot the walk classified has a null here.
		var dests: Array = []
		var dec = e.get("decoded", null)
		if dec is Array:
			for i in range((dec as Array).size()):
				var d = dec[i]
				if d == null:
					continue
				while kinds.size() <= i:
					kinds.append("unclassified")
				var how := String(d["how"])
				kinds[i] = how
				if how == "dest":
					dests.append(i)
		if not dests.is_empty():
			QUERY_DEST[int(key)] = dests
		_opcodes[int(key)] = {"arity": int(e["arity"]), "kinds": kinds}
	_names = {}
	if FileAccess.file_exists(symbols_path):
		var sym = JSON.parse_string(FileAccess.get_file_as_string(symbols_path))
		if sym is Dictionary:
			for key in (sym["tokens"] as Dictionary):
				_names[int(key)] = String(sym["tokens"][key])
	_loaded = true
	return true


static func opcode_table() -> Dictionary:
	return _opcodes


static func command_name(token: int) -> String:
	return String(_names.get(token, "TOKEN_%d" % token))


# Parse a raw cpscr###.dat. Returns null on a malformed file.
#
# Two campaign files are short (cpscr081 is 9,480 bytes, cpscr099 is 8,328), so
# Fields[] does not always start at 0x2000. It is located the way the
# disassembler does it: unused pool entries are 0x03-filled, the pool is 4,096
# bytes, so the end of the long 0x03 run minus 4,096 is the base.
static func parse(data: PackedByteArray, player_index := 0) -> RefCounted:
	var s = new()
	s.player = player_index
	var base := _find_pool_base(data)
	if base <= 0 or base + POOL_BYTES > data.size() or base % 2 != 0:
		return null
	s.codes_base = base
	s.codes = PackedInt32Array()
	s.codes.resize(base / 2)
	for i in range(base / 2):
		s.codes[i] = data.decode_u16(i * 2)
	s.field_type = PackedInt32Array()
	s.field_value = PackedInt32Array()
	s.field_type.resize(MAX_FIELDS)
	s.field_value.resize(MAX_FIELDS)
	for i in range(MAX_FIELDS):
		var off := base + i * 8
		s.field_type[i] = data.decode_u32(off)
		s.field_value[i] = data.decode_s32(off + 4)
	s.user_vars = PackedInt32Array()
	s.user_vars.resize(MAX_VARS)
	s.attribs = PackedByteArray()
	s.attribs.resize(ATTRIB_COUNT)
	s.version = s.codes[0] if s.codes.size() > 0 else -1
	return s


static func _find_pool_base(data: PackedByteArray) -> int:
	var best_lo := -1
	var best_hi := -1
	var i := 0
	var n := data.size()
	while i < n:
		if data[i] == 0x03:
			var j := i
			while j < n and data[j] == 0x03:
				j += 1
			if j - i >= 64 and (best_lo < 0 or j - i > best_hi - best_lo):
				best_lo = i
				best_hi = j
			i = j
		else:
			i += 1
	if best_hi >= 0:
		var base := best_hi - POOL_BYTES
		if base > 0 and base <= n - POOL_BYTES:
			return base
	return CODES_BYTES if n >= CODES_BYTES + POOL_BYTES else -1


# The attribute file for this player: cpatr###.dat, Attribs[48] at offset 0.
# Scripts read them as INT_ATTR_* and WRITE them with SET/INCREMENT/DECREMENT,
# so they are script-lifetime state, not constants.
func set_attribs(data: PackedByteArray) -> void:
	for i in range(mini(ATTRIB_COUNT, data.size())):
		attribs[i] = data[i]
	# StartingThings at +0x50 is a PLAYERTHINGS record — the same 56 bytes the
	# level header's first 56 are for player 0 (sim/LevelHeader.gd) — so a
	# computer player's building availability is +0x54/+0x58/+0x5c here.
	# DECODED: `FUN_00485e60` copies it (0x485f15, 0xe dwords) to
	# `0x96070a + 56*player`; GameAISim.set_start_record holds the whole record.
	# tools/dump_ai_scripts.py prints the same three words.
	if data.size() >= 0x60:
		buildings_available = data.decode_u32(0x54) | data.decode_u32(0x58) \
				| data.decode_u32(0x5c)


var buildings_available := 0

# --- THE ENGINE'S ATTRIBUTE START STATE (ai_worship_residue.md §6, B-AIW5) -----
# `FUN_00485660` zeroes each CPATR's 48 attribute bytes right after reading it
# (`rep stosd` at 0x4858b7), so the file's Attribs[] never reach the game; the
# AI init `FUN_00461d70` then sets exactly one: INT_ATTR_SPELL_DELAY (43) = 12
# (0x461dfd). Every other INT_ATTR_* starts 0 and the script SETs what it wants.
const ATTR_SPELL_DELAY := 43
const SPELL_DELAY_INIT := 12
# StartingThings: CPATR +0x50..+0x87, 56 bytes copied to the player's
# availability record (FUN_00485e60, 0x485f15).
const CPATR_RECORD_OFF := 0x50
const CPATR_RECORD_BYTES := 56


func engine_init_attribs() -> void:
	for i in range(attribs.size()):
		attribs[i] = 0
	attribs[ATTR_SPELL_DELAY] = SPELL_DELAY_INIT


# The record half of set_attribs, with the attributes left alone.
func set_cpatr_record(data: PackedByteArray) -> void:
	if data.size() >= 0x60:
		buildings_available = data.decode_u32(0x54) | data.decode_u32(0x58) \
				| data.decode_u32(0x5c)


# FUN_00485660 + FUN_00485e60: for computer player k (0 .. count-2) read CPATR
# number `numbers[k]` through `reader(number) -> PackedByteArray` (empty = the
# read failed). Returns the post-load state of the engine's per-player arrays:
# `attribs[4]` (always zero - player 0 and every k+1), `records[1..3]` (index
# 0..2 here: the 56-byte StartingThings record, zero when the read failed or
# the player does not exist) and `reads` [k, number] in order.
static func cpatr_load(numbers: Array, reader: Callable) -> Dictionary:
	var out := {"attribs": [], "records": [], "reads": []}
	for _p in range(4):
		var z := PackedByteArray()
		z.resize(ATTRIB_COUNT)
		out["attribs"].append(z)
	for k in range(3):
		var rec := PackedByteArray()
		rec.resize(CPATR_RECORD_BYTES)
		if k < numbers.size():
			var no := int(numbers[k])
			out["reads"].append([k, no])
			var data: PackedByteArray = reader.call(no)
			if data.size() >= CPATR_RECORD_OFF + CPATR_RECORD_BYTES:
				rec = data.slice(CPATR_RECORD_OFF, CPATR_RECORD_OFF + CPATR_RECORD_BYTES)
		out["records"].append(rec)
	return out


# ...and the same array read and written BY OFFSET, which is how the engine gets
# at it: `Attribs[48]` is not script state there at all, it is the global at
# `0x009607ea + 48 * player`, and `0x004e5fd0` (ATTACK) both reads six of them
# and ZEROES three others as a one-shot. The sim reaches them through
# `AISim.scripts`, so these two are the seam.
func attrib(index: int) -> int:
	if index < 0 or index >= attribs.size():
		return 0
	return int(attribs[index])


func set_attrib(index: int, value: int) -> void:
	if index >= 0 and index < attribs.size():
		attribs[index] = value & 0xff


# ---------------------------------------------------------------------------
# ScriptExec (0x0048c6b0). One call = one game turn for one computer player.
#
#     FieldList   = script + 0x2000
#     CurrentCode = script + 2          ; Codes[0] is the version and is SKIPPED
#     while token != SCRIPT_END: step past '{', run statements to '}', step past
#
# `game_turn` is the engine's global at 0x0089d188 -- the SAME variable
# INT_GAME_TURN reads and the one EVERY schedules against, which is why the
# schedule is a turn schedule and not a frame one.
func run_turn(sim: AISim, game_turn: int) -> bool:
	_sim = sim
	# The engine's per-player tables — `Attribs[48]` above all — are GLOBALS
	# indexed by the player, not fields of the script, so a task executor
	# reaches them without a script in sight. Registering here is what lets the
	# ATTACK task read AWAY_WARRIOR and clear DONT_GROUP_AT_DT.
	sim.register_script(player, self)
	_turn = game_turn
	steps = 0
	commands_run = 0
	_depth = 0
	halted = false
	if codes.size() < 2:
		_fault("script has no code")
		return false
	pc = 1
	var tok := _word(pc)
	while tok != T_SCRIPT_END and not halted:
		if not _budget():
			break
		pc += 1
		tok = _word(pc)
		while tok != T_END and not halted:
			if not _budget():
				break
			_statement()
			tok = _word(pc)
		if halted:
			break
		pc += 1
		tok = _word(pc)
	return not halted


# --- the statement loop, shared by ScriptExec and ExecuteBlock ---------------
#
# Every arm MUST advance `pc`. The engine's loop tail re-reads the token AT
# CurrentCode without advancing, so a statement that consumes nothing spins
# forever -- that is precisely what an unimplemented DO command does there.
# `_statement` therefore checks it moved, and calls that a stall.
func _statement() -> void:
	var before := pc
	var w := _word(pc)
	if w < T_ELSE:
		if w == T_IF:
			_if_stmt()
		elif w == 0:
			# 0x0048c735: a zero code word is not an error -- the VM writes
			# '}' over it and carries on, self-terminating a truncated stream.
			if pc >= 0 and pc < codes.size():
				codes[pc] = T_END
			return
		else:
			_fault("word %d at %d cannot start a statement" % [w, pc])
			return
	else:
		match w:
			T_EVERY:
				_every_stmt()
			T_DO:
				_do_stmt()
			T_SET, T_INCREMENT, T_DECREMENT:
				_set_stmt()
			T_MULTIPLY, T_DIVIDE:
				_muldiv_stmt()
			_:
				_fault("token %d at %d is not a statement" % [w, pc])
				return
	if pc == before and not halted:
		_fault("statement at %d consumed nothing (token %d)" % [before, w])


# IF: prefix condition, then a block, an optional ELSE block, then ENDIF.
# The false path does not jump to a stored address -- it brace-MATCHES forward,
# which is why the language needs no labels and why an unbalanced brace is
# unrecoverable.
func _if_stmt() -> void:
	var op := _word(pc + 1)
	pc += 1
	var result := 0
	if op >= T_GT and op <= T_LE:
		result = 1 if _eval_compare() else 0
	elif op == T_AND or op == T_OR:
		pc += 1
		var a := _eval_condition()
		var b := _eval_condition()
		if op == T_AND:
			result = 1 if (a != 0 and b != 0) else 0
		else:
			result = 1 if (a != 0 or b != 0) else 0
	# anything else: result stays 0 and pc stays on the operator, exactly as
	# the engine's switch default does.
	if result == 0 and not force_all_branches:
		_skip_block()
		if _word(pc) == T_ELSE:
			pc += 1
			_exec_block()
	else:
		_exec_block()
		if _word(pc) == T_ELSE:
			pc += 1
			if force_all_branches:
				_exec_block()
			else:
				_skip_block()
	pc += 1                              # past ENDIF


# ExecuteBlock (0x0048c980). Enter with pc AT the '{'.
func _exec_block() -> void:
	_depth += 1
	if _depth > DEPTH_LIMIT:
		_fault("block nesting deeper than %d at %d" % [DEPTH_LIMIT, pc])
		_depth -= 1
		return
	pc += 1
	var tok := _word(pc)
	while not halted:
		if tok == T_END:
			pc += 1
			break
		if not _budget():
			break
		_statement()
		tok = _word(pc)
	_depth -= 1


# The brace matcher the false branch uses. Enter with pc at the '{' (or, for
# the ELSE arm, wherever the engine left it); leave pc one word past the
# matching '}'.
func _skip_block() -> void:
	var depth := 0
	while not halted:
		if not _budget():
			return
		var t := _word(pc)
		if t == T_BEGIN:
			depth += 1
		elif t == T_END:
			depth -= 1
		pc += 1
		if depth == 0:
			return


# EVERY (0x0048c844) is a BITMASK test, not a modulo:
#
#     mask   = Fields[op1].Value                 ; read RAW, not via EvalField
#     offset = op2 present ? EvalField(op2) : 0
#     if ((GameTurn + playerIndex + offset) & mask) == 0 -> run the block
#
# so operand 1 is stored as `period - 1` and must be 2^k-1, and the player
# index staggers the players against each other. The listing prints mask+1.
func _every_stmt() -> void:
	var mask_idx := _word(pc + 1)
	pc += 2
	var offset := 0
	if _word(pc) != T_BEGIN:
		offset = _eval_field(_word(pc))
		pc += 1
	var mask := 0
	if mask_idx >= 0 and mask_idx < MAX_FIELDS:
		mask = field_value[mask_idx]
	if force_all_branches or ((_turn + player + offset) & mask) == 0:
		_exec_block()
	else:
		_skip_block()


# SET / INCREMENT / DECREMENT (0x0048ef00), 2 operands.
# The destination must be a USER_VAL or an INT_ATTR_*; anything else is a
# silent no-op in the engine, and is here too.
func _set_stmt() -> void:
	var op := _word(pc)
	var dest := _word(pc + 1)
	var src := _word(pc + 2)
	pc += 3
	var v := _eval_field(src)
	_store(dest, op, v)


# MULTIPLY / DIVIDE (0x0048ed90), 3 operands: dest, a, b.
# Divide by zero stores 0 -- an explicit arm in the engine, not a trap.
func _muldiv_stmt() -> void:
	var op := _word(pc)
	var dest := _word(pc + 1)
	var ai := _word(pc + 2)
	pc += 3
	var a := _eval_field(ai)
	var bi := _word(pc)
	pc += 1
	var b := _eval_field(bi)
	_store_direct(dest, op, a, b)


func _store(dest: int, op: int, v: int) -> void:
	if dest < 0 or dest >= MAX_FIELDS:
		return
	if field_type[dest] == USER_VAL:
		var slot := field_value[dest]
		if slot < 0 or slot >= MAX_VARS:
			return
		match op:
			T_SET:
				user_vars[slot] = _i32(v)
			T_INCREMENT:
				user_vars[slot] = _i32(user_vars[slot] + v)
			T_DECREMENT:
				user_vars[slot] = _i32(user_vars[slot] - v)
		return
	if field_type[dest] != INTERNAL_VAL:
		return
	var idx := field_value[dest]
	if idx < INTERNAL_ATTR_LO or idx > INTERNAL_ATTR_HI:
		return
	var a := idx - INTERNAL_ATTR_LO
	match op:
		T_SET:
			attribs[a] = v & 0xff
		T_INCREMENT:
			attribs[a] = (attribs[a] + v) & 0xff
		T_DECREMENT:
			attribs[a] = (attribs[a] - v) & 0xff


# MULTIPLY/DIVIDE store the same two destination kinds, but an attribute
# destination truncates BOTH factors to `char` before multiplying
# (`(char)iVar7 * local_4`), so that arithmetic is 8-bit where a user variable's
# is 32-bit. Divide by zero stores 0 on both paths.
func _store_direct(dest: int, op: int, a: int, b: int) -> void:
	if dest < 0 or dest >= MAX_FIELDS:
		return
	if field_type[dest] == USER_VAL:
		var slot := field_value[dest]
		if slot < 0 or slot >= MAX_VARS:
			return
		if op == T_MULTIPLY:
			user_vars[slot] = _i32(b * a)
		else:
			user_vars[slot] = 0 if b == 0 else _i32(a / b)
		return
	if field_type[dest] != INTERNAL_VAL:
		return
	var idx := field_value[dest]
	if idx < INTERNAL_ATTR_LO or idx > INTERNAL_ATTR_HI:
		return
	var at := idx - INTERNAL_ATTR_LO
	if op == T_MULTIPLY:
		attribs[at] = (_i8(b) * _i8(a)) & 0xff
	else:
		attribs[at] = 0 if b == 0 else (a / b) & 0xff


# --- DO ---------------------------------------------------------------------
#
# The dispatcher (0x0048cc60) steps onto the command token, computes
# `token - 1028`, rejects anything above 195 and jumps. 168 of the 196 slots
# have a handler; the other 28 are OPERAND keywords sharing the token space and
# reach the switch's default arm, which consumes nothing -- so an engine that
# hits one spins. Here that is a fault.
func _do_stmt() -> void:
	pc += 1
	var cmd := _word(pc)
	var info = _opcodes.get(cmd)
	if info == null:
		_fault("no handler for DO command %d (%s) at %d"
			% [cmd, command_name(cmd), pc])
		return
	var arity: int = info["arity"]
	var kinds: Array = info["kinds"]
	if pc + arity >= codes.size():
		_fault("DO %s at %d wants %d operands, %d words left"
			% [command_name(cmd), pc, arity, codes.size() - pc - 1])
		return
	var args: Array = []
	for i in range(arity):
		var raw := _word(pc + 1 + i)
		var kind: String = String(kinds[i]) if i < kinds.size() else "unclassified"
		args.append(_operand(raw, kind))
	pc += 1 + arity
	commands_run += 1
	if halted:
		return

	var name := command_name(cmd)
	if STATE_TOGGLES.has(cmd) and args.size() > 0:
		var w: int = args[0]["raw"]
		if w == T_ON:
			_sim.set_state(player, STATE_TOGGLES[cmd], true)
		elif w == T_OFF:
			_sim.set_state(player, STATE_TOGGLES[cmd], false)
	elif cmd == T_SET_ATTACK_VARIABLE and args.size() > 0:
		var d: int = args[0]["raw"]
		if d >= 0 and d < MAX_FIELDS:
			_sim.set_attack_variable(player, field_value[d])
	var result := int(_sim.command(player, cmd, name, args))
	if QUERY_DEST.has(cmd):
		var dests: Array = QUERY_DEST[cmd]
		for k in range(dests.size()):
			var at: int = dests[k]
			# 1191: ops 1/2 are written ONLY when op 0's result is non-zero
			# (0x00490ed0), and they carry their own values, not the result.
			var v := result
			if k > 0:
				if result == 0:
					break
				v = int(_sim.query_extra(player, cmd, k))
			if at < args.size():
				var slot_field: int = args[at]["raw"]
				if slot_field >= 0 and slot_field < MAX_FIELDS:
					var slot := field_value[slot_field]
					if slot >= 0 and slot < MAX_VARS:
						user_vars[slot] = _i32(v)


# One operand, decoded the way its handler reads it.
#   value  -> put through EvalField; the corpus says these are always pool
#             indices (< 1000) and never tokens.
#   enum   -> the handler compares the raw word against language tokens. Where
#             it also range-checks (BLUE..GREEN), a word outside the range
#             falls back to EvalField, which is what the else-branch does here.
#   other  -> handed over raw. The handler neither evaluates nor branches on
#             it, so evaluating it would be a side effect the engine does not
#             have (INT_RANDOM_100 advances a global seed).
func _operand(raw: int, kind: String) -> Dictionary:
	if kind == "value" or kind == "eval":
		return {"raw": raw, "kind": "value", "value": _eval_field(raw)}
	if kind == "symbol":
		# EvalField AND a switch on the raw symbol index (GIVE_PLAYER_SPELL,
		# REMOVE_PLAYER_THING): the arm is chosen by the symbol's NAME, so the
		# sim also needs the pool entry's own Value (`symbol`) and Type.
		var sym := -1
		var styp := -1
		if raw >= 0 and raw < MAX_FIELDS:
			sym = field_value[raw]
			styp = field_type[raw]
		return {"raw": raw, "kind": "symbol", "value": _eval_field(raw),
			"symbol": sym, "type": styp}
	if kind == "enum" or kind == "player":
		if raw >= T_IF:
			return {"raw": raw, "kind": "enum", "value": raw}
		return {"raw": raw, "kind": "enum", "value": _eval_field(raw)}
	# dest / token / raw_value / unclassified: handed over RAW. "dest" means the
	# handler stores through Fields[raw].Value without a Type check or an
	# EvalField; "token" that it compares the word against language tokens.
	return {"raw": raw, "kind": "raw" if kind in ["unclassified", "raw_value"] else kind,
		"value": raw}


# --- conditions -------------------------------------------------------------
#
# Prefix, always: operator first, then its two operands (or, for && and ||, two
# whole sub-conditions). 0x0048f060 and 0x0048f230 are the same grammar written
# twice; 0x0048f130 does the comparison.
func _eval_condition() -> int:
	var t := _word(pc)
	if t >= T_GT and t <= T_LE:
		return 1 if _eval_compare() else 0
	if t == T_AND or t == T_OR:
		pc += 1
		var a := _eval_condition()
		var b := _eval_condition()
		if t == T_AND:
			return 1 if (a != 0 and b != 0) else 0
		return 1 if (a != 0 or b != 0) else 0
	_fault("token %d at %d is not a condition operator" % [t, pc])
	return 0


func _eval_compare() -> bool:
	var op := _word(pc)
	var ai := _word(pc + 1)
	var bi := _word(pc + 2)
	pc += 3
	# left then right, in that order -- INT_RANDOM_100 makes the order visible.
	var a := _eval_field(ai)
	var b := _eval_field(bi)
	match op:
		T_GT:
			return a > b
		T_LT:
			return a < b
		T_EQ:
			return a == b
		T_NE:
			return a != b
		T_GE:
			return a >= b
		T_LE:
			return a <= b
	return false


# --- EvalField (0x0048f350) -------------------------------------------------
func _eval_field(idx: int) -> int:
	if idx < 0 or idx >= MAX_FIELDS:
		_fault("constant-pool index %d out of range at %d" % [idx, pc])
		return 0
	var t := field_type[idx]
	if t == CONSTANT_VAL:
		return field_value[idx]
	if t == USER_VAL:
		var slot := field_value[idx]
		if slot < 0 or slot >= MAX_VARS:
			return 0
		return user_vars[slot]
	if t != INTERNAL_VAL:
		return 0
	return _internal(field_value[idx])


func _internal(symbol: int) -> int:
	if symbol > INTERNAL_MAX:
		return 0                          # past the `ja` bound: default arm
	if symbol >= INTERNAL_ATTR_LO:
		if symbol <= INTERNAL_ATTR_HI:
			# `(&DAT_00960402)[i + player*0x30]`, read as an UNSIGNED byte.
			return attribs[symbol - INTERNAL_ATTR_LO]
		if symbol == INTERNAL_RANDOM:
			return _random_100()
		if INTERNAL_CONST.has(symbol):
			return INTERNAL_CONST[symbol]
		return _sim.internal(player, symbol)
	# Below 1000: the descriptor table at 0x005ae490. Two entries are marked
	# kind 99 and are exactly the two EvalField biases by player number --
	# index 1 lands on 2..5 (the four tribes' people counts) and index 6 on
	# 6..9 (the kill counts, blue reusing slot 6). Applying the bias HERE means
	# the sim is asked an unambiguous question.
	if symbol == 0:
		return _turn                      # INT_GAME_TURN == the EVERY counter
	var resolved := symbol
	if symbol == 1:
		resolved = 1 + (player + 1)
	elif symbol == 6:
		resolved = 6 + player
	return _sim.internal(player, resolved)


# INT_RANDOM_100, EvalField case 0x4d5. A 32-bit LCG followed by a rotate.
# The seed is a global the whole engine shares, so it lives on the sim.
func _random_100() -> int:
	# The step itself is `AISim.rng_next` — the seed is a GLOBAL the engine's
	# own game code draws from too (see the note there), so one implementation.
	return int(_sim.rng_next()) % 100


# --- helpers ----------------------------------------------------------------

func _word(i: int) -> int:
	if i < 0 or i >= codes.size():
		_fault("code index %d outside Codes[%d]" % [i, codes.size()])
		return T_SCRIPT_END
	return codes[i]


func _budget() -> bool:
	steps += 1
	if steps > STEP_LIMIT:
		_fault("ran %d steps without terminating" % STEP_LIMIT)
		return false
	return true


func _fault(msg: String) -> void:
	if halted:
		return
	faults.append(msg)
	halted = true


static func _i32(v: int) -> int:
	v = v & 0xffffffff
	return v - 0x100000000 if v >= 0x80000000 else v


static func _i8(v: int) -> int:
	v = v & 0xff
	return v - 0x100 if v >= 0x80 else v
