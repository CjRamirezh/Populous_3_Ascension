extends RefCounted
#
# A PERSON CARRYING WOOD IS DRAWN WITH THE WOOD ROWS — the engine's animation
# pick, D3DPopTB.exe, DECODED 2026-10-22 (docs/engine/decodes/wood_visuals.md §1).
#
# The log bundle is not a separate sprite: it is painted into the body art of
# two VSTART banks, S_ANIM_*_RUN_WOOD (bank 9, anims 48..52) and
# S_ANIM_*_STAND_WOOD (bank 10, anims 43..47), one bank shared by every
# profession (the kit layer goes over it as over the plain run/stand).
#
# Who swaps to them:
#   FUN_004d3ea0 (the "pick my animation" helper, 16 callers):
#     0x4d3f30  test byte [0x5a7090 + 50*subtype], 2   ; person type +0x2c bit 1
#     0x4d3f3a  cmp word [P+0x78], 0                   ; carried wood
#     0x4d3f41  action 0 (STAND) -> 4, action 1 (RUN) -> 5
#   FUN_004d4ee0 (stand still, speed 0):
#     0x4d4ef3  cmp word [P+0x78], 1 ; adc ecx, -1 ; and cx, 4   ; row 4 if wood
#   Type-table bit 2 per subtype (bytes read 2026-10-22): wild 0x01 (no),
#   brave 0xaf, warrior 0xaf, religious 0x8f, spy 0xaf, firewarrior 0x6f,
#   shaman 0x1f (yes, but her rows 4/5 ARE SHAMEN_STAND / SHAMEN_RUN).
#
# So the rule is just the bump below, and it is the whole of what a carrier
# looks like: the brave visibly holds an armful of logs from the stroke that
# lifts the wood (+0x78 = 100) until the delivery that empties it.

const ROW_STAND := 0
const ROW_RUN := 1
const ROW_STAND_WOOD := 4
const ROW_RUN_WOOD := 5

# The shared banks (gamedata/animations.json anims 43..52).
const BANK_RUN_WOOD := 9
const BANK_STAND_WOOD := 10

# Subtypes whose type-table byte at 0x5a7090 + 50*s has bit 2.
const WOOD_BIT_SUBTYPES := [2, 3, 4, 5, 6, 7]


static func can_carry_look(subtype: int) -> bool:
	return subtype in WOOD_BIT_SUBTYPES


# FUN_004d3ea0's bump: the action row a person with `carrying` wood plays for
# `row`. Every row but STAND / RUN passes through untouched.
static func row(subtype: int, carrying: int, r: int) -> int:
	if carrying == 0 or not can_carry_look(subtype):
		return r
	if r == ROW_STAND:
		return ROW_STAND_WOOD
	if r == ROW_RUN:
		return ROW_RUN_WOOD
	return r


# The (walk, stand) banks a cell-glide unit sprite should hold — the brave
# family's base pair, or the wood pair while carrying. The shaman keeps her
# own per-tribe banks (her wood rows are her run / stand).
static func glide_banks(subtype: int, carrying: int, walk: int, stand: int) -> Vector2i:
	if carrying == 0 or not can_carry_look(subtype) or subtype == 7:
		return Vector2i(walk, stand)
	return Vector2i(BANK_RUN_WOOD, BANK_STAND_WOOD)
