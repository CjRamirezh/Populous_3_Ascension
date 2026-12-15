extends Control
#
# THE BOOT LOGO MOVIE. D3D 0x4a51ca plays FMV\blogo.tgq before the front end
# (0x523170 -> the EA player 0x49cc80) — docs/engine/decodes/clocks.md §5.5.
# The movie is EA TQI, which Godot cannot play and this machine's ffmpeg
# cannot re-encode to Theora, so tools/convert_fmv.py turns it into a PNG frame
# sequence + a WAV (gamedata/fmv/, docs/formats/media.md); this node plays them:
#
#   * 25 fps, 188 frames = 7.52 s. The frame shown is floor(t * fps) where t is
#     the SOUND's playback position when the sound is running (the audio is the
#     clock, as in any player), else the wall clock — so a slow disk drops
#     frames instead of drifting out of sync.
#   * Skipped by any key PRESS or mouse-BUTTON press (0x49cc50 pumps the input
#     ring through the table 0x5ca868 = {0x49cc10 key, 0x49cc30 button}); a
#     RELEASE does nothing. `is_skip_event` is that rule.
#   * PLACEMENT, DECODED 2026-10-23 (docs/formats/media.md, "Where the movie
#     sits on screen"): FUN_0049cc80 hands the EA player the flags
#     [0x98d354] = 0xba4264c (0xba4260c | 0x40 for its arg 1), and the player's
#     FUN_0057c750 turns them into the destination rect: width doubled (0x40),
#     height NOT (0x30 clear), centred on both axes (4, 8) in the 640x480 mode
#     (FUN_004b2310(0x280, 0x1e0, 0x10)). So the 320x352 frame is drawn
#     640x352 at (0, 64) — black above and below: the mode set
#     FUN_004b2310 always recreates the surfaces (FUN_004b0fa0 -> FUN_004b1370)
#     and clears the primary [0x98ea28] and back buffer [0x98f13c] to colour 0
#     ("Clearing display surfaces", FUN_004b1c00: a DDBLT_COLORFILL with a
#     zeroed DDBLTFX), and nothing writes the bars after (DECODED). `movie_rect` is that routine. The design frame is scaled
#     to the window like the title's.
#   * Not played from a harness run or `--skip-intro` (`should_play`), so
#     every screenshot in the project still starts at the title / the game.
#
# Verification hook: `--intro-frame N` plays it for a --shot run and pins the
# display to frame N (1-based), silently.

#   * BRACKETED BY THE BARE LOGO (DECODED 2026-11-05): FUN_0049cc80 draws the
#     loading screen without its line before the movie (0x49cc9f), again in
#     the movie's 640x480 mode (0x49ce04), and once more after it, back in the
#     caller's mode (0x49cf0d) — ui/LoadingScreen.gd SITES. Ours presents one
#     frame of it before the first movie frame and one after the last.

signal finished(skipped: bool)

const LoadingScreen = preload("res://ui/LoadingScreen.gd")

const META_PATH := "res://gamedata/fmv/fmv.json"
const GAMEDATA := "res://gamedata/"
const W := 640
const H := 480
const NAME := "blogo"            # the default clip; `clip` selects another
# The two END-OF-LEVEL clips use the very same player (D3D FUN_00412960 calls
# 0x49cc80 with the same flags — docs/formats/victory-and-endgame.md F.7):
const CLIP_LOSS := "pop3mask"    # a LOST level, exit param 0 (0x412cf6)
const CLIP_OUTRO := "outro"      # a WON level 24 (0x4129c3)

var fps := 25.0
var frame_count := 188
var frame_pattern := ""
var audio_path := ""
var clip := NAME                # which converted movie (gamedata/fmv/fmv.json key)
var pinned_frame := 0          # >0: a harness holds the display on this frame

var _frame_tex: TextureRect
var _design: Control
var _player: AudioStreamPlayer
var _t := 0.0                  # wall-clock seconds since start
var _shown := 0                # last frame index loaded (1-based)
var _done := false
var _started := false           # the movie runs once the opening logo frame is up
var smooth := true


