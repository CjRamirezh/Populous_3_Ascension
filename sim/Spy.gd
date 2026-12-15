extends RefCounted
#
# THE SPY'S DISGUISE — person[+0xb2], commands 0x10 and the think's countdown.
#
# DECODED 2026-10-20 (docs/formats/ai-computer-player.md, "The spy's side:
# command 0x10"). `+0xb2` is one byte holding two things:
#
#     bits 7..6  the tribe he LOOKS like           (looks_as, 0x004de740)
#     bits 5..0  a countdown, 63 turns at most     (SPY_DISGUISE_DELAY)
#
#   0x004de760 disguise(p, t): d = clamp([0x5aa594], 0, 63); +0xb2 = (t << 6) | d
#   0x004de740 looks_as(p)   : +0xb2 >> 6
#   0x004de7f0 unmask(p)     : +0xb2 = owner << 6        (own tribe, countdown 0)
#   0x004de7b0 appears(p, t) : subtype == 5 and
#                              (countdown != 0 ? owner == t : looks_as == t)
#   0x004d3346 (the think)   : a spy with a non-zero countdown loses one, once
#                              per think
#
# So the disguise only TAKES EFFECT when the countdown runs out — 63 turns
# after the order. Until then he still appears as his own tribe. The delay is
# the binding row `SPY_DISGUISE_DELAY` -> 0x5aa594, compiled 63, constant.dat
# 63 (constants.json `P3CONST_SPY_DISGUISE_DELAY`).
#
# A person that never had a disguise ordered carries no `spy_b2`: the engine's
# value for him is `owner << 6` (the state unmask writes), so the default here
# is exactly that, and an undisguised spy appears as his own tribe.
#
# Who is fooled, who sees through him, and what each viewer draws: docs/engine/
# decodes/spy.md (2026-10-20). The helpers below are held to the exe by
# test_oracle_spy_disguise (gamedata/oracle/spy_disguise.json, 1144 cases).
#
# The firewarrior's reload (0x004d42a0) counts the same byte down, but only for
# a type whose record byte +0x2c has 0x40 — the firewarrior alone (spy.md 1) —
# so our separate `reload` key is the same machine.
# DEFEND_BASE's spy SIGHTING (0x4f35b0) is built (GameAISim._spy_sighting_roll).
# GIVE_UP_AND_SULK's unmasking (0x41ca10 at 0x41cae9) is GameAISim.give_up_and_sulk.

const SPY := 5                         # M_PERSON_SPY
const DELAY_MAX := 63                  # the countdown's six bits
const DELAY_DEFAULT := 63              # compiled = constant.dat


static func delay_from(constants) -> int:
	var d := DELAY_DEFAULT
	if constants != null:
		d = int(constants.geti("SPY_DISGUISE_DELAY", DELAY_DEFAULT))
	return clampi(d, 0, DELAY_MAX)


static func b2(p: Dictionary) -> int:
	return int(p.get("spy_b2", (int(p.get("owner", 0)) & 3) << 6)) & 0xff


# 0x004de760.
static func disguise(p: Dictionary, tribe: int, delay: int) -> void:
	p["spy_b2"] = ((tribe & 3) << 6) | clampi(delay, 0, DELAY_MAX)


# 0x004de740.
static func looks_as(p: Dictionary) -> int:
	return b2(p) >> 6


static func countdown(p: Dictionary) -> int:
	return b2(p) & 0x3f


# 0x004de7f0.
static func unmask(p: Dictionary) -> void:
	p["spy_b2"] = (int(p.get("owner", 0)) & 3) << 6


# 0x004de700: the countdown is still running.
static func pending(p: Dictionary) -> bool:
	return countdown(p) != 0


# 0x004de720: the tribe he passes for. While the countdown runs that is his
# TRUE owner - a disguise fools nobody until it reaches zero.
static func apparent(p: Dictionary) -> int:
	return int(p.get("owner", -1)) if pending(p) else looks_as(p)


# 0x004de7b0 (no thing-type test beyond subtype 5, as the exe).
static func appears(p: Dictionary, tribe: int) -> bool:
	if int(p.get("subtype", 0)) != SPY:
		return false
	return apparent(p) == tribe


# The two-way test every target search applies (docs/engine/decodes/spy.md 2),
# after the enemy/ally test and before the invisibility test: he looks like one
# of the searcher's tribe, or the SEARCHER is a spy passing for the candidate's.
# Candidates and searchers are person dictionaries.
static func hidden_between(searcher: Dictionary, cand: Dictionary) -> bool:
	if int(cand.get("subtype", 0)) != SPY and int(searcher.get("subtype", 0)) != SPY:
		return false
	return appears(cand, int(searcher.get("owner", -1))) \
		or appears(searcher, int(cand.get("owner", -1)))


