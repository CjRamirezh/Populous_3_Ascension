# The SEAM between the computer-player script VM (sim/AIScript.gd) and the game.
#
# `AIScript` decodes and executes Bullfrog's compiled AI scripts exactly as
# `D3DPopTB.exe` does. It owns everything that lives INSIDE the script — the
# token stream, the constant pool, `$0..$63`, the 48 `INT_ATTR_*` tuning bytes,
# the `EVERY` schedule and the language's pure constants. It owns nothing about
# the world. Every question about the world, and every order to the world, goes
# through this object.
#
# This class is the inert default: it answers 0, records the two pieces of
# per-player state the engine keeps in its own player record, and drops
# commands. Subclass it and override `internal()` and `command()` to give the
# scripts a game to play. `sim/AIMockSim.gd` is the test double.
#
# WHY A SEAM AT ALL. The 168 live DO commands are decoded as far as OPERANDS —
# how many, and what each one is (a constant-pool value, a language token, a
# destination variable). What they MEAN in the game is not decodable from the
# script data; it lives in the engine's game logic — and for the commands the
# shipped scripts actually use it is now decoded there (by-use table:
# docs/engine/decodes/ai_worship_residue.md §10).
# So the VM's job stops at "here is command 1059 ATTACK with these 13 decoded
# arguments", and the game's job starts there. Anything else would be the VM
# inventing behaviour.
extends RefCounted


# --- The global RNG the language's INT_RANDOM_100 draws from -----------------
#
# EvalField's case 0x4d5 (INT_RANDOM_100) is, verbatim:
#
#     seed = seed * 0x24a1 + 0x24df
#     seed = (seed >> 13) | (seed << 19)          ; a 32-bit rotate right by 13
#     return seed % 100
#
# The seed is `DAT_0089d178`, a GLOBAL the whole engine shares, set to
# 0x09d78afe when a level starts (0x0042bfa0). It lives here rather than on the
# script because every computer player draws from the same stream, so the order
# in which their scripts run is part of the result. A real sim should own this
# variable and make it part of its save state.
var _own_seed: int = 0x09d78afe
# The game RNG has ONE owner. When `rng_owner` is set (Main gives it People,
# whose `seed` every person routine draws from), this property IS that
# owner's `seed`, so a script's INT_RANDOM_100 and a walker's speed roll
# advance the same stream in the order they run (level1_hut_race.md 12.4).
# Unset (headless AI tests), the script keeps a private copy.
var rng_owner: Object = null
var rng_seed: int:
	get:
		return int(rng_owner.get("seed")) if rng_owner != null else _own_seed
	set(v):
		if rng_owner != null:
			rng_owner.set("seed", v & 0xffffffff)
		else:
			_own_seed = v


# ONE STEP OF THAT STREAM, returned raw. It lives here rather than in the VM
# because `INT_RANDOM_100` is not its only customer: the engine draws from the
# SAME global `0x0089d178` inside game code the scripts call into — NAV_CHECK's
# "pick a random enemy building / person" helpers `0x004f6100` and `0x004f6180`
# open with the identical `eax*0x24a1 + 0x24df ; ror 13` before their `div`.
# So issuing a NAV_CHECK perturbs the next INT_RANDOM_100, and that coupling is
# the engine's, not ours. Making it one function is what stops the two copies
# drifting apart.
func rng_next() -> int:
	var s := (rng_seed * 0x24a1 + 0x24df) & 0xffffffff
	s = ((s >> 13) | (s << 19)) & 0xffffffff
	rng_seed = s
	return s

# STATE_* toggles: 22 DO commands are pure flag writes into a 32-bit mask in
# the player record (engine: `player + 0x59a`, bit = token - 1028).
# `AIScript` decodes which bit and whether it is being set or cleared; storing
# it is the sim's business, so this default keeps them here rather than losing
# them. player -> mask.
var state_flags: Dictionary = {}

# DO SET_ATTACK_VARIABLE (token 1081) writes the RAW constant-pool value — not
# an evaluated one — into a 16-bit field of the player record (engine:
# `player + 0x5a8`). player -> value.
var attack_variable: Dictionary = {}


