extends RefCounted
#
# Loads the WAVs produced by tools/convert_audio.py into AudioStreamWAV.
#
# Like the sprite atlas, these are read straight off disk rather than through
# load("res://...") — Godot's import pipeline only runs in the editor, so
# converted assets are invisible to a CLI run otherwise.
#
# The converter writes a canonical 44-byte PCM WAV header, so this parser can
# assume a fixed layout instead of walking RIFF chunks. If you ever point it at
# a WAV from elsewhere, it will reject rather than mis-read it.

const MANIFEST := "res://gamedata/audio.json"
const MEDIA_MANIFEST := "res://gamedata/media/media.json"
const HEADER_BYTES := 44
const SoundLaw = preload("res://audio/SoundLaw.gd")

var sfx := {}      # name -> Dictionary from the manifest
var music := {}
var events := {}   # SND_EVENT_* -> Array of sfx names (the variants of one event)
var drones := {}   # name -> entry from gamedata/media/media.json
var loaded := false

# The LOW-QUALITY bank (Options > Sound > Sound quality Low, the compiled
# default). The engine reloads `soundd2low.sdt` in place of `soundd2.sdt`
# (0x48bc90, docs/formats/sdt-audio.md "The low bank's codec"): 495 rows by
# ENGINE index, converted into gamedata/audio/sfx_low/ and listed under
# audio.json "low_bank". POPfightnew and the drum banks are the same in both
# settings, so only entries whose manifest bank is Soundd2 are re-routed.
# A `rest` row (the 39 zero-length variants) plays nothing.
const LOW_BANK_NAME := "Soundd2"
var low_bank: Array = []
var low_quality := false

# The engine's own event table, DECODED — 229 rows of 12 bytes at popTB.exe
# 0x005a5c70 / D3DPopTB.exe 0x005acf60, extracted by tools/convert_audio.py.
# Row i is sound event i, and holds the sample run, the mixing volume, the
# playback-rate spread and the voice-stealing priority the engine uses.
# See docs/formats/sdt-audio.md "The event table".
var event_table: Array = []
var _event_by_name := {}   # SND_EVENT_* -> id
var _rng := RandomNumberGenerator.new()
var _by_index := {}        # bank -> {0-based entry index -> sfx name}

# THE SOUND RNG ([0x89bc72], popTB [0x88420a]): the cosmetic stream every sound
# roll draws from (the variant pick, the pitch spread) - never the game's. Seeded
# from the clock; tests set it.
var sound_seed := 0

var _cache := {}         # path -> AudioStreamWAV
var _drone_cache := {}   # path -> AudioStreamMP3


func load_manifest() -> bool:
	if not FileAccess.file_exists(MANIFEST):
		push_warning("No audio manifest — run tools/convert_audio.py")
		return false
	var f := FileAccess.open(MANIFEST, FileAccess.READ)
	if f == null:
		return false
	var parsed = JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("Malformed audio manifest")
		return false
	sfx = parsed.get("sfx", {})
	music = parsed.get("music", {})
	events = parsed.get("events", {})
	event_table = parsed.get("event_table", [])
	low_bank = parsed.get("low_bank", [])
	_event_by_name.clear()
	for row in event_table:
		var n: String = str(row.get("event", ""))
		if n != "" and not _event_by_name.has(n):
			_event_by_name[n] = int(row.get("id", 0))
	_by_index.clear()
	for n in sfx:
		var e: Dictionary = sfx[n]
		var bk := str(e.get("bank", ""))
		if not _by_index.has(bk):
			_by_index[bk] = {}
		(_by_index[bk] as Dictionary)[int(e.get("index", -1))] = str(n)
	sound_seed = int(Time.get_ticks_usec()) & 0xffffffff
	# The save round-trip harness (sim/SaveGame.gd `deterministic`) needs the
	# variant pick to repeat: a sample's LENGTH decides when its record ends,
	# and the sim reads that (SfxPlayer.has_sound). A fixed seed, not the clock.
	if bool(load("res://sim/SaveGame.gd").deterministic):
		sound_seed = 0x2d1b
		_rng.seed = 0x2d1b
	_load_drone_manifest()
	loaded = true
	return true


