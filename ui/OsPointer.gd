extends RefCounted
#
# THE IN-GAME OS POINTER — the original's hardware cursor, not the macOS arrow.
# Decoded 2026-10-15, docs/engine/decodes/pointer_actions.md section 4.4.
#
# Each drawn frame (0x4a4ce4) the engine asks FUN_0047a8b0 which POINT0-0 frame
# the hardware cursor should be, and re-installs it (FUN_004fca00) only when the
# answer changed (`cmp [0x89ce33], al ; je`, 0x4a4ce9). The answer is a switch on
# the pointer MODE `[0x89c6e7]` (0x47a8ce..0x47a8e5, jump table 0x47a908, byte
# table 0x47a91c):
#
#   mode 10, 12   FUN_0047beb0: 14, or 14 + player[+0x8c0] when the chooser's
#                 current action is non-zero and the Ctrl order-chain step is
#                 non-zero (15..21 = the arrow with the digit 2..8)
#   mode 13       30 + (drawn-frame counter & 3): the armed-spell sparkle
#   mode 17       13: the arrow with a "?" (help)
#   everything else (11, 14, 15, 16, 7 placing a building, 0, ...)   14
#
# The glyph the engine draws BESIDE the pointer (ActionCursor) is a separate
# display-list draw; this is only the arrow under it.
#
# HOTSPOT (0, 0) — the frame's top-left pixel. FUN_004fca00(rec, hx, hy) is
# called with push 0 / push 0 and forwards LITERAL zeroes to the cursor setter
# (0x4fcb5f..0x4fcb63), never reading its own arguments; gamedata/cursors.json
# records it (tools/convert_ui.py).
#
# `[0x89ce6c] != 0` (the middle-button camera drag, sim/MiddleDrag.gd) makes the
# function return 1 (0x47a8b2: POINT0-0 1, empty) and the frame loop blits
# POINT0-0 28 / 29 with its top-left on the pointer instead; Main installs those
# two frames here with the same (0, 0) hotspot (docs/engine/decodes/middle_drag.md).
# Not modelled: in landscape/editor mode (`[0x89d17c] & 0x20`, with modifier
# 0x800) it returns 0x1b; the editor does not exist.
#
# OURS (Settings.cursor_art "upscaled", ui/CursorHd.gd): the same frame from the
# 4x AI-upscaled art, resized to the SAME final pixel size, hotspot unchanged.
#
# The engine blits 1:1 at 640x480; ours follows the UI layer's scale, rounded to
# half steps and drawn NEAREST so the 17x17 art stays crisp (the title screen's
# own cursor does the same). macOS caps a custom cursor at 256x256: frame 13 is
# 31 wide, so any scale up to 8 fits.

const META_PATH := "res://gamedata/cursors.json"
const CURSOR_DIR := "res://gamedata/cursors/"

const FRAME_ARROW := 14
const FRAME_HELP := 13
const FRAME_CHAIN_BASE := 14        # + chain step 1..7 = 15..21
const FRAME_SPELL_BASE := 30        # + (counter & 3)
const MODE_FOLLOWERS_A := 10
const MODE_FOLLOWERS := 12
const MODE_SPELL := 13
const MODE_HELP := 17
const DrawClock = preload("res://sim/DrawClock.gd")
const CursorHd = preload("res://ui/CursorHd.gd")
# Every Godot cursor shape a panel control can ask for gets the same art: the
# original has ONE pointer, and a CURSOR_POINTING_HAND Control would otherwise
# show macOS's hand over the units row.
const SHAPES := [Input.CURSOR_ARROW, Input.CURSOR_POINTING_HAND]

static var _meta := {}
static var _images := {}            # frame -> Image (full, untrimmed)
static var _textures := {}          # frame -> ImageTexture (harness draw only)
static var _loaded := false
static var _last_key := ""
static var _applied := 0            # how many times we really called Godot


# FUN_0047a8b0's mode switch as a pure function. `chain_step` is player[+0x8c0]
# (0 = no chain in progress), `has_action` is "the chooser's current action byte
# `[0x895ea0 + [0x895e9d]]` is non-zero", `counter` the drawn-frame counter.
static func frame_for(mode: int, chain_step: int, has_action: bool, counter: int) -> int:
	match mode:
		MODE_FOLLOWERS_A, MODE_FOLLOWERS:
			if has_action and chain_step != 0:
				return FRAME_CHAIN_BASE + chain_step        # movsx al ; add eax, 0xe
			return FRAME_ARROW
		MODE_SPELL:
			return FRAME_SPELL_BASE + (counter & 3)
		MODE_HELP:
			return FRAME_HELP
	return FRAME_ARROW


