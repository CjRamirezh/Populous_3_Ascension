extends RefCounted
#
# A GENERIC OBJECT-GRAPH SNAPSHOT — the engine under our saved games
# (docs/formats/save-game.md §7, "Our save format").
#
# The original saves a level by writing 858,468 bytes of its own globals
# verbatim (0x89d178..0x96eadb) and reading them back whole, then fixing up the
# few pointers and caches it cannot trust (§3.1). Our simulation has no such
# block: its state is spread over Main's member variables, ~100 sim modules
# (RefCounted scripts) and the dictionaries and arrays they share. This is the
# same idea at our level of abstraction — write the state as it IS, not through
# a per-record serialiser that would have to be kept in step with every field
# anyone adds:
#
#   * every Dictionary, Array and script Object reachable from the root is a
#     RECORD with an id, so a dictionary held by three lists (a person is on
#     People.list, Main.units and Construction's list at once) comes back as
#     ONE dictionary held by three lists, not three copies;
#   * scalars, vectors and packed arrays (which Godot treats as values) are
#     stored inline;
#   * Nodes and Resources are not serialised (a few node scripts' variables
#     are, `node_state`); Callables are wiring, not state, and are never
#     written.
#
# A load pours the snapshot INTO a freshly built copy of the same level (the
# "fresh" state). Every record remembers the first place it was reached from
# (parent record + key); the record standing at that same place in the fresh
# state is its FRESH COUNTERPART. An object or node whose counterpart has the
# same script is REUSED — its wiring (Callables, child nodes, materials)
# survives and only its variables are replaced — anything else is created
# anew, and a node that cannot be matched comes back null for the caller to
# rebuild (sim/SaveGame.gd).
#
# Identity without addresses: GDScript gives a Dictionary or an Array no id, so
# during a walk each untyped dictionary gets a tag key and each untyped array a
# tag element at its end, both removed before encode() returns. Typed and
# read-only containers, which cannot be tagged, fall back to an is_same() scan.
#
# Pointer fix-up: some sim ints ARE node instance ids (a building's id is its
# node's). `id_tokens` names them; they are written as tokens and, after the
# loader has rebuilt the nodes, rewritten to the new nodes' ids (fix_ids) — the
# same job as the original's 0x494930 pointer <-> index pass.

const T_DICT := 0
const T_ARR := 1
const T_OBJ := 2
const T_NODE := 3
const T_RES := 4
const T_RNG := 5
const T_NATIVE := 6
const T_BIND := 7
const T_CALL := 8
const T_WEAK := 9

const TAG_D := "\u0001sd"
const TAG_A := "\u0001sa"
const KEEP := 0                     # ref id 0: "keep the live value" (Callable, Signal, RID)

var recs: Array = [null]            # sid -> record; sid 0 is the KEEP marker
var parents: Array = [null]         # sid -> [parent sid, key] of the first reference
var statics: Dictionary = {}        # script path -> {name: encoded}
var where: Dictionary = {}          # sid -> first path (diagnostics, the differ)

# --- encode policy (sim/SaveGame.gd fills these) ---
var skip: Dictionary = {}           # script path -> {prop: true}: never written
var bind: Dictionary = {}           # root prop -> true: bound to the live prop on load
var node_state: Dictionary = {}     # node script path -> true: its variables are saved
var id_tokens: Dictionary = {}      # int -> true: node instance ids (pointer fix-up)
var keep_count := 0
var node_objs: Dictionary = {}      # sid -> Node (encode only, never written)

var _queue: Array = []
var _obj_ids: Dictionary = {}
var _tagged_d: Array = []
var _tagged_a: Array = []
var _slow: Dictionary = {}          # size -> [[container, sid], ...]
var _root: Object = null


# ---------------------------------------------------------------- encoding --

func encode(root: Object, static_names: Dictionary = {}) -> void:
	_root = root
	_obj_sid(root, "", 0, null)
	_walk()
	for path in static_names:
		var scr = load(path)
		if scr == null:
			continue
		var d := {}
		for n in static_names[path]:
			d[n] = _enc(scr.get(n), path.get_file(), "::" + n, 0, null)
		statics[path] = d
	_walk()
	_untag()


func _untag() -> void:
	for d in _tagged_d:
		(d as Dictionary).erase(TAG_D)
	for a in _tagged_a:
		(a as Array).pop_back()
	_tagged_d.clear()
	_tagged_a.clear()


