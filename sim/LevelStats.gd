extends RefCounted
# THE END-OF-LEVEL STATISTICS — what the results screen counts, and the
# arithmetic that lays it out. Decoded from popTB.exe (the 1.02 software build
# The playtester captured the screen from) with the D3D twins named; the reasoning lives
# in docs/formats/victory-and-endgame.md §F, this header only names addresses.
#
# THE STORE. Per player, twelve dwords at popTB 0x95235e + 0x30*player (D3D
# 0x969dc6), and one dword before them, 0x95235a (D3D 0x969dc2), the level
# timer. Three routines touch them and nothing else writes the array:
#
#   FUN_00426350(p)          zero p's twelve; timer = timeGetTime()
#   FUN_00426380(p, f, n)    stats[p][f] += n, unless p is 0xff (D3D FUN_0041b550)
#   FUN_004263b0(p, f, bit)  if !(stats[p][f] & 1<<bit): set it, stats[p][9]++
#                            (D3D FUN_0041b580; the Vault of Knowledge raid)
#   FUN_004263f0()           timer = now - timer        (pause/unpause toggles it)
#
# WHAT INCREMENTS EACH FIELD — every caller, enumerated by popcalls.py on
# 0x426380 / 0x4263b0 and the one inline `inc` (0x423d87):
#
#   0 Fights Won        melee teardown: stat(melee[+0x6b], 0, 1), the surviving
#                       tribe (0x439012, 0x43934c; D3D FUN_0041b550(+0x6b,0,1))
#   1 Fights Lost       a melee blow that empties a health bar: stat(victim
#                       owner, 1, 1) — per PERSON, not per fight (0x4c5de0,
#                       0x4c5e01 = D3D 0x4a3a71/0x4a3a92)
#   2 Tribes Destroyed  check_win_lose's elimination: stats[me][2]++ (0x423d87)
#   3 Followers Killed  person death, non-shaman: stat(+0xb0 killer, 3, 1)
#   4 Buildings Destroyed  EVERY building destroy credits its last attacker
#                       +0xaf: FUN_0042eb90 (the type-2 arm of the generic
#                       destroy FUN_004b1550 — so burn-downs and teardowns
#                       reach it too), the state-3 collapse FUN_004322b0 and
#                       the sink FUN_004323d0; all skip +0x14 & 0x40 and 0xff
#   5 Shaman Kills      shaman death: stat(+0xb0 killer, 5, 1)
#   6 Followers Lost    person death, non-shaman, owner != 0xff: stat(owner,6,1)
#   7 Buildings Lost    the owner, ONLY on the burn-down (FUN_00433e20), the
#                       damage-accumulator teardown (FUN_00434610) and the
#                       shell+building destroy FUN_004364a0 — NOT on a state-3
#                       collapse (shatter, drown) or a sink
#   8 Shaman Deaths     shaman death: stat(owner, 8, 1)
#   9 Vaults Raided     FUN_004263b0, from the PERMANENT Discovery grant only
#                       (D3D 0x4fb037 `ok && avail == 1`): one per NEW bit
#  10 raided spells     bit mask (kind 0xa), drawn as icons
#  11 raided buildings  bit mask (kind 0xb), drawn as icons
#
# The person-death arms are FUN_00500b80 (popTB; D3D FUN_004d5cf0): the
# shaman pair, then `if (owner != 0xff && !shaman)` the follower pair. The
# killer is never compared with the owner, so FRIENDLY FIRE COUNTS as an
# enemy follower killed — the same rule the kill matrix (People.gd) keeps.
#
# Why "Enemy Buildings Destroyed 2" when more fell after the win: a defeated
# tribe's buildings are torn down by FUN_0041b8b0's damage pour, and a building
# nobody ever hit carries +0xaf = 0xff, so its destroy credits nobody.

const PLAYERS := 4
const FIELDS := 12                       # 0x30 bytes per player

