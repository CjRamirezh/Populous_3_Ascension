extends SceneTree
# What the campaign's computer players ACTUALLY ASK FOR.
#
#   tools/ai_census.sh [turns]
#
# Two counts per command, and the whole point is that they disagree:
#
#   STATIC   how many times the command appears in the scripts' code, across
#            all 58 campaign scripts, read off the disassembler's own listings
#            (`gamedata/ai/cpscr###.dat.txt`, written by tools/dump_ai_scripts.py).
#            This is what docs/formats/ai-scripts.md's "first ones worth
#            implementing" list was built from.
#   DYNAMIC  how many times it EXECUTES when the script is actually run for
#            `turns` turns against the real seam (sim/GameAISim.gd).
#
# A command can be written 1,502 times and run twice, because it sits behind an
# `IF` that is false in the opening minutes; another can be written eight times
# and run hundreds, because it sits inside an `EVERY 2`. Implementing in static
# order would therefore be implementing in the wrong order — the dynamic column
# is what a player would feel first, and the static column is what the campaign
# leans on over a whole level.
#
# THE WORLD THE SCRIPTS SEE IS STATED, NOT HIDDEN. Branch coverage depends on
# the answers, so a census against an empty world would only ever exercise the
# "I have nothing" arm. This runs a modest tribe — the shape of a level's first
# minute — and prints it in the header so the numbers can be read for what
# they are.

const AIScript := preload("res://sim/AIScript.gd")
const GameAISim := preload("res://sim/GameAISim.gd")
const People := preload("res://sim/People.gd")
const Person := preload("res://sim/Person.gd")

const AI_DIR := "res://gamedata/ai"

# The world every script is run against. Small, mixed, and the same for all of
# them, so the dynamic column compares like with like.
const TRIBE := {
	Person.M_PERSON_BRAVE: 12,
	Person.M_PERSON_WARRIOR: 4,
	Person.M_PERSON_RELIGIOUS: 2,
}
const MANA := 0.35

# `[0x0089d161]`, the engine's turns per second at the default game speed.
const TURNS_PER_SECOND := 12


