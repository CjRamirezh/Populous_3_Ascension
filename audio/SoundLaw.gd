extends RefCounted
#
# How loud an effect plays, end to end — DECODED 2026-10-23
# (docs/formats/sdt-audio.md "How loud a sound plays").
#
# D3DPopTB.exe does not mix, attenuate or pan anything itself. For every
# effect it hands QSound's QMixer (the QMixer.dll shipped beside it) three
# numbers, and QMixer's software 3D mixer turns them into a gain per ear:
#
#   volume   0..127 -> 0..32767 through the driver's table 0x5e4c90 (v * 258,
#            the top entry 32767), QSWaveMixSetVolume (0x0056fe90). QMixer
#            takes it as a LINEAR amplitude, vol * 3.051851e-05 (0x18006ce0
#            case 2). The exe's byte is (table volume * SFX option) / 127
#            (0x0048bff4) — the option is our SFX bus.
#   range    (127 - inst+0x28) << 4, with +0x28 = ((0x9000000 - d2) / 0x900
#            * 127) >> 16 (0x0048b1f1); sent as an INTEGER polar position
#            (QSWaveMixSetPosition, 0x0056fbd4). QMixer scales it to
#            room_size * r / 32767, room 100 (0x18006dbd, 0x1800bb70), and
#            rolls off as min / d past min = 1 (0x18009460, 0x1800e0c0; the
#            {1, 200, 1} mapping 0x0056f52f). So nothing within ~9.5 cells of
#            the listener is attenuated at all, and the edge of earshot (24
#            cells) is 1 / 6.2 = -15.9 dB, not silence.
#   azimuth  __ftol(float table 0x5ae098[inst+0x15]), the pan byte 0..127 as
#            -90..+90 degrees (entry 64 is 0). QMixer bins it in 6-degree
#            steps, bin = trunc((round(az) + 3) / 6) + 15 (0x1800df00), and
#            mixes the voice at two table pairs summed per ear (0x1800e140,
#            table 0x180274b8): EAR below. That law is QSound's, not a
#            constant-power pan: the far ear is 0.70 at the centre, dips to
#            0.13 near 50 degrees, and comes back up toward 90.
#
# Every function here is held to the original by gamedata/oracle/
# sound_volume.json (tools/oracle_cases.py `sound_volume`), which runs both
# the exe's arithmetic and the whole QMixer library in Unicorn.
#
# The path is QMixer's SOFTWARE 3D mixer, which is what every machine without
# DirectSound hardware 3D voices gets (all Windows since Vista, and Wine): the
# effect channels are configured 0x2030000 (0x0056f8ba), whose hardware
# category needs a free hardware 3D streaming buffer (0x180178d0). A 1998 card
# with hardware 3D voices would have rendered effects through DirectSound3D
# instead (QMixer 0x18004ba0) — not reproduced.

const FULL := 32767                 # QMixer's top volume
const ROOM := 100.0                 # QMixer's default room size (0x1800bb70)
const RANGE_SCALE := 3.0518509e-05  # 1 / 32767, the float at 0x180244d4
const MIN_DISTANCE := 1.0           # QSWaveMixSetDistanceMapping {1, 200, 1}
const HEARING_SQ := 0x9000000       # 24 cells: past this the exe stops the sound
const GLOBAL_ATT := 0x78            # inst+0x28 of a flag-1 (global) sound

# QMixer's per-ear gain at each azimuth bin the exe can reach (bins 1..30; bin
# 0 is listed for completeness). [left, right] = [A0 + A2, A1 + A3] of the
# 4-float rows at 0x180274b8, float32 sums, bin b centred on (b - 15) * 6 deg.
const EAR := [
	[1.0, 1.0], [1.0, 0.898068], [1.0, 0.746635], [1.0, 0.623463],
	[1.0, 0.464919], [1.0, 0.261422], [1.0, 0.141667], [1.0, 0.131007],
	[0.95, 0.210895], [0.95, 0.305219], [0.9, 0.402625], [0.9, 0.501282],
	[0.85, 0.55058], [0.85, 0.600275], [0.8, 0.65], [0.7, 0.7],
	[0.65, 0.8], [0.600275, 0.85], [0.550641, 0.85], [0.501343, 0.9],
	[0.402747, 0.9], [0.305585, 0.95], [0.210895, 0.95], [0.131007, 1.0],
	[0.144932, 1.0], [0.280129, 1.0], [0.464919, 1.0], [0.623463, 1.0],
	[0.746635, 1.0], [0.86877, 1.0], [1.0, 1.0],
]


# THE ORBITING VOICE (FUN_0048a810; sdt-audio.md "The orbiting voice"): its
# position is a CARTESIAN vector relative to the listener, the integer floats
# (cos_table[a] >> 15, sin_table[a] >> 15) of its angle, sent through
# QSWaveMixSetSourcePosition (0x0056fb9a). The driver's flag bit 0 is clear
# (it is set only from a config +8 bit 0x40, 0x56d21c, which neither config
# the game builds carries), so 0x56fb80 swaps the request's y and z: QMixer
# gets {x, sin, 0}, i.e. its HORIZONTAL plane (QMixer: x right, y ahead, z up —
# probed: (1, 1, 0) is 45 degrees right, (1, 0, 1) is overhead-right). The
# angle walks 14 integer points; QMixer's per-ear gain at each, at full
# volume, read back from the real DLL's mix (oracle sound_orbit):
const ORBIT_EAR := {
	Vector2i(-2, -2): Vector2(0.33, 0.126625),
	Vector2i(-2, -1): Vector2(0.437375, 0.092875),
	Vector2i(-2, 0): Vector2(0.5, 0.449),
	Vector2i(-2, 1): Vector2(0.447125, 0.116875),
	Vector2i(-1, -2): Vector2(0.38725, 0.2235),
	Vector2i(-1, 1): Vector2(0.671625, 0.14887625),
	Vector2i(0, -2): Vector2(0.3535, 0.3535),
	Vector2i(0, 1): Vector2(0.699875, 0.699875),
	Vector2i(0, 2): Vector2(0.349875, 0.349875),
	Vector2i(1, -2): Vector2(0.2435, 0.375),
	Vector2i(1, -1): Vector2(0.2875, 0.645875),
	Vector2i(1, 0): Vector2(0.999875, 0.999875),
	Vector2i(1, 1): Vector2(0.09237625, 0.707),
	Vector2i(2, 0): Vector2(0.5, 0.5),
}


