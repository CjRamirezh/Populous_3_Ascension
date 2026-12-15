extends RefCounted
#
# PER-TRIBE SPELL CHARGES — the byte at `0x96071e + 56*tribe + spell`: its LOW
# nibble is charges held (free casts), its HIGH nibble the "single-shot" marks a
# ONCE grant adds (docs/engine/mana.md §8, docs/engine/decodes/worship.md §4.3).
#
#   add_charge     FUN_004c2cd0(spell, tribe, 1): +1 unless already at the cap
#                  `spell[+0x2d]` = SP_1_OFF_MAX_<name> at runtime (bindings
#                  260-280); the nibble never passes 15.
#   add_single     FUN_004c2aa0: high nibble +1, NOT capped by the cap.
#   spend          the cast sites (0x43fd37, 0x4dfa73): one charge and, if any,
#                  one single-shot mark (FUN_004c2a50 decrements only if > 0).
#
# Also the OWNED masks a grant can set in play (`+0x00` spells, `+0x04` and
# `+0x0c` buildings) for tribes other than the local player, whose masks live in
# Main's LevelHeader.
#
# And the charges MANA INCOME buys for the human player's OWNED spells
# (`charge_turn`, FUN_0041a590 0x41a930..0x41aa5b, mana.md §8c) plus the
# level-start fill to the cap (`fill_owned`, FUN_0041aeb0). A cast of an owned
# spell with no charge pays its cost from the pool (code 1 of FUN_004c28a0).
#
# CHARGING ON/OFF per spell — the dword at `0x96071a + 56*tribe`, bit
# `spell - 1` SET = this spell is NOT charged (FUN_004c2ba0 reads it, 0x4c2be0
# clears a bit, 0x4c2c10 sets one). It starts as the level header's `+0x10`
# (the player record is the header's first 56 bytes). Right-clicking a spell
# tile (FUN_0049e650, decoded 2026-10-05, mana.md §8e) sends one of three
# commands, whose handlers are `set_charging`, `set_all_charging` and
# `solo_charging` below; the earner skips a switched-off spell entirely, so its
# share of the income goes to the others.

const NUM_SPELLS := 22
const NIBBLE_MAX := 15
const CAP_DEFAULT := 4

# spell id -> the SP_1_OFF_MAX suffix constant.dat binds (ids are M_SPELL).
const CAP_NAME := {
	2: "BLAST", 3: "BOLT", 4: "WWIND", 5: "PLAGUE", 6: "INVIS", 7: "HYPNO",
	8: "FIREST", 9: "GARMY", 10: "EROSION", 11: "SWAMP", 12: "LBRIDGE",
	13: "AOD", 14: "QUAKE", 15: "FLATTEN", 16: "VOLCANO", 17: "CONVERT",
	18: "ARMAGEDDON", 19: "SHIELD", 20: "BLOODLUST", 21: "TELEPORT",
}

# Where the binding row's name differs from CAP_NAME (the file line's).
const BIND_NAME := {18: "ARMA"}

var caps: PackedInt32Array = PackedInt32Array()
var _charges := {}      # tribe -> PackedByteArray(NUM_SPELLS)
var _single := {}       # tribe -> PackedByteArray(NUM_SPELLS)
var owned_spells := {}  # tribe -> int mask, bits granted in play
var acc := {}           # tribe -> PackedInt32Array, player[+0x969 + 4*spell]
# spell id -> the spell table's class word (+0x00): 0 none, 2 a GUEST spell,
# which charges only under `[0x89d17d] & 1` (FUN_004c2ca0) — never, here.
var spell_class: PackedInt32Array = PackedInt32Array()
var owned_buildings := {}
var once_buildings := {}
var charge_off := {}    # tribe -> int, the 0x96071a mask (bit spell - 1)
# Packet 0x75's memory: player[+0x9e9] (bit 0 = solo mode on, bit s = spell s
# was charging before) and player[+0xc25] (the spell charged alone).
var solo_saved := {}    # tribe -> int
var solo_spell := {}    # tribe -> int