# --- What a running script READS --------------------------------------------
#
# Called for every `INTERNAL_VAL` constant-pool entry the VM does not resolve
# itself. `symbol` is the raw index from `symbols.json`:
#
#   0..999      the low table (engine descriptor array 0x005ae490).
#               INT_GAME_TURN is 0 and is answered by the VM from the turn it
#               was handed. The others are tribe people/mana counts. NOTE the
#               VM has ALREADY applied the engine's two per-player biases here
#               (index 1 -> 1 + player + 1, index 6 -> 6 + player), so what
#               arrives is the resolved index: 2..5 are BLUE/RED/YELLOW/GREEN
#               people, 6..9 `killed_by_human[tribe]` -- of which 6 is a HOLE,
#               because the bias lands a blue player on the descriptor's own
#               kind-99 marker and EvalField's unsigned compare against 5 (above goes to the default arm) sends that to
#               the default arm (0x48f9a7).
#   1000..1047  INT_ATTR_* -- never reaches here, the script owns them.
#   1048        INT_MY_MANA
#   1049..1065  INT_M_SPELL_*_COST
#   1066..1145  building counts, per tribe (M/B/R/Y/G x 16)
#   1146..1175  person counts, per tribe (M/B/R/Y/G x 6)
#   1176..1183  ONE 4x4 kill matrix read from both ends -- 1176..1179 are
#               `kills[player][victim]` (0x48f57c) and 1180..1183 are
#               `kills[killer][player]` (0x48f5a8), and the two arms compute
#               the identical base 0x89dbe7 = player record +0xa1f.
#   1184..1225  never reaches here: pure language constants.
#   1226..1236  vehicle counts, INT_CP_FREE_ENTRIES
#   1237        never reaches here: INT_RANDOM_100.
#   1238..1242  shaman defenders, camera angle/x/z, shield cost
#   1243..1246  never reaches here: pure constants.
#
# Return a plain signed integer. 0 is a safe answer for anything unmodelled —
# it is what the engine's own default arm returns for the one hole (1215).
func internal(_player: int, _symbol: int) -> int:
	return 0


# --- What a running script DOES ---------------------------------------------
#
# Called once per executed `DO`, for all 168 live commands.
#
#   token  1028..1223, the language token (`symbols.json` names it)
#   name   the community compiler's name for it, e.g. "ATTACK"
#   args   one Dictionary per operand, in order:
#            raw    the literal code word
#            kind   "value" | "enum" | "raw" | "dest" | "token" | "symbol"
#                   (the decoded `how` of tools/ai_opcodes.json; "symbol" also
#                   carries `symbol` = Fields[raw].Value and `type`)
#            value  for "value": the constant-pool entry put through EvalField
#                   for "enum" : the language token, when raw >= 1000, else the
#                                evaluated pool entry (the engine's own
#                                fallback -- see COUNT_PEOPLE_IN_MARKER)
#                   for "raw"  : the raw word again. The engine neither
#                                evaluates nor branches on these; they are
#                                destinations, or values a helper reads in a
#                                loop. NOT evaluating them is the faithful
#                                choice: EvalField has side effects
#                                (INT_RANDOM_100 advances the global seed).
#
# The RETURN VALUE matters for the 28 commands that are QUERIES: their handler
# ends with `UserVars[Fields[dest].Value] = result`, so whatever you return
# lands in the script's `$n` and the script's next `IF` reads it. Returning 0
# is the honest answer for a command you have not implemented.
func command(_player: int, _token: int, _name: String, _args: Array) -> int:
	return 0


# The values a multi-destination query writes through its operands 1.. (only
# 1191 CHECK_IF_PERSON_PREACHED_TO has any: `byte[0x98cecc]` / `[0x98cecd]`,
# written only when its operand 0 result is non-zero). `k` is the index into
# AIScript.QUERY_DEST[token].
func query_extra(_player: int, _token: int, _k: int) -> int:
	return 0


# --- Decoded per-player state the engine keeps in its player record ----------

# player -> a WeakRef to the `AIScript` running for him, published by
# `run_turn`. The engine keeps a computer player's attribute array as a global
# indexed by the player (`0x009607ea + 48 * player`), so its task executors
# reach it with no script in hand; this is the equivalent lookup.
#
# WEAK on purpose: the script already holds the sim (`_sim`), so a strong link
# back is a RefCounted cycle, and GDScript does not collect one — the census
# grew "ObjectDB instances leaked at exit" the moment this was added. Whoever
# runs the script owns it (Main's `ai_scripts`, the census's local).
var scripts: Dictionary = {}