# The engine's 16.16 cosine / sine tables (0x5de5e8 / 0x5ddde8): truncated
# toward zero (World.gd's LSME note), 2048 to a turn.
static func cos_t(a: int) -> int:
	return int(65536.0 * cos(TAU * float(a & 0x7ff) / 2048.0))


static func sin_t(a: int) -> int:
	return int(65536.0 * sin(TAU * float(a & 0x7ff) / 2048.0))


# FUN_0047fed0 / 0x47ff40: the point an orbit angle sends (`sar 0xf`, floor).
static func orbit_point(a: int) -> Vector2i:
	return Vector2i(cos_t(a) >> 15, sin_t(a) >> 15)


# [left, right] amplitude of an orbiting voice at angle `a` and channel volume
# 0..32767.
static func orbit_ear(a: int, volume: int) -> Vector2:
	var e: Vector2 = ORBIT_EAR.get(orbit_point(a), Vector2(0.7, 0.7))
	return e * (float(clampi(volume, 0, FULL)) / float(FULL))


# QMixer's volume on a channel no QSWaveMixSetVolume has reached: 10000 of
# 32767 (QMixer.dll run in Unicorn, oracle qmixer_pause; a refused SetVolume
# leaves the channel at its last value, and this is the first one).
const QMIXER_DEFAULT_VOLUME := 10000


# 0x5e4c90, read by 0x0056feb7: the driver's 0..127 -> 0..32767.
static func channel_volume(v: int) -> int:
	v = clampi(v, 0, 127)
	return FULL if v == 127 else v * 258


# 0x0048bff4: a sound's start volume, (table volume * SFX option) / 127.
static func start_volume(table_vol: int, sfx_byte: int) -> int:
	return (table_vol * sfx_byte) / 127


# 0x0048b1f1..0x0048b220: inst+0x28 from the squared distance (d2 <= 24 cells).
static func att127(d2: int) -> int:
	var f: int = (HEARING_SQ - clampi(d2, 0, HEARING_SQ)) / 0x900
	return (f * 127) >> 16


# 0x0048c014: the integer range QMixer is sent.
static func range_units(att: int) -> int:
	return (127 - att) << 4


# 0x0048c026: the integer azimuth (degrees) QMixer is sent for a pan byte.
# The float table at 0x5ae098 is -90 + 180 * i / 127 with entry 64 zeroed,
# truncated toward zero by __ftol (0x55bc54).
static func azimuth(pan_byte: int) -> int:
	var p := clampi(pan_byte, 0, 127)
	if p == 64:
		return 0
	return int(-90.0 + float(p) * 180.0 / 127.0)


# QMixer 0x1800df00: the 6-degree bin of an integer azimuth.
static func pan_bin(az: int) -> int:
	return posmod((az + 3) / 6 + 15, 60)


# QMixer 0x18006dbd + 0x18009460: the distance gain for an integer range.
static func distance_gain(range_int: int) -> float:
	var r := ROOM * float(range_int) * RANGE_SCALE
	return 1.0 if r <= MIN_DISTANCE else MIN_DISTANCE / r


# [left, right] amplitude QMixer mixes a MONO effect at: channel volume
# 0..32767, the exe's pan byte (+0x15) and attenuation byte (+0x28).
static func ear_gains(volume: int, pan_byte: int, att: int) -> Vector2:
	return ear_at(volume, pan_byte, distance_gain(range_units(att)))


# The same with the distance gain already worked out.
static func ear_at(volume: int, pan_byte: int, dist_gain: float) -> Vector2:
	var b := clampi(pan_bin(azimuth(pan_byte)), 0, EAR.size() - 1)
	var g := float(clampi(volume, 0, FULL)) / float(FULL) * dist_gain
	return Vector2(float(EAR[b][0]) * g, float(EAR[b][1]) * g)


# How to play [left, right] through an AudioStreamPlayer and an
# AudioEffectPanner: Vector2(volume_db, pan). Godot 4's panner on a mono
# stream gives left = x (1 - pan), right = x (1 + pan) (measured on 4.6.3 with
# AudioEffectCapture, 2026-10-23: pan 0.5 -> 0.5x / 1.5x), so the mean is the
# player volume and the difference over the sum is the pan — exact for mono.
static func player_mix(ear: Vector2) -> Vector2:
	var s := ear.x + ear.y
	if s <= 0.0:
		return Vector2(-80.0, 0.0)
	return Vector2(linear_to_db(s * 0.5), (ear.y - ear.x) / s)


# What a [left, right] pair comes back out as through that player + panner.
static func panner_out(volume_db: float, pan: float) -> Vector2:
	var x := db_to_linear(volume_db)
	return Vector2(x * (1.0 - pan), x * (1.0 + pan))


# The pan byte of a normalised pan (pan - 64) / 64 (SfxPlayer.attenuation's).
static func pan_byte_of(pan: float) -> int:
	return clampi(roundi(pan * 64.0 + 64.0), 0, 127)
