extends RefCounted
#
# THE BATTLE ALARM — an enemy seen from one of the local player's manned
# towers. docs/engine/decodes/battle_alarm.md (DECODED 2026-11-14,
# D3DPopTB.exe; oracles battle_alarm_spot / battle_alarm_turn).
#
# Three globals and a dead fourth, all reset at level set-up (FUN_004f0de0):
#   [0x89c6a1]  the ALERT map word, (x cell * 2) | (y cell * 2) << 8; -1 = none
#   [0x8922dc]  the SPOTTED person (the "first fighter")
#   [0x89c6a5]  a countdown, 0x60 turns from the latest sighting
#   [0x8922e0]  the "second fighter" — written only with 0 (four resets), so
#               its test in the turn (state 2 and +0xa6) never runs. Not kept.
#
# SPOT — FUN_004da2a0, the person think's epilogue (0x4d3b5a), owned people
# only, and only on a turn whose own counter `+0x2e & 0xf` is 0:
#   if the person is not already the spotter, is not listening (0x17), his
#   owner is not the local player, the local player's tower SEES his cell
#   (cell +0xb bit local+4, TowerCoverage.seen_by), he is not fighting (0x19
#   melee, 0x1d duel), the local player is not allied to him, a spy is not
#   passing as the local tribe (unless the local tribe's SPY tower covers him,
#   cell +0xf bit local), and he is not invisible:
#       spotter = him; countdown = 0x60; alert word = his cell.
#   Then (every person through this hook, spotter or not, unless listening):
#   a SPY on a cell some tribe other than his own sees, inside tribe i's
#   spy-tower cover (i < the header's player count), passing as i — or with
#   his disguise still counting down and i his own tribe — and not invisible,
#   drops the disguise (+0xb2 = owner << 6, Spy.unmask).
#
# TURN — FUN_004f0e00, turn step 16 (turn_order.md): the spotter dead, fighting
# or listening ends the alarm; else the countdown runs down and ends it at 0.
# While a word stands, the drum: sound event 0x23 (SND_EVENT_FIGHT_ALARM,
# `fgtalarm`), flags 1 (global, centre, no distance law), on turns with
# `turn & 0x1f` in {0, 28, 24, 20} if the local player's WARRIOR tower covers
# the alert cell (cell +0xc bit local+4), else only on `& 0x1f == 0` and only
# when no instance of event 0x23 is still live (`[0x5ad10d]`, the event row's
# +0x09 live count). The live-count test belongs to the audio side; `turn()`
# reports it as `needs_idle`.
#
# SPACE (key row 0x5d65e0, action 0x59, 0x4abd0d) flies the camera to the word
# (FUN_00417ca0(&{(x2 & 0xfe) << 8, (y2 & 0xfe) << 8}, -1, 0): the cell
# CORNER, bearing kept, the eased flight) and clears the word — only the word:
# the spotter and the countdown stand, so the same intruder raises nothing new
# until the countdown has dropped him. The B key (event 0xbf, 0x4ad2e9) clears
# the word too. Both are Main's (`_alarm_space`, `_sound_alarm`).

const Person = preload("res://sim/Person.gd")
const Spy = preload("res://sim/Spy.gd")
const Alliances = preload("res://sim/Alliances.gd")

const COUNTDOWN := 0x60                  # 0x4da422
const SOUND_EVENT := 0x23                # 0x4f0f29 / 0x4f0f4b
const SOUND_FLAGS := 1                   # global
const STATE_LISTEN := 0x17
const STATE_MELEE := 0x19
const STATE_DUEL := 0x1d
const SPY := 5

var word := -1                           # [0x89c6a1]
var spotter = null                       # [0x8922dc]
var countdown := 0                       # [0x89c6a5]

# Wired by Main: TowerCoverage (seen_by / spy_cloaked / warrior_covered), the
# local player [0x89c6f0] and the header's player count [0x96eabf].
var coverage = null
var local := 0
var players := 4

var raised := 0                          # sightings stored (diagnostics)


# FUN_004f0de0, level set-up.
func reset() -> void:
	word = -1
	spotter = null
	countdown = 0


func active() -> bool:
	return word >= 0


# The alert cell, or (-1, -1).
func cell() -> Vector2i:
	return word_cell(word)


static func word_cell(w: int) -> Vector2i:
	if w < 0:
		return Vector2i(-1, -1)
	return Vector2i((w & 0xfe) >> 1, (w >> 9) & 127)


# 0x4da42c..0x4da454: ((x >> 8) & 0xfe) | ((y >> 8) & 0xfe) << 8.
static func word_of(x: int, y: int) -> int:
	return ((x >> 8) & 0xfe) | (((y >> 8) & 0xfe) << 8)


# The point SPACE flies to: 0x4abd16..0x4abd4f, (byte & 0xfe) << 8 per axis.
static func space_point(w: int) -> Vector2i:
	return Vector2i((w & 0xfe) << 8, ((w >> 8) & 0xfe) << 8)


