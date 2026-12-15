extends RefCounted
# Builds dirty FLAT terrain chunks on WorkerThreadPool, and stitches them back
# into exactly the meshes GlobeMesh.build_chunk returns.
#
# Why: a land spell, the sculpt brush, a building crew's stomp, a building
# re-levelling its footprint and the level-open reincarnation flatten all
# rebuild chunks on every tick they move ground, on the main thread.
# GlobeMesh's fast path took one chunk from ~24-32 ms to ~3-4; this spreads
# what is left over the cores, and skips what did not change:
#
#  * BANDS. Each chunk is cut into GlobeMesh.BAND_ROWS-row bands, so even the
#    common one-chunk edit runs in parallel. Each band is built from its own
#    altitude window (GlobeMesh.flat_patch, copied on the main thread, so no
#    worker ever reads World while the simulation owns it), and the bands are
#    appended back together in row order. The reference emits cells
#    row-major, so a band is a contiguous slice of the chunk's arrays and the
#    stitched result is the chunk's arrays element for element.
#
#  * THE BAND CACHE. A chunk rebuilt with a band MASK (Main's incremental path,
#    from GlobeMesh.chunks_for_cells) keeps its bands' arrays, and next time
#    only the masked bands are rebuilt. That is what a building re-levelling a
#    footprint on a chunk corner costs now: four bands, not four chunks. The
#    cache holds only chunks that have been edited (a full rebuild clears it —
#    see clear_cache), at ~340 KB each. Its correctness rests entirely on the
#    mask naming every band a change can reach, which is what
#    test_terrain_dirty_cells checks against fresh builds.
#
# SYNCHRONOUS on purpose. The caller blocks until every band is done and gets
# the meshes back in the same frame, exactly as the serial loop did, so nothing
# about WHEN a terrain edit appears on screen moves — only how long the frame
# that shows it takes. (An asynchronous build would draw last tick's ground for
# a frame or more, under props already seated on the new ground.)
#
# Flat only: the sphere builds through GlobeMesh.build_region_reference, which
# reads World directly and has no band split.

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PopWorld = preload("res://sim/World.gd")

var _specs: Array = []
var _out: Array = []
var _next := 0
var _mutex := Mutex.new()
# Vector2i chunk -> Array of BANDS_PER_CHUNK band arrays lists.
var _cache := {}
# How many bands the last build actually built (the rest came from the cache).
var last_bands_built := 0


# The meshes for `keys` (Vector2i chunk coordinates), in the same order.
# `masks` (chunk -> band bitmask) selects the INCREMENTAL path for the chunks it
# names: only those bands are rebuilt when the chunk is cached, and the chunk is
# cached afterwards. A chunk absent from `masks` is built whole and not cached.
# threaded=false runs the identical band split on the calling thread, which is
# how the test separates "the split is exact" from "the threads are safe".
func build_chunks(w: PopWorld, keys: Array, threaded := true, masks := {}) -> Array:
	var arrays := build_chunk_arrays(w, keys, threaded, masks)
	var meshes := []
	meshes.resize(arrays.size())
	for i in range(arrays.size()):
		meshes[i] = GlobeMesh.mesh_from_arrays(arrays[i])
	return meshes


# Forget every cached band. Main calls it on a full rebuild: every chunk was
# just built whole, so nothing cached can be newer, and the next edit to a chunk
# simply builds all its bands once more.
func clear_cache() -> void:
	_cache.clear()


func cached_chunks() -> int:
	return _cache.size()


# The same, stopping before the RenderingServer: one Mesh.ARRAY_MAX arrays list
# per key. Exposed so the test can compare raw arrays rather than whatever a
# mesh round trip hands back.
func build_chunk_arrays(w: PopWorld, keys: Array, threaded := true,
		masks := {}) -> Array:
	var c: int = GlobeMesh.CHUNK
	var rows: int = GlobeMesh.BAND_ROWS
	var nb: int = GlobeMesh.BANDS_PER_CHUNK
	_specs.clear()
	var slot_of := []          # per key: Array of nb spec indices (-1 = cached)
	for key in keys:
		var ox: int = int(key.x) * c
		var oy: int = int(key.y) * c
		var cached = _cache.get(key, null) if masks.has(key) else null
		var mask: int = int(masks.get(key, GlobeMesh.ALL_BANDS)) \
			if cached != null else GlobeMesh.ALL_BANDS
		var idx := []
		for b in range(nb):
			if (mask >> b) & 1:
				idx.append(_specs.size())
				_specs.append([GlobeMesh.flat_patch(w, ox, oy + b * rows, c, rows),
					ox, oy + b * rows, c, rows, ox, oy,
					GlobeMesh.bias_patch(w, ox, oy + b * rows, c, rows)])
			else:
				idx.append(-1)
		slot_of.append(idx)
	last_bands_built = _specs.size()
	_out.clear()
	_out.resize(_specs.size())
	_next = 0
	var helpers := mini(_specs.size() - 1, OS.get_processor_count() - 1) \
		if threaded else 0
	if helpers > 0:
		# Work-sharing rather than one task per band: the helpers and THIS
		# thread all pull bands off one counter until none are left. The main
		# thread is the fastest core we have (macOS parks the pool's workers on
		# efficiency cores readily), so it must do bands rather than sleep in
		# the wait, and a slow core simply ends up taking fewer of them.
		var gid := WorkerThreadPool.add_group_task(_work, helpers, -1, true,
			"terrain chunk bands")
		_work(-1)
		WorkerThreadPool.wait_for_group_task_completion(gid)
	else:
		_work(-1)
	var result := []
	for ki in range(keys.size()):
		var key: Vector2i = keys[ki]
		var bands: Array = []
		var cached = _cache.get(key, null) if masks.has(key) else null
		for b in range(nb):
			var si: int = slot_of[ki][b]
			bands.append(_out[si] if si >= 0 else cached[b])
		if masks.has(key):
			_cache[key] = bands
		result.append(_stitch(bands))
	_specs.clear()
	_out.clear()
	return result


func _work(_helper: int) -> void:
	var n := _specs.size()
	while true:
		_mutex.lock()
		var i := _next
		_next += 1
		_mutex.unlock()
		if i >= n:
			return
		var s: Array = _specs[i]
		var arrays := GlobeMesh.build_region_arrays_flat(s[0], s[1], s[2], s[3],
			s[4], s[5], s[6], s[7])
		_mutex.lock()
		_out[i] = arrays
		_mutex.unlock()


# A fresh arrays list holding the bands end to end. Fresh, never one of the
# bands extended in place: a band's lists may be sitting in the cache, and an
# Array is shared by reference.
static func _stitch(bands: Array) -> Array:
	var whole := []
	whole.resize(Mesh.ARRAY_MAX)
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var col := PackedColorArray()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	for part in bands:
		v.append_array(part[Mesh.ARRAY_VERTEX])
		n.append_array(part[Mesh.ARRAY_NORMAL])
		col.append_array(part[Mesh.ARRAY_COLOR])
		uv.append_array(part[Mesh.ARRAY_TEX_UV])
		uv2.append_array(part[Mesh.ARRAY_TEX_UV2])
	whole[Mesh.ARRAY_VERTEX] = v
	whole[Mesh.ARRAY_NORMAL] = n
	whole[Mesh.ARRAY_COLOR] = col
	whole[Mesh.ARRAY_TEX_UV] = uv
	whole[Mesh.ARRAY_TEX_UV2] = uv2
	return whole