func _init() -> void:
	var turns := 500
	var blue := false
	# --legacy-attribs: the pre-2026-10-21 start state, the CPATR's 48 attribute
	# bytes loaded as INT_ATTR_*. The engine zeroes them (0x4858b7) and starts
	# only SPELL_DELAY = 12 (B-AIW5); that is the default now. Kept so the
	# before/after of that departure can be re-measured.
	var legacy := false
	# --json <path>: per-script {command: executions} for diffing two runs.
	var json_path := ""
	var per_script := {}
	var sigs := {}
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if args[i] == "--turns" and i + 1 < args.size():
			turns = int(args[i + 1])
		elif args[i] == "--blue":
			blue = true
		elif args[i] == "--legacy-attribs":
			legacy = true
		elif args[i] == "--json" and i + 1 < args.size():
			json_path = args[i + 1]

	if not AIScript.load_tables():
		printerr("no tools/ai_opcodes.json")
		quit(1)
		return

	var dir := DirAccess.open(AI_DIR)
	if dir == null:
		printerr("no ", AI_DIR)
		quit(1)
		return

	var scripts: Array = []
	for f in dir.get_files():
		if f.begins_with("cpscr") and f.ends_with(".dat"):
			scripts.append(f)
	scripts.sort()

	var dynamic := {}          # name -> executions
	var dyn_levels := {}       # name -> {level: true}
	var static_uses := {}      # name -> occurrences in the listings
	var stat_levels := {}
	var internals := {}        # symbol -> times asked
	var int_levels := {}
	# token -> executions of a command that ALLOCATES A TASK SLOT in the engine
	# and does not here, i.e. how much INT_CP_FREE_ENTRIES over-reports.
	var missed_tasks := {}
	var took_tasks := 0        # ...and how many slots we DID take
	# ...and WHY an ATTACK took none, which is a different question again.
	var attack_why := {}
	var faulted: Array = []
	var ran := 0

	for f in scripts:
		var level: String = f.substr(5, 3)
		# --- static: the disassembler's own listing ---
		var listing := "%s/%s.txt" % [AI_DIR, f]
		if FileAccess.file_exists(listing):
			for line in FileAccess.get_file_as_string(listing).split("\n"):
				var name: String = _do_name(line)
				if name == "":
					continue
				static_uses[name] = int(static_uses.get(name, 0)) + 1
				if not stat_levels.has(name):
					stat_levels[name] = {}
				stat_levels[name][level] = true

		# --- dynamic: actually run it ---
		var sc = AIScript.parse(FileAccess.get_file_as_bytes("%s/%s" % [AI_DIR, f]), 1)
		if sc == null:
			continue
		var atr := "%s/cpatr%s.dat" % [AI_DIR, level]
		if legacy:
			if FileAccess.file_exists(atr):
				sc.set_attribs(FileAccess.get_file_as_bytes(atr))
		else:
			sc.engine_init_attribs()
			if FileAccess.file_exists(atr):
				sc.set_cpatr_record(FileAccess.get_file_as_bytes(atr))
		# THE SCRIPT'S OWN LEVEL, so COUNT_PEOPLE_IN_MARKER counts around the
		# marker positions that script was written against rather than around
		# an invented table. A level names its script in header byte +89, so
		# the mapping is inverted here.
		var lvl = _level_for(level)
		# THE SCRIPT'S OWN LEVEL'S TERRAIN, for the same reason as its markers:
		# GET_HEIGHT_AT_POS reads the altitude UNDER a marker, so a synthetic
		# flat world would answer 0 everywhere and measure the command as
		# useless. Loaded WITHOUT `recenter_on_land`, because `lvl.markers`
		# here are file-frame too and the two have to agree. Loaded FIRST,
		# because where the tribes stand is now decided against it.
		var wld = _world_for(level)
		var home: Vector2i = _base_cell(lvl, wld, Vector2i(-1, -1))
		var sim = GameAISim.new()
		sim.people = _tribe(home)
		sim.buildings = _estate(home, _base_cell(lvl, wld, home), blue)
		sim.constants = _constants()
		sim.markers = lvl.markers if lvl != null else []
		sim.world = wld
		sim.spell_charges = lvl.spell_charges if lvl != null else PackedByteArray()
		sim.mana_of = func(_p: int) -> float: return MANA
		if sim.has_method("census_arm_empty"):
			sim.census_arm_empty()
		for t in range(turns):
			# The spell buckets leak before the script runs, exactly as
			# `0x004615f0` does ahead of ScriptExec at 0x0046167f. Nothing
			# script-visible reads them, so this is expected to move the census
			# by zero — which is the point of running it here rather than
			# asserting the zero from the decode alone.
			sim.bucket_drain(int(sc.player))
			sc.run_turn(sim, t)
			# The engine steps ONE task slot per player per turn (0x004623e0),
			# alongside the script — on 62 turns in 64, behind the two
			# `test .., 0x3f` gates whose phase is the player's own index.
			# Without this the census allocates task slots that are never
			# stepped and never freed, so INT_CP_FREE_ENTRIES would decay to 0
			# and stay there — a harness artefact wearing the shape of a
			# finding.
			sim.tick_tasks(int(sc.player), t)
			if sim.has_method("building_census"):
				sim.building_census()
		ran += 1
		if not sc.faults.is_empty():
			faulted.append("%s: %s" % [level, sc.faults[0]])
		for sym in sim.internal_counts:
			internals[sym] = int(internals.get(sym, 0)) \
				+ int(sim.internal_counts[sym])
			if not int_levels.has(sym):
				int_levels[sym] = {}
			int_levels[sym][level] = true
		for token in sim.unmodelled_task_allocs:
			missed_tasks[int(token)] = int(missed_tasks.get(int(token), 0)) \
				+ int(sim.unmodelled_task_allocs[token])
		took_tasks += int(sim.task_allocs_taken)
		for k in sim.attack_outcomes:
			attack_why[k] = int(attack_why.get(k, 0)) \
				+ int(sim.attack_outcomes[k])
		# A finer signature than command counts (which hide a changed branch that
		# runs the same commands): what the script READ, which tasks the seam took,
		# how ATTACK ended, what the brain started, and the final attributes.
		sigs[level] = {
			"internals": sim.internal_counts.duplicate(),
			"tasks_taken": int(sim.task_allocs_taken),
			"attack": sim.attack_outcomes.duplicate(),
			"brain_starts": sim.brain_starts.duplicate() if "brain_starts" in sim else {},
			"construct": sim.construct_outcomes.duplicate() if "construct_outcomes" in sim else {},
			"attribs": sc.attribs.hex_encode(),
		}
		per_script[level] = {}
		for token in sim.command_counts:
			per_script[level][AIScript.command_name(int(token))] = int(sim.command_counts[token])
		for token in sim.command_counts:
			var name: String = AIScript.command_name(int(token))
			dynamic[name] = int(dynamic.get(name, 0)) \
				+ int(sim.command_counts[token])
			if not dyn_levels.has(name):
				dyn_levels[name] = {}
			dyn_levels[name][level] = true

	if json_path != "":
		var f := FileAccess.open(json_path, FileAccess.WRITE)
		f.store_string(JSON.stringify({"commands": per_script, "sig": sigs}))
		f.close()
	print("=== AI command census ===")
	# THE HORIZON IN SECONDS, because "200 turns" reads as "a while" and is
	# 16.7 of them. The engine runs 12 turns a second at the default game speed
	# (`[0x0089d161]`, and 1000/it into `[0x005cd930]` at 0x004a5590), and 198
	# of the campaign's 470 `EVERY` blocks have a period of 512 turns or more —
	# so a 200-turn census never lets 216 `EVERY` sites come due even once, and
	# reports the commands behind them as dead.
	print("%d scripts, %d turns each = %.0f s of game time at %d turns/s"
		% [ran, turns, float(turns) / float(TURNS_PER_SECOND),
			TURNS_PER_SECOND])
	print("world = %d braves / %d warriors / %d preachers, mana %.2f, "
		% [TRIBE[Person.M_PERSON_BRAVE], TRIBE[Person.M_PERSON_WARRIOR],
			TRIBE[Person.M_PERSON_RELIGIOUS], MANA]
		+ "%d buildings over %d tribes"
			% [_estate(Vector2i(40, 40), Vector2i(56, 40), blue).count(),
				3 if blue else 2]
		+ ("  (--blue: BLUE has an estate too)" if blue else ""))
	if not faulted.is_empty():
		print("FAULTS: ", ", ".join(faulted))
	else:
		print("no faults")

	print("\n--- by EXECUTIONS (what runs, and so what a player feels first)")
	_table(dynamic, dyn_levels, static_uses, 25)

	print("\n--- written but NEVER EXECUTED in %d turns" % turns)
	var never: Array = []
	for name in static_uses:
		if not dynamic.has(name):
			never.append([int(static_uses[name]), name])
	never.sort_custom(func(a, b): return a[0] > b[0])
	var line := PackedStringArray()
	for i in range(mini(20, never.size())):
		line.append("%s(%d)" % [never[i][1], never[i][0]])
	print("  %d commands: %s" % [never.size(), ", ".join(line)])

	# THE TASK QUEUE, AS A NUMBER. Fourteen commands allocate one of the ten
	# slots at `player+0x74`; this seam runs the executor for one of them. Every
	# other execution is a slot the engine would have taken and we did not, so
	# INT_CP_FREE_ENTRIES reads high by exactly this much traffic.
	print("\n--- the TASK SLOTS (INT_CP_FREE_ENTRIES is 10 minus these)")
	var mrows: Array = []
	var mtotal := 0
	for token in missed_tasks:
		mrows.append([int(missed_tasks[token]), int(token)])
		mtotal += int(missed_tasks[token])
	mrows.sort_custom(func(a, b): return a[0] > b[0])
	var mline := PackedStringArray()
	for r in mrows:
		mline.append("%s(%d, type %d)" % [AIScript.command_name(r[1]), r[0],
			int(GameAISim.TASK_TYPE_FOR_COMMAND[r[1]])])
	print("  %d slots actually taken, %d asked for and not taken"
		% [took_tasks, mtotal])
	print("  %s" % ", ".join(mline) if not mline.is_empty() else "  none")
	# WHY an ATTACK took no slot. Without this the line above reads "0 slots
	# taken" whether the executor is missing, the STATE_ bit is off, MAX_ATTACKS
	# is spent, or the tribe being attacked does not exist in this world — and
	# those are four different findings. Three of the four are properties of the
	# census's own synthetic world, which is the trap this file already fell into
	# three times.
	var arows: Array = []
	for k in attack_why:
		arows.append("%s(%d)" % [k, int(attack_why[k])])
	arows.sort()
	print("  ATTACK outcomes: %s"
		% (", ".join(arows) if not arows.is_empty() else "never issued"))

	print("\n--- by STATIC uses (what the campaign leans on over a whole level)")
	_table(static_uses, stat_levels, dynamic, 15)

	# THE QUESTIONS, and whether we can answer them. This is the actionable
	# list: an internal we answer with 0 does not merely lose a number, it
	# sends the script down the wrong ARM of an IF, so every command behind
	# that arm never runs and never appears in the census above. Fixing the
	# internals is therefore what unlocks the commands, not the other way
	# round — which is the opposite of the order the static list suggests.
	print("\n--- the INTERNALS the scripts read (a=answered, 0=always zero)")
	var rows: Array = []
	for sym in internals:
		rows.append([int(internals[sym]), int(sym)])
	rows.sort_custom(func(a, b): return a[0] > b[0])
	var unanswered := 0
	var unanswered_reads := 0
	for i in range(rows.size()):
		var sym: int = rows[i][1]
		var answered := _answered(sym)
		if not answered:
			unanswered += 1
			unanswered_reads += int(rows[i][0])
		if i < 20:
			print("  %8d  symbol %-5d %s  %2d levels  %s"
				% [rows[i][0], sym, "a" if answered else "0",
					int((int_levels.get(sym, {}) as Dictionary).size()),
					_symbol_note(sym)])
	print("  %d of %d distinct symbols are unanswered, %d of %d reads"
		% [unanswered, rows.size(), unanswered_reads,
			_total(internals)])
	quit(0)


