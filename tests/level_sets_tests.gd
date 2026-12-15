extends RefCounted
#
# Level sets (docs/formats/level-sets.md): the base game reads every per-level
# file from LEVELS, Undiscovered Worlds from LEVLUW, and the two reuse script
# numbers for different programs. Held three ways:
#
#   1. the converted UW set itself: every gamedata/levluw/cpscr parses with the
#      interpreter's arity table, and every UW script number collides with a
#      base file of DIFFERENT content (so loading the wrong one is a real bug);
#   2. sim/LevelSets.gd: a UW level selects its UW header and scripts, a base
#      level its base ones, a shared map either, by path;
#   3. the level_dir oracle: for every shipped header under BOTH exes, the file
#      the exe's CPSCR loader asked for exists in our mirror of that exe's
#      directory exactly when the exe found it (and fell back to the empty
#      script exactly when it did not).
#
# run_tests.gd's test_level_sets hands itself in as `t`.

const LevelSets = preload("res://sim/LevelSets.gd")
const LevelHeader = preload("res://sim/LevelHeader.gd")
const AIScript = preload("res://sim/AIScript.gd")


func run(t) -> void:
	print("\n[level sets: LEVELS vs LEVLUW]")
	if not FileAccess.file_exists(LevelSets.SETS_JSON):
		t.skipped += 1
		print("  (skip: no gamedata/levluw/level_sets.json - run tools/convert_uw_levels.py)")
		return
	var m = JSON.parse_string(FileAccess.get_file_as_string(LevelSets.SETS_JSON))
	_converted(t, m)
	_selection(t, m)
	_oracle(t, m)


func _converted(t, m: Dictionary) -> void:
	AIScript.load_tables()
	var scr: Array = m["levluw_cpscr"]
	t.eq(scr.size(), 18, "the UW set ships 18 CPSCR files")
	var parsed := 0
	var bad: Array = []
	for no in scr:
		var path := LevelSets.UW_DIR + "cpscr%03d.dat" % int(no)
		var bytes := FileAccess.get_file_as_bytes(path)
		var sc = AIScript.parse(bytes, 1)
		var listing := FileAccess.get_file_as_string(path + ".txt")
		if sc != null and bytes.size() == 12552 and listing != "" \
				and not listing.contains("PARSE ERRORS"):
			parsed += 1
		else:
			bad.append(int(no))
	t.eq(parsed, scr.size(), "every UW script parses (VM + disassembler listing) %s" % str(bad))
	# The reason this whole module exists: same number, different program.
	var differ := 0
	for no in m["cpscr_collides_with_base"]:
		var a := FileAccess.get_file_as_bytes(LevelSets.UW_DIR + "cpscr%03d.dat" % int(no))
		var b := FileAccess.get_file_as_bytes(LevelSets.BASE_AI_DIR + "cpscr%03d.dat" % int(no))
		if not b.is_empty() and a != b:
			differ += 1
	t.eq(differ, 16, "16 UW script numbers collide with a base script of different content")
	var hdr_differ := 0
	for n in m["shared"]:
		var a := FileAccess.get_file_as_bytes(LevelSets.UW_DIR + "levl%d.hdr" % int(n))
		var b := FileAccess.get_file_as_bytes("res://gamedata/levl%d.hdr" % int(n))
		if a != b:
			hdr_differ += 1
	t.eq(hdr_differ, (m["shared_header_differs"] as Array).size(),
		"gamedata/ keeps the BASE headers of the shared maps, levluw/ the UW ones")
	t.eq(hdr_differ, 15, "15 of the 16 shared maps' headers differ between the sets")


