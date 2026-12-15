# The campaign — what carries from one level to the next.
#
# Decoded in docs/formats/objectives.md; every step below is the engine's.
#
#   NEW GAME   0x426B60   zero the 4,984-byte campaign block at 0x89A3A9 and
#                         seed its first two dwords from LEVLSPC2.DAT +0/+4:
#                         spell mask 0x4 (Blast), building mask 0x12 (Small
#                         Hut, Drum Tower)
#   LEVEL      0x485E60   copies the block into the running level block 0x96070A
#                         -- and 0x42CA12 then OVERWRITES it with the level's
#                         own .hdr (corrected 2026-10-20: this header used to
#                         say the CAMPAIGN's spells and buildings drive a
#                         level, which was wrong). The block's first 56 bytes
#                         are dead on the campaign path; see
#                         LevelHeader.apply_campaign_start and
#                         docs/formats/level-hdr-masks.md "Campaign level
#                         start". Only the Volcano / Angel of Death carry
#                         between levels 16-21 reads campaign state (`completed`).
#   EVERY 16   0x4E4F40   each of the level's three LEVLSPC2 slots is tested;
#   TURNS                 a satisfied one ORs `1 << bit` into the running spell
#                         or building mask, once (bit 9 + slot of 0x9608B2) --
#                         for THAT LEVEL ONLY: it does not carry forward
#   VICTORY    0x4860C0   the running masks go back into the campaign block
#
# Only objective type 1 — "tribe p1-1 has population 0" — is referenced by any
# shipped level; all eight types are DECODED (objectives.md "Type semantics")
# and built here, so a custom LEVLSPC2 row works as the engine's would. Types
# 3, 4, 5, 7 and 8 read inputs the caller hands in through `ctx` (satisfied).
#
# DEPARTURES, named:
#   * The engine copies 56 bytes of the block; only the four mask dwords
#     (+0x00..+0x0F) are carried here. The rest of the 56 is LOW in the doc.
#   * Persistence: the engine writes SAVGAM%02d.HDR. Ours is a ConfigFile at
#     user://campaign.cfg with the level number and the two masks.
#   * Which level comes next is the engine's own chooser (next_level,
#     FUN_00421500); the planet-select screen (ui/PlanetSelect.gd) can then
#     move the choice to any other selectable planet, as the engine's can.

const SAVE_PATH := "user://campaign.cfg"
# The harness's --save-dir (SaveGame.parse_args) moves both campaign files
# there too, so a save/load round trip never rewrites a player's progress.
static var file_dir := ""


static func default_path(uw: bool) -> String:
	if file_dir == "":
		return UW_SAVE_PATH if uw else SAVE_PATH
	return file_dir.path_join("campaign_uw.cfg" if uw else "campaign.cfg")


# A test points this somewhere else so it never touches a player's save.
var save_path := default_path(false)
const FIRST_LEVEL := 1
const LAST_LEVEL := 25

# THE UNDISCOVERED WORLDS CAMPAIGN (docs/formats/level-sets.md §7).
# DECODED order: D3DPopTBUW.exe's level-name formatter FUN_004fe7e0 gives each
# expansion level its own number, printed "%02d : %s" (0x5d9bf4) — the switch
# 0x4fe818 (index bytes 0x4fed20, jump table 0x4fec0c, cases 28..39) loads
# edi = number and esi = the lang00UW name id per level:
#   2060 -> 01 Aftermath (5002)    2056 -> 02 Lava Flow (5003)
#   2063 -> 03 Soul Survivor       2062 -> 04 World Wide Web
#   2057 -> 05 Human Shield        2058 -> 06 No Man's Land
#   2078 -> 07 Protection Racket   2072 -> 08 Prisons
#   2074 -> 09 Overshadowed        2061 -> 10 Fortress
#   2059 -> 11 L'Assassine         2076 -> 12 Natural Disaster
# which is also lang00UW's own order of the names (strings 2..13).
# OURS: the exe's New Game still enters state 10 with the base game's planet
# records (LEVLSPC2.DAT is shared and names levels 1..25), and how the retail
# expansion moves from one world to the next is not decoded — so ours plays
# the twelve in that numbered order, a win opening the next, with no screen
# between them. `level` is then the campaign NUMBER (1..12) and the masks
# keep the same bit = number convention; level_number() is the map's number.
const UW_ORDER := [60, 56, 63, 62, 57, 58, 78, 72, 74, 61, 59, 76]
const UW_SAVE_PATH := "user://campaign_uw.cfg"
const UW_DIR := "res://gamedata/levluw/"
# "levels" (the base campaign) or "levluw" (Undiscovered Worlds) — the
# LevelSets names. Recorded in the save and in a saved game's campaign block.
var set_name := "levels"
const OBJECTIVE_MASK := 0xf             # every 16 turns (0x4EC7A2)
const OBJECTIVE_FIRST := 0x10           # ...after turn 16