# The pointer MODE Main's own state maps to (FUN_0047a550): an armed spell is 13,
# followers selected with nothing armed is 12 (a requested 0 becomes 12 while
# the selection count is > 0, 0x47a57f), anything else reads as 14 here.
static func mode_for(spell_armed: bool, followers_selected: bool) -> int:
	if spell_armed:
		return MODE_SPELL
	if followers_selected:
		return MODE_FOLLOWERS
	return 0


# The sparkle counter is the main-loop ITERATION counter ([0x897981], clocks.md
# §3), the one DrawClock keeps - paused included.
static func counter_now() -> int:
	return DrawClock.iterations


static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	if not FileAccess.file_exists(META_PATH):
		return
	var d = JSON.parse_string(FileAccess.get_file_as_string(META_PATH))
	if d is Dictionary:
		_meta = d


static func hotspot() -> Vector2:
	_load()
	var h = _meta.get("hotspot", [0, 0])
	return Vector2(float(h[0]), float(h[1]))


# Every frame the rule can return, so a test can pin that each one is a file
# that loads (a converted asset is not a used asset).
static func all_frames() -> Array:
	return [FRAME_HELP, FRAME_ARROW] + range(FRAME_CHAIN_BASE + 1, FRAME_CHAIN_BASE + 8) \
		+ range(FRAME_SPELL_BASE, FRAME_SPELL_BASE + 4)


static func frame_image(frame: int) -> Image:
	_load()
	if _images.has(frame):
		return _images[frame]
	var info = _meta.get("frames", {}).get(str(frame))
	if info == null:
		return null
	var img := Image.load_from_file(CURSOR_DIR + String(info["file"]))
	if img == null or img.is_empty():
		return null
	img.convert(Image.FORMAT_RGBA8)
	_images[frame] = img
	return img


# A texture for the harness draw. CACHED: a texture created inside _draw and
# dropped at its end is freed before the renderer reads it, and draws as a flat
# white box (found the first time this was rendered).
static func frame_texture(frame: int) -> Texture2D:
	if _textures.has(frame):
		return _textures[frame]
	var img := frame_image(frame)
	var t: Texture2D = ImageTexture.create_from_image(img) if img != null else null
	_textures[frame] = t
	return t


static func scale_for(ui_scale: float) -> float:
	return maxf(1.0, round(ui_scale * 2.0) / 2.0)


# Install `frame` as the hardware cursor at `ui_scale`; a no-op when it is
# already the one in place (Input.set_custom_mouse_cursor is not free). Returns
# false when the frame cannot be shown (the system arrow stays).
static func apply(frame: int, ui_scale: float, hd := false) -> bool:
	var s := scale_for(ui_scale)
	hd = hd and CursorHd.has_frame(frame)
	var key := "%d@%s%s" % [frame, str(s), "hd" if hd else ""]
	if key == _last_key:
		return true
	var img := cursor_image(frame, ui_scale, hd)
	if img == null:
		return false
	var hs := hotspot() * s
	for sh in SHAPES:
		Input.set_custom_mouse_cursor(img, sh, hs)
	_last_key = key
	_applied += 1
	return true


# The image apply() installs: the original's pixels scaled NEAREST (Faithful),
# or the 4x upscaled art resized to the same final pixel size (Ascension).
static func cursor_image(frame: int, ui_scale: float, hd := false) -> Image:
	var s := scale_for(ui_scale)
	if hd and CursorHd.has_frame(frame):
		var h := CursorHd.image_at(frame, s)
		if h != null:
			return h
	var src := frame_image(frame)
	if src == null:
		return null
	var img: Image = src.duplicate()
	if s != 1.0:
		img.resize(int(round(img.get_width() * s)), int(round(img.get_height() * s)),
			Image.INTERPOLATE_NEAREST)
	return img


static func applied_count() -> int:
	return _applied


static func current_key() -> String:
	return _last_key


# Give the system cursors back (leaving the game for the front end, which
# installs its own).
static func release() -> void:
	if _last_key == "":
		return
	for sh in SHAPES:
		Input.set_custom_mouse_cursor(null, sh)
	_last_key = ""