# The ambient drone bed is MPEG-2 Layer II inside the SDT, so it does NOT come
# through convert_audio.py — tools/convert_media.py decodes it to
# gamedata/media/drones/*.mp3 and lists it in a manifest of its own. Nothing
# read that manifest for a while, so ~25 minutes of score sat on disk unplayed.
func _load_drone_manifest() -> void:
	drones = {}
	if not FileAccess.file_exists(MEDIA_MANIFEST):
		return
	var f := FileAccess.open(MEDIA_MANIFEST, FileAccess.READ)
	if f == null:
		return
	var parsed = JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) == TYPE_DICTIONARY:
		drones = parsed.get("drones", {})


func drone_keys() -> Array:
	var out := drones.keys()
	out.sort()
	return out


func drone_stream(key: String, loop := true) -> AudioStreamMP3:
	if not drones.has(key):
		return null
	var path: String = "res://gamedata/media/" + str(drones[key].get("file", ""))
	if _drone_cache.has(path):
		return _drone_cache[path]
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("Missing drone file: " + path)
		return null
	var s := AudioStreamMP3.new()
	s.data = f.get_buffer(f.get_length())
	f.close()
	s.loop = loop
	_drone_cache[path] = s
	return s


func has_sfx(name: String) -> bool:
	return sfx.has(name)


# The variants the original would pick between for one sound event, e.g.
# SND_EVENT_DIE has fifteen. Empty for an event with no sample joined to it —
# the join is only 82% complete, see docs/formats/sdt-audio.md.
func sfx_names_for_event(event: String) -> Array:
	return events.get(event, [])


func random_sfx_for_event(event: String) -> AudioStreamWAV:
	var names: Array = events.get(event, [])
	if names.is_empty():
		return null
	return sfx_stream(str(names[randi() % names.size()]))


# --- The engine's event table ------------------------------------------------
#
# Everything below reproduces what 0x00417300 (pick) and 0x004196f0 (play) do
# with a row of the table. Callers ask for an EVENT ID; the row decides which
# sample, how loud, at what rate and how hard it fights for a voice.

func has_event_id(id: int) -> bool:
	return id >= 0 and id < event_table.size()


func event(id: int) -> Dictionary:
	return event_table[id] if has_event_id(id) else {}


# id for a SND_EVENT_* name, or -1. The ids are decoded; the NAMES are the
# community roster realigned onto them — see docs/formats/sdt-audio.md.
func event_id_for(name: String) -> int:
	return int(_event_by_name.get(name, -1))


# The samples an event can play. Empty for the 23 rows whose sample index is 0,
# which is the engine's own "this event has no sound" (0x004197fb bails out).
func event_samples(id: int) -> Array:
	return event(id).get("samples", [])


# THE VARIANT PICK — DECODED 2026-10-22 (docs/formats/sdt-audio.md "The variant
# pick", oracle dec4_sound_variant, held case for case by test_d2g_queue). The
# play's start routine 0x48be50 (popTB 0x4196f0) does, at EVERY start:
#     r      = ror13(9377 * r + 0x24df)         ; the sound RNG, 32 bits
#     sample = first + r mod count              ; unsigned `div`, 1-BASED
#     if sample == 0: play nothing
# so an event's sample set is exactly the row's `first .. first + count - 1` and
# a row with first = 0 and count > 1 still plays - SHAM_SHIELD / ESHAM_SHIELD
# (135 / 157, count 2) play `convert` (entry 0) one start in two, the Bullfrog
# content slip a faithful port keeps. (The SoundFont pair at +2/+6 is equal to
# the primary in all 229 rows, so `[0x895db6]` changes nothing audible.)
static func variant_next(r: int) -> int:
	var v := (9377 * (r & 0xffffffff) + 0x24df) & 0xffffffff
	return ((v >> 13) | (v << 19)) & 0xffffffff