func _new_sid(rec: Array, w: String, psid: int, key) -> int:
	recs.append(rec)
	parents.append([psid, key])
	var sid := recs.size() - 1
	where[sid] = w
	return sid


static func _scalar_key(k):
	match typeof(k):
		TYPE_DICTIONARY, TYPE_ARRAY, TYPE_OBJECT, TYPE_CALLABLE, TYPE_SIGNAL, TYPE_RID:
			return null
	return k


func _enc(v, w: String, ws, psid: int, key):
	match typeof(v):
		TYPE_DICTIONARY:
			return {"r": _dict_sid(v, _wjoin(w, ws), psid, key)}
		TYPE_ARRAY:
			return {"r": _arr_sid(v, _wjoin(w, ws), psid, key)}
		TYPE_OBJECT:
			if v == null or not is_instance_valid(v):
				return null
			return {"r": _obj_sid(v, _wjoin(w, ws), psid, key)}
		TYPE_CALLABLE:
			return _enc_call(v, _wjoin(w, ws), psid, key)
		TYPE_SIGNAL, TYPE_RID:
			keep_count += 1
			return {"r": KEEP}
		TYPE_INT:
			if id_tokens.has(v):
				return {"b": v}
			return v
		_:
			return v


# The diagnostic path of a child, built only when the child is a record:
# `ws` is ".prop", "(n)", "{key}", "@meta" (strings, as given) or a raw dict
# key / array index (bracketed here).
static func _wjoin(w: String, ws) -> String:
	if typeof(ws) == TYPE_STRING:
		var t: String = ws
		if t.begins_with(".") or t.begins_with("(") or t.begins_with("{") or t.begins_with("@") \
				or t.begins_with(":"):
			return w + t
	return "%s[%s]" % [w, _keystr(ws)]


# A Callable that names a METHOD of a saved object, with or without bound
# arguments (`_reinc_stone_landed.bind(r, cell, slot, angle)` riding a shot),
# is state and is saved as one; a lambda cannot be, and keeps the live value.
func _enc_call(c: Callable, w: String, psid: int, key):
	if c.is_null():
		keep_count += 1
		return {"r": KEEP}
	var o = c.get_object()
	var m := String(c.get_method())
	if o == null or not is_instance_valid(o) or m == "" or not (o as Object).has_method(m) \
			or c.get_unbound_arguments_count() != 0:
		keep_count += 1
		return {"r": KEEP}
	var sid := _new_sid([T_CALL], w, psid, key)
	var args: Array = []
	for j in c.get_bound_arguments().size():
		args.append(_enc(c.get_bound_arguments()[j], w, "(%d)" % j, sid, null))
	recs[sid] = [T_CALL, _enc(o, w, "()", sid, null), m, args]
	return {"r": sid}


func _slow_find(c, sid_if_new: int) -> int:
	var bucket: Array = _slow.get(c.size(), [])
	for e in bucket:
		if is_same(e[0], c):
			return int(e[1])
	if sid_if_new >= 0:
		bucket.append([c, sid_if_new])
		_slow[c.size()] = bucket
	return -1


func _dict_sid(d: Dictionary, w: String, psid: int, key) -> int:
	if d.is_read_only() or d.is_typed():
		var found := _slow_find(d, -1)
		if found >= 0:
			return found
		var sid := _new_sid([T_DICT], w, psid, key)
		_slow_find(d, sid)
		_queue.append([sid, d])
		return sid
	if d.has(TAG_D):
		return int(d[TAG_D])
	var sid2 := _new_sid([T_DICT], w, psid, key)
	d[TAG_D] = sid2
	_tagged_d.append(d)
	_queue.append([sid2, d])
	return sid2


func _arr_sid(a: Array, w: String, psid: int, key) -> int:
	if a.is_read_only() or a.is_typed():
		var found := _slow_find(a, -1)
		if found >= 0:
			return found
		var sid := _new_sid([T_ARR], w, psid, key)
		_slow_find(a, sid)
		_queue.append([sid, a])
		return sid
	if _is_tagged_arr(a):
		return int(a[a.size() - 1][TAG_A])
	var sid2 := _new_sid([T_ARR], w, psid, key)
	a.append({TAG_A: sid2})
	_tagged_a.append(a)
	_queue.append([sid2, a])
	return sid2


