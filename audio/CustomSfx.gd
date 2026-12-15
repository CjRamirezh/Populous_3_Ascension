extends Node
#
# OUR SOUNDS (Ascension edition only). A small player for WAV files that are not
# in the original's bank: the Sacrifice spell's charge, blast, boom and tail
# (ascension/sounds/sacrifice/, CC0, see its README). Godot's import pipeline
# does not run in a CLI build, so the WAVs are read at runtime from their bytes
# (the way AudioBank builds its streams) and cached.
#
# They are played the way the game plays a sound at a place: the caller asks
# Main._sfx_attenuate for the engine's [distance gain, pan] at the spot and hands
# them to `play`, which sends the voice through a bus with a panner into the
# Options menu's SFX bus (AudioOptions.SFX_BUS), so Sound on/off and the SFX
# volume apply and the sound is silent beyond the engine's earshot.

const SfxPlayerScript = preload("res://audio/SfxPlayer.gd")
const AudioOptions = preload("res://audio/AudioOptions.gd")

const VOICES := 6                     # four Sacrifice sounds at once, two to spare
const BUS_PREFIX := "CustomSfx"

static var _cache := {}               # path -> AudioStreamWAV (null when unreadable)

var _players: Array[AudioStreamPlayer] = []
var plays := 0                        # sounds started (tests and logs read it)


# A 16-bit PCM WAV file read into an AudioStreamWAV, or null. Walks the RIFF
# chunks for `fmt ` and `data`; anything but 8/16-bit PCM is refused.
static func load_wav(path: String) -> AudioStreamWAV:
	if _cache.has(path):
		return _cache[path]
	var out: AudioStreamWAV = null
	var p := path  # res:// works from a mounted pack (no globalize)
	if FileAccess.file_exists(p):
		out = _parse(FileAccess.get_file_as_bytes(p))
	_cache[path] = out
	return out


static func _parse(b: PackedByteArray) -> AudioStreamWAV:
	if b.size() < 44 or b.slice(0, 4).get_string_from_ascii() != "RIFF" \
			or b.slice(8, 12).get_string_from_ascii() != "WAVE":
		return null
	var pos := 12
	var channels := 0
	var rate := 0
	var bits := 0
	var fmt_tag := 0
	var data := PackedByteArray()
	while pos + 8 <= b.size():
		var id := b.slice(pos, pos + 4).get_string_from_ascii()
		var sz := int(b.decode_u32(pos + 4))
		var body := pos + 8
		if id == "fmt ":
			fmt_tag = b.decode_u16(body)
			channels = b.decode_u16(body + 2)
			rate = int(b.decode_u32(body + 4))
			bits = b.decode_u16(body + 14)
		elif id == "data":
			data = b.slice(body, mini(body + sz, b.size()))
			break
		pos = body + sz + (sz & 1)
	if data.is_empty() or fmt_tag != 1 or channels < 1 or channels > 2 or rate <= 0 \
			or (bits != 16 and bits != 8):
		return null
	var s := AudioStreamWAV.new()
	s.format = AudioStreamWAV.FORMAT_16_BITS if bits == 16 else AudioStreamWAV.FORMAT_8_BITS
	s.mix_rate = rate
	s.stereo = channels == 2
	s.data = data
	return s


# Length in seconds of a loaded WAV (0 when unreadable).
static func seconds_of(path: String) -> float:
	var s := load_wav(path)
	if s == null:
		return 0.0
	var frame := (2 if s.stereo else 1) * (2 if s.format == AudioStreamWAV.FORMAT_16_BITS else 1)
	return float(s.data.size()) / float(frame * s.mix_rate)


func _ready() -> void:
	AudioOptions.ensure_buses()
	for i in range(VOICES):
		var p := AudioStreamPlayer.new()
		var bus := "%s%d" % [BUS_PREFIX, i]
		SfxPlayerScript._ensure_voice_bus(bus, AudioOptions.SFX_BUS)
		p.bus = bus
		add_child(p)
		_players.append(p)


# Start `path` at engine gain `gain` (0..1, distance) and pan `pan` (-1..1),
# scaled by `level` (this sound's own mix level). Returns false when it cannot
# play (file unreadable, every voice busy, or out of earshot: gain 0).
func play(path: String, gain: float, pan: float, level: float) -> bool:
	var st := load_wav(path)
	if st == null or gain <= 0.0 or level <= 0.0 or _players.is_empty():
		return false
	var slot := -1
	for i in range(_players.size()):
		if not _players[i].playing:
			slot = i
			break
	if slot < 0:
		return false
	var p := _players[slot]
	p.stream = st
	p.volume_db = linear_to_db(clampf(gain * level, 0.0001, 4.0))
	var bi := AudioServer.get_bus_index(p.bus)
	for k in range(AudioServer.get_bus_effect_count(bi)):
		var fx = AudioServer.get_bus_effect(bi, k)
		if fx is AudioEffectPanner:
			(fx as AudioEffectPanner).pan = clampf(pan, -1.0, 1.0)
	p.play()
	plays += 1
	return true