# THE POST-VICTORY CHEER GATE, FUN_0041c050 (docs/engine/unmapped/0x401000-
# 0x460000.md D3): once per DRAWN frame after the win flag, the same stream steps
#     v = 9377 * r + 0x24df ; r = ror13(v) ; play global sound 0x30 if (v >> 13) & 0xf > 7
# Returns [next r, plays]. NOTE the test is on the pre-rotate v.
static func cheer_step(r: int) -> Array:
	var v := (9377 * (r & 0xffffffff) + 0x24df) & 0xffffffff
	var nxt := ((v >> 13) | (v << 19)) & 0xffffffff
	return [nxt, ((v >> 13) & 0xf) > 7]


# One drawn frame of the cheer on the live sound RNG: true = request sound 0x30.
func cheer_roll() -> bool:
	var st := cheer_step(sound_seed)
	sound_seed = int(st[0])
	return bool(st[1])


# The 1-based sample a start rolls, 0 = nothing.
static func variant_sample(first: int, count: int, r: int) -> int:
	if count <= 0:
		return 0
	return first + (r & 0xffffffff) % count


# True if the row can ever sound: a row with count 1 and first 0 always rolls 0
# (the 19 engine silences); anything else can play.
func event_can_play(id: int) -> bool:
	var row := event(id)
	if row.is_empty():
		return false
	var first := int(row.get("first", 0))
	var count := int(row.get("count", 0))
	return count > 0 and (first > 0 or count > 1)


# One start: step the sound RNG and name the sample ("" = nothing plays).
func pick_sfx_for_event(id: int) -> String:
	var row := event(id)
	if row.is_empty():
		return ""
	sound_seed = variant_next(sound_seed)
	var sample := variant_sample(int(row.get("first", 0)), int(row.get("count", 0)), sound_seed)
	if sample == 0:
		return ""
	var names: Dictionary = _by_index.get(str(row.get("bank", "")), {})
	return str(names.get(sample - 1, ""))


func stream_for_event(id: int) -> AudioStreamWAV:
	var name := pick_sfx_for_event(id)
	return sfx_stream(name) if name != "" else null


# Table byte +0x0a, 0..127. The engine multiplies it by the user's effects
# volume and divides by 127 (0x0048bff4), and the driver sends that byte to
# QMixer through its 0..32767 table (v * 258, 0x5e4c90), which QMixer takes as
# a LINEAR amplitude (audio/SoundLaw.gd). The SFX option is the SFX bus.
func event_volume(id: int) -> int:
	return clampi(int(event(id).get("volume", 127)), 0, 127)


func event_volume_db(id: int) -> float:
	var v := SoundLaw.channel_volume(event_volume(id))
	if v <= 0:
		return -80.0
	return linear_to_db(float(v) / float(SoundLaw.FULL))


# Table byte +0x08: playback rate in PERCENT, 100 + rand % (2v) - v
# (0x00417300, just after the priority store). Zero for most events; 4..15 on
# the ones that would otherwise sound machine-gunned.
func event_pitch_scale(id: int) -> float:
	var v: int = int(event(id).get("pitch_var", 0))
	if v <= 0:
		return 1.0
	return (100.0 + float(_rng.randi() % (2 * v)) - float(v)) / 100.0


# Table byte +0x04: the ANIMATION-FRAME gate (popTB.exe 0x417bc0..0x417c0d,
# docs/formats/sdt-audio.md "The frame gate"): the sound waits until the
# emitter's current animation frame (thing +0x39) equals this. -1 = no gate.
# Only seven events carry one (1, 2, 3, 4, 20, 190, 191).
func event_frame_gate(id: int) -> int:
	return int(event(id).get("frame_gate", -1))