func _init(constants = null) -> void:
	spell_class.resize(NUM_SPELLS)
	var f := FileAccess.open("res://gamedata/spells.json", FileAccess.READ)
	if f != null:
		var d = JSON.parse_string(f.get_as_text())
		if d is Dictionary:
			for r in d.get("spells", []):
				var id := int(r.get("id", -1))
				if id > 0 and id < NUM_SPELLS:
					spell_class[id] = int(r.get("class", 0))
	caps.resize(NUM_SPELLS)
	for i in range(NUM_SPELLS):
		caps[i] = 0 if i == 0 else CAP_DEFAULT
		if CAP_NAME.has(i) and constants != null:
			# The BINDING row's value: Armageddon's row is SP_1_OFF_MAX_ARMA,
			# which no file line matches (the line says ..._ARMAGEDDON), so
			# its compiled 1 runs; runtime() knows that, geti() cannot.
			var cname := "SP_1_OFF_MAX_" + String(BIND_NAME.get(i, CAP_NAME[i]))
			caps[i] = constants.runtime(cname,
				constants.geti("SP_1_OFF_MAX_" + String(CAP_NAME[i]), CAP_DEFAULT))


func _row(d: Dictionary, tribe: int) -> PackedByteArray:
	if not d.has(tribe):
		var b := PackedByteArray()
		b.resize(NUM_SPELLS)
		d[tribe] = b
	return d[tribe]


func charges(tribe: int, spell: int) -> int:
	if spell <= 0 or spell >= NUM_SPELLS or not _charges.has(tribe):
		return 0
	return int((_charges[tribe] as PackedByteArray)[spell])


func single_shots(tribe: int, spell: int) -> int:
	if spell <= 0 or spell >= NUM_SPELLS or not _single.has(tribe):
		return 0
	return int((_single[tribe] as PackedByteArray)[spell])


func cap(spell: int) -> int:
	return int(caps[spell]) if spell >= 0 and spell < NUM_SPELLS else 0


# FUN_004c2cd0. Returns whether a charge was added.
func add_charge(tribe: int, spell: int) -> bool:
	if spell <= 0 or spell >= NUM_SPELLS:
		return false
	var row := _row(_charges, tribe)
	var cur := int(row[spell])
	if cur >= cap(spell):
		return false
	row[spell] = mini(cur + 1, NIBBLE_MAX)
	_charges[tribe] = row
	return true


# The level-start value of the charge nibble: player 0's from the level header
# (+20 + spell), a computer player's from its CPATR record (+0x64 + spell),
# copied raw into the availability record (`0x42ca12`, `0x485f15`) — no cap.
func set_start(tribe: int, spell: int, n: int) -> void:
	if spell <= 0 or spell >= NUM_SPELLS:
		return
	var row := _row(_charges, tribe)
	row[spell] = n & NIBBLE_MAX
	_charges[tribe] = row


# FUN_004c2aa0.
func add_single(tribe: int, spell: int) -> void:
	if spell <= 0 or spell >= NUM_SPELLS:
		return
	var row := _row(_single, tribe)
	row[spell] = mini(int(row[spell]) + 1, NIBBLE_MAX)
	_single[tribe] = row


# A cast that a charge covers: one charge and one single-shot mark.
func spend(tribe: int, spell: int) -> bool:
	if charges(tribe, spell) <= 0:
		return false
	var row := _row(_charges, tribe)
	row[spell] = int(row[spell]) - 1
	_charges[tribe] = row
	if single_shots(tribe, spell) > 0:
		var srow := _row(_single, tribe)
		srow[spell] = int(srow[spell]) - 1
		_single[tribe] = srow
	return true


func grant_owned_spell(tribe: int, spell: int) -> void:
	owned_spells[tribe] = int(owned_spells.get(tribe, 0)) | (1 << spell)


# 0x004c2c60's tail: REMOVE_PLAYER_THING also zeroes the one-off charge byte.
func clear_spell(tribe: int, spell: int) -> void:
	if spell > 0 and spell < NUM_SPELLS:
		var row := _row(_charges, tribe)
		row[spell] = 0
		_charges[tribe] = row
		var srow := _row(_single, tribe)
		srow[spell] = 0
		_single[tribe] = srow
	owned_spells[tribe] = int(owned_spells.get(tribe, 0)) & ~(1 << spell)


func owns_spell(tribe: int, spell: int) -> bool:
	return (int(owned_spells.get(tribe, 0)) & (1 << spell)) != 0



