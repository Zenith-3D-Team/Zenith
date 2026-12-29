// The Lines engine ("v2"): see lines_v2.h. GPL-3.0 like the rest of Zenith.

#include "lines_v2.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <climits>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <unordered_map>
#include <unordered_set>

namespace lines_v2 {

static bool has_uid(const std::vector<uint64_t> &v, uint64_t u) {
	for (uint64_t x : v) {
		if (x == u) {
			return true;
		}
	}
	return false;
}

// ------------------------------------------------------------------ where a line ends

bool Engine::line_ends_between(const Piece &front_piece, const Piece &next_piece) {
	// A tier change: not measured whether the game keeps one line (BELT-DETERMINISM.md "not measured"); cut it
	// and hand over, as v1 does. Change only here.
	return front_piece.speed != next_piece.speed;
}

bool Engine::ring_runs_on() {
	// A closed ring of one speed is one line cut at its lowest-keyed piece (stitch()). The game's own ring has no
	// end: a full ring flows (belt truth track, station L: two full loops with four curves each). So the cut never
	// holds the front item: it goes on at the line's back where the step leaves it. Not measured: where the game
	// starts the walk on a ring that holds a gap under 64 (to measure). false = the cut is a plain line end (the
	// front waits for 64 behind the back item, as any line into another line).
	return true;
}

bool Engine::ring_seam = true;
bool Engine::tier_join = true;
bool Engine::fill_loaders = false;
bool Engine::skip_empty = true;
bool Engine::scoped_relabel = true;
bool Engine::scoped_junctions = true;
bool Engine::scoped_events = true;
bool Engine::sched_order = true;
bool Engine::take_after_walk = false;
bool Engine::scoped_order = true;
int Engine::uid_absent_mode = 0;
int Engine::check_invariants_mode = 0;
bool Engine::strict_owner = true;
bool Engine::temp_back_off = false;
int Engine::group_uids = 1;
bool Engine::drain_loaders = false;
bool Engine::sink_wall_hold = true;
bool Engine::sink_ext_hold = true;
std::atomic<bool> Engine::hidden_gap_ok{true};
static inline bool obs_gap_shape_ok(uint8_t shape) {
	return shape == SHAPE_STRAIGHT || (Engine::hidden_gap_ok.load(std::memory_order_relaxed) && shape == SHAPE_HIDDEN);
}
bool Engine::drain_tier = true;
bool Engine::join_speed = true;
bool Engine::tier_join_free = true;
bool Engine::side_back = false;
bool Engine::side_step = false;
bool Engine::hold_front_only = false;
bool Engine::hold_end_all = false;
bool Engine::hold_since = false;
int32_t Engine::hold_keep_pos = 2;
bool Engine::hold_keep_any = false;
bool Engine::gone_all = false;
bool Engine::gone_backdate = false;
bool Engine::hold_trickle = false;
bool Engine::in_prio_game = true;
bool Engine::inprio_room_guard = false;
bool Engine::fate_past_hold = false;
bool Engine::fate_past_gone_only = false;
bool Engine::fate_past_one = false;
bool Engine::must_room = false;
int32_t Engine::hold_keep_ticks = 0;
bool Engine::outprio_simple = false;
uint8_t Engine::normal_quality = 0;
bool Engine::patch_prune = true;
bool Engine::patch_prune_piece_local = true;
bool Engine::hold_mismatch = true;
bool Engine::return_preflight = true;

int32_t Engine::tier_join_overflow(int32_t nw, int32_t from_speed, int32_t to_speed) {
	// An item leaving a belt of one speed onto one of another (a tier change, a loader onto a belt; the game keeps
	// them one segment, the engine two lines): its leftover step carried over at the new speed, floored, and when
	// that floors to 0 the new belt's whole speed (gem/v2-g1 docs/belt-v2/G1.md 1.2: all 16 tier pairs, every phase,
	// 224 crossings, 0 off). nw = its place minus the old speed (< 0); returns the place past the join (<= 0).
	if (!tier_join || from_speed <= 0 || to_speed <= 0 || from_speed == to_speed || nw >= 0) {
		return nw;
	}
	const int32_t left = -nw;
	int32_t entered = int32_t((int64_t(left) * to_speed) / from_speed);
	if (entered == 0) {
		entered = to_speed;
	}
	return -entered;
}

int32_t Engine::ring_seam_place(int32_t length, int32_t nw, int32_t hind, int32_t speed, int32_t walked) {
	// Where an item crossing a ring's cut lands (in the ring line's places; nw = its front place minus the
	// speed, < 0). The game's ring is cut at its oldest belt (lowest unit number) feeding the next one, and an item
	// crossing there moves its leftover step twice: 2 * speed - p in that tick instead of speed, p its place
	// before (gem/v2-g1 docs/belt-v2/G1.md 2.2: yellow and red sparse loops, 13 build/rebuild/save cases). On the
	// belt truth track's station L (express, full loops, both lanes, inner and outer curves at the cut) every one
	// of 504 crossings at the cut fits: the leftover twice, but never closer than 64 behind the item ahead after
	// its own step this tick (hind - speed + 64); everywhere else, curves included, the plain walk is exact (G2
	// corpus: open curves on all four tiers, both lanes, 0 off). `walked` = the plain walk's place: the extra
	// step only ever brings the item further, never less far than the walk.
	if (!ring_seam) {
		return walked;
	}
	int32_t seam = length + 2 * nw;
	const int32_t lim = hind - speed + GAP;
	if (seam < lim) {
		seam = lim;
	}
	if (seam < 0) {
		seam = 0;
	}
	return std::min(walked, seam);
}

// ------------------------------------------------------------------ building

void Engine::build(const std::vector<Piece> &in_pieces, const std::vector<SnapItem> &items, int64_t tick) {
	pieces = in_pieces;
	lines.clear();
	order.clear();
	events_.clear();
	scoped_backup_.clear();
	stats = Stats();
	tick_ = tick;
	bp_verify_asks_.clear();
	junction_batch_ = false;
	batch_replays_.clear();
	geo_epoch_++;
	topo_gen_++;
	piece_base_ += int64_t(piece_log_.size());
	piece_log_.clear();
	stitch();
	resolve_junctions();
	make_order();
	make_wakes();
	for (Line &L : lines) {
		L.born = tick;
	}
	reset_ring();
	mark_base_ += int64_t(mark_log_.size());
	mark_log_.clear();
	high_tick_ = tick;
	fronts_.assign(lines.size(), nullptr);
	// items per line, front first (defensively deduplicated by non-zero UID, preferring SNAP_OBSERVED)
	std::unordered_map<uint64_t, size_t> keep_uid;
	keep_uid.reserve(items.size());
	for (size_t idx = 0; idx < items.size(); ++idx) {
		const SnapItem &s = items[idx];
		if (!is_auth_uid(s.uid)) {
			continue;
		}
		const int32_t pi = piece_index(s.piece);
		if (pi < 0 || pieces[size_t(pi)].line < 0) {
			continue;
		}
		auto it = keep_uid.find(s.uid);
		if (it == keep_uid.end()) {
			keep_uid.emplace(s.uid, idx);
		} else if ((s.flags & SNAP_OBSERVED) && !(items[it->second].flags & SNAP_OBSERVED)) {
			it->second = idx;
		}
	}
	std::vector<std::vector<std::pair<int32_t, Item>>> per(lines.size());
	for (size_t idx = 0; idx < items.size(); ++idx) {
		const SnapItem &s = items[idx];
		if (is_auth_uid(s.uid)) {
			auto kit = keep_uid.find(s.uid);
			if (kit == keep_uid.end() || kit->second != idx) {
				continue;
			}
		}
		int32_t pi = piece_index(s.piece);
		if (pi < 0 || pieces[pi].line < 0) {
			continue;
		}
		Item it;
		it.uid = s.uid;
		it.kind = s.kind;
		it.stack = s.stack;
		it.observed_gap = s.observed_gap;
		it.spoil_tick = s.spoil_tick;
		per[pieces[pi].line].push_back({pieces[pi].off + s.pos, it});
	}
	for (size_t i = 0; i < lines.size(); ++i) {
		auto &v = per[i];
		std::stable_sort(v.begin(), v.end(), [](const std::pair<int32_t, Item> &a, const std::pair<int32_t, Item> &b) {
			return a.first < b.first || (a.first == b.first && a.second.uid < b.second.uid);
		});
		std::vector<int32_t> pl;
		std::vector<Item> its;
		for (auto &p : v) {
			pl.push_back(p.first);
			its.push_back(p.second);
		}
		set_items(lines[i], pl, its);
		lines[i].ledger = Ledger();
		lines[i].ledger.in_rebuild = lines[i].count();
	}
	index_all();
	recompute_min_spoil();
	check_invariants_if_enabled();
}

// Strict single-owner index: uid_owner_ holds authoritative UIDs; prov_owner_ accelerates provisional UIDs in O(1).
void Engine::reindex_restored(const Line &L) {
	for (size_t k = size_t(std::max(L.head, int32_t(0))); k < L.items.size(); ++k) {
		const uint64_t u = L.items[k].uid;
		if (is_auth_uid(u)) {
			uid_owner_[u] = L.id;
		} else if (u != 0) {
			prov_owner_[u] = L.id;
		}
	}
}

void Engine::reindex_head(const Line &L, int32_t head) {
	const size_t e = std::min(size_t(std::max(L.head, int32_t(0))), L.items.size());
	for (size_t k = size_t(std::max(head, int32_t(0))); k < e; ++k) {
		const uint64_t u = L.items[k].uid;
		if (is_auth_uid(u)) {
			uid_owner_[u] = L.id;
		} else if (u != 0) {
			prov_owner_[u] = L.id;
		}
	}
}

void Engine::index_all() {
	uid_owner_.clear();
	prov_owner_.clear();
	for (const Line &L : lines) {
		for (size_t k = size_t(std::max(L.head, int32_t(0))); k < L.items.size(); ++k) {
			const uint64_t u = L.items[k].uid;
			if (is_auth_uid(u)) {
				uid_owner_[u] = L.id;
			} else if (u != 0) {
				prov_owner_[u] = L.id;
			}
		}
	}
}

// (round 14) In a scoped replay: the group's line carrying uid at the replayed tick, -1 none.
int32_t Engine::in_group_uid(uint64_t uid) const {
	if (!masked_ || mask_comp_ < 0 || uid == 0) {
		return -1;
	}
	if (is_auth_uid(uid)) {
		auto it = uid_owner_.find(uid);
		if (it != uid_owner_.end() && it->second >= 0 && size_t(it->second) < lines.size() &&
				mask_[size_t(it->second)]) {
			if (uid_absent_mode == 2 && index_of(lines[size_t(it->second)], uid) < 0) {
				const_cast<Stats &>(stats).uid_unindexed++;
				std::fprintf(stderr, "belt_v2 uid_owner_ drift in_group_uid %llu mapped=%d\n",
						(unsigned long long)uid, it->second);
				std::abort();
			}
			return it->second;
		}
		if (uid_absent_mode == 2) {
			for (int32_t li : comp_lines_[size_t(mask_comp_)]) {
				if (index_of(lines[size_t(li)], uid) >= 0) {
					const_cast<Stats &>(stats).uid_unindexed++;
					std::fprintf(stderr, "belt_v2 uid_owner_ missing in_group_uid %llu actual=%d\n",
							(unsigned long long)uid, li);
					std::abort();
				}
			}
		}
		const bool absent = group_uids != 0 && grp_uid_absent(uid);
		if (absent && group_uids == 1) {
			const_cast<Stats &>(stats).grp_uid_absent++;
			return -1;
		}
		if (group_uids == 2 && absent) {
			for (int32_t li : comp_lines_[size_t(mask_comp_)]) {
				if (index_of(lines[size_t(li)], uid) >= 0) {
					const_cast<Stats &>(stats).grp_uid_differ++;
					return li;
				}
			}
		}
		return -1;
	}
	auto pit = prov_owner_.find(uid);
	if (pit != prov_owner_.end() && pit->second >= 0 && size_t(pit->second) < lines.size() &&
			mask_[size_t(pit->second)] && index_of(lines[size_t(pit->second)], uid) >= 0) {
		return pit->second;
	}
	const bool absent = group_uids != 0 && grp_uid_absent(uid);
	if (absent && group_uids == 1) {
		const_cast<Stats &>(stats).grp_uid_absent++;
		return -1;
	}
	for (int32_t li : comp_lines_[size_t(mask_comp_)]) {
		if (!absent) {
			if (index_of(lines[size_t(li)], uid) >= 0) {
				prov_owner_[uid] = li;
				return li;
			}
		}
	}
	return -1;
}

// (group_uids) Whether no line of the scoped group carries uid: the ids on the group's lines (from each line's head, as
// index_of looks) taken into a sorted list once a scope and again only after a write that can put an id on a line.
// Items leaving the group's lines or moving between them leave the list a superset, so an id it lacks is on none.
bool Engine::grp_uid_absent(uint64_t uid) const {
	if (grp_uids_scope_ != grp_scope_n_ || grp_uids_seq_ != uid_add_seq_) {
		grp_uids_.clear();
		for (int32_t li : comp_lines_[size_t(mask_comp_)]) {
			const Line &L = lines[size_t(li)];
			for (int32_t k = L.head; k < int32_t(L.items.size()); ++k) {
				grp_uids_.push_back(L.items[size_t(k)].uid);
			}
		}
		std::sort(grp_uids_.begin(), grp_uids_.end());
		grp_added_.clear();
		grp_uids_scope_ = grp_scope_n_;
		grp_uids_seq_ = uid_add_seq_;
		const_cast<Stats &>(stats).grp_uid_builds++;
	} else if (grp_added_.size() > 256) {
		// (the ids written since: into the sorted list)
		const size_t mid = grp_uids_.size();
		grp_uids_.insert(grp_uids_.end(), grp_added_.begin(), grp_added_.end());
		std::sort(grp_uids_.begin() + int64_t(mid), grp_uids_.end());
		std::inplace_merge(grp_uids_.begin(), grp_uids_.begin() + int64_t(mid), grp_uids_.end());
		grp_added_.clear();
	}
	if (std::binary_search(grp_uids_.begin(), grp_uids_.end(), uid)) {
		return false;
	}
	for (uint64_t a : grp_added_) {
		if (a == uid) {
			return false;
		}
	}
	return true;
}

// (round 14, --belt-v2-scoped-relabel) In a scoped replay: the group's line carrying uid at the replayed tick if one
// does (the lines outside the group are as they are now: an item there with this id is a later one), else as find_uid.
int32_t Engine::find_uid_scoped(uint64_t uid) const {
	if (!masked_ || mask_comp_ < 0) {
		return find_uid(uid);
	}
	const int32_t li = in_group_uid(uid);
	return li >= 0 ? li : find_uid(uid);
}

int32_t Engine::find_uid(uint64_t uid) const {
	if (uid == 0) {
		return -1;
	}
	if (is_auth_uid(uid)) {
		auto it = uid_owner_.find(uid);
		const int32_t mapped = (it != uid_owner_.end() && it->second >= 0 && size_t(it->second) < lines.size())
				? it->second : -1;
		if (uid_absent_mode == 2) {
			int32_t actual = -1;
			for (const Line &L : lines) {
				if (index_of(L, uid) >= 0) {
					actual = L.id;
					break;
				}
			}
			if (actual != mapped) {
				const_cast<Stats &>(stats).uid_unindexed++;
				std::fprintf(stderr, "belt_v2 uid_owner_ drift for uid %llu: mapped=%d actual=%d\n",
						(unsigned long long)uid, mapped, actual);
				std::abort();
			}
		}
		return mapped;
	}
	auto pit = prov_owner_.find(uid);
	if (pit != prov_owner_.end() && pit->second >= 0 && size_t(pit->second) < lines.size() &&
			index_of(lines[size_t(pit->second)], uid) >= 0) {
		return pit->second;
	}
	if (uid_absent_mode == 1 || pit == prov_owner_.end()) {
		return -1;
	}
	// Rare fallback if prov_owner_ entry became stale on rewind: scan and update prov_owner_
	const auto ts = std::chrono::steady_clock::now();
	struct ScanT {
		Stats &s;
		std::chrono::steady_clock::time_point t0;
		~ScanT() { s.scan_us += int64_t(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - t0).count()); }
	} scan_t{const_cast<Stats &>(stats), ts};
	const_cast<Stats &>(stats).scans++;
	const_cast<Stats &>(stats).scan_site[scan_site_]++;
	for (const Line &L : lines) {
		if (index_of(L, uid) >= 0) {
			prov_owner_[uid] = L.id;
			return L.id;
		}
	}
	prov_owner_.erase(pit);
	const_cast<Stats &>(stats).scans_none++;
	return -1;
}

// ------------------------------------------------------------------ patch (M2 step 6, M2-PLAN 2.7)

bool Engine::patch_on = true;

static bool same_piece(const Piece &a, const Piece &b) {
	return a.length == b.length && a.speed == b.speed && a.next_key == b.next_key && a.end == b.end && a.shape == b.shape &&
			a.stopped == b.stopped;
}

// The engine made again over a table changed as patch() was told, from its own items (what Wire::rebuild_keep does).
int Engine::patch_full(const std::vector<Piece> &chg, const std::vector<int64_t> &rem, const std::vector<SnapItem> &fresh,
		const std::vector<int64_t> &fresh_pieces, int64_t tick) {
	stats.patch_fallbacks++;
	const int64_t fb = stats.patch_fallbacks;
	std::unordered_set<int64_t> fp(fresh_pieces.begin(), fresh_pieces.end());
	std::unordered_set<uint64_t> fu;
	for (const SnapItem &s : fresh) {
		fu.insert(s.uid);
	}
	std::vector<SnapItem> old;
	std::vector<int32_t> pl;
	for (const Line &L : lines) {
		if (L.pieces.empty()) {
			continue;
		}
		line_places(L, pl);
		for (size_t i = 0; i < pl.size(); ++i) {
			const int32_t pi = piece_at(L, pl[i]);
			if (pi < 0) {
				continue;
			}
			const Item &it = L.items[size_t(L.head) + i];
			SnapItem s;
			s.piece = pieces[size_t(pi)].key;
			s.pos = pl[i] - pieces[size_t(pi)].off;
			s.uid = it.uid;
			s.kind = it.kind;
			s.stack = it.stack;
			s.spoil_tick = it.spoil_tick;
			if (i > 0 && it.observed_gap > 0 && it.observed_gap < GAP &&
					obs_gap_shape_ok(pieces[size_t(pi)].shape) &&
					piece_at(L, pl[i - 1]) == pi && pl[i] - pl[i - 1] == it.observed_gap &&
					!fu.count(L.items[size_t(L.head) + i - 1].uid)) {
				s.observed_gap = it.observed_gap;
			}
			old.push_back(s);
		}
	}
	std::unordered_map<int64_t, size_t> at;
	std::vector<Piece> np = pieces;
	std::vector<char> gone(np.size(), 0);
	for (size_t i = 0; i < np.size(); ++i) {
		at[np[i].key] = i;
	}
	for (int64_t k : rem) {
		auto it = at.find(k);
		if (it != at.end()) {
			gone[it->second] = 1;
		}
	}
	for (const Piece &P : chg) {
		auto it = at.find(P.key);
		if (it != at.end()) {
			np[it->second] = P;
			gone[it->second] = 0;
		} else {
			at[P.key] = np.size();
			np.push_back(P);
			gone.push_back(0);
		}
	}
	std::vector<Piece> out;
	for (size_t i = 0; i < np.size(); ++i) {
		if (!gone[i]) {
			out.push_back(np[i]);
		}
	}
	std::vector<SnapItem> items;
	for (const SnapItem &s : old) {
		if (!fp.count(s.piece) && !fu.count(s.uid)) {
			items.push_back(s);
		}
	}
	items.insert(items.end(), fresh.begin(), fresh.end());
	build(out, items, tick);
	stats.patch_fallbacks = fb;
	return 1;
}

int Engine::patch(const std::vector<Piece> &chg, const std::vector<int64_t> &rem, const std::vector<SnapItem> &fresh,
		const std::vector<int64_t> &fresh_pieces, int64_t tick) {
	if (!patch_on || lines.empty()) {
		return patch_full(chg, rem, fresh, fresh_pieces, tick);
	}
	scoped_backup_.clear();
	const auto ph0 = std::chrono::steady_clock::now();
	auto ph_mark = [&](int i, std::chrono::steady_clock::time_point &from) {
		const auto now = std::chrono::steady_clock::now();
		stats.ph_us[i] += int64_t(std::chrono::duration_cast<std::chrono::microseconds>(now - from).count());
		from = now;
	};
	auto ph_t = ph0;
	if (tick > tick_) {
		step_to(tick);
	}
	if (tick != tick_) {
		return patch_full(chg, rem, fresh, fresh_pieces, tick);
	}
	// ---- 1. what the change touches: the pieces changed or gone, the pieces that run into them or out of them, and the
	// pieces that run into what they ran or run out to (a join of one of them may go to another)
	std::unordered_set<int64_t> around;
	auto add_around = [&](int64_t key) {
		around.insert(key);
		auto p = preds_.find(key);
		if (p != preds_.end()) {
			around.insert(p->second.begin(), p->second.end());
		}
		const int32_t pi = piece_index(key);
		if (pi >= 0) {
			const int64_t nk = pieces[size_t(pi)].next_key;
			if (nk >= 0) {
				around.insert(nk);
				auto p2 = preds_.find(nk);
				if (p2 != preds_.end()) {
					around.insert(p2->second.begin(), p2->second.end());
				}
			}
		}
	};
	std::vector<char> real(chg.size(), 0);
	std::unordered_set<int64_t> chg_keys;
	for (size_t i = 0; i < chg.size(); ++i) {
		const int32_t pi = piece_index(chg[i].key);
		if (pi < 0) {
			real[i] = 1;
			chg_keys.insert(chg[i].key);
		} else if (!same_piece(pieces[size_t(pi)], chg[i])) {
			real[i] = 1;
			chg_keys.insert(chg[i].key);
			add_around(chg[i].key);
		}
	}
	std::vector<int64_t> removed; // keys really there
	for (int64_t k : rem) {
		if (piece_index(k) >= 0) {
			add_around(k);
			removed.push_back(k);
		}
	}
	ph_mark(0, ph_t);
	// ---- 2. the table: fields changed in place, new pieces appended, gone pieces unindexed (their slots go below)
	std::vector<int32_t> gone_idx;
	auto pred_erase = [&](int64_t next, int64_t key) {
		auto p = preds_.find(next);
		if (p == preds_.end()) {
			return;
		}
		auto &v = p->second;
		v.erase(std::remove(v.begin(), v.end(), key), v.end());
		if (v.empty()) {
			preds_.erase(p);
		}
	};
	for (int64_t k : removed) {
		const int32_t pi = piece_index(k);
		if (pieces[size_t(pi)].next_key >= 0) {
			pred_erase(pieces[size_t(pi)].next_key, k);
		}
		pidx_.erase(k);
		gone_idx.push_back(pi);
	}
	for (size_t i = 0; i < chg.size(); ++i) {
		const int32_t pi = piece_index(chg[i].key);
		log_piece(chg[i].key);
		if (pi < 0) {
			Piece P = chg[i];
			P.line = -1;
			P.off = 0;
			pidx_[P.key] = int32_t(pieces.size());
			pieces.push_back(P);
			if (P.next_key >= 0) {
				preds_[P.next_key].push_back(P.key);
			}
		} else if (real[i]) {
			Piece &O = pieces[size_t(pi)];
			if (O.next_key != chg[i].next_key) {
				if (O.next_key >= 0) {
					pred_erase(O.next_key, O.key);
				}
				if (chg[i].next_key >= 0) {
					preds_[chg[i].next_key].push_back(O.key);
				}
			}
			O.length = chg[i].length;
			O.speed = chg[i].speed;
			O.next_key = chg[i].next_key;
			O.end = chg[i].end;
			O.shape = chg[i].shape;
			O.stopped = chg[i].stopped;
		}
	}
	for (size_t i = 0; i < chg.size(); ++i) {
		if (real[i]) {
			add_around(chg[i].key);
		}
	}
	ph_mark(1, ph_t);
	// ---- 3. the lines to make again
	std::vector<char> freed(lines.size(), 0);
	std::vector<int32_t> freed_ids;
	for (int64_t k : around) {
		const int32_t pi = piece_index(k);
		if (pi < 0) {
			continue;
		}
		const int32_t li = pieces[size_t(pi)].line;
		if (li >= 0 && !freed[size_t(li)]) {
			freed[size_t(li)] = 1;
			freed_ids.push_back(li);
		}
	}
	for (int32_t pi : gone_idx) {
		const int32_t li = pieces[size_t(pi)].line;
		if (li >= 0 && !freed[size_t(li)]) {
			freed[size_t(li)] = 1;
			freed_ids.push_back(li);
		}
	}
	std::sort(freed_ids.begin(), freed_ids.end());
	// Preserve old line piece-key domain for future queued EV_REBUILD events before recycling piece indices.
	if (!freed_ids.empty()) {
		for (auto it = events_.upper_bound(tick); it != events_.end(); ++it) {
			for (Event &ev : it->second) {
				if (ev.kind != EV_REBUILD || !ev.snap_pieces.empty()) {
					continue;
				}
				const int32_t li = line_of_piece(ev.piece);
				if (li < 0 || !freed[size_t(li)]) {
					continue;
				}
				const Line &old = lines[size_t(li)];
				ev.snap_pieces.reserve(old.pieces.size());
				for (int32_t pi : old.pieces) {
					ev.snap_pieces.push_back(pieces[size_t(pi)].key);
				}
				std::sort(ev.snap_pieces.begin(), ev.snap_pieces.end());
			}
		}
	}
	// their items as the engine holds them (SnapItem: piece key and place in it)
	std::unordered_set<int64_t> fp(fresh_pieces.begin(), fresh_pieces.end());
	std::unordered_set<uint64_t> fu;
	for (const SnapItem &s : fresh) {
		fu.insert(s.uid);
	}
	std::vector<SnapItem> kept;
	{
		std::vector<int32_t> pl;
		for (int32_t li : freed_ids) {
			const Line &L = lines[size_t(li)];
			line_places(L, pl);
			for (size_t i = 0; i < pl.size(); ++i) {
				const int32_t pi = piece_at(L, pl[i]);
				if (pi < 0) {
					continue;
				}
				const Piece &P = pieces[size_t(pi)];
				if (piece_index(P.key) != pi || fp.count(P.key)) {
					continue; // (a piece that is gone, or whose items come from `fresh`)
				}
				const Item &it = L.items[size_t(L.head) + i];
				if (fu.count(it.uid)) {
					continue;
				}
				SnapItem s;
				s.piece = P.key;
				s.pos = pl[i] - P.off;
				s.uid = it.uid;
				s.kind = it.kind;
				s.stack = it.stack;
				s.spoil_tick = it.spoil_tick;
				if (i > 0 && it.observed_gap > 0 && it.observed_gap < GAP &&
						obs_gap_shape_ok(P.shape) &&
						piece_at(L, pl[i - 1]) == pi && pl[i] - pl[i - 1] == it.observed_gap &&
						!fu.count(L.items[size_t(L.head) + i - 1].uid)) {
					s.observed_gap = it.observed_gap;
				}
				kept.push_back(s);
			}
		}
	}
	// Invalidate crossing provenance (put_tick / from_line) on untouched neighbor lines pointing to freed line IDs.
	if (!freed_ids.empty()) {
		std::unordered_set<int32_t> nbrs;
		auto note_nbr = [&](int32_t x) {
			if (x >= 0 && size_t(x) < lines.size() && !freed[size_t(x)]) {
				nbrs.insert(x);
			}
		};
		for (int32_t li : freed_ids) {
			const Line &L = lines[size_t(li)];
			note_nbr(L.next_line);
			for (int32_t x : L.feeders) {
				note_nbr(x);
			}
			for (int32_t x : L.jlinks) {
				note_nbr(x);
			}
			for (int32_t x : L.wakes) {
				note_nbr(x);
			}
		}
		for (int32_t ni : nbrs) {
			Line &N = lines[size_t(ni)];
			for (size_t q = size_t(std::max(N.head, int32_t(0))); q < N.items.size(); ++q) {
				Item &it = N.items[q];
				if (it.from_line >= 0 && size_t(it.from_line) < freed.size() && freed[size_t(it.from_line)]) {
					it.from_line = -1;
					it.put_tick = -1;
				}
			}
		}
	}
	// the old lines emptied
	for (int32_t li : freed_ids) {
		Line &L = lines[size_t(li)];
		for (size_t q = size_t(std::max(L.head, int32_t(0))); q < L.items.size(); ++q) {
			owner_erase(L.items[q].uid, li);
		}
		const int32_t old_next = L.next_line;
		(void)old_next;
		Line E;
		E.id = li;
		E.awake = false;
		E.end = END_DEAD;
		L = std::move(E);
	}
	// gone slots out of the piece table (the last piece into each hole; its line, when untouched, told its new index)
	std::sort(gone_idx.begin(), gone_idx.end(), std::greater<int32_t>());
	for (int32_t r : gone_idx) {
		const int32_t last = int32_t(pieces.size()) - 1;
		if (r != last) {
			Piece moved = pieces[size_t(last)];
			pieces[size_t(r)] = moved;
			pidx_[moved.key] = r;
			log_piece(moved.key);
			if (moved.line >= 0 && !freed[size_t(moved.line)]) {
				for (int32_t &q : lines[size_t(moved.line)].pieces) {
					if (q == last) {
						q = r;
						break;
					}
				}
			}
		}
		pieces.pop_back();
	}
	ph_mark(2, ph_t);
	// ---- 4. the freed lines' pieces and the new ones stitched (stitch() on a subset)
	const int32_t n = int32_t(pieces.size());
	std::vector<int32_t> fset;
	for (int32_t i = 0; i < n; ++i) {
		const int32_t li = pieces[size_t(i)].line;
		if (li < 0 || freed[size_t(li)]) {
			pieces[size_t(i)].line = -1;
			pieces[size_t(i)].off = 0;
			fset.push_back(i);
		}
	}
	auto inF = [&](int32_t i) { return i >= 0 && pieces[size_t(i)].line == -1; };
	std::unordered_map<int32_t, int32_t> prevm; // piece index -> the piece that joins it
	std::vector<int32_t> nxtv(fset.size(), -1);
	std::unordered_map<int32_t, size_t> fpos;
	for (size_t q = 0; q < fset.size(); ++q) {
		fpos[fset[q]] = q;
	}
	bool conflict = false;
	for (size_t q = 0; q < fset.size(); ++q) {
		const int32_t i = fset[q];
		const int32_t j = piece_index(pieces[size_t(i)].next_key);
		if (pieces[size_t(i)].next_key >= 0 && j >= 0 && j != i) {
			nxtv[q] = j;
		}
	}
	for (size_t q = 0; q < fset.size(); ++q) {
		const int32_t j = fset[q];
		auto pr = preds_.find(pieces[size_t(j)].key);
		if (pr == preds_.end()) {
			continue;
		}
		int32_t best = -1;
		for (int64_t pk : pr->second) {
			const int32_t i = piece_index(pk);
			if (i < 0 || i == j || line_ends_between(pieces[size_t(i)], pieces[size_t(j)])) {
				continue;
			}
			if (best < 0 || pieces[size_t(i)].key < pieces[size_t(best)].key) {
				best = i;
			}
		}
		if (best >= 0) {
			if (!inF(best)) {
				conflict = true; // (the lowest-keyed piece that may join is outside the set: it was too small)
			} else {
				prevm[j] = best;
			}
		}
	}
	// a piece of the set running into a piece outside it that has no joiner and could take it: the same
	for (size_t q = 0; q < fset.size() && !conflict; ++q) {
		const int32_t j = nxtv[q];
		if (j >= 0 && !inF(j) && !line_ends_between(pieces[size_t(fset[q])], pieces[size_t(j)])) {
			const Line &M = lines[size_t(pieces[size_t(j)].line)];
			if (!M.pieces.empty() && M.pieces.back() == j) {
				conflict = true;
			}
		}
	}
	if (conflict) {
		// not what the plan's closure says can happen: make the whole engine again (undoing nothing: the table is changed)
		std::vector<SnapItem> items = kept;
		items.insert(items.end(), fresh.begin(), fresh.end());
		// the lines not freed keep their items
		std::vector<int32_t> pl;
		for (const Line &L : lines) {
			if (L.pieces.empty() || (size_t(L.id) < freed.size() && freed[size_t(L.id)])) {
				continue;
			}
			line_places(L, pl);
			for (size_t i = 0; i < pl.size(); ++i) {
				const int32_t pi = piece_at(L, pl[i]);
				if (pi < 0) {
					continue;
				}
				const Item &it = L.items[size_t(L.head) + i];
				if (fp.count(pieces[size_t(pi)].key) || fu.count(it.uid)) {
					continue;
				}
				SnapItem s;
				s.piece = pieces[size_t(pi)].key;
				s.pos = pl[i] - pieces[size_t(pi)].off;
				s.uid = it.uid;
				s.kind = it.kind;
				s.stack = it.stack;
				s.spoil_tick = it.spoil_tick;
				if (i > 0 && it.observed_gap > 0 && it.observed_gap < GAP &&
						obs_gap_shape_ok(pieces[size_t(pi)].shape) &&
						piece_at(L, pl[i - 1]) == pi && pl[i] - pl[i - 1] == it.observed_gap &&
						!fu.count(L.items[size_t(L.head) + i - 1].uid)) {
					s.observed_gap = it.observed_gap;
				}
				items.push_back(s);
			}
		}
		std::vector<Piece> table = pieces;
		stats.patch_fallbacks++;
		const int64_t fb = stats.patch_fallbacks;
		build(table, items, tick);
		stats.patch_fallbacks = fb;
		return 1;
	}
	auto joined = [&](size_t q) {
		const int32_t j = nxtv[q];
		if (j < 0 || !inF(j)) {
			return false;
		}
		auto it = prevm.find(j);
		return it != prevm.end() && it->second == fset[q];
	};
	// ids: the freed ones first, then new
	size_t next_id = 0;
	std::vector<int32_t> made;
	auto make_line = [&](int32_t front) {
		Line L;
		const int32_t id = next_id < freed_ids.size() ? freed_ids[next_id] : int32_t(lines.size());
		++next_id;
		L.id = id;
		int32_t k = front;
		int32_t off = 0;
		while (k >= 0 && pieces[size_t(k)].line < 0) {
			pieces[size_t(k)].line = id;
			pieces[size_t(k)].off = off;
			off += pieces[size_t(k)].length;
			if (pieces[size_t(k)].stopped) {
				L.stopped_count++;
			}
			if (pieces[size_t(k)].unread_ext) {
				L.unread_ext_count++;
			}
			L.pieces.push_back(k);
			auto it = prevm.find(k);
			k = it == prevm.end() ? -1 : it->second;
		}
		L.length = off;
		L.speed = pieces[size_t(front)].speed;
		if (size_t(id) < lines.size()) {
			lines[size_t(id)] = std::move(L);
		} else {
			lines.push_back(std::move(L));
		}
		made.push_back(id);
	};
	// (pieces placed so far have line >= 0; the set's members not yet placed still -1)
	std::vector<int32_t> by_key = fset;
	std::sort(by_key.begin(), by_key.end(), [&](int32_t a, int32_t b) { return pieces[size_t(a)].key < pieces[size_t(b)].key; });
	{
		std::vector<int32_t> fronts;
		for (int32_t i : by_key) {
			if (!joined(fpos[i])) {
				fronts.push_back(i);
			}
		}
		for (int32_t i : fronts) {
			make_line(i);
		}
		for (int32_t i : by_key) {
			if (pieces[size_t(i)].line < 0) {
				make_line(i); // (closed rings: cut at their lowest-keyed piece)
			}
		}
	}
	// freed ids no new line took stay empty (line with no pieces); their records are dropped by the drawing's relay
	for (size_t q = next_id; q < freed_ids.size(); ++q) {
		stats.patch_freed++;
	}
	freed.resize(lines.size(), 0);
	ph_mark(3, ph_t);
	// ---- 5. links of every line to the next (cheap: the lines, not their items)
	std::vector<int32_t> old_next(lines.size(), -2);
	for (size_t li = 0; li < lines.size(); ++li) {
		old_next[li] = lines[li].next_line;
	}
	for (Line &L : lines) {
		L.feeders.clear();
	}
	for (Line &L : lines) {
		if (L.pieces.empty()) {
			L.next_line = -1;
			L.end = END_DEAD;
			L.fill = false;
			continue;
		}
		const Piece &f = pieces[size_t(L.pieces.front())];
		const int32_t j = f.next_key >= 0 ? piece_index(f.next_key) : -1;
		if (j >= 0 && j != L.pieces.front()) {
			L.end = END_NEXT;
			L.next_line = pieces[size_t(j)].line;
		} else {
			L.end = f.end == END_NEXT ? END_DEAD : f.end;
			L.next_line = -1;
		}
	}
	for (Line &L : lines) {
		if (L.next_line >= 0) {
			lines[size_t(L.next_line)].feeders.push_back(L.id);
		}
	}
	for (Line &L : lines) {
		if (L.pieces.empty()) {
			continue;
		}
		const Piece &b = pieces[size_t(L.pieces.back())];
		L.fill = b.shape == SHAPE_LOADER && L.feeders.empty() && L.pieces.size() >= 2 && b.speed == L.speed &&
				pieces[size_t(L.pieces[L.pieces.size() - 2])].speed == L.speed;
		L.sink_loader = L.end == END_SINK && !L.pieces.empty() &&
				pieces[size_t(L.pieces.front())].shape == SHAPE_LOADER;
	}
	ph_mark(4, ph_t);
	// ---- 6. the rewind window emptied (as build()), the new lines born, the items put in
	tick_ = tick;
	{
		auto rr0 = std::chrono::steady_clock::now();
		reset_ring();
		stats.ph_us[11] += int64_t(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - rr0).count());
	}
	fronts_.assign(lines.size(), nullptr);
	high_tick_ = tick;
	mark_tick_ = tick;
	for (int32_t li : freed_ids) {
		mark_dirty(li, tick);
	}
	std::vector<char> is_new(lines.size(), 0);
	for (int32_t id : made) {
		is_new[size_t(id)] = 1;
		lines[size_t(id)].born = tick;
		mark_dirty(id, tick);
	}
	// items by line: the freed lines' (kept) and the fresh ones on the new lines (deduplicated by non-zero UID)
	std::unordered_map<int32_t, std::vector<std::pair<int32_t, Item>>> per;
	std::unordered_set<uint64_t> placed_uids;
	auto add_item = [&](const SnapItem &s) {
		const int32_t pi = piece_index(s.piece);
		if (pi < 0 || pieces[size_t(pi)].line < 0 || !is_new[size_t(pieces[size_t(pi)].line)]) {
			return;
		}
		if (is_auth_uid(s.uid) && !placed_uids.insert(s.uid).second) {
			return;
		}
		Item it;
		it.uid = s.uid;
		it.kind = s.kind;
		it.stack = s.stack;
		it.observed_gap = s.observed_gap;
		it.spoil_tick = s.spoil_tick;
		per[pieces[size_t(pi)].line].push_back({ pieces[size_t(pi)].off + s.pos, it });
	};
	for (const SnapItem &s : kept) {
		add_item(s);
	}
	std::vector<char> stolen(lines.size(), 0);
	for (const SnapItem &s : fresh) {
		const int32_t pi = piece_index(s.piece);
		if (pi < 0 || pieces[size_t(pi)].line < 0 || !is_new[size_t(pieces[size_t(pi)].line)]) {
			continue;
		}
		if (is_auth_uid(s.uid) && placed_uids.count(s.uid)) {
			continue;
		}
		// an id the game names here that an untouched line still has elsewhere: that copy goes
		scan_site_ = 6;
		const int32_t other = find_uid(s.uid);
		scan_site_ = 0;
		if (other >= 0 && !is_new[size_t(other)]) {
			Line &M = lines[size_t(other)];
			if (erase_local(M, s.uid)) {
				M.ledger.out_rebuild++;
				M.awake = true;
				stolen[size_t(other)] = 1;
				stats.patch_steals++;
			}
		}
		add_item(s);
	}
	for (int32_t id : made) {
		Line &L = lines[size_t(id)];
		auto it = per.find(id);
		std::vector<int32_t> pl;
		std::vector<Item> its;
		if (it != per.end()) {
			auto &v = it->second;
			std::stable_sort(v.begin(), v.end(), [](const std::pair<int32_t, Item> &a, const std::pair<int32_t, Item> &b) {
				return a.first < b.first || (a.first == b.first && a.second.uid < b.second.uid);
			});
			for (auto &p : v) {
				pl.push_back(p.first);
				its.push_back(p.second);
			}
		}
		set_items(L, pl, its);
		L.ledger = Ledger();
		L.ledger.in_rebuild = L.count();
	}
	ph_mark(5, ph_t);
	// fresh pieces on lines that were not made again: their items set as a read does (EV_PIECE_SET)
	{
		std::unordered_map<int64_t, std::vector<SnapItem>> by_piece;
		for (const SnapItem &s : fresh) {
			by_piece[s.piece].push_back(s);
		}
		for (int64_t k : fresh_pieces) {
			const int32_t pi = piece_index(k);
			if (pi < 0 || pieces[size_t(pi)].line < 0 || is_new[size_t(pieces[size_t(pi)].line)]) {
				continue;
			}
			Event e;
			e.kind = EV_PIECE_SET;
			e.tick = tick;
			e.piece = k;
			auto it = by_piece.find(k);
			if (it != by_piece.end()) {
				e.snap = it->second;
			}
			apply_after(e, tick);
			stats.patch_sets++;
		}
	}
	mark_tick_ = -1;
	ph_mark(6, ph_t);
	topo_gen_++;
	resolve_junctions();
	if (patch_prune && !events_.empty()) {
		while (!events_.empty() && events_.begin()->first <= tick) {
			stats.patch_events_pruned += int64_t(events_.begin()->second.size());
			events_.erase(events_.begin());
		}
		auto touched_line = [&](int32_t li) -> bool {
			return li >= 0 && size_t(li) < lines.size() &&
					((size_t(li) < freed.size() && freed[size_t(li)]) || is_new[size_t(li)] || stolen[size_t(li)]);
		};
		auto ev_stale = [&](const Event &ev) -> bool {
			if (ev.kind == EV_SINK) {
				const int32_t li = ev.piece >= 0 ? line_of_piece(ev.piece) : -1;
				if (li < 0 || lines[size_t(li)].end != END_SINK) {
					return true;
				}
				return (ev.flags & EVF_WIRE) != 0 && touched_line(li);
			}
			if (ev.kind == EV_SIDE_BITS) {
				auto sit = side_idx_.find(ev.piece);
				if (sit == side_idx_.end()) {
					return true;
				}
				if ((ev.flags & EVF_WIRE) != 0) {
					const SplitSide &S = sides[size_t(sit->second)];
					for (int32_t x : { S.in_line[0], S.in_line[1], S.out_line[0], S.out_line[1] }) {
						if (touched_line(x)) {
							return true;
						}
					}
				}
				return false;
			}
			if ((ev.flags & EVF_WIRE) == 0) {
				return false;
			}
			// Keep piece-local EV_PUT events on surviving pieces that were neither removed,
			// structurally changed, nor replaced by fresh_pieces (e.g. a line merged with a new
			// tail piece entering view after rewind).
			const bool keep_piece_local_put = patch_prune_piece_local && ev.kind == EV_PUT &&
					ev.piece >= 0 && ev.source_piece < 0 &&
					!fp.count(ev.piece) && !chg_keys.count(ev.piece);
			if (ev.piece >= 0) {
				const int32_t pli = line_of_piece(ev.piece);
				if (pli < 0 || (!keep_piece_local_put && touched_line(pli))) {
					return true;
				}
			}
			if (ev.source_piece >= 0) {
				const int32_t sli = line_of_piece(ev.source_piece);
				if (sli < 0 || touched_line(sli)) {
					return true;
				}
			}
			if (ev.uid != 0) {
				if (fu.count(ev.uid)) {
					return true;
				}
				const int32_t uli = find_uid(ev.uid);
				if (uli >= 0 ? touched_line(uli) : (ev.kind == EV_TAKE)) {
					return true;
				}
			}
			for (size_t ui = 0; ui < ev.uids.size(); ++ui) {
				const uint64_t u = ev.uids[ui];
				if (u == 0) {
					continue;
				}
				if (fu.count(u)) {
					return true;
				}
				const int32_t uli = find_uid(u);
				if (uli >= 0 ? touched_line(uli) : (ui == 0 && (ev.kind == EV_RELABEL || ev.kind == EV_RENAME || ev.kind == EV_NAMED))) {
					return true;
				}
			}
			for (const SnapItem &s : ev.snap) {
				if (s.uid != 0) {
					if (fu.count(s.uid)) {
						return true;
					}
					const int32_t suli = find_uid(s.uid);
					if (suli >= 0 && touched_line(suli)) {
						return true;
					}
				}
				if (s.piece >= 0) {
					const int32_t spi = line_of_piece(s.piece);
					if (spi < 0 || touched_line(spi)) {
						return true;
					}
				}
			}
			for (int64_t pk : ev.snap_pieces) {
				const int32_t pkli = line_of_piece(pk);
				if (pkli < 0 || touched_line(pkli)) {
					return true;
				}
			}
			return false;
		};
		for (auto it = events_.begin(); it != events_.end();) {
			auto &vec = it->second;
			const size_t before = vec.size();
			vec.erase(std::remove_if(vec.begin(), vec.end(), ev_stale), vec.end());
			stats.patch_events_pruned += int64_t(before - vec.size());
			if (vec.empty()) {
				it = events_.erase(it);
			} else {
				for (Event &ev : vec) {
					if (ev.hit0 >= 0 && (size_t(ev.hit0) >= lines.size() || touched_line(ev.hit0))) {
						ev.hit0 = -1;
					}
					if (ev.hit1 >= 0 && (size_t(ev.hit1) >= lines.size() || touched_line(ev.hit1))) {
						ev.hit1 = -1;
					} else if (ev.hit1 == -3) {
						ev.hit1 = -1;
					}
				}
				++it;
			}
		}
	}
	ph_mark(7, ph_t);
	make_order();
	ph_mark(8, ph_t);
	make_wakes();
	ph_mark(9, ph_t);
	for (int32_t id : made) {
		Line &L = lines[size_t(id)];
		L.awake = true;
		lines[size_t(id)].awake = true;
		for (int32_t f : L.wakes) {
			lines[size_t(f)].awake = true;
		}
		for (int32_t f : L.jlinks) {
			lines[size_t(f)].awake = true;
		}
		if (L.next_line >= 0) {
			lines[size_t(L.next_line)].awake = true;
		}
	}
	for (size_t li = 0; li < old_next.size() && li < lines.size(); ++li) {
		if (old_next[li] != lines[li].next_line && old_next[li] != -2) {
			lines[li].awake = true;
		}
	}
	ph_mark(10, ph_t);
	int32_t kept_lines = 0;
	for (const Line &L : lines) {
		kept_lines += (!L.pieces.empty() && L.born != tick) ? 1 : 0;
	}
	stats.patches++;
	stats.patch_made += int64_t(made.size());
	stats.patch_kept += kept_lines;
	if (det_cfg.on()) {
		bp_verify_asks_.clear();
		for (int32_t id : made) {
			if (det_cfg.bp_on()) {
				propagate_upstream_change(id, tick_, VREASON_TOPOLOGY_CHANGE);
			}
		}
		for (SplitSide &S : sides) {
			bool touched_side = false;
			for (int h = 0; h < 2; ++h) {
				if ((S.in_line[h] >= 0 && is_new[size_t(S.in_line[h])]) ||
						(S.out_line[h] >= 0 && is_new[size_t(S.out_line[h])])) {
					touched_side = true;
				}
			}
			if (touched_side) {
				if (S.pred.last_verify_reason != VREASON_CHUNK_ENTER) {
					invalidate_side_confidence(S, tick_, VREASON_TOPOLOGY_CHANGE, false);
				} else {
					S.pred.topo_gen = topo_gen_;
				}
			}
		}
	}
	recompute_min_spoil();
	check_invariants_if_enabled();
	return 0;
}