const FIGHTS_WON := 0
const FIGHTS_LOST := 1
const TRIBES_DESTROYED := 2
const FOLLOWERS_KILLED := 3
const BUILDINGS_DESTROYED := 4
const SHAMAN_KILLS := 5
const FOLLOWERS_LOST := 6
const BUILDINGS_LOST := 7
const SHAMAN_DEATHS := 8
const VAULTS_RAIDED := 9
const RAIDED_SPELLS := 10                # FUN_004263b0 kind 0xa
const RAIDED_BUILDINGS := 11             # FUN_004263b0 kind 0xb

# The row table, popTB 0x5a6a40: {s16 lang00 id, u8 field, u8 gap-before},
# ended by id 0. The gap rows start a new group with an extra [0x87aca1].
const ROWS := [
	[741, 0, 1], [742, 1, 0],
	[743, 2, 1], [744, 3, 0], [745, 4, 0], [746, 5, 0],
	[747, 6, 1], [748, 7, 0], [749, 8, 0],
	[750, 9, 1],
]

# Strings (lang00): 735 "Level Status", 736/737/738 Completed/Failed/On Going,
# 740 "Time Taken", 287 "Player", 248/249 the caption, 250 "Press Space Bar".
const LANG_LEVEL_STATUS := 735
const LANG_COMPLETED := 736
const LANG_FAILED := 737
const LANG_ON_GOING := 738
const LANG_TIME_TAKEN := 740
const LANG_PLAYER := 287
const LANG_LEVEL_COMPLETE := 248
const LANG_LEVEL_FAILED := 249
const LANG_PRESS_SPACE := 250

# FUN_004cf960(buf, level, 1): "%02d : %s" (u"%02d : %s" at 0x5a7654) with the
# level's name string — a switch on the level number, not a stride.
const LEVEL_NAME := {
	1: 610, 2: 640, 3: 647, 4: 653, 5: 660, 6: 663, 7: 667, 8: 671, 9: 674,
	10: 678, 11: 683, 12: 685, 13: 687, 14: 689, 15: 691, 16: 693, 17: 696,
	18: 698, 19: 700, 20: 706, 21: 708, 22: 712, 23: 714, 24: 716, 25: 718,
}

var stats := PackedInt32Array()
# [0x95235a]: while the clock RUNS it holds the start stamp (now - elapsed);
# while it is stopped it holds the elapsed time. FUN_004263f0 flips it.
var timer_ms := 0
var timer_running := true


func _init() -> void:
	stats.resize(PLAYERS * FIELDS)
	stats.fill(0)


# FUN_00426350(p): zero the player's twelve and stamp the clock.
func reset_player(p: int, now_ms: int) -> void:
	if p < 0 or p >= PLAYERS:
		return
	for f in range(FIELDS):
		stats[p * FIELDS + f] = 0
	timer_ms = now_ms
	timer_running = true


func reset_all(now_ms: int) -> void:
	for p in range(PLAYERS):
		reset_player(p, now_ms)


func get_stat(p: int, f: int) -> int:
	if p < 0 or p >= PLAYERS or f < 0 or f >= FIELDS:
		return 0
	return stats[p * FIELDS + f]


# FUN_00426380: `cmp al, 0xff ; je` — an unowned/unattributed player is no-op.
# The add is a 32-bit `add dword`, so it wraps like one.
func add(p: int, f: int, n := 1) -> void:
	if p < 0 or p >= PLAYERS or f < 0 or f >= FIELDS:
		return
	var i := p * FIELDS + f
	stats[i] = _wrap32(stats[i] + n)


# FUN_004263b0: the raid bit, counted once.
func raid(p: int, f: int, bit: int) -> void:
	if p < 0 or p >= PLAYERS or bit < 0 or bit > 31:
		return
	var i := p * FIELDS + f
	var m := 1 << bit
	if (stats[i] & m) != 0:
		return
	stats[i] = _wrap32(stats[i] | m)
	add(p, VAULTS_RAIDED, 1)