func accumulated(tribe: int, spell: int) -> int:
	if not acc.has(tribe) or spell <= 0 or spell >= NUM_SPELLS:
		return 0
	return int((acc[tribe] as PackedInt32Array)[spell])


# FUN_004c2ba0: is this spell being charged? (Its bit in the off mask clear.)
func charging(tribe: int, spell: int) -> bool:
	if spell <= 0:
		return false
	return (int(charge_off.get(tribe, 0)) & (1 << ((spell - 1) & 31))) == 0


func _set_off(tribe: int, spell: int, off: bool) -> void:
	var bit := 1 << ((spell - 1) & 31)              # `dec cl ; shl eax, cl`
	var m := int(charge_off.get(tribe, 0))
	charge_off[tribe] = (m | bit) if off else (m & ~bit)


# Packet 0x56 (handler 0x440496): one spell on or off; leaves solo mode.
func set_charging(tribe: int, spell: int, on: bool) -> void:
	_set_off(tribe, spell, not on)
	solo_saved[tribe] = int(solo_saved.get(tribe, 0)) & ~1


# Packet 0x74 (handler 0x4411bf): every OWNED spell bit 0..31 on or off — the
# engine walks all 32, so bit 0 lands on the mask's bit 31 (harmless).
func set_all_charging(tribe: int, on: bool, owned_mask: int) -> void:
	for s in range(32):
		if (owned_mask & (1 << s)) != 0:
			_set_off(tribe, s, not on)
	solo_saved[tribe] = int(solo_saved.get(tribe, 0)) & ~1


# Packet 0x75 (handler 0x441222): "charge only this one". If it is ALREADY the
# solo spell, put every owned spell back as it was; otherwise remember which
# owned spells were charging, switch them all off, and switch this one on.
func solo_charging(tribe: int, spell: int, owned_mask: int) -> void:
	var saved := int(solo_saved.get(tribe, 0))
	if int(solo_spell.get(tribe, 0)) == spell and (saved & 1) != 0:
		for s in range(32):
			if (owned_mask & (1 << s)) != 0:
				_set_off(tribe, s, (saved & (1 << s)) == 0)
		solo_saved[tribe] = saved & ~1
		solo_spell[tribe] = 0
		return
	saved = 0
	for s in range(32):
		if (owned_mask & (1 << s)) != 0 and charging(tribe, s):
			saved |= 1 << s
			_set_off(tribe, s, true)
	_set_off(tribe, spell, false)
	solo_saved[tribe] = saved | 1
	solo_spell[tribe] = spell


func _chargeable(spell: int, owned_mask: int) -> bool:
	if spell <= 0 or spell >= NUM_SPELLS:
		return false
	var cls := int(spell_class[spell])
	if cls == 0 or cls == 2:                  # none / guest (FUN_004c2ca0)
		return false
	return (owned_mask & (1 << spell)) != 0


# FUN_0041aeb0, a HUMAN player at level start: every owned spell's accumulator
# zeroed and its charges set to the cap.
func fill_owned(tribe: int, owned_mask: int) -> void:
	var row := _row(_charges, tribe)
	var a := PackedInt32Array()
	a.resize(NUM_SPELLS)
	for s in range(1, NUM_SPELLS):
		if (owned_mask & (1 << s)) != 0 and int(spell_class[s]) != 0:
			row[s] = mini(cap(s), NIBBLE_MAX)
	_charges[tribe] = row
	acc[tribe] = a


# FUN_0041a590's spell split (0x41a930..0x41aa5b), the human player only. The
# turn's surviving income `delta` is shared among the owned spells still below
# their cap; each banks its share until it holds the spell's own cost, which
# buys one charge; a spell that reaches its cap this way hands its remainder
# back. Returns what is left of `delta` for the pool.
# `cost_of.call(spell) -> int` is the RUNTIME cost (constant.dat SPELL_*).
func charge_turn(tribe: int, delta: int, owned_mask: int, cost_of: Callable) -> int:
	last_scan.erase(tribe)
	var left := delta
	if delta < 0:
		left = _drain(tribe, delta, owned_mask)       # 0x41abb4
	elif delta > 0:
		left = _split(tribe, delta, owned_mask, cost_of)
	# 0x41acd1, every exit: the banked total is recomputed. A delta of exactly
	# zero never gets here in the engine (the commit skips at 0x41a691); the
	# sum is of fields it left alone, so recomputing is harmless.
	acc_sum[tribe] = _acc_total(tribe, owned_mask)
	return left


