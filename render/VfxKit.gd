extends RefCounted
#
# THE SHARED SPELL-EFFECT KIT (OURS, Ascension look only; CLAUDE.md rule 5, key
# `vfx_kit`; docs/ascension/research_cinematic_spells.md 5.5). Four jobs, all of
# them behind FireKit.particles / FireKit.billow, the factory the Firestorm,
# Volcano and Quake looks already share, so a call site changes by one argument
# (the piece's CLASS) and nothing else:
#
#   POOLING  A GPUParticles3D system is rebuilt for every landing, trail and
#            plume (a Firestorm is ~20 landings in a few seconds). When an effect
#            frees one it goes back to `recycle`, and the next identical request
#            takes it from `take` instead of allocating a new one and a new
#            particle buffer. The key is the factory's own signature (amount,
#            life, size, texture, blend, hdr / shader, warm), so a taken system is
#            exactly the one the factory would have built: same draw pass, same
#            material, same fixed seed; only the process material (the motion) is
#            fresh. Materials and quad meshes are shared across systems of one key.
#   BUDGET   Each piece declares a class (CORE, BODY, SECONDARY, ATMOSPHERE) and a
#            cost (amount x size^2: the area its quads can cover, the thing that
#            is fill-bound here). `shares` sheds from the bottom when the live total
#            passes LIMIT: atmosphere first, then secondary, then body; cores never.
#            Applied at spawn (a new piece's amount_ratio) - a piece already
#            drawn is never thinned by a later one.
#   LOD      By zoom view (Main.cam_view: 0 in, 1 default, 2 out, 3 overhead): at
#            the two far views the secondary and atmosphere layers run at a
#            fraction of their particle count. Live: Main calls `tick` every frame
#            and a view change re-applies it to every registered piece.
#   READERS  At most one screen-texture reader (a refraction ring) alive at a time.
#
# With the key off nothing here is reached (`enabled` false): FireKit builds every
# piece fresh at full detail, exactly as before. Render only; nothing here reads or
# writes the simulation.

const CORE := 0              # the flash, the fireball, the impact's own light: never shed
const BODY := 1              # sparks, the fountain: the effect's own substance
const SECONDARY := 2         # embers, debris, trails
const ATMOSPHERE := 3        # smoke, dust, steam, ash: shed first

# The live cost the kit tolerates before it sheds (amount x size^2 units; one
# Firestorm area smoke is ~200, a landing's puff ~10, a Volcano's ash plume ~470 and
# its whole set ~575: one big spell never sheds, a Firestorm over a Volcano does).
const LIMIT := 900.0
# What a class is never thinned below, however loaded the frame.
const FLOOR := {BODY: 0.7, SECONDARY: 0.4, ATMOSPHERE: 0.2}
# The zoom-view LOD: view -> class -> particle-count scale. Views 0 and 1 (in,
# default) run full.
const LOD := {
	2: {SECONDARY: 0.8, ATMOSPHERE: 0.65},
	3: {BODY: 0.85, SECONDARY: 0.6, ATMOSPHERE: 0.4},
}
const POOL_MAX := 6          # idle systems kept per key
const READER_MAX := 1

static var enabled := false
static var view := 1
static var counters := {"taken": 0, "built": 0, "recycled": 0, "dropped": 0, "shed": 0}

static var _pool := {}                # key -> Array of idle GPUParticles3D
static var _live := {}                # instance id -> {node, cls, cost, budget}
static var _view_applied := -1
static var _readers: Array = []       # wall-clock expiries (msec) of live screen readers
static var _meshes := {}              # shared quad meshes + materials, by key


# --- the pure maths (a test pins these without a renderer) ----------------------------

# Per-class scale for the current load. `costs`: class -> live cost. Cores are
# always 1.0; above `limit` the excess is taken from ATMOSPHERE first (down to its
# floor), then SECONDARY, then BODY.
static func shares(costs: Dictionary, limit := LIMIT) -> Dictionary:
	var out := {CORE: 1.0, BODY: 1.0, SECONDARY: 1.0, ATMOSPHERE: 1.0}
	var total := 0.0
	for c in costs:
		total += float(costs[c])
	var shed := total - limit
	if shed <= 0.0:
		return out
	for cls in [ATMOSPHERE, SECONDARY, BODY]:
		var c := float(costs.get(cls, 0.0))
		if c <= 0.0 or shed <= 0.0:
			continue
		var floor_s: float = FLOOR[cls]
		var take := minf(shed, c * (1.0 - floor_s))
		out[cls] = 1.0 - take / c
		shed -= take
	return out


# The LOD scale of a class at a zoom view.
static func lod_scale(cls: int, v: int) -> float:
	var row: Dictionary = LOD.get(clampi(v, 0, 3), {})
	return float(row.get(cls, 1.0))


