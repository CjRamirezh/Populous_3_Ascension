// RouteCore — see route_core.h. Every function names the RoutePlanner.gd
// function it ports; read them side by side. Comments here are only about the
// PORT (types, wrapping, ownership); the engine's reasons live in the GDScript.
#include "route_core.h"

#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cstdlib>

using namespace godot;

namespace {

constexpr int STEP_BUDGET = 1500;
constexpr int ROUTE_CAP = 200;
constexpr int SLOPE_LOOSE = 384;
constexpr int SLOPE_STRICT = 210;
constexpr int R_REACHED = 0;
constexpr int R_FAILED = 1;
constexpr int R_ENCLOSED = 2;
constexpr int W_RUNNING = 3;
constexpr int W_ARRIVED = 1;
constexpr int W_DEAD = 2;
constexpr int DIR_DX[4] = { 0, 1, 0, -1 };
constexpr int DIR_DY[4] = { 1, 0, -1, 0 };
constexpr int CLASS_SOLID = 0x01;
constexpr int CLASS_WATER = 0x02;
constexpr int CLASS_COAST = 0x3c;
constexpr int FOOT_COAST = 9;
constexpr int WORLD_SIZE = 128;

inline int wrap_half(int v) { return v & 255; }

// RoutePlanner._limit_slot
inline int limit_slot(int lim) {
	if (lim == SLOPE_STRICT) return 0;
	if (lim == SLOPE_LOOSE) return 1;
	return -1;
}

// PopWorld.wrap_delta
inline int wrap_delta(int a, int b) {
	int d = (b - a) & (WORLD_SIZE - 1);
	return d > WORLD_SIZE / 2 ? d - WORLD_SIZE : d;
}

inline int64_t now_us() { return (int64_t)Time::get_singleton()->get_ticks_usec(); }

Variant vcall(const Variant &obj, const StringName &m, const Variant &a, const Variant &b) {
	const Variant *args[2] = { &a, &b };
	Variant ret;
	GDExtensionCallError err;
	const_cast<Variant &>(obj).callp(m, args, 2, ret, err);
	return ret;
}

int manhattan(const std::vector<RouteCore::Pt> &pts) {
	int n = 0;
	for (size_t i = 1; i < pts.size(); i++)
		n += std::abs(pts[i].x - pts[i - 1].x) + std::abs(pts[i].y - pts[i - 1].y);
	return n;
}

} // namespace

RouteCore::RouteCore() {
	pass_memo.assign(2 * 65536, 0);
	slope_memo.assign(2 * 65536, 0);
	foot_memo.assign(2 * 65536, 0);
	cls_memo.assign(WORLD_SIZE * WORLD_SIZE, -1);
}

void RouteCore::configure(const Callable &p_passable, const Callable &p_slope_ok,
		const Variant &p_world, const Variant &p_vehicles, const Variant &p_walker) {
	passable = p_passable;
	slope_ok = p_slope_ok;
	world = p_world;
	vehicles = p_vehicles;
	walker = p_walker;
	passable_valid = !passable.is_null();
	slope_valid = slope_ok.is_valid();
}

void RouteCore::clear_find_memos() {
	memo.clear();
	std::fill(pass_memo.begin(), pass_memo.end(), 0);
	std::fill(foot_memo.begin(), foot_memo.end(), 0);
}

void RouteCore::reset_terrain_memos() {
	std::fill(slope_memo.begin(), slope_memo.end(), 0);
	std::fill(cls_memo.begin(), cls_memo.end(), -1);
	std::fill(foot_memo.begin(), foot_memo.end(), 0);
}

void RouteCore::clear_ctx_memo() { memo_ctx.clear(); }

// --- the callbacks: the GDScript planner's own callables / objects ----------

bool RouteCore::cb_passable(int x, int y, int lim) {
	if (oracle) {
		// Main's passable: terrain first; only a marker cell needs the GDScript.
		if (!o_terrain_passable(x, y, lim)) return false;
		if (o_markers[(((y >> 1) & 127) << 7) | ((x >> 1) & 127)] == 0) return true;
	}
	return bool(passable.call(x, y, lim));
}

bool RouteCore::cb_slope(int x, int y, int lim) {
	if (oracle) return o_slope(x, y, lim);
	return bool(slope_ok.call(x, y, lim));
}

// --- the native oracle (World.gd / EnginePhysics.gd / Main.gd, cited) -------