func register_script(player: int, script) -> void:
	scripts[player] = weakref(script)


func script_for(player: int):
	var w = scripts.get(player, null)
	return w.get_ref() if w != null else null


func set_state(player: int, bit: int, on: bool) -> void:
	var mask: int = int(state_flags.get(player, 0))
	if on:
		mask |= 1 << bit
	else:
		mask &= ~(1 << bit)
	state_flags[player] = mask


func get_state(player: int, bit: int) -> bool:
	return (int(state_flags.get(player, 0)) & (1 << bit)) != 0


func set_attack_variable(player: int, value: int) -> void:
	attack_variable[player] = value


# --- The spell-cast tally, `player + 0xc26 + M_SPELL id` ----------------------
#
# One BYTE per player per spell, counting every spell that player has cast this
# level. It is what `GET_SPELLS_CAST` reads, and it lives here rather than in
# the spell code for the same reason `state_flags` does: in the engine it is a
# field of the player record.
#
# Decoded — the increment is a single instruction inside the spell-thing
# constructor `0x004c14c0`, four instructions after the shot's own creation:
#
#   0x004c189b   al = byte[thing + 0x2b]           ; the spell thing's M_SPELL id
#   0x004c189e   if al > 0x15 (unsigned): skip      ; ids 0..21 only
#   0x004c18a6   byte[ecx + ebp + 0xc26]++        ; ebp = the caster's record
#
# `ebp` is the same player-record pointer the bucket charge uses eight
# instructions earlier (the address ebp + ecx*4 + 0x53e formed at 0x004c1802), which
# is what pins the base. The array is zeroed at player init (a pointer to
# [esi + 0xc26] formed at 0x0042b6fb, then five dword stores of 0), so it counts from
# the start of the level and never decays: nothing in either binary decrements
# it, and there is no per-turn drain over it (the only per-turn countdown in
# that neighbourhood is the single byte at +0xc24, 0x004ec71c).
#
# HOW IT IS FOUND, because this project's notes say to name the search: it has
# ONE absolute reference in the whole image — the read in the query handler at
# 0x00492847 — so `popxref.py` alone says "no writers", exactly the false
# negative CLAUDE.md warns about. The writer carries the offset as an
# instruction DISPLACEMENT (`0xc26`), which is a third search neither
# `popxref.py` (absolutes) nor `popcalls.py` (relative calls) performs. A linear
# capstone sweep does not find it either: the sweep desynchronises on embedded
# data and reported zero hits for 0xc26 in both binaries. Byte-searching for
# the little-endian displacement and re-disassembling from several backward
# offsets — the same trick `popcalls.py` uses for call targets — finds it.
#
# It is a BYTE, so the 256th cast of one spell reads as 0 again. Reproduced
# rather than widened: the scripts compare it against small numbers and the
# wrap is the engine's own behaviour.
const SPELL_CAST_MAX_ID := 21         # an unsigned compare of al against 0x15, above skips
var spells_cast: Dictionary = {}      # player -> PackedByteArray[22]


func note_spell_cast(player: int, spell_id: int) -> void:
	if spell_id < 0 or spell_id > SPELL_CAST_MAX_ID:
		return
	if not spells_cast.has(player):
		var row := PackedByteArray()
		row.resize(SPELL_CAST_MAX_ID + 1)
		spells_cast[player] = row
	var counts: PackedByteArray = spells_cast[player]
	counts[spell_id] = (counts[spell_id] + 1) & 0xff
	spells_cast[player] = counts


func spell_cast_count(player: int, spell_id: int) -> int:
	if spell_id < 0 or spell_id > SPELL_CAST_MAX_ID:
		return 0
	if not spells_cast.has(player):
		return 0
	var counts: PackedByteArray = spells_cast[player]
	return int(counts[spell_id])