var level := FIRST_LEVEL
# The RULES this campaign plays under, fixed when it starts and recorded in its
# save (CLAUDE.md rule 5): "faithful" or "ascension". A new campaign takes the
# edition it was started under (Main passes `settings.edition`); Options'
# read-only Rules row shows it. Sim code reads it through Main.rules().
var rules := "faithful"
var spells := 0
var buildings := 0
var _start_spells := 0x4
var _start_buildings := 0x12
var _objectives: Array = []
var _levels: Array = []
var _fired := 0                         # bit k = slot k fired this level
# The HINTS-SHOWN word [0x0089b739] (docs/engine/messages.md, save-game.md
# +0x1390). It is part of the campaign block, so a hint is shown once per
# CAMPAIGN: a new game zeroes the block (FUN_00426b60), a save/load carries
# it, and level set-up FUN_0042c8f0 clears only HINT_LEVEL_BITS (and ours
# loses the 0x100 / 0x2000000 state bits, which are not hints).
var hints := 0
const HINT_LEVEL_BITS := 0x800000 | 0x4000000   # 0x42c9c8 / 0x42c9d2


func _init() -> void:
	var f := FileAccess.open("res://gamedata/objectives.json", FileAccess.READ)
	if f != null:
		var d = JSON.parse_string(f.get_as_text())
		if typeof(d) == TYPE_DICTIONARY:
			_objectives = d.get("objectives", [])
			_levels = d.get("levels", [])
			var st: Dictionary = d.get("campaign_start", {})
			_start_spells = int(st.get("spells", _start_spells))
			_start_buildings = int(st.get("buildings", _start_buildings))
	new_game()


# `with_rules`: the edition the new campaign is started under (CLAUDE.md rule
# 5 — the edition decides the RULES of every new campaign, and they are fixed
# for its whole run). Anything else reads as Faithful.
# Make this the Undiscovered Worlds campaign: its own progress file (the UW
# exe's MDSGAM files are separate from the base game's SAVGAM ones,
# uw-exe.md §5 item 3) and its own twelve levels. A fresh campaign.
func use_uw(path := "") -> void:
	set_name = "levluw"
	save_path = path if path != "" else default_path(true)
	new_game(rules)


func is_uw() -> bool:
	return set_name == "levluw"


func last_level() -> int:
	return UW_ORDER.size() if is_uw() else LAST_LEVEL


# The map's level number: 2060 for the UW campaign's first, n for base n.
func level_number(n := -1) -> int:
	var k := level if n < 0 else n
	if is_uw():
		return 2000 + int(UW_ORDER[clampi(k, 1, UW_ORDER.size()) - 1])
	return 2000 + k


func new_game(with_rules := "faithful") -> void:
	level = FIRST_LEVEL
	rules = "ascension" if with_rules == "ascension" else "faithful"
	spells = _start_spells
	buildings = _start_buildings
	_fired = 0
	hints = 0
	completed = 0
	opened = 1 << FIRST_LEVEL


func load_save() -> bool:
	var cf := ConfigFile.new()
	if cf.load(save_path) != OK:
		return false
	level = clampi(int(cf.get_value("campaign", "level", FIRST_LEVEL)),
		FIRST_LEVEL, last_level())
	spells = int(cf.get_value("campaign", "spells", _start_spells))
	buildings = int(cf.get_value("campaign", "buildings", _start_buildings))
	# An older save has no planet record: everything before its level was
	# won on the way there, and its level is open.
	completed = int(cf.get_value("campaign", "completed",
		((1 << level) - 1) & ~1))
	opened = int(cf.get_value("campaign", "opened", 1 << level))
	rules = String(cf.get_value("campaign", "rules", "faithful"))   # older saves: Faithful
	hints = int(cf.get_value("campaign", "hints", 0))               # older saves: none shown
	return true


