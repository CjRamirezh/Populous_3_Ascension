extends RefCounted
#
# The Options menu's Sound tab, as two audio buses (docs/formats/menu-system.md
# §12; Settings.sound_on / sfx_volume / music_on / music_volume).
#
# What the engine does with the four values (D3DPopTB.exe):
#
#   Sound   0x895db0. play_event refuses every new sound while it is 0
#           (FUN_0048a050 @0x48a0b5); the setter's OFF arm also jumps to
#           0x48b480, which walks the live-sound list 0x89ce6d and stops each
#           voice through the sound manager's vtable +0x10. Music is not in
#           that list: Sound off leaves the score playing.
#   SFX     0x895db4, 0..127. Not applied by its setter (0x4c4cb0 only stores
#           the byte): every voice's volume is recomputed as
#           `voice_volume * b / 127` (imul / idiv 0x7f) whenever the mixer
#           updates it — 0x489659, 0x489f49, 0x48bfab, 0x48bffb, 0x48c5b7 —
#           so a change reaches sounds already playing.
#   Music   0x895db1. ON jumps to 0x48b500 (start the score), OFF to 0x48b8d0
#           (stop it); the main loop restarts the score whenever it is on and
#           nothing plays (0x4a4adc), as does the front end (0x457a92).
#   music   0x895db5, 0..127. Its setter jumps to 0x48b350, which hands the
#           raw byte to the playing score's request as its volume (0x56ce30,
#           params +0x30) — the same 0..127 scale an effect gets after the
#           SFX multiply, so music at 55 sits at 55/127 of an effect at 127.
#
# DECODED 2026-10-23 (audio/SoundLaw.gd, docs/formats/sdt-audio.md "How loud a
# sound plays"): the driver sends the 0..127 byte to QMixer through its table
# 0x5e4c90 (v * 258, top entry 32767) and QMixer multiplies the samples by
# vol / 32767 — LINEAR amplitude, held to QMixer.dll's own mixing in Unicorn
# (gamedata/oracle/sound_volume.json). The music stream is a stereo pass-
# through at exactly that gain; an effect gets QMixer's distance and pan law
# on top (audio/SfxPlayer.gd).
#
# Here each becomes a bus: the effect voices (audio/SfxPlayer.gd), the plain
# sfx player and the camera's wind rush send to "SFX"; the score
# (audio/MusicDirector.gd) plays on "Music". A bus volume is applied to every
# voice continuously, which is exactly the "recomputed whenever the mixer
# updates it" behaviour above — without the integer truncation of `v*b/127`,
# a difference below 1/127 of full scale.

const SoundLaw = preload("res://audio/SoundLaw.gd")

const SFX_BUS := "SFX"
const MUSIC_BUS := "Music"


# Create the two buses (once), sending to Master.
static func ensure_buses() -> void:
	for name in [SFX_BUS, MUSIC_BUS]:
		if AudioServer.get_bus_index(name) < 0:
			AudioServer.add_bus()
			var bi := AudioServer.bus_count - 1
			AudioServer.set_bus_name(bi, name)
			AudioServer.set_bus_send(bi, "Master")


# A 0..127 option byte as a bus gain: QMixer's table[b] / 32767 of full scale.
static func byte_db(b: int) -> float:
	if b <= 0:
		return -80.0
	return linear_to_db(float(SoundLaw.channel_volume(b)) / float(SoundLaw.FULL))


# Push the four values onto the buses. Sound off / music off MUTE the bus;
# stopping what plays (0x48b480 / 0x48b8d0) is the caller's, because only the
# caller owns the players.
static func apply(settings) -> void:
	ensure_buses()
	var si := AudioServer.get_bus_index(SFX_BUS)
	var mi := AudioServer.get_bus_index(MUSIC_BUS)
	AudioServer.set_bus_volume_db(si, byte_db(int(settings.sfx_volume)))
	AudioServer.set_bus_mute(si, not bool(settings.sound_on))
	AudioServer.set_bus_volume_db(mi, byte_db(int(settings.music_volume)))
	AudioServer.set_bus_mute(mi, not bool(settings.music_on))