uint64_t Engine::canon_hash() const {
	std::vector<int32_t> ids;
	for (const Line &L : lines) {
		if (!L.pieces.empty()) {
			ids.push_back(L.id);
		}
	}
	std::sort(ids.begin(), ids.end(), [&](int32_t a, int32_t b) {
		return pieces[size_t(lines[size_t(a)].pieces.front())].key < pieces[size_t(lines[size_t(b)].pieces.front())].key;
	});
	uint64_t h = 1469598103934665603ULL;
	auto mix = [&h](uint64_t v) {
		for (int i = 0; i < 8; ++i) {
			h ^= (v >> (i * 8)) & 0xff;
			h *= 1099511628211ULL;
		}
	};
	mix(uint64_t(tick_));
	std::vector<int32_t> pl;
	for (int32_t id : ids) {
		const Line &L = lines[size_t(id)];
		mix(uint64_t(pieces[size_t(L.pieces.front())].key));
		mix(uint64_t(L.pieces.size()));
		for (int32_t pi : L.pieces) {
			mix(uint64_t(pieces[size_t(pi)].key));
			mix(uint64_t(uint32_t(pieces[size_t(pi)].length)));
		}
		mix(uint64_t(L.end));
		mix(L.next_line >= 0 && !lines[size_t(L.next_line)].pieces.empty() ?
						uint64_t(pieces[size_t(lines[size_t(L.next_line)].pieces.front())].key) : 0);
		mix(uint64_t(L.count()));
		line_places(L, pl);
		for (size_t i = 0; i < pl.size(); ++i) {
			const Item &it = L.items[size_t(L.head) + i];
			mix(it.uid);
			mix(uint64_t(uint32_t(pl[i])));
			mix(uint64_t(uint32_t(it.kind)) | (uint64_t(uint32_t(it.stack)) << 32));
			if (it.spoil_tick > 0) {
				mix(uint64_t(it.spoil_tick));
			}
		}
	}
	return h;
}

// ------------------------------------------------------------------ junctions (M2)

void Engine::set_junctions(const std::vector<Junction> &js) {
	junc_ = js;
	topo_gen_++;
	resolve_junctions();
	make_order();
	make_wakes();
}

int32_t Engine::side_index(int64_t unit, int side) const {
	auto it = side_idx_.find(unit * 2 + (side & 1));
	return it == side_idx_.end() ? -1 : it->second;
}

int32_t Engine::join_index(int64_t side_key) const {
	auto it = join_idx_.find(side_key);
	return it == join_idx_.end() ? -1 : it->second;
}

static int64_t fate_end(const Fate &f, int64_t window) {
	if (f.expire > 0) {
		return f.expire;
	}
	const int64_t start = std::max(f.at, f.not_before);
	return start > INT64_MAX - window ? INT64_MAX : start + window;
}

void Engine::wake_schedule(int64_t t, int32_t li) {
	if (li < 0) {
		return;
	}
	auto range = wake_at_.equal_range(t);
	for (auto it = range.first; it != range.second; ++it) {
		if (it->second == li) {
			return;
		}
	}
	wake_at_.insert({ t, li });
}

void Engine::schedule_fate(int32_t input, const Fate &f, bool is_join) {
	if (f.not_before > 0 && f.not_before < INT64_MAX) {
		wake_schedule(f.not_before + 1, input);
	}
	if (f.at >= 0) {
		wake_schedule(f.at, input);
	}
	// A forced output can be blocked while the alternate is free. Neither output
	// has to move when the restriction expires, so no neighbour will wake us.
	const int64_t end = fate_end(f, window_);
	if (!is_join && f.out >= 0 && end < INT64_MAX) {
		wake_schedule(end + 1, input);
	}
}

void Engine::resolve_junctions() {
	// Corrections survive by junction key, but a rebuild or patch can recycle line IDs.
	// Reindex their timers, including ticks still reachable during rollback.
	wake_at_.clear();
	auto restore_timers = [&](int32_t input, const std::vector<Hold> &holds, const std::vector<Fate> &fates, bool join) {
		for (const Hold &h : holds) {
			if (h.until < INT64_MAX) {
				wake_schedule(h.until + 1, input);
			}
		}
		for (const Fate &f : fates) {
			schedule_fate(input, f, join);
		}
	};
	std::vector<SplitSide> old_sides;
	old_sides.swap(sides);
	std::vector<SideJoin> old_joins;
	old_joins.swap(joins);
	std::unordered_map<int64_t, int32_t> old_sidx, old_jidx;
	old_sidx.swap(side_idx_);
	old_jidx.swap(join_idx_);
	// every line's end as its pieces say (an earlier record's END_SPLIT / END_SIDE undone)
	for (Line &L : lines) {
		L.jn = -1;
		L.jn_half = 0;
		if (L.next_line >= 0) {
			L.end = END_NEXT;
		} else if (!L.pieces.empty()) {
			const uint8_t e = pieces[size_t(L.pieces.front())].end;
			L.end = e == END_NEXT ? END_DEAD : e;
		}
	}
	// a line whose front piece is `key` and ends there (no next)
	auto front_line = [&](int64_t key) -> int32_t {
		const int32_t pi = piece_index(key);
		if (pi < 0 || pieces[size_t(pi)].line < 0) {
			return -1;
		}
		const Line &L = lines[size_t(pieces[size_t(pi)].line)];
		return (L.pieces.front() == pi && L.next_line < 0 && L.jn < 0) ? L.id : -1;
	};
	for (const Junction &j : junc_) {
		if (j.type == 1) {
			const int64_t sk = j.unit * 2 + (j.side & 1);
			if (side_idx_.count(sk)) {
				continue;
			}
			SplitSide S;
			S.unit = j.unit;
			S.side = j.side & 1;
			S.in_prio = j.in_prio;
			S.out_prio = j.out_prio;
			S.filter = j.filter;
			S.mode = j.mode;
			for (int h = 0; h < 2; ++h) {
				S.in_key[h] = j.in_key[h];
				S.out_key[h] = j.out_key[h];
				S.in_line[h] = front_line(j.in_key[h]);
				const int32_t pi = piece_index(j.out_key[h]);
				if (pi >= 0 && pieces[size_t(pi)].line >= 0 && lines[size_t(pieces[size_t(pi)].line)].pieces.back() == pi) {
					S.out_line[h] = pieces[size_t(pi)].line;
				}
			}
			auto o = old_sidx.find(sk);
			if (o != old_sidx.end()) {
				const SplitSide &P = old_sides[size_t(o->second)];
				if (P.in_key[0] == S.in_key[0] && P.in_key[1] == S.in_key[1] && P.out_key[0] == S.out_key[0] &&
						P.out_key[1] == S.out_key[1]) {
					S.out_turn = P.out_turn;
					S.last_in = P.last_in;
					S.taught = P.taught;
					S.packed_front[0] = P.packed_front[0];
					S.packed_front[1] = P.packed_front[1];
					S.front_removed[0] = P.front_removed[0];
					S.front_removed[1] = P.front_removed[1];
					S.fates = P.fates;
					S.holds[0] = P.holds[0];
					S.holds[1] = P.holds[1];
					S.crossings = P.crossings;
					S.fates_applied = P.fates_applied;
					S.holds_applied = P.holds_applied;
					S.last_fate_tick = P.last_fate_tick;
					if (det_cfg.on()) {
						S.pred = P.pred;
						const bool line_changed = (S.in_line[0] != P.in_line[0] || S.in_line[1] != P.in_line[1] ||
								S.out_line[0] != P.out_line[0] || S.out_line[1] != P.out_line[1]);
						if (S.in_prio != P.in_prio || S.out_prio != P.out_prio) {
							invalidate_side_confidence(S, tick_, VREASON_PRIO_CHANGE, false);
						} else if (S.filter != P.filter) {
							invalidate_side_confidence(S, tick_, VREASON_FILTER_CHANGE, false);
						} else if (S.mode != P.mode || line_changed) {
							invalidate_side_confidence(S, tick_, VREASON_TOPOLOGY_CHANGE, false);
						} else {
							S.pred.topo_gen = topo_gen_;
						}
					}
				} else if (det_cfg.on()) {
					S.pred.last_verify_reason = VREASON_TOPOLOGY_CHANGE;
					S.pred.topo_gen = topo_gen_;
					S.pred.confidence = CONF_UNKNOWN;
					S.pred.possible_states = 0x0Fu;
				}
			} else if (det_cfg.on()) {
				S.pred.last_verify_reason = VREASON_CHUNK_ENTER;
				S.pred.topo_gen = topo_gen_;
				S.pred.confidence = CONF_UNKNOWN;
				S.pred.possible_states = 0x0Fu;
			}
			const int32_t idx = int32_t(sides.size());
			for (int h = 0; h < 2; ++h) {
				if (S.in_line[h] >= 0) {
					Line &L = lines[size_t(S.in_line[h])];
					L.end = END_SPLIT;
					L.jn = idx;
					L.jn_half = uint8_t(h);
					restore_timers(L.id, S.holds[h], S.fates, false);
				}
			}
			side_idx_[sk] = idx;
			sides.push_back(std::move(S));
		} else if (j.type == 2) {
			if (join_idx_.count(j.side_key)) {
				continue;
			}
			const int32_t li = front_line(j.side_key);
			const int32_t mp = piece_index(j.main_key);
			if (li < 0 || mp < 0 || pieces[size_t(mp)].line < 0 || pieces[size_t(mp)].line == li) {
				continue;
			}
			SideJoin J;
			J.side_key = j.side_key;
			J.main_key = j.main_key;
			J.side_line = li;
			J.main_piece = mp;
			J.main_line = pieces[size_t(mp)].line;
			J.n = j.n;
			J.limit = j.limit;
			J.mode = j.mode;
			auto o = old_jidx.find(j.side_key);
			if (o != old_jidx.end() && old_joins[size_t(o->second)].main_key == j.main_key) {
				const SideJoin &P = old_joins[size_t(o->second)];
				J.fates = P.fates;
				J.holds = P.holds;
				restore_timers(li, J.holds, J.fates, true);
				J.joins = P.joins;
				J.fates_applied = P.fates_applied;
				J.holds_applied = P.holds_applied;
				J.contested = P.contested;
			}
			const int32_t idx = int32_t(joins.size());
			Line &L = lines[size_t(li)];
			L.end = END_SIDE;
			L.jn = idx;
			join_idx_[j.side_key] = idx;
			joins.push_back(std::move(J));
		}
	}
	// (map-zoom crash) the rewind window's side saves name a side by its index, and the sides were just made again from
	// the new junction list (another order, some gone): each save is pointed at the same side's new index, or dropped
	// where that side is gone or did not keep its state (a rewind wrote them into the wrong side, or past the end)
	std::vector<int32_t> remap;
	if (!old_sides.empty()) {
		remap.assign(old_sides.size(), -1);
		for (size_t i = 0; i < old_sides.size(); ++i) {
			const SplitSide &P = old_sides[i];
			auto n = side_idx_.find(P.unit * 2 + (P.side & 1));
			if (n == side_idx_.end()) {
				continue;
			}
			const SplitSide &S = sides[size_t(n->second)];
			if (P.in_key[0] == S.in_key[0] && P.in_key[1] == S.in_key[1] && P.out_key[0] == S.out_key[0] &&
					P.out_key[1] == S.out_key[1]) {
				remap[i] = n->second;
			}
		}
		for (TickUndo &u : ring_) {
			size_t w = 0;
			for (size_t r = 0; r < u.ssaves.size(); ++r) {
				SideSave s = u.ssaves[r];
				const int32_t to = (s.side >= 0 && size_t(s.side) < remap.size()) ? remap[size_t(s.side)] : -1;
				if (to < 0) {
					stats.ssaves_dropped++;
					continue;
				}
				s.side = to;
				u.ssaves[w++] = s;
			}
			u.ssaves.resize(w);
		}
	} else {
		for (TickUndo &u : ring_) {
			stats.ssaves_dropped += int64_t(u.ssaves.size());
			u.ssaves.clear();
		}
	}
	mark_audit_heap_dirty();
}

void Engine::make_wakes() {
	comps_dirty_ = true;
	auto add = [](std::vector<int32_t> &v, int32_t x) {
		if (x >= 0 && std::find(v.begin(), v.end(), x) == v.end()) {
			v.push_back(x);
		}
	};
	for (Line &L : lines) {
		L.wakes = L.feeders;
		L.jlinks.clear();
	}
	for (const SplitSide &S : sides) {
		for (int h = 0; h < 2; ++h) {
			const int32_t o = S.out_line[h];
			const int32_t i = S.in_line[h];
			if (o >= 0) {
				add(lines[size_t(o)].wakes, S.in_line[0]);
				add(lines[size_t(o)].wakes, S.in_line[1]);
				add(lines[size_t(o)].jlinks, S.in_line[0]);
				add(lines[size_t(o)].jlinks, S.in_line[1]);
			}
			if (i >= 0) {
				add(lines[size_t(i)].wakes, S.in_line[1 - h]);
				add(lines[size_t(i)].jlinks, S.in_line[1 - h]);
				add(lines[size_t(i)].jlinks, S.out_line[0]);
				add(lines[size_t(i)].jlinks, S.out_line[1]);
			}
		}
	}
	for (const SideJoin &J : joins) {
		add(lines[size_t(J.main_line)].wakes, J.side_line);
		add(lines[size_t(J.main_line)].jlinks, J.side_line);
		add(lines[size_t(J.side_line)].jlinks, J.main_line);
	}
}

void Engine::stitch() {
	std::unordered_map<int64_t, int32_t> &idx = pidx_;
	idx.clear();
	for (size_t i = 0; i < pieces.size(); ++i) {
		idx[pieces[i].key] = int32_t(i);
		pieces[i].line = -1;
		pieces[i].off = 0;
	}
	const int32_t n = int32_t(pieces.size());
	preds_.clear();
	for (int32_t i = 0; i < n; ++i) {
		if (pieces[size_t(i)].next_key >= 0) {
			preds_[pieces[size_t(i)].next_key].push_back(pieces[size_t(i)].key);
		}
	}
	std::vector<int32_t> nxt(n, -1), prev(n, -1);
	for (int32_t i = 0; i < n; ++i) {
		auto it = idx.find(pieces[i].next_key);
		if (pieces[i].next_key >= 0 && it != idx.end() && it->second != i) {
			nxt[i] = it->second;
		}
	}
	// One joining predecessor a piece (the lowest key among those that may join); others hand over.
	for (int32_t i = 0; i < n; ++i) {
		int32_t j = nxt[i];
		if (j < 0 || line_ends_between(pieces[i], pieces[j])) {
			continue;
		}
		if (prev[j] < 0 || pieces[i].key < pieces[prev[j]].key) {
			prev[j] = i;
		}
	}
	auto joined = [&](int32_t i) { return nxt[i] >= 0 && prev[nxt[i]] == i; };
	std::vector<char> cut(n, 0); // a loop's cut: this piece is a line's front though it joins forward
	auto make_line = [&](int32_t front) {
		Line L;
		L.id = int32_t(lines.size());
		int32_t k = front;
		int32_t off = 0;
		while (k >= 0 && pieces[k].line < 0) {
			pieces[k].line = L.id;
			pieces[k].off = off;
			off += pieces[k].length;
			if (pieces[k].stopped) {
				L.stopped_count++;
			}
			if (pieces[k].unread_ext) {
				L.unread_ext_count++;
			}
			L.pieces.push_back(k);
			k = prev[k];
		}
		L.length = off;
		L.speed = pieces[front].speed;
		lines.push_back(L);
	};
	std::vector<int32_t> by_key(n);
	for (int32_t i = 0; i < n; ++i) {
		by_key[i] = i;
	}
	std::sort(by_key.begin(), by_key.end(), [&](int32_t a, int32_t b) { return pieces[a].key < pieces[b].key; });
	for (int32_t i : by_key) {
		if (!joined(i)) {
			make_line(i);
		}
	}
	// What is left are closed rings: cut each at its lowest-keyed piece (the loop rule: change only here).
	for (int32_t i : by_key) {
		if (pieces[i].line < 0) {
			cut[i] = 1;
			make_line(i);
		}
	}
	for (Line &L : lines) {
		const Piece &f = pieces[L.pieces.front()];
		int32_t j = nxt[L.pieces.front()];
		if (j >= 0) {
			L.end = END_NEXT;
			L.next_line = pieces[j].line;
		} else {
			L.end = f.end == END_NEXT ? END_DEAD : f.end;
			L.next_line = -1;
		}
	}
	for (Line &L : lines) {
		if (L.next_line >= 0) {
			lines[L.next_line].feeders.push_back(L.id);
		}
	}
	for (Line &L : lines) {
		const Piece &b = pieces[L.pieces.back()];
		L.fill = b.shape == SHAPE_LOADER && L.feeders.empty() && L.pieces.size() >= 2 && b.speed == L.speed &&
				pieces[L.pieces[L.pieces.size() - 2]].speed == L.speed;
		L.sink_loader = L.end == END_SINK && !L.pieces.empty() &&
				pieces[size_t(L.pieces.front())].shape == SHAPE_LOADER;
	}
}

void Engine::make_order() {
	// A line after the lines its items go on into (predict.py _order): the line it hands over into, the main line it
	// side-loads onto, both outputs of its splitter side; a ring is entered at its lowest line, which then goes last
	// (a line met again while being visited: the cycle is cut there, counted in order_cycles). Side lines are visited
	// first, by main line and then N, so two side lines onto one main lane go lower N first (predict.py wire).
	order.clear();
	comps_dirty_ = true; // (round 14: comp_order_ follows the order)
	const size_t n = lines.size();
	std::vector<uint8_t> state(n, 0); // 0 not seen, 1 being visited, 2 done
	auto downstream = [&](int32_t li, std::vector<int32_t> &out) {
		out.clear();
		const Line &L = lines[size_t(li)];
		if (L.end == END_NEXT && L.next_line >= 0) {
			out.push_back(L.next_line);
		} else if (L.end == END_SIDE && L.jn >= 0) {
			out.push_back(joins[size_t(L.jn)].main_line);
		} else if (L.end == END_SPLIT && L.jn >= 0) {
			for (int h = 0; h < 2; ++h) {
				if (sides[size_t(L.jn)].out_line[h] >= 0) {
					out.push_back(sides[size_t(L.jn)].out_line[h]);
				}
			}
		}
	};
	struct Frame {
		int32_t li;
		size_t next;
		std::vector<int32_t> down;
	};
	std::vector<Frame> stack;
	auto visit = [&](int32_t root) {
		if (state[size_t(root)] != 0) {
			return;
		}
		stack.push_back({ root, 0, {} });
		state[size_t(root)] = 1;
		downstream(root, stack.back().down);
		while (!stack.empty()) {
			Frame &f = stack.back();
			if (f.next < f.down.size()) {
				const int32_t c = f.down[f.next++];
				if (state[size_t(c)] == 0) {
					state[size_t(c)] = 1;
					stack.push_back({ c, 0, {} });
					downstream(c, stack.back().down);
				} else if (state[size_t(c)] == 1) {
					// a cycle: counted when it runs through a junction (a ring of belts alone is M1's ring rule)
					bool junction = false;
					for (size_t q = stack.size(); q-- > 0;) {
						const uint8_t e = lines[size_t(stack[q].li)].end;
						junction = junction || ((e == END_SPLIT || e == END_SIDE) && lines[size_t(stack[q].li)].jn >= 0);
						if (stack[q].li == c) {
							break;
						}
					}
					if (junction) {
						stats.order_cycles++;
					}
				}
				continue;
			}
			state[size_t(f.li)] = 2;
			order.push_back(f.li);
			stack.pop_back();
		}
	};
	std::vector<int32_t> side_roots;
	for (const SideJoin &J : joins) {
		side_roots.push_back(J.side_line);
	}
	std::sort(side_roots.begin(), side_roots.end(), [&](int32_t a, int32_t b) {
		const SideJoin &A = joins[size_t(lines[size_t(a)].jn)], &B = joins[size_t(lines[size_t(b)].jn)];
		if (A.main_line != B.main_line) {
			return A.main_line < B.main_line;
		}
		const int32_t na = pieces[size_t(A.main_piece)].off + A.n, nb = pieces[size_t(B.main_piece)].off + B.n;
		return na != nb ? na < nb : a < b;
	});
	for (int32_t r : side_roots) {
		visit(r);
	}
	for (size_t s = 0; s < n; ++s) {
		if (!lines[s].pieces.empty()) {
			visit(int32_t(s)); // (an id a patch left unused has no pieces and is never stepped)
		}
	}
	for (size_t i = 0; i < order.size(); ++i) {
		lines[order[i]].ord_pos = int32_t(i);
	}
}

int32_t Engine::piece_index(int64_t key) const {
	auto it = pidx_.find(key);
	return it == pidx_.end() ? -1 : it->second;
}

int32_t Engine::line_of_piece(int64_t key) const {
	int32_t i = piece_index(key);
	return i < 0 ? -1 : pieces[i].line;
}