# --- THE SPELL RATE LIMITER: 22 leaky buckets at `player + 0x53e` -------------
#
# 22 records of 4 bytes, `{u8 used, u8 count, u16 timer}`, index = M_SPELL id
# 0..21. The array ENDS EXACTLY on the flags dword: `0x53e + 22*4 = 0x596`, and
# the init loop `0x00461e05` runs 0x16 iterations (the count loaded into ecx) writing `count = 1`
# at `player + 0x53f` in steps of 4. Two independent facts pinning one stride.
#
# WHAT EACH FIELD IS, from the four routines that touch them:
#
#   +0x53e  used   how many charges of this spell the player has spent
#   +0x53f  count  the RATE: 64 turns per charge released. This is the only
#                  field a script can write, and the only per-level pacing
#                  number the campaign ships.
#   +0x540  timer  turns until the next charge is released
#
#   0x0048ddf6  SET_BUCKET_COUNT_FOR_SPELL (token 1173), two operands, whose
#               store at 0x0048de4d is
#                   a byte store to [edi + ebx*4 + 0x53f] of the low byte of the value
#               — an EIGHT-BIT store of a value EvalField produced as a full
#               32-bit int. See `set_bucket_count` for what that costs.
#   0x004f20b0  the reload: a byte load from [ecx+edx*4+0x53f], shifted left by 6, then return,
#               i.e. `count * 64`.
#   0x004615f0  the per-turn drain, called per player immediately before
#               ScriptExec at 0x0046167f — so a script always sees the state
#               AFTER that turn's drain.
#   0x004c17b7  the per-cast charge, inside the spell-thing constructor
#               0x004c14c0, eight instructions before the increment of the byte
#               [ecx+ebp+0xc26] that `spells_cast` above reproduces. The two
#               are siblings in one routine, which is what pins both bases.
#   0x004f2100  the gate, plus 0x004f4f60 and 0x004f5070: refuse when
#               `used[s] >= max_charges(s)`.
#   0x004f20e0 / 0x004f20f0 / 0x004f20d0  SET_BUCKET_USAGE ON / OFF / read —
#               bit 0x40000 of `dword[player + 0x596]`, and those two writers
#               are the ONLY writers of that bit in either binary.
#
# NOTHING SCRIPT-VISIBLE READS ANY OF IT, and that is decoded rather than
# assumed: a full displacement enumeration of the EvalField arm region
# 0x0048f3c0..0x0048fa08 reaches nothing in 0x53e..0x596, and neither bucket
# token is among the 28 that store to `UserVars`. So this gates spell CASTS and
# answers no question — which is why the census moves by exactly zero, and that
# is the predicted, correct result rather than a disappointment.
#
# THE FLAG IS WHAT MAKES IT COMPUTER-ONLY. The storage is in every player
# record; `0x0042b660` routes the local player past the `count = 1` init, and
# only `SET_BUCKET_USAGE` — a script command — ever sets bit 0x40000. A human's
# casts therefore charge nothing and are gated by nothing.
const BUCKET_SPELLS := 22             # the count 0x16 loaded at 0x00461df8
const BUCKET_TIMER_SHIFT := 6         # a shift left by 6 at 0x004f20c1 — 64 turns
const BUCKET_INIT_COUNT := 1          # a byte store of 1 at 0x00461e0b
const BUCKET_COUNT_MASK := 0xff       # the store at 0x0048de4d is a byte store
const BUCKET_TIMER_MAX := 0xffff      # the timer field is a u16

var bucket_usage: Dictionary = {}     # player -> bool, bit 0x40000 of +0x596
var bucket_used: Dictionary = {}      # player -> PackedByteArray[22]  +0x53e
# ...and `count` is a PackedInt32Array even though the engine's field is a
# BYTE, deliberately. A PackedByteArray would truncate on assignment all by
# itself, which sounds harmless and is not: it makes the byte-ness an accident
# of the container rather than a decoded behaviour, and — measured — it makes
# `test_ai_spell_buckets`' 640 -> 128 assertion UNABLE TO FAIL when the mask in
# `set_bucket_count` is deleted. A guard that cannot fail guards nothing
# (CLAUDE.md). Wide storage plus one explicit mask puts the truncation in
# exactly one place, where the disassembly says it happens and where a test can
# catch its removal.
var bucket_count: Dictionary = {}     # player -> PackedInt32Array[22] +0x53f
var bucket_timer: Dictionary = {}     # player -> PackedInt32Array[22] +0x540