func _selection(t, m: Dictionary) -> void:
	# UW campaign levels: by number, whether reached via gamedata/ or levluw/.
	for n in [2060, 2056, 2063, 2072]:
		for res in ["res://gamedata/levl%d.dat" % n, LevelSets.resolve(str(n))]:
			t.check(LevelSets.is_uw(res), "%s is a UW level" % res)
	t.eq(LevelSets.resolve("2060"), "res://gamedata/levluw/levl2060.dat",
		"--level 2060 resolves into the UW set")
	t.eq(LevelSets.resolve("2001"), "res://gamedata/levl2001.dat",
		"--level 2001 stays in the base set")
	t.eq(LevelSets.resolve("9990"), "res://gamedata/levl9990.dat",
		"a test level outside both sets stays where it was")
	# Aftermath (2060): header +0x59 names 31; the UW exe reads LEVLUW\CPSCR031.
	var h = LevelHeader.new()
	t.check(h.load_header(LevelSets.header_path("res://gamedata/levl2060.dat")), "2060 header loads")
	t.eq(int(h.ai_scripts[0]) if h.ai_scripts.size() > 0 else -1, 31, "Aftermath's player 1 runs script 31")
	t.eq(LevelSets.header_path("res://gamedata/levl2060.dat"), LevelSets.UW_DIR + "levl2060.hdr",
		"a UW-only level's header comes from the UW set even via its gamedata/ copy")
	t.eq(LevelSets.script_path("res://gamedata/levl2060.dat", 31),
		"res://gamedata/levluw/cpscr031.dat", "a UW level loads the UW cpscr031")
	t.eq(LevelSets.attribs_path("res://gamedata/levl2060.dat", 31),
		"res://gamedata/levluw/cpatr031.dat", "...and the UW cpatr031")
	t.eq(LevelSets.script_path("res://gamedata/levl2025.dat", 33),
		"res://gamedata/ai/cpscr033.dat", "a base level loads the base cpscr033")
	t.check(not LevelSets.is_uw("res://gamedata/levl2025.dat"), "level 25 is a base level")
	# A shared map: base by default, UW when played from levluw/.
	t.check(not LevelSets.is_uw("res://gamedata/levl2080.dat"), "shared map 2080 defaults to the base set")
	t.eq(LevelSets.resolve("2080"), "res://gamedata/levl2080.dat", "--level 2080 is the base copy")
	# The title's Tutorial opens a real file: level 79 is levl2079. It once asked
	# for "79", got levl79.dat (missing) and fell back to the noise world.
	var tut: String = load("res://Main.gd").tutorial_level_res()
	t.eq(tut, "res://gamedata/levl2079.dat", "the title's Tutorial opens levl2079")
	t.check(FileAccess.file_exists(tut), "...and that file exists in the converted data")
	t.eq(LevelSets.level_number(tut) - 2000, int(load("res://Main.gd").TUTORIAL_TITLE_LEVEL),
		"...and it is the tutorial level number 0x4f the engine pushes")
	var uw80 := LevelSets.UW_DIR + "levl2080.dat"
	t.check(LevelSets.is_uw(uw80), "levluw/levl2080.dat is played from the UW set")
	t.eq(LevelSets.header_path(uw80), LevelSets.UW_DIR + "levl2080.hdr", "...with the UW header")
	t.eq(LevelSets.header_path("res://gamedata/levl2080.dat"), "res://gamedata/levl2080.hdr",
		"...and the base copy with the base header")
	t.check(FileAccess.get_file_as_bytes(LevelSets.header_path(uw80))
		!= FileAccess.get_file_as_bytes("res://gamedata/levl2080.hdr"),
		"the two 2080 headers really differ")


func _oracle(t, m: Dictionary) -> void:
	var doc: Dictionary = t._oracle("level_dir")
	if doc.is_empty():
		return
	var to_set := {}
	for k in (m["dirs"] as Dictionary).keys():
		to_set[String(m["dirs"][k])] = String(k)       # "LEVLUW" -> "levluw"
	var bad := 0
	var first := ""
	var n := 0
	for c in doc["cases"]:
		var src_dir: String = "levluw/" if String(c[1]) == "levluw" else ""
		for k in range((c[5] as Array).size()):
			var row: Array = c[5][k]
			var exe_set: String = to_set.get(String(row[0]), "?")
			# Our level_res for "this header, played by this exe": a levluw/
			# path is the UW set's, a gamedata/ base level the base set's.
			var res := ("res://gamedata/levluw/levl%d.dat" if exe_set == "levluw"
				else "res://gamedata/levl%d.dat") % int(c[2])
			var ok := LevelSets.set_of(res) == exe_set if exe_set == "levluw" else true
			var no := int(String(row[1]).substr(5, 3))
			var ours := FileAccess.file_exists(
				(LevelSets.UW_DIR if exe_set == "levluw" else LevelSets.BASE_AI_DIR)
				+ "cpscr%03d.dat" % no)
			ok = ok and no == int(c[4][k]) and ours == (int(row[2]) == 1)
			# The empty-script fallback fires exactly for the players not found.
			var empties: Array = (c[6] as Array).map(func(v): return int(v))
			ok = ok and (empties.has(k) == (int(row[2]) == 0))
			n += 1
			if not ok:
				bad += 1
				if first == "":
					first = "%s %s%d player %d: %s" % [c[0], src_dir, int(c[2]), k + 1, str(row)]
	t.eq(bad, 0, "level_dir: our set mirrors find the same CPSCR the exe found, %d players %s" % [n, first])