# Does `sim/GameAISim.gd` model this symbol today? Kept as one predicate so
# the census cannot drift from the seam without somebody noticing.
func _answered(sym: int) -> bool:
	if sym >= 2 and sym <= 5:
		return true                       # tribe populations
	if sym == GameAISim.INT_MY_MANA:
		return true
	if GameAISim.SPELL_COST_CONSTANT.has(sym):
		return true
	if sym == GameAISim.INT_CP_FREE_ENTRIES:
		return true
	if sym >= GameAISim.PEOPLE_BASE \
			and sym < GameAISim.PEOPLE_BASE + 5 * GameAISim.PEOPLE_PER_TRIBE:
		return true
	if sym >= GameAISim.BUILDINGS_BASE \
			and sym < GameAISim.BUILDINGS_BASE + 5 * GameAISim.BUILDINGS_PER_TRIBE:
		return true
	# The kill matrix, answered from `sim/People.gd`. Symbol 6 stays
	# UNANSWERED on purpose: it is the descriptor's kind-99 bias marker, so
	# the engine returns 0 there too and there is nothing to model. Marking a
	# hole "answered" would be the census flattering the seam.
	if sym > GameAISim.LOW_KILLS_BASE and sym < GameAISim.LOW_KILLS_BASE + 4:
		return true
	if sym >= GameAISim.KILLS_BY_ME_BASE and sym < GameAISim.KILLS_BY_ME_BASE + 4:
		return true
	if sym >= GameAISim.MY_KILLED_BY_BASE \
			and sym < GameAISim.MY_KILLED_BY_BASE + 4:
		return true
	return false