static func live_costs() -> Dictionary:
	var costs := {CORE: 0.0, BODY: 0.0, SECONDARY: 0.0, ATMOSPHERE: 0.0}
	for k in _live:
		var d: Dictionary = _live[k]
		costs[int(d["cls"])] += float(d["cost"])
	return costs


# --- registration, budget and LOD -------------------------------------------------------

# A piece the factory just made (or took): note its class and cost, give it the
# budget share the live load allows right now and the current view's LOD.
static func register(p: GPUParticles3D, cls: int, cost: float) -> void:
	if not enabled or cls < 0 or p == null:
		return
	var s := 1.0
	if cls != CORE:
		var costs := live_costs()
		costs[cls] = float(costs[cls]) + cost
		s = float(shares(costs)[cls])
		if s < 1.0:
			counters["shed"] += 1
	_live[p.get_instance_id()] = {"node": p, "cls": cls, "cost": cost, "budget": s}
	_apply(p, cls, s)


static func _apply(p: GPUParticles3D, cls: int, budget: float) -> void:
	p.amount_ratio = clampf(budget * lod_scale(cls, view), 0.02, 1.0)


# Once per drawn frame (Main._tick_cinematic): drop the dead, and when the view
# changed re-apply the LOD to every live piece.
static func tick(v: int) -> void:
	view = v
	if not enabled:
		return
	var changed := v != _view_applied
	_view_applied = v
	for k in _live.keys():
		var d: Dictionary = _live[k]
		var n = d["node"]
		if not is_instance_valid(n) or (n as Node).is_queued_for_deletion():
			_live.erase(k)
		elif changed:
			_apply(n, int(d["cls"]), float(d["budget"]))


# --- the pool ---------------------------------------------------------------------------

static func take(key: String) -> GPUParticles3D:
	if not enabled:
		return null
	var arr: Array = _pool.get(key, [])
	while not arr.is_empty():
		var p = arr.pop_back()
		if is_instance_valid(p):
			counters["taken"] += 1
			return p
	return null


static func made() -> void:
	counters["built"] += 1


# Give a system back: detach, still, and keep it for the next request of its key.
# Anything that is not a kit system (no key) is simply freed.
static func recycle(n: Node) -> void:
	if n == null or not is_instance_valid(n):
		return
	if n is GPUParticles3D and (n as Node).has_meta(&"kit_key") and enabled:
		var p := n as GPUParticles3D
		var key: String = p.get_meta(&"kit_key")
		_live.erase(p.get_instance_id())
		var arr: Array = _pool.get(key, [])
		if arr.size() >= POOL_MAX:
			counters["dropped"] += 1
			p.queue_free()
			return
		if p.get_parent() != null:
			p.get_parent().remove_child(p)
		p.emitting = false
		p.one_shot = false
		p.explosiveness = 0.0
		p.amount_ratio = 1.0
		p.speed_scale = 1.0
		p.position = Vector3.ZERO
		p.visible = true
		arr.append(p)
		_pool[key] = arr
		counters["recycled"] += 1
		return
	# a container (an impact's node): salvage the systems inside, free the rest
	if enabled:
		for c in n.get_children():
			if c is GPUParticles3D and c.has_meta(&"kit_key"):
				recycle(c)
	n.queue_free()


static func pooled() -> int:
	var n := 0
	for k in _pool:
		n += (_pool[k] as Array).size()
	return n


# The kit was switched off (or the level left): thin nothing, forget everything.
static func reset() -> void:
	for k in _live:
		var d: Dictionary = _live[k]
		if is_instance_valid(d["node"]):
			(d["node"] as GPUParticles3D).amount_ratio = 1.0
	_live.clear()
	for k in _pool:
		for p in _pool[k]:
			if is_instance_valid(p):
				(p as Node).queue_free()
	_pool.clear()
	_readers.clear()
	_view_applied = -1


# --- shared meshes / materials ------------------------------------------------------------

static func shared_quad(key: String, build: Callable) -> QuadMesh:
	if _meshes.has(key):
		var q = _meshes[key]
		if is_instance_valid(q):
			return q
	var q: QuadMesh = build.call()
	_meshes[key] = q
	return q


# --- the screen-reader budget --------------------------------------------------------------

# One refraction ring (a screen-texture reader) at a time. `life_s` is the ring's
# life; the slot lapses by the wall clock. False = skip this one.
static func try_reader(life_s: float) -> bool:
	if not enabled:
		return true
	var now := Time.get_ticks_msec()
	_readers = _readers.filter(func(t): return int(t) > now)
	if _readers.size() >= READER_MAX:
		return false
	_readers.append(now + int(life_s * 1000.0))
	return true