func _obj_sid(o: Object, w: String, psid: int, key) -> int:
	var iid := o.get_instance_id()
	if _obj_ids.has(iid):
		return int(_obj_ids[iid])
	var sid := _new_sid([T_OBJ], w, psid, key)
	_obj_ids[iid] = sid
	_queue.append([sid, o])
	return sid


func _walk() -> void:
	var i := 0
	while i < _queue.size():
		var q: Array = _queue[i]
		i += 1
		var sid: int = q[0]
		var c = q[1]
		var w: String = where[sid]
		if c is Dictionary:
			var d: Dictionary = c
			var ks: Array = []
			var vs: Array = []
			for k in d:
				if typeof(k) == TYPE_STRING and k == TAG_D:
					continue
				ks.append(_enc(k, w, "{key}", sid, null))
				vs.append(_enc(d[k], w, k, sid, _scalar_key(k)))
			recs[sid] = [T_DICT, ks, vs, _dict_type(d), d.is_read_only()]
		elif c is Array:
			var a: Array = c
			var n := a.size()
			if _is_tagged_arr(a):
				n -= 1
			var vs2: Array = []
			vs2.resize(n)
			for j in n:
				vs2[j] = _enc(a[j], w, j, sid, j)
			recs[sid] = [T_ARR, vs2, _arr_type(a), a.is_read_only()]
		else:
			recs[sid] = _obj_rec(c, w, sid)
	_queue = _queue.slice(i)


func _is_tagged_arr(a: Array) -> bool:
	if a.is_empty() or a.is_typed() or a.is_read_only():
		return false
	var last = a[a.size() - 1]
	return typeof(last) == TYPE_DICTIONARY and (last as Dictionary).has(TAG_A)


static func _keystr(k) -> String:
	var s := str(k)
	return s if s.length() <= 40 else s.substr(0, 40)


static func _script_path(o: Object) -> String:
	var s = o.get_script()
	if s == null:
		return ""
	return _spath(s)


static func _spath(s) -> String:
	if s == null:
		return ""
	var p := String(s.resource_path)
	return p if p != "" else String(inner_classes().get(s, ""))


