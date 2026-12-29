#pragma once
// BeltLaneRouterNative: belt v2's lane table, links and router (belt_v2_adapter.gd steps 1-2: `lm`, `dl`, `of`, _link,
// _route) in C++ (--belt-v2-router-native, round 16). The adapter keeps its GDScript copy as the switch-off fallback and
// mirrors from each update() only what the rest of it reads: `lanes`, `on_v2`, `on_v1`, the dirty sets, `circuit`.
// Every dictionary the GDScript keeps in insertion order is kept in the same order here, so the router walks the same
// seeds in the same order and the mirrored dictionaries come out the same. GPL-3.0 like the rest of Zenith.

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdlib>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>

namespace godot {

// An int64 -> uint32 hash map, open addressing with linear probing and backward-shift deletion (no tombstones): the
// router's sets take hundreds of thousands of lookups a burst (a lane's neighbourhood relinked), std::unordered_map's
// node per entry was most of the time.
struct LrIndex {
	static constexpr int64_t EMPTY = INT64_MIN + 1;
	std::vector<int64_t> keys;
	std::vector<uint32_t> vals;
	size_t n = 0;
	static size_t mix(int64_t k) {
		uint64_t x = uint64_t(k);
		x ^= x >> 33;
		x *= 0xff51afd7ed558ccdULL;
		x ^= x >> 33;
		return size_t(x);
	}
	void grow() {
		std::vector<int64_t> ok;
		std::vector<uint32_t> ov;
		ok.swap(keys);
		ov.swap(vals);
		const size_t cap = ok.empty() ? 64 : ok.size() * 2;
		keys.assign(cap, EMPTY);
		vals.assign(cap, 0);
		n = 0;
		for (size_t i = 0; i < ok.size(); ++i) {
			if (ok[i] != EMPTY) {
				set(ok[i], ov[i]);
			}
		}
	}
	size_t slot(int64_t k) const {
		const size_t mask = keys.size() - 1;
		size_t i = mix(k) & mask;
		while (keys[i] != EMPTY && keys[i] != k) {
			i = (i + 1) & mask;
		}
		return i;
	}
	bool has(int64_t k) const { return !keys.empty() && keys[slot(k)] == k; }
	const uint32_t *get(int64_t k) const {
		if (keys.empty()) {
			return nullptr;
		}
		const size_t i = slot(k);
		return keys[i] == k ? &vals[i] : nullptr;
	}
	// true if it was new
	bool set(int64_t k, uint32_t v) {
		if ((n + 1) * 2 > keys.size()) {
			grow();
		}
		const size_t i = slot(k);
		vals[i] = v;
		if (keys[i] == k) {
			return false;
		}
		keys[i] = k;
		++n;
		return true;
	}
	bool erase(int64_t k) {
		if (keys.empty()) {
			return false;
		}
		const size_t mask = keys.size() - 1;
		size_t i = slot(k);
		if (keys[i] != k) {
			return false;
		}
		keys[i] = EMPTY;
		--n;
		size_t j = i;
		for (;;) {
			j = (j + 1) & mask;
			if (keys[j] == EMPTY) {
				break;
			}
			const size_t home = mix(keys[j]) & mask;
			// (keys[j] may move to i when i lies cyclically in [home, j))
			const bool move = (j > i) ? (home <= i || home > j) : (home <= i && home > j);
			if (move) {
				keys[i] = keys[j];
				vals[i] = vals[j];
				keys[j] = EMPTY;
				i = j;
			}
		}
		return true;
	}
	void clear() {
		if (n == 0) {
			return;
		}
		if (keys.size() > 4096 && n * 16 < keys.size()) {
			keys.assign(64, EMPTY);
			vals.assign(64, 0);
		} else {
			std::fill(keys.begin(), keys.end(), EMPTY);
		}
		n = 0;
	}
	size_t size() const { return n; }
	bool empty() const { return n == 0; }
};

// A set kept in insertion order (a GDScript Dictionary used as a set): adding a key it has keeps its place.
struct LrOrderedSet {
	static constexpr int64_t TOMB = INT64_MIN;
	std::vector<int64_t> v;
	LrIndex at;
	bool has(int64_t k) const { return at.has(k); }
	bool add(int64_t k);
	bool erase(int64_t k);
	void clear() {
		v.clear();
		at.clear();
	}
	bool empty() const { return at.empty(); }
	size_t size() const { return at.size(); }
	void compact();
};

// Lanes by cell (cell -> its keys in the order added), the cells' lists pooled.
struct LrGrid {
	LrIndex idx;
	std::vector<std::vector<int64_t>> cells;
	std::vector<uint32_t> free_slots;
	const std::vector<int64_t> *find(int64_t c) const {
		const uint32_t *p = idx.get(c);
		return p == nullptr ? nullptr : &cells[*p];
	}
	void add(int64_t c, int64_t key);
	void del(int64_t c, int64_t key);
};

// The lane table: key -> its 12-number `lm` record, records pooled (no node per lane).
struct LrLanes {
	using Rec = std::array<int64_t, 12>;
	LrIndex idx;
	std::vector<Rec> recs;
	std::vector<uint32_t> free_slots;
	bool has(int64_t k) const { return idx.has(k); }
	const Rec *get(int64_t k) const {
		const uint32_t *p = idx.get(k);
		return p == nullptr ? nullptr : &recs[*p];
	}
	const Rec &at(int64_t k) const { return recs[*idx.get(k)]; }
	void set(int64_t k, const Rec &r) {
		const uint32_t *p = idx.get(k);
		if (p != nullptr) {
			recs[*p] = r;
			return;
		}
		uint32_t slot;
		if (!free_slots.empty()) {
			slot = free_slots.back();
			free_slots.pop_back();
			recs[slot] = r;
		} else {
			slot = uint32_t(recs.size());
			recs.push_back(r);
		}
		idx.set(k, slot);
	}
	void erase(int64_t k) {
		const uint32_t *p = idx.get(k);
		if (p != nullptr) {
			free_slots.push_back(*p);
			idx.erase(k);
		}
	}
	size_t size() const { return idx.size(); }
};

class BeltLaneRouterNative : public RefCounted {
	GDCLASS(BeltLaneRouterNative, RefCounted);

public:
	using Rec = std::array<int64_t, 12>;