# The person's engine position (+0x3d / +0x3f); a cell-quantised walker stands
# at his cell centre.
static func pos_of(p: Dictionary) -> Vector2i:
	if p.has("px") and p.has("py"):
		return Vector2i(int(p["px"]) & 0xffff, int(p["py"]) & 0xffff)
	return Vector2i((int(p["gx"]) & 127) * 512 + 256, (int(p["gy"]) & 127) * 512 + 256)


func _seen(t: int, c: Vector2i) -> bool:
	return coverage != null and coverage.seen_by(t, c)


func _spy_cover(t: int, c: Vector2i) -> bool:
	return coverage != null and coverage.spy_cloaked(t, c)


static func _invisible(p: Dictionary) -> bool:
	return (int(p.get("flags2", 0)) & Person.FLAG2_INVISIBLE) != 0


# FUN_004da2a0. True when this call stored a sighting (the routine's al).
func spot(p: Dictionary) -> bool:
	if (int(p.get("phase", 0)) & 0xf) != 0:              # 0x4da2ad
		return false
	var owner := int(p.get("owner", -1))
	var pos := pos_of(p)
	var c := Vector2i((pos.x >> 9) & 127, (pos.y >> 9) & 127)
	var hit := false
	if not is_same(spotter, p):                           # 0x4da2b7
		var state := int(p.get("state", 0))
		if state == STATE_LISTEN or owner < 0 or owner > 3:
			return false                                  # 0x4da2c3 / 0x4da2d4
		hit = _sighting(p, owner, state, c)
	elif owner < 0 or owner > 3:                          # 0x4da4eb
		return false
	_unmask_pass(p, owner, c)
	return hit


# 0x4da30f..0x4da454.
func _sighting(p: Dictionary, owner: int, state: int, c: Vector2i) -> bool:
	if owner == local or not _seen(local, c):
		return false
	# (+0x0e & 1, 0x4da33e: set only by the creature code, never a person.)
	if state == STATE_MELEE or state == STATE_DUEL:
		return false
	if Alliances.allied(local, owner):                    # 0x4da35c..0x4da39c
		return false
	if int(p.get("subtype", 0)) == SPY:                   # 0x4da3a2
		var b := Spy.b2(p)
		var low := b & 0x3f
		var passes_local: bool
		if low != 0:
			passes_local = local == owner
		else:
			passes_local = (b >> 6) == local
		if passes_local:
			# 0x4da3e8: only the cover of a tower holding a SPY sees through.
			var t := owner if low != 0 else (b >> 6)
			if not _spy_cover(t, c):
				return false
	if _invisible(p):                                     # 0x4da414
		return false
	spotter = p
	countdown = COUNTDOWN
	var pos := pos_of(p)
	word = word_of(pos.x, pos.y)
	raised += 1
	return true


# 0x4da45a..0x4da4de (and its twin 0x4da522..0x4da5a1 for the spotter).
func _unmask_pass(p: Dictionary, owner: int, c: Vector2i) -> void:
	var others := false
	for t in range(4):
		if t != owner and _seen(t, c):
			others = true
			break
	if not others:
		return
	for i in range(clampi(players, 0, 4)):
		if not _spy_cover(i, c) or int(p.get("subtype", 0)) != SPY:
			continue
		var b := Spy.b2(p)
		if (b & 0x3f) != 0:
			if owner != i:
				continue
		elif (b >> 6) != i:
			continue
		if _invisible(p):
			continue
		Spy.unmask(p)


static func _gone(p) -> bool:
	if not (p is Dictionary):
		return true
	return bool(p.get("dead", false))


# FUN_004f0e00. `turn` is the game turn [0x89d188], already counted.
# Returns {"beat": bool, "warrior": bool, "needs_idle": bool}: play event 0x23
# when beat, and when needs_idle only if no instance of it is live.
func turn(game_turn: int) -> Dictionary:
	if spotter != null:
		var st := int(spotter.get("state", 0)) if spotter is Dictionary else 0
		if _gone(spotter) or st == STATE_MELEE or st == STATE_DUEL or st == STATE_LISTEN:
			reset()
	if countdown != 0:
		countdown -= 1
		if countdown <= 0:
			reset()
	var out := {"beat": false, "warrior": false, "needs_idle": false}
	if word < 0:
		return out
	var m := game_turn & 0x1f
	var war: bool = coverage != null and coverage.warrior_covered(local, cell())
	out["warrior"] = war
	if war:
		out["beat"] = m == 0 or m == 28 or m == 24 or m == 20
	else:
		out["beat"] = m == 0
		out["needs_idle"] = true
	return out


# SPACE / B: the word only.
func clear_word() -> void:
	word = -1


# The play decision for one `turn()` result, given event 0x23's live count
# (0x4f0f37..0x4f0f47: the uncovered beat waits for the last one to end).
static func drum_plays(out: Dictionary, live_count: int) -> bool:
	if not bool(out.get("beat", false)):
		return false
	return not bool(out.get("needs_idle", false)) or live_count == 0