func _bucket_row(player: int) -> void:
	if bucket_count.has(player):
		return
	var used := PackedByteArray()
	used.resize(BUCKET_SPELLS)
	var count := PackedInt32Array()
	count.resize(BUCKET_SPELLS)
	for i in range(BUCKET_SPELLS):
		count[i] = BUCKET_INIT_COUNT
	var timer := PackedInt32Array()
	timer.resize(BUCKET_SPELLS)
	bucket_used[player] = used
	bucket_count[player] = count
	bucket_timer[player] = timer


# `0x004f20e0` sets bit 0x40000, `0x004f20f0` clears it. No campaign script
# ever calls OFF — 94 statements, all ON — so the clear path is dead in the
# shipped campaign. Reproduced anyway; it costs one branch.
func set_bucket_usage(player: int, on: bool) -> void:
	_bucket_row(player)
	bucket_usage[player] = on


func bucket_usage_on(player: int) -> bool:                 # `0x004f20d0`
	return bool(bucket_usage.get(player, false))


# DO SET_BUCKET_COUNT_FOR_SPELL <spell> <value>, AND THE BYTE TRUNCATION IS
# DELIBERATE. `0x0048de4d` is a byte store of the low byte to [edi + ebx*4 + 0x53f]: the operand
# arrives from EvalField as a full 32-bit integer and only its low byte is
# stored. Four shipped statement values exceed 255 and every one of them is
# silently rewritten, 47 times each:
#
#     Volcano        640 -> 128       Firestorm      320 -> 64
#     Angel of Death 408 -> 152       Volcano        320 -> 64
#
# THIS LOOKS LIKE A BUG WE SHOULD FIX AND IT IS NOT OURS TO FIX. Every one of
# the 47 scripts that uses buckets writes the table twice — a larger set under
# `IF (INT_MY_NUM_PEOPLE < 80)` and EXACTLY HALF of each under the ELSE — so a
# bigger `count` is a longer reload and therefore a rarer cast, and the intent
# is plainly "cast these less often while the tribe is small". After the
# truncation:
#
#     Volcano        128 vs  64   ratio 2.00   intent preserved
#     Firestorm       64 vs 180   ratio 0.36   INVERTED, 2.81x too often
#     Angel of Death 152 vs 204   ratio 0.75   INVERTED, 1.34x too often
#
# so a small computer tribe gets its two most devastating spells MORE often
# than a large one. That is real, observable behaviour of the original, it is
# one instruction wide, and `test_ai_spell_buckets` asserts `640 -> 128` so
# nobody "corrects" it later. Chosen: reproduce — docs/formats/
# ai-computer-player.md, Part 6 decision 1.
#
# No bounds check on the spell index either (`edi + ebx*4 + 0x53f` with
# whatever EvalField returned). The shipped corpus only ever names the 16
# castable ids, and an out-of-range one is dropped here rather than scribbling
# into a neighbouring field the way the engine would.
func set_bucket_count(player: int, spell: int, value: int) -> void:
	if spell < 0 or spell >= BUCKET_SPELLS:
		return
	_bucket_row(player)
	var count: PackedInt32Array = bucket_count[player]
	count[spell] = value & BUCKET_COUNT_MASK               # a byte store of the low byte
	bucket_count[player] = count


func bucket_count_of(player: int, spell: int) -> int:
	if spell < 0 or spell >= BUCKET_SPELLS:
		return 0
	_bucket_row(player)
	var row: PackedInt32Array = bucket_count[player]
	return int(row[spell])


func bucket_used_of(player: int, spell: int) -> int:
	if spell < 0 or spell >= BUCKET_SPELLS:
		return 0
	_bucket_row(player)
	var row: PackedByteArray = bucket_used[player]
	return int(row[spell])


func bucket_timer_of(player: int, spell: int) -> int:
	if spell < 0 or spell >= BUCKET_SPELLS:
		return 0
	_bucket_row(player)
	var row: PackedInt32Array = bucket_timer[player]
	return int(row[spell])


# `0x004f20b0`, the reload — `count * 64`, read as a BYTE.
func bucket_reload(player: int, spell: int) -> int:
	return (bucket_count_of(player, spell) << BUCKET_TIMER_SHIFT) & BUCKET_TIMER_MAX


