extends RefCounted
#
# THE PLANNER'S PASS-THROUGH TABLE — FUN_00517f10(thing, cell), DECODED
# 2026-10-21 (docs/engine/decodes/idle_movement.md 17.9).
#
# On foot, a cell that carries `cell+1 & 2` (a building's footprint) is a wall
# to the route planner UNLESS the walker carries one of the capability bits
# `thing[+0x10] & 0x10007`; then the planner asks this routine, and 0 = pass.
# With B the building on the cell (`cell+8 & 0x3ff`), tested in this order:
#
#   bit 0x1      B is under construction (state 1) and the walker has no job
#                thing (+0x89) or B is that job's shell (job[+0x92]); or B is in
#                any other state and is the walker's OWN
#   bit 0x2      B is not under construction and B is the walker's +0x89
#   bit 0x4      B is the walker's +0x89 (any state)
#   bit 0x10000  B also stands on the walker's target (+0x72) cell
#
# The bits are set by the orders (build, enter, preach, Vault, dismantle, the
# duel) and cleared together (`& 0xfffefff8`) at the top of the same handlers.
# We do not store them on the person: Main DERIVES the context from the order
# state at planning time (`Main._walker_pass_ctx`) and hands the planner a
# plain Dictionary:
#
#   bits         the capability bits above
#   owner        the walker's owner
#   has_job      the walker has a job thing (+0x89)
#   job_building the building id +0x89 names, or -1 (bits 0x2 / 0x4)
#   job_shell    the shell building of a builder's plan (job[+0x92]), or -1
#   target_building  the building standing on the target's cell, or -1
#
# `passes` is pure, so the table is testable without a world.

const BIT_OWN_OR_SHELL := 0x1
const BIT_JOB_IDLE := 0x2
const BIT_JOB_ANY := 0x4
const BIT_TARGET := 0x10000
const BITS := 0x10007


# A context a FIGHT wrote (Combat.fight_pass_ctx: duel mode 2's front walk,
# the building attack), as opposed to one an order's walk derived. Only the
# fight's own hand-back may drop it.
static func is_fight_ctx(c) -> bool:
	return c is Dictionary and bool((c as Dictionary).get("fight", false))


# True when the walker passes through building `b` (an id), whose state is
# `b_under_construction` and owner `b_owner`.
static func passes(ctx: Dictionary, b: int, b_under_construction: bool, b_owner: int) -> bool:
	var bits := int(ctx.get("bits", 0))
	if (bits & BITS) == 0:
		return false
	if (bits & BIT_OWN_OR_SHELL) != 0:
		if b_under_construction:
			if not bool(ctx.get("has_job", false)) or b == int(ctx.get("job_shell", -1)):
				return true
		elif b_owner == int(ctx.get("owner", -2)):
			return true
	if (bits & BIT_JOB_IDLE) != 0 and not b_under_construction \
			and b == int(ctx.get("job_building", -1)):
		return true
	if (bits & BIT_JOB_ANY) != 0 and b == int(ctx.get("job_building", -1)):
		return true
	if (bits & BIT_TARGET) != 0 and b == int(ctx.get("target_building", -1)):
		return true
	return false