int32_t Engine::piece_at(const Line &L, int32_t d) const {
	// pieces front first, offsets ascending
	int32_t lo = 0, hi = int32_t(L.pieces.size()) - 1, best = -1;
	while (lo <= hi) {
		int32_t m = (lo + hi) / 2;
		if (pieces[L.pieces[m]].off <= d) {
			best = m;
			lo = m + 1;
		} else {
			hi = m - 1;
		}
	}
	return best < 0 ? -1 : L.pieces[best];
}

void Engine::line_places(const Line &L, std::vector<int32_t> &out) const {
	out.clear();
	for (const Block &B : L.blocks) {
		int32_t d = B.place;
		out.push_back(d);
		for (int32_t k = B.start + 1; k < B.start + B.count; ++k) {
			d += L.items[k].gap;
			out.push_back(d);
		}
	}
}

// ------------------------------------------------------------------ undo log (the rewind window)

void Engine::set_window(int32_t w) {
	window_ = std::max(0, w);
	reset_ring();
}

void Engine::reset_ring() {
	ring_.assign(size_t(window_), TickUndo());
	ring_n_ = 0;
	log_tick_ = -1;
	for (Line &L : lines) {
		L.touched = -1;
	}
	for (SplitSide &S : sides) {
		S.touched = -1;
	}
	for (Piece &P : pieces) {
		P.touched = -1;
	}
}

// A scoped rewind takes the group's records out of a tick and the replay writes them again, at the pools' end. The old
// copies stayed until the slot's next tick: a tick replayed fifty times held fifty copies of its lines, megabytes, and as
// each of the window's slots met such a tick sooner or later and kept the memory, Zenith's grew for hours.
// Only once half of a pool is unused, so the moving stays small beside the copying that made it.
void Engine::TickUndo::squeeze_pools() {
	constexpr size_t SMALL = 1024; // entries: below it nothing to gain
	note_peaks();
	size_t live = 0;
	if (ipool.size() > SMALL) {
		for (const ItemsSave &s : isaves) {
			live += s.gap_idx >= 0 ? 0 : size_t(s.i_len);
		}
	}
	if (ipool.size() > SMALL && ipool.size() > live * 2) {
		size_t w = 0; // (records stand in the order of their parts: each moves towards the front)
		for (ItemsSave &s : isaves) {
			if (s.gap_idx >= 0) {
				continue;
			}
			if (size_t(s.i_off) != w) {
				std::copy(ipool.begin() + s.i_off, ipool.begin() + s.i_off + s.i_len, ipool.begin() + ptrdiff_t(w));
				s.i_off = int32_t(w);
			}
			w += size_t(s.i_len);
		}
		ipool.resize(w);
	}
	live = 0;
	if (bpool.size() > SMALL) {
		for (const LineSave &s : saves) {
			live += size_t(s.b_len);
		}
	}
	if (bpool.size() > SMALL && bpool.size() > live * 2) {
		size_t w = 0;
		for (LineSave &s : saves) {
			if (size_t(s.b_off) != w) {
				std::copy(bpool.begin() + s.b_off, bpool.begin() + s.b_off + s.b_len, bpool.begin() + ptrdiff_t(w));
				s.b_off = int32_t(w);
			}
			w += size_t(s.b_len);
		}
		bpool.resize(w);
	}
}

// One large tick (a view loaded, a long line written again and again) must not fix the slot's size for good.
void Engine::TickUndo::give_back() {
	auto fit = [](auto &v, size_t &peak) {
		constexpr size_t KEEP = 65536 / sizeof(v[0]);
		if (v.capacity() > KEEP && v.capacity() / 4 > peak) {
			std::remove_reference_t<decltype(v)> small;
			small.reserve(peak);
			v.swap(small);
		}
		peak = 0;
	};
	fit(saves, peak_saves);
	fit(isaves, peak_isaves);
	fit(bpool, peak_bpool);
	fit(ipool, peak_ipool);
	fit(ssaves, peak_ssaves);
}

int64_t Engine::TickUndo::bytes() const {
	auto of = [](const auto &v) { return int64_t(v.capacity() * sizeof(v[0])); };
	return of(saves) + of(isaves) + of(bpool) + of(ipool) + of(ssaves) + of(psaves) + of(relabels) + of(relabel_lines) + of(idx_writes);
}

int64_t Engine::undo_bytes() const {
	int64_t n = 0;
	for (const TickUndo &u : ring_) {
		n += u.bytes();
	}
	return n;
}

void Engine::touch_piece(int32_t pi) {
	if (pi < 0 || size_t(pi) >= pieces.size()) {
		return;
	}
	Piece &P = pieces[size_t(pi)];
	if (masked_ && P.line >= 0 && size_t(P.line) < mask_.size() && !mask_[size_t(P.line)]) {
		if (!broken_) {
			stats.broken_by[cur_ev_ ? std::min(15, 1 + int(cur_ev_->kind)) : 0]++;
		}
		broken_ = true;
		if (scoped_backup_.has_piece.size() != pieces.size()) {
			scoped_backup_.has_piece.assign(pieces.size(), 0);
		}
		if (!scoped_backup_.has_piece[size_t(pi)]) {
			scoped_backup_.has_piece[size_t(pi)] = 1;
			scoped_backup_.pieces.push_back({ pi, P.stopped, P.unread_ext, P.ext_wall, P.touched });
		}
		return;
	}
	if (log_tick_ < 0 || P.touched == log_tick_) {
		return;
	}
	P.touched = log_tick_;
	TickUndo *u = slot(log_tick_);
	if (u) {
		u->psaves.push_back({ pi, P.stopped, P.unread_ext, P.ext_wall });
	}
}

void Engine::touch_side(SplitSide &S, bool pred_only) {
	const size_t si = size_t(&S - sides.data());
	if (masked_ && !smask_[si]) {
		if (!broken_) {
			stats.broken_by[14]++;
		}
		broken_ = true;
		if (scoped_backup_.has_side.size() != sides.size()) {
			scoped_backup_.has_side.assign(sides.size(), 0);
		}
		if (!scoped_backup_.has_side[si]) {
			scoped_backup_.has_side[si] = 1;
			scoped_backup_.sides.push_back({ int32_t(si), S.out_turn, S.last_in, S.taught, S.touched,
					{ S.packed_front[0], S.packed_front[1] },
					{ S.front_removed[0], S.front_removed[1] },
					S.pred.possible_states, S.pred.pred_mode, S.pred.confidence, S.pred.half_blocked_mask,
					S.pred.visually_equiv, S.pred.last_crossing_tick, S.pred.next_crossing_tick,
					{ S.pred.output_space[0], S.pred.output_space[1] },
					{ S.pred.output_free_tick[0], S.pred.output_free_tick[1] },
					S.pred.last_verified_tick, S.pred.next_audit_tick, S.pred.consec_verified,
					{ S.pred.last_in_crossing_tick[0], S.pred.last_in_crossing_tick[1] }, S.pred.topo_gen });
		}
		return;
	}
	if (log_tick_ < 0) {
		return;
	}
	TickUndo *u = slot(log_tick_);
	if (!u) {
		return;
	}
	if (S.touched == log_tick_) {
		if (!pred_only) {
			for (auto it = u->ssaves.rbegin(); it != u->ssaves.rend(); ++it) {
				if (it->side == int32_t(si)) {
					it->pred_only = false;
					break;
				}
			}
		}
		return;
	}
	S.touched = log_tick_;
	SideSave s;
	s.side = int32_t(si);
	s.pred_only = pred_only;
	s.out_turn = S.out_turn;
	s.last_in = S.last_in;
	s.taught = S.taught;
	s.packed_front[0] = S.packed_front[0];
	s.packed_front[1] = S.packed_front[1];
	s.front_removed[0] = S.front_removed[0];
	s.front_removed[1] = S.front_removed[1];
	s.possible_states = S.pred.possible_states;
	s.pred_mode = S.pred.pred_mode;
	s.confidence = S.pred.confidence;
	s.half_blocked_mask = S.pred.half_blocked_mask;
	s.visually_equiv = S.pred.visually_equiv;
	s.last_crossing_tick = S.pred.last_crossing_tick;
	s.next_crossing_tick = S.pred.next_crossing_tick;
	s.output_space[0] = S.pred.output_space[0];
	s.output_space[1] = S.pred.output_space[1];
	s.output_free_tick[0] = S.pred.output_free_tick[0];
	s.output_free_tick[1] = S.pred.output_free_tick[1];
	s.last_verified_tick = S.pred.last_verified_tick;
	s.next_audit_tick = S.pred.next_audit_tick;
	s.consec_verified = S.pred.consec_verified;
	s.last_in_crossing_tick[0] = S.pred.last_in_crossing_tick[0];
	s.last_in_crossing_tick[1] = S.pred.last_in_crossing_tick[1];
	s.topo_gen = S.pred.topo_gen;
	u->ssaves.push_back(s);
}

Engine::TickUndo *Engine::slot(int64_t t) {
	if (window_ <= 0 || ring_.size() != size_t(window_)) { // (an engine never given its window: no ring yet)
		return nullptr;
	}
	return &ring_[size_t(((t % window_) + window_) % window_)];
}

// During a scoped rewind, other groups still contain their target-tick
// state. UID lookups can reach them. Defer those edits to the whole-engine
// replay before a future snapshot can enter the earlier tick's undo log.
bool Engine::flag_scope_escape(const Line &L) {
	if (masked_ && !mask_[size_t(L.id)]) {
		if (!broken_) {
			stats.broken_by[cur_ev_ ? std::min(15, 1 + int(cur_ev_->kind)) : 0]++;
			int rel = 2;
			for (int32_t f : L.feeders) {
				if (f >= 0 && size_t(f) < mask_.size() && mask_[size_t(f)]) {
					rel = 0;
				}
			}
			if (L.next_line >= 0 && size_t(L.next_line) < mask_.size() && mask_[size_t(L.next_line)]) {
				rel = 1;
			}
			stats.broken_rel[rel]++;
		}
		broken_ = true;
		return true;
	}
	return false;
}

void Engine::touch(Line &L) {
	if (cur_ev_) {
		const Event &ce = *cur_ev_;
		if (ce.hit0 < 0 || ce.hit0 == L.id) {
			ce.hit0 = L.id;
		} else if (ce.hit1 == -1 || ce.hit1 == L.id) {
			ce.hit1 = L.id;
		} else {
			ce.hit1 = -3;
		}
	}
	if (flag_scope_escape(L)) {
		if (mark_tick_ >= 0) {
			mark_dirty(L.id, mark_tick_);
		}
		// Preserve the unmasked line's pre-broken (post-target) state without touching TickUndo::saves:
		// u->saves must keep only the original tick's snapshot for fallback rewind.
		if (scoped_backup_.has_line.size() != lines.size()) {
			scoped_backup_.has_line.assign(lines.size(), 0);
		}
		if (!scoped_backup_.has_line[size_t(L.id)]) {
			scoped_backup_.has_line[size_t(L.id)] = 1;
			scoped_backup_.lines.push_back({ L });
		}
		return;
	}
	if (mark_tick_ >= 0) {
		mark_dirty(L.id, mark_tick_);
	}
	if (log_tick_ < 0 || L.touched == log_tick_) {
		return;
	}
	L.touched = log_tick_;
	TickUndo *u = slot(log_tick_);
	LineSave s;
	s.line = L.id;
	s.head = L.head;
	s.size = int32_t(L.items.size());
	s.ledger = L.ledger;
	s.sink_free = L.sink_free;
	s.sink_budget = L.sink_budget;
	s.stand_still = L.stand_still;
	s.awake = L.awake;
	s.sink_wall = L.sink_wall;
	s.stopped_count = L.stopped_count;
	s.unread_ext_count = L.unread_ext_count;
	s.next_spoil = L.next_spoil;
	s.b_off = int32_t(u->bpool.size());
	s.b_len = int32_t(L.blocks.size());
	u->bpool.insert(u->bpool.end(), L.blocks.begin(), L.blocks.end());
	u->saves.push_back(s);
}

void Engine::save_items(Line &L) {
	touch(L);
	L.homog_valid_ = false;
	if (log_tick_ < 0 || (masked_ && !mask_[size_t(L.id)])) {
		return;
	}
	TickUndo *u = slot(log_tick_);
	ItemsSave s;
	s.line = L.id;
	s.head = L.head;
	s.i_off = int32_t(u->ipool.size());
	s.i_len = int32_t(L.items.size());
	u->ipool.insert(u->ipool.end(), L.items.begin(), L.items.end());
	u->isaves.push_back(s);
}

void Engine::set_gap(Line &L, int32_t idx, int32_t gap) {
	// A gap written into the item list (a block lead becoming inner at a join): logged, because an item that
	// was inner before the tick may have been a lead for part of it.
	touch(L);
	L.homog_valid_ = false;
	if (log_tick_ >= 0 && !(masked_ && !mask_[size_t(L.id)])) {
		TickUndo *u = slot(log_tick_);
		ItemsSave s;
		s.line = L.id;
		s.head = L.head;
		s.i_off = 0;
		s.i_len = 0;
		s.gap_idx = idx;
		s.old_gap = L.items[idx].gap;
		u->isaves.push_back(s);
	}
	L.items[idx].gap = gap;
}

bool Engine::rewind(int32_t k) {
	if (!masked_) {
		uid_add_seq_++; // (group_uids) items restored from the ring (a scoped rewind notes the group's restored ids instead)
	}
	if (k <= 0) {
		return true;
	}
	if (k > ring_n_) {
		return false;
	}
	const auto rw_t0 = std::chrono::steady_clock::now();
	{
		const int c = masked_ ? RW_SCOPED : rw_cause;
		stats.rw_n[c]++;
		stats.rw_ticks[c] += k;
		rp_cause_ = c;
		rw_cause = RW_OTHER;
	}
	struct RwTimer {
		Stats &s;
		std::chrono::steady_clock::time_point t0;
		~RwTimer() { s.rewind_us += int64_t(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - t0).count()); }
	} rw_timer{stats, rw_t0};
	auto reset_touched = [&](int32_t li) {
		if (li >= 0 && size_t(li) < lines.size()) {
			Line &L = lines[size_t(li)];
			L.touched = -1;
			for (int32_t pi : L.pieces) {
				if (pi >= 0 && size_t(pi) < pieces.size()) {
					pieces[size_t(pi)].touched = -1;
				}
			}
		}
	};
	auto wake_line = [&](int32_t li) {
		if (li >= 0 && size_t(li) < lines.size()) {
			lines[size_t(li)].awake = true;
			reset_touched(li);
		}
	};
	for (int32_t i = 0; i < k; ++i) {
		TickUndo *u = slot(tick_ - i);
		if (!masked_) {
			for (const auto &w : u->idx_writes) {
				reset_touched(w.second);
			}
		}
		// Entries this tick set in uid_owner_ go first (the restores below put back every live item's owner).
		for (auto w = u->idx_writes.rbegin(); w != u->idx_writes.rend(); ++w) {
			if (masked_ && (w->second < 0 || size_t(w->second) >= mask_.size() || !mask_[size_t(w->second)])) {
				continue;
			}
			owner_erase(w->first, w->second);
		}
		if (!masked_) {
			u->idx_writes.clear();
		} else {
			u->idx_writes.erase(std::remove_if(u->idx_writes.begin(), u->idx_writes.end(), [&](const std::pair<uint64_t, int32_t> &w) {
				return w.second >= 0 && size_t(w.second) < mask_.size() && mask_[size_t(w.second)] != 0;
			}), u->idx_writes.end());
		}
		if (masked_) {
			// (scoped replay) the group's lines and sides only; the others' records stay for the window
			for (auto it = u->isaves.rbegin(); it != u->isaves.rend(); ++it) {
				if (!mask_[size_t(it->line)]) {
					continue;
				}
				Line &L = lines[it->line];
				if (it->gap_idx >= 0) {
					L.items[it->gap_idx].gap = it->old_gap;
					continue;
				}
				for (size_t q = size_t(std::max(L.head, int32_t(0))); q < L.items.size(); ++q) {
					owner_erase(L.items[q].uid, L.id);
				}
				L.items.assign(u->ipool.begin() + it->i_off, u->ipool.begin() + it->i_off + it->i_len);
				L.head = it->head;
				for (size_t q = size_t(std::max(L.head, int32_t(0))); q < L.items.size(); ++q) {
					grp_note(L.items[q].uid); // (group_uids) ids back on the group's lines
				}
			}
			for (auto it = u->saves.rbegin(); it != u->saves.rend(); ++it) {
				if (!mask_[size_t(it->line)]) {
					continue;
				}
				Line &L = lines[it->line];
				L.blocks.assign(u->bpool.begin() + it->b_off, u->bpool.begin() + it->b_off + it->b_len);
				{
					// (group_uids) ids the restore shows again: before the old head, past the old size
					const size_t oh = size_t(std::max(L.head, int32_t(0)));
					const size_t os = L.items.size();
					const size_t ns = size_t(it->size);
					const size_t nh = size_t(std::max(it->head, int32_t(0)));
					if (ns < os) {
						for (size_t q = std::max(ns, oh); q < os; ++q) {
							owner_erase(L.items[q].uid, L.id);
						}
					}
					if (nh > oh) {
						for (size_t q = oh; q < std::min(nh, os); ++q) {
							owner_erase(L.items[q].uid, L.id);
						}
					}
					L.items.resize(ns);
					for (size_t q = nh; q < L.items.size(); ++q) {
						if (q < oh || q >= os) {
							grp_note(L.items[q].uid);
						}
					}
				}
				reindex_head(L, it->head);
				L.head = it->head;
				L.homog_valid_ = false;
				L.ledger = it->ledger;
				L.sink_free = it->sink_free;
				L.sink_budget = it->sink_budget;
				L.stand_still = it->stand_still;
				L.awake = it->awake;
				L.sink_wall = it->sink_wall;
				L.stopped_count = it->stopped_count;
				L.unread_ext_count = it->unread_ext_count;
				L.next_spoil = it->next_spoil;
			}
			// Always reindex restored lists once their sizes and heads are back so uid_owner_ stays exact after rollback.
			for (const ItemsSave &is : u->isaves) {
				if (is.gap_idx >= 0 || !mask_[size_t(is.line)]) {
					continue;
				}
				reindex_restored(lines[size_t(is.line)]);
			}
			bool restored_any_side = false;
			for (auto it = u->ssaves.rbegin(); it != u->ssaves.rend(); ++it) {
				if (!smask_[size_t(it->side)]) {
					continue;
				}
				restored_any_side = true;
				SplitSide &S = sides[size_t(it->side)];
				S.out_turn = it->out_turn;
				S.last_in = it->last_in;
				S.taught = it->taught;
				S.packed_front[0] = it->packed_front[0];
				S.packed_front[1] = it->packed_front[1];
				S.front_removed[0] = it->front_removed[0];
				S.front_removed[1] = it->front_removed[1];
				S.pred.possible_states = it->possible_states;
				S.pred.pred_mode = it->pred_mode;
				S.pred.confidence = it->confidence;
				S.pred.half_blocked_mask = it->half_blocked_mask;
				S.pred.visually_equiv = it->visually_equiv;
				S.pred.last_crossing_tick = it->last_crossing_tick;
				S.pred.next_crossing_tick = it->next_crossing_tick;
				S.pred.output_space[0] = it->output_space[0];
				S.pred.output_space[1] = it->output_space[1];
				S.pred.output_free_tick[0] = it->output_free_tick[0];
				S.pred.output_free_tick[1] = it->output_free_tick[1];
				S.pred.last_verified_tick = it->last_verified_tick;
				S.pred.next_audit_tick = it->next_audit_tick;
				S.pred.consec_verified = it->consec_verified;
				S.pred.last_in_crossing_tick[0] = it->last_in_crossing_tick[0];
				S.pred.last_in_crossing_tick[1] = it->last_in_crossing_tick[1];
				S.pred.topo_gen = it->topo_gen;
				S.pred.prune_cross_after(u->tick - 1);
			}
			if (restored_any_side) {
				mark_audit_heap_dirty();
			}
			for (auto it = u->psaves.rbegin(); it != u->psaves.rend(); ++it) {
				Piece &P = pieces[size_t(it->piece)];
				if (P.line >= 0 && mask_[size_t(P.line)]) {
					P.stopped = it->stopped;
					P.unread_ext = it->unread_ext;
					P.ext_wall = it->ext_wall;
				}
			}
			u->isaves.erase(std::remove_if(u->isaves.begin(), u->isaves.end(), [&](const ItemsSave &s) { return mask_[size_t(s.line)] != 0; }), u->isaves.end());
			u->saves.erase(std::remove_if(u->saves.begin(), u->saves.end(), [&](const LineSave &s) { return mask_[size_t(s.line)] != 0; }), u->saves.end());
			u->squeeze_pools();
			u->ssaves.erase(std::remove_if(u->ssaves.begin(), u->ssaves.end(), [&](const SideSave &s) { return smask_[size_t(s.side)] != 0; }), u->ssaves.end());
			u->psaves.erase(std::remove_if(u->psaves.begin(), u->psaves.end(), [&](const PieceSave &s) {
				const int32_t pl = pieces[size_t(s.piece)].line;
				return pl >= 0 && mask_[size_t(pl)] != 0;
			}), u->psaves.end());
			if (!u->relabels.empty()) {
				size_t w = 0;
				for (size_t r = 0; r < u->relabels.size(); ++r) {
					if (mask_[size_t(u->relabel_lines[r].first)]) {
						continue; // (the group's: the replay makes it again)
					}
					u->relabels[w] = u->relabels[r];
					u->relabel_lines[w] = u->relabel_lines[r];
					++w;
				}
				u->relabels.resize(w);
				u->relabel_lines.resize(w);
			}
			continue;
		}
		for (auto it = u->isaves.rbegin(); it != u->isaves.rend(); ++it) {
			Line &L = lines[it->line];
			if (it->gap_idx >= 0) {
				L.items[it->gap_idx].gap = it->old_gap;
				continue;
			}
			for (size_t q = size_t(std::max(L.head, int32_t(0))); q < L.items.size(); ++q) {
				owner_erase(L.items[q].uid, L.id);
			}
			L.items.assign(u->ipool.begin() + it->i_off, u->ipool.begin() + it->i_off + it->i_len);
			L.head = it->head;
		}
		for (auto it = u->saves.rbegin(); it != u->saves.rend(); ++it) {
			Line &L = lines[it->line];
			L.blocks.assign(u->bpool.begin() + it->b_off, u->bpool.begin() + it->b_off + it->b_len);
			const size_t oh = size_t(std::max(L.head, int32_t(0)));
			const size_t os = L.items.size();
			const size_t ns = size_t(it->size);
			const size_t nh = size_t(std::max(it->head, int32_t(0)));
			if (ns < os) {
				for (size_t q = std::max(ns, oh); q < os; ++q) {
					owner_erase(L.items[q].uid, L.id);
				}
			}
			if (nh > oh) {
				for (size_t q = oh; q < std::min(nh, os); ++q) {
					owner_erase(L.items[q].uid, L.id);
				}
			}
			L.items.resize(ns);
			reindex_head(L, it->head);
			L.head = it->head;
			L.homog_valid_ = false;
			L.ledger = it->ledger;
			L.sink_free = it->sink_free;
			L.sink_budget = it->sink_budget;
			L.stand_still = it->stand_still;
			L.awake = it->awake;
			L.sink_wall = it->sink_wall;
			L.stopped_count = it->stopped_count;
			L.unread_ext_count = it->unread_ext_count;
			L.next_spoil = it->next_spoil;
		}
		// Always reindex restored lists once their sizes and heads are back so uid_owner_ stays exact after rollback.
		for (const ItemsSave &is : u->isaves) {
			if (is.gap_idx >= 0) {
				continue;
			}
			reindex_restored(lines[size_t(is.line)]);
		}
		bool restored_any_side = false;
		for (auto it = u->ssaves.rbegin(); it != u->ssaves.rend(); ++it) {
			restored_any_side = true;
			SplitSide &S = sides[size_t(it->side)];
			S.out_turn = it->out_turn;
			S.last_in = it->last_in;
			S.taught = it->taught;
			S.packed_front[0] = it->packed_front[0];
			S.packed_front[1] = it->packed_front[1];
			S.front_removed[0] = it->front_removed[0];
			S.front_removed[1] = it->front_removed[1];
			S.pred.possible_states = it->possible_states;
			S.pred.pred_mode = it->pred_mode;
			S.pred.confidence = it->confidence;
			S.pred.half_blocked_mask = it->half_blocked_mask;
			S.pred.visually_equiv = it->visually_equiv;
			S.pred.last_crossing_tick = it->last_crossing_tick;
			S.pred.next_crossing_tick = it->next_crossing_tick;
			S.pred.output_space[0] = it->output_space[0];
			S.pred.output_space[1] = it->output_space[1];
			S.pred.output_free_tick[0] = it->output_free_tick[0];
			S.pred.output_free_tick[1] = it->output_free_tick[1];
			S.pred.last_verified_tick = it->last_verified_tick;
			S.pred.next_audit_tick = it->next_audit_tick;
			S.pred.consec_verified = it->consec_verified;
			S.pred.last_in_crossing_tick[0] = it->last_in_crossing_tick[0];
			S.pred.last_in_crossing_tick[1] = it->last_in_crossing_tick[1];
			S.pred.topo_gen = it->topo_gen;
			S.pred.prune_cross_after(u->tick - 1);
		}
		if (restored_any_side) {
			mark_audit_heap_dirty();
		}
		for (auto it = u->psaves.rbegin(); it != u->psaves.rend(); ++it) {
			Piece &P = pieces[size_t(it->piece)];
			P.stopped = it->stopped;
			P.unread_ext = it->unread_ext;
			P.ext_wall = it->ext_wall;
			P.touched = -1;
			reset_touched(P.line);
		}
		for (const ItemsSave &s : u->isaves) {
			reset_touched(s.line);
		}
		for (const LineSave &s : u->saves) {
			// Gate wake strictly on the pre-tick LineSave::awake so future-tick events never leak wake backward.
			if (s.awake) {
				wake_line(s.line);
			} else {
				reset_touched(s.line);
			}
		}
		for (const auto &rl : u->relabel_lines) {
			reset_touched(rl.first);
			reset_touched(rl.second);
		}
		for (const SideSave &s : u->ssaves) {
			SplitSide &S = sides[size_t(s.side)];
			S.touched = -1;
			if (s.pred_only) {
				continue;
			}
			// Do not unconditionally wake sibling lines on rewind; LineSave already restores
			// pre-tick awake state for every line mutated or woken during the tick.
			reset_touched(S.in_line[0]);
			reset_touched(S.in_line[1]);
			reset_touched(S.out_line[0]);
			reset_touched(S.out_line[1]);
		}
		u->clear();
	}
	tick_ -= k;
	ring_n_ -= k;
	if (masked_) {
		for (int32_t li : comp_lines_[size_t(mask_comp_)]) {
			lines[size_t(li)].awake = true;
			lines[size_t(li)].touched = -1;
			for (int32_t pi : lines[size_t(li)].pieces) {
				pieces[size_t(pi)].touched = -1;
			}
			if (!spoil_protos.empty() && !lines[size_t(li)].pieces.empty() &&
					lines[size_t(li)].next_spoil < min_spoil_due_) {
				min_spoil_due_ = lines[size_t(li)].next_spoil;
			}
		}
		for (int32_t si : comp_sides_[size_t(mask_comp_)]) {
			sides[size_t(si)].touched = -1;
		}
		stats.rewinds++;
		stats.rewound_ticks += k;
		return true;
	}
	if (!sleep_) {
		for (Line &L : lines) {
			L.awake = true;
		}
	}
	recompute_min_spoil();
	stats.rewinds++;
	stats.rewound_ticks += k;
	stats.rewind_low = std::min(stats.rewind_low, tick_);
	return true;
}

void Engine::recompute_line_spoil(Line &L) {
	int64_t m = INT64_MAX;
	for (int32_t k = L.head; k < int32_t(L.items.size()); ++k) {
		const int64_t st = L.items[size_t(k)].spoil_tick;
		if (st > 0 && st + 1 < m) {
			m = st + 1;
		}
	}
	L.next_spoil = m;
	if (m < min_spoil_due_) {
		min_spoil_due_ = m;
	}
}

void Engine::recompute_min_spoil() {
	if (spoil_protos.empty()) {
		min_spoil_due_ = INT64_MAX;
		return;
	}
	int64_t m = INT64_MAX;
	for (const Line &L : lines) {
		if (!L.pieces.empty() && L.next_spoil < m) {
			m = L.next_spoil;
		}
	}
	min_spoil_due_ = m;
}

// ------------------------------------------------------------------ item list edits

void Engine::recount(Line &L, Block &B) {
	B.n_gt = B.n_lt = 0;
	for (int32_t k = B.start + 1; k < B.start + B.count; ++k) {
		int32_t g = L.items[k].gap;
		B.n_gt += g > GAP;
		B.n_lt += g < GAP;
	}
}

void Engine::set_items(Line &L, const std::vector<int32_t> &places, const std::vector<Item> &its) {
	save_items(L);
	for (size_t q = size_t(L.head); q < L.items.size(); ++q) {
		owner_erase(L.items[q].uid, L.id);
	}
	for (const Item &it : its) {
		owner_insert(it.uid, L.id);
		grp_note(it.uid);
	}
	L.items = its;
	L.head = 0;
	L.blocks.clear();
	for (size_t i = 0; i < its.size(); ++i) {
		int32_t g = i == 0 ? places[0] : places[i] - places[i - 1];
		if (i == 0 || L.items[i].observed_gap != g || g <= 0 || g >= GAP) {
			L.items[i].observed_gap = 0;
		} else {
			const int32_t pi_cur = piece_at(L, places[i]);
			const int32_t pi_prev = piece_at(L, places[i - 1]);
			if (pi_cur < 0 || pi_prev < 0 || pi_cur != pi_prev || !obs_gap_shape_ok(pieces[size_t(pi_cur)].shape)) {
				L.items[i].observed_gap = 0;
			}
		}
		L.items[i].gap = g;
		if (i == 0 || g != GAP) {
			Block b;
			b.start = int32_t(i);
			b.count = 1;
			b.place = places[i];
			L.blocks.push_back(b);
		} else {
			Block &b = L.blocks.back();
			b.count++;
			b.extent = places[i] - b.place;
		}
	}
	recompute_line_spoil(L);
}

void Engine::pop_front(Line &L) {
	owner_erase(L.items[size_t(L.head)].uid, L.id);
	Block &B = L.blocks[0];
	if (B.count == 1) {
		L.blocks.erase(L.blocks.begin());
	} else {
		int32_t g = L.items[B.start + 1].gap;
		B.start++;
		B.count--;
		B.place += g;
		B.extent -= g;
		B.n_gt -= g > GAP;
		B.n_lt -= g < GAP;
	}
	L.head++;
	L.homog_valid_ = false;
}

void Engine::insert_at(Line &L, int32_t d, const Item &it) {
	insert_local(L, d, it);
}

bool Engine::remove_uid(Line &L, uint64_t uid) {
	return erase_local(L, uid);
}

int32_t Engine::index_of(const Line &L, uint64_t uid) const {
	for (int32_t k = L.head; k < int32_t(L.items.size()); ++k) {
		if (L.items[size_t(k)].uid == uid) {
			return k;
		}
	}
	return -1;
}

void Engine::splice(Line &L, int32_t a, int32_t b, const std::vector<int32_t> &np, const std::vector<Item> &nits, bool merge) {
	L.homog_valid_ = false;
	if (a == b && nits.empty()) {
		return;
	}
	save_items(L);
	for (int32_t q = a; q < b; ++q) {
		owner_erase(L.items[size_t(q)].uid, L.id);
	}
	for (const Item &it : nits) {
		owner_insert(it.uid, L.id);
	}
	const int32_t delta = int32_t(nits.size()) - (b - a);
	std::vector<Block> out;
	out.reserve(L.blocks.size() + nits.size() + 2);
	std::vector<size_t> redo; // (blocks cut: their inner counts again once the items are spliced)
	bool placed = false;
	auto emit_new = [&]() {
		if (placed) {
			return;
		}
		placed = true;
		for (size_t q = 0; q < nits.size(); ++q) {
			const int32_t at = a + int32_t(q);
			if (q > 0 && np[q] - np[q - 1] == GAP && !out.empty() && out.back().start + out.back().count == at) {
				Block &nb = out.back();
				nb.count++;
				nb.extent = np[q] - nb.place;
				continue;
			}
			Block nb;
			nb.start = at;
			nb.count = 1;
			nb.place = np[q];
			out.push_back(nb);
		}
	};
	for (const Block &B : L.blocks) {
		const int32_t s = B.start, e = B.start + B.count;
		if (e <= a && !(a == b && s >= a)) {
			out.push_back(B);
			continue;
		}
		if (s >= b) {
			emit_new();
			Block nb = B;
			nb.start += delta;
			out.push_back(nb);
			continue;
		}
		// the range cuts this block: the part ahead of it, the new items, the part behind it
		const int32_t cut_a = std::min(e, a), cut_b = std::max(s, b);
		int32_t d = B.place, last_before = B.place, first_after = B.place;
		for (int32_t k = s; k < e; ++k) {
			if (k > s) {
				d += L.items[size_t(k)].gap;
			}
			if (k == cut_a - 1) {
				last_before = d;
			}
			if (k == cut_b) {
				first_after = d;
			}
		}
		if (s < cut_a) {
			Block p = B;
			p.count = cut_a - s;
			p.extent = last_before - B.place;
			redo.push_back(out.size());
			out.push_back(p);
		}
		emit_new();
		if (cut_b < e) {
			Block p;
			p.start = cut_b + delta;
			p.count = e - cut_b;
			p.place = first_after;
			p.extent = B.place + B.extent - first_after;
			redo.push_back(out.size());
			out.push_back(p);
		}
	}
	emit_new();
	L.items.erase(L.items.begin() + a, L.items.begin() + b);
	for (const Item &it : nits) {
		grp_note(it.uid);
	}
	L.items.insert(L.items.begin() + a, nits.begin(), nits.end());
	for (size_t q = 0; q < nits.size(); ++q) {
		const int32_t g = q > 0 ? np[q] - np[q - 1] : 0;
		Item &cur = L.items[size_t(a) + q];
		cur.gap = g;
		if (q == 0 || cur.observed_gap != g || g <= 0 || g >= GAP) {
			cur.observed_gap = 0;
		} else {
			const int32_t pi_cur = piece_at(L, np[q]);
			const int32_t pi_prev = piece_at(L, np[q - 1]);
			if (pi_cur < 0 || pi_prev < 0 || pi_cur != pi_prev || !obs_gap_shape_ok(pieces[size_t(pi_cur)].shape)) {
				cur.observed_gap = 0;
			}
		}
	}
	if (size_t(a) + nits.size() < L.items.size()) {
		// Predecessor of the item immediately following the spliced range changed.
		L.items[size_t(a) + nits.size()].observed_gap = 0;
	}
	L.blocks.swap(out);
	for (size_t r : redo) {
		recount(L, L.blocks[r]);
	}
	if (merge && L.blocks.size() > 1) {
		// neighbours 64 apart move alike from now on: one block (as the step's join pass and M1's set_items do)
		size_t w = 0;
		for (size_t r = 1; r < L.blocks.size(); ++r) {
			Block &A = L.blocks[w];
			const Block B = L.blocks[r];
			if (B.place - (A.place + A.extent) == GAP) {
				L.items[size_t(B.start)].gap = GAP;
				A.count += B.count;
				A.extent = B.place + B.extent - A.place;
				A.n_gt += B.n_gt;
				A.n_lt += B.n_lt;
			} else {
				L.blocks[++w] = B;
			}
		}
		L.blocks.resize(w + 1);
	}
	recompute_line_spoil(L);
}