static func _wrap32(v: int) -> int:
	v = v & 0xffffffff
	return v - 0x100000000 if v >= 0x80000000 else v


# FUN_004263f0: `timer = now - timer`. Called by the PAUSE command (case 9 of
# FUN_0048b210, on both edges; D3D: FUN_0041b5c0 from op 10 of FUN_00479f00)
# — so paused time is not counted. The message box's pause is the same command
# 10 (FUN_004af640), so a box-up second is not counted either
# (Main._sync_box_clock).
func toggle_timer(now_ms: int) -> void:
	timer_ms = now_ms - timer_ms
	timer_running = not timer_running


func elapsed_ms(now_ms: int) -> int:
	return now_ms - timer_ms if timer_running else timer_ms


# The results line: ":  %2.2ld:%2.2ld:%2.2ld" (0x599f94) from FUN_004937f0's
# idiv chain — ms / 1000, then / 3600 and the remainder / 60, all signed.
static func hms(ms: int) -> Array:
	var s := _idiv(ms, 1000)
	var h := _idiv(s, 3600)
	s -= h * 3600
	var m := _idiv(s, 60)
	s -= m * 60
	return [h, m, s]


static func time_text(ms: int) -> String:
	var t := hms(ms)
	return ":  %02d:%02d:%02d" % [int(t[0]), int(t[1]), int(t[2])]


static func _idiv(a: int, b: int) -> int:
	# x86 idiv truncates toward zero.
	var q := absi(a) / absi(b)
	return -q if (a < 0) != (b < 0) else q


# --- the hooks, one per engine call site ------------------------------------

# FUN_00500b80's tail (D3D FUN_004d5cf0).
func on_person_death(owner: int, killer: int, is_shaman: bool) -> void:
	if is_shaman:
		add(owner, SHAMAN_DEATHS)
		add(killer, SHAMAN_KILLS)
	elif owner >= 0 and owner < PLAYERS:
		add(owner, FOLLOWERS_LOST)
		add(killer, FOLLOWERS_KILLED)


# Every building destroy: the attacker's credit; the owner's loss only on the
# burn-down / damage / shell teardown paths (see the header).
func on_building_destroyed(owner: int, attacker: int, owner_loss: bool) -> void:
	if owner_loss:
		add(owner, BUILDINGS_LOST)
	add(attacker, BUILDINGS_DESTROYED)


func on_blow_kill(victim_owner: int) -> void:
	add(victim_owner, FIGHTS_LOST)


func on_melee_over(winner: int) -> void:
	add(winner, FIGHTS_WON)


# check_win_lose (0x423d87): the LOCAL player's count, whoever did the killing.
func on_tribe_eliminated(me: int) -> void:
	add(me, TRIBES_DESTROYED)


# The Discovery grant (D3D 0x4fb037): kind 2 building -> field 11, kind 11
# spell -> field 10, and only for a PERMANENT (avail 1) grant.
func on_grant(tribe: int, grant_kind: int, gid: int, avail: int) -> void:
	if avail != 1:
		return
	if grant_kind == 11:
		raid(tribe, RAIDED_SPELLS, gid)
	elif grant_kind == 2:
		raid(tribe, RAIDED_BUILDINGS, gid)