// World.CLASS_LUT / CLASS_FLAGS
static const int CLASS_LUT[16] = { 1, 8, 9, 5, 6, 14, 2, 11, 7, 4, 15, 10, 3, 13, 12, 0 };
static const int CLASS_FLAGS_T[16] = { 0x01, 0x02, 0x04, 0x04, 0x04, 0x04, 0x08, 0x08,
	0x08, 0x08, 0x10, 0x10, 0x10, 0x10, 0x20, 0x20 };

void RouteCore::set_oracle(const PackedInt32Array &alt, const PackedByteArray &no_entry, int ne_count,
		const PackedByteArray &markers) {
	o_alt = alt;
	o_no_entry = no_entry;
	o_ne_count = ne_count;
	o_markers = markers;
}

// World.terrain_class_flags = CLASS_FLAGS[CLASS_LUT[_quad_bits(x, y)]]
int RouteCore::o_class_flags(int x, int y) const {
	int land = 0;
	for (int j = 0; j < 4; j++) {
		int row = ((y + j - 1) & 127) * 128;
		for (int i = 0; i < 4; i++) {
			if (o_alt[row + ((x + i - 1) & 127)] > 0) land |= 1 << (j * 4 + i);
		}
	}
	int k = 0;
	if (land & 0xEEE) k |= 8;
	if (land & 0xEEE0) k |= 4;
	if (land & 0x7770) k |= 2;
	if (land & 0x777) k |= 1;
	return CLASS_FLAGS_T[CLASS_LUT[k]];
}

// EnginePhysics.split_bit
bool RouteCore::o_split(int cx, int cy) const {
	int a = o_get_alt(cx, cy), b = o_get_alt(cx + 1, cy);
	int c = o_get_alt(cx, cy + 1), d = o_get_alt(cx + 1, cy + 1);
	int m = (a + b + c + d) >> 2;
	int da = std::abs(m - a), dc = std::abs(m - c), db = std::abs(m - b), dd = std::abs(m - d);
	int mx = da > 0 ? da : 0;
	if (dc > mx) mx = dc;
	if (mx < db) mx = db;
	if (mx < dd) mx = dd;
	return da == mx || mx == dd;
}

// EnginePhysics.half_relief_ok / half_relief_ok_raw
bool RouteCore::o_half_relief(int hx, int hy, int lim) const {
	int cx = (hx >> 1) & 127, cy = (hy >> 1) & 127;
	int a = o_get_alt(cx, cy), b = o_get_alt(cx + 1, cy);
	int c = o_get_alt(cx, cy + 1), d = o_get_alt(cx + 1, cy + 1);
	bool split = o_split(cx, cy);
	int qx = hx & 1, qy = hy & 1;
	int q = qx != 0 ? (qy != 0 ? 2 : 3) : (qy != 0 ? 1 : 0);
	int v[4];
	int n;
	if (split) {
		if (q == 0) { v[0] = a; v[1] = c; v[2] = b; n = 3; }
		else if (q == 2) { v[0] = c; v[1] = d; v[2] = b; n = 3; }
		else { v[0] = a; v[1] = c; v[2] = d; v[3] = b; n = 4; }
	} else {
		if (q == 1) { v[0] = a; v[1] = c; v[2] = d; n = 3; }
		else if (q == 3) { v[0] = a; v[1] = d; v[2] = b; n = 3; }
		else { v[0] = a; v[1] = c; v[2] = d; v[3] = b; n = 4; }
	}
	int lo = 0x400, hi = 0;
	for (int i = 0; i < n; i++) {
		lo = std::min(lo, v[i]);
		hi = std::max(hi, v[i]);
	}
	return hi - lo <= lim;
}

// RoutePlanner.terrain_passable
bool RouteCore::o_terrain_passable(int hx, int hy, int lim) const {
	int cx = (hx >> 1) & 127, cy = (hy >> 1) & 127;
	if ((o_class_flags(cx, cy) & CLASS_SOLID) == 0) return false;
	if (o_ne_count > 0 && o_no_entry[((hy & 255) << 8) | (hx & 255)] != 0) return false;
	return o_half_relief(hx, hy, lim);
}

// Main's planner.slope_ok
bool RouteCore::o_slope(int hx, int hy, int lim) const {
	int cx = (hx >> 1) & 127, cy = (hy >> 1) & 127;
	if (o_ne_count > 0 && o_no_entry[((hy & 255) << 8) | (hx & 255)] != 0) return false;
	int a0 = o_get_alt(cx, cy);
	int lo = a0, hi = a0;
	const int dx[3] = { 1, 0, 1 }, dy[3] = { 0, 1, 1 };
	for (int i = 0; i < 3; i++) {
		int a = o_get_alt(cx + dx[i], cy + dy[i]);
		lo = std::min(lo, a);
		hi = std::max(hi, a);
	}
	return hi - lo <= lim;
}

