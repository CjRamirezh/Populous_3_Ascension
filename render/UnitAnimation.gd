extends RefCounted
#
# Plays the unit animations decoded from VSTART/VFRA/VELE (Bullfrog's Theme
# Hospital format — see docs/formats/unit-anim.md and tools/convert_animations.py).
#
# gamedata/animations.json holds 99 banks x 8 compass directions. A direction is
#     {"flip": bool, "frames": [[element, ...], ...]}
# and an element is
#     [sprite_id, x, y, flags, layer_class, layer_id]
# positioned relative to an anchor at the unit's FEET.
#
# Flags: 1 = flip HORIZONTALLY (decoded 2026-10-20, unit-anim.md "The person
# draw chain" §6; it was read as vertical for months), 2 = flip vertically, 4 = draw at 50% alpha (that is how shadows are
# stored — they are ordinary sprites with the alpha bit set, not a separate
# system). Mirrored directions carry the same frames plus "flip", and the
# renderer mirrors each element about the anchor (x' = -(x + w)) AND flips its
# texels horizontally ("flip_h") — both, or the mirror is only half done.
#
# A unit is therefore not one sprite but a small composite — bank 0 frame 0 is
# a shadow plus a body. This class turns (bank, direction, time) into the list
# of sprites to draw and where to put them.

const PATH := "res://gamedata/animations.json"

var banks: Array = []
var loaded := false


func load_animations() -> bool:
	if not FileAccess.file_exists(PATH):
		return false
	var doc = JSON.parse_string(FileAccess.get_file_as_string(PATH))
	if doc == null or not doc.has("banks"):
		return false
	banks = doc["banks"]
	loaded = true
	return true


func bank_count() -> int:
	return banks.size()


func frame_count(bank: int, direction: int) -> int:
	var d := _dir(bank, direction)
	return 0 if d.is_empty() else (d["frames"] as Array).size()


# The elements to draw for one frame, already mirrored if the direction is a
# mirrored one. Each entry: {"sprite", "x", "y", "half_alpha", "flip_v",
# "flip_h"}.
#
# Mirroring is TWO operations and both are mandatory: the element's position
# reflects about the anchor (x' = -(x + w)) AND the sprite's texels flip
# horizontally ("flip_h"). For weeks only the position was mirrored, so every
# mirrored direction (5-7) drew the OTHER side's body at the right place —
# a brave walking screen-left carried the walking-right art, which read as
# "units run backwards" long before the facing maths was ever consulted.
#
# `widths` maps sprite id -> width, needed because mirroring is about the
# anchor and so depends on the sprite's own width (x' = -(x + w)). The caller
# has that from the atlas; this class deliberately does not load sprites.
#
# `layers` picks ONE variant per layer class > 0, as {layer_class: layer_id}.
# Elements sharing a class and position are alternatives for one attachment
# point — class 1 is the tribe's clothing patch, classes 2-3 the profession
# kit (docs/formats/unit-anim.md). Drawing them all stacks every tribe and
# every profession onto one body, which is how a brave ends up wearing a
# preacher's helmet. The default {} is therefore the bare class-0 body: a
# blue-tribe brave with no kit.
# The frame's own VFRA +2/+3 (width, height) in art pixels — what the
# person draw stores as its frame box (runtime VFRA [0x59df48] stride 6, bytes
# +2/+3 read at 0x468d93/0x468d9c, laid out at 0x4697a5 as x - w/2, y - h).
# The hover bracket and the status overlays are placed against it. Vector2i
# ZERO when the data predates the converter's "size" array.
func frame_size(bank: int, direction: int, frame: int) -> Vector2i:
	var d := _dir(bank, direction)
	if d.is_empty() or not d.has("size"):
		return Vector2i.ZERO
	var sz: Array = d["size"]
	if sz.is_empty():
		return Vector2i.ZERO
	var r: Array = sz[posmod(frame, sz.size())]
	return Vector2i(int(r[0]), int(r[1]))


func elements(bank: int, direction: int, frame: int, widths: Callable,
		layers: Dictionary = {}) -> Array:
	var d := _dir(bank, direction)
	if d.is_empty():
		return []
	var frames: Array = d["frames"]
	if frames.is_empty():
		return []
	var els: Array = frames[posmod(frame, frames.size())]
	var flip: bool = d.get("flip", false)
	var out: Array = []
	for e in els:
		var sprite := int(e[0])
		var x := int(e[1])
		var y := int(e[2])
		var flags := int(e[3])
		var layer_class := int(e[4])
		if layer_class != 0 and int(layers.get(layer_class, -1)) != int(e[5]):
			continue
		if flip:
			var w: int = int(widths.call(sprite))
			x = -(x + w)
		out.append({
			"sprite": sprite, "x": x, "y": y,
			# Class 0 with layer_id >> 1 == 1: the ground shadow (all sprite 22,
			# flag 4). The portrait path 0x450e60 always skips it (0x45f02b).
			"shadow": layer_class == 0 and (int(e[5]) >> 1) == 1,
			"half_alpha": (flags & 4) != 0,
			"flip_v": (flags & 2) != 0,
			# VELE flag bit 0 is the element's own HORIZONTAL flip (the clothing
			# patches carry it); VSTART's mirror link flips the whole record.
			# XOR is what two reflections compose to.
			"flip_h": flip != ((flags & 1) != 0),
		})
	return out