# --- the knowledge boxes: FUN_00452dd0 at level load ------------------------
#
# (D3D FUN_0042cbc0(0), its one caller 0x42b4bd; oracle d13_disc_tally.) Every
# live 6/2 Discovery thing: kind +0x7c 2 (building) / 11 (spell), id +0x74 as
# `1 << (id & 31)`, avail +0x80. EVERY one goes into the ALL masks (D3D
# 0x96aa86 buildings / 0x96aa82 spells; popTB FUN_00452dd0's 0x95301e /
# 0x95301a) and avail 1 ones also into the PERMANENT masks (0x96aa8e /
# 0x96aa8a, popTB [0x953026] / [0x953022]). Two counts follow, popcounts over
# both kinds: ALL 0x96eacf (popTB 0x957067) and PERMANENT 0x96ead3 (popTB
# 0x95706b). The results screen draws `box_count` (the PERMANENT count) boxes
# but SQUEEZES them by `all_count` (0x493f89 / 0x523fa0's `idiv [0x96eacf]`),
# and the tally clears the spacing latch (0x89270f / popTB 0x87aca7) so that
# squeeze is computed once per level. A spell whose class word (0x5a80d0 +
# 62*id) is 2 — Armageddon 18, Bloodlust 20, Teleport 21 — also calls
# FUN_004c2fc0(id) (popTB FUN_00496f40): the panel's GUEST slot (slot 0 of
# FUN_004c2fe0's order) is
# that spell, the last one met in list order (`guest_spell`, -1 for none).
# Pass [{kind, gid, avail}] in the engine's list order (newest thing first),
# and the spell classes {id: class} for the guest test.
var box_spells := 0                      # [0x96aa8a] PERMANENT spells
var box_buildings := 0                   # [0x96aa8e] PERMANENT buildings
var box_count := 0                       # [0x96ead3]
var all_spells := 0                      # [0x96aa82] every Discovery's spell
var all_buildings := 0                   # [0x96aa86] ...and building
var all_count := 0                       # [0x96eacf]
var guest_spell := -1                    # [0x5d467c] when [0x5d4678] was raised


func set_knowledge(discoveries: Array, spell_class: Dictionary = {}) -> void:
	box_spells = 0
	box_buildings = 0
	all_spells = 0
	all_buildings = 0
	guest_spell = -1
	for d in discoveries:
		var gid := int(d.get("gid", 0)) & 0xff
		var bit := 1 << (gid & 31)
		var perm := int(d.get("avail", 0)) == 1
		var kind := int(d.get("kind", 0))
		if kind == 2:
			all_buildings |= bit
			if perm:
				box_buildings |= bit
		elif kind == 11:
			if int(spell_class.get(gid, 0)) == 2:
				guest_spell = gid
			all_spells |= bit
			if perm:
				box_spells |= bit
	box_count = _popcount(box_spells) + _popcount(box_buildings)
	all_count = _popcount(all_spells) + _popcount(all_buildings)


# The squeeze: the step between box origins, from the layout's icon gap and
# width and the panel's free width (0x523fa0: once per level, latched).
static func box_step(icon_gap: int, icon_w: int, avail: int, all_n: int) -> int:
	var istep := icon_gap + icon_w
	if all_n > 0 and avail < (all_n - 1) * istep + icon_w:
		@warning_ignore("integer_division")
		istep = avail / all_n               # idiv: truncating
	return istep


static func _popcount(m: int) -> int:
	var n := 0
	for i in range(32):
		if (m >> i) & 1:
			n += 1
	return n


# The icons the boxes hold, in the engine's order (FUN_004937f0 0x493f8f..):
# raided SPELLS first, bit 0 up, masked by the level's boxes; then BUILDINGS
# from bit 1. Each entry is ["spell"|"building", id]; the rest of the boxes
# hold sprite 1027, the `?`.
func raided_icons(me: int) -> Array:
	var out: Array = []
	var sp := get_stat(me, RAIDED_SPELLS)
	for b in range(0, 22):                   # the spell table runs 0x5a0ebe..0x5a13d5
		if ((sp >> b) & 1) and ((box_spells >> b) & 1):
			out.append(["spell", b])
	var bd := get_stat(me, RAIDED_BUILDINGS)
	for b in range(1, 20):                   # the building table 0x5a005e..0x5a05b7
		if ((bd >> b) & 1) and ((box_buildings >> b) & 1):
			out.append(["building", b])
	return out


# --- presentation arithmetic ------------------------------------------------

