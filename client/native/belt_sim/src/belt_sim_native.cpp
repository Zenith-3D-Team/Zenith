// BeltSimNative: belt_sim.gd in C++ (see belt_sim_native.h). Function for function the same as the
// GDScript, in the same order, so a change there is easy to mirror here.
#include "belt_sim_native.h"

#include "belt_lattice_native.h"
#include "wire_count.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <limits>
#include <map>
#include <unordered_set>

using namespace godot;

typedef BeltSimNative::i64 i64;

static inline i64 mini(i64 a, i64 b) { return a < b ? a : b; }
static inline i64 maxi(i64 a, i64 b) { return a > b ? a : b; }
static inline i64 absi(i64 a) { return a < 0 ? -a : a; }
static inline i64 signi(i64 a) { return a > 0 ? 1 : (a < 0 ? -1 : 0); }
static inline i64 clampi(i64 v, i64 lo, i64 hi) { return v < lo ? lo : (v > hi ? hi : v); }

static i64 now_usec() {
	return std::chrono::duration_cast<std::chrono::microseconds>(
			std::chrono::steady_clock::now().time_since_epoch())
			.count();
}

// PackedInt32Array.bsearch(value, false): the index after the last element <= value.
template <typename T>
static int upper_index(const std::vector<T> &a, i64 v) {
	return int(std::upper_bound(a.begin(), a.end(), v, [](i64 x, const T &e) { return x < (i64)e; }) - a.begin());
}

template <typename T>
static void erase_value(std::vector<T> &a, T v) {
	auto it = std::find(a.begin(), a.end(), v);
	if (it != a.end()) {
		a.erase(it);
	}
}

bool BeltSimNative::Line::holds_has(i64 u) const {
	for (i64 x : holds) {
		if (x == u) {
			return true;
		}
	}
	return false;
}

void BeltSimNative::Line::holds_add(i64 u) {
	if (!holds_has(u)) {
		holds.push_back(u);
	}
}

void BeltSimNative::Line::holds_erase(i64 u) {
	for (size_t k = 0; k < holds.size(); k++) {
		if (holds[k] == u) {
			holds.erase(holds.begin() + k);
			return;
		}
	}
}

i64 BeltSimNative::Line::find_uid(i64 u) const {
	for (size_t k = 0; k < uid.size(); k++) {
		if (uid[k] == u) {
			return (i64)k;
		}
	}
	return -1;
}

BeltSimNative::BeltSimNative() {}

// ======================================================================== API

void BeltSimNative::set_lane(i64 key, i64 kind, i64 length, i64 step, Vector2i p0, Vector2i pm, Vector2i p1,
		i64 extra, i64 next_key) {
	_marking = "set_lane";
	if (extra <= -10) {
		extra = -((-extra - 1) % 9) - 1; // (an exact quality filter, the v2 engine's: here as the old sentinel)
	}
	int i = _lane_index(key);
	if (i >= 0) {
		l_xm[i] = pm.x;
		l_ym[i] = pm.y;
		if (l_kind[i] == kind && l_len[i] == length && l_step[i] == step && l_x0[i] == p0.x && l_y0[i] == p0.y &&
				l_x1[i] == p1.x && l_y1[i] == p1.y && l_extra[i] == extra && l_xnext[i] == next_key) {
			return;
		}
		_marking = vformat("set_lane changed k%d n%d", (int)(l_kind[i] != kind), (int)(l_xnext[i] != next_key));
		_vmark(key, tick);
		_mark_near(i);
		_grid_remove(i);
	} else {
		_marking = "set_lane new";
		if (walk_handover) {
			_snap_applied.erase(key);
		}
		i = _new_lane();
		_key_idx[key] = i;
		l_key[i] = key;
		l_seq[i] = _seq;
		_seq += 1;
		l_line[i] = -1;
		l_lpos[i] = -1;
		l_next[i] = -1;
		l_side[i] = -1;
		l_sp0[i] = -1;
		l_sp1[i] = -1;
		l_read[i] = -1;
		l_seen[i] = -1;
		l_empty[i] = -1;
		l_feeders[i].clear();
		l_sideins[i].clear();
		auto w = _xnext_wait.find(key);
		if (w != _xnext_wait.end()) {
			std::vector<int> lst = w->second;
			for (int j : lst) {
				_mark(j);
			}
		}
	}
	l_kind[i] = (int32_t)kind;
	l_len[i] = (int32_t)length;
	l_step[i] = (int32_t)step;
	l_extra[i] = (int32_t)extra;
	l_x0[i] = p0.x;
	l_y0[i] = p0.y;
	l_x1[i] = p1.x;
	l_y1[i] = p1.y;
	l_xm[i] = pm.x;
	l_ym[i] = pm.y;
	if (l_xnext[i] != next_key) {
		_wait_remove(i);
		l_xnext[i] = next_key;
		if (next_key != 0) {
			_xnext_wait[next_key].push_back(i);
		}
	}
	l_off[i] = _units_off.count(_unit(key)) ? 1 : 0;
	if (l_alive[i] == 0) {
		l_load_tick[i] = tick;
	}
	l_alive[i] = 1;
	_grid_add(i);
	_mark_near(i);
}

// A lane's meta as of at_tick, the tick of its first read in the same update (belt_sim.gd's set_lane_at).
void BeltSimNative::set_lane_at(i64 at_tick, i64 key, i64 kind, i64 length, i64 step, Vector2i p0, Vector2i pm, Vector2i p1,
		i64 extra, i64 next_key, bool out_edge) {
	if (out_edge) {
		set_out_edge(key, true);
	}
	if (at_tick <= tick) {
		set_lane(key, kind, length, step, p0, pm, p1, extra, next_key);
		set_out_edge(key, out_edge);
		return;
	}
	if (_win_on && far_load_quantum > 1) {
		auto qf = _qf_key.find(key);
		if (qf != _qf_key.end()) {
			at_tick = std::max<i64>(at_tick, qf->second);
		} else if (_key_idx.count(key) == 0) {
			// (A far first load: on the quantum's next tick, with everything queued for it before then.)
			i64 x0 = std::min<i64>(std::min<i64>(p0.x, pm.x), p1.x), x1 = std::max<i64>(std::max<i64>(p0.x, pm.x), p1.x);
			i64 y0 = std::min<i64>(std::min<i64>(p0.y, pm.y), p1.y), y1 = std::max<i64>(std::max<i64>(p0.y, pm.y), p1.y);
			i64 pad = walk_handover ? (WIN_WALK_PAD * 256) : 0;
			bool in = x1 >= _wx0 - pad && x0 <= _wx1 + pad && y1 >= _wy0 - pad && y0 <= _wy1 + pad;
			i64 q = far_load_quantum;
			i64 at_q = ((at_tick + q - 1) / q) * q;
			if (!in && at_q > at_tick) {
				_qf_key[key] = at_q;
				i64 u = _unit(key);
				auto fu = _qf_unit.find(u);
				if (fu == _qf_unit.end() || fu->second < at_q) {
					_qf_unit[u] = at_q;
				}
				_qf_tick[at_q].push_back(key);
				at_tick = at_q;
				n_q_deferred += 1;
			}
		}
	}
	std::vector<i64> v = { kind, length, step, p0.x, p0.y, pm.x, pm.y, p1.x, p1.y, extra, next_key, out_edge ? 1 : 0 };
	_enqueue(at_tick, 3, key, 0, 0, 0, &v);
}

void BeltSimNative::drop_lane(i64 key) {
	_marking = "drop_lane";
	if (walk_handover) {
		_snap_applied.erase(key);
	}
	if (!_vx_first.empty()) {
		_vx_first.erase(key);
	}
	if (!_vx_gr_at.empty()) {
		_vx_gr_at.erase(key);
	}
	if (!_qf_key.empty()) {
		// (A far first load still waiting for its quantum's tick: what waits for it there goes too, as it would
		// had it come in on its own tick before this drop.)
		auto qf = _qf_key.find(key);
		if (qf != _qf_key.end()) {
			auto qt = _queue.find(qf->second);
			if (qt != _queue.end()) {
				std::vector<QItem> &at = qt->second;
				at.erase(std::remove_if(at.begin(), at.end(), [key](const QItem &q) {
					return q.a == key && (q.kind == 0 || q.kind == 1 || q.kind == 3 || q.kind == 4 || q.kind == 6);
				}), at.end());
				if (at.empty()) {
					_queue.erase(qt);
				}
			}
			_qload.erase(key);
			_qf_key.erase(qf);
		}
	}
	int i = _lane_index(key);
	if (i < 0) {
		return;
	}
	_mark_near(i);
	_dissolve_line(l_line[i]);
	std::vector<Pending> keep;
	for (const Pending &p : _pending) {
		if (p.lane == i) {
			_uid_line.erase(p.uid);
			_gone(p.uid);
		} else {
			keep.push_back(p);
		}
	}
	_pending.swap(keep);
	_grid_remove(i);
	_wait_remove(i);
	_unlink(i);
	_out_keys.erase(key);
	_walls.erase(key);
	_dead_last.erase(key);
	_in_holds.erase(i);
	_sp_retry.erase(i);
	_rescued.erase(i);
	_qload.erase(key);
	_last_read.erase(key);
	if (split_quiet && (l_kind[i] == SPLIT_IN || l_kind[i] == SPLIT_OUT)) {
		// (split_quiet) A splitter's lane gone: the splitters rebuilt at the next relink (its settled state with it).
		// Off: as before (no relink of its own).
		_split_dirty = true;
		_dirty_any = true;
	}
	l_alive[i] = 0;
	l_load_tick[i] = -1;
	l_lpos[i] = -1;
	_key_idx.erase(key);
	_free_lanes.push_back(i);
	if (i < (int)_dirty_f.size() && _dirty_f[i]) {
		_dirty_f[i] = 0;
		erase_value(_dirty_v, i);
	}
}

void BeltSimNative::load_lane_raw(i64 key, i64 at_tick, const i64 *ptr, size_t n) {
	if (!_qf_key.empty()) {
		at_tick = _q_defer(0, key, at_tick);
	}
	std::vector<i64> v(ptr, ptr + n);
	if (take_line) {
		_qload[key].push_back({ at_tick, v });
	}
	_enqueue(at_tick, 0, key, 0, 0, 0, &v);
}

void BeltSimNative::load_lane(i64 key, i64 at_tick, const PackedInt64Array &items) {
	load_lane_raw(key, at_tick, items.ptr(), (size_t)items.size());
}

// `sh`: at at_tick the bridge found splitter input `key` as its last read left it (`items`): put back so
// where the simulation has it otherwise, and held until its next read (belt_sim.gd's hold_input).
void BeltSimNative::hold_input_raw(i64 key, i64 at_tick, const std::vector<i64> &items) {
	if (!hold_inputs) {
		return;
	}
	std::vector<i64> v(items);
	_enqueue(at_tick, 4, key, 0, 0, 0, &v);
}

void BeltSimNative::hold_input(i64 key, i64 at_tick, const PackedInt64Array &items) {
	if (!hold_inputs) {
		return;
	}
	std::vector<i64> v(items.size());
	const int64_t *p = items.ptr();
	for (int64_t k = 0; k < items.size(); k++) {
		v[k] = p[k];
	}
	_enqueue(at_tick, 4, key, 0, 0, 0, &v);
}

static bool extract_i64_list(const Variant &v, PackedInt64Array &pin, std::vector<i64> &scratch, const i64 *&out_ptr, size_t &out_len) {
	Variant::Type tp = v.get_type();
	if (tp == Variant::PACKED_INT64_ARRAY) {
		pin = v;
		out_ptr = pin.ptr();
		out_len = (size_t)pin.size();
		return true;
	}
	if (tp == Variant::ARRAY) {
		Array a = v;
		int64_t n = a.size();
		scratch.resize((size_t)n);
		for (int64_t i = 0; i < n; i++) {
			scratch[(size_t)i] = (i64)a[i];
		}
		out_ptr = scratch.data();
		out_len = (size_t)n;
		return true;
	}
	if (tp == Variant::PACKED_INT32_ARRAY) {
		PackedInt32Array p32 = v;
		int64_t n = p32.size();
		scratch.resize((size_t)n);
		const int32_t *src = p32.ptr();
		for (int64_t i = 0; i < n; i++) {
			scratch[(size_t)i] = (i64)src[i];
		}
		out_ptr = scratch.data();
		out_len = (size_t)n;
		return true;
	}
	out_ptr = nullptr;
	out_len = 0;
	return false;
}

Dictionary BeltSimNative::apply_bs_body(const Variant &sl_v, const Variant &sh_v, const Variant &ew_v, const Variant &pc_v,
		const Variant &pu_v, const Variant &of_v, i64 msg_tick, Object *lattice_obj, const Dictionary &removed_keys,
		bool ask_unknown, bool hold, i64 oracle_max) {
	BeltLatticeNative *lattice = Object::cast_to<BeltLatticeNative>(lattice_obj);
	i64 first_tick = -1;
	i64 stale_reads = 0;
	i64 stale_most = 0;
	PackedInt64Array ask_out;
	bool rm_empty = removed_keys.is_empty();

	PackedInt64Array sl_pin, sh_pin, ew_pin, pc_pin, pu_pin, of_pin;
	const i64 *sl_ptr = nullptr, *sh_ptr = nullptr, *ew_ptr = nullptr, *pc_ptr = nullptr, *pu_ptr = nullptr, *of_ptr = nullptr;
	size_t sl_len = 0, sh_len = 0, ew_len = 0, pc_len = 0, pu_len = 0, of_len = 0;

	if (extract_i64_list(sl_v, sl_pin, _bs_sl_buf, sl_ptr, sl_len)) {
		if ((i64)oracle.size() > oracle_max) {
			oracle.clear();
		}
		size_t i = 0;
		while (i + 2 < sl_len) {
			i64 key = sl_ptr[i];
			i64 at = sl_ptr[i + 1];
			i64 n = clampi(sl_ptr[i + 2], 0, (i64)((sl_len - i - 3) / 4));
			if (!rm_empty && removed_keys.has(key)) {
				i += 3 + (size_t)n * 4;
				continue;
			}
			first_tick = first_tick < 0 ? at : mini(first_tick, at);
			const i64 *item_ptr = sl_ptr + i + 3;
			int lkind = 0;
			i64 llen = 0;
			bool has_meta = lattice != nullptr && lattice->get_lane_kind_len(key, lkind, llen);
			if (has_meta && lkind == SPLIT_OUT) {
				for (i64 j = 0; j < n; j++) {
					Array oa;
					oa.push_back(key);
					oa.push_back(item_ptr[j * 4 + 2]);
					oracle[item_ptr[j * 4]] = oa;
				}
			}
			if (tick > at) {
				stale_reads += 1;
				stale_most = maxi(stale_most, tick - at);
			}
			if (ask_unknown && !has_meta) {
				ask_out.push_back(key);
			}
			load_lane_raw(key, at, item_ptr, (size_t)n * 4);
			set_wall(key, at, n > 0 ? item_ptr[0] : 0, n > 0 ? item_ptr[2] : 0);
			if (has_meta) {
				lattice->note_read_raw(key, llen, item_ptr, n * 4);
			}
			if (hold && has_meta && lkind == SPLIT_IN) {
				_last_read[key].assign(item_ptr, item_ptr + (size_t)n * 4);
			}
			i += 3 + (size_t)n * 4;
		}
	}

	if (hold && extract_i64_list(sh_v, sh_pin, _bs_sh_buf, sh_ptr, sh_len)) {
		for (size_t i = 0; i + 1 < sh_len; i += 2) {
			i64 key = sh_ptr[i];
			auto it = _last_read.find(key);
			if (it != _last_read.end()) {
				hold_input_raw(key, sh_ptr[i + 1], it->second);
			}
		}
	}

	if (extract_i64_list(ew_v, ew_pin, _bs_ew_buf, ew_ptr, ew_len)) {
		for (size_t i = 0; i + 3 < ew_len; i += 4) {
			set_wall(ew_ptr[i], ew_ptr[i + 1], ew_ptr[i + 2], ew_ptr[i + 3]);
		}
	}

	if (extract_i64_list(pc_v, pc_pin, _bs_pc_buf, pc_ptr, pc_len)) {
		_bs_pu_map.clear();
		if (extract_i64_list(pu_v, pu_pin, _bs_pu_buf, pu_ptr, pu_len)) {
			for (size_t i = 0; i + 2 < pu_len; i += 3) {
				_bs_pu_map[pu_ptr[i]] = std::make_pair(pu_ptr[i + 1], pu_ptr[i + 2]);
			}
		}
		for (size_t i = 0; i + 4 < pc_len; i += 5) {
			i64 key = pc_ptr[i];
			if (!rm_empty && removed_keys.has(key)) {
				continue;
			}
			int lkind = 0;
			i64 llen = 0;
			bool has_meta = lattice != nullptr && lattice->get_lane_kind_len(key, lkind, llen);
			if (ask_unknown && !has_meta) {
				ask_out.push_back(key);
			}
			i64 fu = 0, bu = 0;
			auto pu_it = _bs_pu_map.find(key);
			if (pu_it != _bs_pu_map.end()) {
				fu = pu_it->second.first;
				bu = pu_it->second.second;
			}
			check_lane(key, pc_ptr[i + 1], pc_ptr[i + 2], pc_ptr[i + 3], pc_ptr[i + 4], fu, bu);
			if (has_meta) {
				lattice->note_check(key, llen, pc_ptr[i + 2], pc_ptr[i + 3], pc_ptr[i + 4]);
			}
		}
	}

	if (extract_i64_list(of_v, of_pin, _bs_of_buf, of_ptr, of_len)) {
		for (size_t i = 0; i + 1 < of_len; i += 2) {
			set_off(of_ptr[i], of_ptr[i + 1] == 1, msg_tick);
		}
	}

	Dictionary res;
	res["first_tick"] = first_tick;
	res["stale_reads"] = stale_reads;
	res["stale_most"] = stale_most;
	res["ask"] = ask_out;
	return res;
}

void BeltSimNative::check_lane(i64 key, i64 at_tick, i64 count, i64 front, i64 back, i64 front_uid, i64 back_uid) {
	std::vector<i64> ids = { front_uid, back_uid };
	_enqueue(at_tick, 1, key, count, front, back, &ids);
}

void BeltSimNative::set_out_edge(i64 key, bool on) {
	if (on) {
		_out_keys.insert(key);
	} else if (_out_keys.erase(key) > 0) {
		_walls.erase(key);
	}
}

// belt_sim.gd _dead_end.
bool BeltSimNative::_dead_end(i64 key) const {
	if (!dead_walls) {
		return false;
	}
	int i = _lane_index(key);
	return i >= 0 && l_next[i] < 0 && l_side[i] < 0 && l_xnext[i] == 0 && l_kind[i] != SPLIT_IN
			&& (!splitter_fix || l_kind[i] != SPLIT_OUT) && l_kind[i] != UG_HIDDEN && !_ug_back_half(i);
}

// belt_sim.gd _walled.
bool BeltSimNative::_walled(i64 key) const {
	return (!_out_keys.empty() && _out_keys.count(key)) || (dead_walls && !_walls.empty() && _walls.count(key) && _dead_end(key));
}

void BeltSimNative::set_wall(i64 key, i64 at_tick, i64 uid, i64 pos) {
	bool out = _out_keys.count(key) > 0;
	if (!out) {
		if (!dead_walls) {
			return;
		}
		// (dead_walls) A read finding the front where the read before did walls it; any other, none.
		auto lt = _dead_last.find(key);
		bool same = lt != _dead_last.end() && lt->second.uid == uid && lt->second.pos == pos;
		_dead_last[key] = Wall{ at_tick, uid, pos };
		if (uid == 0 || !same) {
			if (_walls.erase(key) > 0 && _dead_end(key)) {
				int i0 = _lane_index(key);
				if (l_line[i0] >= 0) {
					Line *L0 = _lneg(l_line[i0]);
					if (L0 != nullptr) {
						_wake(L0);
					}
				}
			}
			return;
		}
	}
	std::vector<Wall> &w = _walls[key];
	size_t j = w.size();
	while (j > 0 && w[j - 1].tick > at_tick) {
		j--;
	}
	if (j > 0 && w[j - 1].tick == at_tick) {
		w[j - 1] = Wall{ at_tick, uid, pos };
	} else {
		w.insert(w.begin() + j, Wall{ at_tick, uid, pos });
	}
	if (!out && w.size() > (size_t)DEAD_KEEP) {
		w.erase(w.begin());
	}
	if (!out && !_dead_end(key)) {
		return;
	}
	int i = _lane_index(key);
	if (i >= 0 && l_line[i] >= 0) {
		Line *L = _lneg(l_line[i]);
		if (L != nullptr) {
			_wake(L);
		}
	}
}

const BeltSimNative::Wall *BeltSimNative::_wall_at(i64 key, i64 t) {
	auto it = _walls.find(key);
	if (it == _walls.end() || it->second.empty()) {
		return nullptr;
	}
	std::vector<Wall> &a = it->second;
	size_t drop = 0;
	while (a.size() - drop > 1 && a[drop + 1].tick <= t) {
		drop++;
	}
	if (drop > 0) {
		a.erase(a.begin(), a.begin() + drop);
	}
	if (a[0].tick >= t || a.size() == 1) {
		return &a[0];
	}
	return &a[1];
}

bool BeltSimNative::_wall_settled(i64 key, i64 t) const {
	auto it = _walls.find(key);
	return it == _walls.end() || it->second.empty() || it->second.back().tick <= t;
}

void BeltSimNative::set_off(i64 unit, bool off, i64 at_tick) {
	_enqueue(at_tick >= 0 ? at_tick : tick, 2, unit, off ? 1 : 0, 0, 0, nullptr);
}

void BeltSimNative::set_load_state(bool hold_all, bool wave) {
	bool was_hold = loading_hold;
	bool was_any = loading_hold || loading_wave;
	loading_hold = hold_all;
	loading_wave = wave;
	if ((was_hold && !loading_hold) || (was_any && !(loading_hold || loading_wave))) {
		for (auto &up : _lines) {
			Line *L = up.get();
			if (L != nullptr && L->alive && !L->uid.empty()) {
				_wake(L);
			}
		}
	}
}

void BeltSimNative::step_to(i64 to_tick) {
	if (_win_pend) {
		_win_take(true);
	}
	if (tick < 0) {
		tick = to_tick;
		for (size_t i = 0; i < l_key.size(); i++) {
			if (l_alive[i] == 1 && l_load_tick[i] < 0) {
				l_load_tick[i] = tick;
			}
		}
		_apply_queue(tick);
		_relink();
		return;
	}
	i64 c0 = now_usec();
	_apply_queue(tick);
	us_queue += now_usec() - c0;
	while (tick < to_tick) {
		c0 = now_usec();
		_step_tick();
		i64 c1 = now_usec();
		us_step += c1 - c0;
		_apply_queue(tick);
		us_queue += now_usec() - c1;
		if (split_quiet && !_sq_chk.empty()) {
			_check_sq_hints(tick);
		}
	}
	c0 = now_usec();
	_relink();
	us_relink += now_usec() - c0;
}

void BeltSimNative::skip_to(i64 to_tick) {
	if (tick < 0 || to_tick <= tick) {
		step_to(to_tick);
		return;
	}
	if (_win_pend) {
		_win_take(false);  // (every line's items are emitted again below)
	}
	_relink();
	for (auto &up : _lines) {
		Line *L = up.get();
		if (L == nullptr) {
			continue;
		}
		_materialize(L, tick);
		L->mode = 0;
		L->ft = to_tick;
		L->due = -1;
		if (!L->uid.empty()) {
			_rec_set_range(L, 0, (int)L->uid.size(), -1);
		}
	}
	_bucket.clear();
	if (verify_hand && !_hsw_swings.empty()) {
		for (auto it = _hsw_swings.begin(); it != _hsw_swings.end();) {
			if (to_tick - it->second.land_tick >= HAND_HOLD_MAX) {
				it = _hsw_swings.erase(it);
			} else {
				++it;
			}
		}
	}
	tick = to_tick;
	_apply_queue(tick);
	for (auto &up : _lines) {
		Line *L = up.get();
		if (L != nullptr && !L->uid.empty()) {
			L->pr_t = tick;
			L->pr_v = 0;
			_set_due(L, tick + 1);
		}
	}
}

i64 BeltSimNative::run_of(i64 key) {
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_kind[i] != STRAIGHT || l_run[i] < 0) {
		return 0;
	}
	return l_run[i];
}

void BeltSimNative::put_item(i64 key, i64 uid, i64 item, i64 stack, i64 pos) {
	_vmark(key, tick);
	if (_uid_line.count(uid)) {
		take_item(uid, false);
	}
	_relink();
	int i = _lane_index(key);
	if (i < 0) {
		return;
	}
	Line *L = _lneg(l_line[i]);
	if (L == nullptr) {
		return;
	}
	_materialize(L, tick);
	_insert(L, l_base[i] + pos, uid, item, stack, -1);
	_touched(L);
}

void BeltSimNative::take_item(i64 uid, bool gone) {
	auto it = _uid_line.find(uid);
	if (it == _uid_line.end() || it->second < 0) {
		return;
	}
	_relink();
	it = _uid_line.find(uid);
	if (it == _uid_line.end() || it->second < 0) {
		return;
	}
	Line *L = _line(it->second);
	if (L == nullptr) {
		return;
	}
	_materialize(L, tick);
	_vmark_line(L->id, tick);
	i64 j = L->find_uid(uid);
	if (j >= 0) {
		_remove_at(L, (int)j);
	}
	_uid_line.erase(uid);
	L->holds_erase(uid);
	if (gone) {
		_gone(uid, 1);
	}
	_touched(L);
}

template <typename P, typename T>
static P to_packed(std::vector<T> &v) {
	P p;
	p.resize((int64_t)v.size());
	if (!v.empty()) {
		auto *w = p.ptrw();
		for (size_t k = 0; k < v.size(); k++) {
			w[k] = v[k];
		}
	}
	v.clear();
	return p;
}

Dictionary BeltSimNative::take_changes() {
	Dictionary d;
	d["uid"] = to_packed<PackedInt64Array>(out_uid);
	d["item"] = to_packed<PackedInt32Array>(out_item);
	d["stack"] = to_packed<PackedInt32Array>(out_stack);
	d["key"] = to_packed<PackedInt64Array>(out_key);
	d["pos"] = to_packed<PackedInt32Array>(out_pos);
	d["tick"] = to_packed<PackedInt64Array>(out_tick);
	d["speed"] = to_packed<PackedInt32Array>(out_speed);
	d["reach"] = to_packed<PackedInt32Array>(out_reach);
	d["run"] = to_packed<PackedInt32Array>(out_run);
	d["num"] = to_packed<PackedInt64Array>(out_num);
	d["gone"] = to_packed<PackedInt64Array>(out_gone);
	d["gone_tick"] = to_packed<PackedInt64Array>(out_gone_tick);
	d["gone_at"] = to_packed<PackedInt32Array>(out_gone_at);
	d["gone_why"] = to_packed<PackedInt32Array>(out_gone_why);
	d["mismatch"] = to_packed<PackedInt64Array>(out_mismatch);
	d["mismatch_n"] = to_packed<PackedInt32Array>(out_mismatch_n);
	d["side_ask"] = to_packed<PackedInt64Array>(out_side_ask);
	d["split_ask"] = to_packed<PackedInt64Array>(out_split_ask);
	d["hand_uid"] = to_packed<PackedInt64Array>(out_hand_uid);
	d["hand_tick"] = to_packed<PackedInt64Array>(out_hand_tick);
	d["hand_ins"] = to_packed<PackedInt64Array>(out_hand_ins);
	d["hand_key"] = to_packed<PackedInt64Array>(out_hand_key);
	d["hand_pos"] = to_packed<PackedInt32Array>(out_hand_pos);
	d["hand_why"] = to_packed<PackedInt32Array>(out_hand_why);
	return d;
}

PackedInt64Array BeltSimNative::get_n_hand() const {
	PackedInt64Array a;
	for (int k = 0; k < 6; k++) {
		a.append(n_hand[k]);
	}
	return a;
}

void BeltSimNative::set_n_hand(const PackedInt64Array &a) {
	for (int k = 0; k < 6 && k < a.size(); k++) {
		n_hand[k] = a[k];
	}
}

// (--inserter-handoff) belt_sim.gd's take_at / put_at: queue kinds 5 and 6 (the rest in the items list).
void BeltSimNative::take_at(i64 at_tick, i64 unit, i64 item, i64 n, i64 hx, i64 hy, i64 inserter, i64 unc) {
	if (!_qf_unit.empty()) {
		at_tick = _q_defer(5, unit, at_tick);
	}
	if (take_first) {
		_takes[unit].push_back(PendingTake{ _qseq, at_tick, item, n, hx, hy, inserter, unc });
	}
	std::vector<i64> v = { hx, hy, inserter, unc };
	_enqueue(at_tick, 5, unit, item, n, 0, &v);
}

void BeltSimNative::put_at(i64 at_tick, i64 key, i64 uid, i64 item, i64 stack, i64 pos, i64 inserter) {
	std::vector<i64> v = { pos, inserter };
	_enqueue(at_tick, 6, key, uid, item, stack, &v);
}

// (--belt-drop-sim) belt_sim.gd's take_uid_at: queue kind 7, item `uid` off the belts on `at_tick`.
void BeltSimNative::take_uid_at(i64 at_tick, i64 uid) {
	_enqueue(at_tick, 7, uid, 0, 0, 0, nullptr);
}

// ---------------------------------------------------------------- (--belt-verify-hand, G4a) Inserters by the hand

void BeltSimNative::set_inserter(i64 unit, i64 px, i64 py, i64 dx, i64 dy, i64 belt_stack) {
	if (unit <= 0) {
		return;
	}
	_hsw_ins[unit] = HswIns{ px, py, dx, dy, std::max<i64>(belt_stack, 1) };
}

void BeltSimNative::drop_inserter(i64 unit) {
	_hsw_ins.erase(unit);
	_hsw_swings.erase(unit);
	_hsw_ie_live.erase(unit);
}

bool BeltSimNative::_hsw_resolve(HswSwing &sw) {
	if (sw.line > 0 && sw.place >= 0) {
		sw.key = sw.belt * 8 + sw.line;
		int i = _lane_index(sw.key);
		if (i < 0 || l_alive[i] == 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
			return false;
		}
		i64 max_p = std::max<i64>((i64)l_len[i] - 1, 0);
		sw.p = std::min<i64>(std::max<i64>(sw.place, 0), max_p);
		sw.resolved = true;
		return true;
	}
	auto ins_it = _hsw_ins.find(sw.unit);
	if (ins_it == _hsw_ins.end()) {
		return false;
	}
	const HswIns &ins = ins_it->second;
	struct Cand {
		i64 key;
		double d;
		double pk_d2;
		i64 p;
	};
	std::vector<Cand> cands;
	double min_d = std::numeric_limits<double>::infinity();
	for (int ln = 1; ln <= 8; ln++) {
		i64 key = sw.belt * 8 + ln;
		int i = _lane_index(key);
		if (i < 0 || l_alive[i] == 0 || l_kind[i] == UG_HIDDEN || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
			continue;
		}
		_project(i, (double)ins.dx, (double)ins.dy);
		double d = std::sqrt(_pj_d2);
		double pkx = _pj_qx - (double)ins.px;
		double pky = _pj_qy - (double)ins.py;
		double pk_d2 = pkx * pkx + pky * pky;
		i64 max_p = std::max<i64>((i64)l_len[i] - 1, 0);
		i64 cand_p = std::min<i64>(std::max<i64>((i64)std::llround(_pj_pos) - (i64)l_step[i], 0), max_p);
		cands.push_back(Cand{ key, d, pk_d2, cand_p });
		if (d < min_d) {
			min_d = d;
		}
	}
	if (cands.empty()) {
		return false;
	}
	const Cand *best = nullptr;
	for (const Cand &c : cands) {
		if (c.d - min_d >= 16.0) {
			continue;
		}
		if (best == nullptr || c.pk_d2 > best->pk_d2 + 1e-6 || (std::abs(c.pk_d2 - best->pk_d2) <= 1e-6 && c.d < best->d)) {
			best = &c;
		}
	}
	if (best == nullptr) {
		return false;
	}
	sw.key = best->key;
	sw.p = best->p;
	sw.resolved = true;
	return true;
}

void BeltSimNative::_hsw_revoke(i64 uid) {
	_hsw_prov.erase(uid);
	auto ul = _uid_line.find(uid);
	if (ul == _uid_line.end() || ul->second < 0) {
		return;
	}
	Line *L = _line(ul->second);
	if (L != nullptr) {
		_materialize(L, tick);
		_vmark_line(L->id, tick);
		i64 j = L->find_uid(uid);
		if (j >= 0) {
			_remove_at(L, (int)j);
		}
		L->holds_erase(uid);
		_touched(L);
	}
	_uid_line.erase(ul);
	_drop_held.erase(uid);
	_gone(uid, 1);
}

void BeltSimNative::_hsw_swap(i64 prov, i64 guid) {
	auto ul = _uid_line.find(prov);
	if (ul == _uid_line.end() || ul->second < 0) {
		return;
	}
	Line *L = _line(ul->second);
	if (L == nullptr) {
		return;
	}
	_materialize(L, tick);
	i64 j = L->find_uid(prov);
	if (j < 0) {
		return;
	}
	i64 x = L->f;
	for (i64 k = 1; k <= j; k++) {
		x += L->gap[(size_t)k];
	}
	i64 item = L->itm[(size_t)j];
	i64 stack = L->stk[(size_t)j];
	bool held = L->holds_has(prov);
	auto nm = _num.find(prov);
	i64 n = nm != _num.end() ? nm->second : -1;
	auto dh = _drop_held.find(prov);
	bool has_dh = dh != _drop_held.end();
	i64 dh_t = has_dh ? dh->second : 0;
	_remove_at(L, (int)j);
	_uid_line.erase(prov);
	L->holds_erase(prov);
	_drop_held.erase(prov);
	_hsw_prov.erase(prov);
	_hsw_stats[5] += 1;  // hsw_swaps
	_gone(prov, 1);
	if (n >= 0) {
		_set_num(guid, n);
	}
	_insert(L, x, guid, item, stack, -1);
	if (held) {
		L->holds_add(guid);
	}
	if (has_dh) {
		_drop_held[guid] = dh_t;
	}
	_touched(L);
}

void BeltSimNative::_hsw_put(i64 unit, i64 seq) {
	if (!verify_hand) {
		return;
	}
	auto it = _hsw_swings.find(unit);
	if (it == _hsw_swings.end()) {
		return;
	}
	HswSwing &sw = it->second;
	if (sw.seq != seq || sw.voided || sw.rem <= 0) {
		return;
	}
	_relink();
	if (!sw.resolved && !_hsw_resolve(sw)) {
		return;
	}
	int i = _lane_index(sw.key);
	if (i < 0 || l_alive[i] == 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
		return;
	}
	if (!sw.placed_first && !sw.retried && l_read[i] >= sw.land_tick) {
		sw.voided = true;
		return;
	}
	Line *L = _line(l_line[i]);
	_materialize(L, tick);
	i64 max_p = std::max<i64>((i64)l_len[i] - 1, 0);
	i64 p_base = std::min<i64>(std::max<i64>(sw.p, 0), max_p);
	sw.p = p_base;
	i64 p_try = p_base;
	if (!sw.placed_first && !sw.retried && tick > sw.land_tick) {
		i64 late = tick - sw.land_tick;
		p_try = std::min<i64>(std::max<i64>(p_base - late * (i64)l_step[i], 0), max_p);
	}
	i64 lo = (i64)l_base[i];
	i64 hi = lo + max_p;
	i64 lp = lo + p_try;
	i64 max_lp = std::min<i64>(hi, lo + p_try + GAP);
	i64 x = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			x += L->gap[j];
		}
		if (x <= lp) {
			if (lp - x < GAP) {
				lp = x + GAP;
			}
		} else if (x - lp < GAP) {
			lp = x + GAP;
		} else {
			break;
		}
	}
	if (lp > max_lp) {
		sw.retried = true;
		_hsw_stats[1] += 1;  // hsw_held
		if (tick - sw.land_tick >= HAND_HOLD_MAX) {
			sw.voided = true;
			return;
		}
		_enqueue(tick + 1, 15, unit, seq, 0, 0, nullptr);
		return;
	}
	i64 belt_stack = 1;
	auto ins_it = _hsw_ins.find(unit);
	if (ins_it != _hsw_ins.end()) {
		belt_stack = std::max<i64>(ins_it->second.belt_stack, 1);
	}
	i64 put_key = sw.key;
	i64 drop = std::min<i64>(sw.rem, belt_stack);
	i64 uid = HSW_UID0 + (++_hsw_next_uid);
	i64 local_p = lp - lo;
	i64 put_t = (!sw.placed_first && !sw.retried) ? sw.land_tick : tick;
	put_item(put_key, uid, sw.item, drop, local_p);
	if (drop_hold && !gap_walk) {
		_hold_drop(uid);
	}
	_hsw_prov[uid] = { unit, put_t };
	auto sw_after = _hsw_swings.find(unit);
	if (sw_after != _hsw_swings.end() && sw_after->second.seq == seq) {
		sw_after->second.prov_uids.push_back(uid);
		sw_after->second.rem -= drop;
		sw_after->second.placed_first = true;
		sw_after->second.retried = false;
		if (sw_after->second.rem > 0) {
			_enqueue(tick + 1, 15, unit, seq, 0, 0, nullptr);
		}
	}
	_hand_out(uid, put_t, unit, put_key, local_p, HAND_PUT);
}

void BeltSimNative::hsw_swing(i64 at_tick, i64 unit, i64 item, i64 count, i64 quality, i64 ticks, i64 belt, i64 line, i64 place, i64 since) {
	if (!verify_hand || unit <= 0 || belt <= 0 || count <= 0) {
		return;
	}
	auto ie_it = _hsw_ie_live.find(unit);
	if (ie_it != _hsw_ie_live.end() && at_tick <= ie_it->second) {
		return;
	}
	auto prev_it = _hsw_swings.find(unit);
	if (prev_it != _hsw_swings.end()) {
		const HswSwing &prev = prev_it->second;
		bool same_or_unlanded = prev.voided || prev.prov_uids.empty() || prev.rem > 0
				|| at_tick <= prev.land_tick
				|| (at_tick - since) < prev.land_tick + std::max<i64>(1, (ticks + since) / 2);
		if (same_or_unlanded) {
			std::vector<i64> to_rev = prev.prov_uids;
			for (i64 pu : to_rev) {
				if (_hsw_prov.count(pu)) {
					_hsw_revoke(pu);
				}
			}
		}
		_hsw_swings.erase(unit);
	}
	_hsw_stats[0] += 1;  // hsw_swings
	HswSwing sw;
	sw.seq = ++_hsw_next_seq;
	sw.unit = unit;
	sw.item = item;
	sw.rem = count;
	sw.quality = quality;
	sw.belt = belt;
	sw.line = line;
	sw.place = place;
	sw.start_tick = at_tick;
	sw.land_tick = at_tick + ticks;
	sw.since = since;
	_hsw_swings[unit] = std::move(sw);
	HswSwing &stored = _hsw_swings[unit];
	if (tick >= stored.land_tick) {
		_hsw_put(unit, stored.seq);
	} else {
		_enqueue(stored.land_tick, 15, unit, stored.seq, 0, 0, nullptr);
	}
}

void BeltSimNative::hsw_take(i64 at_tick, i64 unit, i64 item, i64 count, i64 belt, i64 line, i64 place, i64 ticks) {
	if (!verify_hand || unit <= 0 || count <= 0) {
		return;
	}
	auto ie_it = _hsw_ie_live.find(unit);
	if (ie_it != _hsw_ie_live.end() && at_tick <= ie_it->second) {
		return;
	}
	if (line > 0) {
		take_uid_at(at_tick, line);
		return;
	}
	auto ins_it = _hsw_ins.find(unit);
	if (ins_it == _hsw_ins.end()) {
		return;
	}
	i64 q_tick = at_tick;
	if (!_qf_unit.empty()) {
		q_tick = _q_defer(5, belt, q_tick);
	}
	if (take_first) {
		_takes[belt].push_back(PendingTake{ _qseq, q_tick, item, count, ins_it->second.px, ins_it->second.py, unit, ticks, 1 });
	}
	std::vector<i64> v = { ins_it->second.px, ins_it->second.py, unit, ticks, 1 };
	_enqueue(q_tick, 5, belt, item, count, 0, &v);
}

void BeltSimNative::hsw_blocked(i64 at_tick, i64 unit) {
	if (!verify_hand || unit <= 0) {
		return;
	}
	auto ie_it = _hsw_ie_live.find(unit);
	if (ie_it != _hsw_ie_live.end() && at_tick <= ie_it->second) {
		return;
	}
	_hsw_stats[2] += 1;  // hsw_blocked
	auto it = _hsw_swings.find(unit);
	if (it == _hsw_swings.end()) {
		return;
	}
	it->second.voided = true;
	it->second.seq = ++_hsw_next_seq;
	std::vector<i64> to_rev = it->second.prov_uids;
	for (i64 pu : to_rev) {
		if (_hsw_prov.count(pu)) {
			_hsw_revoke(pu);
		}
	}
}

void BeltSimNative::hsw_landed(i64 at_tick, i64 unit, i64 item, i64 count, i64 belt) {
	if (!verify_hand || unit <= 0) {
		return;
	}
	auto ie_it = _hsw_ie_live.find(unit);
	if (ie_it != _hsw_ie_live.end() && at_tick <= ie_it->second) {
		return;
	}
	_hsw_stats[3] += 1;  // hsw_landed
	_hsw_next_seq += 1;
	_hsw_swings.erase(unit);
}

void BeltSimNative::hsw_gone(i64 at_tick, i64 unit) {
	if (!verify_hand || unit <= 0) {
		return;
	}
	_hsw_stats[4] += 1;  // hsw_gone
	_hsw_next_seq += 1;
	_hsw_swings.erase(unit);
}

void BeltSimNative::hsw_note_ie(i64 unit, i64 at_tick, bool gone, i64 key, i64 duid, i64 item) {
	if (!verify_hand || unit <= 0) {
		return;
	}
	if (gone) {
		_hsw_ie_live.erase(unit);
		return;
	}
	auto ie_it = _hsw_ie_live.find(unit);
	if (ie_it == _hsw_ie_live.end() || at_tick > ie_it->second) {
		_hsw_ie_live[unit] = at_tick;
	}
	if (duid > 0 && duid < PRED_UID0 && !_uid_line.count(duid) && !_hsw_prov.empty()) {
		i64 best_uid = 0;
		i64 best_dt = 3;
		for (const auto &kv : _hsw_prov) {
			if (kv.second.first != unit) {
				continue;
			}
			i64 dt = std::llabs(at_tick - kv.second.second);
			if (dt > 2) {
				continue;
			}
			if (item > 0) {
				auto ul = _uid_line.find(kv.first);
				if (ul == _uid_line.end() || ul->second < 0) {
					continue;
				}
				Line *L = _line(ul->second);
				if (L == nullptr) {
					continue;
				}
				i64 j = L->find_uid(kv.first);
				if (j < 0 || (i64)L->itm[(size_t)j] != item) {
					continue;
				}
			}
			if (best_uid == 0 || dt < best_dt || (dt == best_dt && kv.first < best_uid)) {
				best_uid = kv.first;
				best_dt = dt;
			}
		}
		if (best_uid > 0) {
			_hsw_swap(best_uid, duid);
		}
	}
	auto sw_it = _hsw_swings.find(unit);
	if (sw_it != _hsw_swings.end()) {
		const HswSwing &sw = sw_it->second;
		if (sw.start_tick <= at_tick) {
			if (!sw.voided && (sw.prov_uids.empty() || sw.rem > 0 || sw.land_tick > at_tick)) {
				_hsw_stats[6] += 1;  // hsw_ie_dropped
			}
			_hsw_swings.erase(sw_it);
		}
	}
}

Dictionary BeltSimNative::hsw_stats() const {
	Dictionary d;
	d["hsw_swings"] = _hsw_stats[0];
	d["hsw_held"] = _hsw_stats[1];
	d["hsw_blocked"] = _hsw_stats[2];
	d["hsw_landed"] = _hsw_stats[3];
	d["hsw_gone"] = _hsw_stats[4];
	d["hsw_swaps"] = _hsw_stats[5];
	d["hsw_ie_dropped"] = _hsw_stats[6];
	return d;
}

void BeltSimNative::_hsw_read(i64 key, i64 t, const std::vector<i64> &items) {
	if (!verify_hand || _hsw_prov.empty()) {
		return;
	}
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
		return;
	}
	Line *L = _line(l_line[i]);
	_materialize(L, tick);
	i64 lo = (i64)l_base[i];
	i64 hi = lo + (i64)l_len[i];
	struct HswPv {
		i64 uid, pos, item, stk, put_t;
	};
	std::vector<HswPv> provs;
	i64 x = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			x += L->gap[j];
		}
		if (x < lo) {
			continue;
		}
		if (x >= hi) {
			break;
		}
		i64 u = L->uid[j];
		if (u >= HSW_UID0 && u < LDR_UID0) {
			auto pit = _hsw_prov.find(u);
			if (pit != _hsw_prov.end()) {
				provs.push_back(HswPv{ u, x - lo, (i64)L->itm[j], (i64)L->stk[j], pit->second.second });
			}
		}
	}
	if (provs.empty()) {
		return;
	}
	i64 shift = std::max<i64>(0, tick - t) * (i64)l_step[i];
	std::unordered_set<i64> used;
	i64 nr = (i64)items.size() / 4;
	for (const HswPv &pv : provs) {
		if (pv.put_t > t) {
			take_item(pv.uid, false);
			_hsw_keep.push_back({ pv.uid, key, pv.pos, pv.item, pv.stk });
			continue;
		}
		i64 best = -1;
		i64 bd = (i64)1 << 30;
		for (i64 m = 0; m < nr; m++) {
			i64 ru = items[(size_t)(m * 4)];
			if (used.count(m) || ru >= PRED_UID0 || items[(size_t)(m * 4 + 1)] != pv.item || _uid_line.count(ru)) {
				continue;
			}
			i64 rp = items[(size_t)(m * 4 + 2)];
			i64 d = std::min<i64>(std::llabs(rp - pv.pos), std::llabs(rp - shift - pv.pos));
			if (d < bd) {
				bd = d;
				best = m;
			}
		}
		if (best >= 0 && bd <= PRED_FAR + shift) {
			used.insert(best);
			i64 g = items[(size_t)(best * 4)];
			_hsw_swap(pv.uid, g);
		}
	}
}

void BeltSimNative::_hsw_after_read() {
	std::vector<std::array<i64, 5>> keep;
	keep.swap(_hsw_keep);
	for (auto &k : keep) {
		if (_hsw_prov.count(k[0]) && !_uid_line.count(k[0])) {
			put_item(k[1], k[0], k[3], k[4], k[2]);
		}
	}
}

void BeltSimNative::_hsw_check_ids(i64 &fu, i64 front_uid, i64 &bu, i64 back_uid, int first_j, int last_j) {
	if (!verify_hand || _hsw_prov.empty() || front_uid == 0) {
		return;
	}
	if (first_j >= 0 && fu >= HSW_UID0 && fu < LDR_UID0 && _hsw_prov.count(fu)
			&& front_uid > 0 && front_uid < PRED_UID0 && !_uid_line.count(front_uid)) {
		_hsw_swap(fu, front_uid);
		fu = front_uid;
		if (last_j == first_j) {
			bu = front_uid;
		}
	}
	if (last_j >= 0 && last_j != first_j && bu >= HSW_UID0 && bu < LDR_UID0 && _hsw_prov.count(bu)
			&& back_uid > 0 && back_uid < PRED_UID0 && !_uid_line.count(back_uid)) {
		_hsw_swap(bu, back_uid);
		bu = back_uid;
	}
}

// ---------------------------------------------------------------- (--belt-verify-predict) predicted puts, belt-predict P3
// belt_sim.gd's pred_put_at / pred_sv_at / pred_take_events and their queue kinds 8 and 9: see there.

void BeltSimNative::pred_put_at(i64 at_tick, i64 key, i64 uid, i64 item, i64 stack, i64 pos) {
	_pred[uid] = Pred{ key, item, stack, at_tick, -1, 0, -1 };
	std::vector<i64> v = { stack, pos, at_tick };
	_enqueue(at_tick, 8, key, uid, item, 0, &v);
}

void BeltSimNative::pred_sv_at(i64 at_tick, i64 uid, i64 guid, i64 gpos) {
	_enqueue(at_tick, 9, uid, guid, gpos, 0, nullptr);
}

PackedInt64Array BeltSimNative::pred_take_events() {
	for (auto it = _pred.begin(); it != _pred.end();) {
		if (it->second.put >= 0 && !_uid_line.count(it->first)) {
			i64 u = it->first;
			it = _pred.erase(it);
			_pred_ev(u, PE_LEFT, tick, 0, 0);
		} else {
			++it;
		}
	}
	for (auto it = _pred_took.begin(); it != _pred_took.end();) {
		if (tick - it->second[7] > PRED_HOLD_MAX) {
			it = _pred_took.erase(it);
		} else {
			++it;
		}
	}
	PackedInt64Array out;
	out.resize((int64_t)pred_events.size());
	for (size_t k = 0; k < pred_events.size(); k++) {
		out[(int64_t)k] = pred_events[k];
	}
	pred_events.clear();
	return out;
}

void BeltSimNative::_pred_ev(i64 uid, i64 kind, i64 t, i64 a, i64 b) {
	pred_events.push_back(uid);
	pred_events.push_back(kind);
	pred_events.push_back(t);
	pred_events.push_back(a);
	pred_events.push_back(b);
}

void BeltSimNative::_pred_put(i64 at, i64 key, i64 uid, i64 item, i64 stack, i64 pos, i64 want) {
	auto pe = _pred.find(uid);
	if (pe == _pred.end()) {
		return;
	}
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_alive[i] == 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
		_pred.erase(pe);
		_pred_ev(uid, PE_GONE, tick, PG_NO_LANE, 0);
		return;
	}
	if (l_read[i] >= at) {
		_pred.erase(pe);
		_pred_ev(uid, PE_LATE, tick, l_read[i] - want, 0);
		return;
	}
	Line *L = _line(l_line[i]);
	_materialize(L, tick);
	i64 p = pos - std::max<i64>(0, tick - at) * (i64)l_step[i];
	p = std::min<i64>(std::max<i64>(p, 0), std::max<i64>((i64)l_len[i] - 1, 0));
	i64 lo = (i64)l_base[i];
	i64 lp = lo + p;
	i64 x = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			x += L->gap[j];
		}
		if (x <= lp) {
			if (lp - x < PRED_GAP && L->uid[j] != uid) {
				lp = x + PRED_GAP;
			}
		} else {
			break;
		}
	}
	if (lp >= lo + (i64)l_len[i]) {
		if (tick - want >= PRED_HOLD_MAX) {
			_pred.erase(pe);
			_pred_ev(uid, PE_GONE, tick, PG_NO_ROOM, 0);
			return;
		}
		std::vector<i64> v = { stack, p, want };
		_enqueue(tick + 1, 8, key, uid, item, 0, &v);
		return;
	}
	put_item(key, uid, item, stack, lp - lo);
	pe = _pred.find(uid);
	if (pe != _pred.end()) {
		pe->second.put = tick;
	}
	// (belt-all) With the walk on, the walk makes the item behind stand (as for hands' puts and side cuts): no hold.
	if (drop_hold && !gap_walk) {
		_hold_drop(uid);
	}
	_pred_ev(uid, PE_PUT, tick, lp - lo, tick - want);
}

void BeltSimNative::_pred_swap(i64 prov, i64 guid) {
	auto ul = _uid_line.find(prov);
	if (ul == _uid_line.end() || ul->second < 0) {
		return;
	}
	Line *L = _line(ul->second);
	if (L == nullptr) {
		return;
	}
	_materialize(L, tick);
	i64 j = L->find_uid(prov);
	if (j < 0) {
		return;
	}
	i64 x = L->f;
	for (i64 k = 1; k <= j; k++) {
		x += L->gap[(size_t)k];
	}
	i64 item = L->itm[(size_t)j];
	i64 stack = L->stk[(size_t)j];
	bool held = L->holds_has(prov);
	auto nm = _num.find(prov);
	i64 n = nm != _num.end() ? nm->second : -1;
	auto dh = _drop_held.find(prov);
	bool has_dh = dh != _drop_held.end();
	i64 dh_t = has_dh ? dh->second : 0;
	_remove_at(L, (int)j);
	_uid_line.erase(prov);
	L->holds_erase(prov);
	_drop_held.erase(prov);
	// (belt-all) An id change, not a drop: why 1, so --belt-verify-keep never draws the old id on beside the new.
	_gone(prov, 1);
	_pred.erase(prov);
	if (n >= 0) {
		_set_num(guid, n);
	}
	_insert(L, x, guid, item, stack, -1);
	if (held) {
		L->holds_add(guid);
	}
	if (has_dh) {
		_drop_held[guid] = dh_t;
	}
	_touched(L);
}

void BeltSimNative::_pred_read(i64 key, i64 t, const std::vector<i64> &items) {
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
		return;
	}
	Line *L = _line(l_line[i]);
	_materialize(L, tick);
	i64 lo = (i64)l_base[i];
	i64 hi = lo + (i64)l_len[i];
	std::vector<std::array<i64, 4>> provs;
	i64 x = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			x += L->gap[j];
		}
		if (x < lo) {
			continue;
		}
		if (x >= hi) {
			break;
		}
		if (L->uid[j] >= PRED_UID0 && _pred.count(L->uid[j])) {
			provs.push_back({ L->uid[j], x - lo, (i64)L->itm[j], (i64)L->stk[j] });
		}
	}
	if (provs.empty()) {
		return;
	}
	i64 shift = std::max<i64>(0, tick - t) * (i64)l_step[i];
	std::unordered_set<i64> used;
	i64 nr = (i64)items.size() / 4;
	for (auto &pv : provs) {
		i64 u = pv[0];
		i64 pp = pv[1];
		i64 best = -1;
		i64 bd = (i64)1 << 30;
		for (i64 m = 0; m < nr; m++) {
			i64 ru = items[(size_t)(m * 4)];
			if (used.count(m) || ru >= PRED_UID0 || items[(size_t)(m * 4 + 1)] != pv[2] || _uid_line.count(ru)) {
				continue;
			}
			i64 rp = items[(size_t)(m * 4 + 2)];
			i64 d = std::min<i64>(std::llabs(rp - pp), std::llabs(rp - shift - pp));
			if (d < bd) {
				bd = d;
				best = m;
			}
		}
		if (best >= 0 && bd <= PRED_FAR + shift) {
			used.insert(best);
			i64 g = items[(size_t)(best * 4)];
			_pred_swap(u, g);
			_pred_ev(u, bd <= PRED_TOL ? PE_SAME : PE_MOVED, tick, g, bd);
			continue;
		}
		Pred &e = _pred[u];
		if (t >= e.put) {
			if ((e.flags & 1) && t > e.absent_t) {
				e.flags |= 2;
			}
			if (!(e.flags & 1)) {
				e.absent_t = t;
			}
			e.flags |= 1;
			_pred_ev(u, PE_ABSENT, tick, t, 0);
			if (e.flags & 2) {
				take_item(u, true);
				_pred.erase(u);
				_pred_ev(u, PE_GONE, tick, PG_ABSENT, 0);
				continue;
			}
		}
		take_item(u, false);
		_pred_keep.push_back({ u, key, pp, pv[2], pv[3] });
	}
}

void BeltSimNative::_pred_after_read() {
	std::vector<std::array<i64, 5>> keep;
	keep.swap(_pred_keep);
	for (auto &k : keep) {
		if (_pred.count(k[0]) && !_uid_line.count(k[0])) {
			put_item(k[1], k[0], k[3], k[4], k[2]);
		}
	}
}

void BeltSimNative::_pred_sv(i64 uid, i64 guid, i64 gpos, i64 at) {
	auto pe = _pred.find(uid);
	if (pe == _pred.end()) {
		return;
	}
	if (pred_sv_place && gpos >= 0) {
		// (The check's place is the game's on tick `at`: where it is now, the lane flowing, when the check came late.)
		_relink();
		int li = _lane_index(pe->second.key);
		if (li >= 0) {
			gpos = std::max<i64>(0, gpos - std::max<i64>(0, tick - at) * (i64)l_step[li]);
			gpos = std::min<i64>(gpos, std::max<i64>((i64)l_len[li] - 1, 0));
		}
	}
	if (pe->second.put < 0) {
		// (Not put yet (it waits for room the game had): with pred_sv_place the game's item goes in at its place, as a
		// read would have put it; else none till a read.)
		i64 key = pe->second.key, item = pe->second.item, stack = pe->second.stack;
		_pred.erase(pe);
		bool placed = pred_sv_place && guid > 0 && gpos >= 0 && !_uid_line.count(guid);
		if (placed) {
			put_item(key, guid, item, stack, gpos);
		}
		_pred_ev(uid, PE_LATE, tick, -1, placed ? 1 : 0);
		return;
	}
	if (!_uid_line.count(uid)) {
		return;
	}
	if (guid > 0) {
		if (_uid_line.count(guid)) {
			take_item(uid, true);
			_pred.erase(uid);
			_pred_ev(uid, PE_GONE, tick, PG_DOUBLE, 0);
		} else {
			// (pred_sv_place: the game's place wins; the event's b signed, the game's place minus ours.)
			i64 ds = gpos - _pred_pos(uid);
			i64 d = std::llabs(ds);
			i64 key = pe->second.key, item = pe->second.item, stack = pe->second.stack;
			_pred_swap(uid, guid);
			if (pred_sv_place && d > PRED_TOL && gpos >= 0) {
				put_item(key, guid, item, stack, gpos);
			}
			_pred_ev(uid, d <= PRED_TOL ? PE_SAME : PE_MOVED, tick, guid, pred_sv_place ? ds : d);
		}
		return;
	}
	if (pred_sv_place && gpos == PRED_SV_NONE) {
		// (The bridge saw nothing put for it: a wrong prediction, gone at once.)
		take_item(uid, true);
		_pred.erase(uid);
		_pred_ev(uid, PE_GONE, tick, PG_ABSENT, 0);
		return;
	}
	pe->second.flags |= 2;
	if (pe->second.flags & 1) {
		take_item(uid, true);
		_pred.erase(uid);
		_pred_ev(uid, PE_GONE, tick, PG_ABSENT, 0);
	}
}

i64 BeltSimNative::_pred_pos(i64 uid) {
	auto ul = _uid_line.find(uid);
	if (ul == _uid_line.end() || ul->second < 0) {
		return -1;
	}
	Line *L = _line(ul->second);
	if (L == nullptr) {
		return -1;
	}
	_materialize(L, tick);
	i64 x = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			x += L->gap[j];
		}
		if (L->uid[j] == uid) {
			return x - (i64)L->base[(size_t)_lane_at(L, x)];
		}
	}
	return -1;
}

// ---------------------------------------------------------------- (--belt-verify-mach) machine chains' takes, belt-predict P5
// belt_sim.gd's pred_take_at / pred_take_cancel / pred_untake_at and their queue kinds 10 and 11: see there.

void BeltSimNative::pred_take_at(i64 at_tick, i64 key, i64 tag, i64 item) {
	_enqueue(at_tick, 10, key, tag, item, 0, nullptr);
}

void BeltSimNative::pred_take_cancel(i64 tag) {
	_pred_cancel.insert(tag);
}

void BeltSimNative::pred_untake_at(i64 at_tick, i64 tag, i64 guid) {
	_enqueue(at_tick, 11, tag, guid, 0, 0, nullptr);
}

// (belt-all) A predicted take's check named the item it took: it goes again, confirmed (gone_why 1), so a drawing that
// keeps unconfirmed takes (--belt-verify-keep) lets it go now. Nothing when it is on the belts (put back).
void BeltSimNative::pred_take_sure(i64 uid) {
	if (!emit_changes || uid <= 0 || _uid_line.count(uid)) {
		return;
	}
	out_gone.push_back(uid);
	out_gone_tick.push_back(tick);
	out_gone_at.push_back((int32_t)out_uid.size());
	out_gone_why.push_back(1);
}

void BeltSimNative::_pred_take(i64 at, i64 key, i64 tag, i64 item) {
	if (_pred_cancel.count(tag)) {
		_pred_cancel.erase(tag);
		_pred_ev(tag, PE_TAKE_NONE, tick, TN_CANCEL, 0);
		return;
	}
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_alive[i] == 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
		_pred_ev(tag, PE_TAKE_NONE, tick, TN_NO_LANE, 0);
		return;
	}
	if (l_read[i] >= at) {
		_pred_ev(tag, PE_TAKE_NONE, tick, TN_READ, 0);
		return;
	}
	Line *L = _line(l_line[i]);
	_materialize(L, tick);
	i64 lo = (i64)l_base[i];
	i64 hi = lo + (i64)l_len[i];
	std::vector<i64> js;
	std::vector<i64> xs;
	i64 x = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			x += L->gap[j];
		}
		if (x < lo) {
			continue;
		}
		if (x >= hi) {
			break;
		}
		if (L->uid[j] >= DROP_OWN_UID0 || (item > 0 && (i64)L->itm[j] != item)) {
			continue;
		}
		js.push_back((i64)j);
		xs.push_back(x);
	}
	if (js.empty()) {
		_pred_ev(tag, PE_TAKE_NONE, tick, TN_EMPTY, 0);
		return;
	}
	size_t m = 0;
	if (take_rule_old) {
		if ((i64)js.size() >= TAKE_DEEP) {
			bool packed = true;
			for (i64 k = 1; k < TAKE_DEEP; k++) {
				if (xs[(size_t)k] - xs[(size_t)(k - 1)] > PRED_GAP + TAKE_SLACK) {
					packed = false;
					break;
				}
			}
			if (packed) {
				m = (size_t)(TAKE_DEEP - 1);
			}
		}
	} else {
		// (The hindmost the tick before: belt_sim.gd's _pred_take.)
		m = js.size() - 1;
		if (xs[m] >= hi - (i64)l_step[i]) {
			if (L->mode == 1) {
				if (m == 0) {
					_pred_ev(tag, PE_TAKE_NONE, tick, TN_EMPTY, 0);
					return;
				}
				m -= 1;
			} else if (!(L->mode == 0 && L->due < 0)) {
				_pred_ev(tag, PE_TAKE_NONE, tick, TN_UNSURE, 0);
				return;
			}
		}
	}
	size_t j = (size_t)js[m];
	i64 uid = L->uid[j];
	i64 itm = (i64)L->itm[j];
	i64 stk = (i64)L->stk[j];
	i64 pos = xs[m] - lo;
	i64 nb = 0;
	i64 nbp = 0;
	if (j > 0) {
		nb = L->uid[j - 1];
		nbp = xs[m] - (i64)L->gap[j] - lo;
	} else if (j + 1 < L->uid.size()) {
		nb = L->uid[j + 1];
		nbp = xs[m] + (i64)L->gap[j + 1] - lo;
	}
	// (belt-all) Unconfirmed till its check names the item (pred_take_sure): gone_why 0, so --belt-verify-keep draws it on
	// and a put back within the keep ticks is seen as nothing moving.
	_take_one(uid, tick, 0);
	_pred_took[tag] = { uid, itm, stk, key, pos, nb, nbp, tick };
	_pred_ev(tag, PE_TAKEN, tick, uid, pos | (stk << 16) | (itm << 20));
}

void BeltSimNative::_pred_untake(i64 tag, i64 guid) {
	auto tk = _pred_took.find(tag);
	if (tk == _pred_took.end()) {
		_pred_ev(tag, PE_UNTAKE, tick, -1, UT_NONE);
		return;
	}
	std::array<i64, 8> t = tk->second;
	_pred_took.erase(tk);
	i64 uid = t[0];
	if (_uid_line.count(uid)) {
		if (guid > 0 && guid != uid && _uid_line.count(guid)) {
			_take_one(guid, tick);
		}
		_pred_ev(tag, PE_UNTAKE, tick, -1, UT_NONE);
		return;
	}
	i64 key = t[3];
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_alive[i] == 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
		if (guid > 0 && _uid_line.count(guid)) {
			_take_one(guid, tick);
		}
		_pred_ev(tag, PE_UNTAKE, tick, -1, UT_NONE);
		return;
	}
	Line *L = _line(l_line[i]);
	_materialize(L, tick);
	i64 lo = (i64)l_base[i];
	i64 p = t[4] - std::max<i64>(0, tick - t[7]) * (i64)l_step[i];
	i64 nb = t[5];
	if (nb > 0) {
		auto nl = _uid_line.find(nb);
		if (nl != _uid_line.end() && nl->second == L->id) {
			i64 jn = L->find_uid(nb);
			if (jn >= 0) {
				i64 xn = L->f;
				for (i64 k = 1; k <= jn; k++) {
					xn += L->gap[(size_t)k];
				}
				p = xn - lo + t[4] - t[6];
			}
		}
	}
	p = std::min<i64>(std::max<i64>(p, 0), std::max<i64>((i64)l_len[i] - 1, 0));
	i64 lp = lo + p;
	if (guid > 0 && guid != uid) {
		auto gl = _uid_line.find(guid);
		if (gl != _uid_line.end() && gl->second == L->id) {
			i64 jg = L->find_uid(guid);
			if (jg >= 0 && (i64)L->itm[(size_t)jg] == t[1]) {
				i64 xg = L->f;
				for (i64 k = 1; k <= jg; k++) {
					xg += L->gap[(size_t)k];
				}
				if (std::llabs(xg - lp) <= PRED_GAP + TAKE_SLACK) {
					_pred_swap(guid, uid);
					_pred_ev(tag, PE_UNTAKE, tick, uid, UT_IN_PLACE);
					return;
				}
			}
		}
	}
	i64 x = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			x += L->gap[j];
		}
		if (x <= lp) {
			if (lp - x < PRED_GAP) {
				lp = x + PRED_GAP;
			}
		} else {
			break;
		}
	}
	lp = std::min<i64>(lp, lo + std::max<i64>((i64)l_len[i] - 1, 0));
	put_item(key, uid, t[1], t[2], lp - lo);
	if (guid > 0 && guid != uid && _uid_line.count(guid)) {
		_take_one(guid, tick);
		_pred_ev(tag, PE_UNTAKE, tick, uid, UT_MOVED);
	} else {
		_pred_ev(tag, PE_UNTAKE, tick, uid, UT_BACK);
	}
}

void BeltSimNative::_sweep_hand_dedup() {
	if (_hand_dedup_sweep < 0) {
		_hand_dedup_sweep = tick;
		return;
	}
	if (tick - _hand_dedup_sweep < HAND_DEDUP_TTL) {
		return;
	}
	_hand_dedup_sweep = tick;
	for (auto it = _put_seen.begin(); it != _put_seen.end();) {
		if (tick - it->second > HAND_DEDUP_TTL) {
			it = _put_seen.erase(it);
		} else {
			++it;
		}
	}
	for (auto it = _take_seen.begin(); it != _take_seen.end();) {
		if (tick - it->second.tick > HAND_DEDUP_TTL) {
			it = _take_seen.erase(it);
		} else {
			++it;
		}
	}
}

void BeltSimNative::_apply_take(i64 at, i64 unit, i64 item, i64 n, i64 hx, i64 hy, i64 ins, i64 unc, int src) {
	if (hand_dedup && ins != 0) {
		auto it = _take_seen.find(ins);
		if (it != _take_seen.end() && std::llabs(at - it->second.tick) <= 1 && (src == 0 || it->second.src == 0)) {
			return;
		}
	}
	i64 got = take_first ? _take_rescued(at, unit, item, n, hx, hy, ins, unc) : 0;
	if (got < std::max<i64>(n, 1) && take_line && !_qload.empty()) {
		got += _take_known(at, unit, item, std::max<i64>(n, 1) - got, hx, hy, ins, unc);
	}
	if (got < std::max<i64>(n, 1)) {
		i64 nc = _take_cands(at, unit, item, hx, hy, false, unc);
		if (nc < 0) {
			if (got == 0) {
				_hand_out(0, at, ins, l_key[_tc_lane], 0, HAND_READ);
			}
		} else if (nc == 0) {
			if (got == 0) {
				_hand_out(0, at, ins, _tc_lane >= 0 ? l_key[_tc_lane] : 0, 0, HAND_NONE);
			}
		} else {
			for (i64 k = 0; k < nc; k++) {
				if (got >= std::max<i64>(n, 1)) {
					break;
				}
				_take_one(_tc[k].uid, at);
				_hand_out(_tc[k].uid, at, ins, l_key[_tc[k].lane], _tc[k].pos, HAND_TAKEN);
				got += std::max<i64>(_tc[k].stk, 1);
			}
		}
	}
	if (hand_dedup && ins != 0 && got > 0) {
		_take_seen[ins] = TakeSeen{ at, src };
		_sweep_hand_dedup();
	}
}

// (take_line) belt_sim.gd's _take_known: the take by what the game says: of the belt's lanes' items that the
// first read queued for the take's tick or up to TAKE_EVIDENCE ticks on hasn't, the nearest the hand.
i64 BeltSimNative::_take_known(i64 at, i64 unit, i64 item, i64 n, i64 hx, i64 hy, i64 ins, i64 unc) {
	struct KnownRead {
		std::unordered_set<i64> has;
		i64 read_tick = 0;
	};
	std::unordered_map<int, KnownRead> known;  // lane index -> the read's items and tick
	for (i64 ln = 1; ln < 9; ln++) {
		auto ql = _qload.find(unit * 8 + ln);
		if (ql == _qload.end()) {
			continue;
		}
		for (auto &e : ql->second) {
			if (e.first < at || e.first > at + TAKE_EVIDENCE) {
				continue;
			}
			int i = _lane_index(unit * 8 + ln);
			if (i >= 0) {
				KnownRead kr;
				kr.read_tick = e.first;
				for (size_t k = 0; k + 3 < e.second.size(); k += 4) {
					kr.has.insert(e.second[k]);
				}
				known[i] = std::move(kr);
			}
			break;
		}
	}
	if (known.empty()) {
		return 0;
	}
	i64 nc = _take_cands(at, unit, item, hx, hy, true, unc);
	std::vector<TakeCand> take;
	for (i64 k = 0; k < nc; k++) {
		auto kn = known.find(_tc[k].lane);
		if (kn != known.end() && !kn->second.has.count(_tc[k].uid)) {
			if (take_sync) {
				i64 rt_k = kn->second.read_tick;
				if (_tc[k].raw_pos - (i64)l_step[_tc[k].lane] * (rt_k - tick) < 0) {
					continue;
				}
			}
			take.push_back(_tc[k]);
		}
	}
	i64 got = 0;
	for (const TakeCand &c : take) {
		if (got >= n) {
			break;
		}
		_take_one(c.uid, at);
		_hand_out(c.uid, at, ins, l_key[c.lane], c.pos, HAND_TAKEN);
		n_take_known += 1;
		got += std::max<i64>(c.stk, 1);
	}
	return got;
}

PackedInt64Array BeltSimNative::peek_take(i64 at_tick, i64 unit, i64 item, i64 n, i64 hx, i64 hy, i64 unc) {
	PackedInt64Array out;
	i64 nc = _take_cands(at_tick, unit, item, hx, hy, false, unc);
	i64 got = 0;
	for (i64 k = 0; k < std::max<i64>(nc, 0); k++) {
		if (got >= std::max<i64>(n, 1)) {
			break;
		}
		out.append(_tc[k].uid);
		got += std::max<i64>(_tc[k].stk, 1);
	}
	return out;
}

i64 BeltSimNative::_take_cands(i64 at, i64 unit, i64 item, i64 hx, i64 hy, bool ignore_read, i64 unc) {
	_relink();
	_tc.clear();
	_tc_lane = -1;
	std::vector<int> lanes;
	int first_read = -1;
	for (int ln = 1; ln <= 8; ln++) {
		int i = _lane_index(unit * 8 + ln);
		if (i < 0 || l_alive[i] == 0 || l_kind[i] == UG_HIDDEN || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
			continue;
		}
		if (l_read[i] >= at && !ignore_read) {
			if (!take_sync) {
				_tc_lane = i;
				return -1;
			}
			if (first_read < 0) {
				first_read = i;
			}
			continue;
		}
		lanes.push_back(i);
	}
	if (lanes.empty()) {
		if (first_read >= 0) {
			_tc_lane = first_read;
			return -1;
		}
		return 0;
	}
	_tc_lane = lanes[0];
	i64 dt = tick - at;
	i64 lead = take_sync ? TAKE_LEAD_SYNC : TAKE_LEAD;
	i64 reach = take_sync ? (TAKE_REACH_SYNC + std::min<i64>(std::max<i64>(unc, 0), 4) * 128) : TAKE_REACH;
	if (verify_hand && unc > 4) {
		i64 unc_cap = std::min<i64>(unc, (i64)12);
		lead = std::max<i64>(lead, unc_cap);
		reach = (take_sync ? TAKE_REACH_SYNC : TAKE_REACH) + unc_cap * 128;
	}
	double reach2 = (double)reach * (double)reach;
	for (int i : lanes) {
		_project(i, (double)hx, (double)hy);
		double ph = _pj_pos;
		double dl2 = _pj_d2;
		if (dl2 <= reach2) {
			double moved = (double)(dt * (i64)l_step[i]);
			Line *L = _line(l_line[i]);
			_materialize(L, tick);
			i64 lo = l_base[i];
			i64 hi = lo + l_len[i];
			// (take_edge) And the items the line ran on over the belt's front edge since the take's tick (with
			// TAKE_LEAD ticks' slack): on it then.
			i64 back = take_edge ? (i64)l_step[i] * (std::max<i64>(dt, 0) + lead) : 0;
			i64 pos = L->f;
			for (size_t j = 0; j < L->uid.size(); j++) {
				if (j > 0) {
					pos += L->gap[j];
				}
				if (pos < lo - back) {
					continue;
				}
				if (pos >= hi) {
					break;
				}
				if (item > 0 && L->itm[j] != item) {
					continue;
				}
				double p = (double)(pos - lo);
				double da = std::abs(p - ph);
				if (dt != 0) {
					da = std::min(da, std::abs(p - (ph - moved)));
				}
				double d2 = dl2 + da * da;
				if (d2 > reach2) {
					continue;
				}
				size_t k = _tc.size();
				while (k > 0 && (_tc[k - 1].d2 > d2 || (_tc[k - 1].d2 == d2 && _tc[k - 1].uid > L->uid[j]))) {
					k--;
				}
				_tc.insert(_tc.begin() + k, TakeCand{ d2, L->uid[j], L->stk[j], i, std::max<i64>(pos - lo, 0), pos - lo, -1 });
			}
		}
		if (take_sync && take_edge) {
			for (int f : l_feeders[i]) {
				if (f < 0 || l_alive[f] == 0 || l_kind[f] == UG_HIDDEN || l_line[f] < 0 || _line(l_line[f]) == nullptr) {
					continue;
				}
				if (l_read[f] >= at && !ignore_read) {
					continue;
				}
				if (std::find(lanes.begin(), lanes.end(), f) != lanes.end()) {
					continue;
				}
				_project(f, (double)hx, (double)hy);
				double fph = _pj_pos;
				double fdl2 = _pj_d2;
				if (fdl2 > reach2) {
					continue;
				}
				double fmoved = (double)(dt * (i64)l_step[f]);
				Line *FL = _line(l_line[f]);
				_materialize(FL, tick);
				i64 flo = l_base[f];
				i64 fhi = flo + std::min<i64>((i64)l_len[f], (i64)l_step[f] * (std::max<i64>(-dt, 0) + lead));
				i64 fpos = FL->f;
				for (size_t j = 0; j < FL->uid.size(); j++) {
					if (j > 0) {
						fpos += FL->gap[j];
					}
					if (fpos < flo) {
						continue;
					}
					if (fpos >= fhi) {
						break;
					}
					if (item > 0 && FL->itm[j] != item) {
						continue;
					}
					bool dup = false;
					for (const TakeCand &tc : _tc) {
						if (tc.uid == FL->uid[j]) {
							dup = true;
							break;
						}
					}
					if (dup) {
						continue;
					}
					double fp = (double)(fpos - flo);
					double fda = std::abs(fp - fph);
					if (dt != 0) {
						fda = std::min(fda, std::abs(fp - (fph - fmoved)));
					}
					double fd2 = fdl2 + fda * fda;
					if (fd2 > reach2) {
						continue;
					}
					size_t k = _tc.size();
					while (k > 0 && (_tc[k - 1].d2 > fd2 || (_tc[k - 1].d2 == fd2 && _tc[k - 1].uid > FL->uid[j]))) {
						k--;
					}
					_tc.insert(_tc.begin() + k, TakeCand{ fd2, FL->uid[j], FL->stk[j], f, std::max<i64>(fpos - flo, 0), fpos - flo, -1 });
				}
			}
		}
	}
	return (i64)_tc.size();
}

void BeltSimNative::_apply_put(i64 at, i64 key, i64 uid, i64 item, i64 stack, i64 pos, i64 ins) {
	if (_uid_line.count(uid)) {
		if (hand_dedup) {
			_put_seen[uid] = at;
			_sweep_hand_dedup();
		}
		_hand_out(uid, at, ins, key, pos, HAND_HAD);
		return;
	}
	if (hand_dedup) {
		auto it = _put_seen.find(uid);
		if (it != _put_seen.end() && tick - it->second <= HAND_DEDUP_TTL) {
			_hand_out(uid, at, ins, key, pos, HAND_HAD);
			return;
		}
	}
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_alive[i] == 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
		_hand_out(uid, at, ins, key, pos, HAND_NO_LANE);
		return;
	}
	i64 p = pos - std::max<i64>(0, tick - at) * (i64)l_step[i];
	p = std::min<i64>(std::max<i64>(p, 0), std::max<i64>((i64)l_len[i] - 1, 0));
	if (walk_fix && gap_walk && ins != 0 && tick > at) {
		Line *L = _lneg(l_line[i]);
		if (L != nullptr) {
			_materialize(L, tick);
			i64 lo = (i64)l_base[i];
			i64 lp = lo + p;
			i64 x = L->f;
			for (size_t j = 0; j < L->uid.size(); j++) {
				if (j > 0) {
					x += L->gap[j];
				}
				if (x <= lp) {
					if (lp - x < GAP && L->uid[j] != uid) {
						lp = x + GAP;
					}
				} else {
					break;
				}
			}
			i64 p_hi = std::max<i64>(p, std::min<i64>(pos, std::max<i64>((i64)l_len[i] - 1, 0)));
			p = std::min<i64>(std::max<i64>(lp - lo, p), p_hi);
		}
	}
	put_item(key, uid, item, stack, p);
	if (hand_dedup) {
		_put_seen[uid] = at;
		_sweep_hand_dedup();
	}
	if (drop_hold && !gap_walk && ins == 0 && uid < DROP_OWN_UID0) {
		_hold_drop(uid);
	}
	_hand_out(uid, at, ins, key, p, HAND_PUT);
}

// (drop_hold) belt_sim.gd's _hold_drop: item uid, just put by hand, held if under GAP behind the item ahead on its
// line, and the item behind it held if under GAP behind it.
void BeltSimNative::_hold_drop(i64 uid) {
	auto it = _uid_line.find(uid);
	if (it == _uid_line.end()) {
		return;
	}
	Line *L = _line(it->second);
	if (L == nullptr) {
		return;
	}
	_drop_held[uid] = tick;
	if (_drop_hold_on(L, tick)) {
		_touched(L);
	}
}

// (drop_hold) belt_sim.gd's _drop_hold_on: whether line A holds an item a hand's put held that is still under GAP
// behind the item ahead; the others (not under, gone, or held DROP_HOLD_MAX ticks) are let go.
bool BeltSimNative::_drop_hold_on(Line *A, i64 t) {
	bool under = false;
	std::vector<std::pair<i64, i64>> add;
	for (auto it = _drop_held.begin(); it != _drop_held.end();) {
		auto ul = _uid_line.find(it->first);
		if (ul == _uid_line.end() || t - it->second > DROP_HOLD_MAX) {
			if (ul != _uid_line.end()) {
				Line *X = _line(ul->second);
				if (X != nullptr) {
					X->holds_erase(it->first);
				}
			}
			it = _drop_held.erase(it);
			continue;
		}
		if (ul->second != A->id) {
			++it;
			continue;
		}
		i64 j = A->find_uid(it->first);
		if (j < 0) {
			++it;
			continue;
		}
		// (Never against one of belt_items.gd's stand-ins, in front or behind: the game has nothing there.)
		if (j > 0 && A->gap[j] < GAP && A->uid[j - 1] < DROP_OWN_UID0) {
			A->holds_add(it->first);
			under = true;
		} else {
			A->holds_erase(it->first);
		}
		if (j + 1 < (i64)A->uid.size() && A->gap[j + 1] < GAP && A->uid[j + 1] < DROP_OWN_UID0) {
			i64 b = A->uid[j + 1];
			A->holds_add(b);
			if (_drop_held.find(b) == _drop_held.end()) {
				add.push_back({ b, it->second });
			}
			under = true;
		}
		++it;
	}
	for (auto &e : add) {
		_drop_held.emplace(e.first, e.second);
	}
	return under;
}

void BeltSimNative::_project(int i, double hx, double hy) {
	double half = (double)l_len[i] * 0.5;
	_pj_pos = 0.0;
	_pj_d2 = std::numeric_limits<double>::infinity();
	_pj_qx = 0.0;
	_pj_qy = 0.0;
	for (int s = 0; s < 2; s++) {
		double ax = (double)(s == 0 ? l_x0[i] : l_xm[i]);
		double ay = (double)(s == 0 ? l_y0[i] : l_ym[i]);
		double bx = (double)(s == 0 ? l_xm[i] : l_x1[i]);
		double by = (double)(s == 0 ? l_ym[i] : l_y1[i]);
		double dx = bx - ax;
		double dy = by - ay;
		double ll = dx * dx + dy * dy;
		double t = 0.0;
		if (ll > 0.0) {
			t = std::min(std::max(((hx - ax) * dx + (hy - ay) * dy) / ll, 0.0), 1.0);
		}
		double qx = ax + dx * t - hx;
		double qy = ay + dy * t - hy;
		double d2 = qx * qx + qy * qy;
		if (d2 < _pj_d2) {
			_pj_pos = half * ((double)s + t);
			_pj_d2 = d2;
			_pj_qx = ax + dx * t;
			_pj_qy = ay + dy * t;
		}
	}
}

void BeltSimNative::_take_one(i64 uid, i64 at, int why) {
	auto it = _uid_line.find(uid);
	if (it == _uid_line.end() || it->second < 0) {
		return;
	}
	Line *L = _line(it->second);
	if (L == nullptr) {
		return;
	}
	_materialize(L, tick);
	i64 j = L->find_uid(uid);
	if (j >= 0) {
		_remove_at(L, (int)j);
	}
	_uid_line.erase(uid);
	L->holds_erase(uid);
	_forget_seen(uid);
	if (verify_hand && !_hsw_prov.empty()) {
		_hsw_prov.erase(uid);
	}
	if (emit_changes) {
		out_gone.push_back(uid);
		out_gone_tick.push_back(at);
		out_gone_at.push_back((int32_t)out_uid.size());
		out_gone_why.push_back(why);
	}
	_touched(L);
}

// (take_first) belt_sim.gd's _take_left: a queued take being applied, how many it has left (0: a read that
// came first made it); it leaves the list. `n` when it isn't listed.
i64 BeltSimNative::_take_left(i64 unit, i64 seq, i64 n) {
	auto it = _takes.find(unit);
	if (it == _takes.end()) {
		return n;
	}
	std::vector<PendingTake> &list = it->second;
	for (size_t k = 0; k < list.size(); k++) {
		if (list[k].seq == seq) {
			i64 left = list[k].left;
			list.erase(list.begin() + k);
			if (list.empty()) {
				_takes.erase(it);
			}
			return left;
		}
	}
	return n;
}

// (take_first) belt_sim.gd's _takes_first: before a read of lane i, the takes queued for its belt up to
// TAKE_LEAD ticks on take, as each would choose, those of the lane's items the read hasn't.
void BeltSimNative::_takes_first(int i, const std::vector<i64> &items) {
	i64 unit = _unit(l_key[i]);
	auto it = _takes.find(unit);
	if (it == _takes.end()) {
		return;
	}
	i64 lead = take_sync ? TAKE_LEAD_SYNC : TAKE_LEAD;
	std::unordered_set<i64> loaded;
	for (size_t k = 0; k + 3 < items.size(); k += 4) {
		loaded.insert(items[k]);
	}
	std::vector<PendingTake> &list = it->second;
	for (size_t e = 0; e < list.size(); e++) {
		i64 left = list[e].left;
		i64 at = list[e].at;
		i64 e_lead = std::max<i64>(lead, verify_hand && list[e].unc > 4 ? std::min<i64>(list[e].unc, (i64)12) : 0);
		if (left <= 0 || at > tick + e_lead) {
			continue;
		}
		if (hand_dedup && list[e].ins != 0) {
			auto tit = _take_seen.find(list[e].ins);
			if (tit != _take_seen.end() && std::llabs(at - tit->second.tick) <= 1 && (list[e].src == 0 || tit->second.src == 0)) {
				continue;
			}
		}
		i64 nc = _take_cands(at, unit, list[e].item, list[e].hx, list[e].hy, true, list[e].unc);
		i64 got = 0;
		for (i64 k = 0; k < nc; k++) {
			if (got >= std::max<i64>(left, 1)) {
				break;
			}
			if (_tc[k].lane != i || loaded.count(_tc[k].uid)) {
				continue;
			}
			_take_one(_tc[k].uid, at);
			_hand_out(_tc[k].uid, at, list[e].ins, l_key[i], _tc[k].pos, HAND_TAKEN);
			n_take_read += 1;
			got += std::max<i64>(_tc[k].stk, 1);
		}
		if (got > 0) {
			list[e].left = std::max<i64>(left, 1) - got;
			if (hand_dedup && list[e].ins != 0 && list[e].left <= 0) {
				_take_seen[list[e].ins] = TakeSeen{ at, list[e].src };
				_sweep_hand_dedup();
			}
		}
	}
}

void BeltSimNative::_prune_rescued(int i, const std::vector<i64> &items) {
	auto rit = _rescued.find(i);
	if (rit == _rescued.end()) {
		return;
	}
	std::unordered_set<i64> seen_now;
	for (size_t k = 0; k + 3 < items.size(); k += 4) {
		seen_now.insert(items[k]);
	}
	i64 min_rt = tick - RESCUE_WINDOW;
	std::vector<Rescued> kept;
	for (const Rescued &r : rit->second) {
		if (r.tick < min_rt) {
			continue;
		}
		if (seen_now.empty()) {
			kept.push_back(r);
			continue;
		}
		bool any_drop = false;
		for (i64 u : r.uid) {
			if (seen_now.count(u)) {
				any_drop = true;
				break;
			}
		}
		if (!any_drop) {
			kept.push_back(r);
			continue;
		}
		Rescued nr;
		nr.tick = r.tick;
		for (size_t k = 0; k < r.uid.size(); k++) {
			if (seen_now.count(r.uid[k])) {
				continue;
			}
			nr.uid.push_back(r.uid[k]);
			nr.itm.push_back(r.itm[k]);
			nr.stk.push_back(r.stk[k]);
			nr.pos.push_back(r.pos[k]);
			nr.fl.push_back(r.fl[k]);
		}
		if (!nr.uid.empty()) {
			kept.push_back(std::move(nr));
		}
	}
	if (kept.empty()) {
		_rescued.erase(rit);
	} else {
		rit->second.swap(kept);
	}
}

// (take_first) belt_sim.gd's _note_rescued: what lane i's read just moved out of it (_rescue).
void BeltSimNative::_note_rescued(int i, Line *L, const std::vector<i64> &P, const std::vector<i64> &before, i64 lo, i64 hi,
		const std::vector<int> &denied, const std::vector<uint8_t> &gone_between, const std::vector<i64> &items) {
	Rescued r;
	r.tick = tick;
	std::vector<uint8_t> dn(P.size(), 0);
	for (int j : denied) {
		dn[j] = 1;
	}
	for (size_t j = 0; j < P.size(); j++) {
		if (take_sync) {
			if (!(before[j] < hi && (before[j] >= lo || (lo == 0 && before[j] < 0)))) {
				continue;
			}
			if (!dn[j] && (P[j] == before[j] || (!gone_between.empty() && gone_between[j]))) {
				continue;
			}
		} else if (P[j] == before[j] && !dn[j]) {
			continue;
		}
		r.uid.push_back(L->uid[j]);
		r.itm.push_back(L->itm[j]);
		r.stk.push_back(L->stk[j]);
		r.pos.push_back(before[j] - lo);
		r.fl.push_back(dn[j]);
	}
	if (!take_sync) {
		if (r.uid.empty()) {
			_rescued.erase(i);
		} else {
			_rescued[i] = { std::move(r) };
		}
		return;
	}
	std::vector<i64> strip;
	strip.reserve(r.uid.size() * 4 + items.size());
	for (i64 u : r.uid) {
		strip.push_back(u);
		strip.push_back(0);
		strip.push_back(0);
		strip.push_back(0);
	}
	for (size_t k = 0; k + 3 < items.size(); k += 4) {
		strip.push_back(items[k]);
		strip.push_back(0);
		strip.push_back(0);
		strip.push_back(0);
	}
	_prune_rescued(i, strip);
	if (!r.uid.empty()) {
		_rescued[i].push_back(std::move(r));
	}
}

// (take_first) belt_sim.gd's _take_rescued: a take whose belt was read as of its tick or later before it came
// takes the items those reads moved out of their lanes that its hand was near, nearest first.
i64 BeltSimNative::_take_rescued(i64 at, i64 unit, i64 item, i64 n, i64 hx, i64 hy, i64 ins, i64 unc) {
	if (_rescued.empty()) {
		return 0;
	}
	_relink();
	i64 lead = take_sync ? TAKE_LEAD_SYNC : TAKE_LEAD;
	i64 reach = take_sync ? (TAKE_REACH_SYNC + std::min<i64>(std::max<i64>(unc, 0), 4) * 128) : TAKE_REACH;
	if (verify_hand && unc > 4) {
		i64 unc_cap = std::min<i64>(unc, (i64)12);
		lead = std::max<i64>(lead, unc_cap);
		reach = (take_sync ? TAKE_REACH_SYNC : TAKE_REACH) + unc_cap * 128;
	}
	double reach2 = (double)reach * (double)reach;
	std::vector<TakeCand> cands;
	for (int ln = 1; ln <= 8; ln++) {
		int i = _lane_index(unit * 8 + ln);
		if (i < 0) {
			continue;
		}
		// (take_edge) And what a read of the lane ahead (another belt's) moved back out of it that was on this belt
		// at the take's tick (belt_sim.gd's): its places there less that lane's length are this lane's.
		int srcs[2] = { i, -1 };
		if (take_edge && l_next[i] >= 0 && _unit(l_key[l_next[i]]) != unit) {
			srcs[1] = l_next[i];
		}
		for (int src : srcs) {
			if (src < 0) {
				continue;
			}
			auto rit = _rescued.find(src);
			if (rit == _rescued.end()) {
				continue;
			}
			const std::vector<Rescued> &recs = rit->second;
			for (size_t ri_idx = recs.size(); ri_idx > 0; ri_idx--) {
				const Rescued &r = recs[ri_idx - 1];
				i64 rt = r.tick;
				if (rt < at - lead || rt > at + RESCUE_WINDOW) {
					continue;
				}
				_project(i, (double)hx, (double)hy);
				double ph = _pj_pos;
				double dl2 = _pj_d2;
				if (dl2 > reach2) {
					continue;
				}
				i64 off = src == i ? 0 : -(i64)l_len[src];
				i64 back = (i64)l_step[i] * (std::max<i64>(rt - at, 0) + lead);
				double moved = (double)((rt - at) * (i64)l_step[i]);
				for (size_t k = 0; k < r.uid.size(); k++) {
					if ((item > 0 && r.itm[k] != item) || !(_uid_line.count(r.uid[k]) || r.fl[k] == 1)) {
						continue;
					}
					bool dup = false;
					for (const TakeCand &tc : cands) {
						if (tc.uid == r.uid[k]) {
							dup = true;
							break;
						}
					}
					if (dup) {
						continue;  // (a denied item in two lanes' records)
					}
					i64 q = (i64)r.pos[k] + off;
					if (src != i && q < -back) {
						continue;
					}
					double p = (double)q;
					double da = std::abs(p - ph);
					if (rt != at) {
						da = std::min(da, std::abs(p - (ph - moved)));
					}
					double d2 = dl2 + da * da;
					if (d2 > reach2) {
						continue;
					}
					size_t x = cands.size();
					while (x > 0 && (cands[x - 1].d2 > d2 || (cands[x - 1].d2 == d2 && cands[x - 1].uid > r.uid[k]))) {
						x--;
					}
					cands.insert(cands.begin() + x, TakeCand{ d2, r.uid[k], r.stk[k], i, src == i ? (i64)r.pos[k] : std::max<i64>(q, 0), 0, src });
				}
			}
		}
	}
	i64 got = 0;
	for (const TakeCand &c : cands) {
		if (got >= std::max<i64>(n, 1)) {
			break;
		}
		if (_uid_line.count(c.uid)) {
			_take_one(c.uid, at);
		}
		// (rescue_seen: a denied item, gone at its read: the hand's now, once.)
		auto r2 = _rescued.find(c.src);
		if (r2 != _rescued.end()) {
			bool marked = false;
			for (Rescued &rec : r2->second) {
				for (size_t k = 0; k < rec.uid.size(); k++) {
					if (rec.uid[k] == c.uid) {
						if (rec.fl[k] == 1) {
							rec.fl[k] = 2;
						}
						marked = true;
						break;
					}
				}
				if (marked) {
					break;
				}
			}
		}
		_hand_out(c.uid, at, ins, l_key[c.lane], c.pos, HAND_TAKEN);
		n_take_rescued += 1;
		got += std::max<i64>(c.stk, 1);
	}
	return got;
}

void BeltSimNative::_hand_out(i64 uid, i64 at, i64 ins, i64 key, i64 pos, int why) {
	n_hand[why] += 1;
	if (!emit_changes) {
		return;
	}
	out_hand_uid.push_back(uid);
	out_hand_tick.push_back(at);
	out_hand_ins.push_back(ins);
	out_hand_key.push_back(key);
	out_hand_pos.push_back((int32_t)pos);
	out_hand_why.push_back(why);
}

// belt_sim.gd leads_on: whether items leaving lane `key` go on somewhere the simulation knows.
bool BeltSimNative::leads_on(i64 key) {
	_relink();
	int i = _lane_index(key);
	if (i < 0) {
		return false;
	}
	return l_next[i] >= 0 || l_side[i] >= 0 || l_kind[i] == SPLIT_IN;
}

i64 BeltSimNative::next_of(i64 key) {
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_next[i] < 0) {
		return 0;
	}
	return l_key[l_next[i]];
}

// belt_sim.gd's lane_fronts.
PackedInt32Array BeltSimNative::lane_fronts(const PackedInt64Array &keys, int speed_of) {
	_relink();
	int nk = (int)keys.size();
	PackedInt32Array out;
	out.resize(nk * 3);
	int32_t *o = out.ptrw();
	if (_lf_buckets.size() < _lines.size()) {
		_lf_buckets.resize(_lines.size());
	}
	_lf_lines.clear();
	for (int q = 0; q < nk; q++) {
		o[q * 3] = -1;
		o[q * 3 + 1] = 0;
		o[q * 3 + 2] = 0;
		int i = _lane_index(keys[q]);
		if (i < 0 || l_line[i] < 0) {
			continue;
		}
		int lid = l_line[i];
		if ((size_t)lid >= _lf_buckets.size()) {
			_lf_buckets.resize((size_t)lid + 1);
		}
		if (_lf_buckets[lid].empty()) {
			_lf_lines.push_back(lid);
		}
		_lf_buckets[lid].push_back(q);
		_lf_buckets[lid].push_back(i);
	}
	for (int lid : _lf_lines) {
		Line *L = _lines[lid].get();
		std::vector<int> &want = _lf_buckets[lid];
		if (L == nullptr || L->uid.empty()) {
			want.clear();
			continue;
		}
		size_t nl = L->lanes.size();
		_lf_first.assign(nl, 0);
		_lf_fv.assign(nl, 0);
		_lf_cnt.assign(nl, 0);
		_lf_mv.assign(nl, 0);
		_lf_mvv.assign(nl, 0);
		_lf_fu.assign(nl, speed_of == 4 ? -1 : 0);
		i64 d = std::max<i64>(tick - L->ft, 0);
		i64 pos = L->f - (L->mode == 1 ? L->s * d : 0);
		size_t li = 0;
		size_t r = 0;
		int n = (int)L->uid.size();
		for (int j = 0; j < n; j++) {
			if (j > 0) {
				pos += L->gap[j];
				if (L->mode == 2 && j == L->ck) {
					pos -= L->s * d;
				}
			}
			while (li + 1 < nl && pos >= L->base[li + 1]) {
				li += 1;
			}
			_lf_cnt[li] += 1;
			if (_lf_cnt[li] == 1 || speed_of >= 1) {
				i64 v = 0;
				if (L->mode == 1) {
					v = L->s;
				} else if (L->mode == 2) {
					v = j >= L->ck ? L->s : 0;
				} else {
					while (r + 1 < L->rs.size() && L->rs[r + 1] <= j) {
						r += 1;
					}
					v = r < L->rv.size() ? std::max<i64>(L->rv[r], 0) : 0;
				}
				if (_lf_cnt[li] == 1) {
					_lf_first[li] = pos - L->base[li];
					_lf_fv[li] = v;
					if (speed_of == 2) {
						_lf_fu[li] = L->uid[j] & 0x7fffffff;
					} else if (speed_of == 3) {
						auto nm = _num.find(L->uid[j]);
						_lf_fu[li] = nm != _num.end() ? nm->second : -1;
					}
				}
				if (speed_of == 4) {
					// (belt_lattice.gd stack_sim) The lane's one stack size, 0 when its items' differ.
					i64 sk = std::clamp<i64>((i64)L->stk[(size_t)j], 1, 4);
					if (_lf_fu[li] < 0) {
						_lf_fu[li] = sk;
					} else if (_lf_fu[li] != sk) {
						_lf_fu[li] = 0;
					}
				}
				if (speed_of >= 1 && v > 0) {
					_lf_mv[li] += 1;
					_lf_mvv[li] = std::max<i64>(_lf_mvv[li], v);
				}
			}
		}
		for (size_t w = 0; w + 1 < want.size(); w += 2) {
			int q = want[w];
			int lane = want[w + 1];
			int32_t li2 = l_lpos[lane];
			if (li2 < 0 || (size_t)li2 >= nl || L->lanes[(size_t)li2] != lane) {
				continue;
			}
			if (_lf_cnt[(size_t)li2] == 0) {
				continue;
			}
			o[q * 3] = (int32_t)_lf_first[(size_t)li2];
			o[q * 3 + 1] = (int32_t)(speed_of == 0 ? _lf_fv[(size_t)li2] : (2 * _lf_mv[(size_t)li2] > _lf_cnt[(size_t)li2] ? _lf_mvv[(size_t)li2] : 0));
			o[q * 3 + 2] = (int32_t)(speed_of >= 2 ? _lf_fu[(size_t)li2] : _lf_cnt[(size_t)li2]);
		}
		want.clear();
	}
	return out;
}

void BeltSimNative::lane_fronts_batch(const PackedInt64Array &keys, bool want_nums, int creep_mode,
		PackedInt32Array &out_fronts, PackedInt32Array &out_nums, PackedInt32Array &out_lane_v) {
	_relink();
	int nk = (int)keys.size();
	out_fronts.resize(nk * 3);
	int32_t *of = out_fronts.ptrw();
	int32_t *on = nullptr;
	if (want_nums) {
		out_nums.resize(nk * 3);
		on = out_nums.ptrw();
	}
	int32_t *ov = nullptr;
	if (creep_mode > 0) {
		out_lane_v.resize(nk * 3);
		ov = out_lane_v.ptrw();
	}
	if (_lf_buckets.size() < _lines.size()) {
		_lf_buckets.resize(_lines.size());
	}
	_lf_lines.clear();
	for (int q = 0; q < nk; q++) {
		of[q * 3] = -1;
		of[q * 3 + 1] = 0;
		of[q * 3 + 2] = 0;
		if (on != nullptr) {
			on[q * 3] = -1;
			on[q * 3 + 1] = 0;
			on[q * 3 + 2] = 0;
		}
		if (ov != nullptr) {
			ov[q * 3] = -1;
			ov[q * 3 + 1] = 0;
			ov[q * 3 + 2] = 0;
		}
		int i = _lane_index(keys[q]);
		if (i < 0 || l_line[i] < 0) {
			continue;
		}
		int lid = l_line[i];
		if ((size_t)lid >= _lf_buckets.size()) {
			_lf_buckets.resize((size_t)lid + 1);
		}
		if (_lf_buckets[lid].empty()) {
			_lf_lines.push_back(lid);
		}
		_lf_buckets[lid].push_back(q);
		_lf_buckets[lid].push_back(i);
	}
	bool need_mv = want_nums || creep_mode > 0;
	for (int lid : _lf_lines) {
		Line *L = _lines[lid].get();
		std::vector<int> &want = _lf_buckets[lid];
		if (L == nullptr || L->uid.empty()) {
			want.clear();
			continue;
		}
		size_t nl = L->lanes.size();
		_lf_first.assign(nl, 0);
		_lf_fv.assign(nl, 0);
		_lf_cnt.assign(nl, 0);
		if (need_mv) {
			_lf_mv.assign(nl, 0);
			_lf_mvv.assign(nl, 0);
		}
		if (creep_mode == 2) {
			_lf_fu.assign(nl, 0);
		}
		if (want_nums) {
			_lf_num.assign(nl, -1);
		}
		i64 d = std::max<i64>(tick - L->ft, 0);
		i64 pos = L->f - (L->mode == 1 ? L->s * d : 0);
		size_t li = 0;
		size_t r = 0;
		int n = (int)L->uid.size();
		for (int j = 0; j < n; j++) {
			if (j > 0) {
				pos += L->gap[j];
				if (L->mode == 2 && j == L->ck) {
					pos -= L->s * d;
				}
			}
			while (li + 1 < nl && pos >= L->base[li + 1]) {
				li += 1;
			}
			_lf_cnt[li] += 1;
			if (_lf_cnt[li] == 1 || need_mv) {
				i64 v = 0;
				if (L->mode == 1) {
					v = L->s;
				} else if (L->mode == 2) {
					v = j >= L->ck ? L->s : 0;
				} else {
					while (r + 1 < L->rs.size() && L->rs[r + 1] <= j) {
						r += 1;
					}
					v = r < L->rv.size() ? std::max<i64>(L->rv[r], 0) : 0;
				}
				if (_lf_cnt[li] == 1) {
					_lf_first[li] = pos - L->base[li];
					_lf_fv[li] = v;
					if (creep_mode == 2) {
						_lf_fu[li] = L->uid[j] & 0x7fffffff;
					}
					if (want_nums) {
						auto nm = _num.find(L->uid[j]);
						_lf_num[li] = nm != _num.end() ? nm->second : -1;
					}
				}
				if (need_mv && v > 0) {
					_lf_mv[li] += 1;
					_lf_mvv[li] = std::max<i64>(_lf_mvv[li], v);
				}
			}
		}
		for (size_t w = 0; w + 1 < want.size(); w += 2) {
			int q = want[w];
			int lane = want[w + 1];
			int32_t li2 = l_lpos[lane];
			if (li2 < 0 || (size_t)li2 >= nl || L->lanes[(size_t)li2] != lane) {
				continue;
			}
			size_t idx = (size_t)li2;
			if (_lf_cnt[idx] == 0) {
				continue;
			}
			int32_t fpos = (int32_t)_lf_first[idx];
			of[q * 3] = fpos;
			of[q * 3 + 1] = (int32_t)_lf_fv[idx];
			of[q * 3 + 2] = (int32_t)_lf_cnt[idx];
			int32_t maj_v = need_mv ? (int32_t)(2 * _lf_mv[idx] > _lf_cnt[idx] ? _lf_mvv[idx] : 0) : 0;
			if (on != nullptr) {
				on[q * 3] = fpos;
				on[q * 3 + 1] = maj_v;
				on[q * 3 + 2] = (int32_t)_lf_num[idx];
			}
			if (ov != nullptr) {
				ov[q * 3] = fpos;
				ov[q * 3 + 1] = maj_v;
				ov[q * 3 + 2] = (int32_t)(creep_mode >= 2 ? _lf_fu[idx] : _lf_cnt[idx]);
			}
		}
		want.clear();
	}
}

// belt_sim.gd's lane_tails: each lane 1 when the line behind its entry is known for `need` and holds no item there.
PackedInt32Array BeltSimNative::lane_tails(const PackedInt64Array &keys, int need) {
	_relink();
	int nk = (int)keys.size();
	PackedInt32Array out;
	out.resize(nk);
	int32_t *o = out.ptrw();
	for (int q = 0; q < nk; q++) {
		o[q] = 0;
		int i = _lane_index(keys[q]);
		if (i < 0 || l_line[i] < 0) {
			continue;
		}
		const Line *L = _lines[l_line[i]].get();
		i64 at = (i64)l_base[i] + l_len[i];  // its entry, in L's positions
		i64 left = need;
		int hops = 0;
		while (L != nullptr && hops < 8) {
			i64 hi = std::min<i64>(at + left, L->total);
			if (_line_has_in(L, at, hi)) {
				break;
			}
			left -= std::max<i64>(hi - at, 0);
			if (left <= 0) {
				if (splitter_fix && at >= L->total - 512) {
					int b2 = L->lanes.back();
					const std::vector<int> &fs2 = l_feeders[b2];
					if (fs2.size() == 1 && l_sideins[b2].empty() && l_kind[fs2[0]] == SPLIT_OUT) {
						bool has_sp_in = false;
						std::vector<int> sp_ins;
						_split_inputs_of(fs2[0], sp_ins);
						for (int sp_in : sp_ins) {
							if (sp_in >= 0 && l_line[sp_in] >= 0 && _lines[l_line[sp_in]] != nullptr && !_lines[l_line[sp_in]]->uid.empty()) {
								has_sp_in = true;
								break;
							}
						}
						if (has_sp_in) {
							break;
						}
					}
				}
				o[q] = 1;
				break;
			}
			// On into the line behind its back lane: fed by one lane only, joined or not, nothing side-loading.
			int b = L->lanes.back();
			const std::vector<int> &fs = l_feeders[b];
			if (fs.size() != 1 || !l_sideins[b].empty() || l_line[fs[0]] < 0) {
				break;
			}
			if (splitter_fix && l_kind[fs[0]] == SPLIT_OUT) {
				break;
			}
			L = _lines[l_line[fs[0]]].get();
			at = l_base[fs[0]];
			hops += 1;
		}
	}
	return out;
}

// (lane_tails) Whether line L has an item now at a line position in [lo, hi).
bool BeltSimNative::_line_has_in(const Line *L, i64 lo, i64 hi) const {
	if (L->uid.empty() || hi <= lo) {
		return false;
	}
	i64 d = std::max<i64>(tick - L->ft, 0);
	i64 pos = L->f - (L->mode == 1 ? L->s * d : 0);
	int n = (int)L->uid.size();
	for (int j = 0; j < n; j++) {
		if (j > 0) {
			pos += L->gap[j];
			if (L->mode == 2 && j == L->ck) {
				pos -= L->s * d;
			}
		}
		if (pos >= hi) {
			return false;
		}
		if (pos >= lo) {
			return true;
		}
	}
	return false;
}

Array BeltSimNative::items_state() {
	_relink();
	std::vector<i64> u, k;
	std::vector<int32_t> p;
	for (auto &up : _lines) {
		Line *L = up.get();
		if (L == nullptr || L->uid.empty()) {
			continue;
		}
		int n = (int)L->uid.size();
		_materialize(L, tick);
		i64 pos = L->f;
		size_t li = 0;
		for (int i = 0; i < n; i++) {
			if (i > 0) {
				pos += L->gap[i];
			}
			while (li + 1 < L->lanes.size() && pos >= L->base[li + 1]) {
				li += 1;
			}
			u.push_back(L->uid[i]);
			k.push_back(l_key[L->lanes[li]]);
			p.push_back((int32_t)(pos - L->base[li]));
		}
	}
	Array r;
	r.append(to_packed<PackedInt64Array>(u));
	r.append(to_packed<PackedInt64Array>(k));
	r.append(to_packed<PackedInt32Array>(p));
	return r;
}

// (belt-predict P6) belt_sim.gd lane_items' twin: [count, then uid, stack, pos (1/256 on the lane) an item, front
// first] of lane `key` now, or empty when not known. Reads only, as lane_summary.
PackedInt64Array BeltSimNative::lane_items(i64 key) const {
	PackedInt64Array out;
	int i = _lane_index(key);
	if (i < 0 || (i < (int)_dirty_f.size() && _dirty_f[i]) || _relines.has(i)) {
		return out;
	}
	int li = l_line[i];
	if (li < 0 || li >= (int)_lines.size() || _lines[li] == nullptr) {
		return out;
	}
	const Line *L = _lines[li].get();
	int j = -1;
	for (size_t q = 0; q < L->lanes.size(); q++) {
		if (L->lanes[q] == i) {
			j = (int)q;
			break;
		}
	}
	if (j < 0) {
		return out;
	}
	i64 lo = L->base[j];
	i64 hi = (size_t)(j + 1) < L->base.size() ? (i64)L->base[j + 1] : ((i64)1 << 40);
	i64 pos = (L->mode == 1 && tick > L->ft) ? L->f - (i64)L->s * (tick - L->ft) : L->f;
	out.append(0);
	i64 n = 0;
	for (size_t q = 0; q < L->uid.size(); q++) {
		if (q > 0) {
			pos += L->gap[q];
		}
		if (pos >= hi) {
			break;
		}
		if (pos >= lo) {
			out.append(L->uid[q]);
			out.append(L->stk[q]);
			out.append(pos - lo);
			n += 1;
		}
	}
	out.set(0, n);
	return out;
}

// (far-static) belt_sim.gd lane_summary's twin: [item, icons, pile] of lane `key`, or empty when not known.
PackedInt32Array BeltSimNative::lane_summary(i64 key) {
	PackedInt32Array out;
	int i = _lane_index(key);
	if (i < 0 || (i < (int)_dirty_f.size() && _dirty_f[i]) || _relines.has(i)) {
		return out;
	}
	int li = l_line[i];
	if (li < 0 || li >= (int)_lines.size() || _lines[li] == nullptr) {
		return out;
	}
	const Line *L = _lines[li].get();
	int j = -1;
	for (size_t q = 0; q < L->lanes.size(); q++) {
		if (L->lanes[q] == i) {
			j = (int)q;
			break;
		}
	}
	if (j < 0) {
		return out;
	}
	i64 lo = L->base[j];
	i64 hi = (size_t)(j + 1) < L->base.size() ? (i64)L->base[j + 1] : ((i64)1 << 40);
	i64 pos = (L->mode == 1 && tick > L->ft) ? L->f - (i64)L->s * (tick - L->ft) : L->f;
	std::map<int32_t, i64> by;
	i64 all = 0;
	for (size_t n = 0; n < L->uid.size(); n++) {
		if (n > 0) {
			pos += L->gap[n];
		}
		if (pos >= hi) {
			break;
		}
		if (pos >= lo) {
			all += L->stk[n];
			by[L->itm[n]] += L->stk[n];
		}
	}
	int32_t best = 0;
	i64 most = 0;
	for (const auto &kv : by) {
		if (kv.second > most) {  // (ascending ids: a tie keeps the lower, as GDScript's)
			best = kv.first;
			most = kv.second;
		}
	}
	i64 icons = all < 4 ? all : 4;
	i64 pile = 1;
	if (icons > 0) {
		pile = (all + icons - 1) / icons;
		if (pile > 4) {
			pile = 4;
		}
	}
	out.append(best);
	out.append((int32_t)icons);
	out.append((int32_t)pile);
	return out;
}

// (drill_drift, G4b) Current [count, front] of lane `key` at `tick` (front -1 when empty), or empty when unknown.
PackedInt32Array BeltSimNative::lane_count_front(i64 key) {
	PackedInt32Array out;
	if (tick < 0) {
		return out;
	}
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_alive[i] == 0 || l_line[i] < 0) {
		return out;
	}
	Line *L = _lneg(l_line[i]);
	if (L == nullptr) {
		return out;
	}
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	i64 d = std::max<i64>(tick - L->ft, 0);
	i64 pos = L->f - (L->mode == 1 ? L->s * d : 0);
	int32_t cnt = 0;
	int32_t front = -1;
	int n = (int)L->uid.size();
	for (int j = 0; j < n; j++) {
		if (j > 0) {
			pos += L->gap[j];
			if (L->mode == 2 && j == L->ck) {
				pos -= L->s * d;
			}
		}
		if (pos >= hi) {
			break;
		}
		if (pos >= lo || (lo == 0 && pos < 0)) {
			if (cnt == 0) {
				front = (int32_t)(pos - lo);
			}
			cnt += 1;
		}
	}
	out.append(cnt);
	out.append(front);
	return out;
}

// ---------------------------------------------------------------- draw window (--belt-fullsim, W5a)

void BeltSimNative::set_draw_window(double cx, double cy, double r, double margin) {
	std::lock_guard<std::mutex> lk(_win_mx);
	_wp_cx = cx;
	_wp_cy = cy;
	_wp_r = r;
	_wp_m = margin < 0.0 ? 0.0 : margin;
	_win_pend = true;
}

Dictionary BeltSimNative::get_draw_window() {
	Dictionary d;
	d["on"] = _win_on;
	d["cx"] = _win_cx;
	d["cy"] = _win_cy;
	d["r"] = _win_on ? _win_r : -1.0;
	d["margin"] = _win_m;
	return d;
}

// (The job's thread, at the start of step_to / skip_to.) The window set since, in use from now: every line's flag
// worked out again, and (reemit) the items of each line coming into the window emitted where they are now.
void BeltSimNative::_win_take(bool reemit) {
	double cx, cy, r, m;
	{
		std::lock_guard<std::mutex> lk(_win_mx);
		if (!_win_pend) {
			return;
		}
		_win_pend = false;
		cx = _wp_cx;
		cy = _wp_cy;
		r = _wp_r;
		m = _wp_m;
	}
	bool on = r >= 0.0;
	if (on == _win_on && (!on || (cx == _win_cx && cy == _win_cy && r == _win_r && m == _win_m))) {
		return;
	}
	bool was_on = _win_on;
	_win_on = on;
	_win_cx = cx;
	_win_cy = cy;
	_win_r = on ? r : -1.0;
	_win_m = m;
	if (on) {
		double h = r + m;
		_wx0 = (i64)std::floor((cx - h) * 256.0);
		_wx1 = (i64)std::ceil((cx + h) * 256.0);
		_wy0 = (i64)std::floor((cy - h) * 256.0);
		_wy1 = (i64)std::ceil((cy + h) * 256.0);
	}
	n_win_moves += 1;
	for (auto &up : _lines) {
		Line *L = up.get();
		if (L == nullptr) {
			continue;
		}
		bool before = !was_on || !L->win_set || L->win;
		if (on) {
			_line_win(L);
		} else {
			L->win = true;
			L->win_set = false;
		}
		if (reemit && !before && (!on || L->win)) {
			_reemit(L);
		}
	}
}

bool BeltSimNative::_lane_in_win(int i) const {
	if (!_win_on) {
		return true;
	}
	i64 x0 = std::min<i64>(std::min<i64>(l_x0[i], l_xm[i]), l_x1[i]);
	i64 x1 = std::max<i64>(std::max<i64>(l_x0[i], l_xm[i]), l_x1[i]);
	i64 y0 = std::min<i64>(std::min<i64>(l_y0[i], l_ym[i]), l_y1[i]);
	i64 y1 = std::max<i64>(std::max<i64>(l_y0[i], l_ym[i]), l_y1[i]);
	return x1 >= _wx0 && x0 <= _wx1 && y1 >= _wy0 && y0 <= _wy1;
}

void BeltSimNative::_line_win(Line *L) {
	bool in = false;
	for (int x : L->lanes) {
		if (x >= 0 && _lane_in_win(x)) {
			in = true;
			break;
		}
	}
	L->win = in;
	L->win_set = true;
}

// A line come into the window: each of its items emitted once, where it is on this tick, moving as its record has it
// (an item whose record is new, -1, is emitted at the line's next step anyway). Nothing of the line changes.
void BeltSimNative::_reemit(Line *L) {
	int n = (int)L->uid.size();
	if (n == 0 || !emit_changes) {
		return;
	}
	n_reemit_lines += 1;
	i64 d = (L->mode != 0 && tick > L->ft) ? tick - L->ft : 0;
	i64 pos = L->f - (L->mode == 1 ? L->s * d : 0);
	size_t li = 0;
	size_t r = 0;
	for (int j = 0; j < n; j++) {
		if (j > 0) {
			pos += L->gap[j];
			if (L->mode == 2 && j == L->ck) {
				pos -= L->s * d;
			}
		}
		while (li + 1 < L->lanes.size() && pos >= L->base[li + 1]) {
			li += 1;
		}
		while (r + 1 < L->rs.size() && L->rs[r + 1] <= j) {
			r += 1;
		}
		int v = L->rv.empty() ? -1 : L->rv[r];
		if (v < 0) {
			continue;
		}
		n_reemit += 1;
		int lane = L->lanes[li];
		_emit_one(L->uid[j], L->itm[j], L->stk[j], lane, pos - L->base[li], tick, v, pos);
	}
}

bool BeltSimNative::lane_in_window(i64 key) const {
	return lane_window(key) == 1;
}

int BeltSimNative::lane_window(i64 key) const {
	int i = _lane_index(key);
	if (i < 0 || l_alive[i] == 0) {
		return -1;
	}
	return _lane_in_win(i) ? 1 : 0;
}

PackedInt32Array BeltSimNative::lanes_in_window(const PackedInt64Array &keys) const {
	PackedInt32Array out;
	out.resize(keys.size());
	for (int64_t k = 0; k < keys.size(); k++) {
		out.set(k, lane_window(keys[k]));
	}
	return out;
}

bool BeltSimNative::line_emits(i64 key) const {
	int i = _lane_index(key);
	return i >= 0 && !_gated(i);
}

i64 BeltSimNative::_q_defer(int kind, i64 a, i64 at) const {
	if (kind == 5 || kind == 2) {
		auto f = _qf_unit.find(a);
		return f != _qf_unit.end() && at < f->second ? f->second : at;
	}
	if (kind == 0 || kind == 1 || kind == 3 || kind == 4 || kind == 6) {
		auto f = _qf_key.find(a);
		return f != _qf_key.end() && at < f->second ? f->second : at;
	}
	return at;
}

PackedInt64Array BeltSimNative::take_loaded_lanes() {
	PackedInt64Array out;
	for (i64 k : _just_snapped) {
		if (_snap_applied.count(k) > 0) {
			out.append(k);
		}
	}
	_just_snapped.clear();
	return out;
}

void BeltSimNative::_qf_prune(i64 now) {
	while (!_qf_tick.empty() && _qf_tick.begin()->first <= now) {
		i64 t = _qf_tick.begin()->first;
		for (i64 key : _qf_tick.begin()->second) {
			auto f = _qf_key.find(key);
			if (f != _qf_key.end() && f->second <= t) {
				_qf_key.erase(f);
			}
			auto u = _qf_unit.find(_unit(key));
			if (u != _qf_unit.end() && u->second <= t) {
				_qf_unit.erase(u);
			}
		}
		_qf_tick.erase(_qf_tick.begin());
	}
}

Dictionary BeltSimNative::correction_stats(bool reset) {
	Dictionary d;
	const char *names[2] = { "in", "out" };
	for (int w = 0; w < 2; w++) {
		Corr &c = _corr[w];
		Dictionary e;
		e["reads"] = c.reads;
		e["same"] = c.same;
		e["items"] = c.items;
		e["moved"] = c.moved;
		e["added"] = c.added;
		e["removed"] = c.removed;
		e["sum_tiles"] = (double)c.sum / 256.0;
		e["mean_tiles"] = c.moved > 0 ? (double)c.sum / 256.0 / (double)c.moved : 0.0;
		e["most_tiles"] = (double)c.most / 256.0;
		PackedInt64Array b;
		for (int k = 0; k < CORR_BUCKETS; k++) {
			b.append(c.b[k]);
		}
		e["buckets"] = b;
		d[names[w]] = e;
	}
	i64 lines_in = 0, lines_out = 0, items_out = 0;
	if (_win_on) {
		for (auto &up : _lines) {
			if (!up) {
				continue;
			}
			if (up->win_set && !up->win) {
				lines_out += 1;
				items_out += (i64)up->uid.size();
			} else {
				lines_in += 1;
			}
		}
	}
	d["window"] = get_draw_window();
	d["gated"] = n_gated;
	d["reemitted"] = n_reemit;
	d["reemit_lines"] = n_reemit_lines;
	d["window_moves"] = n_win_moves;
	d["lines_in"] = lines_in;
	d["lines_out"] = lines_out;
	d["items_out"] = items_out;
	d["far_loads_deferred"] = n_q_deferred;
	d["far_loads_waiting"] = (i64)_qf_key.size();
	if (reset) {
		_corr[0] = Corr();
		_corr[1] = Corr();
		n_gated = n_reemit = n_reemit_lines = n_win_moves = n_q_deferred = 0;
	}
	return d;
}

Dictionary BeltSimNative::stats() {
	i64 lines = 0, asleep = 0, flowing = 0, items = 0;
	for (auto &up : _lines) {
		Line *L = up.get();
		if (L == nullptr) {
			continue;
		}
		lines += 1;
		items += (i64)L->uid.size();
		if (L->due < 0) {
			asleep += 1;
		} else if (L->mode == 1) {
			flowing += 1;
		}
	}
	Dictionary d;
	d["lanes"] = (i64)_key_idx.size();
	d["lines"] = lines;
	d["items"] = items;
	d["asleep"] = asleep;
	d["flowing"] = flowing;
	d["n_drop_hold"] = n_drop_hold;
	d["n_side_cut"] = n_side_cut;
	d["n_side_ask"] = n_side_ask;
	d["n_side_read"] = n_side_read;
	d["n_side_read_wide"] = n_side_read_wide;
	d["n_side_keep_joined"] = n_side_keep_joined;
	d["n_load_hold"] = n_load_hold;
	d["n_woke"] = n_woke;
	if (profile) {
		d["q_us_load"] = q_us[0];
		d["q_us_check"] = q_us[1];
		d["q_us_other"] = q_us[2];
		d["q_loads"] = q_loads;
		d["q_loads_same"] = q_loads_same;
		d["q_load_n"] = q_load_n;
		d["step_us_edge"] = step_us[0];
		d["step_us_other"] = step_us[1];
		Array lp;
		for (i64 v : load_us) {
			lp.push_back(v);
		}
		d["load_us"] = lp;
	}
	return d;
}

// ======================================================================== queue

void BeltSimNative::_enqueue(i64 at_tick, int kind, i64 a, i64 b, i64 c, i64 d, const std::vector<i64> *items, i64 e) {
	if (!_qf_unit.empty() && kind != 7) {
		at_tick = _q_defer(kind, a, at_tick);
	}
	QItem q;
	q.tick = at_tick;
	q.seq = _qseq;
	q.kind = kind;
	q.a = a;
	q.b = b;
	q.c = c;
	q.d = d;
	q.e = e;
	if (items != nullptr) {
		q.items = *items;
	}
	_queue[at_tick].push_back(std::move(q));
	_qseq += 1;
}


// ---------------------------------------------------------------- (--belt-verify-loader) loaders as running sources, belt-predict P4
// belt_sim.gd's loader_set / loader_clear / loader_sv_at / loader_stats, _loader_step and queue kind 14: see there.

void BeltSimNative::loader_set(i64 key, i64 kind, i64 item, bool run) {
	auto it = _ldr.find(key);
	if (it == _ldr.end()) {
		_ldr[key] = { kind, item, run ? 1 : 0, -1, 0 };
		_ldr_keys.push_back(key);
		_ldr_ring[key] = std::vector<i64>();
		return;
	}
	std::array<i64, 5> &a = it->second;
	if (a[0] != kind) {
		_ldr_ring[key].clear();
		a[3] = -1;
	}
	a[0] = kind;
	a[1] = item;
	a[2] = run ? 1 : 0;
}

void BeltSimNative::loader_clear(i64 key) {
	if (_ldr.erase(key) > 0) {
		_ldr_keys.erase(std::find(_ldr_keys.begin(), _ldr_keys.end(), key));
	}
	_ldr_ring.erase(key);
}

void BeltSimNative::loader_sv_at(i64 at_tick, i64 key, i64 n, i64 guid1, i64 guid2) {
	std::vector<i64> v = { guid2 };
	_enqueue(at_tick, 14, key, n, guid1, 0, &v);
}

PackedInt64Array BeltSimNative::loader_stats() const {
	PackedInt64Array out;
	for (int k = 0; k < 4; k++) {
		out.append(ldr_n[k]);
	}
	return out;
}

void BeltSimNative::_loader_step(i64 t) {
	_relink();
	std::vector<i64> keys = _ldr_keys;
	for (i64 key : keys) {
		auto it = _ldr.find(key);
		if (it == _ldr.end() || it->second[2] == 0) {
			continue;
		}
		if (it->second[0] == 2) {
			_ldr_fill(key, it->second, t);
		} else if (it->second[0] == 3) {
			_ldr_drain(key, t);
		}
	}
}

i64 BeltSimNative::_ldr_newest(int i, int nx) {
	Line *L = _line(l_line[i]);
	if (!L->uid.empty()) {
		_materialize(L, tick);
		i64 q = L->f + L->span - (i64)l_base[i];
		if (q >= -(i64)l_len[nx]) {
			return q;
		}
	}
	int mid = l_line[nx];
	Line *M = mid >= 0 ? _line(mid) : nullptr;
	if (M == nullptr || M->uid.empty()) {
		return LDR_NONE;
	}
	_materialize(M, tick);
	i64 y = M->f + M->span - (i64)l_base[nx];
	if (y < 0) {
		return LDR_NONE;
	}
	return y - (i64)l_len[nx];
}

void BeltSimNative::_ldr_fill(i64 key, std::array<i64, 5> &e, i64 t) {
	i64 uids[2] = { 0, 0 };
	bool made = false;
	i64 skip = 0;
	for (int ln = 0; ln < 2; ln++) {
		int i = _lane_index(key + ln);
		if (i < 0 || l_alive[i] == 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
			continue;
		}
		int nx = l_next[i];
		if (nx < 0 || l_step[nx] != l_step[i] || !l_sideins[nx].empty() || l_line[nx] < 0) {
			skip = 1;
			continue;
		}
		i64 s = l_step[i];
		i64 top = (i64)l_len[i] - LDR_TOP_GAP;
		if (s <= 0 || top <= LDR_PACK) {
			continue;
		}
		i64 q = _ldr_newest(i, nx);
		if (q > top - LDR_PACK) {
			continue;
		}
		i64 p = q + LDR_PACK >= top - s + 1 ? q + LDR_PACK : top;
		_ldr_seq += 1;
		i64 uid = LDR_UID0 + _ldr_seq;
		put_item(key + ln, uid, e[1], 1, p);
		uids[ln] = uid;
		made = true;
		ldr_n[0] += 1;
	}
	e[4] = skip;
	if (made) {
		_ldr_note(key, t, uids[0], uids[1]);
	}
}

void BeltSimNative::_ldr_drain(i64 key, i64 t) {
	i64 took[2] = { 0, 0 };
	bool any = false;
	for (int ln = 0; ln < 2; ln++) {
		int i = _lane_index(key + ln);
		if (i < 0 || l_alive[i] == 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
			continue;
		}
		Line *L = _line(l_line[i]);
		int guard = 0;
		while (!L->uid.empty() && guard < 4) {
			guard += 1;
			_materialize(L, tick);
			i64 p = L->f - (i64)l_base[i];
			if (p < 0 || p > LDR_TAKE - (i64)l_step[i]) {
				break;
			}
			i64 u = L->uid[0];
			take_item(u, true);
			took[ln] = u;
			any = true;
			ldr_n[1] += 1;
		}
	}
	if (any) {
		_ldr_note(key, t, took[0], took[1]);
	}
}

void BeltSimNative::_ldr_note(i64 key, i64 t, i64 a, i64 b) {
	std::vector<i64> &r = _ldr_ring[key];
	r.push_back(t);
	r.push_back(a);
	r.push_back(b);
	if ((i64)r.size() > LDR_RING * 3) {
		r.erase(r.begin(), r.begin() + ((i64)r.size() - LDR_RING * 3));
	}
}

void BeltSimNative::_ldr_sv(i64 key, i64 n, i64 g1, i64 g2, i64 at) {
	auto it = _ldr.find(key);
	if (it == _ldr.end()) {
		return;
	}
	std::array<i64, 5> &a = it->second;
	if (a[0] != 2) {
		a[3] = at;
		return;
	}
	const std::vector<i64> &r = _ldr_ring[key];
	i64 cnt[2] = { 0, 0 };
	i64 newest[2] = { 0, 0 };
	for (size_t j = 0; j + 2 < r.size(); j += 3) {
		i64 pt = r[j];
		if (pt > at) {
			continue;
		}
		for (int ln = 0; ln < 2; ln++) {
			if (r[j + 1 + ln] != 0) {
				newest[ln] = r[j + 1 + ln];
				if (pt > a[3]) {
					cnt[ln] += 1;
				}
			}
		}
	}
	bool checked = a[3] >= 0;
	a[3] = at;
	if (checked && a[4] == 0 && a[2] == 1 && (cnt[0] != n || cnt[1] != n)) {
		ldr_n[3] += 1;
		_relink();
		for (int ln = 0; ln < 2; ln++) {
			int i = _lane_index(key + ln);
			if (i < 0) {
				continue;
			}
			out_mismatch.push_back(key + ln);
			out_mismatch_n.push_back(1);
			if (l_next[i] >= 0) {
				out_mismatch.push_back(l_key[l_next[i]]);
				out_mismatch_n.push_back(1);
			}
		}
		return;
	}
	i64 g[2] = { g1, g2 };
	for (int ln = 0; ln < 2; ln++) {
		i64 u = newest[ln];
		if (n > 0 && u >= LDR_UID0 && g[ln] > 0 && _uid_line.count(u) && !_uid_line.count(g[ln])) {
			_pred_swap(u, g[ln]);
			ldr_n[2] += 1;
		}
	}
}

void BeltSimNative::_ldr_read(i64 key, i64 t, const std::vector<i64> &items) {
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_line[i] < 0 || _line(l_line[i]) == nullptr) {
		return;
	}
	Line *L = _line(l_line[i]);
	_materialize(L, tick);
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	std::vector<std::array<i64, 3>> provs;
	i64 x = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			x += L->gap[j];
		}
		if (x < lo) {
			continue;
		}
		if (x >= hi) {
			break;
		}
		if (L->uid[j] >= LDR_UID0 && L->uid[j] < DROP_OWN_UID0) {
			provs.push_back({ L->uid[j], x - lo, (i64)L->itm[j] });
		}
	}
	if (provs.empty()) {
		return;
	}
	i64 shift = std::max<i64>(0, tick - t) * (i64)l_step[i];
	std::unordered_set<size_t> used;
	size_t nr = items.size() / 4;
	for (const std::array<i64, 3> &pv : provs) {
		i64 best = -1;
		i64 bd = (i64)1 << 30;
		for (size_t m = 0; m < nr; m++) {
			i64 ru = items[m * 4];
			if (used.count(m) || ru >= PRED_UID0 || items[m * 4 + 1] != pv[2] || _uid_line.count(ru)) {
				continue;
			}
			i64 d = std::llabs(items[m * 4 + 2] - shift - pv[1]);
			if (d < bd) {
				bd = d;
				best = (i64)m;
			}
		}
		if (best >= 0 && bd <= PRED_TOL) {
			used.insert((size_t)best);
			_pred_swap(pv[0], items[(size_t)best * 4]);
			ldr_n[2] += 1;
		}
	}
}

void BeltSimNative::_ldr_check_ids(i64 fu, i64 front_uid, i64 bu, i64 back_uid) {
	if (fu >= LDR_UID0 && fu < DROP_OWN_UID0 && front_uid > 0 && front_uid != fu && !_uid_line.count(front_uid)) {
		_pred_swap(fu, front_uid);
		ldr_n[2] += 1;
	}
	if (bu != fu && bu >= LDR_UID0 && bu < DROP_OWN_UID0 && back_uid > 0 && back_uid != bu && !_uid_line.count(back_uid)) {
		_pred_swap(bu, back_uid);
		ldr_n[2] += 1;
	}
}
void BeltSimNative::_apply_queue(i64 now) {
	if (!_qf_tick.empty()) {
		_qf_prune(now);
	}
	if (_queue.empty() && _vx_hold.empty()) {
		return;
	}
	std::vector<QItem> due;
	while (!_queue.empty() && _queue.begin()->first <= now) {
		std::vector<QItem> &at = _queue.begin()->second;
		for (QItem &q : at) {
			due.push_back(std::move(q));
		}
		_queue.erase(_queue.begin());
	}
	// (--belt-verify-exact) Reads and checks that waited EXACT_WAIT ticks for a group read: in this batch, by their
	// own (older) tick, applied as without the switch (case 0, 1, 4: released).
	while (!_vx_hold.empty() && _vx_hold.begin()->first <= now) {
		_vx_rel.insert(_vx_hold.begin()->second.seq);
		due.push_back(std::move(_vx_hold.begin()->second));
		_vx_hold.erase(_vx_hold.begin());
	}
	if (due.empty()) {
		return;
	}
	if (take_line) {
		// (By tick, a tick's takes first, then as they came.)
		std::stable_sort(due.begin(), due.end(), [](const QItem &x, const QItem &y) {
			if (x.tick != y.tick) {
				return x.tick < y.tick;
			}
			// ((belt-predict P7) A tick's claims before anything else of it: they check the simulation as stepped.)
			bool cx = x.kind == 12;
			if (cx != (y.kind == 12)) {
				return cx;
			}
			bool tx = x.kind == 5;
			if (tx != (y.kind == 5)) {
				return tx;
			}
			return x.seq < y.seq;
		});
	} else {
		bool claims = false;
		for (const QItem &q : due) {
			if (q.kind == 12) {
				claims = true;
				break;
			}
		}
		if (claims) {
			// ((belt-predict P7) With claims due: by tick, a tick's claims first, then as they came.)
			std::stable_sort(due.begin(), due.end(), [](const QItem &x, const QItem &y) {
				if (x.tick != y.tick) {
					return x.tick < y.tick;
				}
				bool cx = x.kind == 12;
				if (cx != (y.kind == 12)) {
					return cx;
				}
				return x.seq < y.seq;
			});
		} else {
			std::stable_sort(due.begin(), due.end(), [](const QItem &x, const QItem &y) { return x.seq < y.seq; });
		}
	}
	if (rescue_seen && read_conserve) {
		// (The whole batch's reads count as seen before any is applied: a pickup belt's read and its
		// feeder's come in one update, either first.)
		for (QItem &q : due) {
			if (q.kind == 0) {
				_note_seen(q.a, q.tick, q.items);
			}
		}
	}
	if (read_age_safe || split_pack_fix) {
		_batch_reads.clear();
		for (const QItem &q : due) {
			if (q.kind == 0) {
				_batch_reads.insert(q.a);
			}
		}
	}
	if (split_reconcile && !_splitters.empty()) {
		_sx_batch.clear();
		for (QItem &q : due) {
			if (q.kind == 0) {
				int li2 = _lane_index(q.a);
				if (li2 >= 0 && (l_kind[li2] == SPLIT_IN || l_kind[li2] == SPLIT_OUT)) {
					for (size_t k2 = 0; k2 + 3 < q.items.size(); k2 += 4) {
						_sx_batch[q.items[k2]] = { q.a, q.tick };
					}
				}
			}
		}
	}
	// (--belt-verify-exact only: the reads a whole line's read took in; none allocated with the switch off.)
	std::vector<uint8_t> consumed;
	if (verify_exact) {
		consumed.assign(due.size(), 0);
	}
	for (size_t di = 0; di < due.size(); di++) {
		if (!consumed.empty() && consumed[di] != 0) {
			continue;
		}
		QItem &q = due[di];
		bool released = !_vx_rel.empty() && _vx_rel.count(q.seq) > 0;
		i64 c0 = profile ? now_usec() : 0;
		_read_t = q.tick;
		bool pred_done = false;
		bool ldr_done = false;
		bool hsw_done = false;
		switch (q.kind) {
			case 0:
				if (!released && !_qload.empty()) {
					auto ql = _qload.find(q.a);
					if (ql != _qload.end() && !ql->second.empty()) {
						ql->second.erase(ql->second.begin());
						if (ql->second.empty()) {
							_qload.erase(ql);
						}
					}
				}
				{
					int ri = _lane_index(q.a);
					if (released) {
						// (A read that waited for a group read: dropped when a newer read or a group read of its lane
						// came meanwhile, else applied now as of its own tick, aged as any late read.)
						auto ga = _vx_gr_at.find(q.a);
						if (ri < 0 || q.tick < l_read[ri] || (ga != _vx_gr_at.end() && ga->second >= q.tick)) {
							_vs[V_VERIFY_EXACT_RELEASE_DROPPED] += 1;
							break;
						}
						_vs[V_VERIFY_EXACT_RELEASED] += 1;
						_vx_first.erase(q.a);
						ldr_done = true;  // (_ldr_read / _pred_read ran when it first came)
						pred_done = true;
						hsw_done = true;
					}
					if (read_age && ri >= 0 && q.tick < l_read[ri]) {
						n_stale_dropped += 1;
						if (!consumed.empty()) {
							consumed[di] = 1;
						}
						_mark_snap(q.a);
						break;
					}
					if (ri >= 0 && q.tick > l_read[ri]) {
						l_read[ri] = q.tick;
					}
					// (belt-all) With --belt-verify-lane or --belt-verify-exact, predicted puts take the game's ids first, so
					// an agreeing read never renames a prediction past _pred (PROGRESS.md#belt-all, interactions).
					if (!released && (verify_exact || verify_lane) && !_ldr.empty()) {
						_ldr_read(q.a, q.tick, q.items);
						ldr_done = true;
					}
					if (!released && (verify_exact || verify_lane) && !_pred.empty()) {
						_pred_read(q.a, q.tick, q.items);
						pred_done = true;
					}
					if (!released && (verify_exact || verify_lane) && verify_hand && !_hsw_prov.empty()) {
						_hsw_read(q.a, q.tick, q.items);
						hsw_done = true;
					}
					if (verify_exact) {
						if (!released && q.tick == now && _vexact_lane_read(due, consumed, di, now, ri)) {
							if (consumed[di] == 2) {
								_mark_snap(q.a);
							}
							break;
						}
						if (!_vx_first.empty()) {
							_vx_first.erase(q.a);  // (applied: its lane waits no more)
						}
					} else if (verify_lane && _vskip(q, ri, now)) {
						// ((belt-predict P7, --belt-verify-lane) A grouped lane's read that agrees as drawn: ids only.)
						if (!_pred_keep.empty()) {
							_pred_after_read();
						}
						if (!_hsw_keep.empty()) {
							_hsw_after_read();
						}
						_mark_snap(q.a);
						break;
					}
					_vs[V_READ_APPLIED] += 1;
					n_reads_applied += 1;
					if (verify_stats_on && ri >= 0) {
						auto ev = _vevent.find(q.a);
						if (!_lane_is(ri, q.items)) {
							VLane &vl = _vlane[q.a];
							_vs[V_RW_ALL] += 1;
							vl.rw += 1;
							if (ev == _vevent.end() || ev->second < q.tick - VERIFY_UNTOUCHED) {
								_vs[V_RW_UNTOUCHED] += 1;
								vl.untouched += 1;
							}
							if (q.tick == now) {
								i64 most = 0;
								int why = _lane_diff(ri, q.items, most);
								if (why == 1) {
									vl.d_count += 1;
								} else if (why == 2) {
									vl.d_kind += 1;
								} else if (why == 3) {
									vl.d_pos += 1;
									vl.pos_sum += most;
								}
							}
						}
					}
				}
				if (profile) {
					q_loads += 1;
					int li = _lane_index(q.a);
					if (li >= 0) {
						_relink();
						if (l_line[li] >= 0 && _line(l_line[li]) != nullptr) {
							q_load_n += (i64)_line(l_line[li])->uid.size();
						}
						if (_lane_is(li, q.items)) {
							q_loads_same += 1;
						}
					}
				}
				if (!ldr_done && !_ldr.empty()) {
					_ldr_read(q.a, q.tick, q.items);
				}
				if (!pred_done && !_pred.empty()) {
					_pred_read(q.a, q.tick, q.items);
				}
				if (!hsw_done && verify_hand && !_hsw_prov.empty()) {
					_hsw_read(q.a, q.tick, q.items);
				}
				_apply_load(q.a, q.items);
				_mark_snap(q.a);
				if (!_pred_keep.empty()) {
					_pred_after_read();
				}
				if (!_hsw_keep.empty()) {
					_hsw_after_read();
				}
				break;
			case 1: {
				i64 front_uid = q.items.size() > 0 ? q.items[0] : 0;
				i64 back_uid = q.items.size() > 1 ? q.items[1] : 0;
				if (released) {
					// (A check that waited for a group read: its lane asked for (bre) unless read since.)
					int ci = _lane_index(q.a);
					auto ga = _vx_gr_at.find(q.a);
					if (ci >= 0 && q.tick >= l_read[ci] && (ga == _vx_gr_at.end() || ga->second < q.tick)) {
						out_mismatch.push_back(q.a);
						out_mismatch_n.push_back(0);
						_vs[V_VERIFY_EXACT_RELEASED] += 1;
					} else {
						_vs[V_VERIFY_EXACT_RELEASE_DROPPED] += 1;
					}
					_vx_first.erase(q.a);
					break;
				}
				if (verify_exact) {
					if (q.tick == now && _vexact_check(q, now, front_uid, back_uid)) {
						break;
					}
					if (q.tick == now) {
						_apply_check(q.a, q.b, q.c, q.d, front_uid, back_uid);
						_vs[V_VERIFY_EXACT_MISMATCH] += 1;
						break;
					}
				} else if (verify_lane && _vskip(q, _lane_index(q.a), now)) {
					break;
				}
				_apply_check(q.a, q.b, q.c, q.d, front_uid, back_uid);
				break;
			}
			case 2:
				// ((belt-predict P7) A belt switched on or off is an event on its lanes' groups: pending, not a mismatch.)
				if (verify_summary || verify_stats_on) {
					for (i64 j = 1; j <= 8; j++) {
						_vmark(q.a * 8 + j, q.tick);
					}
				}
				_apply_off(q.a, q.b != 0);
				break;
			case 3: {
				const std::vector<i64> &m = q.items;
				set_lane(q.a, m[0], m[1], m[2], Vector2i((int32_t)m[3], (int32_t)m[4]), Vector2i((int32_t)m[5], (int32_t)m[6]),
						Vector2i((int32_t)m[7], (int32_t)m[8]), m[9], m[10]);
				set_out_edge(q.a, m[11] != 0);
				_vmark(q.a, q.tick);
				break;
			}
			case 4: {
				int ri = _lane_index(q.a);
				if (released) {
					auto ga = _vx_gr_at.find(q.a);
					if (ri < 0 || q.tick < l_read[ri] || (ga != _vx_gr_at.end() && ga->second >= q.tick)) {
						_vs[V_VERIFY_EXACT_RELEASE_DROPPED] += 1;
						break;
					}
					_vs[V_VERIFY_EXACT_RELEASED] += 1;
					_vx_first.erase(q.a);
					_apply_hold(q.a, q.items);
					if (!_pred_keep.empty()) {
						_pred_after_read();
					}
					if (!_hsw_keep.empty()) {
						_hsw_after_read();
					}
					break;
				}
				if (verify_exact) {
					if (ri >= 0 && l_kind[ri] == SPLIT_IN && !q.items.empty()) {
						if (!_ldr.empty()) {
							_ldr_read(q.a, q.tick, q.items);
						}
						if (!_pred.empty()) {
							_pred_read(q.a, q.tick, q.items);
						}
						if (verify_hand && !_hsw_prov.empty()) {
							_hsw_read(q.a, q.tick, q.items);
						}
						if (q.tick == now && _vexact_lane_read(due, consumed, di, now, ri)) {
							break;
						}
					}
					_apply_hold(q.a, q.items);
					if (!_pred_keep.empty()) {
						_pred_after_read();
					}
					if (!_hsw_keep.empty()) {
						_hsw_after_read();
					}
					break;
				}
				if (verify_hand && !_hsw_prov.empty() && ri >= 0 && l_kind[ri] == SPLIT_IN && !q.items.empty()) {
					_hsw_read(q.a, q.tick, q.items);
				}
				if (verify_lane && _vskip(q, ri, now)) {
					if (!_hsw_keep.empty()) {
						_hsw_after_read();
					}
					break;
				}
				_apply_hold(q.a, q.items);
				if (!_hsw_keep.empty()) {
					_hsw_after_read();
				}
				break;
			}
			case 5: {
				if (verify_summary || verify_stats_on) {
					for (i64 j = 1; j <= 8; j++) {
						_vmark(q.a * 8 + j, q.tick);
					}
				}
				i64 nt = take_first ? _take_left(q.a, q.seq, q.c) : q.c;
				if (nt > 0) {
					_apply_take(q.tick, q.a, q.b, nt, q.items[0], q.items[1], q.items[2], q.items.size() > 3 ? q.items[3] : 0,
							q.items.size() > 4 ? (int)q.items[4] : 0);
				}
				break;
			}
			case 6:
				_vmark(q.a, q.tick);
				_apply_put(q.tick, q.a, q.b, q.c, q.d, q.items[0], q.items[1]);
				break;
			case 7:
				if (verify_summary || verify_stats_on) {
					auto ul = _uid_line.find(q.a);
					if (ul != _uid_line.end()) {
						_vmark_line(ul->second, q.tick);
					}
				}
				_take_one(q.a, q.tick);
				break;
			case 8:
				_pred_put(q.tick, q.a, q.b, q.c, q.items[0], q.items[1], q.items[2]);
				break;
			case 9:
				_pred_sv(q.a, q.b, q.c, q.tick);
				break;
			case 12:
				if (verify_summary) {
					_apply_claim(q, now);
				}
				break;
			case 13: {
				if (verify_exact || walk_handover) {
					_vx_group_done(q);
				}
				bool vexact_ran = (verify_exact && q.tick == now);
				if (vexact_ran && _vexact_group_read(q, now)) {
					break;
				}
				if (!vexact_ran && verify_hand && !_hsw_prov.empty()) {
					const std::vector<i64> &ga = q.items;
					size_t gx = 0;
					while (gx + 2 <= ga.size()) {
						i64 gn = ga[gx + 1];
						if (!wirecount::fits(gn, (i64)gx + 2, (i64)ga.size(), 4)) {
							break;
						}
						std::vector<i64> lane_items(ga.begin() + (ptrdiff_t)(gx + 2), ga.begin() + (ptrdiff_t)(gx + 2 + (size_t)gn * 4));
						_hsw_read(ga[gx], q.tick, lane_items);
						gx += 2 + (size_t)gn * 4;
					}
				}
				_apply_group(q, now);
				if (verify_exact && !_pred_keep.empty()) {
					_pred_after_read();
				}
				if (!_hsw_keep.empty()) {
					_hsw_after_read();
				}
				break;
			}
			case 10:
				_pred_take(q.tick, q.a, q.b, q.c);
				break;
			case 11:
				_pred_untake(q.a, q.b);
				break;
			case 14:
				_ldr_sv(q.a, q.b, q.c, q.items.empty() ? 0 : q.items[0], q.tick);
				break;
			case 15:
				_hsw_put(q.a, q.b);
				break;
		}
		if (profile) {
			q_us[q.kind == 0 ? 0 : (q.kind == 1 ? 1 : 2)] += now_usec() - c0;
		}
	}
	_read_t = -1;
	if (!_vx_rel.empty()) {
		_vx_rel.clear();
	}
	if (!_batch_reads.empty()) {
		_batch_reads.clear();
	}
	if (!_sx_batch.empty()) {
		_sx_batch.clear();
	}
}

// (rescue_seen) belt_sim.gd's _note_seen: a read of lane `key` as of tick t listed these items.
void BeltSimNative::_note_seen(i64 key, i64 t, const std::vector<i64> &items) {
	int i = _lane_index(key);
	if (i < 0) {
		return;
	}
	if (t > l_seen[i]) {
		l_seen[i] = t;
	}
	if (items.empty()) {
		if (t > l_empty[i]) {
			l_empty[i] = t;
		}
	} else if (t >= l_empty[i]) {
		l_empty[i] = -1;
	}
	for (size_t k = 0; k + 3 < items.size(); k += 4) {
		auto it = _seen.find(items[k]);
		if (it == _seen.end() || t >= it->second.tick) {
			_seen[items[k]] = Seen{ key, t, items[k + 2] };
		}
	}
}

// (rescue_seen) belt_sim.gd's _may_rescue: whether item uid, which a read of the lane hasn't, may be put back
// out of it into lane `to` (-1: not known) at line position `at` (-1: not judged by place).
bool BeltSimNative::_may_rescue(i64 uid, Line *L, int to, i64 at, bool feeder, bool empty, i64 step) {
	i64 max_strikes = take_sync ? (empty ? 1 : RESCUE_STRIKES - 1) : (RESCUE_STRIKES - 1);
	auto st = _strikes.find(uid);
	if (st != _strikes.end() && st->second >= max_strikes) {
		return false;
	}
	i64 rt = _read_t >= 0 ? _read_t : tick;
	auto e = _seen.find(uid);
	if (to >= 0) {
		i64 seen_min = take_sync ? (rt - 2) : rt;
		if (l_seen[to] >= seen_min) {
			// (Read as of this read's tick, or 1-2 ticks earlier, or later: did that read list it?)
			if (e == _seen.end()) {
				return false;
			}
			if (e->second.key != l_key[to] || e->second.tick < l_seen[to]) {
				return false;
			}
		}
		if (take_sync && feeder && empty && l_empty[to] >= 0 && rt - l_empty[to] <= EMPTY_SEEN_TICKS) {
			if (e == _seen.end()) {
				return false;
			}
			if (e->second.key != l_key[to] || e->second.tick < l_empty[to]) {
				return false;
			}
		}
		if (take_sync && take_line && !_qload.empty()) {
			auto ql = _qload.find(l_key[to]);
			if (ql != _qload.end()) {
				for (const auto &qe : ql->second) {
					i64 qt = qe.first;
					if (qt < rt - 2 || qt > rt + 2) {
						continue;
					}
					bool found = false;
					for (size_t k = 0; k + 3 < qe.second.size(); k += 4) {
						if (qe.second[k] == uid) {
							found = true;
							break;
						}
					}
					if (!found) {
						return false;
					}
					break;
				}
			}
		}
	}
	if (at >= 0 && e != _seen.end()) {
		int li = _lane_index(e->second.key);
		if (li >= 0 && l_line[li] == L->id) {
			i64 seen_pos = (i64)l_base[li] + e->second.place;
			if (at > seen_pos + GAP) {
				return false;
			}
			if (take_sync && !feeder && step > 0 && seen_pos - at > std::max<i64>(rt - e->second.tick, 0) * step + GAP) {
				return false;
			}
		}
	}
	return true;
}

// (hold_input) Put back as its last read had it, if the simulation has it otherwise; then held.
void BeltSimNative::_apply_hold(i64 key, const std::vector<i64> &items) {
	int i = _lane_index(key);
	if (i < 0 || l_kind[i] != SPLIT_IN) {
		return;
	}
	if (!items.empty() && !_lane_is(i, items)) {
		_rw_cause = 2;
		_apply_load(key, items);
		_rw_cause = 1;
	}
	_in_holds[i] = tick;
}

// Whether lane i holds exactly these items ([uid, item, pos, stack, ...]) at their places now.
bool BeltSimNative::_lane_is(int i, const std::vector<i64> &items) {
	_relink();
	if (l_line[i] < 0) {
		return false;
	}
	Line *L = _line(l_line[i]);
	if (L == nullptr) {
		return false;
	}
	_materialize(L, tick);
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	int nl = (int)items.size() / 4;
	i64 pos = L->f;
	int m = 0;
	for (int j = 0; j < (int)L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		if (pos < lo) {
			continue;
		}
		if (pos >= hi) {
			break;
		}
		if (m >= nl || L->uid[j] != items[m * 4] || pos - lo != items[m * 4 + 2]) {
			return false;
		}
		m += 1;
	}
	return m == nl;
}

// (rewrite log) Lane i's items now: uid, place in the lane (1/256 tile), in order.
void BeltSimNative::_lane_items(int i, std::vector<i64> &out) {
	out.clear();
	if (i < 0 || l_line[i] < 0) {
		return;
	}
	Line *L = _line(l_line[i]);
	if (L == nullptr) {
		return;
	}
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	i64 pos = L->f;
	for (int j = 0; j < (int)L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		if (pos < lo) {
			continue;
		}
		if (pos >= hi) {
			break;
		}
		out.push_back(L->uid[j]);
		out.push_back(pos - lo);
	}
}

// (rewrite log + aggregate counters) One entry: tick, key, cause, result, n before, n after, then the pairs before and after.
void BeltSimNative::_rw_note(i64 key, int i, int result, const std::vector<i64> &before) {
	if (result == 2) {
		n_skipped_agreeing += 1;
	}
	if (result != 0 && !rewrite_log_on) {
		return;
	}
	std::vector<i64> &after = _ls.rw_after;
	after.clear();
	_relink();
	int j = _lane_index(key);
	if (j >= 0 && l_line[j] >= 0 && _line(l_line[j]) != nullptr) {
		_lane_items(j, after);
	}
	if (result == 0) {
		if (after == before) {
			result = 1;
			n_rewrites_same += 1;
		} else {
			n_rewrites += 1;
		}
	}
	if (!rewrite_log_on || _rw.size() > ((size_t)1 << 24)) {
		return;
	}
	_rw.push_back(tick);
	_rw.push_back(key);
	_rw.push_back(_rw_cause);
	_rw.push_back(result);
	_rw.push_back((i64)(before.size() / 2));
	_rw.push_back((i64)(after.size() / 2));
	_rw.insert(_rw.end(), before.begin(), before.end());
	_rw.insert(_rw.end(), after.begin(), after.end());
}

PackedInt64Array BeltSimNative::take_rewrites() {
	PackedInt64Array out;
	out.resize((int64_t)_rw.size());
	for (size_t k = 0; k < _rw.size(); k++) {
		out.set((int64_t)k, _rw[k]);
	}
	_rw.clear();
	return out;
}

// A read replaces the lane's items; the packed items either side of it that the read doesn't cover
// move with them (belt_sim.gd's _apply_load).
void BeltSimNative::_apply_load(i64 key, const std::vector<i64> &items_in) {
	const std::vector<i64> *items_p = &items_in;
	std::vector<i64> aged_items;
	_relink();
	int i = _lane_index(key);
	if (i < 0) {
		return;
	}
	if (!_in_holds.empty() && _in_holds.erase(i) > 0 && l_line[i] >= 0 && _line(l_line[i]) != nullptr) {
		_wake(_line(l_line[i]));
	}
	Line *L = _lneg(l_line[i]);
	if (L == nullptr) {
		return;
	}
	_materialize(L, tick);
	// (rewrite log + aggregate counters) The lane as it was; noted on every way out below.
	_ls.rw_before.clear();
	if (_rw_counting()) {
		_lane_items(i, _ls.rw_before);
	}
	int rw_result = 0;
	struct RwGuard {
		BeltSimNative *s; i64 key; int i; int *res; std::vector<i64> *before;
		~RwGuard() {
			if (s->_rw_counting()) {
				s->_rw_note(key, i, *res, *before);
			} else if (*res == 2) {
				s->n_skipped_agreeing += 1;
			}
		}
	} rw_guard{ this, key, i, &rw_result, &_ls.rw_before };
	if (_fresh_tick != tick) {
		_fresh.clear();
		_fresh_tick = tick;
	}
	if (side_read && read_age && _read_t >= 0 && tick > _read_t && _side_read_fix(i, L, items_in, aged_items)) {
		items_p = &aged_items;
	} else if (read_age && _read_t >= 0 && tick > _read_t && !items_in.empty()) {
		i64 aged = (tick - _read_t) * (i64)l_step[i];
		if (L->mode == 1) {
			bool skip_age = false;
			const bool safe_age = read_age_safe || split_pack_fix;
			if (safe_age) {
				size_t nli = items_in.size() / 4;
				if (items_in.size() >= 8 && items_in[2] < aged
						&& std::max<i64>(items_in[6] - aged, 0) < std::min<i64>(GAP, items_in[6] - items_in[2])) {
					skip_age = true;
				}
				bool ds_unread = false;
				if (!skip_age && l_lpos[i] > 0) {
					for (int li = 0; li < l_lpos[i]; li++) {
						if (!_batch_reads.count(l_key[L->lanes[li]])) {
							ds_unread = true;
							break;
						}
					}
				}
				if (!skip_age && nli >= 2 && items_in[2] <= GAP / 2
						&& items_in[(nli - 1) * 4 + 2] - items_in[2] <= (i64)(nli - 1) * GAP + L->s * 2
						&& (l_kind[i] == SPLIT_OUT || (l_lpos[i] > 0 && ds_unread))) {
					skip_age = true;
				}
				if (!skip_age && ds_unread && !L->uid.empty()) {
					i64 lo_i = l_base[i];
					if (L->f < lo_i && L->f < GAP + PACK_SLACK
							&& (L->f + GAP + PACK_SLACK >= lo_i
									|| (L->uid.size() >= 2 && L->f + L->gap[1] < lo_i && L->gap[1] <= GAP + PACK_SLACK))) {
						skip_age = true;
					}
				}
			}
			if (!skip_age) {
				// The read is as of _read_t: this flowing line's items have moved on since (a standing line's haven't).
				aged_items = items_in;
				i64 pr1 = 0;
				i64 pn1 = 0;
				for (size_t k = 0; k + 3 < aged_items.size(); k += 4) {
					i64 r1 = aged_items[k + 2];
					i64 n1 = std::max<i64>(r1 - aged, 0);
					if (gap_walk && walk_age && k > 0 && r1 - pr1 < GAP) {
						// (gap_walk) A gap under GAP in the read has opened since by what the item in front moved, up to GAP.
						n1 = std::max<i64>(n1, pn1 + std::min<i64>(GAP, r1 - pr1 + std::max<i64>(pr1 - pn1, 0)));
					}
					if (safe_age && k > 0) {
						if (r1 - pr1 < GAP) {
							n1 = std::max<i64>(n1, pn1 + std::min<i64>(GAP, std::max<i64>(r1 - pr1, 0)));
						} else if (n1 < pn1 + GAP) {
							n1 = pn1 + GAP;
						}
					}
					aged_items[k + 2] = n1;
					pr1 = r1;
					pn1 = n1;
				}
				items_p = &aged_items;
				n_aged += (i64)(aged_items.size() / 4);
			}
		} else if (L->mode == 2 && L->ck > 0 && (size_t)L->ck < L->uid.size()) {
			// Head stands (0..ck-1) while tail flows (ck..): age only items at or behind the flowing tail's wall.
			i64 stand_back = L->f;
			for (int j = 1; j < L->ck; j++) {
				stand_back += L->gap[j];
			}
			i64 local_wall = stand_back - l_base[i] + GAP;
			i64 min_floor = std::max<i64>(local_wall, 0);
			i64 wall_floor = min_floor;
			i64 pr2 = -1;
			i64 pn2 = 0;
			bool copied = false;
			for (size_t k = 0; k + 3 < items_in.size(); k += 4) {
				i64 p_k = items_in[k + 2];
				if (p_k >= local_wall) {
					if (!copied) {
						aged_items = items_in;
						items_p = &aged_items;
						copied = true;
					}
					i64 floor_k = min_floor;
					if (gap_walk && walk_age && pr2 >= 0 && p_k - pr2 < GAP) {
						// (gap_walk) Behind an item the read has it under GAP behind: that gap opened by what the item moved.
						floor_k = std::max<i64>(wall_floor, pn2 + std::min<i64>(GAP, p_k - pr2 + std::max<i64>(pr2 - pn2, 0)));
					}
					i64 np = std::max<i64>(p_k - aged, floor_k);
					aged_items[k + 2] = np;
					min_floor = std::max<i64>(min_floor, np + GAP);
					pr2 = p_k;
					pn2 = np;
					n_aged += 1;
				}
			}
		}
	}
	std::vector<i64> side_items;
	if (side_read && read_age && _read_t >= 0 && tick > _read_t && !l_sideins[i].empty() && !_side_joined.empty()) {
		_side_keep_joined(i, L, *items_p, side_items);
		items_p = &side_items;
	}
	const std::vector<i64> &items = *items_p;
	if (take_first && !_takes.empty()) {
		_takes_first(i, items);
	}
	if (rescue_seen && read_conserve) {
		_note_seen(key, _read_t >= 0 ? _read_t : tick, items);
		if (!_strikes.empty()) {
			for (size_t k = 0; k + 3 < items.size(); k += 4) {
				_strikes.erase(items[k]);
			}
		}
	}
	i64 pc = profile ? now_usec() : 0;
	auto part = [&](int k) {
		if (profile) {
			i64 c = now_usec();
			load_us[k] += c - pc;
			pc = c;
		}
	};
	bool corr = _win_on || correction_stats_on;
	if (read_skip_same && _lane_is(i, items)) {
		rw_result = 2;
		if (corr) {
			Corr &c = _corr[_win_on && !_lane_in_win(i) ? 1 : 0];
			c.reads += 1;
			c.same += 1;
			c.items += (i64)(items.size() / 4);
		}
		n_same += 1;
		for (size_t k = 0; k + 3 < items.size(); k += 4) {
			_fresh.insert(items[k]);
		}
		if (l_kind[i] == SPLIT_OUT) {
			for (size_t jj = 1; jj < L->uid.size(); jj++) {
				if (L->gap[jj] < GAP) {
					L->holds_add(L->uid[jj]);
				}
			}
		}
		if (take_sync && take_first) {
			_prune_rescued(i, items);
		}
		part(0);
		return;
	}
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	if (packed_stabilize && _stabilize_packed_read(i, L, items, lo, hi)) {
		rw_result = 2;
		if (corr) {
			Corr &c = _corr[_win_on && !_lane_in_win(i) ? 1 : 0];
			c.reads += 1;
			c.same += 1;
			c.items += (i64)(items.size() / 4);
		}
		if (l_kind[i] == SPLIT_OUT) {
			for (size_t jj = 1; jj < L->uid.size(); jj++) {
				if (L->gap[jj] < GAP) {
					L->holds_add(L->uid[jj]);
				}
			}
		}
		if (take_sync && take_first) {
			_prune_rescued(i, items);
		}
		part(0);
		return;
	}
	if (split_reconcile && (l_kind[i] == SPLIT_IN || l_kind[i] == SPLIT_OUT) && _split_timing(i, L, items, lo, hi)) {
		rw_result = 3;
		n_reconciled += 1;
		if (take_sync && take_first) {
			_prune_rescued(i, items);
		}
		part(0);
		return;
	}
	if (split_quiet && (l_kind[i] == SPLIT_IN || l_kind[i] == SPLIT_OUT)) {
		if ((read_skip_same || !_lane_is(i, items)) && (split_reconcile || !_split_timing(i, L, items, lo, hi))) {
			_sq_lane_bre(i);
		}
	}
	int n = (int)L->uid.size();
	i64 total = read_bound ? L->base.back() + l_len[L->lanes.back()] : -1;
	_ls.P.resize(n);
	_ls.RV.resize(n);
	// (idx: the line's index of each of the read's items that it has; only those are ever looked up.)
	_ls.ridx.reset(items);
	i64 pos = L->f;
	for (int j = 0; j < n; j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		_ls.P[j] = pos;
		if (_ls.ridx.has_uid(L->uid[j])) {
			_ls.ridx.set_pos(L->uid[j], j);
		}
	}
	for (size_t r = 0; r < L->rs.size(); r++) {
		int en = r + 1 < L->rs.size() ? L->rs[r + 1] : n;
		for (int j = L->rs[r]; j < en; j++) {
			_ls.RV[j] = L->rv[r];
		}
	}
	int nl = (int)(items.size() / 4);
	if (corr) {
		// (Correction sizes: the read's items against where the simulation has them on this line, before it is applied.)
		Corr &c = _corr[_win_on && !_lane_in_win(i) ? 1 : 0];
		c.reads += 1;
		c.items += nl;
		for (int k = 0; k < nl; k++) {
			int j = _ls.ridx.find_pos(items[(size_t)k * 4]);
			if (j < 0) {
				c.added += 1;
				continue;
			}
			i64 d = std::llabs(_ls.P[j] - (lo + items[(size_t)k * 4 + 2]));
			int bk = d == 0 ? 0 : (d <= 32 ? 1 : (d <= 128 ? 2 : (d <= 512 ? 3 : (d <= 2048 ? 4 : 5))));
			c.b[bk] += 1;
			if (d > 0) {
				c.moved += 1;
				c.sum += d;
				c.most = std::max<i64>(c.most, d);
			}
		}
		for (int j = 0; j < n; j++) {
			if (_ls.P[j] >= lo && _ls.P[j] < hi && !_ls.ridx.has_uid(L->uid[j])) {
				c.removed += 1;
			}
		}
	}
	part(0);
	if (take_sync && take_first && n > 0) {
		_ls.before = _ls.P;
	}
	_ls.between.clear();
	if (nl > 0 && n > 1) {
		_shift_packed(L, _ls.P, _ls.RV, _ls.ridx, items, lo, hi, _ls.between);
	}
	if (nl > 0 && n > 0) {
		_push_back(L, _ls.P, _ls.RV, _ls.ridx, items, lo, hi, _ls.between);
	}
	part(1);
	_ls.gone_between.assign(n, 0);
	for (int j : _ls.between) {
		_ls.gone_between[j] = 1;
	}
	if (read_conserve && n > 0) {
		if (!take_sync && take_first) {
			_ls.before = _ls.P;
		}
		_ls.denied.clear();
		_rescue(i, L, _ls.P, _ls.RV, _ls.ridx, items, lo, hi, _ls.gone_between, _ls.denied);
		if (take_first) {
			_note_rescued(i, L, _ls.P, _ls.before, lo, hi, _ls.denied, _ls.gone_between, items);
		}
	} else if (take_first) {
		if (take_sync) {
			if (n > 0) {
				_ls.denied.clear();
				_note_rescued(i, L, _ls.P, _ls.before, lo, hi, _ls.denied, _ls.gone_between, items);
			} else {
				_prune_rescued(i, items);
			}
		} else {
			_rescued.erase(i);
		}
	}
	_ls.past.clear();  // (read_bound) carried back (_carry_back)
	if (total >= 0) {
		for (int j = 0; j < n; j++) {
			if (_ls.P[j] > total && !_ls.gone_between[j]) {
				_ls.past.push_back({ L->uid[j], L->itm[j], L->stk[j], _ls.P[j] - total });
			}
		}
	}
	// (read_forward) The items _rescue put out past the line's front: carried on (_carry_forward).
	_ls.fwd.clear();
	_ls.fwd_j.assign(n, 0);
	if (read_forward && read_conserve && lo == 0 && nl > 0) {
		for (int j = 0; j < n; j++) {
			if (_ls.P[j] < 0 && !_ls.gone_between[j] && !_ls.ridx.has_uid(L->uid[j])) {
				_ls.fwd.push_back({ L->uid[j], L->itm[j], L->stk[j], -_ls.P[j] });
				_ls.fwd_j[j] = 1;
			}
		}
	}
	_ls.drop.clear();
	_ls.drop_j.clear();
	_ls.keep.clear();
	_ls.pulled_j.clear();
	for (int j = 0; j < n; j++) {
		i64 q = _ls.P[j];
		if (_ls.fwd_j[j]) {
			continue;  // (in `fwd`)
		}
		if (total >= 0 && q > total && !_ls.gone_between[j]) {
			continue;  // (in `past`, or read)
		}
		if ((q < hi && (q >= lo || (lo == 0 && q < 0))) || _ls.gone_between[j]) {
			_ls.drop.push_back(L->uid[j]);
			if (!_ls.ridx.has_uid(L->uid[j])) {
				_ls.drop_j.push_back(j);
			}
		} else if (!_ls.ridx.has_uid(L->uid[j])) {
			_ls.keep.push_back(j);
		} else {
			_ls.pulled_j.push_back(j);
		}
	}
	_ls.displaced_uid.clear();
	_ls.displaced_itm.clear();
	_ls.displaced_stk.clear();
	for (int dj_idx : _ls.drop_j) {
		if (!_ls.ridx.has_uid(L->uid[dj_idx])) {
			_ls.displaced_uid.push_back(L->uid[dj_idx]);
			_ls.displaced_itm.push_back(L->itm[dj_idx]);
			_ls.displaced_stk.push_back(L->stk[dj_idx]);
		}
	}
	_ls.swapped_drop.clear();
	_ls.U.clear();
	_ls.I.clear();
	_ls.S.clear();
	_ls.Q.clear();
	_ls.V.clear();
	for (int j : _ls.keep) {
		_ls.U.push_back(L->uid[j]);
		_ls.I.push_back(L->itm[j]);
		_ls.S.push_back(L->stk[j]);
		_ls.Q.push_back(_ls.P[j]);
		_ls.V.push_back(_ls.RV[j]);
	}
	part(2);
	// (The line's items not kept leave the uid -> line map; the kept ones are already mapped to this line.)
	{
		_ls.kept_f.assign(n, 0);
		for (int j : _ls.keep) {
			_ls.kept_f[j] = 1;
		}
		for (int j = 0; j < n; j++) {
			if (!_ls.kept_f[j]) {
				_uid_line.erase(L->uid[j]);
			}
		}
	}
	if (splitter_fix && same_line_swap && !_ls.displaced_uid.empty() && !_ls.pulled_j.empty()) {
		for (int j : _ls.pulled_j) {
			i64 u = L->uid[j];
			int k_load = _ls.ridx.find_item_k(u);
			if (k_load < 0) {
				continue;
			}
			i64 new_pos = lo + items[(size_t)k_load * 4 + 2];
			if (std::llabs(_ls.P[j] - new_pos) <= GAP) {
				continue;
			}
			int32_t jit = L->itm[j];
			int32_t jstk = L->stk[j];
			for (size_t di = 0; di < _ls.displaced_uid.size(); di++) {
				i64 du = _ls.displaced_uid[di];
				if (du != 0 && _ls.displaced_itm[di] == jit && _ls.displaced_stk[di] == jstk) {
					_ls.U.push_back(du);
					_ls.I.push_back(jit);
					_ls.S.push_back(jstk);
					_ls.Q.push_back(_ls.P[j]);
					_ls.V.push_back(-1);
					_uid_line[du] = L->id;
					if (L->holds_has(u)) {
						L->holds_erase(u);
						L->holds_add(du);
					} else {
						L->holds_erase(du);
					}
					_swap_num(u, du);
					_ls.displaced_uid[di] = 0;
					_ls.swapped_drop.insert(du);
					break;
				}
			}
		}
	}
	// (--belt-sim-pull-fill hardening: do not vacuum-close unread upstream suffix items across unverified gaps or
	// beyond MAX_SHIFT_PACKED without displaced_uid continuity; only the speed-cut front guard in _shift_packed runs.)
	part(3);
	if (l_kind[i] == SPLIT_OUT) {
		_turns_from_read(i, items);
	}
	for (int k = 0; k < nl; k++) {
		i64 u = items[k * 4];
		auto it = _uid_line.find(u);
		int other = it == _uid_line.end() ? -1 : it->second;
		if (other >= 0 && other != L->id) {
			Line *O = _line(other);
			if (O != nullptr) {
				_materialize(O, tick);
				i64 m = O->find_uid(u);
				bool swapped = false;
				if (m >= 0 && splitter_fix && !_ls.displaced_uid.empty() && !_is_adjacent_line(L, O)) {
					int32_t kitm = (int32_t)items[k * 4 + 1];
					int32_t kstk = (int32_t)items[k * 4 + 3];
					for (size_t di = 0; di < _ls.displaced_uid.size(); di++) {
						i64 du = _ls.displaced_uid[di];
						if (du != 0 && _ls.displaced_itm[di] == kitm && _ls.displaced_stk[di] == kstk) {
							O->uid[(size_t)m] = du;
							if (O->holds_has(u)) {
								O->holds_erase(u);
								O->holds_add(du);
							}
							L->holds_erase(du);
							_rec_set_one(O, (int)m, -1);
							_swap_num(u, du);
							_uid_line[du] = O->id;
							_ls.displaced_uid[di] = 0;
							_ls.swapped_drop.insert(du);
							swapped = true;
							break;
						}
					}
				}
				if (m >= 0 && !swapped) {
					_remove_at(O, (int)m);
				}
				_uid_line.erase(u);
				_touched(O);
			}
		}
		_ls.U.push_back(u);
		_ls.I.push_back((int32_t)items[k * 4 + 1]);
		_ls.S.push_back((int32_t)items[k * 4 + 3]);
		_ls.Q.push_back(lo + items[k * 4 + 2]);
		_ls.V.push_back(-1);
		_uid_line[u] = L->id;
		_fresh.insert(u);
	}
	part(4);
	_ls.crowded.clear();
	_space_out(_ls.U, _ls.I, _ls.S, _ls.Q, _ls.V, total, _ls.past, _ls.crowded);
	part(5);
	_rebuild(L, _ls.U, _ls.I, _ls.S, _ls.Q, _ls.V);
	part(6);
	for (i64 u : _ls.crowded) {
		_uid_line.erase(u);
		_gone(u);
		L->holds_erase(u);
	}
	for (i64 u : _ls.drop) {
		if (!_ls.ridx.has_uid(u)) {
			if (!_ls.swapped_drop.count(u)) {
				_gone(u);
				L->holds_erase(u);
			}
		}
	}
	if (!_ls.past.empty()) {
		_ls.carry.clear();
		for (const Carried &e : _ls.past) {
			L->holds_erase(e.uid);
			if (!_ls.ridx.has_uid(e.uid)) {
				_ls.carry.push_back(e);
			}
		}
		std::sort(_ls.carry.begin(), _ls.carry.end(), [](const Carried &x, const Carried &y) {
			return x.over < y.over || (x.over == y.over && x.uid < y.uid);
		});
		_carry_back(L->lanes.back(), _ls.carry, L->id);
	}
	if (!_ls.fwd.empty()) {
		for (const Carried &e : _ls.fwd) {
			L->holds_erase(e.uid);
		}
		// (The furthest past the exit first: it was in front.)
		std::sort(_ls.fwd.begin(), _ls.fwd.end(), [](const Carried &x, const Carried &y) {
			return x.over > y.over || (x.over == y.over && x.uid < y.uid);
		});
		_carry_forward(L->lanes[0], _ls.fwd);
	}
	if (l_kind[i] == SPLIT_OUT) {
		for (size_t jj = 1; jj < L->uid.size(); jj++) {
			if (L->gap[jj] < GAP) {
				L->holds_add(L->uid[jj]);
			}
		}
	}
	_touched(L);
	if (split_pack_fix && !L->uid.empty()) {
		int nl_p = (int)(items.size() / 4);
		if (nl_p >= 2 && items[(size_t)(nl_p - 1) * 4 + 2] - items[2] <= (i64)(nl_p - 1) * GAP + PACK_SLACK
				&& (i64)nl_p * GAP >= (i64)l_len[i] - GAP) {
			bool is_split_fed = (l_kind[i] == SPLIT_OUT);
			if (!is_split_fed && split_packed && !_sxp.empty() && !L->lanes.empty()) {
				int b_lane = L->lanes.back();
				std::vector<int> chk;
				if (l_kind[b_lane] == SPLIT_OUT) {
					chk.push_back(b_lane);
				}
				for (int fl : l_feeders[b_lane]) {
					if (l_kind[fl] == SPLIT_OUT) {
						chk.push_back(fl);
					}
				}
				std::vector<int> sp_ins;
				for (int so : chk) {
					_split_inputs_of(so, sp_ins);
					for (int sin : sp_ins) {
						Line *SI = _lneg(l_line[sin]);
						if (SI != nullptr && !SI->uid.empty()) {
							bool sm = false;
							if (_packed_for(_unit(l_key[sin]) * 2 + l_sp1[sin], tick, SI->uid[0], sm) >= 0) {
								is_split_fed = true;
								break;
							}
						}
					}
					if (is_split_fed) {
						break;
					}
				}
			}
			if (is_split_fed) {
				int nx0 = l_next[L->lanes[0]];
				bool stop_phantom = nx0 < 0;
				if (!stop_phantom) {
					int ah = _ahead(L, tick);
					if (ah == 1) {
						if (L->f - _ah_new <= GAP || !_batch_reads.count(l_key[nx0])) {
							stop_phantom = true;
						}
					} else if (ah == 2) {
						stop_phantom = true;
					} else {
						int x = nx0;
						i64 walk_off = 0;
						Line *X = nullptr;
						while (x >= 0 && walk_off <= WALK) {
							if (l_off[x] == 1) {
								break;
							}
							Line *C = _lneg(l_line[x]);
							if (C == nullptr) {
								break;
							}
							if (!C->uid.empty()) {
								X = C;
								break;
							}
							walk_off += (i64)l_base[x] + l_len[x];
							x = l_next[C->lanes[0]];
						}
						bool ds_stand = X == nullptr || ((X->mode == 0 || X->pr_v == 0) && L->f - _ah_new <= GAP);
						bool ds_proven_flowing = X != nullptr && X->mode != 0 && X->pr_v > 0
								&& (_batch_reads.count(l_key[nx0]) > 0 || (x >= 0 && _batch_reads.count(l_key[x]) > 0));
						if (ds_stand || !ds_proven_flowing) {
							stop_phantom = true;
						}
					}
				}
				if (stop_phantom) {
					_enter_mode(L, tick, 0, 0);
					_still = true;
					_schedule(L, tick);
				}
			}
		}
	}
	part(7);
}

bool BeltSimNative::_stabilize_packed_read(int i, Line *L, const std::vector<i64> &items, i64 lo, i64 hi) {
	if (verify_exact || L == nullptr) {
		return false;
	}
	int nl = (int)(items.size() / 4);
	if (nl < 2) {
		return false;
	}
	i64 r_itm = items[1];
	i64 r_stk = items[3];
	for (int m = 1; m < nl; m++) {
		if (items[(size_t)m * 4 + 1] != r_itm || items[(size_t)m * 4 + 3] != r_stk) {
			return false;
		}
	}
	i64 r_front = items[2];
	i64 r_back = items[(size_t)(nl - 1) * 4 + 2];
	if (r_back - r_front > (i64)(nl - 1) * GAP + PACK_SLACK) {
		return false;
	}
	if ((i64)nl * GAP < (i64)l_len[i] - GAP) {
		return false;
	}
	std::vector<int> sim_idx;
	sim_idx.reserve((size_t)nl);
	std::vector<i64> pos_sim;
	pos_sim.reserve((size_t)nl);
	i64 pos = L->f;
	for (int j = 0; j < (int)L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		if (pos < lo) {
			continue;
		}
		if (pos >= hi) {
			break;
		}
		if ((i64)L->itm[j] != r_itm || (i64)L->stk[j] != r_stk) {
			return false;
		}
		sim_idx.push_back(j);
		pos_sim.push_back(pos);
	}
	int c = (int)sim_idx.size();
	if (c != nl) {
		return false;
	}
	if (pos_sim.back() - pos_sim[0] > (i64)(c - 1) * GAP + PACK_SLACK) {
		return false;
	}
	for (int m = 0; m < c; m++) {
		if (pos_sim[m] != lo + items[(size_t)m * 4 + 2]) {
			return false;
		}
	}
	std::unordered_set<i64> seen_new;
	seen_new.reserve((size_t)c * 2);
	for (int m = 0; m < c; m++) {
		i64 nu = items[(size_t)m * 4];
		if (!seen_new.insert(nu).second) {
			return false;
		}
		auto uf = _uid_line.find(nu);
		if (uf != _uid_line.end() && (uf->second != L->id || L->find_uid(nu) < 0)) {
			return false;
		}
	}
	std::vector<i64> pre_uid = L->uid;
	for (int m = 0; m < c; m++) {
		int j = sim_idx[m];
		i64 ou = L->uid[j];
		i64 nu = items[(size_t)m * 4];
		if (ou != nu) {
			auto uf = _uid_line.find(nu);
			if (uf != _uid_line.end()) {
				i64 oj = L->find_uid(nu);
				L->uid[j] = nu;
				L->uid[(size_t)oj] = ou;
				bool ho = L->holds_has(ou), hn = L->holds_has(nu);
				if (ho != hn) {
					if (ho) {
						L->holds_erase(ou);
						L->holds_add(nu);
					} else {
						L->holds_erase(nu);
						L->holds_add(ou);
					}
				}
				_swap_num(ou, nu);
			} else {
				_uid_line.erase(ou);
				_uid_line[nu] = L->id;
				L->uid[j] = nu;
				if (L->holds_has(ou)) {
					L->holds_erase(ou);
					L->holds_add(nu);
				}
				_swap_num(ou, nu);
			}
		}
	}
	for (int m = 0; m < c; m++) {
		i64 ou = pre_uid[sim_idx[m]];
		if (!_uid_line.count(ou)) {
			_gone(ou, 1);
		}
	}
	int un = (int)L->uid.size();
	i64 pos_k = L->f;
	for (int k = 0; k < un; k++) {
		if (k > 0) {
			pos_k += L->gap[k];
		}
		if (L->uid[k] == pre_uid[k]) {
			continue;
		}
		int r = _rec_index(L, k);
		int old_rv = (r >= 0 && r < (int)L->rv.size()) ? L->rv[r] : -1;
		_rec_set_one(L, k, -1);
		if (old_rv >= 0) {
			int v_k = (L->mode == 0 || (L->mode == 2 && k < (int)L->ck)) ? 0 : (int)L->s;
			int li = _lane_at(L, pos_k);
			_emit_one(L->uid[k], L->itm[k], L->stk[k], L->lanes[li], pos_k - L->base[li], tick, v_k, pos_k);
			_rec_set_one(L, k, v_k);
		}
	}
	for (int m = 0; m < c; m++) {
		_fresh.insert(items[(size_t)m * 4]);
	}
	n_same += 1;
	return true;
}

// (_apply_load, read_forward) Items a read of lane l0, its line's first, left past its exit (the furthest
// first): in the game they went on. Across a splitter into the output its turn says where there is room,
// else the other; into a plain next lane behind its hindmost item. Else they go (belt_sim.gd's
// _carry_forward).
void BeltSimNative::_carry_forward(int l0, const std::vector<Carried> &ex) {
	int nx = l_next[l0];
	Splitter *sp = nullptr;
	if (l_kind[l0] == SPLIT_IN) {
		auto it = _splitters.find(_unit(l_key[l0]));
		if (it != _splitters.end()) {
			sp = &it->second;
		}
	}
	for (const Carried &e : ex) {
		bool ok = false;
		if (sp != nullptr) {
			ok = _forward_split(sp, l0, e.uid, e.item, e.stack, e.over);
		} else if (l_side[l0] < 0 && nx >= 0 && l_line[nx] >= 0 && _lneg(l_line[nx]) != nullptr) {
			Line *X = _lneg(l_line[nx]);
			_materialize(X, tick);
			i64 en = (i64)l_base[nx] + l_len[nx];
			i64 at = en - e.over;
			if (!X->uid.empty()) {
				at = maxi(at, X->f + X->span + GAP);
			}
			if (at < en) {
				int jj = _insert(X, at, e.uid, e.item, e.stack, -1);
				if (jj == (int)X->uid.size() - 1) {
					X->bp = at;
					X->bp_tick = tick;
				}
				_wake(X);
				_promise(X, tick);
				ok = true;
			}
		}
		if (ok) {
			n_forward += 1;
		} else {
			_uid_line.erase(e.uid);
			_gone(e.uid);
			n_forward_gone += 1;
		}
	}
}

// (_carry_forward) An item `over` past splitter input l0's exit goes into an output as _split_put would
// put it, held by nothing: the game made the crossing (belt_sim.gd's _forward_split).
bool BeltSimNative::_forward_split(Splitter *sp, int l0, i64 uid, i64 item, i64 stk, i64 over) {
	int half = l_sp0[l0];
	int side = l_sp1[l0];
	int tries[2];
	int nt = 0;
	if (sp->filter != 0) {
		int fh = sp->out_prio >= 0 ? sp->out_prio : 0;
		tries[nt++] = sp->outs[(item == sp->filter ? fh : 1 - fh) * 2 + side];
	} else if (sp->out_prio >= 0) {
		tries[nt++] = sp->outs[sp->out_prio * 2 + side];
		tries[nt++] = sp->outs[(1 - sp->out_prio) * 2 + side];
	} else {
		int tt = (int)maxi(sp->out_turn[side], 0);
		tries[nt++] = sp->outs[tt * 2 + side];
		tries[nt++] = sp->outs[(1 - tt) * 2 + side];
	}
	for (int ti = 0; ti < nt; ti++) {
		int o = tries[ti];
		if (o < 0 || l_line[o] < 0) {
			continue;
		}
		Line *X = _lneg(l_line[o]);
		if (X == nullptr) {
			continue;
		}
		_materialize(X, tick);
		i64 olen = l_len[o];
		i64 at = maxi(olen - SPLIT_BUFFER - over, (i64)0);
		if (!X->uid.empty()) {
			at = maxi(at, X->f + X->span - l_base[o] + GAP);
		}
		if (at >= olen) {
			continue;
		}
		int jj = _insert(X, l_base[o] + at, uid, item, stk, -1);
		if (jj == (int)X->uid.size() - 1) {
			X->bp = l_base[o] + at;
			X->bp_tick = tick;
		}
		sp->crossed += 1;
		_side_x[sp->unit * 2 + side] = tick;
		_side_in[sp->unit * 2 + side] = half;
		sp->out_turn[side] = 1 - (o == sp->outs[side] ? 0 : 1);
		sp->in_turn[side] = 1 - half;
		_wake(X);
		_promise(X, tick);
		return true;
	}
	return false;
}

// (_apply_load, read_conserve) The items the line has in the read lane that the read hasn't: those behind
// the read's items in the line's order (all, when none of them is in the line) go out of the lane behind
// it, those ahead of them out of it in front, in their order (belt_sim.gd's _rescue).
// (rescue_seen) Items it may not put back (_may_rescue) go: marked in `skip` (the read's gone between its own).
void BeltSimNative::_rescue(int i, Line *L, std::vector<i64> &P, std::vector<int32_t> &RV, const ReadIdx &idx,
		const std::vector<i64> &items, i64 lo, i64 hi, std::vector<uint8_t> &skip, std::vector<int> &out_denied) {
	out_denied.clear();
	int nl = (int)(items.size() / 4);
	int n = (int)L->uid.size();
	int rmin = n;
	int rmax = -1;
	for (int k = 0; k < nl; k++) {
		int p = idx.find_pos(items[k * 4]);
		if (p >= 0) {
			rmin = std::min(rmin, p);
			rmax = std::max(rmax, p);
		}
	}
	_ls.ahead.clear();
	i64 r = 0;
	// (rescue_seen) The lanes they would go into: behind, the lane after this one in the line or the last's
	// one feeder; ahead, the lane before it or the first's next.
	int to_back = -1;
	int to_front = -1;
	if (rescue_seen) {
		int last = L->lanes.back();
		if (hi < (i64)L->base.back() + l_len[last]) {
			to_back = L->lanes[_lane_at(L, hi)];
		} else if (l_feeders[last].size() == 1) {
			to_back = l_feeders[last][0];
		}
		if (lo > 0) {
			to_front = L->lanes[_lane_at(L, lo - 1)];
		} else if (l_kind[i] != SPLIT_IN && l_side[i] < 0) {
			to_front = l_next[i];
		}
	}
	i64 front_pos = nl > 0 ? (lo + items[2]) : lo;
	for (int j = 0; j < n; j++) {
		i64 q = P[j];
		if (skip[j] || idx.has_uid(L->uid[j]) || !(q < hi && (q >= lo || (lo == 0 && q < 0)))) {
			continue;
		}
		if (rmax < 0 || j > rmax) {
			i64 at = std::max(q, hi + r);
			if (rescue_seen && !_may_rescue(L->uid[j], L, to_back, at, true, nl == 0, l_step[i])) {
				skip[j] = 1;
				out_denied.push_back(j);
				n_rescue_denied += 1;
				continue;
			}
			P[j] = at;
			RV[j] = -1;
			r += 1;
			if (rescue_seen) {
				_strikes[L->uid[j]] += 1;
			}
		} else if (j < rmin && nl > 0) {
			if (rescue_seen) {
				i64 at_fwd = -1;
				if (take_sync) {
					if (to_front < 0 && (splitter_fix || l_kind[i] != SPLIT_IN)) {
						skip[j] = 1;
						out_denied.push_back(j);
						n_rescue_denied += 1;
						continue;
					}
					at_fwd = lo > 0 ? std::min(q, std::min(front_pos - GAP, lo - 1)) : 0;
				}
				if (!_may_rescue(L->uid[j], L, to_front, at_fwd, false, false, l_step[i])) {
					skip[j] = 1;
					out_denied.push_back(j);
					n_rescue_denied += 1;
					continue;
				}
				_strikes[L->uid[j]] += 1;
			}
			_ls.ahead.push_back(j);
		}
	}
	if (_ls.ahead.empty()) {
		return;
	}
	i64 front = lo + items[2];
	i64 m = (i64)_ls.ahead.size();
	for (i64 x = 0; x < m; x++) {
		int j = _ls.ahead[x];
		i64 t = std::min(front - GAP * (m - x), lo - 1 - GAP * (m - 1 - x));
		if (t < P[j]) {
			P[j] = t;
			RV[j] = -1;
		}
	}
}

// When none of a read's items are on the lane's line and some are on another (the simulation ran them
// on ahead), the items the line has in the lane are pushed back behind the read's last item and out of
// the lane, with the packed run behind them, rather than dropped (belt_sim.gd's _push_back).
void BeltSimNative::_push_back(Line *L, std::vector<i64> &P, std::vector<int32_t> &RV,
		const ReadIdx &idx, const std::vector<i64> &items, i64 lo, i64 hi, std::vector<int> &out_between) {
	int nl = (int)(items.size() / 4);
	int pulled = 0;
	i64 back = lo;
	for (int k = 0; k < nl; k++) {
		i64 u = items[k * 4];
		int pos_j = idx.find_pos(u);
		if (pos_j >= 0) {
			return;
		}
		auto it = _uid_line.find(u);
		if (it != _uid_line.end() && it->second >= 0 && it->second != L->id) {
			pulled += 1;
		}
		back = std::max(back, lo + items[k * 4 + 2]);
	}
	if (pulled == 0) {
		return;
	}
	_ls.pb_moved.clear();
	i64 prev = back;
	bool started = false;
	int n = (int)L->uid.size();
	for (int j = 0; j < n; j++) {
		i64 q = P[j];
		bool inside = q < hi && (q >= lo || (lo == 0 && q < 0));
		if (!started) {
			if (!inside) {
				continue;
			}
			started = true;
		}
		if (_fresh.count(L->uid[j])) {
			for (int m = (int)_ls.pb_moved.size() - 1; m >= 0; m--) {
				if (P[_ls.pb_moved[m]] + GAP <= P[j]) {
					break;
				}
				out_between.push_back(_ls.pb_moved[m]);
			}
			return;
		}
		i64 np = std::max(q, prev + GAP);
		if (inside) {
			np = std::max(np, hi);
		}
		if (np == q) {
			break;
		}
		P[j] = np;
		RV[j] = -1;
		prev = np;
		_ls.pb_moved.push_back(j);
		n_shifted += 1;
	}
}

// A read of a splitter's output with an item the simulation still had on one of that splitter's inputs
// sets the side's turns as that crossing did (belt_sim.gd's _turns_from_read).
void BeltSimNative::_turns_from_read(int o, const std::vector<i64> &items) {
	auto it = _splitters.find(_unit(l_key[o]));
	if (it == _splitters.end()) {
		return;
	}
	Splitter &sp = it->second;
	int oi = -1;
	for (int k = 0; k < 4; k++) {
		if (sp.outs[k] == o) {
			oi = k;
			break;
		}
	}
	if (oi < 0) {
		return;
	}
	i64 best = -1;
	int best_half = -1;
	std::vector<int> other;
	int x0 = sp.outs[(1 - oi / 2) * 2 + oi % 2];
	if (read_bound) {
		for (int n = 0; n < TURN_FOLLOW; n++) {
			if (x0 < 0 || std::find(other.begin(), other.end(), x0) != other.end()) {
				break;
			}
			other.push_back(x0);
			x0 = l_next[x0];
		}
	}
	int nl = (int)(items.size() / 4);
	for (int k = 0; k < nl; k++) {
		i64 u = items[k * 4];
		auto ul = _uid_line.find(u);
		if (ul == _uid_line.end() || ul->second < 0 || ul->second == l_line[o]) {
			continue;
		}
		Line *O = _line(ul->second);
		if (O == nullptr) {
			continue;
		}
		_materialize(O, tick);
		i64 m = O->find_uid(u);
		if (m < 0) {
			continue;
		}
		i64 q = O->f;
		for (i64 x = 1; x <= m; x++) {
			q += O->gap[x];
		}
		int lane = O->lanes[_lane_at(O, q)];
		int half = -1;
		if (l_kind[lane] == SPLIT_IN && _unit(l_key[lane]) == sp.unit) {
			half = l_sp0[lane];
		} else if (std::find(other.begin(), other.end(), lane) != other.end()) {
			half = 2;  // (crossed into the other output: the input not known)
		} else {
			continue;
		}
		i64 p = items[k * 4 + 2];
		if (p > best) {
			best = p;
			best_half = half;
		}
	}
	if (best_half < 0) {
		return;
	}
	if (best_half < 2) {
		sp.in_turn[oi % 2] = 1 - best_half;
	}
	sp.out_turn[oi % 2] = 1 - oi / 2;
}

// No two items closer than a gap after a read (belt_sim.gd's _space_out): items a read set this tick
// stay; any other item closer than a gap behind the one in front goes back to a gap behind it, unless
// that brings it within a gap of a fixed item behind: then it goes. Returns the items that go.
void BeltSimNative::_space_out(std::vector<i64> &U, std::vector<int32_t> &I, std::vector<int32_t> &S,
		std::vector<i64> &Q, std::vector<int32_t> &V, i64 bound, std::vector<Carried> &past,
		std::vector<i64> &out_crowded) {
	int n = (int)U.size();
	out_crowded.clear();
	if (n < 2) {
		return;
	}
	_ls.so_order.resize(n);
	for (int k = 0; k < n; k++) {
		_ls.so_order[k] = k;
	}
	std::sort(_ls.so_order.begin(), _ls.so_order.end(), [&](int x, int y) { return Q[x] < Q[y] || (Q[x] == Q[y] && U[x] < U[y]); });
	_ls.so_nf.resize(n);
	i64 f = i64(1) << 30;
	for (int r = n - 1; r >= 0; r--) {
		_ls.so_nf[r] = f;
		if (_fresh.count(U[_ls.so_order[r]])) {
			f = Q[_ls.so_order[r]];
		}
	}
	_ls.so_gone.assign(n, 0);
	bool any = false;
	bool have = false;
	i64 prev = 0;
	for (int r = 0; r < n; r++) {
		int o = _ls.so_order[r];
		if (_fresh.count(U[o])) {
			prev = Q[o];
			have = true;
			continue;
		}
		if (have && Q[o] < prev + GAP) {
			i64 np = prev + GAP;
			if (np + GAP > _ls.so_nf[r]) {
				_ls.so_gone[o] = 1;
				any = true;
				out_crowded.push_back(U[o]);
				continue;
			}
			if (bound >= 0 && np > bound) {
				_ls.so_gone[o] = 1;  // (carried back: _carry_back)
				any = true;
				past.push_back({ U[o], I[o], S[o], np - bound });
				continue;
			}
			Q[o] = np;
			V[o] = -1;
		}
		prev = Q[o];
		have = true;
	}
	if (!any) {
		return;
	}
	int w = 0;
	for (int k = 0; k < n; k++) {
		if (_ls.so_gone[k]) {
			continue;
		}
		U[w] = U[k];
		I[w] = I[k];
		S[w] = S[k];
		Q[w] = Q[k];
		V[w] = V[k];
		w++;
	}
	U.resize(w);
	I.resize(w);
	S.resize(w);
	Q.resize(w);
	V.resize(w);
}

// Items a read leaves past the back end of lane z's line go back onto the feeder's line in front of its
// own items (which go back to a gap behind them as far as needed), on up to CARRY_HOPS lines; past a
// splitter's output onto the input on that side with more room, its turns put back; else they go
// (belt_sim.gd's _carry_back).
void BeltSimNative::_carry_back(int z, std::vector<Carried> &ex, int origin) {
	std::unordered_set<int> seen = { origin };
	int hops = 0;
	while (!ex.empty()) {
		int f = -1;
		i64 add = 0;
		bool split = false;
		if (hops < (read_conserve ? CARRY_HOPS_CONSERVE : CARRY_HOPS)) {
			const std::vector<int> &fe = l_feeders[z];
			if (fe.size() == 1) {
				f = fe[0];
			} else if (fe.empty() && l_kind[z] == SPLIT_OUT) {
				f = _carry_input(z);
				add = SPLIT_BUFFER;
				split = true;
			}
		}
		Line *F = nullptr;
		if (f >= 0 && l_line[f] >= 0) {
			F = _line(l_line[f]);
			if (F == nullptr || seen.count(F->id) || F->lanes[0] != f || F->off) {
				F = nullptr;
			}
		}
		if (F == nullptr) {
			for (const Carried &e : ex) {
				_uid_line.erase(e.uid);
				_gone(e.uid);
				n_past_back += 1;
			}
			return;
		}
		if (split) {
			auto it = _splitters.find(_unit(l_key[z]));
			if (it != _splitters.end()) {
				Splitter &sp = it->second;
				int oi = -1;
				for (int k = 0; k < 4; k++) {
					if (sp.outs[k] == z) {
						oi = k;
						break;
					}
				}
				if (oi >= 0 && sp.out_prio < 0 && sp.filter == 0) {
					sp.out_turn[oi % 2] = oi / 2;
				}
				if (oi >= 0 && sp.in_prio < 0) {
					sp.in_turn[oi % 2] = l_sp0[f];
				}
			}
		}
		seen.insert(F->id);
		hops += 1;
		_materialize(F, tick);
		i64 ftotal = F->base.back() + l_len[F->lanes.back()];
		std::vector<i64> U, Q;
		std::vector<int32_t> I, S, V;
		std::vector<uint8_t> fresh;
		for (const Carried &e : ex) {
			U.push_back(e.uid);
			I.push_back(e.item);
			S.push_back(e.stack);
			Q.push_back(e.over + add);
			V.push_back(-1);
			fresh.push_back(0);
		}
		i64 pos = F->f;
		size_t r = 0;
		for (size_t j = 0; j < F->uid.size(); j++) {
			if (j > 0) {
				pos += F->gap[j];
			}
			while (r + 1 < F->rs.size() && F->rs[r + 1] <= (int32_t)j) {
				r += 1;
			}
			U.push_back(F->uid[j]);
			I.push_back(F->itm[j]);
			S.push_back(F->stk[j]);
			Q.push_back(pos);
			V.push_back(F->rv[r]);
			fresh.push_back(_fresh.count(F->uid[j]) ? 1 : 0);
		}
		int m = (int)U.size();
		std::vector<i64> nf(m);
		i64 fpos = i64(1) << 30;
		for (int x = m - 1; x >= 0; x--) {
			nf[x] = fpos;
			if (fresh[x]) {
				fpos = Q[x];
			}
		}
		std::vector<uint8_t> keep(m, 1);
		bool have = false;
		i64 prev = 0;
		for (int x = 0; x < m; x++) {
			if (!fresh[x]) {
				i64 q = Q[x];
				if (have && q < prev + GAP) {
					q = prev + GAP;
				}
				if (q + GAP > nf[x]) {
					keep[x] = 0;
					continue;
				}
				if (q != Q[x]) {
					Q[x] = q;
					V[x] = -1;
				}
			}
			prev = Q[x];
			have = true;
		}
		std::vector<Carried> nex;
		std::vector<i64> KU, KQ;
		std::vector<int32_t> KI, KS, KV;
		for (int x = 0; x < m; x++) {
			if (!keep[x]) {
				_uid_line.erase(U[x]);
				_gone(U[x]);
				F->holds_erase(U[x]);
				n_past_back += 1;
			} else if (Q[x] > ftotal) {
				_uid_line.erase(U[x]);
				F->holds_erase(U[x]);
				nex.push_back({ U[x], I[x], S[x], Q[x] - ftotal });
			} else {
				KU.push_back(U[x]);
				KI.push_back(I[x]);
				KS.push_back(S[x]);
				KQ.push_back(Q[x]);
				KV.push_back(V[x]);
				_uid_line[U[x]] = F->id;
			}
		}
		_rebuild(F, KU, KI, KS, KQ, KV);
		_touched(F);
		n_carried += (i64)ex.size();
		ex.swap(nex);
		z = F->lanes.back();
	}
}

// (_carry_back) Of the inputs on a splitter output's side, the one with more room in front.
int BeltSimNative::_carry_input(int o) {
	std::vector<int> ins;
	_split_inputs_of(o, ins);
	int best = -1;
	i64 room = -1;
	bool fed = false;
	if (read_conserve) {
		for (int x : ins) {
			if (!l_feeders[x].empty() || !l_sideins[x].empty()) {
				fed = true;
			}
		}
	}
	for (int x : ins) {
		if (l_line[x] < 0) {
			continue;
		}
		if (fed && l_feeders[x].empty() && l_sideins[x].empty()) {
			continue;  // (an input nothing feeds: none of the game's items came from it)
		}
		Line *X = _line(l_line[x]);
		if (X == nullptr) {
			continue;
		}
		_materialize(X, tick);
		i64 fr = X->uid.empty() ? (i64(1) << 30) : X->f;
		if (fr > room) {
			room = fr;
			best = x;
		}
	}
	return best;
}

i64 BeltSimNative::_stays_at(const std::vector<i64> &P, const std::vector<uint8_t> &has_gp, const std::vector<i64> &gp, int j,
		i64 lo, i64 hi) const {
	if (has_gp[j]) {
		return gp[j];
	}
	if (P[j] < hi && (P[j] >= lo || (lo == 0 && P[j] < 0))) {
		return FAR;
	}
	return P[j];
}

void BeltSimNative::_shift_packed(Line *L, std::vector<i64> &P, std::vector<int32_t> &RV,
		const ReadIdx &idx, const std::vector<i64> &items, i64 lo, i64 hi, std::vector<int> &out_between) {
	int nl = (int)(items.size() / 4);
	int n = (int)L->uid.size();
	_ls.sp_has_gp.assign(n, 0);
	_ls.sp_gp.resize(n);
	_ls.sp_has_dj.assign(n, 0);
	_ls.sp_dj.resize(n);
	_ls.sp_cnt.clear();  // (in first-seen order, as belt_sim.gd's Dictionary)
	for (int k = 0; k < nl; k++) {
		int j = idx.find_pos(items[k * 4]);
		if (j < 0) {
			continue;
		}
		_ls.sp_has_gp[j] = 1;
		_ls.sp_gp[j] = lo + items[k * 4 + 2];
		if (_fresh.count(items[k * 4])) {
			continue;
		}
		i64 d = lo + items[k * 4 + 2] - P[j];
		_ls.sp_has_dj[j] = 1;
		_ls.sp_dj[j] = d;
		bool found = false;
		for (auto &c : _ls.sp_cnt) {
			if (c.first == d) {
				c.second += 1;
				found = true;
				break;
			}
		}
		if (!found) {
			_ls.sp_cnt.push_back({ d, 1 });
		}
	}
	i64 d = 0;
	int best = 0;
	for (auto &c : _ls.sp_cnt) {
		if (splitter_fix && std::llabs(c.first) > MAX_SHIFT_PACKED) {
			continue;
		}
		if (c.second > best || (c.second == best && std::llabs(c.first) < std::llabs(d))) {
			best = c.second;
			d = c.first;
		}
	}
	if (best == 0) {
		return;
	}
	int a = n;
	int b = -1;
	for (int j = 0; j < n; j++) {
		if (_ls.sp_has_dj[j] && _ls.sp_dj[j] == d) {
			a = std::min(a, j);
			b = std::max(b, j);
		}
	}
	if (!splitter_fix || b - a <= nl + 2) {
		for (int j = a + 1; j < b; j++) {
			if (!_ls.sp_has_gp[j]) {
				out_between.push_back(j);
			}
		}
	}
	if (d == 0) {
		return;
	}
	if (packed_stabilize && L->mode == 0 && d % GAP == 0 && a < n) {
		bool all_one_packed = true;
		int32_t k_itm = -1;
		int32_t k_stk = -1;
		int cnt_hi = 0;
		for (int jj = 0; jj < n && P[jj] < hi; jj++) {
			if (P[jj] < lo) {
				continue;
			}
			if (cnt_hi == 0) {
				k_itm = L->itm[jj];
				k_stk = L->stk[jj];
			} else if (L->itm[jj] != k_itm || L->stk[jj] != k_stk || P[jj] - P[jj - 1] > GAP + PACK_SLACK) {
				all_one_packed = false;
				break;
			}
			cnt_hi += 1;
		}
		if (all_one_packed && cnt_hi >= 2 && (i64)cnt_hi * GAP >= (hi - lo) - GAP) {
			return;
		}
	}
	auto is_d = [&](int j) {
		return _ls.sp_has_dj[j] && _ls.sp_dj[j] == d;
	};
	bool cut_speed = false;
	if (pull_fill && !L->lanes.empty()) {
		int f0 = L->lanes[0];
		int nx = l_next[f0];
		if (nx >= 0 && l_alive[nx] == 1 && l_kind[f0] <= UG_HIDDEN && l_kind[nx] <= UG_HIDDEN
				&& l_step[f0] != l_step[nx]) {
			cut_speed = true;
		}
	}
	// In front.
	_ls.sp_front.clear();
	i64 prev = P[a];
	int j = a - 1;
	while (j >= 0) {
		if (is_d(j)) {
			prev = P[j];
			j -= 1;
			continue;
		}
		if (_ls.sp_has_gp[j] || _fresh.count(L->uid[j])) {
			break;
		}
		if (cut_speed && ((d > 0 && P[j] < 0) || (d < 0 && P[j] + d < 0))) {
			break;
		}
		i64 np = P[j] + d;
		if (np < hi && (np >= lo || lo == 0)) {
			// The game hasn't it where the move puts it: if it lies outside the lane it goes too (shift_keep:
			// the run ends at it, and it stays).
			if (_stays_at(P, _ls.sp_has_gp, _ls.sp_gp, j, lo, hi) == FAR || shift_keep) {
				break;
			}
			out_between.push_back(j);
			j -= 1;
			continue;
		}
		if (prev - P[j] <= GAP + PACK_SLACK || (d < 0 && prev + d - P[j] < GAP)) {
			_ls.sp_front.push_back(j);
			prev = P[j];
			j -= 1;
		} else {
			break;
		}
	}
	i64 df = d;
	if (!_ls.sp_front.empty() && j >= 0) {
		i64 sp = _stays_at(P, _ls.sp_has_gp, _ls.sp_gp, j, lo, hi);
		if (sp != FAR && d < 0) {
			df = std::min(std::max(d, sp + GAP - P[_ls.sp_front.back()]), (i64)0);
		}
	}
	if (df != 0) {
		for (int f : _ls.sp_front) {
			P[f] += df;
			RV[f] = -1;
		}
	}
	// Behind.
	_ls.sp_back.clear();
	prev = P[b];
	j = b + 1;
	while (j < n) {
		if (is_d(j)) {
			prev = P[j];
			j += 1;
			continue;
		}
		if (_ls.sp_has_gp[j] || _fresh.count(L->uid[j])) {
			break;
		}
		i64 np = P[j] + d;
		if (np < hi && (np >= lo || lo == 0)) {
			if (_stays_at(P, _ls.sp_has_gp, _ls.sp_gp, j, lo, hi) == FAR || shift_keep) {
				break;
			}
			out_between.push_back(j);
			j += 1;
			continue;
		}
		if (P[j] - prev <= GAP + PACK_SLACK || (d > 0 && P[j] - prev - d < GAP)) {
			_ls.sp_back.push_back(j);
			prev = P[j];
			j += 1;
		} else {
			break;
		}
	}
	i64 db = d;
	if (!_ls.sp_back.empty() && j < n) {
		i64 sp = _stays_at(P, _ls.sp_has_gp, _ls.sp_gp, j, lo, hi);
		if (sp != FAR && d > 0) {
			db = std::max(std::min(d, sp - GAP - P[_ls.sp_back.back()]), (i64)0);
		}
	}
	if (db != 0) {
		for (int f : _ls.sp_back) {
			P[f] += db;
			RV[f] = -1;
		}
	}
	n_shifted += (i64)(_ls.sp_front.size() + _ls.sp_back.size());
}

// A line's items set anew from parallel arrays (any order), records kept per item.
void BeltSimNative::_rebuild(Line *L, std::vector<i64> &U, std::vector<int32_t> &I, std::vector<int32_t> &S,
		std::vector<i64> &Q, std::vector<int32_t> &V) {
	int n = (int)U.size();
	L->sg = true;
	_ls.rb_order.resize(n);
	for (int k = 0; k < n; k++) {
		_ls.rb_order[k] = k;
	}
	std::sort(_ls.rb_order.begin(), _ls.rb_order.end(), [&](int x, int y) { return Q[x] < Q[y] || (Q[x] == Q[y] && U[x] < U[y]); });
	L->uid.clear();
	L->itm.clear();
	L->stk.clear();
	L->gap.clear();
	L->rs.clear();
	L->rv.clear();
	L->span = 0;
	L->lp = 1;
	L->lp2_from = i64(1) << 30;
	if (L->mode == 2) {
		L->mode = 0;
	}
	i64 last = 0;
	for (int k = 0; k < n; k++) {
		int o = _ls.rb_order[k];
		L->uid.push_back(U[o]);
		L->itm.push_back(I[o]);
		L->stk.push_back(S[o]);
		if (k == 0) {
			L->f = Q[o];
			L->gap.push_back(0);
		} else {
			L->gap.push_back((int32_t)(Q[o] - last));
			L->span += Q[o] - last;
		}
		last = Q[o];
		if (L->rv.empty() || L->rv.back() != V[o]) {
			L->rs.push_back(k);
			L->rv.push_back(V[o]);
		}
	}
	_number_all(L);
}

void BeltSimNative::_apply_check(i64 key, i64 count, i64 front, i64 back, i64 front_uid, i64 back_uid) {
	_relink();
	int i = _lane_index(key);
	if (i < 0) {
		return;
	}
	Line *L = _lneg(l_line[i]);
	if (L == nullptr) {
		return;
	}
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	_materialize(L, tick);
	i64 pos = L->f;
	i64 c = 0, f = -1, b = -1, fu = 0, bu = 0;
	int first_j = -1, last_j = -1;
	bool same_kind = true;
	int32_t first_itm = 0, first_stk = 0;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		if (pos >= hi) {
			break;
		}
		if (pos >= lo || (lo == 0 && pos < 0)) {
			if (c == 0) {
				f = pos - lo;
				fu = L->uid[j];
				first_j = (int)j;
				first_itm = L->itm[j];
				first_stk = L->stk[j];
			} else if (L->itm[j] != first_itm || L->stk[j] != first_stk) {
				same_kind = false;
			}
			b = pos - lo;
			bu = L->uid[j];
			last_j = (int)j;
			c += 1;
		}
	}
	if (!_ldr.empty() && front_uid != 0 && c == count && f == front && b == back && (fu >= LDR_UID0 || bu >= LDR_UID0)) {
		_ldr_check_ids(fu, front_uid, bu, back_uid);
		if (fu >= LDR_UID0 && fu < DROP_OWN_UID0 && !_uid_line.count(fu)) {
			fu = front_uid;
		}
		if (bu >= LDR_UID0 && bu < DROP_OWN_UID0 && !_uid_line.count(bu)) {
			bu = back_uid;
		}
	}
	if (verify_hand && !_hsw_prov.empty() && front_uid != 0 && c == count && f == front && b == back && (fu >= HSW_UID0 || bu >= HSW_UID0)) {
		_hsw_check_ids(fu, front_uid, bu, back_uid, first_j, last_j);
	}
	// (A packed lane a whole gap off has the same count, front and back: its items' ids tell.)
	bool mismatch = c != count || f != front || b != back || (front_uid != 0 && (fu != front_uid || bu != back_uid));
	if (!verify_exact && splitter_fix && mismatch && c == count && c >= 2 && same_kind && (b - f <= (c - 1) * GAP + L->s * 2) && (back - front <= (count - 1) * GAP + L->s * 2)) {
		i64 tol = c * GAP >= l_len[i] ? GAP : L->s * 2;
		if (std::llabs(f - front) <= tol && std::llabs(b - back) <= tol) {
			if (_fed_by_splitter(L) || (!pc_splitter_only && (f != front || b != back))) {
				mismatch = false;
			}
		}
	}
	if (mismatch && _is_load_held(L, tick)) {
		mismatch = false;
	}
	if (!mismatch && (count == 0 || c == count)) {
		_mark_snap(key);
	}
	if (mismatch) {
		out_mismatch.push_back(key);
		out_mismatch_n.push_back(c != count ? (c == 0 ? 2 : 1) : 0);
		if (split_quiet && (l_kind[i] == SPLIT_IN || l_kind[i] == SPLIT_OUT)) {
			_sq_lane_bre(i);
		}
	} else if (take_sync && rescue_seen && read_conserve && count == 0 && c == 0) {
		i64 rt = _read_t >= 0 ? _read_t : tick;
		if (rt > l_seen[i]) {
			l_seen[i] = rt;
		}
		if (rt > l_empty[i]) {
			l_empty[i] = rt;
		}
	} else if (take_sync && rescue_seen && read_conserve && count > 0) {
		i64 rt = _read_t >= 0 ? _read_t : tick;
		if (rt >= l_empty[i]) {
			l_empty[i] = -1;
		}
	}
}

void BeltSimNative::_apply_off(i64 unit, bool off) {
	_marking = "set_off";
	if (off) {
		_units_off.insert(unit);
	} else {
		_units_off.erase(unit);
	}
	for (int line = 1; line < 9; line++) {
		int i = _lane_index(unit * 8 + line);
		if (i >= 0 && (l_off[i] == 1) != off) {
			l_off[i] = off ? 1 : 0;
			// (No link changes: only the lines round it are made again.)
			_relines.add(i);
			_dirty_any = true;
		}
	}
}

// ======================================================================== lanes and topology

int BeltSimNative::_lane_index(i64 key) const {
	auto it = _key_idx.find(key);
	return it == _key_idx.end() ? -1 : it->second;
}

int BeltSimNative::_new_lane() {
	if (!_free_lanes.empty()) {
		int i = _free_lanes.back();
		_free_lanes.pop_back();
		l_xnext[i] = 0;
		l_off[i] = 0;
		l_run[i] = -1;
		l_base[i] = 0;
		l_lpos[i] = -1;
		l_load_tick[i] = -1;
		return i;
	}
	int i = (int)l_key.size();
	l_key.push_back(0);
	l_seq.push_back(0);
	l_xnext.push_back(0);
	l_kind.push_back(0);
	l_len.push_back(0);
	l_step.push_back(0);
	l_extra.push_back(0);
	l_x0.push_back(0);
	l_y0.push_back(0);
	l_x1.push_back(0);
	l_y1.push_back(0);
	l_xm.push_back(0);
	l_ym.push_back(0);
	l_read.push_back(-1);
	l_load_tick.push_back(-1);
	l_seen.push_back(-1);
	l_empty.push_back(-1);
	l_next.push_back(0);
	l_side.push_back(0);
	l_side_at.push_back(0);
	l_sp0.push_back(0);
	l_sp1.push_back(0);
	l_line.push_back(0);
	l_base.push_back(0);
	l_lpos.push_back(-1);
	l_run.push_back(-1);
	l_off.push_back(0);
	l_alive.push_back(0);
	l_feeders.emplace_back();
	l_sideins.emplace_back();
	_dirty_f.push_back(0);
	return i;
}

i64 BeltSimNative::_floordiv(i64 a, i64 b) {
	i64 q = a / b;
	if ((a % b != 0) && ((a < 0) != (b < 0))) {
		q -= 1;
	}
	return q;
}

void BeltSimNative::_grid_add(int i) {
	_entry_grid[_cell(_floordiv(l_x1[i], 32), _floordiv(l_y1[i], 32))].push_back(i);
	_exit_grid[_cell(_floordiv(l_x0[i], 1024), _floordiv(l_y0[i], 1024))].push_back(i);
	if (((l_kind[i] == STRAIGHT || l_kind[i] == CURVE) && l_len[i] == 256) || l_kind[i] == UG_VISIBLE) {
		_side_grid[_cell(_floordiv(l_x1[i], 512), _floordiv(l_y1[i], 512))].push_back(i);
	}
}

static void grid_take(std::unordered_map<i64, std::vector<int>> &grid, i64 c, int i) {
	auto it = grid.find(c);
	if (it == grid.end()) {
		return;
	}
	auto &arr = it->second;
	auto f = std::find(arr.begin(), arr.end(), i);
	if (f != arr.end()) {
		arr.erase(f);
		if (arr.empty()) {
			grid.erase(it);
		}
	}
}

void BeltSimNative::_grid_remove(int i) {
	grid_take(_entry_grid, _cell(_floordiv(l_x1[i], 32), _floordiv(l_y1[i], 32)), i);
	grid_take(_exit_grid, _cell(_floordiv(l_x0[i], 1024), _floordiv(l_y0[i], 1024)), i);
	grid_take(_side_grid, _cell(_floordiv(l_x1[i], 512), _floordiv(l_y1[i], 512)), i);
}

void BeltSimNative::_wait_remove(int i) {
	i64 k = l_xnext[i];
	if (k == 0) {
		return;
	}
	auto it = _xnext_wait.find(k);
	if (it == _xnext_wait.end()) {
		return;
	}
	erase_value(it->second, i);
	if (it->second.empty()) {
		_xnext_wait.erase(it);
	}
}

void BeltSimNative::_mark(int i) {
	if (!_dirty_f[i]) {
		why_mark[_marking] = (i64)why_mark.get(_marking, 0) + 1;
		_dirty_f[i] = 1;
		_dirty_v.push_back(i);
	}
	_dirty_any = true;
}

void BeltSimNative::_mark_near(int i) {
	_mark(i);
	i64 pts[2][2] = { { l_x0[i], l_y0[i] }, { l_x1[i], l_y1[i] } };
	for (auto &p : pts) {
		i64 cx = _floordiv(p[0], 1024);
		i64 cy = _floordiv(p[1], 1024);
		for (int dx = -1; dx < 2; dx++) {
			for (int dy = -1; dy < 2; dy++) {
				auto it = _exit_grid.find(_cell(cx + dx, cy + dy));
				if (it == _exit_grid.end()) {
					continue;
				}
				for (int j : it->second) {
					if (absi(l_x0[j] - p[0]) <= 700 && absi(l_y0[j] - p[1]) <= 700) {
						_mark(j);
					}
				}
			}
		}
	}
	auto w = _xnext_wait.find(l_key[i]);
	if (w != _xnext_wait.end()) {
		for (int j : w->second) {
			_mark(j);
		}
	}
	i64 u = _unit(l_key[i]);
	for (int line = 1; line < 9; line++) {
		int j = _lane_index(u * 8 + line);
		if (j >= 0) {
			_mark(j);
		}
	}
	for (int j : l_feeders[i]) {
		_mark(j);
	}
}

void BeltSimNative::_unlink(int i) {
	int n = l_next[i];
	if (n >= 0) {
		erase_value(l_feeders[n], i);
	}
	int s = l_side[i];
	if (s >= 0) {
		erase_value(l_sideins[s], i);
	}
	l_next[i] = -1;
	l_side[i] = -1;
	l_sp0[i] = -1;
	l_sp1[i] = -1;
}

bool BeltSimNative::_near(i64 ax, i64 ay, i64 bx, i64 by) {
	return absi(ax - bx) <= 4 && absi(ay - by) <= 4;
}

// An underground exit's lines 3-4, unused by the belt: linked to nothing (belt_sim.gd's _ug_back_half).
bool BeltSimNative::_ug_back_half(int i) const {
	if (l_kind[i] != OTHER) {
		return false;
	}
	int v = _lane_index(_unit(l_key[i]) * 8 + 1);
	return v >= 0 && l_kind[v] == UG_VISIBLE;
}

// (ug_guard, belt_sim.gd's _tunnel_leads_on) Whether tunnel lane h leads on: the bridge names its exit (loaded or
// not), or (named none) an underground's visible half (another's) starts at its end; or no next to go by (next_named).
bool BeltSimNative::_tunnel_leads_on(int h) const {
	if (l_xnext[h] != 0 || !next_named) {
		return true;  // (its exit named, loaded or not; or no next to go by)
	}
	i64 cx = _floordiv(l_x0[h], 32);
	i64 cy = _floordiv(l_y0[h], 32);
	for (int dx = -1; dx < 2; dx++) {
		for (int dy = -1; dy < 2; dy++) {
			auto it = _entry_grid.find(_cell(cx + dx, cy + dy));
			if (it == _entry_grid.end()) {
				continue;
			}
			for (int b : it->second) {
				if (b != h && l_kind[b] == UG_VISIBLE && _unit(l_key[b]) != _unit(l_key[h]) && !_ug_back_half(b)
						&& _near(l_x0[h], l_y0[h], l_x1[b], l_y1[b])) {
					return true;
				}
			}
		}
	}
	return false;
}

void BeltSimNative::_link(int a) {
	int nxt = -1;
	int kind = l_kind[a];
	if (_ug_back_half(a)) {
		l_next[a] = -1;
		return;
	}
	if (l_xnext[a] != 0) {
		nxt = _lane_index(l_xnext[a]);
	} else {
		i64 cx = _floordiv(l_x0[a], 32);
		i64 cy = _floordiv(l_y0[a], 32);
		for (int dx = -1; dx < 2; dx++) {
			for (int dy = -1; dy < 2; dy++) {
				auto it = _entry_grid.find(_cell(cx + dx, cy + dy));
				if (it == _entry_grid.end()) {
					continue;
				}
				for (int b : it->second) {
					if (b != a && l_kind[b] != UG_HIDDEN && !_ug_back_half(b) && _near(l_x0[a], l_y0[a], l_x1[b], l_y1[b])) {
						// (ug_guard, belt_sim.gd's) A tunnel comes out only into an underground's visible half.
						if (ug_guard && kind == UG_HIDDEN && (l_kind[b] != UG_VISIBLE || _unit(l_key[b]) == _unit(l_key[a]))) {
							continue;
						}
						nxt = b;
					}
				}
			}
		}
	}
	// (ug_guard) An entrance whose tunnel leads nowhere ends at its own end; nor does it side-load.
	bool dead_end = false;
	if (ug_guard && kind == UG_VISIBLE && nxt >= 0 && l_kind[nxt] == UG_HIDDEN && !_tunnel_leads_on(nxt)) {
		nxt = -1;
		dead_end = true;
	}
	if (kind == SPLIT_IN) {
		nxt = -1;
	}
	l_next[a] = nxt;
	if (nxt >= 0) {
		l_feeders[nxt].push_back(a);
	}
	if (nxt >= 0 || kind == SPLIT_IN) {
		return;
	}
	if (ug_guard && (kind == UG_HIDDEN || dead_end)) {
		return;  // (ug_guard: a tunnel never side-loads, nor an entrance whose tunnel leads nowhere)
	}
	double best_d = 0.0;
	int best = -1;
	i64 best_at = 0;
	std::vector<int> cands;
	i64 sx = _floordiv(l_x0[a], 512);
	i64 sy = _floordiv(l_y0[a], 512);
	for (int dx = -1; dx < 2; dx++) {
		for (int dy = -1; dy < 2; dy++) {
			auto it = _side_grid.find(_cell(sx + dx, sy + dy));
			if (it != _side_grid.end()) {
				cands.insert(cands.end(), it->second.begin(), it->second.end());
			}
		}
	}
	if (cands.size() > 1) {
		std::stable_sort(cands.begin(), cands.end(), [this](int x, int y) { return l_seq[x] < l_seq[y]; });
	}
	i64 unit = _unit(l_key[a]);
	for (int b : cands) {
		if (_unit(l_key[b]) == unit || !((l_len[b] == 256 && l_kind[b] <= CURVE) || l_kind[b] == UG_VISIBLE)) {
			continue;
		}
		i64 ex = l_x0[b];
		i64 ey = l_y0[b];
		i64 nx = l_x1[b];
		i64 ny = l_y1[b];
		i64 vx = ex - nx;
		i64 vy = ey - ny;
		i64 n2 = vx * vx + vy * vy;
		if (n2 == 0) {
			continue;
		}
		double u = double((l_x0[a] - nx) * vx + (l_y0[a] - ny) * vy) / double(n2);
		if (!(0.05 < u && u < 0.95)) {
			continue;
		}
		double px = double(nx) + double(vx) * u;
		double py = double(ny) + double(vy) * u;
		double d = std::sqrt(std::pow(double(l_x0[a]) - px, 2.0) + std::pow(double(l_y0[a]) - py, 2.0));
		if (d < 140.0 && (best < 0 || d < best_d)) {
			best_d = d;
			best = b;
			best_at = _round_half_even(double(l_len[b] - 1) * (1.0 - u));
		}
	}
	if (best >= 0) {
		l_side[a] = best;
		l_side_at[a] = (int32_t)best_at;
		l_sideins[best].push_back(a);
	}
}

i64 BeltSimNative::_round_half_even(double x) {
	double r = std::round(x);
	if (std::fabs(x - std::floor(x) - 0.5) < 1e-12) {
		i64 fl = (i64)std::floor(x);
		return fl % 2 == 0 ? fl : fl + 1;
	}
	return (i64)r;
}

void BeltSimNative::_build_splitters() {
	_split_dirty = false;
	std::vector<i64> units;
	std::unordered_set<i64> useen;
	for (size_t i = 0; i < l_key.size(); i++) {
		if (l_alive[i] == 1 && (l_kind[i] == SPLIT_IN || l_kind[i] == SPLIT_OUT)) {
			i64 u = _unit(l_key[i]);
			if (useen.insert(u).second) {
				units.push_back(u);
			}
		}
	}
	std::unordered_map<i64, Splitter> old;
	old.swap(_splitters);
	for (i64 u : units) {
		Splitter sp;
		auto o = old.find(u);
		bool had_old = (o != old.end());
		if (had_old) {
			sp = o->second;
		} else if (_split_rules() && (edge_mode != EDGE_ORACLE || split_reset)) {
			// (split_state / split_quiet) New to the simulation: the game's state for one just built.
			sp.out_turn[0] = sp.out_turn[1] = 1;
			sp.in_turn[0] = sp.in_turn[1] = 0;
		}
		sp.unit = u;
		for (int k = 0; k < 4; k++) {
			sp.ins[k] = -1;
			sp.outs[k] = -1;
		}
		bool lane_split = false;
		for (int line = 1; line < 9; line++) {
			int j = _lane_index(u * 8 + line);
			if (j >= 0 && l_kind[j] == SPLIT_OUT && line <= 4) {
				lane_split = true;
			}
		}
		int slots[9] = { -1, -1, -1, -1, -1, -1, -1, -1, -1 };
		int first_slot = -1;
		for (int line = 1; line < 9; line++) {
			int j = _lane_index(u * 8 + line);
			if (j < 0) {
				continue;
			}
			int k = line;
			if (lane_split) {
				static const int m[9] = { 0, 1, 3, 5, 7, 0, 0, 0, 0 };
				k = m[line];
				if (k == 0) {
					continue;
				}
			}
			if (slots[k] < 0 && first_slot < 0) {
				first_slot = j;
			}
			slots[k] = j;
			if (k <= 4) {
				sp.ins[((k - 1) / 2) * 2 + (k - 1) % 2] = j;
				l_sp0[j] = (k - 1) / 2;
				l_sp1[j] = (k - 1) % 2;
			} else {
				sp.outs[((k - 5) / 2) * 2 + (k - 5) % 2] = j;
			}
		}
		int any_lane = first_slot;
		i64 ex = any_lane >= 0 ? (i64)l_extra[any_lane] : 0;
		if (had_old && sp.last_extra >= 0 && sp.last_extra != (int32_t)ex) {
			if (split_quiet) {
				_erase_splitter_side(u * 2);
				_erase_splitter_side(u * 2 + 1);
			} else {
				_sq.erase(u * 2);
				_sq.erase(u * 2 + 1);
				_sq_chk.erase(u * 2);
				_sq_chk.erase(u * 2 + 1);
			}
		}
		sp.last_extra = (int32_t)ex;
		i64 inp = ex % 3;
		i64 outp = (ex / 3) % 3;
		sp.filter = ex / 9;
		int left = 0;
		int o5 = slots[5];
		int o7 = slots[7];
		if (o5 >= 0 && o7 >= 0) {
			i64 vx = (i64)l_x0[o5] - l_x1[o5];
			i64 vy = (i64)l_y0[o5] - l_y1[o5];
			i64 lx = vy;
			i64 ly = -vx;
			left = ((i64)l_x0[o5] * lx + (i64)l_y0[o5] * ly) > ((i64)l_x0[o7] * lx + (i64)l_y0[o7] * ly) ? 0 : 1;
		}
		sp.in_prio = inp == 0 ? -1 : (inp == 1 ? left : 1 - left);
		sp.out_prio = outp == 0 ? -1 : (outp == 1 ? left : 1 - left);
		if (outp != 0) {
			_sq.erase(u * 2);
			_sq.erase(u * 2 + 1);
			_sq_chk.erase(u * 2);
			_sq_chk.erase(u * 2 + 1);
		}
		_splitters[u] = sp;
	}
	for (const auto &e : old) {
		if (_splitters.find(e.first) == _splitters.end()) {
			i64 hk0 = e.first * 2;
			i64 hk1 = hk0 + 1;
			if (split_quiet) {
				_erase_splitter_side(hk0);
				_erase_splitter_side(hk1);
			} else {
				_sq.erase(hk0);
				_sq.erase(hk1);
				_sq_chk.erase(hk0);
				_sq_chk.erase(hk1);
			}
		}
	}
}

void BeltSimNative::_split_inputs_of(int out_lane, std::vector<int> &r) {
	r.clear();
	auto it = _splitters.find(_unit(l_key[out_lane]));
	if (it == _splitters.end()) {
		return;
	}
	Splitter &sp = it->second;
	for (int k = 0; k < 4; k++) {
		if (sp.outs[k] == out_lane) {
			int side = k % 2;
			int xs[2] = { sp.ins[side], sp.ins[2 + side] };
			for (int x : xs) {
				if (x >= 0) {
					r.push_back(x);
				}
			}
		}
	}
}

void BeltSimNative::_swap_num(i64 u, i64 du) {
	auto inu = _num.find(u);
	auto indu = _num.find(du);
	bool has_nu = inu != _num.end();
	bool has_ndu = indu != _num.end();
	if (has_nu && has_ndu) {
		std::swap(inu->second, indu->second);
	} else if (has_nu) {
		i64 val = inu->second;
		_num.erase(inu);
		_num[du] = val;
	} else if (has_ndu) {
		i64 val = indu->second;
		_num.erase(indu);
		_num[u] = val;
	}
}

bool BeltSimNative::_line_connects_to(const Line *src, int dst_id) {
	if (src == nullptr || src->lanes.empty()) {
		return false;
	}
	int a0 = src->lanes[0];
	if ((l_next[a0] >= 0 && l_line[l_next[a0]] == dst_id) || (l_side[a0] >= 0 && l_line[l_side[a0]] == dst_id)) {
		return true;
	}
	if (l_kind[a0] == SPLIT_OUT) {
		_ls.adj_ins.clear();
		_split_inputs_of(a0, _ls.adj_ins);
		for (int sp_in : _ls.adj_ins) {
			if (l_line[sp_in] == dst_id) {
				return true;
			}
		}
	}
	return false;
}

bool BeltSimNative::_is_adjacent_line(const Line *a, const Line *b) {
	return _line_connects_to(a, b->id) || _line_connects_to(b, a->id);
}

bool BeltSimNative::_fed_by_splitter(const Line *L) const {
	if (L == nullptr || L->lanes.empty()) {
		return false;
	}
	if (l_kind[L->lanes[0]] == SPLIT_OUT) {
		return true;
	}
	int b = L->lanes.back();
	for (int f : l_feeders[b]) {
		if (l_kind[f] == SPLIT_OUT) {
			return true;
		}
	}
	return false;
}

void BeltSimNative::_relink() {
	if (!_dirty_any) {
		return;
	}
	_dirty_any = false;
	if (_dirty_v.empty()) {
		if (_split_dirty) {
			_build_splitters();
		}
		_reline();
		return;
	}
	links_ver += 1;
	for (int i : _relines.v) {
		if (!_dirty_f[i]) {
			_dirty_f[i] = 1;
			_dirty_v.push_back(i);
		}
	}
	_relines.clear();
	if (ug_guard) {
		// (ug_guard) A tunnel relinked: its entrance too.
		size_t n0 = _dirty_v.size();
		for (size_t q = 0; q < n0; q++) {
			int i = _dirty_v[q];
			if (l_kind[i] == UG_HIDDEN) {
				int e = _lane_index(l_key[i] - 2);
				if (e >= 0 && !_dirty_f[e]) {
					_dirty_f[e] = 1;
					_dirty_v.push_back(e);
				}
			}
		}
	}
	std::vector<int> lanes;
	lanes.swap(_dirty_v);
	for (int i : lanes) {
		_dirty_f[i] = 0;
	}
	OrderedSet touched;
	for (int i : lanes) {
		if (l_alive[i] == 0) {
			continue;
		}
		touched.add(i);
		if (l_next[i] >= 0) {
			touched.add(l_next[i]);
		}
		if (l_side[i] >= 0) {
			touched.add(l_side[i]);
		}
	}
	OrderedSet was_unfed;
	if (load_hold) {
		for (int i : touched.v) {
			if (l_alive[i] == 1 && l_feeders[i].empty() && l_sideins[i].empty()) {
				was_unfed.add(i);
			}
		}
	}
	OrderedSet was_open;
	for (int i : lanes) {
		if (l_alive[i] == 1) {
			if (l_next[i] < 0 && l_side[i] < 0 && l_kind[i] != SPLIT_IN) {
				was_open.add(i);
			}
			_unlink(i);
		}
	}
	std::vector<int> alive;
	for (int i : lanes) {
		if (l_alive[i] == 1) {
			alive.push_back(i);
		}
	}
	std::stable_sort(alive.begin(), alive.end(), [this](int x, int y) { return l_seq[x] < l_seq[y]; });
	for (int i : alive) {
		_link(i);
		if (l_next[i] >= 0) {
			touched.add(l_next[i]);
		}
		if (l_side[i] >= 0) {
			touched.add(l_side[i]);
		}
	}
	_build_splitters();
	OrderedSet dis;
	for (int i : touched.v) {
		if (l_alive[i] == 0) {
			continue;
		}
		dis.add(l_line[i]);
		for (int f : l_feeders[i]) {
			dis.add(l_line[f]);
		}
		for (int f : l_sideins[i]) {
			dis.add(l_line[f]);
		}
	}
	for (int id : dis.v) {
		_dissolve_line(id);
	}
	_order_dirty = true;
	_run_dirty = true;
	_order();
	_build_lines();
	for (auto &up : _lines) {
		if (up) {
			up->ord = _lane_pos[up->lanes[0]];
		}
	}
	if (_run_dirty) {
		_runs();
	}
	if (ask_on_link && !(load_hold && loading_hold)) {
		std::unordered_set<int> asked;
		for (int i : was_open.v) {
			if (l_alive[i] == 0 || (l_next[i] < 0 && l_side[i] < 0) || l_line[i] < 0) {
				continue;
			}
			Line *L = _line(l_line[i]);
			if (L == nullptr || L->uid.empty() || asked.count(L->id)) {
				continue;
			}
			asked.insert(L->id);
			for (int x : L->lanes) {
				out_mismatch.push_back(l_key[x]);
				out_mismatch_n.push_back(1);
			}
		}
		if (load_hold) {
			for (int i : was_unfed.v) {
				if (l_alive[i] == 0 || l_line[i] < 0 || tick - l_load_tick[i] <= 0) {
					continue;
				}
				if (l_feeders[i].empty() && l_sideins[i].empty()) {
					continue;
				}
				if (asked.count(l_line[i])) {
					continue;
				}
				out_mismatch.push_back(l_key[i]);
				out_mismatch_n.push_back(1);
			}
		}
	}
}

void BeltSimNative::_reline() {
	OrderedSet dis;
	for (int i : _relines.v) {
		if (l_alive[i] == 0) {
			continue;
		}
		dis.add(l_line[i]);
		for (int f : l_feeders[i]) {
			dis.add(l_line[f]);
		}
		int nx = l_next[i];
		if (nx >= 0) {
			dis.add(l_line[nx]);
		}
	}
	_relines.clear();
	for (int id : dis.v) {
		_dissolve_line(id);
	}
	_build_lines();
	for (auto &up : _lines) {
		Line *L = up.get();
		if (L != nullptr && L->due == maxi(tick, 0) + 1 && !L->lanes.empty()) {
			L->ord = _lane_pos[L->lanes[0]];
		}
	}
}

void BeltSimNative::_dissolve_line(int id) {
	if (id < 0 || id >= (int)_lines.size() || !_lines[id]) {
		return;
	}
	Line *L = _lines[id].get();
	i64 t = tick;
	_materialize(L, maxi(t, L->ft));
	i64 pos = L->f;
	size_t li = 0;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		while (li + 1 < L->lanes.size() && pos >= L->base[li + 1]) {
			li += 1;
		}
		int lane = L->lanes[li];
		_pending.push_back({ lane, pos - L->base[li], L->uid[j], L->itm[j], L->stk[j], L->holds_has(L->uid[j]) });
		_uid_line.erase(L->uid[j]);
	}
	for (int lane : L->lanes) {
		l_line[lane] = -1;
		l_lpos[lane] = -1;
	}
	_lines[id].reset();
	_free_lines.push_back(id);
}

bool BeltSimNative::_joinable(int a, int b) {
	if (b < 0 || a == b || l_next[a] != b) {
		return false;
	}
	if (l_kind[a] > UG_HIDDEN || l_kind[b] > UG_HIDDEN || l_step[a] != l_step[b]) {
		return false;
	}
	if (l_off[a] == 1 || l_off[b] == 1) {
		return false;
	}
	if (verify_groups && !_vjoin(a, b)) {
		return false;
	}
	return l_feeders[b].size() == 1 && l_sideins[b].empty();
}

void BeltSimNative::_build_lines() {
	std::vector<int> free_lanes;
	for (size_t i = 0; i < l_key.size(); i++) {
		if (l_alive[i] == 1 && l_line[i] < 0) {
			free_lanes.push_back((int)i);
		}
	}
	// (Twice over: a ring is cut into two lines below, and when the lane past the cut was walked
	// already, the second pass gives it its line.)
	size_t nfree = free_lanes.size();
	for (size_t q = 0; q < 2 * nfree; q++) {
		int i = free_lanes[q % nfree];
		if (l_line[i] >= 0) {
			continue;
		}
		int front = i;
		int guard = 0;
		while (_joinable(front, l_next[front]) && l_line[l_next[front]] < 0 && guard < 100000) {
			front = l_next[front];
			guard += 1;
			if (front == i) {
				int x0 = l_next[i];
				while (x0 != i) {
					if (_lane_pos[x0] < _lane_pos[front]) {
						front = x0;
					}
					x0 = l_next[x0];
				}
				break;
			}
		}
		Line *L = _new_line();
		L->s = l_step[front];
		int x = front;
		i64 b = 0;
		while (true) {
			l_lpos[x] = (int32_t)L->lanes.size();
			L->lanes.push_back(x);
			L->base.push_back((int)b);
			l_line[x] = L->id;
			l_base[x] = (int32_t)b;
			if (l_off[x] == 1) {
				L->off = true;
			}
			b += l_len[x];
			int nb = -1;
			for (int f : l_feeders[x]) {
				if (_joinable(f, x) && l_line[f] < 0) {
					nb = f;
				}
			}
			if (nb < 0 || nb == l_next[front]) {
				break;
			}
			x = nb;
		}
		L->total = b;
	}
	// Their items back, by line.
	std::vector<int> per_order;
	std::unordered_map<int, std::vector<Pending>> per;
	for (const Pending &p : _pending) {
		int lane = p.lane;
		if (l_alive[lane] == 0 || l_line[lane] < 0) {
			_gone(p.uid);
			continue;
		}
		int id = l_line[lane];
		auto it = per.find(id);
		if (it == per.end()) {
			per_order.push_back(id);
			it = per.emplace(id, std::vector<Pending>()).first;
		}
		Pending q = p;
		q.pos = l_base[lane] + p.pos;
		it->second.push_back(q);
	}
	_pending.clear();
	for (int id : per_order) {
		Line *L = _line(id);
		std::vector<Pending> &lst = per[id];
		std::stable_sort(lst.begin(), lst.end(), [](const Pending &a, const Pending &c) {
			return a.pos < c.pos || (a.pos == c.pos && a.uid < c.uid);
		});
		for (const Pending &e : lst) {
			_append_sorted_build(L, e.pos, e.uid, e.item, e.stack);
			if (e.hold) {
				L->holds_add(e.uid);
			}
		}
	}
	if (_win_on) {
		// (New lines: their items' records are new, so they are emitted at their first step if in the window.)
		for (auto &up : _lines) {
			if (up && !up->win_set) {
				_line_win(up.get());
			}
		}
	}
}

BeltSimNative::Line *BeltSimNative::_new_line() {
	std::unique_ptr<Line> up(new Line());
	Line *L = up.get();
	if (!_free_lines.empty()) {
		L->id = _free_lines.back();
		_free_lines.pop_back();
		_lines[L->id] = std::move(up);
	} else {
		L->id = (int)_lines.size();
		_lines.push_back(std::move(up));
	}
	L->ft = maxi(tick, 0);
	L->due = -1;
	L->done_tick = _in_step ? _cur_t : -1;
	_set_due(L, maxi(tick, 0) + 1);
	return L;
}

void BeltSimNative::_append_sorted_build(Line *L, i64 pos, i64 uid, i64 item, i64 stack) {
	if (L->uid.empty()) {
		L->f = pos;
		L->span = 0;
		L->gap.push_back(0);
	} else {
		i64 g = pos - (L->f + L->span);
		L->gap.push_back((int32_t)g);
		L->span += g;
	}
	L->uid.push_back(uid);
	L->itm.push_back((int32_t)item);
	L->stk.push_back((int32_t)stack);
	_rec_append(L, -1);
	_uid_line[uid] = L->id;
	_number(L, (int)L->uid.size() - 1);
	L->lp = 1;
}

void BeltSimNative::_order() {
	if (!_order_dirty) {
		return;
	}
	_order_dirty = false;
	int nl = (int)l_key.size();
	std::vector<int> all;
	for (int i = 0; i < nl; i++) {
		if (l_alive[i] == 1) {
			all.push_back(i);
		}
	}
	std::stable_sort(all.begin(), all.end(), [this](int x, int y) { return l_seq[x] < l_seq[y]; });
	std::vector<Splitter *> sps;
	std::unordered_set<i64> seen;
	std::unordered_map<i64, std::vector<int>> outs;
	for (int i : all) {
		if (l_kind[i] == SPLIT_IN || l_kind[i] == SPLIT_OUT) {
			i64 u = _unit(l_key[i]);
			auto it = _splitters.find(u);
			if (!seen.count(u) && it != _splitters.end()) {
				seen.insert(u);
				Splitter *sp = &it->second;
				sp->node = nl + (i64)sps.size();
				sps.push_back(sp);
			}
			if (l_kind[i] == SPLIT_OUT) {
				outs[u].push_back(i);
			}
		}
	}
	std::vector<int> roots = all;
	for (Splitter *sp : sps) {
		roots.push_back((int)sp->node);
	}
	std::vector<uint8_t> state(nl + sps.size(), 0);
	std::vector<int> order;
	std::vector<int> stack_x, stack_i;
	static const std::vector<int> none;
	for (int r : roots) {
		if (state[r] != 0) {
			continue;
		}
		stack_x.push_back(r);
		stack_i.push_back(0);
		while (!stack_x.empty()) {
			int x = stack_x.back();
			int k = stack_i.back();
			stack_x.pop_back();
			stack_i.pop_back();
			if (k == 0) {
				if (state[x] != 0) {
					continue;
				}
				state[x] = 1;
			}
			int one = -1;
			const std::vector<int> *deps = &none;
			int ndeps = 0;
			if (x >= nl) {
				auto it = outs.find(sps[x - nl]->unit);
				if (it != outs.end()) {
					deps = &it->second;
					ndeps = (int)deps->size();
				}
			} else if (l_next[x] >= 0) {
				one = l_next[x];
				ndeps = 1;
			} else if (l_side[x] >= 0) {
				one = l_side[x];
				ndeps = 1;
			} else if (l_kind[x] == SPLIT_IN && _splitters.count(_unit(l_key[x]))) {
				one = (int)_splitters[_unit(l_key[x])].node;
				ndeps = 1;
			}
			if (k < ndeps) {
				stack_x.push_back(x);
				stack_i.push_back(k + 1);
				int y = one >= 0 ? one : (*deps)[k];
				if (state[y] == 0) {
					stack_x.push_back(y);
					stack_i.push_back(0);
				}
			} else {
				state[x] = 2;
				order.push_back(x);
			}
		}
	}
	std::vector<int> pos(nl, 0);
	int n = 0;
	for (int x : order) {
		if (x >= nl) {
			Splitter *sp2 = sps[x - nl];
			for (int j : sp2->ins) {
				if (j >= 0) {
					pos[j] = n;
				}
			}
			n += 1;
		} else if (l_kind[x] != SPLIT_IN) {
			pos[x] = n;
			n += 1;
		}
	}
	_lane_pos.swap(pos);
}

void BeltSimNative::_runs() {
	_run_dirty = false;
	size_t nl = l_key.size();
	for (size_t i = 0; i < nl; i++) {
		l_run[i] = -1;
	}
	std::vector<int> chain;
	std::vector<uint8_t> in_chain(nl, 0);
	for (size_t i = 0; i < nl; i++) {
		if (l_alive[i] == 0 || l_run[i] >= 0) {
			continue;
		}
		chain.clear();
		int x = (int)i;
		while (true) {
			chain.push_back(x);
			in_chain[x] = 1;
			int nx = l_next[x];
			if (l_kind[x] != STRAIGHT || nx < 0 || l_kind[nx] != STRAIGHT || l_step[nx] != l_step[x] ||
					l_off[nx] == 1 || signi((i64)l_x0[x] - l_x1[x]) != signi((i64)l_x0[nx] - l_x1[nx]) ||
					signi((i64)l_y0[x] - l_y1[x]) != signi((i64)l_y0[nx] - l_y1[nx]) || chain.size() > 100000) {
				break;
			}
			if (l_run[nx] >= 0) {
				break;
			}
			if (in_chain[nx]) {
				break;
			}
			x = nx;
		}
		for (int c : chain) {
			in_chain[c] = 0;
		}
		int last = chain.back();
		i64 acc = 0;
		int nl2 = l_next[last];
		bool cont = nl2 >= 0 && l_kind[last] == STRAIGHT && l_kind[nl2] == STRAIGHT && l_step[nl2] == l_step[last] &&
				l_off[nl2] == 0 && l_run[nl2] >= 0 &&
				signi((i64)l_x0[last] - l_x1[last]) == signi((i64)l_x0[nl2] - l_x1[nl2]) &&
				signi((i64)l_y0[last] - l_y1[last]) == signi((i64)l_y0[nl2] - l_y1[nl2]);
		if (cont) {
			acc = (i64)l_run[nl2] + l_len[nl2];
		}
		for (int k = (int)chain.size() - 1; k >= 0; k--) {
			int c = chain[k];
			l_run[c] = l_kind[c] == STRAIGHT ? (int32_t)acc : 0;
			acc = l_kind[c] == STRAIGHT ? (i64)l_run[c] + l_len[c] : 0;
		}
	}
}

// ======================================================================== stepping

void BeltSimNative::_set_due(Line *L, i64 d) {
	L->due = d;
	if (d < 0) {
		return;
	}
	if (_in_step && d == _cur_t) {
		_heap_push((L->ord << 24) | L->id);
		return;
	}
	_bucket[d].push_back(L->id);
}

void BeltSimNative::_wake(Line *L) {
	if (_in_step) {
		i64 t = _cur_t;
		if (L->done_tick != t && L->ord > _cur_ord) {
			if (L->due != t) {
				_set_due(L, t);
			}
		} else if (L->due < 0 || L->due > t + 1) {
			_set_due(L, t + 1);
		}
	} else {
		i64 t2 = tick + 1;
		if (L->due < 0 || L->due > t2) {
			_set_due(L, t2);
		}
	}
}

void BeltSimNative::_heap_push(i64 v) {
	std::vector<i64> &h = _heap;
	h.push_back(v);
	size_t i = h.size() - 1;
	while (i > 0) {
		size_t p = (i - 1) >> 1;
		if (h[p] <= v) {
			break;
		}
		h[i] = h[p];
		i = p;
	}
	h[i] = v;
}

i64 BeltSimNative::_heap_pop() {
	std::vector<i64> &h = _heap;
	i64 top = h[0];
	i64 last = h.back();
	h.pop_back();
	size_t n = h.size();
	if (n == 0) {
		return top;
	}
	size_t i = 0;
	while (true) {
		size_t c = 2 * i + 1;
		if (c >= n) {
			break;
		}
		if (c + 1 < n && h[c + 1] < h[c]) {
			c += 1;
		}
		if (h[c] >= last) {
			break;
		}
		h[i] = h[c];
		i = c;
	}
	h[i] = last;
	return top;
}

void BeltSimNative::_step_tick() {
	i64 r0 = now_usec();
	_relink();
	us_relink += now_usec() - r0;
	i64 t = tick + 1;
	if (!given.is_empty()) {
		given.clear();
	}
	if ((split_wake || _split_rules()) && !_splitters.empty()) {
		_note_outputs();
	}
	_in_step = true;
	_cur_t = t;
	_cur_ord = -1;
	auto b = _bucket.find(t);
	if (b != _bucket.end()) {
		std::vector<int> ids;
		ids.swap(b->second);
		_bucket.erase(b);
		for (int id : ids) {
			Line *L = _line(id);
			if (L != nullptr && L->due == t) {
				_heap_push((L->ord << 24) | id);
			}
		}
	}
	while (!_heap.empty()) {
		i64 v = _heap_pop();
		int id = (int)(v & 0xFFFFFF);
		Line *L = _line(id);
		if (L == nullptr || L->due != t || L->done_tick == t) {
			continue;
		}
		_cur_ord = L->ord;
		int l0 = L->lanes[0];
		if (l_kind[l0] == SPLIT_IN) {
			auto it = _splitters.find(_unit(l_key[l0]));
			if (it != _splitters.end()) {
				Splitter *sp = &it->second;
				if (sp->done_tick != t) {
					sp->done_tick = t;
					i64 c1 = profile ? now_usec() : 0;
					_step_side(sp, 0, t);
					_step_side(sp, 1, t);
					if (profile) {
						step_us[1] += now_usec() - c1;
					}
				}
				continue;
			}
		}
		L->done_tick = t;
		if (profile) {
			i64 c0 = now_usec();
			_step_line(L, t);
			bool edge = l_next[l0] < 0 && !_is_sidesplit(l0) && edge_mode == EDGE_ORACLE;
			step_us[edge ? 0 : 1] += now_usec() - c0;
		} else {
			_step_line(L, t);
		}
	}
	_in_step = false;
	tick = t;
	if (!_ldr.empty()) {
		_loader_step(t);  // (--belt-verify-loader: loaders' puts and takes, after the lines)
	}
}

void BeltSimNative::_step_input(int lane, i64 t) {
	if (lane < 0 || l_line[lane] < 0) {
		return;
	}
	Line *L = _line(l_line[lane]);
	if (L == nullptr || L->due != t || L->done_tick == t) {
		return;
	}
	L->done_tick = t;
	_step_line(L, t);
}

bool BeltSimNative::_oracle_get(i64 uid, i64 &key, i64 &pos) const {
	if (oracle.is_empty()) {
		return false;
	}
	Variant g = oracle.get(uid, Variant());
	if (g.get_type() == Variant::NIL) {
		return false;
	}
	Array a = g;
	key = a[0];
	pos = a[1];
	return true;
}

void BeltSimNative::_step_side(Splitter *sp, int side, i64 t) {
	if (split_quiet && (!_sxg.empty() || !_sxq.empty() || !_sxp_in.empty())) {
		_teach(sp, side, t);
	}
	if (sp->in_turn[side] >= 0 || sp->in_prio >= 0 || edge_mode != EDGE_ORACLE) {
		int first = sp->in_prio >= 0 ? sp->in_prio : (int)maxi(sp->in_turn[side], 0);
		_step_input(sp->ins[first * 2 + side], t);
		_step_input(sp->ins[(1 - first) * 2 + side], t);
		return;
	}
	int lanes[4] = { sp->ins[side], sp->ins[2 + side], sp->outs[side], sp->outs[2 + side] };
	std::vector<int> lines;
	for (int x : lanes) {
		if (x >= 0 && l_line[x] >= 0 && std::find(lines.begin(), lines.end(), (int)l_line[x]) == lines.end()) {
			lines.push_back(l_line[x]);
		}
	}
	std::vector<Line> saved;
	for (int id : lines) {
		saved.push_back(*_lines[id]);
	}
	int out_turn[2] = { sp->out_turn[0], sp->out_turn[1] };
	size_t outs_n = out_uid.size();
	size_t gone_n = out_gone.size();
	i64 before = sp->crossed;
	for (int first = 0; first < 2; first++) {
		if (first == 1) {
			for (size_t k = 0; k < lines.size(); k++) {
				Line *L = _lines[lines[k]].get();
				const Line &a = saved[k];
				L->uid = a.uid;
				L->itm = a.itm;
				L->stk = a.stk;
				L->gap = a.gap;
				L->f = a.f;
				L->span = a.span;
				L->ft = a.ft;
				L->mode = a.mode;
				L->ck = a.ck;
				L->due = a.due;
				L->lp = a.lp;
				L->lp2_from = a.lp2_from;
				L->lp2 = a.lp2;
				L->bp = a.bp;
				L->bp_tick = a.bp_tick;
				L->arr = a.arr;
				L->arr_tick = a.arr_tick;
				L->done_tick = a.done_tick;
				L->rs = a.rs;
				L->rv = a.rv;
				L->pr_has = a.pr_has;
				L->pr_pos = a.pr_pos;
				L->pr_t = a.pr_t;
				L->pr_v = a.pr_v;
				L->holds = a.holds;
				for (i64 u : L->uid) {
					_uid_line[u] = L->id;
				}
			}
			sp->out_turn[0] = out_turn[0];
			sp->out_turn[1] = out_turn[1];
			_trim_out(outs_n, gone_n);
		}
		sp->in_turn[side] = first;
		before = sp->crossed;
		_step_input(sp->ins[first * 2 + side], t);
		_step_input(sp->ins[(1 - first) * 2 + side], t);
		bool ok = true;
		for (int id : lines) {
			Line *L = _lines[id].get();
			_materialize(L, t);
			i64 q = L->f;
			for (size_t j = 0; j < L->uid.size(); j++) {
				if (j > 0) {
					q += L->gap[j];
				}
				i64 gk, gp;
				if (_oracle_get(L->uid[j], gk, gp)) {
					int li = _lane_at(L, q);
					if (gk != l_key[L->lanes[li]] || gp != q - L->base[li]) {
						ok = false;
						break;
					}
				}
			}
			if (!ok) {
				break;
			}
		}
		if (ok) {
			break;
		}
	}
	if (sp->crossed == before) {
		sp->in_turn[side] = -1;
	}
}

void BeltSimNative::_trim_out(size_t n, size_t ng) {
	auto trim = [](auto &v, size_t k) {
		if (v.size() > k) {
			v.resize(k);
		}
	};
	trim(out_uid, n);
	trim(out_item, n);
	trim(out_stack, n);
	trim(out_key, n);
	trim(out_pos, n);
	trim(out_tick, n);
	trim(out_speed, n);
	trim(out_reach, n);
	trim(out_run, n);
	trim(out_num, n);
	trim(out_gone, ng);
	trim(out_gone_tick, ng);
	trim(out_gone_at, ng);
	trim(out_gone_why, ng);
}

void BeltSimNative::mark_split_holds() {
	_relink();
	for (auto &up : _lines) {
		Line *L = up.get();
		if (L == nullptr || l_kind[L->lanes[0]] != SPLIT_OUT) {
			continue;
		}
		for (size_t j = 1; j < L->uid.size(); j++) {
			if (L->gap[j] < GAP) {
				L->holds_add(L->uid[j]);
			}
		}
	}
}

void BeltSimNative::_materialize(Line *L, i64 t) {
	if (t <= L->ft) {
		return;
	}
	i64 d = t - L->ft;
	if (L->mode == 1) {
		L->f -= L->s * d;
	} else if (L->mode == 2) {
		L->gap[L->ck] = (int32_t)(L->gap[L->ck] - L->s * d);
		L->span -= L->s * d;
	}
	L->ft = t;
}

i64 BeltSimNative::_back_at(Line *L, i64 t) {
	i64 b = L->f + L->span;
	if (L->mode != 0 && t > L->ft) {
		b -= L->s * (t - L->ft);
	}
	return b;
}

bool BeltSimNative::_done(Line *X, i64 t) {
	return X->done_tick == t || X->ord < _cur_ord;
}

int BeltSimNative::_ahead(Line *A, i64 t) {
	int x = l_next[A->lanes[0]];
	i64 off = 0;
	while (x >= 0 && off <= WALK) {
		if (l_off[x] == 1) {
			_ah_new = -off;
			return 1;
		}
		Line *X = _lneg(l_line[x]);
		if (X == nullptr) {
			return 2;
		}
		if (!X->uid.empty()) {
			i64 bn, bo;
			_ah_grow = X->w_tick == t ? X->w_grow : X->s;
			if (_done(X, t)) {
				bn = _back_at(X, t);
				if (X->bp_tick == t) {
					bo = X->bp;
				} else if (X->mode != 0) {
					bo = bn + X->s;
				} else {
					bo = bn;
				}
			} else {
				bo = _back_at(X, t - 1);
				bn = bo - X->s;
			}
			i64 e = (i64)l_base[x] + l_len[x];
			_ah_new = bn - e - off;
			_ah_old = bo - e - off;
			return 0;
		}
		off += (i64)l_base[x] + l_len[x];
		x = l_next[X->lanes[0]];
	}
	if (x < 0) {
		_ah_new = -off;
		return 1;
	}
	return 2;
}

bool BeltSimNative::_is_sidesplit(int l0) {
	return l_side[l0] >= 0 || l_kind[l0] == SPLIT_IN;
}

bool BeltSimNative::_is_load_held(const Line *A, i64 t) const {
	if (!load_hold || A == nullptr || A->lanes.empty()) {
		return false;
	}
	if (loading_hold) {
		return true;
	}
	if (!loading_wave) {
		return false;
	}
	int b = A->lanes.back();
	if (b < 0) {
		return false;
	}
	if (!l_feeders[b].empty() || !l_sideins[b].empty()) {
		return false;
	}
	if (l_kind[b] == LOADER) {
		return false;
	}
	if (l_kind[b] == SPLIT_OUT) {
		auto it = _splitters.find(_unit(l_key[b]));
		if (it != _splitters.end()) {
			for (int k = 0; k < 4; k++) {
				if (it->second.ins[k] >= 0) {
					return false;
				}
			}
		}
	}
	return l_load_tick[b] >= 0 && t - l_load_tick[b] <= FRONTIER_HOLD_TICKS;
}

void BeltSimNative::_step_line(Line *A, i64 t) {
	n_line_steps += 1;
	_materialize(A, t - 1);
	if (!gap_walk && !_drop_held.empty()) {
		if (_drop_hold_on(A, t)) {  // (drop_hold: held or let go as the gaps are now, a read's included)
			n_drop_hold += 1;
		}
	}
	i64 n = (i64)A->uid.size();
	A->w_tick = -1;
	i64 ah_grow = A->s;
	if (n == 0) {
		A->mode = 0;
		A->due = -1;
		A->ft = t;
		_promise(A, t);
		return;
	}
	if (A->off) {
		A->mode = 0;
		A->ft = t;
		A->bp = A->f + A->span;
		A->bp_tick = t;
		_emit_pattern(A, t, 0);
		A->due = -1;
		_promise(A, t);
		return;
	}
	if (_is_load_held(A, t)) {
		n_load_hold += 1;
		A->mode = 0;
		A->ft = t;
		A->bp = A->f + A->span;
		A->bp_tick = t;
		_emit_pattern(A, t, 0);
		if (loading_hold) {
			A->due = -1;
		} else {
			int b = A->lanes.back();
			_set_due(A, l_load_tick[b] + FRONTIER_HOLD_TICKS + 1);
		}
		_promise(A, t);
		return;
	}
	i64 s = A->s;
	int l0 = A->lanes[0];
	i64 len0 = l_len[l0];
	int nx = l_next[l0];
	bool sidesplit = _is_sidesplit(l0);
	i64 n_eff = n;
	if (A->arr_tick == t) {
		n_eff = n - A->arr;
	}
	i64 F = A->f;
	i64 back_old = F + A->span;
	int lk = 0;
	i64 la = 0;
	i64 lo = 0;
	bool in0 = F < len0;
	// A lane leading out: its wall (set_wall). wall_i: the wall item's index when items run off ahead of it.
	i64 wall_i = -1;
	i64 wall_p = 0;
	bool wall_on = nx < 0 && !sidesplit && _walled(l_key[l0]);
	if (wall_on) {
		lk = 1;
		const Wall *w = _wall_at(l_key[l0], t);
		if (w == nullptr) {
			la = F;
		} else if (w->uid == 0) {
			la = FAR;
		} else {
			i64 iw = -1;
			for (size_t q = 0; q < A->uid.size(); q++) {
				if (A->uid[q] == w->uid) {
					iw = (i64)q;
					break;
				}
			}
			if (iw > 0) {
				la = FAR;
				wall_i = iw;
				wall_p = w->pos;
			} else {
				la = w->pos;
			}
		}
	} else if (in0 && sidesplit) {
		lk = 1;
		la = FAR;
	} else if (in0 && nx < 0) {
		lk = 1;
		if (edge_mode == EDGE_ORACLE) {
			i64 u = A->uid[0];
			given[u] = true;
			i64 gk, gp;
			if (_oracle_get(u, gk, gp) && gk == l_key[l0]) {
				la = gp;
			} else {
				la = FAR;
			}
		} else if (edge_mode == EDGE_STOP) {
			la = 0;
		} else {
			la = FAR;
		}
	} else {
		int r = _ahead(A, t);
		if (r == 0) {
			la = _ah_new;
			lo = _ah_old;
			ah_grow = _ah_grow;
		} else if (r == 1) {
			lk = 1;
			la = _ah_new;
		} else {
			lk = 1;
			la = FAR;
		}
	}
	bool spd_change = nx >= 0 && l_step[nx] != s;
	i64 ns = nx >= 0 ? (i64)l_step[nx] : s;
	_seg_i.clear();
	_seg_v.clear();
	// --- the head ---
	i64 hb = s;
	if (sidesplit) {
		hb = maxi(hb, len0);
	}
	if (gap_walk && !A->holds.empty()) {
		A->holds.clear();  // (the walk does what the hold rule did)
	}
	bool held = !A->holds.empty();
	if (held) {
		hb = i64(1) << 40;
	}
	// (gap_walk, belt_sim.gd's) A line with a gap under GAP (or whose front is under GAP behind the item in front of it):
	// every item one by one, by the walk. w_rem: what is left of the step at the item just walked; w_grow: the opening
	// left this tick.
	bool wk = gap_walk && ((lk == 0 && F - lo < GAP) || (A->sg && _short_gap(A, n_eff)));
	i64 w_rem = 0;
	i64 w_grow = s;
	if (wk) {
		hb = i64(1) << 40;
	}
	bool open_front = nx < 0 && !sidesplit && edge_mode == EDGE_ORACLE;
	std::vector<int32_t> &hp = _hp;
	std::vector<int32_t> &hm = _hm;
	hp.clear();
	hm.clear();
	i64 p = F;
	i64 m_prev = 0;
	i64 i = 0;
	while (i < n_eff) {
		bool follow = false;
		if (i > 0) {
			p += A->gap[i];
			follow = open_front && p < len0 && (i64)hp[i - 1] - hm[i - 1] < 0;
			if (p >= hb && !follow && i > wall_i) {
				break;
			}
		}
		i64 mf = s;
		if (p - s < 0 && spd_change && s > 0) {
			mf = p + ((s - p) * ns) / s;
		}
		i64 m;
		if (wk) {
			if (i == 0 && lk == 1) {
				m = la == FAR ? mf : maxi(0, mini(mf, p - la));
				w_rem = m >= mf ? 0 : s - m;
			} else {
				i64 wg = A->gap[i];
				if (i == 0) {
					wg = p - lo;
					w_rem = std::min<i64>(std::max<i64>(s - (lo - la), 0), 2 * s);
					w_grow = ah_grow;
				}
				if (wg > GAP) {
					if (w_rem > 0) {
						w_rem -= mini(wg - GAP, w_rem);
					}
				} else if (wg < GAP && !_own_gap(A, i)) {
					i64 gr = mini(GAP - wg, w_grow);
					if (gr > 0) {
						w_rem += gr;
						w_grow -= gr;
					}
				}
				m = s - w_rem;
				if (m < 0 && p - m > A->total - 1) {
					m = mini(0, maxi(m, p - (A->total - 1)));  // (a gap can't open past the line's back end)
					w_rem = s - m;
				}
			}
		} else if (i == 0) {
			if (lk == 1) {
				m = la == FAR ? mf : maxi(0, mini(mf, p - la));
			} else if (held && A->holds_has(A->uid[0])) {
				m = maxi(0, mini(mf, (lo - la) + (p - lo) - GAP));
			} else {
				m = maxi(0, mini(mf, (lo - la) + maxi(0, (p - lo) - GAP)));
			}
		} else if (held && A->holds_has(A->uid[i])) {
			m = maxi(0, mini(mf, m_prev + A->gap[i] - GAP));
		} else {
			m = maxi(0, mini(mf, m_prev + maxi(0, A->gap[i] - GAP)));
		}
		if (i == wall_i) {
			m = maxi(0, mini(m, p - wall_p));
			if (wk) {
				w_rem = maxi(0, s - m);
			}
		}
		if (follow) {
			i64 gk, gp;
			if (_oracle_get(A->uid[i], gk, gp) && gk == l_key[l0]) {
				m = maxi(0, mini(mf, p - gp));
				given[A->uid[i]] = true;
				if (wk) {
					w_rem = maxi(0, s - m);
				}
			}
		}
		hp.push_back((int32_t)p);
		hm.push_back((int32_t)m);
		m_prev = m;
		i += 1;
	}
	int h = (int)i;
	std::vector<int32_t> &hn = _hn;
	hn.resize(h);
	for (int k = 0; k < h; k++) {
		hn[k] = hp[k] - hm[k];
	}
	std::vector<uint8_t> &keep = _keep;
	keep.assign(h, 1);
	int removed = 0;
	if (sidesplit && wk) {
		// (gap_walk, belt_sim.gd's) One by one from the front: an item past the exit joins the other lane or crosses the
		// splitter, and the next is then the line's front; one that has to wait stands at 0 and those behind it walk
		// from there.
		bool has_prev = false;
		i64 prev_old = 0;
		w_rem = 0;
		w_grow = s;
		for (int k = 0; k < h; k++) {
			i64 np = k == 0 ? (i64)hn[k] : (i64)hp[k] - s;
			if (has_prev) {
				i64 wg2 = (i64)hp[k] - prev_old;
				if (wg2 > GAP) {
					if (w_rem > 0) {
						w_rem -= mini(wg2 - GAP, w_rem);
					}
				} else if (wg2 < GAP && !_own_gap(A, k)) {
					i64 gr2 = mini(GAP - wg2, w_grow);
					if (gr2 > 0) {
						w_rem += gr2;
						w_grow -= gr2;
					}
				}
				np = (i64)hp[k] - (s - w_rem);
				if (np > hp[k] && np > A->total - 1) {
					np = maxi((i64)hp[k], A->total - 1);
					w_rem = s - ((i64)hp[k] - np);
				}
			} else {
				if (np < 0) {
					bool ok2;
					if (l_side[l0] >= 0) {
						ok2 = _side_put(A, k, l0, np, t);
					} else {
						ok2 = _split_put(A, k, l0, np, t, h);
					}
					if (ok2) {
						keep[k] = 0;
						removed += 1;
						hn[k] = (int32_t)np;
						continue;
					}
					np = 0;
				}
				w_rem = maxi(0, s - ((i64)hp[k] - np));
				has_prev = true;
			}
			prev_old = hp[k];
			hn[k] = (int32_t)np;
			hm[k] = (int32_t)((i64)hp[k] - np);
		}
	} else if (sidesplit) {
		for (int k = 0; k < h; k++) {
			if (hn[k] < 0) {
				bool ok;
				if (l_side[l0] >= 0) {
					ok = _side_put(A, k, l0, hn[k], t);
				} else {
					ok = _split_put(A, k, l0, hn[k], t, h);
				}
				if (ok) {
					keep[k] = 0;
					removed += 1;
				} else {
					hn[k] = 0;
				}
			}
		}
		i64 lim = FAR;
		for (int k = 0; k < h; k++) {
			if (keep[k] == 0) {
				continue;
			}
			if (lim > FAR && hn[k] < lim) {
				hn[k] = (int32_t)lim;
			}
			lim = (i64)hn[k] + GAP;
		}
	} else {
		for (int k = 0; k < h; k++) {
			if (hn[k] >= 0) {
				break;
			}
			if (nx >= 0) {
				if (head_move) {
					_emit_left(A, k, t);
				}
				_transfer(A, k, nx, hn[k], hp[k], t);
				keep[k] = 0;
				removed += 1;
			} else if (edge_mode == EDGE_RUN_OFF || wall_on) {
				if (head_move) {
					_emit_left(A, k, t);
				}
				keep[k] = 0;
				removed += 1;
				_uid_line.erase(A->uid[k]);
				A->holds_erase(A->uid[k]);
				_gone(A->uid[k]);
			}
		}
	}
	// --- the tail ---
	i64 m_tail = s;
	i64 tail_first_new = 0;
	if (h < n_eff) {
		i64 p_h = p;
		i64 m_h;
		if (sidesplit) {
			int lastk = -1;
			for (int k = h - 1; k >= 0; k--) {
				if (keep[k] == 1) {
					lastk = k;
					break;
				}
			}
			i64 mf2 = s;
			if (lastk >= 0) {
				m_h = maxi(0, mini(mf2, ((i64)hp[lastk] - hn[lastk]) + maxi(0, (p_h - hp[lastk]) - GAP)));
			} else {
				m_h = clampi(p_h - 0, 0, mf2);
			}
		} else if (h == 0) {
			m_h = 0;
		} else {
			m_h = maxi(0, mini(s, hm[h - 1] + maxi(0, A->gap[h] - GAP)));
		}
		_seg_push(h, (int)m_h);
		tail_first_new = p_h - m_h;
		m_tail = _tail(A, h + 1, m_h, n_eff);
	} else if (h < n) {
		tail_first_new = p + A->gap[h];
	}
	// (No head when every item arrived this tick, into a ring's line not stepped yet: they stand.)
	i64 m_last = h < n_eff ? m_tail : (h > 0 ? (i64)hm[h - 1] : 0);
	// --- write the line back ---
	_emit_head(A, t, h);
	std::vector<i64> &new_head = _new_head;
	std::vector<int> &idx_keep = _idx_keep;
	new_head.clear();
	idx_keep.clear();
	for (int k = 0; k < h; k++) {
		if (keep[k] == 1) {
			new_head.push_back(hn[k]);
			idx_keep.push_back(k);
		}
	}
	bool arrived = A->arr_tick == t && A->arr > 0;
	_compact_head(A, h, idx_keep, new_head, tail_first_new, n_eff);
	n = (i64)A->uid.size();
	A->ft = t;
	A->mode = 0;
	if (wk) {
		A->w_grow = w_grow;
		A->w_tick = t;
	}
	if (gap_walk && A->sg) {
		// (A step by the old rule of a line with no gap under GAP leaves none; items that arrived this tick may.)
		A->sg = (wk || arrived) ? _short_gap(A, n) : false;
	}
	if (n == 0) {
		A->due = -1;
		_promise(A, t);
		_put_self_side(A, t);
		return;
	}
	if (arrived) {
		A->span = back_old - A->f;
	} else if (h < n_eff) {
		A->span = back_old - m_last - A->f;
	} else {
		A->span = new_head.back() - A->f;
	}
	if (arrived) {
		i64 fa = n - A->arr;
		if (h < n_eff && fa >= 1) {
			A->gap[fa] = (int32_t)(A->gap[fa] + m_last);
		}
	} else if (h < n_eff) {
		A->bp = back_old;
		A->bp_tick = t;
	} else {
		A->bp = hp[idx_keep.back()];
		A->bp_tick = t;
	}
	_emit_tail(A, t, h - removed);
	bool moved = removed > 0;
	if (!moved) {
		for (int k = 0; k < h; k++) {
			if (hn[k] != hp[k]) {
				moved = true;
				break;
			}
		}
	}
	if (!moved) {
		for (int v : _seg_v) {
			if (v != 0) {
				moved = true;
				break;
			}
		}
	}
	if (moved) {
		_wake_waiting(A);
	}
	_still = !moved;
	_schedule(A, t);
	_put_self_side(A, t);
}

void BeltSimNative::_wake_waiting(Line *A) {
	int back = A->lanes.back();
	std::vector<int> si = l_sideins[back];
	for (int f : si) {
		int id = l_line[f];
		Line *X = _line(id);
		if (X != nullptr) {
			_wake(X);
		}
	}
	if (l_kind[back] == SPLIT_OUT) {
		std::vector<int> ins;
		_split_inputs_of(back, ins);
		for (int j : ins) {
			Line *X = _line(l_line[j]);
			if (l_line[j] >= 0 && X != nullptr) {
				_wake(X);
			}
		}
	}
}

bool BeltSimNative::_split_outs_asleep(int in_lane) {
	auto it = _splitters.find(_unit(l_key[in_lane]));
	if (it == _splitters.end()) {
		return true;
	}
	int side = l_sp1[in_lane];
	// (GDScript's outs[-1] is outs[3].)
	return _asleep(it->second.outs[(side + 4) % 4]) && _asleep(it->second.outs[(2 + side + 4) % 4]);
}

bool BeltSimNative::_asleep(int lane) {
	if (lane < 0 || l_line[lane] < 0) {
		return true;
	}
	Line *X = _line(l_line[lane]);
	return X == nullptr || (X->mode == 0 && X->due < 0);
}

// (gap_walk) belt_sim.gd's _short_gap: whether any of the line's first n items stands under GAP behind the one in front.
bool BeltSimNative::_short_gap(Line *A, i64 n) {
	size_t lim = (size_t)std::min<i64>(n, (i64)A->gap.size());
	for (size_t j = 1; j < lim; j++) {
		if (A->gap[j] < GAP && !_own_gap(A, (i64)j)) {
			return true;
		}
	}
	return false;
}

i64 BeltSimNative::_min_gap(Line *A) {
	i64 m = i64(1) << 30;
	for (size_t j = 1; j < A->gap.size(); j++) {
		if (A->gap[j] < m) {
			m = A->gap[j];
		}
	}
	return m;
}

void BeltSimNative::_seg_push(int i, int v) {
	size_t n = _seg_v.size();
	if (n > 0 && _seg_v[n - 1] == v) {
		return;
	}
	_seg_i.push_back(i);
	_seg_v.push_back(v);
}

i64 BeltSimNative::_tail(Line *A, i64 i0, i64 m, i64 n_eff) {
	i64 s = A->s;
	i64 i = i0;
	while (m < s) {
		i64 k = _next_loose(A, i, n_eff);
		if (k >= n_eff) {
			break;
		}
		i64 mk = mini(s, m + A->gap[k] - GAP);
		A->gap[k] = (int32_t)(A->gap[k] - (mk - m));
		A->span -= mk - m;
		_seg_push((int)k, (int)mk);
		m = mk;
		i = k + 1;
	}
	return m;
}

i64 BeltSimNative::_next_loose(Line *A, i64 from, i64 lim) {
	const std::vector<int32_t> &g = A->gap;
	i64 k = from;
	if (from <= A->lp) {
		k = A->lp;
		while (k < lim && g[k] <= GAP) {
			k += 1;
		}
		A->lp = k;
		return k;
	}
	if (from >= A->lp2_from && from <= A->lp2) {
		k = A->lp2;
		while (k < lim && g[k] <= GAP) {
			k += 1;
		}
		A->lp2 = k;
		return k;
	}
	while (k < lim && g[k] <= GAP) {
		k += 1;
	}
	A->lp2_from = from;
	A->lp2 = k;
	return k;
}

void BeltSimNative::_compact_head(Line *A, int h, const std::vector<int> &idx_keep, const std::vector<i64> &new_head,
		i64 tail_first_new, i64 n_eff) {
	i64 n = (i64)A->uid.size();
	int removed = h - (int)idx_keep.size();
	if (removed == 0 && h == 1) {
		A->f = new_head[0];
		if (n > 1) {
			A->gap[1] = (int32_t)(tail_first_new - new_head[0]);
			if (A->gap[1] > GAP) {
				A->lp = 1;
			}
		}
		return;
	}
	bool has_tail = h < n;
	if (removed > 0) {
		std::vector<int> drop;
		size_t kk = 0;
		for (int k = 0; k < h; k++) {
			if (kk < idx_keep.size() && idx_keep[kk] == k) {
				kk += 1;
			} else {
				drop.push_back(k);
			}
		}
		for (int k = (int)drop.size() - 1; k >= 0; k--) {
			_rec_remove(A, drop[k]);
		}
		// (In place: the kept head items move to just before item h, the rest of the front goes.)
		int hk0 = (int)idx_keep.size();
		for (int q = hk0 - 1; q >= 0; q--) {
			int from = idx_keep[q];
			int to = h - hk0 + q;
			A->uid[to] = A->uid[from];
			A->itm[to] = A->itm[from];
			A->stk[to] = A->stk[from];
		}
		A->uid.erase(A->uid.begin(), A->uid.begin() + removed);
		A->itm.erase(A->itm.begin(), A->itm.begin() + removed);
		A->stk.erase(A->stk.begin(), A->stk.begin() + removed);
		A->gap.erase(A->gap.begin(), A->gap.begin() + removed);
		for (int q = 0; q < hk0; q++) {
			A->gap[q] = 0;
		}
		A->lp = maxi(1, A->lp - removed);
		if (A->lp2_from < (i64(1) << 29)) {
			A->lp2_from = maxi(1, A->lp2_from - removed);
			A->lp2 = maxi(A->lp2_from, A->lp2 - removed);
		}
	}
	int hk = (int)idx_keep.size();
	n = (i64)A->uid.size();
	if (n == 0) {
		A->f = 0;
		A->span = 0;
		return;
	}
	if (hk > 0) {
		A->f = new_head[0];
		for (int k = 1; k < hk; k++) {
			A->gap[k] = (int32_t)(new_head[k] - new_head[k - 1]);
			if (A->gap[k] > GAP && k < A->lp) {
				A->lp = k;
			}
		}
		if (has_tail) {
			A->gap[hk] = (int32_t)(tail_first_new - new_head[hk - 1]);
			if (A->gap[hk] > GAP && hk < A->lp) {
				A->lp = hk;
			}
		}
	} else {
		A->f = tail_first_new;
	}
	A->gap[0] = 0;
	A->lp = maxi(1, mini(A->lp, n));
}

// ---------------------------------------------------------------- moving items between lines

void BeltSimNative::_transfer(Line *A, int k, int nx, i64 new_pos, i64 old_pos, i64 t) {
	Line *X = _lneg(l_line[nx]);
	if (X == nullptr) {
		return;
	}
	i64 u = A->uid[k];
	i64 e = (i64)l_base[nx] + l_len[nx];
	bool done = _done(X, t);
	_materialize(X, done ? t : t - 1);
	i64 at = e + new_pos;
	int j = _insert(X, at, u, A->itm[k], A->stk[k], -1);
	if (A->holds_has(u)) {
		A->holds_erase(u);
		X->holds_add(u);
	}
	if (!done && j == (int)X->uid.size() - 1) {
		if (X->arr_tick != t) {
			X->arr_tick = t;
			X->arr = 0;
		}
		X->arr += 1;
	}
	if (j == (int)X->uid.size() - 1) {
		X->bp = e + old_pos;
		X->bp_tick = t;
	}
	if (X->mode != 0 && done) {
		_rec_set_one(X, j, (int)X->s);
		_emit_one(u, X->itm[j], X->stk[j], nx, at - l_base[nx], t, X->s, at);
	}
	if (X->mode == 0 || !done) {
		_wake(X);
	}
	_promise(X, t);
}

bool BeltSimNative::_side_put(Line *A, int k, int l0, i64 new_pos, i64 t) {
	int b = l_side[l0];
	Line *X = _lneg(l_line[b]);
	if (X == nullptr) {
		return false;
	}
	i64 jj0 = l_side_at[l0];
	i64 at = jj0 - 1 + new_pos;
	i64 top = jj0 + (side_limit ? 63 : 60);
	i64 nn = -1;
	if (side_rule) {
		// (side_rule) N: the point, one less for the lane further along the main belt (its point in the belt's front half).
		nn = jj0 < l_len[b] / 2 ? jj0 - 1 : jj0;
		at = nn + new_pos;
		top = nn + (side_limit ? 63 : 60);
	}
	i64 u = A->uid[k];
	if (X == A) {
		// Onto its own back lane (belt_sim.gd's _side_put: a loop whose end side-loads onto its start; one
		// on Aquilo crashed here, reading past _idx_keep): put in once the step has written the line back.
		i64 fit = _side_at(A, b, at, false, nn);
		if (fit > top || fit >= l_len[b]) {
			return false;
		}
		_self_side.push_back({ A, u, A->itm[k], A->stk[k], A->holds_has(u), b, at, nn });
		A->holds_erase(u);
		return true;
	}
	bool done = _done(X, t);
	_materialize(X, done ? t : t - 1);
	// (side_cut) Onto a line not stepped yet this tick: ahead of what is behind the point.
	bool cut = side_cut && !done && nn < 0;
	at = _side_at(X, b, at, cut, nn);
	if (at > top || at >= l_len[b]) {
		return false;
	}
	_side_insert(X, b, at, u, A->itm[k], A->stk[k], A->holds_has(u), t);
	A->holds_erase(u);
	if (cut) {
		n_side_cut += 1;
		if (!gap_walk) {
			_hold_drop(u);  // (the items it cut in ahead of stand till GAP behind it)
		}
	}
	if (side_ask) {
		n_side_ask += 1;
		out_side_ask.push_back(l_key[b]);
		if (l_next[b] >= 0) {
			out_side_ask.push_back(l_key[l_next[b]]);
		}
	}
	return true;
}

i64 BeltSimNative::_side_at(Line *X, int b, i64 at, bool cut, i64 nn) {
	i64 lo = l_base[b];
	i64 hi = lo + l_len[b];
	i64 n = (i64)X->uid.size();
	if (nn >= 0 && n > 0) {
		// (side_rule, belt_sim.gd's) From the items up to two gaps in front of lane b on to its end, front first: one ahead
		// of the point or where the item would land (or in front of that), and under GAP in front of where it would
		// land, puts it GAP behind itself. An item behind where it lands is no obstacle.
		i64 q2 = X->f + X->span;
		i64 j2 = n - 1;
		while (j2 > 0 && q2 - X->gap[j2] >= lo - 2 * GAP) {
			q2 -= X->gap[j2];
			j2 -= 1;
		}
		while (j2 < n) {
			if (q2 >= hi) {
				break;
			}
			i64 ql2 = q2 - lo;
			if ((ql2 < nn || ql2 <= at) && ql2 > at - GAP) {
				at = ql2 + GAP;
			}
			j2 += 1;
			if (j2 < n) {
				q2 += X->gap[j2];
			}
		}
		return at;
	}
	if (n > 0) {
		i64 q = X->f + X->span;
		i64 j = n - 1;
		while (j > 0 && q - X->gap[j] >= lo) {
			q -= X->gap[j];
			j -= 1;
		}
		if (q >= lo || lo == 0) {
			while (j < n) {
				if (q >= hi) {
					break;
				}
				i64 ql = q - lo;
				if (at - GAP < ql && ql < (cut ? at + side_cut_margin : at + GAP - 3)) {
					at = ql + GAP;
				}
				j += 1;
				if (j < n) {
					q += X->gap[j];
				}
			}
		}
	}
	return at;
}

// (side_read, belt-tjunction) A late read (as of _read_t, applied at tick) of lane i at a side-load, into `out`
// ([uid, item, pos, stack] * n, front first); false: not such a lane (read_age as before). Each item moves on by
// what the lane moves in the time (a full step a tick), but no closer than the read's own gap (at most 64) to the
// item ahead, never past the line's end; an item that could have reached the line's end in the time goes where the
// simulation has it (the front of a lane at a side-load waits for room, which the simulation knows and the read
// can't: aged as flowing it went ahead, read as listed it went back), and one the simulation already put through
// the side-load stays where it is (a read from before the join pulled it back and left a hole on the target lane,
// which the other side lane then took: the owner's T junction). Lanes of a line whose front side-loads, and lanes
// side-loaded onto whose line is stepped every tick (read_age left those as listed, late: they bounced back).
bool BeltSimNative::_side_read_fix(int i, Line *L, const std::vector<i64> &in, std::vector<i64> &out) {
	bool feeder = !L->lanes.empty() && l_side[L->lanes[0]] >= 0;
	// (Or a lane of the line leading into one: items it hands on cross where the read can't see them.)
	bool target = false;
	if (!feeder) {
		const Line *T = L;
		for (int hop = 0; hop < 2 && T != nullptr && !target; hop++) {
			for (int x : T->lanes) {
				if (!l_sideins[x].empty()) {
					target = true;
					break;
				}
			}
			int nx = T->lanes.empty() ? -1 : l_next[T->lanes[0]];
			T = (nx >= 0 && l_line[nx] >= 0) ? _lneg(l_line[nx]) : nullptr;
		}
	}
	// (gap_walk: every lane's late read is aged this way, not only a side-load's; not a line whose head stands
	// while its tail flows (read_age's own rule); on a line not flowing as one, no item further on than the
	// simulation has it. belt_sim.gd's.)
	bool wide = gap_walk && walk_age && !feeder && !target && !(L->mode == 2 && L->ck > 0 && (size_t)L->ck < L->uid.size());
	if ((!feeder && !target && !wide) || in.empty()) {
		return false;
	}
	if (walk_fix && !feeder && !target && L->mode == 0 && L->pr_v == 0 && !L->uid.empty()) {
		return false;
	}
	bool clamp_all = wide && L->mode != 1 && (!walk_fix || L->pr_v == 0);
	i64 aged = (tick - _read_t) * (i64)l_step[i];
	i64 lo = l_base[i];
	out.clear();
	// Where the simulation has each item of this lane's line now (line positions).
	std::unordered_map<i64, i64> at;
	i64 p = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			p += L->gap[j];
		}
		at[L->uid[j]] = p;
	}
	i64 prev = 0;
	i64 prev_r = 0;
	bool first = true;
	bool through = false;
	for (size_t k = 0; k + 3 < in.size(); k += 4) {
		i64 u = in[k];
		i64 r = in[k + 2];
		i64 np = std::max<i64>(r - aged, 0);
		auto f = at.find(u);
		if (f != at.end() && f->second < lo && f->second >= r + lo - aged) {
			// Already on a lane ahead in its line, as far as it can have gone since the read: it stays.
			n_side_kept += 1;
			if (gap_walk && walk_age) {
				// (gap_walk) The item behind it opens its gap from where the simulation has this one.
				through = true;
				prev = f->second - lo;
				prev_r = r;
			}
			continue;
		}
		if (f != at.end() && (side_all || clamp_all || (first && r + lo - aged <= 0))) {
			if (side_ask && !feeder && L->mode == 1 && r + lo - aged > 0 && !L->holds_has(u)) {
				// (side_ask) On a flowing line side-loaded onto (not one whose front waits at a side-load), too far
				// from its end to have stood waiting there and not held: it flowed on since the read, as any read's
				// item (the simulation's place, a join's guess, is not kept).
				n_side_clamped += 1;
			} else {
				i64 c = std::min<i64>(std::max<i64>(f->second - lo, np), r);
				if (c != np) {
					n_side_clamped += 1;
				}
				np = c;
			}
		} else if (first && r + lo - aged <= 0) {
			if (f == at.end() && _uid_line.count(u)) {
				// Gone on out of the line in the simulation (through the side-load, or on into the next line), and the
				// game's could have too: it stays.
				n_side_kept += 1;
				continue;
			}
		}
		if (through && first && r - prev_r < GAP) {
			np = std::max<i64>(np, prev + std::min<i64>(GAP, r - prev_r + std::max<i64>(prev_r - prev, 0)));
		}
		through = false;
		if (!first) {
			i64 rg = r - prev_r;
			if (gap_walk && walk_age && rg < GAP) {
				// (gap_walk) A gap under GAP in the read has opened since by what the item in front moved, up to GAP.
				rg = std::min<i64>(GAP, rg + std::max<i64>(prev_r - prev, 0));
			}
			np = std::max<i64>(np, prev + std::min<i64>(rg, GAP));
		}
		first = false;
		prev = np;
		prev_r = r;
		out.push_back(u);
		out.push_back(in[k + 1]);
		out.push_back(np);
		out.push_back(in[k + 3]);
	}
	bool keep_behind = !walk_fix || feeder || target || L->mode == 1
			|| (l_lpos[i] >= 0 && l_lpos[i] + 1 < (int)L->lanes.size()) || !l_feeders[i].empty();
	if (keep_behind) {
		// Items the simulation has on this lane that came onto it from behind since the read (which is from before
		// they came) stay, behind the read's (applied without them they went back to the lane's start and the packed
		// run behind them with them).
		std::unordered_set<i64> listed;
		for (size_t k = 0; k + 3 < in.size(); k += 4) {
			listed.insert(in[k]);
		}
		i64 len = l_len[i];
		i64 back = out.empty() ? -GAP : out[out.size() - 2];
		p = L->f;
		for (size_t j = 0; j < L->uid.size(); j++) {
			if (j > 0) {
				p += L->gap[j];
			}
			i64 c = p - lo;
			if (c >= len) {
				break;
			}
			if (c < 0 || c < len - aged || c < back + GAP - 3 || listed.count(L->uid[j])) {
				continue;
			}
			i64 row[4] = { L->uid[j], (i64)L->itm[j], c, (i64)L->stk[j] };
			out.insert(out.end(), row, row + 4);
			back = c;
			n_side_kept += 1;
		}
	}
	n_aged += (i64)(out.size() / 4);
	if (feeder || target) {
		n_side_read += 1;
	} else {
		n_side_read_wide += 1;
	}
	return true;
}

// (side_read) A late read of lane i, a lane side-loaded onto, already aged (`in`): the simulation's items on it that
// joined from a side lane after the read's tick, and fit between the read's, are kept (the read is from before
// they came). Into `out`.
void BeltSimNative::_side_keep_joined(int i, Line *L, const std::vector<i64> &in, std::vector<i64> &out) {
	i64 lo = l_base[i];
	i64 len = l_len[i];
	out = in;
	if (_side_joined.empty()) {
		return;
	}
	std::unordered_set<i64> in_read;
	for (size_t k = 0; k + 3 < in.size(); k += 4) {
		in_read.insert(in[k]);
	}
	bool kept = false;
	i64 p = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			p += L->gap[j];
		}
		i64 u = L->uid[j];
		if (p < lo || p >= lo + len || in_read.count(u)) {
			continue;
		}
		auto sj = _side_joined.find(u);
		if (sj == _side_joined.end() || sj->second <= _read_t) {
			continue;
		}
		i64 c = p - lo;
		bool fits = true;
		size_t at_k = out.size();
		for (size_t k = 0; k + 3 < out.size(); k += 4) {
			i64 dq = c - out[k + 2];
			// (side_rule: only an item of the read in front of it, or where it is, is in its way.)
			if ((side_rule && walk_age) ? (dq >= 0 && dq < GAP - 3 && in_read.count(out[k]) > 0) : (std::llabs(dq) < GAP - 3)) {
				fits = false;
				break;
			}
			if (at_k == out.size() && out[k + 2] > c) {
				at_k = k;
			}
		}
		if (!fits) {
			continue;
		}
		i64 row[4] = { u, (i64)L->itm[j], c, (i64)L->stk[j] };
		out.insert(out.begin() + (std::ptrdiff_t)at_k, row, row + 4);
		n_side_kept += 1;
		kept = true;
	}
	if (kept) {
		n_side_keep_joined += 1;
	}
}


void BeltSimNative::_side_insert(Line *X, int b, i64 at, i64 u, i64 item, i64 stack, bool held, i64 t) {
	if (side_read) {
		if (_side_joined.size() > 4096) {
			for (auto it = _side_joined.begin(); it != _side_joined.end();) {
				if (it->second < t - 600) {
					it = _side_joined.erase(it);
				} else {
					++it;
				}
			}
		}
		_side_joined[u] = t;
	}
	i64 lo = l_base[b];
	int jj = _insert(X, lo + at, u, item, stack, -1);
	if (held) {
		X->holds_add(u);
	}
	if (jj == (int)X->uid.size() - 1) {
		X->bp = lo + at;
		X->bp_tick = t;
	}
	_wake(X);
	_promise(X, t);
}

void BeltSimNative::_put_self_side(Line *A, i64 t) {
	if (_self_side.empty()) {
		return;
	}
	std::vector<SelfSide> puts;
	puts.swap(_self_side);
	for (const SelfSide &e : puts) {
		if (e.line != A) {
			_self_side.push_back(e);  // (another line's: left for the end of its own step)
			continue;
		}
		i64 at = mini(_side_at(A, e.lane, e.at, false, e.nn), (i64)l_len[e.lane] - 1);
		_side_insert(A, e.lane, at, e.uid, e.item, e.stack, e.held, t);
	}
}

// (split_wake) Each splitter output's hindmost item where it is now (the end of the tick before the one
// about to be stepped), the last one's kept.
void BeltSimNative::_note_outputs() {
	for (auto &kv : _splitters) {
		const Splitter &sp = kv.second;
		for (int q = 0; q < 4; q++) {
			int o = sp.outs[q];
			if (o < 0) {
				continue;
			}
			auto f1 = _ob1.find(o);
			_ob2[o] = f1 != _ob1.end() ? f1->second : -1;
			i64 b = -1;
			int id = l_line[o];
			if (id >= 0) {
				Line *X = _line(id);
				if (X != nullptr && !X->uid.empty()) {
					_materialize(X, tick);
					i64 qq = X->f + X->span - l_base[o];
					if (qq >= 0 && qq < l_len[o]) {
						b = qq;
					}
				}
			}
			_ob1[o] = b;
		}
		if (split_wake_r4) {
			for (int q = 0; q < 4; q++) {
				int i = sp.ins[q];
				if (i < 0) {
					continue;
				}
				auto f1 = _ib1.find(i);
				_ib2[i] = f1 != _ib1.end() ? f1->second : -1;
				_ib1[i] = _lane_sig(i, tick);
			}
		}
	}
}

// (split_wake_r4) A lane's line's front and back where they are at tick t, as one number (-1: no items).
i64 BeltSimNative::_lane_sig(int lane, i64 t) {
	int id = l_line[lane];
	if (id < 0) {
		return -1;
	}
	Line *X = _line(id);
	if (X == nullptr || X->uid.empty()) {
		return -1;
	}
	_materialize(X, t);
	return (X->f - l_base[lane] + 1048576) * 4194304 + (X->f + X->span - l_base[lane] + 1048576);
}

// (split_wake_r4) An output's hindmost item's position in it at tick t (-1: none), as _note_outputs.
i64 BeltSimNative::_out_back(int o, i64 t) {
	int id = l_line[o];
	if (id < 0) {
		return -1;
	}
	Line *X = _line(id);
	if (X == nullptr || X->uid.empty()) {
		return -1;
	}
	_materialize(X, t);
	i64 q = X->f + X->span - l_base[o];
	return (q >= 0 && q < l_len[o]) ? q : -1;
}

// (split_wake_r4) R&D's wait rule for output o of splitter sp's side, an item of input l0 waiting at t.
bool BeltSimNative::_r4_wait(const Splitter *sp, int side, int o, int l0, i64 t) {
	auto sx = _side_x.find(sp->unit * 2 + side);
	i64 lx = t - (sx != _side_x.end() ? sx->second : -100);
	auto si = _side_in.find(sp->unit * 2 + side);
	int li = si != _side_in.end() ? si->second : -1;
	int oth = li >= 0 ? sp->ins[li * 2 + side] : -1;
	bool oth_mv = false;
	if (oth >= 0) {
		auto a1 = _ib1.find(oth);
		auto a2 = _ib2.find(oth);
		oth_mv = (a1 != _ib1.end() ? a1->second : -1) != (a2 != _ib2.end() ? a2->second : -1);
	}
	i64 step = l_step[l0];
	if (oth_mv && lx * step < GAP + step) {
		return true;
	}
	int oo = sp->outs[(o == sp->outs[side] ? 1 : 0) * 2 + side];
	if (oo < 0 || lx > 3) {
		return false;
	}
	auto h1 = _ob1.find(oo);
	auto h2 = _ob2.find(oo);
	i64 b1 = h1 != _ob1.end() ? h1->second : -1;
	i64 b2 = h2 != _ob2.end() ? h2->second : -1;
	if (b1 == b2) {
		return false;
	}
	return _out_back(oo, t) != b1;
}

bool BeltSimNative::_split_put(Line *A, int k, int l0, i64 new_pos, i64 t, int h) {
	_sp_newpos = new_pos;
	auto it = _splitters.find(_unit(l_key[l0]));
	if (it == _splitters.end()) {
		return false;
	}
	Splitter *sp = &it->second;
	int half = l_sp0[l0];
	int side = l_sp1[l0];
	i64 uid = A->uid[k];
	i64 item = A->itm[k];
	// (--belt-sim-split-balance hardening: simulation guesses removed. Releasing packed-row/input holds when an
	// output looked empty and forcing out_turn let items cross early and split opposite to the game. Only
	// BeltDrawNative's starving-output bre asks remain.)
	bool packed_side = false;
	i64 hk = sp->unit * 2 + side;
	if (split_packed && !_sxp.empty()) {
		// (split_packed: a side the bridge sends packed rows for crosses only what they let go: its fronts held
		// till a row names another, the old one till its since; the `sh` holds give way to them.)
		i64 until = _packed_for(hk, t, uid, packed_side);
		if (until >= 0) {
			n_packed_held += 1;
			if (split_wake_held) {
				_sp_retry[l0] = until >= SXP_OPEN ? t + SXP_RETRY : until + 1;
			}
			return false;
		}
		auto sqit = _sq.find(hk);
		bool sq_settled = split_quiet && sqit != _sq.end() && sqit->second.settled;
		if (split_pack_fix && packed_side && !sq_settled && !_sx.count(hk)) {
			auto se = _sxp.find(hk);
			if (se != _sxp.end() && se->second.size() >= 3 && se->second[1 + half] != 0 && t - se->second[0] <= 12) {
				i64 wait_until = mini(t + 6, se->second[0] + 12);
				if (wait_until > t) {
					n_packed_held += 1;
					if (split_wake_held) {
						_sp_retry[l0] = wait_until;
					}
					return false;
				}
			}
		}
	}
	if (!packed_side && !_in_holds.empty()) {
		auto hh = _in_holds.find(l0);
		if (hh != _in_holds.end() && t > hh->second) {
			if (splitter_fix && t - hh->second >= HOLD_TTL) {
				_in_holds.erase(hh);
				_wake(A);
			} else {
				n_held += 1;
				return false;
			}
		}
	}
	if (_split_rules() && (!_sxg.empty() || !_sxq.empty() || !_sxp_in.empty())) {
		_teach(sp, side, t);
	}
	int hint_out = -1;
	int hint_hv = -1;
	bool waited = false;
	if (split_hints && !_sx.empty()) {
		auto hs = _sx.find(sp->unit * 2 + side);
		if (hs != _sx.end()) {
			int hv = _hint_for(hs->second, t, uid);
			if (hv == 2) {
				n_hint_held += 1;
				if (split_wake_held) {
					// (The game moves it on the tick after the last hint that has it at the front.)
					_sp_retry[l0] = _hint_end(hs->second, t, uid) + 1;
				}
				return false;
			}
			if (hv == 0 || hv == 1) {
				hint_hv = hv;
				hint_out = sp->outs[hv * 2 + side];
			}
		}
	}
	if (sp->out_turn[side] < 0 && sp->out_prio < 0 && sp->filter == 0) {
		i64 gk, gp;
		if (_oracle_get(uid, gk, gp)) {
			for (int hh = 0; hh < 2; hh++) {
				int o0 = sp->outs[hh * 2 + side];
				if (o0 >= 0 && l_key[o0] == gk) {
					sp->out_turn[side] = hh;
				}
			}
		}
	}
	int tries[2];
	int nt = 0;
	if (sp->filter != 0) {
		int fh = sp->out_prio >= 0 ? sp->out_prio : 0;
		tries[nt++] = sp->outs[(item == sp->filter ? fh : 1 - fh) * 2 + side];
	} else if (sp->out_prio >= 0) {
		tries[nt++] = sp->outs[sp->out_prio * 2 + side];
		tries[nt++] = sp->outs[(1 - sp->out_prio) * 2 + side];
	} else {
		int tt = (int)maxi(sp->out_turn[side], 0);
		tries[nt++] = sp->outs[tt * 2 + side];
		tries[nt++] = sp->outs[(1 - tt) * 2 + side];
	}
	if (hint_out >= 0) {
		tries[0] = hint_out;
		nt = 1;
		n_hint_steered += 1;
	}
	for (int ti = 0; ti < nt; ti++) {
		int o = tries[ti];
		if (o < 0) {
			continue;
		}
		if (_split_rules() && ti == 1 && sp->out_prio >= 0 && tries[0] >= 0) {
			_flag(sp->unit * 2 + side, 0, t + UNPRED_TTL);
		}
		if (ti == 1 && sp->out_prio >= 0 && tries[0] >= 0 && !_fallback_ok(A, k, l0, tries[0], h, t)) {
			break;
		}
		Line *X = _lneg(l_line[o]);
		if (X == nullptr) {
			continue;
		}
		_materialize(X, t);
		i64 olen = l_len[o];
		bool empty = X->uid.empty();
		i64 back_l = X->f + X->span - l_base[o];
		i64 at = olen - SPLIT_BUFFER + _sp_newpos;
		if (!empty) {
			at = maxi(at, back_l + GAP);
			if ((split_wake || _split_rules()) && at < olen && sp->in_prio < 0 && sp->out_prio < 0 && sp->filter == 0) {
				auto g1 = _ob1.find(o);
				i64 b1 = g1 != _ob1.end() ? g1->second : -1;
				auto g2 = _ob2.find(o);
				i64 b2 = g2 != _ob2.end() ? g2->second : -1;
				if (b1 >= 0 && b1 + GAP >= olen && b1 == b2) {
					auto sx = _side_x.find(sp->unit * 2 + side);
					i64 lx = t - (sx != _side_x.end() ? sx->second : -100);
					int oo = sp->outs[(o == sp->outs[side] ? 1 : 0) * 2 + side];
					bool om = false;
					if (oo >= 0) {
						auto h1 = _ob1.find(oo);
						auto h2 = _ob2.find(oo);
						om = (h1 != _ob1.end() ? h1->second : -1) != (h2 != _ob2.end() ? h2->second : -1);
					}
					if (_split_rules()) {
						// (The output stood full the tick before and has room now: crossed, as the rules say, and marked.)
						_flag(sp->unit * 2 + side, 1, t + UNPRED_TTL);
						// Note: keep compatible with split_quiet (skipping _r4_wait when split_quiet handles full/crossing waits).
						if (walk_fix && !split_quiet && split_wake_r4 && _r4_wait(sp, side, o, l0, t)) {
							n_woke += 1;
							waited = true;
							continue;
						}
					} else if (split_wake_r4) {
						if (_r4_wait(sp, side, o, l0, t)) {
							n_woke += 1;
							waited = true;
							continue;
						}
					} else if (lx >= 1 && (lx <= 2 || (lx == 3 && om))) {
						n_woke += 1;
						waited = true;
						continue;
					}
				}
			}
		}
		bool hold = false;
		if (at >= olen && sp->in_prio == half && (empty || back_l < olen - 1)) {
			at = olen - 1;
			hold = true;
		}
		if (at < olen) {
			int jj = _insert(X, l_base[o] + at, uid, item, A->stk[k], -1);
			A->holds_erase(uid);
			if (hold) {
				X->holds_add(uid);
			}
			if (jj == (int)X->uid.size() - 1) {
				X->bp = l_base[o] + at;
				X->bp_tick = t;
			}
			sp->crossed += 1;
			_side_x[sp->unit * 2 + side] = t;
			_side_in[sp->unit * 2 + side] = half;
			sp->out_turn[side] = 1 - (o == sp->outs[side] ? 0 : 1);
			sp->in_turn[side] = 1 - half;
			if (_split_rules() && sp->out_prio >= 0 && sp->filter == 0 && o != sp->outs[sp->out_prio * 2 + side]) {
				// (Into the other output than the priority's, a hint's choice included: the priority output was full.)
				_flag(sp->unit * 2 + side, 0, t + UNPRED_TTL);
			}
			if (_split_rules()) {
				// (The side this line feeds: put onto an empty line the item may reach it a step early, and one that
				// crossed here while this side was marked is no surer. Until it has had time to get there.)
				bool mk = _marked(sp->unit * 2 + side, t);
				int fl = (mk || empty) ? _run_end(X, !mk) : -1;
				if (fl >= 0 && l_kind[fl] == SPLIT_IN) {
					_flag(_unit(l_key[fl]) * 2 + l_sp1[fl], 2, t + _run_len / maxi(1, (i64)l_step[fl]) + UNPRED_TTL);
				}
			}
			_wake(X);
			_promise(X, t);
			return true;
		}
	}
	if (splitter_fix && hint_out >= 0) {
		sp->out_turn[side] = 1 - hint_hv;
	}
	if (waited && split_wake_held) {
		_sp_retry[l0] = t + 1;
	}
	if (_split_rules() && sp->in_prio < 0 && sp->out_prio < 0 && sp->filter == 0) {
		_flag(sp->unit * 2 + side, 1, t + UNPRED_TTL);
	}
	return false;
}

// (split_state) belt_sim.gd's _flag, _marked, _run_end, split_unpredicted*, _teach, _lone, _set_turns, _on_input.
void BeltSimNative::_flag(i64 hk, int r, i64 until) {
	Unpred &a = _unpred[hk];
	if (a.until[r] < tick) {
		a.n[r] += 1;  // (a new stretch of it)
	}
	a.until[r] = maxi(a.until[r], until);
}

bool BeltSimNative::_marked(i64 hk, i64 t) const {
	auto f = _unpred.find(hk);
	return f != _unpred.end() && (t <= f->second.until[0] || t <= f->second.until[1] || t <= f->second.until[2]);
}

int BeltSimNative::_run_end(Line *X, bool empty_only) {
	Line *Y = X;
	_run_len = 0;
	for (int hop = 0; hop < 16; hop++) {
		if (empty_only && Y != X && !Y->uid.empty()) {
			return -1;
		}
		_run_len += Y->total;
		int fl = Y->lanes[0];
		if (l_kind[fl] == SPLIT_IN || l_side[fl] >= 0) {
			return fl;
		}
		int nx = l_next[fl];
		if (nx < 0 || l_line[nx] < 0) {
			return -1;
		}
		Y = _lneg(l_line[nx]);
		if (Y == nullptr) {
			return -1;
		}
	}
	return -1;
}

int BeltSimNative::split_unpredicted(i64 unit, i64 side) {
	int bits = 0;
	auto sp = _splitters.find(unit);
	if (sp != _splitters.end() && sp->second.taught[side] == 0) {
		bits |= UNPRED_ASSUMED;
	}
	auto f = _unpred.find(unit * 2 + side);
	if (f != _unpred.end()) {
		for (int r = 0; r < 3; r++) {
			if (tick <= f->second.until[r]) {
				bits |= 1 << r;
			}
		}
	}
	return bits;
}

Dictionary BeltSimNative::split_unpredicted_counts() {
	Dictionary d;
	for (const auto &e : _unpred) {
		Array a;
		a.push_back(e.second.n[0]);
		a.push_back(e.second.n[1]);
		a.push_back(e.second.n[2]);
		d[e.first] = a;
	}
	return d;
}

int BeltSimNative::split_unpredicted_lane(i64 key) {
	auto ki = _key_idx.find(key);
	if (ki == _key_idx.end()) {
		return -1;
	}
	int i = ki->second;
	if (l_kind[i] != SPLIT_IN && l_kind[i] != SPLIT_OUT) {
		return -1;
	}
	auto sp = _splitters.find(_unit(key));
	if (sp == _splitters.end()) {
		return -1;
	}
	for (int j = 0; j < 4; j++) {
		if (sp->second.outs[j] == i || sp->second.ins[j] == i) {
			return split_unpredicted(sp->second.unit, j % 2);
		}
	}
	return -1;
}

void BeltSimNative::_teach(Splitter *sp, int side, i64 t) {
	i64 hk = sp->unit * 2 + side;
	auto gi = _sxg.find(hk);
	if (gi != _sxg.end() && !gi->second.done && t > gi->second.t) {
		gi->second.done = true;
		_lone(hk, gi->second);
	}
	auto qi = _sxq.find(hk);
	if (qi != _sxq.end()) {
		std::vector<i64> &q = qi->second;
		size_t j = 0;
		while (j + 3 < q.size() && q[j] < t) {
			i64 nu = q[j + 1];
			int nh = (int)q[j + 2];
			int ot = 1 - nh;
			int it = q[j + 3] < 0 ? -1 : 1 - (int)q[j + 3];
			int still = _on_input(sp, side, nu);
			if (still >= 0) {
				ot = nh;
				it = still;
			}
			_set_turns(sp, side, ot, it);
			j += 4;
		}
		if (j >= q.size()) {
			_sxq.erase(qi);
		} else if (j > 0) {
			q.erase(q.begin(), q.begin() + (std::ptrdiff_t)j);
		}
	}
	auto pi = _sxp_in.find(hk);
	if (pi != _sxp_in.end() && t > pi->second.t) {
		SxpIn p = pi->second;
		_sxp_in.erase(pi);
		int still2 = _on_input(sp, side, p.uid);
		_set_turns(sp, side, -1, still2 >= 0 ? still2 : 1 - p.half);
	}
}

void BeltSimNative::_lone(i64 hk, SxGroup &g) {
	if (g.pt < 0) {
		if (!split_quiet) {
			return;
		}
		if (g.outs[0].size() + g.outs[1].size() == 1) {
			i64 nu = g.outs[0].empty() ? g.outs[1][0] : g.outs[0][0];
			int nh = g.outs[0].empty() ? 1 : 0;
			i64 unit = _floordiv(hk, 2);
			int side = (int)(hk - unit * 2);
			auto sit = _splitters.find(unit);
			if (sit != _splitters.end()) {
				int ik = _on_input(&sit->second, side, nu);
				if (ik >= 0) {
					std::vector<i64> &q = _sxq[hk];
					q.push_back(g.t);
					q.push_back(nu);
					q.push_back(nh);
					q.push_back(ik);
				}
			}
		}
		return;
	}
	i64 nu = 0;
	int nh = -1;
	int nn = 0;
	for (int h = 0; h < 2; h++) {
		for (i64 u : g.outs[h]) {
			if (!g.pouts.count(u)) {
				nn += 1;
				nu = u;
				nh = h;
			}
		}
	}
	if (nn != 1) {
		return;
	}
	i64 ik = -1;
	if (nu == g.pin0 && nu != g.pin1) {
		ik = 0;
	} else if (nu == g.pin1 && nu != g.pin0) {
		ik = 1;
	}
	std::vector<i64> &q = _sxq[hk];
	q.push_back(g.t);
	q.push_back(nu);
	q.push_back(nh);
	q.push_back(ik);
}

void BeltSimNative::_set_turns(Splitter *sp, int side, int ot, int it) {
	n_taught += 1;
	bool ch = false;
	if (ot >= 0 && sp->out_prio < 0 && sp->filter == 0) {
		ch = sp->out_turn[side] != ot;
		sp->out_turn[side] = ot;
		sp->taught[side] = 1;
	}
	if (it >= 0 && sp->in_prio < 0) {
		ch = ch || sp->in_turn[side] != it;
		sp->in_turn[side] = it;
	}
	if (ch) {
		n_taught_changed += 1;
	}
}

int BeltSimNative::_on_input(const Splitter *sp, int side, i64 uid) {
	auto f = _uid_line.find(uid);
	if (f == _uid_line.end() || f->second < 0) {
		return -1;
	}
	Line *L = _lneg(f->second);
	if (L == nullptr || L->lanes.empty()) {
		return -1;
	}
	int fl = L->lanes[0];
	if (l_kind[fl] == SPLIT_IN && _unit(l_key[fl]) == sp->unit && l_sp1[fl] == side) {
		return l_sp0[fl];
	}
	return -1;
}

void BeltSimNative::set_split_quiet(bool v) {
	if (v == split_quiet) {
		return;
	}
	split_quiet = v;
	if (!v) {
		_clear_split_quiet();
	}
}

void BeltSimNative::_clear_split_quiet() {
	_sq.clear();
	_sq_chk.clear();
	out_split_ask.clear();
	if (!split_state) {
		_sxg.clear();
		_sxq.clear();
		_sxp_in.clear();
	}
}

void BeltSimNative::_erase_splitter_side(i64 hk) {
	_sq.erase(hk);
	_sq_chk.erase(hk);
	_sxg.erase(hk);
	_sxq.erase(hk);
	_sx.erase(hk);
	_sxp.erase(hk);
	_sxp_in.erase(hk);
}

void BeltSimNative::_lane_uids(int i, std::vector<i64> &out) const {
	out.clear();
	if (i < 0 || l_alive[i] == 0 || l_line[i] < 0) {
		return;
	}
	const Line *L = _line(l_line[i]);
	if (L == nullptr) {
		return;
	}
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	i64 pos = (L->mode == 1 && tick > L->ft) ? L->f - (i64)L->s * (tick - L->ft) : L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
			if (L->mode == 2 && tick > L->ft && (int)j == L->ck) {
				pos -= (i64)L->s * (tick - L->ft);
			}
		}
		if (pos >= hi) {
			break;
		}
		if (pos < lo && !(lo == 0 && pos < 0)) {
			continue;
		}
		out.push_back(L->uid[j]);
	}
}

void BeltSimNative::_sq_trigger_bre(const Splitter *sp, int side, i64 now) {
	if (sp == nullptr) {
		return;
	}
	i64 hk = sp->unit * 2 + side;
	auto sqi = _sq.find(hk);
	if (sqi == _sq.end() || !sqi->second.settled || now < sqi->second.ask_until) {
		return;
	}
	SqSide &sq = sqi->second;
	int cand[4] = { sp->outs[side], sp->outs[2 + side], sp->ins[side], sp->ins[2 + side] };
	i64 ask_key = 0;
	for (int ci = 0; ci < 4; ci++) {
		int li = cand[ci];
		if (li >= 0 && l_alive[li] == 1) {
			ask_key = l_key[li];
			break;
		}
	}
	sq.settled = false;
	sq.hints = 0;
	sq.settled_at = -1;
	sq.ask_until = now + 60;
	_sq_chk.erase(hk);
	n_sq_mismatch += 1;
	if (ask_key != 0) {
		n_sq_bre += 1;
		out_split_ask.push_back(ask_key);
	}
}

void BeltSimNative::_sq_lane_bre(int i, i64 eval_t) {
	if (!split_quiet || i < 0 || (l_kind[i] != SPLIT_IN && l_kind[i] != SPLIT_OUT)) {
		return;
	}
	auto spi = _splitters.find(_unit(l_key[i]));
	if (spi == _splitters.end()) {
		return;
	}
	const Splitter *sp = &spi->second;
	int side = -1;
	for (int k = 0; k < 4; k++) {
		if (sp->outs[k] == i || sp->ins[k] == i) {
			side = k % 2;
			break;
		}
	}
	if (side < 0) {
		return;
	}
	i64 hk = sp->unit * 2 + side;
	auto sqi = _sq.find(hk);
	if (sqi == _sq.end() || !sqi->second.settled) {
		return;
	}
	i64 ev = eval_t >= 0 ? eval_t : (_read_t >= 0 ? _read_t : tick);
	if (ev <= sqi->second.settled_at || tick < sqi->second.ask_until) {
		return;
	}
	_sq_trigger_bre(sp, side, tick);
}

void BeltSimNative::_check_sq_hints(i64 t) {
	if (!split_quiet || _sq_chk.empty()) {
		return;
	}
	std::vector<i64> keys;
	keys.reserve(_sq_chk.size());
	for (const auto &e : _sq_chk) {
		keys.push_back(e.first);
	}
	auto has_uid = [](const std::vector<i64> &xs, i64 u) -> bool {
		return u > 0 && std::find(xs.begin(), xs.end(), u) != xs.end();
	};
	for (i64 hk : keys) {
		auto it = _sq_chk.find(hk);
		if (it == _sq_chk.end()) {
			continue;
		}
		i64 unit = _floordiv(hk, 2);
		int side = (int)(hk - unit * 2);
		auto sqi = _sq.find(hk);
		auto spi = _splitters.find(unit);
		if (sqi == _sq.end() || !sqi->second.settled || spi == _splitters.end()) {
			_sq_chk.erase(it);
			continue;
		}
		SqSide &sq = sqi->second;
		const Splitter *sp = &spi->second;
		std::vector<SqVerify> &vec = it->second;
		bool triggered = false;
		while (!vec.empty() && vec.front().t <= t) {
			SqVerify v = std::move(vec.front());
			vec.erase(vec.begin());
			if (v.t <= sq.settled_at || t < sq.ask_until) {
				continue;
			}
			std::vector<i64> g0(v.o0.rbegin(), v.o0.rend());
			std::vector<i64> g1(v.o1.rbegin(), v.o1.rend());
			std::vector<i64> sim_o0, sim_o1, sim_i0, sim_i1;
			_lane_uids(sp->outs[side], sim_o0);
			_lane_uids(sp->outs[2 + side], sim_o1);
			_lane_uids(sp->ins[side], sim_i0);
			_lane_uids(sp->ins[2 + side], sim_i1);
			bool bad = false;
			if (v.t == t) {
				bool has_pred = false;
				for (i64 u : sim_o0) { if (u >= PRED_UID0) { has_pred = true; break; } }
				if (!has_pred) { for (i64 u : sim_o1) { if (u >= PRED_UID0) { has_pred = true; break; } } }
				if (!has_pred) { for (i64 u : g0) { if (u >= PRED_UID0) { has_pred = true; break; } } }
				if (!has_pred) { for (i64 u : g1) { if (u >= PRED_UID0) { has_pred = true; break; } } }
				if (!has_pred) {
					if (sim_o0 != g0 || sim_o1 != g1) {
						bad = true;
					}
				} else {
					if (sim_o0.size() != g0.size() || sim_o1.size() != g1.size()) {
						bad = true;
					} else {
						for (size_t k = 0; k < sim_o0.size(); k++) {
							if (sim_o0[k] < PRED_UID0 && g0[k] < PRED_UID0 && sim_o0[k] != g0[k]) {
								bad = true;
								break;
							}
						}
						if (!bad) {
							for (size_t k = 0; k < sim_o1.size(); k++) {
								if (sim_o1[k] < PRED_UID0 && g1[k] < PRED_UID0 && sim_o1[k] != g1[k]) {
									bad = true;
									break;
								}
							}
						}
					}
				}
				if (!bad && ((v.in0 > 0 && (has_uid(sim_o0, v.in0) || has_uid(sim_o1, v.in0))) ||
						(v.in1 > 0 && (has_uid(sim_o0, v.in1) || has_uid(sim_o1, v.in1))))) {
					bad = true;
				}
			}
			if (!bad) {
				for (i64 u : g0) {
					if (has_uid(sim_i0, u) || has_uid(sim_i1, u) || has_uid(sim_o1, u)) {
						bad = true;
						break;
					}
				}
			}
			if (!bad) {
				for (i64 u : g1) {
					if (has_uid(sim_i0, u) || has_uid(sim_i1, u) || has_uid(sim_o0, u)) {
						bad = true;
						break;
					}
				}
			}
			if (bad) {
				_sq_trigger_bre(sp, side, t);
				triggered = true;
				break;
			}
			n_sq_verified_ok += 1;
		}
		if (!triggered && vec.empty()) {
			_sq_chk.erase(hk);
		}
	}
}

// (split_reconcile) Whether a read of splitter lane i differs from the simulation only by when items crossed, or
// by a lane's lag (belt_sim.gd's _split_timing): the other lanes' reads counted are those in the same batch,
// whatever their tick.
bool BeltSimNative::_split_timing(int i, Line *L, const std::vector<i64> &items, i64 lo, i64 hi) {
	i64 unit = _unit(l_key[i]);
	i64 rt = _read_t >= 0 ? _read_t : tick;
	auto it = _splitters.find(unit);
	if (it == _splitters.end()) {
		return false;
	}
	const Splitter *sp = &it->second;
	int side = l_kind[i] == SPLIT_IN ? l_sp1[i] : -1;
	if (side < 0) {
		for (int k = 0; k < 4; k++) {
			if (sp->outs[k] == i) {
				side = k % 2;
			}
		}
	}
	static const std::vector<i64> none;
	auto hs = _sx.find(unit * 2 + side);
	const std::vector<i64> &ha = hs != _sx.end() ? hs->second : none;
	std::unordered_set<i64> mine;
	for (size_t k = 0; k + 3 < items.size(); k += 4) {
		mine.insert(items[k]);
	}
	std::unordered_set<i64> have;
	i64 pos = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		if (pos >= hi) {
			break;
		}
		if (pos < lo && !(lo == 0 && pos < 0)) {
			continue;
		}
		i64 u = L->uid[j];
		have.insert(u);
		if (mine.count(u)) {
			continue;
		}
		bool ok = false;
		auto e = _sx_batch.find(u);
		if (e != _sx_batch.end()) {
			ok = e->second.first != l_key[i] && _unit(e->second.first) == unit;
		}
		if (!ok && !ha.empty()) {
			int hv = _hint_for(ha, rt, u);
			ok = l_kind[i] == SPLIT_OUT ? hv == 2 : (hv == 0 || hv == 1);
		}
		if (!ok) {
			return false;
		}
	}
	if (splitter_fix && (size_t)have.size() != items.size() / 4) {
		return false;
	}
	for (size_t k = 0; k + 3 < items.size(); k += 4) {
		i64 u = items[k];
		if (have.count(u)) {
			continue;
		}
		auto ul = _uid_line.find(u);
		if (ul == _uid_line.end() || ul->second < 0) {
			return false;
		}
		Line *O = _line(ul->second);
		if (O == nullptr) {
			return false;
		}
		_materialize(O, tick);
		int m = -1;
		for (size_t x = 0; x < O->uid.size(); x++) {
			if (O->uid[x] == u) {
				m = (int)x;
				break;
			}
		}
		if (m < 0) {
			return false;
		}
		i64 q = O->f;
		for (int x = 1; x <= m; x++) {
			q += O->gap[x];
		}
		int ol = O->lanes[_lane_at(O, q)];
		if (_unit(l_key[ol]) == unit && (l_kind[ol] == SPLIT_IN || l_kind[ol] == SPLIT_OUT)) {
			continue;
		}
		bool feeder = false;
		if (l_kind[i] == SPLIT_IN) {
			for (int f : l_feeders[i]) {
				feeder = feeder || f == ol;
			}
		}
		if (!feeder && !(l_kind[i] == SPLIT_OUT && l_next[i] == ol)) {
			return false;
		}
	}
	return true;
}

// (split_hints) What the hints queued for a splitter side at tick t or later say of item uid (belt_sim.gd's
// _hint_for): 2 at an input's front, 0 or 1 that output half's, -1 nothing.
int BeltSimNative::_hint_for(const std::vector<i64> &a, i64 t, i64 uid) {
	int out = -1;
	for (size_t j = 0; j + SX_STRIDE <= a.size(); j += SX_STRIDE) {
		if (a[j] < t) {
			continue;
		}
		if (a[j + 3] == uid || a[j + 4] == uid) {
			return 2;
		}
		if (out < 0) {
			if (a[j + 1] == uid) {
				out = 0;
			} else if (a[j + 2] == uid) {
				out = 1;
			}
		}
	}
	return out;
}

// (split_wake_held) The last tick (t or later) a queued hint has item uid at its input's front (t - 1: none).
i64 BeltSimNative::_hint_end(const std::vector<i64> &a, i64 t, i64 uid) {
	i64 e = t - 1;
	for (size_t j = 0; j + SX_STRIDE <= a.size(); j += SX_STRIDE) {
		if (a[j] >= t && a[j] > e && (a[j + 3] == uid || a[j + 4] == uid)) {
			e = a[j];
		}
	}
	return e;
}

// (split_packed) Whether a packed row of side hk holds item uid at tick t (belt_sim.gd's _packed_for): the tick it is
// held to (SXP_OPEN: an open front, till a later row), -1 not held; managed: the side goes by fresh rows.
i64 BeltSimNative::_packed_for(i64 hk, i64 t, i64 uid, bool &managed) {
	managed = false;
	auto e = _sxp.find(hk);
	if (e == _sxp.end()) {
		return -1;
	}
	const std::vector<i64> &a = e->second;
	if (a.size() < 3 || t - a[0] > SXP_TTL) {
		return -1;
	}
	managed = a[1] != 0 || a[2] != 0 || a.size() > 3;
	if (uid != 0 && (a[1] == uid || a[2] == uid)) {
		return SXP_OPEN;
	}
	for (size_t j = 3; j + 1 < a.size(); j += 2) {
		if (a[j] == uid && t <= a[j + 1]) {
			return a[j + 1];
		}
	}
	return -1;
}

// (split_packed) A packed row (`bs.sx` with out0 -1; belt_sim.gd's add_split_packed): at at_tick side `side`'s inputs had
// in0, in1 at their fronts (0: none); a front it names in place of another lets the old one go from since + 1, its input
// tried again then (asleep till a row otherwise).
void BeltSimNative::add_split_packed(i64 unit, i64 side, i64 at_tick, i64 since, i64 in0, i64 in1) {
	if (!split_packed) {
		return;
	}
	n_packed_rows += 1;
	i64 hk = unit * 2 + side;
	if (split_quiet) {
		auto sqi = _sq.find(hk);
		if (sqi != _sq.end() && sqi->second.settled && at_tick >= sqi->second.settled_at) {
			return;
		}
	}
	std::vector<i64> &a = _sxp[hk];
	if (a.size() < 3) {
		a.assign(3, 0);
		a[0] = at_tick;
	}
	if (at_tick < a[0]) {
		return;  // (an older row than one already had, come late: its fronts are past)
	}
	a[0] = at_tick;
	std::vector<i64> keep(a.begin(), a.begin() + 3);
	for (size_t j = 3; j + 1 < a.size(); j += 2) {
		if (a[j + 1] >= tick) {
			keep.push_back(a[j]);
			keep.push_back(a[j + 1]);
		}
	}
	a.swap(keep);
	auto sit = _splitters.find(unit);
	i64 fr[2] = { in0, in1 };
	if (_split_rules()) {
		// (One front replaced, the other as it was: that input crossed last. _teach)
		bool c0 = in0 >= 0 && in0 != a[1] && a[1] != 0;
		bool c1 = in1 >= 0 && in1 != a[2] && a[2] != 0;
		if (c0 != c1) {
			SxpIn p;
			p.t = at_tick;
			p.uid = c0 ? a[1] : a[2];
			p.half = c0 ? 0 : 1;
			_sxp_in[hk] = p;
		} else {
			_sxp_in.erase(hk);
		}
	}
	for (int h = 0; h < 2; h++) {
		i64 nu = fr[h];
		i64 ou = a[1 + h];
		if (nu < 0 || nu == ou) {
			continue;
		}
		if (ou != 0) {
			a.push_back(ou);
			a.push_back(since);
		}
		a[1 + h] = nu;
		if (sit != _splitters.end()) {
			int l0 = sit->second.ins[h * 2 + side];
			if (l0 >= 0 && l_line[l0] >= 0) {
				Line *L = _line(l_line[l0]);
				i64 at = maxi(since + 1, tick + 1);
				_sp_retry[l0] = at;
				if (L != nullptr && (L->due < 0 || L->due > at)) {
					_set_due(L, at);
				}
			}
		}
	}
	if (a[1] == 0 && a[2] == 0 && a.size() <= 3) {
		_sxp.erase(hk);
	}
	if (tick - _sxp_sweep >= SX_SWEEP) {
		_sxp_sweep = tick;
		for (auto e = _sxp.begin(); e != _sxp.end();) {
			if (e->second.empty() || tick - e->second[0] > SXP_TTL) {
				e = _sxp.erase(e);
			} else {
				++e;
			}
		}
	}
}

// (split_hints) A crossing hint (`bs.sx`; belt_sim.gd's add_split_hint).
void BeltSimNative::add_split_hint(i64 unit, i64 side, i64 at_tick, i64 out0, i64 out1, i64 in0, i64 in1) {
	if (!split_hints) {
		return;
	}
	i64 hk = unit * 2 + side;
	if (_split_rules()) {
		// (belt_sim.gd's _sxg: the hints by tick, a finished group's lone crossing queued for _teach.)
		auto gi = _sxg.find(hk);
		if (gi == _sxg.end()) {
			SxGroup g;
			g.t = at_tick;
			g.in0 = in0;
			g.in1 = in1;
			gi = _sxg.emplace(hk, g).first;
		} else if (at_tick > gi->second.t) {
			SxGroup &o = gi->second;
			if (!o.done) {
				_lone(hk, o);
			}
			SxGroup g;
			g.t = at_tick;
			g.in0 = in0;
			g.in1 = in1;
			g.pt = o.t;
			for (int h = 0; h < 2; h++) {
				for (i64 u : o.outs[h]) {
					g.pouts.insert(u);
				}
			}
			g.pin0 = o.in0;
			g.pin1 = o.in1;
			gi->second = g;
		}
		if (at_tick == gi->second.t) {
			if (out0 != 0) {
				gi->second.outs[0].push_back(out0);
			}
			if (out1 != 0) {
				gi->second.outs[1].push_back(out1);
			}
		}
	}
	if (split_quiet) {
		i64 outp = 0;
		for (int line = 1; line <= 8; line++) {
			int j = _lane_index(unit * 8 + line);
			if (j >= 0 && l_alive[j] == 1) {
				outp = _floordiv((i64)l_extra[j], 3) % 3;
				break;
			}
		}
		bool can_settle = (outp == 0);
		SqSide &sq = _sq[hk];
		if (!sq.settled) {
			if (at_tick > sq.last_hint_t) {
				sq.last_hint_t = at_tick;
				sq.hints += 1;
				n_sq_hints += 1;
			}
			if (sq.hints >= 2 && can_settle) {
				sq.settled = true;
				sq.settled_at = at_tick;
				n_sq_settled_ev += 1;
				_sxp.erase(hk);
				_sxp_in.erase(hk);
				auto spi = _splitters.find(unit);
				if (spi != _splitters.end()) {
					for (int h = 0; h < 2; h++) {
						int li = spi->second.ins[h * 2 + (int)side];
						if (li >= 0 && _in_holds.erase(li) > 0 && tick >= 0 && l_line[li] >= 0) {
							Line *L = _line(l_line[li]);
							if (L != nullptr) {
								_wake(L);
							}
						}
					}
				}
			}
		} else if (at_tick > sq.settled_at) {
			if (at_tick > tick) {
				std::vector<SqVerify> &chk = _sq_chk[hk];
				auto itv = chk.end();
				for (auto vit = chk.begin(); vit != chk.end(); ++vit) {
					if (vit->t == at_tick) {
						itv = vit;
						break;
					}
				}
				if (itv == chk.end()) {
					SqVerify v;
					v.t = at_tick;
					if (out0 != 0) {
						v.o0.push_back(out0);
					}
					if (out1 != 0) {
						v.o1.push_back(out1);
					}
					v.in0 = in0;
					v.in1 = in1;
					auto ins = chk.begin();
					while (ins != chk.end() && ins->t < at_tick) {
						++ins;
					}
					chk.insert(ins, std::move(v));
				} else {
					if (out0 != 0) {
						itv->o0.push_back(out0);
					}
					if (out1 != 0) {
						itv->o1.push_back(out1);
					}
					if (in0 != 0) {
						itv->in0 = in0;
					}
					if (in1 != 0) {
						itv->in1 = in1;
					}
				}
			} else if (tick >= sq.ask_until) {
				auto spi = _splitters.find(unit);
				if (spi != _splitters.end()) {
					const Splitter *sp = &spi->second;
					std::vector<i64> sim_o0, sim_o1, sim_i0, sim_i1;
					_lane_uids(sp->outs[(int)side], sim_o0);
					_lane_uids(sp->outs[2 + (int)side], sim_o1);
					_lane_uids(sp->ins[(int)side], sim_i0);
					_lane_uids(sp->ins[2 + (int)side], sim_i1);
					auto has_uid = [](const std::vector<i64> &xs, i64 u) -> bool {
						return u > 0 && std::find(xs.begin(), xs.end(), u) != xs.end();
					};
					bool bad = false;
					if (out0 > 0 && (has_uid(sim_i0, out0) || has_uid(sim_i1, out0) || has_uid(sim_o1, out0))) {
						bad = true;
					}
					if (!bad && out1 > 0 && (has_uid(sim_i0, out1) || has_uid(sim_i1, out1) || has_uid(sim_o0, out1))) {
						bad = true;
					}
					if (!bad && at_tick == tick) {
						if ((in0 > 0 && (has_uid(sim_o0, in0) || has_uid(sim_o1, in0))) ||
								(in1 > 0 && (has_uid(sim_o0, in1) || has_uid(sim_o1, in1)))) {
							bad = true;
						}
					}
					if (bad) {
						_sq_trigger_bre(sp, (int)side, tick);
					} else if (at_tick > sq.last_hint_t) {
						sq.last_hint_t = at_tick;
						n_sq_verified_ok += 1;
					}
				}
			}
		}
	}
	std::vector<i64> &a = _sx[hk];
	size_t j = 0;
	while (j < a.size() && a[j] < tick) {
		j += SX_STRIDE;
	}
	if (j > 0) {
		a.erase(a.begin(), a.begin() + (std::ptrdiff_t)j);
	}
	a.push_back(at_tick);
	a.push_back(out0);
	a.push_back(out1);
	a.push_back(in0);
	a.push_back(in1);
	if (tick - _sx_sweep >= SX_SWEEP) {
		_sx_sweep = tick;
		for (auto e = _sx.begin(); e != _sx.end();) {
			const std::vector<i64> &b = e->second;
			if (b.empty() || b[b.size() - SX_STRIDE] < tick) {
				e = _sx.erase(e);
			} else {
				++e;
			}
		}
	}
}

bool BeltSimNative::_fallback_ok(Line *A, int k, int l0, int prio, int h, i64 t) {
	if (h > 1 && k != 1) {
		if ((i64)_hp[1] - _hp[k] <= GAP) {
			return true;
		}
		Line *X = _lneg(l_line[prio]);
		if (X == nullptr) {
			return false;
		}
		_materialize(X, t);
		if (!X->uid.empty() && X->f + X->span - l_base[prio] + GAP > l_len[prio] && (i64)_hn[1] - GAP < 0) {
			_sp_newpos = (i64)_hn[1] - GAP;
			return true;
		}
		return false;
	}
	int x = l0;
	for (int ii = 0; ii < 64; ii++) {
		const std::vector<int> &f = l_feeders[x];
		if (f.size() != 1) {
			break;
		}
		x = f[0];
		if (_lane_has_items(x, t)) {
			return false;
		}
	}
	return true;
}

bool BeltSimNative::_lane_has_items(int x, i64 t) {
	int id = l_line[x];
	Line *L = _line(id);
	if (id < 0 || L == nullptr) {
		return false;
	}
	if (L->uid.empty()) {
		return false;
	}
	_materialize(L, !_done(L, t) ? maxi(L->ft, t - 1) : t);
	i64 lo = l_base[x];
	i64 hi = lo + l_len[x];
	i64 q = L->f;
	for (size_t j = 0; j < L->uid.size(); j++) {
		if (j > 0) {
			q += L->gap[j];
		}
		if (q >= hi) {
			return false;
		}
		if (q >= lo || lo == 0) {
			return true;
		}
	}
	return false;
}

int BeltSimNative::_insert(Line *X, i64 pos, i64 uid, i64 item, i64 stack, int rv) {
	int n = (int)X->uid.size();
	X->sg = true;
	_uid_line[uid] = X->id;
	if (n == 0) {
		X->uid.push_back(uid);
		X->itm.push_back((int32_t)item);
		X->stk.push_back((int32_t)stack);
		X->gap.push_back(0);
		X->f = pos;
		X->span = 0;
		X->lp = 1;
		X->rs.assign(1, 0);
		X->rv.assign(1, rv);
		_number(X, 0);
		return 0;
	}
	i64 back = X->f + X->span;
	if (pos > back || (pos == back && uid > X->uid[n - 1])) {
		X->uid.push_back(uid);
		X->itm.push_back((int32_t)item);
		X->stk.push_back((int32_t)stack);
		X->gap.push_back((int32_t)(pos - back));
		X->span += pos - back;
		_rec_append(X, rv);
		if (pos - back > GAP && n < X->lp) {
			X->lp = n;
		}
		_number(X, n);
		return n;
	}
	i64 q = X->f;
	int j = 0;
	while (j < n) {
		if (j > 0) {
			q += X->gap[j];
		}
		if (q > pos || (q == pos && X->uid[j] > uid)) {
			break;
		}
		j += 1;
	}
	if (j == 0) {
		X->uid.insert(X->uid.begin(), uid);
		X->itm.insert(X->itm.begin(), (int32_t)item);
		X->stk.insert(X->stk.begin(), (int32_t)stack);
		X->gap.insert(X->gap.begin() + 1, (int32_t)(q - pos));
		X->gap[0] = 0;
		X->f = pos;
		X->span += q - pos;
	} else {
		i64 prev = q - X->gap[j];
		X->uid.insert(X->uid.begin() + j, uid);
		X->itm.insert(X->itm.begin() + j, (int32_t)item);
		X->stk.insert(X->stk.begin() + j, (int32_t)stack);
		X->gap.insert(X->gap.begin() + j, (int32_t)(pos - prev));
		X->gap[j + 1] = (int32_t)(q - pos);
	}
	_rec_insert(X, j, rv);
	X->lp = 1;
	X->lp2_from = i64(1) << 30;
	if (X->mode == 2) {
		X->mode = 0;
	}
	_number(X, j);
	return j;
}

void BeltSimNative::_remove_at(Line *X, int j) {
	int n = (int)X->uid.size();
	if (n == 1) {
		X->uid.clear();
		X->itm.clear();
		X->stk.clear();
		X->gap.clear();
		X->span = 0;
		X->rs.clear();
		X->rv.clear();
		return;
	}
	if (j == 0) {
		X->f += X->gap[1];
		X->span -= X->gap[1];
		X->gap.erase(X->gap.begin() + 1);
		X->gap[0] = 0;
	} else if (j == n - 1) {
		X->span -= X->gap[j];
		X->gap.erase(X->gap.begin() + j);
	} else {
		X->gap[j + 1] += X->gap[j];
		X->gap.erase(X->gap.begin() + j);
	}
	X->uid.erase(X->uid.begin() + j);
	X->itm.erase(X->itm.begin() + j);
	X->stk.erase(X->stk.begin() + j);
	_rec_remove(X, j);
	X->lp = 1;
	X->lp2_from = i64(1) << 30;
	if (X->mode == 2 && X->ck >= j) {
		X->mode = 0;
	}
}

void BeltSimNative::_touched(Line *L) {
	L->sg = true;
	L->mode = 0;
	L->ft = tick;
	_wake(L);
	_wake_waiting(L);
	_promise(L, tick);
}

// ---------------------------------------------------------------- scheduling and promises

void BeltSimNative::_schedule(Line *A, i64 t) {
	i64 n = (i64)A->uid.size();
	i64 s = A->s;
	i64 F = A->f;
	A->ft = t;
	int l0 = A->lanes[0];
	i64 len0 = l_len[l0];
	int nx = l_next[l0];
	bool sidesplit = _is_sidesplit(l0);
	if (s <= 0) {
		_enter_mode(A, t, 0, 0);
		A->due = -1;
		_promise(A, t);
		return;
	}
	i64 K = NEVER;
	if (F < 0) {
		K = 0;
	} else {
		K = F / s;
	}
	if (nx < 0 && edge_mode == EDGE_ORACLE && !sidesplit) {
		K = mini(K, F >= len0 ? (F - len0) / s + 1 : 0);
	} else if (sidesplit && F < len0 && (!A->holds.empty() || _min_gap(A) < GAP)) {
		// (Its last lane's gaps under 64 are put back to 64 every tick: stepped every tick then.)
		K = 0;
	} else if (sidesplit) {
		K = mini(K, F >= len0 ? (F - len0) / s + 1 : NEVER);
	}
	if (!gap_walk && !_drop_held.empty() && _drop_hold_on(A, t)) {
		K = 0;  // (drop_hold: a held item under GAP: stepped every tick, as the hold rule moves it)
	}
	// (gap_walk) A gap under GAP opens a step a tick (or its item goes back): stepped every tick while there is one.
	bool walk_busy = gap_walk && A->sg && _short_gap(A, n);
	if (walk_busy) {
		K = 0;
	}
	if (A->arr_tick == t && A->arr > 0) {
		K = 0;
	}
	bool has = false;
	i64 D0 = 0;
	i64 v = 0;
	bool ahead_ok = true;
	if (!(F < len0 && (sidesplit || nx < 0))) {
		int x = nx;
		i64 off = 0;
		while (x >= 0 && off <= WALK) {
			if (l_off[x] == 1) {
				break;
			}
			Line *X = _lneg(l_line[x]);
			if (X == nullptr) {
				break;
			}
			if (!X->uid.empty()) {
				if (!_done(X, t)) {
					ahead_ok = false;
					break;
				}
				i64 e = (i64)l_base[x] + l_len[x];
				i64 a = X->pr_pos - X->pr_v * (t - X->pr_t) - e - off;
				has = true;
				D0 = F - a;
				v = X->pr_v;
				break;
			}
			off += (i64)l_base[x] + l_len[x];
			x = l_next[X->lanes[0]];
		}
	}
	if (!ahead_ok) {
		K = 0;
		prof[6] += 1;
	} else if (has) {
		i64 Ka = NEVER;
		if (D0 >= GAP) {
			if (D0 + v < GAP + s) {
				Ka = 0;
			} else if (v >= s) {
				Ka = NEVER;
			} else {
				Ka = (D0 + v - GAP - s) / (s - v) + 1;
			}
		} else {
			Ka = v >= s ? NEVER : 0;
		}
		K = mini(K, Ka);
		if (gap_walk && D0 < GAP) {
			walk_busy = true;  // (its front under GAP behind the item in front: it stands or goes back till GAP)
			K = 0;
		}
	}
	i64 sxp_u = -1;
	bool sxp_active = false;
	if ((split_pack_fix || walk_fix) && l_kind[l0] == SPLIT_IN && split_packed && !_sxp.empty() && n > 0) {
		bool sm = false;
		sxp_u = _packed_for(_unit(l_key[l0]) * 2 + l_sp1[l0], t, A->uid[0], sm);
		sxp_active = sxp_u >= 0;
	}
	bool can_split_sleep = !walk_busy || (walk_fix && sxp_active);
	// A lane leading out (set_wall): stepped every tick until its front stands at a wall no later one moves.
	bool wall_lane = nx < 0 && !sidesplit && _walled(l_key[l0]);
	bool wall_blocked = false;
	if (wall_lane) {
		K = 0;
		const Wall *w = _wall_at(l_key[l0], t + 1);
		wall_blocked = n > 0 && _wall_settled(l_key[l0], t) && (w == nullptr || (w->uid == A->uid[0] && F == w->pos));
	}
	if (K >= 1) {
		_enter_mode(A, t, 1, 0);
		_set_due(A, K < NEVER ? t + K + 1 : -1);
	} else {
		bool blocked = false;
		if (has && v == 0 && D0 <= GAP) {
			blocked = true;
		} else if (wall_lane) {
			blocked = wall_blocked;
		} else if (F == 0 && nx < 0 && !sidesplit && edge_mode == EDGE_STOP) {
			blocked = true;
		}
		if (walk_busy) {
			blocked = false;
		}
		if (blocked && !sidesplit && !(nx < 0 && edge_mode == EDGE_ORACLE && F < len0) &&
				!(A->arr_tick == t && A->arr > 0)) {
			i64 k = _next_loose(A, 1, n);
			if (k >= n) {
				_enter_mode(A, t, 0, 0);
				A->due = -1;
			} else {
				i64 K2 = (A->gap[k] - GAP) / s;
				if (K2 >= 1) {
					_enter_mode(A, t, 2, k);
					_set_due(A, t + K2 + 1);
				} else {
					why_tick[8] += 1;
					A->mode = 0;
					_set_due(A, t + 1);
				}
			}
		} else if (split_pack_fix && can_split_sleep && _still && F <= 0 && sxp_active) {
			_enter_mode(A, t, 0, 0);
			_set_due(A, sxp_u >= SXP_OPEN ? t + SXP_RETRY : sxp_u + 1);
		} else if (can_split_sleep && sidesplit && _still && F < len0 &&
				((l_side[l0] >= 0 && _asleep(l_side[l0])) || (l_kind[l0] == SPLIT_IN && _split_outs_asleep(l0)))) {
			// (Its items' records standing too: belt_sim.gd.)
			_enter_mode(A, t, 0, 0);
			i64 wake_at = -1;
			if (splitter_fix && l_kind[l0] == SPLIT_IN && _in_holds.count(l0)) {
				wake_at = maxi(t + 1, _in_holds[l0] + HOLD_TTL);
			}
			if (split_wake_held && l_kind[l0] == SPLIT_IN && !_sp_retry.empty()) {
				// (Held by a hint or a timed wait: tried again when it ends, not when a read comes.)
				auto rr = _sp_retry.find(l0);
				if (rr != _sp_retry.end()) {
					if (rr->second > t) {
						wake_at = wake_at < 0 ? rr->second : mini(wake_at, rr->second);
					} else {
						_sp_retry.erase(rr);
					}
				}
			}
			if (wake_at >= 0) {
				_set_due(A, wake_at);
			} else {
				A->due = -1;
			}
		} else {
			prof[5] += 1;
			int why = 6;
			if (A->arr_tick == t && A->arr > 0) {
				why = 4;
			} else if (sidesplit) {
				why = 1;
			} else if (F < s) {
				why = 5;
			} else if (has && v > 0) {
				why = 3;
			} else if (has) {
				why = 7;
			}
			why_tick[why] += 1;
			A->mode = 0;
			_set_due(A, t + 1);
		}
	}
	_promise(A, t);
}

void BeltSimNative::_enter_mode(Line *A, i64 t, int mode, i64 ck) {
	A->mode = mode;
	A->ck = ck;
	A->ft = t;
	if (mode == 1) {
		_emit_pattern(A, t, (int)A->s);
	} else if (mode == 2) {
		_emit_pattern2(A, t, ck);
	} else {
		_emit_pattern(A, t, 0);
	}
}

void BeltSimNative::_promise(Line *A, i64 t) {
	bool has = !A->uid.empty();
	i64 pos = 0;
	i64 v = 0;
	if (has) {
		pos = _back_at(A, t);
		if (A->mode != 0) {
			v = A->s;
		} else if (A->due == t + 1 && A->bp_tick == t) {
			v = maxi(0, A->bp - pos);
		}
	}
	bool worse = false;
	bool changed = false;
	if (has != A->pr_has) {
		changed = true;
		worse = has;
	} else if (has) {
		i64 pred = A->pr_pos - A->pr_v * (t - A->pr_t);
		if (pos > pred || v < A->pr_v) {
			worse = true;
		}
		if (pos != pred || v != A->pr_v) {
			changed = true;
		}
	}
	A->pr_has = has;
	A->pr_pos = pos;
	A->pr_t = t;
	A->pr_v = v;
	if (changed) {
		_wake_readers(A, worse, 0);
	}
}

void BeltSimNative::_wake_readers(Line *A, bool worse, int depth) {
	int back = A->lanes.back();
	// (Copies: waking only reschedules, but stay safe against the lists changing.)
	for (int f : l_feeders[back]) {
		_wake_one(l_line[f], worse, depth);
	}
	for (int f : l_sideins[back]) {
		_wake_one(l_line[f], worse, depth);
	}
	if (l_kind[back] == SPLIT_OUT) {
		std::vector<int> ins;
		_split_inputs_of(back, ins);
		for (int j : ins) {
			_wake_one(l_line[j], worse, depth);
		}
	}
}

void BeltSimNative::_wake_one(int id, bool worse, int depth) {
	if (id < 0) {
		return;
	}
	Line *R = _line(id);
	if (R == nullptr) {
		return;
	}
	if (R->uid.empty()) {
		if (depth < 12) {
			_wake_readers(R, worse, depth + 1);
		}
		return;
	}
	if (!worse && R->mode == 1) {
		return;
	}
	_wake(R);
}

// ---------------------------------------------------------------- records (output)

void BeltSimNative::_gone(i64 uid, int why) {
	_forget_seen(uid);
	_num.erase(uid);
	if (verify_hand && !_hsw_prov.empty()) {
		_hsw_prov.erase(uid);
	}
	if (emit_changes) {
		out_gone.push_back(uid);
		out_gone_tick.push_back(_in_step ? _cur_t : tick);
		out_gone_at.push_back((int32_t)out_uid.size());
		out_gone_why.push_back(why);
	}
}

void BeltSimNative::_emit_one(i64 uid, i64 item, i64 stack, int lane, i64 pos, i64 t, i64 v, i64 line_pos) {
	if (!emit_changes) {
		return;
	}
	if (_win_on && _gated(lane)) {
		n_gated += 1;
		return;
	}
	out_uid.push_back(uid);
	out_item.push_back((int32_t)item);
	out_stack.push_back((int32_t)stack);
	out_key.push_back(l_key[lane]);
	out_pos.push_back((int32_t)pos);
	out_tick.push_back(t);
	out_speed.push_back((int32_t)v);
	out_reach.push_back((int32_t)(v > 0 ? line_pos : 0));
	out_run.push_back((int32_t)(v > 0 ? pos + ((l_kind[lane] == STRAIGHT && l_run[lane] >= 0) ? l_run[lane] : 0) : 0));
	auto nm = _num.find(uid);
	out_num.push_back(nm != _num.end() ? nm->second : -1);
}

// (turn_id) belt_sim.gd's _number: item j of line L numbered if it has no number yet.
void BeltSimNative::_number(Line *L, int j) {
	i64 u = L->uid[j];
	if (_num.count(u)) {
		return;
	}
	i64 n = _num_next;
	auto a = j > 0 ? _num.find(L->uid[j - 1]) : _num.end();
	auto b = j + 1 < (int)L->uid.size() ? _num.find(L->uid[j + 1]) : _num.end();
	if (a != _num.end()) {
		n = a->second + 1;
	} else if (b != _num.end()) {
		n = b->second - 1;
	}
	_set_num(u, n);
}

// (turn_id) belt_sim.gd's _number_all: a line's items without a number numbered from the numbered ones beside them.
void BeltSimNative::_number_all(Line *L) {
	int n = (int)L->uid.size();
	for (int k = 1; k < n; k++) {
		auto a = _num.find(L->uid[k - 1]);
		if (!_num.count(L->uid[k]) && a != _num.end()) {
			_set_num(L->uid[k], a->second + 1);
		}
	}
	for (int k = n - 2; k >= 0; k--) {
		auto b = _num.find(L->uid[k + 1]);
		if (!_num.count(L->uid[k]) && b != _num.end()) {
			_set_num(L->uid[k], b->second - 1);
		}
	}
	for (int k = 0; k < n; k++) {
		_number(L, k);
	}
}

void BeltSimNative::_set_num(i64 u, i64 n) {
	i64 m = ((n % NUMS) + NUMS) % NUMS;  // (belt_sim.gd: never negative, -1 meaning none)
	_num[u] = m;
	_num_next = std::max<i64>(_num_next, m + 1);
}

int BeltSimNative::_lane_at(Line *L, i64 pos) {
	if (L->lanes.size() == 1 || pos < 0) {
		return 0;
	}
	int k = upper_index(L->base, pos) - 1;
	return (int)clampi(k, 0, (i64)L->lanes.size() - 1);
}

void BeltSimNative::_rec_append(Line *X, int v) {
	int n = (int)X->uid.size() - 1;
	size_t r = X->rv.size();
	if (r > 0 && X->rv[r - 1] == v) {
		return;
	}
	X->rs.push_back(n);
	X->rv.push_back(v);
}

int BeltSimNative::_rec_index(Line *X, i64 j) {
	int k = upper_index(X->rs, j) - 1;
	return k > 0 ? k : 0;
}

void BeltSimNative::_rec_insert(Line *X, int j, int v) {
	int old_n = (int)X->uid.size() - 1;
	std::vector<int32_t> &nrs = _nrs;
	std::vector<int32_t> &nrv = _nrv;
	nrs.clear();
	nrv.clear();
	bool placed = false;
	size_t R = X->rs.size();
	for (size_t k = 0; k < R; k++) {
		int st = X->rs[k];
		int en = k + 1 < R ? X->rs[k + 1] : old_n;
		int vv = X->rv[k];
		if (en <= j) {
			nrs.push_back(st);
			nrv.push_back(vv);
		} else if (st >= j) {
			if (!placed) {
				nrs.push_back(j);
				nrv.push_back(v);
				placed = true;
			}
			nrs.push_back(st + 1);
			nrv.push_back(vv);
		} else {
			nrs.push_back(st);
			nrv.push_back(vv);
			nrs.push_back(j);
			nrv.push_back(v);
			nrs.push_back(j + 1);
			nrv.push_back(vv);
			placed = true;
		}
	}
	if (!placed) {
		nrs.push_back(j);
		nrv.push_back(v);
	}
	X->rs.swap(nrs);
	X->rv.swap(nrv);
	_rec_norm(X);
}

void BeltSimNative::_rec_remove(Line *X, int j) {
	std::vector<int32_t> &nrs = _nrs;
	std::vector<int32_t> &nrv = _nrv;
	nrs.clear();
	nrv.clear();
	int n = (int)X->uid.size();
	size_t R = X->rs.size();
	for (size_t k = 0; k < R; k++) {
		int st = X->rs[k];
		int en = k + 1 < R ? X->rs[k + 1] : n + 1;
		int ns = st <= j ? st : st - 1;
		int ne = en <= j ? en : en - 1;
		if (ne > ns) {
			nrs.push_back(ns);
			nrv.push_back(X->rv[k]);
		}
	}
	X->rs.swap(nrs);
	X->rv.swap(nrv);
	_rec_norm(X);
}

void BeltSimNative::_rec_set_one(Line *X, int j, int v) {
	int r = _rec_index(X, j);
	if (X->rv[r] == v) {
		return;
	}
	int st = X->rs[r];
	int en = (size_t)r + 1 < X->rs.size() ? X->rs[r + 1] : (int)X->uid.size();
	int old_v = X->rv[r];
	std::vector<int32_t> &nrs = _nrs;
	std::vector<int32_t> &nrv = _nrv;
	nrs.assign(X->rs.begin(), X->rs.begin() + r);
	nrv.assign(X->rv.begin(), X->rv.begin() + r);
	if (st < j) {
		nrs.push_back(st);
		nrv.push_back(old_v);
	}
	nrs.push_back(j);
	nrv.push_back(v);
	if (j + 1 < en) {
		nrs.push_back(j + 1);
		nrv.push_back(old_v);
	}
	nrs.insert(nrs.end(), X->rs.begin() + r + 1, X->rs.end());
	nrv.insert(nrv.end(), X->rv.begin() + r + 1, X->rv.end());
	X->rs.swap(nrs);
	X->rv.swap(nrv);
	_rec_norm(X);
}

void BeltSimNative::_rec_norm(Line *X) {
	int n = (int)X->uid.size();
	std::vector<int32_t> &rs = X->rs;
	std::vector<int32_t> &rv = X->rv;
	// In place: the write index never passes the read index.
	size_t w = 0;
	for (size_t k = 0; k < rs.size(); k++) {
		int st = rs[k];
		if (st >= n) {
			break;
		}
		if (w > 0 && rv[w - 1] == rv[k]) {
			continue;
		}
		if (w > 0 && rs[w - 1] == st) {
			rv[w - 1] = rv[k];
			continue;
		}
		rs[w] = st;
		rv[w] = rv[k];
		w += 1;
	}
	rs.resize(w);
	rv.resize(w);
	if (w == 0 && n > 0) {
		rs.push_back(0);
		rv.push_back(-1);
	} else if (w > 0) {
		rs[0] = 0;
	}
}

void BeltSimNative::_emit_head(Line *A, i64 t, int h) {
	for (int k = 0; k < h; k++) {
		if (!head_move) {
			// (As before: the step it was given, items that left not emitted.)
			if (_keep[k] == 0) {
				continue;
			}
			if (_hm[k] < 0) {
				_emit_left(A, k, t);  // (gap_walk: pushed back; standing where it went)
				continue;
			}
			int r = _rec_index(A, k);
			if (A->rv[r] != _hm[k]) {
				int li = _lane_at(A, _hp[k]);
				_emit_one(A->uid[k], A->itm[k], A->stk[k], A->lanes[li], (i64)_hp[k] - A->base[li], t - 1, _hm[k], _hp[k]);
				_rec_set_one(A, k, _hm[k]);
			}
			continue;
		}
		_emit_left(A, k, t);
	}
}

// (The move is where it went, hn, not the step it was given: waiting items move less. Items that
// leave the line too, emitted before they go: as far as its exit.)
void BeltSimNative::_emit_left(Line *A, int k, i64 t) {
	int32_t m = _hp[k] - _hn[k];
	int r = _rec_index(A, k);
	if (m < 0) {
		// Pushed back (a gap behind an item waiting at a splitter or side-load): standing where it went.
		int lb = _lane_at(A, _hn[k]);
		_emit_one(A->uid[k], A->itm[k], A->stk[k], A->lanes[lb], (i64)_hn[k] - A->base[lb], t, 0, _hn[k]);
		_rec_set_one(A, k, 0);
		return;
	}
	if (A->rv[r] != m) {
		int li = _lane_at(A, _hp[k]);
		int lane = A->lanes[li];
		_emit_one(A->uid[k], A->itm[k], A->stk[k], lane, (i64)_hp[k] - A->base[li], t - 1, m, _hp[k]);
		_rec_set_one(A, k, m);
	}
}

void BeltSimNative::_emit_tail(Line *A, i64 t, int hk) {
	if (_seg_i.empty()) {
		return;
	}
	i64 n = (i64)A->uid.size();
	int h_old = _seg_i[0];
	int removed_shift = h_old - hk;
	i64 pos = -1;
	i64 pos_i = -1;
	for (size_t si = 0; si < _seg_i.size(); si++) {
		i64 a = _seg_i[si] - removed_shift;
		i64 b = si + 1 < _seg_i.size() ? (i64)(_seg_i[si + 1] - removed_shift) : n;
		if (A->arr_tick == t) {
			b = mini(b, n - A->arr);
		}
		i64 v = _seg_v[si];
		if (a >= b) {
			continue;
		}
		int r = _rec_index(A, a);
		i64 j = a;
		bool differs = false;
		while (j < b) {
			i64 en = (size_t)r + 1 < A->rs.size() ? (i64)A->rs[r + 1] : n;
			i64 e2 = mini(en, b);
			if (A->rv[r] != v) {
				differs = true;
				if (pos_i < 0 || pos_i > j) {
					pos = A->f;
					pos_i = 0;
				}
				while (pos_i < j) {
					pos_i += 1;
					pos += A->gap[pos_i];
				}
				i64 q = pos;
				i64 qi = pos_i;
				while (qi < e2) {
					i64 old = q + v;
					int li = _lane_at(A, old);
					int lane = A->lanes[li];
					_emit_one(A->uid[qi], A->itm[qi], A->stk[qi], lane, old - A->base[li], t - 1, v, old);
					qi += 1;
					if (qi < n) {
						q += A->gap[qi];
					}
				}
			}
			j = e2;
			r += 1;
		}
		if (differs) {
			_rec_set_range(A, (int)a, (int)b, (int)v);
		}
	}
}

void BeltSimNative::_rec_set_range(Line *X, int a, int b, int v) {
	if (a >= b) {
		return;
	}
	int n = (int)X->uid.size();
	std::vector<int32_t> &nrs = _nrs;
	std::vector<int32_t> &nrv = _nrv;
	nrs.clear();
	nrv.clear();
	bool placed = false;
	size_t R = X->rs.size();
	for (size_t k = 0; k < R; k++) {
		int st = X->rs[k];
		int en = k + 1 < R ? X->rs[k + 1] : n;
		if (en <= a || st >= b) {
			if (st >= b && !placed) {
				nrs.push_back(a);
				nrv.push_back(v);
				placed = true;
			}
			nrs.push_back(st);
			nrv.push_back(X->rv[k]);
			continue;
		}
		if (st < a) {
			nrs.push_back(st);
			nrv.push_back(X->rv[k]);
		}
		if (!placed) {
			nrs.push_back(a);
			nrv.push_back(v);
			placed = true;
		}
		if (en > b) {
			nrs.push_back(b);
			nrv.push_back(X->rv[k]);
		}
	}
	if (!placed) {
		nrs.push_back(a);
		nrv.push_back(v);
	}
	X->rs.swap(nrs);
	X->rv.swap(nrv);
	_rec_norm(X);
}

void BeltSimNative::_emit_pattern(Line *A, i64 t, int v) {
	_emit_range_if(A, t, 0, (i64)A->uid.size(), v);
}

void BeltSimNative::_emit_pattern2(Line *A, i64 t, i64 ck) {
	_emit_range_if(A, t, 0, ck, 0);
	_emit_range_if(A, t, ck, (i64)A->uid.size(), A->s);
}

void BeltSimNative::_emit_range_if(Line *A, i64 t, i64 a, i64 b, i64 v) {
	if (a >= b || (A->rv.size() == 1 && A->rv[0] == v)) {
		return;
	}
	i64 n = (i64)A->uid.size();
	int r = _rec_index(A, a);
	i64 j = a;
	i64 pos = A->f;
	i64 pi = 0;
	bool any = false;
	while (j < b) {
		i64 en = (size_t)r + 1 < A->rs.size() ? (i64)A->rs[r + 1] : n;
		i64 e2 = mini(en, b);
		if (A->rv[r] != v) {
			any = true;
			while (pi < j) {
				pi += 1;
				pos += A->gap[pi];
			}
			i64 q = pos;
			i64 qi = pi;
			while (qi < e2) {
				int li = _lane_at(A, q);
				_emit_one(A->uid[qi], A->itm[qi], A->stk[qi], A->lanes[li], q - A->base[li], t, v, q);
				qi += 1;
				if (qi < n) {
					q += A->gap[qi];
				}
			}
		}
		j = e2;
		r += 1;
	}
	if (any) {
		_rec_set_range(A, (int)a, (int)b, (int)v);
	}
}

Dictionary BeltSimNative::debug_links() {
	_relink();
	i64 nxt = 0, side = 0, split = 0, none = 0;
	for (size_t i = 0; i < l_key.size(); i++) {
		if (l_alive[i] == 0) {
			continue;
		}
		if (l_next[i] >= 0) {
			nxt += 1;
		} else if (l_side[i] >= 0) {
			side += 1;
		} else if (l_kind[i] == SPLIT_IN) {
			split += 1;
		} else {
			none += 1;
		}
	}
	Dictionary d;
	d["next"] = nxt;
	d["side"] = side;
	d["split"] = split;
	d["none"] = none;
	return d;
}

Dictionary BeltSimNative::debug_item(i64 uid) {
	auto it = _uid_line.find(uid);
	if (it == _uid_line.end() || it->second < 0) {
		return Dictionary();
	}
	Line *L = _line(it->second);
	if (L == nullptr) {
		return Dictionary();
	}
	PackedInt64Array keys;
	for (int x : L->lanes) {
		keys.append(l_key[x]);
	}
	PackedInt32Array base;
	for (int b : L->base) {
		base.append(b);
	}
	PackedInt32Array gap;
	for (int32_t g : L->gap) {
		gap.append(g);
	}
	PackedInt64Array uids;
	for (i64 u : L->uid) {
		uids.append(u);
	}
	Array pr;
	pr.append(L->pr_has);
	pr.append(L->pr_pos);
	pr.append(L->pr_t);
	pr.append(L->pr_v);
	Dictionary d;
	d["lanes"] = keys;
	d["base"] = base;
	d["mode"] = L->mode;
	d["due"] = L->due;
	d["ft"] = L->ft;
	d["f"] = L->f;
	d["span"] = L->span;
	d["gap"] = gap;
	d["uid"] = uids;
	d["lp"] = L->lp;
	d["ck"] = L->ck;
	d["ord"] = L->ord;
	d["pr"] = pr;
	d["done"] = L->done_tick;
	return d;
}

PackedInt64Array BeltSimNative::get_prof() const {
	PackedInt64Array a;
	for (i64 v : prof) {
		a.append(v);
	}
	return a;
}

void BeltSimNative::set_prof(const PackedInt64Array &a) {
	for (int k = 0; k < 8; k++) {
		prof[k] = k < a.size() ? a[k] : 0;
	}
}

PackedInt64Array BeltSimNative::get_why_tick() const {
	PackedInt64Array a;
	for (i64 v : why_tick) {
		a.append(v);
	}
	return a;
}

void BeltSimNative::set_why_tick(const PackedInt64Array &a) {
	for (int k = 0; k < 10; k++) {
		why_tick[k] = k < a.size() ? a[k] : 0;
	}
}

PackedInt64Array BeltSimNative::get_step_us() const {
	PackedInt64Array a;
	a.append(step_us[0]);
	a.append(step_us[1]);
	return a;
}

void BeltSimNative::set_step_us(const PackedInt64Array &a) {
	step_us[0] = a.size() > 0 ? a[0] : 0;
	step_us[1] = a.size() > 1 ? a[1] : 0;
}

// ======================================================================== verify before apply (belt-predict P7)
// belt_sim.gd's twin (same names). The bridge's lane groups (`lg`) can cut the simulation's lines (verify_groups); its
// groups' summaries (`gs`) are claims checked at their tick (queue kind 12): agreement stamps the group's lanes
// verified at that tick, and a per-lane read (sl / pc / sh) of a verified lane at that tick or before that would change
// nothing drawn is skipped; a mismatch (past the pending ticks after an event) names the group for
// take_verify_mismatches (the client asks for it whole: `gre`), and a whole group read (`gr`, queue kind 13) swaps it
// on one tick.

void BeltSimNative::set_verify_groups(bool v) {
	if (v == verify_groups) {
		return;
	}
	verify_groups = v;
	// (The lines round every grouped lane are made again, cut or joined the new way.)
	for (const auto &e : _vgrp) {
		int i = _lane_index(e.first);
		if (i >= 0) {
			_relines.add(i);
			_dirty_any = true;
		}
	}
}

void BeltSimNative::set_lane_group(i64 key, i64 gid, i64 flags) {
	auto it = _vgrp.find(key);
	bool had = it != _vgrp.end();
	if (gid == 0) {
		if (!had) {
			return;
		}
		_vgrp.erase(it);
	} else {
		if (had && it->second.first == gid && it->second.second == (int)flags) {
			return;
		}
		_vgrp[key] = { gid, (int)flags };
	}
	if (verify_groups) {
		int i = _lane_index(key);
		if (i >= 0) {
			_relines.add(i);
			_dirty_any = true;
		}
	}
}

// (_joinable, verify_groups) Lane a goes on into lane b: both grouped by the bridge, in different groups, and not a
// soft cut between them (a's group soft-cut at its front, b's at its back): cut there.
bool BeltSimNative::_vjoin(int a, int b) const {
	if (!verify_groups || _vgrp.empty()) {
		return true;
	}
	auto ga = _vgrp.find(l_key[a]);
	auto gb = _vgrp.find(l_key[b]);
	if (ga == _vgrp.end() || gb == _vgrp.end()) {
		return true;
	}
	if (ga->second.first == gb->second.first) {
		return true;
	}
	return (ga->second.second & 2) != 0 && (gb->second.second & 4) != 0;
}

void BeltSimNative::_vmark(i64 key, i64 t) {
	if (verify_summary || verify_stats_on) {
		_vevent[key] = t;
	}
}

void BeltSimNative::_vmark_line(int line_id, i64 t) {
	if (!verify_summary && !verify_stats_on) {
		return;
	}
	Line *L = _line(line_id);
	if (L == nullptr) {
		return;
	}
	for (int lane : L->lanes) {
		_vevent[l_key[lane]] = t;
	}
}

// The summary of lanes `keys` (front first) now, as belt_sim_group_sum.lua makes it: count, id hash, front pos (along
// the lanes, from the first's exit), hash of kinds and stacks; step: the first lane's speed. False when a lane isn't
// known.
bool BeltSimNative::_vsum(const std::vector<i64> &keys, bool light, i64 &n, i64 &ih, i64 &fp, i64 &h, i64 &step) {
	const i64 MOD = (i64)1 << 31;
	n = 0;
	ih = 0;
	fp = -1;
	h = 0;
	step = 0;
	size_t z = keys.size();
	if (z == 0) {
		return false;
	}
	_relink();
	i64 off = 0;
	for (size_t j = 0; j < z; j++) {
		int i = _lane_index(keys[j]);
		if (i < 0 || l_alive[i] == 0) {
			return false;
		}
		if (j == 0) {
			step = l_step[i];
		}
		if (!light || j == 0 || j + 1 == z) {
			Line *L = _line(l_line[i]);
			if (L == nullptr) {
				return false;
			}
			_materialize(L, tick);
			i64 lo = l_base[i];
			i64 hi = lo + l_len[i];
			i64 pos = L->f;
			for (size_t q = 0; q < L->uid.size(); q++) {
				if (q > 0) {
					pos += L->gap[q];
				}
				if (pos < lo) {
					continue;
				}
				if (pos >= hi) {
					break;
				}
				i64 st = std::min<i64>(4, L->stk[q]);
				if (n == 0) {
					fp = off + pos - lo;
				}
				n += 1;
				ih = (((ih * 31 + L->uid[q] * 4 + st) % MOD) + MOD) % MOD;
				h = (h * 31 + (i64)L->itm[q] * 8 + st) % MOD;
			}
		}
		off += l_len[i];
	}
	return true;
}

PackedInt64Array BeltSimNative::group_summary(const PackedInt64Array &keys, bool light) {
	std::vector<i64> k((size_t)keys.size());
	for (int64_t j = 0; j < keys.size(); j++) {
		k[(size_t)j] = keys[j];
	}
	i64 n, ih, fp, h, step;
	PackedInt64Array out;
	if (!_vsum(k, light, n, ih, fp, h, step)) {
		return out;
	}
	out.append(n);
	out.append(ih);
	out.append(fp);
	out.append(h);
	out.append(step);
	return out;
}

// Whether lane i's items, as drawn (kind, stack, place within one tick's travel), are those of read `items`.
bool BeltSimNative::_lane_draws_same(int i, const std::vector<i64> &items) {
	i64 most = 0;
	return _lane_diff(i, items, most) == 0;
}

// (--belt-verify-exact) Exact verify-before-apply comparison: count, kind, stack, and position within 1/256 rounding
// guard ONLY (never l_step[i]).
bool BeltSimNative::_lane_exact_same(int i, const std::vector<i64> &items) {
	if (i < 0 || l_alive[i] == 0) {
		return false;
	}
	_relink();
	if (l_line[i] < 0) {
		return false;
	}
	Line *L = _line(l_line[i]);
	if (L == nullptr) {
		return false;
	}
	_materialize(L, tick);
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	int nl = (int)(items.size() / 4);
	i64 pos = L->f;
	int m = 0;
	for (int j = 0; j < (int)L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		if (pos < lo) {
			continue;
		}
		if (pos >= hi) {
			break;
		}
		if (m >= nl) {
			return false;
		}
		if (L->itm[j] != items[(size_t)m * 4 + 1] || std::min<i64>(4, L->stk[j]) != std::min<i64>(4, items[(size_t)m * 4 + 3])) {
			return false;
		}
		if (std::llabs((pos - lo) - items[(size_t)m * 4 + 2]) > EXACT_POS_TOL) {
			return false;
		}
		m += 1;
	}
	return m == nl;
}

void BeltSimNative::_queue_exact_gre(i64 gid) {
	if (gid == 0 || _exact_gre_pend.size() >= 65536) {
		return;
	}
	_exact_gre_pend.push_back(gid);
}

PackedInt64Array BeltSimNative::take_exact_gre() {
	PackedInt64Array out;
	if (_exact_gre_pend.empty()) {
		return out;
	}
	std::unordered_set<i64> seen;
	for (i64 gid : _exact_gre_pend) {
		if (gid != 0 && seen.insert(gid).second) {
			out.append(gid);
		}
	}
	_exact_gre_pend.clear();
	return out;
}

bool BeltSimNative::_vexact_group_read(const QItem &q, i64 now) {
	struct GLCheck {
		i64 key;
		int i;
		std::vector<i64> items;
	};
	std::vector<GLCheck> gls;
	const std::vector<i64> &a = q.items;
	size_t x = 0;
	while (x + 2 <= a.size()) {
		i64 n = a[x + 1];
		if (!wirecount::fits(n, (i64)x + 2, (i64)a.size(), 4)) {
			break;
		}
		std::vector<i64> lane_items(a.begin() + (ptrdiff_t)(x + 2), a.begin() + (ptrdiff_t)(x + 2 + (size_t)n * 4));
		gls.push_back({ a[x], _lane_index(a[x]), std::move(lane_items) });
		x += 2 + (size_t)n * 4;
	}
	for (const GLCheck &e : gls) {
		if (!_ldr.empty()) {
			_ldr_read(e.key, q.tick, e.items);
		}
		if (!_pred.empty()) {
			_pred_read(e.key, q.tick, e.items);
		}
		if (verify_hand && !_hsw_prov.empty()) {
			_hsw_read(e.key, q.tick, e.items);
		}
	}
	bool all_exact = !gls.empty();
	for (const GLCheck &e : gls) {
		if (!_lane_exact_same(e.i, e.items)) {
			all_exact = false;
			break;
		}
	}
	if (all_exact) {
		for (const GLCheck &e : gls) {
			_vremap(e.i, e.items);
			_vtick[e.key] = q.tick;
			if (q.tick > l_read[e.i]) {
				l_read[e.i] = q.tick;
			}
			_mark_snap(e.key);
		}
		if (!_pred_keep.empty()) {
			_pred_after_read();
		}
		if (!_hsw_keep.empty()) {
			_hsw_after_read();
		}
		_vs[V_VERIFY_EXACT_OK] += 1;
		n_skipped_agreeing += 1;
		return true;
	}
	_vs[V_VERIFY_EXACT_MISMATCH] += 1;
	return false;
}

bool BeltSimNative::_vexact_lane_read(std::vector<QItem> &due, std::vector<uint8_t> &consumed, size_t di, i64 now, int ri) {
	const QItem &q = due[di];
	if (_lane_exact_same(ri, q.items)) {
		_vremap(ri, q.items);
		_vtick[q.a] = q.tick;
		if (!_vx_first.empty()) {
			_vx_first.erase(q.a);
		}
		if (q.kind == 4 && ri >= 0 && l_kind[ri] == SPLIT_IN) {
			_in_holds[ri] = tick;
		}
		if (!_pred_keep.empty()) {
			_pred_after_read();
		}
		if (!_hsw_keep.empty()) {
			_hsw_after_read();
		}
		_vs[V_VERIFY_EXACT_OK] += 1;
		n_skipped_agreeing += 1;
		consumed[di] = 2;
		return true;
	}
	_relink();
	Line *L = (ri >= 0 && l_alive[ri] == 1 && l_line[ri] >= 0) ? _line(l_line[ri]) : nullptr;
	if (L == nullptr) {
		return false;
	}
	if (L->lanes.size() == 1) {
		_vtick[q.a] = q.tick;
		_vs[V_VERIFY_EXACT_MISMATCH] += 1;
		return false;
	}
	std::vector<int> lanes_copy = L->lanes;
	std::unordered_map<i64, size_t> key_to_p;
	key_to_p.reserve(lanes_copy.size());
	for (size_t p = 0; p < lanes_copy.size(); p++) {
		key_to_p[l_key[lanes_copy[p]]] = p;
	}
	std::vector<int64_t> lane_due(lanes_copy.size(), -1);
	for (size_t k = 0; k < due.size(); k++) {
		if (consumed[k] == 1 || due[k].tick != now) {
			continue;
		}
		if (due[k].kind != 0 && !(due[k].kind == 4 && !due[k].items.empty())) {
			continue;
		}
		auto it = key_to_p.find(due[k].a);
		if (it != key_to_p.end()) {
			lane_due[it->second] = (int64_t)k;
		}
	}
	bool all_lanes = true;
	for (int64_t idx : lane_due) {
		if (idx < 0) {
			all_lanes = false;
			break;
		}
	}
	if (all_lanes) {
		for (size_t k = di + 1; k < due.size(); k++) {
			if (consumed[k] != 0 || due[k].tick != now) {
				continue;
			}
			if (due[k].kind != 0 && !(due[k].kind == 4 && !due[k].items.empty())) {
				continue;
			}
			auto it = key_to_p.find(due[k].a);
			if (it == key_to_p.end()) {
				continue;
			}
			size_t p = it->second;
			int li = lanes_copy[p];
			if (due[k].kind == 0) {
				if (!_qload.empty()) {
					auto ql = _qload.find(due[k].a);
					if (ql != _qload.end() && !ql->second.empty()) {
						ql->second.erase(ql->second.begin());
						if (ql->second.empty()) {
							_qload.erase(ql);
						}
					}
				}
				if (due[k].tick > l_read[li]) {
					l_read[li] = due[k].tick;
				}
			}
			if ((int64_t)k == lane_due[p]) {
				if (!_ldr.empty()) {
					_ldr_read(due[k].a, due[k].tick, due[k].items);
				}
				if (!_pred.empty()) {
					_pred_read(due[k].a, due[k].tick, due[k].items);
				}
				if (verify_hand && !_hsw_prov.empty()) {
					_hsw_read(due[k].a, due[k].tick, due[k].items);
				}
			}
			consumed[k] = 1;
		}
		if (split_quiet) {
			for (size_t p = 0; p < lanes_copy.size(); p++) {
				int li = lanes_copy[p];
				if (l_kind[li] == SPLIT_IN || l_kind[li] == SPLIT_OUT) {
					const QItem &lq = due[(size_t)lane_due[p]];
					if (!_lane_is(li, lq.items) && !_split_timing(li, L, lq.items, l_base[li], l_base[li] + l_len[li])) {
						_sq_lane_bre(li, lq.tick);
					}
				}
			}
		}
		QItem gq;
		gq.tick = now;
		gq.kind = 13;
		gq.a = 0;
		for (size_t p = 0; p < lanes_copy.size(); p++) {
			int li = lanes_copy[p];
			const QItem &lq = due[(size_t)lane_due[p]];
			_mark_snap(l_key[li]);
			if (!_vx_first.empty()) {
				_vx_first.erase(l_key[li]);
			}
			gq.items.push_back(l_key[li]);
			gq.items.push_back((i64)(lq.items.size() / 4));
			gq.items.insert(gq.items.end(), lq.items.begin(), lq.items.end());
			if (l_kind[li] == SPLIT_OUT) {
				_turns_from_read(li, lq.items);
			}
		}
		_apply_group(gq, now);
		for (size_t p = 0; p < lanes_copy.size(); p++) {
			int li = lanes_copy[p];
			if (due[(size_t)lane_due[p]].kind == 4 && l_kind[li] == SPLIT_IN) {
				_in_holds[li] = tick;
			}
		}
		if (!_pred_keep.empty()) {
			_pred_after_read();
		}
		if (!_hsw_keep.empty()) {
			_hsw_after_read();
		}
		_vs[V_VERIFY_EXACT_MISMATCH] += 1;
		consumed[di] = 1;
		return true;
	}
	auto vg = _vgrp.find(q.a);
	if (vg != _vgrp.end() && exact_gre && _vuns.count(q.a) == 0) {
		_queue_exact_gre(vg->second.first);
		if (!_vx_may_wait(q.a, now)) {
			// (No group read to wait for, or this lane waited long enough: applied now, as without the switch.)
			_vs[V_VERIFY_EXACT_PARTIAL_FALLBACK] += 1;
			return false;
		}
		// (Waits for the group's whole read, EXACT_WAIT ticks at most: _vx_hold.)
		if (split_quiet && ri >= 0 && (l_kind[ri] == SPLIT_IN || l_kind[ri] == SPLIT_OUT)) {
			if (!_lane_is(ri, q.items) && !_split_timing(ri, L, q.items, l_base[ri], l_base[ri] + l_len[ri])) {
				_sq_lane_bre(ri, q.tick);
			}
		}
		_vx_wait(q, now);
		if (q.kind == 4 && ri >= 0 && l_kind[ri] == SPLIT_IN) {
			_in_holds[ri] = tick;
		}
		if (!_pred_keep.empty()) {
			_pred_after_read();
		}
		if (!_hsw_keep.empty()) {
			_hsw_after_read();
		}
		_vs[V_VERIFY_EXACT_MISMATCH] += 1;
		consumed[di] = 1;
		return true;
	}
	for (size_t p = 0; p < lanes_copy.size(); p++) {
		int sib = lanes_copy[p];
		if (sib != ri && l_alive[sib] == 1 && lane_due[p] < 0) {
			out_mismatch.push_back(l_key[sib]);
			out_mismatch_n.push_back(1);
		}
	}
	_vs[V_VERIFY_EXACT_PARTIAL_FALLBACK] += 1;
	return false;
}

bool BeltSimNative::_vexact_check(const QItem &q, i64 now, i64 front_uid, i64 back_uid) {
	_relink();
	int ci = _lane_index(q.a);
	if (ci < 0) {
		return true;
	}
	Line *L = _lneg(l_line[ci]);
	if (L == nullptr) {
		return true;
	}
	i64 lo = l_base[ci];
	i64 hi = lo + l_len[ci];
	_materialize(L, tick);
	i64 pos = L->f;
	i64 n = 0, f = -1, b = -1, fu = 0, bu = 0;
	int first_j = -1, last_j = -1;
	for (int j = 0; j < (int)L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		if (pos >= hi) {
			break;
		}
		if (pos >= lo || (lo == 0 && pos < 0)) {
			if (n == 0) {
				f = pos - lo;
				fu = L->uid[j];
				first_j = j;
			}
			b = pos - lo;
			bu = L->uid[j];
			last_j = j;
			n += 1;
		}
	}
	bool pos_match = (n == q.b) && (n == 0 || (std::llabs(f - q.c) <= EXACT_POS_TOL && std::llabs(b - q.d) <= EXACT_POS_TOL));
	if (pos_match && front_uid != 0) {
		if (!_ldr.empty() && (fu >= LDR_UID0 || bu >= LDR_UID0)) {
			_ldr_check_ids(fu, front_uid, bu, back_uid);
			if (fu >= LDR_UID0 && fu < DROP_OWN_UID0 && !_uid_line.count(fu)) {
				fu = front_uid;
			}
			if (bu >= LDR_UID0 && bu < DROP_OWN_UID0 && !_uid_line.count(bu)) {
				bu = back_uid;
			}
		}
		if (!_pred.empty() && first_j >= 0 && fu >= PRED_UID0 && fu < LDR_UID0 && _pred.count(fu)
				&& front_uid > 0 && front_uid < PRED_UID0 && !_uid_line.count(front_uid)) {
			_pred_swap(fu, front_uid);
			fu = front_uid;
			if (last_j == first_j) {
				bu = front_uid;
			}
		}
		if (!_pred.empty() && last_j >= 0 && last_j != first_j && bu >= PRED_UID0 && bu < LDR_UID0 && _pred.count(bu)
				&& back_uid > 0 && back_uid < PRED_UID0 && !_uid_line.count(back_uid)) {
			_pred_swap(bu, back_uid);
			bu = back_uid;
		}
		if (verify_hand && !_hsw_prov.empty() && (fu >= HSW_UID0 || bu >= HSW_UID0)) {
			_hsw_check_ids(fu, front_uid, bu, back_uid, first_j, last_j);
		}
	}
	bool packed_uids = (front_uid != 0 || back_uid != 0);
	if (pos_match && (!packed_uids || (fu == front_uid && bu == back_uid))) {
		_vtick[q.a] = q.tick;
		if (!_vx_first.empty()) {
			_vx_first.erase(q.a);
		}
		_vs[V_VERIFY_EXACT_OK] += 1;
		n_skipped_agreeing += 1;
		if (take_sync && rescue_seen && read_conserve && q.b == 0 && n == 0) {
			i64 rt = _read_t >= 0 ? _read_t : tick;
			if (rt > l_seen[ci]) {
				l_seen[ci] = rt;
			}
			if (rt > l_empty[ci]) {
				l_empty[ci] = rt;
			}
		} else if (take_sync && rescue_seen && read_conserve && q.b > 0) {
			i64 rt = _read_t >= 0 ? _read_t : tick;
			if (rt >= l_empty[ci]) {
				l_empty[ci] = -1;
			}
		}
		return true;
	}
	if (_is_load_held(L, tick)) {
		return true;
	}
	auto vg = _vgrp.find(q.a);
	if (vg != _vgrp.end() && exact_gre && _vuns.count(q.a) == 0) {
		_queue_exact_gre(vg->second.first);
		if (_vx_may_wait(q.a, now)) {
			if (split_quiet && (l_kind[ci] == SPLIT_IN || l_kind[ci] == SPLIT_OUT)) {
				_sq_lane_bre(ci, q.tick);
			}
			_vx_wait(q, now);  // (released after EXACT_WAIT ticks as a read ask unless read meanwhile)
			_vs[V_VERIFY_EXACT_MISMATCH] += 1;
			return true;
		}
	}
	if (!_vx_first.empty()) {
		_vx_first.erase(q.a);
	}
	return false;
}

// (--belt-verify-exact) Whether a read or check of lane `key` that disagrees may wait for its group's whole read:
// only once the bridge has answered a `gre`, never past EXACT_WAIT ticks of waiting reads on the lane.
bool BeltSimNative::_vx_may_wait(i64 key, i64 now) {
	if (!exact_gre || !exact_gr_served || _vuns.count(key) > 0) {
		return false;
	}
	auto f = _vx_first.find(key);
	if (f == _vx_first.end()) {
		_vx_first[key] = now;
		return true;
	}
	if (now - f->second >= EXACT_WAIT) {
		_vx_first.erase(f);
		return false;
	}
	return true;
}

void BeltSimNative::_vx_wait(const QItem &q, i64 now) {
	_vx_hold.emplace(now + EXACT_WAIT, q);
	_vs[V_VERIFY_EXACT_WAITED] += 1;
}

// A group read (queue kind 13) of these lanes: the waiting reads of them go (released ones are dropped), and with
// --belt-walk-handover they count as loaded.
void BeltSimNative::_vx_group_done(const QItem &q) {
	const std::vector<i64> &a = q.items;
	size_t x = 0;
	while (x + 2 <= a.size()) {
		i64 n = a[x + 1];
		if (!wirecount::fits(n, (i64)x + 2, (i64)a.size(), 4)) {
			break;
		}
		i64 key = a[x];
		if (verify_exact) {
			i64 &at = _vx_gr_at[key];
			at = std::max<i64>(at, q.tick);
			_vx_first.erase(key);
		}
		_mark_snap(key);
		x += 2 + (size_t)n * 4;
	}
}

int BeltSimNative::_lane_diff(int i, const std::vector<i64> &items, i64 &most) {
	most = 0;
	_relink();
	if (l_line[i] < 0) {
		return 1;
	}
	Line *L = _line(l_line[i]);
	if (L == nullptr) {
		return 1;
	}
	_materialize(L, tick);
	i64 tol = std::max<i64>(1, l_step[i]);
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	int nl = (int)items.size() / 4;
	i64 pos = L->f;
	int m = 0;
	int why = 0;
	for (int j = 0; j < (int)L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		if (pos < lo) {
			continue;
		}
		if (pos >= hi) {
			break;
		}
		if (m >= nl) {
			return 1;
		}
		if (L->itm[j] != items[m * 4 + 1] || std::min<i64>(4, L->stk[j]) != std::min<i64>(4, items[m * 4 + 3])) {
			if (why == 0 || why == 3) {
				why = 2;
			}
		}
		i64 d = pos - lo - items[m * 4 + 2];
		if (std::llabs(d) > std::llabs(most)) {
			most = d;
		}
		if (std::llabs(d) > tol && why == 0) {
			why = 3;
		}
		m += 1;
	}
	if (m != nl) {
		return 1;
	}
	return why;
}

// Whether lane i's count, front and back places (within one tick's travel) are a check's (`pc`).
bool BeltSimNative::_lane_check_same(int i, i64 count, i64 front, i64 back) {
	_relink();
	if (l_line[i] < 0) {
		return false;
	}
	Line *L = _line(l_line[i]);
	if (L == nullptr) {
		return false;
	}
	_materialize(L, tick);
	i64 tol = std::max<i64>(1, l_step[i]);
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	i64 pos = L->f;
	i64 n = 0, f = -1, b = -1;
	for (int j = 0; j < (int)L->uid.size(); j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		if (pos < lo) {
			continue;
		}
		if (pos >= hi) {
			break;
		}
		if (n == 0) {
			f = pos - lo;
		}
		b = pos - lo;
		n += 1;
	}
	if (n != count) {
		return false;
	}
	if (n == 0) {
		return true;
	}
	return std::llabs(f - front) <= tol && std::llabs(b - back) <= tol;
}

// (--belt-verify-lane) A per-lane read (kind 0 sl, 1 pc, 4 sh) of a lane the bridge has in a group (not an unsettled
// one), on its own tick: compared with the simulation's lane as drawn (count, kinds and stacks in order, every place
// within one tick's travel; a check: count, front and back). Agreeing, the lane isn't rewritten: only the game's ids
// taken (_vremap), the lane stamped verified, counted; else applied as before. (It replaces P7's first rule, a lane
// verified by a summary at the read's tick or later, which almost never met a read: 21 in 177 s on the track.)
bool BeltSimNative::_vskip(const QItem &q, int i, i64 now) {
	if (!verify_lane || i < 0 || q.tick != now || _vgrp.find(q.a) == _vgrp.end() || _vuns.count(q.a)) {
		return false;
	}
	switch (q.kind) {
		case 0:
		case 4:
			if (q.items.empty() && q.kind == 4) {
				return false;
			}
			if (_lane_draws_same(i, q.items)) {
				_vremap(i, q.items);
				_vtick[q.a] = q.tick;
				_vs[q.kind == 0 ? V_SKIP_READ : V_SKIP_HOLD] += 1;
				n_skipped_agreeing += 1;
				if (verify_stats_on) {
					_vlane[q.a].skip += 1;
				}
				return true;
			}
			break;
		case 1:
			if (_lane_check_same(i, q.b, q.c, q.d)) {
				// (A check names its packed lane's front and back items: those ids taken.)
				i64 fu = q.items.size() > 0 ? q.items[0] : 0;
				i64 bu = q.items.size() > 1 ? q.items[1] : 0;
				Line *L = _line(l_line[i]);
				if (L != nullptr && (fu != 0 || bu != 0)) {
					i64 lo = l_base[i];
					i64 hi = lo + l_len[i];
					i64 pos = L->f;
					int first = -1, last = -1;
					for (int j = 0; j < (int)L->uid.size(); j++) {
						if (j > 0) {
							pos += L->gap[j];
						}
						if (pos < lo) {
							continue;
						}
						if (pos >= hi) {
							break;
						}
						if (first < 0) {
							first = j;
						}
						last = j;
					}
					bool any = false;
					if (fu != 0 && first >= 0) {
						any = _vrename(L, first, fu) || any;
					}
					if (bu != 0 && last >= 0 && last != first) {
						any = _vrename(L, last, bu) || any;
					}
					if (any) {
						_touched(L);
					}
				}
				_vtick[q.a] = q.tick;
				_vs[V_SKIP_CHECK] += 1;
				n_skipped_agreeing += 1;
				return true;
			}
			break;
	}
	return false;
}

// One item of line L takes the game's id nu in place (nothing moves): its number (the drawn identity) goes with it,
// the old id leaves the belts. False when nu is on the belts already (the ids can't be taken without a twin).
bool BeltSimNative::_vrename(Line *L, int j, i64 nu) {
	i64 ou = L->uid[j];
	if (ou == nu) {
		return false;
	}
	auto other = _uid_line.find(nu);
	if (other != _uid_line.end()) {
		// (The game's id is on another item of the simulation's: the two swap ids, so no id is on the belts twice;
		// their numbers (drawn identities) stay where they are.)
		Line *O = _line(other->second);
		i64 m = O != nullptr ? O->find_uid(nu) : -1;
		if (m < 0 || _uid_line.count(ou) == 0) {
			_vs[V_REMAP_CONFLICT] += 1;
			return false;
		}
		O->uid[(size_t)m] = ou;
		L->uid[j] = nu;
		_uid_line[ou] = O->id;
		_uid_line[nu] = L->id;
		bool ho = O->holds_has(nu), hl = L->holds_has(ou);
		if (ho) {
			O->holds_erase(nu);
			O->holds_add(ou);
		}
		if (hl) {
			L->holds_erase(ou);
			L->holds_add(nu);
		}
		_swap_num(ou, nu);
		_rec_set_one(O, (int)m, -1);
		_rec_set_one(L, j, -1);
		if (O != L) {
			_touched(O);
		}
		_vs[V_REMAP_CONFLICT] += 1;
		_vs[V_REMAP] += 1;
		return true;
	}
	L->uid[j] = nu;
	_uid_line.erase(ou);
	_uid_line[nu] = L->id;
	if (L->holds_has(ou)) {
		L->holds_erase(ou);
		L->holds_add(nu);
	}
	_swap_num(ou, nu);
	// (belt-all) An id change, not a drop: why 1, so --belt-verify-keep never draws the old id on beside the new.
	_gone(ou, 1);
	_rec_set_one(L, j, -1);
	_vs[V_REMAP] += 1;
	return true;
}

// Lane i's items take the ids of read `items` (agreeing with it as drawn, _lane_draws_same), in order.
void BeltSimNative::_vremap(int i, const std::vector<i64> &items) {
	Line *L = _line(l_line[i]);
	if (L == nullptr) {
		return;
	}
	i64 lo = l_base[i];
	i64 hi = lo + l_len[i];
	int nl = (int)items.size() / 4;
	i64 pos = L->f;
	int m = 0;
	bool any = false;
	for (int j = 0; j < (int)L->uid.size() && m < nl; j++) {
		if (j > 0) {
			pos += L->gap[j];
		}
		if (pos < lo) {
			continue;
		}
		if (pos >= hi) {
			break;
		}
		any = _vrename(L, j, items[m * 4]) || any;
		m += 1;
	}
	if (any) {
		_touched(L);
	}
}

void BeltSimNative::set_lanes_unsettled(const PackedInt64Array &keys, bool on) {
	for (int64_t j = 0; j < keys.size(); j++) {
		if (on) {
			_vuns.insert(keys[j]);
		} else {
			_vuns.erase(keys[j]);
		}
	}
}

// (verify_stats_on) [key, rewrites, of them untouched, taken as agreeing, differed by count, by kind, by place, place
// difference sum, ...] for every lane counted since the last reset.
PackedInt64Array BeltSimNative::lane_verify_counts(bool reset) {
	PackedInt64Array out;
	for (const auto &e : _vlane) {
		const VLane &v = e.second;
		out.append(e.first);
		out.append(v.rw);
		out.append(v.untouched);
		out.append(v.skip);
		out.append(v.d_count);
		out.append(v.d_kind);
		out.append(v.d_pos);
		out.append(v.pos_sum);
	}
	if (reset) {
		_vlane.clear();
	}
	return out;
}

PackedInt64Array BeltSimNative::take_verify_agrees() {
	PackedInt64Array out;
	for (i64 g : _vagree) {
		out.append(g);
	}
	_vagree.clear();
	return out;
}

void BeltSimNative::add_claim(i64 at_tick, i64 gid, i64 count, i64 fpos, i64 hash, const PackedInt64Array &keys, i64 id_hash) {
	if (keys.is_empty()) {
		return;
	}
	std::vector<i64> k((size_t)keys.size());
	for (int64_t j = 0; j < keys.size(); j++) {
		k[(size_t)j] = keys[j];
	}
	_enqueue(at_tick, 12, gid, count, fpos, hash, &k, id_hash);
}

// A claim (kind 12): q.a the group, q.b its count (< 0 light), q.c the front pos, q.d the hash, q.e the id hash (-1 ignore), items its lanes.
void BeltSimNative::_apply_claim(const QItem &q, i64 now) {
	if (q.tick < now) {
		_vs[V_LATE] += 1;
		return;
	}
	bool light = q.b < 0;
	i64 want = light ? -1 - q.b : q.b;
	i64 n, ih, fp, h, step;
	if (!_vsum(q.items, light, n, ih, fp, h, step)) {
		_vs[V_UNKNOWN] += 1;
		return;
	}
	// (Front place within one tick's travel of the front lane: under verify_exact only 1/256 rounding tolerance, and check id hash too.)
	i64 tol = verify_exact ? 1 : std::max<i64>(1, step);
	bool pos_ok = (fp < 0 && q.c < 0) || (fp >= 0 && q.c >= 0 && std::llabs(fp - q.c) <= tol);
	bool ih_ok = !verify_exact || q.e < 0 || ih == q.e;
	if (n == want && h == q.d && ih_ok && pos_ok) {
		for (i64 key : q.items) {
			_vtick[key] = q.tick;
		}
		_vs[light ? V_AGREE_LIGHT : V_AGREE_FULL] += 1;
		if (_vagree.size() < 65536) {
			_vagree.push_back(q.a);
		}
		return;
	}
	bool pending = false;
	for (i64 key : q.items) {
		_vtick.erase(key);
		auto e = _vevent.find(key);
		if (e != _vevent.end() && e->second >= q.tick - VERIFY_PENDING) {
			pending = true;
		}
	}
	if (pending) {
		_vs[V_PENDING] += 1;
		return;
	}
	_vs[V_MISMATCH] += 1;
	_vs[n != want ? V_BY_COUNT : ((h != q.d || !ih_ok) ? V_BY_HASH : V_BY_POS)] += 1;
	_vmis.push_back(q.a);
}

PackedInt64Array BeltSimNative::take_verify_mismatches() {
	PackedInt64Array out;
	for (i64 g : _vmis) {
		out.append(g);
	}
	_vmis.clear();
	return out;
}

// (tests) The lane keys of the line holding lane `key`, front first ([] when none).
PackedInt64Array BeltSimNative::line_lanes(i64 key) {
	PackedInt64Array out;
	_relink();
	int i = _lane_index(key);
	if (i < 0 || l_line[i] < 0) {
		return out;
	}
	Line *L = _line(l_line[i]);
	if (L == nullptr) {
		return out;
	}
	for (int lane : L->lanes) {
		out.append(l_key[lane]);
	}
	return out;
}

i64 BeltSimNative::verified_at(i64 key) const {
	auto it = _vtick.find(key);
	return it == _vtick.end() ? -1 : it->second;
}

void BeltSimNative::load_group(i64 at_tick, i64 gid, const PackedInt64Array &lanes) {
	std::vector<i64> v((size_t)lanes.size());
	for (int64_t j = 0; j < lanes.size(); j++) {
		v[(size_t)j] = lanes[j];
	}
	_enqueue(at_tick, 13, gid, 0, 0, 0, &v);
}

// A whole group read (kind 13): q.items [key, n, (uid, item, pos, stack) x n] a lane, all read on q.tick. Every line
// holding one of its lanes gets those lanes' items exactly (aged to now when late: moved on, never closer than 64 to
// the item ahead), its other items kept (pushed back where one would be closer than 64 to a read item, else gone);
// items of the read on other lines move here; the lanes are stamped verified.
void BeltSimNative::_apply_group(const QItem &q, i64 now) {
	_relink();
	if (_fresh_tick != tick) {
		_fresh.clear();
		_fresh_tick = tick;
	}
	struct GL {
		i64 key;
		int i;
		size_t at;
		i64 n;
	};
	std::vector<GL> lanes;
	const std::vector<i64> &a = q.items;
	size_t x = 0;
	while (x + 2 <= a.size()) {
		i64 n = a[x + 1];
		if (!wirecount::fits(n, (i64)x + 2, (i64)a.size(), 4)) {
			break;
		}
		lanes.push_back({ a[x], _lane_index(a[x]), x + 2, n });
		x += 2 + (size_t)n * 4;
	}
	std::unordered_set<i64> read_uids;
	std::vector<int> line_order;
	std::unordered_map<int, std::vector<size_t>> by_line;
	for (size_t g = 0; g < lanes.size(); g++) {
		const GL &e = lanes[g];
		for (i64 k = 0; k < e.n; k++) {
			read_uids.insert(a[e.at + (size_t)k * 4]);
		}
		if (e.i < 0 || l_alive[e.i] == 0 || l_line[e.i] < 0 || _line(l_line[e.i]) == nullptr) {
			continue;
		}
		int id = l_line[e.i];
		auto it = by_line.find(id);
		if (it == by_line.end()) {
			line_order.push_back(id);
			it = by_line.emplace(id, std::vector<size_t>()).first;
		}
		it->second.push_back(g);
	}
	// (Items of the read held on a line it doesn't cover: taken off there; they come in here.)
	for (i64 u : read_uids) {
		auto ul = _uid_line.find(u);
		if (ul == _uid_line.end() || by_line.count(ul->second)) {
			continue;
		}
		Line *O = _line(ul->second);
		if (O != nullptr) {
			_materialize(O, tick);
			i64 m = O->find_uid(u);
			if (m >= 0) {
				_remove_at(O, (int)m);
				O->holds_erase(u);
				_touched(O);
			}
		}
		_uid_line.erase(ul);
	}
	i64 aged = now > q.tick ? now - q.tick : 0;
	for (int id : line_order) {
		Line *L = _line(id);
		_materialize(L, tick);
		const std::vector<size_t> &gl = by_line[id];
		std::vector<std::pair<i64, i64>> ranges;
		for (size_t g : gl) {
			int i = lanes[g].i;
			ranges.push_back({ (i64)l_base[i], (i64)l_base[i] + l_len[i] });
		}
		const bool rw_count = _rw_counting();
		std::vector<std::vector<i64>> rw_before(rw_count ? gl.size() : 0);
		if (rw_count) {
			for (size_t r = 0; r < gl.size(); r++) {
				_lane_items(lanes[gl[r]].i, rw_before[r]);
			}
		}
		std::vector<i64> U, Q, dropped, old_u, old_q;
		std::vector<int32_t> I, S, V;
		int n = (int)L->uid.size();
		std::vector<int32_t> RV((size_t)n, -1);
		for (size_t r = 0; r < L->rs.size(); r++) {
			int en = r + 1 < L->rs.size() ? L->rs[r + 1] : n;
			for (int j = L->rs[r]; j < en; j++) {
				RV[(size_t)j] = L->rv[r];
			}
		}
		bool walk_g = gap_walk && walk_age && walk_fix;
		std::unordered_map<i64, i64> cur_at;
		i64 pos = L->f;
		for (int j = 0; j < n; j++) {
			if (j > 0) {
				pos += L->gap[j];
			}
			i64 u = L->uid[j];
			if (walk_g && aged > 0 && L->mode == 0 && L->pr_v > 0) {
				cur_at[u] = pos;
			}
			bool in = false;
			for (const auto &rg : ranges) {
				if (pos >= rg.first && pos < rg.second) {
					in = true;
					break;
				}
			}
			if (in) {
				old_u.push_back(u);
				old_q.push_back(pos);
				if (!read_uids.count(u)) {
					dropped.push_back(u);
				}
				continue;
			}
			if (read_uids.count(u)) {
				continue;  // (on one of the read's lanes now: placed from the read below)
			}
			U.push_back(u);
			I.push_back(L->itm[j]);
			S.push_back(L->stk[j]);
			Q.push_back(pos);
			V.push_back(RV[(size_t)j]);
		}
		// The read's items on this line, front first, aged to now when late.
		std::vector<std::pair<i64, size_t>> rq;
		for (size_t g : gl) {
			const GL &e = lanes[g];
			for (i64 k = 0; k < e.n; k++) {
				rq.push_back({ (i64)l_base[e.i] + a[e.at + (size_t)k * 4 + 2], e.at + (size_t)k * 4 });
			}
		}
		std::sort(rq.begin(), rq.end());
		i64 floor_q = 0;
		bool mode2_ok = walk_g && aged > 0 && L->mode == 2 && L->ck > 0 && (size_t)L->ck < L->uid.size();
		i64 wall_q = 0;
		if (mode2_ok) {
			i64 stand_back = L->f;
			for (int j = 1; j < L->ck; j++) {
				stand_back += L->gap[(size_t)j];
			}
			wall_q = std::max<i64>(stand_back + GAP, 0);
			floor_q = wall_q;
		}
		i64 pr1 = 0;
		i64 pn1 = 0;
		bool first_q = true;
		std::vector<i64> new_u, new_q;
		for (const auto &p : rq) {
			i64 r1 = p.first;
			i64 qq = r1;
			size_t at = p.second;
			if (!walk_g) {
				if (aged > 0 && L->mode == 1) {
					qq = std::max<i64>(qq - aged * L->s, floor_q);
				}
				floor_q = qq + GAP;
			} else if (aged > 0) {
				if (L->mode == 1) {
					i64 fq = floor_q;
					if (!first_q && r1 - pr1 < GAP) {
						fq = pn1 + std::min<i64>(GAP, (r1 - pr1) + std::max<i64>(pr1 - pn1, 0));
					}
					qq = std::max<i64>(r1 - aged * L->s, fq);
					floor_q = qq + GAP;
					pr1 = r1;
					pn1 = qq;
					first_q = false;
				} else if (mode2_ok) {
					if (r1 >= wall_q) {
						i64 fq = floor_q;
						if (!first_q && r1 - pr1 < GAP) {
							fq = std::max<i64>(wall_q, pn1 + std::min<i64>(GAP, (r1 - pr1) + std::max<i64>(pr1 - pn1, 0)));
						}
						qq = std::max<i64>(r1 - aged * L->s, fq);
						floor_q = std::max<i64>(floor_q, qq + GAP);
						pr1 = r1;
						pn1 = qq;
						first_q = false;
					}
				} else if (L->mode == 0 && L->pr_v > 0) {
					qq = std::max<i64>(r1 - aged * L->s, 0);
					auto ca = cur_at.find(a[at]);
					if (ca != cur_at.end()) {
						qq = std::min<i64>(std::max<i64>(ca->second, qq), r1);
					}
					if (!first_q) {
						i64 fq = (r1 - pr1 >= GAP) ? floor_q : (pn1 + std::min<i64>(GAP, (r1 - pr1) + std::max<i64>(pr1 - pn1, 0)));
						qq = std::max<i64>(qq, fq);
					}
					floor_q = qq + GAP;
					pr1 = r1;
					pn1 = qq;
					first_q = false;
				}
			}
			U.push_back(a[at]);
			I.push_back((int32_t)a[at + 1]);
			S.push_back((int32_t)a[at + 3]);
			Q.push_back(qq);
			V.push_back(-1);
			_fresh.insert(a[at]);
			new_u.push_back(a[at]);
			new_q.push_back(qq);
		}
		std::vector<Carried> past;
		std::vector<i64> crowded;
		_space_out(U, I, S, Q, V, -1, past, crowded);
		_rebuild(L, U, I, S, Q, V);
		for (i64 u : new_u) {
			_uid_line[u] = L->id;
			L->holds_erase(u);
		}
		for (i64 u : dropped) {
			_uid_line.erase(u);
			_gone(u);
			L->holds_erase(u);
		}
		for (i64 u : crowded) {
			_uid_line.erase(u);
			_gone(u);
			L->holds_erase(u);
		}
		_touched(L);
		if (old_u != new_u || old_q != new_q) {
			_vs[V_GROUP_CHANGED] += 1;
		}
		if (rw_count) {
			int keep = _rw_cause;
			_rw_cause = 3;
			for (size_t r = 0; r < gl.size(); r++) {
				_rw_note(lanes[gl[r]].key, lanes[gl[r]].i, 0, rw_before[r]);
			}
			_rw_cause = keep;
		}
	}
	for (const GL &e : lanes) {
		_vtick[e.key] = q.tick;
		if (e.i >= 0 && q.tick > l_read[e.i]) {
			l_read[e.i] = q.tick;
		}
		_mark_snap(e.key);
	}
	_vs[V_GROUP_APPLIED] += 1;
	_vs[V_GROUP_LANES] += (i64)lanes.size();
}

Dictionary BeltSimNative::verify_stats(bool reset) {
	static const char *NAMES[V_N] = { "agree_light", "agree_full", "mismatch", "late", "pending", "unknown", "by_count",
		"by_hash", "by_pos", "skip_read", "skip_old", "skip_check", "skip_hold", "group_applied", "group_lanes",
		"group_changed", "rw_untouched", "rw_all", "read_applied", "remap", "remap_conflict",
		"verify_exact_ok", "verify_exact_mismatch", "verify_exact_partial_fb", "verify_exact_waited",
		"verify_exact_released", "verify_exact_release_dropped" };
	Dictionary d;
	for (int k = 0; k < V_N; k++) {
		d[NAMES[k]] = _vs[k];
		if (reset) {
			_vs[k] = 0;
		}
	}
	d["verified_lanes"] = (i64)_vtick.size();
	d["grouped_lanes"] = (i64)_vgrp.size();
	d["n_reads_applied"] = n_reads_applied;
	d["n_rewrites"] = n_rewrites;
	d["n_rewrites_same"] = n_rewrites_same;
	d["n_skipped_agreeing"] = n_skipped_agreeing;
	i64 sq_settled_sides = 0;
	for (const auto &e : _sq) {
		if (e.second.settled) {
			sq_settled_sides += 1;
		}
	}
	d["sq_hints"] = n_sq_hints;
	d["sq_settled_ev"] = n_sq_settled_ev;
	d["sq_settled_sides"] = sq_settled_sides;
	d["sq_verified_ok"] = n_sq_verified_ok;
	d["sq_mismatch"] = n_sq_mismatch;
	d["sq_bre"] = n_sq_bre;
	return d;
}

bool BeltSimNative::is_split_out_or_next(i64 key) const {
	int i = _lane_index(key);
	if (i < 0) {
		return false;
	}
	if (l_kind[i] == SPLIT_OUT) {
		return true;
	}
	for (int f : l_feeders[i]) {
		if (f >= 0 && f < (int)l_kind.size() && l_kind[f] == SPLIT_OUT) {
			return true;
		}
	}
	return false;
}

bool BeltSimNative::is_lane_empty(i64 key) const {
	PackedInt64Array li = lane_items(key);
	return li.size() == 0 || li[0] == 0;
}

bool BeltSimNative::is_lane_packed_one_kind(i64 key) const {
	int i = _lane_index(key);
	if (i < 0 || l_alive[i] == 0 || (i < (int)_dirty_f.size() && _dirty_f[i]) || _relines.has(i)) {
		return false;
	}
	int li = l_line[i];
	if (li < 0 || li >= (int)_lines.size() || _lines[li] == nullptr || !_lines[li]->alive) {
		return false;
	}
	const Line *L = _lines[li].get();
	int j = -1;
	if (i < (int)l_lpos.size() && l_lpos[i] >= 0 && (size_t)l_lpos[i] < L->lanes.size() && L->lanes[(size_t)l_lpos[i]] == i) {
		j = l_lpos[i];
	} else {
		for (size_t q = 0; q < L->lanes.size(); q++) {
			if (L->lanes[q] == i) {
				j = (int)q;
				break;
			}
		}
	}
	if (j < 0 || (size_t)j >= L->base.size()) {
		return false;
	}
	i64 lo = L->base[j];
	i64 hi = lo + (i64)l_len[i];
	i64 need = std::max<i64>(1, (i64)l_len[i] / GAP);
	i64 pos = (L->mode == 1 && tick > L->ft) ? L->f - (i64)L->s * (tick - L->ft) : L->f;
	i64 count = 0;
	int32_t kind = 0;
	for (size_t q = 0; q < L->uid.size(); q++) {
		if (q > 0) {
			pos += L->gap[q];
			if (L->mode == 2 && (int)q == L->ck && tick > L->ft) {
				pos -= (i64)L->s * (tick - L->ft);
			}
		}
		if (pos >= hi) {
			break;
		}
		if (pos >= lo) {
			if (count == 0) {
				kind = L->itm[q];
			} else if (L->itm[q] != kind) {
				return false;
			}
			count++;
		}
	}
	return count >= need;
}

PackedInt32Array BeltSimNative::lanes_packed_one_kind(const PackedInt64Array &keys) const {
	PackedInt32Array out;
	out.resize(keys.size());
	for (int64_t k = 0; k < keys.size(); k++) {
		out.set(k, is_lane_packed_one_kind(keys[k]) ? 1 : 0);
	}
	return out;
}

void BeltSimNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_lane", "key", "kind", "length", "step", "p0", "pm", "p1", "extra", "next_key"),
			&BeltSimNative::set_lane, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("set_lane_at", "at_tick", "key", "kind", "length", "step", "p0", "pm", "p1", "extra", "next_key",
			"out_edge"), &BeltSimNative::set_lane_at);
	ClassDB::bind_method(D_METHOD("drop_lane", "key"), &BeltSimNative::drop_lane);
	ClassDB::bind_method(D_METHOD("load_lane", "key", "at_tick", "items"), &BeltSimNative::load_lane);
	ClassDB::bind_method(D_METHOD("check_lane", "key", "at_tick", "count", "front", "back", "front_uid", "back_uid"), &BeltSimNative::check_lane, DEFVAL(0), DEFVAL(0));
	ClassDB::bind_method(D_METHOD("set_out_edge", "key", "on"), &BeltSimNative::set_out_edge);
	ClassDB::bind_method(D_METHOD("set_wall", "key", "at_tick", "uid", "pos"), &BeltSimNative::set_wall);
	ClassDB::bind_method(D_METHOD("set_off", "unit", "off", "at_tick"), &BeltSimNative::set_off, DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("set_load_state", "hold_all", "wave"), &BeltSimNative::set_load_state);
	ClassDB::bind_method(D_METHOD("step_to", "to_tick"), &BeltSimNative::step_to);
	ClassDB::bind_method(D_METHOD("skip_to", "to_tick"), &BeltSimNative::skip_to);
	ClassDB::bind_method(D_METHOD("run_of", "key"), &BeltSimNative::run_of);
	ClassDB::bind_method(D_METHOD("put_item", "key", "uid", "item", "stack", "pos"), &BeltSimNative::put_item);
	ClassDB::bind_method(D_METHOD("take_item", "uid", "gone"), &BeltSimNative::take_item, DEFVAL(true));
	ClassDB::bind_method(D_METHOD("take_at", "at_tick", "unit", "item", "n", "hx", "hy", "inserter", "unc"), &BeltSimNative::take_at, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("put_at", "at_tick", "key", "uid", "item", "stack", "pos", "inserter"), &BeltSimNative::put_at);
	ClassDB::bind_method(D_METHOD("take_uid_at", "at_tick", "uid"), &BeltSimNative::take_uid_at);
	ClassDB::bind_method(D_METHOD("pred_put_at", "at_tick", "key", "uid", "item", "stack", "pos"), &BeltSimNative::pred_put_at);
	ClassDB::bind_method(D_METHOD("pred_sv_at", "at_tick", "uid", "guid", "gpos"), &BeltSimNative::pred_sv_at);
	ClassDB::bind_method(D_METHOD("pred_take_events"), &BeltSimNative::pred_take_events);
	ClassDB::bind_method(D_METHOD("pred_count"), &BeltSimNative::pred_count);
	ClassDB::bind_method(D_METHOD("pred_take_at", "at_tick", "key", "tag", "item"), &BeltSimNative::pred_take_at);
	ClassDB::bind_method(D_METHOD("pred_take_cancel", "tag"), &BeltSimNative::pred_take_cancel);
	ClassDB::bind_method(D_METHOD("pred_untake_at", "at_tick", "tag", "guid"), &BeltSimNative::pred_untake_at);
	ClassDB::bind_method(D_METHOD("pred_take_sure", "uid"), &BeltSimNative::pred_take_sure);
	ClassDB::bind_method(D_METHOD("pred_took_count"), &BeltSimNative::pred_took_count);
	ClassDB::bind_method(D_METHOD("loader_set", "key", "kind", "item", "run"), &BeltSimNative::loader_set);
	ClassDB::bind_method(D_METHOD("loader_clear", "key"), &BeltSimNative::loader_clear);
	ClassDB::bind_method(D_METHOD("loader_sv_at", "at_tick", "key", "n", "guid1", "guid2"), &BeltSimNative::loader_sv_at);
	ClassDB::bind_method(D_METHOD("loader_stats"), &BeltSimNative::loader_stats);
	ClassDB::bind_method(D_METHOD("loader_count"), &BeltSimNative::loader_count);
	ClassDB::bind_method(D_METHOD("peek_take", "at_tick", "unit", "item", "n", "hx", "hy", "unc"), &BeltSimNative::peek_take, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("get_n_hand"), &BeltSimNative::get_n_hand);
	ClassDB::bind_method(D_METHOD("set_n_hand", "a"), &BeltSimNative::set_n_hand);
	ClassDB::bind_method(D_METHOD("take_changes"), &BeltSimNative::take_changes);
	ClassDB::bind_method(D_METHOD("next_of", "key"), &BeltSimNative::next_of);
	ClassDB::bind_method(D_METHOD("leads_on", "key"), &BeltSimNative::leads_on);
	ClassDB::bind_method(D_METHOD("items_state"), &BeltSimNative::items_state);
	ClassDB::bind_method(D_METHOD("lane_summary", "key"), &BeltSimNative::lane_summary);
	ClassDB::bind_method(D_METHOD("lane_count_front", "key"), &BeltSimNative::lane_count_front);
	ClassDB::bind_method(D_METHOD("lane_items", "key"), &BeltSimNative::lane_items);
	ClassDB::bind_method(D_METHOD("set_verify_groups", "v"), &BeltSimNative::set_verify_groups);
	ClassDB::bind_method(D_METHOD("get_verify_groups"), &BeltSimNative::get_verify_groups);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "verify_groups"), "set_verify_groups", "get_verify_groups");
	ClassDB::bind_method(D_METHOD("set_verify_summary", "v"), &BeltSimNative::set_verify_summary);
	ClassDB::bind_method(D_METHOD("get_verify_summary"), &BeltSimNative::get_verify_summary);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "verify_summary"), "set_verify_summary", "get_verify_summary");
	ClassDB::bind_method(D_METHOD("set_rw_count_on", "v"), &BeltSimNative::set_rw_count_on);
	ClassDB::bind_method(D_METHOD("get_rw_count_on"), &BeltSimNative::get_rw_count_on);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "rw_count_on"), "set_rw_count_on", "get_rw_count_on");
	ClassDB::bind_method(D_METHOD("set_verify_stats_on", "v"), &BeltSimNative::set_verify_stats_on);
	ClassDB::bind_method(D_METHOD("get_verify_stats_on"), &BeltSimNative::get_verify_stats_on);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "verify_stats_on"), "set_verify_stats_on", "get_verify_stats_on");
	ClassDB::bind_method(D_METHOD("set_lane_group", "key", "gid", "flags"), &BeltSimNative::set_lane_group);
	ClassDB::bind_method(D_METHOD("set_verify_lane", "v"), &BeltSimNative::set_verify_lane);
	ClassDB::bind_method(D_METHOD("get_verify_lane"), &BeltSimNative::get_verify_lane);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "verify_lane"), "set_verify_lane", "get_verify_lane");
	ClassDB::bind_method(D_METHOD("set_verify_exact", "v"), &BeltSimNative::set_verify_exact);
	ClassDB::bind_method(D_METHOD("get_verify_exact"), &BeltSimNative::get_verify_exact);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "verify_exact"), "set_verify_exact", "get_verify_exact");
	ClassDB::bind_method(D_METHOD("set_exact_gre", "v"), &BeltSimNative::set_exact_gre);
	ClassDB::bind_method(D_METHOD("get_exact_gre"), &BeltSimNative::get_exact_gre);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "exact_gre"), "set_exact_gre", "get_exact_gre");
	ClassDB::bind_method(D_METHOD("set_exact_gr_served", "v"), &BeltSimNative::set_exact_gr_served);
	ClassDB::bind_method(D_METHOD("get_exact_gr_served"), &BeltSimNative::get_exact_gr_served);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "exact_gr_served"), "set_exact_gr_served", "get_exact_gr_served");
	ClassDB::bind_method(D_METHOD("exact_waiting"), &BeltSimNative::exact_waiting);
	ClassDB::bind_method(D_METHOD("take_exact_gre"), &BeltSimNative::take_exact_gre);
	ClassDB::bind_method(D_METHOD("set_lanes_unsettled", "keys", "on"), &BeltSimNative::set_lanes_unsettled);
	ClassDB::bind_method(D_METHOD("take_verify_agrees"), &BeltSimNative::take_verify_agrees);
	ClassDB::bind_method(D_METHOD("lane_verify_counts", "reset"), &BeltSimNative::lane_verify_counts, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("add_claim", "at_tick", "gid", "count", "fpos", "hash", "keys", "id_hash"), &BeltSimNative::add_claim, DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("load_group", "at_tick", "gid", "lanes"), &BeltSimNative::load_group);
	ClassDB::bind_method(D_METHOD("group_summary", "keys", "light"), &BeltSimNative::group_summary);
	ClassDB::bind_method(D_METHOD("take_verify_mismatches"), &BeltSimNative::take_verify_mismatches);
	ClassDB::bind_method(D_METHOD("verify_stats", "reset"), &BeltSimNative::verify_stats, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("verified_at", "key"), &BeltSimNative::verified_at);
	ClassDB::bind_method(D_METHOD("line_lanes", "key"), &BeltSimNative::line_lanes);
	ClassDB::bind_method(D_METHOD("lane_fronts", "keys", "speed_of"), &BeltSimNative::lane_fronts, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("lane_tails", "keys", "need"), &BeltSimNative::lane_tails);
	ClassDB::bind_method(D_METHOD("apply_bs_body", "sl", "sh", "ew", "pc", "pu", "of", "msg_tick", "lattice",
							  "removed_keys", "ask_unknown", "hold", "oracle_max"),
			&BeltSimNative::apply_bs_body);
	ClassDB::bind_method(D_METHOD("stats"), &BeltSimNative::stats);
	ClassDB::bind_method(D_METHOD("set_draw_window", "cx", "cy", "r", "margin"), &BeltSimNative::set_draw_window, DEFVAL(4.0));
	ClassDB::bind_method(D_METHOD("get_draw_window"), &BeltSimNative::get_draw_window);
	ClassDB::bind_method(D_METHOD("lane_in_window", "key"), &BeltSimNative::lane_in_window);
	ClassDB::bind_method(D_METHOD("lanes_in_window", "keys"), &BeltSimNative::lanes_in_window);
	ClassDB::bind_method(D_METHOD("is_lane_packed_one_kind", "key"), &BeltSimNative::is_lane_packed_one_kind);
	ClassDB::bind_method(D_METHOD("lanes_packed_one_kind", "keys"), &BeltSimNative::lanes_packed_one_kind);
	ClassDB::bind_method(D_METHOD("line_emits", "key"), &BeltSimNative::line_emits);
	ClassDB::bind_method(D_METHOD("lane_window", "key"), &BeltSimNative::lane_window);
	ClassDB::bind_method(D_METHOD("window_on"), &BeltSimNative::window_on);
	ClassDB::bind_method(D_METHOD("correction_stats", "reset"), &BeltSimNative::correction_stats, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("set_far_load_quantum", "v"), &BeltSimNative::set_far_load_quantum);
	ClassDB::bind_method(D_METHOD("get_far_load_quantum"), &BeltSimNative::get_far_load_quantum);
	ClassDB::bind_method(D_METHOD("set_walk_handover", "v"), &BeltSimNative::set_walk_handover);
	ClassDB::bind_method(D_METHOD("get_walk_handover"), &BeltSimNative::get_walk_handover);
	ClassDB::bind_method(D_METHOD("has_snapshot", "key"), &BeltSimNative::has_snapshot);
	ClassDB::bind_method(D_METHOD("take_loaded_lanes"), &BeltSimNative::take_loaded_lanes);
	ClassDB::bind_method(D_METHOD("set_correction_stats_on", "v"), &BeltSimNative::set_correction_stats_on);
	ClassDB::bind_method(D_METHOD("set_rewrite_log_on", "v"), &BeltSimNative::set_rewrite_log_on);
	ClassDB::bind_method(D_METHOD("get_rewrite_log_on"), &BeltSimNative::get_rewrite_log_on);
	ClassDB::bind_method(D_METHOD("set_n_reads_applied", "v"), &BeltSimNative::set_n_reads_applied);
	ClassDB::bind_method(D_METHOD("get_n_reads_applied"), &BeltSimNative::get_n_reads_applied);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_reads_applied"), "set_n_reads_applied", "get_n_reads_applied");
	ClassDB::bind_method(D_METHOD("set_n_rewrites", "v"), &BeltSimNative::set_n_rewrites);
	ClassDB::bind_method(D_METHOD("get_n_rewrites"), &BeltSimNative::get_n_rewrites);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_rewrites"), "set_n_rewrites", "get_n_rewrites");
	ClassDB::bind_method(D_METHOD("set_n_rewrites_same", "v"), &BeltSimNative::set_n_rewrites_same);
	ClassDB::bind_method(D_METHOD("get_n_rewrites_same"), &BeltSimNative::get_n_rewrites_same);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_rewrites_same"), "set_n_rewrites_same", "get_n_rewrites_same");
	ClassDB::bind_method(D_METHOD("set_n_skipped_agreeing", "v"), &BeltSimNative::set_n_skipped_agreeing);
	ClassDB::bind_method(D_METHOD("get_n_skipped_agreeing"), &BeltSimNative::get_n_skipped_agreeing);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_skipped_agreeing"), "set_n_skipped_agreeing", "get_n_skipped_agreeing");
	ClassDB::bind_method(D_METHOD("take_rewrites"), &BeltSimNative::take_rewrites);
	ClassDB::bind_method(D_METHOD("get_correction_stats_on"), &BeltSimNative::get_correction_stats_on);
	ClassDB::bind_method(D_METHOD("mark_split_holds"), &BeltSimNative::mark_split_holds);
	ClassDB::bind_method(D_METHOD("debug_links"), &BeltSimNative::debug_links);
	ClassDB::bind_method(D_METHOD("debug_item", "uid"), &BeltSimNative::debug_item);

	ClassDB::bind_method(D_METHOD("set_edge_mode", "v"), &BeltSimNative::set_edge_mode);
	ClassDB::bind_method(D_METHOD("get_edge_mode"), &BeltSimNative::get_edge_mode);
	ClassDB::bind_method(D_METHOD("set_oracle", "v"), &BeltSimNative::set_oracle);
	ClassDB::bind_method(D_METHOD("get_oracle"), &BeltSimNative::get_oracle);
	ClassDB::bind_method(D_METHOD("set_given", "v"), &BeltSimNative::set_given);
	ClassDB::bind_method(D_METHOD("get_given"), &BeltSimNative::get_given);
	ClassDB::bind_method(D_METHOD("set_emit_changes", "v"), &BeltSimNative::set_emit_changes);
	ClassDB::bind_method(D_METHOD("get_emit_changes"), &BeltSimNative::get_emit_changes);
	ClassDB::bind_method(D_METHOD("set_ask_on_link", "v"), &BeltSimNative::set_ask_on_link);
	ClassDB::bind_method(D_METHOD("get_ask_on_link"), &BeltSimNative::get_ask_on_link);
	ClassDB::bind_method(D_METHOD("set_head_move", "v"), &BeltSimNative::set_head_move);
	ClassDB::bind_method(D_METHOD("get_head_move"), &BeltSimNative::get_head_move);
	ClassDB::bind_method(D_METHOD("set_tick", "v"), &BeltSimNative::set_tick);
	ClassDB::bind_method(D_METHOD("get_tick"), &BeltSimNative::get_tick);
	ClassDB::bind_method(D_METHOD("set_n_shifted", "v"), &BeltSimNative::set_n_shifted);
	ClassDB::bind_method(D_METHOD("get_n_shifted"), &BeltSimNative::get_n_shifted);
	ClassDB::bind_method(D_METHOD("set_read_bound", "v"), &BeltSimNative::set_read_bound);
	ClassDB::bind_method(D_METHOD("get_read_bound"), &BeltSimNative::get_read_bound);
	ClassDB::bind_method(D_METHOD("set_read_conserve", "v"), &BeltSimNative::set_read_conserve);
	ClassDB::bind_method(D_METHOD("get_read_conserve"), &BeltSimNative::get_read_conserve);
	ClassDB::bind_method(D_METHOD("set_read_forward", "v"), &BeltSimNative::set_read_forward);
	ClassDB::bind_method(D_METHOD("get_read_forward"), &BeltSimNative::get_read_forward);
	ClassDB::bind_method(D_METHOD("set_read_age", "v"), &BeltSimNative::set_read_age);
	ClassDB::bind_method(D_METHOD("get_read_age"), &BeltSimNative::get_read_age);
	ClassDB::bind_method(D_METHOD("set_n_stale_dropped", "v"), &BeltSimNative::set_n_stale_dropped);
	ClassDB::bind_method(D_METHOD("get_n_stale_dropped"), &BeltSimNative::get_n_stale_dropped);
	ClassDB::bind_method(D_METHOD("set_n_aged", "v"), &BeltSimNative::set_n_aged);
	ClassDB::bind_method(D_METHOD("set_side_read", "v"), &BeltSimNative::set_side_read);
	ClassDB::bind_method(D_METHOD("get_side_read"), &BeltSimNative::get_side_read);
	ClassDB::bind_method(D_METHOD("set_n_side_kept", "v"), &BeltSimNative::set_n_side_kept);
	ClassDB::bind_method(D_METHOD("get_n_side_kept"), &BeltSimNative::get_n_side_kept);
	ClassDB::bind_method(D_METHOD("set_n_side_clamped", "v"), &BeltSimNative::set_n_side_clamped);
	ClassDB::bind_method(D_METHOD("get_n_side_clamped"), &BeltSimNative::get_n_side_clamped);
	ClassDB::bind_method(D_METHOD("get_n_aged"), &BeltSimNative::get_n_aged);
	ClassDB::bind_method(D_METHOD("set_n_forward", "v"), &BeltSimNative::set_n_forward);
	ClassDB::bind_method(D_METHOD("get_n_forward"), &BeltSimNative::get_n_forward);
	ClassDB::bind_method(D_METHOD("set_n_forward_gone", "v"), &BeltSimNative::set_n_forward_gone);
	ClassDB::bind_method(D_METHOD("get_n_forward_gone"), &BeltSimNative::get_n_forward_gone);
	ClassDB::bind_method(D_METHOD("set_read_skip_same", "v"), &BeltSimNative::set_read_skip_same);
	ClassDB::bind_method(D_METHOD("get_read_skip_same"), &BeltSimNative::get_read_skip_same);
	ClassDB::bind_method(D_METHOD("set_n_same", "v"), &BeltSimNative::set_n_same);
	ClassDB::bind_method(D_METHOD("get_n_same"), &BeltSimNative::get_n_same);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "read_skip_same"), "set_read_skip_same", "get_read_skip_same");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_same"), "set_n_same", "get_n_same");
	ClassDB::bind_method(D_METHOD("set_take_line", "v"), &BeltSimNative::set_take_line);
	ClassDB::bind_method(D_METHOD("get_take_line"), &BeltSimNative::get_take_line);
	ClassDB::bind_method(D_METHOD("set_n_take_known", "v"), &BeltSimNative::set_n_take_known);
	ClassDB::bind_method(D_METHOD("get_n_take_known"), &BeltSimNative::get_n_take_known);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "take_line"), "set_take_line", "get_take_line");
	ClassDB::bind_method(D_METHOD("set_take_edge", "v"), &BeltSimNative::set_take_edge);
	ClassDB::bind_method(D_METHOD("get_take_edge"), &BeltSimNative::get_take_edge);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "take_edge"), "set_take_edge", "get_take_edge");
	ClassDB::bind_method(D_METHOD("set_ug_guard", "v"), &BeltSimNative::set_ug_guard);
	ClassDB::bind_method(D_METHOD("get_ug_guard"), &BeltSimNative::get_ug_guard);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "ug_guard"), "set_ug_guard", "get_ug_guard");
	ClassDB::bind_method(D_METHOD("set_next_named", "v"), &BeltSimNative::set_next_named);
	ClassDB::bind_method(D_METHOD("get_next_named"), &BeltSimNative::get_next_named);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "next_named"), "set_next_named", "get_next_named");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_take_known"), "set_n_take_known", "get_n_take_known");
	ClassDB::bind_method(D_METHOD("set_rescue_seen", "v"), &BeltSimNative::set_rescue_seen);
	ClassDB::bind_method(D_METHOD("get_rescue_seen"), &BeltSimNative::get_rescue_seen);
	ClassDB::bind_method(D_METHOD("set_n_rescue_denied", "v"), &BeltSimNative::set_n_rescue_denied);
	ClassDB::bind_method(D_METHOD("get_n_rescue_denied"), &BeltSimNative::get_n_rescue_denied);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "rescue_seen"), "set_rescue_seen", "get_rescue_seen");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_rescue_denied"), "set_n_rescue_denied", "get_n_rescue_denied");
	ClassDB::bind_method(D_METHOD("set_take_sync", "v"), &BeltSimNative::set_take_sync);
	ClassDB::bind_method(D_METHOD("get_take_sync"), &BeltSimNative::get_take_sync);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "take_sync"), "set_take_sync", "get_take_sync");
	ClassDB::bind_method(D_METHOD("set_splitter_fix", "v"), &BeltSimNative::set_splitter_fix);
	ClassDB::bind_method(D_METHOD("get_splitter_fix"), &BeltSimNative::get_splitter_fix);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "splitter_fix"), "set_splitter_fix", "get_splitter_fix");
	ClassDB::bind_method(D_METHOD("set_split_wake_held", "v"), &BeltSimNative::set_split_wake_held);
	ClassDB::bind_method(D_METHOD("get_split_wake_held"), &BeltSimNative::get_split_wake_held);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_wake_held"), "set_split_wake_held", "get_split_wake_held");
	ClassDB::bind_method(D_METHOD("set_drop_hold", "v"), &BeltSimNative::set_drop_hold);
	ClassDB::bind_method(D_METHOD("get_drop_hold"), &BeltSimNative::get_drop_hold);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "drop_hold"), "set_drop_hold", "get_drop_hold");
	ClassDB::bind_method(D_METHOD("set_pred_sv_place", "v"), &BeltSimNative::set_pred_sv_place);
	ClassDB::bind_method(D_METHOD("get_pred_sv_place"), &BeltSimNative::get_pred_sv_place);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "pred_sv_place"), "set_pred_sv_place", "get_pred_sv_place");
	ClassDB::bind_method(D_METHOD("set_take_rule_old", "v"), &BeltSimNative::set_take_rule_old);
	ClassDB::bind_method(D_METHOD("get_take_rule_old"), &BeltSimNative::get_take_rule_old);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "take_rule_old"), "set_take_rule_old", "get_take_rule_old");
	ClassDB::bind_method(D_METHOD("set_side_cut", "v"), &BeltSimNative::set_side_cut);
	ClassDB::bind_method(D_METHOD("get_side_cut"), &BeltSimNative::get_side_cut);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "side_cut"), "set_side_cut", "get_side_cut");
	ClassDB::bind_method(D_METHOD("set_side_cut_margin", "v"), &BeltSimNative::set_side_cut_margin);
	ClassDB::bind_method(D_METHOD("get_side_cut_margin"), &BeltSimNative::get_side_cut_margin);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "side_cut_margin"), "set_side_cut_margin", "get_side_cut_margin");
	ClassDB::bind_method(D_METHOD("set_gap_walk", "v"), &BeltSimNative::set_gap_walk);
	ClassDB::bind_method(D_METHOD("get_gap_walk"), &BeltSimNative::get_gap_walk);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "gap_walk"), "set_gap_walk", "get_gap_walk");
	ClassDB::bind_method(D_METHOD("set_side_rule", "v"), &BeltSimNative::set_side_rule);
	ClassDB::bind_method(D_METHOD("get_side_rule"), &BeltSimNative::get_side_rule);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "side_rule"), "set_side_rule", "get_side_rule");
	ClassDB::bind_method(D_METHOD("set_side_limit", "v"), &BeltSimNative::set_side_limit);
	ClassDB::bind_method(D_METHOD("get_side_limit"), &BeltSimNative::get_side_limit);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "side_limit"), "set_side_limit", "get_side_limit");
	ClassDB::bind_method(D_METHOD("set_walk_age", "v"), &BeltSimNative::set_walk_age);
	ClassDB::bind_method(D_METHOD("get_walk_age"), &BeltSimNative::get_walk_age);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "walk_age"), "set_walk_age", "get_walk_age");
	ClassDB::bind_method(D_METHOD("set_walk_fix", "v"), &BeltSimNative::set_walk_fix);
	ClassDB::bind_method(D_METHOD("get_walk_fix"), &BeltSimNative::get_walk_fix);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "walk_fix"), "set_walk_fix", "get_walk_fix");
	ClassDB::bind_method(D_METHOD("set_split_state", "v"), &BeltSimNative::set_split_state);
	ClassDB::bind_method(D_METHOD("get_split_state"), &BeltSimNative::get_split_state);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_state"), "set_split_state", "get_split_state");
	ClassDB::bind_method(D_METHOD("set_split_reset", "v"), &BeltSimNative::set_split_reset);
	ClassDB::bind_method(D_METHOD("get_split_reset"), &BeltSimNative::get_split_reset);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_reset"), "set_split_reset", "get_split_reset");
	ClassDB::bind_method(D_METHOD("set_split_quiet", "v"), &BeltSimNative::set_split_quiet);
	ClassDB::bind_method(D_METHOD("get_split_quiet"), &BeltSimNative::get_split_quiet);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_quiet"), "set_split_quiet", "get_split_quiet");
	ClassDB::bind_method(D_METHOD("set_n_taught", "v"), &BeltSimNative::set_n_taught);
	ClassDB::bind_method(D_METHOD("get_n_taught"), &BeltSimNative::get_n_taught);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_taught"), "set_n_taught", "get_n_taught");
	ClassDB::bind_method(D_METHOD("set_n_taught_changed", "v"), &BeltSimNative::set_n_taught_changed);
	ClassDB::bind_method(D_METHOD("get_n_taught_changed"), &BeltSimNative::get_n_taught_changed);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_taught_changed"), "set_n_taught_changed", "get_n_taught_changed");
	ClassDB::bind_method(D_METHOD("split_unpredicted", "unit", "side"), &BeltSimNative::split_unpredicted);
	ClassDB::bind_method(D_METHOD("split_unpredicted_counts"), &BeltSimNative::split_unpredicted_counts);
	ClassDB::bind_method(D_METHOD("split_unpredicted_lane", "key"), &BeltSimNative::split_unpredicted_lane);
	ClassDB::bind_method(D_METHOD("set_side_ask", "v"), &BeltSimNative::set_side_ask);
	ClassDB::bind_method(D_METHOD("get_side_ask"), &BeltSimNative::get_side_ask);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "side_ask"), "set_side_ask", "get_side_ask");
	ClassDB::bind_method(D_METHOD("set_same_line_swap", "v"), &BeltSimNative::set_same_line_swap);
	ClassDB::bind_method(D_METHOD("get_same_line_swap"), &BeltSimNative::get_same_line_swap);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "same_line_swap"), "set_same_line_swap", "get_same_line_swap");
	ClassDB::bind_method(D_METHOD("set_pc_splitter_only", "v"), &BeltSimNative::set_pc_splitter_only);
	ClassDB::bind_method(D_METHOD("get_pc_splitter_only"), &BeltSimNative::get_pc_splitter_only);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "pc_splitter_only"), "set_pc_splitter_only", "get_pc_splitter_only");
	ClassDB::bind_method(D_METHOD("set_load_hold", "v"), &BeltSimNative::set_load_hold);
	ClassDB::bind_method(D_METHOD("get_load_hold"), &BeltSimNative::get_load_hold);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "load_hold"), "set_load_hold", "get_load_hold");
	ClassDB::bind_method(D_METHOD("set_take_first", "v"), &BeltSimNative::set_take_first);
	ClassDB::bind_method(D_METHOD("get_take_first"), &BeltSimNative::get_take_first);
	ClassDB::bind_method(D_METHOD("set_n_take_read", "v"), &BeltSimNative::set_n_take_read);
	ClassDB::bind_method(D_METHOD("get_n_take_read"), &BeltSimNative::get_n_take_read);
	ClassDB::bind_method(D_METHOD("set_n_take_rescued", "v"), &BeltSimNative::set_n_take_rescued);
	ClassDB::bind_method(D_METHOD("get_n_take_rescued"), &BeltSimNative::get_n_take_rescued);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "take_first"), "set_take_first", "get_take_first");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_take_read"), "set_n_take_read", "get_n_take_read");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_take_rescued"), "set_n_take_rescued", "get_n_take_rescued");
	ClassDB::bind_method(D_METHOD("set_shift_keep", "v"), &BeltSimNative::set_shift_keep);
	ClassDB::bind_method(D_METHOD("get_shift_keep"), &BeltSimNative::get_shift_keep);
	ClassDB::bind_method(D_METHOD("set_split_wake", "v"), &BeltSimNative::set_split_wake);
	ClassDB::bind_method(D_METHOD("set_split_wake_r4", "v"), &BeltSimNative::set_split_wake_r4);
	ClassDB::bind_method(D_METHOD("get_split_wake_r4"), &BeltSimNative::get_split_wake_r4);
	ClassDB::bind_method(D_METHOD("get_split_wake"), &BeltSimNative::get_split_wake);
	ClassDB::bind_method(D_METHOD("set_n_woke", "v"), &BeltSimNative::set_n_woke);
	ClassDB::bind_method(D_METHOD("get_n_woke"), &BeltSimNative::get_n_woke);
	ClassDB::bind_method(D_METHOD("set_n_drop_hold", "v"), &BeltSimNative::set_n_drop_hold);
	ClassDB::bind_method(D_METHOD("get_n_drop_hold"), &BeltSimNative::get_n_drop_hold);
	ClassDB::bind_method(D_METHOD("set_n_side_cut", "v"), &BeltSimNative::set_n_side_cut);
	ClassDB::bind_method(D_METHOD("get_n_side_cut"), &BeltSimNative::get_n_side_cut);
	ClassDB::bind_method(D_METHOD("set_n_side_ask", "v"), &BeltSimNative::set_n_side_ask);
	ClassDB::bind_method(D_METHOD("get_n_side_ask"), &BeltSimNative::get_n_side_ask);
	ClassDB::bind_method(D_METHOD("set_n_side_read", "v"), &BeltSimNative::set_n_side_read);
	ClassDB::bind_method(D_METHOD("get_n_side_read"), &BeltSimNative::get_n_side_read);
	ClassDB::bind_method(D_METHOD("set_n_side_read_wide", "v"), &BeltSimNative::set_n_side_read_wide);
	ClassDB::bind_method(D_METHOD("get_n_side_read_wide"), &BeltSimNative::get_n_side_read_wide);
	ClassDB::bind_method(D_METHOD("set_n_side_keep_joined", "v"), &BeltSimNative::set_n_side_keep_joined);
	ClassDB::bind_method(D_METHOD("get_n_side_keep_joined"), &BeltSimNative::get_n_side_keep_joined);
	ClassDB::bind_method(D_METHOD("set_n_load_hold", "v"), &BeltSimNative::set_n_load_hold);
	ClassDB::bind_method(D_METHOD("get_n_load_hold"), &BeltSimNative::get_n_load_hold);
	ClassDB::bind_method(D_METHOD("add_split_hint", "unit", "side", "at_tick", "out0", "out1", "in0", "in1"), &BeltSimNative::add_split_hint);
	ClassDB::bind_method(D_METHOD("add_split_packed", "unit", "side", "at_tick", "since", "in0", "in1"), &BeltSimNative::add_split_packed);
	ClassDB::bind_method(D_METHOD("set_split_packed", "v"), &BeltSimNative::set_split_packed);
	ClassDB::bind_method(D_METHOD("get_split_packed"), &BeltSimNative::get_split_packed);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_packed"), "set_split_packed", "get_split_packed");
	ClassDB::bind_method(D_METHOD("set_n_packed_held", "v"), &BeltSimNative::set_n_packed_held);
	ClassDB::bind_method(D_METHOD("get_n_packed_held"), &BeltSimNative::get_n_packed_held);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_packed_held"), "set_n_packed_held", "get_n_packed_held");
	ClassDB::bind_method(D_METHOD("set_n_packed_rows", "v"), &BeltSimNative::set_n_packed_rows);
	ClassDB::bind_method(D_METHOD("get_n_packed_rows"), &BeltSimNative::get_n_packed_rows);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_packed_rows"), "set_n_packed_rows", "get_n_packed_rows");
	ClassDB::bind_method(D_METHOD("set_split_hints", "v"), &BeltSimNative::set_split_hints);
	ClassDB::bind_method(D_METHOD("get_split_hints"), &BeltSimNative::get_split_hints);
	ClassDB::bind_method(D_METHOD("set_split_reconcile", "v"), &BeltSimNative::set_split_reconcile);
	ClassDB::bind_method(D_METHOD("get_split_reconcile"), &BeltSimNative::get_split_reconcile);
	ClassDB::bind_method(D_METHOD("set_n_hint_held", "v"), &BeltSimNative::set_n_hint_held);
	ClassDB::bind_method(D_METHOD("get_n_hint_held"), &BeltSimNative::get_n_hint_held);
	ClassDB::bind_method(D_METHOD("set_n_hint_steered", "v"), &BeltSimNative::set_n_hint_steered);
	ClassDB::bind_method(D_METHOD("get_n_hint_steered"), &BeltSimNative::get_n_hint_steered);
	ClassDB::bind_method(D_METHOD("set_n_reconciled", "v"), &BeltSimNative::set_n_reconciled);
	ClassDB::bind_method(D_METHOD("get_n_reconciled"), &BeltSimNative::get_n_reconciled);
	ClassDB::bind_method(D_METHOD("set_hold_inputs", "v"), &BeltSimNative::set_hold_inputs);
	ClassDB::bind_method(D_METHOD("set_dead_walls", "v"), &BeltSimNative::set_dead_walls);
	ClassDB::bind_method(D_METHOD("get_dead_walls"), &BeltSimNative::get_dead_walls);
	ClassDB::bind_method(D_METHOD("get_hold_inputs"), &BeltSimNative::get_hold_inputs);
	ClassDB::bind_method(D_METHOD("set_n_held", "v"), &BeltSimNative::set_n_held);
	ClassDB::bind_method(D_METHOD("get_n_held"), &BeltSimNative::get_n_held);
	ClassDB::bind_method(D_METHOD("hold_input", "key", "at_tick", "items"), &BeltSimNative::hold_input, DEFVAL(PackedInt64Array()));
	ClassDB::bind_method(D_METHOD("set_n_past_back", "v"), &BeltSimNative::set_n_past_back);
	ClassDB::bind_method(D_METHOD("get_n_past_back"), &BeltSimNative::get_n_past_back);
	ClassDB::bind_method(D_METHOD("set_n_carried", "v"), &BeltSimNative::set_n_carried);
	ClassDB::bind_method(D_METHOD("get_n_carried"), &BeltSimNative::get_n_carried);
	ClassDB::bind_method(D_METHOD("set_n_line_steps", "v"), &BeltSimNative::set_n_line_steps);
	ClassDB::bind_method(D_METHOD("get_n_line_steps"), &BeltSimNative::get_n_line_steps);
	ClassDB::bind_method(D_METHOD("set_profile", "v"), &BeltSimNative::set_profile);
	ClassDB::bind_method(D_METHOD("get_profile"), &BeltSimNative::get_profile);
	ClassDB::bind_method(D_METHOD("set_prof", "v"), &BeltSimNative::set_prof);
	ClassDB::bind_method(D_METHOD("get_prof"), &BeltSimNative::get_prof);
	ClassDB::bind_method(D_METHOD("set_step_us", "v"), &BeltSimNative::set_step_us);
	ClassDB::bind_method(D_METHOD("get_step_us"), &BeltSimNative::get_step_us);
	ClassDB::bind_method(D_METHOD("set_why_tick", "v"), &BeltSimNative::set_why_tick);
	ClassDB::bind_method(D_METHOD("get_why_tick"), &BeltSimNative::get_why_tick);
	ClassDB::bind_method(D_METHOD("set_links_ver", "v"), &BeltSimNative::set_links_ver);
	ClassDB::bind_method(D_METHOD("get_links_ver"), &BeltSimNative::get_links_ver);
	ClassDB::bind_method(D_METHOD("links_pending"), &BeltSimNative::links_pending);
	ClassDB::bind_method(D_METHOD("set_us_relink", "v"), &BeltSimNative::set_us_relink);
	ClassDB::bind_method(D_METHOD("get_us_relink"), &BeltSimNative::get_us_relink);
	ClassDB::bind_method(D_METHOD("set_us_queue", "v"), &BeltSimNative::set_us_queue);
	ClassDB::bind_method(D_METHOD("get_us_queue"), &BeltSimNative::get_us_queue);
	ClassDB::bind_method(D_METHOD("set_us_step", "v"), &BeltSimNative::set_us_step);
	ClassDB::bind_method(D_METHOD("get_us_step"), &BeltSimNative::get_us_step);
	ClassDB::bind_method(D_METHOD("set_why_mark", "v"), &BeltSimNative::set_why_mark);
	ClassDB::bind_method(D_METHOD("get_why_mark"), &BeltSimNative::get_why_mark);
	ClassDB::bind_method(D_METHOD("set_read_age_safe", "v"), &BeltSimNative::set_read_age_safe);
	ClassDB::bind_method(D_METHOD("get_read_age_safe"), &BeltSimNative::get_read_age_safe);
	ClassDB::bind_method(D_METHOD("set_split_pack_fix", "v"), &BeltSimNative::set_split_pack_fix);
	ClassDB::bind_method(D_METHOD("get_split_pack_fix"), &BeltSimNative::get_split_pack_fix);
	ClassDB::bind_method(D_METHOD("set_packed_stabilize", "v"), &BeltSimNative::set_packed_stabilize);
	ClassDB::bind_method(D_METHOD("get_packed_stabilize"), &BeltSimNative::get_packed_stabilize);
	ClassDB::bind_method(D_METHOD("set_pull_fill", "v"), &BeltSimNative::set_pull_fill);
	ClassDB::bind_method(D_METHOD("get_pull_fill"), &BeltSimNative::get_pull_fill);
	ClassDB::bind_method(D_METHOD("set_split_balance", "v"), &BeltSimNative::set_split_balance);
	ClassDB::bind_method(D_METHOD("get_split_balance"), &BeltSimNative::get_split_balance);
	ClassDB::bind_method(D_METHOD("set_hand_dedup", "v"), &BeltSimNative::set_hand_dedup);
	ClassDB::bind_method(D_METHOD("get_hand_dedup"), &BeltSimNative::get_hand_dedup);
	ClassDB::bind_method(D_METHOD("set_verify_hand", "v"), &BeltSimNative::set_verify_hand);
	ClassDB::bind_method(D_METHOD("get_verify_hand"), &BeltSimNative::get_verify_hand);
	ClassDB::bind_method(D_METHOD("set_inserter", "unit", "px", "py", "dx", "dy", "belt_stack"), &BeltSimNative::set_inserter, DEFVAL(1));
	ClassDB::bind_method(D_METHOD("drop_inserter", "unit"), &BeltSimNative::drop_inserter);
	ClassDB::bind_method(D_METHOD("hsw_swing", "tick", "unit", "item", "count", "quality", "ticks", "belt", "line", "place", "since"), &BeltSimNative::hsw_swing);
	ClassDB::bind_method(D_METHOD("hsw_take", "tick", "unit", "item", "count", "belt", "line", "place", "ticks"), &BeltSimNative::hsw_take);
	ClassDB::bind_method(D_METHOD("hsw_blocked", "tick", "unit"), &BeltSimNative::hsw_blocked);
	ClassDB::bind_method(D_METHOD("hsw_landed", "tick", "unit", "item", "count", "belt"), &BeltSimNative::hsw_landed);
	ClassDB::bind_method(D_METHOD("hsw_gone", "tick", "unit"), &BeltSimNative::hsw_gone);
	ClassDB::bind_method(D_METHOD("hsw_note_ie", "unit", "tick", "gone", "key", "duid", "item"), &BeltSimNative::hsw_note_ie);
	ClassDB::bind_method(D_METHOD("hsw_stats"), &BeltSimNative::hsw_stats);

	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "read_age_safe"), "set_read_age_safe", "get_read_age_safe");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_pack_fix"), "set_split_pack_fix", "get_split_pack_fix");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "packed_stabilize"), "set_packed_stabilize", "get_packed_stabilize");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "pull_fill"), "set_pull_fill", "get_pull_fill");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_balance"), "set_split_balance", "get_split_balance");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "hand_dedup"), "set_hand_dedup", "get_hand_dedup");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "verify_hand"), "set_verify_hand", "get_verify_hand");

	ADD_PROPERTY(PropertyInfo(Variant::INT, "edge_mode"), "set_edge_mode", "get_edge_mode");
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "oracle"), "set_oracle", "get_oracle");
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "given"), "set_given", "get_given");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "emit_changes"), "set_emit_changes", "get_emit_changes");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "far_load_quantum"), "set_far_load_quantum", "get_far_load_quantum");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "walk_handover"), "set_walk_handover", "get_walk_handover");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "correction_stats_on"), "set_correction_stats_on", "get_correction_stats_on");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "ask_on_link"), "set_ask_on_link", "get_ask_on_link");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "head_move"), "set_head_move", "get_head_move");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "tick"), "set_tick", "get_tick");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_line_steps"), "set_n_line_steps", "get_n_line_steps");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_shifted"), "set_n_shifted", "get_n_shifted");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "read_bound"), "set_read_bound", "get_read_bound");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "read_conserve"), "set_read_conserve", "get_read_conserve");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "read_forward"), "set_read_forward", "get_read_forward");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "read_age"), "set_read_age", "get_read_age");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_stale_dropped"), "set_n_stale_dropped", "get_n_stale_dropped");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_aged"), "set_n_aged", "get_n_aged");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "side_read"), "set_side_read", "get_side_read");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_side_kept"), "set_n_side_kept", "get_n_side_kept");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_side_clamped"), "set_n_side_clamped", "get_n_side_clamped");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_forward"), "set_n_forward", "get_n_forward");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_forward_gone"), "set_n_forward_gone", "get_n_forward_gone");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "shift_keep"), "set_shift_keep", "get_shift_keep");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "hold_inputs"), "set_hold_inputs", "get_hold_inputs");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "dead_walls"), "set_dead_walls", "get_dead_walls");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_wake"), "set_split_wake", "get_split_wake");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_wake_r4"), "set_split_wake_r4", "get_split_wake_r4");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_woke"), "set_n_woke", "get_n_woke");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_drop_hold"), "set_n_drop_hold", "get_n_drop_hold");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_side_cut"), "set_n_side_cut", "get_n_side_cut");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_side_ask"), "set_n_side_ask", "get_n_side_ask");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_side_read"), "set_n_side_read", "get_n_side_read");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_side_read_wide"), "set_n_side_read_wide", "get_n_side_read_wide");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_side_keep_joined"), "set_n_side_keep_joined", "get_n_side_keep_joined");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_load_hold"), "set_n_load_hold", "get_n_load_hold");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_hints"), "set_split_hints", "get_split_hints");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "split_reconcile"), "set_split_reconcile", "get_split_reconcile");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_hint_held"), "set_n_hint_held", "get_n_hint_held");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_hint_steered"), "set_n_hint_steered", "get_n_hint_steered");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_reconciled"), "set_n_reconciled", "get_n_reconciled");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_held"), "set_n_held", "get_n_held");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_past_back"), "set_n_past_back", "get_n_past_back");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "n_carried"), "set_n_carried", "get_n_carried");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_INT64_ARRAY, "n_hand"), "set_n_hand", "get_n_hand");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "profile"), "set_profile", "get_profile");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_INT64_ARRAY, "prof"), "set_prof", "get_prof");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_INT64_ARRAY, "step_us"), "set_step_us", "get_step_us");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_INT64_ARRAY, "why_tick"), "set_why_tick", "get_why_tick");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "us_relink"), "set_us_relink", "get_us_relink");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "links_ver"), "set_links_ver", "get_links_ver");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "us_queue"), "set_us_queue", "get_us_queue");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "us_step"), "set_us_step", "get_us_step");
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "why_mark"), "set_why_mark", "get_why_mark");

	const StringName cls = get_class_static();
	ClassDB::bind_integer_constant(cls, "", "GAP", GAP);
	ClassDB::bind_integer_constant(cls, "", "SPLIT_BUFFER", SPLIT_BUFFER);
	ClassDB::bind_integer_constant(cls, "", "STRAIGHT", STRAIGHT);
	ClassDB::bind_integer_constant(cls, "", "CURVE", CURVE);
	ClassDB::bind_integer_constant(cls, "", "UG_VISIBLE", UG_VISIBLE);
	ClassDB::bind_integer_constant(cls, "", "UG_HIDDEN", UG_HIDDEN);
	ClassDB::bind_integer_constant(cls, "", "SPLIT_IN", SPLIT_IN);
	ClassDB::bind_integer_constant(cls, "", "SPLIT_OUT", SPLIT_OUT);
	ClassDB::bind_integer_constant(cls, "", "LOADER", LOADER);
	ClassDB::bind_integer_constant(cls, "", "OTHER", OTHER);
	ClassDB::bind_integer_constant(cls, "", "EDGE_RUN_OFF", EDGE_RUN_OFF);
	ClassDB::bind_integer_constant(cls, "", "EDGE_STOP", EDGE_STOP);
	ClassDB::bind_integer_constant(cls, "", "EDGE_ORACLE", EDGE_ORACLE);
}