func _symbol_note(sym: int) -> String:
	if sym >= 2 and sym <= 5:
		return "tribe population"
	if sym >= 6 and sym <= 9:
		return "killed_by_human[tribe]"
	if sym == GameAISim.INT_MY_MANA:
		return "INT_MY_MANA"
	if sym >= 1049 and sym <= 1065:
		return "M_SPELL_*_COST"
	if sym >= GameAISim.BUILDINGS_BASE and sym <= 1145:
		return "building count"
	if sym >= GameAISim.PEOPLE_BASE and sym <= 1175:
		return "person count"
	if sym >= 1176 and sym <= 1183:
		return "kill matrix, both ends"
	if sym >= 1226 and sym <= 1236:
		return "vehicles / CP_FREE_ENTRIES"
	if sym >= 1238 and sym <= 1242:
		return "shaman defenders, camera, shield cost"
	return "?"


func _total(d: Dictionary) -> int:
	var n := 0
	for k in d:
		n += int(d[k])
	return n


# A listing line's DO command name, or "" if the line is not one. The
# disassembler writes `DO <NAME>(...)` — matching on the keyword rather than
# on a column keeps this working if the listing's indentation changes.
func _do_name(line: String) -> String:
	var t := line.strip_edges()
	if not t.begins_with("DO "):
		return ""
	var rest := t.substr(3).strip_edges()
	var cut := rest.length()
	for i in range(rest.length()):
		var c := rest[i]
		if c == "(" or c == " ":
			cut = i
			break
	return rest.substr(0, cut)


