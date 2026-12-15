extends Node2D
# Screenshot ui/BuildingInfoPopup.gd on its own — the popup lives over the play
# area and Main has to hand it a building, so this harness stands in for Main
# while the hook is not applied. See docs/formats/building-info-popup.md.
#
#   tools/popup_preview.sh /tmp/p.png 20
#
# Draws one popup per building state down the screen, so a single shot shows
# the empty / partial / full hut, the three sizes, and the large hut's missing
# upgrade bar.

const InfoPopup = preload("res://ui/BuildingInfoPopup.gd")
const DrawClock = preload("res://sim/DrawClock.gd")

# `-- --dissolve STYLE,STEP` freezes every popup mid-way through its opening
# dissolve (popTB's look, building-info-popup.md 7.3.13): the mask of that style
# after STEP steps (1..3). Without it the preview steps the popups' phases on the
# draw clock like the game and they settle into the plain painting.
var _dissolve_style := -1
var _dissolve_step := 1
var _pops: Array = []


func _process(delta: float) -> void:
	if _dissolve_style < 0:
		DrawClock.advance(delta)
		return
	for p in _pops:
		if p._mask != null and p._shown < _dissolve_step:
			while p._shown < _dissolve_step:
				p._mask.step()
				p._shown += 1
			p._upload_mask()
			p.queue_redraw()


func _register(p) -> void:
	_pops.append(p)
	if _dissolve_style >= 0:
		p._style = _dissolve_style

# Bars are BIRTH FIRST, UPGRADE SECOND — the engine's own left-to-right order
# (kind 7 writes [esp+0x70] then [esp+0x6c]; the birth block at 0x00412ae7
# paints before the upgrade block at 0x00412c93). Occupant subtypes follow
# sim/Person.gd: 2 brave, 3 warrior, 4 preacher, 5 spy, 6 firewarrior, 7 shaman.
const CASES := [
	{"subtype": 1, "occupants": [], "capacity": 3, "bars": [
		{"value": 0, "max": 600}, {"value": 0, "max": 2400}]},
	{"subtype": 1, "occupants": [2, 2], "capacity": 3, "bars": [
		{"value": 380, "max": 600}, {"value": 600, "max": 2400}]},
	{"subtype": 2, "occupants": [2, 2, 3, 6], "capacity": 4, "bars": [
		{"value": 120, "max": 500}, {"value": 1800, "max": 2400}]},
	# The large hut has typerec[+0x34] == 0, so ONE bar: nothing left to
	# upgrade into.
	{"subtype": 3, "occupants": [2, 5, 4, 7], "capacity": 5, "bars": [
		{"value": 260, "max": 400}]},
	{"subtype": 7, "occupants": [2, 2, 2, 2, 2], "capacity": 5, "bars": [
		{"value": 900, "max": 2000}]},
	# An ENEMY hut: same slots and bars, and NO dismantle toggle at the right
	# end (`[esp+0x88]`, 0x004121e1).
	{"subtype": 2, "occupants": [2, 2, 2], "capacity": 4, "mine": false,
		"bars": [{"value": 200, "max": 500}, {"value": 900, "max": 2400}]},
]


func _ready() -> void:
	RenderingServer.set_default_clear_color(Color(0.18, 0.22, 0.16))
	var vh: float = get_viewport().get_visible_rect().size.y
	var s: float = vh / 480.0
	# `-- --plan cap,mine,crew,logs,have` (repeatable): a plan popup (kind 1,
	# §7.3.12), each with a red marker cross at its anchor so the tail-tip
	# overflow of a not-mine two-row popup is visible. Cases laid out left to
	# right; anchor y = 330 design px.
	var a := OS.get_cmdline_user_args()
	for i in range(a.size() - 1):
		if a[i] == "--dissolve":
			var ds := String(a[i + 1]).split(",")
			_dissolve_style = int(ds[0])
			_dissolve_step = int(ds[1]) if ds.size() > 1 else 1
	var plans: Array = []
	for i in range(a.size() - 1):
		if a[i] == "--plan":
			plans.append(String(a[i + 1]).split(",", false))
	if not plans.is_empty():
		for j in range(plans.size()):
			var f: PackedStringArray = plans[j]
			var occ: Array = []
			for k in range(int(f[2])):
				occ.append(2)
			var p = InfoPopup.new()
			p.design_scale = s
			var dp := Vector2(110.0 + 210.0 * float(j), 250.0)   # design px
			p.anchor = dp * s               # `anchor` is in screen px
			add_child(p)
			p.set_target({"subtype": 2, "capacity": int(f[0]), "occupants": occ,
				"mine": int(f[1]) != 0, "tribe": 0, "bars": [], "top_bar": {},
				"wood": {"max": int(f[3]), "have": int(f[4])},
				"selected_slots": [], "hover_slot": -1})
			_register(p)
			var m := ColorRect.new()
			m.color = Color(1, 0, 0)
			m.size = Vector2(5, 5) * s
			m.position = p.anchor - Vector2(2, 2) * s
			add_child(m)
		return
	var tribe := 0
	for i in range(CASES.size()):
		var p = InfoPopup.new()
		p.design_scale = s
		p.anchor = Vector2(8.0, 8.0 + float(i) * 44.0)
		add_child(p)
		var c: Dictionary = CASES[i].duplicate(true)
		if not c.has("tribe"):
			c["tribe"] = tribe
		# Every case but the enemy one is a building of yours, so the dismantle
		# toggle applies — say so rather than leaning on the tribe fallback,
		# which the cycling tribe colour below would otherwise switch off.
		if not c.has("mine"):
			c["mine"] = true
		tribe = (tribe + 1) % 4
		p.set_target(c)
		_register(p)