void Engine::insert_local(Line &L, int32_t d, const Item &it, bool merge) {
	L.homog_valid_ = false;
	// before the first item placed further back than d (after any at d)
	int32_t a = int32_t(L.items.size());
	auto ub = std::upper_bound(L.blocks.begin(), L.blocks.end(), d, [](int32_t v, const Block &B) { return v < B.place; });
	if (ub == L.blocks.begin()) {
		if (!L.blocks.empty()) {
			a = L.blocks.front().start;
		}
	} else {
		const Block &B = *(ub - 1);
		a = B.start + B.count;
		int32_t p = B.place;
		for (int32_t k = B.start + 1; k < B.start + B.count; ++k) {
			p += L.items[size_t(k)].gap;
			if (p > d) {
				a = k;
				break;
			}
		}
	}
	splice(L, a, a, { d }, { it }, merge);
}

bool Engine::erase_local(Line &L, uint64_t uid) {
	L.homog_valid_ = false;
	const int32_t k = index_of(L, uid);
	if (k < 0) {
		return false;
	}
	splice(L, k, k + 1, {}, {});
	return true;
}

void Engine::shift_from(Line &L, int32_t from, int32_t amount) {
	// the first item at `from` or further back, and the block from it on, moved by `amount` as one
	size_t bi = 0;
	int32_t prev_end = INT32_MIN;
	for (; bi < L.blocks.size(); ++bi) {
		const Block &B = L.blocks[bi];
		if (B.place + B.extent >= from) {
			break;
		}
		prev_end = B.place + B.extent;
	}
	if (bi == L.blocks.size() || amount == 0) {
		return;
	}
	touch(L);
	{
		Block &B = L.blocks[bi];
		if (B.place < from) {
			// cut this block at its first item at `from` or behind
			int32_t off = 0;
			for (int32_t k = B.start + 1; k < B.start + B.count; ++k) {
				off += L.items[size_t(k)].gap;
				if (B.place + off >= from) {
					Block nb;
					nb.start = k;
					nb.count = B.start + B.count - k;
					nb.place = B.place + off;
					nb.extent = B.extent - off;
					const int32_t g = L.items[size_t(k)].gap;
					B.count = k - B.start;
					B.extent = off - g;
					recount(L, B);
					recount(L, nb);
					prev_end = B.place + B.extent;
					L.blocks.insert(L.blocks.begin() + int64_t(bi) + 1, nb);
					stats.splits++;
					++bi;
					break;
				}
			}
		}
	}
	// never past the item ahead, the line's front, or its back end
	const int32_t first = L.blocks[bi].place;
	const int32_t lo = std::max(0, prev_end == INT32_MIN ? 0 : prev_end);
	if (first + amount < lo) {
		amount = lo - first;
	}
	const Block &T = L.blocks.back();
	if (T.place + T.extent + amount > L.length - 1) {
		amount = std::min(amount, L.length - 1 - (T.place + T.extent));
	}
	if (amount == 0) {
		return;
	}
	for (size_t q = bi; q < L.blocks.size(); ++q) {
		L.blocks[q].place += amount;
	}
}

void Engine::wake(Line &L) {
	L.awake = true;
	for (int32_t f : L.wakes) {
		lines[f].awake = true;
	}
}

// ------------------------------------------------------------------ line into line: the one conserving move

int32_t Engine::next_room(const Line &L) const {
	// The lowest place L's front item may reach this tick (in L's places: negative = past its end, into the next
	// line). A ring of one line runs on into its own back (ring_runs_on).
	const Line &D = lines[L.next_line];
	if (D.stopped_count > 0 && !D.pieces.empty() && pieces[size_t(D.pieces.back())].stopped) {
		return 0;
	}
	const bool self = &D == &L;
	if (D.blocks.empty() || (self && (L.count() == 1 || ring_runs_on()))) {
		return INT32_MIN / 2;
	}
	const Block &b = D.blocks.back();
	return b.place + b.extent + GAP - D.length;
}

bool Engine::hand_over(Line &L, int32_t nw, int64_t now, int32_t nw_free) {
	Line &D = lines[L.next_line];
	if (D.stopped_count > 0 && !D.pieces.empty() && pieces[size_t(D.pieces.back())].stopped) {
		return false;
	}
	bool self = &D == &L;
	// Across a tier change the leftover step is converted from the item's free place (its own speed's step), and
	// the next line's hindmost + 64 limits it after: a speed-down join with the slower belt's tail in the way lands
	// the item exactly 64 behind it (G1 two_tier backup_release / packed_flow: the place clamped first and
	// converted after put it 4 too far back, and the packed tail behind with it).
	const int32_t nw_t = (tier_join_free && !self && nw_free < nw) ? nw_free : nw;
	int32_t at = D.length + (self ? nw : tier_join_overflow(nw_t, L.speed, D.speed));
	// D's hindmost item (not counting the one leaving, when D is L itself)
	if (!D.blocks.empty() && !(self && L.count() == 1)) {
		const Block &b = D.blocks.back();
		if (self && ring_runs_on()) {
			const int32_t hind = b.place + b.extent;
			const int32_t walked = std::max(at, hind); // (only kept in order; its gap opens by the walk)
			at = ring_seam_place(D.length, nw, hind, L.speed, walked);
		} else {
			at = std::max(at, b.place + b.extent + GAP);
		}
	}
	if (at >= D.length) {
		return false;
	}
	if (!self) {
		if (!transfer(L, D, at, now, CAUSE_HAND)) {
			return false;
		}
		stats.handovers++;
		return true;
	}
	if (flag_scope_escape(L)) {
		return false;
	}
	touch(L);
	Item it = L.items[L.head];
	it.put_tick = now;
	it.from_line = L.id;
	pop_front(L);
	if (L.blocks.empty()) {
		at = D.length + nw;
		if (ring_runs_on()) {
			at = ring_seam_place(D.length, nw, INT32_MIN / 2, L.speed, at);
		}
	}
	put_back(D, it, at, L);
	L.ledger.out_hand++;
	D.ledger.in_hand++;
	D.awake = true;
	if (it.spoil_tick > 0) {
		const int64_t due = it.spoil_tick + 1;
		if (due < D.next_spoil) {
			D.next_spoil = due;
		}
		if (due < min_spoil_due_) {
			min_spoil_due_ = due;
		}
	}
	stats.handovers++;
	return true;
}

bool Engine::put_back(Line &D, const Item &it, int32_t at, const Line &src) {
	if (flag_scope_escape(D)) {
		return false;
	}
	touch(D);
	D.homog_valid_ = false;
	D.items.push_back(it);
	if (it.spoil_tick > 0) {
		const int64_t due = it.spoil_tick + 1;
		if (due < D.next_spoil) {
			D.next_spoil = due;
		}
		if (due < min_spoil_due_) {
			min_spoil_due_ = due;
		}
	}
	if (masked_ && !mask_[size_t(src.id)]) {
		grp_note(it.uid); // (group_uids) from a line outside the scoped group
	}
	owner_insert(it.uid, D.id);
	const int32_t idx = int32_t(D.items.size()) - 1;
	if (&D != &src && D.step_serial == serial_ && !D.blocks.empty() &&
			at - (D.blocks.back().place + D.blocks.back().extent) == GAP) {
		// D has already been stepped this tick (step_side can swap input order via S.first, so ord_pos < src.ord_pos
		// does not guarantee D ran): the item joins its packed back block now (a full line stays one block)
		Block &b = D.blocks.back();
		set_gap(D, idx, GAP);
		b.count++;
		b.extent += GAP;
	} else {
		// held this tick if D is still to be stepped (its own block: the step reads the hold on a block's lead)
		Block nb;
		nb.start = idx;
		nb.count = 1;
		nb.place = at;
		D.blocks.push_back(nb);
	}
	return true;
}

bool Engine::transfer(Line &L, Line &D, int32_t at, int64_t now, uint8_t cause) {
	if (flag_scope_escape(L) || flag_scope_escape(D)) {
		return false;
	}
	touch(L);
	Item it = L.items[L.head];
	it.put_tick = now;
	it.from_line = L.id;
	pop_front(L);
	const bool back = D.blocks.empty() || at > D.blocks.back().place + D.blocks.back().extent;
	if (back) {
		put_back(D, it, at, L);
	} else {
		insert_local(D, at, it, false); // (its own block: held this tick, the walk opens the gap behind it)
	}
	switch (cause) {
		case CAUSE_CROSS:
			L.ledger.out_cross++;
			D.ledger.in_cross++;
			break;
		case CAUSE_JOIN:
			L.ledger.out_join++;
			D.ledger.in_join++;
			break;
		case CAUSE_BACK:
			L.ledger.out_back++;
			D.ledger.in_back++;
			break;
		default:
			L.ledger.out_hand++;
			D.ledger.in_hand++;
			break;
	}
	D.awake = true;
	return true;
}

// ------------------------------------------------------------------ the step (the walk, on blocks)

void Engine::step_line(Line &L, int64_t now) {
	const Event *fo = fronts_[L.id];
	stats.lines_stepped++;
	L.step_serial = serial_;
	if (L.blocks.empty()) {
		L.tail_old = INT32_MIN;
		if (L.awake) {
			touch(L);
			L.awake = false;
		}
		return;
	}
	L.tail_old = L.blocks.back().place + L.blocks.back().extent;
	if (L.head > 256 && L.head * 2 > int32_t(L.items.size())) {
		save_items(L);
		int32_t h = L.head;
		L.items.erase(L.items.begin(), L.items.begin() + h);
		L.head = 0;
		for (Block &B : L.blocks) {
			B.start -= h;
		}
	}
	const int32_t speed = L.speed;
	const bool has_stopped = L.stopped_count > 0 || L.unread_ext_count > 0;
	auto piece_slot_at = [&](int32_t d) -> size_t {
		int32_t lo = 0, hi = int32_t(L.pieces.size()) - 1, best = 0;
		while (lo <= hi) {
			const int32_t m = (lo + hi) / 2;
			if (pieces[size_t(L.pieces[size_t(m)])].off <= d) {
				best = m;
				lo = m + 1;
			} else {
				hi = m - 1;
			}
		}
		return size_t(best);
	};
	if (has_stopped) {
		int32_t flim = 0;
		scratch_pstop_.resize(L.pieces.size());
		scratch_pfront_.resize(L.pieces.size());
		for (size_t j = 0; j < L.pieces.size(); ++j) {
			const Piece &P = pieces[size_t(L.pieces[j])];
			if (P.stopped) {
				scratch_pstop_[j] = 1;
				scratch_pfront_[j] = -1;
				flim = P.off + P.length;
			} else if (P.unread_ext) {
				scratch_pstop_[j] = 0;
				scratch_pfront_[j] = flim;
				flim = std::max(flim, P.off + P.length + P.ext_wall);
			} else {
				scratch_pstop_[j] = 0;
				scratch_pfront_[j] = flim;
			}
		}
		for (size_t sbi = 0; sbi < L.blocks.size(); ++sbi) {
			const int32_t lead = L.blocks[sbi].place;
			const size_t j0 = piece_slot_at(lead);
			const char st0 = scratch_pstop_[j0];
			const int32_t fr0 = scratch_pfront_[j0];
			int32_t off = 0;
			const int32_t b_start = L.blocks[sbi].start;
			const int32_t b_count = L.blocks[sbi].count;
			for (int32_t k = b_start + 1; k < b_start + b_count; ++k) {
				off += L.items[size_t(k)].gap;
				const size_t jk = piece_slot_at(lead + off);
				if (scratch_pstop_[jk] != st0 || scratch_pfront_[jk] != fr0) {
					touch(L);
					Block &B = L.blocks[sbi];
					Block nb;
					nb.start = k;
					nb.count = B.start + B.count - k;
					nb.place = lead + off;
					nb.extent = B.extent - off;
					const int32_t g = L.items[size_t(k)].gap;
					B.count = k - B.start;
					B.extent = off - g;
					recount(L, B);
					recount(L, nb);
					L.blocks.insert(L.blocks.begin() + sbi + 1, nb);
					stats.splits++;
					break;
				}
			}
		}
	}
	int32_t rem = 0, open_left = speed;
	int32_t prev_end_old = 0;
	bool prev_stopped = false;
	int32_t prev_front = -1;
	bool first = true, changed = false, held_any = false, backward = false;
	scratch_moves_.clear();
	size_t bi = 0;
	while (bi < L.blocks.size()) {
		stats.blocks_visited++;
		const int32_t lead_old = L.blocks[bi].place;
		const int32_t s = L.blocks[bi].start;
		int32_t move;
		const bool held = L.items[s].put_tick == now;
		size_t cur_slot = 0;
		bool b_stop = false;
		int32_t b_front = 0;
		bool run_start = false;
		if (has_stopped) {
			cur_slot = piece_slot_at(lead_old);
			b_stop = scratch_pstop_[cur_slot] != 0;
			b_front = scratch_pfront_[cur_slot];
			run_start = !b_stop && ((bi == 0 && b_front > 0) || (bi > 0 && (prev_stopped || prev_front != b_front)));
		}
		if (held) {
			// handed over this tick by a line stepped earlier: it has moved (model.py: rem = speed)
			rem = speed;
			move = 0;
			held_any = true;
			first = false;
		} else if (b_stop) {
			if (first && fo) {
				const Item &f = L.items[s];
				bool gone = fo->mode == FRONT_GONE ? has_uid(fo->uids, f.uid) : !has_uid(fo->uids, f.uid);
				if (gone) {
					touch(L);
					pop_front(L);
					L.ledger.out_front++;
					changed = true;
					continue;
				}
			}
			move = 0;
			rem = speed;
			first = false;
		} else if (run_start) {
			int32_t nw = lead_old - speed;
			const int32_t lim = bi > 0 ? std::max(b_front, prev_end_old + GAP) : b_front;
			if (nw < lim) {
				nw = std::min(lead_old, lim);
			}
			move = lead_old - nw;
			rem = speed - move;
			open_left = speed;
			first = false;
		} else if (first) {
			const Item &f = L.items[s];
			if (!fo && drain_loaders && L.end == END_SINK && L.sink_free && L.sink_budget < 0 && drain_takes(lead_old, L.speed) &&
					L.sink_loader) {
				// a draining loader takes it this tick (seen at DRAIN_SEEN or less after the last): the next is the front
				touch(L);
				pop_front(L);
				L.ledger.out_front++;
				changed = true;
				continue;
			}
			if (fo) {
				bool gone = fo->mode == FRONT_GONE ? has_uid(fo->uids, f.uid) : !has_uid(fo->uids, f.uid);
				if (gone) {
					touch(L);
					pop_front(L);
					L.ledger.out_front++;
					changed = true;
					continue; // the next item is the front now
				}
			}
			int32_t nw = lead_old - speed;
			if (fo && fo->mode == FRONT_PRESENT) {
				for (size_t q = 0; q < fo->uids.size(); ++q) {
					if (fo->uids[q] == f.uid) {
						// (an observation never moves the front item backwards: the items behind keep their order)
						nw = std::max(0, std::min(fo->places[q], lead_old));
						break;
					}
				}
			} else if (L.end == END_NEXT && L.next_line >= 0) {
				// Into the next line: the front keeps 64 behind that line's hindmost item, across the cut (the owner's
				// bus: an item at a tier change waits 64 behind the faster belt's last item, not at the end).
				const int32_t lim = next_room(L);
				if (nw < lim) {
					nw = std::min(lead_old, lim);
				}
				if (nw < 0) {
					if (hand_over(L, nw, now, lead_old - speed)) {
						changed = true;
						continue;
					}
					nw = 0;
				}
			} else if (L.end == END_SPLIT && L.jn >= 0 && !fo) {
				// (M2) a splitter input: the front crosses by the side's rule, or waits at the end
				if (nw < 0) {
					if (cross(sides[size_t(L.jn)], L.jn_half, L, nw, now)) {
						changed = true;
						continue;
					}
					nw = 0;
				}
			} else if (L.end == END_SIDE && L.jn >= 0 && !fo) {
				// (M2) a side-load: the front joins the main line, or waits at the end
				if (nw < 0) {
					if (join_side(joins[size_t(L.jn)], L, nw, now)) {
						changed = true;
						continue;
					}
					nw = 0;
				}
			} else if (L.end == END_SINK && L.sink_free && L.sink_budget >= 0 && !fo) {
				// (edge flow) the bridge's run: the front goes at most the budget left (an item leaving costs its place + 1)
				const int32_t allow = L.sink_budget;
				if (nw < 0 && allow >= lead_old + 1) {
					touch(L);
					L.sink_budget = allow - (lead_old + 1);
					pop_front(L);
					L.ledger.out_front++;
					changed = true;
					continue;
				}
				nw = std::max(std::max(nw, 0), lead_old - allow);
				if (lead_old - nw > 0) {
					touch(L);
					L.sink_budget = allow - (lead_old - nw);
				}
			} else if (sink_wall_hold && L.end == END_SINK && !L.sink_free && L.sink_wall > 0 && !fo) {
				if (lead_old <= L.sink_wall) {
					nw = lead_old;
				} else if (nw < L.sink_wall) {
					nw = L.sink_wall;
				}
			} else if (L.end == END_SINK && L.stand_still && !L.sink_free && !fo &&
					!L.pieces.empty() && lead_old < pieces[size_t(L.pieces.front())].length) {
				nw = lead_old; // (BUS_SINK_KEEP) a new lane-out held where it was read till a read shows it moving
			} else if (nw < 0) {
				if (L.end == END_SINK && L.sink_free && !fo) {
					// a sink that flows: the front item leaves at the end, the next one is the front now
					touch(L);
					pop_front(L);
					L.ledger.out_front++;
					changed = true;
					continue;
				}
				nw = 0;
			}
			move = lead_old - nw;
			rem = speed - move;
			first = false;
		} else {
			const int32_t g = lead_old - prev_end_old;
			if (g > GAP) {
				if (rem > 0) {
					rem -= std::min(g - GAP, rem);
				}
			} else if (g < GAP) {
				// A full straight tile (or an over-capacity hidden underground span when hidden_gap_ok)
				// can contain a measured short interval. Do not force the queue backward while the item
				// ahead is blocked. A moving front, fresh insertion, or changed gap still uses normal opening.
				bool resting = false;
				if (rem == speed && g > 0 && L.items[s].observed_gap == g) {
					const int32_t pi_s = piece_at(L, lead_old);
					const bool is_hidden = pi_s >= 0 && pieces[size_t(pi_s)].shape == SHAPE_HIDDEN;
					if (!is_hidden) {
						resting = (L.end == END_DEAD || L.end == END_SIDE) && L.blocks.front().place == 0;
					} else if (hidden_gap_ok.load(std::memory_order_relaxed) && piece_at(L, prev_end_old) == pi_s) {
						const int32_t front_place = L.blocks.front().place;
						const bool end_dead_or_side = (L.end == END_DEAD || L.end == END_SIDE) && front_place == 0;
						const bool sink_held = L.end == END_SINK && !L.sink_free &&
								(front_place == 0 ||
								(sink_wall_hold && L.sink_wall > 0 && front_place <= L.sink_wall) ||
								(L.stand_still && !L.pieces.empty() && front_place < pieces[size_t(L.pieces.front())].length));
						resting = end_dead_or_side || sink_held;
					}
				}
				const int32_t grow = resting ? 0 : std::min(GAP - g, open_left);
				if (grow > 0) {
					rem += grow;
					open_left -= grow;
				}
			}
			move = speed - rem;
		}
		// The walk changes the remainder inside this block: split it there (the part behind is the next block).
		{
			Block &B = L.blocks[bi];
			if (!held && !b_stop && B.count > 1 && ((rem > 0 && B.n_gt > 0) || (open_left > 0 && B.n_lt > 0))) {
				int32_t off = 0;
				for (int32_t k = B.start + 1; k < B.start + B.count; ++k) {
					const int32_t g = L.items[k].gap;
					off += g;
					if ((g > GAP && rem > 0) || (g < GAP && open_left > 0)) {
						touch(L);
						Block nb;
						nb.start = k;
						nb.count = B.start + B.count - k;
						nb.place = lead_old + off;
						nb.extent = B.extent - off;
						B.count = k - B.start;
						B.extent = off - g;
						recount(L, B);
						recount(L, nb);
						L.blocks.insert(L.blocks.begin() + bi + 1, nb);
						stats.splits++;
						break;
					}
				}
			}
		}
		// A gap opening backwards cannot push an item past the line's back end (model.py: it stays).
		if (move < 0) {
			Block &B = L.blocks[bi];
			const int32_t lim = L.length - 1;
			if (lead_old - move > lim) {
				move = 0;
			} else if (lead_old + B.extent - move > lim) {
				int32_t off = 0;
				for (int32_t k = B.start + 1; k < B.start + B.count; ++k) {
					off += L.items[k].gap;
					if (lead_old + off - move > lim) {
						touch(L);
						Block nb;
						nb.start = k;
						nb.count = B.start + B.count - k;
						nb.place = lead_old + off;
						nb.extent = B.extent - off;
						const int32_t g = L.items[k].gap;
						B.count = k - B.start;
						B.extent = off - g;
						recount(L, B);
						recount(L, nb);
						L.blocks.insert(L.blocks.begin() + bi + 1, nb);
						stats.splits++;
						break;
					}
				}
			}
		}
		if (move != 0) {
			touch(L);
			L.blocks[bi].place = lead_old - move;
			changed = true;
			backward = backward || move < 0;
			if (L.blocks.size() > 1) {
				L.homog_valid_ = false;
			}
		}
		scratch_moves_.push_back(move);
		prev_end_old = lead_old + L.blocks[bi].extent;
		if (has_stopped) {
			prev_stopped = b_stop;
			prev_front = b_front;
		}
		bi++;
	}
	// A gap opening backwards stops at the line's back end (above); the items ahead of one held there stop at it
	// too, so no item passes another (model.py lets them cross here, and its harness sorts them: undefined).
	if (backward) {
		for (size_t b = L.blocks.size() - 1; b-- > 0;) {
			Block &A = L.blocks[b];
			const int32_t over = A.place + A.extent - L.blocks[b + 1].place;
			if (over > 0) {
				A.place -= over;
				scratch_moves_[b] += over;
			}
		}
	}
	// Join neighbours: packed (64 apart: they move alike from now on, so a full line is always one block), or
	// both flowing the full step.
	if (L.blocks.size() > 1) {
		size_t w = 0;
		int32_t mw = scratch_moves_[0];
		for (size_t r = 1; r < L.blocks.size(); ++r) {
			const int32_t mr = scratch_moves_[r];
			const Block B = L.blocks[r];
			Block &A = L.blocks[w];
			const int32_t gap = B.place - (A.place + A.extent);
			bool same_run = true;
			if (has_stopped) {
				const size_t sA = piece_slot_at(A.place);
				const size_t sB = piece_slot_at(B.place);
				same_run = scratch_pstop_[sA] == scratch_pstop_[sB] && scratch_pfront_[sA] == scratch_pfront_[sB];
			}
			if (same_run && (gap == GAP || (mw == mr && mr == speed && gap > GAP))) {
				touch(L);
				Block &A2 = L.blocks[w];
				set_gap(L, B.start, gap);
				A2.count += B.count;
				A2.extent = B.place + B.extent - A2.place;
				A2.n_gt += B.n_gt + (gap > GAP ? 1 : 0);
				A2.n_lt += B.n_lt;
				stats.joins++;
			} else {
				++w;
				if (w != r) {
					touch(L);
					L.blocks[w] = B;
				}
				mw = mr;
			}
		}
		if (w + 1 != L.blocks.size()) {
			touch(L);
			L.blocks.resize(w + 1);
		}
	}
	if (changed) {
		for (int32_t f : L.wakes) {
			Line &WL = lines[size_t(f)];
			if (!WL.awake) {
				// Record pre-tick awake=false so rewind restores asleep siblings instead of leaking wake.
				touch(WL);
				WL.awake = true;
			}
		}
	} else if (!held_any) {
		if (L.awake) {
			touch(L);
			L.awake = false; // all moves 0 and nothing came or went: the next step would be the same
		}
	}
}

// ------------------------------------------------------------------ events and ticks

bool Engine::add_event(const Event &e) {
	if (e.tick > tick_) {
		events_[e.tick].push_back(e);
		if (e.tick <= high_tick_) {
			mark_event_line(e); // (queued while rewound: the replay changes history already stepped)
		}
		return true;
	}
	// Late: back to the state before tick e.tick, queue it, step forward again.
	const int64_t back = tick_ - e.tick + 1;
	if (back > ring_n_) {
		stats.late_refused++;
		return false;
	}
	const int64_t target = tick_;
	rw_cause = RW_ADD;
	rewind(int32_t(back));
	std::vector<Event> &at = events_[e.tick];
	at.push_back(e);
	mark_ev_tick_ = e.tick;
	mark_ev_idx_ = at.size() - 1;
	step_to(target);
	mark_ev_tick_ = -1;
	return true;
}

// (mark_log_) An event taken out of the engine's past: the line it names from its tick (every line when it names none).
void Engine::mark_event_line(const Event &e) {
	if (e.kind == EV_SIDE_BITS) {
		auto sit = side_idx_.find(e.piece);
		if (sit != side_idx_.end()) {
			mark_junction(sit->second, false, e.tick);
		}
		return;
	}
	const int32_t li = e.piece >= 0 ? line_of_piece(e.piece) : -1;
	if (e.kind == EV_PUT && e.source_piece >= 0) {
		const int32_t src = line_of_piece(e.source_piece);
		if (src >= 0 && src != li) {
			mark_dirty(src, e.tick);
		}
	}
	if (li >= 0) {
		mark_dirty(li, e.tick);
	} else {
		mark_dirty(-1, e.tick);
	}
}

// (remove_event) `q` is the event `e` names: a put by its item, a hand's take by what it took and how sure its tick is (two
// hands may pick off one lane on one tick).
static bool same_event(const Event &q, const Event &e) {
	return q.kind == e.kind && q.piece == e.piece && q.mode == e.mode && (e.kind != EV_PUT || q.uid == e.uid) &&
			(e.kind != EV_TAKE_RULE || (q.item_kind == e.item_kind && q.stack == e.stack && q.amount == e.amount));
}

bool Engine::remove_event(const Event &e) {
	if (e.tick > tick_) {
		auto it = events_.find(e.tick);
		if (it == events_.end()) {
			return false;
		}
		for (size_t i = 0; i < it->second.size(); ++i) {
			const Event &q = it->second[i];
			if (same_event(q, e)) {
				if (e.tick <= high_tick_) {
					mark_event_line(q);
				}
				it->second.erase(it->second.begin() + i);
				if (it->second.empty()) {
					events_.erase(it);
				}
				return true;
			}
		}
		return false;
	}
	const int64_t back = tick_ - e.tick + 1;
	if (back > ring_n_) {
		return false;
	}
	auto it = events_.find(e.tick);
	if (it == events_.end()) {
		return false;
	}
	size_t at = it->second.size();
	for (size_t i = 0; i < it->second.size(); ++i) {
		const Event &q = it->second[i];
		if (same_event(q, e)) {
			at = i;
			break;
		}
	}
	if (at == it->second.size()) {
		return false;
	}
	const int64_t target = tick_;
	mark_event_line(it->second[at]);
	rw_cause = RW_REMOVE;
	rewind(int32_t(back));
	it = events_.find(e.tick);
	it->second.erase(it->second.begin() + at);
	if (it->second.empty()) {
		events_.erase(it);
	}
	step_to(target);
	return true;
}

int Engine::replace_events(const std::vector<Event> &rem, const std::vector<Event> &add, std::vector<char> &ok,
		const std::vector<Event> *now) {
	auto match = [](const Event &q, const Event &e) {
		return q.kind == e.kind && q.piece == e.piece && q.mode == e.mode && (e.kind != EV_PUT || q.uid == e.uid);
	};
	auto in_window = [&](int64_t t) { return t > tick_ || tick_ - t + 1 <= ring_n_; };
	int64_t lo = INT64_MAX; // the earliest tick replayed (the rewind goes to lo - 1)
	for (const Event &e : rem) {
		if (e.tick <= tick_ && in_window(e.tick)) {
			lo = std::min(lo, e.tick);
		}
	}
	if (now) {
		for (const Event &e : *now) {
			if (e.tick < tick_ && tick_ - e.tick <= ring_n_) {
				lo = std::min(lo, e.tick + 1);
			}
		}
	}
	ok.assign(add.size(), 0);
	for (size_t i = 0; i < add.size(); ++i) {
		if (!in_window(add[i].tick)) {
			stats.late_refused++;
			continue;
		}
		ok[i] = 1;
		if (add[i].tick <= tick_) {
			lo = std::min(lo, add[i].tick);
		}
	}
	const int64_t target = tick_;
	if (lo != INT64_MAX && lo <= target) {
		rw_cause = RW_BATCH;
		rewind(int32_t(target - lo + 1));
	}
	int n = 0;
	for (const Event &e : rem) {
		if (e.tick <= target && target - e.tick + 1 > ring_n_) {
			continue;
		}
		auto it = events_.find(e.tick);
		if (it == events_.end()) {
			continue;
		}
		for (size_t i = 0; i < it->second.size(); ++i) {
			if (match(it->second[i], e)) {
				if (e.tick <= high_tick_) {
					mark_event_line(it->second[i]);
				}
				it->second.erase(it->second.begin() + ptrdiff_t(i));
				if (it->second.empty()) {
					events_.erase(it);
				}
				n++;
				break;
			}
		}
	}
	for (size_t i = 0; i < add.size(); ++i) {
		if (!ok[i]) {
			continue;
		}
		events_[add[i].tick].push_back(add[i]);
		if (add[i].tick <= high_tick_) {
			mark_event_line(add[i]);
		}
	}
	if (now) {
		for (const Event &e : *now) {
			if (e.tick > target || target - e.tick > ring_n_) {
				stats.late_refused++;
				continue;
			}
			if (e.tick > tick_) {
				step_to(e.tick);
			}
			apply_now(e);
		}
	}
	if (tick_ < target) {
		step_to(target);
	}
	return n;
}

// ------------------------------------------------------------------ scoped replay (--belt-v2-scoped-replay)

void Engine::make_comps() {
	comps_dirty_ = false;
	const int32_t n = int32_t(lines.size());
	comp_.assign(size_t(n), -1);
	comp_lines_.clear();
	comp_sides_.clear();
	std::vector<int32_t> stack;
	for (int32_t s = 0; s < n; ++s) {
		if (comp_[size_t(s)] >= 0) {
			continue;
		}
		const int32_t c = int32_t(comp_lines_.size());
		comp_lines_.emplace_back();
		comp_[size_t(s)] = c;
		stack.push_back(s);
		while (!stack.empty()) {
			const int32_t li = stack.back();
			stack.pop_back();
			comp_lines_[size_t(c)].push_back(li);
			const Line &L = lines[size_t(li)];
			auto go = [&](int32_t x) {
				if (x >= 0 && x < n && comp_[size_t(x)] < 0) {
					comp_[size_t(x)] = c;
					stack.push_back(x);
				}
			};
			go(L.next_line);
			for (int32_t f : L.feeders) {
				go(f);
			}
			for (int32_t w : L.wakes) {
				go(w);
			}
			for (int32_t j : L.jlinks) {
				go(j);
			}
			if (L.jn >= 0 && L.end == END_SPLIT && size_t(L.jn) < sides.size()) {
				const SplitSide &S = sides[size_t(L.jn)];
				for (int h = 0; h < 2; ++h) {
					go(S.in_line[h]);
					go(S.out_line[h]);
				}
			}
		}
	}
	comp_sides_.assign(comp_lines_.size(), {});
	for (size_t si = 0; si < sides.size(); ++si) {
		int32_t c = -1;
		for (int h = 0; h < 2 && c < 0; ++h) {
			if (sides[si].in_line[h] >= 0) {
				c = comp_[size_t(sides[si].in_line[h])];
			} else if (sides[si].out_line[h] >= 0) {
				c = comp_[size_t(sides[si].out_line[h])];
			}
		}
		if (c >= 0) {
			comp_sides_[size_t(c)].push_back(int32_t(si));
		}
	}
	mask_.assign(size_t(n), 0);
	smask_.assign(sides.size(), 0);
	// (round 14, --belt-v2-scoped-order) each group's lines in stepping order and by id, for a scoped replay's ticks
	comp_order_.assign(comp_lines_.size(), {});
	for (int32_t li : order) {
		if (li >= 0 && li < n && comp_[size_t(li)] >= 0) {
			comp_order_[size_t(comp_[size_t(li)])].push_back(li);
		}
	}
	comp_ids_ = comp_lines_;
	for (auto &v : comp_ids_) {
		std::sort(v.begin(), v.end());
	}
}

int32_t Engine::event_line(const Event &e) const {
	if (e.kind == EV_SIDE_BITS) {
		return side_idx_.count(e.piece) ? -2 : -1;
	}
	return e.piece >= 0 ? line_of_piece(e.piece) : -1;
}

