// RouteCore — the route planner's search core (sim/RoutePlanner.gd) in C++.
//
// A line-for-line port of RoutePlanner's driver loop (`_find_core` from the
// wrap-candidate loop on), `_step`, the wall-followers (`_advance`,
// `_may_leave`, `_met_check`, `_walker_*`, `_commit`), the oracle `_probe`
// with its vehicle arms, the probe memos, and string pulling (`los`, `pull`,
// `_pull_route`). The GDScript is the REFERENCE: every rule, constant and
// engine address is documented there and in docs/engine/pathfinding.md, and
// this file must answer byte-identically (tests/native_route_tests.gd,
// `--route-native-check`). Change the GDScript first; port the change here.
//
// What stays in GDScript: the prologue (memo stamping, wrap candidates,
// vehicle-mode classification, the reach early-out, mode bounds), the export
// trim, the failure cache, the report. Anything that is not a pure function of
// the grid is asked back through the SAME callables / objects the GDScript
// uses (`passable`, `slope_ok`, world.terrain_class_flags, vehicles.*), and
// only on a memo miss, so the native core can never answer differently from a
// GDScript search over the same state.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

class RouteCore : public RefCounted {
	GDCLASS(RouteCore, RefCounted)

public:
	struct Pt {
		int x, y, f;
	};

private:
	struct Walker {
		int p1x, p1y, p2x, p2y, dx, dy;
		int turn, dir, state;
		bool alive;
		int flag, vehicle;
		std::vector<Pt> route; // x, y, flag
	};

	// --- injected (configure) ---
	Callable passable;
	Callable slope_ok;
	Variant world;
	Variant vehicles;
	Variant walker;

	// --- the native ORACLE (set_oracle; opt-in, Main's planner only) ---
	// Main's `passable` is terrain_passable && (no building marker on the cell
	// || the pass-through test), and its `slope_ok` is the NO_ENTRY test plus
	// the cell's four-corner relief: both pure in World.alt, the NO_ENTRY
	// half-cell layer and the marker cells, which GDScript hands over every
	// search (refcounted, no copy). A marker cell still asks the GDScript
	// `passable` (the pass-through logic stays there).
	bool oracle = false;
	PackedInt32Array o_alt;
	PackedByteArray o_no_entry;
	int o_ne_count = 0;
	PackedByteArray o_markers;
	inline int o_get_alt(int x, int y) const { return o_alt[((y & 127) << 7) | (x & 127)]; }
	int o_class_flags(int cx, int cy) const;
	bool o_split(int cx, int cy) const;
	bool o_half_relief(int hx, int hy, int lim) const;
	bool o_terrain_passable(int hx, int hy, int lim) const;
	bool o_slope(int hx, int hy, int lim) const;

	// --- per-run flags (run / los) ---
	bool vehicle_mode = false;
	int dest_flag = 0;
	bool transitions = true;
	bool ctx_empty = true;
	bool tm_valid = false;
	bool memo_terrain = true;
	bool pull_enabled = true;
	bool slope_valid = false;
	bool passable_valid = false;

	// --- search state (RoutePlanner members of the same names) ---
	std::vector<Pt> route;
	int limit = 384;
	int mode_count = 0;
	bool trans = false;
	bool met_head_on_latch = false; // _met_head_on
	bool separated = false;
	Walker *w0 = nullptr;
	Walker *w1 = nullptr;
	int last_vehicle = 0;
	int last_steps = 0;
	int los_vehicle = 0;

	// --- stats (RoutePlanner.stat_* / pulled_count deltas) ---
	int64_t st_routes = 0, st_len_before = 0, st_len_after = 0, st_pull_us = 0, st_pulled = 0;