int RouteCore::world_cls(int cx, int cy) {
	if (oracle) return o_class_flags(cx, cy);
	static const StringName m("terrain_class_flags");
	return int(vcall(world, m, cx, cy));
}

// Keys: kind in bits 40.., vid in 14..39, cell in 0..13.
static inline int64_t vkey(int kind, int vid, int cx, int cy) {
	return ((int64_t)kind << 40) | ((int64_t)(uint32_t)vid << 14) | ((cy & 127) << 7) | (cx & 127);
}

int RouteCore::veh_boat_for(int cx, int cy) {
	static const StringName m("boat_for");
	int64_t k = vkey(1, 0, cx, cy);
	auto it = veh_memo.find(k);
	if (it != veh_memo.end()) return it->second;
	int v = int(vcall(vehicles, m, walker, Vector2i(cx, cy)));
	veh_memo[k] = v;
	return v;
}

bool RouteCore::veh_may_berth(int vid, int cx, int cy) {
	static const StringName m("may_berth");
	int64_t k = vkey(2, vid, cx, cy);
	auto it = veh_memo.find(k);
	if (it != veh_memo.end()) return it->second != 0;
	bool v = bool(vcall(vehicles, m, vid, Vector2i(cx, cy)));
	veh_memo[k] = v ? 1 : 0;
	return v;
}

bool RouteCore::veh_may_enter(int cx, int cy, int vid) {
	static const StringName m("may_enter");
	int64_t k = vkey(3, vid, cx, cy);
	auto it = veh_memo.find(k);
	if (it != veh_memo.end()) return it->second != 0;
	bool v = bool(vcall(vehicles, m, Vector2i(cx, cy), vid));
	veh_memo[k] = v ? 1 : 0;
	return v;
}

// --- memoised gates ---------------------------------------------------------

// RoutePlanner._slope
bool RouteCore::p_slope(int x, int y, int lim) {
	int li = limit_slot(lim);
	if (!tm_valid || li < 0) return cb_slope(x, y, lim);
	int i = (li << 16) | (x << 8) | y;
	uint8_t v = slope_memo[i];
	if (v != 0) return v == 1;
	bool r = cb_slope(x, y, lim);
	slope_memo[i] = r ? 1 : 2;
	return r;
}

// RoutePlanner._cls_flags
int RouteCore::p_cls(int cx, int cy) {
	if (!tm_valid) return world_cls(cx, cy);
	int i = cy * WORLD_SIZE + cx;
	int v = cls_memo[i];
	if (v < 0) {
		v = world_cls(cx, cy);
		cls_memo[i] = v;
	}
	return v;
}

// RoutePlanner._passable
bool RouteCore::p_passable(int hx, int hy, int lim) {
	if (!passable_valid) return false;
	int x = wrap_half(hx);
	int y = wrap_half(hy);
	int li = memo_terrain ? limit_slot(lim) : -1;
	if (li >= 0 && ctx_empty) {
		int pi = (li << 16) | (x << 8) | y;
		uint8_t pv = pass_memo[pi];
		if (pv != 0) return pv == 1;
		bool pr = cb_passable(x, y, lim);
		pass_memo[pi] = pr ? 1 : 2;
		return pr;
	}
	int64_t key = ((int64_t)lim << 16) | (x << 8) | y;
	auto &m = ctx_empty ? memo : memo_ctx;
	auto it = m.find(key);
	if (it != m.end()) return it->second;
	bool r = cb_passable(x, y, lim);
	m[key] = r;
	return r;
}

// RoutePlanner._foot_code
int RouteCore::foot_code(int nx, int ny, int lim) {
	if (slope_valid && !p_slope(wrap_half(nx), wrap_half(ny), lim)) return 3 + 1;
	int cf = p_cls(wrap_half(nx) >> 1, wrap_half(ny) >> 1);
	if (p_passable(nx, ny, lim)) return 0 + 1;
	if ((cf & CLASS_SOLID) != 0) return 1 + 1;
	if ((cf & CLASS_COAST) == 0) return 4 + 1;
	return FOOT_COAST;
}