// A replay of the group of line li from tick `from`: false (the whole engine as before) when a record or event of
// the window can't be told apart by line (an id write, an event with no line or one that wrote more than two lines).
bool Engine::scope_begin(int32_t li, int64_t from) {
	if (!scoped_on_ || li < 0 || size_t(li) >= lines.size() || window_ <= 0 || from > tick_) {
		return false;
	}
	if (comps_dirty_ || comp_.size() != lines.size() || smask_.size() != sides.size()) {
		make_comps();
	}
	const int32_t c = comp_[size_t(li)];
	if (c < 0 || comp_lines_[size_t(c)].size() * 2 > lines.size()) {
		stats.scoped_fb_big++;
		return false; // (a group of half the engine or more: no gain)
	}
	for (int64_t t = from; t <= tick_; ++t) {
		const TickUndo *u = undo_at(t);
		if (!u || u->relabel_lines.size() != u->relabels.size()) {
			stats.scoped_fb_ids++;
			return false;
		}
		for (const auto &pl : u->relabel_lines) {
			// a relabel inside the group is taken out by the rewind and made again by the replay; one outside it stays;
			// one across the group's edge can't be split
			const bool a = pl.first >= 0 && size_t(pl.first) < comp_.size() && comp_[size_t(pl.first)] == c;
			const bool b = pl.second < 0 ? a : (size_t(pl.second) < comp_.size() && comp_[size_t(pl.second)] == c);
			if (pl.first < 0 || a != b) {
				stats.scoped_fb_ids++;
				return false;
			}
		}
	}
	for (auto it = events_.lower_bound(from); it != events_.end() && it->first <= tick_; ++it) {
		for (const Event &e : it->second) {
			if (event_line(e) == -1 && e.hit0 < 0) {
				stats.scoped_fb_event++;
				return false;
			}
		}
	}
	mask_comp_ = c;
	grp_scope_n_++;
	for (int32_t x : comp_lines_[size_t(c)]) {
		mask_[size_t(x)] = 1;
	}
	for (int32_t s : comp_sides_[size_t(c)]) {
		smask_[size_t(s)] = 1;
	}
	masked_ = true;
	broken_ = false;
	scoped_backup_.clear();
	stats.scoped_replays++;
	stats.scoped_lines += int64_t(comp_lines_[size_t(c)].size());
	return true;
}

void Engine::scope_end(int64_t from, int64_t target) {
	masked_ = false;
	for (int32_t x : comp_lines_[size_t(mask_comp_)]) {
		mask_[size_t(x)] = 0;
	}
	for (int32_t s : comp_sides_[size_t(mask_comp_)]) {
		smask_[size_t(s)] = 0;
	}
	mask_comp_ = -1;
	std::vector<int32_t> restored_ids;
	if (!scoped_backup_.lines.empty() || !scoped_backup_.sides.empty() || !scoped_backup_.pieces.empty()) {
		restored_ids.reserve(scoped_backup_.lines.size());
		for (const BrokenLineBackup &b : scoped_backup_.lines) {
			Line &L = lines[size_t(b.state.id)];
			for (size_t q = size_t(std::max(L.head, int32_t(0))); q < L.items.size(); ++q) {
				owner_erase(L.items[q].uid, L.id);
			}
			L = b.state;
			L.homog_valid_ = false;
			reindex_restored(L);
			restored_ids.push_back(L.id);
		}
		for (const BrokenSideBackup &bs : scoped_backup_.sides) {
			SplitSide &S = sides[size_t(bs.side)];
			S.out_turn = bs.out_turn;
			S.last_in = bs.last_in;
			S.taught = bs.taught;
			S.touched = bs.touched;
			S.packed_front[0] = bs.packed_front[0];
			S.packed_front[1] = bs.packed_front[1];
			S.front_removed[0] = bs.front_removed[0];
			S.front_removed[1] = bs.front_removed[1];
			S.pred.possible_states = bs.possible_states;
			S.pred.pred_mode = bs.pred_mode;
			S.pred.confidence = bs.confidence;
			S.pred.half_blocked_mask = bs.half_blocked_mask;
			S.pred.visually_equiv = bs.visually_equiv;
			S.pred.last_crossing_tick = bs.last_crossing_tick;
			S.pred.next_crossing_tick = bs.next_crossing_tick;
			S.pred.output_space[0] = bs.output_space[0];
			S.pred.output_space[1] = bs.output_space[1];
			S.pred.output_free_tick[0] = bs.output_free_tick[0];
			S.pred.output_free_tick[1] = bs.output_free_tick[1];
			S.pred.last_verified_tick = bs.last_verified_tick;
			S.pred.next_audit_tick = bs.next_audit_tick;
			S.pred.consec_verified = bs.consec_verified;
			S.pred.last_in_crossing_tick[0] = bs.last_in_crossing_tick[0];
			S.pred.last_in_crossing_tick[1] = bs.last_in_crossing_tick[1];
			S.pred.topo_gen = bs.topo_gen;
			S.pred.prune_cross_after(from - 1);
		}
		if (!scoped_backup_.sides.empty()) {
			mark_audit_heap_dirty();
		}
		for (const BrokenPieceBackup &bp : scoped_backup_.pieces) {
			Piece &P = pieces[size_t(bp.piece)];
			P.stopped = bp.stopped;
			P.unread_ext = bp.unread_ext;
			P.ext_wall = bp.ext_wall;
			P.touched = bp.touched;
		}
		scoped_backup_.clear();
	}
	if (broken_) {
		// a line outside the group was written: the whole engine back and forward again (its records are whole: the
		// oldest save of a line in the window wins)
		broken_ = false;
		stats.scoped_fallbacks++;
		if (tick_ - from + 1 <= ring_n_) {
			rw_cause = RW_SCOPE_FB;
			rewind(int32_t(tick_ - from + 1));
			for (int32_t lid : restored_ids) {
				reindex_restored(lines[size_t(lid)]);
			}
			step_to(target);
		}
	}
}

// (round 14, --belt-v2-scoped-events) Puts (each on a piece's line) in one scoped rewind and replay per line group, to
// the oldest of the group's the window holds; a group that can't be scoped as the whole-engine batch (one rewind).
int Engine::add_events_grouped(const std::vector<Event> &puts) {
	int dropped = 0;
	if (comps_dirty_ || comp_.size() != lines.size() || smask_.size() != sides.size()) {
		make_comps();
	}
	std::map<int32_t, std::vector<const Event *>> by;
	std::vector<const Event *> whole;
	for (const Event &e : puts) {
		const int32_t li = e.piece >= 0 ? line_of_piece(e.piece) : -1;
		const int32_t c = li >= 0 && size_t(li) < comp_.size() ? comp_[size_t(li)] : -1;
		if (c < 0) {
			whole.push_back(&e);
		} else {
			by[c].push_back(&e);
		}
	}
	const int64_t target = tick_;
	auto lo_of = [&](const std::vector<const Event *> &v) {
		int64_t lo = INT64_MAX;
		for (const Event *e : v) {
			if (e->tick <= target && target - e->tick + 1 <= ring_n_) {
				lo = std::min(lo, e->tick);
			}
		}
		return lo;
	};
	auto put_all = [&](const std::vector<const Event *> &v, int64_t lo, bool rw) {
		for (const Event *e : v) {
			if (e->tick <= target && (!rw || e->tick < lo)) {
				if (!add_event(*e)) {
					dropped++;
				}
				continue;
			}
			add_event(*e); // (ahead of the rewound engine: queued)
		}
	};
	for (auto &g : by) {
		const int64_t lo = lo_of(g.second);
		const int32_t li = line_of_piece(g.second.front()->piece);
		if (lo != INT64_MAX && scope_begin(li, lo)) {
			rewind(int32_t(target - lo + 1));
			put_all(g.second, lo, true);
			step_to(target);
			scope_end(lo, target);
		} else {
			whole.insert(whole.end(), g.second.begin(), g.second.end());
		}
	}
	if (!whole.empty()) {
		const int64_t lo = lo_of(whole);
		rw_cause = RW_OTHER;
		const bool rw = lo != INT64_MAX && rewind(int32_t(target - lo + 1));
		put_all(whole, lo, rw);
		if (rw) {
			step_to(target);
		}
	}
	return dropped;
}

bool Engine::add_event_in(const Event &e, int32_t li) {
	if (e.tick > tick_ || !scope_begin(li, e.tick)) {
		return add_event(e);
	}
	const int64_t target = tick_;
	const bool r = add_event(e);
	scope_end(e.tick, target);
	return r;
}

bool Engine::remove_event_in(const Event &e, int32_t li) {
	if (e.tick > tick_ || !scope_begin(li, e.tick)) {
		return remove_event(e);
	}
	const int64_t target = tick_;
	const bool r = remove_event(e);
	scope_end(e.tick, target);
	return r;
}

void Engine::resolve_takes(int64_t t, std::vector<uint64_t> &out) {
	out.clear();
	take_more_.clear();
	take_more_i_.clear();
	take_part_.clear();
	auto it = events_.find(t);
	if (it == events_.end()) {
		return;
	}
	for (size_t ei = 0; ei < it->second.size(); ++ei) {
		const Event &e = it->second[ei];
		uint64_t uid = 0;
		if (e.kind == EV_TAKE_RULE && e.mode == TAKE_HAND) {
			// (--belt-v2-predict-takes) an inserter's pick (`ie` kind 1): the hindmost item of its kind on the lane the hand
			// was over, as it stood the tick before (docs/belt-v2/G4.md: near lane, hindmost), else on the next lane named;
			// as many items as the hand took (stacks counted); never an item another take of this tick has
			int32_t need = std::max<int32_t>(1, e.stack);
			for (size_t pk = 0; pk <= e.uids.size() && need > 0; ++pk) {
				const int64_t key = pk == 0 ? e.piece : int64_t(e.uids[pk - 1]);
				const int32_t pi = piece_index(key);
				if (pi < 0 || pieces[pi].line < 0) {
					continue;
				}
				const Line &L = lines[pieces[pi].line];
				const int32_t lo = pieces[pi].off, hi = lo + pieces[pi].length;
				line_places(L, scratch_places_);
				bool beside = false;
				for (int32_t i = int32_t(scratch_places_.size()) - 1; i >= 0 && need > 0; --i) {
					if (scratch_places_[size_t(i)] < lo || scratch_places_[size_t(i)] >= hi) {
						beside = beside || (scratch_places_[size_t(i)] >= lo - 256 && scratch_places_[size_t(i)] < hi + 256 &&
								(e.item_kind == 0 || L.items[size_t(L.head + i)].kind == e.item_kind));
						continue;
					}
					const Item &itm = L.items[size_t(L.head + i)];
					if (e.item_kind != 0 && itm.kind != e.item_kind) {
						continue;
					}
					bool dup = itm.uid == uid;
					for (size_t k = 0; k < out.size() && !dup; ++k) {
						dup = out[k] == itm.uid;
					}
					for (size_t k = 0; k < take_more_.size() && !dup; ++k) {
						dup = take_more_[k] == itm.uid;
					}
					if (dup) {
						continue;
					}
					if (take_part && need < itm.stack) {
						// (The hand has room for a part of the stack: the rest stays on the belt, under its own id.)
						take_part_.push_back({ itm.uid, int32_t(ei), need });
						need = 0;
						break;
					}
					if (uid == 0) {
						uid = itm.uid;
					} else {
						take_more_.push_back(itm.uid);
						take_more_i_.push_back(int32_t(ei));
					}
					need -= std::max<int32_t>(1, itm.stack);
				}
				if (take_sure && pk == 0 && need > 0 && (uid != 0 || beside)) {
					// (The game goes to the other lane only when this one has none of the kind on the belt. Ours had some, fewer than the
					// hand took, or has some within a tile of the belt: the rest were on it in the game too. Taking them off the other
					// lane could empty a full one; the next read says.)
					stats.hand_takes_unsure++;
					break;
				}
			}
			if (uid != 0 || (!take_part_.empty() && take_part_.back().event == int32_t(ei))) {
				stats.hand_takes++;
			} else {
				stats.hand_takes_none++;
			}
		} else if (e.kind == EV_TAKE_RULE) {
			int32_t pi = piece_index(e.piece);
			if (pi >= 0 && pieces[pi].line >= 0) {
				const Line &L = lines[pieces[pi].line];
				const int32_t lo = pieces[pi].off, hi = lo + pieces[pi].length;
				line_places(L, scratch_places_);
				int32_t best = -1;
				for (size_t i = 0; i < scratch_places_.size(); ++i) {
					if (scratch_places_[i] >= lo && scratch_places_[i] < hi) {
						best = int32_t(i);
					}
				}
				if (best >= 0) {
					uid = L.items[L.head + best].uid;
				}
			}
		}
		out.push_back(uid);
	}
}

void Engine::take_from_stack(uint64_t uid, int32_t n) {
	const int32_t li = masked_ ? find_uid_scoped(uid) : find_uid(uid);
	if (li < 0) {
		return;
	}
	Line &L = lines[size_t(li)];
	if (flag_scope_escape(L)) {
		return;
	}
	for (size_t k = size_t(L.head); k < L.items.size(); ++k) {
		if (L.items[k].uid == uid) {
			if (L.items[k].stack > n) {
				save_items(L);
				L.items[k].stack -= n;
				L.homog_valid_ = false;
				stats.hand_takes_part++;
			}
			return;
		}
	}
}

// (--belt-v2-predict-takes) The hands' takes off lane `key` that the read of tick `r` has in it already: told to within
// `amount` ticks, their window holds r.
void Engine::takes_read(int64_t key, int64_t r, std::vector<Event> &out) const {
	for (auto it = events_.upper_bound(r); it != events_.end() && it->first <= r + HAND_WITHIN_MAX; ++it) {
		for (const Event &e : it->second) {
			if (e.kind == EV_TAKE_RULE && e.mode == TAKE_HAND && it->first - e.amount <= r &&
					(e.piece == key || std::find(e.uids.begin(), e.uids.end(), uint64_t(key)) != e.uids.end())) {
				out.push_back(e);
			}
		}
	}
}

void Engine::cancel_put_retry(uint64_t uid, int64_t now) {
	for (auto it = events_.lower_bound(now + 1); it != events_.end();) {
		std::vector<Event> &v = it->second;
		for (size_t i = 0; i < v.size();) {
			if (v[i].kind == EV_PUT && v[i].mode == PUT_RULE && v[i].uid == uid) {
				if (mark_tick_ >= 0) {
					const int32_t li = v[i].piece >= 0 ? line_of_piece(v[i].piece) : -1;
					if (li >= 0) {
						mark_dirty(li, now);
					}
				}
				v.erase(v.begin() + ptrdiff_t(i));
			} else {
				++i;
			}
		}
		if (v.empty()) {
			it = events_.erase(it);
		} else {
			++it;
		}
	}
}

void Engine::rename_put_retry(uint64_t from, uint64_t to, int64_t now) {
	if (from == to) {
		return;
	}
	int8_t on_line = -1; // lazy check: -1 unknown, 0 absent, 1 present
	for (auto it = events_.lower_bound(now + 1); it != events_.end();) {
		std::vector<Event> &v = it->second;
		bool has_to = false;
		bool checked_to = false;
		for (size_t i = 0; i < v.size();) {
			if (v[i].kind == EV_PUT && v[i].mode == PUT_RULE && v[i].uid == from) {
				if (mark_tick_ >= 0) {
					const int32_t li = v[i].piece >= 0 ? line_of_piece(v[i].piece) : -1;
					if (li >= 0) {
						mark_dirty(li, now);
					}
				}
				if (it->first == now + 1) {
					if (on_line < 0) {
						on_line = (masked_ ? in_group_uid(to) : find_uid(to)) >= 0 ? 1 : 0;
					}
					if (!checked_to) {
						checked_to = true;
						has_to = on_line != 0;
						if (!has_to) {
							for (const Event &q : v) {
								if (q.kind == EV_PUT && q.uid == to) {
									has_to = true;
									break;
								}
							}
						}
					}
					if (!has_to) {
						v[i].uid = to;
						has_to = true;
						++i;
						continue;
					}
				}
				v.erase(v.begin() + ptrdiff_t(i));
			} else {
				++i;
			}
		}
		if (v.empty()) {
			it = events_.erase(it);
		} else {
			++it;
		}
	}
}

// A refused splitter correction must leave the physical item in place. Repeat this
// check on replay, since both input capacity and the crossing may have changed.
bool Engine::can_return(const Event &e) const {
	const int32_t src = line_of_piece(e.source_piece), dst = line_of_piece(e.piece);
	if (src < 0 || dst < 0 || src == dst || !e.uid) {
		return false;
	}
	const Line &input = lines[size_t(dst)], &output = lines[size_t(src)];
	if (input.pieces.empty() || input.pieces.front() != piece_index(e.piece) ||
			input.length <= 0 || (e.require_space && !input.blocks.empty() && input.blocks.front().place < GAP)) {
		return false;
	}
	const int32_t k = index_of(output, e.uid);
	if (k < 0 || index_of(input, e.uid) >= 0) {
		return false;
	}
	const Item &it = output.items[size_t(k)];
	if (it.kind != e.item_kind || it.stack != e.stack || it.put_tick < 0 ||
			it.put_tick != e.tick - e.amount || (it.from_line >= 0 && it.from_line != dst)) {
		return false;
	}
	const Piece &piece = pieces[size_t(piece_index(e.source_piece))];
	for (const Block &b : output.blocks) {
		if (k >= b.start && k < b.start + b.count) {
			int32_t pos = b.place;
			for (int32_t j = b.start + 1; j <= k; ++j) {
				pos += output.items[size_t(j)].gap;
			}
			return pos >= piece.off && pos < piece.off + piece.length;
		}
	}
	return false;
}

template <typename RebVec>
static bool preserve_packed_items(const Line &L, RebVec &v) {
	if (v.size() != size_t(L.count())) {
		return false;
	}
	std::unordered_map<uint64_t, const Item *> live;
	live.reserve(v.size());
	for (size_t k = size_t(L.head); k < L.items.size(); ++k) {
		live.emplace(L.items[k].uid, &L.items[k]);
	}
	for (auto &slot : v) {
		Item &item = slot.it;
		auto found = live.find(item.uid);
		if (!item.uid || found == live.end() || found->second->kind != item.kind || found->second->stack != item.stack) {
			return false;
		}
		item.from_line = found->second->from_line;
		item.put_tick = found->second->put_tick;
		item.spoil_tick = found->second->spoil_tick;
		live.erase(found);
	}
	return true;
}

template <typename RebVec>
static bool log_packed_slots(const Engine &eng, const Line &L, const RebVec &v, Engine::TickUndo &undo) {
	std::vector<int32_t> places;
	eng.line_places(L, places);
	if (places.size() != v.size()) {
		return false;
	}
	// Cycle-decompose ID swaps in slot order; permit longer runs (up to 64 swaps across a packed bus run).
	std::array<std::pair<uint64_t, uint64_t>, 64> changes;
	size_t count = 0;
	for (size_t i = 0; i < v.size(); ++i) {
		const Item &before = L.items[size_t(L.head) + i];
		const Item &after = v[i].it;
		const int32_t p = places[i], q = v[i].place;
		if (before.kind != after.kind || before.stack != after.stack ||
				p < 0 || q < 0 || p >= L.length || q >= L.length || std::abs(q - p) >= GAP ||
				(p != q && eng.piece_at(L, p) != eng.piece_at(L, q))) {
			return false;
		}
		if (before.uid != after.uid) {
			if (count == changes.size()) {
				return false;
			}
			changes[count++] = { before.uid, after.uid };
		}
	}
	for (size_t i = 0; i < count; ++i) {
		const uint64_t a = changes[i].first, b = changes[i].second;
		if (a == b) {
			continue;
		}
		size_t j = i + 1;
		while (j < count && changes[j].first != b) {
			++j;
		}
		if (j == count) {
			return false;
		}
		changes[j].first = a;
	}
	for (size_t i = 0; i < count; ++i) {
		if (changes[i].first != changes[i].second) {
			undo.relabels.push_back(changes[i]);
			undo.relabel_lines.emplace_back(L.id, L.id);
		}
	}
	return true;
}