# The viewer the sim draws for (the human is always tribe 0 here).
const LOCAL_TRIBE := 0


# The tribe a spy is DRAWN in (0x468c37..0x468d08): during the countdown he
# blinks between his own colours and the tribe he is becoming, two game turns
# each (GameTurn bit 1); after it, the disguise's, for every viewer.
static func draw_tribe(p: Dictionary, game_turn: int) -> int:
	if pending(p):
		return int(p.get("owner", 0)) if (game_turn & 2) != 0 else looks_as(p)
	return looks_as(p)


# Does the viewer see the spy's KIT? Only his owner does; everyone else is
# shown the selector three records back, a plain brave - disguised or not
# (spy.md 4.1). The selection ring and minimap dot use the true owner.
static func draws_kit(p: Dictionary, viewer: int) -> bool:
	return int(p.get("owner", -1)) == viewer


# The owner the world sees: a vehicle a spy rides counts as the tribe he looks
# like (command 0x10's tail, and 0x4657d0 on boarding). For anyone else, his
# own.
static func apparent_owner(p: Dictionary) -> int:
	if int(p.get("subtype", 0)) == SPY:
		return looks_as(p)               # 0x004de740, countdown or not
	return int(p.get("owner", -1))


# 0x004d3346: once per think.
static func think(p: Dictionary) -> void:
	if int(p.get("subtype", 0)) != SPY:
		return
	var c := countdown(p)
	if c > 0:
		p["spy_b2"] = (b2(p) & 0xc0) | (c - 1)


# --- the disguise strips (spy.md 5) -------------------------------------------

# 0x49d5f0: strip n (1-based, panel elements 9-11 = n 1..3) names the n-th
# tribe OTHER than the local one, in tribe order. 0xff when there is none.
static func strip_tribe(n: int, local: int = LOCAL_TRIBE) -> int:
	if n < 1:
		return 0xff
	var seen := 0
	for t in range(4):
		if t == local:
			continue
		seen += 1
		if seen == n:
			return t
	return 0xff


# 0x49d630: a strip is live only if its tribe's slot is in play.
static func strip_live(tribe: int, in_play: Array) -> bool:
	return tribe >= 0 and tribe < 4 and tribe != LOCAL_TRIBE and bool(in_play[tribe])


# The target the hover sets ([0x5cae80]): the strip's tribe if live, else 0xff
# (reset every frame by 0x49d040).
static func hover_target(n: int, in_play: Array, local: int = LOCAL_TRIBE) -> int:
	var t := strip_tribe(n, local)
	return t if t != 0xff and strip_live(t, in_play) else 0xff


# The chooser's row 7 (0x437750 via the 0x2000 flag): command 0x10 for a
# selection containing spies (`selection_mask` has bit 5), legal iff a tribe is
# hovered (0x4385da: [0x5cae80] != 0xff). Returns {cmd, refused}; cmd 0 = none.
static func strip_cursor(selection_mask: int, target: int, strip_hovered: bool) -> Dictionary:
	if not strip_hovered or (selection_mask & (1 << SPY)) == 0:
		return {"cmd": 0, "refused": false}
	return {"cmd": 0x10, "refused": target == 0xff}


# --- helpers for the computer player's pass (spy.md 3; GameAISim is another
# agent's file, so these are exposed, not called) -----------------------------

# 0x41ca10, GIVE_UP_AND_SULK: every spy of `owner` is unmasked.
static func unmask_all_of(list: Array, owner: int) -> int:
	var n := 0
	for p in list:
		if int(p.get("subtype", 0)) == SPY and int(p.get("owner", -1)) == owner \
				and not bool(p.get("dead", false)):
			unmask(p)
			n += 1
	return n


# 0x4f35b0(player, cell, r): unmask EVERY person in the (2r+1)^2 cells round
# (gx, gy) who is a non-allied enemy of `me`, appears(p, me) and is not
# invisible (the DEFEND_BASE sighting; the caller rolls the discover chance
# first). `cell_people` is (gx, gy) -> Array of persons; `allied` (a, b) -> bool.
static func sighting_sweep(me: int, gx: int, gy: int, r: int,
		cell_people: Callable, allied: Callable, invisible_flag: int) -> int:
	var n := 0
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			var occ = cell_people.call((gx + dx) & 127, (gy + dy) & 127)
			if occ == null:
				continue
			for p in occ:
				var o := int(p.get("owner", -1))
				if o < 0 or o == me or bool(allied.call(me, o)):
					continue
				if (int(p.get("flags2", 0)) & invisible_flag) != 0:
					continue
				if appears(p, me):
					unmask(p)
					n += 1
	return n