	BeltLaneRouterNative() = default;

	// One update's parts (step 1 then the router if the table changed); `jn` the adapter's _jn, `walk_fix` whether a
	// network walk goes through lanes the fast way joined earlier in the same pass (round 16; false = before).
	Dictionary update(const Array &parts, bool jn, bool walk_fix);
	// C++-owned routing path (zero mirror Dictionaries): returns true if topology changed.
	bool route_update(const Array &parts, bool jn, bool walk_fix);
	Dictionary update_summary() const;
	bool prep_step(const Array &parts, int64_t budget_us, bool jn, bool walk_fix);
	void prep_reset();
	bool prep_active() const { return prep_active_; }
	bool needs_idle(const Array &parts) const;

	// State queries & packed builders (adapter reads without GDScript mirror tables)
	bool has_v2(int64_t key) const { return on_v2_.has(key); }
	int64_t v2_count() const { return int64_t(on_v2_.size()); }
	PackedInt64Array v2_keys() const;
	bool has_v1(int64_t key) const { return on_v1_.has(key); }
	int64_t v1_count() const { return int64_t(on_v1_.size()); }
	PackedInt64Array v1_keys() const;
	bool has_lane(int64_t key) const { return lanes_.has(key); }
	PackedInt64Array lane_rec(int64_t key) const;
	PackedInt64Array lane_keys() const;
	bool has_circuit(int64_t unit) const { return circuit_.has(unit); }
	bool unit_stopped(int64_t unit) const { return stopped_.has(unit); }
	PackedInt64Array stop_ops() const;
	void set_stopped_v2(bool v) { stopped_v2_ = v; }
	void set_lane_splitter_v2(bool v) { lane_splitter_v2_ = v; }
	void set_ug_join(bool v) { ug_join_ = v; }
	void set_linked_belt_v2(bool v) { linked_belt_v2_ = v; }
	bool lane_splitter(int64_t unit) const;
	bool has_unread(int64_t key) const { return unread_.has(key); }
	int64_t unread_count() const { return int64_t(unread_.size()); }
	void mark_unread(int64_t key) { unread_.add(key); }
	void clear_unread(int64_t key) { unread_.erase(key); }
	bool has_jside(int64_t sk) const { return jsides_.has(sk); }
	int64_t jside_count() const { return int64_t(jsides_.size()); }
	bool jdirty() const { return jdirty_; }
	bool pc_ok() const { return pc_ok_; }
	void set_pc_ok(bool v) { pc_ok_ = v; }
	bool last_topo() const { return last_topo_; }
	bool has_changed(int64_t key) const { return changed_.has(key); }
	bool has_dropped_v2(int64_t key) const { return dropped_.has(key); }
	bool has_dropped_v2_any() const { return !dropped_.empty(); }
	bool has_demoted(int64_t key) const { return demoted_.has(key); }
	int64_t demoted_count() const { return int64_t(demoted_.size()); }
	bool v2_changed() const;
	PackedInt64Array changed_keys() const;
	PackedInt64Array dropped_v2_keys() const;
	PackedInt64Array demoted_keys() const;
	PackedInt64Array v2_new_keys() const;
	PackedInt64Array last_stats() const;
	PackedInt64Array last_patch_keys() const;
	PackedInt64Array build_rebuild_pieces(bool jn);
	Array build_patch_pieces(bool jn, int patch_mode, bool include_gone);
	Array build_junctions(bool jn, bool outprio_observed);
	void clear_pc_dirty() { pc_dirty_.clear(); }
	int64_t sync_line_cache();
	int64_t lc_size() const { return int64_t(lc_keys_.size()); }
	bool lc_dirty_empty() const { return lc_dirty_.empty(); }
	void set_lc_full() { lc_full_ = true; }
	Array drop_point(double x, double y) const;
	Vector2 lane_point(int64_t key, double pos) const;

