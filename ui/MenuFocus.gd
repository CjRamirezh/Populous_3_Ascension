extends RefCounted
# THE MENUS' KEYBOARD ITEM, kept between openings (menu record +0x10).
# D3DPopTB.exe, DECODED 2026-11-05; docs/formats/menu-system.md 6.1
# ("Keyboard focus").
#
# A menu record (`0x5d9c98 + menu * 0x20`) holds its keyboard item at +0x10.
# Exactly two routines write it: FUN_00459f40 sets every menu's +0x10 to its
# first selectable item (0x45a2df), and the keyboard handler FUN_0045a500
# moves it on Up / Down (0x45aa2c). Opening a menu (FUN_0045a3c0) does not
# touch it, and neither does the mouse (FUN_0045ae30). FUN_00459f40 has one
# caller, the menu set-up FUN_00458790 (0x45887f), which runs at boot
# (FUN_004a4f70, 0x4a51ab) and each time the front end is entered
# (process_fenew FUN_00457a60, 0x457cb0). So a menu reopens on the item the
# keyboard last left it on, for the rest of that front-end visit and through
# any level played from it; entering the front end starts every menu again
# on its first item. The records are shared, so Options (menu 13) carries its
# item from the title into a level's ESC menu.
#
# Ours keys the item by identity rather than by raw index, because some of our
# menus are built from the visible rows only (the Options tabs): the record
# index `k` where an item has one, else its string id and text.

static var _kb := {}


# FUN_00458790 -> FUN_00459f40: the front end was entered (or the game booted).
static func reset() -> void:
	_kb.clear()


static func item_key(it: Dictionary) -> String:
	if it.has("k"):
		return "k%d" % int(it["k"])
	return "s%d|%s|%s" % [int(it.get("string_id", -1)), String(it.get("text", "")),
		String(it.get("ours", ""))]


# FUN_0045a500's write: the keyboard left `menu` on `it`.
static func store(menu: int, it: Dictionary) -> void:
	_kb[menu] = item_key(it)


# The index in `items` of `menu`'s kept keyboard item, or -1 when the menu has
# none yet (FUN_00459f40's first selectable item applies) or the kept item is
# not in this build of the menu.
static func find(menu: int, items: Array) -> int:
	if not _kb.has(menu):
		return -1
	var want := String(_kb[menu])
	for i in range(items.size()):
		if item_key(items[i]) == want:
			return i
	return -1
