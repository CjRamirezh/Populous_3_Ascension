extends RefCounted
# OURS: frees a torn-down simulation's reference cycles.
#
# Godot frees a RefCounted object when its count reaches zero and has no cycle
# collector, so two objects that hold each other are never freed. The sim's
# systems are wired both ways on purpose (People <-> Construction, Buildings
# <-> Construction, Combat <-> FireWarriors, Preaching <-> PersonCommands,
# Formations' lambdas <-> FormationWalk, ...), and every level load left the
# whole previous simulation behind: ~13 MB and ~170 objects a load, measured by
# loading level 1 twenty times in one run.
#
# Weakening each back-reference by hand is fragile, because the next system
# wired both ways brings the leak back. Instead the owner calls
# break_cycles(roots) when it is done with a simulation. It walks every
# scripted RefCounted reachable from the roots (Resources excluded: scripts,
# textures and other shared assets are not ours to clear) and drops each one's
# references to objects and lambdas, and swaps its Arrays and Dictionaries for
# empty ones. Once that is done
# nothing holds anything up, and the ordinary reference counts free it all.
#
# Only call this on a simulation nobody will touch again.

const _SKIP_TYPES := [TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING,
	TYPE_STRING_NAME, TYPE_VECTOR2, TYPE_VECTOR2I, TYPE_VECTOR3, TYPE_VECTOR3I,
	TYPE_VECTOR4, TYPE_VECTOR4I, TYPE_RECT2, TYPE_RECT2I, TYPE_COLOR,
	TYPE_TRANSFORM2D, TYPE_TRANSFORM3D, TYPE_BASIS, TYPE_QUATERNION, TYPE_AABB,
	TYPE_PLANE, TYPE_PROJECTION, TYPE_NODE_PATH, TYPE_RID,
	TYPE_PACKED_BYTE_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY,
	TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY,
	TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_VECTOR2_ARRAY,
	TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_COLOR_ARRAY, TYPE_PACKED_VECTOR4_ARRAY]


# Clears every scripted RefCounted reachable from `roots` (an Array of values:
# objects, Arrays or Dictionaries). Returns how many objects it cleared.
static func break_cycles(roots: Array) -> int:
	var seen := {}
	var order: Array = []
	var stack: Array = roots.duplicate()
	var containers := {}                 # Array/Dictionary already walked, by identity
	while not stack.is_empty():
		var v = stack.pop_back()
		_collect(v, stack, seen, order, containers)
	for o in order:
		_clear(o)
	return order.size()


# Only the simulation's own objects: anything else reachable (Settings, render
# caches, static registries) may outlive the level and is not ours to clear.
static func _ours(o) -> bool:
	if not (o is RefCounted) or o is Resource:
		return false
	var sc = o.get_script()
	return sc != null and sc.resource_path.begins_with("res://sim/")


static func _collect(v, stack: Array, seen: Dictionary, order: Array, containers: Dictionary) -> void:
	match typeof(v):
		TYPE_OBJECT:
			if v == null or not is_instance_valid(v) or not _ours(v):
				return
			var id: int = v.get_instance_id()
			if seen.has(id):
				return
			seen[id] = true
			order.append(v)
			for p in v.get_property_list():
				if p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
					var x = v.get(p.name)
					if typeof(x) not in _SKIP_TYPES:
						stack.append(x)
		TYPE_CALLABLE:
			if v.is_valid() and v.is_custom():
				stack.append(v.get_object())   # a lambda's captured self
		TYPE_ARRAY:
			var kids: Array = []
			for e in v:
				if typeof(e) not in _SKIP_TYPES:
					kids.append(e)
			# A LEAF (only plain values) reaches nothing and cannot hold itself,
			# so it is never recorded: most containers are leaves ([x, y]
			# pairs, small records), and recording them made _walked's
			# same-size buckets quadratic.
			if kids.is_empty() or _walked(v, containers):
				return
			stack.append_array(kids)
		TYPE_DICTIONARY:
			var kids: Array = []
			for k in v:
				var e = v[k]
				if typeof(e) not in _SKIP_TYPES:
					kids.append(e)
				if typeof(k) == TYPE_OBJECT:
					kids.append(k)
			if kids.is_empty() or _walked(v, containers):
				return
			stack.append_array(kids)


# Arrays and Dictionaries are shared by reference; walking one twice is only
# wasted time, but a container that holds itself would loop for ever. True if
# `c` (this very container) was walked already; otherwise records it.
#
# By IDENTITY (is_same), in buckets of type and size: GDScript gives a
# container no id, and its hash() is no stand-in — hash() recurses through the
# contents, so on a CYCLIC container (two duelling people whose dicts name each
# other) it fails with "Max recursion reached" and an engine backtrace, once
# per container, which on quitting a level mid-fight printed gigabytes.
static func _walked(c, containers: Dictionary) -> bool:
	if c.is_empty():
		return true                      # nothing inside to walk (and no cycle)
	var key: int = typeof(c) * 1000003 + int(c.size())
	var bucket = containers.get(key)
	if bucket == null:
		containers[key] = [c]
		return false
	for o in bucket:
		if is_same(o, c):
			return true
	(bucket as Array).append(c)
	return false


# Properties go in REVERSE declaration order: a pass-through property
# (Wild.world -> mover.world) is declared after the object it forwards to, so
# it is cleared while that object is still there to forward to.
static func _clear(o: Object) -> void:
	var props := o.get_property_list()
	props.reverse()
	for p in props:
		if not (p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE):
			continue
		var x = o.get(p.name)
		match typeof(x):
			TYPE_OBJECT:
				if x != null:
					o.set(p.name, null)
			TYPE_CALLABLE:
				if x.is_valid():
					o.set(p.name, Callable())
			TYPE_ARRAY, TYPE_DICTIONARY:
				# Swap in an empty container of the same (typed) kind rather
				# than clearing in place: the container may be shared with a
				# static cache the next level reads (Idle._rings, DoorQueue).
				if not x.is_empty():
					var e = x.duplicate()
					e.clear()
					o.set(p.name, e)