func _props(o: Object, w: String, sid: int, sp: String) -> Array:
	var names: Array = []
	var vals: Array = []
	var sk: Dictionary = skip.get(sp, {})
	for p in o.get_property_list():
		if (int(p["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0:
			continue
		var nm: String = p["name"]
		if sk.has(nm):
			continue
		names.append(nm)
		vals.append(_enc(o.get(nm), w, "." + nm, sid, nm))
	return [names, vals]


func _obj_rec(o: Object, w: String, sid: int) -> Array:
	var sp := _script_path(o)
	var par: Array = parents[sid]
	if int(par[0]) == 1 and par[1] is String and bind.has(par[1]):
		return [T_BIND, par[1]]
	if o is Node and o != _root:
		node_objs[sid] = o
		# Its metadata always (a holder's `stand_cell` is where a rebuild puts
		# it); its variables only for the scripts that carry game state.
		var mn: Array = []
		var mv: Array = []
		for m in (o as Node).get_meta_list():
			mn.append(String(m))
			mv.append(_enc((o as Node).get_meta(m), w, "@" + String(m), sid, null))
		# ...and the two builtins a rebuilt node must come back with.
		var bi := {"iid": o.get_instance_id()}
		if o is Node3D:
			bi["visible"] = (o as Node3D).visible
			bi["transform"] = (o as Node3D).transform
		elif o is CanvasItem:
			bi["visible"] = (o as CanvasItem).visible
		if o is Sprite3D:
			var sp3 := o as Sprite3D
			bi["pixel_size"] = sp3.pixel_size
			bi["modulate"] = sp3.modulate
			bi["offset"] = sp3.offset
			bi["flip_h"] = sp3.flip_h
			bi["flip_v"] = sp3.flip_v
			bi["render_priority"] = sp3.render_priority
		# Where it hangs, when that is inside the saved tree (a rebuilt node is
		# added back under the same parent).
		var par_n := (o as Node).get_parent()
		var rn := _root as Node
		if par_n != null and rn != null and (par_n == rn or rn.is_ancestor_of(par_n)):
			bi["parent"] = _enc(par_n, w, "^", sid, null)
		if node_state.has(sp):
			var pv := _props(o, w, sid, sp)
			return [T_NODE, o.get_class(), sp, pv[0], pv[1], mn, mv, bi]
		return [T_NODE, o.get_class(), sp, [], [], mn, mv, bi]
	if o is RandomNumberGenerator:
		var r := o as RandomNumberGenerator
		return [T_RNG, r.seed, r.state]
	if o is WeakRef:
		# The object it points at, if still alive, as a reference of its own.
		return [T_WEAK, _enc((o as WeakRef).get_ref(), w, "~", sid, null)]
	if o is Resource and sp == "":
		return [T_RES, (o as Resource).resource_path, o.get_class()]
	if sp == "" and o != _root:
		return [T_NATIVE, o.get_class()]
	var pv2 := _props(o, w, sid, sp)
	return [T_OBJ, sp, pv2[0], pv2[1]]


static func _arr_type(a: Array):
	if not a.is_typed():
		return null
	return [a.get_typed_builtin(), String(a.get_typed_class_name()), _spath(a.get_typed_script())]


static func _dict_type(d: Dictionary):
	if not d.is_typed():
		return null
	return [d.get_typed_key_builtin(), String(d.get_typed_key_class_name()),
		_spath(d.get_typed_key_script()),
		d.get_typed_value_builtin(), String(d.get_typed_value_class_name()),
		_spath(d.get_typed_value_script())]


# Inner classes (`class Light extends RefCounted:` inside a script) have no
# resource path; they are named "outer.gd::Inner", found by scanning the
# project's script directories once.
static var _inner: Dictionary = {}
static var _inner_built := false
const SCRIPT_DIRS := ["res://sim", "res://render", "res://ui", "res://audio", "res://",
	"res://tests"]

static func inner_classes() -> Dictionary:
	if _inner_built:
		return _inner
	_inner_built = true
	for dir in SCRIPT_DIRS:
		if not DirAccess.dir_exists_absolute(dir):
			continue                  # res://tests is not in an exported build
		for f in DirAccess.get_files_at(dir):
			# An exported build lists X.gd.remap (the script is compiled to
			# X.gdc and its source is gone), so the source test below cannot
			# run there: load the script and read its constants instead.
			var name := f.trim_suffix(".remap")
			if not name.ends_with(".gd"):
				continue
			var path: String = dir.path_join(name)
			var src := FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else ""
			if src != "" and src.find("\nclass ") < 0:
				continue
			var scr = load(path)
			if scr == null:
				continue
			_add_inner(scr, path)
	return _inner


static func _add_inner(scr, prefix: String) -> void:
	var cm: Dictionary = scr.get_script_constant_map()
	for k in cm:
		var c = cm[k]
		if c is GDScript and String(c.resource_path) == "":
			var nm := "%s::%s" % [prefix, k]
			_inner[c] = nm
			_add_inner(c, nm)


static func load_script(path: String):
	if path == "":
		return null
	var i := path.find("::")
	if i < 0:
		return load(path)
	var scr = load(path.substr(0, i))
	for part in path.substr(i + 2).split("::"):
		if scr == null:
			return null
		scr = scr.get_script_constant_map().get(part)
	return scr


# ------------------------------------------------------------------- bytes --

func to_bytes() -> PackedByteArray:
	return var_to_bytes([recs, parents, statics, where])


func from_bytes(b: PackedByteArray) -> bool:
	var v = bytes_to_var(b)
	if not (v is Array) or (v as Array).size() < 4:
		return false
	recs = v[0]
	parents = v[1]
	statics = v[2]
	where = v[3]
	return true


# ---------------------------------------------------------------- decoding --

var live: Array = []
var fresh: Array = []
var unresolved_nodes: Array = []     # sids of node records that came back null
var new_objects: Array = []          # script paths instantiated afresh
# Which nodes may be matched to their fresh counterpart: (sid, where) -> bool.
var rebind_filter: Callable = Callable()
var _fix: Array = []                 # [container, key-or-prop, old id, kind]


func _nav(base, key):
	if base == null or key == null:
		return null
	if base is Object:
		if not is_instance_valid(base) or not (key is String or key is StringName):
			return null
		return (base as Object).get(key)
	if base is Dictionary:
		return (base as Dictionary).get(key)
	if base is Array:
		var a: Array = base
		if typeof(key) == TYPE_INT and key >= 0 and key < a.size():
			return a[key]
	return null


# True while a snapshot is being poured over the live objects (SaveGame.apply,
# from SaveState.apply through fix_ids). A property SETTER with side effects
# checks it: a load restores every variable as saved, so a setter that derives
# or seeds other state (GameAISim.charges_mod, spell_charges) must not run its
# derivation over values the pour has already put back, or is about to.
static var pouring := false


func apply(root: Object) -> void:
	live = []
	live.resize(recs.size())
	fresh = []
	fresh.resize(recs.size())
	fresh[1] = root
	# Pass 1: a live counterpart for every record, read from the fresh state
	# BEFORE anything in it is overwritten.
	for sid in range(1, recs.size()):
		var r: Array = recs[sid]
		if sid > 1:
			var par: Array = parents[sid]
			fresh[sid] = _nav(fresh[int(par[0])], par[1])
		var f = fresh[sid]
		match int(r[0]):
			T_DICT:
				live[sid] = _make_dict(r[3])
			T_ARR:
				live[sid] = _make_arr(r[2])
			T_OBJ:
				if sid == 1:
					live[sid] = root
				elif f is Object and is_instance_valid(f) and _script_path(f) == String(r[1]):
					live[sid] = f
				else:
					live[sid] = _make_obj(String(r[1]))
			T_NODE:
				var ok: bool = f is Node and is_instance_valid(f) and f.get_class() == String(r[1]) \
					and _script_path(f) == String(r[2])
				if ok and rebind_filter.is_valid():
					ok = bool(rebind_filter.call(sid, String(where.get(sid, ""))))
				live[sid] = f if ok else null
				if not ok:
					unresolved_nodes.append(sid)
			T_BIND:
				live[sid] = root.get(r[1])
			T_RES:
				var p := String(r[1])
				if p != "" and ResourceLoader.exists(p):
					live[sid] = load(p)
				elif f is Resource and is_instance_valid(f) and f.get_class() == String(r[2]):
					live[sid] = f
			T_RNG:
				live[sid] = f if f is RandomNumberGenerator else RandomNumberGenerator.new()
			T_WEAK:
				pass                         # made in pass 2, once its target exists
			T_NATIVE:
				live[sid] = f if f is Object and is_instance_valid(f) and f.get_class() == String(r[1]) else null
	# Pass 2: fill.
	for sid in range(1, recs.size()):
		var r: Array = recs[sid]
		match int(r[0]):
			T_DICT:
				var d: Dictionary = live[sid]
				var ks: Array = r[1]
				var vs: Array = r[2]
				var tok_key := false
				for j in ks.size():
					var k = _dec(ks[j], null)
					if _is_token(ks[j]):
						tok_key = true
					var v = _dec(vs[j], Callable())
					d[k] = v
					if _is_token(vs[j]):
						_fix.append([d, k, int(vs[j]["b"]), 0])
				if tok_key:
					_fix.append([d, null, 0, 1])
				if bool(r[4]):
					d.make_read_only()
			T_ARR:
				var a: Array = live[sid]
				var vs2: Array = r[1]
				for j in vs2.size():
					a.append(_dec(vs2[j], Callable()))
					if _is_token(vs2[j]):
						_fix.append([a, j, int(vs2[j]["b"]), 0])
				if bool(r[3]):
					a.make_read_only()
			T_OBJ, T_NODE:
				var o = live[sid]
				if o == null:
					continue
				var nidx := 2 if int(r[0]) == T_OBJ else 3
				var names: Array = r[nidx]
				var vals: Array = r[nidx + 1]
				for j in names.size():
					var v = vals[j]
					if _keeps_live(v):
						continue
					(o as Object).set(names[j], _dec(v, null))
					if _is_token(v):
						_fix.append([o, names[j], int(v["b"]), 2])
			T_RNG:
				var rng: RandomNumberGenerator = live[sid]
				rng.seed = int(r[1])
				rng.state = int(r[2])
	for path in statics:
		var scr = load(path)
		if scr == null:
			continue
		var d2: Dictionary = statics[path]
		for n in d2:
			scr.set(n, _dec(d2[n], null))


static func _is_token(v) -> bool:
	return typeof(v) == TYPE_DICTIONARY and (v as Dictionary).has("b")


# An object variable keeps its live value when the saved one is wiring
# (KEEP) or a node / resource that could not be matched: a reused object's
# child nodes and materials are its own, and nulling them would break it.
func _keeps_live(v) -> bool:
	if typeof(v) != TYPE_DICTIONARY or not (v as Dictionary).has("r"):
		return false
	var sid := int(v["r"])
	if sid == KEEP:
		return true
	if live[sid] != null:
		return false
	var t := int(recs[sid][0])
	return t == T_NODE or t == T_RES or t == T_NATIVE


func _dec(v, keep_fallback):
	if typeof(v) == TYPE_DICTIONARY:
		if (v as Dictionary).has("b"):
			return int(v["b"])
		var sid := int(v["r"])
		if sid == KEEP:
			return keep_fallback
		var lv = live[sid]
		if lv == null and int(recs[sid][0]) == T_CALL:
			lv = _make_call(recs[sid])
			live[sid] = lv
		elif lv == null and int(recs[sid][0]) == T_WEAK:
			var tgt = _dec(recs[sid][1], null)
			lv = weakref(tgt) if tgt is Object else weakref(null)
			live[sid] = lv
		return lv
	return v


func _make_call(r: Array) -> Callable:
	var o = _dec(r[1], null)
	if not (o is Object) or not is_instance_valid(o):
		return Callable()
	var c := Callable(o, StringName(r[2]))
	var args: Array = []
	for a in r[3]:
		args.append(_dec(a, null))
	return c.bindv(args) if not args.is_empty() else c


# A rebuilt node's saved builtins (visible, transform).
func node_builtins(sid: int) -> Dictionary:
	var r: Array = recs[sid]
	return r[7] if r.size() > 7 and r[7] is Dictionary else {}


# The live parent a rebuilt node should hang under (null: unknown).
func node_parent(sid: int) -> Node:
	var bi := node_builtins(sid)
	if not bi.has("parent"):
		return null
	var p = _dec(bi["parent"], null)
	return p if p is Node and is_instance_valid(p) else null


# A rebuilt node's saved metadata (sim/SaveGame.gd reads placement from it).
func node_meta(sid: int, name: String, dflt = null):
	var r: Array = recs[sid]
	if r.size() < 7:
		return dflt
	var i := (r[5] as Array).find(name)
	return dflt if i < 0 else _dec(r[6][i], dflt)


# The pointer fix-up: every token written by apply() becomes map[old].
func fix_ids(map: Dictionary) -> void:
	for f in _fix:
		var kind := int(f[3])
		if kind == 1:
			var d: Dictionary = f[0]
			var ro := d.is_read_only()
			if ro:
				continue
			var ks := d.keys()
			var vs := d.values()
			d.clear()
			for j in ks.size():
				var k = ks[j]
				if typeof(k) == TYPE_INT and map.has(k):
					k = map[k]
				d[k] = vs[j]
			continue
		var nv = map.get(int(f[2]), int(f[2]))
		if kind == 0:
			var c = f[0]
			if c is Dictionary:
				var d2: Dictionary = c
				# The key itself may have been remapped by a kind-1 entry
				# processed earlier; both orders are handled by looking up both.
				if d2.has(f[1]):
					d2[f[1]] = nv
				elif typeof(f[1]) == TYPE_INT and map.has(f[1]) and d2.has(map[f[1]]):
					d2[map[f[1]]] = nv
			else:
				(c as Array)[int(f[1])] = nv
		else:
			(f[0] as Object).set(f[1], nv)


func _make_obj(sp: String) -> Object:
	var scr = load_script(sp)
	if scr == null:
		return null
	new_objects.append(sp)
	var nreq := 0
	for m in scr.get_script_method_list():
		if String(m["name"]) == "_init":
			nreq = (m["args"] as Array).size() - (m["default_args"] as Array).size()
			break
	if nreq == 0:
		return scr.new()
	var args: Array = []
	for m in scr.get_script_method_list():
		if String(m["name"]) == "_init":
			for j in nreq:
				args.append(type_convert(null, int(m["args"][j]["type"])))
			break
	return scr.callv("new", args)


func _make_dict(t) -> Dictionary:
	if t == null:
		return {}
	return Dictionary({}, int(t[0]), StringName(t[1]), load_script(t[2]),
		int(t[3]), StringName(t[4]), load_script(t[5]))


func _make_arr(t) -> Array:
	if t == null:
		return []
	return Array([], int(t[0]), StringName(t[1]), load_script(t[2]))


# ------------------------------------------------------------ the differ --

# One "path = value" line per scalar reachable from the root, each record
# expanded once at the first path that reaches it (later visits print @path).
# Two dumps of the same state are identical; tools/verify_save_roundtrip.sh
# diffs two of them. Nodes print as their class, resources as their class, and
# id tokens through `labels` (int -> stable name) so instance ids do not
# differ between processes.
func dump_lines(labels: Dictionary = {}, ignore: Array = []) -> PackedStringArray:
	var out := PackedStringArray()
	var seen := {}
	var stack: Array = [["", {"r": 1}]]
	while not stack.is_empty():
		var e: Array = stack.pop_back()
		var path: String = e[0]
		var v = e[1]
		var skipit := false
		for pre in ignore:
			# "*suffix" ignores any path ending so (a key deep in records),
			# "~part" any path containing it; anything else is a path prefix.
			if (pre.begins_with("*") and path.ends_with(pre.substr(1))) \
					or (pre.begins_with("~") and path.contains(pre.substr(1))) \
					or (not pre.begins_with("*") and not pre.begins_with("~") \
						and path.begins_with(pre)):
				skipit = true
				break
		if skipit:
			continue
		if typeof(v) != TYPE_DICTIONARY:
			out.append("%s = %s" % [path, var_to_str(v).replace("\n", " ")])
			continue
		if (v as Dictionary).has("b"):
			out.append("%s = %s" % [path, labels.get(int(v["b"]), "#id?")])
			continue
		var sid := int(v["r"])
		if sid == KEEP:
			out.append("%s = <keep>" % path)
			continue
		if seen.has(sid):
			out.append("%s = @%s" % [path, seen[sid]])
			continue
		seen[sid] = path
		var r: Array = recs[sid]
		var kids: Array = []
		match int(r[0]):
			T_DICT:
				var ks: Array = r[1]
				for j in ks.size():
					var k = ks[j]
					var kn: String
					if typeof(k) != TYPE_DICTIONARY:
						kn = str(k)
					elif (k as Dictionary).has("b"):
						kn = String(labels.get(int(k["b"]), "#id?"))
					else:
						kn = "#ref"
					kids.append(["%s[%s]" % [path, kn], r[2][j]])
				if ks.is_empty():
					out.append("%s = {}" % path)
			T_ARR:
				var vs: Array = r[1]
				for j in vs.size():
					kids.append(["%s[%d]" % [path, j], vs[j]])
				if vs.is_empty():
					out.append("%s = []" % path)
			T_OBJ:
				out.append("%s = <%s>" % [path, String(r[1]).get_file()])
				var names: Array = r[2]
				for j in names.size():
					kids.append(["%s.%s" % [path, names[j]], r[3][j]])
			T_NODE:
				out.append("%s = <node %s %s>" % [path, r[1], String(r[2]).get_file()])
				var nn: Array = r[3]
				for j in nn.size():
					kids.append(["%s.%s" % [path, nn[j]], r[4][j]])
			T_BIND:
				out.append("%s = <bind %s>" % [path, r[1]])
			T_CALL:
				out.append("%s = <call %s>" % [path, r[2]])
				var ca: Array = r[3]
				for j in ca.size():
					kids.append(["%s(%d)" % [path, j], ca[j]])
			T_RES:
				out.append("%s = <res %s>" % [path, r[2]])
			T_RNG:
				out.append("%s = <rng %d %d>" % [path, int(r[1]), int(r[2])])
			T_NATIVE:
				out.append("%s = <native %s>" % [path, r[1]])
			T_WEAK:
				out.append("%s = <weakref>" % path)
				kids.append([path + "~", r[1]])
		kids.reverse()
		stack.append_array(kids)
	for path in statics:
		var d: Dictionary = statics[path]
		for n in d:
			var v = d[n]
			out.append("static %s::%s = %s" % [String(path).get_file(), n,
				var_to_str(v).replace("\n", " ") if typeof(v) != TYPE_DICTIONARY else "#ref"])
	return out