// RoutePlanner._probe
int RouteCore::probe(int px, int py, int flag, int dir, int lim, int &ctx_vehicle, bool tnow) {
	trans = false;
	int nx = px + DIR_DX[dir];
	int ny = py + DIR_DY[dir];
	if (!vehicle_mode) return p_passable(nx, ny, lim) ? 0 : 1;
	if (flag == 0 && tm_valid && ctx_empty) {
		int li = limit_slot(lim);
		if (li >= 0) {
			int fi = (li << 16) | ((nx & 0xff) << 8) | (ny & 0xff);
			int fv = foot_memo[fi];
			if (fv == 0) {
				fv = foot_code(nx, ny, lim);
				foot_memo[fi] = (uint8_t)fv;
			}
			if (fv != FOOT_COAST) return fv - 1;
			if (!tnow) return 4;
			int vv = veh_boat_for((nx & 0xff) >> 1, (ny & 0xff) >> 1);
			if (vv == 0 || ctx_vehicle == vv) return 4;
			trans = true;
			ctx_vehicle = vv;
			return 0;
		}
	}
	if (slope_valid && !p_slope(wrap_half(nx), wrap_half(ny), lim)) return 3;
	int cx = wrap_half(nx) >> 1;
	int cy = wrap_half(ny) >> 1;
	int cf = p_cls(cx, cy);
	if (flag == 0) {
		if (p_passable(nx, ny, lim)) return 0;
		if ((cf & CLASS_SOLID) != 0) return 1;
		if ((cf & CLASS_COAST) == 0) return 4;
		if (!tnow) return 4;
		int v = veh_boat_for(cx, cy);
		if (v == 0 || ctx_vehicle == v) return 4;
		trans = true;
		ctx_vehicle = v;
		return 0;
	}
	if ((cf & CLASS_SOLID) != 0) {
		if (!tnow) return 5;
		if (veh_may_berth(ctx_vehicle, wrap_half(px) >> 1, wrap_half(py) >> 1)) {
			trans = true;
			return 0;
		}
		return 5;
	}
	if ((cf & CLASS_COAST) != 0 && (cf & 0x10) != 0) return 6;
	return veh_may_enter(cx, cy, ctx_vehicle) ? 0 : 6;
}

// --- string pulling ---------------------------------------------------------

// RoutePlanner.los with blocked_fn unset
bool RouteCore::los_probe(int ax, int ay, int bx, int by, int flag) {
	int dx = bx - ax, dy = by - ay;
	int adx = std::abs(dx), ady = std::abs(dy);
	int dir_x = dx > 0 ? 1 : 3;
	int dir_y = dy > 0 ? 0 : 2;
	if (dx == 0) dir_x = dir_y;
	if (dy == 0) dir_y = dir_x;
	int err = (adx / 2) + (ady / 2);
	int ctxv = los_vehicle;
	int x = ax, y = ay;
	while (x != bx || y != by) {
		int dir;
		if (adx <= err) {
			dir = dir_y;
			err -= adx;
		} else {
			dir = dir_x;
			err += ady;
		}
		if (probe(x, y, flag, dir, limit, ctxv, false) != 0) return false;
		x += DIR_DX[dir];
		y += DIR_DY[dir];
	}
	return true;
}

// RoutePlanner.pull with blocked_fn unset
bool RouteCore::pull(std::vector<Pt> &pts, int start) {
	bool changed = false;
	int count = (int)pts.size() - 1;
	bool dirty = true;
	while (dirty) {
		Pt here = pts[start];
		dirty = false;
		int i = start;
		int w = start;
		while (i < count) {
			bool jumped = false;
			for (int k = 4; k > 0; k--) {
				int j = i + k;
				if (j < count) {
					Pt cand = pts[j + 1];
					if ((cand.f & 0xff) == (here.f & 0xff) &&
							los_probe(here.x, here.y, cand.x, cand.y, here.f)) {
						i = j;
						dirty = true;
						changed = true;
						jumped = true;
						break;
					}
				}
			}
			if (jumped) continue;
			pts[w + 1] = pts[i + 1];
			here = pts[i + 1];
			w += 1;
			i += 1;
		}
		count = w;
		pts.resize(count + 1);
	}
	return changed;
}