# Table byte +0x07. Higher wins when the engine has to steal a voice
# (0x00417e60). Nothing here uses it yet; it is carried so a future voice
# limiter does not have to re-decode the table.
func event_priority(id: int) -> int:
	return int(event(id).get("priority", 128))


func stream(entry: Dictionary, loop: bool) -> AudioStreamWAV:
	var path: String = "res://gamedata/" + str(entry.get("file", ""))
	var key := path + ("#loop" if loop else "")
	if _cache.has(key):
		return _cache[key]

	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("Missing audio file: " + path)
		return null
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.size() <= HEADER_BYTES or bytes.slice(0, 4).get_string_from_ascii() != "RIFF":
		push_warning("Not a RIFF WAV: " + path)
		return null

	var s := AudioStreamWAV.new()
	s.data = bytes.slice(HEADER_BYTES)
	s.format = AudioStreamWAV.FORMAT_16_BITS
	s.mix_rate = int(entry.get("rate", 22050))
	# nChannels is in the canonical 44-byte header (offset 22). SDT flag bit 0
	# 0x01 = interleaved L/R stereo (DECODED 2026-10-21): every drum stem and
	# 52 ambience loops. Reading them as mono played them an octave low.
	var channels: int = int(bytes[22]) | (int(bytes[23]) << 8)
	s.stereo = channels == 2
	if loop:
		# Four effects carry real loop points in their SDT header (fire,
		# warloop, Shield, tweets) — a sustained sound has an attack that must
		# not repeat, so looping the whole file is audibly wrong for those.
		# Everything else loops end to end.
		var frames := s.data.size() / (2 * maxi(channels, 1))   # 16-bit -> 2 bytes x channels per frame
		s.loop_mode = AudioStreamWAV.LOOP_FORWARD
		s.loop_begin = int(entry.get("loop_begin", 0))
		s.loop_end = int(entry.get("loop_end", frames))
		if s.loop_end <= s.loop_begin or s.loop_end > frames:
			s.loop_begin = 0
			s.loop_end = frames
	_cache[key] = s
	return s


# The bank entry a sample name plays RIGHT NOW: the high-quality manifest entry,
# or, in Low quality and for a Soundd2 sample, the low bank's row at the same
# engine index. {} = nothing plays (a `rest` row, or the name is unknown).
func entry_for(name: String) -> Dictionary:
	if not sfx.has(name):
		return {}
	var e: Dictionary = sfx[name]
	if low_quality and not low_bank.is_empty() and str(e.get("bank", "")) == LOW_BANK_NAME:
		var i: int = int(e.get("index", -1))
		if i < 0 or i >= low_bank.size():
			return {}
		var row: Dictionary = low_bank[i]
		return {} if bool(row.get("rest", false)) else row
	return e


func sfx_stream(name: String) -> AudioStreamWAV:
	var e := entry_for(name)
	var st: AudioStreamWAV = stream(e, false) if not e.is_empty() else null
	if st != null and not st.has_meta("sfx_name"):
		st.set_meta("sfx_name", name)       # sim/SaveGame.gd names a playing voice by it
	return st


# True for the four effects whose SDT header names a sustain region.
func sfx_has_loop_points(name: String) -> bool:
	return sfx.has(name) and sfx[name].has("loop_end")


func sfx_stream_looped(name: String) -> AudioStreamWAV:
	var e := entry_for(name)
	return stream(e, true) if not e.is_empty() else null


func music_stream(key: String, loop := true) -> AudioStreamWAV:
	return stream(music[key], loop) if music.has(key) else null


# All music keys for a role ("drone", "drum0".."drum9"), sorted for determinism.
func music_keys_for(role: String) -> Array:
	var out := []
	for k in music:
		if str(music[k].get("role", "")) == role:
			out.append(k)
	out.sort()
	return out