# THE PER-TURN DRAIN, `0x004615f0`, transcribed instruction for instruction:
#
#     if (!usage) return                                    0x00461618
#     esi = player + 0x540                    ; &timer[0]    0x0046161c
#     for (ebx = 0; ebx < 0x16; ebx++, esi += 4) {
#         ax = word[esi]        ; if (!ax) continue          0x00461625
#         if (--ax, word[esi] = ax, ax) continue             0x0046162a
#         al = byte[esi-2]      ; if (!al) continue          0x00461634
#         if (--al, byte[esi-2] = al, !al) continue          0x0046163d
#         word[esi] = reload(player, ebx)                    0x00461646
#     }
#
# Two details worth keeping, because both are easy to smooth over and both
# change the shape of the curve. A timer already at 0 is NOT restarted here —
# only a cast seeds it — so an untouched bucket is inert forever. And when
# `used` falls to 0 the timer is deliberately left at 0 rather than reloaded,
# which is the leak stopping at an empty bucket instead of free-running.
func bucket_drain(player: int) -> void:
	if not bucket_usage_on(player):
		return
	_bucket_row(player)
	var used: PackedByteArray = bucket_used[player]
	var timer: PackedInt32Array = bucket_timer[player]
	for s in range(BUCKET_SPELLS):
		var t: int = timer[s]
		if t == 0:
			continue
		t = (t - 1) & BUCKET_TIMER_MAX
		timer[s] = t
		if t != 0:
			continue
		var u: int = used[s]
		if u == 0:
			continue
		u -= 1
		used[s] = u
		if u == 0:
			continue
		timer[s] = bucket_reload(player, s)
	bucket_used[player] = used
	bucket_timer[player] = timer


# THE PER-CAST CHARGE, `0x004c17b7`, inside the spell-thing constructor. Called
# from Main's `_queue_spell_shot` — our `0x004c14c0` — beside `note_spell_cast`,
# because that is where the engine does it.
#
#     if (!usage) return                                     0x004c17c2
#     max = max_charges(spell)                               0x004c17c4..fb
#     if (used[spell] < max) used[spell]++                   0x004c180d
#     if (timer[spell] == 0)                                 0x004c1821
#         timer[spell] = reload(player, spell)               0x004c1829
#
# The `used` cap is the same `max_charges` the gate compares against, so a
# saturated bucket stops counting rather than running away — and the timer seed
# is what starts the drain for a spell nobody has cast yet.
func charge_spell_bucket(player: int, spell: int) -> void:
	if spell < 0 or spell >= BUCKET_SPELLS:
		return
	if not bucket_usage_on(player):
		return
	_bucket_row(player)
	var used: PackedByteArray = bucket_used[player]
	var cap := spell_max_charges(spell)
	if int(used[spell]) < cap:
		used[spell] = int(used[spell]) + 1
		bucket_used[player] = used
	var timer: PackedInt32Array = bucket_timer[player]
	if int(timer[spell]) == 0:
		timer[spell] = bucket_reload(player, spell)
		bucket_timer[player] = timer


# THE GATE, `0x004f2100`:
#
#     edi = player record, from the caster thing's owner byte +0x2f
#     if (!(byte[edi+0x598] & 4)) return 1     ; bit 0x40000 of the +0x596 dword
#     eax = 0x004c2d50(spell)                  ; max_charges
#     ecx = byte[edi + spell*4 + 0x53e]        ; used
#     return ecx < eax
#
# `0x004f4f60` and `0x004f5070` are the same test in a list walk and a single
# check. Between them there are 22 call sites, and at 19 of them a full bucket
# simply stops the cast; only the list-walking one moves on to another spell.
#
# NOT REACHED FROM ANYWHERE IN THIS GAME YET, and that is named rather than
# hidden: all 22 sites are inside the engine's spell-SELECTION code, and this
# project has no computer player that chooses a spell to cast. The state
# machine above IS live — the drain runs every AI turn and the charge runs on
# every cast — so what is missing is a caller for this one predicate, not the
# data behind it. Repayment: the spell-casting AI, which is step 7's own
# dependency in docs/formats/ai-computer-player.md.
func may_cast_spell(player: int, spell: int) -> bool:
	if spell < 0 or spell >= BUCKET_SPELLS:
		return true                                # no arm refuses on range
	if not bucket_usage_on(player):
		return true                                # returns 1
	return bucket_used_of(player, spell) < spell_max_charges(spell)