// RoutePlanner._pull_route (r carries x, y and flag together)
void RouteCore::pull_route(std::vector<Pt> &r, int cx, int cy, int cflag, int vehicle) {
	if (!pull_enabled) return;
	los_vehicle = vehicle;
	std::vector<Pt> pts;
	pts.reserve(r.size() + 1);
	pts.push_back({ cx, cy, cflag });
	for (const Pt &p : r) {
		if (pts.size() > 1 && pts.back().x == p.x && pts.back().y == p.y) continue;
		pts.push_back(p);
	}
	int before = (int)pts.size();
	int64_t t0 = now_us();
	int len0 = manhattan(pts);
	if (pts.size() >= 3) pull(pts, 0);
	st_routes += 1;
	st_len_before += len0;
	st_len_after += manhattan(pts);
	st_pull_us += now_us() - t0;
	st_pulled += before - (int)pts.size();
	r.assign(pts.begin() + 1, pts.end());
}

// --- the step and its walkers -----------------------------------------------

// RoutePlanner._step
int RouteCore::step(int fx, int fy, int dx_, int dy_, int lim, int from_flag, int start_boat) {
	route.clear();
	limit = lim;
	int cx = fx, cy = fy;
	int cur_flag = from_flag;
	int ctxv = start_boat;
	int count_left = mode_count;
	int steps = 0;
	bool arrived = false;
	bool met_head_on = false;
	met_head_on_latch = false;
	last_vehicle = start_boat;

	while (true) {
		int dx = dx_ - cx;
		int dy = dy_ - cy;
		int adx = std::abs(dx), ady = std::abs(dy);
		int dir_x = dx > 0 ? 1 : 3;
		int dir_y = dy > 0 ? 0 : 2;
		if (dx == 0) dir_x = dir_y;
		if (dy == 0) dir_y = dir_x;
		int err = (adx / 2) + (ady / 2);

		bool blocked = false;
		int dir = 0;
		while (true) {
			if (adx <= err) {
				dir = dir_y;
				err -= adx;
			} else {
				dir = dir_x;
				err += ady;
			}
			mode_count = count_left;
			int code = probe(cx, cy, cur_flag, dir, lim, ctxv, trans_now(cur_flag));
			if (code != 0) {
				blocked = true;
				break;
			}
			steps += 1;
			if (trans) {
				last_vehicle = ctxv;
				route.push_back({ cx, cy, cur_flag });
				cx += DIR_DX[dir];
				cy += DIR_DY[dir];
				cur_flag = 1 - cur_flag;
				route.push_back({ cx, cy, cur_flag });
				if ((int)route.size() >= ROUTE_CAP) break;
			} else {
				cx += DIR_DX[dir];
				cy += DIR_DY[dir];
			}
			if (cx == dx_ && cy == dy_) {
				arrived = true;
				break;
			}
			if (steps > STEP_BUDGET) break;
		}
		if (arrived || steps > STEP_BUDGET) break;
		if ((int)route.size() >= ROUTE_CAP) break;
		if (!blocked) break;

		route.push_back({ cx, cy, cur_flag });
		if ((int)route.size() >= ROUTE_CAP) break;

		if (vehicle_mode && cur_flag != 0 && dest_flag == 0) {
			int ccx = wrap_half(cx) >> 1, ccy = wrap_half(cy) >> 1;
			int dcx = wrap_half(dx_) >> 1, dcy = wrap_half(dy_) >> 1;
			int ddx = wrap_delta(ccx, dcx);
			int ddy = wrap_delta(ccy, dcy);
			if (std::max(std::abs(ddx), std::abs(ddy)) == 1 && veh_may_berth(ctxv, ccx, ccy)) {
				route.push_back({ cx, cy, cur_flag });
				cx = dx_;
				cy = dy_;
				cur_flag = 0;
				arrived = true;
				break;
			}
		}

		Walker a{ cx, cy, cx, cy, dx_, dy_, 1, (dir - 1) & 3, W_RUNNING, true, cur_flag, ctxv, {} };
		Walker b{ cx, cy, cx, cy, dx_, dy_, -1, (dir + 1) & 3, W_RUNNING, true, cur_flag, ctxv, {} };
		w0 = &a;
		w1 = &b;
		separated = false;
		Walker *winner = nullptr;
		while (true) {
			advance(a, lim, count_left);
			advance(b, lim, count_left);
			if (!separated && (a.p2x != b.p2x || a.p2y != b.p2y)) separated = true;
			steps += 2;
			if (met_head_on_latch) met_head_on = true;
			if (a.state == W_DEAD && b.state == W_DEAD) break;
			if (a.state == W_ARRIVED) {
				winner = &a;
				break;
			}
			if (b.state == W_ARRIVED) {
				winner = &b;
				break;
			}
			if (steps > STEP_BUDGET) break;
		}
		if (winner == nullptr) {
			w0 = w1 = nullptr;
			break;
		}

		pull_route(winner->route, cx, cy, cur_flag, ctxv); // _compact_pull
		bool committed = commit(*winner);
		int wveh = winner->vehicle;
		w0 = w1 = nullptr;
		if (!committed) break;
		cx = route.back().x;
		cy = route.back().y;
		cur_flag = route.back().f;
		ctxv = wveh;
		last_vehicle = ctxv;
		if (cur_flag != 0)
			arrived = std::abs(cx - dx_) <= 1 && std::abs(cy - dy_) <= 1;
		else
			arrived = cx == dx_ && cy == dy_;
		if (arrived) break;
		if (steps > STEP_BUDGET) break;
		if (count_left != 0) count_left -= 1;
	}

	last_steps = steps;
	if (arrived) {
		route.push_back({ cx, cy, cur_flag });
		return R_REACHED;
	}
	return met_head_on ? R_ENCLOSED : R_FAILED;
}