# Bank direction 0-7 from the unit's motion ON SCREEN: x = screen right,
# y = screen up (get it from GlobeMesh.grid_motion_on_screen). The input is
# deliberately screen-space, not grid-space — these sprites are billboards, so
# the bank that reads correctly depends on where the camera looks from, and the
# same grid velocity must pick a different bank as the camera orbits.
#
# The VSTART convention (docs/formats/unit-anim.md): direction 0 faces the
# viewer — a unit walking DOWN the screen — and successive directions turn the
# unit anticlockwise on screen, so 2 walks screen-right, 4 walks away (up), 6
# walks screen-left, and 5..7 are stored as x-mirrors of 3..1. The mirror
# structure alone cannot pin the turn sense (a reflection maps either reading
# onto the other), so it was read off the art: bank 5's direction-2 frames are
# a profile striding right, direction 3 shows the unit's back angled up-right.
# Verified in-game against eight compass walkers (--walk hook), 2026-08-01.
#
# A walker faces its motion: angle a = atan2(y, x) puts down-screen at -PI/2,
# so direction = (a + PI/2) / 45deg, rounded — anticlockwise positive, the
# same sense the banks turn.
# THE BLIT FLAGS a person element is queued with — FUN_0045efd0 / 0x45f4a0 /
# 0x45f9d0, the three element loops, held to the exe by the `person_blit_flags`
# oracle fixture. The caller's flags (the person draw, 0x468d08..0x468d76) are
# 1 = mirrored record, 2 = airborne (+0x35 & 0xa000: skips the class-0 shadow
# elements), 4 = +0x35 & 0x4000 (an own ghost / own invisible person). Each
# element is queued with `(element +6 & 0xf) | ((caller & 4) << 1)` — `and al,
# 4 ; add al, al` at 0x45efeb — XOR 1 on the mirrored arm. So caller flag 4
# arrives at the sprite builder 0x4f95a0 as blit flag 8. -1 = not drawn.
# DECODED 2026-10-26 (docs/engine/decodes/spy.md 6.1).
static func blit_flags(caller: int, element_word: int) -> int:
	if (caller & 2) != 0 and (element_word & 0x1f0) == 0 \
			and ((element_word >> 8) & 0xfe) == 2:
		return -1
	var f := (element_word & 0xf) | ((caller & 4) << 1)
	if (caller & 1) != 0:
		f ^= 1
	return f

# What 0x4f95a0 makes of them (with the default table 0x974560, which every
# person element is drawn under): blit flag 8 -> blend 0x51 at vertex alpha
# [0x5d570c], blit flag 0x10 -> 0x51 at 255 - [0x5d570c], neither -> 0x11
# opaque. [0x5d570c] is 0x55 in a level (the text drawer's in-level exit
# 0x4fdffd, docs/formats/models.md "The blend").
const LEVEL_BLEND_ALPHA := 0x55

static func blit_alpha(flags: int) -> float:
	if flags < 0:
		return 0.0
	if (flags & 8) != 0:
		return float(LEVEL_BLEND_ALPHA) / 255.0
	if (flags & 0x10) != 0:
		return float(255 - LEVEL_BLEND_ALPHA) / 255.0
	return 1.0


static func direction_from(screen_delta: Vector2) -> int:
	if screen_delta.length_squared() < 1e-12:
		return 0
	var a := atan2(screen_delta.y, screen_delta.x)
	return posmod(int(round((a + PI * 0.5) / (TAU / 8.0))), 8)


# The portrait's bank direction from the shaman's FACING angle (thing +0x26,
# 2048 to a turn) and the camera bearing (+0x32), the world draw's own
# arithmetic: ((cam - face - 0x380) & 0x700) >> 8 (0x469fcf; D3D 0x450e60).
static func direction_from_facing(cam_bearing: int, facing: int) -> int:
	return ((cam_bearing - facing - 0x380) & 0x700) >> 8


func _dir(bank: int, direction: int) -> Dictionary:
	if bank < 0 or bank >= banks.size():
		return {}
	var dirs: Array = banks[bank]
	if dirs.is_empty():
		return {}
	return dirs[posmod(direction, dirs.size())]