# The blink bytes: popTB 0x4ba7a6 stores ([0x88571c] / d) & 1 at
# [0x87ff1c + d + 1] for d = 1..7 every main-loop pass. [0x88571c] is the
# game-turn counter of the input stream (FUN_004a76b0 `inc` at 0x4a7a9f).
# The caption and the status word use d = 6 ([0x87ff23]); the results'
# "Press Space Bar" d = 4 ([0x87ff21]).
static func blink(counter: int, d: int) -> bool:
	return ((counter / d) & 1) != 0


# D3DPopTBUW.exe's own cases of the same formatter (FUN_004fe7e0, switch
# cases 28..39): an expansion map's campaign number and its lang00UW name id
# (5000 + string). Keyed by map number - 2000.
const UW_LEVEL_TITLE := {
	56: [2, 5003], 57: [5, 5006], 58: [6, 5007], 59: [11, 5012], 60: [1, 5002],
	61: [10, 5011], 62: [4, 5005], 63: [3, 5004], 72: [8, 5009], 74: [9, 5010],
	76: [12, 5013], 78: [7, 5008],
}


static func level_title(level: int, text: Callable) -> String:
	if UW_LEVEL_TITLE.has(level):
		var t: Array = UW_LEVEL_TITLE[level]
		return "%02d : %s" % [int(t[0]), String(text.call(int(t[1])))]
	if not LEVEL_NAME.has(level):
		return ""
	return "%02d : %s" % [level, String(text.call(int(LEVEL_NAME[level])))]


# FUN_00451b50 — the results panel's metrics, every number of it, from the
# font and two hfx sprites. `w_of` measures a string in the results font;
# a_w / a_h are that font's 'A'; tile = the box tile (16x16, hfx 1462);
# icon = the box sprite (hfx 1028, 36x43); hi = screen height > 220.
static func results_layout(w_of: Callable, a_w: int, a_h: int, tile: Vector2i,
		icon: Vector2i, hi: bool, text: Callable) -> Dictionary:
	var label_w := 0
	var n_rows := 0
	var n_gaps := 0
	for r in ROWS:
		label_w = maxi(label_w, int(w_of.call(String(text.call(int(r[0]))))))
		if int(r[2]) != 0:
			n_gaps += 1
		n_rows += 1
	label_w += int(w_of.call(":"))                       # 0x57c6f4
	var time_w := int(w_of.call(" 22:22:22 "))          # 0x57c6c4
	var icon_gap := a_w                                  # [0x87aca8]
	var icon_pad := a_w / 2 if hi else a_w / 2 + 2       # [0x87aca9]
	var top_pad := tile.y / 2 if hi else tile.y >> 2     # [0x87ac9d]
	var step := a_h - 1 if hi else (a_h * 14) / 16 + 1   # [0x87ac9f]
	var gap := (a_h * 5) / 16 + 2 if hi else 3           # [0x87aca1]
	var text_w := maxi(icon.x * 5 + a_w * 4, time_w + label_w) + tile.x * 2
	var text_h := icon.y + n_gaps * gap + (top_pad + icon_pad) * 2 \
		+ (n_rows + 4) * step + step / 2
	var cols := (text_w - 1 + tile.x) / tile.x
	var rows := (text_h - 1 + tile.y) / tile.y
	return {
		"text_w": text_w, "text_h": text_h,                 # [0x87ac8f], [0x87ac91]
		"cols": cols, "rows": rows,                         # [0x87aca5], [0x87aca6]
		"box_w": cols * tile.x, "box_h": rows * tile.y,     # [0x87ac8b], [0x87ac8d]
		"inset_x": (cols * tile.x - text_w) / 2,            # [0x87ac93]
		"inset_y": (rows * tile.y - text_h) / 2,            # [0x87ac95]
		"top_pad": top_pad, "label_x": tile.x,              # [0x87ac9d], [0x87ac97]
		"value_x": tile.x + label_w,                        # [0x87ac99]
		"step": step, "gap": gap,
		"icon_gap": icon_gap, "icon_pad": icon_pad,
	}