func _table(counts: Dictionary, levels: Dictionary, other: Dictionary,
		limit: int) -> void:
	var rows: Array = []
	for name in counts:
		rows.append([int(counts[name]), String(name)])
	rows.sort_custom(func(a, b): return a[0] > b[0])
	for i in range(mini(limit, rows.size())):
		var name: String = rows[i][1]
		print("  %6d  %-28s  %2d levels   other column %d"
			% [rows[i][0], name, int((levels.get(name, {}) as Dictionary).size()),
				int(other.get(name, 0))])


# THE WORLD THIS HARNESS SHOWED THE SCRIPTS WAS EMPTIER THAN IT LOOKED, and
# that is why an earlier run concluded "answering the spell costs changed
# nothing". `sim.buildings` was never assigned, so all EIGHTY building-count
# symbols answered 0 and the outer guards closed before anything downstream
# could be reached. Assigning it is not on its own the fix, though — an empty
# `Buildings` answers 0 just as a null one does. The world has to HAVE
# buildings, and a rival tribe to have them too, or the census measures a
# script talking to an empty planet.
func _estate(home := Vector2i(40, 40), rival := Vector2i(56, 40),
		blue := false):
	var Buildings = load("res://sim/Buildings.gd")
	var bs = Buildings.new()
	if not bs.has_data():
		return bs
	# A modest base each for the AI player (1) and a rival (2), on the models
	# the level files actually use. Ids are arbitrary and local to the census.
	#
	# WHERE THEY STAND USED TO BE A FIXED BLOCK AT (40..54, 40) and that was
	# fine while nothing read a building's POSITION — the building-count symbols
	# filter on owner and subtype only, so none of their numbers move with this.
	# `NAV_CHECK` does read positions: it asks whether the asking player's base
	# can reach a building of the target tribe over land, and against a block of
	# cells picked out of the air that question is being asked of a world where
	# the enemy's huts are in the sea. Each tribe now stands on one of the
	# LEVEL'S OWN markers — the same rule `_tribe` already uses for the people,
	# and no more of a decode than that one is.
	var plots: Array = [[1, home], [2, rival]]
	# --blue: give BLUE — the human, and the tribe 44 of the campaign's levels
	# aim their ATTACK at — an estate as well. OFF BY DEFAULT, because it moves
	# the sixteen `INT_B_BUILDING_*` symbols off zero and that changes numbers
	# nothing here is trying to measure. It exists because a census with no
	# blue in it cannot answer `NAV_CHECK BLUE`, which is 9 of the 11
	# NAV_CHECK scripts' FIRST question, and the flag is how that fact can be
	# measured without destabilising the default instrument. Blue shares the
	# rival's plot rather than getting a third marker: nothing here reads two
	# buildings' relative positions, only which landmass each stands on.
	if blue:
		plots.append([0, rival])
	var id := 1
	for spec in plots:
		var owner := int(spec[0])
		var at: Vector2i = spec[1]
		var k := 0
		for e in ESTATE:
			for n in range(int(e[1])):
				bs.register(id, String(e[0]), at.x + (k % 4) - 1,
					at.y + (k / 4) - 1, 0, int(e[2]), owner)
				id += 1
				k += 1
	return bs