# `player[+0x959]` (0x41acd1..0x41ad18): the sum of `+0x969[s]` over the owned
# spells with a class word — the mana the human has BANKED toward charges.
# Re-derived at the end of every commit that gets that far, read by the shaman's
# death (FUN_004d5fe0, 0x4d6015).
var acc_sum := {}

func _acc_total(tribe: int, owned_mask: int) -> int:
	var total := 0
	if not acc.has(tribe):
		return 0
	var a: PackedInt32Array = acc[tribe]
	for s in range(1, NUM_SPELLS):
		if int(spell_class[s]) != 0 and (owned_mask & (1 << s)) != 0:
			total += a[s]
	return total


# FUN_0041a590's NEGATIVE-delta arm for a human (0x41abb4..0x41acc6): a loss
# (the shaman's death, a cast's cost) is taken evenly from the banked
# accumulators of the owned spells that hold something, `acc > 0`, and NEVER
# from a charge. A spell that cannot cover its share is emptied and the
# shortfall goes back into the loss for another round; a loss no larger than
# the number of banking spells (share 0) takes nothing; what no accumulator can
# pay is simply dropped (the delta is zeroed at 0x41ad57).
#
#     d = -delta
#     loop: n = count(owned, class != 0, acc > 0)         0x41abe6..0x41ac18
#           if n == 0: d = 0 ; stop                       0x41acbc
#           if n >= d: stop                               0x41ac2b
#           share = d / n
#           for each such spell: acc -= share ; d -= share
#                 if acc < 0: d -= acc ; acc = 0 ; again  0x41ac91..0x41aca6
# Returns 0: nothing of a loss is left for the pool (a human has none).
func _drain(tribe: int, delta: int, owned_mask: int) -> int:
	if not acc.has(tribe):
		return 0
	var a: PackedInt32Array = acc[tribe]
	var d := -delta
	var again := true
	while again and d > 0:
		again = false
		var n := 0
		for s in range(1, NUM_SPELLS):
			if int(spell_class[s]) != 0 and (owned_mask & (1 << s)) != 0 and a[s] > 0:
				n += 1
		if n == 0 or n >= d:
			break
		var share := d / n
		for s in range(1, NUM_SPELLS):
			if int(spell_class[s]) != 0 and (owned_mask & (1 << s)) != 0 and a[s] > 0:
				a[s] -= share
				d -= share
				if a[s] < 0:
					d -= a[s]
					a[s] = 0
					again = true
	acc[tribe] = a
	return 0


func _split(tribe: int, delta: int, owned_mask: int, cost_of: Callable) -> int:
	# 0x41aba4 jumps back to the loop's top (0x41a91b) while [esp+0x28] is set:
	# a spell that reached its cap this pass hands its remainder back (0x41aa4a)
	# and the whole split is RUN AGAIN over what is left, with a fresh
	# FUN_0041ad70 scan. The jump lands past the `delta > 0` test.
	var again := true
	while again:
		again = false
		var sc: Dictionary = scan(tribe, owned_mask, cost_of)
		var count := int(sc["on"])            # FUN_0041ad70's ENABLED count
		last_scan[tribe] = {"on": count, "off": int(sc["off"])}
		if count == 0 or count >= delta:      # `count < player[+0x955]` (0x41a949)
			return delta
		if not acc.has(tribe):
			var z := PackedInt32Array()
			z.resize(NUM_SPELLS)
			acc[tribe] = z
		var a: PackedInt32Array = acc[tribe]
		var share := delta / count            # 0x41a95f
		for s in range(1, NUM_SPELLS):
			if not _chargeable(s, owned_mask) or not charging(tribe, s):   # 0x41a9b3
				continue
			var c := cap(s)
			var cur := charges(tribe, s)
			if cur < c:
				a[s] += share
				delta -= share
			var cost := int(cost_of.call(s)) if cost_of.is_valid() else 0
			var granted := false
			while cost > 0 and cur < c and a[s] >= cost:
				add_charge(tribe, s)
				a[s] -= cost
				cur = charges(tribe, s)
				granted = true
			if granted and cur >= c:          # 0x41aa44: refund the remainder
				delta += a[s]
				a[s] = 0
				again = true                  # [esp+0x28] = 1 (0x41aa4a)
		acc[tribe] = a
	return delta