// RoutePlanner._walker_transition
void RouteCore::walker_transition(Walker &w, int p2x, int p2y, int dir, bool turned) {
	int f = w.flag;
	w.route.push_back({ p2x, p2y, f });
	p2x += DIR_DX[dir];
	p2y += DIR_DY[dir];
	f = 1 - f;
	w.route.push_back({ p2x, p2y, f });
	w.state = W_ARRIVED;
	if (!turned) w.route.push_back({ p2x, p2y, f });
	w.p2x = p2x;
	w.p2y = p2y;
	w.flag = f;
	w.dir = dir;
	walker_cap(w, true);
}

// RoutePlanner._advance
void RouteCore::advance(Walker &w, int lim, int count_left) {
	if (w.state != W_RUNNING) return;
	int p2x = w.p2x, p2y = w.p2y;
	int dx = w.dx, dy = w.dy;
	int turn = w.turn;
	int dir = w.dir;
	bool turned = false;
	int ctxv = w.vehicle;
	mode_count = count_left;

	bool found = false;
	for (int i = 0; i < 4; i++) {
		if (probe(p2x, p2y, w.flag, dir, lim, ctxv, trans_now(w.flag)) == 0) {
			found = true;
			break;
		}
		dir = (dir - turn) & 3;
		turned = true;
	}
	if (!found) {
		w.state = W_DEAD;
		return;
	}
	int step_dir = dir;

	if (trans) {
		w.vehicle = ctxv;
		walker_transition(w, p2x, p2y, dir, turned);
		return;
	}
	p2x += DIR_DX[dir];
	p2y += DIR_DY[dir];

	int pr = (dir + turn) & 3;
	if (probe(p2x, p2y, w.flag, pr, lim, ctxv, trans_now(w.flag)) == 0) {
		turned = true;
		dir = pr;
		if (trans) {
			w.vehicle = ctxv;
			walker_transition(w, p2x, p2y, dir, turned);
			return;
		}
	}

	bool appended = false;
	if (turned) {
		w.route.push_back({ p2x, p2y, w.flag });
		appended = true;
		w.alive = true;
		switch (step_dir) {
			case 0: if (p2y > dy) w.alive = false; break;
			case 1: if (p2x > dx) w.alive = false; break;
			case 2: if (p2y < dy) w.alive = false; break;
			case 3: if (p2x < dx) w.alive = false; break;
		}
	}

	w.p2x = p2x;
	w.p2y = p2y;
	w.dir = dir;

	if (p2x == dx && p2y == dy) {
		walker_won(w, p2x, p2y, turned);
		return;
	}
	if (w.flag != 0 && std::abs(p2x - dx) <= 1 && std::abs(p2y - dy) <= 1) {
		walker_won(w, p2x, p2y, turned);
		return;
	}
	if (w.alive && may_leave(w, p2x, p2y, dir, step_dir, turn, dx, dy, lim, ctxv)) {
		walker_won(w, p2x, p2y, turned);
		return;
	}
	met_check();
	walker_cap(w, appended);
}

// RoutePlanner._met_check
void RouteCore::met_check() {
	if (!separated || w0 == nullptr || w0->p2x != w1->p2x || w0->p2y != w1->p2y) return;
	if (((w1->dir + 2) & 3) == w0->dir) {
		met_head_on_latch = true;
		w0->state = W_DEAD;
		w1->state = W_DEAD;
	} else {
		separated = false;
	}
}