void Engine::apply_after(const Event &e, int64_t now) {
	auto sanitize_prov = [&](Item &it) {
		if (provisional(it.uid)) {
			it.put_tick = -1;
			it.from_line = -1;
			return;
		}
		if (it.put_tick > now) {
			it.put_tick = -1;
			it.from_line = -1;
		}
		if (it.from_line >= 0 && (size_t(it.from_line) >= lines.size() || lines[size_t(it.from_line)].pieces.empty())) {
			it.from_line = -1;
			it.put_tick = -1;
		}
	};
	switch (e.kind) {
		case EV_PUT: {
			int32_t pi = piece_index(e.piece);
			if (pi < 0 || pieces[pi].line < 0) {
				return;
			}
			Line &L = lines[pieces[pi].line];
			if (flag_scope_escape(L)) {
				return;
			}
			Item it;
			it.uid = e.uid;
			it.kind = e.item_kind;
			it.stack = e.stack;
			it.spoil_tick = e.spoil_tick;
			int32_t at = pieces[pi].off + e.pos;
			if (e.mode == PUT_ONCE || e.mode == PUT_RULE) {
				if (e.uid != 0) {
					const int32_t existing = masked_ ? find_uid_scoped(e.uid) : find_uid(e.uid);
					if (existing >= 0) {
						Line &E = lines[size_t(existing)];
						if (flag_scope_escape(E)) {
							return;
						}
						if (e.mode == PUT_ONCE) {
							for (int32_t k = E.head; k < int32_t(E.items.size()); ++k) {
								if (E.items[size_t(k)].uid == e.uid) {
									if (e.stack > E.items[size_t(k)].stack) {
										save_items(E);
										E.items[size_t(k)].stack = e.stack;
										if (e.spoil_tick > 0) {
											E.items[size_t(k)].spoil_tick = e.spoil_tick;
											recompute_line_spoil(E);
										}
									}
									break;
								}
							}
							if (det_cfg.on() && E.id != L.id && e.piece >= 0 && !masked_) {
								queue_bp_verify_ask(e.piece);
							}
						}
						return; // already live on L or another line: do not duplicate
					}
				}
			}
			if (det_cfg.on() && e.mode == PUT_ONCE && provisional(e.uid)) {
				bool blocked = pieces[size_t(pi)].stopped || at < 0 || at >= L.length;
				if (!blocked) {
					line_places(L, scratch_places_);
					for (int32_t x : scratch_places_) {
						if (std::abs(x - at) < GAP) {
							blocked = true;
							break;
						}
					}
				}
				if (blocked) {
					if (!masked_ && e.piece >= 0) {
						queue_bp_verify_ask(e.piece);
					}
					return; // Never falsely claim landing on a blocked/full lane.
				}
			}
			if (e.mode == PUT_RULE) {
				if (det_cfg.on() && provisional(e.uid) && pieces[size_t(pi)].stopped) {
					if (!masked_ && e.piece >= 0) {
						queue_bp_verify_ask(e.piece);
					}
					return;
				}
				line_places(L, scratch_places_);
				for (int32_t x : scratch_places_) {
					if (x > at) {
						break;
					}
					if (at - x < GAP) {
						at = x + GAP; // taken: behind the item in front
					}
				}
				const int32_t piece_end = pieces[pi].off + pieces[pi].length;
				const bool short_piece = pieces[pi].length < 256;
				const int32_t same_line_limit = short_piece
						? std::min<int32_t>(L.length, piece_end + GAP)
						: piece_end;
				if (at >= same_line_limit) {
					// Short congested frontier piece at the back of L (e.g. split curve/underground-exit edge):
					// push onto unique straight upstream feeder line if within upstream pushback reach (< GAP).
					if (short_piece && piece_end == L.length && L.feeders.size() == 1) {
						const int32_t fi = L.feeders[0];
						if (fi >= 0 && fi != L.id && size_t(fi) < lines.size()) {
							Line &F = lines[size_t(fi)];
							if (!flag_scope_escape(F) && F.length > 0 && F.next_line == L.id) {
								int32_t f_at = at - L.length;
								const int32_t f_limit = std::min<int32_t>(F.length, GAP);
								if (f_at >= 0 && f_at < f_limit) {
									line_places(F, scratch_places_);
									for (int32_t fx : scratch_places_) {
										if (fx > f_at) {
											break;
										}
										if (f_at - fx < GAP) {
											f_at = fx + GAP;
										}
									}
									if (f_at < f_limit) {
										touch(F);
										insert_at(F, f_at, it);
										F.ledger.in_put++;
										wake(F);
										return;
									}
								}
							}
						}
					}
					// no room: tried again next tick (one try queued a tick, so a replay doesn't add another)
					const int32_t left = e.places.empty() ? PUT_WAIT_MAX : e.places[0];
					if (left > 0) {
						std::vector<Event> &nx = events_[now + 1];
						bool queued = false;
						for (const Event &o : nx) {
							queued = queued || (o.kind == EV_PUT && o.uid == e.uid);
						}
						if (!queued) {
							Event r = e;
							r.tick = now + 1;
							r.places = {left - 1};
							if (sched_order) {
								auto ins = nx.begin();
								while (ins != nx.end() && ins->kind != EV_NAMED && ins->kind != EV_RENAME &&
										ins->kind != EV_TAKE) {
									++ins;
								}
								nx.insert(ins, r);
							} else {
								nx.push_back(r);
							}
						}
						if (mark_tick_ >= 0) {
							mark_dirty(L.id, now); // (mark_log_: its later tries change the line too)
						}
					} else if (det_cfg.on() && !masked_ && e.piece >= 0) {
						queue_bp_verify_ask(e.piece);
					}
					return;
				}
			} else if ((e.mode == PUT_PLAIN || e.mode == PUT_WIRE || e.mode == PUT_RETURN) && e.uid != 0) {
				const int32_t existing = masked_ ? find_uid_scoped(e.uid) : find_uid(e.uid);
				if (e.mode != PUT_PLAIN) {
					const int32_t expected = e.source_piece < 0 ? -1 : line_of_piece(e.source_piece);
					// Validate both expected source line and atomic returnability before touching either line.
					if ((e.source_piece >= 0 && expected < 0) || existing != expected ||
							(e.mode == PUT_RETURN && !can_return(e))) {
						return;
					}
				}
				if (existing == L.id) {
					const int32_t k = index_of(L, e.uid);
					if (k >= 0) {
						line_places(L, scratch_places_);
						const int32_t cur_place = scratch_places_[size_t(k - L.head)];
						const Item &cur = L.items[size_t(k)];
						if (cur_place == at && cur.kind == it.kind && cur.stack == it.stack) {
							if (it.spoil_tick > 0 && cur.spoil_tick != it.spoil_tick) {
								save_items(L);
								L.items[size_t(k)].spoil_tick = it.spoil_tick;
								recompute_line_spoil(L);
							}
							return;
						}
						if (!provisional(it.uid) && cur.kind == it.kind && cur.stack == it.stack &&
								cur.put_tick >= 0 && cur.put_tick <= now) {
							it.put_tick = cur.put_tick;
							it.from_line = cur.from_line;
							sanitize_prov(it);
						}
						if (erase_local(L, e.uid)) {
							L.ledger.out_take++;
						}
					}
				} else if (existing >= 0) {
					Line &M = lines[size_t(existing)];
					if (flag_scope_escape(M)) {
						return;
					}
					if (erase_local(M, e.uid)) {
						M.ledger.out_take++;
						wake(M);
					}
				}
			}
			touch(L);
			insert_at(L, at, it);
			L.ledger.in_put++;
			wake(L);
			break;
		}
		case EV_TAKE:
		case EV_TAKE_RULE: {
			if (e.uid == 0) {
				return;
			}
			// (M2 P2: the uid index, not a scan of every line; the hint's line first when it holds a copy too)
			// TAKE_LOCAL removes ONLY from e.piece's line and never falls back to global find_uid on replay.
			const int32_t hint = e.piece >= 0 ? line_of_piece(e.piece) : -1;
			int32_t li = -1;
			if (hint >= 0 && index_of(lines[size_t(hint)], e.uid) >= 0) {
				li = hint;
			} else if (!(e.kind == EV_TAKE && e.mode == TAKE_LOCAL)) {
				scan_site_ = 2;
				li = masked_ ? find_uid_scoped(e.uid) : find_uid(e.uid);
				scan_site_ = 0;
			}
			if (li >= 0) {
				Line &L = lines[size_t(li)];
				if (flag_scope_escape(L)) {
					return;
				}
				if (remove_uid(L, e.uid)) {
					L.ledger.out_take++;
					note_split_front_removed(L, e.uid);
					wake(L);
					if (det_cfg.bp_on()) {
						L.bp.computed_tick = -1;
						L.bp.computed_serial = -1;
						if (e.kind == EV_TAKE_RULE) {
							if (L.bp.ins_next_take_tick >= 0 && now > L.bp.ins_next_take_tick) {
								L.bp.ins_take_cadence = int32_t(now - L.bp.ins_next_take_tick);
							}
							L.bp.ins_next_take_tick = (L.bp.ins_take_cadence > 0) ? (now + L.bp.ins_take_cadence) : now;
						}
						propagate_upstream_change(L.id, now, VREASON_INSERTER);
					}
				}
			}
			if (sched_order && e.kind == EV_TAKE && provisional(e.uid)) {
				cancel_put_retry(e.uid, now);
			}
			break;
		}
		case EV_SINK: {
			int32_t li = line_of_piece(e.piece);
			if (li < 0) {
				return;
			}
			Line &L = lines[li];
			if (flag_scope_escape(L)) {
				return;
			}
			if (e.mode == 2) {
				// (edge flow) the line's front piece only: a lane the bridge says leads out
				if (L.end != END_SINK || L.pieces.empty() || pieces[size_t(L.pieces.front())].key != e.piece) {
					return;
				}
				touch(L);
				L.sink_free = true;
				L.sink_budget = std::max(0, e.amount);
				L.stand_still = false;
				L.sink_wall = 0;
				wake(L);
				if (det_cfg.bp_on()) {
					L.bp.computed_tick = -1;
					propagate_upstream_change(L.id, now, VREASON_DOWNSTREAM_CHANGE);
				}
				break;
			}
			touch(L);
			L.sink_free = e.mode != 0;
			L.sink_budget = -1;
			L.stand_still = false;
			L.sink_wall = (e.mode == 0 && sink_wall_hold && e.pos > 0 && e.pos < GAP) ? e.pos : 0;
			wake(L);
			if (det_cfg.bp_on()) {
				L.bp.computed_tick = -1;
				propagate_upstream_change(L.id, now, VREASON_DOWNSTREAM_CHANGE);
			}
			break;
		}
		case EV_NAMED: {
			if (e.mode == 2) {
				if (e.uids.empty() || e.uids.size() != e.snap.size()) {
					return;
				}
				const int32_t pi = piece_index(e.piece);
				if (pi < 0 || pieces[size_t(pi)].line < 0) {
					return;
				}
				Line &L = lines[size_t(pieces[size_t(pi)].line)];
				if (flag_scope_escape(L)) {
					return;
				}
				line_places(L, scratch_places_);
				const size_t n = e.uids.size();
				std::vector<int32_t> slot_oi(n, -1);
				std::unordered_set<uint64_t> old_set;
				std::unordered_set<uint64_t> new_set;
				old_set.reserve(n);
				new_set.reserve(n);
				for (size_t j = 0; j < n; ++j) {
					const int32_t want_j = pieces[size_t(pi)].off + e.snap[j].pos;
					int32_t found_q = -1;
					for (size_t q = 0; q < scratch_places_.size(); ++q) {
						if (scratch_places_[q] == want_j && L.items[size_t(L.head) + q].uid == e.uids[j]) {
							found_q = int32_t(q);
							break;
						}
					}
					if (found_q < 0 || e.snap[j].uid == 0 || !new_set.insert(e.snap[j].uid).second) {
						return;
					}
					slot_oi[j] = found_q;
					old_set.insert(e.uids[j]);
				}
				std::vector<uint64_t> pool;
				for (uint64_t u : e.uids) {
					if (u != 0 && !new_set.count(u)) {
						pool.push_back(u);
					}
				}
				struct ExtSwap {
					int32_t li;
					int32_t k;
					uint64_t old_uid;
					uint64_t new_uid;
				};
				std::vector<ExtSwap> ext_swaps;
				for (size_t j = 0; j < n; ++j) {
					const uint64_t target = e.snap[j].uid;
					if (old_set.count(target)) {
						continue;
					}
					const int32_t tli = masked_ ? find_uid_scoped(target) : find_uid(target);
					if (scoped_relabel && masked_ && tli >= 0 && tli != L.id &&
							size_t(tli) < mask_.size() && !mask_[size_t(tli)]) {
						flag_scope_escape(lines[size_t(tli)]);
						return;
					}
					if (tli < 0) {
						continue;
					}
					if (tli != L.id && flag_scope_escape(lines[size_t(tli)])) {
						return;
					}
					const int32_t tk = index_of(lines[size_t(tli)], target);
					if (tk < 0) {
						continue;
					}
					if (pool.empty()) {
						return;
					}
					uint64_t rep = pool.back();
					pool.pop_back();
					// (a name of another kind or stack: it would carry the wrong picture, and the item there keeps its own. An
					// unknown name then, made from the freed one so that a replay gives the same; the wire's count from 0 up)
					const Item &there = lines[size_t(tli)].items[size_t(tk)];
					for (size_t i = 0; i < n; ++i) {
						const Item &old = L.items[size_t(L.head) + size_t(slot_oi[i])];
						if (e.uids[i] == rep && (old.kind != there.kind || old.stack != there.stack)) {
							rep = PROV_TEMP | 0x800000 | (rep & 0x7FFFFF);
							break;
						}
					}
					ext_swaps.push_back({ tli, tk, target, rep });
				}
				std::unordered_set<int32_t> saved_lines;
				for (const ExtSwap &sw : ext_swaps) {
					if (saved_lines.insert(sw.li).second) {
						save_items(lines[size_t(sw.li)]);
					}
				}
				if (saved_lines.insert(L.id).second) {
					save_items(L);
				}
				for (size_t j = 0; j < n; ++j) {
					owner_erase(e.uids[j], L.id);
				}
				for (const ExtSwap &sw : ext_swaps) {
					Line &TM = lines[size_t(sw.li)];
					owner_erase(sw.old_uid, TM.id);
					owner_insert(sw.new_uid, TM.id);
					grp_note(sw.new_uid);
					const bool tm_head = (sw.k == TM.head);
					TM.items[size_t(sw.k)].uid = sw.new_uid;
					if (provisional(sw.new_uid)) {
						TM.items[size_t(sw.k)].put_tick = -1;
						TM.items[size_t(sw.k)].from_line = -1;
					}
					if (tm_head) {
						note_front_name(sw.old_uid, sw.new_uid, TM.id);
					}
				}
				for (size_t j = 0; j < n; ++j) {
					const SnapItem &s = e.snap[j];
					const int32_t oi_j = slot_oi[j];
					Item &dst = L.items[size_t(L.head) + size_t(oi_j)];
					const bool was_head = (oi_j == 0);
					const uint64_t prev_uid = dst.uid;
					dst.uid = s.uid;
					owner_insert(s.uid, L.id);
					grp_note(s.uid);
					if (was_head && prev_uid != s.uid) {
						note_front_name(prev_uid, s.uid, L.id);
					}
					if (provisional(s.uid) || dst.kind != s.kind || dst.stack != s.stack) {
						dst.put_tick = -1;
						dst.from_line = -1;
					}
					dst.kind = s.kind;
					dst.stack = s.stack;
					if (s.spoil_tick > 0) {
						dst.spoil_tick = s.spoil_tick;
					}
				}
				recompute_line_spoil(L);
				stats.named_same += int64_t(n);
				return;
			}
			if (e.uids.size() < 2) {
				return;
			}
			const int32_t pi = piece_index(e.piece);
			if (pi < 0 || pieces[pi].line < 0) {
				return;
			}
			Line &L = lines[pieces[pi].line];
			if (flag_scope_escape(L)) {
				return;
			}
			const int32_t want = pieces[pi].off + e.pos;
			line_places(L, scratch_places_);
			int32_t ours = -1, theirs = -1, oi = -1;
			for (size_t q = 0; q < scratch_places_.size(); ++q) {
				const uint64_t u = L.items[L.head + q].uid;
				if (u == e.uids[0]) {
					ours = scratch_places_[q];
					oi = int32_t(q);
				} else if (u == e.uids[1]) {
					theirs = scratch_places_[q];
				}
			}
			const int32_t mi = (ours < 0 && e.uids[0] != 0)
					? (masked_ ? find_uid_scoped(e.uids[0]) : find_uid(e.uids[0])) : -1;
			const int32_t ti = (theirs < 0 && e.uids[1] != 0 && e.uids[1] != e.uids[0])
					? (masked_ ? find_uid_scoped(e.uids[1]) : find_uid(e.uids[1])) : -1;
			// Check ALL scope escapes BEFORE mutating any line or cancelling retries.
			if (mi >= 0 && mi != L.id && flag_scope_escape(lines[size_t(mi)])) {
				return;
			}
			if (ti >= 0 && ti != L.id && flag_scope_escape(lines[size_t(ti)])) {
				return;
			}
			if (sched_order) {
				cancel_put_retry(e.uids[0], now);
			}
			if (ours == want && theirs < 0) {
				if (ti >= 0 && ti != L.id) {
					Line &TM = lines[size_t(ti)];
					if (remove_uid(TM, e.uids[1])) {
						TM.ledger.out_take++;
						wake(TM);
					}
				}
				save_items(L);
				owner_erase(e.uids[0], L.id);
				owner_insert(e.uids[1], L.id);
				grp_note(e.uids[1]);
				Item &dst = L.items[L.head + oi];
				const bool was_head = (oi == 0);
				dst.uid = e.uids[1];
				if (was_head) {
					note_front_name(e.uids[0], e.uids[1], L.id);
				}
				if (provisional(e.uids[1])) {
					dst.put_tick = -1;
					dst.from_line = -1;
				}
				if (e.spoil_tick > 0) {
					dst.spoil_tick = e.spoil_tick;
					recompute_line_spoil(L);
				}
				if (e.mode == 1) {
					// (BUS_READ_REKIND) the read's kind and stack too: the item is the game's in every way, nothing moves
					if (dst.kind != e.item_kind || dst.stack != e.stack) {
						dst.put_tick = -1;
						dst.from_line = -1;
					}
					dst.kind = e.item_kind;
					dst.stack = e.stack;
				}
				stats.named_same++;
				return;
			}
			if (theirs == want) {
				stats.named_same++;
				if (ours >= 0 && remove_uid(L, e.uids[0])) {
					L.ledger.out_take++;
					wake(L);
				} else if (mi >= 0 && mi != L.id) {
					Line &M = lines[size_t(mi)];
					if (remove_uid(M, e.uids[0])) {
						M.ledger.out_take++;
						wake(M);
					}
				}
				return;
			}
			if (e.flags & EVF_WIRE) {
				// Wire in-place renames never relocate or cross-line-steal items if a replay shifted the piece.
				return;
			}
			Item it;
			it.uid = e.uids[1];
			it.kind = e.item_kind;
			it.stack = e.stack;
			it.spoil_tick = e.spoil_tick;
			if (ours >= 0) {
				it.kind = L.items[L.head + oi].kind;
				it.stack = L.items[L.head + oi].stack;
				if (it.spoil_tick <= 0) {
					it.spoil_tick = L.items[L.head + oi].spoil_tick;
				}
				remove_uid(L, e.uids[0]);
				L.ledger.out_take++;
			} else if (mi >= 0 && mi != L.id) {
				Line &M = lines[size_t(mi)];
				if (remove_uid(M, e.uids[0])) {
					M.ledger.out_take++;
					wake(M);
				}
			}
			if (theirs >= 0) {
				remove_uid(L, e.uids[1]);
				L.ledger.out_take++;
			} else if (ti >= 0 && ti != L.id) {
				Line &TM = lines[size_t(ti)];
				if (remove_uid(TM, e.uids[1])) {
					TM.ledger.out_take++;
					wake(TM);
				}
			}
			touch(L);
			insert_at(L, want, it);
			L.ledger.in_put++;
			wake(L);
			stats.named_moved++;
			break;
		}
		case EV_RENAME: {
			if (e.uids.size() < 2) {
				return;
			}
			if (e.uids[0] == e.uids[1]) {
				return;
			}
			const int32_t hint = e.piece >= 0 ? line_of_piece(e.piece) : -1;
			int32_t li = -1;
			int32_t k = -1;
			if (hint >= 0) {
				k = index_of(lines[size_t(hint)], e.uids[0]);
				if (k >= 0) {
					li = hint;
				}
			}
			if (li < 0 && e.uids[0] != 0) {
				li = masked_ ? find_uid_scoped(e.uids[0]) : find_uid(e.uids[0]);
				if (li >= 0) {
					k = index_of(lines[size_t(li)], e.uids[0]);
				}
			}
			if (li >= 0 && k >= 0) {
				Line &L = lines[size_t(li)];
				if (flag_scope_escape(L)) {
					return;
				}
				const int32_t tli = e.uids[1] != 0
						? (masked_ ? find_uid_scoped(e.uids[1]) : find_uid(e.uids[1])) : -1;
				if (tli >= 0) {
					if (tli != L.id && flag_scope_escape(lines[size_t(tli)])) {
						return;
					}
					if (provisional(e.uids[0])) {
						// Target authoritative UID already lives on tli (same or another line):
						// keep e.uids[0] provisional in place rather than punching a hole on L or stealing from tli.
						if (sched_order) {
							cancel_put_retry(e.uids[0], now);
							cancel_put_retry(e.uids[1], now);
						}
						return;
					}
					// Non-provisional item: refuse overwrite so no duplicate is created
					return;
				}
				save_items(L);
				const bool was_head = (k == L.head);
				owner_erase(e.uids[0], L.id);
				owner_insert(e.uids[1], L.id);
				grp_note(e.uids[1]);
				L.items[size_t(k)].uid = e.uids[1];
				if (was_head) {
					note_front_name(e.uids[0], e.uids[1], L.id);
				}
				if (provisional(e.uids[1])) {
					L.items[size_t(k)].put_tick = -1;
					L.items[size_t(k)].from_line = -1;
				}
				if (sched_order) {
					cancel_put_retry(e.uids[0], now);
					cancel_put_retry(e.uids[1], now);
				}
				return;
			}
			if (sched_order) {
				rename_put_retry(e.uids[0], e.uids[1], now);
			}
			break;
		}
		case EV_REBUILD: {
			int32_t li = line_of_piece(e.piece);
			if (li < 0) {
				return;
			}
			Line &L = lines[li];
			if (flag_scope_escape(L)) {
				return;
			}
			// O(N) lookup of L's current live items for provenance & fast same-line check
			std::unordered_map<uint64_t, int32_t> cur_idx;
			cur_idx.reserve(size_t(L.count()) + 1);
			for (int32_t k = L.head; k < int32_t(L.items.size()); ++k) {
				if (L.items[size_t(k)].uid != 0) {
					cur_idx.emplace(L.items[size_t(k)].uid, k);
				}
			}
			struct RebItem {
				int32_t place;
				Item it;
				uint8_t flags;
			};
			std::vector<RebItem> raw;
			raw.reserve(e.snap.size());
			// A pending correction describes only its original pieces. Keep live
			// items on extensions at their replayed positions, including any
			// motion since the patch. The UID pass below prefers observed items.
			if (!e.snap_pieces.empty()) {
				line_places(L, scratch_places_);
				for (size_t q = 0; q < scratch_places_.size(); ++q) {
					const int32_t place = scratch_places_[q];
					const int32_t pi = piece_at(L, place);
					if (pi >= 0 && !std::binary_search(e.snap_pieces.begin(), e.snap_pieces.end(), pieces[size_t(pi)].key)) {
						raw.push_back({ place, L.items[size_t(L.head) + q], 0 });
					}
				}
			}
			for (const SnapItem &s : e.snap) {
				int32_t pi = piece_index(s.piece);
				if (pi < 0 || pieces[pi].line != li) {
					continue;
				}
				Item it;
				it.uid = s.uid;
				it.kind = s.kind;
				it.stack = s.stack;
				it.observed_gap = s.observed_gap;
				it.spoil_tick = s.spoil_tick;
				if (!provisional(s.uid)) {
					auto cit = s.uid != 0 ? cur_idx.find(s.uid) : cur_idx.end();
					if (cit != cur_idx.end()) {
						const Item &cur = L.items[size_t(cit->second)];
						if (cur.kind == s.kind && cur.stack == s.stack && cur.put_tick >= 0 && cur.put_tick <= now) {
							it.put_tick = cur.put_tick;
							it.from_line = cur.from_line;
						} else if (s.put_tick >= 0 && s.put_tick <= now) {
							it.put_tick = s.put_tick;
							it.from_line = s.from_line;
						}
					} else if (s.put_tick >= 0 && s.put_tick <= now) {
						it.put_tick = s.put_tick;
						it.from_line = s.from_line;
					}
					sanitize_prov(it);
				}
				raw.push_back({ pieces[pi].off + s.pos, it, s.flags });
			}
			if (e.packed_permutation && (raw.size() != e.snap.size() || !preserve_packed_items(L, raw))) {
				return;
			}
			std::stable_sort(raw.begin(), raw.end(), [](const RebItem &a, const RebItem &b) {
				return a.place < b.place || (a.place == b.place && a.it.uid < b.it.uid);
			});
			// Deduplicate same-line authoritative UIDs (preferring SNAP_OBSERVED)
			std::unordered_map<uint64_t, size_t> keep_uid;
			keep_uid.reserve(raw.size());
			for (size_t i = 0; i < raw.size(); ++i) {
				const uint64_t u = raw[i].it.uid;
				if (!is_auth_uid(u)) {
					continue;
				}
				auto kit = keep_uid.find(u);
				if (kit == keep_uid.end()) {
					keep_uid.emplace(u, i);
				} else if ((raw[i].flags & SNAP_OBSERVED) && !(raw[kit->second].flags & SNAP_OBSERVED)) {
					kit->second = i;
				}
			}
			std::vector<RebItem> v;
			v.reserve(raw.size());
			for (size_t i = 0; i < raw.size(); ++i) {
				if (is_auth_uid(raw[i].it.uid) && keep_uid[raw[i].it.uid] != i) {
					continue;
				}
				if (!v.empty() && v.back().place == raw[i].place) {
					// Collapse exact-place collision (e.g. kept extension + provisional item at same coordinate),
					// preferring SNAP_OBSERVED or authoritative UID over provisional.
					const bool cur_pref = (raw[i].flags & SNAP_OBSERVED) && !(v.back().flags & SNAP_OBSERVED);
					const bool auth_pref = ((raw[i].flags & SNAP_OBSERVED) == (v.back().flags & SNAP_OBSERVED)) &&
							is_auth_uid(raw[i].it.uid) && !is_auth_uid(v.back().it.uid);
					if (cur_pref || auth_pref) {
						v.back() = raw[i];
					}
					continue;
				}
				v.push_back(raw[i]);
			}
			if (e.packed_permutation && log_tick_ >= 0 && !log_packed_slots(*this, L, v, *slot(log_tick_))) {
				return;
			}
			// A later replay can already have transferred the snapshot's front across a
			// belt boundary. The two matching neighbours prove that crossing. Restoring
			// the old prefix would alias both physical slots to a single drawing record.
			size_t first = 0;
			if (!e.packed_permutation && L.end == END_NEXT && L.next_line >= 0 && L.next_line != li && L.count() > 0 && v.size() >= 2 &&
					v.size() == e.snap.size() &&
					v[0].it.uid && v[1].it.uid &&
					v[0].it.uid != v[1].it.uid && L.items[L.head].uid == v[1].it.uid) {
				const Line &next = lines[L.next_line];
				// A full receiving belt cannot accept a second copy. Do not
				// infer ownership across a sparse or compressed underground line.
				if (next.count() && next.items.back().uid == v[0].it.uid && next.items.back().from_line == li &&
						next.blocks.size() == 1 &&
						!next.blocks.front().n_gt && !next.blocks.front().n_lt && next.count() * GAP == next.length) {
					// Farther tiles can change independently. For a feeder whose
					// snapshot exceeds nominal capacity, require two surviving
					// neighbours on the same straight piece behind the crossing.
					const bool complete = v.size() * GAP == size_t(L.length);
					const bool seam = v.size() * GAP > size_t(L.length) && L.count() >= 2 && v.size() >= 3 &&
							!L.pieces.empty() && pieces[L.pieces.front()].shape == SHAPE_STRAIGHT &&
							v[0].place >= 0 && v[2].place < pieces[L.pieces.front()].length &&
							v[2].place - v[1].place == GAP && v[2].it.uid &&
							v[2].it.uid != v[1].it.uid && v[2].it.uid != v[0].it.uid &&
							L.items[L.head + 1].uid == v[2].it.uid;
					first = (complete || seam) && v[1].place - v[0].place == GAP ? 1 : 0;
				}
			}
			// Cross-line uniqueness & ALL scope escapes BEFORE mutating any line.
			std::vector<char> skip(v.size(), 0);
			std::vector<std::pair<int32_t, uint64_t>> to_steal;
			for (size_t i = first; i < v.size(); ++i) {
				const uint64_t u = v[i].it.uid;
				if (u == 0 || cur_idx.find(u) != cur_idx.end()) {
					continue;
				}
				const int32_t other = masked_ ? find_uid_scoped(u) : find_uid(u);
				if (other >= 0 && other != li) {
					if (flag_scope_escape(lines[size_t(other)])) {
						return;
					}
					if (v[i].flags & SNAP_OBSERVED) {
						to_steal.push_back({ other, u });
					} else {
						// Stale carry-over on replay whose item already transferred to another line: do not resurrect
						skip[i] = 1;
					}
				}
			}
			for (const auto &st : to_steal) {
				Line &M = lines[size_t(st.first)];
				if (erase_local(M, st.second)) {
					M.ledger.out_rebuild++;
					wake(M);
				}
			}
			std::vector<int32_t> pl;
			std::vector<Item> its;
			pl.reserve(v.size() - first);
			its.reserve(v.size() - first);
			for (size_t i = first; i < v.size(); ++i) {
				if (skip[i]) {
					continue;
				}
				pl.push_back(v[i].place);
				its.push_back(v[i].it);
			}
			touch(L);
			const uint64_t perm_old_front = (e.packed_permutation && L.count() > 0) ? L.items[size_t(L.head)].uid : 0;
			const int32_t before = L.count();
			set_items(L, pl, its);
			if (e.packed_permutation && perm_old_front != 0 && L.count() > 0 && L.end == END_SPLIT) {
				const uint64_t perm_new_front = L.items[size_t(L.head)].uid;
				if (perm_new_front != 0 && perm_new_front != perm_old_front) {
					note_front_name(perm_old_front, perm_new_front, L.id);
				}
			}
			L.ledger.out_rebuild += before;
			L.ledger.in_rebuild += L.count();
			L.set_tick = now;
			wake(L);
			break;
		}
		case EV_SHIFT: {
			const int32_t pi = piece_index(e.piece);
			if (pi < 0 || pieces[size_t(pi)].line < 0 || e.amount == 0) {
				return;
			}
			Line &L = lines[size_t(pieces[size_t(pi)].line)];
			if (flag_scope_escape(L)) {
				return;
			}
			shift_from(L, pieces[size_t(pi)].off + e.pos, e.amount);
			stats.shifts++;
			wake(L);
			break;
		}
		case EV_PIECE_SET: {
			const int32_t pi = piece_index(e.piece);
			if (pi < 0 || pieces[size_t(pi)].line < 0) {
				return;
			}
			Line &L = lines[size_t(pieces[size_t(pi)].line)];
			if (flag_scope_escape(L)) {
				return;
			}
			const int32_t lo = pieces[size_t(pi)].off, hi = lo + pieces[size_t(pi)].length;
			line_places(L, scratch_places_);
			int32_t a = int32_t(L.items.size()), b = a;
			for (size_t q = 0; q < scratch_places_.size(); ++q) {
				if (scratch_places_[q] >= lo && a == int32_t(L.items.size())) {
					a = L.head + int32_t(q);
				}
				if (scratch_places_[q] >= hi) {
					b = L.head + int32_t(q);
					break;
				}
			}
			if (b < a) {
				b = a;
			}
			std::unordered_map<uint64_t, int32_t> cur_idx;
			cur_idx.reserve(size_t(L.count()) + 1);
			for (int32_t k = L.head; k < int32_t(L.items.size()); ++k) {
				if (L.items[size_t(k)].uid != 0) {
					cur_idx.emplace(L.items[size_t(k)].uid, k);
				}
			}
			struct PsItem {
				int32_t place;
				Item it;
				uint8_t flags;
			};
			std::vector<PsItem> raw;
			raw.reserve(e.snap.size());
			for (const SnapItem &s : e.snap) {
				Item it;
				it.uid = s.uid;
				it.kind = s.kind;
				it.stack = s.stack;
				it.observed_gap = s.observed_gap;
				it.spoil_tick = s.spoil_tick;
				if (!provisional(s.uid)) {
					auto cit = s.uid != 0 ? cur_idx.find(s.uid) : cur_idx.end();
					if (cit != cur_idx.end()) {
						const Item &cur = L.items[size_t(cit->second)];
						if (cur.kind == s.kind && cur.stack == s.stack && cur.put_tick >= 0 && cur.put_tick <= now) {
							it.put_tick = cur.put_tick;
							it.from_line = cur.from_line;
						} else if (s.put_tick >= 0 && s.put_tick <= now) {
							it.put_tick = s.put_tick;
							it.from_line = s.from_line;
						}
					} else if (s.put_tick >= 0 && s.put_tick <= now) {
						it.put_tick = s.put_tick;
						it.from_line = s.from_line;
					}
					sanitize_prov(it);
				}
				raw.push_back({ lo + std::max(0, std::min(s.pos, pieces[size_t(pi)].length - 1)), it, s.flags });
			}
			std::stable_sort(raw.begin(), raw.end(), [](const PsItem &x, const PsItem &y) {
				return x.place < y.place || (x.place == y.place && x.it.uid < y.it.uid);
			});
			// Deduplicate by authoritative UID (preferring SNAP_OBSERVED)
			std::unordered_map<uint64_t, size_t> keep_uid;
			keep_uid.reserve(raw.size());
			for (size_t i = 0; i < raw.size(); ++i) {
				const uint64_t u = raw[i].it.uid;
				if (!is_auth_uid(u)) {
					continue;
				}
				auto kit = keep_uid.find(u);
				if (kit == keep_uid.end()) {
					keep_uid.emplace(u, i);
				} else if ((raw[i].flags & SNAP_OBSERVED) && !(raw[kit->second].flags & SNAP_OBSERVED)) {
					kit->second = i;
				}
			}
			std::vector<PsItem> v;
			v.reserve(raw.size());
			for (size_t i = 0; i < raw.size(); ++i) {
				if (is_auth_uid(raw[i].it.uid) && keep_uid[raw[i].it.uid] != i) {
					continue;
				}
				if (!v.empty() && v.back().place == raw[i].place) {
					const bool cur_pref = (raw[i].flags & SNAP_OBSERVED) && !(v.back().flags & SNAP_OBSERVED);
					const bool auth_pref = ((raw[i].flags & SNAP_OBSERVED) == (v.back().flags & SNAP_OBSERVED)) &&
							is_auth_uid(raw[i].it.uid) && !is_auth_uid(v.back().it.uid);
					if (cur_pref || auth_pref) {
						v.back() = raw[i];
					}
					continue;
				}
				v.push_back(raw[i]);
			}
			// Check ALL scope escapes BEFORE mutating any line.
			std::vector<std::pair<int32_t, uint64_t>> steals;
			for (const PsItem &p : v) {
				const uint64_t u = p.it.uid;
				if (u == 0) {
					continue;
				}
				auto cit = cur_idx.find(u);
				if (cit != cur_idx.end()) {
					if (!(cit->second >= a && cit->second < b)) {
						steals.push_back({ L.id, u });
					}
					continue;
				}
				scan_site_ = 1;
				const int32_t other = masked_ ? find_uid_scoped(u) : find_uid(u);
				scan_site_ = 0;
				if (other >= 0 && other != L.id) {
					if (flag_scope_escape(lines[size_t(other)])) {
						return;
					}
					steals.push_back({ other, u });
				}
			}
			for (const auto &st : steals) {
				Line &M = lines[size_t(st.first)];
				const int32_t k = index_of(M, st.second);
				if (k < 0) {
					continue;
				}
				if (st.first == L.id) {
					if (k >= a && k < b) {
						continue;
					}
					if (k < a) {
						a--;
						b--;
					}
				}
				erase_local(M, st.second);
				M.ledger.out_rebuild++;
				wake(M);
			}
			std::vector<int32_t> pl;
			std::vector<Item> its;
			pl.reserve(v.size());
			its.reserve(v.size());
			for (const PsItem &p : v) {
				pl.push_back(p.place);
				its.push_back(p.it);
			}
			const int32_t before = b - a;
			splice(L, a, b, pl, its);
			L.ledger.out_rebuild += before;
			L.ledger.in_rebuild += int32_t(its.size());
			L.set_tick = now;
			stats.piece_sets++;
			wake(L);
			break;
		}
		case EV_SIDE_BITS: {
			auto sit = side_idx_.find(e.piece);
			if (sit == side_idx_.end()) {
				return;
			}
			const int32_t si = sit->second;
			SplitSide &S = sides[size_t(si)];
			if (masked_ && !smask_[size_t(si)]) {
				touch_side(S);
				return;
			}
			touch_side(S);
			if (e.mode == 1) {
				if (!det_cfg.recon_on() || e.amount == 0 || split_mask_popcount(S.pred.possible_states) <= 1) {
					S.taught = e.amount != 0;
				}
			} else {
				S.out_turn = int8_t(e.pos & 1);
				S.last_in = int8_t(e.stack & 1);
				S.taught = e.amount != 0;
			}
			for (int h = 0; h < 2; ++h) {
				if (S.in_line[h] >= 0) {
					Line &IL = lines[size_t(S.in_line[h])];
					if (!IL.awake) {
						touch(IL);
						IL.awake = true;
					}
				}
			}
			break;
		}
		case EV_STOP: {
			const int32_t pi = piece_index(e.piece);
			if (pi < 0 || pieces[size_t(pi)].line < 0) {
				return;
			}
			Piece &P = pieces[size_t(pi)];
			Line &L = lines[size_t(P.line)];
			if (flag_scope_escape(L)) {
				return;
			}
			const bool st = e.amount != 0;
			if (P.stopped == st) {
				return;
			}
			touch(L);
			touch_piece(pi);
			L.stopped_count += st ? 1 : -1;
			P.stopped = st;
			wake(L);
			if (det_cfg.bp_on()) {
				L.bp.computed_tick = -1;
				propagate_upstream_change(L.id, now, VREASON_DOWNSTREAM_CHANGE);
			}
			break;
		}
		case EV_EXT_CLEAR: {
			const int32_t pi = piece_index(e.piece);
			if (pi < 0 || pieces[size_t(pi)].line < 0) {
				return;
			}
			Piece &P = pieces[size_t(pi)];
			Line &L = lines[size_t(P.line)];
			if (e.mode == 1) {
				if (flag_scope_escape(L)) {
					return;
				}
				const int32_t nw_wall = std::max(P.ext_wall, e.pos);
				if (P.unread_ext && nw_wall == P.ext_wall) {
					return;
				}
				touch(L);
				touch_piece(pi);
				if (!P.unread_ext) {
					P.unread_ext = true;
					L.unread_ext_count++;
				}
				P.ext_wall = nw_wall;
				wake(L);
				break;
			}
			if (!P.unread_ext) {
				return;
			}
			if (flag_scope_escape(L)) {
				return;
			}
			touch(L);
			touch_piece(pi);
			if (L.unread_ext_count > 0) {
				L.unread_ext_count--;
			}
			P.unread_ext = false;
			P.ext_wall = 0;
			wake(L);
			break;
		}
		case EV_RELABEL: {
			if (e.uids.size() < 2 || e.uids[0] == e.uids[1]) {
				return;
			}
			scan_site_ = 4;
			const int32_t la = scoped_relabel && masked_ ? find_uid_scoped(e.uids[0]) : find_uid(e.uids[0]);
			scan_site_ = 0;
			if (la < 0) {
				return;
			}
			Line &A = lines[size_t(la)];
			if (flag_scope_escape(A)) {
				return;
			}
			const int32_t ka = index_of(A, e.uids[0]);
			if (ka < 0) {
				return;
			}
			scan_site_ = 5;
			int32_t lb = scoped_relabel && masked_ ? find_uid_scoped(e.uids[1]) : find_uid(e.uids[1]);
			scan_site_ = 0;
			if (masked_) {
				const bool ao = !mask_[size_t(la)], bo = lb >= 0 && !mask_[size_t(lb)];
				stats.rl_diag[(ao ? 1 : 0) + (bo ? 2 : 0) + (e.hit1 == -1 ? 4 : 0) + (lb < 0 ? 8 : 0)]++;
			}
			if (scoped_relabel && masked_ && lb >= 0 && lb != la && size_t(lb) < mask_.size() && !mask_[size_t(lb)]) {
				// If e.uids[1] lives on a line outside the replay group, flag scope_escape and abort to whole-engine
				// rewind instead of masking lb = -1 (which risks duplicating e.uids[1] across lines).
				flag_scope_escape(lines[size_t(lb)]);
				return;
			}
			int32_t kb = -1;
			if (lb >= 0) {
				kb = index_of(lines[size_t(lb)], e.uids[1]);
				if (kb >= 0) {
					const Item &x = A.items[size_t(ka)], &y = lines[size_t(lb)].items[size_t(kb)];
					if (x.kind != y.kind || x.stack != y.stack) {
						return; // (checked by relabel() before it is queued; a replay meets the same state)
					}
				}
			}
			if (flag_scope_escape(A) || (kb >= 0 && flag_scope_escape(lines[size_t(lb)]))) {
				return;
			}
			save_items(A);
			const bool a_head = (ka == A.head);
			const bool b_head = (kb >= 0 && lb != la && kb == lines[size_t(lb)].head);
			grp_note(e.uids[1]);
			grp_note(e.uids[0]);
			owner_erase(e.uids[0], A.id);
			owner_insert(e.uids[1], A.id);
			A.items[size_t(ka)].uid = e.uids[1];
			if (provisional(e.uids[1])) {
				A.items[size_t(ka)].put_tick = -1;
				A.items[size_t(ka)].from_line = -1;
			}
			if (kb >= 0) {
				Line &B = lines[size_t(lb)];
				if (&B != &A) {
					save_items(B);
				}
				B.items[size_t(kb)].uid = e.uids[0];
				owner_insert(e.uids[0], B.id);
				if (provisional(e.uids[0])) {
					B.items[size_t(kb)].put_tick = -1;
					B.items[size_t(kb)].from_line = -1;
				}
			}
			if (a_head) {
				note_front_name(e.uids[0], e.uids[1], A.id);
			}
			if (b_head) {
				note_front_name(e.uids[1], e.uids[0], lb);
			}
			if (log_tick_ >= 0 && !(masked_ && (!mask_[size_t(la)] || (kb >= 0 && !mask_[size_t(lb)])))) {
				TickUndo *ru = slot(log_tick_);
				ru->relabels.push_back({ e.uids[0], e.uids[1] });
				ru->relabel_lines.push_back({ la, kb >= 0 ? lb : int32_t(-1) });
			}
			break;
		}
		default:
			break;
	}
}

void Engine::apply_now(const Event &e) {
	if (e.kind == EV_FRONT || e.kind == EV_TAKE_RULE) {
		return;
	}
	events_[tick_].push_back(e);
	TickUndo *u = ring_n_ > 0 ? slot(tick_) : nullptr;
	log_tick_ = (u && u->tick == tick_) ? tick_ : -1;
	mark_tick_ = tick_;
	cur_ev_ = &events_[tick_].back();
	apply_after(e, tick_);
	cur_ev_ = nullptr;
	mark_tick_ = -1;
	log_tick_ = -1;
}

// (fill_loaders) After the lines' step to `now`: each filling loader's lane puts as the game's (BELT-DETERMINISM.md
// section 11, the same rule as belt_sim_native.cpp _ldr_fill): the newest item on the line at q (from the loader
// piece's front) puts one at q + 64 when q <= top - 64 (top = the piece's length - 8), at the top when the newest
// is more than a step's worth ahead of that; none on the line within the next piece: at the top. Appended at the
// back as a block of its own (a hand-over's way, so the drawing's quick path takes it).
void Engine::fill_step(int64_t now) {
	if (masked_ && scoped_order && mask_comp_ >= 0 && size_t(mask_comp_) < comp_ids_.size()) {
		// (round 14) a scoped replay: the group's lines only, by id as below
		for (int32_t li : comp_ids_[size_t(mask_comp_)]) {
			fill_line(lines[size_t(li)], now);
		}
		return;
	}
	for (Line &L : lines) {
		fill_line(L, now);
	}
}

void Engine::fill_line(Line &L, int64_t now) {
	{
		if (!L.fill || L.pieces.size() < 2 || (masked_ && !mask_[size_t(L.id)])) {
			return;
		}
		const Piece &P = pieces[L.pieces.back()];
		const Piece &N = pieces[L.pieces[L.pieces.size() - 2]];
		if (P.stopped) {
			return;
		}
		const int32_t s = L.speed;
		const int32_t top = P.length - 8;
		if (s <= 0 || top <= GAP) {
			return;
		}
		bool none = L.blocks.empty();
		int32_t q = 0;
		int32_t kind = L.fill_kind;
		if (!none) {
			const Block &b = L.blocks.back();
			q = b.place + b.extent - P.off;
			kind = L.items.back().kind;
			if (q < -N.length) {
				none = true;
			}
		}
		if (kind < 0) {
			return; // (no kind seen on this line yet: nothing to put)
		}
		if (!none && q > top - GAP) {
			return;
		}
		const int32_t p = (!none && q + GAP >= top - s + 1) ? q + GAP : top;
		Item it;
		// (the piece and the tick: a rewind's replay puts the same ids, so its renames still find them)
		const uint64_t h = (uint64_t(P.key) * 2654435761ull) & 0x3FFFFFFull;
		it.uid = PROVISIONAL | (h << 24) | uint64_t(uint64_t(now) & 0xFFFFFFull);
		it.kind = kind;
		it.stack = 1;
		it.put_tick = now;
		touch(L);
		grp_note(it.uid); // (group_uids) a loader's fill
		L.items.push_back(it);
		idx_set(it.uid, L.id);
		Block nb;
		nb.start = int32_t(L.items.size()) - 1;
		nb.count = 1;
		nb.place = P.off + p;
		L.blocks.push_back(nb);
		L.fill_kind = kind;
		L.ledger.in_put++;
		L.awake = true;
	}
}

