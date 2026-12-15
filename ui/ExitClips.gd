extends RefCounted
#
# THE MOVIES THAT PLAY WHEN A LEVEL IS LEFT. The planet chooser — popTB
# FUN_00421500, D3D FUN_00412960 — opens with two calls of the same EA player
# the boot logo uses (0x49cc80, args 1, 0, 0, [0x895db5]); docs/formats/
# victory-and-endgame.md F.7:
#
#   * `test byte [0x89c664], 2` is the WON bit (level state bit 25).
#   * WON: 0x4129b4 — when the level just played is 24 (`cmp edi, 0x18`) play
#     "FMV\outro.tgq", then pick the next planet. Level 25 goes to the credits
#     instead (0x4129d1) and every other level plays nothing.
#   * NOT WON: 0x412ce0 — when the chooser's argument (esp+0x1c) is 0, play
#     "FMV\pop3mask.tgq". That argument is 0 on the results screen's exit and
#     1 from Quit Level (a forfeit goes straight to the chooser, no movie).
#     There is NO first-time test: nothing is read between the compare and the
#     call, so the mask plays on EVERY loss. (`0x89a365 |= 4` further down is
#     the planet-OPENED bit of the next campaign record — save-game.md — not a
#     "mask seen" flag; the campaign save already carries it.)
#
# The clip is skippable by any key or mouse-button press (the player's own
# rule, IntroFmv.is_skip_event) and the chooser carries on either way.
#
# `request` is the one entry point Main calls; it is a node-free object so the
# suite can drive the whole decision and the skip with no scene.

const IntroFmv = preload("res://ui/IntroFmv.gd")

var parent: Node = null          # where the player is added (a CanvasLayer)
var pinned_frame := 0            # >0: a harness holds the picture on this frame
var smooth := true
var played: Array[String] = []   # every clip started, in order (tests, logs)
var _player: Control = null


# Which clip the chooser plays: "" for none. `won` is the level-state WON bit,
# `level` the campaign level just played, `param` the chooser's argument.
static func clip_for(won: bool, level: int, param: int) -> String:
	if won:
		return IntroFmv.CLIP_OUTRO if level == 24 else ""
	return IntroFmv.CLIP_LOSS if param == 0 else ""


# Where the chooser goes once its movie is done: a WON level 25 leaves for
# the credits (0x4129d1: `cmp edi, 0x19 ; je`, then FUN_00442a60(12) — game
# state 12, ui/CreditsScreen.gd); everything else picks a planet. Quit Level
# never reaches it — the WON bit is the chooser's first test.
static func after_clip(won: bool, level: int) -> String:
	return "credits" if won and level == 25 else "planet_select"


# A harness run never plays them (the same rule as the boot logo) unless a
# verification flag asks; `--skip-intro` and `--gfx intro=0` turn them off.
static func should_play(args: PackedStringArray, enabled: bool, clip: String) -> bool:
	if clip == "" or not IntroFmv.have_data(clip):
		return false
	if "--endgame-fmv-frame" in args:
		return true
	if "--skip-intro" in args or "--shot" in args:
		return false
	return enabled


func active() -> bool:
	return _player != null


# Decide and, if there is a movie, start it; `done` is called once it ends or
# is skipped — or at once when there is none. Returns the clip name or "".
func request(won: bool, level: int, param: int, args: PackedStringArray,
		enabled: bool, done: Callable) -> String:
	var clip := clip_for(won, level, param)
	if not should_play(args, enabled, clip) or parent == null:
		done.call()
		return ""
	played.append(clip)
	var p := IntroFmv.new()
	p.clip = clip
	p.smooth = smooth
	p.pinned_frame = pinned_frame
	_player = p
	p.finished.connect(func(_skipped: bool) -> void:
		_player = null
		p.queue_free()
		done.call())
	parent.add_child(p)
	return clip


func skip() -> void:
	if _player != null:
		_player.skip()