// RoutePlanner._walker_won
void RouteCore::walker_won(Walker &w, int p2x, int p2y, bool turned) {
	w.state = W_ARRIVED;
	if (!turned) w.route.push_back({ p2x, p2y, w.flag });
	walker_cap(w, true);
}

// RoutePlanner._walker_cap
void RouteCore::walker_cap(Walker &w, bool appended) {
	if (appended && (int)(w.route.size() + route.size()) >= ROUTE_CAP) w.state = W_DEAD;
}

// RoutePlanner._may_leave
bool RouteCore::may_leave(Walker &w, int p2x, int p2y, int dir, int step_dir, int turn,
		int dx, int dy, int lim, int &ctxv) {
	switch (dir) {
		case 0: if (p2y > dy) return false; break;
		case 1: if (p2x > dx) return false; break;
		case 2: if (p2y < dy) return false; break;
		case 3: if (p2x < dx) return false; break;
	}
	switch ((dir + turn) & 3) {
		case 0: if (p2y < dy) return false; break;
		case 1: if (p2x < dx) return false; break;
		case 2: if (p2y > dy) return false; break;
		case 3: if (p2x > dx) return false; break;
	}
	int p1x = w.p1x, p1y = w.p1y;
	if (p1x < dx && (p2x < p1x - 1 || p2x > dx + 1)) return false;
	if (p1x > dx && (p2x > p1x + 1 || p2x < dx - 1)) return false;
	if (p1y < dy && (p2y < p1y - 1 || p2y > dy + 1)) return false;
	if (p1y > dy && (p2y > p1y + 1 || p2y < dy - 1)) return false;
	if (p2x == p1x && p2y == p1y) return false;
	int wf = w.flag;
	if (probe(p2x, p2y, wf, step_dir, lim, ctxv, trans_now(wf)) != 0) return false;
	int tx = p2x + DIR_DX[dir], ty = p2y + DIR_DY[dir];
	if (tx == dx || ty == dy) return true;
	return probe(tx, ty, wf, step_dir, lim, ctxv, trans_now(wf)) == 0;
}

// RoutePlanner._commit
bool RouteCore::commit(Walker &w) {
	bool have_prev = false;
	int px = 0, py = 0;
	for (const Pt &p : w.route) {
		if ((int)route.size() >= ROUTE_CAP) return false;
		if (have_prev && px == p.x && py == p.y) continue;
		route.push_back(p);
		have_prev = true;
		px = p.x;
		py = p.y;
	}
	return !route.empty();
}

// --- the entries ------------------------------------------------------------

void RouteCore::read_flags(const Dictionary &p) {
	veh_memo.clear();
	vehicle_mode = bool(p.get("vehicle_mode", false));
	dest_flag = int(p.get("dest_flag", 0));
	transitions = bool(p.get("transitions", true));
	ctx_empty = bool(p.get("ctx_empty", true));
	tm_valid = bool(p.get("tm_valid", false));
	memo_terrain = bool(p.get("memo_terrain", true));
	pull_enabled = bool(p.get("pull_enabled", true));
	oracle = bool(p.get("oracle", false)) && o_alt.size() == 128 * 128 &&
			(o_ne_count == 0 || o_no_entry.size() >= 256 * 256) && o_markers.size() == 128 * 128;
}