	// Readers for the rest of the adapter (belt_v2_adapter.gd _lk_*).
	PackedInt64Array split_units() const;
	PackedInt64Array unit_lanes(int64_t unit) const;
	PackedInt64Array sides() const;
	PackedInt64Array link_of(int64_t key) const;  // [next (-1 none), out (0/1), side-loads (0/1)]
	bool junction_touch(int64_t key) const;  // its unit has a splitter lane, or it side-loads or is side-loaded onto
	int64_t lane_count() const { return int64_t(lanes_.size()); }

	// Fast C++ internal accessors for BeltLinesNative in the same DLL
	const Rec *lane_rec_ptr(int64_t key) const { return lanes_.get(key); }
	const std::vector<int64_t> &v2_vec() const { return on_v2_.v; }
	const std::vector<int64_t> &demoted_vec() const { return demoted_.v; }
	const std::vector<int64_t> &changed_vec() const { return changed_.v; }
	const std::vector<int64_t> &lc_keys_vec() const { return lc_keys_; }
	const std::vector<float> &lc_x_vec() const { return lc_x_; }
	const std::vector<float> &lc_y_vec() const { return lc_y_; }
	const std::vector<int64_t> &stop_ops_vec() const { return stop_ops_; }
	void add_jside(int64_t sk) { jsides_.add(sk); }
	void clear_jsides() { jsides_.clear(); }

protected:
	static void _bind_methods();

private:
	LrLanes lanes_;
	LrOrderedSet lane_keys_;
	std::unordered_map<int64_t, int64_t> next_;
	std::unordered_map<int64_t, std::vector<int64_t>> prevs_;
	std::unordered_map<int64_t, std::vector<int64_t>> explicit_waiters_; // bn > 0 -> keys explicitly targeting bn (e.g. remote linked-belt)
	LrOrderedSet side_keys_;  // _side's keys in order
	std::unordered_map<int64_t, int64_t> side_;
	std::unordered_map<int64_t, std::vector<int64_t>> side_in_;
	LrIndex out_;
	std::unordered_map<int64_t, std::vector<int64_t>> unit_lanes_;
	LrOrderedSet split_units_;
	LrGrid entry_grid_, exit_grid_, exit_wide_, target_grid_;
	LrOrderedSet relink_, seeds_;
	LrIndex circuit_;
	LrIndex stopped_;
	bool stopped_v2_ = true;
	bool lane_splitter_v2_ = true;
	bool ug_join_ = false; // (--belt-v2-ug-join) side joins onto an underground's visible half are predicted
	bool linked_belt_v2_ = true;
	LrOrderedSet on_v1_, on_v2_;
	LrOrderedSet unread_, pc_dirty_, lc_dirty_, jsides_;
	LrIndex pc_idx_;
	std::vector<std::array<int64_t, 6>> pc_recs_;
	std::vector<uint32_t> pc_free_;
	bool pc_ok_ = false;
	std::vector<int64_t> last_patch_keys_;
	std::vector<int64_t> jflat_;
	bool lc_full_ = true;
	std::vector<int64_t> lc_keys_;
	std::vector<float> lc_x_, lc_y_;
	LrIndex lc_idx_;
	bool jn_ = false;
	bool walk_fix_ = true;

