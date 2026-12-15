extends RefCounted
#
# THE ROLLING DEMO — the title screen's attract mode. Everything DECODED about
# it is here and held to the exe: the playlist grammar (FUN_004b30e0), the
# playback state machine that walks it (0x4b3363 first start, 0x4b3da7 per
# turn), and the IDLE TRIGGER (0x45adb0 and its two twins in the menu frame
# functions 0x457a60 / 0x458130). docs/formats/leftover-files.md
# (rddata/rdmn001.dat), docs/formats/menu-system.md §11.
#
# What a GAME entry PLAYS is a replay - `RD<n>GM.DAT` (the snapshot), `GP`
# (the local player's orders) and `CP` (its camera), docs/formats/
# rolling-demo.md. The walk takes a `loader` Callable(game) -> bool, the seam
# the replay player plugs into (TitleScreen sets sim/RollingDemoReplay
# .available); with none the GAME step FAILS the way the engine's own does when
# the replay cannot be opened (0x4b3e22: `call 0x4b3ed0; test al,al; jnz` else
# BL = 1): the demo ENDS. Main plays the replay and calls next() at its end.

const MONTYPE_PREFIX := "MONTYPE_"
const TYPE_STOP := 1
const TYPE_RESTART := 2
const TYPE_GAME := 3
const TYPE_NAMES := {"STOP": TYPE_STOP, "RESTART": TYPE_RESTART, "GAME": TYPE_GAME}

# 0x45adbe..0x45ae0d: the idle clock `[0x749e00]` plus 0x2bf20 ms.
const IDLE_MS := 180000

const PLAYLIST_PATH := "res://gamedata/misc/rolling_demo.json"


# ---- the playlist: FUN_004b30e0 --------------------------------------------

# The grammar, line by line. The buffer is split on '\n'; per line: skip
# leading whitespace; ignore '#' lines; require the 8 bytes "MONTYPE_"
# (compared byte by byte, case-SENSITIVE); sscanf("%s %ld %ld") must convert
# all THREE fields; the word goes through _stricmp against GAME / STOP /
# RESTART and anything else is dropped. GAME keeps the first number as a byte
# (the replay number) and the second as a word (frames); STOP / RESTART keep
# neither. No bound is checked against the file's "Max 32 Entries" — the
# array is 32 x 4 bytes and nothing tests the count (0x98f66c..0x98f6eb).
# Returns [{type: int, game: int, frames: int}].
static func parse(text: String) -> Array:
	var out: Array = []
	for raw in text.split("\n"):
		var line := String(raw).lstrip(" \t\r\f\v")
		if line.is_empty() or line[0] == "#" or not line.begins_with(MONTYPE_PREFIX):
			continue
		# sscanf's whitespace: space, tab, CR, FF, VT
		var rest := line.substr(MONTYPE_PREFIX.length())
		for ws in ["\t", "\r", "\f", "\v"]:
			rest = rest.replace(ws, " ")
		var f2 := rest.split(" ", false)
		if f2.size() < 3:
			continue
		var a = _scan_long(String(f2[1]))
		var b = _scan_long(String(f2[2]))
		if a == null or b == null:
			continue
		var word := String(f2[0]).to_upper()
		if not TYPE_NAMES.has(word):
			continue
		var e := {"type": int(TYPE_NAMES[word]), "game": 0, "frames": 0}
		if word == "GAME":
			e["game"] = int(a) & 0xff
			e["frames"] = int(b) & 0xffff
		out.append(e)
	return out


# sscanf %ld: an optional sign then at least one digit (the rest is ignored).
static func _scan_long(s: String):
	var j := 0
	if j < s.length() and (s[j] == "+" or s[j] == "-"):
		j += 1
	var k := j
	while k < s.length() and s[k] >= "0" and s[k] <= "9":
		k += 1
	if k == j:
		return null
	return int(s.substr(0, k))


# RDDATA\RDMN001.DAT as the engine builds it (sprintf "RD%s%03d.%s").
static func playlist_name(n := 1) -> String:
	return "RDMN%03d.DAT" % n


static func replay_name(game: int, kind: String) -> String:
	return "RD%03d%s.DAT" % [game, kind]    # kind: GM snapshot, GP, CP


# The committed playlist (gamedata/misc/rolling_demo.json, converted from the
# real file) as the entry list the parser returns.
static func load_playlist() -> Array:
	var f := FileAccess.open(PLAYLIST_PATH, FileAccess.READ)
	if f == null:
		return []
	var d = JSON.parse_string(f.get_as_text())
	if not (d is Dictionary):
		return []
	var out: Array = []
	for e in (d as Dictionary).get("entries", []):
		out.append({"type": int(e.get("code", 0)), "game": int(e.get("game", 0)),
			"frames": int(e.get("frames", 0))})
	return out


# ---- the idle trigger: 0x45adb0 ---------------------------------------------

# Runs every frame of the front end. It fires when the menu is 0 or 1 (the
# title and the quit confirm), no game is open (`[0x89c66c] & 0x80` clear —
# always so on the title), and the clock has run PAST idle + 180000 ms
# (`add 0x2bf20; cmp ecx, now; jnc skip` — equality does not fire).
static func idle_fires(menu: int, game_open: bool, now_ms: int, idle_ms: int,
		limit_ms := IDLE_MS) -> bool:
	if game_open:
		return false
	if menu != 0 and menu != 1:
		return false
	return idle_ms + limit_ms < now_ms