func save() -> void:
	var cf := ConfigFile.new()
	cf.set_value("campaign", "level", level)
	cf.set_value("campaign", "spells", spells)
	cf.set_value("campaign", "buildings", buildings)
	cf.set_value("campaign", "completed", completed)
	cf.set_value("campaign", "opened", opened)
	cf.set_value("campaign", "rules", rules)
	cf.set_value("campaign", "hints", hints)
	cf.set_value("campaign", "set", set_name)
	DirAccess.make_dir_recursive_absolute(save_path.get_base_dir())
	cf.save(save_path)


func level_file(n := -1) -> String:
	if is_uw():
		return UW_DIR + "levl%d.dat" % level_number(n)
	return "res://gamedata/levl20%02d.dat" % (level if n < 0 else n)


func start_level() -> void:
	_fired = 0
	hints &= ~HINT_LEVEL_BITS            # FUN_0042c8f0, the only per-level clear


func slots_for(n := -1) -> Array:
	# OURS: LEVLSPC2.DAT's slots belong to the base campaign's 25 planets
	# (levluw/ ships the same file); no UW level is wired to one.
	if is_uw():
		return []
	var want := level if n < 0 else n
	for row in _levels:
		if int(row.get("level", 0)) == want:
			return row.get("slots", [])
	return []


# 0x4E5030, check_objective (jump table 0x4E54C0). `pop.call(tribe)` is
# player[+0x91D]. `ctx` carries the other inputs, each optional:
#   "kills":     Callable(tribe) -> int, killed_by_human[tribe] (0x9608aa + 2t)
#   "buildings": Array of the LOCAL player's buildings in list order (player
#                [+0x885]), each {"state", "subtype", "gx", "gy"} (cells)
#   "capacity":  Callable(subtype) -> int, typerec[+0x20] as the game runs it
#   "wild":      int, the wild-man count [0x89bc76]
#   "flags":     int, the running record's +0x08 word (0x9608b2); bit 3 is
#                "a guard or attack was ordered" (0x433069)
func satisfied(index: int, pop: Callable, players: int, me := 0, ctx := {}) -> bool:
	if index < 0 or index >= _objectives.size():
		return false
	var o: Dictionary = _objectives[index]
	var p1 := int(o.get("p1", 0))
	var p2 := int(o.get("p2", 0))
	var p3 := int(o.get("p3", 0))
	match int(o.get("type", 0)):
		1:
			var t := p1 - 1                      # p1 is 1-based
			return t >= 0 and int(pop.call(t)) == 0
		2:
			return _enemies_dead(pop, players)
		3:
			# 0x4e511d: the words at record +2, +4, ... for players 1..n-1,
			# summed; `cmp p1, sum; jg fail` — signed, sum >= p1.
			var kills: Callable = ctx.get("kills", Callable())
			var sum := 0
			if kills.is_valid():
				for i in range(1, players):
					sum += int(kills.call(i)) & 0xffff
			return p1 <= sum
		4:
			return gather_at(p1, p2, p3, ctx.get("buildings", []),
				ctx.get("capacity", Callable()))
		5:
			# 0x4e52e4: type 2, and the wild-man counter [0x89bc76] is 0.
			return _enemies_dead(pop, players) and int(ctx.get("wild", 0)) == 0
		6:
			return int(pop.call(me)) >= p1
		7:
			# 0x4e53bd: type 2, and record +0x08 bit 3 clear.
			return _enemies_dead(pop, players) and (int(ctx.get("flags", 0)) & 8) == 0
		8:
			# 0x4e5433: operating buildings (state 2) of subtype p1, count >= p2.
			var n := 0
			for b in ctx.get("buildings", []):
				if int(b.get("state", 0)) == STATE_OPERATING and int(b.get("subtype", 0)) == p1:
					n += 1
			return p2 <= n
		_:
			return false