// RoutePlanner._find_core, from `var best := R_FAILED` to the end. `p` also
// carries lower, upper, mode4, from_flag, start_boat, on_boat.
Dictionary RouteCore::run(const Vector2i &from, const PackedInt32Array &cands, const Dictionary &p) {
	read_flags(p);
	int lower = int(p.get("lower", 1));
	int upper = int(p.get("upper", 2));
	int mode4 = int(p.get("mode4", 0));
	int from_flag = int(p.get("from_flag", 0));
	int start_boat = int(p.get("start_boat", 0));
	bool on_boat = bool(p.get("on_boat", false));
	st_routes = st_len_before = st_len_after = st_pull_us = st_pulled = 0;

	int best = R_FAILED;
	int result = R_FAILED;
	bool partial = false;
	int dx = from.x, dy = from.y;
	bool done = false;
	const int nc = cands.size() / 2;
	for (int c = 0; c < nc && !done; c++) {
		dx = cands[2 * c];
		dy = cands[2 * c + 1];
		for (int m = lower; m < upper && !done; m++) {
			mode_count = m == 0 ? 0xff : (m == 1 ? 0 : mode4);
			const int lims[2] = { SLOPE_STRICT, SLOPE_LOOSE };
			for (int li = 0; li < 2; li++) {
				int r = step(from.x, from.y, dx, dy, lims[li], from_flag, start_boat);
				if (r == R_REACHED) {
					result = R_REACHED;
					pull_route(route, from.x, from.y, from_flag, last_vehicle);
					done = true;
					break;
				}
				if (r == R_ENCLOSED) best = R_ENCLOSED;
			}
			if (!done && best == R_ENCLOSED) break;
		}
	}
	if (!done) {
		partial = best == R_ENCLOSED;
		if (partial && vehicle_mode && transitions && !on_boat && last_vehicle != 0) {
			transitions = false;
			mode_count = 0;
			int r2 = step(from.x, from.y, dx, dy, SLOPE_LOOSE, 0, 0);
			if (r2 == R_REACHED) {
				result = R_REACHED;
				pull_route(route, from.x, from.y, 0, 0);
			}
		}
	}

	PackedInt32Array out;
	out.resize((int64_t)route.size() * 3);
	for (size_t i = 0; i < route.size(); i++) {
		out[3 * i] = route[i].x;
		out[3 * i + 1] = route[i].y;
		out[3 * i + 2] = route[i].f;
	}
	Dictionary d;
	d["result"] = result;
	d["route"] = out;
	d["partial"] = partial;
	d["last_vehicle"] = last_vehicle;
	d["last_steps"] = last_steps;
	d["mode_count"] = mode_count;
	d["transitions"] = transitions;
	d["limit"] = limit;
	d["los_vehicle"] = los_vehicle;
	d["met_head_on"] = met_head_on_latch;
	d["st_routes"] = st_routes;
	d["st_len_before"] = st_len_before;
	d["st_len_after"] = st_len_after;
	d["st_pull_us"] = st_pull_us;
	d["st_pulled"] = st_pulled;
	return d;
}

bool RouteCore::los(int ax, int ay, int bx, int by, int flag, const Dictionary &p) {
	read_flags(p);
	limit = int(p.get("limit", SLOPE_LOOSE));
	los_vehicle = int(p.get("los_vehicle", 0));
	return los_probe(ax, ay, bx, by, flag);
}

Dictionary RouteCore::memo_state() const {
	auto bytes = [](const std::vector<uint8_t> &v) {
		PackedByteArray a;
		a.resize((int64_t)v.size());
		memcpy(a.ptrw(), v.data(), v.size());
		return a;
	};
	PackedInt32Array cls;
	cls.resize((int64_t)cls_memo.size());
	memcpy(cls.ptrw(), cls_memo.data(), cls_memo.size() * sizeof(int32_t));
	auto dict = [](const std::unordered_map<int64_t, bool> &m) {
		Dictionary d;
		for (const auto &kv : m) d[kv.first] = kv.second;
		return d;
	};
	Dictionary d;
	d["pass"] = bytes(pass_memo);
	d["slope"] = bytes(slope_memo);
	d["foot"] = bytes(foot_memo);
	d["cls"] = cls;
	d["memo"] = dict(memo);
	d["memo_ctx"] = dict(memo_ctx);
	return d;
}

void RouteCore::_bind_methods() {
	ClassDB::bind_method(D_METHOD("configure", "passable", "slope_ok", "world", "vehicles", "walker"),
			&RouteCore::configure);
	ClassDB::bind_method(D_METHOD("clear_find_memos"), &RouteCore::clear_find_memos);
	ClassDB::bind_method(D_METHOD("reset_terrain_memos"), &RouteCore::reset_terrain_memos);
	ClassDB::bind_method(D_METHOD("clear_ctx_memo"), &RouteCore::clear_ctx_memo);
	ClassDB::bind_method(D_METHOD("run", "from", "cands", "params"), &RouteCore::run);
	ClassDB::bind_method(D_METHOD("los", "ax", "ay", "bx", "by", "flag", "params"), &RouteCore::los);
	ClassDB::bind_method(D_METHOD("memo_state"), &RouteCore::memo_state);
	ClassDB::bind_method(D_METHOD("set_oracle", "alt", "no_entry", "ne_count", "markers"), &RouteCore::set_oracle);
	ClassDB::bind_method(D_METHOD("oracle_class_flags", "cx", "cy"), &RouteCore::oracle_class_flags);
	ClassDB::bind_method(D_METHOD("oracle_terrain_passable", "hx", "hy", "limit"), &RouteCore::oracle_terrain_passable);
	ClassDB::bind_method(D_METHOD("oracle_slope", "hx", "hy", "limit"), &RouteCore::oracle_slope);
}