	// this update's results
	std::vector<int64_t> lane_ops_, lane_recs_, v2_ops_, v1_ops_, pc_, lc_, unread_ops_, circuit_new_, stop_ops_;
	LrIndex pc_seen_, lc_seen_;
	LrIndex visited_;
	std::vector<int64_t> nbs_, nbs2_;
	LrOrderedSet changed_, dropped_, demoted_, v2_new_;
	bool jdirty_ = true;
	bool last_topo_ = false;
	std::array<int64_t, 8> last_us_{};
	int64_t dbg_near_ = 0, dbg_wide_ = 0, dbg_relinked_ = 0;

	// prep state (--belt-v2-prep-budget)
	bool prep_active_ = false;
	Array prep_parts_;
	int prep_stage_ = 0;
	int64_t prep_i_ = 0;
	size_t prep_j_ = 0;
	std::vector<int64_t> prep_list_;
	LrIndex prep_visited_;
	LrOrderedSet prep_keys_;
	bool prep_topo_ = false;

	std::array<int64_t, 6> piece_of(int64_t key, bool jn) const;
	int64_t side_n(int64_t key, int64_t tgt) const;
	bool run_update_core(const Array &parts, bool jn, bool walk_fix, bool build_legacy);

	static int64_t fdiv(int64_t a, int64_t b);
	static int64_t cell(int64_t cx, int64_t cy) { return int64_t((uint64_t(cx) << 32) ^ (uint64_t(cy) & 0xffffffffULL)); }
	static void grid_add(LrGrid &g, int64_t c, int64_t key);
	static void grid_del(LrGrid &g, int64_t c, int64_t key);
	static bool side_target_kind(const Rec &r);
	const Rec *rec_of(int64_t key) const;
	void pc(int64_t key);
	void lc(int64_t key);
	void v2_set(int64_t key);
	bool v2_erase(int64_t key);
	void v1_set(int64_t key);
	void v1_erase(int64_t key);
	void lane_add(int64_t key, const Rec &rec);
	void lane_remove(int64_t key, bool forget);
	void mark_near(const Rec &rec);
	void link(int64_t key);
	void set_next(int64_t key, int64_t nxt);
	void set_side(int64_t key, int64_t tgt);
	int64_t geo_next(int64_t key) const;
	int64_t side_target(int64_t key) const;
	bool ug_back_half(int64_t key) const;
	bool bad(int64_t key) const;
	void neighbors(int64_t key, std::vector<int64_t> &out) const;
	void pc_touch(int64_t key);
	bool route_fast(int64_t seed);
	void route_seed(int64_t seed);
	void route();
};

} // namespace godot