# ---- what ends a playing demo ---------------------------------------------------

# The two input handlers registered at 0x5cdb98 / 0x5cdb9c. KEYS (FUN_004a9d90,
# 0x4aa088): while `[0x98f746] & 0x4010` (a replay is playing) any key PRESS -
# modifiers included, since their case only updates the shift byte and falls
# through - is swallowed, and when it is the ROLLING demo (`& 4`) not launched
# from state 3 it stops it: 0x4b2700, Turns Per Second restored from 0x98f712,
# 0x4b4770 -> 0x442a60(7), the front end. A release does nothing.
# BUTTONS (FUN_004aa1c0, 0x4aa338): the same test under the input lock
# `[0x89c669] & 0x10000000` (set by 0x4af0a0(0x20) when the replay opened), for
# the button events 0xf0..0xf2 pressed. Pointer MOTION never reaches either
# handler (DECODED): the DirectInput mouse pass (0x52cf6f..0x52d0b2) sums the
# X/Y offsets and hands them to FUN_0052d1e0, which clamps the cursor and runs
# the callback list 0xd05e58 slot 5 - whose only registrant is the pointer
# redraw 0x4fd590 (0x4fc9b0) - and posts nothing to the event queue 0xd05940;
# only the buttons (DIMOFS 0xc..0xf -> 0xf0..0xf2) are queued. So a moved mouse
# does not end the demo. The wheel is not one of the three buttons either.
static func cancels(event: InputEvent) -> bool:
	if event is InputEventKey:
		var k := event as InputEventKey
		return k.pressed and not k.echo
	if event is InputEventMouseButton:
		var m := event as InputEventMouseButton
		return m.pressed and m.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT,
			MOUSE_BUTTON_MIDDLE]
	return false


# ---- the playback state machine -----------------------------------------------

var entries: Array = []
var cursor := -1                 # 0x98f668, starts at -1
var count := 0                   # 0x98f669
var game := -1                   # the GAME entry now playing (-1: none)
var frames := 0                  # its frame limit (word +2)
var start_turn := 0              # 0x98f70a: the turn the entry began
var running := false
var steps: Array = []              # every step taken, for the suite and the harness
# Callable(game: int) -> bool. The replay player: true = it opened and loaded
# the replay (0x4b3ed0 returned non-zero). Default: none exists, so false.
var loader: Callable = Callable()
# Callable() -> Array: re-reads the playlist (the RESTART entry, 0x4b30e0).
var reparse: Callable = Callable()


func start(list: Array, now_turn := 0) -> bool:
	entries = list.duplicate(true)
	count = entries.size()
	cursor = -1
	running = true
	game = -1
	steps.clear()
	steps.append("start %d entries" % count)
	return _advance(now_turn)


# A GAME entry is over when its replay stops, or — frames > 1 only — when
# (turn - start) >> 4 > frames (0x4b3d57..0x4b3d75, a signed compare). With
# frames 0 or 1 (every shipped row is 0) that test never fires and the entry
# runs until the replay itself stops.
func entry_due(turn: int, replay_stopped: bool) -> bool:
	if not running or game < 0:
		return false
	if replay_stopped:
		return true
	if frames > 1:
		return ((turn - start_turn) >> 4) > frames
	return false


# One step of the per-turn advance (0x4b3da7..0x4b3e5c), called when the
# current entry is due.
func next(turn: int) -> bool:
	return _advance(turn)


func stop() -> void:
	if running:
		steps.append("stop")
	running = false
	game = -1


func _advance(turn: int) -> bool:
	# The engine loops at most `count` times: a STOP / failed GAME ends the
	# demo, a successful GAME or a RESTART that re-read the list ends the step.
	var guard := 0
	while guard < maxi(count, 1) + 1:
		guard += 1
		cursor += 1
		if cursor >= count:
			steps.append("end of list")
			stop()
			return false
		var e: Dictionary = entries[cursor]
		match int(e["type"]):
			TYPE_STOP:
				steps.append("STOP")
				stop()
				return false
			TYPE_RESTART:
				# Only with more than one entry (0x4b3dfe `cmp [0x98f669], 1; jle`),
				# else the step fails like a STOP (BL = 1).
				if count <= 1:
					steps.append("RESTART (single entry)")
					stop()
					return false
				var fresh: Array = reparse.call() if reparse.is_valid() else entries
				if fresh.is_empty():
					steps.append("RESTART (re-read failed)")
					stop()
					return false
				entries = fresh.duplicate(true)
				count = entries.size()
				cursor = -1
				game = -1
				steps.append("RESTART")
				# DECODED 2026-10-24: the re-parse FUN_004b30e0 sets the cursor
				# to -1 (0x4b311a) and then runs its OWN copy of this advance
				# loop (0x4b3341..0x4b3675: cursor++, the same STOP / RESTART /
				# GAME dispatch at 0x4b3389), so the first entry is opened
				# inside the RESTART itself; the caller's loop then ends
				# (0x4b3e42, "done"). Carrying straight on is that.
				continue
			TYPE_GAME:
				var n := int(e["game"])
				if loader.is_valid() and bool(loader.call(n)):
					game = n
					frames = int(e["frames"])
					start_turn = turn
					steps.append("GAME %d" % n)
					return true
				steps.append("GAME %d: replay unavailable" % n)
				stop()
				return false
			_:
				steps.append("unknown type %d" % int(e["type"]))
				stop()
				return false
	steps.append("no progress")
	stop()
	return false