void Engine::step_to(int64_t t) {
	struct TargetGuard {
		int64_t &dst;
		int64_t prev;
		TargetGuard(int64_t &d, int64_t v) : dst(d), prev(d) { dst = v; }
		~TargetGuard() { dst = prev; }
	} target_guard(step_target_, t);
	struct StepTimer {
		Stats &s;
		int64_t from;
		std::chrono::steady_clock::time_point t0 = std::chrono::steady_clock::now();
		Engine &e;
		StepTimer(Engine &en) : s(en.stats), from(en.tick_), e(en) {}
		~StepTimer() {
			const int64_t us = int64_t(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - t0).count());
			s.step_us += us;
			s.step_ticks += e.tick_ - from;
			if (e.masked_) {
				s.scoped_us += us;
			} else if (from < e.hi_tick_) {
				s.rp_us[e.rp_cause_] += us;
			} else {
				s.fwd_us += us;
			}
			e.hi_tick_ = std::max(e.hi_tick_, e.tick_);
		}
	} step_timer(*this);
	if (skip_empty && lines.empty() && events_.empty() && wake_at_.empty() && !masked_ && t - tick_ > std::max<int64_t>(64, 2 * int64_t(window_))) {
		// (round 13) nothing to move: an engine with no lines yet goes straight to 64 ticks short of `t` (the first
		// update of a join stepped from tick 0 to the game's, 23 million ticks one by one: 190 ms on the main thread)
		tick_ = t - std::max<int64_t>(64, 2 * int64_t(window_));
		step_timer.from = tick_; // (only the ticks really stepped counted)
	}
	std::vector<uint64_t> takes;
	while (tick_ < t) {
		const int64_t T = tick_ + 1;
		TickUndo *u = slot(T);
		if (u && masked_) {
			// (scoped replay) the tick's record kept: the group's entries were taken out by the rewind
			if (u->tick != T) {
				broken_ = true;
				u->clear();
			}
			u->tick = T;
			log_tick_ = T;
		} else if (u) {
			u->clear();
			if (T > high_tick_) {
				u->give_back();
			}
			u->tick = T;
			log_tick_ = T;
		} else {
			log_tick_ = -1;
		}
		auto ev = events_.find(T);
		std::vector<Event> *evs = ev == events_.end() ? nullptr : &ev->second;
		if (evs) {
			for (size_t i = 0; i < evs->size(); ++i) {
				const Event &e = (*evs)[i];
				if (e.kind == EV_FRONT) {
					int32_t li = line_of_piece(e.piece);
					if (li >= 0 && (!masked_ || mask_[size_t(li)])) {
						fronts_[li] = &e;
						lines[li].awake = true;
						if (T == mark_ev_tick_ && i == mark_ev_idx_) {
							mark_dirty(li, T); // (a late front observation: the step to T changes)
						}
					}
				}
			}
			if (!take_after_walk) {
				resolve_takes(T, takes);
			}
		}
		++serial_;
		// (M2 P7) lines a hold's or a fate's end wakes on this tick
		for (auto w = wake_at_.lower_bound(T); w != wake_at_.end() && w->first == T; ++w) {
			if (w->second >= 0 && size_t(w->second) < lines.size() && (!masked_ || mask_[size_t(w->second)])) {
				lines[size_t(w->second)].awake = true;
			}
		}
		const std::vector<int32_t> &ord = masked_ && scoped_order && mask_comp_ >= 0 && size_t(mask_comp_) < comp_order_.size()
				? comp_order_[size_t(mask_comp_)] : order;
		for (int32_t li : ord) {
			if (masked_ && !mask_[size_t(li)]) {
				continue;
			}
			Line &L = lines[li];
			if (L.end == END_SPLIT && L.jn >= 0) {
				// (M2) both inputs of a splitter side, in the game's order, when the first of them is reached
				SplitSide &S = sides[size_t(L.jn)];
				if (S.stepped != serial_) {
					step_side(S, T);
				}
				continue;
			}
			if (L.awake || fronts_[li] || !sleep_) {
				step_line(L, T);
			} else {
				stats.lines_asleep++;
			}
		}
		if (fill_loaders) {
			fill_step(T);
		}
		if (evs && take_after_walk) {
			resolve_takes(T, takes);
		}
		if (evs) {
			for (size_t i = 0; i < evs->size(); ++i) {
				const Event &e = (*evs)[i];
				if (masked_) {
					const int32_t el = event_line(e);
					bool mine = false;
					if (el == -2) {
						auto sit = side_idx_.find(e.piece);
						mine = sit != side_idx_.end() && smask_[size_t(sit->second)] != 0;
					} else {
						mine = el >= 0 && mask_[size_t(el)];
					}
					if (scoped_relabel && e.kind == EV_RELABEL && e.uids.size() >= 2) {
						// (round 14, --belt-v2-scoped-relabel) the group's if either id is on one of its lines at this
						// tick; else it wrote only lines outside it, which keep it (its recorded lines may be old ids)
						mine = in_group_uid(e.uids[0]) >= 0 || in_group_uid(e.uids[1]) >= 0;
					} else {
						mine = mine || (e.hit0 >= 0 && mask_[size_t(e.hit0)]) || (e.hit1 >= 0 && mask_[size_t(e.hit1)]) ||
								e.hit1 == -3;
					}
					if (!mine) {
						continue; // (scoped replay) another group's: done already
					}
				}
				if (e.kind == EV_FRONT) {
					int32_t li = line_of_piece(e.piece);
					if (li >= 0) {
						fronts_[li] = nullptr;
						// FRONT_GONE: what left the line but never reached its front (a take mid-line)
						if (e.mode == FRONT_GONE) {
							Line &L = lines[li];
							for (uint64_t g : e.uids) {
								if (remove_uid(L, g)) {
									L.ledger.out_take++;
									wake(L);
								}
							}
						}
					}
				} else {
					const bool mk = T == mark_ev_tick_ && i == mark_ev_idx_;
					if (mk) {
						mark_tick_ = T;
					}
					cur_ev_ = &e;
					if (e.kind == EV_TAKE_RULE) {
						Event r = e;
						r.uid = takes[i];
						apply_after(r, T);
						for (size_t k = 0; k < take_more_i_.size(); ++k) {
							if (take_more_i_[k] == int32_t(i)) {
								r.uid = take_more_[k];
								apply_after(r, T);
							}
						}
						for (const TakePart &p : take_part_) {
							if (p.event == int32_t(i)) {
								take_from_stack(p.uid, p.n);
							}
						}
					} else {
						apply_after(e, T);
					}
					cur_ev_ = nullptr;
					if (mk) {
						mark_tick_ = -1;
					}
				}
			}
		}
		if (T >= min_spoil_due_ && !spoil_protos.empty()) {
			spoil_step(T);
		}
		tick_ = T;
		high_tick_ = std::max(high_tick_, T);
		if (u) {
			ring_n_ = std::min(ring_n_ + 1, window_);
		}
		log_tick_ = -1;
		stats.ticks++;
		// keep what the window can replay
		while (!events_.empty() && events_.begin()->first <= tick_ - window_) {
			events_.erase(events_.begin());
		}
		while (!wake_at_.empty() && wake_at_.begin()->first <= tick_ - window_) {
			wake_at_.erase(wake_at_.begin());
		}
		if ((tick_ & 31) == 0) {
			prune_corrections();
		}
	}
	if (!masked_) {
		check_invariants_if_enabled();
	}
}

// ------------------------------------------------------------------ side-loads (M2-PLAN 2.3)

static bool held_at(const std::vector<Hold> &hs, int64_t now, uint64_t front_uid = 0) {
	for (const Hold &h : hs) {
		if (h.from <= now && now <= h.until && (h.front == 0 || front_uid == 0 || h.front == front_uid)) {
			return true;
		}
	}
	return false;
}


bool Engine::join_side(SideJoin &J, Line &L, int32_t nw, int64_t now) {
	// model.py join_pos: a step on from N, 64 behind every main item ahead of N or in its way, no further back than
	// N + limit (else it waits). The main line is stepped before its side lines (make_order), so its items are where
	// this tick's step left them.
	const Item &front = L.items[size_t(L.head)];
	J.serial = serial_;
	auto waits = [&]() {
		// (two side lines onto one main lane on one tick: which goes first is a guess, counted)
		J.last_p = INT32_MIN;
		return false;
	};
	if (held_at(J.holds, now)) {
		return waits();
	}
	const Fate *fa = fate_of(J.fates, front.uid, now);
	if (fa && fa->not_before > 0 && now <= fa->not_before) {
		return waits();
	}
	if (!fa && J.mode == MODE_OBSERVED) {
		return waits();
	}
	Line &M = lines[size_t(J.main_line)];
	const int32_t Np = pieces[size_t(J.main_piece)].off + J.n;
	int32_t p = Np + nw;
	if (join_speed && M.speed > L.speed) {
		// (--belt-v2-join-speed) onto a faster main lane the step left over is the main lane's: the item lands
		// main speed - side speed further on (measured, G8 pairs: every tier pair, both lanes)
		p -= M.speed - L.speed;
	}
	const bool ug = J.mode == MODE_UG_IN || J.mode == MODE_UG_OUT;
	const int32_t past = ug || side_step ? Np : Np - 1; // (a main item exactly at N is in the way too: measured)
	if (ug || side_step) {
		// (--belt-v2-ug-join, --belt-v2-side-step; docs/BELT-RULES.md section 5) what is left of the step goes on at the
		// main lane's speed, rounded down (to nothing: a whole step), on every pair of speeds, as from belt to belt
		p = Np + tier_join_overflow(nw, L.speed, M.speed);
	}
	const int32_t free_p = p;
	// a main item in front of this has left an entrance's visible half: it counts for the room, but the side item isn't
	// set back behind it (nearer than 64 for that one tick; the walk opens the gap)
	const int32_t under_front = J.mode == MODE_UG_IN ? pieces[size_t(J.main_piece)].off : INT32_MIN;
	bool under = false;
	// the main line's items from the first that can be in the way (q > p - GAP), front first
	const auto &bl = M.blocks;
	size_t bi = size_t(std::lower_bound(bl.begin(), bl.end(), p - GAP + 1, [](const Block &B, int32_t v) {
		return B.place + B.extent < v;
	}) - bl.begin());
	bool done = false;
	for (; bi < bl.size() && !done; ++bi) {
		const Block &B = bl[bi];
		int32_t q = B.place;
		for (int32_t k = B.start; k < B.start + B.count; ++k) {
			if (k > B.start) {
				q += M.items[size_t(k)].gap;
			}
			if (q <= past || q <= p) {
				if (q > p - GAP) {
					p = q + GAP;
					under = q < under_front;
				}
			} else {
				done = true; // (q >= N and past p: so is every item behind it)
				break;
			}
		}
	}
	if (p > Np + J.limit || p >= M.length) {
		return waits();
	}
	if (under) {
		p = free_p;
	}
	// contested: another side line onto this main line joined (or stood at its end) on this tick close by
	for (const SideJoin &O : joins) {
		if (&O != &J && O.main_line == J.main_line && O.serial == serial_ && (O.last_p == INT32_MIN || std::abs(O.last_p - p) < 2 * GAP)) {
			stats.join_contested++;
			J.contested++;
			M.unsure_until = std::max(M.unsure_until, now + 60);
			break;
		}
	}
	if (!transfer(L, M, p, now, CAUSE_JOIN)) {
		return waits();
	}
	J.last_p = p;
	J.joins++;
	stats.side_joins++;
	if (fa) {
		J.fates_applied++;
		M.unsure_until = std::max(M.unsure_until, now + 60);
	}
	return true;
}

// ------------------------------------------------------------------ splitters (M2-PLAN 2.2)

const Fate *Engine::fate_of(const std::vector<Fate> &v, uint64_t uid, int64_t now) const {
	for (const Fate &f : v) {
		if (f.uid != uid) {
			continue;
		}
		const int64_t ex = fate_end(f, window_);
		return now <= ex ? &f : nullptr;
	}
	return nullptr;
}

void Engine::step_side(SplitSide &S, int64_t now) {
	S.stepped = serial_;
	if (det_cfg.on()) {
		if (now >= step_target_) {
			predict_side_output_space(S, now);
			classify_split_mode(S, now);
		} else {
			// Lightweight O(1) output_space & out_blocked refresh on intermediate replay ticks;
			// skips BFS backpressure and 4-line visual equivalence scans until the target tick.
			int32_t new_space[2] = { S.pred.output_space[0], S.pred.output_space[1] };
			uint8_t new_mask = S.pred.half_blocked_mask;
			for (int h = 0; h < 2; ++h) {
				const int32_t oli = S.out_line[h];
				const uint8_t out_bit = uint8_t(1u << (2 + h));
				if (oli < 0 || size_t(oli) >= lines.size()) {
					new_space[h] = 0;
					new_mask |= out_bit;
					continue;
				}
				const Line &D = lines[size_t(oli)];
				const bool back_stopped = (D.stopped_count > 0 && !D.pieces.empty() && pieces[size_t(D.pieces.back())].stopped);
				if (back_stopped) {
					new_space[h] = 0;
					new_mask |= out_bit;
				} else if (D.blocks.empty()) {
					new_space[h] = std::max<int32_t>(0, D.length);
					new_mask &= uint8_t(~out_bit);
				} else {
					const int32_t hind = D.blocks.back().place + D.blocks.back().extent;
					const int32_t space = std::max<int32_t>(0, D.length - (hind + GAP));
					new_space[h] = space;
					if (space > 0) {
						new_mask &= uint8_t(~out_bit);
					} else {
						new_mask |= out_bit;
					}
				}
			}
			if (new_space[0] != S.pred.output_space[0] || new_space[1] != S.pred.output_space[1] ||
					new_mask != S.pred.half_blocked_mask) {
				touch_side(S, true);
				S.pred.output_space[0] = new_space[0];
				S.pred.output_space[1] = new_space[1];
				S.pred.half_blocked_mask = new_mask;
			}
		}
	}
	// the priority output's hindmost item moved in its step this tick (it is stepped before the inputs)
	S.ps_moved = false;
	if (S.out_prio >= 0 && S.out_line[S.out_prio] >= 0) {
		const Line &P = lines[size_t(S.out_line[S.out_prio])];
		if (P.step_serial == serial_ && P.tail_old != INT32_MIN && !P.blocks.empty()) {
			S.ps_moved = P.blocks.back().place + P.blocks.back().extent < P.tail_old;
		}
	}
	const int f = S.in_prio >= 0 ? S.in_prio : 1 - S.last_in;
	S.first = int8_t(f);
	for (int k = 0; k < 2; ++k) {
		const int h = k == 0 ? f : 1 - f;
		const int32_t li = S.in_line[h];
		if (li < 0) {
			continue;
		}
		Line &L = lines[size_t(li)];
		if (L.awake || fronts_[size_t(li)] || !sleep_) {
			step_line(L, now);
		} else {
			stats.lines_asleep++;
		}
	}
}

int32_t Engine::index_of_fast(const Line &L, uint64_t uid) const {
	if (uid == 0) {
		return -1;
	}
	if (strict_owner) {
		const auto &tbl = is_auth_uid(uid) ? uid_owner_ : prov_owner_;
		auto it = tbl.find(uid);
		if (it == tbl.end() || it->second != L.id) {
			return -1;
		}
	}
	return index_of(L, uid);
}

void Engine::note_split_front_removed(const Line &L, uint64_t uid) {
	if (uid == 0 || L.end != END_SPLIT || L.jn < 0 || size_t(L.jn) >= sides.size()) {
		return;
	}
	SplitSide &S = sides[size_t(L.jn)];
	const int half = L.jn_half & 1;
	bool matched = (S.packed_front[half] == uid);
	if (!matched) {
		for (const Hold &h : S.holds[half]) {
			if (h.front == uid) {
				matched = true;
				break;
			}
		}
	}
	if (matched && S.front_removed[half] != uid) {
		touch_side(S);
		S.front_removed[half] = uid;
	}
}

bool Engine::held_at_split(const SplitSide &S, int half, const Line &L, int64_t now, uint64_t front_uid,
		bool &mismatch_held) const {
	mismatch_held = false;
	bool packed_stand = false;
	if (hold_mismatch && !L.blocks.empty() && L.blocks[0].place == 0 && L.count() >= 2) {
		const int32_t second_gap = L.blocks[0].count >= 2
				? L.items[size_t(L.head) + 1].gap
				: (L.blocks.size() >= 2 ? L.blocks[1].place - L.blocks[0].place : -1);
		packed_stand = (second_gap == GAP);
	}
	for (const Hold &h : S.holds[half]) {
		if (h.from > now || now > h.until) {
			continue;
		}
		if (h.front == 0 || front_uid == 0 || h.front == front_uid) {
			return true;
		}
		if (S.packed_front[half] != 0 && S.packed_front[half] == front_uid) {
			return true;
		}
		auto uid_crossed_out = [&](uint64_t check_uid) -> bool {
			if (check_uid == 0) {
				return false;
			}
			for (int oh = 0; oh < 2; ++oh) {
				if (S.out_line[oh] < 0) {
					continue;
				}
				const Line &OL = lines[size_t(S.out_line[oh])];
				const int32_t ok = index_of_fast(OL, check_uid);
				if (ok >= 0) {
					const Item &oit = OL.items[size_t(ok)];
					if (oit.from_line == L.id && oit.put_tick >= h.from) {
						return true;
					}
				}
			}
			// Also check bounded crossing history so an item that already left a short output does not wedge L.
			const uint8_t hn = S.pred.cross_hist_n;
			const uint8_t hstart = uint8_t((S.pred.cross_hist_head + SplitPredState::CROSS_HIST_CAP - hn) %
					SplitPredState::CROSS_HIST_CAP);
			for (uint8_t hi = 0; hi < hn; ++hi) {
				const SplitCrossRec &cr = S.pred.cross_hist[(hstart + hi) % SplitPredState::CROSS_HIST_CAP];
				if (cr.uid == check_uid && cr.src_half == half && cr.tick >= h.from) {
					return true;
				}
			}
			return false;
		};
		auto front_crossed_out = [&]() -> bool {
			return uid_crossed_out(h.front) ||
					(S.packed_front[half] != 0 && S.packed_front[half] != front_uid && uid_crossed_out(S.packed_front[half]));
		};
		const bool front_was_removed = (S.front_removed[half] != 0 && S.front_removed[half] == h.front);
		if (det_cfg.on() && L.count() == 1 && !L.blocks.empty() && L.blocks[0].place <= L.speed) {
			bool outs_blocked = false;
			if (S.filter != 0) {
				const int fh = S.out_prio >= 0 ? S.out_prio : 0;
				const int target = filter_takes(S.filter, L.items[size_t(L.head)].kind, L.items[size_t(L.head)].uid) ? fh : (1 - fh);
				outs_blocked = (S.pred.half_blocked_mask & uint8_t(1u << (2 + target))) != 0 ||
						(S.out_line[target] >= 0 && S.pred.output_space[target] == 0);
			} else {
				outs_blocked = ((S.pred.half_blocked_mask & 0x0Cu) == 0x0Cu) ||
						(S.pred.output_space[0] == 0 && S.pred.output_space[1] == 0);
			}
			if (outs_blocked && !front_was_removed && !front_crossed_out()) {
				mismatch_held = true;
				return true;
			}
		}
		if (hold_mismatch && packed_stand) {
			if (front_was_removed) {
				continue;
			}
			// Wait for h.front if it is still behind front_uid on L; otherwise hold unless h.front actually crossed.
			if (index_of_fast(L, h.front) >= 0) {
				continue;
			}
			if (!front_crossed_out()) {
				mismatch_held = true;
				return true;
			}
		}
	}
	return false;
}

bool Engine::cross(SplitSide &S, int half, Line &L, int32_t nw, int64_t now) {
	// model.py Splitter.cross and g3_eval.py CandSplitter.cross (cand_refined), line for line
	const Item &front = L.items[size_t(L.head)];
	// (--belt-v2-hold-trickle) a held side crosses on its own only into one slot of room: an output-limited side
	// trickles out as its output frees room a slot at a time; wider room is the engine's output ahead of the game's
	bool trickle = false, passed = false, mismatch_held = false;
	const Fate *fa = fate_of(S.fates, front.uid, now);
	if (held_at_split(S, half, L, now, front.uid, mismatch_held)) {
		if (fate_past_hold && fa && fa->at >= 0 && fa->at <= now && !(fa->not_before > 0 && now <= fa->not_before) &&
				(fa->out < 0 || !fate_past_gone_only)) {
			// (--belt-v2-fate-past-hold) a read said this item crossed by now: it goes, held side or not (the hold
			// keeps the items behind it); =gone: only a read's GONE fate (no output named), not a hint's
			stats.fate_past_hold++;
			passed = true;
			if (fa->out >= 0) {
				stats.fate_past_hint++;
			}
		} else if (!hold_trickle || S.filter != 0) {
			if (mismatch_held) {
				stats.hold_uid_mismatch_held++;
			}
			return false;
		} else {
			trickle = true;
		}
	}
	bool must = false;
	int tries[2] = { -1, -1 };
	int nt = 0;
	if (fa) {
		if (fa->not_before > 0 && now <= fa->not_before) {
			return false;
		}
		must = fa->at >= 0 && fa->at <= now;
		if (fa->out >= 0) {
			tries[0] = fa->out & 1;
			nt = 1;
		}
	}
	if (nt == 0) {
		if (!fa && S.mode == MODE_OBSERVED) {
			return false;
		}
		if (S.filter != 0) {
			const int fh = S.out_prio >= 0 ? S.out_prio : 0;
			tries[0] = filter_takes(S.filter, front.kind, front.uid) ? fh : 1 - fh;
			nt = 1;
		} else if (S.out_prio >= 0) {
			tries[0] = S.out_prio;
			tries[1] = 1 - S.out_prio;
			nt = 2;
		} else {
			tries[0] = S.out_turn;
			tries[1] = 1 - S.out_turn;
			nt = 2;
		}
	}
	if (passed && fate_past_one && nt > 1 && (!det_cfg.on() || S.pred.output_space[tries[0]] > 0)) {
		nt = 1; // (--belt-v2-fate-past-hold=one) through a hold only into the turn's output, no fall-through
	}
	const int32_t lead_old = L.blocks[0].place;
	for (int n = 0; n < nt; ++n) {
		const int h = tries[n];
		if (S.out_line[h] < 0) {
			continue;
		}
		Line &D = lines[size_t(S.out_line[h])];
		if (D.stopped_count > 0 && !D.pieces.empty() && pieces[size_t(D.pieces.back())].stopped) {
			continue;
		}
		if (n == 1 && S.out_prio >= 0 && S.filter == 0 && (!must || (fa && fa->out < 0))) {
			// the other output only when the item pushes on or the other input's front does (G3's rule)
			int32_t g1 = INT32_MIN; // to the item behind the front (as the walk left it: not stepped yet)
			if (L.count() > 1) {
				const Block &B0 = L.blocks[0];
				g1 = B0.count > 1 ? L.items[size_t(L.head) + 1].gap : L.blocks[1].place - lead_old;
			}
			const int32_t sp = L.speed;
			bool push = g1 == INT32_MIN || g1 <= GAP;
			bool oth_push = false;
			const int32_t oi = S.in_line[1 - half];
			int32_t oth_f = INT32_MIN, oth_after = INT32_MIN;
			bool sib_blocked = false;
			if (oi >= 0 && !lines[size_t(oi)].blocks.empty()) {
				const Line &O = lines[size_t(oi)];
				if (det_cfg.on()) {
					bool sib_mh = false;
					// Check live held_at_split only; half_blocked_mask input bits are not refreshed
					// on intermediate multi-tick/replay steps (now < step_target_).
					if (held_at_split(S, 1 - half, O, now, O.items[size_t(O.head)].uid, sib_mh)) {
						sib_blocked = true;
					}
				}
				if (!sib_blocked) {
					oth_f = O.blocks[0].place;
					// stepped first this tick: as it stands; else after its own step to come
					oth_after = S.first == 1 - half ? oth_f : std::max(0, oth_f - O.speed);
				}
			}
			if (outprio_simple) {
				oth_push = !sib_blocked && oth_f != INT32_MIN && oth_f <= sp;
			} else {
				push = push || (L.count() == 2 && lead_old == 0 && g1 < GAP + sp);
				oth_push = !sib_blocked && oth_f != INT32_MIN && oth_f <= sp;
				const int32_t pi = S.out_line[S.out_prio];
				if (!sib_blocked && !oth_push && oth_after != INT32_MIN && pi >= 0 && !lines[size_t(pi)].blocks.empty()) {
					// (places in the whole output line, model.py's segment: the output piece and the belts after it)
					const Line &P = lines[size_t(pi)];
					const int32_t pp_tail = P.blocks.back().place + P.blocks.back().extent;
					const int32_t pp_over = pp_tail - (P.length - GAP);
					oth_push = (S.ps_moved && oth_after <= pp_over) || (pp_tail >= P.length - 1 && oth_after <= GAP + sp);
				}
			}
			if (!(push || oth_push)) {
				break;
			}
		}
		int32_t at = D.length - SPLIT_IN + nw;
		int32_t hind = INT32_MIN;
		if (!D.blocks.empty()) {
			hind = D.blocks.back().place + D.blocks.back().extent;
			at = std::max(at, hind + GAP);
		}
		if (at >= D.length && S.in_prio == half &&
				(hind == INT32_MIN || (inprio_room_guard ? hind + GAP < D.length : hind < D.length - 1))) {
			at = D.length - 1; // the priority input's item goes in at the output's very back, however close
		}
		if (trickle && (hind == INT32_MIN || at + GAP < D.length)) {
			if (at < D.length) {
				stats.trickle_refused++;
			}
			continue;
		}
		if (must_room && must && fa && fa->out >= 0 && at >= D.length &&
				(hind == INT32_MIN || (inprio_room_guard ? hind + GAP < D.length : hind < D.length - 1))) {
			at = D.length - 1; // the game's fate says it crossed: into the output's very back, not a wait with no leftover
		}
		if (at < D.length) {
			if (flag_scope_escape(L) || flag_scope_escape(D)) {
				return false;
			}
			const bool empty = D.blocks.empty();
			const uint64_t cross_uid = L.items[size_t(L.head)].uid;
			const uint8_t pre_mask = S.pred.possible_states & 0x0Fu;
			bool pre_both_in = false, pre_both_out = false;
			if (det_cfg.on()) {
				const int32_t oi = S.in_line[1 - half];
				if (oi >= 0 && size_t(oi) < lines.size()) {
					const Line &OL = lines[size_t(oi)];
					if (!OL.blocks.empty() && OL.blocks[0].place <= OL.speed) {
						bool sib_mh = false;
						pre_both_in = !held_at_split(S, 1 - half, OL, now, OL.items[size_t(OL.head)].uid, sib_mh);
					}
				}
				bool out_open[2] = { false, false };
				for (int oh = 0; oh < 2; ++oh) {
					const int32_t oli = S.out_line[oh];
					if (oli < 0 || size_t(oli) >= lines.size()) {
						continue;
					}
					const Line &OD = lines[size_t(oli)];
					const bool back_stopped = (OD.stopped_count > 0 && !OD.pieces.empty() &&
							pieces[size_t(OD.pieces.back())].stopped);
					if (back_stopped) {
						continue;
					}
					out_open[oh] = OD.blocks.empty() ||
							(OD.blocks.back().place + OD.blocks.back().extent + GAP < OD.length);
				}
				pre_both_out = out_open[0] && out_open[1];
			}
			if (trickle) {
				stats.trickle_crossed++;
			}
			touch_side(S);
			if (!transfer(L, D, at, now, CAUSE_CROSS)) {
				return false;
			}
			S.out_turn = int8_t(1 - h);
			// (--belt-v2-in-prio=game, measured on Factorio 2.1: tools/belt_live/v2/inprio_measure.py) while an input
			// priority is set, a crossing leaves the priority input to go first once the priority is cleared: the
			// priority input's own crossings do not count as the last input; =old: every crossing counts
			S.last_in = int8_t(in_prio_game && S.in_prio >= 0 ? 1 - S.in_prio : half);
			if (det_cfg.on()) {
				S.pred.record_cross(now, cross_uid, half, h, pre_both_in, pre_both_out, pre_mask);
				advance_possible_states(S, half, h, pre_both_in, pre_both_out, now);
				if (!masked_ && now >= step_target_) {
					const bool equiv = check_visual_equivalence(S);
					S.pred.visually_equiv = equiv;
					S.pred.record_diag(equiv ? SDIAG_VIS_EQUIV : SDIAG_SYNC_PRED, now);
				}
			}
			if (fa) {
				S.taught = true;
				S.fates_applied++;
				S.last_fate_tick = now;
				D.unsure_until = std::max(D.unsure_until, now + 60);
			}
			S.crossings++;
			stats.crossings++;
			if (empty && D.end == END_SPLIT && D.jn >= 0) {
				// (the extra-step case, G3: an item into an empty line leading into another splitter)
				D.unsure_until = std::max(D.unsure_until, now + 60);
				stats.extra_step_unsure++;
			}
			return true;
		}
	}
	return false;
}

// ------------------------------------------------------------------ corrections (M2-PLAN 2.4)

void Engine::mark_junction(int32_t idx, bool is_join, int64_t t) {
	if (is_join) {
		if (idx < 0 || size_t(idx) >= joins.size()) {
			return;
		}
		mark_dirty(joins[size_t(idx)].side_line, t);
		mark_dirty(joins[size_t(idx)].main_line, t);
		return;
	}
	if (idx < 0 || size_t(idx) >= sides.size()) {
		return;
	}
	const SplitSide &S = sides[size_t(idx)];
	for (int h = 0; h < 2; ++h) {
		if (S.in_line[h] >= 0) {
			mark_dirty(S.in_line[h], t);
		}
		if (S.out_line[h] >= 0) {
			mark_dirty(S.out_line[h], t);
		}
	}
}

bool Engine::replay_from(int64_t first, int32_t li) {
	if (first > tick_) {
		return true;
	}
	const int64_t back = tick_ - first + 1;
	if (back > ring_n_) {
		return false;
	}
	const int64_t target = tick_;
	if (scoped_junctions && li >= 0 && scope_begin(li, first)) {
		// (round 14, --belt-v2-scoped-junctions) a fate's or hold's replay: its junction's group only
		rewind(int32_t(back));
		step_to(target);
		scope_end(first, target);
		return true;
	}
	rw_cause = RW_REPLAY;
	rewind(int32_t(back));
	step_to(target);
	return true;
}

// (round 14) A line of a splitter side (an input, else an output) or a side-load (the main line), -1 none.
int32_t Engine::junction_line(int32_t idx, bool is_join) const {
	if (is_join) {
		return idx >= 0 && size_t(idx) < joins.size() ? joins[size_t(idx)].main_line : -1;
	}
	if (idx < 0 || size_t(idx) >= sides.size()) {
		return -1;
	}
	const SplitSide &S = sides[size_t(idx)];
	for (int32_t x : { S.in_line[0], S.in_line[1], S.out_line[0], S.out_line[1] }) {
		if (x >= 0) {
			return x;
		}
	}
	return -1;
}

void Engine::prune_corrections() {
	const int64_t lim = tick_ - window_;
	auto prune = [&](std::vector<Fate> &fs) {
		fs.erase(std::remove_if(fs.begin(), fs.end(), [&](const Fate &f) {
			const int64_t ex = fate_end(f, window_);
			return ex < lim;
		}), fs.end());
	};
	auto prune_h = [&](std::vector<Hold> &hs) {
		hs.erase(std::remove_if(hs.begin(), hs.end(), [&](const Hold &h) { return h.until < lim; }), hs.end());
	};
	for (SplitSide &S : sides) {
		prune(S.fates);
		prune_h(S.holds[0]);
		prune_h(S.holds[1]);
	}
	for (SideJoin &J : joins) {
		prune(J.fates);
		prune_h(J.holds);
	}
}

bool Engine::add_fate(int32_t idx, bool is_join, const Fate &f) {
	if (is_join ? (idx < 0 || size_t(idx) >= joins.size()) : (idx < 0 || size_t(idx) >= sides.size())) {
		return false;
	}
	std::vector<int32_t> ins, outs; // the junction's input (side) lines and output (main) lines
	if (is_join) {
		ins.push_back(joins[size_t(idx)].side_line);
		outs.push_back(joins[size_t(idx)].main_line);
	} else {
		const SplitSide &S = sides[size_t(idx)];
		for (int h = 0; h < 2; ++h) {
			if (S.in_line[h] >= 0) {
				ins.push_back(S.in_line[h]);
			}
			if (S.out_line[h] >= 0) {
				outs.push_back(S.out_line[h]);
			}
		}
	}
	// its first tick: `at`, or the tick the engine crossed it here when it already has (that crossing changes)
	int64_t first = f.at >= 0 ? f.at : INT64_MAX;
	scan_site_ = 3;
	const int32_t li = find_uid(f.uid);
	scan_site_ = 0;
	if (li >= 0 && std::find(outs.begin(), outs.end(), li) != outs.end()) {
		const int32_t k = index_of(lines[size_t(li)], f.uid);
		if (k >= 0) {
			const Item &it = lines[size_t(li)].items[size_t(k)];
			if (it.put_tick >= 0 && std::find(ins.begin(), ins.end(), it.from_line) != ins.end()) {
				first = std::min(first, it.put_tick);
			}
		}
	}
	// (P3) never back past a piece set on a line it touches: from the first tick after it
	if (first != INT64_MAX) {
		for (int32_t x : ins) {
			first = std::max(first, lines[size_t(x)].set_tick + 1);
		}
		for (int32_t x : outs) {
			first = std::max(first, lines[size_t(x)].set_tick + 1);
		}
	}
	if (first != INT64_MAX && first <= tick_ && tick_ - first + 1 > ring_n_) {
		stats.fates_refused++;
		return false;
	}
	std::vector<Fate> &v = is_join ? joins[size_t(idx)].fates : sides[size_t(idx)].fates;
	bool replaced = false;
	for (Fate &o : v) {
		if (o.uid == f.uid) {
			o = f;
			replaced = true;
			break;
		}
	}
	if (!replaced) {
		v.push_back(f);
	}
	for (int32_t x : ins) {
		schedule_fate(x, f, is_join);
		lines[size_t(x)].awake = true;
		lines[size_t(x)].unsure_until = std::max(lines[size_t(x)].unsure_until, tick_ + 60);
	}
	stats.fates++;
	if (!is_join) {
		sides[size_t(idx)].last_fate_tick = tick_;
	}
	if (first != INT64_MAX && first <= tick_) {
		mark_junction(idx, is_join, first);
		if (junction_batch_) {
			batch_replays_.push_back({ junction_line(idx, is_join), first });
		} else {
			replay_from(first, junction_line(idx, is_join));
		}
	}
	return true;
}

static bool add_hold_to(std::vector<Hold> &hs, int64_t from, int64_t until, uint64_t front = 0) {
	if (until < from) {
		return false;
	}
	Hold h;
	h.from = from;
	h.until = until;
	h.front = front;
	hs.push_back(h);
	return true;
}

bool Engine::add_hold(int32_t idx, int half, int64_t from, int64_t until, uint64_t front, bool force_front) {
	if (idx < 0 || size_t(idx) >= sides.size() || half < 0 || half > 1) {
		return false;
	}
	SplitSide &S = sides[size_t(idx)];
	int64_t first = from;
	for (int h = 0; h < 2; ++h) {
		for (int32_t x : { S.in_line[h], S.out_line[h] }) {
			if (x >= 0) {
				first = std::max(first, lines[size_t(x)].set_tick + 1);
			}
		}
	}
	if (first <= tick_ && tick_ - first + 1 > ring_n_) {
		stats.holds_refused++;
		return false;
	}
	if (!add_hold_to(S.holds[half], from, until, (hold_front_only || row_holds_front || force_front) ? front : 0)) {
		return false;
	}
	if (S.in_line[half] >= 0) {
		if (until != INT64_MAX) {
			wake_schedule(until + 1, S.in_line[half]);
		}
		lines[size_t(S.in_line[half])].awake = true;
	}
	stats.holds++;
	S.holds_applied++;
	if (first <= tick_) {
		mark_junction(idx, false, first);
		if (junction_batch_) {
			batch_replays_.push_back({ junction_line(idx, false), first });
		} else {
			replay_from(first, junction_line(idx, false));
		}
	}
	return true;
}