	// --- the memos (RoutePlanner "THE PROBE MEMOS") ---
	std::vector<uint8_t> pass_memo;  // [li<<16 | x<<8 | y]: 0 unknown, 1 yes, 2 no
	std::vector<uint8_t> slope_memo; // same layout
	std::vector<int32_t> cls_memo;   // [cy*128+cx], -1 unknown
	std::vector<uint8_t> foot_memo;  // [li<<16 | x<<8 | y]: foot code + 1, 0 unknown
	std::unordered_map<int64_t, bool> memo;     // _memo (non-slot limits)
	std::unordered_map<int64_t, bool> memo_ctx; // _memo_ctx (per search)
	// The vehicle queries, per run() / los() only: Vehicles.boat_for /
	// may_berth / may_enter scan the vehicle list and change nothing, and
	// nothing moves during a search, so asking again (as the GDScript does)
	// can only repeat the answer. Cleared at the start of every entry.
	std::unordered_map<int64_t, int> veh_memo;

	// --- helpers ---
	bool cb_passable(int x, int y, int lim);
	bool cb_slope(int x, int y, int lim);
	int world_cls(int cx, int cy);
	int veh_boat_for(int cx, int cy);
	bool veh_may_berth(int vid, int cx, int cy);
	bool veh_may_enter(int cx, int cy, int vid);

	bool p_slope(int x, int y, int lim);
	int p_cls(int cx, int cy);
	bool p_passable(int hx, int hy, int lim);
	int foot_code(int nx, int ny, int lim);
	int probe(int px, int py, int flag, int dir, int lim, int &ctx_vehicle, bool trans_now);
	bool trans_now(int flag) const { return transitions && (mode_count == 0 || flag == 0); }

	int step(int fx, int fy, int dx, int dy, int lim, int from_flag, int start_boat);
	void walker_transition(Walker &w, int p2x, int p2y, int dir, bool turned);
	void advance(Walker &w, int lim, int count_left);
	void met_check();
	void walker_won(Walker &w, int p2x, int p2y, bool turned);
	void walker_cap(Walker &w, bool appended);
	bool may_leave(Walker &w, int p2x, int p2y, int dir, int step_dir, int turn,
			int dx, int dy, int lim, int &ctx_vehicle);
	bool commit(Walker &w);

	bool los_probe(int ax, int ay, int bx, int by, int flag);
	bool pull(std::vector<Pt> &pts, int start);
	void pull_route(std::vector<Pt> &r, int cx, int cy, int cflag, int vehicle);

	void read_flags(const Dictionary &p);

protected:
	static void _bind_methods();

public:
	RouteCore();

	void configure(const Callable &p_passable, const Callable &p_slope_ok,
			const Variant &p_world, const Variant &p_vehicles, const Variant &p_walker);
	void clear_find_memos();     // _find_core: _memo, _pass_memo, _foot_memo on a new epoch
	void reset_terrain_memos();  // _tm_sync: _slope_memo, _cls_memo, _foot_memo on a new stamp
	void clear_ctx_memo();       // _find_core: _memo_ctx every search
	void set_oracle(const PackedInt32Array &alt, const PackedByteArray &no_entry, int ne_count,
			const PackedByteArray &markers);
	// The oracle's answers on their own, for the tests (World / Main reference).
	int oracle_class_flags(int cx, int cy) const { return o_class_flags(cx, cy); }
	bool oracle_terrain_passable(int hx, int hy, int lim) const { return o_terrain_passable(hx, hy, lim); }
	bool oracle_slope(int hx, int hy, int lim) const { return o_slope(hx, hy, lim); }

	// The driver loop. `cands` = wrap candidates as x0,y0,x1,y1...;
	// `p` carries the flags and the loop bounds (see route_core.cpp).
	Dictionary run(const Vector2i &from, const PackedInt32Array &cands, const Dictionary &p);
	// RoutePlanner.los with no blocked_fn (the planner's own probe).
	bool los(int ax, int ay, int bx, int by, int flag, const Dictionary &p);
	// Memo contents, for the identity checks: {pass, slope, foot: PackedByteArray,
	// cls: PackedInt32Array, memo, memo_ctx: Dictionary}.
	Dictionary memo_state() const;
};

} // namespace godot