# ---- the decoded rules, static so the suite can pin them -----------------

# Whether a launch plays the logo. A harness run (--shot) and --skip-intro
# never do; `--intro-frame` forces it for a verification shot.
static func should_play(args: PackedStringArray, enabled: bool, have_data: bool) -> bool:
	if not have_data:
		return false
	if "--intro-frame" in args:
		return true
	if "--skip-intro" in args or "--shot" in args:
		return false
	return enabled


# 0x49cc10 (key) and 0x49cc30 (button) set the abort flag on a PRESS; neither
# is registered for a release, and a held key's echo is not a new press.
static func is_skip_event(event: InputEvent) -> bool:
	if event is InputEventKey:
		return event.pressed and not event.echo
	if event is InputEventMouseButton:
		return event.pressed
	if event is InputEventJoypadButton:
		return event.pressed
	return false


# EA player FUN_0057c750: the movie's destination rect on a (sw, sh) surface.
# Flag bits of the parameter block's +4: 0x40 doubles the width, 0x30 the
# height, 4 / 8 centre x / y (signed (screen - size) >> 1), 1 / 2 add the
# block's +0x68 / +0x6c offsets, 0x80 / 0x100 replace the size by +0x70 / +0x74.
const MOVIE_FLAGS := 0xba4264c         # FUN_0049cc80 with arg 1 set (0x4a51ca)


static func movie_rect(flags: int, sw: int, sh: int, mw: int, mh: int,
		off := Vector2i.ZERO, size_override := Vector2i.ZERO) -> Rect2i:
	var w := mw
	var h := mh
	var x := 0
	var y := 0
	if flags & 0x40:
		w <<= 1
	if flags & 0x30:
		h <<= 1
	if flags & 4:
		x = (sw - w) >> 1
	if flags & 8:
		y = (sh - h) >> 1
	if flags & 1:
		x += off.x
	if flags & 2:
		y += off.y
	if flags & 0x80:
		w = size_override.x
	if flags & 0x100:
		h = size_override.y
	return Rect2i(x, y, w, h)


# The 1-based frame to show `t` seconds in, or 0 once the movie is over.
static func frame_at(t: float, fps_: float, count: int) -> int:
	var i := int(floor(t * fps_)) + 1
	return i if i <= count else 0


static func load_meta(name := NAME) -> Dictionary:
	var f := FileAccess.open(META_PATH, FileAccess.READ)
	if f == null:
		return {}
	var d = JSON.parse_string(f.get_as_text())
	return (d as Dictionary).get(name, {}) if d is Dictionary else {}


static func have_data(name := NAME) -> bool:
	var m := load_meta(name)
	return not m.is_empty() \
		and FileAccess.file_exists(GAMEDATA + (str(m.get("frame_pattern", "")) % 1))


# A 16-bit PCM WAV as an AudioStreamWAV: walk the RIFF chunks to "fmt " and
# "data" instead of assuming a 44-byte header (ffmpeg writes a LIST chunk).
static func wav_stream(bytes: PackedByteArray) -> AudioStreamWAV:
	if bytes.size() < 12 or bytes.slice(0, 4).get_string_from_ascii() != "RIFF":
		return null
	var s := AudioStreamWAV.new()
	var pos := 12
	var have_fmt := false
	while pos + 8 <= bytes.size():
		var id := bytes.slice(pos, pos + 4).get_string_from_ascii()
		var n := bytes.decode_u32(pos + 4)
		var body := pos + 8
		if id == "fmt ":
			if bytes.decode_u16(body) != 1 or bytes.decode_u16(body + 14) != 16:
				return null
			s.stereo = bytes.decode_u16(body + 2) == 2
			s.mix_rate = bytes.decode_u32(body + 4)
			have_fmt = true
		elif id == "data" and have_fmt:
			s.format = AudioStreamWAV.FORMAT_16_BITS
			s.data = bytes.slice(body, mini(body + n, bytes.size()))
			return s
		pos = body + n + (n & 1)
	return null