bool Engine::end_hold(int32_t idx, int half, int64_t until, bool all, bool cancel_finite) {
	if (idx < 0 || size_t(idx) >= sides.size() || half < 0 || half > 1) {
		return false;
	}
	SplitSide &S = sides[size_t(idx)];
	std::vector<Hold> &hs = S.holds[half];
	const int64_t wake_tick = until == INT64_MAX ? INT64_MAX : until + 1;
	auto schedule_wake_checked = [&](int32_t wake_li, bool track_undo, bool &prev_awake, bool &wake_added) {
		prev_awake = false;
		wake_added = false;
		if (wake_li < 0) {
			return;
		}
		prev_awake = lines[size_t(wake_li)].awake;
		if (wake_tick != INT64_MAX) {
			if (track_undo) {
				auto range = wake_at_.equal_range(wake_tick);
				bool exists = false;
				for (auto it = range.first; it != range.second; ++it) {
					if (it->second == wake_li) {
						exists = true;
						break;
					}
				}
				if (!exists) {
					wake_at_.insert({ wake_tick, wake_li });
					wake_added = true;
				}
			} else {
				wake_schedule(wake_tick, wake_li);
			}
		}
		lines[size_t(wake_li)].awake = true;
	};
	auto restore_wake = [&](int32_t wake_li, bool prev_awake, bool wake_added) {
		if (wake_li < 0) {
			return;
		}
		lines[size_t(wake_li)].awake = prev_awake;
		if (wake_added && wake_tick != INT64_MAX) {
			auto range = wake_at_.equal_range(wake_tick);
			for (auto it = range.first; it != range.second; ++it) {
				if (it->second == wake_li) {
					wake_at_.erase(it);
					break;
				}
			}
		}
	};
	if (all) {
		// (bus round 7) every open hold of the half ends: the wire knows one open hold a half, but its table is made again
		// on each junction change (set_junctions) while the engine's sides keep their holds, so a hold opened before then
		// had no end and stood for good (an input that never crossed again)
		int64_t first = INT64_MAX;
		int64_t ended_n = 0;
		for (size_t q = hs.size(); q-- > 0;) {
			if (hs[q].until != INT64_MAX && !(cancel_finite && hs[q].until > until)) {
				continue;
			}
			ended_n++;
			first = std::min(first, until < hs[q].from ? hs[q].from : wake_tick);
		}
		if (ended_n == 0) {
			return false;
		}
		if (first <= tick_ && tick_ - first + 1 > ring_n_) {
			stats.holds_refused++;
			return false;
		}
		const bool need_replay = first <= tick_ && !junction_batch_;
		std::vector<Hold> prev_hs;
		if (need_replay) {
			prev_hs = hs;
		}
		for (size_t q = hs.size(); q-- > 0;) {
			if (hs[q].until != INT64_MAX && !(cancel_finite && hs[q].until > until)) {
				continue;
			}
			if (until < hs[q].from) {
				hs.erase(hs.begin() + int64_t(q));
			} else {
				hs[q].until = until;
			}
		}
		const int32_t wake_li = S.in_line[half];
		bool prev_awake = false;
		bool wake_added = false;
		schedule_wake_checked(wake_li, need_replay, prev_awake, wake_added);
		if (first <= tick_) {
			if (junction_batch_) {
				mark_junction(idx, false, first);
				batch_replays_.push_back({ junction_line(idx, false), first });
			} else if (!replay_from(first, junction_line(idx, false))) {
				hs = std::move(prev_hs);
				restore_wake(wake_li, prev_awake, wake_added);
				stats.holds_refused++;
				return false;
			} else {
				mark_junction(idx, false, first);
			}
		}
		stats.holds_ended += ended_n;
		return true;
	}
	for (size_t q = hs.size(); q-- > 0;) {
		if (hs[q].until != INT64_MAX && !(cancel_finite && hs[q].until > until)) {
			continue;
		}
		const int64_t first = until < hs[q].from ? hs[q].from : wake_tick;
		if (first <= tick_ && tick_ - first + 1 > ring_n_) {
			stats.holds_refused++;
			return false;
		}
		const bool need_replay = first <= tick_ && !junction_batch_;
		const Hold saved_h = hs[q];
		const bool erased = until < saved_h.from;
		if (erased) {
			hs.erase(hs.begin() + int64_t(q));
		} else {
			hs[q].until = until;
		}
		const int32_t wake_li = S.in_line[half];
		bool prev_awake = false;
		bool wake_added = false;
		schedule_wake_checked(wake_li, need_replay, prev_awake, wake_added);
		if (first <= tick_) {
			if (junction_batch_) {
				mark_junction(idx, false, first);
				batch_replays_.push_back({ junction_line(idx, false), first });
			} else if (!replay_from(first, junction_line(idx, false))) {
				if (erased) {
					hs.insert(hs.begin() + int64_t(q), saved_h);
				} else {
					hs[q] = saved_h;
				}
				restore_wake(wake_li, prev_awake, wake_added);
				stats.holds_refused++;
				return false;
			} else {
				mark_junction(idx, false, first);
			}
		}
		stats.holds_ended++;
		return true;
	}
	return false;
}

bool Engine::add_join_hold(int32_t idx, int64_t from, int64_t until) {
	if (idx < 0 || size_t(idx) >= joins.size()) {
		return false;
	}
	SideJoin &J = joins[size_t(idx)];
	const int64_t first = std::max({ from, lines[size_t(J.side_line)].set_tick + 1, lines[size_t(J.main_line)].set_tick + 1 });
	if (first <= tick_ && tick_ - first + 1 > ring_n_) {
		stats.holds_refused++;
		return false;
	}
	if (!add_hold_to(J.holds, from, until)) {
		return false;
	}
	if (until != INT64_MAX) {
		wake_schedule(until + 1, J.side_line);
	}
	lines[size_t(J.side_line)].awake = true;
	stats.holds++;
	J.holds_applied++;
	if (first <= tick_) {
		mark_junction(idx, true, first);
		if (junction_batch_) {
			batch_replays_.push_back({ junction_line(idx, true), first });
		} else {
			replay_from(first, junction_line(idx, true));
		}
	}
	return true;
}

bool Engine::end_join_hold(int32_t idx, int64_t until) {
	if (idx < 0 || size_t(idx) >= joins.size()) {
		return false;
	}
	SideJoin &J = joins[size_t(idx)];
	const int64_t wake_tick = until == INT64_MAX ? INT64_MAX : until + 1;
	auto schedule_wake_checked = [&](int32_t wake_li, bool track_undo, bool &prev_awake, bool &wake_added) {
		prev_awake = false;
		wake_added = false;
		if (wake_li < 0) {
			return;
		}
		prev_awake = lines[size_t(wake_li)].awake;
		if (wake_tick != INT64_MAX) {
			if (track_undo) {
				auto range = wake_at_.equal_range(wake_tick);
				bool exists = false;
				for (auto it = range.first; it != range.second; ++it) {
					if (it->second == wake_li) {
						exists = true;
						break;
					}
				}
				if (!exists) {
					wake_at_.insert({ wake_tick, wake_li });
					wake_added = true;
				}
			} else {
				wake_schedule(wake_tick, wake_li);
			}
		}
		lines[size_t(wake_li)].awake = true;
	};
	auto restore_wake = [&](int32_t wake_li, bool prev_awake, bool wake_added) {
		if (wake_li < 0) {
			return;
		}
		lines[size_t(wake_li)].awake = prev_awake;
		if (wake_added && wake_tick != INT64_MAX) {
			auto range = wake_at_.equal_range(wake_tick);
			for (auto it = range.first; it != range.second; ++it) {
				if (it->second == wake_li) {
					wake_at_.erase(it);
					break;
				}
			}
		}
	};
	for (size_t q = J.holds.size(); q-- > 0;) {
		if (J.holds[q].until != INT64_MAX) {
			continue;
		}
		const int64_t first = until < J.holds[q].from ? J.holds[q].from : wake_tick;
		if (first <= tick_ && tick_ - first + 1 > ring_n_) {
			stats.holds_refused++;
			return false;
		}
		const bool need_replay = first <= tick_ && !junction_batch_;
		const Hold saved_h = J.holds[q];
		const bool erased = until < saved_h.from;
		if (erased) {
			J.holds.erase(J.holds.begin() + int64_t(q));
		} else {
			J.holds[q].until = until;
		}
		const int32_t wake_li = J.side_line;
		bool prev_awake = false;
		bool wake_added = false;
		schedule_wake_checked(wake_li, need_replay, prev_awake, wake_added);
		if (first <= tick_) {
			if (junction_batch_) {
				mark_junction(idx, true, first);
				batch_replays_.push_back({ junction_line(idx, true), first });
			} else if (!replay_from(first, junction_line(idx, true))) {
				if (erased) {
					J.holds.insert(J.holds.begin() + int64_t(q), saved_h);
				} else {
					J.holds[q] = saved_h;
				}
				restore_wake(wake_li, prev_awake, wake_added);
				stats.holds_refused++;
				return false;
			} else {
				mark_junction(idx, true, first);
			}
		}
		stats.holds_ended++;
		return true;
	}
	return false;
}

void Engine::begin_junction_batch() {
	junction_batch_ = true;
	batch_replays_.clear();
}

void Engine::end_junction_batch() {
	junction_batch_ = false;
	std::vector<std::pair<int32_t, int64_t>> reps;
	reps.swap(batch_replays_);
	if (reps.empty() || ring_n_ <= 0) {
		return;
	}
	if (comps_dirty_ || comp_.size() != lines.size() || smask_.size() != sides.size()) {
		make_comps();
	}
	const int64_t oldest = tick_ - ring_n_ + 1;
	int64_t global_min = INT64_MAX;
	bool any_whole = false;
	std::map<int32_t, std::pair<int64_t, int32_t>> by_comp;
	size_t affected_lines = 0;
	for (const auto &r : reps) {
		if (r.second > tick_) {
			continue;
		}
		const int64_t first = std::max(r.second, oldest);
		global_min = std::min(global_min, first);
		const int32_t li = r.first;
		const int32_t c = (li >= 0 && size_t(li) < comp_.size()) ? comp_[size_t(li)] : -1;
		if (c < 0 || size_t(c) >= comp_lines_.size()) {
			any_whole = true;
			continue;
		}
		auto it = by_comp.find(c);
		if (it == by_comp.end()) {
			by_comp.emplace(c, std::make_pair(first, li));
			affected_lines += comp_lines_[size_t(c)].size();
		} else if (first < it->second.first) {
			it->second.first = first;
		}
	}
	if (global_min == INT64_MAX) {
		return;
	}
	if (any_whole || !scoped_junctions || !scoped_on_ || affected_lines * 2 > lines.size()) {
		replay_from(global_min, -1);
		return;
	}
	for (const auto &kv : by_comp) {
		replay_from(kv.second.first, kv.second.second);
	}
}

void Engine::set_side_config(int32_t idx, int in_prio, int out_prio, int32_t filter, int mode) {
	if (idx < 0 || size_t(idx) >= sides.size()) {
		return;
	}
	SplitSide &S = sides[size_t(idx)];
	const int8_t old_in_prio = S.in_prio;
	const int8_t old_out_prio = S.out_prio;
	const int32_t old_filter = S.filter;
	const uint8_t old_mode = S.mode;
	S.in_prio = int8_t(in_prio < 0 ? -1 : (in_prio & 1));
	S.out_prio = int8_t(out_prio < 0 ? -1 : (out_prio & 1));
	S.filter = filter;
	S.mode = uint8_t(mode);
	if (det_cfg.on()) {
		if (old_in_prio != S.in_prio || old_out_prio != S.out_prio) {
			invalidate_side_confidence(S, tick_, VREASON_PRIO_CHANGE, false);
		} else if (old_filter != S.filter) {
			invalidate_side_confidence(S, tick_, VREASON_FILTER_CHANGE, false);
		} else if (old_mode != S.mode) {
			invalidate_side_confidence(S, tick_, VREASON_TOPOLOGY_CHANGE, false);
		}
	}
	for (Junction &j : junc_) {
		if (j.type == 1 && j.unit == S.unit && (j.side & 1) == S.side) {
			j.in_prio = S.in_prio;
			j.out_prio = S.out_prio;
			j.filter = S.filter;
			j.mode = S.mode;
		}
	}
	for (int h = 0; h < 2; ++h) {
		if (S.in_line[h] >= 0) {
			lines[size_t(S.in_line[h])].awake = true;
		}
	}
}

void Engine::note_front_name(uint64_t from, uint64_t to, int32_t li) {
	if (from == 0 || to == 0 || from == to) {
		return;
	}
	for (SplitSide &S : sides) {
		for (int h = 0; h < 2; ++h) {
			if (li >= 0 && S.in_line[h] != li) {
				continue;
			}
			bool match = (S.packed_front[h] == from);
			if (!match && S.packed_front[h] == 0) {
				for (const Hold &hd : S.holds[h]) {
					if (hd.front == from) {
						match = true;
						break;
					}
				}
			}
			if (match) {
				touch_side(S);
				S.packed_front[h] = to;
			}
		}
	}
}

void Engine::note_front_read(int32_t side, int half, uint64_t front) {
	if (side < 0 || size_t(side) >= sides.size() || half < 0 || half > 1 || front == 0) {
		return;
	}
	SplitSide &S = sides[size_t(side)];
	if (S.packed_front[half] == front) {
		return;
	}
	touch_side(S);
	S.packed_front[half] = front;
}

void Engine::set_side_bits(int32_t idx, int out_turn, int last_in, bool taught) {
	if (idx < 0 || size_t(idx) >= sides.size()) {
		return;
	}
	const SplitSide &S = sides[size_t(idx)];
	Event e;
	e.tick = tick_;
	e.kind = EV_SIDE_BITS;
	e.piece = S.unit * 2 + (S.side & 1);
	e.pos = out_turn & 1;
	e.stack = last_in & 1;
	e.amount = taught ? 1 : 0;
	apply_now(e);
}

bool Engine::relabel(uint64_t from, uint64_t to) {
	if (from == to) {
		return false;
	}
	const int32_t la = find_uid(from);
	const int32_t ka = la >= 0 ? index_of(lines[size_t(la)], from) : -1;
	if (ka < 0) {
		stats.relabels_refused++;
		return false;
	}
	const int32_t lb = find_uid(to);
	if (lb >= 0) {
		const int32_t kb = index_of(lines[size_t(lb)], to);
		if (kb >= 0) {
			const Item &x = lines[size_t(la)].items[size_t(ka)], &y = lines[size_t(lb)].items[size_t(kb)];
			if (x.kind != y.kind || x.stack != y.stack) {
				stats.relabels_refused++;
				return false;
			}
		}
	}
	Event e;
	e.tick = tick_;
	e.kind = EV_RELABEL;
	if (wire_events) {
		e.flags |= EVF_WIRE;
	}
	e.piece = -1;
	e.uids = { from, to };
	apply_now(e);
	stats.relabels++;
	return true;
}

// ------------------------------------------------------------------ reads for the drawing (no state changed)

const Engine::TickUndo *Engine::undo_at(int64_t t) const {
	if (window_ <= 0 || t > tick_ || t <= tick_ - ring_n_) {
		return nullptr;
	}
	const TickUndo &u = ring_[size_t(((t % window_) + window_) % window_)];
	return u.tick == t ? &u : nullptr;
}

bool Engine::line_at(int32_t li, int64_t t, std::vector<Item> &items, std::vector<int32_t> &places, std::vector<Block> &blocks) const {
	items.clear();
	places.clear();
	blocks.clear();
	if (li < 0 || li >= int32_t(lines.size()) || t > tick_ || t < tick_ - ring_n_) {
		return false;
	}
	const Line &L = lines[li];
	std::vector<Item> its = L.items;
	int32_t head = L.head;
	std::vector<Block> bl = L.blocks;
	// rewind()'s steps on copies, this line only
	for (int64_t u = tick_; u > t; --u) {
		const TickUndo *U = undo_at(u);
		if (!U) {
			return false;
		}
		for (auto it = U->isaves.rbegin(); it != U->isaves.rend(); ++it) {
			if (it->line != li) {
				continue;
			}
			if (it->gap_idx >= 0) {
				if (it->gap_idx < int32_t(its.size())) {
					its[it->gap_idx].gap = it->old_gap;
				}
				continue;
			}
			its.assign(U->ipool.begin() + it->i_off, U->ipool.begin() + it->i_off + it->i_len);
			head = it->head;
		}
		for (auto it = U->saves.rbegin(); it != U->saves.rend(); ++it) {
			if (it->line != li) {
				continue;
			}
			bl.assign(U->bpool.begin() + it->b_off, U->bpool.begin() + it->b_off + it->b_len);
			its.resize(size_t(it->size));
			head = it->head;
		}
	}
	for (const Block &B : bl) {
		Block b = B;
		b.start -= head;
		blocks.push_back(b);
		int32_t d = B.place;
		for (int32_t k = B.start; k < B.start + B.count; ++k) {
			if (k > B.start) {
				d += its[k].gap;
			}
			items.push_back(its[k]);
			places.push_back(d);
		}
	}
	return true;
}

void Engine::build_undo_index(UndoIndex &ix) const {
	for (int32_t li : ix.used) {
		if (size_t(li) < ix.per_line.size()) {
			ix.per_line[size_t(li)].clear();
		}
	}
	ix.used.clear();
	if (ix.per_line.size() < lines.size()) {
		ix.per_line.resize(lines.size());
	}
	ix.top = tick_;
	ix.low_ok = tick_ + 1;
	for (int64_t u = tick_; u >= tick_ - ring_n_ && u > INT64_MIN + 1; --u) {
		const TickUndo *U = undo_at(u);
		if (!U) {
			break;
		}
		ix.low_ok = u;
		for (size_t k = U->isaves.size(); k-- > 0;) {
			const int32_t li = U->isaves[k].line;
			if (li < 0 || size_t(li) >= ix.per_line.size()) {
				continue;
			}
			std::vector<UndoRef> &v = ix.per_line[size_t(li)];
			if (v.empty()) {
				ix.used.push_back(li);
			}
			v.push_back({ u, int32_t(k) });
		}
		for (size_t k = U->saves.size(); k-- > 0;) {
			const int32_t li = U->saves[k].line;
			if (li < 0 || size_t(li) >= ix.per_line.size()) {
				continue;
			}
			std::vector<UndoRef> &v = ix.per_line[size_t(li)];
			if (v.empty()) {
				ix.used.push_back(li);
			}
			v.push_back({ u, -int32_t(k) - 1 });
		}
	}
}

bool Engine::line_at_ix(const UndoIndex &ix, int32_t li, int64_t t, std::vector<Item> &items, std::vector<int32_t> &places,
		std::vector<Block> &blocks) const {
	items.clear();
	places.clear();
	blocks.clear();
	if (li < 0 || li >= int32_t(lines.size()) || t > tick_ || t < tick_ - ring_n_) {
		return false;
	}
	if (ix.top != tick_ || t + 1 < ix.low_ok) {
		return false; // (line_at: a tick in (t, tick_] with no record)
	}
	const Line &L = lines[li];
	thread_local std::vector<Item> its;
	thread_local std::vector<Block> bl;
	its.assign(L.items.begin(), L.items.end());
	int32_t head = L.head;
	bl.assign(L.blocks.begin(), L.blocks.end());
	if (size_t(li) < ix.per_line.size()) {
		for (const UndoRef &r : ix.per_line[size_t(li)]) {
			if (r.u <= t) {
				break;
			}
			const TickUndo *U = undo_at(r.u);
			if (r.idx >= 0) {
				const ItemsSave &is = U->isaves[size_t(r.idx)];
				if (is.gap_idx >= 0) {
					if (is.gap_idx < int32_t(its.size())) {
						its[is.gap_idx].gap = is.old_gap;
					}
					continue;
				}
				its.assign(U->ipool.begin() + is.i_off, U->ipool.begin() + is.i_off + is.i_len);
				head = is.head;
			} else {
				const LineSave &ls = U->saves[size_t(-r.idx - 1)];
				bl.assign(U->bpool.begin() + ls.b_off, U->bpool.begin() + ls.b_off + ls.b_len);
				its.resize(size_t(ls.size));
				head = ls.head;
			}
		}
	}
	for (const Block &B : bl) {
		Block b = B;
		b.start -= head;
		blocks.push_back(b);
		int32_t d = B.place;
		for (int32_t k = B.start; k < B.start + B.count; ++k) {
			if (k > B.start) {
				d += its[k].gap;
			}
			items.push_back(its[k]);
			places.push_back(d);
		}
	}
	return true;
}

// ------------------------------------------------------------------ checks

bool Engine::ledger_ok(int32_t *bad_line) const {
	for (const Line &L : lines) {
		if (L.count() != L.ledger.expected()) {
			if (bad_line) {
				*bad_line = L.id;
			}
			return false;
		}
	}
	return true;
}

bool Engine::check_blocks(int32_t *bad_line) const {
	for (const Line &L : lines) {
		int32_t next = L.head;
		int32_t last_end = -1;
		bool ok = true;
		for (const Block &B : L.blocks) {
			if (B.start != next || B.count <= 0) {
				ok = false;
				break;
			}
			int32_t ext = 0, gt = 0, lt = 0;
			for (int32_t k = B.start + 1; k < B.start + B.count; ++k) {
				int32_t g = L.items[k].gap;
				ext += g;
				gt += g > GAP;
				lt += g < GAP;
			}
			if (ext != B.extent || gt != B.n_gt || lt != B.n_lt || B.place < last_end) {
				ok = false;
				break;
			}
			last_end = B.place + B.extent;
			next = B.start + B.count;
		}
		if (ok && next != int32_t(L.items.size())) {
			ok = false;
		}
		if (!ok) {
			if (bad_line) {
				*bad_line = L.id;
			}
			return false;
		}
	}
	return true;
}

void Engine::invariant_counts(int64_t &dup_uids, int64_t &unpermitted_overlaps, int64_t &order_breaks,
		int64_t &out_of_bounds, int64_t &provisional_uids, int64_t &zero_uids, int64_t &uid_index_drift) const {
	dup_uids = 0;
	unpermitted_overlaps = 0;
	order_breaks = 0;
	out_of_bounds = 0;
	provisional_uids = 0;
	zero_uids = 0;
	uid_index_drift = 0;
	size_t total = 0;
	for (const Line &L : lines) {
		total += size_t(std::max(0, L.count()));
	}
	std::unordered_set<uint64_t> seen;
	seen.reserve(total * 2 + 1);
	for (const Line &L : lines) {
		int32_t prev = INT32_MIN;
		int32_t prev_pi = -1;
		bool prev_vis = false;
		const bool line_resting = !L.blocks.empty() &&
				((L.blocks.front().place == 0 && (L.end == END_DEAD || L.end == END_SIDE)) ||
				(L.end == END_SINK && !L.sink_free && L.blocks.front().place == L.sink_wall) ||
				L.unread_ext_count > 0);
		for (const Block &B : L.blocks) {
			int32_t d = B.place;
			for (int32_t k = B.start; k < B.start + B.count; ++k) {
				if (k > B.start) {
					d += L.items[size_t(k)].gap;
				}
				const Item &cur = L.items[size_t(k)];
				const uint64_t u = cur.uid;
				if (u == 0) {
					zero_uids++;
				} else if (provisional(u)) {
					provisional_uids++;
				} else {
					if (!seen.insert(u).second) {
						dup_uids++;
					}
					auto it = uid_owner_.find(u);
					if (it == uid_owner_.end() || it->second != L.id) {
						uid_index_drift++;
					}
				}
				const int32_t pi = piece_at(L, d);
				if (d < 0 || d >= L.length || pi < 0) {
					out_of_bounds++;
				}
				const bool cur_vis = pi >= 0 && pieces[size_t(pi)].shape != SHAPE_HIDDEN;
				if (prev != INT32_MIN) {
					if (d <= prev) {
						order_breaks++;
					}
					const int32_t g = d - prev;
					const bool perm_obs_gap = line_resting && g > 0 && g < GAP &&
							cur.observed_gap == g && pi >= 0 && pi == prev_pi &&
							pieces[size_t(pi)].shape == SHAPE_STRAIGHT;
					if (prev_vis && cur_vis && g < GAP && !perm_obs_gap) {
						unpermitted_overlaps++;
					}
				}
				prev = d;
				prev_pi = pi;
				prev_vis = cur_vis;
			}
		}
	}
	if (uid_owner_.size() > seen.size()) {
		uid_index_drift += int64_t(uid_owner_.size() - seen.size());
	}
}

void Engine::check_invariants_if_enabled() {
	if (check_invariants_mode == 0) {
		return;
	}
	int64_t dup = 0, overlap = 0, order = 0, oob = 0, prov = 0, zero = 0, drift = 0;
	invariant_counts(dup, overlap, order, oob, prov, zero, drift);
	stats.invariant_checks++;
	const int64_t bad = dup + overlap + order + oob + zero + drift;
	if (bad > 0) {
		stats.invariant_violations += bad;
		if (check_invariants_mode >= 2) {
			if (order > 0 || overlap > 0) {
				for (const Line &L : lines) {
					int32_t prev = INT32_MIN, prev_pi = -1;
					bool prev_vis = false;
					const bool line_resting = !L.blocks.empty() &&
							((L.blocks.front().place == 0 && (L.end == END_DEAD || L.end == END_SIDE)) ||
							(L.end == END_SINK && !L.sink_free && L.blocks.front().place == L.sink_wall) ||
							L.unread_ext_count > 0);
					for (const Block &B : L.blocks) {
						int32_t d = B.place;
						for (int32_t k = B.start; k < B.start + B.count; ++k) {
							if (k > B.start) {
								d += L.items[size_t(k)].gap;
							}
							const Item &cur = L.items[size_t(k)];
							const int32_t pi = piece_at(L, d);
							const bool cur_vis = pi >= 0 && pieces[size_t(pi)].shape != SHAPE_HIDDEN;
							if (prev != INT32_MIN) {
								const int32_t g = d - prev;
								const bool perm_obs_gap = line_resting && g > 0 && g < GAP &&
										cur.observed_gap == g && pi >= 0 && pi == prev_pi &&
										pieces[size_t(pi)].shape == SHAPE_STRAIGHT;
								if (prev_vis && cur_vis && g < GAP && !perm_obs_gap) {
									std::fprintf(stderr,
											"OVERLAP line=%d end=%d sink_free=%d sink_wall=%d line_resting=%d prev=%d(ps=%d) cur=%d(u=%llu,s=%d) g=%d obs=%d pi=%d(off=%d,len=%d) prev_pi=%d set_tick=%lld\n",
											L.id, int(L.end), int(L.sink_free), L.sink_wall, int(line_resting), prev,
											prev_pi >= 0 ? int(pieces[size_t(prev_pi)].shape) : -1,
											d, (unsigned long long)cur.uid, pi >= 0 ? int(pieces[size_t(pi)].shape) : -1,
											g, cur.observed_gap, pi, pi >= 0 ? pieces[size_t(pi)].off : -1,
											pi >= 0 ? pieces[size_t(pi)].length : -1, prev_pi, (long long)L.set_tick);
								}
							}
							if (prev != INT32_MIN && d <= prev) {
								std::fprintf(stderr,
										"ORDER_BREAK line=%d k=%d prev=%d(u=%llu) cur=%d(u=%llu) set_tick=%lld\n",
										L.id, k, prev, (unsigned long long)(k > B.start ? L.items[size_t(k - 1)].uid : 0),
										d, (unsigned long long)cur.uid, (long long)L.set_tick);
							}
							prev = d;
							prev_pi = pi;
							prev_vis = cur_vis;
						}
					}
				}
			}
			std::fprintf(stderr,
					"belt_v2 invariant violation at tick %lld: dup=%lld overlap=%lld order=%lld oob=%lld prov=%lld zero=%lld drift=%lld\n",
					(long long)tick_, (long long)dup, (long long)overlap, (long long)order, (long long)oob,
					(long long)prov, (long long)zero, (long long)drift);
			std::abort();
		}
	}
}

void Engine::spoil_step(int64_t now) {
	int64_t new_min = INT64_MAX;
	for (Line &L : lines) {
		if (masked_ && !mask_[size_t(L.id)]) {
			if (L.next_spoil < new_min) {
				new_min = L.next_spoil;
			}
			continue;
		}
		if (L.blocks.empty()) {
			if (L.next_spoil != INT64_MAX) {
				touch(L);
				L.next_spoil = INT64_MAX;
			}
			continue;
		}
		if (L.next_spoil > now) {
			if (L.next_spoil < new_min) {
				new_min = L.next_spoil;
			}
			continue;
		}
		bool any = false;
		for (int32_t k = L.head; k < int32_t(L.items.size()); ++k) {
			const Item &it = L.items[size_t(k)];
			if (it.spoil_tick > 0 && it.spoil_tick + 1 <= now && spoil_protos.count(it.kind) > 0) {
				any = true;
				break;
			}
		}
		if (!any) {
			recompute_line_spoil(L);
			if (L.next_spoil < new_min) {
				new_min = L.next_spoil;
			}
			continue;
		}
		std::vector<uint64_t> vanish_uids;
		bool saved_items = false;
		for (int32_t k = L.head; k < int32_t(L.items.size()); ++k) {
			Item &it = L.items[size_t(k)];
			if (it.spoil_tick <= 0 || it.spoil_tick + 1 > now) {
				continue;
			}
			auto sp_it = spoil_protos.find(it.kind);
			if (sp_it == spoil_protos.end()) {
				continue;
			}
			const SpoilProto &sp = sp_it->second;
			if (sp.trigger) {
				vanish_uids.push_back(it.uid);
			} else {
				if (!saved_items) {
					save_items(L);
					saved_items = true;
				}
				if (sp.result > 0) {
					it.kind = sp.result;
				}
				it.spoil_tick = sp.next_ticks > 0 ? now + sp.next_ticks : 0;
				stats.spoils_transformed++;
			}
		}
		bool vanished = false;
		for (uint64_t vu : vanish_uids) {
			if (remove_uid(L, vu)) {
				L.ledger.out_spoil++;
				note_split_front_removed(L, vu);
				stats.spoils_vanished++;
				vanished = true;
			}
		}
		recompute_line_spoil(L);
		if (L.next_spoil < new_min) {
			new_min = L.next_spoil;
		}
		if (saved_items || vanished) {
			wake(L);
		}
	}
	min_spoil_due_ = new_min;
}

uint64_t Engine::state_hash() const {
	uint64_t h = 1469598103934665603ULL;
	auto mix = [&h](uint64_t v) {
		for (int i = 0; i < 8; ++i) {
			h ^= (v >> (i * 8)) & 0xff;
			h *= 1099511628211ULL;
		}
	};
	mix(uint64_t(tick_));
	std::vector<int32_t> pl;
	for (const Line &L : lines) {
		mix(uint64_t(L.count()));
		mix(uint64_t(L.blocks.size()));
		for (const Block &B : L.blocks) {
			mix(uint64_t(uint32_t(B.place)));
			mix(uint64_t(B.count));
		}
		line_places(L, pl);
		for (size_t i = 0; i < pl.size(); ++i) {
			const Item &it = L.items[L.head + i];
			mix(it.uid);
			mix(uint64_t(uint32_t(pl[i])));
			mix(uint64_t(uint32_t(it.kind)) | (uint64_t(uint32_t(it.stack)) << 32));
			mix(uint64_t(it.spoil_tick));
		}
		mix(uint64_t(L.stopped_count));
		mix(uint64_t(L.unread_ext_count));
		mix(uint64_t(L.ledger.expected()));
	}
	return h;
}

bool Engine::verify_hrun(const GroupDef &g, int64_t tick, uint8_t state_stack, int32_t kind, int64_t total_n,
		uint64_t front_uid, int32_t front_pos, int32_t back_pos) {
	const uint8_t state = state_stack >> 3;
	const int32_t stack = int32_t(state_stack & 7);
	if (state == 0) {
		return true; // HR_OFF: bridge already ended HRUN or emitted break
	}
	if (g.keys.empty() || stack < 1 || stack > 4 || total_n < 1) {
		return false;
	}
	int64_t saved_tick = -1;
	if (tick > tick_) {
		step_to(tick);
	} else if (tick < tick_) {
		const int64_t back = tick_ - tick;
		if (back > int64_t(held())) {
			return false;
		}
		saved_tick = tick_;
		if (!rewind(int32_t(back))) {
			return false;
		}
	}
	auto restore = [&]() {
		if (saved_tick > tick_) {
			step_to(saved_tick);
		}
	};
	const int32_t pi_f = piece_index(g.keys.front());
	const int32_t pi_b = piece_index(g.keys.back());
	if (pi_f < 0 || pi_b < 0 || pieces[size_t(pi_f)].line < 0 ||
			pieces[size_t(pi_b)].line != pieces[size_t(pi_f)].line) {
		restore();
		return false;
	}
	const Piece &Pf = pieces[size_t(pi_f)];
	const Piece &Pb = pieces[size_t(pi_b)];
	const Line &L = lines[size_t(Pf.line)];
	const int32_t off_lo = Pf.off;
	const int32_t off_hi = Pb.off + Pb.length;
	if (off_lo > Pb.off || off_lo >= off_hi || L.blocks.empty() || L.count() <= 0) {
		restore();
		return false;
	}

	// Locate front item on keys[0] (`[off_lo, off_lo + Pf.length)`)
	int32_t front_idx = -1;
	int32_t front_place = 0;
	if (off_lo == 0) {
		front_idx = L.head;
		front_place = L.blocks.front().place;
	} else {
		for (const Block &B : L.blocks) {
			if (B.place + B.extent < off_lo) {
				continue;
			}
			int32_t p = B.place;
			for (int32_t q = 0; q < B.count; ++q) {
				const int32_t idx = B.start + q;
				if (q > 0) {
					p += L.items[size_t(idx)].gap;
				}
				if (p >= off_lo) {
					front_idx = idx;
					front_place = p;
					break;
				}
			}
			break;
		}
	}
	if (front_idx < 0 || front_place < off_lo || front_place >= off_lo + Pf.length) {
		restore();
		return false;
	}
	const Item &fit = L.items[size_t(front_idx)];
	if (fit.kind != kind || fit.stack != stack ||
			std::abs((front_place - Pf.off) - front_pos) > 2 * Pf.speed) {
		restore();
		return false;
	}
	if (state == 1 && front_uid != 0 && fit.uid != front_uid) {
		restore();
		return false;
	}

	// Locate back item on keys.back() (`[Pb.off, off_hi)`)
	int32_t back_idx = -1;
	int32_t back_place = 0;
	if (off_hi == L.length) {
		back_idx = int32_t(L.items.size()) - 1;
		back_place = L.blocks.back().place + L.blocks.back().extent;
	} else {
		for (int32_t bi = int32_t(L.blocks.size()) - 1; bi >= 0; --bi) {
			const Block &B = L.blocks[size_t(bi)];
			if (B.place >= off_hi) {
				continue;
			}
			int32_t p = B.place;
			for (int32_t q = 0; q < B.count; ++q) {
				const int32_t idx = B.start + q;
				if (q > 0) {
					p += L.items[size_t(idx)].gap;
				}
				if (p < off_hi) {
					back_idx = idx;
					back_place = p;
				} else {
					break;
				}
			}
			break;
		}
	}
	if (back_idx < 0 || back_place < Pb.off || back_place >= off_hi) {
		restore();
		return false;
	}
	const Item &bit = L.items[size_t(back_idx)];
	if (bit.kind != kind || bit.stack != stack ||
			std::abs((back_place - Pb.off) - back_pos) > 2 * Pb.speed) {
		restore();
		return false;
	}

	// O(#blocks) item count sum across keys[0..L-1]
	int64_t sim_items = 0;
	for (const Block &B : L.blocks) {
		const int32_t b_end = B.place + B.extent;
		if (b_end < off_lo || B.place >= off_hi) {
			continue;
		}
		if (B.place >= off_lo && b_end < off_hi) {
			sim_items += B.count;
		} else {
			int32_t p = B.place;
			for (int32_t q = 0; q < B.count; ++q) {
				const int32_t idx = B.start + q;
				if (q > 0) {
					p += L.items[size_t(idx)].gap;
				}
				if (p >= off_lo && p < off_hi) {
					sim_items++;
				}
			}
		}
	}
	const bool ok = (sim_items * int64_t(stack) == total_n);
	restore();
	return ok;
}

} // namespace lines_v2