# The FINAL FUN_0041ad70 scan of the last `charge_turn` per tribe, {"on","off"},
# absent when that call never reached one (delta <= 0). `on == 0` is the branch
# at 0x41aa7c that the "wasting Mana" advice hangs on (Mana.gd `wasting`).
var last_scan := {}


# --- the "saving for" spell and the charge-rate estimate (mana.md 8f) ---------
#
# FUN_0041ad70 @0x41ad70: over spells 1..21, those with a class word, owned,
# chargeable (FUN_004c2ca0: not a guest) and BELOW their charge cap
# (`FUN_004c2d50(s) > charges`) are counted: charging switched on -> `on`, and
# the dearest by runtime cost (STRICT >, so a tie keeps the lower id) is the
# one the player is "saving for"; switched off -> `off`.
func scan(tribe: int, owned_mask: int, cost_of: Callable) -> Dictionary:
	var on := 0
	var off := 0
	var dearest := 0
	var best := 0
	for s in range(1, NUM_SPELLS):
		if not _chargeable(s, owned_mask):
			continue
		if cap(s) <= charges(tribe, s):
			continue
		if charging(tribe, s):
			on += 1
			var c := int(cost_of.call(s)) if cost_of.is_valid() else 0
			if c > best:
				best = c
				dearest = s
		else:
			off += 1
	return {"on": on, "off": off, "dearest": dearest}


const NO_STORE := 0x7eadbeef          # player[+0x961] left unwritten (the fixture's sentinel)
const MANA_TURN_DIV := 4              # `[0x5aa44c] + 1`, the mana-turn mask 3 plus one


# spell id -> `SPELL_<n>_OPT_S` (spell +0x3a, seconds to recharge one charge at
# the "optimal" income). Conversion's constants say CONVERT_WILD.
func opt_seconds(spell: int, constants) -> int:
	if constants == null or not CAP_NAME.has(spell):
		return 0
	var n := String(CAP_NAME[spell])
	if n == "CONVERT":
		n = "CONVERT_WILD"
	return int(constants.geti("SPELL_%s_OPT_S" % n, 0))


# `player[+0x961]` (0x41a818..0x41a8a0): the mana per update the costliest
# charging spell needs to refill in its OPT_S seconds, times the number of
# spells sharing the income, plus the buildings' draw `half`. NO_STORE when the
# engine writes nothing (no charging spell, or its OPT_S is zero). `tps` is the
# turns-per-second byte `[0x89d161]`.
func charge_rate_estimate(tribe: int, owned_mask: int, cost_of: Callable,
		constants, tps: int, half: int) -> int:
	var sc := scan(tribe, owned_mask, cost_of)
	if int(sc["on"]) == 0 or int(sc["dearest"]) == 0:
		return NO_STORE
	var opt := opt_seconds(int(sc["dearest"]), constants)
	if opt == 0:
		return NO_STORE
	var r := (tps * opt) / MANA_TURN_DIV
	if r == 0:
		return 0                      # 0x41a881: `je 0x41a896` skips the `+ half` too
	return (int(cost_of.call(int(sc["dearest"]))) * int(sc["on"])) / r + half


# `(est * 38) >> 8`, signed-rounded (the `lea` chain at 0x41a8ce..0x41a8e4).
static func scaled_estimate(est: int) -> int:
	var scaled := est * 38
	return (scaled + (255 if scaled < 0 else 0)) >> 8


# Hint 605's gate (0x41a8a0..0x41a90a, mana.md 8f): `(est*38)>>8 >= income` and
# `game_turn >= 0x5a0` (1,440). Held to retail footage: the advice opens at
# turn 1,440 on level 22 (--mana-trace shows the gate true from turn 4).
static func low_charge_hint_due(est: int, income: int, game_turn: int) -> bool:
	return scaled_estimate(est) >= income and game_turn >= 0x5a0