# ---- the node --------------------------------------------------------------

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	process_mode = Node.PROCESS_MODE_ALWAYS
	var meta := load_meta(clip)
	fps = float(meta.get("fps", fps))
	frame_count = int(meta.get("frames", frame_count))
	frame_pattern = GAMEDATA + str(meta.get("frame_pattern", ""))
	audio_path = GAMEDATA + str(meta.get("audio", ""))
	var black := ColorRect.new()
	black.color = Color.BLACK
	black.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	black.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(black)
	_design = Control.new()
	_design.size = Vector2(W, H)
	_design.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_design)
	_frame_tex = TextureRect.new()
	_frame_tex.stretch_mode = TextureRect.STRETCH_SCALE
	_frame_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_frame_tex.size = Vector2(W, H)    # placed per frame size in _show
	_frame_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_frame_tex.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR if smooth \
		else CanvasItem.TEXTURE_FILTER_NEAREST
	_design.add_child(_frame_tex)
	get_viewport().size_changed.connect(_fit)
	_fit()
	if pinned_frame > 0:
		_show(clampi(pinned_frame, 1, frame_count))
		return
	await _logo_frame(0x49cc9f)
	if _done:
		return                      # skipped during the logo frame
	_started = true
	_start_audio()
	_show(1)
	print("INTRO_FMV play %s %d frames @ %.2f fps" % [clip, frame_count, fps])


# One presented frame of the bare logo over the movie's black.
func _logo_frame(site: int) -> void:
	if not LoadingScreen.have_data() or not is_inside_tree():
		return
	var ls = LoadingScreen.new()
	ls.show_text = LoadingScreen.text_at(site)
	ls.smooth = smooth
	add_child(ls)
	await get_tree().process_frame
	if is_instance_valid(ls):
		ls.queue_free()


func _fit() -> void:
	var vs := get_viewport_rect().size
	var k := minf(vs.x / W, vs.y / H)
	_design.scale = Vector2(k, k)
	_design.position = ((vs - Vector2(W, H) * k) * 0.5).floor()


func _start_audio() -> void:
	var f := FileAccess.open(audio_path, FileAccess.READ)
	if f == null:
		return
	var s := wav_stream(f.get_buffer(f.get_length()))
	if s == null:
		return
	_player = AudioStreamPlayer.new()
	_player.stream = s
	_player.bus = "Sfx" if AudioServer.get_bus_index("Sfx") >= 0 else "Master"
	add_child(_player)
	_player.play()


func _show(i: int) -> void:
	if i == _shown:
		return
	var img := Image.load_from_file(frame_pattern % i)
	if img == null:
		return
	_shown = i
	var tex := ImageTexture.create_from_image(img)
	_frame_tex.texture = tex
	var r := movie_rect(MOVIE_FLAGS, W, H, img.get_width(), img.get_height())
	_frame_tex.position = Vector2(r.position)
	_frame_tex.size = Vector2(r.size)


func _process(delta: float) -> void:
	if _done or pinned_frame > 0 or not _started:
		return
	_t += delta
	var t := _t
	if _player != null and _player.playing:
		t = maxf(_player.get_playback_position() + AudioServer.get_time_since_last_mix(), 0.0)
	var i := frame_at(t, fps, frame_count)
	if i == 0:
		# The picture ends with the video track; the sound ends a few
		# milliseconds earlier (last packet 7.48 s against 7.52 s).
		_finish(false)
	else:
		_show(i)


func _input(event: InputEvent) -> void:
	if _done or pinned_frame > 0:
		return
	if is_skip_event(event):
		if is_inside_tree():
			get_viewport().set_input_as_handled()
		_finish(true)


func skip() -> void:
	_finish(true)


func _finish(skipped: bool) -> void:
	if _done:
		return
	_done = true
	if _player != null:
		_player.stop()
	print("INTRO_FMV %s %s at frame %d" % [clip, "skipped" if skipped else "finished", _shown])
	if _started:
		await _logo_frame(0x49cf0d)
	finished.emit(skipped)