# Players 1 .. n-1 all at population 0 (0x4e52e9 / 0x4e53c2 walk 0x89e74a,
# player 1's +0x91d, stride 0xc65, [0x96eac0] - 1 times).
static func _enemies_dead(pop: Callable, players: int) -> bool:
	for i in range(1, players):
		if int(pop.call(i)) != 0:
			return false
	return true


const STATE_OPERATING := 2              # building +0x2c == 2
const SUBTYPE_DRUM_TOWER := 4


# Type 4, 0x4e5187..0x4e52e3: `p1` packs a point in HALF-cells (low byte x,
# high byte y); each operating building's own half-cell is `(pos >> 8) & 0xfe`
# = 2 * cell. A building counts when both wrapped distances (|d| folded at
# 0x80 to 0x100 - |d|) are <= 2 * p3; the sum of the counted buildings'
# capacities (typerec +0x20) must reach p2 AND one of them must be a Drum
# Tower (subtype 4). (The engine also publishes the sum to [0x89c691] and
# raises [0x89cf12] / [0x89cf13] for a display whose reader is not traced.)
static func gather_at(p1: int, p2: int, p3: int, blds: Array, capacity: Callable) -> bool:
	var tx := p1 & 0xff
	var ty := (p1 >> 8) & 0xff
	var reach := 2 * p3
	var sum := 0
	var drum := false
	for b in blds:
		if int(b.get("state", 0)) != STATE_OPERATING:
			continue
		var bx := (2 * int(b.get("gx", 0))) & 0xfe
		var by := (2 * int(b.get("gy", 0))) & 0xfe
		var dx := absi(bx - tx)
		if dx > 0x80:
			dx = 0x100 - dx
		if dx > reach:
			continue
		var dy := absi(by - ty)
		if dy > 0x80:
			dy = 0x100 - dy
		if reach < dy:
			continue
		var st := int(b.get("subtype", 0))
		if st == SUBTYPE_DRUM_TOWER:
			drum = true
		if capacity.is_valid():
			sum += int(capacity.call(st)) & 0xff
	return drum and p2 <= sum


# The every-16-turns pass. Returns the grants made this call, each
# {kind, bit, name}; the caller ORs them into the running level and the panel.
func evaluate(turn: int, pop: Callable, players: int, me := 0, ctx := {}) -> Array:
	var out: Array = []
	if (turn & OBJECTIVE_MASK) != 0 or turn <= OBJECTIVE_FIRST:
		return out
	var slots := slots_for()
	for k in range(slots.size()):
		if (_fired >> k) & 1:
			continue
		var s: Dictionary = slots[k]
		if not satisfied(int(s.get("objective", -1)), pop, players, me, ctx):
			continue
		_fired |= 1 << k
		out.append({"kind": String(s.get("reward_kind", "")),
			"bit": int(s.get("reward_bit", 0)),
			"name": s.get("reward_name", null)})
	return out


# The "New spell: ..." caption of one evaluate() grant, "" for a grant that
# names nothing the player is shown. Only "spell" and "building" rewards carry
# a name; the header-word rewards (levels 8 and 12 slots, kind
# "header_word_0x34") have reward_name null, and String(null) is an
# invalid-call script error. Main's grant loop announces only a non-empty one.
static func grant_message(g: Dictionary) -> String:
	var kind := String(g.get("kind", ""))
	if kind != "spell" and kind != "building":
		return ""
	var nm = g.get("name", null)
	if nm == null:
		return ""
	return "New %s: %s" % [kind, String(nm).replace("_", " ").capitalize()]


# 0x4860C0. The running masks go back, and the campaign moves on — to the
# planet the engine's own chooser picks (next_level below).
func on_victory(running_spells: int, running_buildings: int) -> void:
	spells = running_spells
	buildings = running_buildings
	completed |= 1 << level
	var n := next_level(true)
	if n > 0:
		level = n