# --- max_charges: M_SPELL byte +45, via gamedata/spells.json -----------------
#
# `0x004c2d50`, whose seven relative callers `tools/popcalls.py` finds and
# `popxref.py` cannot — the routine has no absolute references at all. Four of
# them compare its result against the per-player one-off charge nibble
# `0x004c2b40` returns, which is what identifies it as a CHARGE CAP rather than
# anything bucket-specific. It is NOT `bucket_depth`; the buckets merely reuse
# it.
#
# The land-shaping phase substitutes byte +46 for +45 (a byte test of [0x89d17c]
# against 0x20 at the top of the same routine), which zeroes the cap for every spell
# but the three land ones. That phase is not modelled here; the +46 column is
# loaded beside +45 so the substitution is one line away when it is.
static var _spell_max_charges := PackedByteArray()
static var _spell_max_charges_phase := PackedByteArray()
static var _spell_charges_loaded := false


static func load_spell_table(path := "res://gamedata/spells.json") -> bool:
	if _spell_charges_loaded:
		return not _spell_max_charges.is_empty()
	_spell_charges_loaded = true
	if not FileAccess.file_exists(path):
		return false
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (doc is Dictionary):
		return false
	var rows = doc.get("spells", null)
	if not (rows is Array):
		return false
	var caps := PackedByteArray()
	var phase := PackedByteArray()
	caps.resize(BUCKET_SPELLS)
	phase.resize(BUCKET_SPELLS)
	for r in (rows as Array):
		var id := int(r.get("id", -1))
		if id < 0 or id >= BUCKET_SPELLS:
			continue
		caps[id] = int(r.get("max_charges", 0))
		phase[id] = int(r.get("max_charges_land_phase", 0))
	_spell_max_charges = caps
	_spell_max_charges_phase = phase
	return true


static func spell_max_charges(spell: int) -> int:
	if spell < 0 or spell >= BUCKET_SPELLS:
		return 0
	load_spell_table()
	if _spell_max_charges.is_empty():
		return 0
	return int(_spell_max_charges[spell])


static func spell_max_charges_land_phase(spell: int) -> int:
	if spell < 0 or spell >= BUCKET_SPELLS:
		return 0
	load_spell_table()
	if _spell_max_charges_phase.is_empty():
		return 0
	return int(_spell_max_charges_phase[spell])