# model, how many, subtype. Small huts and one of each trainer — the shape of
# a base a few minutes in, which is the state most of the campaign's `IF`s were
# written to read.
const ESTATE := [
	["obj145", 4, 1],
	["obj141", 1, 3],
	["obj137", 1, 5],
	["obj129", 1, 7],
]


# constant.dat, so the spell costs the census quotes are the ones the game
# quotes. Loaded once and shared.
var _consts = null


func _constants():
	if _consts == null:
		var GameConstants = load("res://sim/GameConstants.gd")
		_consts = GameConstants.new()
		_consts.load_file()
	return _consts


# The tribe stands ON one of the level's own markers. STATED, not hidden: a
# script counts its people around markers it placed them near, so a tribe
# parked at an arbitrary cell would answer 0 to every marker query and the
# census would measure the command as useless. Marker 1 is the convention here
# — an arbitrary choice among the level's own positions, not a decode.
func _tribe(home: Vector2i):
	var ppl = People.new()
	for subtype in TRIBE:
		for i in range(int(TRIBE[subtype])):
			ppl.spawn(subtype, 1, home.x + (i % 5) - 2, home.y + (i / 5) - 2)
	return ppl


# Where a tribe stands: the level's first marker (from id 1) that is not the
# origin, is not `avoid`, and STANDS ON LAND. Two rules, and the second is new:
# a tribe at sea is not a state the engine can produce — a person cannot stand
# there and `Buildings.register` cannot found a hut there — and `NAV_CHECK`
# reads these positions, so a base in the water answers "unreachable" about a
# world that could never exist. The land test changes nothing for the four
# campaign levels the census actually finds (all four first markers were
# already dry); it is what stops the SECOND marker landing in the sea, which it
# does in three of them.
func _base_cell(lvl, wld, avoid: Vector2i) -> Vector2i:
	var fallback := Vector2i(40, 40) if avoid.x < 0 else Vector2i(56, 40)
	if lvl == null:
		return fallback
	var first_any := fallback
	var seen_any := false
	for i in range(1, lvl.markers.size()):
		var m: Vector2i = lvl.markers[i]
		if m == Vector2i.ZERO or m == avoid:
			continue
		if not seen_any:
			first_any = m
			seen_any = true
		if wld != null and wld.is_land(m.x, m.y):
			return m
	# No dry marker: keep the old behaviour rather than inventing a cell.
	return first_any


# level header -> the script it names. Built once, inverted.
var _by_script := {}


func _level_for(script_num: String):
	_build_level_index()
	return _by_script.get(script_num, null)


# script key -> the `levl####` stem, so the header's level can also produce its
# terrain.
var _by_script_file := {}


func _build_level_index() -> void:
	if not _by_script.is_empty():
		return
	var LevelHeader = load("res://sim/LevelHeader.gd")
	var d := DirAccess.open("res://gamedata")
	if d == null:
		return
	for f in d.get_files():
		if not (f.begins_with("levl") and f.ends_with(".hdr")):
			continue
		var lh = LevelHeader.new()
		if lh.load_header("res://gamedata/" + f):
			var key := "%03d" % int(lh.ai_script)
			if not _by_script.has(key):
				_by_script[key] = lh
				_by_script_file[key] = f.get_basename()


var _worlds := {}


func _world_for(script_num: String):
	if _worlds.has(script_num):
		return _worlds[script_num]
	_build_level_index()
	var World = load("res://sim/World.gd")
	var w = World.new()
	var stem: String = String(_by_script_file.get(script_num, ""))
	if stem != "":
		# Altitudes only, and NO recentring — see the call site.
		w.load_level("res://gamedata/%s.dat" % stem)
	_worlds[script_num] = w
	return w