# THE PLANET CHOOSER — popTB FUN_00421500 (D3D FUN_00412960), run when a level
# is left: on the exit command after the results (packet 0x4a ->
# FUN_0040d210(0x36) -> FUN_00421500(0)) and straight from Quit Level
# (param 1). It marks the planets that become selectable and returns the one
# the planet-select screen opens on ([0x664b9c]). The campaign is NOT a line:
#
#   1..15    the first uncompleted level after this one, up to 16; reaching
#            16 opens all four of 16..19 (`|= 4` on four records, 0x421622)
#   16..19   the four-way branch: each scanned planet opens as it is passed;
#            the first uncompleted one is taken; all done -> 20
#   20, 21   20 needs 16 and 17 done, 21 needs 18 and 19 — else back to 16
#   22..24   the first uncompleted from here to 25
#   25       the end: Journey's End is won, [0x884bfd] |= 0x80000 and the
#            credits (state 12) — returned here as -1
#
# and after any of it, 20 opens once 16 and 17 are done and 21 once 18 and 19
# are (0x42189a..0x4218d2). A LOSS takes the first uncompleted level of all
# 25 — the one just lost, on a linear run (FUN_00421500's `won == 0` arm,
# which first plays FMV\pop3mask.tgq when param is 0 — every loss, no first-time
# flag; ui/ExitClips.gd plays it, Main._leave_level calls that).
#
# Per level the engine keeps a 0xa4-byte record at 0x8828fd + 0xa4*level:
# bit 2 `|= 4` is OPENED; FUN_0041a7a0 counts `& 5` as selectable, and the
# completed test is FUN_0041a7c0 -> FUN_0040d760, `test byte [0x8829a1 +
# 164*s], 1` -> 3 / 0 — bit 0 of the SAME byte (DECODED; D3D twin 0x485e40
# tests 0x89a409 + 164*s, the slot's +0x08, set by the victory's
# `or byte [0x9608b2], 1` at 0x41903e and saved by 0x4860c0; save-game.md
# 2.1). Ours: two bit masks, bit = level.
var completed := 0
var opened := 1 << FIRST_LEVEL

func is_completed(n: int) -> bool:
	return (completed >> n) & 1 == 1


func is_selectable(n: int) -> bool:
	return n >= FIRST_LEVEL and n <= last_level() \
		and (is_completed(n) or ((opened >> n) & 1) == 1)


func _open(n: int) -> void:
	opened |= 1 << n


# OURS, Undiscovered Worlds: a straight line (see UW_ORDER). A win takes the
# first unwon level after this one, -1 once the twelfth is won; a loss the
# first unwon level of all twelve (the one just lost, on a linear run).
func _next_uw(won: bool) -> int:
	var n := last_level()
	var from := level + 1 if won else FIRST_LEVEL
	for k in range(from, n + 1):
		if not is_completed(k):
			_open(k)
			return k
	if won:
		return -1
	_open(n)
	return n


func next_level(won: bool) -> int:
	if is_uw():
		return _next_uw(won)
	var pick := -1
	if not won:
		for n in range(FIRST_LEVEL, LAST_LEVEL + 1):
			if not is_completed(n):
				pick = n
				break
		if pick < 0:
			pick = LAST_LEVEL
		_open(pick)
	else:
		var cur := level
		if cur >= LAST_LEVEL:
			return -1                                 # the credits, state 12
		var again := true
		while again:
			again = false
			if cur >= 1 and cur <= 15:
				var n := cur
				var found := false
				while n < 16:
					n += 1
					if not is_completed(n):
						found = true
						break
				if found:
					_open(n)
					if n == 16:
						for k in range(16, 20):
							_open(k)
					pick = n
				else:
					cur = 16
					again = true
			elif cur >= 16 and cur <= 19:
				var found := false
				for n in range(16, 20):
					_open(n)
					if not is_completed(n):
						pick = n
						found = true
						break
				if not found:
					cur = 20
					again = true
			elif cur == 20 or cur == 21:
				var n := -1
				for k in range(20, 22):
					if not is_completed(k):
						n = k
						break
				if n < 0:
					cur = 22
					again = true
				elif (n == 20 and (not is_completed(16) or not is_completed(17))) \
						or (n == 21 and (not is_completed(18) or not is_completed(19))):
					cur = 16
					again = true
				else:
					pick = n
			else:
				for k in range(cur, 26):
					if not is_completed(k):
						pick = k
						break
				if pick < 0:
					pick = LAST_LEVEL
				_open(pick)
	if is_completed(16) and is_completed(17):
		_open(20)
	if is_completed(18) and is_completed(19):
		_open(21)
	return pick