# --- SET_MARKER_ENTRY (token 1091): ten engine slots, TWELVE HERE ------------
#
# A per-player array at `player + 0x476`, stride 8, of
# `{int8 markerA, int8 markerB, u8 count0..count3}`. Both marker ids are stored
# RAW and read back with `movsx`, so -1 is the "no second marker" sentinel; the
# four counts are clamped 0..100 on the way in (`0x004900a2..0x00490101`, four
# identical pairs of signed compares against 0 and 0x64) and read back
# unsigned. The engine allocates TEN: `0x00461db4` loads the count 0xa for a loop
# writing both id bytes of each entry and stepping by 8.
#
#   0x0048ff60  the handler. Seven operands, evaluated in order, and the writes
#               at 0x00490106 are
#                   edx = player + index*8
#                   byte[edx+0x476] = op1   byte[edx+0x477] = op2
#                   byte[edx+0x478] = op3   byte[edx+0x479] = op4
#                   byte[edx+0x47a] = op5   byte[edx+0x47b] = op6
#               with NO BOUNDS CHECK on the index.
#   0x004e65c4  MARKER_ENTRIES reads it back — a sign-extended byte load from [ebp + edi*8 +
#               0x476] — with no bounds check either, and by the identical
#               arithmetic.
#
# THE FAITHFUL RULES REPRODUCE THE OVERRUN (GameAISim.set_marker_entry): there
# indices 10 and 11 are views on SET_SPELL_ENTRY's records 0 and 1, byte for
# byte, because the overrun is not inert — level 11's green shaman gets a Swamp
# entry from it and level 18's yellow a garbage-range scan (decoded in
# docs/formats/ai-computer-player.md "The marker overrun"). Everything below
# is the ASCENSION rules' departure.
#
# TWELVE, NOT TEN, AND IT IS A CHOSEN DEPARTURE (CLAUDE.md rule 5;
# docs/history/DECISIONS.md 2026-08-18; docs/formats/ai-computer-player.md Part 6 decision
# 2). Seven shipped statements in four scripts write indices 10 and 11, and
# three of those scripts then read them straight back with
# `DO MARKER_ENTRIES 9 10 11 -1` — so the author plainly meant twelve entries
# and the engine allocated ten. What the overrun lands on is decoded, not
# guessed: the very next field is `SET_SPELL_ENTRY`'s table (token 1108,
# writer `0x004903fe`, 8 records of 12 bytes based at `player + 0x4c6`, walked
# every pass by `0x004d1450`), so index 10 overwrites spell entry 0's mana
# margin and index 11 overwrites its SPELL ID.
#
# Two facts make sizing the array 12 free rather than lossy:
#   * the write and the read use the SAME unchecked `+0x476 + 8*i`, so what
#     index 10 or 11 stores is exactly what MARKER_ENTRIES reads back. A
#     12-entry array is byte-for-byte identical for every marker consumer.
#   * none of the four spilling scripts contains a single SET_SPELL_ENTRY
#     statement, so in the original the corruption lands on a table that script
#     never fills. This project DOES build that table now (GameAISim.
#     spell_entries, the shaman's own spells R.2), as a separate array, so the
#     twelve-slot row is what keeps the overrun out of it: in the original,
#     those scripts' index-10/11 writes put marker bytes into spell entry 0.
# The only thing dropped is the corruption itself, which is a Bullfrog memory
# bug with no gameplay gain. MARKER_ENTRY_SLOTS_ENGINE is kept as the engine's
# number for that record (test_ai_marker_entries holds the arithmetic), not
# read by the sim on purpose.
const MARKER_ENTRY_SLOTS_ENGINE := 10     # the count 0xa loaded at 0x00461dc1
const MARKER_ENTRY_SLOTS := 12            # OURS — the departure above
const MARKER_ENTRY_COUNT_MAX := 100       # a signed compare against 0x64 at 0x004900b3
const MARKER_ENTRY_NONE := -1             # a byte store of bl = 0xff

var marker_entries: Dictionary = {}       # player -> Array[12] of Dictionary
# The campaign's RULES (CLAUDE.md rule 5). Main sets it at level load. Under the
# Faithful rules GameAISim maps indices 10 and 11 onto spell entries 0 and 1, as
# the engine's unchecked index does; under the Ascension rules the twelve slots
# above stand on their own.
var ascension_rules := false
# The last four records MARKER_ENTRIES resolved, per player. The engine copies
# them into a type-0x18 task slot; we have no executor for that type, so this
# is where they land instead — see `GameAISim.marker_entries_payload`.
var marker_entries_last: Dictionary = {}


func _marker_entry_row(player: int) -> Array:
	if not marker_entries.has(player):
		var row: Array = []
		for i in range(MARKER_ENTRY_SLOTS):
			# `0x00461db4` writes both id bytes and leaves the counts alone;
			# the record is zeroed with the rest of the player struct.
			row.append({"a": MARKER_ENTRY_NONE, "b": MARKER_ENTRY_NONE,
				"counts": [0, 0, 0, 0]})
		marker_entries[player] = row
	return marker_entries[player]


static func _clamp_count(v: int) -> int:
	return clampi(v, 0, MARKER_ENTRY_COUNT_MAX)


# The engine stores a BYTE and reads it back with `movsx`, so a marker id round
# trips as signed 8-bit — which is what makes -1 the sentinel.
static func _as_int8(v: int) -> int:
	var b := v & 0xff
	return b - 256 if b >= 128 else b


# `0x0048ff60` / `0x00490106`. Marker ids stored raw as int8, counts clamped.
func set_marker_entry(player: int, index: int, a: int, b: int,
		counts: Array) -> void:
	if index < 0 or index >= MARKER_ENTRY_SLOTS:
		return
	var row := _marker_entry_row(player)
	var c: Array = [0, 0, 0, 0]
	for i in range(4):
		c[i] = _clamp_count(int(counts[i]) if i < counts.size() else 0)
	row[index] = {"a": _as_int8(a), "b": _as_int8(b), "counts": c}


func marker_entry(player: int, index: int) -> Dictionary:
	if index < 0 or index >= MARKER_ENTRY_SLOTS:
		return {}
	var row := _marker_entry_row(player)
	return row[index]
